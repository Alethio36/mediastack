#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-wire-late.sh — a call that got no answer (lib/wire.sh, MVP step 3):
#   * every API helper marks a timeout (curl 28) and only a timeout; its
#     message says wire reads it back
#   * the failure that follows such a call is noted as unanswered; one that
#     follows none is not; a timeout is cleared at each turn's start
#   * when the run ends, each role with one is read back with its own
#     `wire <role> --verify`: nothing missing -> its unanswered failures are
#     taken back (others stay); drift -> they stand, what is missing shown;
#     a role that writes blind cannot be read back and its stand
#   * wire takes one app: a second is refused, naming both — never dropped
# Sources the real entrypoint (minus its last line, main "$@"); curl and the
# read-back's `mediastack.sh` are stubs.
#
#   scripts/test-wire-late.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR
# shellcheck source=scripts/testlib.sh
source scripts/testlib.sh   # as_run: the code under test as a run runs it

fresh() { WIRE_FAILS=0; WIRE_FAIL_LIST=(); WIRE_FAIL_UNANSWERED=(); WIRE_UNANSWERED_F=$T/unanswered; : > "$WIRE_UNANSWERED_F"; }

# ---- the helpers mark a timeout, and only a timeout ----
fresh
scurl() { return "${CURL_RC:-28}"; }
out=$(api PUT http://x/thing k '{}'); rc=$?
(( rc == 1 )) && [[ "$out" == "no answer within 20s — the change may still have been made: wire reads it back at the end" && -s "$WIRE_UNANSWERED_F" ]] \
    || fail_ "a write that timed out: failed, said, marked ($rc): $out"; pass
fresh; out=$(CURL_RC=7 api PUT http://x/thing k '{}')
[[ ! -s "$WIRE_UNANSWERED_F" ]] || fail_ "a refused connection is not a timeout"; pass
unset -f scurl
for h in api ak_api jf_api seerr_api nd_api abs_api kav_api qb_api cup_api deluge_rpc transmission_rpc; do
    grep -q 'api_timed_out' <(declare -f "$h") || fail_ "$h does not mark a call that got no answer"
done; pass

# ---- the failure that follows ----
fresh; WIRE_STEP=jellyfin
echo x >> "$WIRE_UNANSWERED_F"; wfail "jellyfin: setting X — no answer" >/dev/null
wfail "jellyfin: setting Y refused" >/dev/null
[[ "${WIRE_FAIL_UNANSWERED[*]}" == 0 && $WIRE_FAILS == 2 ]] || fail_ "only the failure after the timeout is unanswered: ${WIRE_FAIL_UNANSWERED[*]}"; pass
body=$(awk '/^wire_turn\(\)/,/^}/' lib/wire.sh)   # the source: declare -f drops comments
grep -qF ': > "$WIRE_UNANSWERED_F"   # a timeout belongs to the turn it happened in' <<<"$body" || fail_ "cleared at each turn's start"; pass
[[ "$(awk '/^cmd_wire\(\)/,/^}/' lib/wire.sh | sed -n '/WIRE_STEP=apply; wire_apply_settings/,/wire_fail_summary/p')" == *wire_recheck* ]] || fail_ "read back before the summary"; pass

# ---- a read that got no answer: a failure of its own, nothing written, the run goes on ----
# (found live 13 Nov: arr_instance_name fed the timeout's text to jq, which ended wire)
fresh; WIRE_STEP=arr; WIRE_DRY=0
calls=$T/calls; : > "$calls"
api() { echo "$1 $2" >> "$calls"; [[ "$1" == GET ]] && { api_timed_out 28; echo "no answer within 0.001s"; return 1; }; return 0; }
jf_api() { echo "$1 $2" >> "$calls"; [[ "$1" == GET ]] && { api_timed_out 28; printf 000 > "$JF_CODE_F"; echo "no answer"; return 1; }; return 0; }
arr_key() { echo key; }; arr_url() { echo http://radarr; }; arr_apiver() { echo v3; }; gate_trusted() { return 0; }
env_get() { case "$1" in ARR_USER) echo admin ;; ARR_PASSWORD) echo pw ;; JELLYFIN_SERVER_NAME) echo Jellyfin ;; *) echo "" ;; esac; }
for step in "arr_instance_name radarr" "arr_login radarr" "arr_forms_login radarr" "jf_server_name tok"; do
    n=$WIRE_FAILS
    out=$( set -e; $step 2>&1; echo "went on" ) || fail_ "$step ended the run: $out"
    [[ "$out" == *"went on"* && "$out" == *"could not read"* ]] || fail_ "$step: says it could not read: $out"
done; pass
jf_server_name tok > /dev/null 2>&1   # in this shell (the loop above ran each in a subshell), so it counts
! grep -qE '^(PUT|POST) ' "$calls" || fail_ "nothing written from a read that failed: $(grep -E '^(PUT|POST) ' "$calls")"; pass
for step in "arr_instance_name radarr" "arr_login radarr" "arr_forms_login radarr"; do $step >/dev/null 2>&1; done
(( ${#WIRE_FAIL_UNANSWERED[@]} == WIRE_FAILS && WIRE_FAILS == 4 )) || fail_ "each such failure is noted as unanswered, for the read-back (${#WIRE_FAIL_UNANSWERED[@]} of $WIRE_FAILS)"; pass
unset -f api jf_api arr_key arr_url arr_apiver gate_trusted env_get
# shellcheck disable=SC1090
source "$lib"; set +e +E; trap - ERR

# ---- the read-back ----
mkdir -p "$T/repo/lib"; WIRE_LATE_WAIT=0
cp lib/relations.tsv "$T/repo/lib/"   # the wire.tsv files: wire_is_blind (seerr's blind line) and the section names read the folders
for f in services/*/wire.tsv; do mkdir -p "$T/repo/${f%/wire.tsv}"; cp "$f" "$T/repo/$f"; done
SCRIPT_DIR=$T/repo
cat > "$T/repo/mediastack.sh" <<'S'
#!/usr/bin/env bash
# stand-in for `wire <role> --verify`: authentik and arr read back clean, jellyfin still differs
[[ "$1 $3" == "wire --verify" ]] || { echo "called as: $*"; exit 9; }
case "$2" in authentik|arr) echo "OK wire --verify: no drift"; exit 0 ;;
             jellyfin) echo "  would: jellyfin: set Known proxies"; echo "FAIL wire --verify: 1 drift item(s)"; exit 1 ;; esac
exit 9
S
chmod +x "$T/repo/mediastack.sh"
fresh
WIRE_STEP=authentik; echo x > "$WIRE_UNANSWERED_F"; wfail "the gate — no answer" >/dev/null
WIRE_STEP=authentik; wfail "a card refused" >/dev/null
WIRE_STEP=jellyfin;  echo x > "$WIRE_UNANSWERED_F"; wfail "proxies — no answer" >/dev/null
WIRE_STEP=arr;       echo x > "$WIRE_UNANSWERED_F"; wfail "radarr root folder — no answer" >/dev/null
WIRE_STEP=seerr;     echo x > "$WIRE_UNANSWERED_F"; wfail "settings — no answer" >/dev/null
WIRE_STEP=""
as_run eval 'wire_recheck; echo "FAILS=$WIRE_FAILS"; printf "LIST=%s\n" "${WIRE_FAIL_LIST[@]}"'; out=$OUT
[[ "$out" == *"authentik: read back — everything is in place, so the 1 failure(s) from calls that got no answer are taken back"* \
   && "$out" == *"arr: read back — everything is in place"* ]] || fail_ "clean roles: their unanswered failures taken back: $out"; pass
[[ "$out" == *"jellyfin: read back — not everything is in place"*"would: jellyfin: set Known proxies"* ]] || fail_ "drift: the failure stands, what is missing shown: $out"; pass
[[ "$out" == *"seerr: it writes blind, so it cannot be read back"* ]] || fail_ "a blind role cannot be read back"; pass
[[ "$out" == *"FAILS=3"* && "$out" == *"LIST=authentik: a card refused"* && "$out" == *"LIST=jellyfin: proxies — no answer"* \
   && "$out" == *"LIST=seerr: settings — no answer"* && "$out" != *"LIST=arr:"* && "$out" != *"LIST=authentik: the gate"* ]] \
    || fail_ "what stands: the other failure of a clean role, the drift, the blind one: $out"; pass
fresh; as_run wire_recheck; out=$OUT; [[ -z "$out" ]] || fail_ "nothing got no answer: no read-back, no wait: $out"; pass
# a message that starts with its step (as the summary prints it, once) still
# reads back that step and only it — the summary's trim once reached the list,
# and the read-back ran `wire refused`, `wire the`, … (found live, Nov 2026)
fresh; WIRE_STEP=authentik; echo x > "$WIRE_UNANSWERED_F"; wfail "authentik refused the sign-in title" >/dev/null; WIRE_STEP=""
[[ "$(wire_unanswered_roles)" == authentik ]] || fail_ "its step is read back, not the message's words: $(wire_unanswered_roles | paste -sd' ')"; pass
[[ "$(wire_fail_summary)" == "  - authentik refused the sign-in title" ]] || fail_ "the summary still names it once: $(wire_fail_summary)"; pass
as_run eval 'wire_recheck; echo "FAILS=$WIRE_FAILS"'; [[ "$OUT" == *"authentik: read back — everything is in place"* && "$OUT" == *FAILS=0* && "$OUT" != *"called as"* ]] \
    || fail_ "read back as authentik, and taken back: $OUT"; pass

# ---- one app at a time: a second one is refused, never dropped (found live, 17 Nov 2026) ----
wargs() { ( load_env() { :; }; render() { :; }; maint_lock() { :; }; navidrome_wire() { echo RAN-navidrome; if [[ -n "${PEND:-}" ]]; then w_pends "$PEND"; fi; }
            WIRED_FILE=$T/wired; state_get() { echo yes; }; compose_pending() { :; }; wire_apply_settings() { :; }; wire_recheck() { :; }
            WIRE_DRY=0 WIRE_VERIFY=0 cmd_wire "$@" ) 2>&1; }
out=$(wargs kavita navidrome); [[ "$out" == *"wire takes one app at a time — 'kavita' and 'navidrome' were both given"* && "$out" != *RAN-* ]] \
    || fail_ "two apps: refused, naming both, nothing run: $out"; pass
out=$(wargs all navidrome); [[ "$out" == *"'all' and 'navidrome' were both given"* && "$out" != *RAN-* ]] || fail_ "all and an app: refused: $out"; pass
out=$(wargs navidrome); [[ "$out" == *RAN-navidrome* ]] || fail_ "one app: runs it: $out"; pass

# ---- a dry run's closing note on pending previews: only when one pended (seen live: always printed) ----
out=$(wargs navidrome --dry-run); [[ "$out" == *"dry-run complete"* && "$out" != *"pending"* ]] || fail_ "nothing pended: no note: $out"; pass
out=$(PEND="navidrome's previews pend on its login" wargs navidrome --dry-run)
[[ "$out" == *"note: the previews marked as pending above resolve mid-run"* ]] || fail_ "a preview pended: the note follows: $out"; pass

echo "OK wire-late: $checks checks"
