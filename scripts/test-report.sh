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
#   * a section unavailable makes the report warn; the CPU's temperature is the
#     CPU's own sensor; maintenance names what it stopped (null: unknown)
#   * over 64 KiB, detail goes and is named, statuses stay; the schema holds
#     each kind to its contents; seq_epoch, new-id and a restore point's
#     identity; doctor says a report or heartbeat that stopped
#   * the example payloads in docs/report-examples/ have the shape a report
#     built now has, and validate (REPORT_EXAMPLES_BLESS=1 writes them again)
#
#   scripts/test-report.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env LOCAL_DIR=$T/local STATE_DIR=$T/local/state STOP_MARKER=$T/local/stopped-for-backup
mkdir -p "$STATE_DIR" "$T/data" "$T/bk"
# the sensors: a drive hotter than the CPU, which the CPU's reading must never be
REPORT_HWMON=$T/hwmon
hwmon() { # hwmon N NAME [LABEL=MILLIDEGREES]...
    local d="$REPORT_HWMON/hwmon$1" i=0 a; mkdir -p "$d"; echo "$2" > "$d/name"; shift 2
    for a; do i=$((i + 1)); echo "${a#*=}" > "$d/temp${i}_input"; [[ "${a%%=*}" == - ]] || echo "${a%%=*}" > "$d/temp${i}_label"; done
}
hwmon 0 nvme "Composite=61850"
hwmon 1 coretemp "Package id 0=48000" "Core 0=52000" "Core 1=47000"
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
cat > "$T/validate.py" <<'PY'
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
    if "const" in s: assert v == s["const"], f"{path}: {v!r} is not {s['const']!r}"
    if "if" in s:
        try: check(v, s["if"], path); cond = True
        except AssertionError: cond = False
        if cond and "then" in s: check(v, s["then"], path)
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
validate() { python3 "$T/validate.py" docs/report.schema.json "$1"; }   # validate FILE — against docs/report.schema.json, its reason on stderr
validate "$T/report.json" || fail_ "the report does not validate against docs/report.schema.json"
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
# its epoch made as the report makes it: in its own folder, its own; the same file, the same value
jq -se '.[-1].body.seq_epoch | test("^[0-9a-f-]{36}$")' "$T/got" >/dev/null && [[ "$(jq -sr '.[-1].body.seq_epoch' "$T/got")" == "$(cat "$T/hb/local/state/report-epoch")" ]] \
    || fail_ "the heartbeat carries its seq_epoch: $(tail -1 "$T/got")"; pass
tail -1 "$T/got" | jq -c .body > "$T/hb.json"; validate "$T/hb.json" || fail_ "a heartbeat validates"; pass
jq -s '[.[] | select(.body.kind == "event")][-1].body' "$T/got" > "$T/ev.json"; validate "$T/ev.json" || fail_ "an event validates"; pass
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

# ---- seq_epoch: one per counting, a new one when the counters start again ----
e1=$(report_epoch)
[[ "$e1" =~ ^[0-9a-f-]{36}$ && "$(report_envelope report unsent | jq -r .seq_epoch)" == "$e1" ]] || fail_ "the envelope carries the epoch: $e1"; pass
id1=$(cat "$LOCAL_DIR/report-id")
out=$(report_new_id 2>&1)
[[ "$(cat "$LOCAL_DIR/report-id")" != "$id1" && "$(report_epoch)" != "$e1" && ! -e "$STATE_DIR/report-seq-report" && "$(report_envelope report | jq .seq)" == 1 ]] \
    || fail_ "new-id: a new ID, a new epoch, its counters from 1: $out"; pass
[[ "$out" == *"its token is the one it was copied with"* ]] || fail_ "new-id with a token: says it is the original's: $out"; pass

# ---- a restore point's identity: the same install back; another one starts its counting again ----
mkdir -p "$T/point"; report_identity_save "$T/point"
[[ "$(cat "$T/point/report-id")" == "$(cat "$LOCAL_DIR/report-id")" && "$(stat -c %a "$T/point/report-id")" == 600 && -s "$T/point/report-token" ]] \
    || fail_ "the ID and the token into a point, the owner's alone"; pass
e2=$(report_epoch); report_identity_restore "$T/point" >/dev/null
[[ "$(report_epoch)" == "$e2" && -e "$STATE_DIR/report-seq-report" ]] || fail_ "the same ID back: its counting goes on"; pass
printf 'bbbbbbbb-1111-2222-3333-444444444444' > "$T/point/report-id"; report_identity_restore "$T/point" >/dev/null
[[ "$(cat "$LOCAL_DIR/report-id")" == bbbbbbbb-1111-2222-3333-444444444444 && "$(report_epoch)" != "$e2" && ! -e "$STATE_DIR/report-seq-report" ]] \
    || fail_ "another ID back (a rebuilt host): it, and its counting started again under a new epoch"; pass
# the token: the newest wins — a point's older one never displaces the install's (a restore must not bring a revoked one back)
printf 'TOKENrotated99' > "$(report_token_file)"; printf 'TOKENold11' > "$T/point/report-token"
out=$(report_identity_restore "$T/point" 2>&1)
[[ "$(cat "$(report_token_file)")" == TOKENrotated99 && "$out" == *"this install's token kept"* ]] || fail_ "a restore keeps this install's token, and says so: $out"; pass
rm -f "$(report_token_file)"; report_identity_restore "$T/point" >/dev/null
[[ "$(cat "$(report_token_file)")" == TOKENold11 ]] || fail_ "no token here (a rebuilt host): the point's comes back"; pass
grep -q 'report_identity_save "$dest"' lib/backup.sh && grep -q 'report_identity_restore "$broot/$from"' lib/backup.sh \
    || fail_ "a whole restore point saves the identity, restore --all puts it back"; pass

# ---- the overall status: a section that could not be read is never ok ----
st=$( for s in "${REPORT_SECTIONS[@]}"; do eval "report_sec_$s() { echo '{\"observed_at\":null,\"source\":\"t\",\"status\":\"ok\"}'; }"; done
      echo "$(report_build | jq -r .status)"
      report_sec_smart() { report_unavailable doctor "doctor has not run yet"; }
      report_build | jq -r '"\(.status) \(.unavailable | join(","))"' )
[[ "$st" == $'ok\nwarn smart' ]] || fail_ "every section ok: ok; one unavailable: warn, and named: $st"; pass

# ---- the CPU's temperature: its own sensor, never the hottest chip ----
jq -e '.host.temperature_c == {"max": 62, "cpu": 48, "cpu_sensor": "coretemp"}' <<<"$j" >/dev/null \
    || fail_ "Intel: the package, not the drive (max kept beside it): $(jq -c .host.temperature_c <<<"$j")"; pass
rm -rf "$REPORT_HWMON"; hwmon 0 nvme "Composite=61850"; hwmon 1 k10temp "Tctl=58000" "Tdie=48000" "Tccd1=45000"
[[ "$(report_cpu_temp)" == "48000 k10temp" ]] || fail_ "AMD: Tdie over Tctl (it can carry an offset): $(report_cpu_temp)"; pass
rm -rf "$REPORT_HWMON"; hwmon 0 k10temp "-=51000"
[[ "$(report_cpu_temp)" == "51000 k10temp" ]] || fail_ "an older AMD with one unlabelled reading: $(report_cpu_temp)"; pass
rm -rf "$REPORT_HWMON"; hwmon 0 coretemp "Package id 0=44000" "Core 0=50000"; hwmon 1 coretemp "Package id 1=57000"
[[ "$(report_cpu_temp)" == "57000 coretemp" ]] || fail_ "two sockets: the hotter package: $(report_cpu_temp)"; pass
rm -rf "$REPORT_HWMON"; hwmon 0 nvme "Composite=61850"; hwmon 1 acpitz "-=27800"
[[ -z "$(report_cpu_temp)" ]] && jq -e '.temperature_c == {"max": 62, "cpu": null, "cpu_sensor": null}' <<<"$(report_sec_host)" >/dev/null \
    || fail_ "no CPU sensor (a VM): null, never the drive's: $(report_cpu_temp) / $(report_sec_host | jq -c .temperature_c)"; pass
grep -q '^mediastack_temperature_cpu_celsius 48$' <<<"$(report_metrics <<<"$j")" || fail_ "the CPU's temperature in the metrics"; pass

# ---- maintenance: what it stopped; the lock held and no word: unknown, never none ----
[[ "$(report_sec_maintenance | jq -c .affected)" == "[]" ]] || fail_ "nothing held, nothing stopped: []"; pass
exec {hold}<"$MAINT_LOCK"; flock "$hold"
[[ "$(report_sec_maintenance | jq -c .affected)" == null ]] || fail_ "the lock held, no stop marker: null (unknown)"; pass
printf 'backup\nradarr sonarr qbittorrent\n' > "$STOP_MARKER"
[[ "$(report_sec_maintenance | jq -c .affected)" == '["radarr","sonarr","qbittorrent"]' ]] || fail_ "a backup's stop marker: the services it stopped: $(report_sec_maintenance | jq -c .affected)"; pass
jm=$(report_build); exec {hold}<&-; rm -f "$STOP_MARKER"

# ---- the cap: detail goes, named; statuses stay; past that, the minimal report ----
jb=$(jq -c '.log_errors.items = [range(400) | {name: "app\(.)", waiting: 1, acknowledged: 0, back_again: 0, fatal_24h: 0, new_24h: 0}]
          | .doctor.findings = [range(600) | {status: "warn", section: "host", message: ("a long message " * 8)}]' <<<"$j")
(( ${#jb} > REPORT_MAX_BYTES )) || fail_ "the stand-in is over the cap: ${#jb}"
[[ "$(report_fit "$j")" == "$j" ]] || fail_ "under the cap: sent as it is"; pass
jf=$(report_fit "$jb")
(( ${#jf} <= REPORT_MAX_BYTES )) && jq -e --argjson o "$jb" '.truncated == ["log_errors", "doctor"] and .log_errors.items == [] and .doctor.findings == []
        and .doctor.counts == $o.doctor.counts and .status == $o.status and .containers.items == $o.containers.items
        and ([.[] | objects | select(has("status")) | .status] == [$o[] | objects | select(has("status")) | .status])' <<<"$jf" >/dev/null \
    || fail_ "over the cap: the bulkiest detail out, named, every status and count kept: $(jq -c '{truncated, size: (tostring | length)}' <<<"$jf")"; pass
printf '%s' "$jf" > "$T/fit.json"; validate "$T/fit.json" || fail_ "a trimmed report validates"; pass
jt=$(REPORT_MAX_BYTES=600; report_fit "$jb" 2>/dev/null)   # 600: the minimal report is past it too (said, tested below)
jq -e --argjson o "$jb" '.truncated == ["*"] and .status == $o.status and .seq_epoch == $o.seq_epoch
        and (.containers | keys) == ["observed_at", "source", "status"] and .updates.status == $o.updates.status' <<<"$jt" >/dev/null \
    || fail_ "still over: the minimal report, each section's status alone: $jt"; pass
printf '%s' "$jt" > "$T/min.json"; validate "$T/min.json" || fail_ "the minimal report validates"; pass
# bytes, not characters: under a UTF-8 locale ${#} counts characters, and a report of accented text is far more bytes
ju=$(jq -c '.doctor.findings = [range(400) | {status: "warn", section: "host", message: ("é" * 80)}]' <<<"$j")
uf=$( export LC_ALL=C.UTF-8; echo "chars=${#ju}"; report_fit "$ju" | { IFS= read -r x; LC_ALL=C; echo "bytes=${#x}"; } )
[[ "$uf" =~ chars=([0-9]+).*bytes=([0-9]+) ]] && (( BASH_REMATCH[1] < REPORT_MAX_BYTES && BASH_REMATCH[2] <= REPORT_MAX_BYTES )) \
    || fail_ "accented text: under the cap in characters, trimmed by its bytes: $uf"; pass
[[ "$(REPORT_MAX_BYTES=100; report_fit "$jb" 2>&1 >/dev/null)" == *"even as the minimal report"* ]] || fail_ "still over as the minimal report: said"; pass
# the label: capped in bytes, refused loudly
[[ -z "$(report_label_problem)" ]] || fail_ "a short label is fine"; pass
env_set REPORT_LABEL "$(printf 'ü%.0s' {1..40})"
[[ "$(report_label_problem)" == *"80 bytes — 64 at most"* ]] || fail_ "40 characters, 80 bytes: refused by its bytes: $(report_label_problem)"; pass
( report_send_now ) >/dev/null 2>&1 && fail_ "a long label: no report is sent"; pass
env_set REPORT_LABEL test-box

# ---- the schema holds each kind to its contents: an empty report is not a healthy one ----
jq -c '{schema, kind, install_id, label, seq, seq_epoch, boot_id, sent_at}' <<<"$j" > "$T/bare.json"
! validate "$T/bare.json" 2>/dev/null || fail_ "a report with no sections is refused"; pass
jq -c 'del(.event)' "$T/ev.json" > "$T/bare.json"
! validate "$T/bare.json" 2>/dev/null || fail_ "an event with no event is refused"; pass
jq -c 'del(.seq_epoch)' "$T/hb.json" > "$T/bare.json"
! validate "$T/bare.json" 2>/dev/null || fail_ "a heartbeat with no seq_epoch is refused"; pass

# ---- doctor: a report or heartbeat that stopped (its failures are never counted: it sends nothing) ----
dr=$( systemctl() { [[ "$*" != *"is-active"*heartbeat* ]] || return "${HB_INACTIVE:-0}"; }
      systemd-analyze() { printf '    Next elapse: x\n       (in UTC): Mon 2026-12-28 11:04:00 UTC\n   Iteration #2: x\n       (in UTC): Mon 2026-12-28 11:05:00 UTC\n'; }
      env_set REPORT_HEARTBEAT '*:*:00'
      state_set report-last-heartbeat "$((EPOCHSECONDS - 600)) 204"
      report_stale_check heartbeat "$REPORT_HB_UNIT" REPORT_HEARTBEAT 2>&1; echo "fails=$D_FAILS"
      state_set report-last-heartbeat "$((EPOCHSECONDS - 30)) 204"
      report_stale_check heartbeat "$REPORT_HB_UNIT" REPORT_HEARTBEAT 2>&1; echo "fails=$D_FAILS"
      HB_INACTIVE=3 report_stale_check heartbeat "$REPORT_HB_UNIT" REPORT_HEARTBEAT 2>&1; echo "fails=$D_FAILS"
      # never tried at all: fine while the timer is new; a finding once it has had its runs
      state_del report-last-heartbeat
      systemctl() { [[ "$*" != *"-p ActiveEnterTimestamp"* ]] || date -d "@$ACTIVE_SINCE" '+%a %F %T %Z'; }
      ACTIVE_SINCE=$((EPOCHSECONDS - 60)) report_stale_check heartbeat "$REPORT_HB_UNIT" REPORT_HEARTBEAT 2>&1; echo "fails=$D_FAILS"
      ACTIVE_SINCE=$((EPOCHSECONDS - 900)) report_stale_check heartbeat "$REPORT_HB_UNIT" REPORT_HEARTBEAT 2>&1; echo "fails=$D_FAILS" )
[[ "$dr" == *"the heartbeat has stopped — last tried"*"runs every 1m"*"fails=1"*"the heartbeat runs"*"fails=1"*"timer is not running"*"fails=2"*"fails=2"*"no heartbeat was ever tried"*"fails=3" ]] \
    || fail_ "doctor: stopped (3 runs missed), running, its timer down, never once tried: $dr"; pass
# a refused token is said at once — not after 3 failures like a receiver that is down
rt=$( report_on() { true; }; state_set report-last-heartbeat "$EPOCHSECONDS 401"; state_del report-fails-heartbeat
      report_stale_check() { :; }; _doctor_report 2>&1; echo "fails=$D_FAILS" )
[[ "$rt" == *"refuses this install's token (HTTP 401 to the heartbeat"*"report set"*"fails=1" ]] || fail_ "a 401: the token refused, said at once: $rt"; pass

# ---- the examples in docs/report-examples/: the shape a report has now, every one valid ----
ex() { # ex JSON -> the example: this box's values swapped for fixed ones (the keys stay)
    jq -S '
        def t: "2026-12-28T06:00:00Z";
        walk(if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$") then t else . end)
        | .install_id = "3b0f6d8e-6c1a-4f5e-9d2b-7a4c1e8f0a12" | .seq_epoch = "9e2c4a71-0d3b-4c8e-a6f5-1b7d2e9c3f40"
        | .boot_id = (if .boot_id == null then null else "5d1a7c3e-2b4f-4e6a-8c9d-0f1e2a3b4c5d" end)
        | .label = "living-room"
        | if .kind == "report" then .assembly_ms = 1840 | .seq = 42 else . end
        | if (.host | type) == "object" and .host.kernel != null then
            .host |= (.os = "debian 13" | .kernel = "6.12.57+deb13-amd64" | .uptime_s = 864000
                      | .cpu |= with_entries(.value = ({cores: 8, usage_pct: 6.2, steal_pct: 0, load_1m: 0.42, load_5m: 0.38, load_15m: 0.35, throttle_events: 0, throttle_time_ms: 0}[.key]))
                      | .memory = {total_bytes: 33554432000, available_bytes: 21474836480, pressure_avg10: 0, swap_used_pct: 1.2}
                      | .oom_kills_boot = 0)
          else . end
        | if (.storage.roots | type) == "array" then .storage.roots |= map(.total_bytes = 4000787030016 | .used_bytes = 1600314812006 | .available_bytes = 2400472218010 | .used_pct = 40) else . end
        | if (.updates.system | type) == "object" then .updates.system.mode = "security" else . end
        | if (.doctor.findings | type) == "array" then .doctor.findings |= map(.message = "the host has 1 failed unit: mediastack-backup.service") else . end
        | if (.mediastack | type) == "object" and has("mediastack") then .mediastack.commit = "0123abc" | .mediastack.channel = "stable" else . end' <<<"$1"
}
paths_of() { jq -c '[paths(scalars) | map(if type == "number" then 0 else . end) | join(".")] | unique' "$1"; }   # every leaf's path, lists as one
declare -A EX=(
    [report-ok]="$( rm -rf "$REPORT_HWMON"; hwmon 0 nvme "Composite=41850"; hwmon 1 coretemp "Package id 0=46000"
                     c_health() { echo healthy; }; svc_all() { printf '%s\n' jellyfin radarr; }
                     report_sec_app_health() { printf '%s' '{"observed_at":"2026-12-28T05:45:00Z","source":"samples","status":"ok","items":[{"name":"jellyfin","cpu_pct":3.1,"memory_bytes":612368384,"pids":41,"memory_limit_bytes":null},{"name":"radarr","cpu_pct":0.4,"memory_bytes":251658240,"pids":28,"memory_limit_bytes":null}]}'; }
                     printf '%s' '{"schema":1,"verb":"doctor","started":"2026-12-28T06:00:00Z","finished":"2026-12-28T06:00:09Z","complete":true,"fails":0,"counts":{"ok":41,"warn":0,"fail":0,"info":5},"checks":[],"metrics":{}}' > "$LOCAL_DIR/doctor-latest.json"
                     report_build )"
    [report-fail]="$j"
    [report-maintenance]="$jm"
    [report-truncated]="$jf"
    [report-minimal]="$jt"
    [event]="$(cat "$T/ev.json")"
    [heartbeat]="$(cat "$T/hb.json")"
)
mkdir -p "$T/ex"
for k in "${!EX[@]}"; do
    ex "${EX[$k]}" > "$T/ex/$k.json"
    validate "$T/ex/$k.json" || fail_ "the example $k validates"
    if [[ "${REPORT_EXAMPLES_BLESS:-}" == 1 ]]; then mkdir -p docs/report-examples; cp "$T/ex/$k.json" "docs/report-examples/$k.json"; continue; fi
    [[ -s "docs/report-examples/$k.json" ]] || fail_ "docs/report-examples/$k.json is missing — REPORT_EXAMPLES_BLESS=1 scripts/test-report.sh"
    validate "docs/report-examples/$k.json" || fail_ "docs/report-examples/$k.json does not validate against the schema"
    [[ "$(paths_of "$T/ex/$k.json")" == "$(paths_of "docs/report-examples/$k.json")" ]] \
        || fail_ "docs/report-examples/$k.json has another shape than a $k built now: $(diff <(paths_of "$T/ex/$k.json" | jq -r '.[]') <(paths_of "docs/report-examples/$k.json" | jq -r '.[]') | sed -n 1,5p) — REPORT_EXAMPLES_BLESS=1 scripts/test-report.sh"
done; pass
[[ "$(ls docs/report-examples | sort | paste -sd' ')" == "$(printf '%s.json\n' "${!EX[@]}" | sort | paste -sd' ')" ]] || fail_ "docs/report-examples/ holds the examples and nothing else: $(ls docs/report-examples)"; pass

echo "OK report: $checks checks"
