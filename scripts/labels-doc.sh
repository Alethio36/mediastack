#!/usr/bin/env bash
# labels-doc.sh — the label table in docs/adding-a-service.md, generated from
# the catalogue (lib/labels.tsv), so the docs cannot drift from the code.
#
#   scripts/labels-doc.sh           rewrite the table between its markers
#   scripts/labels-doc.sh --check   exit 1 when the table is not what the catalogue says (check-registries)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
DOC=docs/adding-a-service.md
BEGIN='<!-- labels: generated from lib/labels.tsv by scripts/labels-doc.sh — edit the catalogue, not this table -->'
END='<!-- labels: end -->'
grep -qxF "$BEGIN" "$DOC" && grep -qxF "$END" "$DOC" || { echo "labels-doc: $DOC lacks the table's markers" >&2; exit 1; }
table=$(
    printf '| Label | Value | new-service | Meaning |\n|---|---|---|---|\n'
    grep -vE '^(#|[[:space:]]*$)' lib/labels.tsv | while IFS=$'\t' read -r l t a m; do
        t=${t//|/\\|}; m=${m//|/\\|}
        printf '| `%s` | `%s` | %s | %s |\n' "$l" "$t" "$a" "$m"
    done
)
# the table through the environment, not -v: awk reads escapes in a -v value, and gawk and mawk differ on "\|" (a cell's pipe) — CI's gawk dropped the backslash (found 10 Dec 2026)
new=$(LD_TABLE="$table" awk -v b="$BEGIN" -v e="$END" '$0 == b { print; print ENVIRON["LD_TABLE"]; skip = 1; next } $0 == e { skip = 0 } !skip' "$DOC")
if [[ "${1:-}" == --check ]]; then
    [[ "$new" == "$(cat "$DOC")" ]] || { echo "labels-doc: the label table in $DOC is not lib/labels.tsv's — run scripts/labels-doc.sh" >&2; exit 1; }
    exit 0
fi
printf '%s\n' "$new" > "$DOC"
