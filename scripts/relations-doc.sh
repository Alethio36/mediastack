#!/usr/bin/env bash
# relations-doc.sh — the relations table in docs/adding-a-service.md, generated
# from lib/relations.tsv, so the docs cannot drift from the registry.
#
#   scripts/relations-doc.sh           rewrite the table between its markers
#   scripts/relations-doc.sh --check   exit 1 when the table is not what the registry says (check-registries)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
DOC=docs/adding-a-service.md
BEGIN='<!-- relations: generated from lib/relations.tsv by scripts/relations-doc.sh — edit the registry, not this table -->'
END='<!-- relations: end -->'
grep -qxF "$BEGIN" "$DOC" && grep -qxF "$END" "$DOC" || { echo "relations-doc: $DOC lacks the table's markers" >&2; exit 1; }
table=$(
    printf '| Relation | Shape | Providers used | Meaning |\n|---|---|---|---|\n'
    grep -vE '^(#|[[:space:]]*$)' lib/relations.tsv | while IFS=$'\t' read -r n sh ch st m; do
        if [[ "$ch" == one ]]; then
            if [[ "$st" == - ]]; then ch="one: the first in priority order"; else ch="one: \`$st\`, else the first in priority order"; fi
        else ch="every enabled one"; fi
        m=${m//|/\\|}
        printf '| `%s` | %s | %s | %s |\n' "$n" "$sh" "$ch" "$m"
    done
)
# the table through the environment, not -v (gawk and mawk read -v escapes differently: scripts/labels-doc.sh)
new=$(RD_TABLE="$table" awk -v b="$BEGIN" -v e="$END" '$0 == b { print; print ENVIRON["RD_TABLE"]; skip = 1; next } $0 == e { skip = 0 } !skip' "$DOC")
if [[ "${1:-}" == --check ]]; then
    [[ "$new" == "$(cat "$DOC")" ]] || { echo "relations-doc: the relations table in $DOC is not lib/relations.tsv's — run scripts/relations-doc.sh" >&2; exit 1; }
    exit 0
fi
printf '%s\n' "$new" > "$DOC"
