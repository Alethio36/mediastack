#!/usr/bin/env bash
# test-drafts.sh — drafts/ is a holding zone nothing in the stack reads
# (drafts/README.md): a half-built service waits there unseen. Fails when
# the stack's code, its compose files or a test names drafts/ — the moment
# a draft could reach an install, an offer or a run — and when the folder
# or its README is gone (the docs point at it). A line marked
# "[names, never reads]" only classifies a path (the matrix's change_kind:
# a changed draft disturbs no pass) — it is let through.
#
#   scripts/test-drafts.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

[[ -f drafts/README.md ]] || fail_ "drafts/README.md is gone — the docs point at it"; pass
# the stack's code and definitions, and every script but this one
hits=$(git grep -nE '(^|[^A-Za-z_])drafts/' -- mediastack.sh lib services docker-compose.yml custom 'scripts/*' \
    ':!scripts/test-drafts.sh' 2>/dev/null | grep -vF '[names, never reads]' || true)
[[ -z "$hits" ]] || fail_ "the stack names drafts/ — a draft could reach an install:
$hits"; pass
echo "test-drafts: $checks checks passed"
