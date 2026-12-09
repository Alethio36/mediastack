#!/usr/bin/env bash
# lib/kinds.sh — the kinds of media: the stack's (lib/kinds.tsv) and yours
# (custom/kinds.tsv), their names, folders and download folders; and which app
# files into or shows which, from each service's mediastack.kinds label.
# Sourced by the entrypoint; relies on lib/common.sh's env_get and die.

KINDS_FILE="$SCRIPT_DIR/lib/kinds.tsv"
KINDS_USER_FILE="$CUSTOM_DIR/kinds.tsv"   # yours: kinds the stack does not ship, same columns

kind_rows() { # kind TAB setting TAB category TAB video — the stack's, then yours
    grep -hvE '^(#|[[:space:]]*$)' "$KINDS_FILE"
    [[ ! -f "$KINDS_USER_FILE" ]] || grep -hvE '^(#|[[:space:]]*$)' "$KINDS_USER_FILE" || true
}
kinds() { kind_rows | cut -f1; }
kind_field() { kind_rows | awk -F'\t' -v k="$1" -v c="$2" '$1 == k && !f { print $c; f = 1 }'; }   # kind_field KIND COLUMN-NUMBER (2 setting, 3 category, 4 video)
kind_dir() { # kind_dir KIND -> its folder's name under DATA_ROOT/media
    local s; s=$(kind_field "$1" 2)
    [[ -n "$s" ]] || die "kind_dir: '$1' is not a kind (lib/kinds.tsv, custom/kinds.tsv)"
    env_get "$s"
}
kind_categories() { kind_rows | awk -F'\t' '$3 != "-" { print $3 }'; }   # every kind's download folder under DATA_ROOT/torrent

kinds_problems() { # what is wrong with custom/kinds.tsv, one line each (none: nothing)
    [[ -f "$KINDS_USER_FILE" ]] || return 0
    local n=0 line k s c v extra; local -A seen=() cat=()
    while IFS=$'\t' read -r k s c v extra; do
        [[ -n "$k" ]] || continue
        seen[$k]=stack; [[ "$c" == - ]] || cat[$c]=$k
    done < <(grep -hvE '^(#|[[:space:]]*$)' "$KINDS_FILE")
    while IFS= read -r line; do
        n=$((n + 1))
        [[ -n "${line//[[:space:]]/}" && "$line" != \#* ]] || continue
        IFS=$'\t' read -r k s c v extra <<<"$line"
        if [[ -n "$extra" || -z "$v" ]]; then echo "custom/kinds.tsv:$n: four TAB-separated columns: kind, setting, category (or -), video (yes or no)"; continue; fi
        [[ "$k" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || echo "custom/kinds.tsv:$n: '$k' is not a kind's name: lower case, digits and -"
        if [[ "${seen[$k]:-}" == stack ]]; then echo "custom/kinds.tsv:$n: $k is the stack's kind already — yours add kinds, never change the stack's"
        elif [[ -n "${seen[$k]:-}" ]]; then echo "custom/kinds.tsv:$n: $k is there twice"; fi
        seen[$k]=${seen[$k]:-yours}
        [[ "$s" =~ ^[A-Z][A-Z0-9_]*$ ]] || echo "custom/kinds.tsv:$n: '$s' is not a setting's name (upper case, digits, _)"
        [[ -n "${ENV_DEFAULT[$s]+x}" ]] || echo "custom/kinds.tsv:$n: its setting $s is declared nowhere — add it to your service's env.tsv (dirname, default $k)"
        if [[ "$c" != - ]]; then
            [[ "$c" =~ ^[a-z0-9][a-z0-9-]*$ ]] || echo "custom/kinds.tsv:$n: '$c' is not a download folder's name"
            [[ -z "${cat[$c]:-}" ]] || echo "custom/kinds.tsv:$n: the download folder $c is ${cat[$c]}'s already"
            cat[$c]=$k
        fi
        [[ "$v" == yes || "$v" == no ]] || echo "custom/kinds.tsv:$n: its video column says '$v' — yes or no"
    done < "$KINDS_USER_FILE"
}
kinds_require() { # custom/kinds.tsv held to the rules, or die listing every problem
    local p; p=$(kinds_problems)
    [[ -z "$p" ]] || die "custom/kinds.tsv has $(wc -l <<<"$p") problem(s) — nothing was used from it:
$(sed 's/^/  /' <<<"$p")"
}

# mediastack.kinds: "<kind>[:<path>[:ro]] …" on a service — a kind alone: it
# files into it through its /data mount (the whole data root: an importer);
# with a path: its own mount of the kind's folder there, :ro when it only shows it
kinds_label_rows() { # kinds_label_rows LABEL-VALUE -> kind TAB path(-) TAB ro|rw, one per entry
    local e k p
    for e in $1; do
        k=${e%%:*}; p=-
        [[ "$e" == *:* ]] && p=${e#*:}
        if [[ "$p" == *:ro ]]; then printf '%s\t%s\tro\n' "$k" "${p%:ro}"
        elif [[ "$p" == - ]]; then printf '%s\t-\trw\n' "$k"
        else printf '%s\t%s\trw\n' "$k" "$p"; fi
    done
}
kinds_of_json() { # kinds_of_json RENDER-JSON -> service TAB kind TAB path(-) TAB ro|rw for every service's mediastack.kinds
    local s v
    while IFS=$'\t' read -r s v; do
        [[ -n "$s" ]] || continue
        kinds_label_rows "$v" | sed "s/^/$s\t/"
    done < <(jq -r '.services | to_entries[] | select(.value.labels["mediastack.kinds"] != null) | "\(.key)\t\(.value.labels["mediastack.kinds"])"' <<<"$1")
}
