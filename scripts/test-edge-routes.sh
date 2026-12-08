#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-edge-routes.sh — Traefik's routes as a file, not read from Docker
# (services/traefik/edge.sh, step 12a.2):
#   * an app the stack routes (mediastack.subdomain, a VPN switch): its router
#     and service, its host from <SVC>_HOST else its subdomain, under the
#     domain; reached at gluetun's address behind the VPN, its own otherwise;
#     the gate's middlewares and the path past it as the labels were
#   * a fragment's own traefik.* labels: rule, entry points, TLS, priority,
#     middlewares (a list), its one service taken when it names none; a TCP
#     router (LDAP); a middleware defined by labels (Pi-hole's redirect),
#     a literal $ as its container had it (compose renders it $$: found by
#     the snapshot, 7 Dec 2026)
#   * only enabled apps; a container in gluetun's namespace is reached there
#   * an app that falls back to another while down (JellySearch to Jellyfin):
#     Traefik asks it at its health address, its router goes through a failover
#   * a label it cannot translate, a router two apps define, a router that
#     names no service on a container with two: refused, by name — never a
#     route quietly missing
#   * an app's activity paths (mediastack.activity): a copy of the route that
#     takes them, one priority above it (activity-<svc>, -api past the gate),
#     for enabled apps; a path on no route of its, or two behind the gate on
#     two of its routes, refused
#   * the file is rewritten only when it changes; apply copies it into
#     Traefik's watched folder, and none is left there with Traefik off
#
#   scripts/test-edge-routes.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
: > "$ENV_FILE"; mkdir -p "$LOCAL_DIR"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }
env_set STACK_DOMAIN example.com
env_set SONARR_HOST tv

bj=$(jq -n '{services: {
  gluetun: {container_name: "ms-gluetun", profiles: ["gluetun"], labels: {}},
  sonarr: {container_name: "ms-sonarr", profiles: ["sonarr"], labels: {"mediastack.vpntoggle": "true", "mediastack.vpn": "true",
    "mediastack.subdomain": "sonarr", "mediastack.port": "8989", "mediastack.auth": "gate"}},
  apprise: {container_name: "ms-apprise", profiles: ["apprise"], labels: {"mediastack.vpntoggle": "true", "mediastack.vpn": "false",
    "mediastack.subdomain": "notify", "mediastack.port": "8000", "mediastack.auth": "gate", "mediastack.auth.ownlogin": "false"}},
  navidrome: {container_name: "ms-navidrome", profiles: ["navidrome"], labels: {"traefik.enable": "true",
    "traefik.http.routers.navidrome.rule": "Host(`music.example.com`)", "traefik.http.routers.navidrome.entrypoints": "websecure",
    "traefik.http.routers.navidrome.tls": "true", "traefik.http.routers.navidrome.middlewares": "mediastack-gate@file",
    "traefik.http.routers.navidrome-api.rule": "Host(`music.example.com`) && PathPrefix(`/rest/`)",
    "traefik.http.routers.navidrome-api.service": "navidrome", "traefik.http.routers.navidrome-api.middlewares": "mediastack-strip@file",
    "traefik.http.services.navidrome.loadbalancer.server.port": "4533", "traefik.docker.network": "mediastack-frontend"}},
  jellyfin: {container_name: "ms-jellyfin", profiles: ["jellyfin"], labels: {"traefik.enable": "true",
    "traefik.http.routers.jellyfin.rule": "Host(`jellyfin.example.com`)", "traefik.http.services.jellyfin.loadbalancer.server.port": "8096"}},
  jellysearch: {container_name: "ms-jellysearch", profiles: ["jellysearch"], labels: {"traefik.enable": "true",
    "mediastack.route.fallback": "jellyfin", "mediastack.route.health": "/Items?searchTerm=mediastack-health",
    "traefik.http.routers.jellysearch.rule": "Host(`jellyfin.example.com`) && QueryRegexp(`searchTerm`, `(.*?)`)",
    "traefik.http.routers.jellysearch.priority": "100", "traefik.http.services.jellysearch.loadbalancer.server.port": "5000"}},
  pihole: {container_name: "ms-pihole", profiles: ["pihole"], labels: {"traefik.enable": "true",
    "traefik.http.routers.pihole.rule": "Host(`pihole.example.com`)", "traefik.http.routers.pihole.middlewares": "mediastack-gate@file,pihole-admin",
    "traefik.http.middlewares.pihole-admin.redirectregex.regex": "^(https?://[^/]+)/?$$",
    "traefik.http.middlewares.pihole-admin.redirectregex.replacement": "$${1}/admin/",
    "traefik.http.services.pihole.loadbalancer.server.port": "80"}},
  "authentik-ldap": {container_name: "ms-ldap", profiles: ["authentik"], labels: {"traefik.enable": "true",
    "traefik.tcp.routers.authentik-ldap.rule": "HostSNI(`ldap.example.com`)", "traefik.tcp.routers.authentik-ldap.tls": "true",
    "traefik.tcp.routers.authentik-ldap.middlewares": "mediastack-ldap-allow@file",
    "traefik.tcp.services.authentik-ldap.loadbalancer.server.port": "3389"}},
  wizarr: {container_name: "ms-wizarr", profiles: ["wizarr"], labels: {"traefik.enable": "true",
    "traefik.http.routers.wizarr.rule": "Host(`invites.example.com`)", "traefik.http.services.wizarr.loadbalancer.server.port": "5690"}},
  tunneled: {container_name: "ms-tunneled", profiles: ["tunneled"], network_mode: "service:gluetun", labels: {"traefik.enable": "true",
    "traefik.http.routers.tunneled.rule": "Host(`t.example.com`)", "traefik.http.services.tunneled.loadbalancer.server.port": "1"}}}}')
ON=",gluetun,sonarr,apprise,navidrome,jellyfin,jellysearch,pihole,authentik,tunneled,"
r=$(edge_routes_json "$bj" "$ON")

# ---- the stack's own routes ----
[[ "$(jq -c '.http.routers.sonarr' <<<"$r")" == '{"entryPoints":["websecure"],"middlewares":["mediastack-errors@file","mediastack-gate@file"],"rule":"Host(`tv.example.com`)","service":"sonarr","tls":{}}' ]] \
    || fail_ "an app the stack routes: its router, the host from SONARR_HOST under the domain, the gate: $(jq -c '.http.routers.sonarr' <<<"$r")"; pass
[[ "$(jq -r '.http.services.sonarr.loadBalancer.servers[0].url' <<<"$r")" == "http://ms-gluetun:8989" ]] || fail_ "behind the VPN: reached at gluetun's address"; pass
[[ "$(jq -r '.http.services.apprise.loadBalancer.servers[0].url' <<<"$r")" == "http://ms-apprise:8000" \
   && "$(jq -c '.http.routers.apprise.middlewares' <<<"$r")" == '["mediastack-errors@file","mediastack-portal-only@file"]' \
   && "$(jq -r '.http.routers.apprise.rule' <<<"$r")" == 'Host(`notify.example.com`)' ]] \
    || fail_ "outside the VPN: its own address; no login of its own: portal-only; no <SVC>_HOST: its subdomain"; pass
env_set APPRISE_VPN true
[[ "$(edge_routes_json "$bj" "$ON" | jq -r '.http.services.apprise.loadBalancer.servers[0].url')" == "http://ms-gluetun:8000" ]] || fail_ "a VPN switch moves its address with it"; pass
env_set APPRISE_VPN ""

# ---- a fragment's own labels ----
[[ "$(jq -c '.http.routers.navidrome' <<<"$r")" == '{"entryPoints":["websecure"],"middlewares":["mediastack-errors@file","mediastack-gate@file"],"rule":"Host(`music.example.com`)","service":"navidrome","tls":{}}' ]] \
    || fail_ "a fragment's router: as its labels say, its one service taken (no Docker-only label carried): $(jq -c '.http.routers.navidrome' <<<"$r")"; pass
[[ "$(jq -c '.http.routers["navidrome-api"].middlewares' <<<"$r")" == '["mediastack-strip@file"]' ]] || fail_ "the path past the gate keeps its strip — and no edge page: the music apps need Navidrome's own answer"; pass
[[ "$(jq -r '.http.services.navidrome.loadBalancer.servers[0].url' <<<"$r")" == "http://ms-navidrome:4533" ]] || fail_ "its server: its container's name and port"; pass
[[ "$(jq -r '.http.routers.jellysearch.priority' <<<"$r")" == 100 ]] || fail_ "a priority is a number (JellySearch wins its searches)"; pass
# JellySearch down: its searches go to Jellyfin's own (the Docker provider dropped its route; a file keeps it)
[[ "$(jq -r '.http.routers.jellysearch.service' <<<"$r")" == jellysearch-or-jellyfin \
   && "$(jq -c '.http.services["jellysearch-or-jellyfin"]' <<<"$r")" == '{"failover":{"fallback":"jellyfin","service":"jellysearch"}}' \
   && "$(jq -c '.http.services.jellysearch.loadBalancer.healthCheck' <<<"$r")" == '{"interval":"10s","path":"/Items?searchTerm=mediastack-health","timeout":"3s"}' \
   && "$(jq -r '.http.routers.jellyfin.service' <<<"$r")" == jellyfin ]] \
    || fail_ "a fallback: Traefik asks the app at its health address, its router through a failover to the other's service: $(jq -c '.http' <<<"$r")"; pass
[[ "$(jq -c '.http.routers.pihole.middlewares' <<<"$r")" == '["mediastack-errors@file","mediastack-gate@file","pihole-admin"]' \
   && "$(jq -c '.http.middlewares["pihole-admin"]' <<<"$r")" == '{"redirectRegex":{"regex":"^(https?://[^/]+)/?$","replacement":"${1}/admin/"}}' ]] \
    || fail_ "a middleware list, and a middleware defined by labels (Pi-hole's redirect) — compose's \$\$ back to the \$ its container had: $(jq -c '.http.middlewares' <<<"$r")"; pass
[[ "$(jq -c '.tcp.routers["authentik-ldap"]' <<<"$r")" == '{"middlewares":["mediastack-ldap-allow@file"],"rule":"HostSNI(`ldap.example.com`)","service":"authentik-ldap","tls":{}}' \
   && "$(jq -r '.tcp.services["authentik-ldap"].loadBalancer.servers[0].address' <<<"$r")" == "ms-ldap:3389" ]] \
    || fail_ "a TCP router and its service (LDAP): $(jq -c '.tcp' <<<"$r")"; pass
[[ "$(jq -r '.http.services.tunneled.loadBalancer.servers[0].url' <<<"$r")" == "http://ms-gluetun:1" ]] || fail_ "a container in gluetun's namespace by its fragment: reached at gluetun's"; pass
[[ "$(jq -r '.http.routers.wizarr // "none"' <<<"$r")" == none ]] || fail_ "an app not enabled: no route"; pass

# ---- refused, by name ----
bad() { # bad JQ-EDIT -> the reason edge_routes_json gives, rc 1 expected
    local b; b=$(jq "$1" <<<"$bj")
    if out=$(edge_routes_json "$b" "$ON"); then echo "ACCEPTED"; else echo "$out"; fi
}
out=$(bad '.services.wizarr.labels["traefik.http.routers.wizarr.tls.certresolver"] = "le" | .services.wizarr.profiles = ["navidrome"]')
[[ "$out" == *"wizarr: traefik.http.routers.wizarr.tls.certresolver"*"does not translate"* ]] || fail_ "a label it cannot translate: refused, named: $out"; pass
out=$(bad '.services.pihole.labels["traefik.http.routers.navidrome.rule"] = "Host(`x`)"')
[[ "$out" == *"router navidrome is defined by both"* ]] || fail_ "one router from two apps: refused: $out"; pass
out=$(bad '.services.pihole.labels["traefik.http.services.other.loadbalancer.server.port"] = "81"')
[[ "$out" == *"pihole: its http router pihole names no service, and its container defines 2"* ]] || fail_ "a router naming no service on a container with two: refused: $out"; pass
[[ "$(edge_routes_json "$bj" "${ON/,jellyfin,/,}" 2>&1 || true)" == *"jellysearch: its fallback, jellyfin, has no route"* ]] \
    || fail_ "a fallback with no route of its own: refused, said"; pass
out=$(bad 'del(.services.jellysearch.labels["mediastack.route.health"])')
[[ "$out" == *"needs mediastack.route.health"* ]] || fail_ "a fallback without the address to ask: refused: $out"; pass
out=$(bad '.services.pihole.labels["traefik.udp.routers.x.rule"] = "y"')
[[ "$out" == *"traefik.udp.routers.x.rule"*"cannot turn into its routes file"* ]] || fail_ "a family it does not make (UDP): refused: $out"; pass
out=$(bad '.services.pihole.labels["traefik.http.middlewares.x.basicauth.users"] = "u:p"')
[[ "$out" == *"a middleware type the stack does not translate"* ]] || fail_ "a middleware type it does not make: refused: $out"; pass

# ---- an app's activity paths: routers Traefik counts (lib/interrupt.sh) ----
ab=$(jq '.services.navidrome.labels["mediastack.activity"] = "/rest/stream /rest/download"
    | .services.apprise.labels["mediastack.activity"] = "/api/x/"' <<<"$bj")
ra=$(edge_routes_json "$ab" "$ON")
[[ "$(jq -c '.http.routers["activity-navidrome-api"] | [.rule, .middlewares, .service, .priority]' <<<"$ra")" \
    == '["Host(`music.example.com`) && (PathPrefix(`/rest/stream`) || PathPrefix(`/rest/download`))",["mediastack-strip@file"],"navidrome",50]' ]] \
    || fail_ "a path past the gate: on the -api route's copy, one priority above it [$(jq -c '.http.routers["activity-navidrome-api"]' <<<"$ra")]"; pass
[[ "$(jq -c '.http.routers["activity-apprise"] | [.rule, .middlewares, .priority]' <<<"$ra")" \
    == '["Host(`notify.example.com`) && (PathPrefix(`/api/x/`))",["mediastack-errors@file","mediastack-portal-only@file"],27]' ]] \
    || fail_ "a path on the bare Host route: its copy, its middlewares and the edge pages [$(jq -c '.http.routers["activity-apprise"]' <<<"$ra")]"; pass
[[ "$(jq -r '.http.routers | keys | map(select(startswith("activity"))) | join(" ")' <<<"$(edge_routes_json "$ab" "${ON/,navidrome,/,}")")" == activity-apprise ]] \
    || fail_ "only enabled apps get one"; pass
[[ "$(jq -r '.http.routers | keys | map(select(startswith("activity-navidrome"))) | join(" ")' <<<"$(edge_routes_json "$(jq '.services.navidrome.labels["mediastack.activity"] = "/rest/stream /web/"' <<<"$bj")" "$ON")")" \
    == "activity-navidrome activity-navidrome-api" ]] || fail_ "a path past the gate and one behind it: a router each"; pass
out=$(bad '.services.navidrome.labels["mediastack.activity"] = "/x/a /y" | .services.navidrome.labels["traefik.http.routers.navidrome-x.rule"] = "Host(`music.example.com`) && PathPrefix(`/x/`)"
    | .services.navidrome.labels["traefik.http.routers.navidrome-x.service"] = "navidrome"')
[[ "$out" == *"navidrome: its mediastack.activity paths fall on two routes"* ]] || fail_ "paths on two of its routes behind the gate: refused: $out"; pass
out=$(bad '.services.jellysearch.labels["mediastack.activity"] = "/x"')
[[ "$out" == *"jellysearch: its mediastack.activity path /x is on no route of its"* ]] || fail_ "a path no route of its takes: refused: $out"; pass

# ---- the file, and Traefik's copy ----
edge_routes_gen "$bj" "$ON"
f=$(edge_routes_file)
[[ "$(grep -c '^#' "$f")" == 2 && "$(grep -v '^#' "$f" | jq -c '.http.routers.sonarr.service')" == '"sonarr"' && "$(stat -c %a "$f")" == 644 ]] \
    || fail_ "local/edge-routes.yml: two lines saying what it is, then the routes (JSON: YAML to Traefik), 644"; pass
touch -d '2000-01-01' "$f"; edge_routes_gen "$bj" "$ON"
[[ "$(stat -c %Y "$f")" == "$(date -d '2000-01-01' +%s)" ]] || fail_ "unchanged routes: the file is not rewritten"; pass
mkdir -p "$T/config"; env_set CONFIG_ROOT "$T/config"
sudo() { "$@"; }
svc_enabled() { [[ "$1" == traefik && -n "${TR_ON:-}" ]]; }
TR_ON=1; edge_routes_apply >/dev/null
cmp -s "$f" "$T/config/traefik/dynamic/10-routes.yml" && [[ "$(stat -c %a "$T/config/traefik/dynamic/10-routes.yml")" == 600 ]] \
    || fail_ "apply: Traefik's watched folder gets it, 600"; pass
[[ -z "$(edge_routes_apply)" ]] || fail_ "apply again: nothing to copy, nothing said"; pass
TR_ON=""; edge_routes_apply
[[ ! -e "$T/config/traefik/dynamic/10-routes.yml" ]] || fail_ "Traefik off: no routes left in its folder"; pass
grep -q 'edge_routes_gen "$bj" "$on"' services/gluetun/vpn.sh && grep -q 'edge_routes_apply' services/traefik/edge.sh \
    && grep -q 'edge_routes_apply' <<<"$(declare -f cmd_disable)" || fail_ "vpn_gen writes it; traefik_gen and disable apply it"; pass
! grep -qE 'docker:|traefik-socket' <<<"$(sed -n '/^providers:/,/^\$resolver/p' services/traefik/edge.sh)" || fail_ "Traefik's static config has no Docker provider"; pass

echo "OK edge-routes: $checks checks"
