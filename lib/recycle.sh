#!/usr/bin/env bash
# lib/recycle.sh — the arrs' recycle bin (on by default). An arr with a recycle
# bin MOVES what it deletes — including the old copy it replaces on an
# upgrade — into it instead of deleting it, and empties it itself after
# RECYCLE_DAYS (the arrs' own housekeeping; 0 = never). mediastack sets it up
# (wire arr: one folder per arr under RECYCLE_ROOT), checks it (doctor), and
# watches the space it takes (nightly, with the manifest: a digest of what
# moved in, a warning when it grows), but NEVER deletes from it on its own:
# freeing space early is the operator's call (recycle empty), and the
# warnings say how. Covers arr-made deletes only — a delete by Jellyfin, a person or another
# tool is gone (the deletion log, lib/audit.sh, still says who).
# Sourced by the entrypoint; relies on lib/common.sh, lib/doctor.sh (d_fail),
# lib/manifest.sh (manifest_root), lib/wire.sh (api, w_would, wfail, oneline),
# services/_arr/arr.sh (arr_*), notify and the render/svc helpers at call time.
#
# Placement rules, all checked before anything is set:
#   * inside DATA_ROOT — every arr already sees DATA_ROOT, so no new mounts
#   * outside DATA_ROOT/media — the library, the manifest and Jellyfin must
#     not see recycled files
#   * on the same filesystem as the media — an arr's recycle is a move;
#     across filesystems it becomes a full copy of every file
# Ownership (as for addresses): wire only changes a recycle bin it set. A
# path set in the arr's own UI is reported and left alone.

RECYCLE_WARN_BIN_PCT=10    # warn when the bin holds more than this % of the media drive
RECYCLE_WARN_FREE_PCT=10   # warn when the media drive has less than this % free
RECYCLE_WARNED=0           # wire prints the on-by-default warning once per run

recycle_on() { [[ "$(env_get RECYCLE_ENABLED)" == true ]]; }

recycle_root() { # the host folder holding one bin per arr
    local r; r=$(env_get RECYCLE_ROOT)
    [[ -n "$r" ]] || r="$(env_get DATA_ROOT)/recycle"
    path_resolve "$(abspath "$r")"
}

recycle_days() { # RECYCLE_DAYS, validated (0 = the arrs never empty it)
    local d; d=$(env_get RECYCLE_DAYS)
    [[ "$d" =~ ^(0|[1-9][0-9]*)$ ]] || { echo "RECYCLE_DAYS='$d' is not a whole number of days (0 = never empty)" >&2; return 1; }
    echo "$d"
}

recycle_check_place() { # recycle_check_place ROOT DATA MEDIA -> rc 1 + the reason when the bin may not live there
    local r="$1" d="$2" m="$3"
    [[ "$r" == "$d/"* ]] || { echo "RECYCLE_ROOT $r is not inside DATA_ROOT ($d) — the arrs cannot see it there"; return 1; }
    [[ "$r" == "$m" || "$r" == "$m/"* ]] && { echo "RECYCLE_ROOT $r is inside the media library ($m) — recycled files would show up as media"; return 1; }
    [[ "$r" =~ [[:space:]] ]] && { echo "RECYCLE_ROOT '$r' contains whitespace"; return 1; }
    return 0
}

recycle_place_problem() { # this install's placement problem, if any (empty = fine)
    local d; d=$(path_resolve "$(abspath "$(env_get DATA_ROOT)")")
    recycle_check_place "$(recycle_root)" "$d" "$(path_resolve "$(abspath "$(manifest_root)")")" || true   # the reason is the output
}

recycle_cpath() { # recycle_cpath <svc> -> the bin's path as that arr sees it; rc 1 when it does not mount DATA_ROOT
    local d rel t
    d=$(path_resolve "$(abspath "$(env_get DATA_ROOT)")")
    rel=$(recycle_root); rel=${rel#"$d"}
    render
    t=$(jq -r --arg s "$1" --arg d "$d" '[.services[$s].volumes // [] | .[]
            | select(.type == "bind" and ((.source | rtrimstr("/")) == $d)) | .target] | first // empty' <<<"$RENDERED_JSON")
    [[ -n "$t" ]] || return 1
    echo "${t%/}$rel/$1"
}

recycle_same_fs() { # 0 when the bin and the media share a filesystem (a recycle is then a move, not a copy)
    [[ "$(fsdev_of "$(recycle_root)")" == "$(fsdev_of "$(manifest_root)")" ]]
}

recycle_arr_library() { # recycle_arr_library <svc> -> the host folder of that arr's library (its root folder)
    local d t rf
    d=$(path_resolve "$(abspath "$(env_get DATA_ROOT)")")
    render
    t=$(jq -r --arg s "$1" --arg d "$d" '[.services[$s].volumes // [] | .[]
            | select(.type == "bind" and ((.source | rtrimstr("/")) == $d)) | .target | rtrimstr("/")] | first // empty' <<<"$RENDERED_JSON")
    rf=$(svc_label "$1" mediastack.rootfolder)
    [[ -n "$t" && "$rf" == "$t/"* ]] || return 1
    echo "$d${rf#"$t"}"
}

recycle_arr_split() { # recycle_arr_split <svc> -> the reason when that arr's library is on another drive than the bin (empty = same)
    # the media root can be one drive while a library folder under it is
    # another (a second disk mounted at media/movies-4k): checked per arr
    local lib; lib=$(recycle_arr_library "$1") || return 0   # no library folder known: nothing to compare
    sudo test -d "$lib" || return 0
    [[ "$(fsdev_of "$lib")" == "$(fsdev_of "$(recycle_root)")" ]] && return 0
    echo "its library $lib is on another drive than the recycle bin $(recycle_root) — every recycle would be a full copy across drives"
}

recycle_advice() { # what to do about a full bin — the operator decides, mediastack never deletes from it
    echo "Files older than RECYCLE_DAYS=$(env_get RECYCLE_DAYS) are removed by the arrs on their own. To free space now:
  ./mediastack.sh recycle empty [<arr>] [--older-than <days>] (it shows what goes and asks first),
  or keep files fewer days: ./mediastack.sh recycle days <N>"
}

# ------------------------------------------------------------------ wire --
recycle_warn_once() {
    (( RECYCLE_WARNED )) && return 0
    RECYCLE_WARNED=1
    explain "Arr recycle bin (on by default)" \
"Files an arr deletes — including the old copy it replaces on an upgrade —
are MOVED instead of deleted, one folder per arr, to:
    $(recycle_root)/<arr>
and the arrs remove them after RECYCLE_DAYS=$(env_get RECYCLE_DAYS) days.

It lives on the media drive and needs room for that many days of deletes
and upgrades: a 4K remux can be 50+ GB, and a quality-profile change can
replace a whole library at once. doctor and the nightly manifest warn when
the bin grows large or the drive runs low; mediastack never deletes from it.

See it, change how long it keeps files, or empty it: ./mediastack.sh recycle
Turn it off: ./mediastack.sh recycle off"
}

recycle_prepare() { # before any arr: the bin may live where RECYCLE_ROOT says; rc 1 (reported) when it may not
    local why days
    why=$(recycle_place_problem)
    [[ -z "$why" ]] || { wfail "recycle bin not set up: $why. Fix RECYCLE_ROOT in .env (empty = DATA_ROOT/recycle)"; return 1; }
    days=$(recycle_days 2>&1) || { wfail "recycle bin not set up: $days. Fix it in .env"; return 1; }
    if (( ! WIRE_DRY )); then
        dir_ensure "$(recycle_root)" 2775 "" mediacenter
    fi
    if sudo test -d "$(recycle_root)" && ! recycle_same_fs; then
        wfail "recycle bin not set up: $(recycle_root) is not on the media's filesystem ($(manifest_root)) — every recycle would be a full copy. Put RECYCLE_ROOT on the media drive"
        return 1
    fi
    return 0
}

arr_recycle() { # arr_recycle <svc> <url> <key> — that arr's recycle bin, per RECYCLE_*
    local s="$1" ep cur have hdays want days
    ep="$2/api/$(arr_apiver "$s")/config/mediamanagement"
    cur=$(api GET "$ep" "$3") || { wfail "$s: could not read its media management settings — recycle bin not checked [$(oneline "$cur")]"; return 0; }
    have=$(jq -r '.recycleBin // ""' <<<"$cur"); hdays=$(jq -r '.recycleBinCleanupDays // 0' <<<"$cur")
    want=$(recycle_cpath "$s") || { wfail "$s: does not mount DATA_ROOT — its recycle bin cannot be placed"; return 0; }
    if ! recycle_on; then
        [[ -n "$have" && "$have" == "$want" ]] || { ok "$s: recycle bin off"; return 0; }
        w_would "$s: clear the recycle bin mediastack set ($want) — RECYCLE_ENABLED=false" || return 0
        recycle_put "$s" "$ep" "$3" "$cur" "" "$hdays"
        return 0
    fi
    if [[ -n "$have" && "$have" != "$want" ]]; then
        warn "$s: recycle bin is '$have' — set in its UI (or under an earlier RECYCLE_ROOT), so left alone. For mediastack to manage it, clear it in $s (Settings → Media Management) and run: ./mediastack.sh wire arr"
        return 0
    fi
    local split; split=$(recycle_arr_split "$s")
    if [[ -n "$split" ]]; then
        wfail "$s: recycle bin not set: $split. Keep a library on the same filesystem as DATA_ROOT (drives pooled into one, e.g. mergerfs — see README)"
        return 0
    fi
    days=$(recycle_days)
    # its folder whenever the bin is ours, set now or before: a restored
    # config names a bin the new host never had (found live Nov 2026)
    if ! sudo test -d "$(recycle_root)/$s" && w_would "$s: make its recycle bin folder $(recycle_root)/$s"; then
        dir_ensure "$(recycle_root)/$s" 2775 "" mediacenter
        # the arr checked before the folder existed and says so until its next
        # scheduled check (hours): it checks again now (found live Nov 2026)
        api POST "$2/api/$(arr_apiver "$s")/command" "$3" '{"name":"CheckHealth"}' >/dev/null \
            || warn "$s: could not ask it to re-check its health — its recycle-bin warning clears at its next scheduled check"
    fi
    [[ "$have" == "$want" && "$hdays" == "$days" ]] && { ok "$s: recycle bin $want (emptied after $days days)"; return 0; }
    [[ -n "$have" ]] || recycle_warn_once
    w_would "$s: recycle bin -> $want, emptied after $days days" || return 0
    recycle_put "$s" "$ep" "$3" "$cur" "$want" "$days"
}

recycle_put() { # recycle_put <svc> <endpoint> <key> <cur JSON> <path> <days>
    local out
    if out=$(api PUT "$2" "$3" "$(jq -c --arg p "$5" --argjson d "$6" '.recycleBin = $p | .recycleBinCleanupDays = $d' <<<"$4")"); then
        ok "$1: recycle bin ${5:-cleared}${5:+ (emptied after $6 days)}"
    else
        wfail "$1: recycle bin update rejected — API said: $(oneline "$out")"
    fi
}

# -------------------------------------------------- space it takes --
recycle_usage() { # -> "bin-bytes drive-bytes drive-free-bytes"; rc 1 when a figure cannot be read
    local root bin fs
    root=$(recycle_root)
    bin=$(sudo timeout 300 du -sb "$root" 2>/dev/null | cut -f1) || return 1
    fs=$(df -B1 --output=size,avail "$(manifest_root)" 2>/dev/null | tail -1) || return 1
    [[ "$bin" =~ ^[0-9]+$ && "$fs" =~ ^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]*$ ]] || return 1
    echo "$bin" $fs
}

recycle_h() { numfmt --to=iec-i --suffix=B "$1"; }   # bytes, for people

recycle_problems() { # recycle_problems BIN DRIVE FREE -> one line per problem (none = fine)
    local bin="$1" size="$2" free="$3"
    (( size > 0 )) || return 0
    (( bin * 100 > size * RECYCLE_WARN_BIN_PCT )) \
        && echo "the recycle bin holds $(recycle_h "$bin") — $(( bin * 100 / size ))% of the media drive (warns above ${RECYCLE_WARN_BIN_PCT}%)"
    if (( free * 100 < size * RECYCLE_WARN_FREE_PCT )); then
        if (( bin > 0 )); then
            echo "the media drive has $(recycle_h "$free") free ($(( free * 100 / size ))%); the recycle bin holds $(recycle_h "$bin") of it"
        else
            echo "the media drive has $(recycle_h "$free") free ($(( free * 100 / size ))%) — the recycle bin is empty, so it is not the cause"
        fi
    fi
    return 0
}

recycle_watch() { # nightly (with the manifest): the day's digest, and a warning to ops when the bin or the drive needs attention
    recycle_on || return 0
    recycle_digest
    sudo test -d "$(recycle_root)" || return 0   # not set up yet: doctor says so
    local u problems
    u=$(recycle_usage) || { warn "recycle bin: its size or the drive's free space could not be read"; return 0; }
    # shellcheck disable=SC2086  # three numbers
    problems=$(recycle_problems $u)
    [[ -n "$problems" ]] || return 0
    warn "recycle bin: $problems"
    notify ops "Recycle bin needs attention" "$problems"$'\n'"$(recycle_advice)" warning
}

# ------------------------------------------------------------------ doctor --
_doctor_recycle() {
    hr "doctor: recycle bin"
    if path_in_hung "$(recycle_root)"; then info "skipped: the recycle bin's drive does not answer — a hung share (its FAIL is above)"; return 0; fi
    if ! recycle_on; then
        info "off (RECYCLE_ENABLED=false) — files an arr deletes are gone at once"
        return 0
    fi
    # the arrs make it (wire arr): with none enabled there is none to have
    # (found by the install matrix, 30 Nov 2026: Jellyfin alone failed doctor here)
    [[ -n "$(arr_instances)" ]] || { info "no arr enabled — no recycle bin"; return 0; }
    local why days root u problems p
    why=$(recycle_place_problem)
    [[ -z "$why" ]] || { d_fail "the recycle bin cannot live where RECYCLE_ROOT says" "$why" "fix RECYCLE_ROOT in .env (empty = DATA_ROOT/recycle), then: ./mediastack.sh wire arr"; return 0; }
    days=$(recycle_days 2>&1) || { d_fail "RECYCLE_DAYS is invalid" "$days" "fix RECYCLE_DAYS in .env (default 7)"; return 0; }
    root=$(recycle_root)
    sudo test -d "$root" || { d_fail "$root does not exist" "the arrs have nowhere to move deleted files" "./mediastack.sh wire arr"; return 0; }
    recycle_same_fs && ok "recycle bin $root on the media's filesystem (emptied after $days days)" \
        || d_fail "$root is not on the media's filesystem" "every recycle would be a full copy of the file" "put RECYCLE_ROOT on the media drive, then: ./mediastack.sh wire arr"
    _doctor_recycle_arrs
    if u=$(recycle_usage); then
        # shellcheck disable=SC2086  # three numbers
        problems=$(recycle_problems $u)
        if [[ -z "$problems" ]]; then
            # shellcheck disable=SC2086
            set -- $u
            ok "recycle bin holds $(recycle_h "$1"); the media drive has $(recycle_h "$3") free"
        else
            while IFS= read -r p; do warn "$p"; done <<<"$problems"
            recycle_advice | sed 's/^/     /'
        fi
    else
        warn "recycle bin size or free space UNCONFIRMED (du/df could not read them)"
    fi
    return 0
}

_doctor_recycle_arrs() { # each running arr's setting matches what wire sets
    local s key url cur have hdays want days split
    days=$(recycle_days)
    for s in $(arr_instances); do
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || { info "$s: not running — its recycle bin not checked"; continue; }
        key=$(arr_key "$s"); url=$(arr_url "$s") || continue
        if ! cur=$(api GET "$url/api/$(arr_apiver "$s")/config/mediamanagement" "$key"); then
            warn "$s: media management settings unreadable — recycle bin UNCONFIRMED [$(oneline "$cur")]"; continue
        fi
        have=$(jq -r '.recycleBin // ""' <<<"$cur"); hdays=$(jq -r '.recycleBinCleanupDays // 0' <<<"$cur")
        want=$(recycle_cpath "$s") || { d_fail "$s does not mount DATA_ROOT" "its recycle bin cannot be placed" "check its volumes in custom/override.yml"; continue; }
        split=$(recycle_arr_split "$s")
        [[ -z "$split" ]] || { d_fail "$s: its recycle bin would copy, not move" "$split" "pool the drives into one filesystem as DATA_ROOT (README: DATA_ROOT should be one filesystem), or turn the bin off: RECYCLE_ENABLED=false"; continue; }
        if [[ "$have" == "$want" && "$hdays" == "$days" ]]; then ok "$s: recycle bin set"
        elif [[ -z "$have" || "$have" == "$want" ]]; then d_fail "$s: recycle bin not set as .env says" "files it deletes are gone at once (or kept the wrong time)" "./mediastack.sh wire arr"
        else info "$s: recycle bin '$have' set in its UI — mediastack leaves it alone"
        fi
    done
    return 0
}

# ------------------------------------------------------------------ verb --
# recycle: the bin at a glance, its keeping time, on and off, and emptying it.
# Emptying is the operator's call, made here on purpose: mediastack still
# never deletes from the bin on its own.
RECYCLE_USAGE="recycle [status | days <N> | on | off | empty [<arr>] [--older-than <days>] [--yes]]"
RECYCLE_DIGEST_STATE=recycle-digest   # local/state: when the last digest counted up to

cmd_recycle() {
    load_env
    local sub=${1:-status}; (( $# )) && shift
    [[ "$sub" == status ]] || maint_lock "recycle $sub" 0   # a change: never beside an update, a backup or wire
    case "$sub" in
        status) (( $# == 0 )) || die "usage: $RECYCLE_USAGE"; recycle_status ;;
        days)   (( $# == 1 )) || die "usage: recycle days <N> (0 = the arrs never empty it)"; recycle_set_days "$1" ;;
        on|off) (( $# == 0 )) || die "usage: recycle $sub"; recycle_set_on "$sub" ;;
        empty)  recycle_empty "$@" ;;
        *) die "recycle: unknown '$sub' — usage: $RECYCLE_USAGE" ;;
    esac
}

recycle_bin_stats() { # recycle_bin_stats DIR -> "FILES BYTES OLDEST-EPOCH" (moved in: ctime — a move keeps a file's own time); rc 1 unreadable
    sudo test -d "$1" || { echo "0 0 0"; return 0; }
    sudo find "$1" -type f -printf '%s %C@\n' 2>/dev/null \
        | awk 'BEGIN { o = 0 } { n++; b += $1; t = int($2); if (!o || t < o) o = t } END { printf "%d %d %d\n", n, b, o }'
}

recycle_status() {
    hr "recycle bin"
    if ! recycle_on; then info "off (RECYCLE_ENABLED=false) — files an arr deletes are gone at once. On: ./mediastack.sh recycle on"; return 0; fi
    local days s n b o root u
    days=$(recycle_days) || die "fix RECYCLE_DAYS in .env"
    root=$(recycle_root)
    info "on — $root, one folder per arr; the arrs empty it after $( (( days )) && echo "$days days" || echo "never (RECYCLE_DAYS=0)")"
    [[ -n "$(arr_instances)" ]] || { info "no arr enabled — no bin"; return 0; }
    printf '  %-16s %8s %10s  %s\n' arr files size "oldest in"
    for s in $(arr_instances); do
        read -r n b o < <(recycle_bin_stats "$root/$s")
        printf '  %-16s %8s %10s  %s\n' "$s" "$n" "$(recycle_h "$b")" "$( (( o )) && date -d "@$o" '+%d %b %H:%M' || echo -)"
    done
    if u=$(recycle_usage); then
        # shellcheck disable=SC2086  # three numbers
        set -- $u
        info "the bin holds $(recycle_h "$1"); the media drive has $(recycle_h "$3") free of $(recycle_h "$2")"
    fi
    info "empty it now: ./mediastack.sh recycle empty [<arr>] [--older-than <days>]"
}

recycle_apply() { # the arrs' bins as .env now says (wire's own step for each running arr)
    local s
    if recycle_on; then recycle_prepare || die "recycle: not applied (above)"; fi
    for s in $(arr_instances); do
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || { info "$s: not running — its bin follows at its next: ./mediastack.sh wire arr"; continue; }
        arr_recycle "$s" "$(arr_url "$s")" "$(arr_key "$s")"
    done
    (( ! WIRE_FAILS )) || die "recycle: $WIRE_FAILS arr(s) not changed (above)"
}

recycle_set_days() { # recycle_set_days N
    [[ "$1" =~ ^(0|[1-9][0-9]*)$ ]] || die "recycle days: '$1' is not a whole number of days (0 = the arrs never empty it)"
    env_set RECYCLE_DAYS "$1"
    ok "RECYCLE_DAYS=$1 — $( (( $1 )) && echo "the arrs empty their bins after $1 days" || echo "the arrs never empty their bins")"
    recycle_on && recycle_apply
}

recycle_set_on() { # recycle_set_on on|off
    local want; [[ "$1" == on ]] && want=true || want=false
    env_set RECYCLE_ENABLED "$want"
    ok "the recycle bin is $1 (RECYCLE_ENABLED=$want)$([[ "$1" == off ]] && echo " — files an arr deletes are gone at once; what is in the bin stays until you empty it")"
    recycle_apply
}

recycle_empty() { # recycle_empty [ARR] [--older-than DAYS] [--yes] — what goes is named and counted first; asked at a terminal
    local arr="" older="" yes=0 root s n b o total_n=0 total_b=0 bins=() lines="" age
    while (( $# )); do
        case "$1" in
            --older-than) [[ "${2:-}" =~ ^[0-9]+$ ]] || die "recycle empty: --older-than takes a whole number of days"; older=$2; shift 2 ;;
            --yes) yes=1; shift ;;
            -*) die "recycle empty: unknown option '$1' — usage: $RECYCLE_USAGE" ;;
            *) [[ -z "$arr" ]] || die "usage: $RECYCLE_USAGE"; arr=$1; shift ;;
        esac
    done
    root=$(recycle_root)
    if [[ -n "$arr" ]]; then
        [[ " $(arr_instances | paste -sd' ') " == *" $arr "* ]] || die "recycle empty: '$arr' is not an enabled arr ($(arr_instances | paste -sd' '))"
        bins=("$arr")
    else
        mapfile -t bins < <(arr_instances)
    fi
    # what goes: by the time it entered the bin (a moved file keeps its own mtime; its ctime is the move)
    age=(); (( ${older:-0} == 0 )) || age=(-cmin "+$(( older * 1440 ))")   # 0: everything (-cmin +0 would spare what moved in this minute)
    for s in "${bins[@]}"; do
        sudo test -d "$root/$s" || continue
        read -r n b o < <(sudo find "$root/$s" -type f "${age[@]}" -printf '%s %C@\n' 2>/dev/null \
            | awk 'BEGIN { o = 0 } { n++; b += $1; t = int($2); if (!o || t < o) o = t } END { printf "%d %d %d\n", n, b, o }')
        (( n )) || continue
        total_n=$((total_n + n)); total_b=$((total_b + b))
        lines+="  $s: $n file(s), $(recycle_h "$b")"$'\n'
    done
    if (( total_n == 0 )); then ok "recycle bin: nothing to empty${older:+ older than $older days}${arr:+ in $arr}"; return 0; fi
    info "to delete for good${older:+ (in the bin more than $older days)}:"; printf '%s' "$lines"
    if (( ! yes )); then
        [[ -t 0 ]] || die "recycle empty: $total_n file(s), $(recycle_h "$total_b") — not deleted without a terminal to ask; add --yes"
        confirm "Delete these $total_n file(s), $(recycle_h "$total_b"), for good?" || { info "nothing deleted"; return 0; }
    fi
    for s in "${bins[@]}"; do
        sudo test -d "$root/$s" || continue
        sudo find "$root/$s" -type f "${age[@]}" -delete || die "recycle empty: $s's bin could not be emptied whole — see: ./mediastack.sh recycle"
        sudo find "$root/$s" -mindepth 1 -type d -empty -delete 2>/dev/null || true   # its folders left empty; the arr's own folder stays
    done
    ok "recycle bin: $total_n file(s), $(recycle_h "$total_b"), deleted"
    notify ops "Recycle bin emptied" "$total_n file(s), $(recycle_h "$total_b"), deleted by hand (${SUDO_USER:-${USER:-?}})${arr:+ from $arr}${older:+, in the bin more than $older days}:"$'\n'"$lines" info
}

recycle_digest() { # nightly (with the manifest): what the arrs moved in since the last digest, to ops — nothing moved, nothing said
    recycle_on || return 0
    local root since now s n b lines="" total_n=0 total_b=0 u
    root=$(recycle_root); sudo test -d "$root" || return 0
    # to the microsecond: a file moved in earlier in the second of the last digest was told by it (CI, 31 Dec 2026)
    now=${EPOCHREALTIME/,/.}; since=$(state_get "$RECYCLE_DIGEST_STATE"); [[ "$since" =~ ^[0-9]+(\.[0-9]+)?$ ]] || since=$(( EPOCHSECONDS - 86400 ))
    for s in $(arr_instances); do
        sudo test -d "$root/$s" || continue
        # moved in after the last digest: whole minutes (-cmin, rounded up) told a file moved in within
        # the minute before it again (CI, 31 Dec 2026)
        read -r n b < <(sudo find "$root/$s" -type f -newerct "@$since" -printf '%s\n' 2>/dev/null | awk '{ n++; b += $1 } END { printf "%d %d\n", n, b }')
        (( n )) || continue
        total_n=$((total_n + n)); total_b=$((total_b + b)); lines+="$s $n, "
    done
    state_set "$RECYCLE_DIGEST_STATE" "$now"
    (( total_n )) || return 0
    u=$(recycle_usage) || u=""
    # shellcheck disable=SC2086  # three numbers (or none)
    set -- $u
    notify ops "Recycle bin" "$total_n file(s) moved in since $(date -d "@${since%.*}" '+%a %H:%M') (${lines%, }), $(recycle_h "$total_b") — an upgrade's old copy or a delete, kept $(recycle_days) days.${1:+ The bin holds $(recycle_h "$1"); the media drive has $(recycle_h "$3") free.}"$'\n'"See: \`./mediastack.sh recycle\`" info
}
