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
    droot=$(realpath -m "$(env_get DATA_ROOT)")
    for s in $(ini_sections); do
        at="$shown:${INI_LINE[$s]}: [$s]"
        k=$(ini_get "$s" kind); p=$(ini_get "$s" path); j=$(ini_get "$s" jellyfin); l=$(ini_get "$s" label)
        [[ -z "${main[$s]:-}" ]] || ini_problem "$at is the name of a main folder (media/$s, ${main[$s]}) — give it a name of its own"
        [[ -z "$j" || "$(kind_field "$k" 6)" == yes ]] || ini_problem "$at sets jellyfin, but $k is not a video kind — Jellyfin's video libraries take $(kind_rows | awk -F'\t' '$6 == "yes" { print $1 }' | paste -sd' ')"
        [[ -z "$l" || "$j" == own || "$k" == music ]] || ini_problem "$at sets a label, but it has no library of its own to name (jellyfin = own, or music)"
        [[ -n "$p" ]] || continue
        [[ "$p" == /* ]] || { ini_problem "$at path = $p — want a full path, from /"; continue; }
        p=$(realpath -m "$p")
        [[ "$p" != / ]] || { ini_problem "$at path = / — want a folder of its own"; continue; }
        for r in "${ROOTS[@]}"; do
            r=$(env_get "$r"); [[ -n "$r" ]] || continue; r=$(realpath -m "$r")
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

libraries_require() { # libraries_load, or die listing every problem: nothing is used from a file with one
    libraries_load && return 0
    die "custom/libraries.ini has $(( ${#INI_PROBLEMS[@]} )) problem(s) — nothing was used from it:
$(printf '  %s\n' "${INI_PROBLEMS[@]}")
  Fix them (docs/design-libraries.md, section 4), then retry."
}
