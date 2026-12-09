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

data_root_verify() { # rc 0 when DATA_ROOT carries the recorded marker; else why on stdout, rc 1 (no id recorded yet: rc 0, the mount check stands)
    local path want got id role
    path=$(env_get DATA_ROOT); want=$(env_get DATA_ROOT_ID)
    [[ -n "$want" ]] || return 0
    got=$(data_mark_read "$path") || { echo "its marker could not be read in 5 seconds — a stale or hung network mount. Fix the share (e.g. 'sudo umount -l $path', then mount it again) and retry."; return 1; }
    read -r id role _ <<<"$got"
    if [[ -z "$got" ]]; then
        echo "it has no marker ($DATA_MARK): the data drive is not mounted there, and this is the folder under it on the system disk. Mount it ('sudo mount $path', or check the NAS), then retry.
  A new or restored drive that is the right one: ./mediastack.sh configure marks it (it asks)."
        return 1
    fi
    [[ "$role" == data-root ]] || { echo "its marker says it is '$role', not a data root — another of the stack's folders is mounted there. Mount the data drive there, then retry."; return 1; }
    [[ "$id" == "$want" ]] || { echo "it carries another drive's marker (id $id; this install's is $want) — the wrong drive is mounted there. Mount the right one, then retry.
  If this drive is the one to use from now on: ./mediastack.sh configure records it (it asks)."; return 1; }
}

data_root_mark() { # data_root_mark [configure] — DATA_ROOT's marker recorded: adopted, or written the first time; configure may replace a recorded one, after asking
    local path want got id role n
    path=$(env_get DATA_ROOT); want=$(env_get DATA_ROOT_ID)
    sudo test -d "$path" || die "DATA_ROOT ($path) is not a folder — run ./mediastack.sh configure"
    got=$(data_mark_read "$path") || die "DATA_ROOT ($path): its marker could not be read in 5 seconds — a stale or hung network mount. Fix the share, then retry."
    read -r id role _ <<<"$got"
    if [[ -n "$got" ]]; then
        [[ "$role" == data-root ]] || die "DATA_ROOT ($path) carries a marker saying '$role', not a data root — another of the stack's folders is mounted there. Mount the data drive there, then retry."
        [[ "$id" == "$want" ]] && return 0
        if [[ -n "$want" ]]; then
            [[ "${1:-}" == configure ]] || die "DATA_ROOT ($path): $(data_root_verify)"
            confirm "DATA_ROOT ($path) carries another drive's marker (id $id; this install recorded $want). Use this drive from now on?" \
                || die "DATA_ROOT ($path): nothing changed — mount the drive with marker $want there, then retry"
        fi
        env_set DATA_ROOT_ID "$id"; info "DATA_ROOT ($path): its marker recorded (id $id) — up starts only with this drive there"
        return 0
    fi
    # no marker: the first time on this folder
    if [[ -n "$want" ]]; then
        [[ "${1:-}" == configure ]] || die "DATA_ROOT ($path): $(data_root_verify)"
        confirm "DATA_ROOT ($path) has no marker, but this install recorded one ($want) — is the data drive mounted there? Mark this folder as the data drive from now on?" \
            || die "DATA_ROOT ($path): nothing changed — mount the data drive there, then retry"
    else
        # an empty folder is what a drive that is not mounted leaves behind: asked, never assumed
        n=$(sudo find "$path" -mindepth 1 -maxdepth 1 -printf . 2>/dev/null | wc -c)
        if (( n == 0 )) && [[ "${1:-}" != configure ]]; then
            [[ -t 0 ]] || die "DATA_ROOT ($path) is empty and has no marker — is the data drive mounted? Run ./mediastack.sh up in a terminal to answer, or mount it first."
            confirm "DATA_ROOT ($path) is empty and has no marker — an unmounted drive looks exactly so. Is the data drive mounted, and is this the folder to use?" \
                || die "DATA_ROOT ($path): nothing written — mount the data drive there, then retry"
        fi
    fi
    id=$(data_mark_write "$path" data-root)
    env_set DATA_ROOT_ID "$id"; info "DATA_ROOT ($path): marked as this install's data drive (id $id, $DATA_MARK) — up starts only with it there"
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
