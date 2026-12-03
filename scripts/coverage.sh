#!/usr/bin/env bash
# coverage.sh — which of mediastack's functions no test runs. Every bash a
# test starts (children included) records each function it returns from,
# once, by the file that defines it; what was never recorded is untested.
# Function level, not line level: a function counts once any test ran it.
#
#   scripts/coverage.sh [-j N] [TEST...]   run TEST... (default: every
#                                          scripts/test-*.sh and check-*.sh but
#                                          check-schema-bump.sh),
#                                          N at a time (default 2), then report
#   scripts/coverage.sh --report DIR       report again from a run's records
#
# Writes the full list to $DIR/untested.txt (DIR: printed). A test that
# fails still counts what it ran, and is named. It undercounts only where
# bash drops the hook: a process substitution's body, and a shell started
# with no environment (none does today).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

jobs=2; report_only=""
case "${1:-}" in
    -j) jobs=$2; shift 2 ;;
    --report) report_only=$2; shift 2 ;;
esac

defined() { # file|function for every function the product defines (tests and tools are not the product)
    local f
    for f in mediastack.sh lib/*.sh $(git ls-files 'services/*.sh' 'services/**/*.sh'); do
        sed -nE 's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_:-]*)[[:space:]]*\(\)[[:space:]]*\{.*/\1/p' "$f" | sed "s#^#$f|#"
    done | sort -u
}

report() { # report DIR
    local dir=$1
    # a function's file as the repo names it: the tests source a copy of the
    # entrypoint (.test-*) and some run a copy of the repo elsewhere
    find "$dir" -name 'f.*' -type f -exec cat {} + 2>/dev/null \
        | sed -E 's#^(.*/)?(\.test-[^/|]*)\|#mediastack.sh|#; s#^(.*/)?(lib/[^/|]+\.sh|services/[^|]+\.sh|mediastack\.sh)\|#\2|#' \
        | sort -u > "$dir/seen.txt"
    defined > "$dir/defined.txt"
    comm -23 "$dir/defined.txt" "$dir/seen.txt" > "$dir/untested.txt"
    local total ran
    total=$(wc -l < "$dir/defined.txt"); ran=$(comm -12 "$dir/defined.txt" "$dir/seen.txt" | wc -l)
    echo "── functions run by a test, by file (untested first)"
    awk -F'|' 'NR==FNR { d[$1]++; next } { u[$1]++ } END { for (f in d) printf "%5d untested of %5d  %3d%%  %s\n", u[f], d[f], 100*(d[f]-u[f])/d[f], f }' \
        "$dir/defined.txt" "$dir/untested.txt" | sort -k1,1nr -k7 | awk '$1 > 0'
    echo "OK coverage: $ran of $total functions run by a test ($(( 100 * ran / total ))%); untested: $dir/untested.txt"
}

if [[ -n "$report_only" ]]; then report "$report_only"; exit 0; fi

# every test, and every check but schema-bump's (it checks a range of commits it is given)
(( $# )) || { set -- scripts/test-*.sh; for f in scripts/check-*.sh; do [[ $f == scripts/check-schema-bump.sh ]] || set -- "$@" "$f"; done; }
dir=$(mktemp -d /tmp/mediastack-coverage.XXXXXX)
hook=$dir/hook.sh
# the hook: an fd of its own per process, the first return from each
# function only; functrace carries it into $( ) and ( ) subshells
cat > "$hook" <<'EOF'
exec 223>>"$COV_DIR/f.$$"
declare -gA __COV_SEEN=()
set -o functrace
trap '[[ -z "${FUNCNAME[0]:-}" || -n "${__COV_SEEN[${BASH_SOURCE[0]:-?}|${FUNCNAME[0]}]:-}" ]] || { __COV_SEEN[${BASH_SOURCE[0]:-?}|${FUNCNAME[0]}]=1; printf "%s|%s\n" "${BASH_SOURCE[0]:-?}" "${FUNCNAME[0]}" >&223; }' RETURN
EOF
echo ":: $# test script(s), $jobs at a time — records in $dir"
printf '%s\n' "$@" | COV_DIR=$dir BASH_ENV=$hook xargs -P "$jobs" -I{} bash -c '
    if "$1" > "$COV_DIR/log.${1//\//_}" 2>&1; then echo "PASS $1"; else echo "FAIL $1 (log: $COV_DIR/log.${1//\//_})"; fi' _ {} \
    | tee "$dir/results.txt" | grep '^FAIL' || true
echo ":: $(grep -c '^PASS' "$dir/results.txt") passed, $(grep -c '^FAIL' "$dir/results.txt" || true) failed"
report "$dir"
