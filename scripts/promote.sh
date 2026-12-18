#!/usr/bin/env bash
# promote.sh [COMMIT] — fast-forward stable to unstable's tip, or to COMMIT
# (a commit on unstable: what an overnight tested, when unstable has moved on
# since), once CI is green on it.
# stable's bar is "CI green on exactly what is promoted"; this makes the bar
# mechanical instead of a glance at the Actions tab. Standalone on purpose:
# it runs on the git authority, not a stack host (Git Bash on Windows is
# enough: bash, git, curl — no jq, no docker). The API is called signed in
# when it can be — GITHUB_TOKEN, else gh's login (gh auth login) — since the
# anonymous limit (60 calls an hour) runs out over a few promotes in an hour.
# The token goes to curl in a file of its own, never on its command line.
set -euo pipefail
die() { echo "promote: $*" >&2; exit 1; }
cd "$(dirname "${BASH_SOURCE[0]}")/.."

repo=$(git config --get remote.origin.url | sed -E 's#.*github\.com[:/]##; s#\.git$##')   # as configured (insteadOf not applied)
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "origin is not a GitHub repo: $repo"
(( $# <= 1 )) || die "usage: promote.sh [COMMIT] — one commit on unstable, or none for its tip"
# a hash only: a name could be a branch that moves, an option is not a commit
[[ $# == 0 || "$1" =~ ^[0-9a-f]{7,40}$ ]] || die "not a commit hash: $1 — usage: promote.sh [COMMIT]"
git fetch -q origin
tip=$(git rev-parse origin/unstable)
[[ "$(git rev-parse unstable 2>/dev/null)" == "$tip" ]] \
    || die "local unstable is not origin/unstable — push what is unpushed, or pull, then retry"
sha=$tip
if (( $# )); then
    sha=$(git rev-parse -q --verify "$1^{commit}") || die "no commit $1 here — fetch, or check the hash"
    git merge-base --is-ancestor "$sha" "$tip" || die "${sha:0:7} is not on unstable — only what unstable holds is promoted"
fi
if [[ "$(git rev-parse origin/stable)" == "$sha" ]]; then echo "stable already is ${sha:0:7}"; exit 0; fi
git merge-base --is-ancestor origin/stable "$sha" \
    || die "stable is not behind ${sha:0:7} — only a fast-forward promotes; reconcile the branches first"

token=${GITHUB_TOKEN:-}; via=GITHUB_TOKEN
if [[ -z "$token" ]] && command -v gh >/dev/null; then token=$(gh auth token 2>/dev/null) || token=""; via="gh's login"; fi
auth=()
if [[ -n "$token" ]]; then
    hdr=$(mktemp); trap 'rm -f "$hdr"' EXIT; chmod 600 "$hdr"
    printf 'Authorization: Bearer %s\n' "$token" > "$hdr"; unset token
    auth=(-H "@$hdr"); echo "GitHub API signed in ($via)"
else
    echo "GitHub API anonymous (60 calls an hour) — gh auth login, or GITHUB_TOKEN, lifts that"
fi
checks_get() { # the check runs of $sha into $json — a call that fails is tried again: Git Bash's curl
    # now and then cannot start its name lookup ("getaddrinfo() thread failed to start", found three
    # times on the workstation, Dec 2026) and one such blip stopped a promote while CI was still running;
    # 30s apart, since five tries 10s apart all failed in one burst (10 Dec 2026)
    local try rc
    for (( try = 1; try <= 5; try++ )); do
        rc=0; json=$(curl -sS -H 'Accept: application/vnd.github+json' "${auth[@]}"             "https://api.github.com/repos/$repo/commits/$sha/check-runs?per_page=100") || rc=$?
        (( rc )) || return 0
        (( try < 5 )) && { echo "  GitHub unreachable (curl exit $rc) — trying again ($try/5)"; sleep "${PROMOTE_RETRY_SLEEP:-30}"; }
    done
    die "GitHub API unreachable (curl exit $rc, 5 tries) — nothing promoted; run this again"
}
count() { awk -v p="$1" '$0 ~ p { n++ } END { print n + 0 }' <<<"$json"; }   # awk: a zero count is not a failure (grep | wc is, under pipefail)
echo "waiting for CI on ${sha:0:7} ($(git log -1 --format=%s "$sha"))"
POLL=${PROMOTE_POLL_SLEEP:-30}
# up to 45 minutes, one call per 30s: a full CI run takes over 20 (10 Dec 2026, once no step stopped it early)
for (( i = 0; i < 90; i++ )); do
    checks_get
    grep -q '"message": *"API rate limit' <<<"$json" && die "GitHub API rate limit hit — sign in (gh auth login, or set GITHUB_TOKEN), or retry within the hour"
    total=$(awk '/"total_count":/ { gsub(/[^0-9]/, ""); print; exit }' <<<"$json")
    if (( ${total:-0} == 0 )); then echo "  no CI run registered yet"; sleep "$POLL"; continue; fi
    bad=$(count '"conclusion": *"(failure|cancelled|timed_out|action_required|startup_failure)"')
    (( bad == 0 )) || die "CI is RED on ${sha:0:7} — see https://github.com/$repo/commit/$sha/checks — nothing promoted"
    done_n=$(count '"status": *"completed"')
    good=$(count '"conclusion": *"success"')
    if (( done_n >= total && good >= total )); then
        echo "CI green: $good/$total check(s) on ${sha:0:7}"
        git checkout -q -B stable origin/stable
        git merge -q --ff-only "$sha"
        # a failed push (a dropped SSH session) leaves you on unstable, as you started
        if ! git push origin stable; then
            git checkout -q unstable
            die "pushing stable failed (above) — GitHub's stable is unchanged; you are back on unstable. Run this again."
        fi
        git checkout -q unstable
        echo "stable -> ${sha:0:7}"
        exit 0
    fi
    echo "  $done_n/$total complete"; sleep "$POLL"
done
die "CI still running after 45 minutes — nothing promoted; run this again"
