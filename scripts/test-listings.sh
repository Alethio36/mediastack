#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-listings.sh — status, list and set-user-facing, each run whole
# (scripts/coverage.sh found none of them run by a test, Dec 2026):
#   * status: a row per enabled service — its VPN side (on, off, self for
#     gluetun, * when moved off the recommended), pinned or not, its state —
#     the services not enabled, the newest restore point, each root's disk
#     once (one df cannot read is said, status still ends 0); status SVC: one
#     service's container, an absent one without its inside; an unknown name
#     refused, the known ones named
#   * list: each subset, --json one {"name"} a line (any characters safe),
#     pinned from the pins file, an unknown subset refused
#   * set-user-facing: bare lists; to the shipped default clears the
#     override, otherwise stores it; an unknown service or value refused
#
#   scripts/test-listings.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

load_env() { :; }; render() { :; }; c_inspect_all() { :; }
C_YLW=""; C_RST=""
svc_all() { printf 'zz-off\ngluetun\nradarr\nsonarr\njellyfin\n'; }
svc_managed() { printf 'sonarr\ngluetun\nradarr\njellyfin\nzz-off\n'; }
svc_enabled_managed() { printf 'gluetun\nradarr\nsonarr\njellyfin\n'; }
svc_disabled_managed() { echo zz-off; }
svc_exists() { svc_all | grep -x "$1" >/dev/null; }
svc_cname() { echo "mediastack-$1"; }
declare -A LBL=([radarr|mediastack.vpn]=true [sonarr|mediastack.vpn]=false [jellyfin|mediastack.user_facing]=true)
svc_label() { echo "${LBL[$1|$2]:-}"; }
vpn_base_json() { echo '{"services":{"radarr":{"labels":{"mediastack.vpntoggle":"true","mediastack.vpn":"true"}},"sonarr":{"labels":{"mediastack.vpntoggle":"true","mediastack.vpn":"true"}}}}'; }
c_state() { [[ "$1" == mediastack-jellyfin ]] && echo absent || echo running; }
shard_health() { echo healthy; }; c_version() { echo 1.2.3; }; c_uptime() { echo 2h; }
svc_port() { [[ "$1" == jellyfin ]] && echo 8096; return 0; }; svc_url() { echo "https://$1.example"; }
latest_restore_point() { echo 20261203-030000; }
env_get() { sed -n "s/^$1=//p" "$T/env" 2>/dev/null; }
env_set() { sed -i "/^$1=/d" "$T/env"; echo "$1=$2" >> "$T/env"; }
env_del() { sed -i "/^$1=/d" "$T/env"; }
PINS_FILE=$T/pins.yml; printf 'CONFIG_ROOT=%s\nDATA_ROOT=%s\n' "$T" "$T/media" > "$T/env"; mkdir -p "$T/media"
printf 'services:\n  radarr:\n    image: lscr.io/linuxserver/radarr@sha256:abc\n' > "$PINS_FILE"
v() { rc=0; ( "$@" ) > "$T/out" 2>&1 || rc=$?; }
row() { awk -v s="$1" '$1 == s' "$T/out" | tr -s ' '; }

# ---- status ----
v cmd_status
[[ $rc == 0 && "$(row gluetun)" == "gluetun - self running healthy 1.2.3 no 2h https://gluetun.example" ]] || fail_ "status: gluetun is the tunnel itself (rc=$rc): $(row gluetun)"; pass
[[ "$(row radarr)" == "radarr - on running healthy 1.2.3 yes 2h https://radarr.example" ]] || fail_ "status: radarr through the VPN as recommended, pinned: $(row radarr)"; pass
[[ "$(row sonarr)" == "sonarr - off* running healthy 1.2.3 no 2h https://sonarr.example" ]] || fail_ "status: sonarr moved off its recommended VPN side: starred: $(row sonarr)"; pass
[[ "$(row jellyfin)" == "jellyfin 8096 off absent healthy 1.2.3 no 2h https://jellyfin.example" ]] || fail_ "status: an absent container, its port: $(row jellyfin)"; pass
[[ -z "$(row zz-off)" ]] && grep -q 'Available, not enabled: zz-off' "$T/out" && grep -q 'Latest restore point: 20261203-030000' "$T/out" \
    || fail_ "status: what is not enabled listed under, the newest restore point: $(cat "$T/out")"; pass
[[ "$(grep -c '^:: disk ' "$T/out")" == 1 ]] || fail_ "status: two roots on one filesystem: one disk line: $(grep disk "$T/out")"; pass
sed -i "s|^DATA_ROOT=.*|DATA_ROOT=$T/gone|" "$T/env"; v cmd_status
[[ $rc == 0 ]] && grep -qF "disk: df cannot read $T/gone" "$T/out" && grep -q '^:: disk ' "$T/out" \
    || fail_ "status, a root df cannot read: said, the other's line still shown, status still ends 0 (rc=$rc): $(grep -i disk "$T/out")"; pass
sed -i "s|^DATA_ROOT=.*|DATA_ROOT=$T/media|" "$T/env"
latest_restore_point() { :; }; v cmd_status; grep -q 'none yet (run: ./mediastack.sh backup)' "$T/out" || fail_ "status with no restore point: how to make one"; pass

c_inspect() { echo '{}'; }; c_health() { echo none; }; svc_image() { echo img:1; }
c_get() { case "$2" in .Config.User) echo 13001:13000 ;; .RestartCount) echo 0 ;; *) echo "  /srv/config -> /config" ;; esac; }
sudo() { echo "LOG $*"; }
v cmd_status radarr
[[ $rc == 0 ]] && grep -q 'container : mediastack-radarr' "$T/out" && grep -q 'user      : 13001:13000' "$T/out" && grep -q '/srv/config -> /config' "$T/out" && grep -q 'LOG docker logs --tail 15 mediastack-radarr' "$T/out" \
    || fail_ "status SVC: its container, user, mounts and last log lines (rc=$rc): $(cat "$T/out")"; pass
v cmd_status jellyfin; grep -q 'user      : -' "$T/out" && ! grep -q '/srv/config' "$T/out" || fail_ "status SVC, the container absent: no inside to read: $(cat "$T/out")"; pass
v cmd_status nosuch; [[ $rc != 0 ]] && grep -q "No service 'nosuch'. Known: sonarr gluetun" "$T/out" || fail_ "status with an unknown name: refused, the known ones named (rc=$rc): $(cat "$T/out")"; pass

# ---- list ----
v cmd_list; [[ "$(paste -sd' ' "$T/out")" == "gluetun jellyfin radarr sonarr zz-off" ]] || fail_ "list: the managed services, sorted: $(cat "$T/out")"; pass
v cmd_list enabled; [[ "$(paste -sd' ' "$T/out")" == "gluetun radarr sonarr jellyfin" ]] || fail_ "list enabled: $(cat "$T/out")"; pass
v cmd_list disabled --json; [[ "$(cat "$T/out")" == '{"name":"zz-off"}' ]] || fail_ "list disabled --json: one object a line: $(cat "$T/out")"; pass
svc_disabled_managed() { printf 'a"b\n'; }; v cmd_list disabled --json; [[ "$(cat "$T/out")" == '{"name":"a\"b"}' ]] || fail_ "list --json: a quote in a name stays JSON: $(cat "$T/out")"; pass
v cmd_list pinned; [[ "$(cat "$T/out")" == radarr ]] || fail_ "list pinned: from the pins file, not its image lines: $(cat "$T/out")"; pass
: > "$PINS_FILE"; v cmd_list pinned; [[ $rc == 0 && ! -s "$T/out" ]] || fail_ "list pinned, no pins: nothing (rc=$rc)"; pass
RENDERED_JSON='{"services":{"radarr":{"labels":{"mediastack.vpntoggle":"true"}},"gluetun":{"labels":{}}}}'
v cmd_list vpntoggle; [[ "$(cat "$T/out")" == radarr ]] || fail_ "list vpntoggle: the services whose VPN side can move: $(cat "$T/out")"; pass
v cmd_list wire; [[ "$(tail -n 1 "$T/out")" == all ]] && (( $(wc -l < "$T/out") > 1 )) || fail_ "list wire: the roles, then all: $(cat "$T/out")"; pass
v cmd_list everything; [[ $rc != 0 ]] && grep -q 'usage: list' "$T/out" || fail_ "list with an unknown subset: refused (rc=$rc)"; pass

# ---- set-user-facing ----
user_facing_list() { echo LISTED; }
v cmd_set_user_facing; [[ "$(cat "$T/out")" == LISTED ]] || fail_ "set-user-facing bare: the list"; pass
v cmd_set_user_facing radarr on; grep -qx 'RADARR_USER_FACING=true' "$T/env" || fail_ "set-user-facing radarr on: the override stored: $(cat "$T/env")"; pass
v cmd_set_user_facing radarr no; ! grep -q RADARR_USER_FACING "$T/env" && grep -q 'override cleared' "$T/out" || fail_ "set-user-facing to the shipped default: the override cleared: $(cat "$T/env")"; pass
v cmd_set_user_facing jellyfin false; grep -qx 'JELLYFIN_USER_FACING=false' "$T/env" || fail_ "set-user-facing off where the default is on: stored: $(cat "$T/env")"; pass
cp "$T/env" "$T/before"
v cmd_set_user_facing radar on; [[ $rc != 0 ]] && cmp -s "$T/env" "$T/before" && grep -q "no such service 'radar'" "$T/out" || fail_ "set-user-facing, an unknown service: refused, nothing written"; pass
v cmd_set_user_facing radarr maybe; [[ $rc != 0 ]] && cmp -s "$T/env" "$T/before" && grep -q 'usage:' "$T/out" || fail_ "set-user-facing, a value neither true nor false: refused, nothing written"; pass

echo "OK listings: $checks checks"
