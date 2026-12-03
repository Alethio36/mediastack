#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-doctor-apis.sh — doctor's checks that ask the apps, asked in as few
# calls and as little waiting as their verdicts allow (the test box, Dec 2026: the
# two below were ~18 s of a 63 s doctor):
#   * the arrs' health re-checks: every arr asked at once, then waited for
#     together — the wait is the slowest one's, not their sum; each list read
#     and reported as before; one that cannot re-check still has its list read
#   * authentik's cards: every rule read in one listing, not a call per card;
#     a card with no rule still named; the rules unreadable, said once
# Sources the real entrypoint (minus its last line, main "$@"); the apps' APIs
# are stubs.
#
#   scripts/test-doctor-apis.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

lib=$(mktemp .test-doctor-apis.XXXXXX)
T=$(mktemp -d)
trap 'rm -rf "$lib" "$T"' EXIT
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"
set +e +E; trap - ERR   # each check reads its own status

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

d_fail() { echo "DFAIL $1"; }
ok()     { echo "OK $*"; }
warn()   { echo "WARN $*"; }
info()   { echo "INFO $*"; }

# ---- the arrs: asked at once, waited for together ----
arr_instances() { echo radarr sonarr; }
svc_enabled()   { [[ "$1" == prowlarr ]]; }
svc_cname()     { echo "mediastack-$1"; }
c_state()       { echo running; }
arr_key()       { echo "key-$1"; }
arr_url()       { echo "http://$1"; }
arr_apiver()    { echo v3; }
sleep()         { echo sleep >> "$T/calls"; }
# how many polls each app's re-check takes to complete; NOSTART: it cannot be asked
declare -A POLLS=([radarr]=3 [sonarr]=2 [prowlarr]=4); NOSTART=""
api() { # api METHOD URL KEY [BODY]
    local app=${2#http://}; app=${app%%/*}
    echo "$1 $app ${2#*/api/v3/}" >> "$T/calls"
    case "$1 ${2#*/api/v3/}" in
        "POST command") [[ "$app" == "$NOSTART" ]] && return 1; echo "{\"id\":7}" ;;
        "GET command/7")
            local n; n=$(( $(grep -c "^GET $app command/7" "$T/calls") ))
            if (( n >= POLLS[$app] )); then echo '{"status":"completed"}'; else echo '{"status":"started"}'; fi ;;
        "GET health") [[ "$app" == sonarr ]] && echo '[{"type":"error","message":"No indexers","wikiUrl":"w"}]' || echo '[]' ;;
    esac
}
: > "$T/calls"
out=$(arr_doctor)
first_health=$(grep -n " health$" "$T/calls" | sed -n 1p | cut -d: -f1)
last_post=$(grep -n '^POST ' "$T/calls" | tail -1 | cut -d: -f1)
(( last_post < first_health )) || fail_ "every arr asked to re-check before any list is read: $(paste -sd'|' "$T/calls")"; pass
(( $(grep -c '^POST ' "$T/calls") == 3 )) || fail_ "each arr asked once"; pass
# together: the slowest takes 4 polls, so 3 waits — one after another it was 2+1+3
(( $(grep -c '^sleep$' "$T/calls") == 3 )) || fail_ "waited for together, the slowest one's polls only: $(grep -c '^sleep$' "$T/calls") waits"; pass
[[ "$out" == *"OK radarr: its health list is clear"* && "$out" == *"DFAIL sonarr: No indexers"* && "$out" == *"OK prowlarr: its health list is clear"* ]] \
    || fail_ "each list reported as before: $out"; pass
[[ "$out" != *"could not have it re-check"* ]] || fail_ "all re-checked: nothing said about it: $out"; pass

NOSTART=sonarr; : > "$T/calls"
out=$(arr_doctor)
[[ "$out" == *"INFO sonarr: could not have it re-check its health"* && "$out" == *"DFAIL sonarr: No indexers"* ]] \
    || fail_ "one that cannot be asked: said, its list still read: $out"; pass
(( $(grep -c '^GET sonarr command' "$T/calls") == 0 )) || fail_ "and never polled"; pass
NOSTART=""

ARR_HEALTH_WAIT=2; POLLS=([radarr]=9 [sonarr]=1 [prowlarr]=1); : > "$T/calls"
out=$(arr_doctor)
[[ "$out" == *"INFO radarr: could not have it re-check its health"* && "$out" != *"INFO sonarr: could not"* ]] \
    || fail_ "past the limit: that one said, the others not: $out"; pass
(( $(grep -c '^sleep$' "$T/calls") <= 2 )) || fail_ "the limit is for all of them together"; pass
grep -q '^GET radarr health' "$T/calls" || fail_ "past the limit, its list still read"; pass

# ---- authentik's cards: every rule in one listing ----
authentik_gated()     { echo sonarr radarr; }
authentik_household() { echo jellyfin; }
svc_label()           { [[ "$1 $2" == "jellyfin mediastack.auth.group" ]] && echo media; }
APPS='{"results":[{"slug":"mediastack-app-sonarr","pk":"a-son","provider":1},{"slug":"mediastack-app-radarr","pk":"a-rad","provider":2},{"slug":"mediastack-app-jellyfin","pk":"a-jf","provider":3},{"slug":"other","pk":"a-x","provider":null}]}'
BINDINGS='{"results":[{"target":"a-son","group":"g"},{"target":"a-jf","group":"g"}]}'
NOBIND=0
ak_api() { echo "GET1 $2" >> "$T/calls"; [[ "$2" == /outposts/* ]] && echo '{"results":[{"providers":[1,2,3]}]}'; }
ak_api_all() {
    echo "ALL $1" >> "$T/calls"
    case "$1" in
        /core/applications/*) echo "$APPS" ;;
        /policies/bindings/) (( NOBIND )) && { echo "403 forbidden"; return 1; }; echo "$BINDINGS" ;;
    esac
}
: > "$T/calls"
out=$(authentik_app_gates_doctor)
[[ "$out" == *"DFAIL authentik: cards with no rule: mediastack-app-radarr"* ]] || fail_ "a card with no rule named: $out"; pass
[[ "$(grep -c 'bindings' "$T/calls")" == 1 && "$(grep -c '^ALL /policies/bindings/$' "$T/calls")" == 1 ]] \
    || fail_ "every rule read in one listing, never a call per card: $(paste -sd'|' "$T/calls")"; pass
[[ "$out" == *"OK authentik: every gated app has a gate of its own"* ]] || fail_ "each on a gate of its own: said: $out"; pass
BINDINGS='{"results":[{"target":"a-son","group":"g"},{"target":"a-rad","group":"g"},{"target":"a-jf","group":"g"}]}'
out=$(authentik_app_gates_doctor)
[[ "$out" != *"cards with no rule"* ]] || fail_ "every card with a rule: nothing failed: $out"; pass
NOBIND=1
out=$(authentik_app_gates_doctor)
[[ "$out" == *"WARN authentik: its rules are unreadable"*"403 forbidden"* && "$out" != *"cards with no rule"* ]] \
    || fail_ "rules unreadable: said once, with authentik's answer, no card named on no evidence: $out"; pass

echo "OK doctor apis: $checks checks"
