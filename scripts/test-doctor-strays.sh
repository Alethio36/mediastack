#!/usr/bin/env bash
# test-doctor-strays.sh — doctor's "not owned by the repo owner" check:
#   * a file under local/ or custom/ the repo's owner does not own is named
#   * a run's working files while it runs (.end, .lock, .done, the scrub's
#     temp copy, under local/runs/, minutes old) are not: a timer's run is
#     root's until it ends (found live, 2 Dec 2026: doctor ran inside the
#     5-minute leak check and failed on them)
#   * the same files left behind (older than RUNS_WORKING_MIN) are named
#   * a run's record is written under a working name, handed to the owner,
#     then moved into place: never seen root's (the matrix, 27 Dec 2026)
# Sources the real entrypoint (minus its last line, main "$@"); the repo's
# owner is stubbed to an id nobody here has, so every file counts as another's.
#
#   scripts/test-doctor-strays.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR


SCRIPT_DIR=$T; LOCAL_DIR=$T/local; CUSTOM_DIR=$T/custom
mkdir -p "$LOCAL_DIR/runs" "$CUSTOM_DIR"
stat() { if [[ "$*" == "-c %u $SCRIPT_DIR" ]]; then echo 4242420; else command stat "$@"; fi; }
r=$LOCAL_DIR/runs/20261202-193527-vpn-watch-1.log
touch "$r.end" "$r.lock" "$r.done" "$r.JW8ZX9"
eq() { [[ "$2" == "$3" ]] || fail_ "$1: got '$2' want '$3'"; }

# the folders count as another's here too (the owner is stubbed): set aside
strays() { repo_state_strays | grep -vxE 'local|local/runs|custom' | sort | paste -sd' '; }
eq "a running run's working files are not strays" "$(strays)" ""; pass
touch "$CUSTOM_DIR/override.yml"
eq "anything else is" "$(strays)" "custom/override.yml"; pass
rm "$CUSTOM_DIR/override.yml"
touch -d '-11 minutes' "$r.end" "$r.JW8ZX9"
eq "the same files, left behind, are" "$(strays)" "local/runs/20261202-193527-vpn-watch-1.log.JW8ZX9 local/runs/20261202-193527-vpn-watch-1.log.end"; pass
rm -f "$r".*
touch "$LOCAL_DIR/x.end"
eq "a working file's name outside local/runs/ is a stray" "$(strays)" "local/x.end"; pass
rm "$LOCAL_DIR/x.end"; touch "$r"
eq "the record itself is never a working file" "$(strays)" "local/runs/20261202-193527-vpn-watch-1.log"; pass
grep -q 'stray=$(repo_state_strays' lib/doctor.sh || fail_ "doctor's check reads repo_state_strays"; pass
# a root run's record is handed over before it has its name: never seen root's, even by a doctor
# that runs the moment a timer starts (the matrix, household, 27 Dec 2026)
rs=$(declare -f run_record_start)
[[ "$rs" == *'mktemp "$f.XXXXXX"'*'> "$tmp"'*'repo_owned "$tmp"'*'mv -f "$tmp" "$f"'* ]] || fail_ "the record: written as a working file, handed over, then moved into place"; pass
re='(^|[^>])> "\$f"'; [[ ! "$rs" =~ $re ]] || fail_ "the record is never written under its own name before it is handed over"; pass
touch -d '-11 minutes' "$r.Ab12Cd"
eq "a working copy left behind (a run killed between write and move) is named" "$(strays)" "local/runs/20261202-193527-vpn-watch-1.log local/runs/20261202-193527-vpn-watch-1.log.Ab12Cd"; pass
rm -f "$r.Ab12Cd"

echo "OK doctor-strays: $checks checks"
