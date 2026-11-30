#!/usr/bin/env bash
# matrix.sh — installs on a TEST BOX, one configuration after another: each
# answers file in scripts/fixtures/matrix/ is installed unattended, judged,
# nuked, and the folder reset for the next (docs/roadmap.md: finding hidden
# service dependencies, layer 3). Each pass is judged on:
#   * install: exit 0, all its steps done, no FAIL line beyond the known ones
#   * doctor: no FAIL line beyond the known ones
#   * wire --verify: nothing it would change, exit 0
#   * leak-test: every check proven
#   * containers: every one running, none unhealthy, none restarted
#   * churn (a fixture's "# churn: SVC..." line): each disabled, then enabled
#     again — every step exit 0, and doctor and wire --verify as above after
#     it (what disable took out is put back, nothing drifts)
#   * nuke: exit 0, and nothing of the stack's left — no container, network,
#     unit, user or group of its, no config, cache or transcode folder
# Every step has a time limit: a step that hangs is a problem, and the run
# goes on to the next pass. --rounds N runs the whole set N times (a race or
# a flaky wait shows up in one round, not the other).
# Every pass leaves its evidence in ~/matrix-<time>/<pass>/: the logs of the
# steps above, the run records (local/runs, secrets scrubbed), and on a
# problem each container's last log lines. summary.txt is the verdict: it
# holds no secret (the install logs can: the Wizarr first-run step prints the
# Jellyfin API key it needs pasted — keep the folder yours).
#
# The VPN comes from a secrets file, never from the fixtures: answers lines,
# mode 600, e.g.
#   VPN_PROVIDER=nordvpn
#   VPN_TYPE=wireguard
#   NORDVPN_TOKEN=...
# Each pass's answers file is the fixture plus those lines, written mode 600
# and deleted once the install read it. Secrets never reach a command line.
#
# Started in your terminal, it checks the first pass's answers with your
# secrets through the real questionnaire (a wrong token fails then, not every
# pass overnight), asks sudo once, then goes on detached: the prompt comes
# back and the session may close. A sudoers drop-in
# (/etc/sudoers.d/zz-mediastack-matrix: this user, no password) lets the
# detached passes use sudo — a sudo ticket is tied to the terminal — and it is
# removed when the run ends, however it ends (a power cut leaves it: remove it
# by hand). Nothing asks after that.
# It starts only on a box with no stack (no .env, no stack container), keeps
# the pulled images between passes (Docker Hub's limits; nuke keeps them
# too), and ends with the box as it found it unless --keep-last leaves the
# last install standing.
#
#   scripts/matrix.sh --test-box --secrets FILE [--only NAME,...] [--rounds N] [--keep-last]
#   scripts/matrix.sh --list                      the passes, and what each covers
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO=$PWD
FIX=scripts/fixtures/matrix
# doctor and install FAIL lines a fresh install has by design: no indexers until the owner adds them
KNOWN='No indexers (available|enabled)|^FAIL doctor: [0-9]+ problem'
# drift an unattended install has by design: Wizarr's API key is made in its UI only
KNOWN_DRIFT='store \+ verify a wizarr API key'


die() { echo "matrix: $*" >&2; exit 1; }
ARGS=("$@")
TESTBOX=0 SECRETS="" ONLY="" KEEP_LAST=0 LIST=0 ROUNDS=1
while (( $# )); do
    case "$1" in
        --test-box)  TESTBOX=1; shift ;;
        --secrets)   SECRETS=${2:?--secrets needs a file}; shift 2 ;;
        --only)      ONLY=${2:?--only needs pass names}; shift 2 ;;
        --keep-last) KEEP_LAST=1; shift ;;
        --rounds)    ROUNDS=${2:?--rounds needs a number}; shift 2 ;;
        --list)      LIST=1; shift ;;
        *) die "unknown argument: $1 (usage: scripts/matrix.sh --test-box --secrets FILE [--only NAME,...] [--keep-last])" ;;
    esac
done

mapfile -t PASSES < <(for f in "$FIX"/*.answers; do basename "$f" .answers; done)
(( ${#PASSES[@]} )) || die "no passes in $FIX"
if (( LIST )); then
    for p in "${PASSES[@]}"; do printf '%-16s %s\n' "$p" "$(sed -n '1s/^# matrix pass [^ ]* — //p' "$FIX/$p.answers")"; done
    exit 0
fi
[[ "$ROUNDS" =~ ^[1-9]$ ]] || die "--rounds takes 1-9 (got: $ROUNDS)"
(( TESTBOX )) || die "it installs and nukes stacks, one after another: run it on a test box only, with --test-box"
[[ -n "$SECRETS" ]] || die "--secrets FILE: your VPN's answers lines (VPN_PROVIDER, VPN_TYPE and its key or token)"
[[ -r "$SECRETS" ]] || die "secrets file not readable: $SECRETS"
[[ "$(stat -c %a "$SECRETS")" == 600 ]] || die "$SECRETS must be yours alone: chmod 600 $SECRETS"
grep -q '^VPN_PROVIDER=.' "$SECRETS" || die "$SECRETS has no VPN_PROVIDER line"
if [[ -n "$ONLY" ]]; then
    sel=()
    for p in ${ONLY//,/ }; do [[ -f "$FIX/$p.answers" ]] || die "no pass '$p' (scripts/matrix.sh --list)"; sel+=("$p"); done
    PASSES=("${sel[@]}")
fi
[[ ! -e .env ]] || die "a stack is set up here (.env exists): start from a clean box (revert its snapshot, or nuke and remove .env, local/, data/, backups/)"
if command -v docker >/dev/null && [[ -n "$(sudo docker ps -aq --filter label=com.docker.compose.project=mediastack 2>/dev/null)" ]]; then
    die "stack containers exist: start from a clean box"
fi

SUDOERS=/etc/sudoers.d/zz-mediastack-matrix

preflight() { # the first pass's answers, with your secrets, through the real questionnaire in a scratch copy: a wrong token fails now, not each pass overnight
    local w rc=0
    w=$(mktemp -d)
    git ls-files -z | xargs -0 cp --parents -t "$w"
    ( umask 077; cat "$FIX/${PASSES[0]}.answers" "$SECRETS" > "$w/answers-preflight.env" )
    ( cd "$w" && cp .env.example .env && timeout 300 bash mediastack.sh questionnaire --fresh --answers "$w/answers-preflight.env" </dev/null > "$w/out" 2>&1 ) || rc=$?
    if (( rc )); then
        echo "matrix: your answers do not pass configure's questions (exit $rc) — nothing was started:" >&2
        grep -E '^\s+\*|FAIL' "$w/out" | sed 's/^/  /' >&2 || tail -5 "$w/out" >&2
        rm -rf "$w"; exit 1
    fi
    rm -rf "$w"   # its .env holds the VPN's key
    echo "matrix: preflight passed — your answers and VPN login are taken"
}

if [[ -z "${MATRIX_CHILD:-}" ]]; then
    # in your terminal: check the answers, ask sudo once, then the run goes on
    # on its own — detached, so a closed session or a sleeping laptop is no matter
    sudo -v || die "sudo is needed"
    # the questionnaire needs jq, which install itself brings: on a box just
    # reverted to its snapshot it is not there yet (found on the first start,
    # 30 Nov 2026) — the passes' installs still bring Docker and the rest
    command -v jq >/dev/null || { echo "matrix: installing jq for the preflight"; sudo apt-get install -y -qq jq >/dev/null || die "could not install jq"; }
    # and Docker's compose, which install brings too (found on the second
    # start): without it the first pass's install checks the answers instead,
    # and an answers file it refuses stops the whole run (below)
    if docker compose version >/dev/null 2>&1; then preflight
    else echo "matrix: no Docker yet — the preflight is the first install's: a refused answers file stops the run there"; fi
    # sudo without a password for this run only: a ticket is tied to this
    # terminal and would not reach the detached run, nor last the night
    trap 'sudo -n rm -f "$SUDOERS" "$SUDOERS.tmp" 2>/dev/null || true' EXIT
    # the Defaults line too: sudo takes the LAST rule that matches, and a
    # directory's rules (FreeIPA, through sssd) come after every file's — on
    # the test box an "(root) ALL" from it outranked the NOPASSWD line (found
    # on the first start, 30 Nov 2026); a Defaults applies whichever rule wins
    printf '%s ALL=(ALL) NOPASSWD: ALL\nDefaults:%s !authenticate\n' "$(id -un)" "$(id -un)" | sudo -n tee "$SUDOERS.tmp" >/dev/null
    sudo -n chmod 440 "$SUDOERS.tmp"
    sudo -n visudo -cf "$SUDOERS.tmp" >/dev/null || die "the sudoers drop-in did not validate"
    sudo -n mv "$SUDOERS.tmp" "$SUDOERS"
    # proven, not assumed: without this terminal's ticket, sudo must not ask
    sudo -k
    sudo -n true 2>/dev/null || { sudo -v && sudo -n rm -f "$SUDOERS"; die "sudo still asks with the drop-in in place — another rule outranks it (sudo -l lists them)"; }
    OUT=$HOME/matrix-$(date +%Y%m%d-%H%M%S)
    ( umask 077; mkdir -p "$OUT" )
    MATRIX_CHILD=1 MATRIX_OUT=$OUT setsid nohup bash "$REPO/scripts/matrix.sh" "${ARGS[@]}" > "$OUT/run.log" 2>&1 < /dev/null &
    trap - EXIT   # the detached run removes the drop-in when it ends
    echo "matrix: started in the background (pid $!) — ${#PASSES[@]} pass(es) x $ROUNDS round(s)"
    echo "  watch it:    tail -f $OUT/progress.log"
    echo "  the verdict: $OUT/summary.txt (when it is done)"
    exit 0
fi

OUT=${MATRIX_OUT:?}
SUMMARY=$OUT/summary.txt
sudo -n true 2>/dev/null || die "sudo asks: the sudoers drop-in ($SUDOERS) is missing"
ANS=""   # the pass's answers file (the VPN's secret in it): gone however the run ends
trap 'sudo -n rm -f "$SUDOERS" 2>/dev/null || true; [[ -z "$ANS" ]] || rm -f "$ANS"' EXIT
trap 'exit 130' INT TERM

say() { printf '%s %s\n' "$(date +%T)" "$*" | tee -a "$OUT/progress.log"; }
# each step's time limit, in minutes: a hang is a problem, not a lost night
LIMIT_INSTALL=90 LIMIT_STEP=30 LIMIT_ENABLE=45
ms() { # ms MINUTES LOG ARG... — ./mediastack.sh ARG..., no input, its output in LOG; rc 124: out of time
    local m=$1 log=$2; shift 2
    timeout --kill-after=60 "$((m * 60))" ./mediastack.sh "$@" </dev/null > "$log" 2>&1
}
timed_out() { (( $1 == 124 || $1 == 137 )); }
PROBLEMS=()
problem() { PROBLEMS+=("$*"); say "  PROBLEM: $*"; }
unknown_fails() { grep -E '^([0-9:]+ )?FAIL ' "$1" | sed -E 's/^[0-9:]+ //' | grep -vE "$KNOWN" || true; }   # FILE -> its FAIL lines beyond the known

stack_containers() { sudo docker ps -aq --filter label=com.docker.compose.project=mediastack; }

containers_judge() { # EV — running, healthy (a starting one waited for, up to 4 min), none restarted
    local ev=$1 bad=""
    [[ -n "$(stack_containers)" ]] || { problem "containers: none"; return 0; }
    for _ in $(seq 1 24); do
        # shellcheck disable=SC2046  # the container ids, one word each
        sudo docker inspect --format '{{.Name}} {{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}-{{end}} {{.RestartCount}}' $(stack_containers) \
            | sed 's#^/##' > "$ev/containers.txt"
        grep -q ' starting ' "$ev/containers.txt" || break
        sleep 10
    done
    bad=$(awk '$2 != "running" || $3 == "unhealthy" || $3 == "starting" || $4 != 0' "$ev/containers.txt")
    [[ -z "$bad" ]] || problem "containers: $(tr '\n' ';' <<<"$bad")"
}

evidence_logs() { # EV — every stack container's last lines, kept before the nuke removes them
    local c; mkdir -p "$1/logs"
    for c in $(sudo docker ps -a --filter label=com.docker.compose.project=mediastack --format '{{.Names}}'); do
        # shellcheck disable=SC2024  # the evidence is the user's: written as them
        sudo docker logs --tail 300 "$c" > "$1/logs/$c.log" 2>&1 || true
    done
}

nuke_judge() { # EV — nothing of the stack's left
    local left=""
    [[ -z "$(stack_containers)" ]] || left+="containers "
    [[ -z "$(sudo docker network ls --format '{{.Name}}' | grep '^mediastack-' || true)" ]] || left+="networks($(sudo docker network ls --format '{{.Name}}' | grep '^mediastack-' | tr '\n' ' ')) "
    [[ -z "$(systemctl list-unit-files 'mediastack*' --no-legend 2>/dev/null)" ]] || left+="units($(systemctl list-unit-files 'mediastack*' --no-legend | awk '{print $1}' | tr '\n' ' ')) "
    ! getent group mediacenter >/dev/null || left+="group-mediacenter "
    local d; for d in config cache transcodes; do [[ ! -e "$REPO/$d" ]] || left+="$d/ "; done
    [[ -z "$left" ]] || problem "nuke left: $left"
}

reset_folder() { # the repo as cloned: what the install made inside it goes (the fixtures keep every root inside it)
    sudo rm -rf -- "$REPO/.env" "$REPO/local" "$REPO/data" "$REPO/backups" "$REPO/config" "$REPO/cache" "$REPO/transcodes"
}

judge_stack() { # EV TAG — doctor, wire --verify (and after the install: leak-test, containers)
    local ev=$1 tag=$2 rc f
    say "  doctor ($tag)"
    rc=0; ms "$LIMIT_STEP" "$ev/doctor-$tag.log" doctor || rc=$?
    ! timed_out "$rc" || problem "doctor ($tag): out of time"
    f=$(unknown_fails "$ev/doctor-$tag.log"); [[ -z "$f" ]] || problem "doctor ($tag): $(wc -l <<<"$f") FAIL line(s): $(head -3 <<<"$f" | tr '\n' '|')"
    say "  wire --verify ($tag)"
    rc=0; ms "$LIMIT_STEP" "$ev/verify-$tag.log" wire --verify || rc=$?
    # the would: lines themselves (its closing FAIL line says "the would: lines above" too)
    f=$(grep -E '^([0-9:]+ )?[[:space:]]*would:' "$ev/verify-$tag.log" | grep -vE "$KNOWN_DRIFT" || true)
    [[ -z "$f" ]] || problem "wire --verify ($tag): $(wc -l <<<"$f") drift line(s): $(head -3 <<<"$f" | tr '\n' '|')"
    # a non-zero exit passes only when the known drift explains it: no other drift, no other FAIL
    local other
    other=$(grep -E '^([0-9:]+ )?FAIL ' "$ev/verify-$tag.log" | grep -vE 'FAIL wire --verify: [0-9]+ drift' || true)
    if (( rc )) && { [[ -n "$f$other" ]] || ! grep -qE "$KNOWN_DRIFT" "$ev/verify-$tag.log"; }; then
        problem "wire --verify ($tag): exit $rc (verify-$tag.log)"
    fi
    [[ "$tag" == install ]] || return 0
    say "  leak-test"
    rc=0; ms "$LIMIT_STEP" "$ev/leak-test.log" leak-test || rc=$?
    { (( rc == 0 )) && grep -q 'OK leak-test passed' "$ev/leak-test.log"; } || problem "leak-test: not every check proven (exit $rc, leak-test.log)"
    say "  containers"
    containers_judge "$ev"
}

churn() { # EV SVC... — each disabled, then enabled again
    local ev=$1 s rc f; shift
    for s in "$@"; do
        say "  churn: disable $s"
        rc=0; ms "$LIMIT_STEP" "$ev/churn-disable-$s.log" disable "$s" || rc=$?
        (( rc == 0 )) || problem "disable $s: exit $rc (churn-disable-$s.log)"
        f=$(unknown_fails "$ev/churn-disable-$s.log"); [[ -z "$f" ]] || problem "disable $s: $(wc -l <<<"$f") FAIL line(s): $(head -2 <<<"$f" | tr '\n' '|')"
        say "  churn: enable $s"
        rc=0; ms "$LIMIT_ENABLE" "$ev/churn-enable-$s.log" enable "$s" || rc=$?
        (( rc == 0 )) || problem "enable $s: exit $rc (churn-enable-$s.log)"
        f=$(unknown_fails "$ev/churn-enable-$s.log"); [[ -z "$f" ]] || problem "enable $s: $(wc -l <<<"$f") FAIL line(s): $(head -2 <<<"$f" | tr '\n' '|')"
    done
    judge_stack "$ev" churn
    # what disable saved was put back: nothing waits in local/state/unwired
    if [[ -n "$(find local/state/unwired -name '*.json' 2>/dev/null)" ]]; then
        problem "churn: entries still saved, not put back: $(find local/state/unwired -name '*.json' -printf '%P ' 2>/dev/null)"
    fi
}

say "matrix: ${#PASSES[@]} pass(es) x $ROUNDS round(s): ${PASSES[*]} — evidence in $OUT"
: > "$SUMMARY"
overall=0 total=$(( ${#PASSES[@]} * ROUNDS )) n=0
for round in $(seq 1 "$ROUNDS"); do
for p in "${PASSES[@]}"; do
    n=$((n + 1)); ev=$OUT/r$round-$p; mkdir -p "$ev"; PROBLEMS=()
    last=0; (( n == total )) && last=1
    say "── [$n/$total] round $round, $p: $(sed -n '1s/^# matrix pass [^ ]* — //p' "$FIX/$p.answers")"
    t0=$(date +%s)

    ANS=$(umask 077; mktemp --suffix=.env "$REPO/answers-matrix.XXXXXX")   # answers*.env: git-ignored
    cat "$FIX/$p.answers" "$SECRETS" > "$ANS"
    say "  install (unattended)"
    rc=0; ms "$LIMIT_INSTALL" "$ev/install.log" install --answers "$ANS" || rc=$?
    rm -f "$ANS"; ANS=""
    # the answers refused (a wrong token, say): every pass would fail the same way
    stop=0; grep -q 'FAIL the answers file' "$ev/install.log" && { problem "install: the answers file was refused — the run stops: $(grep -A3 'FAIL the answers file' "$ev/install.log" | grep -E '^\s+\*' | sed -n '1,3p' | tr '\n' '|')"; stop=1; }
    if timed_out "$rc"; then problem "install: out of time ($LIMIT_INSTALL min)"; elif (( rc )); then problem "install: exit $rc (install.log)"; fi
    grep -qE 'OK All [0-9]+ steps done' "$ev/install.log" || problem "install: its steps did not all finish (install.log)"
    f=$(unknown_fails "$ev/install.log"); [[ -z "$f" ]] || problem "install: $(wc -l <<<"$f") FAIL line(s): $(head -3 <<<"$f" | tr '\n' '|')"

    if [[ -e .env ]]; then
        judge_stack "$ev" install
        ms "$LIMIT_STEP" "$ev/status.log" status || true
        read -r -a churn_svcs <<<"$(sed -n 's/^# churn: //p' "$FIX/$p.answers")"
        (( ${#churn_svcs[@]} == 0 )) || churn "$ev" "${churn_svcs[@]}"
    fi
    (( ${#PROBLEMS[@]} == 0 )) || evidence_logs "$ev"
    if [[ -d local/runs ]]; then cp -r local/runs "$ev/runs" 2>/dev/null || true; fi

    if (( last && KEEP_LAST )); then
        say "  kept standing (--keep-last)"
    else
        say "  nuke"
        rc=0; printf 'nuke mediastack\n' | timeout --kill-after=60 "$((LIMIT_STEP * 60))" ./mediastack.sh uninstall --nuke > "$ev/nuke.log" 2>&1 || rc=$?
        (( rc == 0 )) || problem "nuke: exit $rc (nuke.log)"
        nuke_judge "$ev"
        reset_folder
    fi

    mins=$(( ($(date +%s) - t0 + 59) / 60 ))
    verdict=PASS; (( ${#PROBLEMS[@]} == 0 )) || { verdict=FAIL; overall=1; }
    printf '%s r%d %-28s %3d min\n' "$verdict" "$round" "$p" "$mins" >> "$SUMMARY"
    (( ${#PROBLEMS[@]} == 0 )) || printf '       %s\n' "${PROBLEMS[@]}" >> "$SUMMARY"
    say "── $p: $verdict (${#PROBLEMS[@]} problem(s), $mins min)"
    (( ! stop )) || break 2
done
done

say "matrix done — $SUMMARY"
echo; cat "$SUMMARY"
exit $overall
