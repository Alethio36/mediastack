#!/usr/bin/env bash
# shellcheck disable=SC2034  # RENDERED_JSON/INSPECT_JSON are read by the sourced code
# test-env-fuzz.sh — every .env value either works or is refused, cleanly.
#   1. types: a hostile corpus (quotes, $, `, #, spaces, tabs, unicode, huge,
#      out-of-range numbers, malformed addresses) through every type the
#      schema uses, written as the stack writes it (env_encode) and as a hand
#      edit would. Each value is accepted (no message) or refused with one
#      message naming its key — never a shell error, and a secret never shown.
#   2. the networks: any address or range the types accept goes through the
#      address math up runs (network_problems) without a shell error.
#   3. the render: for what a person sets (writer you, wizard, advanced) and
#      compose reads, the most hostile value its type accepts, per type group,
#      through the up order (scripts/test-snapshot.sh's: load_env, the binds,
#      vpn_gen, traefik_gen, the compose render) on the portal fixture. It must
#      render, and reach compose exactly as written (compose prints a $ as $$).
#      A value carries a marker per key: a key this fixture never renders is
#      counted, not failed. A failed group is re-run key by key to name it.
# Found by it (Dec 2026): the networks' settings were text — a typo reached
# up's address math (an unbound variable; a range of "garbage" held every
# address); a root with a colon broke compose's HOST:CONTAINER mounts.
#
#   scripts/test-env-fuzz.sh     run (exit 1 on the first failed check); needs docker compose, jq
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
repo=$PWD
checks=0
pass() { checks=$((checks + 1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "ERROR test-env-fuzz needs docker compose (renders without a daemon)" >&2; exit 2; }

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
git -C "$repo" ls-files -z | (cd "$repo" && xargs -0 cp --parents -t "$work")
cd "$work"
lib=$(mktemp .test-env-fuzz.XXXXXX)
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"; rm -f "$lib"
sudo() { "$@"; }
systemctl() { :; }

# ------------------------------------------------------------ 1. the types --
long=$(printf 'x%.0s' {1..4096})
corpus=(
    '' ' ' 'a b' ' lead' 'trail ' $'tab\there' 'x=y' '#x' 'a #x' 'a#x'
    '$HOME' '${HOME}' '$(id)' '`id`' '"' "'" 'a"b' "a'b" 'a\b' '\' '"quoted"' "'single'"
    '日本語' 'ÄÖü' '-rf' '../..' '*' '?' '~' '/' '//' '.' '..'
    '0' '-1' '08' '1e3' '0x10' '99999999999999999999' '65536' '256'
    'true ' 'TRUE' 'yes' '/srv/a:b' '/srv/a b,c' 'relative/path'
    '172.31.250.3' '172.31.250.300' '172.31.250' '1.2.3.4.5' '172.31.250.0/24' '1.2.3.4/33' '1.2.3.4/' '/24'
    '0.0.0.0:' '[::1]:' ':' 'x:'
    'Etc/UTC' '../../etc/passwd' 'a@b.co' 'https://x.y' 'media.example.com' '-bad.example.com'
    '*-*-* 03:30' 'gluetun,radarr' '3AA337' '#3AA337' '10m' '1g ' "$long"
)
mapfile -t types < <(cat lib/env.schema.tsv services/*/env.tsv | grep -v '^#' | cut -f2 | grep -v '^retired:' | sort -u)
(( ${#types[@]} > 15 )) || fail_ "the schema's types were not read (${#types[@]})"; pass
for t in "${types[@]}"; do
    vals=("${corpus[@]}")
    [[ "$t" != enum:* ]] || { IFS='|' read -ra ev <<<"${t#enum:}"; vals+=("${ev[@]}"); }
    for v in "${vals[@]}"; do
        for raw in "$(env_encode "$v")" "$v"; do   # as the stack writes it, and as a hand edit would
            env_value_problem FUZZ_KEY "$raw" "$t" ok > "$work/out" 2> "$work/err" || fail_ "$t: [$raw] stopped the check itself (rc $?)"
            out=$(< "$work/out")   # no subshell per value: ~4,500 of them
            [[ ! -s "$work/err" ]] || fail_ "$t: [$raw] made a shell error: $(head -2 "$work/err")"
            [[ -z "$out" || ( "$out" == FUZZ_KEY* && "$out" != *$'\n'* ) ]] || fail_ "$t: [$raw] refused without naming its key, or in more than one line: $out"
            if [[ "$t" == secret && -n "$out" && ${#v} -gt 2 ]]; then
                [[ "$out" != *"$v"* ]] || fail_ "secret: a refusal shows the value: $out"
            fi
            pass
        done
    done
done

# --------------------------------------------------------- 2. the networks --
declare -A NETV=([MEDIASTACK_BACKEND_SUBNET]=172.31.250.0/24 [MEDIASTACK_BACKEND_IP_RANGE]=172.31.250.128/25
    [TRAEFIK_BACKEND_ADDRESS]=172.31.250.2 [GLUETUN_ADDRESS]=172.31.250.3 [MEDIASTACK_FRONTEND_SUBNET]=172.31.251.0/24
    [MEDIASTACK_FRONTEND_IP_RANGE]=172.31.251.128/25 [TRAEFIK_FRONTEND_ADDRESS]=172.31.251.2)
nets=" $(net_fixed | tr '\n' ' ') "
for k in "${!NETV[@]}"; do
    t=$(env_schema_lookup "$k" | cut -f1)
    [[ "$t" == ipv4 || "$t" == cidr ]] || fail_ "$k is typed '$t': the address math needs ipv4 or cidr"; pass
    for v in "${corpus[@]}" 0.0.0.0 255.255.255.255 0.0.0.0/0 10.0.0.0/8 172.31.250.0/32; do
        env_type_ok "$t" "$v" || continue
        out=$( old=${NETV[$k]}; NETV[$k]=$v; env_get() { echo "${NETV[$1]-}"; }; network_problems 2> "$work/err" ) \
            || fail_ "network_problems stopped on $k=[$v] (its type accepts it)"
        [[ ! -s "$work/err" ]] || fail_ "network_problems: $k=[$v] (its type accepts it) made a shell error: $(head -2 "$work/err")"
        pass
    done
done
[[ "$nets" == *" backend "* && "$nets" == *" frontend "* ]] || fail_ "the fixed networks are backend and frontend: $nets"; pass

# ----------------------------------------------------------- 3. the render --
base() { # the portal fixture over .env.example (test-snapshot.sh's way)
    local line
    rm -rf .env local custom config; cp .env.example .env
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        env_set "${line%%=*}" "${line#*=}"
    done < scripts/fixtures/snapshot/portal/env.set
}
render_with() { # render_with KEY=VALUE... — the up order with these set; rc 0 when it rendered (into $work/r.json), else its message in $work/r.err
    local kv
    base
    for kv in "$@"; do env_set "${kv%%=*}" "${kv#*=}"; done
    ( RENDERED_JSON=""; INSPECT_JSON=""
      load_env && gate_bind_sync && domain_bind_sync && vpn_gen && { ! svc_enabled traefik || traefik_gen; } \
        && RENDERED_JSON="" && DC config --format json > "$work/r.json" ) > "$work/r.err" 2>&1
}
render_with || fail_ "the portal fixture renders as it is: $(tail -3 "$work/r.err")"; pass

# what a person sets and compose reads, by type
mapfile -t read_by_compose < <(grep -ohE '\$\{[A-Z][A-Z0-9_]+' docker-compose.yml services/*/compose.yml | cut -c3- | sort -u)
declare -A group=()
for k in "${read_by_compose[@]}"; do
    row=$(cat lib/env.schema.tsv services/*/env.tsv | awk -F'\t' -v k="$k" '$1 == k && !n { n = 1; print $2 "\t" $4 }')
    [[ -n "$row" ]] || row=$(env_schema_lookup "$k" 2>/dev/null | cut -f1)$'\t'family
    t=${row%%$'\t'*}; w=${row#*$'\t'}
    [[ "$w" =~ ^(you|wizard|advanced|family)$ ]] || continue   # the script's own values: rewritten by the up order
    case "$t" in text|secret|path|dirname|cname|host|domain|email|url) group[$t]+="$k " ;; esac
done
(( ${#group[@]} >= 6 )) || fail_ "the string-typed settings compose reads were not found: ${!group[*]}"; pass

worst() { # worst TYPE N -> the most hostile value TYPE accepts, carrying marker mN (to find where it lands)
    local n=$2
    case "$1" in
        text|secret) printf 'm%sz A "q" $y {{x}} %s ${HOME} `id` back\\slash a:b #c' "$n" "'z'" ;;
        path)        printf '%s/m%sz a b,c$d#e' "$work/roots" "$n" ;;
        dirname)     printf 'm%sz a b,c$d#e:f' "$n" ;;
        cname)       printf 'm%sz.a_b-c' "$n" ;;
        host)        printf 'm%sz.a-b' "$n" ;;
        domain)      printf 'm%sz.x-y.example.com' "$n" ;;
        email)       printf 'm%sz+tag@x-y.example.com' "$n" ;;
        url)         printf 'https://m%sz.example.com/p?q=1&r=$x' "$n" ;;
    esac
}
landed() { # landed VALUE MARKER -> "used" | "unused" | "changed: …" (in $work/r.json, compose's $ as $$)
    local strs; strs=$(jq -r '.. | strings' "$work/r.json")
    [[ "$strs" == *"$2"* ]] || { echo unused; return; }
    [[ "$strs" == *"${1//\$/\$\$}"* ]] && { echo used; return; }
    echo "changed: $(grep -F "$2" <<<"$strs" | sed -n 1p | cut -c1-160)"
}
n=0; used=0; unused=""
for t in "${!group[@]}"; do
    read -ra ks <<<"${group[$t]}"
    sets=(); vals=()
    for k in "${ks[@]}"; do n=$((n + 1)); v=$(worst "$t" "$n"); [[ "$t" != path ]] || mkdir -p "$v"; sets+=("$k=$v"); vals+=("$k"$'\t'"$v"$'\t'"m${n}z"); done
    env_type_ok "$t" "${vals[0]#*$'\t'}" 2>/dev/null || true
    if [[ "$t" == path ]] || ! render_with "${sets[@]}"; then
        # one at a time: roots may not share a folder, and a failed group must name its key
        for e in "${vals[@]}"; do
            IFS=$'\t' read -r k v m <<<"$e"
            env_type_ok "$t" "$v" || fail_ "$t: its worst value is not one it accepts: [$v]"
            render_with "$k=$v" || fail_ "$k=[$v] ($t, accepted) does not render: $(grep -E 'ERROR|error' "$work/r.err" | sed -n 1,2p)"
            r=$(landed "$v" "$m"); [[ "$r" != changed:* ]] || fail_ "$k=[$v] reached compose changed — $r"
            if [[ "$r" == used ]]; then used=$((used + 1)); else unused+="$k "; fi; pass
        done
        continue
    fi
    for e in "${vals[@]}"; do
        IFS=$'\t' read -r k v m <<<"$e"
        env_type_ok "$t" "$v" || fail_ "$t: its worst value is not one it accepts: [$v]"
        r=$(landed "$v" "$m"); [[ "$r" != changed:* ]] || fail_ "$k=[$v] reached compose changed — $r"
        if [[ "$r" == used ]]; then used=$((used + 1)); else unused+="$k "; fi; pass
    done
done
# a colon in a root: compose's HOST:CONTAINER would end the path there — refused, or it must render
for k in ${group[path]}; do
    v="$work/roots/c:d"
    env_type_ok path "$v" || { pass; continue; }
    mkdir -p "$v"; render_with "$k=$v" || fail_ "$k=[$v] (path, accepted) does not render: $(grep -E 'ERROR|error' "$work/r.err" | sed -n 1,2p)"; pass
done
(( used >= 20 )) || fail_ "only $used values reached the render: the markers are not being found"; pass

echo "OK env-fuzz: $checks checks ($used values through the render; not in the portal fixture's: $(wc -w <<<"$unused"))"
