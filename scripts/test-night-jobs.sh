#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-night-jobs.sh — what the first soak (Oct 2026) found in the night jobs:
#   * gluetun_recreates (lib/backup.sh): a full update recreates the VPN group
#     only when gluetun itself changes — a new image or a changed config —
#     not every time it is in the target list; anything unreadable counts as
#     a change (the group then goes together, as before)
#   * vpn_egress_ready (services/gluetun/vpn.sh): a service on gluetun's
#     network starts only once HTTPS by name works through the tunnel twice in
#     a row; a flapping tunnel resets the count; never working is a FAIL with
#     the last error; a service not on gluetun's network is not probed
#   * flaresolverr_fetch_ready: healthy is not fetching — it is asked to fetch
#     the page Prowlarr tests with, 3 tries, its own reason kept; the
#     registration and the re-test wait on it
#   * prowlarr_indexers_retest: a passing proxy test is followed by Prowlarr's
#     own health check (its health list keeps the old failure otherwise); a
#     failing one is not
# Sources the real entrypoint (minus its last line, main "$@"); docker,
# compose, the clock and the APIs are stubs.
#
#   scripts/test-night-jobs.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status


# ---- gluetun_recreates ----
svc_cname() { echo "mediastack-$1"; }
svc_image() { echo "qmcgaw/gluetun:latest"; }
HAVE="sha256:aaa hash1" WANT_IMG="sha256:aaa" WANT_HASH="hash1"
sudo() { # docker inspect / docker image inspect, answered from the variables above
    case "$2 $3" in
        "inspect -f") [[ -n "$HAVE" ]] && echo "$HAVE" || return 1 ;;
        "image inspect") [[ -n "$WANT_IMG" ]] && echo "$WANT_IMG" || return 1 ;;
    esac
}
DC() { [[ "$*" == "config --hash gluetun" ]] && echo "gluetun $WANT_HASH"; }
gluetun_recreates && fail_ "same image, same config: no recreate"; pass
WANT_IMG="sha256:bbb"; gluetun_recreates || fail_ "a new image: recreate"; pass
WANT_IMG="sha256:aaa" WANT_HASH="hash2"; gluetun_recreates || fail_ "a changed config: recreate"; pass
WANT_HASH="hash1" HAVE=""; gluetun_recreates || fail_ "no container: recreate (it will be created)"; pass
HAVE="sha256:aaa hash1" WANT_HASH=""; gluetun_recreates || fail_ "config hash unreadable: counts as a change"; pass
grep -q 'if \[\[ "$t" == gluetun \]\] && { (( restored )) || gluetun_recreates; }; then gchg=1; fi' lib/backup.sh \
    || fail_ "update re-proves gluetun before its VPN group only when gluetun_recreates says so — a restore always (lib/backup.sh)"; pass

# ---- vpn_egress_ready ----
unset -f sudo
render() { :; }
RENDERED_JSON='{"services":{"recyclarr":{"network_mode":"service:gluetun"},"jellyfin":{}}}'
sleep() { echo $(( $(cat "$T/now") + 5 )) > "$T/now"; }
date()  { cat "$T/now"; }   # +%s only
sudo() { # docker exec gluetun wget ...: the next scripted answer (ok|fail)
    local n a; n=$(cat "$T/n"); echo $((n + 1)) > "$T/n"
    a=$(sed -n "$((n + 1))p" "$T/answers"); echo "PROBE" >> "$T/probes"
    [[ "${a:-fail}" == ok ]] && return 0
    echo "wget: bad address 'github.com'"; return 1
}
egress() { printf '%s\n' "$@" > "$T/answers"; echo 0 > "$T/n"; echo 1000 > "$T/now"; : > "$T/probes"; VPN_EGRESS_WAIT=60; vpn_egress_ready "${SVC:-recyclarr}" > "$T/out" 2>&1; }

egress ok ok || fail_ "two answers in a row: ready"; pass
[[ $(wc -l < "$T/probes") == 2 ]] || fail_ "ready after exactly two probes ($(wc -l < "$T/probes"))"; pass
egress fail ok fail ok ok || fail_ "a flapping tunnel, then steady: ready"; pass
[[ $(wc -l < "$T/probes") == 5 ]] || fail_ "a failure resets the count ($(wc -l < "$T/probes") probes)"; pass
egress fail && fail_ "never reaching out: not ready"
grep -q "FAIL recyclarr: the tunnel still cannot reach the internet after 60s (last: wget: bad address 'github.com')" "$T/out" \
    || fail_ "never: a FAIL with the last error — $(cat "$T/out")"; pass
SVC=jellyfin egress fail || fail_ "a service off gluetun's network: no wait"; pass
[[ ! -s "$T/probes" ]] || fail_ "and no probe"; pass
unset -f sleep date

# ---- flaresolverr: healthy is not fetching; it is asked to fetch first ----
# (the install matrix, 30 Nov 2026: its first fetch timed out at 60s and failed
# Prowlarr's proxy registration; every later one took seconds). A fake
# FlareSolverr answers as the real one does: its 500 carries the reason.
cat > "$T/fake.py" <<'PY'
import http.server, json, sys
fails, mode, n = int(sys.argv[2]), sys.argv[3], [0]
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        open(sys.argv[4], "a").write(req["cmd"] + " " + req["url"] + " " + str(req["maxTimeout"]) + "\n")
        n[0] += 1
        if n[0] <= fails:
            body = b"<html>oops</html>" if mode == "html" else json.dumps({"status": "error", "message": "Error: Error solving the challenge. Timeout after 60.0 seconds."}).encode()
            self.send_response(500)
        else:
            body = json.dumps({"status": "ok", "message": "Challenge not detected!"}).encode(); self.send_response(200)
        self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
fake_fs() { # fake_fs FAILS MODE — a fake FlareSolverr, failing its first FAILS fetches
    local port; port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
    : > "$T/fs-calls"
    python3 "$T/fake.py" "$port" "$1" "$2" "$T/fs-calls" & FS_PID=$!
    FLARESOLVERR_API=http://127.0.0.1:$port/v1
    for _ in 1 2 3 4 5 6 7 8 9 10; do python3 -c "import socket; socket.create_connection(('127.0.0.1',$port),1)" 2>/dev/null && break; sleep 0.2; done
}
# docker exec into its container: here, the same python on this host
sudo() { [[ "$1 $2 $3" == "docker exec -i" ]] || return 99; shift 5; python3 "$@"; }
svc_cname() { echo "mediastack-$1"; }
fake_fs 2 json; out=$(flaresolverr_fetch_ready 2>&1); rc=$?; kill "$FS_PID"
(( rc == 0 )) && [[ "$(wc -l < "$T/fs-calls")" == 3 ]] || fail_ "two timed-out fetches, then one that works: ready on the third try — rc $rc: $out"; pass
[[ "$(sed -n 1p "$T/fs-calls")" == "request.get https://prowlarr.servarr.com/v1/ping 60000" ]] || fail_ "it fetches the page Prowlarr's test fetches: $(cat "$T/fs-calls")"; pass
[[ "$out" == *"try 1 of 3: Error: Error solving the challenge. Timeout after 60.0 seconds."*"fetches pages now (try 3)"* ]] || fail_ "each failed try says FlareSolverr's own reason: $out"; pass
fake_fs 9 json
# shellcheck disable=SC2218  # the real one, from the sourced entrypoint; the re-test below stubs it
flaresolverr_fetch_ready >/dev/null 2>&1; rc=$?; kill "$FS_PID"
(( rc == 1 )) && [[ "$(wc -l < "$T/fs-calls")" == 3 && "$FLARESOLVERR_WHY" == "Error: Error solving the challenge. Timeout after 60.0 seconds." ]] \
    || fail_ "never fetching: not ready after 3 tries, its last reason kept — rc $rc, why '$FLARESOLVERR_WHY'"; pass
fake_fs 9 html
# shellcheck disable=SC2218  # the real one, from the sourced entrypoint; the re-test below stubs it
flaresolverr_fetch_ready >/dev/null 2>&1; rc=$?; kill "$FS_PID"
(( rc == 1 )) && [[ "$FLARESOLVERR_WHY" == "HTTP 500" ]] || fail_ "an answer that is not its JSON: the status, not a traceback — '$FLARESOLVERR_WHY'"; pass
fake_fs 0 json; out=$(flaresolverr_fetch_ready 2>&1); rc=$?; kill "$FS_PID"
(( rc == 0 )) && [[ -z "$out" ]] || fail_ "fetching at once: ready, and nothing said — rc $rc: $out"; pass
unset -f sudo
# the registration asks it first, before Prowlarr's test
reg=$(sed -n '/w_would "register FlareSolverr as indexer proxy"/,/flaresolverr proxy registration failed/p' services/prowlarr/prowlarr.sh)
[[ "$reg" == *"flaresolverr_fetch_ready"*"api POST \"\$purl/api/v1/indexerproxy\""* ]] || fail_ "the registration asks FlareSolverr to fetch before Prowlarr tests it"; pass

# ---- prowlarr: a passing proxy test, then its own health check ----
flaresolverr_fetch_ready() { return "${FS_READY_RC:-0}"; }
svc_enabled()  { :; }
c_state()      { echo running; }
wait_verdict() { :; }
arr_key()      { echo key; }
arr_url()      { echo http://p; }
arr_apiver()   { echo v1; }
http_ready()   { :; }
indexer_test_report() { return 1; }
PROXY_OK=1
api() { echo "$1 ${2#http://p/api/v1} ${4:-}" >> "$T/api"; [[ "$2" == */indexerproxy/testall ]] && { (( PROXY_OK )) && echo '[]' || { echo '[{"isValid":false}]'; return 1; }; }
        [[ "$1 $2" == "GET http://p/api/v1/indexer" ]] && { echo '[{"id":1}]'; return 0; }; echo '[]'; }
retest() { rm -f "$T/api"; prowlarr_indexers_retest > "$T/out" 2>&1; }

PROXY_OK=1; retest
grep -qx 'POST /command {"name":"CheckHealth"}' "$T/api" || fail_ "a passing proxy test: Prowlarr's health check follows — $(cat "$T/api")"; pass
[[ $(grep -n 'indexerproxy/testall' "$T/api" | cut -d: -f1) -lt $(grep -n 'CheckHealth' "$T/api" | cut -d: -f1) ]] || fail_ "after the test, not before"; pass
PROXY_OK=0; retest
! grep -q CheckHealth "$T/api" && grep -q 'WARN.*re-testing its proxies failed' "$T/out" || fail_ "a failing proxy test: a WARN, no health check — $(cat "$T/out")"; pass
# healthy but not fetching yet: nothing re-tested (every test would fail and back the indexers off)
PROXY_OK=1; FS_READY_RC=1; FLARESOLVERR_WHY="Error: Timeout after 60.0 seconds."; retest; FS_READY_RC=0
! grep -q testall "$T/api" && grep -q 'WARN.*not re-tested — flaresolverr cannot fetch a page yet (Error: Timeout after 60.0 seconds.' "$T/out" \
    || fail_ "flaresolverr not fetching: a WARN naming its reason, no test sent — $(cat "$T/out") $(cat "$T/api" 2>/dev/null)"; pass

# ---- doctor: how fresh the TRaSH sync should be follows the update schedule ----
H=3600; NOW=$((1800000000)); WEEK=$((7 * 24 * H))
v=$(trash_age_verdict $NOW $((NOW - 6 * 24 * H)) $((NOW - 6 * 24 * H - H)) "Tue *-*-* 04:00")
[[ "${v%%$'\t'*}" == ok ]] || fail_ "weekly updates, synced after the last one, six days ago: fine, not a warning ($v)"; pass
v=$(trash_age_verdict $NOW $((NOW - WEEK - 10 * H)) $((NOW - 10 * H)) "Tue *-*-* 04:00")
[[ "${v%%$'\t'*}" == warn && "$v" == *"ran without syncing"* ]] || fail_ "the last update ran 10h ago and nothing synced after it: warn ($v)"; pass
v=$(trash_age_verdict $NOW $((NOW - WEEK)) $((NOW - 2 * H)) "Tue *-*-* 04:00")
[[ "${v%%$'\t'*}" == ok ]] || fail_ "the update ran 2h ago, its sync may still be coming: no warning yet ($v)"; pass
v=$(trash_age_verdict $NOW $((NOW - 30 * 24 * H)) "" "")
[[ "${v%%$'\t'*}" == ok && "$v" == *"no update schedule"* ]] || fail_ "no update schedule: age is the operator's business ($v)"; pass
v=$(trash_age_verdict $NOW $((NOW - 3 * H)) "" "*-*-* 04:00")
[[ "${v%%$'\t'*}" == ok ]] || fail_ "a timer that never fired yet: fine ($v)"; pass

# ---- the update's TRaSH step: never set up is said, not skipped silently ----
TD=$(mktemp -d); pushd "$TD" >/dev/null
info() { echo "INFO $*"; }; recyclarr_pin_notice() { :; }
cmd_trash_sync() { echo SYNCED; }
trash_instances() { printf '%s\n' sonarr radarr; }
: > .env; UPDATE_SYNC=""
out=$(update_trash_sync; echo "SYNC=$UPDATE_SYNC")
[[ "$out" == *"trash-sync: never set up on this stack — skipped"* && "$out" == *"SYNC=never set up"* && "$out" != *SYNCED* ]] \
    || fail_ "arrs to manage, no profile chosen: the update says it skipped — $out"; pass
trash_instances() { :; }
out=$(update_trash_sync; echo "SYNC=$UPDATE_SYNC")
[[ "$out" == "SYNC=" ]] || fail_ "nothing to manage: nothing said — $out"; pass
echo "TRASH_PROFILE_SONARR=1080p" > .env
out=$(update_trash_sync; echo "SYNC=$UPDATE_SYNC")
[[ "$out" == *SYNCED*"SYNC=done"* ]] || fail_ "a profile chosen: it syncs — $out"; pass
popd >/dev/null; rm -rf "$TD"

# soak asks for trash-sync's profiles only where trash-sync has an arr to
# manage: a stack of readers or live TV has none (the matrix, 23 Dec 2026)
eval "$(awk '/^trash_unset\(\) \{/,/^}/' scripts/soak.sh)"
declare -F trash_unset >/dev/null || fail_ "soak.sh defines trash_unset"; pass
printf 'ENABLE_LAZYLIBRARIAN=yes\nENABLE_LIDARR=yes\nENABLE_SONARR=no\n' > "$T/se"
! trash_unset "$T/se" || fail_ "no sonarr or radarr on: soak does not ask for trash-sync"; pass
printf 'ENABLE_RADARR_4K=yes\n' > "$T/se"
trash_unset "$T/se" || fail_ "radarr-4k on, no profile: soak asks for trash-sync first"; pass
printf 'ENABLE_SONARR_ANIME="yes"\n' > "$T/se"
trash_unset "$T/se" || fail_ "sonarr-anime on (quoted): soak asks for trash-sync first"; pass
printf 'ENABLE_SONARR=yes\nTRASH_PROFILE_SONARR=1080p\n' > "$T/se"
! trash_unset "$T/se" || fail_ "trash-sync run: soak goes on"; pass

echo "test-night-jobs: $checks checks passed"
