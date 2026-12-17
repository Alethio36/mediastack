#!/usr/bin/env bash
# test-timers.sh — the stack's timers stay the code's: an installed unit keeps
# the command of the version that wrote it, so upgrade rewrites the ones this
# version writes differently and doctor warns about one left behind. Found by
# the matrix (17 Dec 2026): the manifest's timer ran the person's `manifest`,
# whose 2-minute wait made a busy night a failure; the fix (manifest
# --scheduled) reaches an install only by a rewritten unit. A throwaway
# systemd folder; systemctl and the schedule check are stand-ins.
#
#   scripts/test-timers.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

SYSTEMD_DIR=$T/systemd; mkdir -p "$SYSTEMD_DIR"
ENV_FILE=$T/.env
printf 'TZ=Etc/UTC\nUPDATE_SCHEDULE=*-*-* 04:00\nBACKUP_SCHEDULE=\nMANIFEST_SCHEDULE=*-*-* 03:30\nCHECKSUM_SCHEDULE=*-*-* 02:00\nDOCTOR_SCHEDULE=*-*-* 06:00\n' > "$ENV_FILE"
load_env() { :; }
systemd-analyze() { [[ "$1" == calendar && "$2" != *bogus* ]]; }
WRITES=$T/writes; : > "$WRITES"
timer_write() { echo "$1|$3|$4" >> "$WRITES"; timer_service_render "$2" "$3" > "$SYSTEMD_DIR/$1.service"; timer_timer_render "$2" "$4" > "$SYSTEMD_DIR/$1.timer"; }
install_as() { # install_as UNIT VERB — a unit as some version wrote it
    local t unit desc var
    for t in "${STACK_TIMERS[@]}"; do IFS="|" read -r unit desc _ var _ <<<"$t"; [[ "$unit" == "$1" ]] && break; done
    timer_service_render "$desc" "$2" > "$SYSTEMD_DIR/$1.service"
    timer_timer_render "$desc" "$(timer_sched "$var")" > "$SYSTEMD_DIR/$1.timer"
}

# the manifest's timer runs the scheduled form; the other four as before
grep -qF '"mediastack-manifest|Mediastack media manifest|manifest --scheduled|MANIFEST_SCHEDULE|' lib/backup.sh \
    || fail_ "the manifest timer runs manifest --scheduled"; pass

# timer_sched: .env's TZ added; off, a zone named, not a calendar — each its own answer
[[ "$(timer_sched UPDATE_SCHEDULE)" == "*-*-* 04:00 Etc/UTC" ]] || fail_ "a schedule gets .env's TZ: $(timer_sched UPDATE_SCHEDULE)"; pass
rc=0; timer_sched BACKUP_SCHEDULE >/dev/null || rc=$?; [[ $rc == 1 ]] || fail_ "an empty schedule is off (rc 1): $rc"; pass
cp "$ENV_FILE" "$T/env.keep"   # env_set writes the file: each edit below is put back
env_set UPDATE_SCHEDULE "bogus"; rc=0; timer_sched UPDATE_SCHEDULE >/dev/null || rc=$?; cp "$T/env.keep" "$ENV_FILE"
[[ $rc == 3 ]] || fail_ "not a calendar: rc 3 ($rc)"; pass

# timer_stale: what this version writes is current; an older command, or another time, is stale
install_as mediastack-update "update --auto"
timer_stale mediastack-update "Mediastack update pipeline" "update --auto" "$(timer_sched UPDATE_SCHEDULE)" && fail_ "a unit as this version writes it is current"; pass
install_as mediastack-manifest "manifest"
timer_stale mediastack-manifest "Mediastack media manifest" "manifest --scheduled" "$(timer_sched MANIFEST_SCHEDULE)" || fail_ "the old manifest command is stale"; pass
env_set UPDATE_SCHEDULE "*-*-* 05:00"; rc=0
timer_stale mediastack-update "Mediastack update pipeline" "update --auto" "$(timer_sched UPDATE_SCHEDULE)" || rc=$?; cp "$T/env.keep" "$ENV_FILE"
[[ $rc == 0 ]] || fail_ "a schedule edited in .env without apply-timer is stale too"; pass

# doctor names the stale one, and only it
out=$(_doctor_timers_current 2>&1)
[[ "$out" == *"Media manifest"* && "$out" != *"Automatic updates"* && "$out" == *apply-timer* ]] || fail_ "doctor names the timer an older version wrote: $out"; pass

# upgrade: the stale one rewritten, a current one and one never installed left alone
: > "$WRITES"; out=$(timers_refresh 2>&1)
[[ "$(cat "$WRITES")" == "mediastack-manifest|manifest --scheduled|*-*-* 03:30 Etc/UTC" ]] \
    || fail_ "upgrade rewrites only the stale installed timer: $(paste -sd' ' "$WRITES")"; pass
[[ "$out" == *"Media manifest timer rewritten"* ]] || fail_ "and says so: $out"; pass
[[ ! -e "$SYSTEMD_DIR/mediastack-doctor.service" ]] || fail_ "a timer never installed is apply-timer's to install, not upgrade's"; pass
[[ -z "$(_doctor_timers_current 2>&1)" ]] || fail_ "after the rewrite doctor has nothing to say"; pass
: > "$WRITES"; timers_refresh >/dev/null; [[ ! -s "$WRITES" ]] || fail_ "a second upgrade rewrites nothing"; pass

# upgrade_finish refreshes them, after the overlay and provision
grep -qE '^    timers_refresh' <(awk '/^upgrade_finish\(\)/,/^}/' lib/lifecycle.sh) \
    && [[ "$(awk '/^upgrade_finish\(\)/,/^}/' lib/lifecycle.sh | grep -nE '^    (provision|timers_refresh)' | cut -d: -f1 | paste -sd' ')" =~ ^[0-9]+\ [0-9]+$ ]] \
    || fail_ "upgrade_finish calls timers_refresh, after provision"; pass

echo "OK timers: $checks checks"
