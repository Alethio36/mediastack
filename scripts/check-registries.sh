#!/usr/bin/env bash
# check-registries.sh — a verb that covers several services keeps an explicit,
# ordered list of them; each listed name's part lives with its service. This
# fails a listed name without exactly one matching function under services/
# (or with one defined outside it), a <service>_* function a lib calls by
# name that nothing defines, a service's hook outside its folder or found by
# a name no service has, and an app behind the portal without its icon (or
# an icon that does not say where it is from). The contributor's recipe
# (docs/contributing-a-service.md) names each rule where it applies.
#
#   scripts/check-registries.sh     run (exit 1 on any gap, every gap listed)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

rc=0
want_one() { # want_one <list name> <function>
    local n
    n=$({ grep -lE "^$2\(\)" services/*/*.sh || true; } | wc -l)   # none found is a count, not an error
    [[ "$n" == 1 ]] || { echo "FAIL $1: $n definitions of $2() under services/ (want 1)"; rc=1; }
    if grep -qE "^$2\(\)" lib/*.sh mediastack.sh; then echo "FAIL $1: $2() is defined outside services/"; rc=1; fi
}
list() { # list <file> <sed expression printing the list's words>
    local words; words=$(sed -n "$2" "$1")
    [[ -n "$words" ]] || { echo "FAIL the list in $1 was not found"; rc=1; }
    echo "$words"
}

# wire: its hooks are found by name, a family's (lib/wire.sh: wire_turn) — a
# <x>_wire, <x>_wire_done or <x>_session whose x is no family with a wire.tsv
# never runs; every setup is defined once, under services/
fams=" $(for f in services/*/wire.tsv; do d=${f%/wire.tsv}; d=${d##*/}; v=$(awk -F'\t' '$1 == "family" { print $2 }' "$f"); echo "${v:-$d}"; done | sort -u | tr '\n' ' ') "
while IFS=: read -r file fn; do
    fn=${fn%()}; b=${fn%_wire}; b=${b%_wire_done}; b=${b%_session}
    [[ "$fams" == *" ${b//_/-} "* ]] || { echo "FAIL $file: ${fn}() is a wire hook of '${b//_/-}', which no wire.tsv names (a family, or a folder with one) — it never runs"; rc=1; }
done < <(grep -oHE '^[a-z0-9_]+_(wire|wire_done|session)\(\)' services/*/*.sh)
for f in $fams; do
    n=$({ grep -lE "^${f//-/_}_wire\(\)" services/*/*.sh || true; } | wc -l)   # none: a family with no setup of its own (its pairs alone)
    (( n <= 1 )) || { echo "FAIL wire: $n definitions of ${f//-/_}_wire() under services/ (want at most 1)"; rc=1; }
    if grep -qE "^${f//-/_}_(wire|wire_done|session)\(\)" lib/*.sh mediastack.sh; then echo "FAIL wire: ${f}'s hooks are defined outside services/"; rc=1; fi
done
# set-credentials: each login a service declares (<stem>_logins) is a target —
# its target= option, else the stem — rotated by sc_rotate_<target>; the
# portal's admin is the verb's own target. A rotation, an explanation
# (sc_explain_<target>) or a credentials hook (<service>_credentials, <service>_api_key)
# with no login or service behind it is never reached.
targets=" portal "
while IFS=: read -r _ line; do
    stem=${line%%_logins()*}
    t=$(sed -nE 's/.*target=([a-z0-9_]+).*/\1/p' <<<"$line"); t=${t:-$stem}
    want_one "set-credentials (${stem}_logins)" "sc_rotate_$t"; targets+="$t "
done < <(grep -hnE '^[a-z0-9_]+_logins\(\)' services/*/*.sh)
[[ "$targets" == *" arr "* ]] || { echo "FAIL set-credentials: no <stem>_logins line read — the services were not read"; rc=1; }
for f in $(grep -hoE '^sc_(rotate|explain)_[a-z0-9_]+\(\)' services/*/*.sh | sed 's/()$//'); do
    t=${f#sc_rotate_}; t=${t#sc_explain_}
    [[ "$targets" == *" $t "* ]] || { echo "FAIL ${f}() exists, but no login names the target $t (a <stem>_logins line, or target=$t on one) — set-credentials never runs it"; rc=1; }
done
for f in $(grep -hoE '^[a-z0-9_]+_(credentials|api_key)\(\)' services/*/*.sh | sed 's/()$//'); do
    s=${f%_credentials}; s=${s%_api_key}
    [[ -d "services/${s//_/-}" ]] || { echo "FAIL ${f}() exists, but there is no service ${s//_/-} — credentials never prints it"; rc=1; }
done
# rotate-secrets: ROTATE_ORDER -> <stem>_secrets and <stem>_secret_rotate
for s in $(list lib/rotate.sh 's/^ROTATE_ORDER=(\(.*\))$/\1/p'); do
    want_one ROTATE_ORDER "${s}_secrets"; want_one ROTATE_ORDER "${s}_secret_rotate"
done
# port forwarding: every torrent client (mediastack.torrent) takes the forwarded port — <client>_listen_port
for s in $(grep -l 'mediastack.torrent: "true"' services/*/compose.yml | sed 's|services/||; s|/compose.yml||'); do want_one mediastack.torrent "${s//-/_}_listen_port"; done
# people-sync: an app people sign in to (mediastack.auth native, or a household
# gate's mediastack.auth.group) says what happens to their accounts —
# mediastack.people follow (its <svc>_people_follow), none (a comment says
# why) or source (where people come from); a follow function needs the label
people_rows() { # -> svc|auth|group|people|comment(yes or no), one per service in services/*/compose.yml ("|": read keeps empty fields)
    awk '
        function out() { if (svc != "") printf "%s|%s|%s|%s|%s\n", svc, auth, grp, ppl, cmt }
        /^services:/ { ins = 1; next }
        /^[^ #]/ { out(); svc = ""; ins = 0; next }
        ins && /^  [a-z0-9-]+:[ ]*$/ { out(); svc = $1; sub(/:$/, "", svc); auth = grp = ppl = ""; cmt = "no"; next }
        svc != "" && /mediastack\.auth: / { v = $0; sub(/.*mediastack\.auth: "/, "", v); sub(/".*/, "", v); auth = v }
        svc != "" && /mediastack\.auth\.group: / { v = $0; sub(/.*mediastack\.auth\.group: "/, "", v); sub(/".*/, "", v); grp = v }
        svc != "" && /mediastack\.people: / { v = $0; sub(/.*mediastack\.people: "/, "", v); sub(/".*/, "", v); ppl = v; cmt = ($0 ~ /" *#/) ? "yes" : "no" }
        END { out() }' services/*/compose.yml
}
followers=0
while IFS='|' read -r s auth grp ppl cmt; do
    case "$ppl" in
        follow) want_one mediastack.people "${s//-/_}_people_follow"; followers=$((followers+1)) ;;
        none)   [[ "$cmt" == yes ]] || { echo "FAIL mediastack.people: $s says none without a comment saying why"; rc=1; } ;;
        source) ;;
        "")     if [[ "$auth" == native || -n "$grp" ]]; then
                    echo "FAIL mediastack.people: people sign in to $s, but it does not say what happens to their accounts — label it follow, none (with why) or source"; rc=1
                fi ;;
        *)      echo "FAIL mediastack.people: $s says '$ppl' — follow, none or source"; rc=1 ;;
    esac
done < <(people_rows)
(( followers )) || { echo "FAIL mediastack.people: no service follows the portal — the compose files were not read"; rc=1; }
for f in $(grep -hoE '^[a-z0-9_]+_people_follow\(\)' services/*/*.sh | sed 's/()$//'); do
    s=${f%_people_follow}
    people_rows | awk -F'|' -v s="$s" '{ n = $1; gsub(/-/, "_", n) } n == s && $4 == "follow" { f = 1 } END { exit !f }' \
        || { echo "FAIL mediastack.people: ${f}() exists, but no service named ${s//_/-} is labelled follow — people-sync would never run it"; rc=1; }
done
# disable authentik: a tool that drops its login behind the gate (gate_trusted
# <svc>, by name) brings <svc>_gate_login, which puts it back before the ports
# reopen — the arrs and Prowlarr (arr_login) have their own loop there
for s in $(find services -name '*.sh' ! -path 'services/authentik/*' -exec grep -hoE 'gate_(trusted|planned) [a-z0-9-]+' {} + | awk '{print $2}' | sort -u); do   # authentik's folder defines them
    want_one "gate_trusted/planned $s" "${s//-/_}_gate_login"
done
# a route that adds a tool's login past the gate (mediastack.auth.inject: true)
# names <svc>-login, which its <svc>_login_middleware defines; a hook without
# the label is never on a route
for f in services/*/compose.yml; do
    s=$(basename "$(dirname "$f")")
    if grep -qE '^\s*mediastack\.auth\.inject: "true"' "$f"; then want_one "mediastack.auth.inject $s" "${s//-/_}_login_middleware"
    elif grep -qE "^${s//-/_}_login_middleware\(\)" services/*/*.sh; then echo "FAIL ${s//-/_}_login_middleware() exists, but $s has no mediastack.auth.inject: \"true\" — no route would use it"; rc=1; fi
done
# a portal card's path (mediastack.card.path) follows the app's address, so it
# starts with "/" (svc_card_url)
for f in services/*/compose.yml; do
    p=$(sed -n 's/^[[:space:]]*mediastack\.card\.path: "\(.*\)".*/\1/p' "$f")
    [[ -z "$p" || "$p" == /* ]] || { echo "FAIL mediastack.card.path in $f is \"$p\": it follows the app's address, so it starts with /"; rc=1; }
done
# a hook belongs to its service: <svc>_<hook> lives in services/<svc>/ (the
# arr family's in services/_arr/) — a service's part lives in its folder. A
# hook found only by its service's name (<svc>_provision, _questions,
# _summary, _gate_sync) with no service of that name is never run, unless
# something calls it by its own name (gluetun_vpn_questions, vpn_summary)
hooks='provision|questions|summary|logins|gate_sync|gate_login|login_middleware|people_follow|listen_port|credentials|api_key|doctor|secrets|secret_rotate|update_probe|notify_test|brand_apply|dl_login_resync|doctor_accounts|email_follow|arr_login_follow|link_users|link_candidates|link_conflict|link_plan|link_do|rights|update_ready|update_after'
while IFS=: read -r file fn; do
    fn=${fn%"()"}
    stem=$(sed -E "s/_($hooks)\$//" <<<"$fn"); dir=${stem//_/-}; [[ "$stem" == arr ]] && dir=_arr
    if [[ -d "services/$dir" ]]; then
        [[ "$file" == "services/$dir/"* ]] || { echo "FAIL ${fn}() is $dir's hook, but lives in $file — a service's part lives in its folder (services/$dir/)"; rc=1; }
    elif [[ "$fn" =~ _(provision|questions|summary|gate_sync|update_probe|notify_test|brand_apply|dl_login_resync|doctor_accounts|email_follow|arr_login_follow|link_users|link_candidates|link_conflict|link_plan|link_do|rights)$ ]]; then
        n=$({ grep -rhwE "$fn" lib mediastack.sh services --include='*.sh' || true; } | { grep -vcE "^$fn\(\)" || true; })   # none is a count, not an error
        (( n > 0 )) || { echo "FAIL ${fn}() is a hook found by its service's name, but no service is named $dir and nothing calls it — it never runs (a typo in the name?)"; rc=1; }
    fi
done < <(grep -oHE "^[a-z0-9_]+_($hooks)\(\)" lib/*.sh mediastack.sh services/*/*.sh)
# a doctor check runs: <svc>_doctor of a service is found by its name
# (doctor_run, lib/doctor.sh — no list), any other <x>_doctor is called by
# its own name somewhere — else it never runs
while IFS=: read -r file fn; do
    fn=${fn%"()"}
    b=${fn%_doctor}; [[ -d "services/$b" || -d "services/${b//_/-}" ]] && continue
    n=$({ grep -rhwE "$fn" lib mediastack.sh services --include='*.sh' || true; } | { grep -vcE "^$fn\(\)|^[[:space:]]*#" || true; })
    (( n > 0 )) || { echo "FAIL ${fn}() looks like a doctor check, but no service is named ${fn%_doctor} and nothing calls it — it never runs (a typo in the name?)"; rc=1; }
done < <(grep -oHE "^[a-z0-9_]+_doctor\(\)" services/*/*.sh)
# a portal card shows its app's icon: every app the portal fronts
# (mediastack.auth) ships services/<svc>/icon.png — the portal itself aside —
# and every shipped icon says where it is from, as services/NOTICE-icons.md
# promises: its PNG text fields carry its source, copyright, licence, change
# and trademark note
for f in services/*/compose.yml; do
    s=$(basename "$(dirname "$f")")
    [[ "$s" != authentik ]] && grep -qE '^\s*mediastack\.auth: "' "$f" || continue
    [[ -f "services/$s/icon.png" ]] || { echo "FAIL $s is behind the portal but ships no icon.png — its card would show a letter (services/NOTICE-icons.md)"; rc=1; }
done
for i in services/*/icon.png; do
    for k in Source Copyright License Modified Trademark; do
        LC_ALL=C grep -qaE "(tEXt|iTXt|zTXt)$k" "$i" || { echo "FAIL $i carries no $k text field — every icon says where it is from (services/NOTICE-icons.md)"; rc=1; }
    done
done
# by name: a lib or the entrypoint calling <service>_<anything> (a service's
# folder name, '-' as '_') needs that function to exist — a typo or a move
# that left a caller behind would otherwise fail only when that line runs
for n in $(ls services | sed 's/^_//; s/-/_/g'); do
    for f in $(grep -hoE "\b${n}_[a-z0-9_]+\b" lib/*.sh mediastack.sh | sort -u); do
        grep -qE "^$f\(\)" services/*/*.sh lib/*.sh mediastack.sh \
            || { echo "FAIL by name: $f is called but defined nowhere"; rc=1; }
    done
done
# health: update passes a container with no healthcheck as soon as it runs
# (wait_verdict), so every long-running managed service proves its health —
# a healthcheck of its own, an after-update check (<svc>_update_probe), or
# mediastack.health: "image" (its image ships one: doctor fails it once gone)
health_rows() { # -> svc|managed|restart|healthcheck(yes/no)|health label, one per service in services/*/compose.yml
    awk '
        function out() { if (svc != "") printf "%s|%s|%s|%s|%s\n", svc, mgd, rst, hc, lbl }
        /^services:/ { ins = 1; next }
        /^[^ #]/ { out(); svc = ""; ins = 0; next }
        ins && /^  [a-z0-9-]+:[ ]*$/ { out(); svc = $1; sub(/:$/, "", svc); mgd = rst = lbl = ""; hc = "no"; next }
        svc != "" && /^    healthcheck:/ { hc = "yes" }
        svc != "" && /^      disable: true/ { hc = "no" }
        svc != "" && /^    restart: / { v = $0; sub(/.*restart: */, "", v); gsub(/"/, "", v); sub(/ .*/, "", v); rst = v }
        svc != "" && /mediastack\.managed: "true"/ { mgd = "yes" }
        svc != "" && /mediastack\.health: / { v = $0; sub(/.*mediastack\.health: "/, "", v); sub(/".*/, "", v); lbl = v }
        END { out() }' services/*/compose.yml
}
# privileges: a setuid binary in a hijacked container must gain nothing — every
# container, managed or a tool, runs with no-new-privileges
nnp_rows() { # -> svc|yes or no, one per service in services/*/compose.yml
    awk '
        function out() { if (svc != "") printf "%s|%s\n", svc, nnp }
        /^services:/ { ins = 1; next }
        /^[^ #]/ { out(); svc = ""; ins = 0; next }
        ins && /^  [a-z0-9-]+:[ ]*$/ { out(); svc = $1; sub(/:$/, "", svc); nnp = "no"; next }
        svc != "" && /no-new-privileges:true/ { nnp = "yes" }
        END { out() }' services/*/compose.yml
}
n=0
while IFS='|' read -r s nnp; do
    n=$((n+1))
    [[ "$nnp" == yes ]] || { echo "FAIL privileges: $s runs without no-new-privileges — a setuid binary in it could make a hijack root: security_opt: [\"no-new-privileges:true\"]"; rc=1; }
done < <(nnp_rows)
(( n )) || { echo "FAIL privileges: no container found — the compose files were not read"; rc=1; }
# raw sockets: a root process with NET_RAW can fake another container's
# address on the bridge, past every rule that trusts Traefik's (H5) — every
# container drops it (or every capability), or says why it keeps it
while IFS='|' read -r s v; do
    [[ "$v" == yes ]] || { echo "FAIL privileges: $s keeps NET_RAW — cap_drop: [NET_RAW], or a '# NET_RAW kept: <why>' line in its block"; rc=1; }
done < <(awk '
        function out() { if (svc != "") printf "%s|%s\n", svc, ok }
        /^services:/ { ins = 1; next }
        /^[^ #]/ { out(); svc = ""; ins = 0; next }
        ins && /^  [a-z0-9-]+:[ ]*$/ { out(); svc = $1; sub(/:$/, "", svc); ok = "no"; next }
        svc != "" && /^    cap_drop: \[(NET_RAW|ALL)\]/ { ok = "yes" }
        svc != "" && /# NET_RAW kept: [^ ]/ { ok = "yes" }
        END { out() }' services/*/compose.yml)
# the networks (lib/networks.tsv): docker-compose.yml defines exactly its
# rows; a service says where it sits by label — one zone, bridges to further
# zones each with why, links — never by a networks: line of its own (vpn_gen
# writes them), unless its networks are its own (fixed addresses:
# mediastack.networks.fixed) or it lives in gluetun's namespace. Every
# user-facing app is on the frontend.
reg=$(grep -vE '^(#|[[:space:]]*$)' lib/networks.tsv)
zones=" $(awk -F'\t' '$2 == "zone" { printf "%s ", $1 }' <<<"$reg")"
links=" $(awk -F'\t' '$2 == "link" { printf "%s ", $1 }' <<<"$reg")"
[[ "$zones" == *" backend "* && "$zones" == *" frontend "* ]] || { echo "FAIL networks: lib/networks.tsv lost a zone the stack relies on (backend, frontend)"; rc=1; }
defined=$(awk '/^networks:/ { in_n = 1; next } /^[^ #]/ { in_n = 0 } in_n && /^  [a-z0-9-]+:/ { n = $1; sub(/:$/, "", n); print n }' docker-compose.yml | sort)
[[ "$defined" == "$(awk -F'\t' '{ print "mediastack-" $1 }' <<<"$reg" | sort)" ]] \
    || { echo "FAIL networks: docker-compose.yml defines $(echo $defined), lib/networks.tsv lists $(awk -F'\t' '{ printf "mediastack-%s ", $1 }' <<<"$reg") — one row and one definition each"; rc=1; }
while IFS=$'\t' read -r n _ internal addrs _; do
    blk=$(awk -v n="  mediastack-$n:" '$0 == n { on = 1; next } on && /^  [a-z]/ { on = 0 } on' docker-compose.yml)
    if { [[ "$internal" == yes ]] && ! grep -q 'internal: true' <<<"$blk"; } || { [[ "$internal" == no ]] && grep -q 'internal: true' <<<"$blk"; }; then
        echo "FAIL networks: mediastack-$n is internal: $internal in lib/networks.tsv, not so in docker-compose.yml"; rc=1
    fi
    [[ "$addrs" == auto ]] && continue
    for k in "MEDIASTACK_${n^^}_SUBNET" "MEDIASTACK_${n^^}_IP_RANGE" $addrs; do
        grep -qE "^${k//-/_}"$'\t' lib/env.schema.tsv || { echo "FAIL networks: mediastack-$n has fixed addresses, but lib/env.schema.tsv has no $k"; rc=1; }
    done
done <<<"$reg"
while IFS='|' read -r s nm fixed uf zone bridges links nets; do
    [[ -n "$s" ]] || continue
    if [[ -n "$nets" && "$fixed" != true ]]; then echo "FAIL networks: $s has a networks: line — say where it sits by label (mediastack.zone, .bridges, .links: lib/networks.tsv), vpn_gen writes the line"; rc=1; fi
    [[ -n "$nm" ]] && continue   # in gluetun's namespace: its networks are gluetun's
    [[ -n "$zone$links" || "$fixed" == true ]] || { echo "FAIL networks: $s says nowhere — label its zone (mediastack.zone: lib/networks.tsv)"; rc=1; }
    for z in $zone; do [[ "$zones" == *" $z "* ]] || { echo "FAIL networks: $s's zone '$z' is no zone in lib/networks.tsv"; rc=1; }; done
    [[ "$(wc -w <<<"$zone")" -le 1 ]] || { echo "FAIL networks: $s is in two zones ($zone) — one zone, and mediastack.bridges for the other, with why"; rc=1; }
    for z in ${bridges%%#*}; do [[ "$zones" == *" $z "* ]] || { echo "FAIL networks: $s bridges to '$z', which is no zone in lib/networks.tsv"; rc=1; }; done
    [[ -z "$bridges" || "$bridges" == *"#"?* ]] || { echo "FAIL networks: $s bridges zones without saying why — a comment on its mediastack.bridges line"; rc=1; }
    for l in $links; do [[ "$(awk -F'\t' -v n="$l" '$1 == n { print $2 }' <<<"$reg")" == link ]] || { echo "FAIL networks: $s's link '$l' is no link in lib/networks.tsv"; rc=1; }; done
    if [[ "$uf" == true && "$zone" != frontend ]]; then echo "FAIL networks: $s is user-facing but not on the frontend — mediastack.zone: \"frontend\""; rc=1; fi
done < <(awk '
        function out() { if (svc != "") printf "%s|%s|%s|%s|%s|%s|%s|%s\n", svc, nm, fx, uf, zone, br, lk, nets }
        function val(k,   v, i) { i = index($0, k ": \""); v = substr($0, i + length(k) + 3); sub(/".*/, "", v); return v }   # plain text, no regex: mawk
        /^services:/ { ins = 1; next }
        /^[^ #]/ { out(); svc = ""; ins = 0; next }
        ins && /^  [a-z0-9-]+:[ ]*$/ { out(); svc = $1; sub(/:$/, "", svc); nm = fx = uf = zone = br = lk = nets = ""; next }
        svc != "" && /^    network_mode: / { nm = "yes" }
        svc != "" && /^    networks:/ { nets = "yes" }
        svc != "" && /mediastack\.networks\.fixed: "true"/ { fx = "true" }
        svc != "" && /mediastack\.user_facing: "/ { uf = val("mediastack.user_facing") }
        svc != "" && /mediastack\.zone: "/ { zone = val("mediastack.zone") }
        svc != "" && /mediastack\.bridges: "/ { br = val("mediastack.bridges"); if ($0 ~ /" *# *[^ ]/) br = br " #why" }
        svc != "" && /mediastack\.links: "/ { lk = val("mediastack.links") }
        END { out() }' services/*/compose.yml)
# the portal's Getting started page lists every household app from its own
# words: a user-facing service says what it is for, and how people sign in
for f in services/*/compose.yml; do
    awk '/mediastack\.user_facing: "true"/ { uf = 1 } /mediastack\.guide: "[^"]/ { g = 1 } /mediastack\.guide\.signin: "[^"]/ { si = 1 }
         END { exit !(uf && !(g && si)) }' "$f" || continue
    s=${f#services/}; s=${s%/compose.yml}
    echo "FAIL guide: $s is user-facing, but the portal's Getting started page has nothing to say about it — label it mediastack.guide (what it is for, to the household) and mediastack.guide.signin (how they sign in; {portal}: the portal's name)"; rc=1
done
# the Docker socket is root on the host (:ro does not narrow its API), and
# even a read-only proxy hands out every container's environment (inspect):
# no container holds it — Traefik's routes are a file (H1; step 12a.2)
while IFS='|' read -r s; do
    echo "FAIL privileges: $s mounts the Docker socket — root on this host to whoever takes it over, and every container's secrets through inspect; the stack's containers reach no Docker API"; rc=1
done < <(awk '
        /^services:/ { ins = 1; next }
        /^[^ #]/ { svc = ""; ins = 0; next }
        ins && /^  [a-z0-9-]+:[ ]*$/ { svc = $1; sub(/:$/, "", svc); next }
        svc != "" && /docker\.sock/ && !/^[ ]*#/ { print svc }' services/*/compose.yml)
checked=0
while IFS='|' read -r s mgd rst hc lbl; do
    [[ "$mgd" == yes && "$rst" != no ]] || continue
    checked=$((checked+1))
    case "$lbl" in
        "")    [[ "$hc" == yes ]] || grep -qE "^${s//-/_}_update_probe\(\)" services/*/*.sh \
                   || { echo "FAIL health: $s has no healthcheck and no ${s//-/_}_update_probe — update would pass it as soon as it runs; give it one, or label it mediastack.health: \"image\" if its image ships one"; rc=1; } ;;
        image) [[ "$hc" == no ]] || { echo "FAIL health: $s says its image ships its healthcheck, but has one of its own — drop the label"; rc=1; } ;;
        *)     echo "FAIL health: $s says mediastack.health: \"$lbl\" — the only value is image"; rc=1 ;;
    esac
done < <(health_rows)
(( checked )) || { echo "FAIL health: no long-running service found — the compose files were not read"; rc=1; }

# its page: every service folder (not _shared ones) has a README.md with a
# "## Known gaps" heading (docs/contributing-a-service.md, step 7) — a new
# service's folder brings its page
pages=0
for d in services/*/; do
    n=$(basename "$d"); [[ "$n" == _* ]] && continue
    if [[ -f "$d/README.md" ]]; then
        pages=$((pages+1))
        grep -qx '## Known gaps' "$d/README.md" || { echo "FAIL pages: services/$n/README.md has no '## Known gaps' heading — none known: say so under it"; rc=1; }
    else
        echo "FAIL pages: services/$n has no README.md — a service brings its page (docs/contributing-a-service.md, step 7)"; rc=1
    fi
done
(( pages )) || { echo "FAIL pages: no service page found — the service folders were not read"; rc=1; }

# the shared blocks: each fragment carries its own (anchors do not cross
# include:), so 35 copies — each the same as the canonical one below, or one
# drifts unseen. x-armour where a service is managed (recyclarr, a one-shot
# run, has none) — a code review, Dec 2026
anchor() { # anchor FILE NAME -> the block, its own lines: the key and what is indented under it
    awk -v k="^$2:" '$0 ~ k { p = 1; print; next } p && /^[[:space:]]+[^[:space:]]/ { print; next } p { exit }' "$1"
}
want_logging='x-logging: &logging
  driver: json-file
  options:
    max-size: ${LOG_MAX_SIZE:-10m}
    max-file: ${LOG_MAX_FILE:-3}'
want_armour='x-armour: &no-foreign-watchtower
  com.centurylinklabs.watchtower.enable: "false"'
frags=0
for f in services/*/compose.yml; do
    frags=$((frags+1))
    [[ "$(anchor "$f" x-logging)" == "$want_logging" ]] || { echo "FAIL anchors: $f's x-logging is not the shared one (copy it from check-registries)"; rc=1; }
    got=$(anchor "$f" x-armour)
    if grep -q 'mediastack.managed: "true"' "$f"; then
        [[ "$got" == "$want_armour" ]] || { echo "FAIL anchors: $f's x-armour is missing or not the shared one (copy it from check-registries)"; rc=1; }
    elif [[ -n "$got" && "$got" != "$want_armour" ]]; then
        echo "FAIL anchors: $f's x-armour is not the shared one (copy it from check-registries)"; rc=1
    fi
done
(( frags )) || { echo "FAIL anchors: no compose fragment found — the service folders were not read"; rc=1; }

# docker-compose.yml's include list: in name order (radarr before radarr-4k),
# so a new service has one place to go
inc=$(sed -n '/^include:/,/^$/s|^  - services/\([^/]*\)/compose.yml$|\1|p' docker-compose.yml)
[[ -n "$inc" ]] || { echo "FAIL include: docker-compose.yml's include list was not read"; rc=1; }
[[ "$inc" == "$(LC_ALL=C sort <<<"$inc")" ]] || { echo "FAIL include: docker-compose.yml's include list is not in name order — first out of place: $(diff <(echo "$inc") <(LC_ALL=C sort <<<"$inc") | awk '/^< / && !f { print substr($0, 3); f = 1 }')"; rc=1; }

# the kinds of media (lib/kinds.tsv): each one's setting in the schema and the
# example with its name as the default; a fragment names a kind's folder by
# its setting, never a fixed name (Navidrome read media/music whatever
# MEDIA_DIR_MUSIC said, found Dec 2026); which app files into or shows which
# kind is its mediastack.kinds label, held both ways to its mounts, its root
# folder and its download label
kind_rows=$(grep -vE '^(#|[[:space:]]*$)' lib/kinds.tsv || true)
[[ -n "$kind_rows" ]] || { echo "FAIL kinds: lib/kinds.tsv was not read"; rc=1; }
declare -A kset=() kcat=() kname=()   # setting -> kind; category -> kind; kind -> 1
while IFS=$'\t' read -r k s c v extra; do
    [[ -n "$k" ]] || continue
    [[ -z "$extra" && -n "$v" ]] || { echo "FAIL kinds: $k's row does not have its four columns"; rc=1; continue; }
    [[ "$k" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "FAIL kinds: '$k' is not a kind's name (lower case, digits, -)"; rc=1; }
    [[ -z "${kname[$k]:-}" ]] || { echo "FAIL kinds: $k is listed twice"; rc=1; }
    [[ "$v" == yes || "$v" == no ]] || { echo "FAIL kinds: $k's video column says '$v' — yes or no"; rc=1; }
    [[ "$(awk -F'\t' -v s="$s" '$1 == s { print $2 "|" $5 }' lib/env.schema.tsv)" == "dirname|$k" ]] \
        || { echo "FAIL kinds: $k's setting $s is not in lib/env.schema.tsv as a dirname defaulting to $k"; rc=1; }
    grep -qx "$s=$k" .env.example || { echo "FAIL kinds: .env.example has no line $s=$k"; rc=1; }
    kset[$s]=$k; kname[$k]=1
    if [[ "$c" != - ]]; then
        [[ -z "${kcat[$c]:-}" ]] || { echo "FAIL kinds: the download folder $c is both ${kcat[$c]}'s and $k's"; rc=1; }
        kcat[$c]=$k
    fi
done <<<"$kind_rows"
kind_of() { # kind_of '${MEDIA_DIR_X:-name}' -> the kind it names, or nothing
    local re='^\$\{([A-Z0-9_]+):-([a-z0-9-]+)\}$'
    [[ "$1" =~ $re && "${kset[${BASH_REMATCH[1]}]:-}" == "${BASH_REMATCH[2]}" ]] && echo "${BASH_REMATCH[2]}"
}
for f in services/*/compose.yml; do
    svc=${f#services/}; svc=${svc%/compose.yml}
    kl=$(sed -nE 's/^ +mediastack\.kinds: "([^"]*)".*/\1/p' "$f")
    declare -A said=()   # its label's entries: "kind" (through /data) and "kind path ro|rw"
    said=()
    for e in $kl; do
        k=${e%%:*}; p=${e#"$k"}; p=${p#:}; ro=rw
        [[ "$p" == *:ro ]] && { ro=ro; p=${p%:ro}; }
        [[ -n "${kname[$k]:-}" ]] || { echo "FAIL kinds: $svc's mediastack.kinds names '$k', which is no kind in lib/kinds.tsv"; rc=1; continue; }
        if [[ -z "$p" ]]; then
            said[$k]=1
            grep -qE '^ +- \$\{DATA_ROOT\}:/data$' "$f" || { echo "FAIL kinds: $svc files into $k through /data (mediastack.kinds), but does not mount \${DATA_ROOT}:/data whole"; rc=1; }
        else
            said["$k $p $ro"]=1
            s=$(awk -F'\t' -v k="$k" '$1 == k { print $2 }' <<<"$kind_rows")
            ros=""; [[ "$ro" == rw ]] || ros=":ro"
            want="^ +- \\\$\{DATA_ROOT\}/media/\\\$\{$s:-$k\}:$p$ros\$"
            grep -qE "$want" "$f" || { echo "FAIL kinds: $svc's mediastack.kinds says it mounts $k's folder at $p ($ro), which $f does not"; rc=1; }
        fi
    done
    while IFS= read -r m; do
        [[ -n "$m" ]] || continue
        rest=${m#*/media}
        [[ "$rest" == "" || "$rest" == :* ]] && continue   # media/ whole (Jellyfin, ErsatzTV)
        rest=${rest#/}
        if [[ "$rest" == \$\{* ]]; then ref=${rest%%\}*}\}; else ref=${rest%%[:/]*}; fi
        rest=${rest#"$ref"}   # what follows it: :/target[:ro] for a mount
        k=$(kind_of "$ref" || true)
        [[ -n "$k" ]] || { echo "FAIL kinds: $f names the media folder '$ref' — name a kind's folder by its setting (lib/kinds.tsv), e.g. \${MEDIA_DIR_MUSIC:-music}"; rc=1; continue; }
        case "$m" in
            '${DATA_ROOT}'*:*)   # a mount: in its mediastack.kinds, as it is
                tgt=${rest#:}; ro=rw; [[ "$tgt" == *:ro ]] && ro=ro; tgt=${tgt%%:*}
                [[ -n "${said["$k $tgt $ro"]:-}" ]] || { echo "FAIL kinds: $svc mounts $k's folder at $tgt ($ro), which its mediastack.kinds does not say"; rc=1; } ;;
            *) [[ -n "${said[$k]:-}" ]] || { echo "FAIL kinds: $svc files into $k ($m), which its mediastack.kinds does not name"; rc=1; } ;;
        esac
    done < <(grep -oE '(\$\{DATA_ROOT\}|/data)/media[^[:space:]"]*"?' "$f" | sed 's/"$//' || true)
    c=$(sed -nE 's/^ +mediastack\.category: "([^"]*)".*/\1/p' "$f")
    if [[ -n "$c" ]]; then
        k=${kcat[$c]:-}
        [[ -n "$k" && ( -n "${said[$k]:-}" || -n "$(printf '%s\n' "${!said[@]}" | grep -E "^$k [^ ]+ rw$" || true)" ) ]] \
            || { echo "FAIL kinds: $svc sends downloads as '$c', which is not the category of a kind it writes (its mediastack.kinds)"; rc=1; }
    fi
    unset said
done
# the label catalogue (lib/labels.tsv): every mediastack.* label a fragment
# sets is in it, with a value of its type — doctor holds a service of yours
# to the same list, so a typo cannot hide; and every label in it is set by a
# fragment or read by the code (none left over)
# shellcheck source=lib/labels.sh
SCRIPT_DIR=. source lib/labels.sh
lab_rows=$(label_rows || true)
[[ -n "$lab_rows" ]] || { echo "FAIL labels: lib/labels.tsv was not read"; rc=1; }
while IFS=$'\t' read -r l t a m extra; do
    [[ -n "$l" ]] || continue
    [[ -z "$extra" && -n "$m" ]] || { echo "FAIL labels: $l's row does not have its four columns"; rc=1; }
    [[ "$a" =~ ^(-|access|vpn|ports|folders|identity|extras)$ ]] || { echo "FAIL labels: $l's asked column says '$a'"; rc=1; }
    lrc=0; label_value_ok "$t" x || lrc=$?
    (( lrc < 2 )) || { echo "FAIL labels: $l's value type '$t' is none lib/labels.sh knows"; rc=1; }
    grep -rqF -- "$l" services/*/compose.yml lib/*.sh services/*/*.sh mediastack.sh \
        || { echo "FAIL labels: $l is in lib/labels.tsv but no fragment sets it and no code reads it"; rc=1; }
done <<<"$lab_rows"
for f in services/*/compose.yml; do
    # each label line, its value unquoted and compose's ${X:-default} read as the default
    p=$(sed -nE "s/^ +(mediastack\.[a-z0-9_.-]+): *(\"([^\"]*)\"|'([^']*)'|([^ #]+)).*/\1\t\3\4\5/p" "$f" \
        | sed -E 's/\$\{[A-Z0-9_]+:-([^}]*)\}/\1/g; s/\$\{[A-Z0-9_]+\}/x/g' | label_problems "$f")
    [[ -z "$p" ]] || { sed 's/^/FAIL labels: /' <<<"$p"; rc=1; }
done
scripts/labels-doc.sh --check 2>&1 | sed 's/^/FAIL labels: /' || true
scripts/labels-doc.sh --check >/dev/null 2>&1 || rc=1
scripts/relations-doc.sh --check 2>&1 | sed 's/^/FAIL relations: /' || true
scripts/relations-doc.sh --check >/dev/null 2>&1 || rc=1

(( rc == 0 )) && echo "OK registries: every listed name has its function under services/"
exit $rc
