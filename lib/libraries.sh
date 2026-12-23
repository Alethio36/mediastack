#!/usr/bin/env bash
# lib/libraries.sh — extra library folders: custom/libraries.ini, yours
# (docs/design-libraries.md, section 4). No file: one folder per kind, today's
# layout. Read with lib/ini.sh against lib/libraries.schema.tsv, then held to
# what the stack can do with it; read where it is used, so a change takes
# effect at the next up and wire. Sourced by the entrypoint; relies on
# lib/ini.sh, lib/kinds.sh and lib/common.sh.

LIBRARIES_FILE="$CUSTOM_DIR/libraries.ini"
LIBRARIES_SCHEMA="$SCRIPT_DIR/lib/libraries.schema.tsv"

ini_type_kind() { [[ "$1" =~ ^[a-z0-9-]+$ && -n "$(kind_field "$1" 1)" ]]; }
ini_expect_kind() { echo "a kind of media: $(kinds | paste -sd' ')"; }

libraries_load() { # rc 0: INI_ROWS holds the folders (none without the file); rc 1: INI_PROBLEMS lists every problem
    INI_ROWS=(); INI_PROBLEMS=()
    [[ -f "$LIBRARIES_FILE" ]] || return 0
    local shown=custom/libraries.ini
    ini_load "$LIBRARIES_FILE" "$LIBRARIES_SCHEMA" "$shown" || return 1
    local s k p j l droot r at; local -A main=() paths=()
    for k in $(kinds); do main[$(kind_dir "$k")]=$k; done
    main[other]=other
    droot=$(path_resolve "$(env_get DATA_ROOT)")
    for s in $(ini_sections); do
        at="$shown:${INI_LINE[$s]}: [$s]"
        k=$(ini_get "$s" kind); p=$(ini_get "$s" path); j=$(ini_get "$s" jellyfin); l=$(ini_get "$s" label)
        [[ -z "${main[$s]:-}" ]] || ini_problem "$at is the name of a main folder (media/$s, ${main[$s]}) — give it a name of its own"
        [[ -z "$j" || "$(kind_field "$k" 4)" == yes ]] || ini_problem "$at sets jellyfin, but $k is not a video kind — Jellyfin's video libraries take $(kind_rows | awk -F'\t' '$4 == "yes" { print $1 }' | paste -sd' ')"
        [[ -z "$l" || "$j" == own || "$k" == music ]] || ini_problem "$at sets a label, but it has no library of its own to name (jellyfin = own, or music)"
        [[ -n "$p" ]] || continue
        [[ "$p" == /* ]] || { ini_problem "$at path = $p — want a full path, from /"; continue; }
        p=$(path_resolve "$p")
        [[ "$p" != / ]] || { ini_problem "$at path = / — want a folder of its own"; continue; }
        for r in "${ROOTS[@]}"; do
            r=$(env_get "$r"); [[ -n "$r" ]] || continue; r=$(path_resolve "$r")
            if [[ "$r" == "$droot" && ( "$p" == "$r" || "$p" == "$r"/* ) ]]; then
                ini_problem "$at path = $p is inside DATA_ROOT — leave path out: the folder is then DATA_ROOT/media/$s, where hardlinks and moves work"
            elif [[ "$p" == "$r" || "$p" == "$r"/* || "$r" == "$p"/* ]]; then
                ini_problem "$at path = $p overlaps one of the stack's folders ($r) — want a folder of its own"
            fi
        done
        if [[ -n "${paths[$p]:-}" ]]; then ini_problem "$at path = $p is [${paths[$p]}]'s too — one folder, one section"
        else paths[$p]=$s; fi
    done
    (( ${#INI_PROBLEMS[@]} == 0 )) && return 0
    # shellcheck disable=SC2034  # lib/ini.sh's, read by every caller
    INI_ROWS=()
    mapfile -t INI_PROBLEMS < <(printf '%s\n' "${INI_PROBLEMS[@]}" | sort -t: -k2,2n)
    return 1
}

libraries_require() { # libraries_load, or die listing every problem: nothing is used from a file with one (custom/kinds.tsv first: the kinds it names)
    kinds_require
    libraries_load && return 0
    die "custom/libraries.ini has $(( ${#INI_PROBLEMS[@]} )) problem(s) — nothing was used from it:
$(printf '  %s\n' "${INI_PROBLEMS[@]}")
  Fix them (docs/design-libraries.md, section 4), then retry."
}

# ---- the folders in use ----
# local/state/libraries-active: the folders the last up brought into use, one
# row each (name TAB kind TAB path, - for none). A section taken out of the
# file stays in use — its mounts kept — until up has checked that no arr has
# titles there (libraries_retire); then wire takes it out of each app it was
# put in (local/state/libraries-retired-<app>: one name a line).
LIB_ACTIVE=libraries-active
LIB_HELD=libraries-held   # what the 5-minute check stopped for a folder gone: folder TAB its services (libraries_watch)
lib_retired() { state_get "libraries-retired-$1" | awk 'NF'; }   # lib_retired APP -> the folders wire is still to take out of it
lib_retired_add() { # lib_retired_add APP NAME
    state_set "libraries-retired-$1" "$( { lib_retired "$1"; echo "$2"; } | awk '!seen[$0]++')"
}
lib_retired_done() { # lib_retired_done APP NAME — taken out of it
    local rest; rest=$(lib_retired "$1" | grep -vxF -- "$2" || true)
    if [[ -n "$rest" ]]; then state_set "libraries-retired-$1" "$rest"; else state_del "libraries-retired-$1"; fi
}
lib_id_key() { echo "library-id-$1"; }   # the state key holding a path folder's marker id
OWN_FOLDERS=own-folders   # folders of yours on a drive or share of their own (new-service): path TAB marker id TAB its service — up and the 5-minute check hold them to their marker like a library folder
own_folder_mark() { # own_folder_mark SVC PATH — its marker written (or one there adopted), recorded
    data_mark_ensure "$1's folder" "$2" "own:$1" "$(state_get "$OWN_FOLDERS" | awk -F'\t' -v p="$2" '$1 == p { print $2 }')"
    state_set "$OWN_FOLDERS" "$(state_get "$OWN_FOLDERS" | awk -F'\t' -v p="$2" 'NF && $1 != p'; printf '%s\t%s\t%s' "$2" "$DATA_MARK_ID" "$1")"
}
own_folder_forget() { # own_folder_forget SVC — its folders no longer held (disable --purge); the marker in each stays, in a folder of yours
    local rows; rows=$(state_get "$OWN_FOLDERS")
    awk -F'\t' -v s="$1" '$3 == s { f = 1 } END { exit !f }' <<<"$rows" || return 0
    rows=$(awk -F'\t' -v s="$1" 'NF && $3 != s' <<<"$rows")
    if [[ -n "$rows" ]]; then state_set "$OWN_FOLDERS" "$rows"; else state_del "$OWN_FOLDERS"; fi
    ok "$1: its folders of yours no longer held by up and the 5-minute check (their $DATA_MARK stays: delete it by hand if the folder is done with)"
}
own_folder_rows() { # the recorded folders of yours whose service is enabled: path TAB id TAB service
    local p id s
    while IFS=$'\t' read -r p id s; do [[ -n "$p" ]] && svc_enabled "$s" && printf '%s\t%s\t%s\n' "$p" "$id" "$s"; done < <(state_get "$OWN_FOLDERS")
    return 0
}

lib_rows() { # the file's folders (after libraries_load): name TAB kind TAB path(-) TAB jellyfin(-) TAB label(-)
    local s p j l
    for s in $(ini_sections); do
        p=$(ini_get "$s" path); j=$(ini_get "$s" jellyfin); l=$(ini_get "$s" label)
        [[ -z "$p" ]] || p=$(path_resolve "$p")
        printf '%s\t%s\t%s\t%s\t%s\n' "$s" "$(ini_get "$s" kind)" "${p:--}" "${j:--}" "${l:--}"
    done
}
libraries_folders() { # the folders every app's mounts follow: the file's, then those leaving (in use, gone from the file): name TAB kind TAB path(-) TAB in|leaving
    local n k p _r; local -A have=()
    while IFS=$'\t' read -r n k p _r; do [[ -n "$n" ]] || continue; have[$n]=1; printf '%s\t%s\t%s\tin\n' "$n" "$k" "$p"; done < <(lib_rows)
    while IFS=$'\t' read -r n k p; do
        [[ -n "$n" && -z "${have[$n]:-}" ]] || continue
        printf '%s\t%s\t%s\tleaving\n' "$n" "$k" "$p"
    done <<<"$(state_get "$LIB_ACTIVE")"
}
lib_host() { # lib_host NAME PATH(-) -> where the folder is on this host
    if [[ "$2" == - ]]; then echo "$(env_get DATA_ROOT)/media/$1"; else echo "$2"; fi
}
lib_arrs() { # lib_arrs KIND -> the arr instances that file into it (an arr type, the kind in its mediastack.kinds through /data)
    render
    kinds_of_json "$RENDERED_JSON" | awk -F'\t' -v k="$1" '$2 == k && $3 == "-" { print $1 }' | sort -u | while read -r s; do
        [[ -n "$(svc_label "$s" mediastack.arrtype)" ]] && echo "$s"
    done
    return 0
}

# ---- the marker as a mount: Docker itself refuses to start a service whose folder is gone ----
# Each service that mounts a folder held to a marker also mounts that folder's
# .mediastack-data file, read-only, never created (create_host_path: false):
# with the file gone — an unmounted drive, a NAS serving an empty export —
# Docker refuses to start it, at boot, on a crash restart or by hand (proven on
# the test box, 20 Dec 2026), and creates nothing in its place. vpn_gen writes
# the mounts into the overlay, from each service's own mounts; the 5-minute
# check (libraries_watch) starts what was held once the marker is back.
DATA_MARKS_DIR=/.mediastack-marks   # where a service sees each marker it needs
data_marks_roots() { # the folders held to a marker, each whose marker is recorded: NAME TAB PATH
    local n p id _s i=0
    [[ -z "$(env_get DATA_ROOT_ID)" ]] || printf 'data-root\t%s\n' "$(abspath "$(env_get DATA_ROOT)")"
    while IFS=$'\t' read -r n _ p _; do
        [[ -n "$n" && "$p" != - && -n "$(state_get "$(lib_id_key "$n")")" ]] || continue
        printf 'lib-%s\t%s\n' "$(printf %s "$n" | tr -c 'A-Za-z0-9._-' _)" "$p"
    done < <(state_get "$LIB_ACTIVE")
    while IFS=$'\t' read -r p id _s; do   # a folder of yours: every service that mounts it, enabled now or later
        [[ -n "$p" && -n "$id" ]] || continue
        i=$((i + 1)); printf 'own-%s\t%s\n' "$i" "$p"
    done < <(state_get "$OWN_FOLDERS")
    return 0
}
data_marks_items() { # data_marks_items BASE-JSON LIBRARY-BINDS -> SERVICE TAB NAME TAB PATH: each marker a service mounts, for a folder it mounts (its own mounts, or a library folder's the overlay adds)
    local bj=$1 lb=$2 name p pfx s line
    while IFS=$'\t' read -r name p; do
        [[ -n "$name" ]] || continue
        pfx="source: $(yaml_dq "$p")"; pfx=${pfx%\"}
        {
            jq -r --arg p "$p" '.services | to_entries[] | select([(.value.volumes // [])[] | select(.type == "bind"
                and (.source == $p or (.source | startswith($p + "/"))))] | length > 0) | .key' <<<"$bj"
            while IFS=$'\t' read -r s line; do
                [[ -n "$s" ]] || continue
                if [[ "$line" == *"$pfx\","* || "$line" == *"$pfx/"* ]]; then echo "$s"; fi
            done <<<"$lb"
        } | sort -u | while read -r s; do printf '%s\t%s\t%s\n' "$s" "$name" "$p"; done
    done < <(data_marks_roots)
}
data_mark_volume() { # data_mark_volume NAME PATH -> the overlay's volume item: PATH's marker, read-only, never created
    printf '      - type: bind   # %s: Docker starts this only while the folder carries its marker\n' "$1"
    printf '        source: %s\n        target: %s\n        read_only: true\n        bind:\n          create_host_path: false\n' \
        "$(yaml_dq "$2/$DATA_MARK")" "$DATA_MARKS_DIR/$1"
}

bind_item() { # bind_item SOURCE TARGET [ro] -> one overlay volume line: a bind Docker never creates (a missing source refuses the start — never a root-owned folder on an empty share)
    printf -- '- {type: bind, source: %s, target: %s%s, bind: {create_host_path: false}}' "$(yaml_dq "$1")" "$(yaml_dq "$2")" "$([[ "${3:-}" == ro ]] && echo ', read_only: true')"
}
data_binds_items() { # data_binds_items BASE-JSON -> SERVICE TAB its overlay line, for each of its own binds below a folder held to a marker: the same bind, never created
    # Docker made a refused service's other missing folders before refusing it, on the empty share (found live, 21 Dec 2026: media/recordings)
    local name p
    while IFS=$'\t' read -r name p; do
        [[ -n "$name" ]] || continue
        jq -r --arg p "$p" --arg m "$p/$DATA_MARK" '.services | to_entries[] | .key as $s | (.value.volumes // [])[]
            | select(.type == "bind" and (.source | startswith($p + "/")) and .source != $m)
            | [$s, .source, .target, (if .read_only then "ro" else "" end)] | @tsv' <<<"$1"
    done < <(data_marks_roots) | while IFS=$'\t' read -r s src tgt ro; do printf '%s\t      %s\n' "$s" "$(bind_item "$src" "$tgt" "$ro")"; done
}

yaml_dq() { # yaml_dq TEXT -> TEXT as a YAML double-quoted scalar compose reads literally ($ as $$)
    local v=${1//\\/\\\\}; v=${v//\"/\\\"}; v=${v//\$/\$\$}; printf '"%s"' "$v"
}

libraries_binds() { # libraries_binds BASE-JSON -> each mount the folders add: SERVICE TAB its overlay line, once (see docs/design-libraries.md, section 4)
    lib_binds_all "$1" | awk '!seen[$0]++'   # an app that both writes and shows a kind (Audiobookshelf's podcasts): one mount
}
lib_binds_all() {
    local bj=$1 droot n k p _st host svc kk tgt ro; droot=$(env_get DATA_ROOT)
    local kl; kl=$(kinds_of_json "$bj")   # service TAB kind TAB path TAB ro|rw: who files into or shows which kind
    while IFS=$'\t' read -r n k p _st; do
        [[ -n "$n" ]] || continue
        host=$(lib_host "$n" "$p")
        while IFS=$'\t' read -r svc kk tgt ro; do
            [[ "$kk" == "$k" ]] || continue
            if [[ "$tgt" != - ]]; then
                # its own mount of the kind's folder: this folder beside it, as that mount is
                printf '%s\t      %s\n' "$svc" "$(bind_item "$host" "${tgt%/*}/$n" "$ro")"
            elif [[ "$p" != - ]]; then
                # through /data: a folder of its own place where the others are (inside the data root, /data shows it already)
                jq -e --arg s "$svc" --arg src "$droot" '[.services[$s].volumes[]? | select(.type == "bind" and .source == $src and .target == "/data")] | length > 0' <<<"$bj" >/dev/null || continue
                printf '%s\t      %s\n' "$svc" "$(bind_item "$host" "/data/media/$n")"
            fi
        done <<<"$kl"
        [[ "$p" != - ]] || continue
        # the apps that see media/ whole (Jellyfin, ErsatzTV): where the others are
        while IFS=$'\t' read -r svc tgt ro; do
            [[ -n "$svc" ]] || continue
            printf '%s\t      %s\n' "$svc" "$(bind_item "$host" "$tgt/$n" "$ro")"
        done < <(jq -r --arg src "$droot/media" '.services | to_entries[] | .key as $s
            | (.value.volumes // [])[] | select(.type == "bind" and .source == $src) | "\($s)\t\(.target)\t\(if .read_only then "ro" else "" end)"' <<<"$bj")
    done < <(libraries_folders)
}

# ---- at up: each folder's own place checked, the leaving ones let go ----
libraries_mark() { # libraries_mark [configure] — each folder ready: the data root's made, a path folder there, marked (lib/datamark.sh), the media group's
    local n k p _j _l key g row; local -a rows
    libraries_require
    # read first, looped after: a loop fed by a redirect gives every command in it
    # that input, and the question about an empty folder found no terminal (the test box, 8 Dec 2026)
    mapfile -t rows < <(lib_rows)
    for row in "${rows[@]}"; do
        IFS=$'\t' read -r n k p _j _l <<<"$row"
        [[ -n "$n" ]] || continue
        if [[ "$p" == - ]]; then data_dir_ensure "$(env_get DATA_ROOT)/media/$n"; continue; fi
        # never made here: a folder missing is a share or drive not mounted, and one made would be on the system disk
        timeout 5 sudo test -d "$p" || die "library folder [$n] ($p) is not there (or did not answer in 5 seconds) — mount its share or drive, or fix custom/libraries.ini. Nothing was started."
        key=$(lib_id_key "$n")
        data_mark_ensure "library folder [$n]" "$p" "folder:$n" "$(state_get "$key")" "${1:-}"
        [[ "$DATA_MARK_ID" == "$(state_get "$key")" ]] || state_set "$key" "$DATA_MARK_ID"
        # imports land as the arrs' users, in the media group: a share has to let it write
        g=$(stat -c '%G %A' "$p" 2>/dev/null || echo "? ?")
        [[ "$g" == "mediacenter "?????w* ]] \
            || warn "library folder [$n] ($p) is '${g% *}' with ${g#* }: the media group (mediacenter) cannot write there — imports into it will fail. A local folder: sudo chgrp -R mediacenter '$p' && sudo chmod -R g+rwX '$p'; a share: its export's ownership (add-mount sets one up right)."
    done
    return 0
}

lib_titles_in() { # lib_titles_in ARR NAME -> its titles in /data/media/NAME, one per line; rc 1 and why when it cannot say
    local s=$1 key out t
    t=$(svc_label "$s" mediastack.arrtype)
    [[ "$(c_state "$(svc_cname "$s")")" == running ]] || { echo "it is not running"; return 1; }
    key=$(arr_key "$s"); [[ -n "$key" ]] || { echo "it has no API key yet"; return 1; }
    out=$(api GET "$(arr_url "$s")/api/$(arr_apiver "$s")/$(arr_meta "$t" titles)" "$key") || { oneline "$out"; return 1; }
    jq -r --arg p "/data/media/$2/" '.[]? | select((.path // "") | startswith($p)) | (.title // .artistName // .path)' <<<"$out"
}

LIB_CHANGED=0   # libraries_retire: 1 when a folder was let go (its mounts go: vpn_gen again)
libraries_retire() { # up: a folder gone from the file is let go once no arr has titles there; refused, naming them, while one has
    local n k p st s titles n_t kept=0; local -a rows=()
    LIB_CHANGED=0
    libraries_require
    while IFS=$'\t' read -r n k p st; do
        [[ "$st" == leaving ]] || continue
        for s in $(lib_arrs "$k"); do
            svc_enabled "$s" || continue
            if ! titles=$(lib_titles_in "$s" "$n"); then
                warn "library folder [$n] left custom/libraries.ini, but $s cannot say what it still has there ($titles) — the folder stays mounted until it can: up again once $s runs"
                kept=1; continue 2
            fi
            [[ -z "$titles" ]] && continue
            n_t=$(wc -l <<<"$titles")
            die "library folder [$n] left custom/libraries.ini, but $s still has $n_t title(s) there: $(head -n5 <<<"$titles" | paste -sd, | sed 's/,/, /g')$( (( n_t > 5 )) && echo ", …").
  An arr whose root folder vanishes marks every title in it missing, and may search for them all again. Move them first (in $s: its Mass Editor, choose them, Root Folder → another, with \"move files\"), or put the section back. Nothing was changed."
        done
        case "$k" in
            music) info "library folder [$n] let go: wire removes its Navidrome library — its tracks there leave Navidrome (play counts and stars too)" ;;
            books|comics|manga|audiobooks|podcasts) info "library folder [$n] let go: Kavita or Audiobookshelf stop showing it — remove it from their libraries too (their libraries are yours)" ;;
            *) info "library folder [$n] let go: wire removes it from the arrs and Jellyfin" ;;
        esac
        rows+=("$n"$'\t'"$k"$'\t'"$p")
        # what wire put it in, to take it out of: the kind's arrs, Jellyfin's library of it, Navidrome's
        for s in $(lib_arrs "$k"); do lib_retired_add "$s" "$n"; done
        [[ -z "$(lib_arrs "$k")" ]] || lib_retired_add jellyfin "$n"
        [[ "$k" != music ]] || lib_retired_add navidrome "$n"
        [[ "$p" == - ]] || state_del "$(lib_id_key "$n")"
    done < <(libraries_folders)
    local active=""; active=$(lib_rows | cut -f1-3)
    if (( kept )); then   # still in use: kept with the file's
        active+=$'\n'$(libraries_folders | awk -F'\t' '$4 == "leaving"' | cut -f1-3 | grep -vxF -f <(printf '%s\n' "${rows[@]}" ) || true)
    fi
    active=$(awk 'NF' <<<"$active")
    [[ "$active" == "$(awk 'NF' <<<"$(state_get "$LIB_ACTIVE")")" ]] && return 0
    if [[ -n "$active" ]]; then state_set "$LIB_ACTIVE" "$active"; else state_del "$LIB_ACTIVE"; fi
    # shellcheck disable=SC2034  # read by up (mediastack.sh)
    (( ${#rows[@]} == 0 )) || LIB_CHANGED=1
}

# ---- while running: a drive or share gone ----
lib_mount_services() { # lib_mount_services HOST-DIR [all] -> the running services that mount it or inside it, read-only too, from the render; all: the enabled ones, running or not
    # a reader too: a library scan of an empty folder drops every title it cannot see (Jellyfin: its metadata, trickplay, collections)
    local d=$1 s
    for s in $(jq -r --arg d "$d" '.services | to_entries[] | select([(.value.volumes // [])[] | select(.type == "bind"
        and (.source == $d or (.source | startswith($d + "/"))))] | length > 0) | .key' <<<"$RENDERED_JSON" | sort); do
        if [[ "${2:-}" == all ]]; then svc_enabled "$s" && echo "$s"
        else [[ "$(c_state "$(svc_cname "$s")")" == running ]] && echo "$s"; fi
    done
    return 0
}
libraries_held() { state_get "$LIB_HELD" | cut -f2 | tr ' ' '\n' | awk 'NF' | sort -u; }   # the services the check holds stopped
lib_folder_held() { # lib_folder_held NAME — rc 0 when the 5-minute check holds the folder NAME (DATA_ROOT, [n], "<svc>'s folder"): its services stopped
    awk -F'\t' -v n="$1" '$1 == n { f = 1 } END { exit !f }' <<<"$(state_get "$LIB_HELD")"
}

libraries_watch() { # the 5-minute check (vpn-watch): a data drive or library share gone — every service mounting it held stopped, ops told once; back: they start again
    local n p role want why held svcs running refused cause fix line rows=() s back=() start=() vpn=() still
    local -A gone=()
    render
    held=$(state_get "$LIB_HELD")   # folder TAB its services
    rows+=("DATA_ROOT"$'\t'"$(env_get DATA_ROOT)"$'\t'"data-root"$'\t'"$(env_get DATA_ROOT_ID)")
    while IFS=$'\t' read -r n _ p _; do
        [[ -n "$n" && "$p" != - ]] || continue
        rows+=("[$n]"$'\t'"$p"$'\t'"folder:$n"$'\t'"$(state_get "$(lib_id_key "$n")")")
    done < <(state_get "$LIB_ACTIVE")
    while IFS=$'\t' read -r p want s; do rows+=("$s's folder"$'\t'"$p"$'\t'"own:$s"$'\t'"$want"); done < <(own_folder_rows)
    for line in "${rows[@]}"; do
        IFS=$'\t' read -r n p role want <<<"$line"
        [[ -n "$want" ]] || continue
        why=$(data_mark_verify "$p" "$role" "$want") && why=""
        [[ -n "$why" ]] || continue
        gone[$n]=1   # gone or hung: what it holds stays held
        if [[ "$why" == "its marker could not be read"* ]]; then   # a share that hangs: reads there wait, they see nothing missing
            warn "$n ($p): $(head -n1 <<<"$why")"; continue
        fi
        awk -F'\t' -v n="$n" '$1 == n { f = 1 } END { exit !f }' <<<"$held" && continue   # told already
        svcs=$(lib_mount_services "$p" all | paste -sd' ')
        running=$(lib_mount_services "$p" | paste -sd' ')
        refused=$(comm -23 <(tr ' ' '\n' <<<"$svcs" | awk 'NF' | sort) <(tr ' ' '\n' <<<"$running" | awk 'NF' | sort) | paste -sd' ')
        if [[ -n "$running" ]]; then
            # shellcheck disable=SC2046  # container names, one word each
            sudo docker stop $(for s in $running; do svc_cname "$s"; done) >/dev/null || warn "$n: could not stop all of: $running"   # gate-ok: a write there lands on the system disk, a scan there drops the library
            # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
            INSPECT_JSON=""
        fi
        held=$(awk 'NF' <<<"$held"$'\n'"$n"$'\t'"$svcs")
        # the notice: what is wrong, who waits, how to bring it back — said once, not the terminal's "then retry"
        if [[ "$why" == "it has no marker"* ]]; then cause="has no marker: its drive or share is not mounted there"; fix="To bring it back: $(data_mount_hint "$p")."
        else cause=$(head -n1 <<<"$why" | sed -E 's/^it //; s/\.? *Mount the right one.*$//'); fix="Mount the right drive there."; fi
        notify ops "Media folder missing" "$n ($p) $cause.${running:+ Stopped: $running.}${refused:+ Not started (Docker refuses them while it is missing): $refused.}${svcs:+ They start again on their own once it is back (checked every 5 minutes); until then nothing writes to the system disk and no library scan runs.} $fix" failure
        warn "$n ($p): $(head -n1 <<<"$why") — held stopped: ${svcs:-nothing mounts it}"
    done
    # back: each folder held for that is there again; its services start, unless another folder they need is still gone
    while IFS=$'\t' read -r n svcs; do
        [[ -n "$n" && -z "${gone[$n]:-}" ]] && back+=("$n"$'\t'"$svcs")
    done <<<"$held"
    if (( ${#back[@]} )); then
        held=$(awk -F'\t' 'NR == FNR { b[$1] = 1; next } NF && !($1 in b)' <(printf '%s\n' "${back[@]}") - <<<"$held")
        still=" $(cut -f2 <<<"$held" | paste -sd' ') "
        local -A isvpn=(); for s in $(vpn_group); do isvpn[$s]=1; done
        for line in "${back[@]}"; do
            for s in ${line#*$'\t'}; do
                [[ "$still" != *" $s "* ]] || continue
                if [[ -n "${isvpn[$s]:-}" ]]; then vpn+=("$s"); else start+=("$s"); fi
            done
        done
        mapfile -t start < <(printf '%s\n' "${start[@]}" | awk 'NF && !seen[$0]++')
        # the VPN group's: no longer held, the supervisor starts them next, through the gate (vpn_supervise)
        local names=""; for line in "${back[@]}"; do names+="${names:+, }${line%%$'\t'*}"; done
        if (( ${#start[@]} )) && ! DC up -d --no-recreate "${start[@]}" >/dev/null; then   # gate-ok: starts only what this check held stopped; --no-recreate touches nothing running
            notify ops "Media folder back — start failed" "$names there again, but these did not start: ${start[*]}. Run ./mediastack.sh up." failure
            warn "back, but could not start: ${start[*]} — ./mediastack.sh up"
        else
            for line in "${back[@]}"; do
                n=${line%%$'\t'*}
                notify ops "Media folder back" "$n is there again. ${start[*]:+Started: ${start[*]}.}${vpn[*]:+ Behind the VPN, started next through its gate: ${vpn[*]}.}" info
            done
            info "back: ${start[*]:-} ${vpn[*]:-}"
        fi
    fi
    if [[ -n "$held" ]]; then state_set "$LIB_HELD" "$held"; else state_del "$LIB_HELD"; fi
}

lib_wire_load() { # wire: the file read, or said and nothing done with it
    libraries_load && return 0
    wfail "custom/libraries.ini has $(( ${#INI_PROBLEMS[@]} )) problem(s) — its folders left as they are in the apps (./mediastack.sh up lists them)"
    return 1
}

# ---- doctor: the folders, the pool, and hardlinks and moves proven ----
LIB_RESERVED=(media torrent usenet recycle intake .staging jellyfin "$DATA_MARK")   # the stack's names at the top of DATA_ROOT (docs/design-libraries.md, section 1); the rest is yours

# a pool (mergerfs): its settings read from its process — FUSE shows none of them in the mount table
pool_args() { # pool_args MOUNTPOINT -> the mergerfs command line that mounts it; rc 1 when none does
    local mp=$1 pid args
    for pid in $(pgrep -x mergerfs 2>/dev/null || true); do
        args=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null) || continue
        [[ " $args" == *" $mp "* || "$args" == *" $mp" ]] && { echo "$args"; return 0; }
    done
    return 1
}
pool_opt() { # pool_opt ARGS NAME -> its value among the -o options (none: empty)
    grep -oE -- "(^|[ ,])$2=[^ ,]+" <<<"$1" | sed -n 1p | sed -E 's/^[ ,]//; s/^[^=]*=//'
}
pool_branches() { # pool_branches ARGS -> each member drive's folder, a glob expanded
    local b w; w=$(awk '{ for (i = 2; i <= NF; i++) if ($i !~ /^-/ && $(i-1) != "-o" && $i ~ /^\//) { print $i; exit } }' <<<"$1")
    local IFS=:; for b in $w; do b=${b%%=*}; compgen -G "$b" || echo "$b"; done
}
pool_member_targets() { # disk_targets' rows for a pooled DATA_ROOT's member drives
    local mp args b; path_in_hung "$(env_get DATA_ROOT)" && return 0
    mp=$(with_limit findmnt -rn -o TARGET --target "$(env_get DATA_ROOT)" 2>/dev/null) || return 0
    [[ "$(fstype_of "$mp")" == fuse.mergerfs ]] || return 0
    args=$(pool_args "$mp") || return 0
    while IFS= read -r b; do [[ -n "$b" ]] && printf 'pool member %s\t%s\n' "$b" "$b"; done < <(pool_branches "$args")
    return 0
}

kernel_at_least() { # kernel_at_least MAJOR MINOR — rc 0 when the running kernel is that version or newer
    local ma mi
    IFS=. read -r ma mi _ <<<"$(uname -r)"; mi=${mi%%[!0-9]*}
    [[ "$ma" =~ ^[0-9]+$ && "$mi" =~ ^[0-9]+$ ]] || return 1
    (( ma > $1 || (ma == $1 && mi >= $2) ))
}
_doctor_pool() { # DATA_ROOT on a mergerfs pool: the settings that keep hardlinks, moves and qBittorrent working, and the boot order
    local mp args create files unit fs
    mp=$(with_limit findmnt -rn -o TARGET --target "$(env_get DATA_ROOT)" 2>/dev/null) || return 0
    [[ "$(fstype_of "$mp")" == fuse.mergerfs ]] || return 0
    if ! args=$(pool_args "$mp"); then
        warn "DATA_ROOT is on a mergerfs pool ($mp), but no mergerfs process names it — its settings could not be read"; return 0
    fi
    create=$(pool_opt "$args" category.create); files=$(pool_opt "$args" cache.files)
    case "$create" in
        mfs|lfs|lus|rand|pfrd|"") ok "pool $mp: new files go by '${create:-its default}' — a folder is made on the drive a file is already on, so imports stay hardlinks" ;;
        ep*|msp*) warn "pool $mp: category.create=$create keeps each title on one drive, but an import onto a drive its download is not on is a copy — the stack's recommendation is category.create=mfs (docs/design-libraries.md, section 5)" ;;
        *) warn "pool $mp: category.create=$create — the stack's recommendation is mfs (docs/design-libraries.md, section 5)" ;;
    esac
    if [[ "$files" =~ ^(partial|full|auto-full|per-process)$ ]]; then ok "pool $mp: cache.files=$files — download clients can map their files"
    elif kernel_at_least 6 6; then
        # since Linux 6.6 FUSE gives a file the page cache when a program maps it (mergerfs's quickstart: off is its choice there)
        ok "pool $mp: cache.files=${files:-off} on Linux $(uname -r) — the kernel caches a file a download client maps"
    elif svc_enabled qbittorrent || svc_enabled transmission; then
        d_fail "pool $mp: cache.files=${files:-off} on Linux $(uname -r)" "qBittorrent and Transmission map files into memory, which a mergerfs pool on a kernel before 6.6 refuses without a page cache — their downloads fail" "add cache.files=auto-full to the pool's options in /etc/fstab, then remount it (stop the stack first: ./mediastack.sh down)"
    else warn "pool $mp: cache.files=${files:-off} on Linux $(uname -r) — a download client that maps files (qBittorrent, Transmission) would fail on it before kernel 6.6; auto-full is the stack's recommendation there"; fi
    # Docker starts the containers at boot: a pool mounted after it, and they would write into the empty mountpoint —
    # unless the data root's marker holds them (section 8: Docker refuses each until it is there, the 5-minute check starts them)
    unit=$(systemd-escape -p --suffix=mount "$mp")
    fs=$(findmnt -rn --fstab -o OPTIONS --target "$mp" 2>/dev/null || true)
    if [[ " $(systemctl show -p After --value docker.service 2>/dev/null) " == *" $unit "* ]]; then ok "pool $mp: mounted before Docker starts (docker.service is after $unit)"
    elif [[ -n "$fs" && ",$fs," != *",nofail,"* && ",$fs," != *",x-systemd.automount,"* && ",$fs," != *",noauto,"* ]]; then ok "pool $mp: an fstab mount at boot, before Docker"
    elif [[ -n "$(env_get DATA_ROOT_ID)" ]]; then ok "pool $mp: may mount after Docker starts — its marker holds every app that uses it until it is there, and the 5-minute check starts them"
    else
        d_fail "pool $mp: nothing makes Docker wait for it at boot" "Docker restarts the containers as it starts: before the pool, they write into the empty folder under it, on the system disk" "drop nofail/noauto/automount from its fstab line, or: sudo systemctl edit docker.service → [Unit] RequiresMountsFor=$mp"
    fi
}

lib_probe() { # lib_probe ARR DIR... -> per folder (as ARR sees it): DIR TAB link TAB move — same, copy, or refused: why
    local s=$1; shift
    # shellcheck disable=SC2016  # the container's shell expands these
    sudo docker exec -u "$(env_get "$(uvar "$s")_UID"):$(env_get MEDIA_GROUP_GID)" "$(svc_cname "$s")" sh -c '
        src=/data/torrent/.mediastack-probe.$$; mv_to=/data/torrent/.mediastack-probe-moved.$$
        echo probe > "$src" || exit 3
        for d in "$@"; do
            t="$d/.mediastack-probe.$$"
            if err=$(ln "$src" "$t" 2>&1); then l=same
            else l="refused: $err"; cp "$src" "$t" 2>/dev/null || { printf "%s\t%s\t-\n" "$d" "$l"; continue; }; fi
            i=$(stat -c %i "$t")
            if err=$(mv "$t" "$mv_to" 2>&1); then
                if [ "$(stat -c %i "$mv_to")" = "$i" ]; then v=same; else v=copy; fi; rm -f "$mv_to"
            else v="refused: $err"; rm -f "$t"; fi
            printf "%s\t%s\t%s\n" "$d" "$l" "$v"
        done
        rm -f "$src" "$mv_to"' _ "$@" 2>&1
}

_doctor_libraries() {
    hr "doctor: library folders"
    if path_in_hung "$(env_get DATA_ROOT)"; then info "skipped: the data root does not answer — a hung share (its FAIL is above); the folders and the hardlink probe are checked once it is back"; return 0; fi
    local e top owner="" n k p _j _l why s dirs line d l v mnt
    if ! libraries_load; then
        d_fail "custom/libraries.ini has $(( ${#INI_PROBLEMS[@]} )) problem(s)" "$(printf '%s; ' "${INI_PROBLEMS[@]}")" "fix them (docs/design-libraries.md, section 4) — up refuses to start until then"
        return 0
    fi
    # the top of DATA_ROOT: the stack's names, and yours, never touched
    while IFS= read -r e; do
        top=${e##*/}
        [[ " ${LIB_RESERVED[*]} " == *" $top "* ]] || owner+="${owner:+, }$top"
    done < <(sudo find "$(env_get DATA_ROOT)" -mindepth 1 -maxdepth 1 2>/dev/null | sort)
    [[ -z "$owner" ]] || info "DATA_ROOT holds folders of yours: $owner — the stack never touches them (its own: ${LIB_RESERVED[*]})"
    _doctor_pool
    local -A path_of=() kinds_of=()
    while IFS=$'\t' read -r n k p _j _l; do
        [[ -n "$n" ]] || continue
        path_of[$n]=$p; kinds_of[$n]=$k
        if [[ "$p" == - ]]; then ok "[$n] ($k): DATA_ROOT/media/$n, on the data drive"; continue; fi
        if path_in_hung "$p"; then d_fail "[$n] ($k): $p does not answer — a hung share" "everything that looks at it waits; its apps cannot read or write there" "bring the share back (its NAS, its network); if it is gone for good: sudo umount -l $p"; continue; fi
        if why=$(data_mark_verify "$p" "folder:$n" "$(state_get "$(lib_id_key "$n")")"); then
            [[ -n "$(state_get "$(lib_id_key "$n")")" ]] && ok "[$n] ($k): $p carries its marker" || info "[$n] ($k): $p — not marked yet: the next up marks it"
        else
            d_fail "[$n] ($k): $p — $(head -n1 <<<"$why")" "the apps writing there would write to whatever is under it" "mount it, then: ./mediastack.sh up (a new drive that is the right one: ./mediastack.sh configure marks it)"
        fi
        mnt=$(with_limit findmnt -rn -o TARGET --target "$p" 2>/dev/null || true)
        if [[ "$(fstype_of "$p")" =~ ^(nfs|nfs4|cifs|smb3)$ ]] && ! fstab_marked | cut -f1 | grep -xF -- "$mnt" >/dev/null; then
            warn "[$n]: $p is on a share add-mount did not set up ($mnt) — without its automount and its locked empty folder, a share down at boot leaves the apps writing to the system disk (./mediastack.sh add-mount)"
        fi
        if [[ "$(fstype_of "$(env_get DATA_ROOT)")" == fuse.mergerfs && ! "$(fstype_of "$p")" =~ ^(nfs|nfs4|cifs|smb3|fuse.*)$ ]]; then
            warn "[$n]: $p is a local drive while DATA_ROOT is a pool — add the drive to the pool instead: then [$n] needs no path, and imports there stay hardlinks"
        fi
        case "$k" in
            books|comics|manga) info "[$n]: Kavita shows it at /$n once you add it to a library (its libraries are yours)" ;;
            audiobooks|podcasts) info "[$n]: Audiobookshelf shows it at /$n once you add it to a library's folders (its libraries are yours)" ;;
        esac
    done < <(lib_rows)
    # hardlinks and moves, proven: in each running arr, its main folder and its kind's extra ones
    for s in $(arr_instances); do
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || { info "$s: not running — hardlinks and moves not proven"; continue; }
        k=$(arr_kind "$s"); dirs=$(svc_label "$s" mediastack.rootfolder)
        for n in "${!kinds_of[@]}"; do [[ "${kinds_of[$n]}" == "$k" ]] && dirs+=" /data/media/$n"; done
        # shellcheck disable=SC2086  # folder paths without spaces: section names and folder settings
        line=$(lib_probe "$s" $dirs) || { warn "$s: the hardlink and move probe did not run — $(oneline "$line")"; continue; }
        while IFS=$'\t' read -r d l v; do
            [[ -n "$d" ]] || continue
            n=${d#/data/media/}
            if [[ "$l" == same && "$v" == same ]]; then ok "$s: $d — imports are hardlinks, moves are instant"
            elif [[ -n "${path_of[$n]:-}" && "${path_of[$n]}" != - ]]; then
                info "$s: $d is a mount of its own — imports and deletes there are copies (expected for a path folder)"
            else
                d_fail "$s: $d — hardlink ${l}, move ${v}" "imports there copy every download (twice the space while it seeds) and deletes copy into the recycle bin" "keep everything under DATA_ROOT on one filesystem and one mount (a second mount inside /data splits it; on a pool: category.create=mfs) — docs/design-libraries.md, section 6"
            fi
        done <<<"$line"
    done
}

libraries_mounts_check() { # libraries_mounts_check [held-ok] — require_mounts: each folder of its own place in use carries its marker (none recorded yet: it is there) — or die: a start, an update or a restore would write to the system disk; held-ok: one the 5-minute check holds is said and passed
    local held_ok=${1:-} n p want why
    while IFS=$'\t' read -r n _ p; do
        [[ -n "$n" && "$p" != - ]] || continue
        want=$(state_get "$(lib_id_key "$n")")
        if [[ -n "$want" ]]; then
            if ! why=$(data_mark_verify "$p" "folder:$n" "$want"); then
                [[ "$held_ok" == held-ok ]] && lib_folder_held "[$n]" || die "library folder [$n] ($p): $why"
                warn "library folder [$n] ($p): $(head -n1 <<<"$why") — what mounts it stays held; this goes on without it"
            fi
        else
            timeout 5 sudo test -d "$p" || die "library folder [$n] ($p) is not there (or did not answer in 5 seconds) — mount its share or drive, then retry."
        fi
    done < <(state_get "$LIB_ACTIVE")
    while IFS=$'\t' read -r p want n; do
        if ! why=$(data_mark_verify "$p" "own:$n" "$want"); then
            [[ "$held_ok" == held-ok ]] && lib_folder_held "$n's folder" || die "$n's folder ($p): $why"
            warn "$n's folder ($p): $(head -n1 <<<"$why") — $n stays held; this goes on without it"
        fi
    done < <(own_folder_rows)
    return 0
}
