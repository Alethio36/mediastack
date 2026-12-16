#!/usr/bin/env bash
# check-forks.sh — the speed budget: the forks and execs a few fixed commands
# make, counted with strace, each against a budget. A process is the cost bash
# pays most for (~1-5 ms each); a count, unlike a time, is the same on every
# machine, so a change that adds a jq, a grep or a $( ) per call fails here,
# not weeks later on the box (most of Dec 2026's audit: a cat per schema file
# at every lookup, the VPN providers' keys built three times a pass). Work bash
# does without a process (a loop over every line of .env) is not counted:
# time it on the box. sleep is not counted: a poll's count follows the clock.
# A case runs three times and the fewest counts: a run's generated passwords
# take a retry now and then (~4% more processes in one run of three).
#
#   help     ./mediastack.sh help, in a clean copy of the checkout (no records to prune)
#   answers  one answers-file configure run (scripts/fixtures/answers-harness.sh)
#
#   scripts/check-forks.sh     run (exit 1 when a count is over its budget)
#
# Over budget: find what forks (the strace log is named), fix it; a real need
# raises the budget here, in the same commit, with the reason. Well under: the
# check says so — lower the budget, so it keeps holding the gain.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
command -v strace >/dev/null || { echo "FAIL: strace is not installed (apt-get install strace)" >&2; exit 1; }

declare -A BUDGET=(   # the fewest of three runs, Dec 2026, plus ~5-10%: a $( ) more per env_get is ~140 more in answers
    [help]=86        # 78
    [answers]=1990   # 1814; 1902 (Dec 2026, after CI's other tests): configure's SMART question writes its recommended answer (one env_set)
)
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
rc=0

count() { # count LOG [FROM TO] -> the processes LOG's run made (between the two marker runs, when given), sleep aside
    # a process is a fork (bash's subshells and $( ) too) and, most of the time, the exec that
    # follows it: both are counted, each fork once, each exec once. sleep's fork and exec are not
    awk -v from="${2:-}" -v to="${3:-}" '
        FNR == NR { if (/execve\("[^"]*\/sleep"/) sleeper[$1] = 1; next }   # pass 1: the pids that became a sleep
        / = [0-9]+$/ && /execve\(/ {
            if (from != "" && index($0, from)) { on = 1; next }
            if (to != "" && index($0, to)) { on = 0; next }
        }
        from != "" && !on { next }
        /execve\(/ && / = 0$/ && !($1 in sleeper) { n++ }
        /^[0-9]+ +(clone3?|v?fork)\(/ && !/CLONE_THREAD/ && match($0, /= [0-9]+$/) { if (!(substr($0, RSTART + 2) in sleeper)) n++ }
        END { print n + 0 }' "$1" "$1"
}
judge() { # judge CASE N LOG — N against CASE's budget
    local b=${BUDGET[$1]}
    if (( $2 > b )); then
        cp "$3" "/tmp/check-forks-$1.strace"
        echo "FAIL $1: $2 processes, over its budget of $b — what forks: /tmp/check-forks-$1.strace"; rc=1; return
    fi
    echo "OK $1: $2 processes (budget $b)"
    (( $2 * 10 >= b * 8 )) || echo ":: $1 is well under its budget: lower it to about $(( $2 + $2 / 10 + 1 )) in scripts/check-forks.sh"
}
fewest() { # fewest CASE RUN-FUNCTION [FROM TO] — the run three times, judged on its fewest
    local i n best="" log=""
    for i in 1 2 3; do
        "$2" "$dir/$1.$i.strace"
        n=$(count "$dir/$1.$i.strace" "${@:3}")
        if [[ -z "$best" ]] || (( n < best )); then best=$n; log=$dir/$1.$i.strace; fi
    done
    judge "$1" "$best" "$log"
}

# ---- help: a clean copy, so local/ holds no records of this checkout's runs ----
mkdir "$dir/repo"; git ls-files -z | xargs -0 cp --parents -t "$dir/repo"   # the working tree's files, committed or not
run_help() {
    rm -rf "$dir/repo/local"
    (cd "$dir/repo" && strace -f -qq -e trace=execve,clone,clone3,fork,vfork -o "$1" ./mediastack.sh help > "$dir/help.out" 2>&1) \
        || { echo "FAIL help: it failed — $(tail -n 3 "$dir/help.out")"; exit 1; }
}
fewest help run_help

# ---- answers: one configure run from an answers file, between two markers ----
run_answers() {
    strace -f -qq -e trace=execve,clone,clone3,fork,vfork -o "$1" bash -c '
        set -euo pipefail
        source scripts/testhead.sh
        set +e +E; trap - ERR
        source scripts/fixtures/answers-harness.sh
        fresh; answers "ENABLE_SONARR=y\nSIGNIN=none\nNORDVPN_TOKEN=TOKEN\n"
        /bin/true check-forks-from
        filed "$T/a.env" "" --fresh
        /bin/true check-forks-to
        (( RC == 0 )) || { echo "the run failed (rc=$RC):"; cat "$T/out"; exit 1; }' > "$dir/answers.out" 2>&1 \
        || { echo "FAIL answers: $(cat "$dir/answers.out")"; exit 1; }
}
fewest answers run_answers check-forks-from check-forks-to

exit $rc
