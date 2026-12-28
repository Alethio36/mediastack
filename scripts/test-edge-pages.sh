#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-edge-pages.sh — the edge's own pages (services/traefik/pages.sh, step 12a.3):
#   * a down app's page: the household's name and accent, escaped; it tries
#     again every 10 seconds; it says what the stack is doing — an update or a
#     restore, with its start — or that the app may be restarting
#   * an unknown name's page: "nothing here", the portal's link when it runs
#   * the server: /50x.html is the down page (Traefik keeps the status),
#     everything else 404 with the not-found page, a health address
#   * Traefik's part: the error middleware for 502-504 through the pages'
#     service, a catch-all router at the lowest priority, the server by its
#     container name
#   * the state: set by an update or a restore, cleared after; the page is
#     rewritten in place (read at each request); nothing without Traefik
#   * every browser route carries the middleware, a path past the gate not
#     (scripts/test-edge-routes.sh); the server is read-only, unprivileged, on
#     a network with Traefik alone
#
#   scripts/test-edge-pages.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
: > "$ENV_FILE"; mkdir -p "$STATE_DIR" "$T/out"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }
env_set PORTAL_TITLE 'Smith & <Sons>'
env_set BRAND_ACCENT ff8800
env_set STACK_DOMAIN example.com
signin_is() { [[ "$1" == authentik && -n "${AK:-}" ]]; }
authentik_portal() { echo "https://portal.example.com"; }

AK=1; edge_pages_render "$T/out"
u=$(cat "$T/out/unavailable.html"); n=$(cat "$T/out/notfound.html")
[[ "$u" == *"<h1>Smith &amp; &lt;Sons&gt;</h1>"* && "$u" != *"<Sons>"* && "$u" == *"#ff8800"* ]] \
    || fail_ "the household's name, escaped, and its accent"; pass
[[ "$u" == *'<meta http-equiv="refresh" content="10">'* && "$u" == *"isn't answering right now"* && "$u" == *"may be starting or restarting"* ]] \
    || fail_ "a down app: tries again every 10 seconds; with nothing under way, it may be restarting"; pass
[[ "$u" != *jellyfin* && "$u" != *sonarr* && "$n" != *jellyfin* ]] || fail_ "the pages name no app (a stranger learns nothing)"; pass
[[ "$n" == *"nothing at this address"* && "$n" == *'<a href="https://portal.example.com">the portal</a>'* && "$n" != *refresh* ]] \
    || fail_ "an unknown name: nothing here, the portal's link, no refresh"; pass
AK=""; edge_pages_render "$T/out"
[[ "$(cat "$T/out/notfound.html")" != *portal* ]] || fail_ "without the portal: no link to one"; pass
c=$(cat "$T/out/default.conf")
[[ "$c" == *'location ~ ^/50[234]\.html$ { try_files /unavailable.html =500; }'* && "$c" == *'location / { return 404; }'* \
   && "$c" == *'error_page 404 /notfound.html;'* && "$c" == *'location = /healthz'* && "$c" == *"listen $EDGE_PAGES_PORT;"* ]] \
    || fail_ "the server: 50x is the down page, everything else 404 with its page, a health address: $c"; pass
cp "$T/out/unavailable.html" "$T/first"; edge_pages_render "$T/out"
cmp -s "$T/first" "$T/out/unavailable.html" || fail_ "byte-stable for the same settings (nothing rewritten for nothing)"; pass

# ---- Traefik's part ----
svc_cname() { echo "ms-$1"; }
d=$(edge_pages_dynamic)
[[ "$d" == *$'mediastack-errors:\n      errors:\n        status: ["502-504"]\n        service: mediastack-pages\n        query: "/{status}.html"'* ]] \
    || fail_ "the error middleware: 502-504, through the pages' service, by status"; pass
[[ "$d" == *'rule: "HostRegexp(`.+`)"'* && "$d" == *"priority: 1"* && "$d" == *"tls: {}"* ]] || fail_ "a catch-all for unknown names, the lowest priority, over HTTPS"; pass
[[ "$d" == *"url: \"http://ms-traefik-pages:$EDGE_PAGES_PORT\""* ]] || fail_ "the server by its container name"; pass

# ---- the state ----
svc_enabled() { [[ "$1" == traefik && -n "${TR:-}" ]]; }
sudo() { "$@"; }
env_set CONFIG_ROOT "$T/config"; mkdir -p "$T/config/traefik/pages"
TR=1; edge_pages_state update
[[ "$(cat "$T/config/traefik/pages/unavailable.html")" == *"An update is being applied (started "* ]] || fail_ "an update: the page says so, with its start"; pass
edge_pages_state restore
[[ "$(cat "$T/config/traefik/pages/unavailable.html")" == *"A backup is being put back"* ]] || fail_ "a restore: the page says so"; pass
edge_pages_state ""
[[ -z "$(state_get "$EDGE_PAGES_STATE")" && "$(cat "$T/config/traefik/pages/unavailable.html")" == *"may be starting or restarting"* ]] \
    || fail_ "cleared: the page is the plain one again"; pass
# the leak gate closed: the download apps are down on purpose — said, whatever else is under way (the checklist, Dec 2026)
state_set "$LEAK_GATE" "x"; edge_pages_refresh
u=$(cat "$T/config/traefik/pages/unavailable.html")
[[ "$u" == *"may be starting or restarting"* && "$u" == *"download apps are held stopped on purpose by a safety check"* ]] || fail_ "the gate closed: said on the page: $u"; pass
state_del "$LEAK_GATE"; edge_pages_refresh
[[ "$(cat "$T/config/traefik/pages/unavailable.html")" != *"safety check"* ]] || fail_ "the gate open: not said"; pass
grep -q 'edge_pages_refresh' <<<"$(declare -f leak_gate_close)" && grep -q 'edge_pages_refresh' <<<"$(declare -f leak_gate_up)" \
    || fail_ "closing the gate and up opening it write the page again"; pass
TR=""; edge_pages_state update
[[ -z "$(state_get "$EDGE_PAGES_STATE")" ]] || fail_ "without Traefik: nothing recorded"; pass
grep -q 'edge_pages_state "$APPLY_VERB"' lib/backup.sh && [[ "$(grep -c 'edge_pages_state ""' lib/backup.sh)" == 2 ]] \
    && grep -q 'state_del "$EDGE_PAGES_STATE"' mediastack.sh || fail_ "update and restore set it and clear it; up clears what a stopped one left"; pass

# ---- the server's container ----
grep -q 'edge_pages_gen' <<<"$(declare -f traefik_gen)" || fail_ "traefik_gen writes them, before the routes that name the middleware"; pass
st=$(awk '/^  traefik-pages:/{f=1} f' services/traefik/compose.yml)
[[ "$st" == *"read_only: true"* && "$st" == *"cap_drop: [ALL]"* && "$st" == *"no-new-privileges:true"* && "$st" == *nginx-unprivileged* \
   && "$st" == *'mediastack.links: "pages"'* && "$st" == *'mediastack.shard: "traefik"'* && "$st" == *'user: "101:101"'* ]] \
    || fail_ "the server: read-only, no capabilities, unprivileged, on its own link, in Traefik's shard"; pass
grep -qP '^pages\tlink\tyes\t' lib/networks.tsv || fail_ "its network is internal (no way out)"; pass
# a shard member may run as its own user only when it writes nothing of the shard's
shard_of() { # shard_of MEMBER-JSON -> what shard_problems says of it
    RENDERED_JSON=$(jq -cn --argjson m "$1" '{services: {prim: {labels: {"mediastack.managed": "true"}, profiles: ["p"], depends_on: {mem: {}}}, mem: $m}}')
    shard_problems
}
ro='{"labels": {"mediastack.shard": "prim", "mediastack.shard.readonly": "true"}, "profiles": ["p"], "user": "101:101", "volumes": [{"target": "/a", "read_only": true}]}'
[[ -z "$(shard_of "$ro")" ]] || fail_ "read-only, its own user: allowed: $(shard_of "$ro")"; pass
[[ "$(shard_of "$(jq -c '.volumes += [{"target": "/b"}]' <<<"$ro")")" == *"mediastack.shard.readonly, but it mounts /b writable"* ]] \
    || fail_ "a writable mount on a read-only member: refused, named"; pass
[[ "$(shard_of "$(jq -c 'del(.labels["mediastack.shard.readonly"])' <<<"$ro")")" == *"runs as 101:101, not as its primary"* ]] \
    || fail_ "without the label: the primary's user, as before"; pass
RENDERED_JSON=""

echo "OK edge-pages: $checks checks"
