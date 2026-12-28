#!/usr/bin/env bash
# lint.sh — shellcheck as CI runs it: the same files, the same severity, and
# the version CI has. Another version reads the code differently (found Nov
# 2026: 0.11 passed a test file CI's 0.9 failed with SC2218, and unstable
# stayed red until a promote noticed), so a local run on another one says so;
# in CI a different one fails, so a new runner image is a deliberate change.
#
#   scripts/lint.sh     run (exit 1 on any finding, or on CI's version changing)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

SHELLCHECK_CI=0.9.0   # Ubuntu 24.04's (lint.yml's runs-on): change both together

command -v shellcheck >/dev/null || { echo "lint: shellcheck is not installed — CI runs $SHELLCHECK_CI" >&2; exit 1; }
have=$(shellcheck --version | sed -n 's/^version: //p')
if [[ "$have" != "$SHELLCHECK_CI" ]]; then
    if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
        echo "lint: CI's shellcheck is $have, not $SHELLCHECK_CI — the runner changed: update SHELLCHECK_CI here, then fix what it finds" >&2
        exit 1
    fi
    echo "lint: your shellcheck is $have; CI runs $SHELLCHECK_CI — a pass here can fail there, and the reverse" >&2
fi
files=(mediastack.sh lib/*.sh services/*/*.sh services/*/providers/*/*.sh services/clamav/gate/*.sh scripts/*.sh)
shellcheck -S warning -x "${files[@]}"
# a bare & in a ${var//pattern/replacement} replacement is the matched text
# under bash 5.2 (patsub_replacement, on by default) and a literal & under 5.1:
# the code must not mean two things by bash version. Quote it. Found: Jellyfin's sign-in line turned "<" into "<lt;" (29 Nov 2026)
bare=$(grep -nP '\$\{\w+/{1,2}+(?:[^}/\\]|\\.)*/(?:[^}"\x27\\]|\\.)*&' "${files[@]}" || true)
[[ -z "$bare" ]] || { echo "lint: a bare & in a replacement (quote it: \"&...\"):" >&2; echo "$bare" >&2; exit 1; }
# a process's /proc files go when it ends: a read of one is quiet only with 2>/dev/null BEFORE the <
# (bash applies redirects in order — a failed < is said before a later 2> exists). Found: "No such
# file" lines from lock_holders when a process ended mid-look (28 Dec 2026)
proc=$(grep -nP '(?<!2>/dev/null )< "/proc/\$' "${files[@]}" || true)
[[ -z "$proc" ]] || { echo "lint: a read of a process's /proc file without 2>/dev/null before the < (it may be gone):" >&2; echo "$proc" >&2; exit 1; }
echo "OK lint: shellcheck $have, as CI runs it"
