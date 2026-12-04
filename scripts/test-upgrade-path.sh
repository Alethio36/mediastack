#!/usr/bin/env bash
# test-upgrade-path.sh — an install of any past version upgrades straight to
# this one: no version needs stepping through, none can be missed. For every
# .env schema the repo's history has shipped (the newest .env.example of each),
# that .env goes through today's migrations in a scratch copy of the repo:
#   * every step runs, from its schema to this one (one missing or removed
#     breaks a chain somebody is still on)
#   * the result passes today's validation, and after provisioning's
#     self-heal (upgrade runs it) every service has its own UID
#   * no setting is left that today's schema does not know — a rename or a
#     removal without its migration (the setting silently stops working)
#   * the stack renders with it, through compose
# And what an install from before a change may still hold stays handled: every
# migration step, and each entry of the lists of what older versions left
# (NET_LEGACY, NOTIFY_LEGACY_TAGS).
# Needs the repo's history (CI checks out with fetch-depth: 0).
#
#   scripts/test-upgrade-path.sh     run (exit 1 on the first failed schema)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
repo=$PWD
[[ "$(git rev-parse --is-shallow-repository)" == false ]] || { echo "FAIL: a shallow clone has no past versions to upgrade from (fetch-depth: 0)" >&2; exit 1; }

# the newest .env.example of each schema the history shipped
declare -A at=()
while read -r c; do
    s=$(git show "$c:.env.example" 2>/dev/null | sed -n 's/^ENV_SCHEMA=//p'); s=${s:-0}   # no ENV_SCHEMA line: before schema 1
    [[ -n "${at[$s]:-}" ]] || at[$s]=$c   # git log lists the newest first
done < <(git log --format=%H -- .env.example)
cur=$(sed -n 's/^SCRIPT_SCHEMA=//p' mediastack.sh)

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
git ls-files -z | xargs -0 cp --parents -t "$work"
cd "$work"
sed '$d' mediastack.sh > .test-upgrade-path-lib.sh
# shellcheck disable=SC1091
source ./.test-upgrade-path-lib.sh
set +e +E; trap - ERR; trap 'rm -rf "$work"' EXIT
checks=0
fail_() { echo "FAIL: $*" >&2; exit 1; }

n=0
for s in $(printf '%s\n' "${!at[@]}" | sort -n); do
    (( s < cur )) || continue
    c=${at[$s]}; n=$((n + 1))
    rm -rf local custom; git -C "$repo" show "$c:.env.example" > .env
    # each step as a run runs it: set -e, called plainly (an || or a $( ) in a condition switches set -e off)
    (set -eE; trap on_err ERR; load_env) > log 2>&1; rc=$?
    (( rc == 0 )) || fail_ "schema $s (${c:0:7}): the migrations to $cur failed (exit $rc): $(cat log)"
    [[ "$(env_get ENV_SCHEMA)" == "$cur" ]] || fail_ "schema $s: ended at schema $(env_get ENV_SCHEMA), not $cur"
    # what upgrade's provision adds next: a UID for each service new since (a missing <SVC>_UPDATE reads as true)
    (set -eE; trap on_err ERR; _configure_selfheal) > log 2>&1; rc=$?
    (( rc == 0 )) || fail_ "schema $s: the new services' settings could not be added (exit $rc): $(cat log)"
    missing=$(comm -13 <(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' .env | sort -u) <(sed -n 's/^\([A-Z0-9_]*_UID\)=.*/\1/p' "$repo/.env.example" | sort -u))
    [[ -z "$missing" ]] || fail_ "schema $s (${c:0:7}): a service's UID missing after the upgrade (it would run as no user of its own): $(paste -sd' ' <<<"$missing")"
    # left over: a setting the schema does not know, or knows as retired (renamed or removed: its migration should have)
    orphans=$(comm -23 <(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' .env | sort -u) <(env_schema_known .env all | awk -F'\t' '$2 !~ /^retired/ { print $1 }' | sort -u))
    [[ -z "$orphans" ]] || fail_ "schema $s (${c:0:7}): settings today's schema does not know (or knows as retired), left by the migrations: $(paste -sd' ' <<<"$orphans")"
    # shellcheck disable=SC2034  # render's cache (the entrypoint)
    RENDERED_JSON=""
    (set -eE; trap on_err ERR; vpn_gen; render) > log 2>&1; rc=$?
    (( rc == 0 )) || fail_ "schema $s (${c:0:7}): the stack does not render with its migrated .env (exit $rc): $(cat log)"
    checks=$((checks + 1))
done
# what an install from before a change may still hold, never dropped: a list's entry stays for good
for f in "NET_LEGACY mediastack" "NOTIFY_LEGACY_TAGS activity"; do
    read -r var want <<<"$f"; declare -n arr=$var
    [[ " ${arr[*]} " == *" $want "* ]] || fail_ "$var lost '$want': an install from before the change still has it (keep it, dated)"
    unset -n arr
done
for (( i = 0; i < cur; i++ )); do declare -F "migrate_env_${i}_to_$((i + 1))" >/dev/null || fail_ "migrate_env_${i}_to_$((i + 1)) is gone: every install on schema $i is stuck"; done
(( n >= 50 )) || fail_ "only $n past schemas found in the history — a shallow or rewritten history tests nothing"
echo "OK upgrade path: $checks past schemas (0 to $((cur - 1))) each upgrade straight to $cur"
