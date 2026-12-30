#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-import-gate.sh — the import gate (services/clamav):
#   * the gate itself, run as the apps run it (ClamAV's socket and ffprobe
#     are stubs on PATH): what a download is (its folder below the client's
#     category, or the file alone), a video read by ffprobe, the first bytes
#     of audio and books, ClamAV over the download, each app's exit codes
#     (Sonarr and Radarr DeferMove, Lidarr 3, refused 1, not checked 4 —
#     never Lidarr's 2), a season pack scanned once, its log, its --check
#   * its category folders: every one the stack makes
#   * clamd.conf's hash on the fragment: a changed file recreates it
#   * the overlay: the gate and ClamAV's folder in the apps that import
#     downloads, only while ClamAV is on
#   * wire clamav: proven inside the app before it is switched on; an arr's
#     Import Using Script and LazyLibrarian's preprocessor set and read back,
#     a script of yours never replaced or cleared; off again when ClamAV is
#   * doctor: its signatures' age, each app on the gate, what it refused
#   * provision: run/ the image user's, log/ the media group's
# Sources the real entrypoint (minus its last line, main "$@"); docker, the
# apps' APIs and ClamAV are stubs — no network.
#
#   scripts/test-import-gate.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status


GATE=$PWD/services/clamav/gate/import-gate.sh

# ---- the gate, as an app runs it ----
# ClamAV's socket: a stub nc on PATH. CLAMD: ok | found | down | error; each call logged
mkdir -p "$T/bin" "$T/share/run" "$T/share/log" "$T/dl/tv" "$T/dl/books" "$T/stamps"
cat > "$T/bin/nc" <<'EOF'
#!/bin/bash
cmd=$(tr -d '\0'); echo "$cmd" >> "$CALLS"
[[ -n "${CLAMD_UP_FILE:-}" && -e "$CLAMD_UP_FILE" ]] && CLAMD=ok   # ClamAV back (a restart over)
[[ $CLAMD != down ]] || { echo "nc: unix connect failed: No such file or directory" >&2; exit 1; }
case $cmd in
    zVERSION) printf 'ClamAV 1.5.1/27840/Tue Dec  1 07:54:01 2026\0' ;;
    zSCAN\ *) p=${cmd#zSCAN }
        case $CLAMD in
            ok)    printf '%s: OK\0' "$p" ;;
            found) printf '%s/setup.exe: Win.Trojan.Agent-1 FOUND\0' "$p" ;;
            error) printf '%s/x: Access denied. ERROR\0' "$p" ;;
        esac ;;
esac
EOF
# ffprobe: FFPROBE video | audio | cover (an audio file's picture) | bad
cat > "$T/bin/ffprobe" <<'EOF'
#!/bin/bash
case $FFPROBE in
    video) printf 'video,0\naudio,0\nsubtitle,0\n' ;;
    audio) printf 'audio,0\n' ;;
    cover) printf 'audio,0\nvideo,1\n' ;;
    bad)   echo "$5: Invalid data found when processing input" >&2; exit 1 ;;
esac
EOF
chmod +x "$T/bin/nc" "$T/bin/ffprobe"
# an app's image without ffprobe: the tools the gate uses, nothing else
mkdir -p "$T/nofp"; ln -s "$T/bin/nc" "$T/nofp/nc"
for c in bash env tr sed cat od head find sort sha256sum cut date mkdir id tail; do ln -s "$(command -v "$c")" "$T/nofp/$c"; done
export CALLS=$T/calls CLAMD=ok FFPROBE=video
export MEDIASTACK_GATE_SHARE=$T/share MEDIASTACK_GATE_DL_ROOT=$T/dl MEDIASTACK_GATE_STAMPS=$T/stamps
gate() { # gate ENV... -- ARGS -> "rc|its output, one line"; the stubs first on PATH, no app's variables but the ones given
    local e=() o rc
    while [[ $1 != -- ]]; do e+=("$1"); shift; done; shift
    o=$(env -u Sonarr_SourcePath -u Radarr_SourcePath -u Lidarr_SourcePath -u sonarr_sourcepath -u radarr_sourcepath -u lidarr_sourcepath \
        PATH="$T/bin:$PATH" "${e[@]}" "$GATE" "$@" 2>&1); rc=$?
    printf '%s|%s' "$rc" "$(tr '\n' ' ' <<<"$o" | sed 's/ $//')"
}
hexfile() { printf '%b' "$2" > "$1"; head -c 200 /dev/zero >> "$1"; }   # hexfile PATH BYTES — a file starting with BYTES

mkdir -p "$T/dl/tv/Show.S01" "$T/dl/Movie.2020"
: > "$T/dl/tv/Show.S01/e1.mkv"; : > "$T/dl/tv/Show.S01/e2.mkv"; : > "$T/dl/tv/single.mkv"; : > "$T/dl/Movie.2020/m.mkv"

# what a download is
o=$(gate Sonarr_SourcePath="$T/dl/tv/Show.S01/e1.mkv" -- "$T/dl/tv/Show.S01/e1.mkv" "/data/media/tv/x.mkv")
[[ "$o" == "0|[MoveStatus] DeferMove" ]] && [[ "$(tail -1 "$CALLS")" == "zSCAN $T/dl/tv/Show.S01" ]] \
    || fail_ "Sonarr, checked: DeferMove (it hardlinks itself), its folder below the category scanned: $o / $(tail -1 "$CALLS")"; pass
gate Radarr_SourcePath="$T/dl/tv/single.mkv" -- x y >/dev/null
[[ "$(tail -1 "$CALLS")" == "zSCAN $T/dl/tv/single.mkv" ]] || fail_ "a file alone in a category folder: the file alone, not the category's other downloads: $(tail -1 "$CALLS")"; pass
gate Radarr_SourcePath="$T/dl/Movie.2020/m.mkv" -- x y >/dev/null
[[ "$(tail -1 "$CALLS")" == "zSCAN $T/dl/Movie.2020" ]] || fail_ "no category folder (Deluge, Transmission): the download's own folder: $(tail -1 "$CALLS")"; pass
mkdir -p "$T/elsewhere"; : > "$T/elsewhere/h.mkv"
gate Radarr_SourcePath="$T/elsewhere/h.mkv" -- x y >/dev/null
[[ "$(tail -1 "$CALLS")" == "zSCAN $T/elsewhere/h.mkv" ]] || fail_ "outside the client's folder (imported by hand): the file alone: $(tail -1 "$CALLS")"; pass

# a season pack: scanned once, again when it changes
n0=$(grep -c zSCAN "$CALLS")
gate Sonarr_SourcePath="$T/dl/tv/Show.S01/e2.mkv" -- x y >/dev/null
[[ "$(grep -c zSCAN "$CALLS")" == "$n0" ]] || fail_ "the pack's second episode: its folder not scanned again"; pass
echo extra > "$T/dl/tv/Show.S01/new.nfo"
gate Sonarr_SourcePath="$T/dl/tv/Show.S01/e2.mkv" -- x y >/dev/null
[[ "$(grep -c zSCAN "$CALLS")" == $((n0 + 1)) ]] || fail_ "the pack changed: scanned again"; pass

# refused, not checked: the exit codes, the log
rm -rf "$T/stamps"; : > "$T/share/log/refused.tsv"
o=$(CLAMD=found gate Sonarr_SourcePath="$T/dl/tv/Show.S01/e1.mkv" Sonarr_InstanceName="Sonarr (Anime)" -- x y)
[[ "$o" == "1|mediastack import gate: refused $T/dl/tv/Show.S01 — ClamAV found: setup.exe: Win.Trojan.Agent-1" ]] \
    && [[ "$(cut -f2-5 "$T/share/log/refused.tsv")" == "Sonarr (Anime)"$'\t'"refused"$'\t'"$T/dl/tv/Show.S01"$'\t'"ClamAV found: setup.exe: Win.Trojan.Agent-1" ]] \
    && [[ "$(cut -f1 "$T/share/log/refused.tsv")" =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] \
    || fail_ "ClamAV found something: refused (1), no DeferMove, logged with the app's name: $o / $(cat "$T/share/log/refused.tsv")"; pass
[[ ! -e "$T/stamps" ]] || [[ -z "$(ls "$T/stamps")" ]] || fail_ "a refused download is not remembered as clean"; pass
o=$(CLAMD=down gate Radarr_SourcePath="$T/dl/Movie.2020/m.mkv" -- x y)
[[ "$o" == "4|mediastack import gate: NOT checked $T/dl/Movie.2020 — ClamAV did not answer ($T/share/run/clamd.sock)" ]] || fail_ "ClamAV down: not checked (4), the download waits: $o"; pass
o=$(CLAMD=error gate Radarr_SourcePath="$T/dl/Movie.2020/m.mkv" -- x y)
[[ "$o" == "4|"*"Access denied. ERROR"* ]] || fail_ "a file ClamAV cannot read: not checked, its words: $o"; pass
o=$(FFPROBE=bad gate Sonarr_SourcePath="$T/dl/tv/single.mkv" -- x y)
[[ "$o" == "1|mediastack import gate: refused $T/dl/tv/single.mkv — ffprobe cannot read it as media: "*"Invalid data"* ]] || fail_ "not a video (a program named .mkv): refused: $o"; pass
o=$(FFPROBE=cover gate Sonarr_SourcePath="$T/dl/tv/single.mkv" -- x y)
[[ "$o" == "1|"*"no video stream in it"* ]] || fail_ "an audio file with a cover picture named .mkv: refused (its picture is no video): $o"; pass
o=$(gate PATH="$T/nofp" Sonarr_SourcePath="$T/dl/tv/single.mkv" -- x y)
[[ "$o" == "4|"*"no ffprobe in this app's image"* ]] || fail_ "no ffprobe: not checked, never passed: $o"; pass
o=$(gate Sonarr_SourcePath="$T/dl/tv/gone.mkv" -- x y)
[[ "$o" == "4|"*"no such file"* ]] || fail_ "no such file: not checked: $o"; pass
o=$(gate -- )
[[ "$o" == "4|"* ]] || fail_ "called with nothing: not checked: $o"; pass
[[ "$(grep -c . "$T/share/log/refused.tsv")" == 7 && "$(grep -c $'\tunchecked\t' "$T/share/log/refused.tsv")" == 4 ]] \
    && ! grep -q ' $' "$T/share/log/refused.tsv" \
    || fail_ "every refusal and every download not checked is in the log: $(cat -A "$T/share/log/refused.tsv")"; pass

# Lidarr: its own exit codes — 3 lets it move the file; never 2 (copied, rename it)
mkdir -p "$T/dl/music/Album"; hexfile "$T/dl/music/Album/01.flac" 'fLaC'; hexfile "$T/dl/music/Album/02.mp3" 'MZ\x90\x00'
o=$(gate Lidarr_SourcePath="$T/dl/music/Album/01.flac" -- x y)
[[ "$o" == "3|" ]] || fail_ "Lidarr, checked: 3 (Lidarr moves it), no line for it: $o"; pass
o=$(gate Lidarr_SourcePath="$T/dl/music/Album/02.mp3" -- x y)
[[ "$o" == "1|mediastack import gate: refused $T/dl/music/Album/02.mp3 — 02.mp3 does not start as a .mp3 file does (it starts: 4d5a900000000000)" ]] \
    || fail_ "a program named .mp3: refused: $o"; pass
o=$(CLAMD=down gate MEDIASTACK_GATE_STAMPS="$T/stamps-none" Lidarr_SourcePath="$T/dl/music/Album/01.flac" -- x y)
[[ "$o" == "4|"* ]] || fail_ "Lidarr, not checked: 4 — never 2, which it reads as copied: $o"; pass
grep -E 'exit "?\$?\{?2\b|PASS_CODE=2|UNCHECKED=2|REFUSED=2' "$GATE" >/dev/null && fail_ "the gate never exits 2 (Lidarr: copied, rename it)"; pass

# the first bytes of each type
mkdir -p "$T/m"; ok_=0
while read -r name bytes; do
    hexfile "$T/m/$name" "$bytes"
    o=$(PATH="$T/bin:$PATH" bash -c 'source <(sed "\$d" "$1"); magic_ok "$2"' _ "$GATE" "$T/m/$name") || fail_ "$name: its own type's first bytes pass: $o"
    ok_=$((ok_ + 1))
done <<'EOF'
a.mp3 ID3\x04
b.mp3 \xff\xfb\x90
c.m4b \x00\x00\x00\x20ftypM4B
d.flac fLaC
e.opus OggS
f.wav RIFF\x00\x00\x00\x00WAVE
g.aiff FORM\x00\x00\x00\x00AIFF
h.wma \x30\x26\xb2\x75\x8e\x66\xcf\x11
i.epub PK\x03\x04
j.cbr Rar!\x1a\x07
k.cb7 7z\xbc\xaf\x27\x1c
l.djvu AT&TFORM
m.fb2 <?xml
n.pdf %PDF-1.7
EOF
printf '%060d' 0 | tr 0 x > "$T/m/o.mobi"; printf 'BOOKMOBI' >> "$T/m/o.mobi"
PATH="$T/bin:$PATH" bash -c 'source <(sed "\$d" "$1"); magic_ok "$2"' _ "$GATE" "$T/m/o.mobi" || fail_ ".mobi: BOOKMOBI at 60"; pass
(( ok_ == 14 )) && pass
for f in x.epub x.pdf x.mobi x.m4b x.flac; do
    hexfile "$T/m/$f" 'MZ\x90\x00'
    PATH="$T/bin:$PATH" bash -c 'source <(sed "\$d" "$1"); magic_ok "$2"' _ "$GATE" "$T/m/$f" >/dev/null && fail_ "$f that is a program: refused"; pass
done
: > "$T/m/cover.jpg"
PATH="$T/bin:$PATH" bash -c 'source <(sed "\$d" "$1"); magic_ok "$2"' _ "$GATE" "$T/m/cover.jpg" >/dev/null; [[ $? == 3 ]] || fail_ "a type it does not know: 3, its caller decides"; pass

# LazyLibrarian: TYPE FOLDER — every file it could take checked, then the folder scanned
mkdir -p "$T/dl/books/Author - Title" "$T/dl/books/Fake"
hexfile "$T/dl/books/Author - Title/t.epub" 'PK\x03\x04'; : > "$T/dl/books/Author - Title/cover.jpg"
hexfile "$T/dl/books/Fake/t.epub" 'MZ\x90\x00'
o=$(gate -- ebook "$T/dl/books/Author - Title" "An Author" "A Title")
[[ "$o" == "0|" && "$(tail -1 "$CALLS")" == "zSCAN $T/dl/books/Author - Title" ]] || fail_ "LazyLibrarian, checked: 0, no line, the folder scanned: $o"; pass
o=$(gate -- ebook "$T/dl/books/Fake")
[[ "$o" == "1|"*"t.epub does not start as a .epub file does"* ]] && [[ "$(tail -1 "$T/share/log/refused.tsv" | cut -f2)" == LazyLibrarian ]] \
    || fail_ "LazyLibrarian, a program named .epub: refused: $o"; pass
o=$(CLAMD=found gate MEDIASTACK_GATE_STAMPS="$T/stamps-none" -- audiobook "$T/dl/books/Author - Title")
[[ "$o" == "1|"*"ClamAV found"* ]] || fail_ "LazyLibrarian, ClamAV found something: refused: $o"; pass

# --check: wire's and doctor's proof inside the app
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/share/run/clamd.sock"
o=$(gate -- --check video); [[ "$o" == "0|ok: ClamAV 1.5.1/27840/Tue Dec  1 07:54:01 2026" ]] || fail_ "--check video: ClamAV, its log, ffprobe: $o"; pass
# LazyLibrarian cannot try a download again (a non-zero exit: moved to .fail,
# the book searched again): it waits for ClamAV first; the arrs retry, and do not
o=$(CLAMD=down gate MEDIASTACK_GATE_STAMPS="$T/stamps-none" MEDIASTACK_GATE_LL_WAIT=0 -- ebook "$T/dl/books/Fake")
[[ "$o" == "1|"*"t.epub does not start as a .epub file does"* ]] || fail_ "LazyLibrarian, ClamAV down, not what it claims: refused at once (no ClamAV needed): $o"; pass
: > "$CALLS"; t0=$SECONDS
o=$(CLAMD=down gate MEDIASTACK_GATE_STAMPS="$T/stamps-none" MEDIASTACK_GATE_LL_WAIT=2 MEDIASTACK_GATE_LL_POLL=1 -- ebook "$T/dl/books/Author - Title")
[[ "$o" == "4|mediastack import gate: NOT checked $T/dl/books/Author - Title — ClamAV did not answer for 2s"*".fail"* ]] && (( SECONDS - t0 >= 2 )) \
    && (( $(grep -c zVERSION "$CALLS") >= 2 )) && ! grep -q zSCAN "$CALLS" \
    || fail_ "LazyLibrarian, ClamAV down: asked again until its limit, then not checked, saying what LazyLibrarian does: $o ($((SECONDS - t0))s, $(paste -sd, "$CALLS"))"; pass
rm -f "$T/up"; ( sleep 2; touch "$T/up" ) &
o=$(CLAMD=down CLAMD_UP_FILE="$T/up" gate MEDIASTACK_GATE_STAMPS="$T/stamps-none" MEDIASTACK_GATE_LL_WAIT=20 MEDIASTACK_GATE_LL_POLL=1 -- ebook "$T/dl/books/Author - Title")
wait
[[ "$o" == "0|" ]] || fail_ "LazyLibrarian, ClamAV back within the limit: checked, imported: $o"; pass
t0=$SECONDS
o=$(CLAMD=down gate MEDIASTACK_GATE_LL_WAIT=20 MEDIASTACK_GATE_LL_POLL=1 Radarr_SourcePath="$T/dl/Movie.2020/m.mkv" -- x y)
[[ "$o" == "4|"* ]] && (( SECONDS - t0 < 2 )) || fail_ "an arr, ClamAV down: not checked at once — it tries again itself: $o ($((SECONDS - t0))s)"; pass
o=$(gate -- test ""); [[ "$o" == "0|ok: ClamAV "* ]] || fail_ "LazyLibrarian's test button (test \"\"): the books check, never a scan of nothing: $o"; pass
o=$(gate PATH="$T/nofp" -- --check video); [[ "$o" == "1|no ffprobe in this app's image"* ]] || fail_ "--check video without ffprobe: refused: $o"; pass
o=$(gate PATH="$T/nofp" -- --check books); [[ "$o" == "0|ok: "* ]] || fail_ "--check books: no ffprobe needed: $o"; pass
o=$(CLAMD=down gate -- --check audio); [[ "$o" == "1|ClamAV does not answer"* ]] || fail_ "--check, ClamAV down: $o"; pass
: > "$T/share/log/refused.tsv"; chmod 444 "$T/share/log/refused.tsv"; o=$(gate -- --check audio); chmod 644 "$T/share/log/refused.tsv"
[[ $EUID == 0 || "$o" == "1|$T/share/log/refused.tsv is not writable"* ]] || fail_ "--check: a log file it cannot append to (another app made it 644) is a failure: $o"; pass
rm -f "$T/share/log/refused.tsv"
o=$(gate Sonarr_SourcePath="$T/dl/tv/single.mkv" FFPROBE=bad -- x y); [[ "$(stat -c %a "$T/share/log/refused.tsv")" == 660 ]] || fail_ "a log the gate makes is the group's to append to (umask 007): $(stat -c %a "$T/share/log/refused.tsv")"; pass
: > "$T/share/log/refused.tsv"; chmod 444 "$T/share/log/refused.tsv"; o=$(FFPROBE=bad gate Sonarr_SourcePath="$T/dl/tv/single.mkv" -- x y); chmod 644 "$T/share/log/refused.tsv"
[[ "$o" == "1|mediastack import gate: refused"* && "$o" != *"Permission denied"* ]] || fail_ "a log it cannot write changes no verdict, and adds no shell error to the app's log: $o"; pass
rm -f "$T/share/log/refused.tsv"; rm -f "$T/share/log/refused.tsv"; chmod 555 "$T/share/log"; o=$(gate -- --check audio); chmod 755 "$T/share/log"
[[ $EUID == 0 || "$o" == "1|"*"is not writable"* ]] || fail_ "--check: a log it cannot write is a failure (refusals would go unrecorded): $o"; pass
rm -f "$T/share/run/clamd.sock"; o=$(gate -- --check audio); [[ "$o" == "1|no ClamAV socket"* ]] || fail_ "--check, no socket: $o"; pass

# ---- its category folders: every one the stack makes ----
cats=" $(sed -n 's/^CATEGORIES="\(.*\)"$/\1/p' "$GATE") "
for c in $(grep -ho 'mediastack.category: "[^"]*"' services/*/compose.yml | cut -d'"' -f2) prowlarr \
         $(sed -n 's/.*for sub in \(.*\); do sudo mkdir -p "\$droot\/torrent\/\$sub".*/\1/p' mediastack.sh); do
    [[ "$cats" == *" $c "* ]] || fail_ "the gate's CATEGORIES lacks '$c' (a category folder the stack makes): a download there would be scanned with its neighbours"; pass
done

# ---- clamd.conf's hash on the fragment ----
want=$(sha256sum services/clamav/clamd.conf | cut -c1-16)
grep -q "mediastack.clamd-conf: \"$want\"" services/clamav/compose.yml || fail_ "services/clamav/compose.yml's mediastack.clamd-conf must be $want (clamd.conf's sha256, first 16): a changed file must recreate it"; pass
grep -qx 'EnableShutdownCommand no' services/clamav/clamd.conf && ! grep -q '^TCPSocket' services/clamav/clamd.conf \
    && grep -qx 'LocalSocket /run/clamav/clamd.sock' services/clamav/clamd.conf || fail_ "clamd: its socket only, no TCP, no SHUTDOWN"; pass

# its health check: clamd answers, and runs the signatures it holds (a reload asked when not)
hc=$(sed -n 's/^      test: \["CMD-SHELL", "\(.*\)"\]$/\1/p' services/clamav/compose.yml | sed 's/\$\$/$/g; s/\\"/"/g')
[[ -n "$hc" ]] || fail_ "ClamAV's health check is a shell line"; pass
mkdir -p "$T/hc"
printf '%s\n' '#!/bin/sh' 'case "$1" in' '    --ping) [ "$PING" = ok ] ;;' '    --version) echo "ClamAV 1.5.5/$LOADED/Sat Nov 28 22:25:42 2026" ;;' \
    '    --reload) echo reload >> "$RELOADS"; echo RELOADING ;;' 'esac' > "$T/hc/clamdscan"
printf '%s\n' '#!/bin/sh' '[ -n "$DISK" ] && printf "File: x\nVersion: %s\n" "$DISK"' 'exit 0' > "$T/hc/sigtool"
chmod +x "$T/hc/clamdscan" "$T/hc/sigtool"
hcrun() { ( export PING=$1 LOADED=$2 DISK=$3 RELOADS=$T/hc/reloads; : > "$RELOADS"; PATH="$T/hc:$PATH" sh -c "$hc"; echo "rc=$?|$(grep -c . "$RELOADS")" ); }
[[ "$(hcrun ok 28199 28199)" == "rc=0|0" ]] || fail_ "health: current signatures, no reload: $(hcrun ok 28199 28199)"; pass
[[ "$(hcrun ok 28196 28199)" == "rc=0|1" ]] || fail_ "health: older signatures loaded than on disk: healthy, a reload asked: $(hcrun ok 28196 28199)"; pass
[[ "$(hcrun ok 28196 "")" == "rc=0|0" ]] || fail_ "health: the disk's version unreadable: no reload, still healthy: $(hcrun ok 28196 '')"; pass
[[ "$(hcrun no 28196 28199)" == "rc=1|0" ]] || fail_ "health: no answer: unhealthy, nothing asked: $(hcrun no 28196 28199)"; pass

# ---- the overlay ----
o=$(clamav_overlay_volumes sonarr sonarr ",gluetun,sonarr,clamav,")
[[ "$o" == $'    volumes:\n      - ./services/clamav/gate:/mediastack/gate:ro\n      - ${CONFIG_ROOT}/clamav:/mediastack/clamav' ]] || fail_ "an arr, ClamAV on: the gate's folder read-only, ClamAV's folder: $o"; pass
[[ -n "$(clamav_overlay_volumes lazylibrarian "" ",lazylibrarian,clamav,")" ]] || fail_ "LazyLibrarian, ClamAV on: mounted"; pass
[[ -z "$(clamav_overlay_volumes sonarr sonarr ",sonarr,")" ]] || fail_ "ClamAV off: nothing"; pass
[[ -z "$(clamav_overlay_volumes jellyfin "" ",jellyfin,clamav,")" ]] || fail_ "an app that imports nothing: nothing"; pass
[[ -z "$(clamav_overlay_volumes radarr radarr ",clamav,")" ]] || fail_ "an arr not enabled: nothing"; pass
grep -q 'c=$(clamav_overlay_volumes "$s"' services/gluetun/vpn.sh || fail_ "vpn_gen writes them into each toggle's stanza (one stanza a service: YAML has no second key)"; pass
[[ -d services/clamav/gate && -x services/clamav/gate/import-gate.sh ]] || fail_ "the gate is executable, in a folder mounted whole (a file mount keeps the old one after a pull)"; pass

# ---- wire clamav ----
LOCAL_DIR=$T/local; STATE_DIR=$LOCAL_DIR/state; ENV_FILE=$T/.env; mkdir -p "$STATE_DIR"
printf 'COMPOSE_PROFILES=sonarr,lidarr,lazylibrarian,clamav\nSONARR_UID=13001\nLIDARR_UID=13003\nLAZYLIBRARIAN_UID=13028\nMEDIA_GROUP_GID=13000\nCONFIG_ROOT=%s\n' "$T/cfg" > "$ENV_FILE"
info() { echo ":: $*"; }; ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; hr() { :; }
wfail() { WIRE_FAILS=$((WIRE_FAILS + 1)); echo "FAIL $*"; }
arr_instances() { echo sonarr; echo lidarr; }
svc_label() { case "$1:$2" in sonarr:mediastack.arrtype) echo sonarr ;; lidarr:mediastack.arrtype) echo lidarr ;; esac; }
svc_cname() { echo "mediastack-$1"; }; arr_key() { echo K; }; arr_url() { echo "http://$1"; }; arr_apiver() { echo v3; }
wire_gate() { :; }; RUNNING="sonarr lidarr lazylibrarian clamav"
c_state() { [[ " $RUNNING " == *" ${1#mediastack-} "* ]] && echo running || echo exited; }
CHECK=ok
sudo() { # docker exec: the gate's --check (as whom, logged) and clamdscan
    [[ "$1 $2" == "docker exec" ]] || return 0
    if [[ "$*" == *"clamdscan --ping"* ]]; then [[ $CHECK != clamd-down ]]; return; fi
    echo "$*" >> "$T/execs"
    [[ $CHECK == ok ]] && { echo "ok: ClamAV 1.5.1/27840/Tue Dec  1 07:54:01 2026"; return 0; }
    echo "no ClamAV socket at /mediastack/clamav/run/clamd.sock — is ClamAV running?"; return 1
}
# each arr's media management in $T/mm-<svc> (useScriptImport, scriptImportPath); KEEP=no: it answers and keeps nothing
KEEP=yes
api() {
    local s=${2#http://}; s=${s%%/*}
    echo "$1 $s" >> "$T/apicalls"
    case $1 in
        GET) cat "$T/mm-$s" ;;
        PUT) echo "$4" > "$T/put-$s"; [[ $KEEP == yes ]] && echo "$4" > "$T/mm-$s"; echo '{}' ;;
    esac
}
mm() { echo "{\"id\":1,\"recycleBin\":\"/data/r\",\"useScriptImport\":$2,\"scriptImportPath\":\"$3\"}" > "$T/mm-$1"; }
# LazyLibrarian's config.ini, as ll_ini_get reads it and ll_settings_write writes it
ll_ini_get() { [[ "$1 $2" == "$LL_GATE_SECTION $LL_GATE_KEY" ]] && cat "$T/ll-pre" 2>/dev/null; return 0; }
ll_settings_write() { local v; cp "$1" "$T/ll-spec"; v=$(cut -f3 "$1"); if [[ -n $v ]]; then echo "$v" > "$T/ll-pre"; else rm -f "$T/ll-pre"; fi; }
w() { # w -> "fails=N"; output in $T/out
    ( WIRE_FAILS=0; WIRE_DRY=${DRY:-0}; wire_run clamav > "$T/out" 2>&1; echo "fails=$WIRE_FAILS" )   # its setup and every pair it is in (lib/wire.sh)
}
reset() { rm -f "$T"/put-* "$T/execs" "$T/apicalls" "$T/ll-spec" "$T/ll-pre"; mm sonarr false ""; mm lidarr false ""; }

reset
[[ "$(w)" == fails=0 ]] || fail_ "on: no failure: $(cat "$T/out")"; pass
[[ "$(jq -c '[.useScriptImport, .scriptImportPath, .recycleBin]' "$T/put-sonarr")" == '[true,"/mediastack/gate/import-gate.sh","/data/r"]' ]] \
    || fail_ "Sonarr: Import Using Script, the gate, the rest of its settings as they were: $(cat "$T/put-sonarr")"; pass
[[ -f "$T/put-lidarr" ]] || fail_ "Lidarr too"; pass
[[ "$(cat "$T/ll-spec")" == "$LL_GATE_SECTION"$'\t'"$LL_GATE_KEY"$'\t'"/mediastack/gate/import-gate.sh" ]] || fail_ "LazyLibrarian: its preprocessor, the gate: $(cat "$T/ll-spec")"; pass
grep -qx "docker exec -u 13001:13000 mediastack-sonarr /mediastack/gate/import-gate.sh --check video" "$T/execs" \
    && grep -qx "docker exec -u 13003:13000 mediastack-lidarr /mediastack/gate/import-gate.sh --check audio" "$T/execs" \
    && grep -qx "docker exec -u 13028:13000 mediastack-lazylibrarian /mediastack/gate/import-gate.sh --check books" "$T/execs" \
    || fail_ "each proven first, inside it, as its own user, for what it imports: $(cat "$T/execs")"; pass
grep -q "OK sonarr: each download checked before it is imported" "$T/out" || fail_ "read back and said: $(cat "$T/out")"; pass
rm -f "$T"/put-*
[[ "$(w)" == fails=0 ]] && ! ls "$T"/put-* >/dev/null 2>&1 || fail_ "a second wire: nothing written"; pass
reset; CHECK=bad
[[ "$(w)" == fails=3 ]] && ! ls "$T"/put-* >/dev/null 2>&1 && [[ ! -f "$T/ll-spec" ]] && grep -q "FAIL sonarr: the gate cannot run in it — no ClamAV socket" "$T/out" \
    || fail_ "the gate cannot run in an app: a failure, never switched on (every import would fail): $(cat "$T/out")"; pass
CHECK=clamd-down; reset
[[ "$(w)" == fails=1 ]] && ! ls "$T"/put-* >/dev/null 2>&1 && grep -q "ClamAV does not answer" "$T/out" || fail_ "ClamAV does not answer: a failure, nothing switched on: $(cat "$T/out")"; pass
CHECK=ok; reset; mm sonarr true "/config/my-script.sh"; echo "/config/mine.py" > "$T/ll-pre"
[[ "$(w)" == fails=2 ]] && [[ ! -f "$T/put-sonarr" && ! -f "$T/ll-spec" ]] && grep -q "imports through a script of yours (/config/my-script.sh)" "$T/out" \
    && grep -q "runs a preprocessor of yours (/config/mine.py)" "$T/out" \
    || fail_ "a script of yours: never replaced — a failure that says its downloads are not checked: $(cat "$T/out")"; pass
reset; KEEP=no
[[ "$(w)" == fails=2 ]] && grep -q "does not import through the gate" "$T/out" || fail_ "answered but not kept: a failure: $(cat "$T/out")"; pass
KEEP=yes; reset; RUNNING="lidarr lazylibrarian clamav"
[[ "$(w)" == fails=1 ]] && grep -q "FAIL sonarr is not running" "$T/out" || fail_ "an arr not running: a failure (its downloads are not checked): $(cat "$T/out")"; pass
RUNNING="sonarr lidarr lazylibrarian clamav"; reset; DRY=1
[[ "$(DRY=1 w)" == fails=0 ]] && ! ls "$T"/put-* >/dev/null 2>&1 && [[ ! -f "$T/ll-spec" ]] && [[ "$(grep -c 'would:' "$T/out")" == 3 ]] \
    || fail_ "dry run: each change said, nothing written: $(cat "$T/out")"; pass
DRY=0
# off: ours taken back, yours untouched
printf 'COMPOSE_PROFILES=sonarr,lidarr,lazylibrarian\nCONFIG_ROOT=%s\n' "$T/cfg" > "$ENV_FILE"
reset; mm sonarr true /mediastack/gate/import-gate.sh; mm lidarr true /config/mine.sh; echo /mediastack/gate/import-gate.sh > "$T/ll-pre"
[[ "$(w)" == fails=0 ]] || fail_ "off: no failure: $(cat "$T/out")"; pass
[[ "$(jq -c '[.useScriptImport, .scriptImportPath]' "$T/put-sonarr")" == '[false,""]' && ! -f "$T/put-lidarr" ]] \
    || fail_ "ClamAV off: ours switched off, a script of yours untouched"; pass
[[ "$(cut -f3 "$T/ll-spec")" == "" && ! -f "$T/ll-pre" ]] || fail_ "ClamAV off: LazyLibrarian's preprocessor ours, cleared"; pass
[[ ! -f "$T/execs" ]] || fail_ "off: nothing run inside the apps"; pass
reset; RUNNING=lidarr
[[ "$(w)" == fails=0 && ! -f "$T/put-sonarr" ]] || fail_ "off, an app not running: left (it cannot be read)"; pass
RUNNING="sonarr lidarr lazylibrarian clamav"

# ---- doctor ----
printf 'COMPOSE_PROFILES=sonarr,lidarr,lazylibrarian,clamav\nSONARR_UID=13001\nLIDARR_UID=13003\nLAZYLIBRARIAN_UID=13028\nMEDIA_GROUP_GID=13000\nCONFIG_ROOT=%s\n' "$T/cfg" > "$ENV_FILE"
mkdir -p "$T/cfg/clamav/log"
d() { ( D_FAILS=0; D_FAIL_LINES=(); d_fail() { D_FAILS=$((D_FAILS + 1)); echo "DFAIL $1"; }; clamav_doctor > "$T/out" 2>&1; echo "dfails=$D_FAILS" ); }
SIGS="ClamAV 1.5.1/27840/$(date -d '1 day ago' '+%a %b %e %H:%M:%S %Y')"
sudo() {
    case "$*" in
        *"clamdscan --ping"*) return 0 ;;
        *"clamdscan --version"*) echo "$SIGS" ;;
        *"--check"*) echo "ok: x" ;;
        awk*) shift; awk "$@" ;;
        sh*) shift; sh "$@" ;;
    esac
}
mm sonarr true /mediastack/gate/import-gate.sh; mm lidarr true /mediastack/gate/import-gate.sh; echo /mediastack/gate/import-gate.sh > "$T/ll-pre"
: > "$T/cfg/clamav/log/refused.tsv"
[[ "$(d)" == dfails=0 ]] && grep -q "signatures 1 day(s) old" "$T/out" && [[ "$(grep -c 'each download checked' "$T/out")" == 3 ]] || fail_ "all well: $(cat "$T/out")"; pass
SIGS="ClamAV 1.5.1/27000/$(date -d '9 days ago' '+%a %b %e %H:%M:%S %Y')"
[[ "$(d)" == dfails=1 ]] && grep -q "DFAIL clamav: its signatures are 9 days old" "$T/out" || fail_ "old signatures: a problem: $(cat "$T/out")"; pass
SIGS="ClamAV 1.5.1"
[[ "$(d)" == dfails=1 ]] && grep -q "does not say how old" "$T/out" || fail_ "no signatures: a problem: $(cat "$T/out")"; pass
SIGS="ClamAV 1.5.1/27840/$(date '+%a %b %e %H:%M:%S %Y')"; mm lidarr false ""
[[ "$(d)" == dfails=1 ]] && grep -q "DFAIL lidarr: imports without the gate" "$T/out" || fail_ "an app off the gate: a problem: $(cat "$T/out")"; pass
mm lidarr true /mediastack/gate/import-gate.sh
{ printf '%s\tSonarr\trefused\t/data/torrent/tv/Bad\tClamAV found: x.exe: Win.Trojan-1\n' "$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\tRadarr\trefused\t/data/torrent/movies/Old\tolder than a day\n' "$(date -u -d '3 days ago' +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\tLidarr\tunchecked\t/data/torrent/music/A\tClamAV did not answer\n' "$(date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%SZ)"; } > "$T/cfg/clamav/log/refused.tsv"
[[ "$(d)" == dfails=2 ]] && grep -qE "DFAIL import gate: refused 1 download\(s\) in the last day, last [A-Z][a-z]{2} [0-9]{2} [A-Z][a-z]{2} [0-9:]{5} — Sonarr: /data/torrent/tv/Bad \(ClamAV found: x.exe: Win.Trojan-1\)" "$T/out" \
    && grep -q "DFAIL import gate: could not check 1 download(s) in the last day, last .* — Lidarr: /data/torrent/music/A" "$T/out" && ! grep -q Old "$T/out" \
    || fail_ "the last day's refusals and downloads not checked reach ops (doctor's problems), each saying when, older ones not: $(cat "$T/out")"; pass
# an arr trying one import again and again: said once, with when it last tried (the test box, Dec 2026: 40 lines, one film)
for m in 50 40 30 20; do printf '%s\tRadarr\tunchecked\t/data/torrent/movies/Film\tClamAV did not answer\n' "$(date -u -d "$m minutes ago" +%Y-%m-%dT%H:%M:%SZ)"; done > "$T/cfg/clamav/log/refused.tsv"
[[ "$(d)" == dfails=1 ]] && grep -q "DFAIL import gate: could not check 4 download(s) in the last day, last .* — Radarr: /data/torrent/movies/Film (ClamAV did not answer)$" "$T/out" \
    || fail_ "the same download tried 4 times: counted, its path said once: $(cat "$T/out")"; pass
# once the app has had one checked since, the ones before are history: said, not a problem
date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%SZ > "$T/cfg/clamav/log/passed-radarr"
[[ "$(d)" == dfails=0 ]] && grep -q "import gate: Radarr could not check 4 download(s) in the last day, last .* — since checked fine (.*): stale" "$T/out" \
    || fail_ "a later pass by the same app: stale, not a problem: $(cat "$T/out")"; pass
date -u -d '45 minutes ago' +%Y-%m-%dT%H:%M:%SZ > "$T/cfg/clamav/log/passed-radarr"
[[ "$(d)" == dfails=1 ]] || fail_ "a pass older than the last try: still a problem: $(cat "$T/out")"; pass
printf '%s\tSonarr (Anime)\tunchecked\t/data/torrent/tv-anime/A\tno ffprobe\n' "$(date -u -d '5 minutes ago' +%Y-%m-%dT%H:%M:%SZ)" >> "$T/cfg/clamav/log/refused.tsv"
date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%SZ > "$T/cfg/clamav/log/passed-sonarr--anime-"
[[ "$(d)" == dfails=1 ]] && grep -q "Sonarr (Anime) could not check 1 .*stale" "$T/out" && grep -q "DFAIL import gate: could not check 4 .* — Radarr" "$T/out" \
    || fail_ "each app judged by its own pass (an instance name with spaces too): $(cat "$T/out")"; pass
rm -f "$T/cfg/clamav/log/passed-"*
grep -qE '^clamav_doctor\(\)' services/clamav/*.sh && grep -q 'declare -F "${s}_doctor"' <(awk '/^_doctor_apps\(\)/,/^}/' lib/doctor.sh) || fail_ "doctor runs clamav_doctor (found by its name)"; pass
[[ "$(declare -f clamav_virus_scan_connect)" == *clamav_gate_set* ]] && ! declare -F arr_virus_scan_connect >/dev/null && ! declare -F lazylibrarian_virus_scan_connect >/dev/null \
    || fail_ "wire clamav after the arrs and LazyLibrarian (its own code connects them, with their keys — test-relations holds the order)"; pass

# ---- provision ----
o=$( sudo() { echo "$*"; }; clamav_provision )
[[ "$(sed -n 1,3p <<<"$o")" == "install -d -o root -g mediacenter -m 0755 $T/cfg/clamav"$'\n'"install -d -o 100 -g mediacenter -m 0750 $T/cfg/clamav/run"$'\n'"install -d -o root -g mediacenter -m 2770 $T/cfg/clamav/log" ]] \
    || fail_ "provision: its folder not the apps', run/ the image user's (the media group enters), log/ the media group's: $o"; pass
# its log file made group-writable up front, and put right where an app made it 644 (found live 2 Dec 2026)
mkdir -p "$T/pv/clamav/log"; printf 'x\n' > "$T/pv/clamav/log/refused.tsv"; chmod 644 "$T/pv/clamav/log/refused.tsv"
mkdir -p "$T/fakechown"; printf '#!/bin/sh\nexit 0\n' > "$T/fakechown/chown"; chmod +x "$T/fakechown/chown"
o=$( printf 'CONFIG_ROOT=%s\n' "$T/pv" > "$ENV_FILE"; sudo() { if [[ $1 == sh ]]; then shift; PATH="$T/fakechown:$PATH" sh "$@"; fi; }
     clamav_provision; stat -c %a "$T/pv/clamav/log/refused.tsv"; cat "$T/pv/clamav/log/refused.tsv" )
[[ "$o" == $'660\nx' ]] || fail_ "provision: the log 0660, its lines kept: $o"; pass
grep -q '^      mediastack.errors.except: .File tree walk aborted.' services/clamav/compose.yml || fail_ "a scan stopping at its find is routine, not an error line"; pass

# ---- the arrs' variables as Linux delivers them: lowercased ----
# Sonarr, Radarr and Lidarr put them in a .NET StringDictionary, which lowercases each name; the gate read
# only Radarr_SourcePath, took the import for LazyLibrarian's (two arguments) and checked the destination:
# "no such file", every import waiting (the test box, Dec 2026)
o=$(gate MEDIASTACK_GATE_STAMPS="$T/stamps-lc" radarr_sourcepath="$T/dl/Movie.2020/m.mkv" radarr_instancename=Radarr -- "$T/dl/Movie.2020/m.mkv" "/data/media/movies/Movie (2020)/m.mkv")
[[ "$o" == "0|[MoveStatus] DeferMove" && "$(tail -1 "$CALLS")" == "zSCAN $T/dl/Movie.2020" ]] || fail_ "Radarr's lowercased variables: its download checked, not its destination: $o"; pass
o=$(FFPROBE=bad gate sonarr_sourcepath="$T/dl/tv/single.mkv" sonarr_instancename="Sonarr (Anime)" -- "$T/dl/tv/single.mkv" "/data/media/tv-anime/x.mkv")
[[ "${o%%|*}" == 1 && "$(tail -1 "$T/share/log/refused.tsv" | cut -f2)" == "Sonarr (Anime)" ]] || fail_ "Sonarr's lowercased variables: its instance named in the log: $o / $(tail -1 "$T/share/log/refused.tsv")"; pass
mkdir -p "$T/dl/music/Lc"; hexfile "$T/dl/music/Lc/01.flac" '\x66\x4c\x61\x43'
o=$(gate lidarr_sourcepath="$T/dl/music/Lc/01.flac" -- "$T/dl/music/Lc/01.flac" "/data/media/music/x.flac")
[[ "${o%%|*}" == 3 ]] || fail_ "Lidarr's lowercased variables: its own pass code (3): $o"; pass
[[ "$(cat "$T/share/log/passed-radarr" 2>/dev/null)" =~ ^20[0-9-]{8}T[0-9:]{8}Z$ ]] \
    || fail_ "a pass: the app's last pass kept for doctor (log/passed-<app>): $(ls "$T/share/log")"; pass
[[ "$(gate_slug 'Sonarr (Anime)')" == sonarr--anime- ]] && grep -qF 's=${APP,,}' "$GATE" && grep -qF 'passed-${s//[^a-z0-9]/-}' "$GATE" \
    || fail_ "doctor and the gate spell an app's pass file the same"; pass
o=$(gate radarr_sourcepath="$T/dl/Movie.2020/m.mkv" -- "$T/dl/Movie.2020/m.mkv" "/data/media/movies/nowhere/m.mkv")
[[ "$(tail -1 "$T/share/log/refused.tsv" 2>/dev/null | cut -f2)" != LazyLibrarian && "$o" == "0|"* ]] || fail_ "an arr's two arguments are never taken for LazyLibrarian's: $o"; pass

echo "OK import gate: $checks checks"
