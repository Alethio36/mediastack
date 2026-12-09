#!/usr/bin/env bash
# lib/labels.sh — the label catalogue (lib/labels.tsv): every mediastack.*
# label, what its value is, which new-service step writes it. Sourced by the
# entrypoint and by check-registries (standalone: it needs nothing else).

LABELS_FILE="${SCRIPT_DIR:-.}/lib/labels.tsv"

label_rows() { grep -vE '^(#|[[:space:]]*$)' "$LABELS_FILE"; }   # label TAB value TAB asked TAB meaning
label_field() { label_rows | awk -F'\t' -v l="$1" -v c="$2" '$1 == l && !f { print $c; f = 1 }'; }   # label_field LABEL COLUMN (2 value, 3 asked, 4 meaning)

label_value_ok() { # label_value_ok TYPE VALUE — rc 0 when VALUE is one of TYPE (lib/labels.tsv's value column)
    local t=$1 v=$2 e
    case "$t" in
        true)     [[ "$v" == true ]] ;;
        bool)     [[ "$v" == true || "$v" == false ]] ;;
        enum:*)   [[ "|${t#enum:}|" == *"|$v|"* ]] ;;
        text)     [[ -n "$v" && "$v" != *$'\n'* ]] ;;
        port)     [[ "$v" =~ ^[0-9]+$ ]] && (( v >= 1 && v <= 65535 )) ;;
        ports)    [[ -n "$v" ]] || return 1
                  for e in $v; do
                      [[ "$e" =~ ^(([0-9]+):)?([0-9]+)/(tcp|udp)$ ]] && (( BASH_REMATCH[3] >= 1 && BASH_REMATCH[3] <= 65535 )) || return 1
                      [[ -z "${BASH_REMATCH[2]}" ]] || (( BASH_REMATCH[2] >= 1 && BASH_REMATCH[2] <= 65535 )) || return 1
                  done ;;
        name)     [[ "$v" =~ ^[a-z0-9][a-z0-9_-]*$ ]] ;;
        names)    [[ -n "$v" ]] || return 1; for e in $v; do [[ "$e" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || return 1; done ;;
        path)     [[ "$v" =~ ^/[^[:space:]]*$ ]] ;;
        paths)    [[ -n "$v" ]] || return 1; for e in $v; do [[ "$e" =~ ^/?[^[:space:]]+$ ]] || return 1; done ;;
        regex)    [[ -n "$v" ]] && { printf '' | grep -E -- "$v" >/dev/null 2>&1; (( $? < 2 )); } ;;
        number)   [[ "$v" =~ ^[0-9]+$ ]] ;;
        hash)     [[ "$v" =~ ^[0-9a-f]+$ ]] ;;
        kinds)    [[ -n "$v" ]] || return 1
                  for e in $v; do [[ "$e" =~ ^[a-z0-9][a-z0-9-]*(:/[^:[:space:]]*(:ro)?)?$ ]] || return 1; done ;;
        header)   [[ "$v" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] ;;
        settings) [[ -n "$v" ]] || return 1; for e in $v; do [[ "$e" =~ ^[A-Z][A-Z0-9_]*$ ]] || return 1; done ;;
        *)        return 2 ;;   # a type lib/labels.tsv names and this does not know: a bug
    esac
}

label_problems() { # label_problems WHERE < "label TAB value" lines -> one line per label unknown or of the wrong value
    local where=$1 l v t
    while IFS=$'\t' read -r l v; do
        [[ -n "$l" && "$l" == mediastack.* ]] || continue
        t=$(label_field "$l" 2)
        if [[ -z "$t" ]]; then echo "$where: $l is no label of the stack (lib/labels.tsv) — a typo?"; continue; fi
        label_value_ok "$t" "$v" || echo "$where: $l: \"$v\" — want $t"
    done
}
