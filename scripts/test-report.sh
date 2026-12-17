#!/usr/bin/env bash
# test-report.sh — the report (lib/report.sh, docs/design-report.md), against
# stand-ins for docker, systemd and apt: no root, no network but a listener on
# loopback.
#   * a report holds every section, its envelope, and validates against
#     docs/report.schema.json; seq counts per kind across runs
#   * a missing container is "missing", never left out; an unreadable section
#     is "unavailable" and listed, never left out
#   * no secret of .env, no host name, in the report or its metrics
#   * metrics.prom is Prometheus's text format, the same numbers
#   * REPORT_URL: https, or http only to a private or tunnel address
#   * a send arrives as JSON with its types, the token in its header; an ops
#     alert arrives as an event, with no hub; the heartbeat, from its own
#     script, arrives too and runs none of the report's code
#   * it is cheap: under its budget, and it never waits for the stack's lock
#
#   scripts/test-report.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env LOCAL_DIR=$T/local STATE_DIR=$T/local/state
mkdir -p "$STATE_DIR" "$T/data" "$T/bk"
cat > "$ENV_FILE" <<EOF
ENV_SCHEMA=$SCRIPT_SCHEMA
DATA_ROOT=$T/data
BACKUP_ROOT=$T/bk
JELLYFIN_API_KEY=PLANTEDsecretJF0123456789
QBITTORRENT_PASSWORD=PLANTEDsecretQB0123456789
REPORT_LABEL=test-box
COMPOSE_PROFILES=jellyfin,radarr,gone
EOF
load_env() { :; }
repo_owned() { :; }
sudo() { "$@"; }
systemctl() { return 0; }
apt() { printf 'Listing...\nlibfoo/stable-security 1.2 amd64 [upgradable from: 1.1]\nbar/stable 2 amd64 [upgradable from: 1]\n'; }
svc_all() { printf '%s\n' jellyfin radarr gone; }
svc_cname() { echo "$1"; }
c_state() { case $1 in jellyfin) echo running ;; radarr) echo running ;; *) echo absent ;; esac; }
c_health() { case $1 in jellyfin) echo healthy ;; radarr) echo unhealthy ;; *) echo - ;; esac; }
c_restarts() { echo 2; }
c_get() { case $2 in .Config.Image) echo "img/$1:1" ;; .HostConfig.Memory) echo 0 ;; esac; }
host_mem_stats() { printf 'jellyfin\t1.5%%\t512MiB / 7.6GiB\n'; }
host_failed_units() { :; }
disk_targets() { printf 'DATA_ROOT\t%s\nBACKUP_ROOT\t%s\nthis folder\t%s\n' "$T/data" "$T/bk" "$T"; }
smart_on() { false; }
render() { :; }
c_inspect_all() { echo x >> "$T/inspects"; }   # counted: once per report, in its own shell
MAINT_LOCK=$T/maint.lock; : > "$MAINT_LOCK"

# doctor's last record: a warning naming this host (redacted in the report)
cat > "$LOCAL_DIR/doctor-latest.json" <<EOF
{"schema":1,"verb":"doctor","started":"2026-12-15T21:00:00+10:30","finished":"2026-12-15T21:00:09+10:30","complete":true,"fails":0,
 "counts":{"ok":10,"warn":1,"fail":0,"info":3},
 "checks":[{"section":"host","status":"warn","message":"$(hostname) has 1 failed unit"},{"section":"host","status":"ok","message":"fine"}],
 "metrics":{}}
EOF

# ---- a report: every section, the envelope, the schema ----
j=$(report_build)
[[ "$(wc -l < "$T/inspects")" == 1 ]] || fail_ "one docker inspect for the whole report, before its sections (each section's subshell would lose it: 20 s on a test box)"; pass
for s in mediastack host storage smart containers applications doctor updates maintenance; do
    jq -e --arg s "$s" 'has($s) and (.[$s] | has("observed_at") and has("source") and has("status"))' <<<"$j" >/dev/null || fail_ "section $s with its observed_at, source, status: $j"
done; pass
jq -e '.schema == "mediastack.report/1-draft" and .kind == "report" and .seq == null and .label == "test-box"
       and (.install_id | test("^[0-9a-f-]{36}$")) and (.sent_at | test("Z$")) and (.assembly_ms | type == "number")' <<<"$j" >/dev/null \
    || fail_ "the envelope: $(jq -c '{schema, kind, seq, label, install_id, sent_at, assembly_ms}' <<<"$j")"; pass
[[ "$(report_build | jq .seq)" == null && "$(report_envelope event | jq .seq)" == 1 ]] || fail_ "a report only built takes no number; each kind counts its own"; pass
printf '%s' "$j" > "$T/report.json"
python3 - docs/report.schema.json "$T/report.json" <<'PY' || fail_ "the report does not validate against docs/report.schema.json"
import json, re, sys
schema = json.load(open(sys.argv[1])); doc = json.load(open(sys.argv[2]))
def ref(s):
    while "$ref" in s: s = schema["$defs"][s["$ref"].split("/")[-1]]
    return s
TYPES = {"object": dict, "array": list, "string": str, "boolean": bool, "null": type(None)}
def is_type(v, t):
    if t == "integer": return isinstance(v, int) and not isinstance(v, bool)
    if t == "number": return isinstance(v, (int, float)) and not isinstance(v, bool)
    return isinstance(v, TYPES[t])
def check(v, s, path):
    s = ref(s)
    for sub in s.get("allOf", []): check(v, sub, path)
    if "oneOf" in s:
        ok = 0
        for sub in s["oneOf"]:
            try: check(v, sub, path); ok += 1
            except AssertionError: pass
        assert ok == 1, f"{path}: matches {ok} of oneOf"
    if "type" in s:
        ts = s["type"] if isinstance(s["type"], list) else [s["type"]]
        assert any(is_type(v, t) for t in ts), f"{path}: {v!r} is not {ts}"
    if "enum" in s: assert v in s["enum"], f"{path}: {v!r} not in {s['enum']}"
    if "pattern" in s and isinstance(v, str): assert re.search(s["pattern"], v), f"{path}: {v!r} !~ {s['pattern']}"
    if "minimum" in s and is_type(v, "number"): assert v >= s["minimum"], f"{path}: {v} < {s['minimum']}"
    if isinstance(v, dict):
        for r in s.get("required", []): assert r in v, f"{path}: no {r}"
        for k, sub in s.get("properties", {}).items():
            if k in v: check(v[k], sub, f"{path}.{k}")
    if isinstance(v, list) and "items" in s:
        for i, x in enumerate(v): check(x, s["items"], f"{path}[{i}]")
try: check(doc, schema, "$")
except AssertionError as e: print(e, file=sys.stderr); sys.exit(1)
PY
pass

# ---- missing, never left out; unavailable, listed ----
jq -e '.containers.items | map(select(.name == "gone" and .state == "missing")) | length == 1' <<<"$j" >/dev/null || fail_ "a container expected but absent is missing: $(jq -c .containers <<<"$j")"; pass
jq -e '.containers.missing == 1 and .containers.status == "fail" and (.applications.items[] | select(.name == "radarr") | .answering == false)' <<<"$j" >/dev/null \
    || fail_ "an unhealthy app is not answering: $(jq -c .applications <<<"$j")"; pass
j2=$( (report_sec_updates() { return 1; }; report_build) )
jq -e '.updates.status == "unavailable" and (.unavailable | index("updates"))' <<<"$j2" >/dev/null || fail_ "an unreadable section is unavailable, and listed: $(jq -c '{updates, unavailable}' <<<"$j2")"; pass
jq -e '.updates.system.pending == 2 and .updates.system.security == 1 and .smart.enabled == false' <<<"$j" >/dev/null || fail_ "updates and smart: $(jq -c '{updates, smart}' <<<"$j")"; pass

# ---- nothing secret, no host name ----
report_write_local "$j"
for f in "$(report_json_file)" "$(report_prom_file)"; do
    grep -q PLANTEDsecret "$f" && fail_ "a secret of .env in $f"
    [[ ${#HOSTNAME} -lt 3 ]] || ! grep -qF "$(hostname)" "$f" || fail_ "the host's name in $f"
done; pass
[[ "$(stat -c %a "$(report_json_file)")" == 600 ]] || fail_ "report.json is the owner's alone"; pass

# ---- metrics ----
bad=$(grep -vE '^mediastack_[a-z0-9_]+(\{[a-z]+="[^"]*"\})? -?[0-9.]+$' "$(report_prom_file)" || true)
[[ -z "$bad" ]] || fail_ "metrics.prom lines not in Prometheus's text format: $bad"; pass
grep -q '^mediastack_container_up{name="gone"} 0$' "$(report_prom_file)" && grep -q '^mediastack_doctor_findings{status="warn"} 1$' "$(report_prom_file)" \
    || fail_ "metrics: $(cat "$(report_prom_file)")"; pass

# ---- the address ----
for u in https://watch.example.test/in http://10.1.2.3:8080/in http://100.80.1.2/in http://127.0.0.1:9/x; do
    [[ -z "$(report_url_problem "$u")" ]] || fail_ "$u is allowed"
done
for u in http://watch.example.test/in http://8.8.8.8/in ftp://x/y "" http://172.32.0.1/; do
    [[ -n "$(report_url_problem "$u")" ]] || fail_ "'$u' is refused"
done; pass

# ---- sends: a report, an event, a heartbeat ----
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 - "$port" "$T/got" <<'PY' &
import http.server, sys, json
out = sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        with open(out, "a") as f:
            f.write(json.dumps({"auth": self.headers.get("Authorization"), "type": self.headers.get("Content-Type"),
                                "body": json.loads(body)}) + "\n")
        self.send_response(204); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
srv=$!
trap 'kill "$srv" 2>/dev/null || true; rm -rf "$lib" "$T"' EXIT
for _ in $(seq 1 50); do (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break; sleep 0.1; done
printf 'REPORT_URL=http://127.0.0.1:%s/in\n' "$port" >> "$ENV_FILE"
( umask 077; printf 'TOKENplanted42' > "$(report_token_file)" )
report_send_now >/dev/null || fail_ "a report is sent"
jq -se '.[-1] | .auth == "Bearer TOKENplanted42" and .type == "application/json" and .body.kind == "report"
        and (.body.seq | type == "number") and (.body.host.memory.total_bytes | type == "number")' "$T/got" >/dev/null \
    || fail_ "the report arrives as JSON with its types and the token: $(tail -1 "$T/got" | cut -c1-400)"; pass
# reports only shown took no number: the first sent is 1, the next 2 — a receiver sees no gap
report_send_now >/dev/null
[[ "$(jq -s 'map(select(.body.kind == "report") | .body.seq) | join(",")' "$T/got")" == '"1,2"' ]] \
    || fail_ "sent reports count 1, 2 with no gap: $(jq -sc 'map(.body.seq)' "$T/got")"; pass
[[ "$(state_get report-last-report)" == *" 204" && -z "$(state_get report-fails-report)" ]] || fail_ "the outcome is kept for doctor"; pass
hub_enabled() { false; }
notify ops "Backup failed" "the disk is full" failure
jq -se '.[-1].body | .kind == "event" and .event.severity == "failure" and .event.title == "Backup failed"' "$T/got" >/dev/null \
    || fail_ "an ops alert arrives as an event, with no hub: $(tail -1 "$T/got")"; pass
notify users "Movie night" "popcorn" info
[[ "$(jq -s 'map(select(.body.kind == "event")) | length' "$T/got")" == 1 ]] || fail_ "only ops alerts become events"; pass
# the heartbeat from its own script, in a folder of its own: nothing of mediastack.sh sourced
mkdir -p "$T/hb/lib" "$T/hb/local"
cp lib/report-heartbeat.sh "$T/hb/lib/"; cp "$LOCAL_DIR/report-id" "$LOCAL_DIR/report-token" "$T/hb/local/"
printf 'REPORT_URL=http://127.0.0.1:%s/in\nREPORT_LABEL="test-box"\n' "$port" > "$T/hb/.env"
"$T/hb/lib/report-heartbeat.sh" || fail_ "the heartbeat never fails its unit"
jq -se --arg id "$(cat "$LOCAL_DIR/report-id")" '.[-1] | .auth == "Bearer TOKENplanted42" and .body.kind == "heartbeat"
        and .body.seq == 1 and .body.install_id == $id and .body.label == "test-box" and (.body | has("host") | not)' "$T/got" >/dev/null \
    || fail_ "the heartbeat: the envelope alone, its token, this install: $(tail -1 "$T/got")"; pass
grep -qE '^[[:space:]]*(source|\.)[[:space:]]|\bbash\b.*mediastack\.sh' lib/report-heartbeat.sh && fail_ "the heartbeat runs none of the report's code"; pass
kill "$srv"; wait "$srv" 2>/dev/null || true
printf 'REPORT_URL=http://127.0.0.1:%s/in\n' "$port" > "$T/hb/.env"
"$T/hb/lib/report-heartbeat.sh" || fail_ "a receiver down: the heartbeat still exits 0"
[[ "$(cat "$T/hb/local/state/report-fails-heartbeat")" == 1 ]] || fail_ "a heartbeat not delivered is counted"; pass

# ---- cheap: its budget, and the stack's lock never waited for ----
exec {hold}<"$MAINT_LOCK"; flock "$hold"
t0=$SECONDS; j=$(report_build); exec {hold}<&-
(( SECONDS - t0 < 10 )) || fail_ "the report waited while the stack's lock was held"; pass
jq -e '.maintenance.lock.held == true' <<<"$j" >/dev/null || fail_ "a held lock is said: $(jq -c .maintenance.lock <<<"$j")"; pass
(( $(jq .assembly_ms <<<"$j") < REPORT_BUDGET_MS )) || fail_ "assembly over its budget: $(jq .assembly_ms <<<"$j") ms"; pass

# the last checksums cycle is its own: "manifest checksums" shares manifest's key
mkdir -p "$LOCAL_DIR/runs"
printf 'verb:     manifest\nstarted:  2026-12-15T03:30:00-08:00\nexit:     0 (done)\n' > "$LOCAL_DIR/runs/20261215-033000-manifest-1.log"
printf 'verb:     manifest checksums\nstarted:  2026-12-16T00:30:00-08:00\nexit:     1 (failed)\n' > "$LOCAL_DIR/runs/20261216-003000-manifest-2.log"
[[ "$(report_last_run manifest manifest)" == '{"at":"2026-12-15T11:30:00Z","status":"ok"}' && "$(report_last_run manifest "manifest checksums")" == '{"at":"2026-12-16T08:30:00Z","status":"failed"}' ]] \
    || fail_ "manifest's last run and the checksums' told apart: $(report_last_run manifest manifest) / $(report_last_run manifest "manifest checksums")"; pass
rm -rf "$LOCAL_DIR/runs"

# the probe through the edge: each routed app's, at once, by its name's first label (the domain never sent)
ea=$( svc_enabled() { true; }; edge_router_name() { echo "$1"; }; svc_subdomain() { echo "$1"; }
      edge_routes_file() { echo "$T/routes.json"; }
      printf '%s' '{"http":{"routers":{"jellyfin":{"rule":"Host(`jellyfin.media.example.test`)"},"radarr":{"rule":"Host(`radarr.media.example.test`)"}}}}' > "$T/routes.json"
      curl() { case "${*: -1}" in https://jellyfin.media.example.test/) sleep 1; echo "302 0.120" ;; *) echo "000 0"; return 7 ;; esac; }
      t=$SECONDS; report_sec_applications; echo "took=$((SECONDS - t))" )
[[ "$(jq -c '.items[] | select(.name == "jellyfin") | .edge' <<<"${ea%$'\n'*}")" == '{"host":"jellyfin","http":302,"answered":true,"ms":120}' ]] \
    || fail_ "an app through the edge: its code and time, its label alone: $ea"; pass
[[ "$(jq -c '.items[] | select(.name == "radarr") | .edge.answered' <<<"${ea%$'\n'*}")" == false && "$(jq -r .status <<<"${ea%$'\n'*}")" == fail ]] || fail_ "no answer through the edge: said: $ea"; pass
[[ "$(jq -c '.items[] | select(.name == "gone") | .edge' <<<"${ea%$'\n'*}")" == null ]] || fail_ "no route: edge null: $ea"; pass
! grep -q 'example.test' <<<"${ea%$'\n'*}" || fail_ "the household's domain is never in the report: $ea"; pass

echo "OK report: $checks checks"
