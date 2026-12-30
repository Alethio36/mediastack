#!/bin/bash
# import-gate.sh — mediastack's import gate: a download is checked before an
# app files it into the library (services/clamav/README.md). It runs inside
# the app, as the app's user: the overlay mounts this folder at /mediastack/gate
# and ClamAV's at /mediastack/clamav in each app that imports downloads, while
# ClamAV is enabled, and `wire clamav` points the app at it.
#
#   Sonarr, Radarr   "Import Using Script": the file in <app>_sourcepath (the
#                    name lowercased on Linux: arr_var below)
#   Lidarr           the same setting, its own exit codes (3: let it move it)
#   LazyLibrarian    its external preprocessor: TYPE FOLDER AUTHOR TITLE (its
#                    settings page's test button: test "")
#   --check KIND     wire's and doctor's proof, from inside the app: ClamAV
#                    answers, the log is writable, the KIND's checker is here
#
# What it checks:
#   * the file is what its name says — ffprobe reads a video stream in a
#     video, the first bytes of an audio file or a book match its type — so a
#     program named .mkv or .epub is refused;
#   * ClamAV scans everything that came with it (the download's folder): a
#     download carrying malware is not trusted, whatever its media file is.
#     ClamAV skips files over 100 MB (services/clamav/clamd.conf): a video is
#     covered by the first check, not by signatures.
#
# Exit codes (every app reads non-zero as "do not import"; the reason is the
# app's log and the gate's own, $LOG):
#   0  checked: Sonarr and Radarr move or hardlink it themselves ([MoveStatus] DeferMove)
#   3  checked, for Lidarr (its "let Lidarr handle it")
#   1  refused: not what it claims, or ClamAV found something
#   4  not checked: ClamAV did not answer, or a check could not run — the
#      download waits (never 2: Lidarr reads 2 as "copied, rename it").
#      LazyLibrarian cannot wait: any non-zero exit fails that download for
#      good (postprocess.py, _handle_failed_processing: moved to <folder>.fail,
#      the book searched again), so for it the gate waits for ClamAV first
set -uo pipefail
umask 007   # a log or stamp it makes stays the media group's: the next app (another user) appends to it

# (each MEDIASTACK_GATE_* is for scripts/test-import-gate.sh alone)
SHARE=${MEDIASTACK_GATE_SHARE:-/mediastack/clamav}
SOCK=$SHARE/run/clamd.sock
LOG=$SHARE/log/refused.tsv
DL_ROOT=${MEDIASTACK_GATE_DL_ROOT:-/data/torrent}
# the download clients' category folders under DL_ROOT (qBittorrent saves each
# category in its own): a download's folder is the one below them. CI holds
# this to the stack's mediastack.category labels (scripts/test-import-gate.sh)
CATEGORIES="tv tv-anime movies movies-4k music books other prowlarr"
STAMPS=${MEDIASTACK_GATE_STAMPS:-/tmp/mediastack-gate}   # releases already scanned clean, by their content (a season pack is scanned once, not per episode)
WAIT=900                      # seconds ClamAV may take on one download (a signature reload holds it: clamd.conf)
LL_READY_WAIT=${MEDIASTACK_GATE_LL_WAIT:-600}   # seconds LazyLibrarian's check waits for ClamAV to answer (a restart, a reload, the nightly backup) before "not checked"
LL_READY_POLL=${MEDIASTACK_GATE_LL_POLL:-10}    # seconds between its asks

PASS_CODE=0 REFUSED=1 UNCHECKED=4
APP=""

clean() { local s=${1//$'\t'/ }; printf '%s' "${s//$'\n'/ }"; }
record() { # record VERDICT PATH WHY — a line in the gate's log; a log it cannot write changes no verdict
    { printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(clean "$APP")" "$1" "$(clean "$2")" "$(clean "$3")" >> "$LOG"; } 2>/dev/null || true
}
passed() { # this app's last pass, one line in its own file: doctor calls a download not checked before it history (clamav.sh, gate_slug spells the name the same)
    local s=${APP,,}
    { date -u +%Y-%m-%dT%H:%M:%SZ > "${LOG%/*}/passed-${s//[^a-z0-9]/-}"; } 2>/dev/null || true
}
refuse()    { record refused "$1" "$2"; echo "mediastack import gate: refused $1 — $2"; exit "$REFUSED"; }
unchecked() { record unchecked "$1" "$2"; echo "mediastack import gate: NOT checked $1 — $2"; exit "$UNCHECKED"; }

# ---- ClamAV, through its socket (z-commands: NUL-terminated) ----
clamd() { # clamd COMMAND -> its reply; rc 1: no answer
    local out
    out=$(printf '%s\0' "$1" | nc -U -w "$WAIT" "$SOCK" 2>&1 | tr -d '\0') || return 1
    [[ -n "$out" ]] || return 1
    printf '%s\n' "$out"
}
clamd_ready() { # clamd_ready SECONDS — ClamAV answers within SECONDS, asked every LL_READY_POLL; rc 1 when it never did
    local end=$(( SECONDS + $1 ))
    until clamd zVERSION >/dev/null; do
        (( SECONDS < end )) || return 1
        sleep "$LL_READY_POLL"
    done
}
scan() { # scan PATH -> rc 0 clean, 1 found (what, on stdout), 2 no verdict (why, on stdout)
    local out l found=""
    out=$(clamd "zSCAN $1") || { echo "ClamAV did not answer ($SOCK)"; return 2; }
    while IFS= read -r l; do   # "<path>: <signature> FOUND", the path shown below the download's
        [[ $l == *" FOUND" ]] || continue
        l=${l% FOUND}; found+="${found:+; }${l#"$1"/}"
    done <<<"$out"
    [[ -z "$found" ]] || { echo "$found"; return 1; }
    [[ "$out" == *": OK" && "$out" != *" ERROR"* ]] && return 0
    echo "ClamAV: ${out//$'\n'/ }"; return 2
}

# ---- what belongs to a download ----
release_of() { # release_of FILE -> its download's folder under the client's, or the file alone
    local rel=${1#"$DL_ROOT"/} base=$DL_ROOT first
    [[ "$rel" != "$1" ]] || { echo "$1"; return; }   # not under the client's folder (imported by hand from elsewhere): the file alone
    first=${rel%%/*}
    if [[ "$rel" == */* && " $CATEGORIES " == *" $first "* ]]; then base=$DL_ROOT/$first; rel=${rel#*/}; fi
    if [[ "$rel" == */* ]]; then echo "$base/${rel%%/*}"; else echo "$1"; fi
}
fingerprint() { find "$1" -type f -printf '%P\t%s\t%T@\n' 2>/dev/null | sort | sha256sum | cut -c1-64; }
scan_download() { # scan_download PATH — ClamAV over all of it; refuses or stops unchecked, else returns
    local p=$1 key fp why rc
    key=$(printf '%s' "$p" | sha256sum | cut -c1-32); fp=$(fingerprint "$p")
    [[ -f "$STAMPS/$key" && "$(cat "$STAMPS/$key" 2>/dev/null)" == "$fp" ]] && return 0   # scanned clean, unchanged since
    why=$(scan "$p"); rc=$?
    case $rc in
        0) { [[ -d "$STAMPS" ]] || mkdir -m 700 "$STAMPS" 2>/dev/null; } && printf '%s\n' "$fp" > "$STAMPS/$key" 2>/dev/null; return 0 ;;
        1) refuse "$p" "ClamAV found: $why" ;;
        *) unchecked "$p" "$why" ;;
    esac
}

# ---- is it what its name says ----
ffprobe_bin() { local f; for f in /app/*/bin/ffprobe "$(command -v ffprobe 2>/dev/null)"; do [[ -x "$f" ]] && { echo "$f"; return 0; }; done; return 1; }
streams() { # streams FILE -> "type,attached_pic" per stream (ffprobe); rc and stderr: its own
    "$(ffprobe_bin)" -v error -show_entries stream=codec_type:stream_disposition=attached_pic -of csv=p=0 "$1"
}
video_ok() { # video_ok FILE -> rc 0 a real video stream (not a cover picture), 1 not (why on stdout), 2 no ffprobe
    local out
    ffprobe_bin >/dev/null || { echo "no ffprobe in this app's image"; return 2; }
    out=$(streams "$1" 2>&1) || { out=${out//$'\n'/ }; echo "ffprobe cannot read it as media: ${out:0:200}"; return 1; }
    [[ $'\n'"$out"$'\n' == *$'\n'"video,0"$'\n'* ]] && return 0
    echo "no video stream in it (ffprobe: ${out//$'\n'/ })"; return 1
}
head_hex() { od -An -tx1 -v -N "$2" "$1" 2>/dev/null | tr -d ' \n'; }
magic_ok() { # magic_ok FILE -> rc 0 its first bytes are its type's, 1 not (why on stdout), 3 a type this does not know
    local ext=${1##*.} h ok=1
    ext=${ext,,}; h=$(head_hex "$1" 128)
    case $ext in
        mp3)            [[ $h == 494433* || $h =~ ^ff[ef] ]] && ok=0 ;;          # an ID3 tag, or a frame's sync bits
        aac)            [[ $h == 494433* || $h =~ ^fff ]] && ok=0 ;;             # ID3, or ADTS
        m4a|m4b|mp4)    [[ ${h:8:8} == 66747970 ]] && ok=0 ;;                    # "ftyp" at 4
        flac)           [[ $h == 664c6143* || $h == 494433* ]] && ok=0 ;;        # "fLaC"
        ogg|oga|opus)   [[ $h == 4f676753* ]] && ok=0 ;;                         # "OggS"
        wma)            [[ $h == 3026b2758e66cf11* ]] && ok=0 ;;                 # ASF
        wav)            [[ $h == 52494646* && ${h:16:8} == 57415645 ]] && ok=0 ;;   # RIFF....WAVE
        aif|aiff)       [[ $h == 464f524d* && ${h:16:6} == 414946 ]] && ok=0 ;;    # FORM....AIFF/AIFC
        ape)            [[ $h == 4d414320* ]] && ok=0 ;;                         # "MAC "
        wv)             [[ $h == 7776706b* ]] && ok=0 ;;                         # "wvpk"
        dsf)            [[ $h == 44534420* ]] && ok=0 ;;                         # "DSD "
        dff)            [[ $h == 46524d38* ]] && ok=0 ;;                         # "FRM8"
        epub|cbz)       [[ $h == 504b0304* ]] && ok=0 ;;                         # a zip
        cbr)            [[ $h == 526172211a07* ]] && ok=0 ;;                     # "Rar!"
        cb7)            [[ $h == 377abcaf271c* ]] && ok=0 ;;                     # 7-Zip
        mobi|azw|azw3|prc) [[ ${h:120:16} == 424f4f4b4d4f4249 || ${h:120:16} == 5445587452456164 ]] && ok=0 ;;   # BOOKMOBI / TEXtREAd at 60
        djvu)           [[ $h == 41542654464f524d* ]] && ok=0 ;;                 # "AT&TFORM"
        fb2)            [[ $h == 3c3f786d6c* || $h == efbbbf3c3f786d6c* ]] && ok=0 ;;   # XML
        pdf)            [[ "$(head -c 1024 "$1" 2>/dev/null | tr -d '\0')" == *%PDF-* ]] && ok=0 ;;   # its header, anywhere in the first 1 KB
        *)              return 3 ;;
    esac
    (( ok == 0 )) && return 0
    echo "${1##*/} does not start as a .$ext file does (it starts: ${h:0:16})"; return 1
}

# ---- the apps ----
arr_gate() { # arr_gate KIND FILE — Sonarr, Radarr (video) or Lidarr (audio)
    local kind=$1 f=$2 why rc
    [[ -f "$f" ]] || unchecked "$f" "no such file"
    if [[ $kind == video ]]; then why=$(video_ok "$f"); rc=$?
    else why=$(magic_ok "$f"); rc=$?; (( rc == 3 )) && why="no check for .${f##*.} files"; fi
    case $rc in 0) ;; 1) refuse "$f" "$why" ;; *) unchecked "$f" "$why" ;; esac
    scan_download "$(release_of "$f")"
}
books_gate() { # books_gate FOLDER — LazyLibrarian: every file it could take checked, then the folder scanned
    local p=$1 f why rc
    [[ -e "$p" ]] || unchecked "$p" "no such file or folder"
    while IFS= read -r -d '' f; do
        why=$(magic_ok "$f"); rc=$?
        (( rc == 1 )) && refuse "$f" "$why"
    done < <(find "$p" -type f -print0 2>/dev/null)
    # a refusal above needs no ClamAV; a scan does, and LazyLibrarian cannot
    # try one again: it waits here for ClamAV rather than lose the download
    clamd_ready "$LL_READY_WAIT" \
        || unchecked "$p" "ClamAV did not answer for ${LL_READY_WAIT}s ($SOCK) — LazyLibrarian moves the download to .fail and searches for another release"
    scan_download "$p"
}

check() { # check KIND — what the gate needs in this app, as this app's user; rc 0 with one line, else why
    local kind=${1:-} v
    [[ -S "$SOCK" ]] || { echo "no ClamAV socket at $SOCK — is ClamAV running?"; return 1; }
    v=$(clamd zVERSION) || { echo "ClamAV does not answer at $SOCK (as $(id -un 2>/dev/null || id -u))"; return 1; }
    if [[ -e "$LOG" ]]; then   # the file, once one app made it: every app appends to the same one
        [[ -w "$LOG" ]] || { echo "$LOG is not writable by $(id -un 2>/dev/null || id -u): its refusals would go unrecorded"; return 1; }
    else
        [[ -w "${LOG%/*}" ]] || { echo "${LOG%/*} is not writable by $(id -un 2>/dev/null || id -u): its refusals would go unrecorded"; return 1; }
    fi
    case $kind in
        video) ffprobe_bin >/dev/null || { echo "no ffprobe in this app's image: videos cannot be checked"; return 1; } ;;
        audio|books) command -v od >/dev/null || { echo "no od in this app's image: files cannot be checked"; return 1; } ;;
        *) echo "usage: $0 --check video|audio|books"; return 1 ;;
    esac
    echo "ok: $v"
}

# An arr's variables, as they arrive. Sonarr, Radarr and Lidarr build them in
# a .NET StringDictionary, which lowercases every name: on Linux the script
# sees radarr_sourcepath, never the Radarr_SourcePath their code writes
# (ScriptImportDecider in each). Read that way first, so an arr's import was
# taken for LazyLibrarian's (two arguments) and its destination checked — "no
# such file", every import waiting (the test box, Dec 2026). The documented
# spelling is read too.
arr_var() { # arr_var APP NAME -> its value ("" when unset)
    local lc="${1,,}_${2,,}" mc="${1}_${2}"
    printf '%s' "${!lc:-${!mc:-}}"
}

main() {
    local src
    if [[ "${1:-}" == --check ]]; then check "${2:-}"; exit; fi
    if src=$(arr_var Sonarr SourcePath); [[ -n "$src" ]]; then APP=$(arr_var Sonarr InstanceName); APP=${APP:-Sonarr}; arr_gate video "$src"
    elif src=$(arr_var Radarr SourcePath); [[ -n "$src" ]]; then APP=$(arr_var Radarr InstanceName); APP=${APP:-Radarr}; arr_gate video "$src"
    elif src=$(arr_var Lidarr SourcePath); [[ -n "$src" ]]; then APP=$(arr_var Lidarr InstanceName); APP=${APP:-Lidarr}; PASS_CODE=3; arr_gate audio "$src"
    elif [[ "${1:-}" == test ]]; then check books; exit   # LazyLibrarian's test button: what --check books proves
    elif [[ $# -ge 2 ]]; then APP=LazyLibrarian; books_gate "$2"
    else echo "mediastack import gate: called with nothing to check (see the top of $0)"; exit "$UNCHECKED"
    fi
    passed
    # Sonarr and Radarr read this line (Lidarr its exit code): they file it themselves, a hardlink as before
    (( PASS_CODE == 0 )) && [[ $APP != LazyLibrarian ]] && echo "[MoveStatus] DeferMove"
    exit "$PASS_CODE"
}
main "$@"
