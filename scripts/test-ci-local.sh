#!/usr/bin/env bash
# test-ci-local.sh — scripts/ci-local.sh reads the workflow the way CI runs it
# (a fixture workflow, CI_LOCAL_WORKFLOW):
#   * every step with a run:, in order — one line, or a block with its
#     comments and blank lines; a step with uses: alone is none
#   * each in bash -eo pipefail from the repo root, stdin closed
#   * every failure listed, the run going on; --fail-fast stops at the first
#   * GitHub's values filled in as a push gives them (--base the previous
#     tip); a step needing another skipped, said
#   * a package install not run: each package here, or a failure naming it
#   * the real workflow: every one of its steps found
#
#   scripts/test-ci-local.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

cat > "$T/wf.yml" <<'EOF'
name: lint
on: [push, pull_request]
jobs:
  lint:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5
        with:
          fetch-depth: 0
      - name: one line
        run: echo one > "$CI_T/one"
      - name: a block, its comments and a blank line
        # a comment on the step
        run: |
          # a comment in the run
          a=$(pwd)

          echo "$a" > "$CI_T/block"
      - name: fails
        run: |
          echo before
          false
          echo never > "$CI_T/never"
      - name: pipefail on
        run: false | true
      - name: stdin closed
        run: |
          if read -r line; then echo "read: $line" > "$CI_T/stdin"; else echo eof > "$CI_T/stdin"; fi
      - name: a push's values
        run: |
          echo "${{ github.event_name }} ${{ github.event.before }} [${{ github.base_ref }}]" > "$CI_T/expr"
      - name: another GitHub value
        run: echo "${{ secrets.TOKEN }}"
      - name: packages here
        run: |
          sudo apt-get install -y -qq bash >/dev/null
      - name: a package missing
        run: |
          sudo apt-get update -qq -o Acquire::Retries=5 >/dev/null
          sudo apt-get install -y -qq -o Acquire::Retries=5 no-such-tool-xyz >/dev/null
      - name: last
        run: echo last > "$CI_T/last"
EOF
export CI_LOCAL_WORKFLOW=$T/wf.yml CI_T=$T

o=$(scripts/ci-local.sh --list)
[[ "$o" == $'  1  one line\n  2  a block, its comments and a blank line\n  3  fails\n  4  pipefail on\n  5  stdin closed\n  6  a push\'s values\n  7  another GitHub value\n  8  packages here\n  9  a package missing\n 10  last' ]] \
    || fail_ "--list: every step with a run:, in order (uses: alone is none): $o"; pass

rc=0; o=$(echo "fed to the loop" | scripts/ci-local.sh --base HEAD 2>&1) || rc=$?
(( rc == 1 )) || fail_ "a failed step: exit 1 (got $rc): $o"; pass
[[ "$(cat "$T/one")" == one && "$(cat "$T/block")" == "$PWD" ]] || fail_ "one line and a block, from the repo root"; pass
[[ ! -e "$T/never" ]] && grep -q '^FAIL .*fails$' <<<"$o" && grep -q '    | before' <<<"$o" || fail_ "bash -e: a step stops at its first failure, its output shown: $o"; pass
grep -q '^FAIL .*pipefail on$' <<<"$o" || fail_ "pipefail, as GitHub's bash: $o"; pass
[[ "$(cat "$T/stdin")" == eof ]] || fail_ "stdin closed: a step never reads the caller's input ($(cat "$T/stdin"))"; pass
[[ "$(cat "$T/expr")" == "push $(git rev-parse HEAD) []" ]] || fail_ "a push's values: event push, the previous tip --base, no base branch ($(cat "$T/expr"))"; pass
grep -q "^SKIP .*another GitHub value — needs GitHub's own values (\${{ secrets.TOKEN }})" <<<"$o" || fail_ "any other GitHub value: skipped, said: $o"; pass
grep -q '^ok .*packages here — installed already' <<<"$o" && ! grep -q 'install bash' <<<"$o" || fail_ "a package here: nothing installed, ok: $o"; pass
grep -q '^FAIL .*a package missing — install no-such-tool-xyz (CI installs it here)' <<<"$o" || fail_ "a package missing: a failure naming it, an option's value (-o X) not taken for one: $o"; pass
[[ "$(cat "$T/last")" == last ]] || fail_ "the run goes on past a failure"; pass
grep -q "ci-local: 3 step(s) failed, 6 passed, 1 skipped:" <<<"$o" && grep -q '  - a package missing: install no-such-tool-xyz' <<<"$o" \
    || fail_ "every failure listed at the end: $o"; pass

rm -f "$T/last" "$T/never"
rc=0; o=$(scripts/ci-local.sh --fail-fast --base HEAD 2>&1) || rc=$?
(( rc == 1 )) && [[ ! -e "$T/last" ]] && grep -q "ci-local: 1 step(s) failed" <<<"$o" || fail_ "--fail-fast: stops at the first, as CI does: $o"; pass
rc=0; o=$(scripts/ci-local.sh --only '^(one line|last)$' --base HEAD 2>&1) || rc=$?
(( rc == 0 )) && grep -q 'OK ci-local: 2 step(s) passed, 0 skipped' <<<"$o" || fail_ "--only: the steps it names: $o"; pass

# the real workflow: every named step found
unset CI_LOCAL_WORKFLOW
want=$(grep -cE '^      - name: ' .github/workflows/lint.yml)
got=$(scripts/ci-local.sh --list | grep -c .)
[[ "$got" == "$want" ]] || fail_ "lint.yml: $want named steps, ci-local finds $got"; pass

echo "OK ci-local: $checks checks"
