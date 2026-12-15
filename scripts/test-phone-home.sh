#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-phone-home.sh — what the day-long census found asking the internet by
# itself, switched off where the app has a switch (docs/privacy.md):
#   * Seerr: its version check off once, read back, remembered; turned back
#     on in its UI, untouched; npm's own update check off in its compose file
#   * Dispatcharr: its official plugin catalogue off once, read back,
#     remembered; turned back on in its UI, untouched
#   * Navidrome: its login page's pictures not fetched — a background that
#     is not a path of its own (a path mounts the fetching handler) and not
#     empty (an empty value is its default, the handler again)
# Sources the real entrypoint (minus its last line, main "$@"); the apps'
# APIs are stubs.
#
#   scripts/test-phone-home.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR

ok() { echo "OK $*"; }; info() { echo ":: $*"; }; wfail() { WIRE_FAILS=$((WIRE_FAILS + 1)); echo "FAIL $*"; }
state_get() { cat "$T/state-$1" 2>/dev/null || true; }; state_set() { printf '%s\n' "$2" > "$T/state-$1"; }

# ---- Seerr: its version check ----
# its main settings in $T/main; KEEP=no: it answers 200 and keeps nothing
KEEP=yes
seerr_code() { echo 200; }
seerr_api() {
    echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /settings/main") cat "$T/main" ;;
        "POST /settings/main") echo "$4" > "$T/post"; [[ $KEEP == yes ]] && jq -c --argjson b "$4" '. * $b' "$T/main" > "$T/m2" && mv "$T/m2" "$T/main"; cat "$T/main" ;;
        *) return 1 ;;
    esac
}
vc() { # vc VERSIONCHECK [DONE] -> "fails=N|its POST|state"
    ( WIRE_FAILS=0; WIRE_DRY=${DRY:-0}; rm -f "$T/post" "$T/calls" "$T/state-SEERR_VERSIONCHECK_OFF"; [[ -z "${2:-}" ]] || echo 1 > "$T/state-SEERR_VERSIONCHECK_OFF"
      echo "{\"applicationTitle\":\"Film Club\",\"versionCheck\":$1,\"apiKey\":\"k\"}" > "$T/main"
      seerr_versioncheck_off jar > "$T/out" 2>&1
      echo "fails=$WIRE_FAILS|$(cat "$T/post" 2>/dev/null || echo none)|$(cat "$T/state-SEERR_VERSIONCHECK_OFF" 2>/dev/null || echo -)" )
}
[[ "$(vc true)" == 'fails=0|{"versionCheck":false}|1' ]] && [[ "$(jq -c '[.versionCheck, .applicationTitle]' "$T/main")" == '[false,"Film Club"]' ]] \
    || fail_ "seerr: on — off with only that key sent (it merges), read back, remembered: $(vc true)"; pass
[[ "$(vc true 1)" == 'fails=0|none|1' ]] && grep -q 'turned on in its UI — untouched' "$T/out" || fail_ "seerr: turned back on in its UI after ours: untouched: $(vc true 1)"; pass
[[ "$(vc false)" == 'fails=0|none|1' ]] || fail_ "seerr: already off: no write, remembered: $(vc false)"; pass
[[ "$(DRY=1 vc false)" == 'fails=0|none|-' ]] || fail_ "seerr: a dry run remembers nothing: $(DRY=1 vc false)"; pass
o=$(DRY=1 vc true); [[ "$o" == 'fails=0|none|-' ]] && grep -q 'would: seerr: stop its version check' "$T/out" || fail_ "seerr: a dry run says it, writes nothing: $o"; pass
KEEP=no; [[ "$(vc true)" == 'fails=1|{"versionCheck":false}|-' ]] && grep -q 'still checks for new versions' "$T/out" || fail_ "seerr: answered but not kept: a failure, nothing remembered: $(vc true)"; KEEP=yes; pass
grep -q 'seerr_versioncheck_off "$SEERR_JAR"' <(awk '/^seerr_wire_done\(\)/,/^}/' services/seerr/seerr.sh) || fail_ "wire seerr runs it, on a fresh Seerr and an initialised one"; pass
# its own sign-in (Seerr-only accounts, around the portal): off once, the same way (the restore drill, 7 Dec 2026)
ll() { # ll LOCALLOGIN [DONE] -> "fails=N|its POST|state"
    ( WIRE_FAILS=0; WIRE_DRY=${DRY:-0}; rm -f "$T/post" "$T/state-SEERR_LOCALLOGIN_OFF"; [[ -z "${2:-}" ]] || echo 1 > "$T/state-SEERR_LOCALLOGIN_OFF"
      echo "{\"applicationTitle\":\"Film Club\",\"localLogin\":$1,\"mediaServerLogin\":true}" > "$T/main"
      seerr_locallogin_off jar > "$T/out" 2>&1
      echo "fails=$WIRE_FAILS|$(cat "$T/post" 2>/dev/null || echo none)|$(cat "$T/state-SEERR_LOCALLOGIN_OFF" 2>/dev/null || echo -)" )
}
[[ "$(ll true)" == 'fails=0|{"localLogin":false}|1' ]] && [[ "$(jq -c '[.localLogin, .mediaServerLogin]' "$T/main")" == '[false,true]' ]] \
    || fail_ "seerr: its own sign-in off, only that key sent, Jellyfin's sign-in kept: $(ll true)"; pass
[[ "$(ll true 1)" == 'fails=0|none|1' ]] && grep -q 'turned on in its UI — untouched' "$T/out" || fail_ "seerr: its own sign-in turned back on in its UI: untouched: $(ll true 1)"; pass
[[ "$(ll false)" == 'fails=0|none|1' ]] || fail_ "seerr: its own sign-in already off: no write: $(ll false)"; pass
o=$(DRY=1 ll true); [[ "$o" == 'fails=0|none|-' ]] && grep -q 'would: seerr: turn off its own sign-in' "$T/out" || fail_ "seerr: a dry run says it, writes nothing: $o"; pass
KEEP=no; [[ "$(ll true)" == 'fails=1|{"localLogin":false}|-' ]] && grep -q 'still offers its own sign-in' "$T/out" || fail_ "seerr: answered but not kept: a failure: $(ll true)"; KEEP=yes; pass
grep -q 'seerr_locallogin_off "$SEERR_JAR"' <(awk '/^seerr_wire_done\(\)/,/^}/' services/seerr/seerr.sh) || fail_ "wire seerr turns its own sign-in off"; pass
grep -qx '      - NPM_CONFIG_UPDATE_NOTIFIER=false' services/seerr/compose.yml || fail_ "seerr: npm's update check off (its image starts with npm start)"; pass

# ---- Dispatcharr: its plugin catalogue ----
dsp_api() {
    echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /api/plugins/repos/") cat "$T/repos" ;;
        "PUT /api/plugins/repos/"*) echo "$2 $4" > "$T/put"; local id=${2#/api/plugins/repos/}; id=${id%/}
            [[ $KEEP == yes ]] && jq -c --argjson i "$id" --argjson b "$4" 'map(if .id == $i then . * $b else . end)' "$T/repos" > "$T/r2" && mv "$T/r2" "$T/repos"
            jq -c --argjson i "$id" '.[] | select(.id == $i)' "$T/repos" ;;
        *) return 1 ;;
    esac
}
pr() { # pr ENABLED [DONE] -> "fails=N|its PUT|state"
    ( WIRE_FAILS=0; WIRE_DRY=${DRY:-0}; rm -f "$T/put" "$T/state-DSP_PLUGIN_REPO_OFF"; [[ -z "${2:-}" ]] || echo 1 > "$T/state-DSP_PLUGIN_REPO_OFF"
      echo "[{\"id\":4,\"name\":\"mine\",\"is_official\":false,\"enabled\":true},{\"id\":1,\"name\":\"Dispatcharr Plugins\",\"is_official\":true,\"enabled\":$1}]" > "$T/repos"
      dsp_plugin_repo_off tok > "$T/out" 2>&1
      echo "fails=$WIRE_FAILS|$(cat "$T/put" 2>/dev/null || echo none)|$(cat "$T/state-DSP_PLUGIN_REPO_OFF" 2>/dev/null || echo -)" )
}
[[ "$(pr true)" == 'fails=0|/api/plugins/repos/1/ {"enabled":false}|1' ]] && [[ "$(jq -c 'map(.enabled)' "$T/repos")" == '[true,false]' ]] \
    || fail_ "dispatcharr: the official catalogue off (one of yours untouched), read back, remembered: $(pr true) $(cat "$T/repos")"; pass
[[ "$(pr true 1)" == 'fails=0|none|1' ]] && grep -q 'turned on in its UI — untouched' "$T/out" || fail_ "dispatcharr: turned back on in its UI after ours: untouched: $(pr true 1)"; pass
[[ "$(pr false)" == 'fails=0|none|1' ]] || fail_ "dispatcharr: already off: no write, remembered: $(pr false)"; pass
o=$(DRY=1 pr true); [[ "$o" == 'fails=0|none|-' ]] && grep -q 'would: dispatcharr: stop fetching its plugin catalogue' "$T/out" || fail_ "dispatcharr: a dry run says it, writes nothing: $o"; pass
KEEP=no; [[ "$(pr true)" == 'fails=1|/api/plugins/repos/1/ {"enabled":false}|-' ]] && grep -q 'still fetches its plugin catalogue' "$T/out" || fail_ "dispatcharr: answered but not kept: a failure: $(pr true)"; KEEP=yes; pass
o=$( WIRE_FAILS=0; echo '[{"id":4,"is_official":false,"enabled":true}]' > "$T/repos"; dsp_plugin_repo_off tok 2>&1; echo "fails=$WIRE_FAILS" )
[[ "$o" == *"no official plugin repository"*"fails=1" ]] || fail_ "dispatcharr: no official repository in its list: a failure, nothing guessed: $o"; pass
grep -q 'dsp_plugin_repo_off "$tok"' <(awk '/^dispatcharr_wire\(\)/,/^}/' services/dispatcharr/dispatcharr.sh) || fail_ "wire dispatcharr runs it"; pass

# ---- Navidrome: its login page's pictures ----
bg=$(sed -n 's/^      - ND_UILOGINBACKGROUNDURL=//p' services/navidrome/compose.yml)
[[ -n "$bg" && "$bg" != /* && "$bg" == data:image/* ]] \
    || fail_ "navidrome: its login background set, not a path (a path mounts the handler that fetches www.navidrome.org), not empty (its default again): '${bg:-none}'"; pass
[[ "$bg" != *[[:space:]\(\)\"\']* ]] || fail_ "navidrome: the background goes into CSS url() unquoted: no space, bracket or quote"; pass

echo "OK phone-home: $checks checks"
