#!/usr/bin/env bash
# lib/ini.sh — the one format for the files you write that list things
# (custom/libraries.ini today; the backup destinations next). One parser and
# one checker, strict: a file with any problem is never half-used.
#
#   # a comment (a line starting with #)
#   [name]          a section: lower case, digits and -, 1-31 long, first a letter or digit
#   key = value     the rest of the line, trimmed: no quotes, no escapes, no comment after it
#
# Each file has a schema beside its code (key TAB type TAB required|optional
# TAB what it is), its types .env's (env_type_ok), or one a file's code adds
# as ini_type_<type> (rc 0 when a value is one) with ini_expect_<type> (what
# one looks like). No secrets: a value that would be one names a .env setting.
# Sourced by the entrypoint; relies on lib/env.sh (env_type_ok, env_type_expect).

INI_ROWS=()             # after ini_load: section TAB key TAB value, in the file's order
declare -A INI_LINE=()  # section -> its [section] line; "section key" -> the key's line
INI_PROBLEMS=()         # what ini_load found, one line each: FILE:LINE: what

ini_type_ok() { # ini_type_ok TYPE VALUE
    if declare -F "ini_type_$1" >/dev/null; then "ini_type_$1" "$2"; else env_type_ok "$1" "$2"; fi
}
ini_type_expect() { # ini_type_expect TYPE -> what a value of it looks like
    if declare -F "ini_expect_$1" >/dev/null; then "ini_expect_$1"; else env_type_expect "$1"; fi
}
ini_problem() { INI_PROBLEMS+=("$1"); }   # ini_problem "FILE:LINE: what"

ini_load() { # ini_load FILE SCHEMA [SHOWN-AS] — rc 0: INI_ROWS and INI_LINE filled; rc 1: INI_PROBLEMS lists every problem, INI_ROWS empty
    local file=$1 schema=$2 shown=${3:-$1} line n=0 sect="" k v re_sect re_kv t
    INI_ROWS=(); INI_LINE=(); INI_PROBLEMS=()
    local -A type=() need=()
    while IFS=$'\t' read -r k t v _; do
        [[ -n "$k" && "$k" != \#* ]] || continue
        [[ "$t" != secret ]] || die "$schema: '$k' is a secret — a file of this kind holds none, it names a .env setting (a bug)"
        type[$k]=$t; need[$k]=$v
    done < "$schema"
    (( ${#type[@]} )) || die "$schema: no keys read (a bug)"
    re_sect='^\[(.*)\][[:space:]]*$'
    re_kv='^([A-Za-z0-9_.-]+)[[:space:]]*=[[:space:]]*(.*)$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"   # trimmed (a Windows line end too)
        [[ -z "$line" || "$line" == \#* ]] && continue
        if [[ "$line" =~ $re_sect ]]; then
            sect=${BASH_REMATCH[1]}
            if [[ ! "$sect" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]]; then
                ini_problem "$shown:$n: [$sect] is not a name: lower case, digits and -, up to 31, first a letter or digit"; sect="!"
            elif [[ -n "${INI_LINE[$sect]:-}" ]]; then
                ini_problem "$shown:$n: [$sect] is there twice (line ${INI_LINE[$sect]} too)"; sect="!"
            else
                INI_LINE[$sect]=$n
            fi
            continue
        fi
        if [[ ! "$line" =~ $re_kv ]]; then
            ini_problem "$shown:$n: neither a [section], a key = value nor a # comment: $line"; continue
        fi
        k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}
        [[ "$sect" != "!" ]] || continue   # under a refused section: that one problem is enough
        [[ -n "$sect" ]] || { ini_problem "$shown:$n: '$k' comes before any [section]"; continue; }
        [[ -n "${type[$k]:-}" ]] || { ini_problem "$shown:$n: [$sect] has '$k', which is not a key here (keys: $(printf '%s\n' "${!type[@]}" | sort | paste -sd' '))"; continue; }
        [[ -z "${INI_LINE[$sect $k]:-}" ]] || { ini_problem "$shown:$n: [$sect] sets '$k' twice (line ${INI_LINE[$sect $k]} too)"; continue; }
        INI_LINE[$sect $k]=$n
        [[ -n "$v" ]] || { ini_problem "$shown:$n: [$sect] $k is empty — leave the key out instead"; continue; }
        ini_type_ok "${type[$k]}" "$v" || { ini_problem "$shown:$n: [$sect] $k = $v — want $(ini_type_expect "${type[$k]}")"; continue; }
        INI_ROWS+=("$sect"$'\t'"$k"$'\t'"$v")
    done < "$file"
    for sect in "${!INI_LINE[@]}"; do
        [[ "$sect" != *" "* ]] || continue
        for k in "${!need[@]}"; do
            [[ "${need[$k]}" != required || -n "${INI_LINE[$sect $k]:-}" ]] || ini_problem "$shown:${INI_LINE[$sect]}: [$sect] has no '$k' — it needs one"
        done
    done
    (( ${#INI_PROBLEMS[@]} == 0 )) && return 0
    INI_ROWS=()
    mapfile -t INI_PROBLEMS < <(printf '%s\n' "${INI_PROBLEMS[@]}" | sort -t: -k2,2n)   # in the file's order
    return 1
}

ini_sections() { printf '%s\n' "${INI_ROWS[@]}" | cut -f1 | awk 'NF && !seen[$0]++'; }   # the sections read, in the file's order
ini_get() { # ini_get SECTION KEY -> its value (none: empty)
    local r; for r in "${INI_ROWS[@]}"; do [[ "$r" == "$1"$'\t'"$2"$'\t'* ]] && { printf '%s\n' "${r#*$'\t'*$'\t'}"; return 0; }; done
    return 0
}
