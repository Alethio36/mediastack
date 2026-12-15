#!/usr/bin/env bash
# settled-live.sh — a second run changes nothing, checked on a RUNNING stack (not CI).
# First it settles the stack: [configure --answers FILE], up, wire, as they run
# every day. Then it runs each again:
#   configure, up   must leave .env, local/ (but its run records), the host
#                   files the stack places (lib/footprint.sh: units, sudoers,
#                   the panel's wrapper, fstab, audit rules, the service users)
#                   and every container (id, start time, restarts, state) as
#                   they were
#   wire            each family alone (`wire <family>`: its setup and every
#                   pair it is in), through scripts/dryrun-live.sh's wrappers
#                   for sudo, docker and curl, recording instead of blocking:
#                   a settled one writes nothing, and changes none of the above.
#                   The turns of families that write blind (their wire.tsv)
#                   run, unjudged: their writes, tagged with their turn, are
#                   left out.
# wire --verify asks a dry run whether anything would change; this asks the
# real run — a step that rewrites, restarts or re-creates every time is seen here.
#
#   scripts/settled-live.sh [--answers FILE]
#     --answers FILE   configure is part of it, from FILE (a private copy with
#                      START=no: this script runs the chain itself)
# Run it on the box, from the repo, in a terminal. Exit 0 = every second run
# changed nothing; 1 = one did (listed); 2 = it could not run (a first run failed).
set -eEuo pipefail
# never a silent stop: a snapshot's find failed on a folder the box lacks and the run just ended (Dec 2026)
trap 'echo "ERROR settled-live stopped at line $LINENO (exit $?): $BASH_COMMAND" >&2' ERR
cd "$(dirname "${BASH_SOURCE[0]}")/.."
answers=""
case "${1:-}" in
    "") ;;
    --answers) [[ -n "${2:-}" && -f "$2" ]] || { echo "ERROR --answers needs a file" >&2; exit 2; }; answers=$(realpath "$2") ;;
    *) echo "ERROR unknown argument '$1' (accepts: --answers FILE)" >&2; exit 2 ;;
esac
[[ -f .env ]] || { echo "ERROR no .env — this checks an installed stack" >&2; exit 2; }
[[ -t 0 ]] || { echo "ERROR run it in a terminal" >&2; exit 2; }
family() { local v; v=$(awk -F'\t' '$1 == "family" { print $2 }' "services/$1/wire.tsv"); echo "${v:-$1}"; }   # family SVC -> what its wire.tsv says it goes by
read -ra roles <<<"$(for f in services/*/wire.tsv; do d=${f%/wire.tsv}; family "${d##*/}"; done | sort -u | tr '\n' ' ')"   # the families `wire` takes
blind=" $(grep -lx 'blind' services/*/wire.tsv | sed -E 's|services/([^/]+)/wire.tsv|\1|' | while read -r d; do family "$d"; done | tr '\n' ' ') "   # each says so in its wire.tsv
(( ${#roles[@]} )) || { echo "ERROR no services/*/wire.tsv" >&2; exit 2; }
for t in sudo docker curl; do
    p=$(command -v "$t") || { echo "ERROR $t not found" >&2; exit 2; }
    export "DRYRUN_REAL_${t^^}=$p"
done
sudo -v

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
export DRYRUN_LOG="$work/writes" DRYRUN_TMP="$work" DRYRUN_RECORD=1; : > "$DRYRUN_LOG"
mkdir "$work/bin"
for t in sudo docker curl; do
    printf '#!/usr/bin/env bash\nexec %q --wrap %s "$@"\n' "$PWD/scripts/dryrun-live.sh" "$t" > "$work/bin/$t"
    chmod +x "$work/bin/$t"
done
if [[ -n "$answers" ]]; then
    ( umask 077; grep -v '^START=' "$answers" > "$work/answers.env"; echo START=no >> "$work/answers.env" )
fi

snapshot() { # what a settled run must leave as it was
    sha256sum .env
    # some of local/ is 0600; local/runs/ is every run's own record (lib/runs.sh)
    sudo find local -path local/runs -prune -o -type f -print0 | sort -z | sudo xargs -0r sha256sum
    local d dirs=()   # the ones this box has: auditd (rules.d) is not on every host
    for d in /etc/systemd/system /etc/sudoers.d /usr/local/bin /etc/audit/rules.d; do sudo test -d "$d" && dirs+=("$d"); done
    sudo find "${dirs[@]}" -maxdepth 1 \( -name 'mediastack*' -o -name olivetin-frontdoor \) -type f -print0 \
        | sort -z | sudo xargs -0r sha256sum
    sha256sum /etc/fstab
    getent group mediacenter || true
    local gid; gid=$(getent group mediacenter | cut -d: -f3 || true)
    [[ -z "$gid" ]] || awk -F: -v g="$gid" '$4 == g' /etc/passwd
    sudo docker ps -aq | xargs -r sudo docker inspect -f '{{.Name}} {{.Id}} {{.State.StartedAt}} {{.RestartCount}} {{.State.Status}}' | sort
}

ms() { # ms VERB ARG... — the verb for real, its output in $work/out; rc in $rc (JUDGED=ROLE: through the wrappers)
    rc=0
    if [[ -n "${JUDGED:-}" ]]; then PATH="$work/bin:$PATH" DRYRUN_TAG=$JUDGED ./mediastack.sh "$@" > "$work/out" 2>&1 < /dev/null || rc=$?
    else ./mediastack.sh "$@" > "$work/out" 2>&1 < /dev/null || rc=$?; fi
}
settle() { # settle VERB ARG... — a first run: it must pass, or nothing after it means anything
    echo "── settling: ./mediastack.sh $*"
    ms "$@"
    (( rc == 0 )) || { tail -20 "$work/out"; echo "ERROR settling: ./mediastack.sh $* failed (exit $rc) — fix that first" >&2; exit 2; }
}

fails=0
second() { # second VERB ARG... — a second run: it passes and changes nothing it was given to keep
    local tag="$*"
    snapshot > "$work/before"
    ms "$@"
    snapshot > "$work/after"
    if (( rc )); then echo "FAIL $tag: exit $rc"; tail -5 "$work/out" | sed 's/^/  /'; fails=$((fails + 1)); return 0; fi
    local bad=0
    if ! diff "$work/before" "$work/after" > "$work/diff"; then
        echo "FAIL $tag: a second run changed (< before, > after):"; sed 's/^/  /' "$work/diff"; bad=1
    fi
    if [[ -n "${JUDGED:-}" ]]; then
        local b; for b in $blind; do sed -i "/\[$b\] /d" "$DRYRUN_LOG"; done   # a blind turn's writes: run, not judged
        if [[ -s "$DRYRUN_LOG" ]]; then
            echo "FAIL $tag: a settled run wrote:"; sort "$DRYRUN_LOG" | uniq -c | sed 's/^/  /'; bad=1
        fi
    fi
    if (( bad )); then fails=$((fails + 1)); else echo "ok   $tag"; fi
}

if [[ -n "$answers" ]]; then settle configure --answers "$work/answers.env"; fi
settle up
settle wire

echo "── second runs"
if [[ -n "$answers" ]]; then second configure --answers "$work/answers.env"; fi
second up
for r in "${roles[@]}"; do
    : > "$DRYRUN_LOG"
    JUDGED=$r second wire "$r"
done

echo
if (( fails )); then echo "settled-live: $fails second run(s) not settled"; exit 1; fi
read -ra b <<<"$blind"
echo "settled-live: every second run changed nothing (their turns run, not judged — they write blind: ${b[*]})"
