#!/usr/bin/env bash
# test-repoint.sh — phase 3 of app-to-app addressing: after a VPN toggle moves
# a service, `up` re-points what calls it: `wire <family>` for each one moved —
# its setup and every pair it is in, either side (MVP 12b stage 4b: nothing
# kept about callers). Pins, statically, that every address wire writes is of
# a service that offers a relation (so its pairs reach whoever holds it), and
# that every app handed the hub's address wants notifications (so `wire
# apprise` reaches it); the marker `vpn` sets (only on a real change); and the
# re-point step `up` runs: families in wire's own order, once each, marker
# cleared on success, kept on failure (so `up` retries), and skipped entirely
# on an install that was never wired.
#
#   scripts/test-repoint.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

# ENV_FILE, RENDERED_JSON and SCRIPT_DIR are read by the sourced code
# shellcheck disable=SC2034
ENV_FILE=$T/.env
# shellcheck disable=SC2034
SCRIPT_DIR=$T
# shellcheck disable=SC2034
WIRED_FILE=$T/wired                             # the "wire has run" marker
# shellcheck disable=SC2034
STATE_DIR=$T/state
# shellcheck disable=SC2034
LOCAL_DIR=$T
# shellcheck disable=SC2034
RENDERED_JSON='{"services":{
  "radarr":{"labels":{"mediastack.arrtype":"radarr","mediastack.vpn":"true","mediastack.vpntoggle":"true"}},
  "apprise":{"labels":{"mediastack.vpn":"true","mediastack.vpntoggle":"true"}},
  "kavita":{"labels":{}}}}'
echo "ENV_SCHEMA=$SCRIPT_SCHEMA" > "$ENV_FILE"   # current: cmd_vpn's load_env must not migrate

eq()    { [[ "$2" == "$3" ]] || fail_ "$1: got '$2' want '$3'"; }
# the stack's own wire.tsv files, under this test's SCRIPT_DIR
mkdir -p "$T/lib"; cp lib/relations.tsv "$T/lib/"
for f in services/*/wire.tsv; do mkdir -p "$T/${f%/wire.tsv}"; cp "$f" "$T/$f"; done
offers() { [[ -n "$(awk -F'\t' '$1 == "offer"' "services/$1/wire.tsv" 2>/dev/null)" ]]; }

# static coverage: every service wire writes an address for offers a relation
while read -r t; do
    offers "$t" || fail_ "wire writes an address for '$t', which offers no relation in its wire.tsv — no pair reaches whoever holds it, so a toggle would not re-point them"
done < <(grep -hoE 'svc_(addr|host|cport) [a-z][a-z0-9-]*' lib/wire.sh lib/addr.sh services/*/*.sh | awk '{print $2}' | sort -u); pass
# the hub's address handed to an app (its Apprise URL, its notify address): that app wants notifications, so `wire apprise` re-points it
while read -r f; do
    r=${f#services/}; r=${r%%/*}
    grep -q '# repoint-ok: [^ ]' "$f" && continue   # written again by every up, which a toggle needs anyway (it says why)
    grep -qxP 'want\tnotifications' "services/$r/wire.tsv" 2>/dev/null \
        || fail_ "$f hands an app the hub's address, but services/$r/wire.tsv does not want notifications — a toggle of the hub would not re-point it"
done < <(grep -lE 'hub_(notify|apprise|stateless)_url' services/*/*.sh | grep -v '^services/apprise/'); pass

# the marker: added once, only when the side really changes
vpn_base_json() { echo "$RENDERED_JSON"; }
vpn_gen() { :; }
cmd_vpn apprise on >/dev/null                  # already on (label default): no move
eq "no change, no mark" "$(state_get WIRE_REPOINT)" ""; pass
cmd_vpn apprise off >/dev/null
cmd_vpn radarr off >/dev/null
cmd_vpn apprise on >/dev/null                  # moves back: already marked, not twice
eq "marked once each" "$(state_get WIRE_REPOINT)" "apprise radarr"; pass

# the re-point step
CALLS=$T/calls
svc_enabled() { [[ " radarr sonarr apprise prowlarr seerr bazarr cleanuparr kavita " == *" $1 "* ]]; }
# shellcheck disable=SC2034  # read by wire_plan
role_pick_set() { ROLE_PICKED=""; }
cmd_wire() { echo "$1" >> "$CALLS"; [[ " ${FAIL_ROLES:-} " != *" $1 "* ]]; }
: > "$CALLS"
wire_repoint_pending > "$T/out"
eq "never wired: nothing runs" "$(cat "$CALLS")" ""; pass
eq "never wired: marker cleared" "$(state_get WIRE_REPOINT)" ""; pass

touch "$WIRED_FILE"
repoint_mark apprise; repoint_mark radarr; repoint_mark sonarr
: > "$CALLS"
wire_repoint_pending > "$T/out"
eq "each moved one's family, in wire's order, once each" "$(tr '\n' ' ' < "$CALLS")" "arr apprise "; pass
eq "success clears the marker" "$(state_get WIRE_REPOINT)" ""; pass

repoint_mark apprise; repoint_mark radarr
: > "$CALLS"
set +e; FAIL_ROLES=arr wire_repoint_pending > "$T/out"; rc=$?; set -e
[[ $rc == 1 ]] || fail_ "a failed wire must fail the step (rc=$rc)"; pass
eq "every family still attempted" "$(tr '\n' ' ' < "$CALLS")" "arr apprise "; pass
eq "failure keeps the marker for the next up" "$(state_get WIRE_REPOINT)" "apprise radarr"; pass
grep -q 'wire arr reported failures' "$T/out" || fail_ "the failure must name the family: $(cat "$T/out")"; pass

wire_repoint_pending > /dev/null
eq "nothing pending: no-op" "$(state_get WIRE_REPOINT)" ""; pass

repoint_mark watchstate   # no wire.tsv: nothing holds its address
: > "$CALLS"; wire_repoint_pending > /dev/null
eq "a service no pair reaches: nothing to re-point" "$(cat "$CALLS")|$(state_get WIRE_REPOINT)" "|"; pass

echo "OK repoint: $checks checks"
