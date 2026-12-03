#!/usr/bin/env bash
# ci-local.sh — every step of .github/workflows/lint.yml, here, as CI runs it:
# each step's run: in its own `bash -eo pipefail` from the repo root, stdin
# closed (a test that reads it once ate a local loop's list: docs/watchlist.md),
# in the workflow's order. Read from the workflow itself, so a step added
# there runs here too — a hand-picked list missed gen-answers.sh --check, and
# CI stayed red for three pushes (2 Dec 2026).
#
# Unlike CI it goes on past a failure and lists them all at the end
# (--fail-fast stops at the first, as CI does). Three kinds of step are not
# run as written, each said in its line:
#   * GitHub's ${{ … }} values: a push's — event push, the previous tip
#     --base (default: what this branch has not pushed yet, @{upstream}),
#     no base branch;
#     a step naming any other is skipped
#   * a package install (apt-get install): not run — each package is checked
#     to be here, a missing one a failure that names it
#   * the render on the oldest compose (COMPOSE_MIN): CI installs that compose
#     over root's; here it runs only when this machine's compose is that one
#
#   scripts/ci-local.sh                 every step (exit 1 if any failed)
#   scripts/ci-local.sh --fail-fast     stop at the first failure, as CI does
#   scripts/ci-local.sh --only REGEX    the steps whose name matches
#   scripts/ci-local.sh --base REF      the schema-bump step diffs REF..HEAD
#   scripts/ci-local.sh --list          the steps, numbered, nothing run
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

WF=${CI_LOCAL_WORKFLOW:-.github/workflows/lint.yml}   # CI_LOCAL_WORKFLOW: scripts/test-ci-local.sh alone
FAST=0 ONLY="" BASE="" LIST=0
while (( $# )); do
    case "$1" in
        --fail-fast) FAST=1 ;;
        --only) [[ -n "${2:-}" ]] || { echo "usage: --only REGEX" >&2; exit 2; }; ONLY=$2; shift ;;
        --base) [[ -n "${2:-}" ]] || { echo "usage: --base REF" >&2; exit 2; }; BASE=$2; shift ;;
        --list) LIST=1 ;;
        *) echo "usage: $0 [--fail-fast] [--only REGEX] [--base REF] [--list]" >&2; exit 2 ;;
    esac
    shift
done
[[ -f "$WF" ]] || { echo "ci-local: no workflow at $WF" >&2; exit 2; }

D=$(mktemp -d); trap 'rm -rf "$D"' EXIT

# ---- the steps: NN.name and NN.sh for each step with a run: ----
# A step starts at "      - " (six spaces, the steps list); its run is one
# line ("run: cmd") or a block ("run: |", then lines indented past it).
awk -v d="$D" '
    function flush() { if (name != "" && body != "") { n++; f = sprintf("%s/%03d", d, n); printf "%s\n", name > (f ".name"); printf "%s", body > (f ".sh"); close(f ".name"); close(f ".sh") }
                       name = ""; body = ""; inrun = 0 }
    /^      - / { flush(); line = $0; sub(/^      - /, "        ", line); $0 = line; stepped = 1 }
    !stepped { next }
    inrun {
        if ($0 ~ /^[[:space:]]*$/) { body = body "\n"; next }
        match($0, /^ */); if (RLENGTH > runind) { body = body substr($0, runind + 3) "\n"; next }
        inrun = 0
    }
    /^        name: / { name = substr($0, 15); next }
    /^        run: *\|[[:space:]]*$/ { inrun = 1; runind = 8; next }
    /^        run: / { body = substr($0, 14) "\n"; next }
    END { flush() }' "$WF"
mapfile -t STEPS < <(find "$D" -name '*.sh' | sort | sed 's/\.sh$//')
(( ${#STEPS[@]} )) || { echo "ci-local: no step with a run: found in $WF" >&2; exit 2; }

if (( LIST )); then
    for s in "${STEPS[@]}"; do printf '%3d  %s\n' "$((10#${s##*/}))" "$(cat "$s.name")"; done
    exit 0
fi

# ---- GitHub's values, as a push gives them ----
if [[ -z "$BASE" ]]; then BASE=$(git rev-parse -q --verify '@{upstream}' 2>/dev/null || git rev-parse HEAD); fi
git cat-file -e "$BASE^{commit}" 2>/dev/null || { echo "ci-local: --base $BASE is not a commit here" >&2; exit 2; }
expr_sub() { # stdin: a step's body -> GitHub's values a push gives, filled in
    sed -e 's/\${{ *github\.event_name *}}/push/g' -e "s/\${{ *github\.event\.before *}}/$(git rev-parse "$BASE")/g" \
        -e 's/\${{ *github\.base_ref *}}//g'   # a push has no base branch (a pull request's)
}

compose_min() { sed -n 's/^COMPOSE_MIN=\([0-9.]*\).*/\1/p' lib/lifecycle.sh; }
compose_here() { local v; v=$(sudo docker compose version --short 2>/dev/null) || return 0; echo "${v#v}"; }

# ---- run ----
pass=0 failed=() skipped=0
for s in "${STEPS[@]}"; do
    name=$(cat "$s.name"); body=$(cat "$s.sh")
    [[ -z "$ONLY" || "$name" =~ $ONLY ]] || continue
    why=""
    if [[ "$body" == *'${{'* ]]; then
        body=$(expr_sub <<<"$body")
        [[ "$body" != *'${{'* ]] || why="needs GitHub's own values ($(grep -o '\${{[^}]*}}' <<<"$body" | sed -n 1p))"
    fi
    if [[ -z "$why" && "$body" == *"apt-get install"* ]]; then
        # the packages it installs: here, or a failure naming them
        miss=""
        for p in $(grep -o 'apt-get install.*' <<<"$body" | sed 's/apt-get install//; s/[<>|&;].*//' \
                   | awk '{ for (i = 1; i <= NF; i++) { if ($i ~ /^-[otc]$/) { i++; continue } if ($i !~ /^-/) print $i } }'); do   # -o/-t/-c take a value
            command -v "$p" >/dev/null || miss+="$p "
        done
        if [[ -n "$miss" ]]; then printf 'FAIL       %s — install %s(CI installs it here)\n' "$name" "$miss"; failed+=("$name: install ${miss% }")
            (( FAST )) && break; continue; fi
        printf 'ok         %s — installed already\n' "$name"; pass=$((pass + 1)); continue
    fi
    if [[ -z "$why" && "$body" == *COMPOSE_MIN* && "$body" == *cli-plugins* ]]; then
        have=$(compose_here)
        if [[ "$have" == "$(compose_min)" ]]; then body="scripts/test-render.sh"   # this compose is the oldest: the step's test, as is
        else why="CI installs compose $(compose_min) for it; this machine has ${have:-none}"; fi
    fi
    if [[ -n "$why" ]]; then printf 'SKIP       %s — %s\n' "$name" "$why"; skipped=$((skipped + 1)); continue; fi
    printf '%s\n' "$body" > "$s.run"
    t0=$SECONDS
    if bash --noprofile --norc -eo pipefail "$s.run" > "$s.log" 2>&1 </dev/null; then
        printf 'PASS %4ss  %s\n' "$((SECONDS - t0))" "$name"; pass=$((pass + 1))
    else
        printf 'FAIL %4ss  %s\n' "$((SECONDS - t0))" "$name"; failed+=("$name")
        tail -n 25 "$s.log" | sed 's/^/    | /'
        (( FAST )) && break
    fi
done

echo
if (( ${#failed[@]} )); then
    echo "ci-local: ${#failed[@]} step(s) failed, $pass passed, $skipped skipped:"
    printf '  - %s\n' "${failed[@]}"
    exit 1
fi
echo "OK ci-local: $pass step(s) passed, $skipped skipped (each said above)"
