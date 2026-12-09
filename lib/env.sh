#!/usr/bin/env bash
# lib/env.sh — .env against its schema (lib/env.schema.tsv + services/*/env.tsv). Values are
# checked on every command (load_env): a malformed one stops the command with
# the key, what is wrong and what is expected. Keys nothing reads are only
# reported, by doctor. No guessing at misspelt names: a key is a setting or
# it is not. A key you mean to keep marks itself with a comment line directly
# above it:
#     # mediastack: ignore
#     MY_OWN_VAR=value
# Sourced by the entrypoint; relies on lib/common.sh (env_get, die, warn) and,
# for the unknown-key report, the render/svc helpers at call time.

ENV_SCHEMA_FILE="$SCRIPT_DIR/lib/env.schema.tsv"   # the shared rows; a service's own are services/<name>/env.tsv
ENV_IGNORE_MARK="# mediastack: ignore"
ENV_ROOTS_RE='(CONFIG|DATA|CACHE|TRANSCODE|BACKUP)_ROOT'

ENV_SCHEMA_TEXT=""
env_schema_load() { # the whole schema into ENV_SCHEMA_TEXT, once per process: the files are the repo's own, and a pulled checkout runs in a new process (upgrade execs)
    (( ${#ENV_SCHEMA_TEXT} )) && return 0
    local f t
    for f in "$ENV_SCHEMA_FILE" "$SCRIPT_DIR"/services/*/env.tsv "$SCRIPT_DIR"/services/*/providers/*/env.tsv "$USER_SERVICES_DIR"/*/env.tsv; do
        [[ -e "$f" ]] || continue
        t=""; IFS= read -r -d '' t < "$f" || true
        [[ -z "$t" || "$t" == *$'\n' ]] || t+=$'\n'   # a last line with no newline stays its own row
        ENV_SCHEMA_TEXT+=$t
    done
}
env_schema_all() { # the whole schema: the shared rows, then every service's (services/<name>/env.tsv), its providers' (services/<name>/providers/<p>/env.tsv), and yours (custom/services/<name>/env.tsv)
    env_schema_load
    printf '%s' "$ENV_SCHEMA_TEXT"
}
env_schema_rows() { env_schema_all | grep -vE '^(#|[[:space:]]*$)'; }   # key type empty writer default recommended meaning

env_defaults_load() { # the schema's defaults into ENV_DEFAULT — once, in the top-level shell, so every $( ) inherits them
    local k d
    ENV_DEFAULT=()
    env_schema_load   # here, not in the < <( ) below: a subshell's cache dies with it
    while IFS=$'\t' read -r k _ _ _ d _; do
        [[ "$d" == - || "$k" == *'<'* ]] || ENV_DEFAULT[$k]=$d   # a family's defaults live with each service
    done < <(env_schema_rows)
}

# one awk pass: the schema's rows, then KEY=VALUE lines; prints
# key <TAB> type <TAB> empty <TAB> value for every key the schema knows —
# its own row, else the family with the longest matching part. A family key
# counts only for a service that exists (stems: " RADARR RADARR_4K MYAPP "),
# so MYAPP_DB_NAME is never taken for a container name. want picks the rows:
# env (.env's settings), answers (the answers file's own keys) or all; col
# is the column printed in type's place (2; 6 for the recommended answer).
ENV_LOOKUP_AWK='
    function lookup(k,   i, f, p, s, ok, best, bl) {
        if (k in exact) return exact[k]
        best = ""; bl = 0
        for (i = 1; i <= n; i++) {
            split(fam[i], f, "\t"); p = f[1]
            if (p ~ /^<svc>_/)       { s = substr(p, 6); ok = (length(k) > length(s) && substr(k, length(k) - length(s) + 1) == s && index(stems, " " substr(k, 1, length(k) - length(s)) " ")) }
            else if (p ~ /^<root>_/) { s = substr(p, 7); ok = (length(k) > length(s) && substr(k, length(k) - length(s) + 1) == s && substr(k, 1, length(k) - length(s)) ~ ("^" roots "$")) }
            else                     { s = substr(p, 1, length(p) - 5); ok = (index(k, s) == 1 && index(stems, " " substr(k, length(s) + 1) " ")) }
            if (ok && length(s) > bl) { bl = length(s); best = f[col] "\t" f[3] }
        }
        return best
    }
    FNR == NR {
        if ($0 ~ /^#/ || $0 ~ /^[[:space:]]*$/) next
        if (want != "all" && (($4 == "answers") != (want == "answers"))) next
        if ($1 ~ /^<svc>_/ || $1 ~ /^<root>_/ || $1 ~ /<(arr|svc)>$/) fam[++n] = $0
        else exact[$1] = $(col) "\t" $3
        next
    }
    match($0, /^[A-Z][A-Z0-9_]*=/) {
        k = substr($0, 1, RLENGTH - 1); r = lookup(k)
        if (r != "") print k "\t" r "\t" substr($0, RLENGTH + 1)
    }'

env_stems() { # every service's variable stem, from the compose files themselves (no docker needed)
    # one awk over every file, the stems in bash: an awk per file and a uvar
    # pipeline per service were ~250 ms, paid by every env_schema_known
    local f s u out=""
    local -a files=()
    local -a dfs; mapfile -t dfs < <(dropin_files)
    for f in services/*/compose.yml "${dfs[@]}" "$OVERRIDE_FILE"; do [[ -e "$f" ]] && files+=("$f"); done
    (( ${#files[@]} )) || return 0
    while read -r s; do uvar_to u "$s"; out+="$u "; done < <(yaml_services "${files[@]}" | sort -u)
    printf '%s' "$out"
}

env_schema_known() { # env_schema_known FILE [env|answers|all] [COL] -> key <TAB> type <TAB> empty <TAB> value, for every schema-known key in FILE
    awk -F'\t' -v roots="$ENV_ROOTS_RE" -v stems=" $(env_stems)" -v want="${2:-env}" -v col="${3:-2}" \
        "$ENV_LOOKUP_AWK" <(env_schema_all) "$1"
}

env_recommended() { # env_recommended KEY -> the answer configure recommends for KEY; rc 1 when its row names no value (ask, skip, worked out, not a question)
    local r
    r=$(env_schema_known <(echo "$1=") all 6 | cut -f2)
    case "$r" in
        ""|-|ask|skip|=*) return 1 ;;
        default) echo "${ENV_DEFAULT[$1]:-}" ;;   # a family has no default here: empty
        *) echo "$r" ;;
    esac
}

env_schema_lookup() { # env_schema_lookup KEY -> "type<TAB>empty" of its row (its own, else its family's); rc 1 when none
    local out; out=$(env_schema_known <(echo "$1=")) || return 1
    [[ -n "$out" ]] || return 1
    out=${out#*$'\t'}; echo "${out%$'\t'*}"
}

env_type_expect() { # what a value of TYPE looks like, for a message
    case "$1" in
        text)     echo "any single-line text" ;;
        secret)   echo "a secret on one line, with no control characters (a newline or a tab)" ;;
        path)     echo "a folder path, without a colon (compose reads one as the end of the path)" ;;
        file)     echo "a file path" ;;
        dirname)  echo "one folder name (no / or :)" ;;
        int)      echo "a whole number (0 or more)" ;;
        pint)     echo "a whole number (1 or more)" ;;
        pct)      echo "a percentage (0-100)" ;;
        bool)     echo "true or false" ;;
        uid)      echo "a numeric user/group id" ;;
        port)     echo "a port number (1-65535)" ;;
        size)     echo "a size like 10m, 512k or 1g" ;;
        tz)       echo "a time zone name, e.g. Etc/UTC or Europe/Berlin" ;;
        calendar) echo "a systemd OnCalendar expression, e.g. *-*-* 03:30 (check: systemd-analyze calendar '...')" ;;
        profiles) echo "service names, comma-separated (lowercase, digits, -)" ;;
        host)     echo "a host name label, e.g. notify (lowercase, digits, - and .)" ;;
        domain)   echo "a domain, e.g. media.example.com" ;;
        email)    echo "an e-mail address" ;;
        url)      echo "an http:// or https:// address" ;;
        cname)    echo "a container name (letters, digits, _ . -)" ;;
        hex)      echo "a colour as 6 hex digits without #, e.g. 3AA337" ;;
        markid)   echo "a data marker's id: 16 lower-case hex digits (the stack records it)" ;;
        ipv4)     echo "an IPv4 address, e.g. 172.31.250.3" ;;
        cidr)     echo "an IPv4 range, e.g. 172.31.250.0/24" ;;
        bind)     echo "an address followed by a colon, e.g. 0.0.0.0: or 127.0.0.1: (empty: the stack decides)" ;;
        enum:*)   echo "one of: ${1#enum:}" | sed 's/|/, /g' ;;
        *)        echo "?" ;;
    esac
}

ip4_ok() { # ip4_ok VALUE — rc 0 when VALUE is a dotted IPv4 address (four numbers, each 0-255)
    [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    local o; for o in "${BASH_REMATCH[@]:1}"; do (( 10#$o <= 255 )) || return 1; done
}

ip6_bracketed_ok() { # ip6_bracketed_ok [ADDR] — rc 0 for an IPv6 address in brackets: groups of 1-4 hex, at most one ::, 8 groups (fewer with ::)
    [[ "$1" =~ ^\[([0-9A-Fa-f:]+)\]$ ]] || return 1
    local a=${BASH_REMATCH[1]} rest g n=0
    [[ "$a" != *:::* ]] || return 1
    rest=${a/::/@}; [[ "$rest" != *::* ]] || return 1          # one :: at most
    [[ "$rest" != :* && "$rest" != *[!@]: ]] || [[ "$a" == ::* || "$a" == *:: ]] || return 1
    local IFS=:@; for g in $rest; do [[ -z "$g" ]] && continue; [[ "$g" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1; n=$((n + 1)); done
    if [[ "$a" == *::* ]]; then (( n <= 7 )); else (( n == 8 )); fi
}

env_type_ok() { # env_type_ok TYPE VALUE — rc 0 when VALUE is a TYPE
    local t="$1" v="$2"
    case "$t" in
        text)     return 0 ;;
        secret)   secret_ok "$v" ;;
        # a colon ends the path where compose mounts it (HOST:CONTAINER): /srv/a:b mounted nothing it meant (Dec 2026)
        path|file) [[ "$v" =~ ^[^[:space:]] && "$v" =~ [^[:space:]]$ && "$v" != *:* ]] ;;
        # a colon ends a mount's host path (a kind's folder is mounted by its name: lib/kinds.tsv)
        dirname)  [[ "$v" =~ ^[^/:]+$ && "$v" != . && "$v" != .. ]] ;;
        int|uid)  [[ "$v" =~ ^[0-9]+$ ]] ;;
        pint)     [[ "$v" =~ ^[1-9][0-9]*$ ]] ;;
        pct)      [[ "$v" =~ ^[0-9]+$ ]] && (( 10#$v <= 100 )) ;;
        bool)     [[ "$v" == true || "$v" == false ]] ;;
        port)     [[ "$v" =~ ^[0-9]+$ ]] && (( 10#$v >= 1 && 10#$v <= 65535 )) ;;
        size)     [[ "$v" =~ ^[0-9]+[kKmMgG]?$ ]] ;;
        tz)       if [[ -d /usr/share/zoneinfo ]]; then [[ -f "/usr/share/zoneinfo/$v" && "$v" != */../* ]]
                  else [[ "$v" =~ ^[A-Za-z_]+(/[A-Za-z0-9_+-]+)*$ ]]; fi ;;   # no zone database here to look it up in
        calendar) systemd-analyze calendar "$v" >/dev/null 2>&1 ;;
        profiles) [[ "$v" =~ ^[a-z0-9-]+(,[a-z0-9-]+)*$ ]] ;;
        host)     [[ "$v" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] ;;
        domain)   [[ "$v" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]] ;;
        email)    [[ "$v" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] ;;
        url)      [[ "$v" =~ ^https?://[^[:space:]]+$ ]] ;;
        cname)    [[ "$v" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] ;;
        hex)      [[ "$v" =~ ^[0-9A-Fa-f]{6}$ ]] ;;
        markid)   [[ "$v" =~ ^[0-9a-f]{16}$ ]] ;;
        # the networks' settings: a typo reached the address math at up (an unbound variable, or a range
        # that held everything) — refused here, before any command (scripts/test-env-fuzz.sh, Dec 2026)
        ipv4)     ip4_ok "$v" ;;
        cidr)     [[ "$v" =~ ^[^/]+/[0-9]{1,2}$ ]] && ip4_ok "${v%/*}" && (( 10#${v#*/} <= 32 )) ;;   # ip4_ok's own match replaces BASH_REMATCH
        bind)     [[ "$v" == ?*: ]] && { ip4_ok "${v%:}" || ip6_bracketed_ok "${v%:}"; } ;;
        enum:*)   [[ "|${t#enum:}|" == *"|$v|"* ]] ;;
        retired:*) return 0 ;;
        *) die "the .env schema (lib/env.schema.tsv, services/*/env.tsv): unknown type '$t'" ;;
    esac
}

env_value_problem() { # env_value_problem KEY RAW TYPE EMPTY -> what is wrong with RAW, as written in .env (nothing when fine)
    # no subshell of its own: env_validate calls it once per key (188 on a
    # full install: ~5 forks each made every command's load_env take ~1 s)
    local k="$1" t="$3" e="$4" RAW_PROBLEM="" hide="" v
    [[ "$t" == secret ]] && hide=hidden
    # its form first: one both readers read alike (env_encode, lib/common.sh)
    env_raw_check "$k" "$2" "$hide"; [[ -z "$RAW_PROBLEM" ]] || { printf '%s\n' "$RAW_PROBLEM"; return; }
    env_decode_to v "$2"
    env_decoded_problem "$k" "$v" "$t" "$e"
}

env_decoded_problem() { # env_decoded_problem KEY VALUE TYPE EMPTY -> what is wrong with the value itself (nothing when fine)
    local k="$1" v="$2" t="$3" e="$4" shown
    shown="'$v'"; [[ "$t" == secret ]] && shown="(hidden)"
    if [[ -z "$v" ]]; then
        # empty means the schema's default, for both readers; with none, it must be allowed
        [[ "$e" == ok || -n "${ENV_DEFAULT[$k]-}" ]] || echo "$k is empty — expected $(env_type_expect "$t")."
        return
    fi
    env_type_ok "$t" "$v" || echo "$k=$shown is not $(env_type_expect "$t")."
}

env_validate() { # every value in .env that the schema knows — all problems at once, then stop
    local problems k t e v
    # one subshell for the whole pass, not one per key
    problems=$(while IFS=$'\t' read -r k t e v; do
        env_value_problem "$k" "$v" "$t" "$e"
    done < <(env_schema_known "$ENV_FILE"))   # unknown keys are doctor's to report
    [[ -z "$problems" ]] && return 0
    problems="  ${problems//$'\n'/$'\n'  }"$'\n'
    die ".env has values mediastack cannot use:
$problems  Fix them in $ENV_FILE (what each setting means: lib/env.schema.tsv and services/*/env.tsv), then retry."
}

# ---------------------------------------------------- unknown keys (doctor) --
env_custom_refs() { # every ${VAR} your custom/ files use
    [[ -d "$CUSTOM_DIR" ]] || return 0
    grep -rhoE '\$\{[A-Za-z_][A-Za-z0-9_]*' "$CUSTOM_DIR" 2>/dev/null | cut -c3- | sort -u
    return 0
}

env_unknown() { # -> "key<TAB>unknown", "key<TAB>answers" or "key<TAB>retired<TAB>N" for every key nothing reads (and not marked)
    local refs known answers prev="" line k row
    refs=" $(env_custom_refs | tr '\n' ' ') "
    known=$(env_schema_known "$ENV_FILE" | cut -f1,2)
    answers=" $(env_schema_known "$ENV_FILE" answers | cut -f1 | tr '\n' ' ') "
    while IFS= read -r line; do
        if [[ "$line" == "$ENV_IGNORE_MARK" ]]; then prev=ignore; continue; fi
        if [[ "$line" =~ ^([A-Z][A-Z0-9_]*)= ]]; then
            k=${BASH_REMATCH[1]}
            if [[ "$prev" != ignore && "$k" != COMPOSE_* && "$k" != DOCKER_* && "$refs" != *" $k "* ]]; then
                row=$(awk -F'\t' -v k="$k" '$1 == k { print $2; exit }' <<<"$known")
                if [[ -z "$row" && "$answers" == *" $k "* ]]; then printf '%s\tanswers\n' "$k"
                elif [[ -z "$row" ]]; then printf '%s\tunknown\n' "$k"
                elif [[ "$row" == retired:* ]]; then printf '%s\tretired\t%s\n' "$k" "${row#retired:}"
                fi
            fi
        fi
        prev=""
    done < "$ENV_FILE"
    return 0
}

_doctor_env() {
    hr "doctor: .env"
    ok "every value is well-formed (checked before any command runs)"
    local mode; mode=$(stat -c %a "$ENV_FILE")
    if (( 8#$mode & 8#077 )); then
        d_fail ".env can be read by others (mode $mode) — it holds every secret of the stack" "chmod 600 $ENV_FILE"
    else ok ".env is private (mode $mode)"; fi
    local k kind since n=0
    while IFS=$'\t' read -r k kind since; do
        n=$((n + 1))
        if [[ "$kind" == retired ]]; then
            warn "$k is no longer used (since schema $since) — safe to delete from .env"
        elif [[ "$kind" == answers ]]; then
            warn "$k is a key of the answers file, not a setting — in .env it does nothing; delete it (docs/design-answers.md)"
        else
            warn "$k is not a mediastack setting and nothing in custom/ uses it — a typo, a leftover, or yours? Fix it, delete it, or mark it: a line '$ENV_IGNORE_MARK' directly above it"
        fi
    done < <(env_unknown)
    (( n )) || ok "every key in .env is a setting (or marked as yours)"
    return 0
}
