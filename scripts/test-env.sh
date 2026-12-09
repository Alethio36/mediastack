#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-env.sh — .env against its schema (lib/env.schema.tsv + services/*/env.tsv).
#   * the schema is well-formed, and holds every key the script or a compose
#     file reads; .env.example holds every key you or a setup step writes,
#     its values pass, and its ENV_SCHEMA is the script's
#   * values: each type accepts what it should and refuses what it should; a
#     single-quoted value or one with a trailing comment is refused (the script and
#     compose would read different values); secrets never appear in a message;
#     every problem is listed before the command stops
#   * a family key (<svc>_NAME) counts only for a service that exists, so a
#     variable of your own (MYAPP_DB_NAME) is never checked as a setting
#   * doctor's unknown keys: nothing reads it -> reported; a retired key says
#     since when; COMPOSE_*/DOCKER_*, anything custom/ uses, and a key marked
#     '# mediastack: ignore' on the line above are not
#   * schema 29: pending-work markers leave .env for local/state; the shipped
#     inline comment on UPDATE_DEFER_ACTION is stripped
#   * one default per setting, in the schema: env_get takes no default at the
#     call, compose's ${KEY:-x} says the schema's x (never a bare ${KEY}),
#     .env.example shows the default or nothing, a family's _HOST fallback is
#     its service's subdomain label, and empty or absent reads as the default
#   * configure's recommended answers (docs/design-answers.md): every row has
#     one of the column's words or a value its type accepts; the answers
#     file's own rows have no default and are never .env's; .env.example
#     suggests what the column recommends; the standard preset is the
#     services labelled so, and .env.example enables exactly those
#
#   scripts/test-env.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

known_of() { printf '%s=\n' "$@" > "$T/keys"; env_schema_known "$T/keys" | cut -f1; }   # which of these keys the schema knows

# ---- the schema itself ----
while IFS=$'\t' read -r k t e w d r m; do
    [[ -n "$d" && -n "$r" && -n "$m" && "$m" != *$'\t'* && "$e" =~ ^(ok|no)$ && "$w" =~ ^(you|wizard|script|advanced|answers|-)$ ]] || fail_ "malformed schema row: $k"
    [[ "$t" == retired:* || "$(env_type_expect "$t")" != "?" ]] || fail_ "$k: unknown type $t"
    # a family's defaults differ per service; a retired key has none
    [[ "$d" == - || ( "$k" != *'<'* && "$t" != retired:* ) ]] || fail_ "$k: a family or retired key carries no default (got '$d')"
    [[ "$d" == - || "$t" == retired:* ]] || env_type_ok "$t" "$d" || fail_ "$k: its default '$d' is not a $t"
done < <(env_schema_rows); pass

# ---- one default per setting: the schema's ----
calls=$(grep -rnoE '\$\(env_get ("[^"]*"|[^ )"]+) [^)|;&<>]' mediastack.sh lib services scripts || true)
[[ -z "$calls" ]] || fail_ "env_get with a default at the call — write it in the schema instead: $calls"; pass
( ENV_FILE=$T/none.env; : > "$ENV_FILE"; [[ "$(env_get BACKUP_KEEP_DAILY)" == 7 && -z "$(env_get UPDATE_SCHEDULE)" ]] ) \
    || fail_ "absent: the schema's default, or empty when it has none"; pass
( ENV_FILE=$T/empty.env; printf 'BACKUP_KEEP_DAILY=\nBACKUP_KEEP_WEEKLY=9\n' > "$ENV_FILE"
  [[ "$(env_get BACKUP_KEEP_DAILY)" == 7 && "$(env_get BACKUP_KEEP_WEEKLY)" == 9 ]] ) || fail_ "empty reads as the default, a value as itself"; pass
( env_get BACKUP_KEEP_DAILY 5 ) >/dev/null 2>&1 && fail_ "env_get refuses a default at the call"; pass
bad=""
while IFS=$'\t' read -r k _ _ _ d _; do
    [[ "$d" != - && "$k" != *'<'* ]] || continue
    while read -r ref; do
        [[ "$ref" == "\${$k:-$d}" ]] || bad+="  $ref (schema: $d)"$'\n'
    done < <(grep -ohE "\\\$\{$k(:-[^}]*)?\}" docker-compose.yml services/*/compose.yml | sort -u)
    ex=$(grep -E "^$k=" .env.example | sed -n 1p | cut -d= -f2- || true)
    [[ -z "$ex" || "$ex" == "$d" ]] || bad+="  .env.example $k=$ex (schema: $d)"$'\n'
done < <(env_schema_rows)
[[ -z "$bad" ]] || fail_ "compose or .env.example disagree with the schema's default:"$'\n'"$bad"; pass
# a family's _HOST: the fallback a fragment writes is its service's subdomain label
bad=""
for f in services/*/compose.yml; do
    while read -r ref; do
        k=${ref#\$\{}; k=${k%%:*}; v=${ref#*:-}; v=${v%\}}
        awk -F'\t' -v k="$k" '$1==k {f=1} END {exit !f}' <(env_schema_rows) && continue   # an exact key: checked above
        svc=""; for d in services/*/; do d=${d%/}; d=${d#services/}; [[ "$(uvar "$d")_HOST" == "$k" ]] && svc=$d; done
        grep -qE "^\s+mediastack\.subdomain: \"$v\"" "services/$svc/compose.yml" 2>/dev/null || bad+="  $f: $ref ($svc's subdomain label differs)"$'\n'
    done < <(grep -ohE '\$\{[A-Z0-9_]+_HOST:-[^}]*\}' "$f" | sort -u)
done
[[ -z "$bad" ]] || fail_ "a _HOST fallback is not its service's subdomain label:"$'\n'"$bad"; pass
[[ -z "$(env_schema_rows | cut -f1 | sort | uniq -d)" ]] || fail_ "a key appears twice in the schema"; pass

# ---- every key the code reads is in the schema ----
# (a literal name only: "TRASH_PROFILE_$x" and "$VAR" are built at runtime — their families are checked below)
mapfile -t read_by_script < <(grep -ohE 'env_(get|set) "?[A-Z][A-Z0-9_]+([" )]|$)' mediastack.sh lib/*.sh \
                              | sed -E 's/env_(get|set) "?//; s/[" )]$//' | grep -vx VAR | sort -u)
missing=$(comm -23 <(printf '%s\n' "${read_by_script[@]}" | sort -u) <(known_of "${read_by_script[@]}" | sort -u) | tr '\n' ' ')
[[ -z "$missing" ]] || fail_ "the script reads keys the schema does not hold: $missing"; pass
mapfile -t read_by_compose < <(grep -ohE '\$\{[A-Z][A-Z0-9_]+' docker-compose.yml services/*/compose.yml | cut -c3- | sort -u)
missing=$(comm -23 <(printf '%s\n' "${read_by_compose[@]}" | sort -u) <(known_of "${read_by_compose[@]}" | sort -u) | tr '\n' ' ')
[[ -z "$missing" ]] || fail_ "compose files read keys the schema does not hold: $missing"; pass

# ---- .env.example against the schema ----
ENV_FILE=.env.example
env_validate || fail_ ".env.example has values the schema refuses"; pass
[[ "$(env_get ENV_SCHEMA)" == "$SCRIPT_SCHEMA" ]] || fail_ ".env.example says ENV_SCHEMA=$(env_get ENV_SCHEMA), the script is $SCRIPT_SCHEMA"; pass
missing=""
while IFS=$'\t' read -r k t e w d r m; do
    [[ "$w" =~ ^(you|wizard)$ && "$k" != *'<'* ]] || continue
    grep -qE "^$k=" .env.example || missing+="$k "
done < <(env_schema_rows)
[[ -z "$missing" ]] || fail_ "settings you or a setup step write, missing from .env.example: $missing"; pass
# a service's UID and update switch are allocated (configure's self-heal), never
# defaulted: each one a compose file reads has its line in .env.example, and no
# compose fallback that a fresh install would contradict (RECYCLARR_UID, Oct 2026)
missing=""; fallback=""
while read -r ref; do
    k=$(sed -E 's/\$\{([A-Z0-9_]+).*/\1/' <<<"$ref")
    grep -qE "^$k=" .env.example || missing+="$k "
    [[ "$ref" != *:-* ]] || fallback+="$ref "
done < <(grep -rhoE '\$\{[A-Z0-9_]+_(UID|UPDATE)[^}]*\}' docker-compose.yml services/*/compose.yml | sort -u)
[[ -z "$missing" ]] || fail_ "service UIDs/update switches a compose file reads, missing from .env.example: $missing"; pass
[[ -z "$fallback" ]] || fail_ "a service UID/update switch carries a compose fallback (configure allocates it): $fallback"; pass
unknown=$(env_unknown | cut -f1 | tr '\n' ' ')
[[ -z "$unknown" ]] || fail_ ".env.example holds keys the schema does not: $unknown"; pass

# ---- configure's recommended answers ----
bad=""
while IFS=$'\t' read -r k t e w d r m; do
    case "$r" in
        -|ask|skip|=?*) ;;
        default) [[ "$d" != - || "$e" == ok ]] || bad+="  $k: 'default', but it has none and may not be empty"$'\n' ;;
        *) [[ "$t" == retired:* ]] && bad+="  $k: a retired key recommends nothing"$'\n'
           env_type_ok "$t" "$r" || bad+="  $k: recommends '$r', not a $t"$'\n' ;;
    esac
    # a wizard row is one a question writes, so it has a recommended answer
    [[ "$w" != wizard || "$r" != - ]] || bad+="  $k: writer wizard, but not a question (recommended: -) — its writer is you, script or advanced"$'\n'
    if [[ "$w" == answers ]]; then
        [[ "$d" == - && "$r" != - ]] || bad+="  $k: an answers-file key has no default and is a question (recommended: not -)"$'\n'
        pat="^$k="; [[ "$k" != *'<svc>' ]] || pat="^${k%<svc>}"
        ! grep -qE "$pat" .env.example || bad+="  $k: an answers-file key, yet .env.example holds it"$'\n'
    fi
    ex=$(grep -E "^$k=" .env.example | sed -n 1p | cut -d= -f2- || true)
    case "$r" in -|ask|skip|default|=*) ;; *) [[ -z "$ex" || "$ex" == "$r" ]] || bad+="  $k: .env.example suggests '$ex', the schema recommends '$r'"$'\n' ;; esac
done < <(env_schema_rows)
[[ -z "$bad" ]] || fail_ "recommended answers:"$'\n'"$bad"; pass
( ENV_FILE=$T/none.env; : > "$ENV_FILE"
  [[ "$(env_recommended STACK_USER)" == admin ]] || fail_ "default: the default column's value, got '$(env_recommended STACK_USER)'"
  [[ "$(env_recommended UPDATE_SCHEDULE)" == "Tue 04:00" ]] || fail_ "a value: itself"
  [[ "$(env_recommended TRASH_PROFILE_RADARR)" == 1080p ]] || fail_ "a family's row answers for its members"
  [[ "$(env_recommended PANEL)" == yes ]] || fail_ "an answers-file key has its recommendation too"
  for k in STACK_DOMAIN SMTP_HOST TZ ARR_USER NOSUCH_KEY; do
      if env_recommended "$k" >/dev/null; then fail_ "$k names no value (ask, skip, worked out, not a question): rc 1"; fi
  done ); pass
preset=$(grep -l '^ *mediastack.preset: "standard"' services/*/compose.yml | cut -d/ -f2 | sort | paste -sd, -)
shipped=$(grep -E '^COMPOSE_PROFILES=' .env.example | cut -d= -f2 | tr ',' '\n' | sort | paste -sd, -)
[[ -n "$preset" && "$preset" == "$shipped" ]] || fail_ "the standard preset (labels: $preset) is what .env.example enables ($shipped)"; pass

# ---- types ----
good() { env_type_ok "$1" "$2" || fail_ "$1 must accept '$2'"; pass; }
bad()  { if env_type_ok "$1" "$2"; then fail_ "$1 must refuse '$2'"; fi; pass; }
good int 0; good int 30; bad int -1; bad int 3x; good pint 1; bad pint 0
good pct 100; bad pct 101; good bool true; bad bool yes; good port 8080; bad port 70000; bad port 0
good size 10m; good size 512K; bad size 10mb; good dirname movies-4k; bad dirname a/b; bad dirname a:b
good 'enum:proceed|skip' skip; bad 'enum:proceed|skip' 'skip   # note'; good host notify; good host tv.home; bad host Notify
good domain media.example.com; bad domain example; good email a@b.co; bad email a@b; good url https://x.y; bad url x.y
good cname mediastack-radarr; bad cname 'my app'; good profiles gluetun,radarr-4k; bad profiles 'gluetun, radarr'
good tz Etc/UTC; bad tz Nowhere/Atlantis; good path /srv/media; good path './data'; bad path ' /srv'
bad path /srv/a:b   # compose's HOST:CONTAINER: the colon would end the path
good ipv4 172.31.250.3; good ipv4 0.0.0.0; bad ipv4 172.31.250.300; bad ipv4 172.31.250; bad ipv4 172.31.250.3.9; bad ipv4 not-an-ip; bad ipv4 ' 172.31.250.3'
good cidr 172.31.250.0/24; good cidr 10.0.0.0/8; bad cidr 172.31.250.0/33; bad cidr 172.31.250.0; bad cidr garbage; bad cidr 300.1.1.0/24
good bind 0.0.0.0:; good bind 127.0.0.1:; good bind '[::1]:'; bad bind 127.0.0.1; bad bind garbage:; bad bind :
good bind '[::]:'; good bind '[2001:db8::7]:'; good bind '[fe80:0:0:0:0:0:0:1]:'; good bind '[2001:db8:0:0:0:0:0::]:'
bad bind '[1:2:3]:'; bad bind '[12345::1]:'; bad bind '[1::2::3]:'; bad bind '[:::]:'; bad bind '[g::1]:'; bad bind '[1:2:3:4:5:6:7:8:9]:'; bad bind '[...]:'   # not IPv6 addresses (a code review, Dec 2026)
if command -v systemd-analyze >/dev/null; then good calendar '*-*-* 03:30'; bad calendar 'every day'; fi

# ---- values in a .env ----
ENV_FILE=$T/.env
printf 'RECYCLE_DAYS=abc\nUPDATE_DEFER_ACTION=skip   # note\nARR_PASSWORD=\x27s3cret pass\x27\nNOTIFY_GRACE=\nCONFIG_ROOT=\nAUDIT_KEEP_DAYS=365\nRECYCLE_ROOT=\n' > "$ENV_FILE"
out=$( (env_validate) 2>&1 ) && fail_ "bad values must stop the command"
[[ "$out" == *"RECYCLE_DAYS='abc' is not a whole number"* ]] || fail_ "type problem: $out"; pass
[[ "$out" == *"UPDATE_DEFER_ACTION='skip   # note' has a comment after the value"* ]] || fail_ "inline comment: $out"; pass
[[ "$out" == *"ARR_PASSWORD=(hidden) is in single quotes"* && "$out" != *s3cret* ]] || fail_ "a secret must never be shown: $out"; pass
# empty is fine where the schema allows it or has a default (NOTIFY_GRACE: 30); only a required key without one is a problem
[[ "$out" == *"CONFIG_ROOT is empty"* && "$out" != *NOTIFY_GRACE* && "$out" != *RECYCLE_ROOT* && "$out" != *AUDIT_KEEP_DAYS* ]] || fail_ "empty: only a required key without a default: $out"; pass

# ---- family keys: only for services that exist ----
DROPIN_DIR=$T/custom/compose.d; OVERRIDE_FILE=$T/custom/override.yml; CUSTOM_DIR=$T/custom; mkdir -p "$DROPIN_DIR"
printf 'services:\n  myapp:\n    image: x\n    environment:\n      - KEY=${MYAPP_API_KEY}\n' > "$DROPIN_DIR/myapp.yml"
printf 'MYAPP_PORT=8080\nMYAPP_DB_NAME=my db\nRADARR_4K_NAME=mediastack-radarr-4k\nNOSUCH_NAME=x\n' > "$ENV_FILE"
[[ "$(known_of MYAPP_PORT MYAPP_DB_NAME RADARR_4K_NAME NOSUCH_NAME | tr '\n' ' ')" == "MYAPP_PORT RADARR_4K_NAME " ]] \
    || fail_ "family keys: $(known_of MYAPP_PORT MYAPP_DB_NAME RADARR_4K_NAME NOSUCH_NAME | tr '\n' ' ')"; pass
env_validate || fail_ "a variable of your own must never be checked as a setting"; pass

# ---- doctor's unknown keys ----
printf 'RECYLE_DAYS=3\nMYAPP_API_KEY=k\nCOMPOSE_HTTP_TIMEOUT=120\n# mediastack: ignore\nMY_NOTE=x\nERSATZTV_UID=1\nNOSUCH_NAME=x\n# mediastack: ignore\n\nLATER=1\n' > "$ENV_FILE"
got=$(env_unknown | tr '\t\n' ': ')
[[ "$got" == "RECYLE_DAYS:unknown ERSATZTV_UID:retired:3 NOSUCH_NAME:unknown LATER:unknown " ]] \
    || fail_ "unknown keys (a mark covers only the line right below it): $got"; pass
printf 'SIGNIN=none\nENABLE_RADARR=y\nENABLE_NOSUCH=y\nPANEL=yes\n' > "$ENV_FILE"
got=$(env_unknown | tr '\t\n' ': ')
[[ "$got" == "SIGNIN:answers ENABLE_RADARR:answers ENABLE_NOSUCH:unknown PANEL:answers " ]] \
    || fail_ "an answers-file key in .env is named as one (a family only for a service that exists): $got"; pass
env_validate || fail_ "an answers-file key in .env is doctor's to report, never a value problem"; pass

# ---- schema 29 ----
LOCAL_DIR=$T/local; STATE_DIR=$T/local/state; ENV_BACKUP_DIR=$T/local/env-backups; info() { :; }
printf 'ENV_SCHEMA=28\nWIRE_REPOINT=apprise radarr\nUID_HANDOVER=kavita\nUPDATE_DEFER_ACTION=skip   # proceed|skip after max deferral\nKEEP=me\n' > "$ENV_FILE"
migrate_env
[[ "$(state_get WIRE_REPOINT)" == "apprise radarr" && "$(state_get UID_HANDOVER)" == kavita ]] || fail_ "markers not moved to local/state"; pass
! grep -qE '^(WIRE_REPOINT|UID_HANDOVER)=' "$ENV_FILE" || fail_ "markers left in .env"; pass
[[ "$(env_get UPDATE_DEFER_ACTION)" == skip && "$(env_get KEEP)" == me ]] || fail_ "the inline comment must go and nothing else: $(env_get UPDATE_DEFER_ACTION)"; pass

# ---- migration 35 -> 36: TRAEFIK_DOMAIN becomes STACK_DOMAIN, in place; your custom/ files follow ----
(
    ENV_FILE=$T/m36.env; CUSTOM_DIR=$T/m36custom; WARNED=$T/m36.warn; : > "$WARNED"
    warn() { echo "$*" >> "$WARNED"; }
    printf 'ENV_SCHEMA=35\nTZ=Etc/UTC\n# writes them here (TRAEFIK_DOMAIN, ACME_EMAIL)\nTRAEFIK_DOMAIN=media.example.com\nACME_EMAIL=a@example.com\n' > "$ENV_FILE"
    mkdir -p "$CUSTOM_DIR/compose.d"
    printf 'services:\n  x:\n    labels:\n      h: "x.${TRAEFIK_DOMAIN}"\n' > "$CUSTOM_DIR/compose.d/reads.yml"
    printf 'services:\n  y:\n    image: y\n' > "$CUSTOM_DIR/compose.d/plain.yml"; cp "$CUSTOM_DIR/compose.d/plain.yml" "$T/plain.before"
    migrate_env_35_to_36
    [[ "$(sed -n 4p "$ENV_FILE")" == STACK_DOMAIN=media.example.com ]] || fail_ "the key is renamed in place, value kept: $(sed -n 4p "$ENV_FILE")"
    ! grep -qw TRAEFIK_DOMAIN "$ENV_FILE" || fail_ "no TRAEFIK_DOMAIN left in .env"
    grep -q 'x.${STACK_DOMAIN}' "$CUSTOM_DIR/compose.d/reads.yml" || fail_ "a custom file reading TRAEFIK_DOMAIN is rewritten"
    cmp -s "$CUSTOM_DIR/compose.d/plain.yml" "$T/plain.before" || fail_ "a custom file that does not read it is left alone"
    [[ $(grep -c 'rewritten to STACK_DOMAIN' "$WARNED") == 1 ]] && grep -q 'reads.yml' "$WARNED" || fail_ "each rewritten file is named, only those: $(cat "$WARNED")"
); pass
[[ "$(awk -F'\t' '$1=="TRAEFIK_DOMAIN" {print $2}' lib/env.schema.tsv)" == retired:36 ]] || fail_ "TRAEFIK_DOMAIN is retired in the schema (doctor names a leftover)"; pass

# ---- a key the login shell can shadow ----
# compose takes an exported variable over .env's, and sudo keeps these by
# default (env_keep, env_check, the ones it sets): a setting named like one
# would follow the shell. TZ is the one there is, and DC strips it.
for k in $(env_schema_rows | cut -f1); do
    case $k in
        TZ) grep -q '( unset TZ; sudo docker compose' mediastack.sh || fail_ "DC strips TZ, or the shell's zone beats .env's" ;;
        COLORTERM|LANG|LANGUAGE|LC_*|LINGUAS|TERM|COLORS|DISPLAY|HOSTNAME|KRB5CCNAME|LS_COLORS|PATH|PS1|PS2|XAUTHORITY|XAUTHORIZATION|XDG_CURRENT_DESKTOP|HOME|LOGNAME|SHELL|USER|MAIL|SUDO_*)
            fail_ "$k: sudo passes it through, so the shell's value beats .env's — name the setting otherwise, or strip it in DC" ;;
    esac
done; pass

# ---- the schema: read once per process, in bash (a cat per file was 31 processes, at every lookup) ----
[[ "$(env_schema_all)" == "$(cat lib/env.schema.tsv services/*/env.tsv services/*/providers/*/env.tsv)" ]] || fail_ "env_schema_all: every schema file, in order, as written"; pass
( ENV_SCHEMA_TEXT=""; env_schema_load; (( ${#ENV_SCHEMA_TEXT} )) && f=$T/noeol.tsv && printf 'A\tb' > "$f" && ENV_SCHEMA_TEXT="" && ENV_SCHEMA_FILE=$f && env_schema_load && [[ "${ENV_SCHEMA_TEXT:0:4}" == $'A\tb\n' ]] ) \
    || fail_ "env_schema_load: a file whose last line has no newline stays its own row"; pass

# ---- env_get: .env read whole each call, the key found by regex — nothing cached ----
# (a cache on a timestamp misses a write in the same clock tick; one on the text re-parsed every line, ~10 ms, in every $( ))
(
    ENV_FILE=$T/eg.env; ENV_DEFAULT=([EG_DEF]=fallback)
    printf 'EG_A=one\n# EG_A=commented\nEG_B="two words"\nEG_A=last\nEG_EMPTY=\n' > "$ENV_FILE"
    [[ "$(env_get EG_A)" == last ]] || fail_ "env_get: the last line for a key wins: $(env_get EG_A)"
    [[ "$(env_get EG_B)" == "two words" ]] || fail_ "env_get: a quoted value decoded"
    [[ "$(env_get EG_DEF)" == fallback && "$(env_get EG_EMPTY)" == "" && "$(env_get EG_NONE)" == "" ]] \
        || fail_ "env_get: absent or empty -> the schema's default, else empty"
    env_get EG_A >/dev/null   # parsed in this shell
    env_set EG_A changed; [[ "$(env_get EG_A)" == changed ]] || fail_ "env_get: a write at once after a read is seen (same tick)"
    ( env_set EG_C fromchild ); [[ "$(env_get EG_C)" == fromchild ]] || fail_ "env_get: a subshell's write is seen by the parent"
    printf 'EG_A=x\n' >> "$ENV_FILE"; [[ "$(env_get EG_A)" == x ]] || fail_ "env_get: another writer's line is seen"
    env_del EG_A; [[ "$(env_get EG_A)" == "" ]] || fail_ "env_get: a deleted key is gone"
    printf 'EG_A=other\n' > "$T/eg2.env"; ENV_FILE=$T/eg2.env
    [[ "$(env_get EG_A)" == other && "$(env_get EG_B)" == "" ]] || fail_ "env_get: another file named: its values only"
    rm -f "$ENV_FILE"; o=$( (env_get EG_A) 2>&1 ); [[ "$o" == "" ]] || fail_ "env_get: no file -> empty, nothing said: $o"
    # the key's own line only: first line, a longer name ending in it, an indented copy, a last line with no newline
    printf 'EG_K=first\nXEG_K=no\n EG_K=no\nEG_KX=no\n' > "$ENV_FILE"; [[ "$(env_get EG_K)" == first ]] || fail_ "env_get: the first line, no look-alike: $(env_get EG_K)"
    printf 'EG_X=1\nEG_K=end' > "$ENV_FILE"; [[ "$(env_get EG_K)" == end ]] || fail_ "env_get: a last line with no newline: $(env_get EG_K)"
    ( env_get 'EG.*' ) >/dev/null 2>&1 && fail_ "env_get: a name that is no variable name dies (it goes into a regex)"
    # absent from a 400-line file: the presence test, not the greedy match (~20 ms to fail)
    for i in $(seq 400); do echo "EG_FILL_$i=v"; done > "$ENV_FILE"
    t0=${EPOCHREALTIME/./}; for i in 1 2 3 4 5 6 7 8 9 10; do env_get EG_NONE >/dev/null; done
    (( (${EPOCHREALTIME/./} - t0) / 10 < 8000 )) || fail_ "env_get: an absent key costs $(( (${EPOCHREALTIME/./} - t0) / 10 )) us a call"
    grep -q 'grep -E "^$1="' lib/common.sh && fail_ "env_get: no grep per call"
    true
) || exit 1; pass

# local/state/: its owner's alone — the folder 700, so a state file left 644 by an older version is closed too (a code review, Dec 2026)
( LOCAL_DIR=$T/st; STATE_DIR=$T/st/state; repo_owned() { :; }
  state_set probe secret-url
  [[ "$(stat -c %a "$STATE_DIR")" == 700 && "$(stat -c %a "$STATE_DIR/probe")" == 600 && "$(state_get probe)" == secret-url ]] \
      || { echo "FAIL: state_set: the folder 700, the file 600: $(stat -c '%n %a' "$STATE_DIR" "$STATE_DIR/probe")" >&2; exit 1; } ) || exit 1; pass

# uid_max: a key at the line's start only — a commented-out #FOO_UID=… raised the next UID (a code review, Dec 2026)
( ENV_FILE=$T/uids.env; printf '#OLD_UID=99999\nX=1 # NOTE_UID=88888\nRADARR_UID=13004\nSONARR_UID=13007\n' > "$ENV_FILE"
  [[ "$(uid_max)" == 13007 ]] || { echo "FAIL: uid_max counts only set keys: $(uid_max)" >&2; exit 1; } ) || exit 1; pass

echo "OK env: $checks checks"
