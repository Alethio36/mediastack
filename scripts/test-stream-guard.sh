#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-stream-guard.sh — Jellyfin's stream guard (services/traefik/guard.sh):
#   * the route: Jellyfin's media paths in any case (Jellyfin answers them so),
#     every route under them, never its pages, images or API, past the guard
#   * the guard: a token from wherever an app puts it (api_key, ApiKey,
#     X-Emby-Token, MediaBrowser Token= in Authorization or
#     X-Emby-Authorization) asked of Jellyfin, the answer kept per token; none
#     refused without asking; nothing logged (run for real when nginx is here)
#   * Traefik's part: forwardAuth on, a no-op off; the guard in Traefik's
#     shard, read-only, unprivileged, started with Traefik
#   * doctor: refused without a token and let through with one is OK; an
#     answer without a token, the key refused or the guard off is a failure
#
#   scripts/test-stream-guard.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

ENV_FILE=$T/.env; : > "$ENV_FILE"
ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }; hr() { :; }
fail() { echo "FAIL $*"; }; d_fail() { echo "FAIL $1"; }

# ---- the route: its paths, any case, and nothing else of Jellyfin's ----
rule=$(sed -n 's/.*traefik.http.routers.jellyfin-media.rule: "\(.*\)"$/\1/p' services/jellyfin/compose.yml)
re=$(sed -n 's/.*PathRegexp(`\(.*\)`).*/\1/p' <<<"$rule")
[[ -n "$re" && "$re" == "(?i)"* ]] || fail_ "the media route matches in any case: $rule"; pass
python3 - "$re" <<'PY' || fail_ "the media route takes the media paths, in any case, and nothing else"
import re, sys
r = re.compile(sys.argv[1])
yes = ["/Videos/abc/stream", "/videos/abc/stream.mkv", "/VIDEOS/abc/master.m3u8", "/Videos/abc/hls1/main/0.ts",
       "/Audio/abc/universal", "/audio/abc/stream.mp3", "/Items/abc/Download", "/items/abc/download"]
no = ["/Items/abc/Images/Primary", "/System/Info", "/web/index.html", "/Users/x/Items", "/Items/abc", "/Sessions/Playing"]
bad = [p for p in yes if not r.search(p)] + [p for p in no if r.search(p)]
sys.exit(1 if bad else 0)
PY
pass
grep -q 'traefik.http.routers.jellyfin-media.middlewares: "jellyfin-guard@file"' services/jellyfin/compose.yml \
    && grep -q 'traefik.http.routers.jellyfin-media.service: "jellyfin"' services/jellyfin/compose.yml || fail_ "the media route: through the guard, to Jellyfin"; pass

# ---- Traefik's part: the guard on, a no-op off ----
env_set JELLYFIN_STREAM_GUARD yes
d=$(edge_guard_dynamic); [[ "$d" == *"jellyfin-guard:"*"forwardAuth:"*'address: "http://traefik-guard:8080/auth"'* ]] || fail_ "on: forwardAuth to the guard: $d"; pass
env_set JELLYFIN_STREAM_GUARD no
d=$(edge_guard_dynamic); [[ "$d" == *"jellyfin-guard:"*"headers:"* && "$d" != *forwardAuth* ]] || fail_ "off: a no-op (the route still names it): $d"; pass
env_set JELLYFIN_STREAM_GUARD ""; guard_on || fail_ "unset: on (an install from before the setting)"; pass
[[ " ${EDGE_GENERATED[*]} " == *" 06-guard.yml "* ]] || fail_ "the guard's part is one of the files an undone upgrade removes"; pass
g=$(python3 -c "import yaml,json; print(json.dumps(yaml.safe_load(open('services/traefik/compose.yml'))['services']['traefik-guard']))")
jq -e '.read_only == true and .user == "101:101" and .cap_drop == ["ALL"] and .profiles == ["traefik"] and .labels["mediastack.shard"] == "traefik"' <<<"$g" >/dev/null \
    || fail_ "the guard: read-only, its own unprivileged user, no capabilities, in Traefik's shard: $g"; pass
python3 -c "import yaml; d=yaml.safe_load(open('services/traefik/compose.yml'))['services']['traefik']; assert 'traefik-guard' in d['depends_on']" \
    || fail_ "Traefik starts the guard with it"; pass

# ---- the guard's config ----
conf=$(edge_guard_conf)
# its answers where its own user may write: Docker's tmpfs at /var/cache/nginx is root's (it stopped at start there, 16 Dec 2026)
[[ "$(sed -n 's/^proxy_cache_path \([^ ]*\) .*/\1/p' <<<"$conf")" == /tmp/* ]] || fail_ "the guard keeps its answers under /tmp: $(grep proxy_cache_path <<<"$conf")"; pass
[[ "$conf" == *"access_log off;"* && "$conf" == *'proxy_cache_key $jf_token;'* && "$conf" == *"proxy_cache_valid 200 60s;"* && "$conf" == *'if ($jf_token = "") { return 401; }'* ]] \
    || fail_ "the guard: nothing logged, the answer kept per token a minute, no token refused at once"; pass
[[ "$(edge_guard_conf)" == "$conf" ]] || fail_ "its config is byte-stable"; pass

# the guard for real, when nginx is on this host: a stand-in Jellyfin that knows one token
if command -v nginx >/dev/null; then
    jp=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
    gp=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
    cat > "$T/jf.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        open(sys.argv[2], "a").write(self.path + "\n")
        good = self.path == "/System/Info" and 'Token="good' in self.headers.get("Authorization", "")
        self.send_response(200 if good else 401); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
    python3 "$T/jf.py" "$jp" "$T/asked" >/dev/null 2>&1 & jfpid=$!
    mkdir -p "$T/ng/cache"
    edge_guard_conf | sed "s#/tmp/guard#$T/ng/cache#; s#listen 8080;#listen 127.0.0.1:$gp;#; s#http://jellyfin:8096#http://127.0.0.1:$jp#" > "$T/ng/default.conf"
    { (( EUID == 0 )) && echo 'user root;'; true; } > "$T/ng/nginx.conf"   # as root, its workers would be nobody: no way into this scratch folder
    printf 'pid %s/ng/pid; error_log %s/ng/err.log; events {} http { client_body_temp_path %s/ng/cb; proxy_temp_path %s/ng/pt; fastcgi_temp_path %s/ng/ft; uwsgi_temp_path %s/ng/ut; scgi_temp_path %s/ng/st; access_log off; include %s/ng/default.conf; }\n' \
        "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$T" >> "$T/ng/nginx.conf"
    nginx -t -p "$T/ng" -c "$T/ng/nginx.conf" >/dev/null 2>&1 || fail_ "the guard's config: nginx -t: $(nginx -t -p "$T/ng" -c "$T/ng/nginx.conf" 2>&1 | tail -2)"; pass
    trap 'kill "$(cat "$T/ng/pid" 2>/dev/null)" "$jfpid" 2>/dev/null; rm -rf "$lib" "$T"' EXIT   # the stand-ins go too, whatever check fails
    nginx -p "$T/ng" -c "$T/ng/nginx.conf" >/dev/null 2>&1 || fail_ "the guard did not start: $(tail -3 "$T/ng/err.log")"
    for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "http://127.0.0.1:$gp/healthz" && curl -s -o /dev/null "http://127.0.0.1:$jp/" && break; sleep 0.3; done   # curl-ok: local stand-ins, both up
    ask() { curl -s -o "$T/ng/body" -w '%{http_code}' "$@" "http://127.0.0.1:$gp/auth"; }   # curl-ok: a local stand-in, test tokens
    : > "$T/asked"
    [[ "$(ask)" == 401 && ! -s "$T/asked" ]] || fail_ "no token: refused, Jellyfin not asked"; pass
    r=$(ask -H 'X-Forwarded-Uri: /Videos/x/stream?static=true&api_key=good'); [[ "$r" == 200 ]] || fail_ "api_key in the address ($r): $(cat "$T/asked") $(tail -3 "$T/ng/err.log")"; pass
    [[ "$(ask -H 'X-Forwarded-Uri: /Videos/x/stream?ApiKey=good')" == 200 ]] || fail_ "ApiKey in the address"; pass
    [[ "$(ask -H 'X-Emby-Token: good')" == 200 ]] || fail_ "X-Emby-Token"; pass
    [[ "$(ask -H 'Authorization: MediaBrowser Client="x", Token="good"')" == 200 ]] || fail_ "Token= in Authorization"; pass
    [[ "$(ask -H 'X-Emby-Authorization: MediaBrowser Client="x", Token="good"')" == 200 ]] || fail_ "Token= in X-Emby-Authorization"; pass
    [[ "$(ask -H 'X-Forwarded-Uri: /Videos/x/stream?api_key=junk')" == 401 ]] || fail_ "a token Jellyfin refuses: refused"; pass
    : > "$T/asked"; ask -H 'X-Emby-Token: good-once' >/dev/null; ask -H 'X-Emby-Token: good-once' >/dev/null; ask -H 'X-Emby-Token: good-once' >/dev/null
    [[ "$(grep -c . "$T/asked")" == 1 ]] || fail_ "a token's answer kept: one question for three asks, not $(grep -c . "$T/asked")"; pass
    [[ ! -s "$T/ng/err.log" ]] || ! grep -q 'good' "$T/ng/err.log" || fail_ "no token written to the guard's log"; pass
    kill "$(cat "$T/ng/pid")" "$jfpid" 2>/dev/null; wait "$jfpid" 2>/dev/null
else
    echo ":: nginx is not on this host — the guard's config checked as text only (sudo apt-get install nginx to run it)"
fi

# ---- doctor ----
dr() { # dr NONE LOWER KEY [GUARD] -> what doctor said
    ( svc_enabled() { true; }; env_get() { case "$1" in STACK_DOMAIN) echo media.example.test ;; JELLYFIN_STREAM_GUARD) echo "${G:-yes}" ;; esac; }
      guard_probe() { case "$1 ${2:-}" in "/videos/"*) echo "$L" ;; *with-key) echo "$K" ;; *) echo "$N" ;; esac; }
      N=$1 L=$2 K=$3 G=${4:-}; _doctor_guard )
}
[[ "$(dr 401 401 404)" == "OK Jellyfin's media through the edge: refused without a token (401), let through with one (Jellyfin answered 404)" ]] || fail_ "doctor: guarded: $(dr 401 401 404)"; pass
[[ "$(dr 404 401 404)" == "FAIL Jellyfin's media answers without a token through the edge"* ]] || fail_ "doctor: an answer without a token is the hole open: $(dr 404 401 404)"; pass
[[ "$(dr 401 404 404)" == "FAIL Jellyfin's media answers without a token"* ]] || fail_ "doctor: the lower-case path answering is the hole open: $(dr 401 404 404)"; pass
[[ "$(dr 401 401 401)" == "FAIL the guard refuses the stack's own Jellyfin key"* ]] || fail_ "doctor: the key refused: every stream refused: $(dr 401 401 401)"; pass
[[ "$(dr 401 401 404 no)" == "FAIL Jellyfin's media answers anyone through the edge (JELLYFIN_STREAM_GUARD=no)" ]] || fail_ "doctor: the guard off is a failure, said: $(dr 401 401 404 no)"; pass
[[ "$(dr 500 500 500)" == "FAIL the stream guard is not answering (HTTP 500; lower-case path: HTTP 500): every stream through the edge is refused" ]] || fail_ "doctor: the guard down is said as down, not as the hole open: $(dr 500 500 500)"; pass
[[ "$(dr 000 000 000)" == "WARN Jellyfin's media through the edge not checked"* ]] || fail_ "doctor: no answer on this host: not checked, said: $(dr 000 000 000)"; pass

# the probe: through this host's own edge, the key in a header through scurl (never a command line)
pr=$( svc_subdomain() { echo jellyfin; }; env_get() { case "$1" in STACK_DOMAIN) echo media.example.test ;; JELLYFIN_API_KEY) echo k3y ;; esac; }
      scurl() { printf '%s|' "$@"; }; curl() { printf 'curl|%s|' "$@"; }
      guard_probe /Videos/x/stream with-key; echo; guard_probe /videos/x/stream )
[[ "$pr" == *"--resolve|jellyfin.media.example.test:443:127.0.0.1|-H|Authorization: MediaBrowser Token=\"k3y\"|https://jellyfin.media.example.test/Videos/x/stream|"* ]] \
    || fail_ "the probe with the key: through this host's edge, the key in scurl's header: $pr"; pass
[[ "$(sed -n 2p <<<"$pr")" == "curl|"* && "$(sed -n 2p <<<"$pr")" != *k3y* ]] || fail_ "the probe without: no key anywhere: $pr"; pass
[[ "$(grep -c -- "-A|\(curl|\)\?mediastack/doctor|" <<<"$pr")" == 2 ]] || fail_ "both probes say whose they are (CrowdSec's check leaves them out): $pr"; pass

echo "OK stream-guard: $checks checks"
