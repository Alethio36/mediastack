#!/usr/bin/env bash
# test-promote.sh — scripts/promote.sh on a throwaway repo pair (GitHub only
# by name: git's insteadOf points it at a local bare repo; curl is a stub):
#   * CI green: stable fast-forwarded to unstable and pushed; you end on unstable
#   * promote.sh COMMIT: stable to that commit on unstable (not its tip), CI
#     read for that commit; one not on unstable, a name or two of them: refused,
#     nothing promoted (found 17 Dec 2026: stable was pushed by hand for want of it)
#   * the push of stable fails (found live Nov 2026: a dropped SSH session):
#     it says so, GitHub's stable is unchanged, and you end on unstable
#   * GitHub unreachable for a call (Git Bash's curl): tried again, up to five
#     times; unreachable throughout: nothing promoted
#   * CI still running: it waits up to 45 minutes (90 calls), then promotes nothing
#   * signed in from GITHUB_TOKEN, else gh's login, else anonymous — the
#     token reaches curl in a file, never on its command line (found Dec 2026:
#     anonymous calls ran out over a few promotes in an hour)
#
#   scripts/test-promote.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
unset GITHUB_TOKEN   # the caller's own stays out of this
checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=stable "$@"; }
g init -q --bare "$T/origin.git"
g init -q "$T/work"; cd "$T/work"
git config url."$T/origin.git".insteadOf https://github.com/acme/demo.git
git remote add origin https://github.com/acme/demo.git
mkdir scripts; cp "$OLDPWD/scripts/promote.sh" scripts/
g add -A; g commit -qm base; git push -q origin HEAD:stable HEAD:unstable 2>/dev/null
g checkout -qb unstable --track origin/unstable 2>/dev/null || g checkout -q unstable
echo x > f; g add f; g commit -qm change; git push -q origin unstable 2>/dev/null
mkdir -p "$T/bin"; printf '#!/usr/bin/env bash\necho %s\n' "'{\"total_count\": 1, \"status\": \"completed\", \"conclusion\": \"success\"}'" > "$T/bin/curl"; chmod +x "$T/bin/curl"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"; chmod +x "$T/bin/gh"   # not logged in (the real gh stays out of this)

# the push of stable fails: refused by the origin
printf '#!/bin/sh\nwhile read o n r; do [ "$r" = refs/heads/stable ] && exit 1; done; exit 0\n' > "$T/origin.git/hooks/pre-receive"; chmod +x "$T/origin.git/hooks/pre-receive"
out=$(PATH="$T/bin:$PATH" bash scripts/promote.sh 2>&1) && fail_ "a failed push: promote fails"; pass
[[ "$(git rev-parse --abbrev-ref HEAD)" == unstable ]] || fail_ "a failed push: back on unstable ($(git rev-parse --abbrev-ref HEAD))"; pass
[[ "$out" == *"pushing stable failed"*"back on unstable"* ]] || fail_ "and it says so: $out"; pass
[[ "$(git --git-dir="$T/origin.git" rev-parse stable)" != "$(git rev-parse unstable)" ]] || fail_ "GitHub's stable is unchanged"; pass

# GitHub unreachable now and then (Git Bash's curl, Dec 2026): tried again; unreachable throughout: nothing promoted
rm "$T/origin.git/hooks/pre-receive"
good=$(cat "$T/bin/curl")
printf '#!/usr/bin/env bash\nexit 2\n' > "$T/bin/curl"
out=$(PATH="$T/bin:$PATH" PROMOTE_RETRY_SLEEP=0 bash scripts/promote.sh 2>&1) && fail_ "unreachable throughout: promote fails"; pass
[[ "$out" == *"(4/5)"*"5 tries"*"nothing promoted"* && "$(git --git-dir="$T/origin.git" rev-parse stable)" != "$(git rev-parse unstable)" ]] \
    || fail_ "unreachable throughout: five tries, then it says nothing was promoted: $out"; pass
printf '#!/usr/bin/env bash\nn=$(cat %q 2>/dev/null || echo 0); echo $((n + 1)) > %q\n(( n >= 2 )) || exit 2\n%s\n' "$T/tries" "$T/tries" "$(tail -1 <<<"$good")" > "$T/bin/curl"
git checkout -q unstable

# CI green (after two failed calls), the push goes through
PATH="$T/bin:$PATH" PROMOTE_RETRY_SLEEP=0 bash scripts/promote.sh > "$T/out" 2>&1 || fail_ "green: promoted — $(cat "$T/out")"; pass
[[ "$(git --git-dir="$T/origin.git" rev-parse stable)" == "$(git rev-parse unstable)" && "$(git rev-parse --abbrev-ref HEAD)" == unstable ]] \
    || fail_ "green: stable is unstable's tip, you end on unstable"; pass
[[ "$(cat "$T/tries")" == 3 && "$(grep -c 'trying again' "$T/out")" == 2 ]] || fail_ "two failed calls, each said and tried again: $(cat "$T/out")"; pass

# signed in: GITHUB_TOKEN first, else gh's login; the token never on curl's command line
spy() { printf '#!/usr/bin/env bash\nfor a; do printf "%%s\\n" "$a" >> %q; [[ $a == @* ]] && cat "${a#@}" >> %q; done\n%s\n' "$T/args" "$T/hdrs" "$1" > "$T/bin/curl"; chmod +x "$T/bin/curl"; }
reset_() { g push -q --force origin "$(git rev-parse unstable)~1:stable" 2>/dev/null; rm -f "$T/args" "$T/hdrs"; }
reset_; spy "$(tail -1 <<<"$good")"
out=$(PATH="$T/bin:$PATH" GITHUB_TOKEN=tok-from-env bash scripts/promote.sh 2>&1) || fail_ "GITHUB_TOKEN: promoted — $out"; pass
[[ "$out" == *"signed in (GITHUB_TOKEN)"* ]] && grep -qx 'Authorization: Bearer tok-from-env' "$T/hdrs" && ! grep -q tok-from-env "$T/args" \
    || fail_ "GITHUB_TOKEN: sent in a header file, not on the command line: $out / $(cat "$T/args")"; pass
printf '#!/bin/sh\n[ "$*" = "auth token" ] && echo tok-from-gh\n' > "$T/bin/gh"
reset_
out=$(PATH="$T/bin:$PATH" bash scripts/promote.sh 2>&1) || fail_ "gh: promoted — $out"; pass
[[ "$out" == *"signed in (gh's login)"* ]] && grep -qx 'Authorization: Bearer tok-from-gh' "$T/hdrs" && ! grep -q tok-from-gh "$T/args" \
    || fail_ "gh's login: used when GITHUB_TOKEN is unset, in a header file: $out / $(cat "$T/args")"; pass
[[ -e "$(awk '/^@/ && !n { n = 1; print substr($0, 2) }' "$T/args")" ]] && fail_ "the header file is removed afterwards"; pass
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"
reset_; spy "echo '{\"message\": \"API rate limit exceeded for 1.2.3.4.\"}'"
out=$(PATH="$T/bin:$PATH" bash scripts/promote.sh 2>&1) && fail_ "rate limited: promote fails"; pass
[[ "$out" == *"GitHub API anonymous"*"rate limit hit"*"gh auth login"* && ! -s "$T/hdrs" ]] || fail_ "anonymous, rate limited: says how to sign in: $out"; pass

# promote.sh COMMIT: a commit behind unstable's tip, CI read for it; not on unstable, or not a hash: refused
reset_; spy "$(tail -1 <<<"$good")"
echo y > f2; g add f2; g commit -qm later; git push -q origin unstable 2>/dev/null
mid=$(git rev-parse unstable~1)
out=$(PATH="$T/bin:$PATH" bash scripts/promote.sh "${mid:0:9}" 2>&1) || fail_ "COMMIT: promoted — $out"; pass
[[ "$(git --git-dir="$T/origin.git" rev-parse stable)" == "$mid" && "$(git rev-parse --abbrev-ref HEAD)" == unstable ]] \
    && grep -q "commits/$mid/check-runs" "$T/args" || fail_ "COMMIT: stable is that commit, not the tip; its CI read: $out"; pass
g checkout -qb side "$mid~1"; echo z > f3; g add f3; g commit -qm side; off=$(git rev-parse side); g checkout -q unstable
st=$(git --git-dir="$T/origin.git" rev-parse stable)
for a in "$off" unstable "--help" "$mid $mid"; do
    # shellcheck disable=SC2086  # "$mid $mid": two arguments on purpose
    out=$(PATH="$T/bin:$PATH" bash scripts/promote.sh $a 2>&1) && fail_ "refused: $a"
    [[ "$(git --git-dir="$T/origin.git" rev-parse stable)" == "$st" ]] || fail_ "refused, stable unchanged: $a"
done; pass
[[ "$out" == *"usage: promote.sh [COMMIT]"* ]] || fail_ "two commits: says how to call it: $out"; pass
[[ "$(PATH="$T/bin:$PATH" bash scripts/promote.sh "$off" 2>&1)" == *"is not on unstable"* ]] || fail_ "off unstable: says so"; pass

# CI still running throughout: 90 calls (45 minutes at 30s), then nothing promoted
reset_; spy "echo '{\"total_count\": 1, \"status\": \"in_progress\", \"conclusion\": null}'"
out=$(PATH="$T/bin:$PATH" PROMOTE_POLL_SLEEP=0 bash scripts/promote.sh 2>&1) && fail_ "still running: promote fails"; pass
[[ "$out" == *"after 45 minutes"*"nothing promoted"* && "$(grep -c 'check-runs' "$T/args")" == 90 \
    && "$(git --git-dir="$T/origin.git" rev-parse stable)" != "$(git rev-parse unstable)" ]] \
    || fail_ "still running: 90 calls, then it says nothing was promoted ($(grep -c 'check-runs' "$T/args") calls): ${out: -200}"; pass

echo "test-promote: $checks checks passed"
