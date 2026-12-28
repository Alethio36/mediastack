#!/usr/bin/env bash
# lib/report-heartbeat.sh — the report's heartbeat (docs/design-report.md):
# a POST of the envelope alone to REPORT_URL, from its own minutely timer.
# It runs none of the report's code and none of mediastack.sh — a broken
# report, or a broken mediastack, still beats: a heartbeat with no report
# means the reporting broke; neither means the host or its network is down.
# Never fails its unit: a receiver that is down is doctor's to say (from the
# outcome kept in local/state), not ops' every minute.
set -uo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LOCAL_DIR="$SCRIPT_DIR/local"; STATE_DIR="$LOCAL_DIR/state"
ENV_FILE="$SCRIPT_DIR/.env"

envv() { # envv KEY -> its .env value, its quotes taken off (a URL needs no escapes; a value with any is refused)
    local v; v=$(grep -m1 "^$1=" "$ENV_FILE" 2>/dev/null | cut -d= -f2-) || true
    [[ "$v" == \"*\" ]] && { v=${v#\"}; v=${v%\"}; }
    printf '%s' "$v"
}
own() { chown --reference="$SCRIPT_DIR" "$@" 2>/dev/null || true; }   # the repo owner's, as the stack's own files are

url=$(envv REPORT_URL)
[[ -n "$url" ]] || exit 0                                   # the report is off
[[ -s "$LOCAL_DIR/report-id" ]] || { echo "heartbeat: no local/report-id — ./mediastack.sh report set"; exit 0; }
mkdir -p "$STATE_DIR" && own "$LOCAL_DIR" "$STATE_DIR"   # repo_owned's rule, in a script of its own

f="$STATE_DIR/report-seq-heartbeat"
seq=$( { flock 7; n=$(cat "$f" 2>/dev/null || true); [[ "$n" =~ ^[0-9]+$ ]] || n=0
         n=$((n + 1)); echo "$n" > "$f.tmp" && mv -f "$f.tmp" "$f"; echo "$n"; } 7>>"$f.lock")
own "$f" "$f.lock"

# the counting epoch, made as lib/report.sh's report_epoch makes it: the first writer wins
e="$STATE_DIR/report-epoch"
if [[ ! -s "$e" ]]; then
    t=$(mktemp "$e.XXXXXX") && cat /proc/sys/kernel/random/uuid > "$t" && { ln "$t" "$e" 2>/dev/null || true; }
    rm -f "$t"; own "$e"
fi

label=$(envv REPORT_LABEL)
body=$(jq -cn --arg id "$(cat "$LOCAL_DIR/report-id")" --arg label "$label" --arg seq "$seq" --arg epoch "$(cat "$e")" \
    --arg boot "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{schema: "mediastack.report/1-draft", kind: "heartbeat", install_id: $id, label: (if $label == "" then null else $label end),
      seq: ($seq | tonumber), seq_epoch: $epoch, boot_id: (if $boot == "" then null else $boot end), sent_at: $at}') || exit 0

hdr=$(mktemp); chmod 600 "$hdr"; trap 'rm -f "$hdr"' EXIT
printf 'Content-Type: application/json\n' > "$hdr"
[[ -s "$LOCAL_DIR/report-token" ]] && printf 'Authorization: Bearer %s\n' "$(cat "$LOCAL_DIR/report-token")" >> "$hdr"
code=$(printf '%s' "$body" | curl -sS -o /dev/null -w '%{http_code}' --max-time 10 -H @"$hdr" --data-binary @- "$url" 2>/dev/null) || true   # curl-ok: its own script, no scurl; the token in a mode-600 header file
code=${code:-000}

# the outcome for doctor: the last one, and failures in a row
printf '%s %s' "$(date +%s)" "$code" > "$STATE_DIR/report-last-heartbeat.tmp" && mv -f "$STATE_DIR/report-last-heartbeat.tmp" "$STATE_DIR/report-last-heartbeat"
if [[ "$code" =~ ^2 ]]; then rm -f "$STATE_DIR/report-fails-heartbeat"
else n=$(cat "$STATE_DIR/report-fails-heartbeat" 2>/dev/null || echo 0); echo $(( ${n:-0} + 1 )) > "$STATE_DIR/report-fails-heartbeat"; fi
own "$STATE_DIR/report-last-heartbeat" "$STATE_DIR/report-fails-heartbeat"
exit 0
