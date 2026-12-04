#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-doctor-perms.sh — doctor's config write probe asks as the app, not as root:
#   * the probe runs as <SVC>_UID:MEDIA_GROUP_GID, at the container's real mount path
#   * an image whose `test` answers root from the mode bits alone (the Rust
#     coreutils of Ubuntu 26.04 images: LazyLibrarian, Nov 2026) is not a FAIL
#   * a folder the app's own user cannot write still is
#   * fix-perms: each service's existing folders to its own UID; a name no
#     service has is refused (it was a silent no-op), one with no UID said
# Sources the real entrypoint (minus its last line, main "$@"); docker is a stub.
#
#   scripts/test-doctor-perms.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR


CROOT="$T/config"; mkdir -p "$CROOT/lazylibrarian"
env_get() { case "$1" in CONFIG_ROOT) echo "$CROOT" ;; MEDIA_GROUP_GID) echo 13000 ;; LAZYLIBRARIAN_UID) echo 13028 ;; esac; }
svc_managed_where() { echo lazylibrarian; }
svc_shard() { echo "$1"; }
svc_cname() { echo "mediastack-$1"; }
c_state() { echo running; }
c_get() { echo /config; }
D_FAILS=0
d_fail() { echo "DFAIL $1"; D_FAILS=$((D_FAILS + 1)); }
# the image's `test`: as root it judges the folder (13028:13000, 755) by its mode bits and
# says no (uutils); as the app's own user it says yes — and APP_CAN_WRITE=0 makes even that no
APP_CAN_WRITE=1
sudo() {
    case "$1 $2" in
        "find "*) return 0 ;;   # nothing mis-owned
        "docker exec")
            echo "$*" >> "$T/exec"
            if [[ "$*" == *"-u 13028:13000 "* ]]; then (( APP_CAN_WRITE )) && return 0; return 1; fi
            return 1 ;;   # root, as the Rust coreutils answers it
    esac
}

out=$(_doctor_permissions 2>&1)
grep -q -- "docker exec -u 13028:13000 mediastack-lazylibrarian test -w /config" "$T/exec" \
    || fail_ "the probe asks as the app's uid:gid ($(cat "$T/exec"))"; pass
[[ "$out" != *DFAIL* && "$out" == *"lazylibrarian config writable from inside the container (/config)"* ]] \
    || fail_ "an image whose test answers root from the mode bits: not a FAIL — $out"; pass
APP_CAN_WRITE=0; out=$(_doctor_permissions 2>&1)
[[ "$out" == *"DFAIL lazylibrarian cannot write /config from inside its container"* ]] \
    || fail_ "the app's own user cannot write: still a FAIL — $out"; pass

# ---- fix-perms: each service's own folders, from the UID map; an unknown name refused, not a silent no-op ----
mkdir -p "$T/fp/config/radarr" "$T/fp/cache/radarr" "$T/fp/config/sonarr"
env_get() { case "$1" in CONFIG_ROOT) echo "$T/fp/config" ;; CACHE_ROOT) echo "$T/fp/cache" ;; TRANSCODE_ROOT) echo "$T/fp/tc" ;; RADARR_UID) echo 13010 ;; SONARR_UID) echo "${SONARR_U-13011}" ;; esac; }
load_env() { :; }; svc_managed() { echo radarr sonarr; }; svc_exists() { [[ "$1" == radarr || "$1" == sonarr ]]; }
svc_label() { case "$2" in mediastack.config|mediastack.cache) echo true ;; mediastack.transcode) [[ "$1" == radarr ]] && echo true ;; esac; }
sudo() { echo "sudo $*" >> "$T/fp/calls"; }
fp() { rm -f "$T/fp/calls"; touch "$T/fp/calls"; rc=0; ( cmd_fix_perms "$@" ) > "$T/fp/out" 2>&1 || rc=$?; }   # rc, $T/fp/out; fpc: what it ran
fpc() { paste -sd'|' "$T/fp/calls"; }
fp; [[ "$(fpc)" == "sudo chown -R 13010:mediacenter $T/fp/config/radarr|sudo chown -R 13010:mediacenter $T/fp/cache/radarr|sudo chown -R 13011:mediacenter $T/fp/config/sonarr" ]] \
    || fail_ "fix-perms bare: every service's existing folders, each to its own UID: $(fpc)"; pass
fp sonarr; [[ "$(fpc)" == "sudo chown -R 13011:mediacenter $T/fp/config/sonarr" ]] || fail_ "fix-perms sonarr: its folders only: $(fpc)"; pass
fp radar; [[ $rc != 0 && -z "$(fpc)" ]] && grep -q "no such service 'radar'" "$T/fp/out" || fail_ "fix-perms with a name no service has: refused, nothing changed (rc=$rc): $(fpc) $(cat "$T/fp/out")"; pass
SONARR_U=""; fp sonarr; unset SONARR_U; [[ -z "$(fpc)" ]] && grep -q 'sonarr: no UID' "$T/fp/out" || fail_ "fix-perms on a service with no UID: says so, nothing changed: $(fpc) $(cat "$T/fp/out")"; pass

echo "test-doctor-perms: $checks checks passed"
