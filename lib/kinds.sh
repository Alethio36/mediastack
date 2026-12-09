#!/usr/bin/env bash
# lib/kinds.sh — the kinds of media (lib/kinds.tsv): their names, folders and
# download folders, read from the one table. Sourced by the entrypoint;
# relies on lib/common.sh's env_get and die.

KINDS_FILE="$SCRIPT_DIR/lib/kinds.tsv"

kind_rows() { grep -vE '^(#|[[:space:]]*$)' "$KINDS_FILE"; }   # kind TAB setting TAB category TAB writers TAB readers TAB video
kinds() { kind_rows | cut -f1; }
kind_field() { kind_rows | awk -F'\t' -v k="$1" -v c="$2" '$1 == k { print $c }'; }   # kind_field KIND COLUMN-NUMBER
kind_dir() { # kind_dir KIND -> its folder's name under DATA_ROOT/media
    local s; s=$(kind_field "$1" 2)
    [[ -n "$s" ]] || die "kind_dir: '$1' is not a kind in lib/kinds.tsv"
    env_get "$s"
}
kind_categories() { kind_rows | awk -F'\t' '$3 != "-" { print $3 }'; }   # every kind's download folder under DATA_ROOT/torrent
