#!/usr/bin/env bash
# services/flaresolverr/flaresolverr.sh — whether FlareSolverr can fetch a page yet.
# Sourced by the entrypoint; relies on its helpers at call time.

# Healthy (compose.yml) is its browser up, not a page fetched: its first fetch
# after a start — a cold browser, through a tunnel just proven — can outlast its
# own 60s limit, and Prowlarr's test of the proxy is that fetch (the install
# matrix, 30 Nov 2026: the first timed out at 60s and failed the registration;
# every later one took 3-9s). So before anything tests through it, it is asked
# to fetch the page Prowlarr's test fetches — from inside its own container: it
# publishes no port.
FLARESOLVERR_PROBE_URL=https://prowlarr.servarr.com/v1/ping   # what Prowlarr's proxy test asks it for
FLARESOLVERR_API=http://127.0.0.1:8191/v1                     # addr-ok: its own API, asked from inside its own container
FLARESOLVERR_PROBE_TRIES=3
flaresolverr_fetch_ready() { # -> 0 once it fetched the page; else 1, FLARESOLVERR_WHY its own last answer
    local i out
    FLARESOLVERR_WHY=""
    for (( i = 1; i <= FLARESOLVERR_PROBE_TRIES; i++ )); do
        if out=$(sudo docker exec -i "$(svc_cname flaresolverr)" python - "$FLARESOLVERR_PROBE_URL" "$FLARESOLVERR_API" 2>&1 <<'PY'
import json, sys, urllib.request, urllib.error
body = json.dumps({"cmd": "request.get", "url": sys.argv[1], "maxTimeout": 60000}).encode()
req = urllib.request.Request(sys.argv[2], body, {"Content-Type": "application/json"})
try:
    r = json.load(urllib.request.urlopen(req, timeout=90))
except urllib.error.HTTPError as e:   # its 500 carries the reason
    try: r = json.load(e)
    except ValueError: sys.exit("HTTP %d" % e.code)
except Exception as e:
    sys.exit(str(e))
if r.get("status") != "ok":
    sys.exit(r.get("message") or "status %s" % r.get("status"))
PY
        ); then
            (( i == 1 )) || ok "flaresolverr fetches pages now (try $i)"
            return 0
        fi
        FLARESOLVERR_WHY=$(oneline "$out")
        (( i == FLARESOLVERR_PROBE_TRIES )) || info "flaresolverr could not fetch a page yet (try $i of $FLARESOLVERR_PROBE_TRIES: $FLARESOLVERR_WHY) — asking again"
    done
    return 1
}
