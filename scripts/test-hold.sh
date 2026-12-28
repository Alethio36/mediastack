#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-hold.sh — a service held at a version (restore, rollback, update --to)
# and released (unhold). The checklist on the test box (Dec 2026): restore --all
# held ~30 services one line each, the release verb was still 'unpin' while
# everything else said held, its message said "floating tags" (every image is
# pinned to a digest), one at a time was the only way back, and the status
# column slid because its colour codes counted as width.
#   * a hold records when (the key line's comment) — still a valid compose
#     override; held again: from then
#   * the last line of a run that held names what and how to release it:
#     one by name, several with 'unhold all'; nothing held, nothing said
#   * unhold <svc>: the shard whole, "back to the version the stack ships";
#     unhold all: each shard once; one refused (authentik) does not stop the
#     rest, the run fails after them naming what is still held
#   * doctor: each held service with its age; HOLD_DAYS_ASK days or more, or
#     no date recorded, asks whether it is still meant; nothing held: OK
#   * status: HELD column padded before it is coloured (the columns line up)
#   * 'unpin' stops and names 'unhold' (scripts/fixtures/dispatch.*)
#   * Kavita's version is its own (its boot line), not its image's Ubuntu label
#
#   scripts/test-hold.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

T=$(mktemp -d); lib=$(mktemp .test-hold.XXXXXX)
trap 'rm -rf "$T" "$lib"' EXIT
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"
# shellcheck source=scripts/testlib.sh
source scripts/testlib.sh

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }
render() { :; }; load_env() { :; }; repo_owned() { :; }
ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }; fail() { echo "FAIL $*"; }
sudo() { "$@"; }
RENDERED_JSON='{"services":{
  "authentik":        {"labels":{"mediastack.managed":"true"}},
  "authentik-worker": {"labels":{"mediastack.shard":"authentik"}},
  "radarr":           {"labels":{"mediastack.managed":"true"}},
  "sonarr":           {"labels":{"mediastack.managed":"true"}}}}'
LOCAL_DIR=$T/local; PINS_FILE=$LOCAL_DIR/pins.yml
authentik_release_check() { return 0; }

# ---- a hold records when; the file stays a compose override ----
HELD_NOW=()
pin_service radarr r@sha256:aa > "$T/o"; pin_service authentik-worker a:1 >> "$T/o"; pin_service authentik a:1 >> "$T/o"
grep -qE '^  radarr: # held since [0-9]+$' "$PINS_FILE" && [[ "$(held_since radarr)" =~ ^[0-9]+$ ]] || fail_ "the key line says when: $(cat "$PINS_FILE")"; pass
python3 -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); assert d["services"]["radarr"] == {"image": "r@sha256:aa"}, d' "$PINS_FILE" \
    || fail_ "still a compose override: services.<svc>.image and nothing else"; pass
[[ "${HELD_NOW[*]}" == "radarr authentik" ]] || fail_ "recorded by the name that releases it, once each: ${HELD_NOW[*]}"; pass
grep -q 'OK radarr held at r@sha256:aa' "$T/o" && ! grep -qi 'pinned\|unpin' "$T/o" || fail_ "each said as held: $(cat "$T/o")"; pass
sed -i 's/^  radarr: # held since .*/  radarr: # held since 1000/' "$PINS_FILE"
pin_service radarr r@sha256:bb >/dev/null
[[ "$(held_since radarr)" != 1000 && "$(grep -c '^  radarr:' "$PINS_FILE")" == 1 ]] && grep -q 'image: r@sha256:bb' "$PINS_FILE" \
    || fail_ "held again: from now, one entry, the new image: $(cat "$PINS_FILE")"; pass
[[ "$(held_list | paste -sd' ' -)" == "authentik authentik-worker radarr" ]] || fail_ "held_list: the keys: $(held_list)"; pass

# ---- the last line ----
HELD_NOW=(); [[ -z "$(held_warn)" ]] || fail_ "nothing held this run: nothing said"; pass
HELD_NOW=(radarr); [[ "$(held_warn)" == "WARN radarr is now held at that version: updates skip it until released — ./mediastack.sh unhold radarr" ]] || fail_ "one: by name: $(held_warn)"; pass
HELD_NOW=(radarr authentik sonarr); [[ "$(held_warn)" == "WARN 3 services are now held at those versions (radarr authentik sonarr): updates skip them until released — ./mediastack.sh unhold all (or one: unhold <svc>)" ]] \
    || fail_ "several: all, every one named: $(held_warn)"; pass
grep -q 'held_warn   # the last line' <(awk '/^cmd_restore\(\)/,/^}/' lib/backup.sh | tail -n 3) || fail_ "restore's last line is held_warn"; pass
grep -q 'held_warn' <(awk '/^cmd_update\(\)/,/^}/' lib/backup.sh) || fail_ "update (--to, an app not ready) ends with held_warn"; pass

# ---- unhold ----
cp "$PINS_FILE" "$T/three"
as_run cmd_unhold sonarr; [[ $RC == 0 && "$OUT" == "OK sonarr is not held." ]] || fail_ "not held: said (rc=$RC): $OUT"; pass
as_run cmd_unhold nosuch; [[ $RC != 0 && "$OUT" == *"No service 'nosuch'. Held now: authentik authentik-worker radarr"* ]] || fail_ "unknown: refused, the held named: $OUT"; pass
as_run cmd_unhold radarr
[[ $RC == 0 && "$OUT" == "OK Released radarr — back to the version the stack ships. The next 'update' applies it." ]] && ! grep -q radarr "$PINS_FILE" \
    || fail_ "one released, the wording true (no floating tags): $OUT"; pass
cp "$T/three" "$PINS_FILE"
as_run cmd_unhold all
[[ $RC == 0 && ! -e "$PINS_FILE" && "$(grep -c '^OK Released' <<<"$OUT")" == 2 && "$OUT" == *"Released authentik authentik-worker"* && "$OUT" != *"not held"* ]] \
    || fail_ "all: each shard once, the file gone (rc=$RC): $OUT"; pass
as_run cmd_unhold all; [[ $RC == 0 && "$OUT" == "OK Nothing is held." ]] || fail_ "all, nothing held: said: $OUT"; pass
cp "$T/three" "$PINS_FILE"; authentik_release_check() { return 1; }
as_run cmd_unhold all
[[ $RC != 0 && "$OUT" == *"FAIL authentik stays held"* && "$OUT" == *"Released radarr"* && "$OUT" == *"list held"* ]] \
    && grep -q '^  authentik:' "$PINS_FILE" && ! grep -q '^  radarr:' "$PINS_FILE" \
    || fail_ "one refused: the rest released, the run fails naming where to look (rc=$RC): $OUT / $(cat "$PINS_FILE")"; pass
authentik_release_check() { return 0; }

# ---- doctor ----
hr() { :; }; HOLD_DAYS_ASK=14
now=$(date +%s)
printf 'services:\n  radarr: # held since %s\n    image: r\n  sonarr: # held since %s\n    image: s\n  authentik:\n    image: a\n  authentik-worker: # held since %s\n    image: a\n' \
    "$((now - 3 * 86400))" "$((now - 20 * 86400))" "$now" > "$PINS_FILE"
out=$(_doctor_held)
grep -qx ':: radarr held for 3 day(s) — updates skip it until: ./mediastack.sh unhold radarr' <<<"$out" || fail_ "doctor: a recent hold said, not asked: $out"; pass
grep -qx 'WARN sonarr has been held for 20 days — updates skip it. Still meant? Release: ./mediastack.sh unhold sonarr' <<<"$out" || fail_ "doctor: a long hold asked about: $out"; pass
[[ "$(grep -c authentik <<<"$out")" == 1 ]] && grep -q 'WARN authentik is held, since when is not recorded' <<<"$out" || fail_ "doctor: a shard once, by its primary; no date: asked: $out"; pass
grep -q 'held' <<<"${DOCTOR_SECTIONS[*]}" || fail_ "doctor runs it"; pass
rm -f "$PINS_FILE"; [[ "$(_doctor_held)" == "OK nothing held: every service follows the version the stack ships" ]] || fail_ "doctor: nothing held: OK"; pass

# ---- status: the HELD column lines up with colour on ----
C_YLW=$'\e[33m'; C_RST=$'\e[0m'
printf 'services:\n  radarr: # held since 1\n    image: r\n' > "$PINS_FILE"
svc_enabled_managed() { printf 'radarr\nsonarr\n'; }; c_inspect_all() { :; }; vpn_base_json() { echo '{"services":{}}'; }
svc_cname() { echo "mediastack-$1"; }; svc_label() { :; }; svc_port() { echo 1; }; svc_url() { echo "https://$1.example"; }
c_state() { echo running; }; shard_health() { echo healthy; }; c_version() { echo 1.0; }; c_uptime() { echo 2h; }
svc_disabled_managed() { :; }; latest_restore_point() { echo 20261228-080214; }; env_get() { echo "$T"; }
cmd_status | sed 's/\x1b\[[0-9;]*m//g' > "$T/st"
[[ "$(awk '/^radarr /{print index($0, "2h")}' "$T/st")" == "$(awk '/^sonarr /{print index($0, "2h")}' "$T/st")" ]] \
    || fail_ "status: the column after HELD starts at the same place, held or not: $(cat "$T/st")"; pass
grep -q ' HELD ' "$T/st" && ! grep -q PINNED "$T/st" && grep -q 'HELD: kept at its version by restore, rollback or update --to' "$T/st" \
    || fail_ "status: HELD, and its footnote: $(cat "$T/st")"; pass

# ---- Kavita's own version ----
# shellcheck source=services/kavita/kavita.sh
source services/kavita/kavita.sh
c_get() { echo 2026-12-28T16:28:30.123456789Z; }
sudo() { [[ "$1 $2" == "docker logs" ]] && printf '%s\n' "[Kavita] [2026-12-28 16:28:35] [Information] Kavita.Server.Startup Kavita - v0.9.2.0, boot 7f3a" "Kavita - v9.9.9.9, boot later" && echo "$*" > "$T/logs-args"; }
[[ "$(svc_version kavita mediastack-kavita)" == 0.9.2.0 ]] || fail_ "kavita: its boot line's version: $(svc_version kavita mediastack-kavita)"; pass
t=$(date -d 2026-12-28T16:28:30Z +%s); [[ "$(cat "$T/logs-args")" == "docker logs --since $t --until $((t + 300)) mediastack-kavita" ]] || fail_ "only its first 5 minutes read: $(cat "$T/logs-args")"; pass
sudo() { :; }; [[ -z "$(svc_version kavita mediastack-kavita)" ]] || fail_ "kavita, no boot line: nothing, not Ubuntu's 24.04"; pass
[[ "$(svc_version radarr mediastack-radarr)" == 1.0 ]] || fail_ "a service without its own reader: its image's label"; pass

echo "OK test-hold: $checks checks"
