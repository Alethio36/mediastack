#!/usr/bin/env bash
# testhead.sh — the header the tests share: the entrypoint sourced as a library
# (its last line, the call to main, dropped) from a copy in the repo root (it
# finds lib/ and services/ beside itself), a scratch directory in $T, both
# removed on exit, and the check counter: pass counts a check, fail_ stops the
# test. A test that needs more redefines fail_ after this, or sets its own
# trap when it cleans up more.
#
# Source it at the top level, from the repo root, after set -euo pipefail:
#     cd "$(dirname "${BASH_SOURCE[0]}")/.."
#     # shellcheck source=scripts/testhead.sh
#     source scripts/testhead.sh
# Inside a function, the entrypoint's plain declarations would be local to it.
[[ -z "${FUNCNAME[0]:-}" ]] || { echo "testhead.sh: source it at the top level, not in ${FUNCNAME[1]:-a function}" >&2; exit 1; }   # :- for set -u: FUNCNAME is unset at the top level
[[ -f mediastack.sh ]] || { echo "testhead.sh: run from the repo root (cd to it first)" >&2; exit 1; }

lib=${0##*/}; lib=$(mktemp ".${lib%.sh}.XXXXXX")
T=$(mktemp -d)
trap 'rm -rf "$lib" "$T"' EXIT
sed '$d' mediastack.sh > "$lib"
# a systemd host: no test asks its logind for the stack's shutdown lock (lib/runs.sh; test-shutdown-hold.sh fakes it)
export SHUTDOWN_SYSTEMD=${SHUTDOWN_SYSTEMD:-/nonexistent}
# shellcheck disable=SC1090
source "$lib"

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }
