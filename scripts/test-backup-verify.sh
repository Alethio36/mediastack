#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-backup-verify.sh — `backup-verify`, run whole on real restore points
# in a scratch BACKUP_ROOT (scripts/coverage.sh found it run by no test,
# Dec 2026):
#   * no name: the newest point; a name: that one; none there: refused, named
#   * a point passes only with its checksums file, every checksum matching,
#     and every archive readable — damaged, incomplete or corrupt: refused
#
#   scripts/test-backup-verify.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

B=$T/backups
env_get() { [[ "$1" == BACKUP_ROOT ]] && echo "$B"; return 0; }
load_env() { :; }
sudo() { "$@"; }   # sha256sum and tar, on the scratch points
point() { # point NAME — a complete point: one archive, its checksums
    mkdir -p "$B/$1" "$T/src"; echo "config of $1" > "$T/src/f"
    tar -czf "$B/$1/radarr.tar.gz" -C "$T/src" f
    ( cd "$B/$1" && sha256sum radarr.tar.gz > SHA256SUMS )
}
bv() { rc=0; ( cmd_backup_verify "$@" ) > "$T/out" 2>&1 || rc=$?; }

point 20261201-030000; point 20261202-030000
bv; [[ $rc == 0 ]] && grep -q 'Checksums OK for 20261202-030000' "$T/out" && grep -q 'Archives readable' "$T/out" \
    || fail_ "no name: the newest point, checked (rc=$rc): $(cat "$T/out")"; pass
bv 20261201-030000; [[ $rc == 0 ]] && grep -q 'Checksums OK for 20261201-030000' "$T/out" || fail_ "a name: that point (rc=$rc): $(cat "$T/out")"; pass
bv 20991231-000000; [[ $rc == 1 ]] && grep -q "No restore point '20991231-000000' under $B" "$T/out" || fail_ "a name with no point: refused, named (rc=$rc): $(cat "$T/out")"; pass
( B=$T/empty; mkdir -p "$B"; bv; [[ $rc == 1 ]] && grep -q "No restore point '(none yet)'" "$T/out" ) || fail_ "no point at all: said (none yet): $(cat "$T/out")"; pass

point 20261203-030000; echo tampered >> "$B/20261203-030000/radarr.tar.gz"
bv 20261203-030000; [[ $rc == 1 ]] && grep -q 'Checksums FAILED' "$T/out" || fail_ "an archive changed since its checksum: refused (rc=$rc): $(cat "$T/out")"; pass
point 20261204-030000; rm "$B/20261204-030000/SHA256SUMS"
bv 20261204-030000; [[ $rc == 1 ]] && grep -q 'never completed' "$T/out" || fail_ "no checksums file: an incomplete point, refused (rc=$rc): $(cat "$T/out")"; pass
point 20261205-030000; echo 'not gzip at all' > "$B/20261205-030000/radarr.tar.gz"; ( cd "$B/20261205-030000" && sha256sum radarr.tar.gz > SHA256SUMS )
bv 20261205-030000; [[ $rc == 1 ]] && grep -q 'Corrupt archive' "$T/out" || fail_ "an archive no tar can read, checksum matching: refused (rc=$rc): $(cat "$T/out")"; pass

echo "OK backup-verify: $checks checks"
