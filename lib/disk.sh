#!/usr/bin/env bash
# lib/disk.sh — room on every filesystem the stack writes to: each root, Docker's
# own data (images, container logs), and this folder (local/: run records,
# state). A full one breaks things quietly — pulls fail, databases stop
# writing, restore points refuse — so doctor judges it and the nightly
# manifest run tells ops.
#   fail  under DISK_FAIL_BYTES free, or under DISK_INODE_FAIL_PCT % of its inodes
#   warn  under DISK_WARN_PCT % free, unless more than DISK_WARN_ROOM is left
#         (90% of a 20 TB disk still leaves 2 TB; 95% of a 30 GB one leaves 1.5)
#   hung  a filesystem that does not answer in DISK_ANSWER_SECS (a share whose
#         server is gone, mounted hard): a failure, said — never waited on
#   room  (a warning) where the media live — the data root, a library folder of
#         its own place — under room for DISK_ROOM_FILES of the library's own
#         large files: the DISK_ROOM_RANK-th largest in the newest manifest, so
#         one giant remux does not set the bar. A library of 60 GB films needs
#         more room than one of 2 GB episodes; no manifest yet, no such bar.
# Sourced by the entrypoint.

disk_used() { # disk_used -k|-m PATH -> its size in that unit ("" when du gave no total)
    # a file vanishing mid-count (a live SQLite -wal, a transcode segment) makes
    # du exit 1 yet still total the rest — an estimate, so no error; with
    # pipefail it once stopped wire's first restore point (13 Dec 2026)
    { sudo du -s "$1" "$2" 2>/dev/null || true; } | awk 'NR == 1 && $1 ~ /^[0-9]+$/ {print $1}'
}

DISK_FAIL_BYTES=$(( 2 * 1024 ** 3 ))
DISK_WARN_PCT=10
DISK_WARN_ROOM=$(( 50 * 1024 ** 3 ))
DISK_INODE_FAIL_PCT=5
DISK_WARN_EVERY=$(( 7 * 86400 ))   # a warning reaches ops at most this often per filesystem; a failure every night
DISK_ROOM_FILES=3 DISK_ROOM_RANK=10   # where the media live: room for 3 of the library's large files, the 10th largest the measure

disk_room_file() { # -> the library's large file's size in bytes (the DISK_ROOM_RANK-th largest in the newest manifest, else the smallest of those it holds); 0: no manifest yet
    local latest; latest=$(manifest_list | awk 'END { print }')
    [[ -n "$latest" ]] || { echo 0; return 0; }
    sudo gzip -dc "$(manifest_dir)/$latest" 2>/dev/null | cut -f1 | sort -rn | awk -v r="$DISK_ROOM_RANK" '$1 ~ /^[0-9]+$/ { last = $1; if (NR == r) v = $1 } END { print (v != "" ? v : last + 0) }'   # reads every line: stopping early would SIGPIPE sort
}

disk_existing() { # disk_existing PATH -> PATH, or its nearest folder that exists (a root not made yet lives where it will be)
    local p=$1
    local rc
    while [[ -n "$p" && "$p" != / ]]; do
        rc=0; sudo timeout "$DISK_ANSWER_SECS" test -e "$p" || rc=$?
        (( rc == 0 || rc == 124 )) && break   # there, or a share that does not answer: judged where it is (df then says so)
        p=$(dirname "$p")
    done
    echo "${p:-/}"
}

disk_targets() { # label<TAB>path for every place the stack writes
    local r d
    for r in "${ROOTS[@]}"; do
        [[ -n "$(env_get "$r")" ]] && printf '%s\t%s\n' "$r" "$(env_get "$r")"
    done
    # the library folders with a place of their own, and a pooled DATA_ROOT's member drives (lib/libraries.sh)
    local n p; while IFS=$'\t' read -r n _ p; do [[ -n "$n" && "$p" != - ]] && printf 'library [%s]\t%s\n' "$n" "$p"; done < <(state_get "$LIB_ACTIVE")
    pool_member_targets
    d=$(sudo docker info --format '{{.DockerRootDir}}' 2>/dev/null) && [[ -n "$d" ]] && printf "Docker's data\\t%s\\n" "$d"
    printf 'this folder\t%s\n' "$SCRIPT_DIR"
}

disk_h() { numfmt --to=iec-i --suffix=B "$1"; }
DISK_ANSWER_SECS=10   # a filesystem that does not answer in this long is a share whose server is gone (a hard NFS mount waits forever)
disk_df() { # disk_df PATH -> "mount size avail inodes inodes-free", in bytes (no -P: GNU df refuses it with --output); exit 124: it does not answer
    sudo timeout "$DISK_ANSWER_SECS" df -B1 --output=target,size,avail,itotal,iavail "$1" 2>/dev/null | sed -n 2p
}

disk_report() { # one line per filesystem: level<TAB>mount<TAB>labels<TAB>size<TAB>avail<TAB>inodes<TAB>inodes-free
    local label path out mnt size avail itot ifree level room=-1
    local -A labels=() line=()
    local -a order=()
    local rc where
    while IFS=$'\t' read -r label path; do
        where=$(disk_existing "$path")
        rc=0; out=$(disk_df "$where") || rc=$?
        if (( rc == 124 )); then   # it does not answer: said, never skipped — and never waited on (found live, 21 Dec 2026: doctor hung on a dead NFS server)
            printf 'hung\t%s\t%s\t0\t0\t0\t0\n' "$where" "$label"; continue
        fi
        (( rc == 0 )) || continue
        read -r mnt size avail itot ifree <<<"$out"
        [[ -n "$mnt" ]] || continue
        if [[ -z "${labels[$mnt]:-}" ]]; then order+=("$mnt"); labels[$mnt]=$label; line[$mnt]="$size $avail $itot $ifree"
        else labels[$mnt]+=", $label"; fi
    done < <(disk_targets)
    for mnt in "${order[@]}"; do
        read -r size avail itot ifree <<<"${line[$mnt]}"
        level=ok
        if (( avail < DISK_FAIL_BYTES )) || (( itot > 0 && ifree * 100 < itot * DISK_INODE_FAIL_PCT )); then level=fail
        elif (( avail * 100 < size * DISK_WARN_PCT && avail < DISK_WARN_ROOM )); then level=warn
        elif [[ ", ${labels[$mnt]}" == *", DATA_ROOT"* || "${labels[$mnt]}" == *"library ["* ]]; then
            (( room >= 0 )) || room=$(disk_room_file)   # once a run: the manifest read only where the media live
            (( room == 0 || avail >= room * DISK_ROOM_FILES )) || level=room
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$level" "$mnt" "${labels[$mnt]}" "$size" "$avail" "$itot" "$ifree"
    done
}

disk_words() { # disk_words SIZE AVAIL INODES INODES-FREE -> "X free of Y (Z%)", inodes when they matter
    local size=$1 avail=$2 itot=$3 ifree=$4 s
    s="$(disk_h "$avail") free of $(disk_h "$size") ($(( size > 0 ? avail * 100 / size : 0 ))%)"
    (( itot > 0 && ifree * 100 < itot * DISK_INODE_FAIL_PCT )) && s+=", $(( ifree * 100 / itot ))% of its inodes (files) left"
    echo "$s"
}

_doctor_disk() { # in doctor's host resources
    local level mnt labels size avail itot ifree words n=0
    while IFS=$'\t' read -r level mnt labels size avail itot ifree; do
        n=$((n + 1)); words=$(disk_words "$size" "$avail" "$itot" "$ifree")
        case "$level" in
            hung) d_fail "disk $mnt ($labels): does not answer in ${DISK_ANSWER_SECS}s" \
                     "a share whose server is gone, mounted hard: reads and writes there wait until it is back — nothing the stack does there finishes" \
                     "bring the server back (a NAS: up, its share exported); the 5-minute check holds what needs it meanwhile" ;;
            fail) d_fail "disk $mnt ($labels): $words" \
                     "below $(disk_h "$DISK_FAIL_BYTES") free, or $DISK_INODE_FAIL_PCT% of inodes, image pulls fail, databases stop writing and restore points refuse" \
                     "free space there (old images: sudo docker image prune -a; old restore points: BACKUP_KEEP_* in .env), or move a root with ./mediastack.sh configure" ;;
            warn) warn "disk $mnt ($labels): $words — under $DISK_WARN_PCT% free; it fails below $(disk_h "$DISK_FAIL_BYTES")" ;;
            room) warn "disk $mnt ($labels): $words — room for fewer than $DISK_ROOM_FILES of the library's large files (about $(disk_h "$(disk_room_file)") each): downloads will start failing; it fails below $(disk_h "$DISK_FAIL_BYTES")" ;;
            *)    ok "disk $mnt ($labels): $words" ;;
        esac
    done < <(disk_report)
    (( n )) || d_fail "disk: no filesystem the stack writes to could be read" "df gave nothing for any root, Docker's data or this folder — the space check did not run" "run: sudo df -B1 --output=target,size,avail $SCRIPT_DIR"
}

disk_watch() { # nightly (with the manifest): a filesystem running out tells ops — a failure every night, a warning once a week
    local level mnt labels size avail itot ifree words key last now=$EPOCHSECONDS rep
    rep=$(disk_report)
    if [[ -z "$rep" ]]; then
        warn "disk: no filesystem the stack writes to could be read (df) — the space check did not run"
        notify ops "The disk check could not run" "df gave nothing for any root, Docker's data or this folder. Details: \`./mediastack.sh doctor\`" failure
        return 0
    fi
    while IFS=$'\t' read -r level mnt labels size avail itot ifree; do
        key="disk-warned-$(cksum <<<"$mnt" | cut -d' ' -f1)"
        [[ "$level" == ok ]] && { [[ -n "$(state_get "$key")" ]] && rm -f "$STATE_DIR/$key"; continue; }
        if [[ "$level" == hung ]]; then
            warn "disk $mnt ($labels): does not answer in ${DISK_ANSWER_SECS}s"
            notify ops "A share does not answer" "$mnt ($labels) did not answer in ${DISK_ANSWER_SECS}s: its server is gone, and everything that reads or writes there waits. Bring it back. Details: \`./mediastack.sh doctor\`" failure
            continue
        fi
        words=$(disk_words "$size" "$avail" "$itot" "$ifree")
        warn "disk $mnt ($labels): $words"
        if [[ "$level" == fail ]]; then
            notify ops "A disk is nearly full" "$mnt ($labels): $words. Below $(disk_h "$DISK_FAIL_BYTES") free, pulls, databases and restore points start failing. Details and fixes: \`./mediastack.sh doctor\`" failure
            continue
        fi
        last=$(state_get "$key")
        [[ -n "$last" ]] && (( now - last < DISK_WARN_EVERY )) && continue
        if [[ "$level" == room ]]; then
            notify ops "Little room for downloads" "$mnt ($labels): $words — room for fewer than $DISK_ROOM_FILES of the library's large files (about $(disk_h "$(disk_room_file)") each). New downloads will start failing; nothing already there is touched. Details: \`./mediastack.sh doctor\`" warning
        else
            notify ops "A disk is getting full" "$mnt ($labels): $words. It fails below $(disk_h "$DISK_FAIL_BYTES"). Details: \`./mediastack.sh doctor\`" warning
        fi
        state_set "$key" "$now"
    done <<<"$rep"
}
