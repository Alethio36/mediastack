#!/usr/bin/env bash
# shellcheck disable=SC2034  # RENDERED_JSON is read by the sourced render()
# test-render.sh — the compose config must render from a fresh .env.example
# through vpn_gen, and keep rendering across the your-service lifecycle that
# `new-service` and its documented removal go through:
#
#   1. .env.example -> vpn_gen -> config renders; vpn_gen is byte-stable
#   2. + a toggle service as a drop-in (custom/compose.d/, what new-service
#      writes) -> vpn_gen sees it, the overlay carries its stanza, it renders
#   3. the drop-in is removed and vpn_gen is NOT re-run -> the stale overlay
#      must break the render (this is the bug `up` regenerates first for —
#      if it stops failing, the test no longer proves what it claims)
#   4. vpn_gen (the `up` order) -> overlay drops the stanza, config renders
#   5. the shard rules hold for every shipped fragment, and a two-container
#      drop-in shard renders with its member found and not managed
#   6. every web interface declares mediastack.auth, and exactly the gated
#      ones' routes carry the mediastack-gate middleware — or, for a tool with
#      no login of its own (mediastack.auth.ownlogin: false, Apprise),
#      mediastack-portal-only, with its host port on 127.0.0.1 only; and no
#      /api path skips the gate (one key everybody shares)
#   7. no container inherits the host's search domain: every service with its
#      own network declares dns_search ["."] (fragment or vpn_gen), and none
#      sharing another's network carries one (Docker refuses it)
#   8. every container's log is size-capped (json-file with max-size and
#      max-file) — Docker's default keeps it until the disk fills
#   9. a data store with one consumer is on an internal network (no route
#      out) with that consumer alone: nothing else reaches or resolves it
#  10. every container on its zone's networks (lib/networks.tsv)
#  11. no bind mount from a service's own folder: a fragment's relative path
#      resolves there, never at the repo
#  12. the import gate: with ClamAV on, each app that imports downloads
#      mounts the gate and ClamAV's folder; nothing else does, nor any off
#
# Runs on a throwaway copy of the repo; the working tree is never touched.
# Needs `docker compose` (the standalone plugin renders without a daemon).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
repo=$PWD

# tracked files only: on a deployed checkout the repo dir also holds
# config/, cache/ and backups/, and none of that belongs in a render test
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
git -C "$repo" ls-files -z | (cd "$repo" && xargs -0 cp --parents -t "$work")
cd "$work"
cp .env.example .env

renders() { # renders <label> -> 0 if the full profile set renders
    local err; err=$(mktemp)
    if sudo docker compose --project-directory "$work" \
            -f docker-compose.yml ${1:+-f "$1"} -f "$OVERLAY_FILE" \
            --profile "*" config -q 2>"$err"; then
        rm -f "$err"; return 0
    fi
    sed 's/^/    compose: /' "$err" >&2; rm -f "$err"; return 1
}

# the entrypoint minus its last line (main "$@"), sourced for vpn_gen
lib=$(mktemp .test-render.XXXXXX)
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"; rm -f "$lib"
# defined AFTER the source: the entrypoint has its own fail() that only prints
t_fail() { echo "ERROR $*" >&2; exit 1; }

echo ":: 1. fresh .env.example"
# every fragment is included — one left out renders fine and is silently absent
missing=$(for f in services/*/compose.yml; do grep -qxF "  - $f" docker-compose.yml || echo "$f"; done)
[[ -z "$missing" ]] || t_fail "fragments docker-compose.yml does not include: $missing"
vpn_gen
[[ -s "$OVERLAY_FILE" ]] || t_fail "vpn_gen wrote no overlay"
renders "" || t_fail "base config does not render"
# every variable a fragment reads is declared in .env.example (a value may be
# empty — a secret written later — but an UNDECLARED one is a stale example)
unset_vars=$(sudo docker compose --project-directory "$work" -f docker-compose.yml -f "$OVERLAY_FILE" \
    --profile "*" config -q 2>&1 | grep -oE 'The \\?"[A-Z0-9_]+\\?" variable is not set' || true)
[[ -z "$unset_vars" ]] || t_fail "variables read by a fragment but absent from .env.example:"$'\n'"$unset_vars"
cp "$OVERLAY_FILE" "$work/overlay.first"
vpn_gen
cmp -s "$OVERLAY_FILE" "$work/overlay.first" || t_fail "vpn_gen is not byte-stable for identical inputs"
echo "OK base renders; overlay byte-stable ($(grep -c '^  [a-z0-9-]*:$' "$OVERLAY_FILE") stanzas)"

echo ":: 2. toggle service added as a drop-in (custom/compose.d/)"
mkdir -p custom/compose.d
cp "$repo/scripts/fixtures/toggle-service.override.yml" custom/compose.d/hello.yml
vpn_gen
grep -q '^  hello:$' "$OVERLAY_FILE" || t_fail "overlay has no stanza for the drop-in service"
renders custom/compose.d/hello.yml || t_fail "config with the drop-in service does not render"
echo "OK drop-in service seen by vpn_gen and renders"

echo ":: 3. drop-in removed, overlay stale"
rm custom/compose.d/hello.yml
if renders "" 2>/dev/null; then
    t_fail "a stale overlay stanza rendered — this test no longer proves the up-order regen matters"
fi
echo "OK stale overlay breaks the render (as expected)"
# the stack's own render rewrites it, once, instead of failing every command
# after a hand pull or mid-upgrade (traefik-socket, found live 7 Dec 2026)
out=$( (RENDERED_JSON=""; render; echo "rendered ${#RENDERED_JSON}") 2>&1 )
[[ "$out" == *"named a service your compose files no longer have — rewritten"* && "$out" == *"rendered "[1-9]* ]] \
    || t_fail "the stack's render did not heal a stale overlay: $out"
grep -q '^  hello:$' "$OVERLAY_FILE" && t_fail "the healed overlay still carries the removed service"
echo "OK the stack's render rewrites a stale overlay and carries on"

echo ":: 4. vpn_gen before render (the up order)"
vpn_gen
grep -q '^  hello:$' "$OVERLAY_FILE" && t_fail "overlay still carries the removed service"
renders "" || t_fail "config does not render after vpn_gen"
cmp -s "$OVERLAY_FILE" "$work/overlay.first" || t_fail "overlay differs from the original after add+remove"
echo "OK render: overlay regenerated, config renders, identical to step 1"

echo ":: 5. shards: the shipped fragments and a two-container drop-in"
RENDERED_JSON=""; bad=$(shard_problems)
[[ -z "$bad" ]] || t_fail "the shipped fragments break the shard rules:"$'\n'"$bad"
cp "$repo/scripts/fixtures/shard-service.yml" custom/compose.d/shardapp.yml
vpn_gen; RENDERED_JSON=""
[[ "$(svc_members shardapp)" == shardapp-db ]] || t_fail "the drop-in's member was not found: $(svc_members shardapp)"
bad=$(shard_problems); [[ -z "$bad" ]] || t_fail "a well-formed drop-in shard reported: $bad"
grep -qx shardapp-db <<<"$(svc_managed)" && t_fail "a member must not be listed as a managed service"
rm custom/compose.d/shardapp.yml; vpn_gen
echo "OK shard rules hold for the shipped fragments and a rendered drop-in shard"
# a file of yours from before the zones names the network 'mediastack': said, with compose's words and the fix
printf 'services:\n  oldnet:\n    image: traefik/whoami:v1.10\n    networks: [mediastack]\n' > custom/compose.d/oldnet.yml
out=$( (vpn_gen) 2>&1 ) && t_fail "a drop-in on the old network rendered"
grep -q "naming the network 'mediastack'" <<<"$out" && grep -q "mediastack" <<<"$out" || t_fail "the old network's drop-in: not said how to fix it: $out"
rm custom/compose.d/oldnet.yml; vpn_gen
echo "OK a drop-in on the old network: refused, with compose's words and the fix"

echo ":: 6. every web interface declares who logs it in; gated routes carry the gate"
# every app enabled, so each one's routes are here to check (gluetun carries
# only the enabled ones': that rule is checked at the end of this section)
RENDERED_JSON=""; render; vpn_gen "$(jq -r '.services | keys | join(",")' <<<"$RENDERED_JSON")"
RENDERED_JSON=""; render
ROUTES=$(grep -v '^#' "$(edge_routes_file)")   # Traefik's routes: a file vpn_gen writes, not labels (services/traefik/edge.sh)
bad=$(jq -r '.services | to_entries[] | select(.value.labels["mediastack.subdomain"] != null)
    | select((.value.labels["mediastack.auth"] // "") | IN("gate","native","open") | not) | .key' <<<"$RENDERED_JSON")
[[ -z "$bad" ]] || t_fail "web interfaces without mediastack.auth (gate|native|open): $bad"
for s in $(jq -r '.services | to_entries[] | select(.value.labels["mediastack.subdomain"] != null) | .key' <<<"$RENDERED_JSON"); do
    r=$(edge_router_name "$s"); auth=$(jq -r --arg s "$s" '.services[$s].labels["mediastack.auth"]' <<<"$RENDERED_JSON")
    mw=$(jq -r --arg r "$r" '.http.routers[$r].middlewares // [] | join(",")' <<<"$ROUTES")
    own=$(jq -r --arg s "$s" '.services[$s].labels["mediastack.auth.ownlogin"] // ""' <<<"$RENDERED_JSON")
    if [[ "$own" == false ]]; then
        [[ "$auth" == gate ]] || t_fail "$s has no login of its own, so it must be gated (got: $auth)"
        [[ "$mw" == *mediastack-portal-only@file* && "$mw" != *mediastack-gate@file* ]] \
            || t_fail "$s has no login of its own: its route ($r) must carry mediastack-portal-only (got: $mw)"
        # its port: this host only, whatever the account model
        ports=$(jq -r --arg s "$s" '[.services[$s].ports[]?, (if .services[$s].network_mode == "service:gluetun" then .services.gluetun.ports[]? else empty end)]
            | map(select(.target == ($ARGS.named.cp | tonumber))) | map(.host_ip // "any") | join(",")' \
            --arg cp "$(jq -r --arg s "$s" '.services[$s].labels["mediastack.port"]' <<<"$RENDERED_JSON")" <<<"$RENDERED_JSON")
        [[ -z "$ports" || "$ports" =~ ^127\.0\.0\.1(,127\.0\.0\.1)*$ ]] \
            || t_fail "$s has no login of its own: its host port must listen on 127.0.0.1 only (got: $ports)"
    elif [[ "$auth" == gate ]]; then [[ "$mw" == *mediastack-gate@file* ]] || t_fail "$s is gated but its route ($r) has no mediastack-gate middleware"
    else [[ "$mw" != *mediastack-gate@file* ]] || t_fail "$s is $auth but its route carries the gate"; fi
done
grep -q 'mediastack.auth.ownlogin: "false"' services/apprise/compose.yml || t_fail "Apprise has no login of its own: it says so"
# an API guarded by one shared key never skips the gate: everyone who ever
# opened the app could read that key (docs/design-access.md, decision 9)
bad=$(grep -lE 'mediastack\.auth\.bypass: *"[^"]*/api' services/*/compose.yml || true)
[[ -z "$bad" ]] || t_fail "an /api path skips the gate (one key everybody shares): $(tr '\n' ' ' <<<"$bad")"
# a path that skips the gate: only on a gated tool, as its own router without the gate
for s in $(jq -r '.services | to_entries[] | select(.value.labels["mediastack.auth.bypass"] != null) | .key' <<<"$RENDERED_JSON"); do
    [[ "$(jq -r --arg s "$s" '.services[$s].labels["mediastack.auth"]' <<<"$RENDERED_JSON")" == gate ]] || t_fail "$s: a gate bypass on a service that is not gated"
    r=$(edge_router_name "$s")
    rule=$(jq -r --arg r "$r-api" '.http.routers[$r].rule // ""' <<<"$ROUTES")
    for p in $(jq -r --arg s "$s" '.services[$s].labels["mediastack.auth.bypass"]' <<<"$RENDERED_JSON"); do
        [[ "$rule" == *"PathPrefix(\`$p\`)"* ]] || t_fail "$s: its $r-api router does not cover $p (got: $rule)"
    done
    # past the gate: no gate — and never a username header a client made up
    [[ "$(jq -r --arg r "$r-api" '.http.routers[$r].middlewares // [] | join(",")' <<<"$ROUTES")" == "mediastack-strip@file" ]] \
        || t_fail "$s: its API router must carry mediastack-strip (and not the gate)"
done
# while the portal guards them (MEDIASTACK_GATE_BIND=127.0.0.1:), a gated
# tool's host port listens on 127.0.0.1 only — and nothing else's changes
web_ips() { # -> "<svc> <auth> <host_ip|none>" per web interface, from the current render
    local s pub nm cp
    for s in $(jq -r '.services | to_entries[] | select(.value.labels["mediastack.subdomain"] != null) | .key' <<<"$RENDERED_JSON"); do
        pub=$s; nm=$(jq -r --arg s "$s" '.services[$s].network_mode // ""' <<<"$RENDERED_JSON"); [[ "$nm" == service:* ]] && pub=${nm#service:}
        cp=$(jq -r --arg s "$s" '.services[$s].labels["mediastack.port"]' <<<"$RENDERED_JSON")
        echo "$s $(jq -r --arg s "$s" '.services[$s].labels["mediastack.auth"]' <<<"$RENDERED_JSON") $(jq -r --arg p "$pub" --argjson t "$cp" \
            '[.services[$p].ports[]? | select(.target == $t) | (.host_ip // "any")][0] // "none"' <<<"$RENDERED_JSON")"
    done
}
open_ips=$(web_ips)
env_set MEDIASTACK_GATE_BIND "127.0.0.1:"; RENDERED_JSON=""; render
while read -r s auth ip; do
    before=$(awk -v s="$s" '$1==s{print $3}' <<<"$open_ips")
    [[ "$ip" == none ]] && continue   # not published on the host at all
    if [[ "$auth" == gate ]]; then [[ "$ip" == 127.0.0.1 ]] || t_fail "$s is gated but its host port listens on '$ip'"
    else [[ "$ip" == "$before" ]] || t_fail "$s is $auth but closing the gate moved its host port ($before -> $ip)"; fi
done < <(web_ips)
env_set MEDIASTACK_GATE_BIND ""; RENDERED_JSON=""
# the zones with a fixed range (lib/networks.tsv): their ranges, Traefik's fixed address on each
render
for z in backend:172.31.250 frontend:172.31.251; do
    p=${z#*:}; z=${z%%:*}
    net=$(jq -c --arg n "mediastack-$z" '.networks[$n].ipam.config[0]' <<<"$RENDERED_JSON")
    [[ "$(jq -r '.subnet' <<<"$net")" == "$p.0/24" && "$(jq -r '.ip_range' <<<"$net")" == "$p.128/25" ]] \
        || t_fail "mediastack-$z has no fixed range: $net"
    [[ "$(jq -r --arg n "mediastack-$z" '.services.traefik.networks[$n].ipv4_address' <<<"$RENDERED_JSON")" == "$p.2" ]] \
        || t_fail "Traefik has no fixed address on mediastack-$z"
    # an app signs in from either side: the portal's and LDAP's names lead to Traefik on both
    jq -e --arg n "mediastack-$z" '.services.traefik.networks[$n].aliases | any(startswith("portal.")) and any(startswith("ldap."))' <<<"$RENDERED_JSON" >/dev/null \
        || t_fail "on mediastack-$z, the portal's and LDAP's names must lead to Traefik"
done
# the apps people sign in to themselves: with a domain (MEDIASTACK_DOMAIN_BIND,
# domain_bind_sync) this host only — people use its addresses; without one the
# LAN, their only way in (Navidrome, Kavita and Audiobookshelf listened on
# 127.0.0.1 always: unreachable without a domain, 30 Nov 2026)
for want in any 127.0.0.1; do
    if [[ "$want" == any ]]; then env_set MEDIASTACK_DOMAIN_BIND ""; else env_set MEDIASTACK_DOMAIN_BIND "127.0.0.1:"; fi
    RENDERED_JSON=""; render
    for a in seerr:5055 wizarr:5690 navidrome:4533 kavita:5000 audiobookshelf:13378; do
        got=$(jq -r --arg s "${a%%:*}" --argjson t "${a#*:}" '[.services[$s].ports[]? | select(.target == $t) | (.host_ip // "any")][0] // "none"' <<<"$RENDERED_JSON")
        [[ "$got" == "$want" ]] || t_fail "${a%%:*}: its host port listens on '$got' — with$([[ $want == any ]] && echo out) a domain it must be '$want'"
    done
done
env_set MEDIASTACK_DOMAIN_BIND ""; RENDERED_JSON=""
# only an enabled app behind the VPN is published on gluetun — .env.example
# enables qBittorrent, not Bazarr. Every VPN-capable app's port used to be
# there: a host program on a disabled app's port stopped gluetun and every
# app behind it (the install matrix, 30 Nov 2026)
vpn_gen; RENDERED_JSON=""; render
gp=" $(jq -r '[.services.gluetun.ports[]?.target | tostring] | join(" ")' <<<"$RENDERED_JSON") "
[[ "$gp" == *" 8085 "* ]] || t_fail "qbittorrent is enabled and behind the VPN: its port must be on gluetun (has:$gp)"
[[ "$gp" != *" 6767 "* ]] || t_fail "bazarr is not enabled: its port must not be on gluetun (has:$gp)"
jq -e '.http.routers.bazarr == null' <<<"$(grep -v '^#' "$(edge_routes_file)")" >/dev/null \
    || t_fail "bazarr is not enabled: no route of its"
jq -e '[.services[].labels // {} | keys[] | select(startswith("traefik.http.routers.") and (. | test("bazarr|qbittorrent")))] | length == 0' <<<"$RENDERED_JSON" >/dev/null \
    || t_fail "no route rides on a container's labels (gluetun's least: a rename would bounce the tunnel)"
jq -e '.services.bazarr.network_mode == "service:gluetun"' <<<"$RENDERED_JSON" >/dev/null \
    || t_fail "bazarr's own stanza is written either way: enabled later, it joins gluetun"
echo "OK every web interface declares mediastack.auth; the gate is on exactly the gated routes"

echo ":: 7. no host search domain: own network -> dns_search [\".\"], shared network -> none"
RENDERED_JSON=""; render
own=$(jq -r '.services | to_entries[] | select(.value.network_mode == null) | .key' <<<"$RENDERED_JSON")
shared=$(jq -r '.services | to_entries[] | select(.value.network_mode != null) | .key' <<<"$RENDERED_JSON")
# both kinds must be present, or this proves only half the rule (vpn_gen writes both)
[[ -n "$own" && -n "$shared" ]] || t_fail "the default render needs services on and off the VPN to test both"
bad=$(jq -r '.services | to_entries[] | select(.value.network_mode == null)
    | select((.value.dns_search // []) != ["."]) | .key' <<<"$RENDERED_JSON")
[[ -z "$bad" ]] || t_fail "inherit the host's search domain (declare dns_search: [\".\"]): $bad"
bad=$(jq -r '.services | to_entries[] | select(.value.network_mode != null)
    | select(.value.dns_search != null) | .key' <<<"$RENDERED_JSON")
[[ -z "$bad" ]] || t_fail "share another container's network but declare dns_search (Docker refuses it): $bad"
echo "OK $(wc -w <<<"$own") services declare no search domain; $(wc -w <<<"$shared") use gluetun's"

echo ":: 8. every container's log is size-capped"
bad=$(jq -r '.services | to_entries[] | select(.value.logging.driver != "json-file"
    or (.value.logging.options["max-size"] // "") == "" or (.value.logging.options["max-file"] // "") == "") | .key' <<<"$RENDERED_JSON")
[[ -z "$bad" ]] || t_fail "an uncapped log grows until the disk fills (add logging: *logging): $bad"
echo "OK $(jq '.services | length' <<<"$RENDERED_JSON") services cap their logs"

echo ":: 9. a one-consumer data store: on an internal network with its consumer alone"
for pair in "mediastack-authentik-db|authentik-db|authentik authentik-db authentik-worker" \
            "mediastack-search|meilisearch|jellysearch meilisearch"; do
    IFS='|' read -r net store members <<<"$pair"
    [[ "$(jq -r --arg n "$net" '.networks[$n].internal' <<<"$RENDERED_JSON")" == true ]] \
        || t_fail "$net must be internal: the data store on it has no route out"
    [[ "$(jq -c --arg s "$store" '.services[$s].networks | keys' <<<"$RENDERED_JSON")" == "[\"$net\"]" ]] \
        || t_fail "$store must be on $net alone, off the stack network"
    got=$(jq -r --arg n "$net" '[.services | to_entries[] | select((.value.networks // {}) | has($n)) | .key] | sort | join(" ")' <<<"$RENDERED_JSON")
    [[ "$got" == "$members" ]] || t_fail "$net joins exactly $members (got: $got)"
done
echo "OK authentik-db, meilisearch: internal networks, their consumers alone"

echo ":: 10. the zones (lib/networks.tsv): every container on its labels' networks, none on compose's default"
RENDERED_JSON=""; render
bad=$(jq -r '.services | to_entries[] | select(.value.network_mode == null)
    | select(((.value.networks // {}) | keys | length) == 0 or ((.value.networks // {}) | keys | any(startswith("mediastack-") | not))) | .key' <<<"$RENDERED_JSON")
[[ -z "$bad" ]] || t_fail "on compose's default network, or one the stack does not make (vpn_gen writes the membership from labels): $bad"
bj=$(vpn_base_json)
while read -r s; do
    want=$(net_members "$s" "$bj" | tr -d ' ' | tr ',' '\n' | sort | paste -sd' ' -)
    got=$(jq -r --arg s "$s" '.services[$s].networks | keys | join(" ")' <<<"$RENDERED_JSON")
    [[ "$got" == "$want" ]] || t_fail "$s is on '$got', its labels say '$want'"
done < <(jq -r '.services | to_entries[] | select(.value.network_mode == null and .value.labels["mediastack.networks.fixed"] != "true") | .key' <<<"$RENDERED_JSON")
# the proof the zones exist for: no frontend app on the backend, unless it bridges (and says why)
bad=$(jq -r '.services | to_entries[] | select(.value.labels["mediastack.zone"] == "frontend")
    | select((.value.networks // {}) | has("mediastack-backend")) | select((.value.labels["mediastack.bridges"] // "") | test("backend") | not) | .key' <<<"$RENDERED_JSON")
[[ -z "$bad" ]] || t_fail "a frontend app on the backend without a bridge: $bad"
echo "OK every container on its zone and links; the frontend apart from the backend"

echo ":: 11. no bind mount from a service's own folder: a fragment's relative path resolves there, not at the repo"
# compose's include gives each fragment its own folder as its project
# directory: ./local/x in services/<name>/compose.yml is services/<name>/local/x
# — a path that does not exist, so Docker makes it a root-owned directory and
# mounts that (found live 2 Dec 2026: Unbound's config). A repo file is
# reached as ../../<path> from a fragment
# (the roots are relative in .env.example and land in the service folders
# here; an install stores them absolute — only the repo's own folders count)
bad=$(jq -r --arg s "$work/services/" '.services | to_entries[] | .key as $k | (.value.volumes // [])[]
    | select(.type == "bind" and (.source | startswith($s)) and (.source | test("/services/[^/]+/(local|custom|lib|scripts|docs)(/|$)"))) | "\($k): \(.source)"' <<<"$RENDERED_JSON")
[[ -z "$bad" ]] || t_fail "a bind mount inside a service's folder (a relative path from its fragment):"$'\n'"$bad"
got=$(jq -r '.services.unbound.volumes[]? | select(.target == "/etc/unbound/unbound.conf") | .source' <<<"$RENDERED_JSON")
[[ "$got" == "$work/local/unbound.conf" ]] || t_fail "Unbound's config is mounted from local/unbound.conf at the repo (got: ${got:-none})"
echo "OK every bind mount outside the service folders; Unbound's config from local/"

echo ":: 12. the import gate: with ClamAV on, each app that imports downloads mounts it; nothing else does"
# the overlay's paths resolve at the repo (-f files: the project directory),
# the gate's folder mounted whole (a single-file mount keeps the old file
# after a pull) and read-only; ClamAV's config from its own folder
prof=$(env_get COMPOSE_PROFILES)
env_set COMPOSE_PROFILES "$prof,lazylibrarian,clamav"
vpn_gen; renders "" || t_fail "ClamAV on: the config does not render"
gj=$(sudo docker compose --project-directory "$work" -f docker-compose.yml -f "$OVERLAY_FILE" --profile "*" config --format json 2>/dev/null)
for s in sonarr radarr lazylibrarian; do
    got=$(jq -c --arg s "$s" '[.services[$s].volumes[]? | select(.target | startswith("/mediastack/")) | [.source, .target, (.read_only // false)]]' <<<"$gj")
    [[ "$got" == "[[\"$work/services/clamav/gate\",\"/mediastack/gate\",true],[\"$work/config/clamav\",\"/mediastack/clamav\",false]]" ]] \
        || t_fail "$s, ClamAV on: the gate's folder (read-only) and ClamAV's (got: $got)"
done
[[ "$(jq -c '[.services.jellyfin.volumes[]? | select(.target | startswith("/mediastack/"))]' <<<"$gj")" == "[]" ]] || t_fail "jellyfin imports nothing: no gate"
got=$(jq -r '.services.clamav.volumes[]? | select(.target == "/etc/clamav/clamd.conf") | .source' <<<"$gj")
[[ "$got" == "$work/services/clamav/clamd.conf" ]] || t_fail "ClamAV's config from its own folder (got: ${got:-none})"
[[ "$(jq -c '.services.clamav.networks | keys' <<<"$gj")" == '["mediastack-scan"]' ]] || t_fail "ClamAV alone on its own network: $(jq -c '.services.clamav.networks' <<<"$gj")"
env_set COMPOSE_PROFILES "$prof"; vpn_gen
[[ -z "$(grep -n '/mediastack/' "$OVERLAY_FILE" || true)" ]] || t_fail "ClamAV off again: no gate in the overlay"
echo "OK the gate in Sonarr, Radarr and LazyLibrarian with ClamAV on, nowhere off; ClamAV alone on its network"

echo ":: 13. every kind's folder follows its setting (lib/kinds.tsv): renamed, no app mounts the old name"
# Navidrome read media/music whatever MEDIA_DIR_MUSIC said (found Dec 2026)
was_droot=$(env_get DATA_ROOT); droot="$work/data"; env_set DATA_ROOT "$droot"   # absolute: a relative one resolves in each fragment's folder (step 11)
for k in $(kinds); do env_set "$(kind_field "$k" 2)" "x-$k"; done
all=$(sudo docker compose --project-directory "$work" -f docker-compose.yml -f "$OVERLAY_FILE" --profile "*" config --format json)   # every service, on or off
while IFS=$'\t' read -r s src; do
    rel=${src#"$droot"/media}; rel=${rel#/}; rel=${rel%%/*}
    [[ -z "$rel" || "$rel" == x-* ]] || t_fail "$s mounts $src — a kind's folder by a fixed name, not its setting"
done < <(jq -r --arg m "$droot/media" '.services | to_entries[] | .key as $s | (.value.volumes // [])[]
    | select(.type == "bind" and (.source == $m or (.source | startswith($m + "/")))) | "\($s)\t\(.source)"' <<<"$all")
[[ "$(jq -r '.services.navidrome.volumes[] | select(.target == "/music") | .source' <<<"$all")" == "$droot/media/x-music" ]] \
    || t_fail "Navidrome does not read the music folder MEDIA_DIR_MUSIC names"
for k in $(kinds); do env_set "$(kind_field "$k" 2)" "$k"; done
env_set DATA_ROOT "$was_droot"
echo "OK every mount of a kind's folder follows its setting; Navidrome reads MEDIA_DIR_MUSIC's"

echo ":: 14. extra library folders (custom/libraries.ini): each app's mount in the overlay, beside the import gate's, and it renders"
prof=$(env_get COMPOSE_PROFILES); was_droot=$(env_get DATA_ROOT)
env_set DATA_ROOT "$work/data"   # absolute, as configure stores it (step 13)
env_set COMPOSE_PROFILES "$prof,radarr,bazarr,jellyfin,navidrome,kavita,audiobookshelf,clamav"
mkdir -p custom "$work/nas films"
printf '[films-nas]\nkind = movies\npath = %s\n[music-2]\nkind = music\n[pods-x]\nkind = podcasts\npath = %s\n' "$work/nas films" "$work/nas films/p" > custom/libraries.ini
vpn_gen
all=$(sudo docker compose --project-directory "$work" -f docker-compose.yml -f "$OVERLAY_FILE" --profile "*" config --format json) \
    || t_fail "the overlay with library folders does not render"
mnt() { jq -r --arg s "$1" --arg t "$2" '.services[$s].volumes[] | select(.target == $t) | "\(.source)|\(.read_only // false)"' <<<"$all"; }
[[ "$(mnt radarr /data/media/films-nas)" == "$work/nas films|false" && "$(mnt bazarr /data/media/films-nas)" == "$work/nas films|false" ]] \
    || t_fail "Radarr and Bazarr see a path folder where the other movies are: $(mnt radarr /data/media/films-nas)"
[[ "$(mnt jellyfin /media/films-nas)" == "$work/nas films|true" && "$(mnt navidrome /music-2)" == "$(env_get DATA_ROOT)/media/music-2|true" ]] \
    || t_fail "Jellyfin and Navidrome read theirs: $(mnt jellyfin /media/films-nas) $(mnt navidrome /music-2)"
[[ "$(mnt audiobookshelf /pods-x)" == "$work/nas films/p|false" ]] || t_fail "Audiobookshelf writes its podcasts folder: $(mnt audiobookshelf /pods-x)"
[[ "$(jq -r '.services.radarr.volumes[] | select(.target == "/mediastack/clamav") | .target' <<<"$all")" == /mediastack/clamav ]] \
    || t_fail "Radarr keeps the import gate's mounts beside the folder's"
rm custom/libraries.ini; env_set COMPOSE_PROFILES "$prof"; env_set DATA_ROOT "$was_droot"; vpn_gen
cmp -s "$OVERLAY_FILE" "$work/overlay.first" || t_fail "the file gone: the overlay as it was"
echo "OK each app sees the extra folders where it looks, beside the import gate; gone, the overlay as before"

echo ":: 15. a service of yours (custom/services/<name>/): read, its extra ports published with their protocol, TCP ones only behind the VPN (UDP said), a header-trusting one on this host only"
prof=$(env_get COMPOSE_PROFILES)
mkdir -p custom/services/myapp
cat > custom/services/myapp/compose.yml <<'YML'
services:
  myapp:
    image: alpine:3.22
    container_name: ${MYAPP_NAME:-mediastack-myapp}
    profiles: ["myapp"]
    labels:
      mediastack.managed: "true"
      mediastack.desc: "a test service of yours"
      mediastack.vpn: "false"
      mediastack.vpntoggle: "true"
      mediastack.config: "false"
      mediastack.subdomain: "myapp"
      mediastack.auth: "gate"
      mediastack.auth.header: "Remote-User"
      mediastack.zone: "frontend"
      mediastack.port: "8080"
      mediastack.ports.extra: "7359/udp 1901:1900/udp 6881/tcp"
YML
env_set COMPOSE_PROFILES "$prof,myapp"
RENDERED_JSON=""; vpn_gen
all=$(sudo docker compose --project-directory "$work" -f docker-compose.yml -f custom/services/myapp/compose.yml -f "$OVERLAY_FILE" --profile "*" config --format json) \
    || t_fail "a service of yours with extra ports does not render"
pts() { jq -r --arg s "$1" '[.services[$s].ports[]? | "\(.host_ip // ""):\(.published)>\(.target)/\(.protocol)"] | sort | join(" ")' <<<"$all"; }
[[ "$(pts myapp)" == "127.0.0.1:8080>8080/tcp :1901>1900/udp :6881>6881/tcp :7359>7359/udp" ]] \
    || t_fail "outside the VPN: its web port on this host only (it trusts a header), its extra ports on the LAN: $(pts myapp)"
env_set MYAPP_VPN true; RENDERED_JSON=""; out=$(vpn_gen 2>&1)
all=$(sudo docker compose --project-directory "$work" -f docker-compose.yml -f custom/services/myapp/compose.yml -f "$OVERLAY_FILE" --profile "*" config --format json)
# behind the VPN a UDP reply leaves by the tunnel, a TCP one comes back by eth0 (proven on the test box, 9-10 Dec 2026):
# its TCP port on gluetun, its UDP ports nowhere, and that is said
[[ "$(pts gluetun)" == *":6881>6881/tcp"* && "$(pts gluetun)" != *"7359"* && "$(pts gluetun)" != *"1900"* && -z "$(pts myapp)" \
   && "$out" == *"myapp is behind the VPN — its UDP ports (7359/udp 1901:1900/udp) are not published"* ]] \
    || t_fail "behind the VPN: its TCP port on gluetun, its UDP ones nowhere, said: gluetun $(pts gluetun) / myapp $(pts myapp) / $out"
env_del MYAPP_VPN
# a helper nobody opens (new-service's "nobody"): no address, no host port, still a VPN switch — its extra UDP port only (found live: vpn_gen asked it for an address)
sed -i '/mediastack.subdomain/d; /mediastack.auth/d; s/mediastack.zone: "frontend"/mediastack.zone: "backend"\n      mediastack.hostport: "false"/' custom/services/myapp/compose.yml
RENDERED_JSON=""; ( vpn_gen ) >/dev/null 2>&1 || t_fail "a helper nobody opens (no address, no host port): vpn_gen refused it"
all=$(sudo docker compose --project-directory "$work" -f docker-compose.yml -f custom/services/myapp/compose.yml -f "$OVERLAY_FILE" --profile "*" config --format json)
[[ "$(pts myapp)" == ":1901>1900/udp :6881>6881/tcp :7359>7359/udp" ]] || t_fail "a helper nobody opens: its extra ports only, no web port: $(pts myapp)"
sed -i '/mediastack.hostport/d' custom/services/myapp/compose.yml
RENDERED_JSON=""; out=$( ( vpn_gen ) 2>&1 ) && t_fail "a VPN switch with a host port and no address: taken"
[[ "$out" == *"myapp carries no mediastack.subdomain label"* ]] || t_fail "a host port and no address: said: $out"
rm -rf custom/services; env_set COMPOSE_PROFILES "$prof"; RENDERED_JSON=""; vpn_gen
echo "OK a service of yours: its folder read, extra ports with their protocol, TCP ones only behind the VPN (UDP said), a header-trusting one on this host only, a helper with no address"

echo ":: 16. no VPN at all (VPN=off): every service outside, the helpers follow, the choices held to each other"
prof=$(env_get COMPOSE_PROFILES)
all_svc=$(jq -r '.services | keys | join(",")' <<<"$RENDERED_JSON")
# with a VPN, as shipped: the helpers in gluetun's namespace, from the overlay (their fragments name no network)
for f in services/flaresolverr/compose.yml services/recyclarr/compose.yml; do
    grep -q 'network_mode' "$f" && t_fail "$f names its network itself — where it runs is the overlay's (mediastack.vpnfollow)"
done
RENDERED_JSON=""; vpn_gen "$all_svc"; RENDERED_JSON=""; render
for s in flaresolverr recyclarr radarr qbittorrent; do
    [[ "$(jq -r --arg s "$s" '.services[$s].network_mode // ""' <<<"$RENDERED_JSON")" == service:gluetun ]] \
        || t_fail "with a VPN: $s is not in gluetun's namespace"
done
[[ "$(svc_host flaresolverr)" == gluetun ]] || t_fail "with a VPN: Prowlarr would not reach FlareSolverr at gluetun ($(svc_host flaresolverr))"
# without one: nobody in gluetun's namespace, every helper and switch on its networks, addresses by name
env_set VPN off; env_set COMPOSE_PROFILES "$(tr ',' '\n' <<<"$all_svc" | grep -vxE 'gluetun|unbound' | paste -sd, -)"
RENDERED_JSON=""; out=$(vpn_gen 2>&1) || t_fail "VPN=off: vpn_gen refused: $out"
[[ "$out" != *"OUTSIDE the VPN"* ]] || t_fail "VPN=off: the torrent clients' outside warning still said on every up: $out"
renders "" || t_fail "VPN=off: the stack does not render"
RENDERED_JSON=""; render
ns=$(jq -r '[.services | to_entries[] | select((.value.network_mode // "") == "service:gluetun" and .key != "unbound") | .key] | join(" ")' <<<"$RENDERED_JSON")
[[ -z "$ns" ]] || t_fail "VPN=off: still in gluetun's namespace: $ns"
for s in flaresolverr recyclarr; do
    [[ "$(jq -r --arg s "$s" '.services[$s].networks | keys | join(",")' <<<"$RENDERED_JSON")" == *backend* ]] \
        || t_fail "VPN=off: $s is not on the backend"
done
[[ "$(svc_host flaresolverr)" == flaresolverr && "$(svc_host radarr)" == radarr ]] || t_fail "VPN=off: addresses do not follow: $(svc_host flaresolverr) $(svc_host radarr)"
svc_in_vpn qbittorrent && t_fail "VPN=off: qBittorrent counted behind the VPN"
env_set QBITTORRENT_VPN true; svc_in_vpn qbittorrent && t_fail "VPN=off: an old per-service override put qBittorrent behind a VPN there is none of"; env_del QBITTORRENT_VPN
[[ -z "$(vpn_mode_problem)" ]] || t_fail "VPN=off without gluetun: refused: $(vpn_mode_problem)"
[[ "$(vpn_mode_problem "$prof,gluetun")" == *"VPN=off, but gluetun is enabled"* ]] || t_fail "VPN=off with gluetun: not refused"
[[ "$(vpn_mode_problem "radarr,unbound")" == *"unbound is enabled"*"part of the VPN's tunnel"* ]] || t_fail "VPN=off with Unbound: not refused: $(vpn_mode_problem "radarr,unbound")"
out=$( (cmd_vpn radarr on) 2>&1 ) && t_fail "VPN=off: vpn radarr on was taken"
[[ "$out" == *"runs without a VPN (VPN=off)"* ]] || t_fail "VPN=off: vpn radarr on refused without the reason: $out"
# a VPN, but gluetun left out while services run behind it: refused, naming them and the three ways out
env_set VPN on
p=$(vpn_mode_problem "radarr,prowlarr,jellyfin")
[[ "$p" == *"gluetun is not enabled: prowlarr radarr"* && "$p" == *"VPN=off"* && "$p" == *"./mediastack.sh vpn"* ]] || t_fail "VPN on, gluetun missing: $p"
[[ -z "$(vpn_mode_problem "jellyfin,seerr")" ]] || t_fail "VPN on, nothing behind it, no gluetun: refused: $(vpn_mode_problem "jellyfin,seerr")"
env_set RADARR_VPN false; env_set PROWLARR_VPN false
[[ -z "$(vpn_mode_problem "radarr,prowlarr")" ]] || t_fail "VPN on, each moved out by hand, no gluetun: refused: $(vpn_mode_problem "radarr,prowlarr")"
env_del RADARR_VPN; env_del PROWLARR_VPN
env_set COMPOSE_PROFILES "$prof"; RENDERED_JSON=""; vpn_gen
echo "OK VPN=off: nobody behind gluetun, FlareSolverr and Recyclarr on the backend, addresses by name, overrides moot, vpn on refused; gluetun or Unbound with it refused; a VPN without gluetun refused by name"
