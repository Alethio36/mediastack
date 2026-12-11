#!/usr/bin/env bash
# check-core-names.sh — how often the core names a service: each name of a
# folder under services/ said in code (comments left out) in mediastack.sh and
# lib/*.sh. Every one is a place where adding or changing a service edits code
# the service does not own; wire from each folder's labels (MVP plan, 12b)
# brings it down. lib/migrations.sh is history and not counted.
#
# Report only, for now: it prints the count per file and the total, and exits
# 0. When 12b lands, the total becomes a ceiling that may only fall.
#
#   scripts/check-core-names.sh             the counts, most first
#   scripts/check-core-names.sh --names     and which names, per file
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

names=$(find services -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' | sort | paste -sd'|')
[[ -n "$names" ]] || { echo "check-core-names: no service folders found" >&2; exit 2; }

total=0
report=()
for f in mediastack.sh lib/*.sh; do
    [[ "$f" == lib/migrations.sh ]] && continue
    # code only: whole-line comments dropped, then a trailing " # …"
    hits=$(sed -E '/^[[:space:]]*#/d; s/[[:space:]]#[[:space:]].*$//' "$f" | grep -owE "$names" || true)
    n=$(grep -c . <<<"$hits" || true)
    (( n )) || continue
    total=$((total + n))
    line=$(printf '%5d  %s' "$n" "$f")
    [[ "${1:-}" == --names ]] && line+="  ($(sort <<<"$hits" | uniq -c | sort -rn | awk '{printf "%s%s×%s", (NR>1?", ":""), $2, $1}'))"
    report+=("$line")
done
printf '%s\n' "${report[@]}" | sort -rn
echo "check-core-names: the core names a service $total time(s) in code (report only — MVP plan, 12b)"
