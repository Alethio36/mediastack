#!/usr/bin/env bash
# check-commands.sh — docs/commands.md and the command registry (VERBS in
# mediastack.sh) say the same thing, so `help <command>` and the page never
# drift from what the dispatcher accepts:
#   * every command has a "### <command>" section, and no section names a
#     command that does not exist
#   * each section's first line is the registry's usage line, exactly
#   * every command but the Internal ones has an Examples block
#   * `help <command>` prints that section (one command, end to end)
#   * every `./mediastack.sh <command>` the code and the docs name exists
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

lib=$(mktemp .check-commands.XXXXXX)
trap 'rm -f "$lib"' EXIT
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"

doc=docs/commands.md
fails=0
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

declare -A known=()
for e in "${VERBS[@]}"; do
    v=${e%%~*}; known[$v]=1
    usage=$(cut -d'~' -f2 <<<"$e"); group=$(cut -d'~' -f4 <<<"$e")
    grep -qxF "### $v" "$doc" || { bad "'$v' has no '### $v' section in $doc"; continue; }
    first=$(awk -v h="### $v" '$0 == h { p = 1; next } p && NF { print; exit }' "$doc")
    [[ "$first" == "\`$usage\`" ]] || bad "'$v': its section's usage line is $first — the registry's is \`$usage\`"
    if [[ "$group" != Internal ]]; then
        awk -v h="### $v" '$0 == h { p = 1; next } p && /^##/ { exit } p' "$doc" | grep -x '\*\*Examples\*\*' >/dev/null \
            || bad "'$v': no **Examples** block"
    fi
done
while IFS= read -r v; do
    [[ -n "${known[$v]:-}" ]] || bad "$doc has a section for '$v', which is no command"
done < <(sed -n 's/^### //p' "$doc")

# every "./mediastack.sh <command>" the code and the docs tell someone to run
# names one that exists (doctor told people to run `restart`, which never did)
refs=0
while IFS= read -r m; do
    refs=$((refs + 1)); v=${m##* }
    [[ -n "${known[$v]:-}" ]] || bad "${m%%:./mediastack.sh*}: tells someone to run './mediastack.sh $v', which is no command"
done < <(grep -rnoE '\./mediastack\.sh [a-z][a-z0-9-]*' mediastack.sh lib services docs README.md)
(( refs > 100 )) || bad "only $refs references to commands found — the files were not read"

# help prints the section, end to end
out=$(bash mediastack.sh help disable 2>&1) || bad "help disable failed: $out"
[[ "$out" == *"disable <svc> [--purge [--yes]]"*"./mediastack.sh disable lidarr --purge"* ]] && ! grep -qxE '`+' <<<"$out" \
    || bad "help disable: not its section, or markdown fences left in: $out"
out=$(bash mediastack.sh help no-such-command 2>&1) && bad "help of an unknown command succeeded"
[[ "$out" == *"no command 'no-such-command'"* ]] || bad "help of an unknown command: $out"

# the list: one line a command, inside the terminal (found Dec 2026: a 200-column usage column, a wall of text); the internal ones only with --all
out=$(COLUMNS=80 bash mediastack.sh help 2>&1) || bad "help failed: $out"
long=$(LC_ALL=C.UTF-8; while IFS= read -r l; do (( ${#l} <= 80 )) || echo "$l"; done <<<"$out")   # characters, not bytes (… is three)
[[ -z "$long" ]] || bad "help: lines wider than the terminal (80): $long"
[[ "$out" == *"  uninstall "* && "$out" != *"vpn-watch"* ]] || bad "help: every command a line, the internal ones left out: $out"
out=$(COLUMNS=80 bash mediastack.sh help --all 2>&1) || bad "help --all failed"
[[ "$out" == *"  vpn-watch "* ]] || bad "help --all: the internal ones listed: $out"
# an unknown command: one line, what it may have meant, where the list is — never the whole list
out=$(bash mediastack.sh nuke 2>&1) && bad "an unknown command succeeded"
[[ "$(wc -l <<<"$out")" == 1 && "$out" == *"unknown command 'nuke' — did you mean: uninstall --nuke?"*"./mediastack.sh help"* ]] \
    || bad "an unknown command: one line naming what it may have meant: $out"
out=$(bash mediastack.sh stat 2>&1) || true
[[ "$out" == *"did you mean: status?"* ]] || bad "an unknown command, part of one's name: suggested: $out"

(( fails == 0 )) || { echo "check-commands: $fails problem(s)" >&2; exit 1; }
echo "OK commands: ${#VERBS[@]} commands, each with its section in $doc"
