#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# scripts/test-update.sh — `update`, run for real with what it calls stubbed:
# the order of its steps, which the split into update_* steps (Nov 2026) kept:
#   * --dry-run: the targets and what each would pull, nothing taken or pulled
#   * a full update: the lock, the household warned, a full restore point,
#     pulled and applied, the health gate, the household told it is back,
#     the wiring verified, trash-sync, then ops' summary
#   * one service: a scoped pre-update point instead of the full one
#   * an unhealthy service: ops told how to roll back, the run fails, nothing after
#   * a pinned or switched-off service is left out; nothing left: "Nothing to update"
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

step() { echo "$*" >> "$T/steps"; }
# the world around update
ENV_FILE=$T/env; PINS_FILE=$T/pins.yml; WIRED_FILE=$T/wired; : > "$ENV_FILE"; : > "$PINS_FILE"; touch "$WIRED_FILE"
load_env() { :; }; require_mounts() { :; }; render() { :; }
hr() { :; }; info() { :; }; ok() { step "ok $*"; }; fail() { step "fail $*"; }
maint_lock() { step "lock $1"; }; script_behind_tell_ops() { step tell-ops; }; leak_gate_refuse() { step gate; }
defer_while_streaming() { step defer; }
svc_enabled_managed() { printf '%s\n' jellyfin sonarr radarr; }; svc_enabled() { [[ " jellyfin sonarr radarr " == *" $1 "* ]]; }
svc_exists() { svc_enabled "$1"; }; svc_shard() { printf '%s\n' "$@"; }
env_get() { case "$1" in RADARR_UPDATE) echo "${RADARR_UPDATE:-}" ;; NOTIFY_GRACE) echo 0 ;; esac; }
svc_cname() { echo "c-$1"; }; svc_image() { echo "img/$1:latest"; }; svc_digest() { cat "$T/digest-$1" 2>/dev/null || echo old; }
c_version() { cat "$T/version-$1" 2>/dev/null || echo 1.0; }
notifies_users() { [[ "$1" == jellyfin ]]; }; jellyfin_sessions_active() { return 1; }
notify_interruption() { step "household: $1"; }; notify() { step "notify $1: $2"; }
preupdate_backup() { step "point scoped $1"; }; backup_take() { step "point full $1"; }
pin_shard_to() { step "pin $1 $2"; }; authentik_release_check() { :; }; image_store_init() { :; }
DC() { step "DC $*"; [[ "$1" != pull ]] || for s in "${@:2}"; do echo 2.0 > "$T/version-$s"; echo new > "$T/digest-$s"; done; }
vpn_provider_ready() { :; }; update_apply() { step "apply $*"; UPDATE_GCHG=0; UPDATE_GUARDED=1; }
sudo() { :; }; vpn_reattach_guard() { step reattach; }
wait_verdict() { if [[ -n "${BAD:-}" ]]; then VERDICT_BAD=$BAD; VERDICT_WHY[$BAD]="unhealthy"; return 1; fi; }
prowlarr_indexers_retest() { step retest; }; update_probes_failed() { :; }
authentik_release_record() { :; }; update_verify_wiring() { step verify; }
update_trash_sync() { step trash-sync; UPDATE_SYNC="done"; }; update_summary() { step "summary $*"; }
system_update_step() { step host; }; system_reboot_last() { step reboot; }   # lib/system.sh: a full update only
run() { rm -f "$T"/steps "$T"/version-* "$T"/digest-*; ( cmd_update "$@" ) > "$T/out" 2>&1; echo "rc=$?" >> "$T/steps"; paste -sd'|' "$T/steps"; }

c_inspect_all() { :; }
[[ "$(run --dry-run)" == "rc=0" ]] && grep -F "jellyfin: would pull img/jellyfin:latest (now 1.0)" "$T/out" >/dev/null \
    || fail_ "--dry-run: each target and what it would pull, nothing taken: $(run --dry-run) $(cat "$T/out")"; pass
# one running the build the stack names: counted, not listed (the checklist, Dec 2026: every line "would pull", none would change)
( svc_image() { echo "img/$1:1@sha256:aaa"; }; IMAGE_STORE=containerd
  c_get() { [[ "$2" == .Image ]] && case "$1" in c-radarr) echo sha256:bbb ;; *) echo sha256:aaa ;; esac; }
  ok() { echo "OK $*"; }; info() { echo ":: $*"; }; hr() { :; }; targets=(jellyfin sonarr radarr); to_tag=""
  update_dry_report ) > "$T/dry"
[[ "$(grep -c 'would pull' "$T/dry")" == 1 ]] && grep -q '^radarr: would pull img/radarr:1@sha256:aaa (now 1.0)$' "$T/dry" && grep -q '^:: the other 2 run the build the stack ships already$' "$T/dry" \
    || fail_ "--dry-run: only what differs listed, the rest counted: $(cat "$T/dry")"; pass
( svc_image() { echo "img/$1:1@sha256:aaa"; }; IMAGE_STORE=containerd; c_get() { echo sha256:aaa; }
  ok() { echo "OK $*"; }; info() { echo ":: $*"; }; hr() { :; }; targets=(jellyfin sonarr); to_tag=""
  update_dry_report ) > "$T/dry"
[[ "$(cat "$T/dry")" == "OK nothing to pull: every service runs the build the stack ships (2)" ]] || fail_ "--dry-run, nothing differs: one line: $(cat "$T/dry")"; pass
# the classic store: an image ID, its repo digests name the index it was pulled by
( svc_image() { echo "img/x:1@sha256:aaa"; }; IMAGE_STORE=classic; c_get() { echo sha256:imgid; }
  sudo() { printf 'img/x@sha256:zzz\nimg/x@sha256:%s\n' "$D"; }
  D=aaa; svc_runs_shipped x || exit 1; D=aaab; ! svc_runs_shipped x ) || fail_ "svc_runs_shipped, classic store: an exact repo digest, not a prefix"; pass
( svc_image() { echo "img/x:latest"; }; ! svc_runs_shipped x ) || fail_ "svc_runs_shipped: an image the stack names with no digest is never 'the same'"; pass
want="lock update|gate|household: Mediastack maintenance|point full update|host|DC pull jellyfin sonarr radarr|apply jellyfin sonarr radarr|retest|ok All updated services healthy.|household: Mediastack maintenance complete|verify|trash-sync|summary jellyfin: 1.0 -> 2.0 sonarr: 1.0 -> 2.0 radarr: 1.0 -> 2.0|rc=0"
got=$(run); got=$(sed -E 's/summary .*\|reboot\|rc=0$/SUMMARY|reboot|rc=0/' <<<"$got")
[[ "$got" == "${want%%|summary*}|SUMMARY|reboot|rc=0" ]] || fail_ "a full update, step by step — the host's updates after the point, the reboot last:
 got:  $got
 want: ${want%%|summary*}|SUMMARY|reboot|rc=0"; pass
[[ "$(run sonarr)" == "lock update|gate|point scoped sonarr|DC pull sonarr|apply sonarr|retest|ok All updated services healthy.|verify|trash-sync|"*"|rc=0" ]] \
    || fail_ "one service: a scoped point, no household notice (not user-facing): $(run sonarr)"; pass
got=$(BAD=sonarr run)
[[ "$got" == *"apply jellyfin sonarr radarr|fail sonarr unhealthy|retest|fail Unhealthy after update: sonarr|notify ops: Update failed|rc=1" ]] \
    && grep -F "Roll back any of them with: ./mediastack.sh rollback <service>" "$T/out" >/dev/null \
    || fail_ "unhealthy: ops told, the run fails, nothing after: $got"; pass
got=$(RADARR_UPDATE=false run); [[ "$got" == *"DC pull jellyfin sonarr|"* ]] || fail_ "a service switched off is left out: $got"; pass
printf 'services:\n  jellyfin:\n  sonarr:\n  radarr:\n' > "$PINS_FILE"
[[ "$(run)" == "lock update|gate|ok Nothing to update.|rc=0" ]] || fail_ "all pinned: nothing to update: $(run)"; pass

echo "OK update: $checks checks"
