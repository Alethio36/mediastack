#!/usr/bin/env bash
# test-repoint.sh — phase 3 of app-to-app addressing: after a VPN toggle moves
# a service, `up` re-points what calls it. Pins the who-calls-whom table
# (WIRE_CALLERS) — statically, every service wire writes an address for must be
# in it, so a new edge cannot be forgotten — the marker `vpn` sets (only on a
# real change), and the re-point step `up` runs: roles in wire's own order, no
# duplicates, marker cleared on success, kept on failure (so `up` retries), and
# skipped entirely on an install that was never wired.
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
callers() { wire_callers "$1" | tr '\n' ' '; }

# who calls whom
eq "arr instance"  "$(callers radarr)"  "prowlarr cleanuparr seerr bazarr "; pass
eq "apprise"       "$(callers apprise)" "apprise authentik cleanuparr seerr lazylibrarian bazarr audiobookshelf "; pass
eq "uncalled"      "$(callers kavita)"  ""; pass
for k in "${!WIRE_CALLERS[@]}"; do
    for r in ${WIRE_CALLERS[$k]}; do
        [[ " ${WIRE_ROLES[*]} " == *" $r "* ]] || fail_ "WIRE_CALLERS[$k] names '$r', which is not a wire role"
    done
done; pass
# static coverage: every service wire writes an address for is in the table
while read -r t; do
    [[ -n "${WIRE_CALLERS[$t]:-}" ]] || fail_ "wire writes an address for '$t' but WIRE_CALLERS has no entry — a toggle would not re-point its callers"
done < <(grep -hoE 'svc_(addr|host|cport) [a-z][a-z0-9-]*' lib/wire.sh lib/addr.sh services/*/*.sh | awk '{print $2}' | sort -u); pass
# the hub's address handed to an app (its Apprise URL, its notify address): that app's role re-points it
while read -r f; do
    r=${f#services/}; r=${r%%/*}
    grep -q '# repoint-ok: [^ ]' "$f" && continue   # written again by every up, which a toggle needs anyway (it says why)
    [[ " ${WIRE_CALLERS[apprise]} " == *" $r "* ]] || fail_ "$f hands an app the hub's address, but WIRE_CALLERS[apprise] has no '$r' — a toggle of the hub would not re-point it"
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
cmd_wire() { echo "$1" >> "$CALLS"; [[ " ${FAIL_ROLES:-} " != *" $1 "* ]]; }
: > "$CALLS"
wire_repoint_pending > "$T/out"
eq "never wired: no roles run" "$(cat "$CALLS")" ""; pass
eq "never wired: marker cleared" "$(state_get WIRE_REPOINT)" ""; pass

touch "$WIRED_FILE"
repoint_mark apprise; repoint_mark radarr
: > "$CALLS"
wire_repoint_pending > "$T/out"
eq "roles in wire order, once each" "$(tr '\n' ' ' < "$CALLS")" "lazylibrarian prowlarr bazarr apprise authentik cleanuparr seerr audiobookshelf "; pass
eq "success clears the marker" "$(state_get WIRE_REPOINT)" ""; pass

repoint_mark apprise
: > "$CALLS"
set +e; FAIL_ROLES=cleanuparr wire_repoint_pending > "$T/out"; rc=$?; set -e
[[ $rc == 1 ]] || fail_ "a failed role must fail the step (rc=$rc)"; pass
eq "every role still attempted" "$(tr '\n' ' ' < "$CALLS")" "lazylibrarian bazarr apprise authentik cleanuparr seerr audiobookshelf "; pass
eq "failure keeps the marker for the next up" "$(state_get WIRE_REPOINT)" "apprise"; pass
grep -q 'wire cleanuparr reported failures' "$T/out" || fail_ "the failure must name the role: $(cat "$T/out")"; pass

wire_repoint_pending > /dev/null
eq "nothing pending: no-op" "$(state_get WIRE_REPOINT)" ""; pass

echo "OK repoint: $checks checks"
