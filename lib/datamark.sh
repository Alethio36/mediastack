#!/usr/bin/env bash
# lib/datamark.sh — the marker on a data drive (docs/design-libraries.md,
# section 3). DATA_ROOT carries .mediastack-data, written once by the stack;
# .env records its id (DATA_ROOT_ID), and nothing starts unless the folder
# carries that id: a drive is told by what it holds, not by its device name
# (sdb1 today, sdc1 after a drive is added). And the stack's tree on a folder
# (data_tree). Sourced by the entrypoint; relies on lib/common.sh (env_*,
# die, info, confirm) and lib/kinds.sh.

DATA_MARK=.mediastack-data
DATA_LAYOUT=1   # the tree's version: a later change to the layout migrates from the one a marker records

data_mark_read() { # data_mark_read DIR -> "id role layout" from its marker; nothing when it has none; rc 2 when it cannot be read in 5 s (a hung share)
    local out rc=0
    out=$(timeout 5 sudo sh -c 'test -f "$1" || exit 0; cat "$1"' _ "$1/$DATA_MARK" 2>/dev/null) || rc=$?
    (( rc == 0 )) || return 2
    [[ -n "$out" ]] || return 0
    awk -F= '$1 == "id" { i = $2 } $1 == "role" { r = $2 } $1 == "layout" { l = $2 } END { print i, r, l }' <<<"$out"
}

data_mark_write() { # data_mark_write DIR ROLE -> the new marker's id; never over one already there
    local id
    sudo test ! -e "$1/$DATA_MARK" || die "data_mark_write: $1 has a marker already — it is never rewritten (a bug)"
    id=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
    printf '# mediastack data marker: tells the stack this is the drive it was set up on.\n# Leave it be: without it, or with another id, ./mediastack.sh up refuses to start.\nid=%s\nrole=%s\nlayout=%s\ncreated=%s\n' \
        "$id" "$2" "$DATA_LAYOUT" "$(date -u +%Y-%m-%d)" | sudo tee "$1/$DATA_MARK" >/dev/null
    sudo chmod 0644 "$1/$DATA_MARK"
    echo "$id"
}

data_mount_hint() { # data_mount_hint PATH -> how to bring back the mount PATH lives on: the /etc/fstab line holding it (the longest), else that none does
    # PATH may be a folder below its mount point (a folder of yours on a drive): naming PATH itself to mount would fail
    local t best=""
    while IFS= read -r t; do
        t=${t//\\x20/ }
        if [[ "$t" != / && ( "$1" == "$t" || "$1" == "$t"/* ) ]] && (( ${#t} > ${#best} )); then best=$t; fi
    done < <(findmnt --fstab -rn -o TARGET 2>/dev/null)
    if [[ -n "$best" ]]; then echo "'sudo mount $best', or check the NAS"
    else echo "no line in /etc/fstab mounts it, so it would not come back at boot either: mount its drive or share where it belongs, and add it to /etc/fstab (a NAS: ./mediastack.sh add-mount)"; fi
}
data_mark_verify() { # data_mark_verify DIR ROLE WANT -> rc 0 when DIR carries the marker WANT with ROLE; else why on stdout, rc 1 (WANT empty: rc 0)
    local path=$1 role=$2 want=$3 got id r
    [[ -n "$want" ]] || return 0
    got=$(data_mark_read "$path") || { echo "its marker could not be read in 5 seconds — a stale or hung network mount. Fix the share (e.g. 'sudo umount -l $path', then mount it again) and retry."; return 1; }
    read -r id r _ <<<"$got"
    if [[ -z "$got" ]]; then
        echo "it has no marker ($DATA_MARK): its drive or share is not mounted there, and this is the folder under it on the system disk. Bring it back — $(data_mount_hint "$path") — then retry.
  A new or restored drive that is the right one: ./mediastack.sh configure marks it (it asks)."
        return 1
    fi
    [[ "$r" == "$role" ]] || { echo "its marker says it is '$r', not '$role' — another of the stack's folders is mounted there. Mount the right one there, then retry."; return 1; }
    [[ "$id" == "$want" ]] || { echo "it carries another drive's marker (id $id; this install's is $want) — the wrong drive is mounted there. Mount the right one, then retry.
  If this drive is the one to use from now on: ./mediastack.sh configure records it (it asks)."; return 1; }
}

DATA_MARK_ID=""   # data_mark_ensure's answer: the id to record (a global: its messages go to the terminal)
data_mark_ensure() { # data_mark_ensure LABEL DIR ROLE WANT [configure] -> DATA_MARK_ID: the marker adopted, or written the first time; configure may replace a recorded one, after asking
    local what=$1 path=$2 role=$3 want=$4 mode=${5:-} got id r n
    DATA_MARK_ID=""
    sudo test -d "$path" || die "$what ($path) is not a folder — mount it, or fix the setting naming it"
    got=$(data_mark_read "$path") || die "$what ($path): its marker could not be read in 5 seconds — a stale or hung network mount. Fix the share, then retry."
    read -r id r _ <<<"$got"
    if [[ -n "$got" ]]; then
        [[ "$r" == "$role" ]] || die "$what ($path) carries a marker saying '$r', not '$role' — another of the stack's folders is mounted there. Mount the right one there, then retry."
        DATA_MARK_ID=$id
        [[ "$id" == "$want" ]] && return 0
        if [[ -n "$want" ]]; then
            [[ "$mode" == configure ]] || die "$what ($path): $(data_mark_verify "$path" "$role" "$want")"
            confirm "$what ($path) carries another drive's marker (id $id; this install recorded $want). Use this drive from now on?" \
                || die "$what ($path): nothing changed — mount the drive with marker $want there, then retry"
        fi
        info "$what ($path): its marker recorded (id $id) — up starts only with this drive there"
        return 0
    fi
    # no marker: the first time on this folder
    if [[ -n "$want" ]]; then
        [[ "$mode" == configure ]] || die "$what ($path): $(data_mark_verify "$path" "$role" "$want")"
        confirm "$what ($path) has no marker, but this install recorded one ($want) — is its drive mounted there? Mark this folder as its drive from now on?" \
            || die "$what ($path): nothing changed — mount its drive there, then retry"
    else
        # an empty folder is what a drive that is not mounted leaves behind: asked, never assumed
        n=$(sudo find "$path" -mindepth 1 -maxdepth 1 -printf . 2>/dev/null | wc -c)
        if (( n == 0 )) && [[ "$mode" != configure ]]; then
            [[ -t 0 ]] || die "$what ($path) is empty and has no marker — is its drive mounted? Run ./mediastack.sh up in a terminal to answer, or mount it first."
            confirm "$what ($path) is empty and has no marker — an unmounted drive looks exactly so. Is its drive mounted, and is this the folder to use?" \
                || die "$what ($path): nothing written — mount its drive there, then retry"
        fi
    fi
    DATA_MARK_ID=$(data_mark_write "$path" "$role")
    info "$what ($path): marked as its drive (id $DATA_MARK_ID, $DATA_MARK) — up starts only with it there"
}

data_root_verify() { # rc 0 when DATA_ROOT carries the recorded marker (none recorded yet: the mount check stands); else why on stdout, rc 1
    data_mark_verify "$(env_get DATA_ROOT)" data-root "$(env_get DATA_ROOT_ID)"
}
data_root_mark() { # data_root_mark [configure] — DATA_ROOT's marker recorded (data_mark_ensure)
    data_mark_ensure DATA_ROOT "$(env_get DATA_ROOT)" data-root "$(env_get DATA_ROOT_ID)" "${1:-}"
    [[ "$DATA_MARK_ID" == "$(env_get DATA_ROOT_ID)" ]] || env_set DATA_ROOT_ID "$DATA_MARK_ID"
}

data_tree() { # data_tree DIR — the stack's tree on a folder: every kind's media folder and download folder, the catch-all other/ in each; one already there untouched
    local k
    for k in $(kinds) other; do
        [[ "$k" == other ]] || k=$(kind_dir "$k")
        data_dir_ensure "$1/media/$k"
    done
    for k in $(kind_categories) other; do data_dir_ensure "$1/torrent/$k"; done
}

data_dir_ensure() { # data_dir_ensure DIR — made if missing, the media group's, group-writable, setgid; one already there untouched
    sudo test -d "$1" || sudo install -d -m 2775 -g mediacenter "$1"
}
