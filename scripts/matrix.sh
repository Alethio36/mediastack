#!/usr/bin/env bash
# matrix.sh — installs on a TEST BOX, one configuration after another: each
# answers file in scripts/fixtures/matrix/ is installed unattended, judged,
# nuked, and the folder reset for the next (docs/roadmap.md: finding hidden
# service dependencies, layer 3). Each pass is judged on:
#   * install: exit 0, all its steps done, no FAIL line beyond the known ones
#   * doctor: no failure beyond the known ones, read from its record
#     (local/doctor-latest.json): written by that run, complete, and holding
#     exactly the FAIL lines its screen showed
#   * wire --verify: nothing it would change, exit 0
#   * leak-test: every check proven
#   * containers: every one running, none unhealthy, none restarted
#   * churn (a fixture's "# churn: SVC..." line): each disabled, then enabled
#     again — every step exit 0, and doctor and wire --verify as above after
#     it (what disable took out is put back, nothing drifts)
#   * upgrade (a fixture's "# from: REF" line): the stack installed at REF
#     (origin/stable: what everyone on stable runs; that install judged on
#     finishing only, its FAIL lines a note in the summary), then
#     `./mediastack.sh upgrade` to the version under test — exit 0, applied to the running
#     stack, no FAIL beyond the known, HEAD the version under test, .env at
#     its schema, the version applied recorded; then judged as an install is
#     (doctor, wire --verify, leak-test, containers). The pull is from this
#     clone's own branch, never the network: the version under test exactly
#   * nuke: exit 0, and nothing of the stack's left — no container, network,
#     volume, unit, failed unit, timer stamp or running mediastack.sh of its
#     (a host left unclean gets one nuke more, and the run stops if that
#     does not clean it); nothing the footprint registry lists (nuke's own
#     closing check, lib/footprint.sh: units, sudoers, users, packages…);
#     nothing in /etc changed by the pass (every file's checksum and every
#     path, before the pass and after its nuke — KNOWN_ETC names the
#     expected); and the folder reset to a clean clone (git status
#     --porcelain --ignored empty: custom/ included, which a list missed)
# It runs from its own copy ($OUT/tool: this script and the fixtures) and
# installs into this folder: a pass that checks out another version of the
# repo here cannot replace the script that runs it. It starts only from a
# clean clone, and a folder that cannot be reset to one stops the run — the
# next pass would start from what this one left.
# Every step has a time limit: a step that hangs is a problem, and the run
# goes on to the next pass. --rounds N runs the whole set N times (a race or
# a flaky wait shows up in one round, not the other). --until HH:MM runs
# rounds until then instead — a time earlier than now is tomorrow's — and
# never starts a pass it does not expect to finish by then (its own last
# time this run, else the longest so far, else 45 minutes): the box is clean
# when you come back. --first NAME,... runs those passes first in every round
# (what the batch under test touches: its evidence arrives first).
# scripts/matrix.sh --stop ends a running one after its current pass; --stop --now
# ends it at once and leaves the box clean: the run and every step it started
# stopped (its own session: a step under timeout is in a process group of its
# own), its exit taking down its disks and its sudoers drop-in, then the stack
# nuked and the folder reset to the run's start; a run that died without an end
# (a power cut, a kill -9) is cleaned up the same way, nothing killed. The
# summary ends with each pass's tally across rounds ("2 of 3 PASS").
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
# A pass with the portal and Traefik (its fixture says "# needs: edge") also
# needs a domain and a certificate: --edge FILE, mode 600, answers lines too —
#   STACK_DOMAIN=media.example.com
#   TLS_SOURCE=own
#   TLS_CERT_FILE=/home/you/matrix-certs/fullchain.pem
#   TLS_KEY_FILE=/home/you/matrix-certs/privkey.pem
# — a real certificate for the domain and its wildcard, made once and reused:
# a pass asking Let's Encrypt for one each would meet its weekly limit, and
# staging's is refused by the apps that check the portal's certificate. The
# domain's names must lead to this box. Without --edge those passes are left
# out (said at the start); naming one in --only without it is refused.
# A pass that runs the Cloudflare tunnel ("# needs: tunnel") needs --tunnel
# FILE the same way: a CLOUDFLARE_TUNNEL_TOKEN line for a tunnel of the test
# box's own — never production's, whose names would then lead here.
#
# --long is the long validation run (docs/design-stress.md, section 2): after
# its churn, each pass also lives two simulated nights (scripts/soak.sh --days
# 2: the update and backup nights, the clock moved, judged after each) and
# then the disturbances that apply to it (scripts/chaos-live.sh --unattended:
# each judged by its own outcome — contained, reported, recovered on its own).
# A failure in either is the pass's problem; its logs are nights.log and
# disturbances.log. Without --long a pass is what it always was.
#
# --notify FILE tells a Discord channel how the run goes: started, each pass's
# verdict (a failed one with its problems), and the end with what is owed. FILE
# is mode 600 with one line, DISCORD_WEBHOOK=https://discord.com/api/webhooks/…
# — the webhook never reaches a command line. The start's message is sent from
# your terminal: a webhook that refuses stops the run there. Later, a post that
# fails is said in progress.log, and the run goes on (the passes are judged,
# not the posts).
#
# The ledger (results.tsv in the run's folder): every piece of every pass —
# install, upstream, churn, nights, each disturbance (disturb:<name>), nuke —
# a line with its verdict (PASS, FAIL, NOT-RUN: a disturbance a failure before
# it left unreached, N/A: one that does not apply to the pass) and the commit
# it ran on; the newest line of a piece is its verdict. A run of days need
# never be run again for a few failures:
#   --rerun DIR      only what DIR's ledger owes: each pass's failed and
#                    unreached pieces (an install again first: there must be a
#                    stack to judge; nights and other disturbances not), and
#                    the passes a change since touched — a service's own
#                    folder: the passes that run it (install and churn again);
#                    shared code (lib/, the entrypoint, the compose files):
#                    the final short run over every pass is owed, said, never
#                    started on its own (docs/testing.md, "Fixing during
#                    validation"). Its lines go into DIR's ledger too.
#   --disturb A,B    only those disturbances (implies --long, no nights)
#   --status DIR     what DIR's ledger says: each pass's pieces, what is owed
#
# The passes are the hand-picked ones (01-…) and the generated ones (g01-…,
# scripts/gen-pairs.sh: every pair of choices together at least once,
# docs/design-stress.md). --household FILE adds one more: your own answers
# file, kept outside the repo (mode 600), with the test box's domain,
# certificate, tunnel, VPN login and folders in place of yours — the configuration
# that will be lived in, checked before the night by the preflight too.
#
# Started in your terminal, it checks the first pass's answers with your
# secrets through the real questionnaire (a wrong token fails then, not every
# pass overnight), asks sudo once, then goes on detached: the prompt comes
# back and the session may close. A sudoers drop-in
# (/etc/sudoers.d/zz-mediastack-matrix: this user, no password) lets the
# detached passes use sudo — a sudo ticket is tied to the terminal — and it is
# removed when the run ends, however it ends (a power cut leaves it, and the
# stack, the disks, the folder: --stop --now cleans up a run that died without
# an end). Nothing asks after that.
# It starts only on a box with no stack (a clean clone, no stack container), keeps
# the pulled images between passes (Docker Hub's limits; nuke keeps them
# too), and ends with the box as it found it unless --keep-last leaves the
# last install standing.
#
#   scripts/matrix.sh --test-box --secrets FILE [--edge FILE] [--tunnel FILE] [--household FILE] [--long] [--only NAME,...] [--rounds N] [--keep-last]
#   scripts/matrix.sh --test-box --secrets FILE [--edge FILE] [--household FILE] --rerun DIR    only what DIR still owes
#   ... [--notify FILE]                           each pass's verdict to a Discord channel
#   scripts/matrix.sh --status DIR                what a run's ledger says, and what is owed
#   scripts/matrix.sh --list                      the passes, and what each covers
set -euo pipefail
SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ -n "${MATRIX_CHILD:-}" ]]; then
    REPO=${MATRIX_STACK:?the detached run is told the folder of the stack}; FIX=$SELF_DIR/fixtures   # its own copy
else
    REPO=$(cd "$SELF_DIR/.." && pwd); FIX=$REPO/scripts/fixtures/matrix
fi
cd "$REPO"
# where the run starts: every reset comes back to it (an upgrade pass checks out an older version)
START_SHA=$(git -C "$REPO" rev-parse HEAD)
START_BRANCH=$(git -C "$REPO" symbolic-ref -q --short HEAD || true)
UPGRADE_BRANCH=msmatrix-upgrade   # an upgrade pass's own branch: the old version, following START_BRANCH
# doctor and install FAIL lines a fresh install has by design: no indexers until the owner adds them;
# Wizarr's API key, made in its UI only, so a wire that follows Jellyfin's pairs into Wizarr (upstream set, g13) says so
KNOWN='No indexers (available|enabled)|^FAIL doctor: [0-9]+ problem|^FAIL wizarr has no API key it takes'
# drift an unattended install has by design: Wizarr's API key is made in its UI only
KNOWN_DRIFT='store \+ verify a wizarr API key'
# what in /etc changes on any host over a pass, by design: the dynamic linker's cache (a package
# installed or removed — nuke purges the leak-test tools the install added), and the backups
# useradd and userdel keep of the account files (passwd- and the rest: the last state but one —
# the account files themselves must come back as they were)
KNOWN_ETC='^/etc/(ld\.so\.cache|(passwd|group|shadow|gshadow|subuid|subgid)-)$'

# ---- the judges and the reset: functions only up to the guard (scripts/test-matrix-run.sh sources them) ----
PROBLEMS=() NOTES=()
say() { if [[ -n "${OUT:-}" ]]; then printf '%s %s\n' "$(date +%T)" "$*" | tee -a "$OUT/progress.log"; else printf '%s %s\n' "$(date +%T)" "$*"; fi; }
declare -A PIECE_BAD=()
problem() { PROBLEMS+=("$*"); PIECE_BAD[${PIECE:-install}]=1; say "  PROBLEM: $*"; }   # a problem of the pass, and of the piece it is in (the ledger)
note() { NOTES+=("$*"); say "  NOTE: $*"; }   # in the summary under its pass, never its verdict

clone_dirt() { # what in this folder is not the repo as cloned: untracked, ignored, changed — git's short lines, none for a clean clone
    git -C "$REPO" status --porcelain --ignored --untracked-files=all
}

clone_where() { git -C "$REPO" rev-parse --short HEAD; git -C "$REPO" symbolic-ref -q --short HEAD || echo detached; }   # -> its commit, then its branch

reset_folder() { # the repo as cloned, where the run started: what the pass made goes (root-owned roots through sudo), then proven: rc 1 with what is left
    sudo rm -rf -- "$REPO/.env" "$REPO/local" "$REPO/data" "$REPO/backups" "$REPO/config" "$REPO/cache" "$REPO/transcodes"
    # an upgrade pass that stopped part way left its old version checked out
    git -C "$REPO" checkout -q -f "${START_BRANCH:-$START_SHA}" 2>/dev/null || true
    git -C "$REPO" branch -q -D "$UPGRADE_BRANCH" 2>/dev/null || true
    git -C "$REPO" checkout -q -- . 2>/dev/null || true
    git -C "$REPO" clean -ffdxq 2>/dev/null || true
    [[ -z "$(clone_dirt)" && "$(git -C "$REPO" rev-parse HEAD)" == "$START_SHA" ]] \
        && [[ "$(git -C "$REPO" symbolic-ref -q --short HEAD || true)" == "$START_BRANCH" ]] \
        && ! git -C "$REPO" rev-parse -q --verify "refs/heads/$UPGRADE_BRANCH" >/dev/null
}

upgrade_from() { sed -n 's/^# from: //p' "$FIX/$1.answers" | sed -n 1p; }   # upgrade_from PASS -> the ref its stack is first installed at (none: an ordinary pass)
upgrade_restore_list() { sed -n 's/^# restore: //p' "$FIX/$1.answers" | paste -sd' '; }   # PASS -> the paths its notes restore
upgrade_restore() { # PASS — what the upgrade notes ask of an install at the old version, first: its fixture's "# restore: PATH..." checked
    # out as git has them (the old version's own flaw, which the version under test fixes, never holds back the promote that ships the fix)
    local -a paths; read -ra paths <<<"$(upgrade_restore_list "$1")"
    (( ${#paths[@]} )) || return 0
    say "  as the upgrade notes ask first: git checkout -- ${paths[*]}"
    git -C "$REPO" checkout -q -- "${paths[@]}"
}

upgrade_ref_problem() { # upgrade_ref_problem REF -> why an upgrade pass cannot start from REF, nothing when it can; rc 2: REF is this very version
    local sha
    git -C "$REPO" symbolic-ref -q HEAD >/dev/null || { echo "this clone is on no branch — upgrade pulls along one: git checkout <branch>"; return 0; }
    sha=$(git -C "$REPO" rev-parse -q --verify "$1^{commit}") || { echo "'$1' is no commit in this clone (git fetch origin)"; return 0; }
    [[ "$sha" != "$START_SHA" ]] || { echo "'$1' is this very version — nothing to upgrade"; return 2; }
    git -C "$REPO" merge-base --is-ancestor "$sha" "$START_SHA" || echo "'$1' is not behind this version — upgrade only goes forward (git pull --ff-only)"
}

upgrade_old_checkout() { # REF — the old version on its own branch, following the run's: upgrade's pull brings exactly the version under test, nothing from the network
    git -C "$REPO" checkout -q -B "$UPGRADE_BRANCH" "$1" && git -C "$REPO" branch -q -u "$START_BRANCH" "$UPGRADE_BRANCH"
}

etc_snapshot() { # etc_snapshot FILE — every path in /etc with its type, and every file's checksum (no contents)
    { sudo find /etc -xdev -printf '%y %p\n'; sudo find /etc -xdev -type f -print0 | sudo xargs -0 -r sha256sum 2>/dev/null; } | LC_ALL=C sort > "$1"
}

etc_changed() { # etc_changed BEFORE AFTER -> the /etc paths that differ, one a line (KNOWN_ETC left out)
    diff "$1" "$2" | sed -nE 's/^[<>] (\S+ )?(\/etc\/\S*|\/etc)$/\2/p; s/^[<>] [0-9a-f]{64}  (\/etc\/.*)$/\1/p' | LC_ALL=C sort -u | grep -vE "$KNOWN_ETC" || true
}

nuke_left() { # nuke_left NUKE-LOG -> what nuke's own closing check found left (lib/footprint.sh footprint_leftovers), one a line
    awk '/still on this host, though uninstall removes it:/ { f = 1; next } f && /^  / { sub(/^  /, ""); print; next } { f = 0 }' "$1"
}

stack_containers() { sudo docker ps -aq --filter label=com.docker.compose.project=mediastack; }

nuke_judge() { # EV ETC-BEFORE [WHICH] — nothing of the stack's left: Docker's and systemd's, the registry's, /etc's; NUKE_DIRTY=1 when the host is not clean
    local ev=$1 which=${3:-nuke} left="" f
    [[ -z "$(stack_containers)" ]] || left+="containers "
    [[ -z "$(sudo docker network ls --format '{{.Name}}' | grep '^mediastack-' || true)" ]] || left+="networks($(sudo docker network ls --format '{{.Name}}' | grep '^mediastack-' | tr '\n' ' ')) "
    [[ -z "$(sudo docker volume ls -q --filter label=com.docker.compose.project=mediastack)" ]] || left+="volumes($(sudo docker volume ls -q --filter label=com.docker.compose.project=mediastack | tr '\n' ' ')) "
    [[ -z "$(systemctl list-unit-files 'mediastack*' --no-legend 2>/dev/null)" ]] || left+="units($(systemctl list-unit-files 'mediastack*' --no-legend | awk '{print $1}' | tr '\n' ' ')) "
    # a run stopped by the teardown stayed marked failed, a timer's stamp
    # outlived it: the next install inherited both (16 Dec 2026)
    f=$(systemctl list-units --all --failed --plain --no-legend 'mediastack-*' 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
    [[ -z "$f" ]] || left+="failed-units($f) "
    f=$(sudo find /var/lib/systemd/timers -maxdepth 1 -name 'stamp-mediastack-*' -printf '%f ' 2>/dev/null || true)
    [[ -z "$f" ]] || left+="timer-stamps($f) "
    f=$(pgrep -af 'mediastack\.sh' | grep -v -e matrix.sh -e pgrep || true)
    [[ -z "$f" ]] || left+="processes($(awk '{print $1}' <<<"$f" | tr '\n' ' ')) "
    NUKE_DIRTY=0
    [[ -z "$left" ]] || { problem "$which left: $left"; NUKE_DIRTY=1; }
    f=$(nuke_left "$ev/$which.log"); [[ -z "$f" ]] || { problem "$which left what the footprint registry lists: $(wc -l <<<"$f") entr(ies): $(head -3 <<<"$f" | tr '\n' '|')"; NUKE_DIRTY=1; }
    etc_snapshot "$OUT/.etc-after"
    f=$(etc_changed "$2" "$OUT/.etc-after"); [[ -z "$f" ]] || { printf '%s\n' "$f" > "$ev/etc-changed.txt"; problem "/etc changed by the pass: $(wc -l <<<"$f") path(s): $(head -3 <<<"$f" | tr '\n' '|') (etc-changed.txt)"; }
}

unknown_fails() { grep -E '^([0-9:]+ )?FAIL ' "$1" | sed -E 's/^[0-9:]+ //' | grep -vE "$KNOWN" || true; }   # FILE -> its FAIL lines beyond the known

install_fails() { # EV INST FROM — the install's FAIL lines beyond the known: a problem; an upgrade pass's old version's (FROM set),
    # a note and old-install-fails.txt — that install is the pass's start, not its test, and stable's own
    # flaws stay red until a promote ships their fix: counted, they held back that very promote (17 Dec 2026)
    local f; f=$(unknown_fails "$1/install.log")
    [[ -n "$f" ]] || return 0
    if [[ -n "$3" ]]; then
        printf '%s\n' "$f" > "$1/old-install-fails.txt"
        note "$2: $(wc -l <<<"$f") FAIL line(s) of the old version's own, not judged (old-install-fails.txt): $(head -3 <<<"$f" | tr '\n' '|')"
    else
        problem "$2: $(wc -l <<<"$f") FAIL line(s): $(head -3 <<<"$f" | tr '\n' '|')"
    fi
}

needs_edge() { grep -q '^# needs: edge' "$FIX/$1.answers"; }   # needs_edge PASS — its fixture asks for the portal's domain and certificate
needs_tunnel() { grep -q '^# needs: tunnel' "$FIX/$1.answers"; }   # needs_tunnel PASS — its fixture runs the Cloudflare tunnel: a tunnel of the box's own

pass_answers() { # pass_answers PASS FILE — the pass's answers: its fixture, your secrets, and the edge's and the tunnel's lines when it needs them (mode 600)
    ( umask 077; cat "$FIX/$1.answers" "$SECRETS" > "$2" )
    if needs_edge "$1"; then cat "$EDGE" >> "$2"; fi
    if needs_tunnel "$1"; then cat "$TUNNEL" >> "$2"; fi
    if (( ${LONG:-0} )); then long_answers >> "$2"; fi
}

# ---- the long run's own disks (rows 6 and 8 of docs/design-stress.md) ----
# A small config disk (the config root and the restore points on it) and a
# share of the box's own (a small disk exported over NFS to this very host,
# mounted hard, the data root on it): filled or stopped by chaos-live, never a
# disk or a NAS of yours. Made before the first pass (each pass's /etc is
# judged: the export and the server are not the pass's), emptied before each
# pass, gone however the run ends.
LONG_IMG=/var/tmp/msmatrix LONG_CFG=/mnt/msmatrix-config LONG_EXPORT=/srv/msmatrix-export LONG_DATA=/mnt/msmatrix-data LONG_SIZE=4G
long_answers() { printf 'CONFIG_ROOT=%s/config\nBACKUP_ROOT=%s/backups\nDATA_ROOT=%s/data\n' "$LONG_CFG" "$LONG_CFG" "$LONG_DATA"; }

# the household's own answers as one more pass (--household FILE): the box's names, certificate,
# tunnel and VPN login in place of its own — a test box never claims production's names — and the
# box's folders in place of production's: the pass tests the choices, and production's shares are
# not on the box (a long run's disks are its own: answered twice, the answers were refused)
HOUSEHOLD_OWN='STACK_DOMAIN|TLS_SOURCE|TLS_CERT_FILE|TLS_KEY_FILE|CF_DNS_API_TOKEN|ACME_EMAIL|ACME_ENV|CLOUDFLARE_TUNNEL_TOKEN|CONFIG_ROOT|DATA_ROOT|CACHE_ROOT|TRANSCODE_ROOT|BACKUP_ROOT'
household_fixture() { # household_fixture FILE OUT — its lines, the box's own keys taken out; its needs read from what it enables
    local strip=$HOUSEHOLD_OWN k on='=["'"'"']?(yes|y|true)["'"'"']?$'
    for k in $(cat "$SECRETS" ${EDGE:+"$EDGE"} ${TUNNEL:+"$TUNNEL"} | sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p'); do strip+="|$k"; done
    {
        echo "# matrix pass household — your own answers (--household), the test box's names, certificate and tunnel in place of yours"
        if grep -qE "^ENABLE_TRAEFIK$on" "$1" || grep -qE '^SIGNIN=["'"'"']?authentik' "$1"; then echo "# needs: edge"; fi
        if grep -qE "^ENABLE_CLOUDFLARED$on" "$1"; then echo "# needs: tunnel"; fi
        grep -vE "^($strip)=" "$1" | grep -vE '^# (matrix pass|needs|churn|upstream|from):' || true
    } > "$2"
}

until_epoch() { # until_epoch HH:MM NOW -> the next such time after NOW (epoch seconds); rc 1 on a malformed time
    [[ "$1" =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]] || return 1
    local t
    t=$(date -d "@$2" +%Y-%m-%d)
    t=$(date -d "$t $1" +%s)
    (( t > $2 )) || t=$(date -d "$(date -d "@$2" +%Y-%m-%d) $1 tomorrow" +%s)
    echo "$t"
}

pass_estimate() { # pass_estimate PASS -> minutes it is expected to take: its last time this run, else the longest so far, else 45
    local m=${PASS_MINS[$1]:-} longest=0 v
    [[ -n "$m" ]] && { echo "$m"; return; }
    for v in "${PASS_MINS[@]}"; do (( v > longest )) && longest=$v; done
    (( longest > 0 )) && echo "$longest" || echo 45
}

first_order() { # first_order FIRST... -- PASS... -> the passes, those named first (in the order named), the rest after in theirs
    local -a first=() passes=()
    local p
    while (( $# )) && [[ "$1" != -- ]]; do first+=("$1"); shift; done
    shift
    passes=("$@")
    for p in "${first[@]}"; do [[ " ${passes[*]} " == *" $p "* ]] && echo "$p"; done
    for p in "${passes[@]}"; do [[ " ${first[*]} " == *" $p "* ]] || echo "$p"; done
}

tally() { # tally SUMMARY -> each pass's PASS count across rounds, first-seen order
    awk '$1 == "PASS" || $1 == "FAIL" { if (!($3 in n)) { order[++k] = $3 }; n[$3]++; if ($1 == "PASS") ok[$3]++ }
         END { for (i = 1; i <= k; i++) { p = order[i]; printf "%-28s %d of %d PASS\n", p, ok[p] + 0, n[p] } }' "$1"
}

evidence_logs() { # EV — on a problem: every stack container's whole log, timestamped and compressed, kept before the nuke removes them (read: zgrep, zcat)
    # whole, not its last lines: authentik's worker writes 300 lines in five
    # minutes, so a race at install time was gone by the pass's end (13 Dec 2026)
    local c; mkdir -p "$1/logs"
    for c in $(sudo docker ps -a --filter label=com.docker.compose.project=mediastack --format '{{.Names}}'); do
        { sudo docker logs --timestamps "$c" 2>&1 || true; } | gzip > "$1/logs/$c.log.gz"
    done
}

doctor_record_fails() { # EV TAG T0 -> doctor's failures beyond the known, read from its record; a record that is missing, stale, incomplete or disagrees with the screen is one too
    local ev=$1 tag=$2 t0=$3 j=local/doctor-latest.json shown recorded
    [[ -r "$j" ]] || { echo "doctor wrote no record ($j)"; return 0; }
    (( $(stat -c %Y "$j") >= t0 )) || { echo "doctor's record is not this run's ($j is older)"; return 0; }
    cp "$j" "$ev/doctor-$tag.json"
    jq -e '.schema == 1 and .complete == true and (.checks | length) > 0' "$j" >/dev/null 2>&1 \
        || { echo "doctor's record is not a complete schema-1 record (doctor-$tag.json)"; return 0; }
    shown=$(grep -E '^([0-9:]+ )?FAIL ' "$ev/doctor-$tag.log" | grep -vcE 'FAIL doctor: [0-9]+ problem' || true)
    recorded=$(jq '[.checks[] | select(.status == "fail")] | length' "$j")
    (( shown == recorded )) || echo "doctor's record holds $recorded failure(s), its screen showed $shown"
    jq -r '.checks[] | select(.status == "fail") | "FAIL \(.message)"' "$j" | grep -vE "$KNOWN" || true
}

# ---- the ledger: one line a piece of a pass (results.tsv) ----
LEDGER_HEAD=$'pass\tpiece\tverdict\tcommit\twhen\trun'
ledger_add() { # ledger_add FILE PASS PIECE VERDICT COMMIT — one line, the file made with its header first
    [[ -s "$1" ]] || printf '%s\n' "$LEDGER_HEAD" > "$1"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5" "$(date '+%Y-%m-%d %H:%M')" "${OUT##*/}" >> "$1"
}
ledger_latest() { # ledger_latest FILE -> PASS TAB PIECE TAB VERDICT TAB COMMIT, the newest line of each piece, in first-seen order
    awk -F'\t' 'NR > 1 && NF >= 4 { k = $1 "\t" $2; if (!(k in v)) o[++n] = k; v[k] = $3; c[k] = $4 }
        END { for (i = 1; i <= n; i++) print o[i] "\t" v[o[i]] "\t" c[o[i]] }' "$1"
}
disturb_results() { # disturb_results LOG SCENARIO... -> SCENARIO TAB PASS|FAIL|N/A|NOT-RUN for each, from chaos-live's log
    awk -v want="${*:2}" '
        BEGIN { n = split(want, w, " "); for (i = 1; i <= n; i++) seen[w[i]] = 0 }
        /^== / { cur = $2; if (cur in seen) seen[cur] = 1; next }
        cur != "" && /^FAIL / { f[cur] = 1 }
        cur != "" && /^PASS / { p[cur] = 1 }
        cur != "" && /^  \.\. .*skipped/ { s[cur] = 1 }
        END { for (i = 1; i <= n; i++) { x = w[i]
                v = (!seen[x] ? "NOT-RUN" : (x in f) ? "FAIL" : (x in p) ? "PASS" : (x in s) ? "N/A" : "FAIL")
                printf "%s\t%s\n", x, v } }' "$1"
}
change_kind() { # change_kind FILE -> harness | pass:NAME | service:NAME | shared — what a changed file can disturb (docs/testing.md, "Fixing during validation")
    case "$1" in
        scripts/fixtures/matrix/*.answers) local f=${1##*/}; echo "pass:${f%.answers}" ;;
        scripts/*|docs/*|drafts/*|*.md|.github/*) echo harness ;;   # [names, never reads] drafts: no pass installs one
        services/*/*) local s=${1#services/}; echo "service:${s%%/*}" ;;
        *) echo shared ;;
    esac
}
pass_runs_service() { # pass_runs_service PROFILES SERVICE — the pass ran it (_arr: any arr)
    if [[ "$2" == _arr ]]; then [[ ",$1," =~ ,(sonarr|sonarr-anime|radarr|radarr-4k|lidarr), ]]; else [[ ",$1," == *",$2,"* ]]; fi
}
rerun_plan() { # rerun_plan LEDGER SERVICES-TSV [REPO] -> PASS TAB PIECES (space-separated) for each pass owed anything; OWED lines for what no rerun covers
    local led=$1 svcf=$2 repo=${3:-.} pass piece verdict commit f k s profs
    local -A plan=() since=()
    while IFS=$'\t' read -r pass piece verdict commit; do
        [[ -n "$pass" ]] || continue
        [[ "$piece" != install || -n "${since[$pass]:-}" ]] || since[$pass]=$commit
        # a failed install: nothing after it was judged — the whole pass again
        if [[ "$piece" == install && "$verdict" == FAIL ]]; then plan[$pass]=all; continue; fi
        [[ "${plan[$pass]:-}" != all ]] || continue
        case "$verdict" in
            FAIL|NOT-RUN) [[ " ${plan[$pass]:-} " == *" $piece "* ]] || plan[$pass]+="${plan[$pass]:+ }$piece" ;;
        esac
    done < <(ledger_latest "$led")
    # the passes a change since their run touched
    local shared="" svcchg=""
    for pass in "${!since[@]}"; do
        commit=${since[$pass]}
        if ! git -C "$repo" cat-file -e "$commit^{commit}" 2>/dev/null; then shared+="$pass ran on $commit, which this clone does not know; "; continue; fi
        while IFS= read -r f; do
            [[ -n "$f" ]] || continue
            k=$(change_kind "$f")
            case "$k" in
                harness) ;;
                pass:*)
                    if [[ "${k#pass:}" == "$pass" && "${plan[$pass]:-}" != all ]]; then
                        for piece in install churn; do [[ " ${plan[$pass]:-} " == *" $piece "* ]] || plan[$pass]+="${plan[$pass]:+ }$piece"; done
                    fi ;;
                shared) [[ "$shared" == *"$f"* ]] || shared+="$f; " ;;
                service:*)
                    s=${k#service:}; profs=$(awk -F'\t' -v p="$pass" '$1 == p { v = $2 } END { print v }' "$svcf" 2>/dev/null)   # its newest
                    if pass_runs_service "$profs" "$s" && [[ "${plan[$pass]:-}" != all ]]; then
                        for piece in install churn; do [[ " ${plan[$pass]:-} " == *" $piece "* ]] || plan[$pass]+="${plan[$pass]:+ }$piece"; done
                        [[ "$svcchg" == *"$s"* ]] || svcchg+="$s "
                    fi ;;
            esac
        done < <(git -C "$repo" diff --name-only "$commit" HEAD 2>/dev/null)
    done
    for pass in "${!plan[@]}"; do printf '%s\t%s\n' "$pass" "${plan[$pass]}"; done | sort
    [[ -z "$svcchg" ]] || printf 'OWED\tservices changed since (their passes: install and churn again): %s\n' "${svcchg% }"
    [[ -z "$shared" ]] || printf 'OWED\tshared code changed since — the final short run over every pass is owed: %s\n' "${shared%; }"
}

# ---- the run told to a Discord channel (--notify FILE) ----
NOTIFY_URL=""
notify_load() { # notify_load FILE -> NOTIFY_URL, the webhook (rc 1 + why when the file is not one)
    local u; u=$(sed -n 's/^DISCORD_WEBHOOK=//p' "$1" | sed -n 1p | sed 's/^"//; s/"$//')
    [[ "$u" =~ ^https://(discord\.com|discordapp\.com|ptb\.discord\.com|canary\.discord\.com)/api/webhooks/[0-9]+/[A-Za-z0-9_-]+$ ]] \
        || { echo "$1 has no DISCORD_WEBHOOK=https://discord.com/api/webhooks/<id>/<token> line"; return 1; }
    NOTIFY_URL=$u
}
notify_body() { # notify_body TEXT -> Discord's JSON: its 2000-character limit kept, mentions never pinged
    jq -cn --arg t "$1" '{content: (if ($t | length) > 1990 then $t[0:1985] + " …" else $t end), allowed_mentions: {parse: []}}'
}
notify_post() { # notify_post TEXT -> rc 0 when Discord took it; the HTTP code on stdout. The webhook goes to curl in a config it reads, never its arguments
    [[ -n "$NOTIFY_URL" ]] || return 0
    local code
    code=$(notify_body "$1" | curl -sS -m 20 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' --data-binary @- \
        -K <(printf 'url = "%s"\n' "$NOTIFY_URL") 2>/dev/null) || true
    echo "${code:-000}"
    [[ "$code" =~ ^2 ]]
}
notify_run() { # notify_run TEXT — a failed post said in progress.log; the run goes on
    [[ -n "$NOTIFY_URL" ]] || return 0
    local code; code=$(notify_post "$1") || say "notify: Discord did not take the message (HTTP $code) — the run goes on"
}

long_disks_down() { # however the run ends: unmounted, the export, the images and the folders gone, the server as it was found
    sudo umount -l "$LONG_DATA" 2>/dev/null; sudo rm -f /etc/exports.d/msmatrix.exports; sudo exportfs -ra 2>/dev/null
    sudo umount -l "$LONG_EXPORT" 2>/dev/null; sudo umount -l "$LONG_CFG" 2>/dev/null
    sudo rm -rf "$LONG_IMG"; sudo rmdir "$LONG_CFG" "$LONG_EXPORT" "$LONG_DATA" 2>/dev/null
    if [[ -e "$OUT/.nfs-installed" ]]; then sudo apt-get purge -y -qq nfs-kernel-server >/dev/null 2>&1; rm -f "$OUT/.nfs-installed"; fi
    return 0
}

# ---- upstream mode (a fixture's "# upstream: KIT TLS"): a stand-in for the VPS on this box ----
# Its own network stands in for the tunnel: Traefik joins it at .2, the kit's
# proxy runs at .3 (the address the stack trusts), a whoami echo at .4 shows
# what reached the app. A visitor is curl on this host, through the stand-in's
# loopback port: it arrives from the network's gateway (.1).
UP_NET=msmatrix-upstream UP_SUBNET=172.31.240 UP_PORT=18443
upstream_clean() { # whatever the stand-in left, gone (the nuke after judges Docker's objects)
    local t; t=$(sudo docker ps --format '{{.Names}}' | grep -E '(^|-)traefik$' | sed -n 1p) || true
    sudo docker rm -f msmatrix-upstream msmatrix-whoami >/dev/null 2>&1 || true
    [[ -z "$t" ]] || sudo docker network disconnect -f "$UP_NET" "$t" >/dev/null 2>&1 || true
    sudo docker network rm "$UP_NET" >/dev/null 2>&1 || true
    sudo rm -f "$(env_value CONFIG_ROOT)/traefik/dynamic/zz-matrix-whoami.yml"
}
env_value() { sed -n "s/^$1=//p" .env | sed -n 1p | sed 's/^"//; s/"$//'; }   # a plain value of the pass's .env
upstream_check() { # EV KIT TLS
    local ev=$1 kit=$2 tls=$3 dom croot traefik out rc hdr k
    k=$ev/kit
    dom=$(env_value STACK_DOMAIN); croot=$(env_value CONFIG_ROOT)
    say "  upstream: $kit ($tls) — a stand-in for the VPS"
    rc=0; ms "$LIMIT_STEP" "$ev/upstream-set.log" upstream set --address "$UP_SUBNET.3" --tls "$tls" --url "https://jellyfin.$dom" || rc=$?
    upstream_judged set "$rc" "$ev/upstream-set.log" '^OK upstream mode on' || return 0
    rc=0; ms "$LIMIT_STEP" "$ev/upstream-kit.log" upstream kit "$kit" --home "$UP_SUBNET.2" --out "$k" --fresh 5 --host "whoami.$dom" || rc=$?
    (( rc == 0 )) || { problem "upstream kit: exit $rc (upstream-kit.log)"; return 0; }
    traefik=$(sudo docker ps --format '{{.Names}}' | grep -E '(^|-)traefik$' | sed -n 1p)
    sudo docker network create --subnet "$UP_SUBNET.0/24" "$UP_NET" >/dev/null
    sudo docker network connect --ip "$UP_SUBNET.2" "$UP_NET" "$traefik"
    sudo docker run -d --name msmatrix-whoami --network "$UP_NET" --ip "$UP_SUBNET.4" traefik/whoami >/dev/null
    printf 'http:\n  routers:\n    matrix-whoami: {rule: "Host(`whoami.%s`)", entryPoints: [websecure], tls: {}, service: matrix-whoami}\n  services:\n    matrix-whoami: {loadBalancer: {servers: [{url: "http://%s.4:80"}]}}\n' \
        "$dom" "$UP_SUBNET" | sudo tee "$croot/traefik/dynamic/zz-matrix-whoami.yml" >/dev/null
    if [[ "$kit" == traefik ]]; then
        sudo docker run -d --name msmatrix-upstream --network "$UP_NET" --ip "$UP_SUBNET.3" -p "127.0.0.1:$UP_PORT:443" \
            -v "$k/traefik.yml:/etc/traefik/traefik.yml:ro" -v "$k/dynamic.yml:/etc/traefik/dynamic.yml:ro" traefik:v3 >/dev/null
    else
        if [[ "$tls" == terminate ]]; then   # the edge's own certificate: real, for the domain and its wildcard
            sudo install -m 644 "$(env_value TLS_CERT_FILE)" "$k/certs/fullchain.pem"; sudo install -m 600 "$(env_value TLS_KEY_FILE)" "$k/certs/privkey.pem"
        fi
        local -a vols=(-v "$k/nginx.conf:/etc/nginx/nginx.conf:ro")
        [[ "$tls" == terminate ]] && vols+=(-v "$k/certs:/etc/nginx/certs:ro")
        [[ -e "$k/kit-cache.conf" ]] && vols+=(-v "$k/kit-cache.conf:/etc/nginx/kit-cache.conf:ro" -v "$k/cache:/var/cache/nginx/media")
        sudo docker run -d --name msmatrix-upstream --network "$UP_NET" --ip "$UP_SUBNET.3" -p "127.0.0.1:$UP_PORT:443" "${vols[@]}" nginx:stable-alpine >/dev/null
    fi
    R() { local h=$1; shift; curl -sS --max-time 30 --resolve "$h:$UP_PORT:127.0.0.1" "$@" 2>&1; }   # curl-ok: through the stand-in, no secret
    for _ in $(seq 1 30); do R "whoami.$dom" -o /dev/null "https://whoami.$dom:$UP_PORT/" && break; sleep 2; done
    # 1. through the upstream: the visitor is the gateway; a forged X-Forwarded-For never reaches the app
    out=$(R "whoami.$dom" -H 'X-Forwarded-For: 6.6.6.6' "https://whoami.$dom:$UP_PORT/"); printf '%s\n' "$out" > "$ev/upstream-whoami.txt"
    [[ "$out" == *"$UP_SUBNET.1"* ]] || problem "upstream: the visitor's address did not reach the app (upstream-whoami.txt)"
    [[ "$out" != *6.6.6.6* ]] || problem "upstream: a forged X-Forwarded-For reached the app through the upstream (upstream-whoami.txt)"
    # 2. straight to home's edge, not through the upstream: forged, still dropped
    out=$(curl -sS --max-time 30 --resolve "whoami.$dom:443:127.0.0.1" -H 'X-Forwarded-For: 6.6.6.6' "https://whoami.$dom/" 2>&1)   # curl-ok: no secret
    printf '%s\n' "$out" > "$ev/upstream-whoami-direct.txt"
    [[ -n "$out" && "$out" != *6.6.6.6* ]] || problem "upstream: home's edge believed a forged X-Forwarded-For from a stranger (upstream-whoami-direct.txt)"
    # 3. Jellyfin through it, with the kit's header — a pass without Jellyfin has none to ask (g08, 25 Dec 2026)
    if [[ ",$(env_value COMPOSE_PROFILES)," != *",jellyfin,"* ]]; then
        note "upstream: no Jellyfin in this pass — Jellyfin through it, and the kit's header on it, not asked"
    else
        hdr=$(R "jellyfin.$dom" -o /dev/null -D - "https://jellyfin.$dom:$UP_PORT/System/Info/Public" | tr -d '\r')
        [[ "$hdr" == "HTTP/"*" 200"* ]] || problem "upstream: Jellyfin did not answer through it: $(sed -n 1p <<<"$hdr")"
        [[ "$kit" == traefik && "$tls" == passthrough ]] || grep -qi '^x-mediastack-kit:' <<<"$hdr" || problem "upstream: no X-Mediastack-Kit header from the kit"
    fi
    [[ "$kit" == nginx-cache ]] && upstream_cache_check "$ev" "$dom"
    rc=0; ms "$LIMIT_STEP" "$ev/upstream-doctor.log" doctor || rc=$?
    grep -A8 'doctor: ingress' "$ev/upstream-doctor.log" | grep '^\(..:..:.. \)\?FAIL' >/dev/null && problem "upstream: doctor's ingress section failed (upstream-doctor.log)"
    sudo docker logs msmatrix-upstream 2>&1 | cat > "$ev/upstream-standin.log" || true
    upstream_clean
    rc=0; ms "$LIMIT_STEP" "$ev/upstream-off.log" upstream off || rc=$?
    upstream_judged off "$rc" "$ev/upstream-off.log" '^OK upstream mode off' || true
}
upstream_judged() { # upstream_judged set|off RC LOG DONE-RE — its own work done (DONE-RE in its log) and a follow-up wire that
    # fails only for what an unattended install cannot do (Wizarr's key) is no failure of it (g13: set 24 Dec, off 25 Dec 2026);
    # rc 1: a problem said. Wire's closing count is no failure of its own: the lines it counts are judged
    local step=$1 rc=$2 log=$3 done_re=$4
    (( rc )) || return 0
    if ! grep -qE "$done_re" "$log" \
        || [[ -n "$(unknown_fails "$log" | grep -vE '^FAIL wire finished with [0-9]+ failure' || true)" ]]; then
        problem "upstream $step: exit $rc (${log##*/})"; return 1
    fi
    note "upstream $step: exit $rc — only for known reasons (${log##*/}); carried on"
}

[[ -z "${MATRIX_SOURCED:-}" ]] || return 0


die() { # said where it is watched too: a run in the background stopped with its reason in run.log alone (found live, 22 Dec 2026)
    echo "matrix: $*" >&2
    if [[ -n "${OUT:-}" && -d "$OUT" ]]; then printf '%s matrix: STOPPED — %s (run.log has the rest)\n' "$(date +%T)" "$*" >> "$OUT/progress.log"; fi
    if [[ -n "${MATRIX_CHILD:-}" ]]; then notify_post "matrix on $(hostname -s): STOPPED — $*" >/dev/null || true; fi
    exit 1
}
ARGS=("$@")
TESTBOX=0 LONG=0 SECRETS="" EDGE="" TUNNEL="" HOUSEHOLD="" ONLY="" FIRST="" UNTIL="" STOPRUN=0 KEEP_LAST=0 LIST=0 ROUNDS=1 RERUN="" DISTURB="" STATUS="" NOTIFY="" STOPNOW=0
while (( $# )); do
    case "$1" in
        --test-box)  TESTBOX=1; shift ;;
        --secrets)   SECRETS=${2:?--secrets needs a file}; shift 2 ;;
        --edge)      EDGE=${2:?--edge needs a file}; shift 2 ;;
        --tunnel)    TUNNEL=${2:?--tunnel needs a file}; shift 2 ;;
        --household) HOUSEHOLD=${2:?--household needs your answers file}; shift 2 ;;
        --only)      ONLY=${2:?--only needs pass names}; shift 2 ;;
        --keep-last) KEEP_LAST=1; shift ;;
        --long)      LONG=1; shift ;;
        --rounds)    ROUNDS=${2:?--rounds needs a number}; shift 2 ;;
        --until)     UNTIL=${2:?--until needs a time, HH:MM}; shift 2 ;;
        --first)     FIRST=${2:?--first needs pass names}; shift 2 ;;
        --stop)      STOPRUN=1; shift ;;
        --now)       STOPNOW=1; shift ;;
        --list)      LIST=1; shift ;;
        --rerun)     RERUN=${2:?--rerun needs a run folder}; shift 2 ;;
        --disturb)   DISTURB=${2:?--disturb needs disturbance names}; LONG=1; shift 2 ;;
        --status)    STATUS=${2:?--status needs a run folder}; shift 2 ;;
        --notify)    NOTIFY=${2:?--notify needs a file}; shift 2 ;;
        *) die "unknown argument: $1 (usage: scripts/matrix.sh --test-box --secrets FILE [--edge FILE] [--tunnel FILE] [--household FILE] [--long] [--only NAME,...] [--first NAME,...] [--disturb NAME,...] [--rounds N | --until HH:MM] [--keep-last]; --rerun DIR; --status DIR; --stop; --list)" ;;
    esac
done

run_alive() { local p; p=$(cat "$1/pid" 2>/dev/null) && kill -0 "$p" 2>/dev/null && grep -qa 'matrix\.sh' "/proc/$p/cmdline" 2>/dev/null; }   # run_alive RUN-DIR — its process, and a matrix one (a pid reused after a reboot is not)
run_ended() { grep -qE 'matrix: STOPPED|matrix done' "$1/progress.log" 2>/dev/null; }   # run_ended RUN-DIR — it wrote its end: done, or stopped
stop_now() { # stop_now RUN-DIR [dead] — the run and every step of it ended, then the box as the run found it; dead: its process already gone with no end written (a power cut, a kill -9), so nothing to kill and its exit never ran
    local d=${1%/} dead=${2:-} sid t
    sudo -v || die "sudo is needed to stop it"
    if [[ -n "$dead" ]]; then
        echo "matrix: $d died without writing an end (a power cut, or a kill -9) — what it left is cleaned up now"
        OUT=$d; long_disks_down; sudo rm -f "$SUDOERS"
    else
        sid=$(cat "$d/pid")
        echo "matrix: stopping $d now"
        # its whole session: the run is its leader (setsid), and a step under timeout has a process group of its own
        sudo pkill -TERM -s "$sid" 2>/dev/null || true
        for t in $(seq 1 24); do pgrep -s "$sid" >/dev/null || break; sleep 5; done
        if pgrep -s "$sid" >/dev/null; then
            echo "matrix: still running after 2 minutes — killed; its exit did not run, so its disks are taken down here"
            sudo pkill -KILL -s "$sid" 2>/dev/null || true; sleep 2
            OUT=$d; long_disks_down; sudo rm -f "$SUDOERS"
        fi
    fi
    upstream_clean 2>/dev/null   # an upstream pass's stand-in, if it was mid-check
    # the stack it left: nuked as a pass is, then the folder back at the run's start
    if [[ -e "$REPO/.env" || -n "$(stack_containers)" ]]; then
        echo "matrix: nuking the stack the pass left"
        # its confirmation from the pipe — a </dev/null here took its place, and the nuke read nothing (found live, 22 Dec 2026)
        printf 'nuke mediastack\n' | timeout --kill-after=60 1800 ./mediastack.sh uninstall --nuke > "$d/stop-nuke.log" 2>&1 \
            || die "the nuke failed ($d/stop-nuke.log) — the box is not clean: look before the next run"
    fi
    [[ -s "$d/start" ]] || die "$d/start is missing (a run from before it was written): reset the folder by hand — docs/testing.md"
    IFS=$'\t' read -r START_SHA START_BRANCH < "$d/start"
    reset_folder || die "the folder could not be reset to $START_SHA: $(clone_dirt | sed -n '1,3p' | paste -sd' ')"
    [[ -z "$(stack_containers)" ]] || die "a stack container is still there: sudo docker ps -a"
    # its end written last: a cleanup that dies part way is found again by the next --stop --now
    printf '%s matrix: STOPPED — --stop --now%s\n' "$(date +%T)" "${dead:+ (it had died without an end)}" >> "$d/progress.log"
    echo "matrix: stopped — the box is clean (no stack, the folder at $(git -C "$REPO" rev-parse --short HEAD), its disks and sudoers drop-in gone)"
}
if (( STOPRUN )); then
    # the running one: its pid file, its process alive; the stop file is read after each pass.
    # None running, and the newest run wrote no end: it died (a power cut, a kill -9) — --now cleans up what it
    # left. Only the newest: a box runs one at a time, and an old folder's state is long gone
    found=0 last=""
    for d in "$HOME"/matrix-2*/; do
        [[ -f "$d/pid" ]] || continue
        last=$d
        run_alive "$d" || continue
        found=1
        if (( STOPNOW )); then stop_now "$d"; continue; fi
        touch "$d/stop"
        echo "matrix: ${d%/} stops after its current pass (tail -f ${d}progress.log; at once: --stop --now)"
    done
    if (( ! found )) && [[ -n "$last" ]] && ! run_ended "$last"; then
        found=1
        if (( STOPNOW )); then stop_now "$last" dead
        else echo "matrix: ${last%/} is not running and wrote no end (a power cut?) — clean up what it left: scripts/matrix.sh --stop --now"; fi
    fi
    (( found )) || die "no matrix run is running, and none died without an end"
    exit 0
fi
(( ! STOPNOW )) || die "--now goes with --stop"

if [[ -n "$STATUS" ]]; then
    [[ -s "$STATUS/results.tsv" ]] || die "no ledger in $STATUS (results.tsv): a run from before the ledger, or not a run folder"
    ledger_latest "$STATUS/results.tsv" | awk -F'\t' '{ n[$3]++; if ($3 != "PASS" && $3 != "N/A") printf "  %-8s %-18s %s (on %s)\n", $3, $1, $2, $4 }
        END { printf "pieces: %d PASS, %d FAIL, %d NOT-RUN, %d N/A\n", n["PASS"], n["FAIL"], n["NOT-RUN"], n["N/A"] }' | sort -r
    rerun_plan "$STATUS/results.tsv" "$STATUS/services.tsv" "$REPO" | awk -F'\t' '$1 == "OWED" { print "owed: " $2 } $1 != "OWED" { print "a rerun does: " $1 " — " $2 }'
    exit 0
fi
if [[ -n "$RERUN" ]]; then
    RERUN=$(realpath "$RERUN")
    [[ -s "$RERUN/results.tsv" ]] || die "no ledger in $RERUN (results.tsv): a run from before the ledger — run the passes again with --only"
    [[ -z "$ONLY$DISTURB$UNTIL" ]] || die "--rerun takes its passes and pieces from the ledger: not with --only, --disturb or --until"
    declare -A PLAN=()
    while IFS=$'\t' read -r p pieces; do
        if [[ "$p" == OWED ]]; then [[ -n "${MATRIX_CHILD:-}" ]] || echo "matrix: owed, not run by a rerun — $pieces"; continue; fi
        PLAN[$p]=$pieces
    done < <(rerun_plan "$RERUN/results.tsv" "$RERUN/services.tsv" "$REPO")
    (( ${#PLAN[@]} )) || { echo "matrix: $RERUN owes nothing a rerun runs (scripts/matrix.sh --status $RERUN)"; exit 0; }
    ONLY=$(printf '%s\n' "${!PLAN[@]}" | sort | paste -sd,)
    # nights or a disturbance owed (or a whole long pass): the long run's disks
    for p in "${!PLAN[@]}"; do [[ " ${PLAN[$p]} " != *" nights "* && " ${PLAN[$p]} " != *" disturb:"* ]] || LONG=1; done
    [[ "$LONG" == 1 ]] || ! grep -qE $'\t(nights|disturb:)' "$RERUN/results.tsv" || for p in "${!PLAN[@]}"; do [[ "${PLAN[$p]}" != all ]] || LONG=1; done
    [[ -n "${MATRIX_CHILD:-}" ]] || for p in $(printf '%s\n' "${!PLAN[@]}" | sort); do echo "matrix: rerun $p — ${PLAN[$p]}"; done
fi
if [[ -n "$DISTURB" ]]; then
    for d in ${DISTURB//,/ }; do grep -qE "^SCENARIOS=\(.*\b$d\b" "$SELF_DIR/chaos-live.sh" "$REPO/scripts/chaos-live.sh" 2>/dev/null || die "--disturb: no disturbance '$d' (scripts/chaos-live.sh)"; done
fi

mapfile -t PASSES < <(for f in "$FIX"/*.answers; do basename "$f" .answers; done)
(( ${#PASSES[@]} )) || die "no passes in $FIX"
if (( LIST )); then
    for p in "${PASSES[@]}"; do printf '%-16s %s%s%s\n' "$p" "$(sed -n '1s/^# matrix pass [^ ]* — //p' "$FIX/$p.answers")" "$(needs_edge "$p" && echo ' (needs --edge)')" "$(needs_tunnel "$p" && echo ' (needs --tunnel)')"; done
    exit 0
fi
[[ "$ROUNDS" =~ ^[1-9]$ ]] || die "--rounds takes 1-9 (got: $ROUNDS)"
if [[ -n "$UNTIL" ]]; then
    [[ " ${ARGS[*]} " != *" --rounds "* ]] || die "--rounds or --until, not both"
    until_epoch "$UNTIL" "$(date +%s)" >/dev/null || die "--until takes a time, HH:MM (got: $UNTIL)"
    (( ! KEEP_LAST )) || die "--keep-last needs a last pass: use it with --rounds, not --until"
fi
(( TESTBOX )) || die "it installs and nukes stacks, one after another: run it on a test box only, with --test-box"
[[ -n "$SECRETS" ]] || die "--secrets FILE: your VPN's answers lines (VPN_PROVIDER, VPN_TYPE and its key or token)"
[[ -r "$SECRETS" ]] || die "secrets file not readable: $SECRETS"
[[ "$(stat -c %a "$SECRETS")" == 600 ]] || die "$SECRETS must be yours alone: chmod 600 $SECRETS"
grep -q '^VPN_PROVIDER=.' "$SECRETS" || die "$SECRETS has no VPN_PROVIDER line"
if [[ -n "$EDGE" ]]; then
    [[ -r "$EDGE" ]] || die "edge file not readable: $EDGE"
    [[ "$(stat -c %a "$EDGE")" == 600 ]] || die "$EDGE must be yours alone: chmod 600 $EDGE"
    grep -q '^STACK_DOMAIN=.' "$EDGE" || die "$EDGE has no STACK_DOMAIN line"
fi
if [[ -n "$TUNNEL" ]]; then
    [[ -r "$TUNNEL" ]] || die "tunnel file not readable: $TUNNEL"
    [[ "$(stat -c %a "$TUNNEL")" == 600 ]] || die "$TUNNEL must be yours alone: chmod 600 $TUNNEL"
    grep -q '^CLOUDFLARE_TUNNEL_TOKEN=.' "$TUNNEL" || die "$TUNNEL has no CLOUDFLARE_TUNNEL_TOKEN line (a tunnel of the test box's own, never production's)"
fi
if [[ -n "$NOTIFY" ]]; then
    [[ -r "$NOTIFY" ]] || die "notify file not readable: $NOTIFY"
    [[ "$(stat -c %a "$NOTIFY")" == 600 ]] || die "$NOTIFY must be yours alone: chmod 600 $NOTIFY"
    why=$(notify_load "$NOTIFY") || die "$why"
    notify_load "$NOTIFY"
fi
if [[ -n "$HOUSEHOLD" && -z "${MATRIX_CHILD:-}" ]]; then
    [[ -r "$HOUSEHOLD" ]] || die "household answers file not readable: $HOUSEHOLD"
    [[ "$(stat -c %a "$HOUSEHOLD")" == 600 ]] || die "$HOUSEHOLD must be yours alone: chmod 600 $HOUSEHOLD"
    [[ "$(realpath "$HOUSEHOLD")" != "$REPO"/* ]] || die "$HOUSEHOLD is inside the repo: keep your answers in your home, never the repo"
    # the passes and the household's, together in a folder of the run's own (mode 700: it holds your answers)
    hfix=$(mktemp -d); trap 'rm -rf "$hfix"' EXIT   # (the drop-in's trap below removes it too; gone once the run's own copy is made)
    cp "$FIX"/*.answers "$hfix/"; household_fixture "$HOUSEHOLD" "$hfix/household.answers"; chmod 600 "$hfix/household.answers"
    FIX=$hfix; PASSES+=(household)
    if needs_edge household && [[ -z "$EDGE" ]]; then die "your answers use Traefik or the portal: --edge FILE (the test box's domain and certificate)"; fi
    if needs_tunnel household && [[ -z "$TUNNEL" ]]; then die "your answers use the Cloudflare tunnel: --tunnel FILE (a tunnel of the test box's own)"; fi
fi
if [[ -n "$ONLY" ]]; then
    sel=()
    for p in ${ONLY//,/ }; do
        [[ "$p" != household || -n "$HOUSEHOLD" ]] || die "pass 'household' is your own answers: --household FILE"
        [[ -f "$FIX/$p.answers" ]] || die "no pass '$p' (scripts/matrix.sh --list)"
        [[ -n "$EDGE" ]] || ! needs_edge "$p" || die "pass '$p' needs the portal's domain and certificate: --edge FILE"
        [[ -n "$TUNNEL" ]] || ! needs_tunnel "$p" || die "pass '$p' runs the Cloudflare tunnel: --tunnel FILE"
        sel+=("$p")
    done
    [[ -z "$HOUSEHOLD" || -n "$RERUN" || " ${sel[*]} " == *" household "* ]] || sel+=(household)   # --household: its pass, whatever --only names
    PASSES=("${sel[@]}")
elif [[ -z "$EDGE" || -z "$TUNNEL" ]]; then
    sel=() noedge=() notunnel=()
    for p in "${PASSES[@]}"; do
        if [[ -z "$EDGE" ]] && needs_edge "$p"; then noedge+=("$p")
        elif [[ -z "$TUNNEL" ]] && needs_tunnel "$p"; then notunnel+=("$p")
        else sel+=("$p"); fi
    done
    (( ${#noedge[@]} == 0 )) || [[ -n "${MATRIX_CHILD:-}" ]] || echo "matrix: left out, without --edge FILE: ${noedge[*]}"
    (( ${#notunnel[@]} == 0 )) || [[ -n "${MATRIX_CHILD:-}" ]] || echo "matrix: left out, without --tunnel FILE: ${notunnel[*]}"
    PASSES=("${sel[@]}")
fi
# an upgrade pass: its old version must be behind this one, on this branch's history;
# when it IS this version (a run on stable itself) it is left out, said, unless named
sel=() same=()
for p in "${PASSES[@]}"; do
    r=$(upgrade_from "$p")
    if [[ -n "$r" ]]; then
        why=$(upgrade_ref_problem "$r") && rc=0 || rc=$?
        if (( rc == 2 )) && [[ -z "$ONLY" ]]; then same+=("$p"); continue; fi
        [[ -z "$why" ]] || die "pass '$p' upgrades from $r: $why"
    fi
    sel+=("$p")
done
(( ${#same[@]} == 0 )) || [[ -n "${MATRIX_CHILD:-}" ]] || echo "matrix: left out, their old version is this one: ${same[*]}"
PASSES=("${sel[@]}")
(( ${#PASSES[@]} )) || die "no pass left to run (scripts/matrix.sh --list)"
if [[ -n "$FIRST" ]]; then
    for p in ${FIRST//,/ }; do [[ " ${PASSES[*]} " == *" $p "* ]] || die "--first: '$p' is not among the passes to run"; done
    # shellcheck disable=SC2086  # the names, split on purpose
    mapfile -t PASSES < <(first_order ${FIRST//,/ } -- "${PASSES[@]}")
fi
dirt=$(clone_dirt)
if [[ -n "$dirt" ]]; then
    n=$(wc -l <<<"$dirt")
    die "this folder is not a clean clone — each pass resets it to one, so whatever is here would go: move it out, or nuke and remove what is left. Not the repo's ($n):
$(sed -n '1,12s/^/  /p' <<<"$dirt")"
fi
if command -v docker >/dev/null && [[ -n "$(sudo docker ps -aq --filter label=com.docker.compose.project=mediastack 2>/dev/null)" ]]; then
    die "stack containers exist: start from a clean box"
fi

SUDOERS=/etc/sudoers.d/zz-mediastack-matrix

preflight() { # preflight PASS — its answers, with your secrets, through the real questionnaire in a scratch copy: a wrong token or certificate fails now, not each pass overnight
    local w rc=0
    w=$(mktemp -d)
    git ls-files -z | xargs -0 cp --parents -t "$w"
    pass_answers "$1" "$w/answers-preflight.env"
    ( cd "$w" && cp .env.example .env && timeout 300 bash mediastack.sh questionnaire --fresh --answers "$w/answers-preflight.env" </dev/null > "$w/out" 2>&1 ) || rc=$?
    if (( rc )); then
        echo "matrix: your answers do not pass configure's questions (exit $rc) — nothing was started:" >&2
        grep -E '^\s+\*|FAIL' "$w/out" | sed 's/^/  /' >&2 || tail -5 "$w/out" >&2
        rm -rf "$w"; exit 1
    fi
    rm -rf "$w"   # its .env holds the VPN's key
    echo "matrix: preflight passed ($1) — your answers$(needs_edge "$1" && echo ', certificate') and VPN login are taken"
}

if [[ -z "${MATRIX_CHILD:-}" ]]; then
    # in your terminal: check the answers, ask sudo once, then the run goes on
    # on its own — detached, so a closed session or a sleeping laptop is no matter
    sudo -v || die "sudo is needed"
    # the questionnaire needs jq, which install itself brings: on a box just
    # reverted to its snapshot it is not there yet (found on the first start,
    # 30 Nov 2026) — the passes' installs still bring Docker and the rest
    command -v jq >/dev/null || { echo "matrix: installing jq for the preflight"; sudo apt-get install -y -qq jq >/dev/null || die "could not install jq"; }
    # the long run's nights move the clock (scripts/soak.sh): before the first pass, never inside one (its /etc is judged)
    if (( LONG )) && ! command -v faketime >/dev/null; then echo "matrix: installing faketime for the long run's nights"; sudo apt-get install -y -qq faketime >/dev/null || die "could not install faketime"; fi
    # and Docker's compose, which install brings too (found on the second
    # start): without it the first pass's install checks the answers instead,
    # and an answers file it refuses stops the whole run (below)
    if docker compose version >/dev/null 2>&1; then
        preflight "${PASSES[0]}"
        # the first pass with the portal too: its certificate is checked by configure
        for p in "${PASSES[@]}"; do needs_edge "$p" || continue; [[ "$p" == "${PASSES[0]}" ]] || preflight "$p"; break; done
        # and yours: the configuration that will be lived in, checked before the night, not at its end
        if [[ -n "$HOUSEHOLD" && "${PASSES[0]}" != household ]]; then preflight household; fi
    else echo "matrix: no Docker yet — the preflight is the first install's: a refused answers file stops the run there"; fi
    # the channel told the run starts, from here: a webhook that refuses stops it before anything runs
    if [[ -n "$NOTIFY" ]]; then
        command -v curl >/dev/null || { echo "matrix: installing curl for --notify"; sudo apt-get install -y -qq curl >/dev/null || die "could not install curl"; }
        code=$(notify_post "matrix on $(hostname -s): starting — ${#PASSES[@]} pass(es)$( (( LONG )) && echo ', long')$([[ -n "$RERUN" ]] && echo ", a rerun of ${RERUN##*/}"), at $(git rev-parse --short HEAD)") \
            || die "Discord refused the start message (HTTP $code): check the webhook in $NOTIFY — nothing was started"
        echo "matrix: Discord took the start message"
    fi
    # sudo without a password for this run only: a ticket is tied to this
    # terminal and would not reach the detached run, nor last the night
    trap 'sudo -n rm -f "$SUDOERS" "$SUDOERS.tmp" 2>/dev/null || true; [[ -z "${hfix:-}" ]] || rm -rf "$hfix"' EXIT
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
    ( umask 077; mkdir -p "$OUT/tool/fixtures" )
    # its own copy runs: a pass that checks out another version here cannot replace it mid-run
    cp "$SELF_DIR/matrix.sh" "$OUT/tool/"; cp "$FIX"/*.answers "$OUT/tool/fixtures/"
    [[ -z "${hfix:-}" ]] || rm -rf "$hfix"   # your answers: the run's own copy now, mode 600 in its folder
    MATRIX_CHILD=1 MATRIX_OUT=$OUT MATRIX_STACK=$REPO setsid nohup bash "$OUT/tool/matrix.sh" "${ARGS[@]}" > "$OUT/run.log" 2>&1 < /dev/null &
    trap - EXIT   # the detached run removes the drop-in when it ends
    if [[ -n "$UNTIL" ]]; then echo "matrix: started in the background (pid $!) — ${#PASSES[@]} pass(es), rounds until $(date -d "@$(until_epoch "$UNTIL" "$(date +%s)")" '+%a %H:%M')"
    else echo "matrix: started in the background (pid $!) — ${#PASSES[@]} pass(es) x $ROUNDS round(s)"; fi
    echo "  watch it:    tail -f $OUT/progress.log"
    echo "  the verdict: $OUT/summary.txt (when it is done)"
    exit 0
fi

OUT=${MATRIX_OUT:?}
SUMMARY=$OUT/summary.txt
sudo -n true 2>/dev/null || die "sudo asks: the sudoers drop-in ($SUDOERS) is missing"
ANS=""   # the pass's answers file (the VPN's secret in it): gone however the run ends
# the long run's disks first, while sudo still asks nothing: with the drop-in gone first, a run in the
# background (no terminal) could not take them down, and the next run found them mounted (found live, 22 Dec 2026)
trap '(( ! LONG )) || long_disks_down; sudo -n rm -f "$SUDOERS" 2>/dev/null || true; [[ -z "$ANS" ]] || rm -f "$ANS"' EXIT
trap 'notify_post "matrix on $(hostname -s): STOPPED — a signal (--stop --now, or a kill)" >/dev/null || true; exit 130' INT TERM

# each step's time limit, in minutes: a hang is a problem, not a lost night
LIMIT_INSTALL=90 LIMIT_STEP=30 LIMIT_ENABLE=45 LIMIT_NIGHTS=120 LIMIT_DISTURB=180
ms() { # ms MINUTES LOG ARG... — ./mediastack.sh ARG..., no input, its output in LOG; rc 124: out of time
    local m=$1 log=$2; shift 2
    timeout --kill-after=60 "$((m * 60))" ./mediastack.sh "$@" </dev/null > "$log" 2>&1
}
timed_out() { (( $1 == 124 || $1 == 137 )); }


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

judge_stack() { # EV TAG — doctor, wire --verify (and after the install or the upgrade: leak-test, containers)
    local ev=$1 tag=$2 rc f
    say "  doctor ($tag)"
    local t0=$EPOCHSECONDS
    rc=0; ms "$LIMIT_STEP" "$ev/doctor-$tag.log" doctor || rc=$?
    ! timed_out "$rc" || problem "doctor ($tag): out of time"
    f=$(doctor_record_fails "$ev" "$tag" "$t0"); [[ -z "$f" ]] || problem "doctor ($tag): $(wc -l <<<"$f") problem(s): $(head -3 <<<"$f" | tr '\n' '|')"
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
    [[ "$tag" == install || "$tag" == upgrade ]] || return 0
    say "  leak-test"
    if grep -qx 'VPN=off' "$REPO/.env" 2>/dev/null; then note "leak-test: no VPN (VPN=off) — nothing to test"; say "  containers"; containers_judge "$ev"; return 0; fi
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

upgrade_check() { # EV REF — upgrade from the old version to the one under test, then back on the run's own branch
    local ev=$1 ref=$2 rc f want got
    say "  upgrade: $ref ($(git rev-parse --short "$ref")) to $(git rev-parse --short "$START_SHA"), $(git rev-list --count "$ref..$START_SHA") commit(s)"
    upgrade_restore "$p" || problem "upgrade: the paths its notes restore could not be checked out ($(upgrade_restore_list "$p"))"
    rc=0; ms "$LIMIT_INSTALL" "$ev/upgrade.log" upgrade || rc=$?
    if timed_out "$rc"; then problem "upgrade: out of time ($LIMIT_INSTALL min)"; elif (( rc )); then problem "upgrade: exit $rc (upgrade.log)"; fi
    # upgrade refuses a tracked file changed: which, and how (a mode is as much a change as content: 23 Dec 2026)
    f=$(git status --porcelain -uno 2>/dev/null)
    [[ -z "$f" ]] || { problem "upgrade: tracked files changed in the folder: $(awk '{ print $NF }' <<<"$f" | paste -sd' ')"
                       { echo "#### the folder's tracked files, as upgrade left them"; echo "$f"; git diff --summary; } >> "$ev/upgrade.log" 2>&1; }
    grep -q 'Upgrade applied:' "$ev/upgrade.log" || problem "upgrade: not applied to the running stack (upgrade.log)"
    f=$(unknown_fails "$ev/upgrade.log"); [[ -z "$f" ]] || problem "upgrade: $(wc -l <<<"$f") FAIL line(s): $(head -3 <<<"$f" | tr '\n' '|')"
    [[ "$(git rev-parse HEAD)" == "$START_SHA" ]] || problem "upgrade: HEAD is $(git rev-parse --short HEAD), not the version under test"
    want=$(sed -n 's/^SCRIPT_SCHEMA=\([0-9]*\).*/\1/p' mediastack.sh); got=$(env_value ENV_SCHEMA)
    [[ "$got" == "$want" ]] || problem "upgrade: .env is at schema ${got:-none}, this version's is $want — a migration did not run"
    [[ "$(cat local/state/applied 2>/dev/null)" == "$START_SHA" ]] || problem "upgrade: the version applied is not recorded as this one (local/state/applied)"
    # the run's own branch again, at the same commit: nothing in the folder changes, and doctor asks its branch whether it is behind
    { git checkout -q "$START_BRANCH" && git branch -q -D "$UPGRADE_BRANCH"; } || problem "upgrade: could not go back to $START_BRANCH ($(clone_where | paste -sd' '))"
}

upstream_cache_check() { # EV DOMAIN — the cache: a token required, one fetch then hits, a replaced file never served old
    local ev=$1 dom=$2 jfc dr cr key id s st1 st2 a b c
    jfc=$(sudo docker ps --format '{{.Names}}' | grep -E '(^|-)jellyfin$' | sed -n 1p)
    dr=$(env_value DATA_ROOT); cr=$(env_value CACHE_ROOT); key=$(env_value JELLYFIN_API_KEY)
    mb() { printf 'Authorization: MediaBrowser Client="matrix", Device="matrix", DeviceId="matrix", Version="1", Token="%s"\n' "$key"; }
    jf() { mb | sudo docker exec -i "$jfc" curl -sS -H @- "$@"; }   # the key on stdin, never a command line
    probe() { sudo docker exec "$jfc" /usr/lib/jellyfin-ffmpeg/ffmpeg -v error -y -f lavfi -i "$1=duration=20:size=640x360:rate=25" \
                  -c:v libx264 /cache/matrix-probe.mkv && sudo mkdir -p "$dr/media/movies/Matrixprobe (2026)" \
              && sudo mv "$cr/jellyfin/matrix-probe.mkv" "$dr/media/movies/Matrixprobe (2026)/Matrixprobe (2026).mkv"; }
    probe testsrc || { problem "upstream cache: the probe video could not be made"; return 0; }
    jf -X POST http://localhost:8096/Library/Refresh >/dev/null
    id=""; for _ in $(seq 1 30); do id=$(jf 'http://localhost:8096/Items?Recursive=true&searchTerm=Matrixprobe&IncludeItemTypes=Movie' | jq -r '.Items[0].Id // empty'); [[ -n "$id" ]] && break; sleep 4; done
    [[ -n "$id" ]] || { problem "upstream cache: the probe never showed in the library"; return 0; }
    s="https://jellyfin.$dom:$UP_PORT/Videos/$id/stream?static=true"
    # the token through curl's config on stdin: never a command line
    cfg() { printf 'url = "%s&ApiKey=%s"\nresolve = "jellyfin.%s:%s:127.0.0.1"\nrange = "0-1048575"\nsilent\nshow-error\nmax-time = 30\n' "$s" "$key" "$dom" "$UP_PORT"; }
    get() { cfg | curl -K - -D "$ev/upstream-cache-$1.hdr" -o "$ev/upstream-cache-$1.bin" 2>/dev/null; tr -d '\r' < "$ev/upstream-cache-$1.hdr" | sed -n 's/^[Xx]-[Cc]ache-[Ss]tatus: //p'; }   # curl-ok: the key in its config on stdin
    a=$(R "jellyfin.$dom" -o /dev/null -w '%{http_code}' -r 0-1023 "$s")
    [[ "$a" == 401 ]] || problem "upstream cache: a stream with no token was not refused (HTTP $a) — Jellyfin's own hole, open through the cache too"
    st1=$(get 1); st2=$(get 2)
    [[ "$st1" == MISS && "$st2" == HIT ]] || problem "upstream cache: the first fetch MISS then HIT expected, got '$st1' then '$st2'"
    cmp -s "$ev/upstream-cache-1.bin" "$ev/upstream-cache-2.bin" || problem "upstream cache: a hit's bytes are not the fetch's"
    probe testsrc2 || { problem "upstream cache: the probe could not be replaced"; return 0; }
    sleep 8   # the kit was made with --fresh 5: the slice is due to be asked about at home
    st1=$(get 3)
    if cmp -s "$ev/upstream-cache-1.bin" "$ev/upstream-cache-3.bin"; then problem "upstream cache: the replaced file was served from the old bytes ($st1)"; fi
    b=$(md5sum < "$ev/upstream-cache-3.bin"); c=$(jf -r 0-1048575 "http://localhost:8096/Videos/$id/stream?static=true" | md5sum)
    [[ "$b" == "$c" ]] || problem "upstream cache: after the replace, its bytes are not home's ($st1)"
    sudo rm -rf "$dr/media/movies/Matrixprobe (2026)"; jf -X POST http://localhost:8096/Library/Refresh >/dev/null || true
    rm -f "$ev"/upstream-cache-*.bin
}

long_disks_left() { # a run before left its disks: mounted, exported, or their images still there
    findmnt -rn "$LONG_CFG" >/dev/null 2>&1 || findmnt -rn "$LONG_EXPORT" >/dev/null 2>&1 || findmnt -rn "$LONG_DATA" >/dev/null 2>&1 \
        || [[ -e /etc/exports.d/msmatrix.exports || -e "$LONG_IMG" ]]
}
long_disks_up() { # the small disks, the export, the mount; the NFS server installed when it was not (and purged at the end)
    local n
    # a run that stopped before taking them down: never made again on top (mkfs refuses an image in use, and the run stopped)
    if long_disks_left; then
        say "matrix: a run before left its disks mounted — taken down first"
        long_disks_down
        ! long_disks_left || { echo "the long run's disks of a run before could not be taken down: findmnt | grep msmatrix" >&2; return 1; }
    fi
    sudo mkdir -p "$LONG_IMG" "$LONG_CFG" "$LONG_EXPORT" "$LONG_DATA"
    for n in config share; do
        sudo truncate -s "$LONG_SIZE" "$LONG_IMG/$n.img" && sudo mkfs.ext4 -q -F "$LONG_IMG/$n.img" || return 1
    done
    sudo mount -o loop "$LONG_IMG/config.img" "$LONG_CFG" && sudo mount -o loop "$LONG_IMG/share.img" "$LONG_EXPORT" || return 1
    if ! dpkg -s nfs-kernel-server >/dev/null 2>&1; then
        sudo apt-get install -y -qq nfs-kernel-server >/dev/null || return 1
        touch "$OUT/.nfs-installed"
    fi
    sudo mkdir -p /etc/exports.d
    printf '%s 127.0.0.1(rw,sync,no_subtree_check,no_root_squash,fsid=4242)\n' "$LONG_EXPORT" | sudo tee /etc/exports.d/msmatrix.exports >/dev/null
    sudo systemctl restart nfs-server && sudo exportfs -ra || return 1
    sudo mount -t nfs4 -o hard 127.0.0.1:"$LONG_EXPORT" "$LONG_DATA"
}
long_disks_wipe() { # before each pass: the last pass's stack gone from them, its marker too (the next install starts from an empty share)
    sudo find "$LONG_CFG" "$LONG_DATA" -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf {} +
}

nights_step() { # EV — two simulated nights (docs/design-stress.md, section 2)
    local ev=$1 rc
    printf '%s\n' "$KNOWN" > "$OUT/known.txt"   # what a fresh install fails by design, as the passes' own judges know it
    say "  nights: two, the clock moved (soak)"
    rc=0; timeout --kill-after=60 "$((LIMIT_NIGHTS * 60))" "$REPO/scripts/soak.sh" --test-box --days 2 --known "$OUT/known.txt" </dev/null > "$ev/nights.log" 2>&1 || rc=$?
    if timed_out "$rc"; then problem "nights: out of time ($LIMIT_NIGHTS min, nights.log)"
    elif (( rc )); then problem "nights: exit $rc — $(grep -E '^(FAIL|PROBLEM|soak:)' "$ev/nights.log" | sed -n '1,3p' | tr '\n' '|') (nights.log)"; fi
}
disturb_step() { # EV SCENARIO... — the disturbances named (all: chaos-live's own list), each its own line in the ledger
    local ev=$1 rc f sc v; shift
    printf '%s\n' "$KNOWN" > "$OUT/known.txt"
    say "  disturbances (chaos-live): $*"
    rc=0; MSMATRIX_CONFIG_DISK=$LONG_CFG MSMATRIX_EXPORT=$LONG_EXPORT MSMATRIX_EVIDENCE=$ev timeout --kill-after=60 "$((LIMIT_DISTURB * 60))" "$REPO/scripts/chaos-live.sh" --test-box --unattended --known "$OUT/known.txt" "$@" </dev/null > "$ev/disturbances.log" 2>&1 || rc=$?
    f=$(grep -E '^FAIL ' "$ev/disturbances.log" || true)
    if timed_out "$rc"; then problem "disturbances: out of time ($LIMIT_DISTURB min, disturbances.log)"
    elif [[ -n "$f" ]]; then while IFS= read -r l; do problem "disturbance: ${l#FAIL }"; done <<<"$f"
    elif (( rc )); then problem "disturbances: exit $rc — $(grep -E '^(ERROR|chaos-live:)' "$ev/disturbances.log" | sed -n '1,2p' | tr '\n' '|') (disturbances.log)"; fi
    grep -E '^PASS ' "$ev/disturbances.log" | sed 's/^/    /' >> "$OUT/progress.log" || true
    while IFS=$'\t' read -r sc v; do record "disturb:$sc" "$v"; done < <(disturb_results "$ev/disturbances.log" "$@")
}
disturb_names() { # -> the disturbances this pass runs: --disturb's, a rerun's owed ones, else every one chaos-live has
    if [[ -n "$DISTURB" ]]; then printf '%s\n' ${DISTURB//,/ }
    elif [[ -n "$RERUN" && "${PLAN[$p]}" != all ]]; then printf '%s\n' ${PLAN[$p]} | sed -n 's/^disturb://p'
    else sed -n 's/^SCENARIOS=(\(.*\))$/\1/p' "$REPO/scripts/chaos-live.sh" | tr ' ' '\n'; fi
}
want() { [[ -z "$RERUN" || "${PLAN[$p]}" == all || " ${PLAN[$p]} " == *" $1 "* ]]; }   # want PIECE — this pass runs it (a rerun: only what is owed)
piece() { PIECE=$1; PIECES_RUN+=("$1"); }   # piece NAME — what follows is this piece's, in the ledger
record() { # record PIECE VERDICT — its line in this run's ledger, and the rerun's source's
    ledger_add "$OUT/results.tsv" "$p" "$1" "$2" "$(git -C "$REPO" rev-parse --short "$START_SHA")"
    [[ -z "$RERUN" ]] || ledger_add "$RERUN/results.tsv" "$p" "$1" "$2" "$(git -C "$REPO" rev-parse --short "$START_SHA")"
}

echo $$ > "$OUT/pid"
printf '%s\t%s\n' "$START_SHA" "$START_BRANCH" > "$OUT/start"   # where --stop --now resets the folder to
if (( LONG )); then
    say "matrix: the long run's own disks — a $LONG_SIZE config disk, a $LONG_SIZE share exported over NFS to this host (never yours)"
    long_disks_up || die "the long run's own disks could not be made (above) — nothing was installed"
fi
declare -A PASS_MINS=()
DEADLINE=0 MAXROUNDS=$ROUNDS
if [[ -n "$UNTIL" ]]; then DEADLINE=$(until_epoch "$UNTIL" "$(date +%s)"); MAXROUNDS=99; fi
if (( DEADLINE )); then say "matrix: ${#PASSES[@]} pass(es), rounds until $(date -d "@$DEADLINE" '+%a %H:%M'): ${PASSES[*]} — evidence in $OUT"
else say "matrix: ${#PASSES[@]} pass(es) x $ROUNDS round(s): ${PASSES[*]} — evidence in $OUT"; fi
: > "$SUMMARY"
overall=0 total=$(( ${#PASSES[@]} * ROUNDS )) n=0 ended=""
for round in $(seq 1 "$MAXROUNDS"); do
for p in "${PASSES[@]}"; do
    if [[ -e "$OUT/stop" ]]; then ended="stopped by --stop"; break 2; fi
    if (( DEADLINE )) && (( $(date +%s) + $(pass_estimate "$p") * 60 > DEADLINE )); then
        ended="$p would not finish by $(date -d "@$DEADLINE" '+%H:%M') (about $(pass_estimate "$p") min) — not started"; break 2
    fi
    n=$((n + 1)); ev=$OUT/r$round-$p; mkdir -p "$ev"; PROBLEMS=() NOTES=() PIECES_RUN=() PIECE_BAD=()
    piece install
    last=0; (( ! DEADLINE && n == total )) && last=1
    if (( DEADLINE )); then say "── [$n] round $round, $p: $(sed -n '1s/^# matrix pass [^ ]* — //p' "$FIX/$p.answers")"
    else say "── [$n/$total] round $round, $p: $(sed -n '1s/^# matrix pass [^ ]* — //p' "$FIX/$p.answers")"; fi
    t0=$(date +%s)

    (( ! LONG )) || long_disks_wipe
    etc_snapshot "$OUT/.etc-before"
    from=$(upgrade_from "$p") inst=install
    if [[ -n "$from" ]]; then
        inst="install at $from"
        say "  the old version: $from ($(git rev-parse --short "$from"))"
        upgrade_old_checkout "$from" || problem "upgrade: could not check out $from"
    fi
    ANS=$(umask 077; mktemp --suffix=.env "$REPO/answers-matrix.XXXXXX")   # answers*.env: git-ignored
    pass_answers "$p" "$ANS"
    say "  install (unattended)"
    rc=0; ms "$LIMIT_INSTALL" "$ev/install.log" install --answers "$ANS" || rc=$?
    rm -f "$ANS"; ANS=""
    # the answers refused (a wrong token, say): every pass would fail the same way
    stop=0; grep -q 'FAIL the answers file' "$ev/install.log" && { problem "install: the answers file was refused — the run stops: $(grep -A3 'FAIL the answers file' "$ev/install.log" | grep -E '^\s+\*' | sed -n '1,3p' | tr '\n' '|')"; stop=1; }
    if timed_out "$rc"; then problem "$inst: out of time ($LIMIT_INSTALL min)"; elif (( rc )); then problem "$inst: exit $rc (install.log)"; fi
    grep -qE 'OK All [0-9]+ steps done' "$ev/install.log" || problem "$inst: its steps did not all finish (install.log)"
    install_fails "$ev" "$inst" "$from"

    if [[ -e .env ]]; then
        if [[ -n "$from" ]]; then upgrade_check "$ev" "$from"; judge_stack "$ev" upgrade; else judge_stack "$ev" install; fi
        ms "$LIMIT_STEP" "$ev/status.log" status || true
        # what the pass runs, for a rerun's question "did a change since touch it?"
        for led in "$OUT" ${RERUN:+"$RERUN"}; do printf '%s\t%s\n' "$p" "$(env_value COMPOSE_PROFILES)" >> "$led/services.tsv"; done
        read -r -a up_spec <<<"$(sed -n 's/^# upstream: //p' "$FIX/$p.answers")"
        if (( ${#up_spec[@]} )) && want upstream; then piece upstream; upstream_check "$ev" "${up_spec[@]}"; fi
        read -r -a churn_svcs <<<"$(sed -n 's/^# churn: //p' "$FIX/$p.answers")"
        if (( ${#churn_svcs[@]} )) && want churn; then piece churn; churn "$ev" "${churn_svcs[@]}"; fi
        if (( LONG )) && [[ -z "$DISTURB" ]] && want nights; then piece nights; nights_step "$ev"; fi
        if (( LONG )); then
            mapfile -t dnames < <(disturb_names)
            if (( ${#dnames[@]} )); then PIECE=disturb; disturb_step "$ev" "${dnames[@]}"; fi
        fi
    else
        # no stack: whatever this pass was to run after the install is owed still
        [[ -z "$(sed -n 's/^# upstream: //p' "$FIX/$p.answers")" ]] || ! want upstream || record upstream NOT-RUN
        [[ -z "$(sed -n 's/^# churn: //p' "$FIX/$p.answers")" ]] || ! want churn || record churn NOT-RUN
        if (( LONG )) && [[ -z "$DISTURB" ]] && want nights; then record nights NOT-RUN; fi
        if (( LONG )); then while IFS= read -r d; do [[ -z "$d" ]] || record "disturb:$d" NOT-RUN; done < <(disturb_names); fi
    fi
    if (( ${#PROBLEMS[@]} )); then
        evidence_logs "$ev"
        # what the containers' logs miss: the stack's own units (the VPN watch, people-sync, backup, doctor's timer)
        # shellcheck disable=SC2024  # the file is the operator's, written as them; only the journal needs root
        sudo journalctl -u 'mediastack-*' --since "@$t0" --no-pager -o short-iso > "$ev/journal.log" 2>&1 || true
    fi
    if [[ -d local/runs ]]; then cp -r local/runs "$ev/runs" 2>/dev/null || true; fi

    if (( last && KEEP_LAST )); then
        say "  kept standing (--keep-last)"
    else
        piece nuke
        say "  nuke"
        rc=0; printf 'nuke mediastack\n' | timeout --kill-after=60 "$((LIMIT_STEP * 60))" ./mediastack.sh uninstall --nuke > "$ev/nuke.log" 2>&1 || rc=$?
        (( rc == 0 )) || problem "nuke: exit $rc (nuke.log)"
        nuke_judge "$ev" "$OUT/.etc-before"
        # a host left unclean is never the next pass's start: one nuke more,
        # then the run stops (a nuke that stopped half done once left a pass's
        # users and config for the next to fail on — 16 Dec 2026)
        if (( NUKE_DIRTY )); then
            say "  nuke again (the host was not clean)"
            rc=0; printf 'nuke mediastack\n' | timeout --kill-after=60 "$((LIMIT_STEP * 60))" ./mediastack.sh uninstall --nuke > "$ev/nuke-again.log" 2>&1 || rc=$?
            (( rc == 0 )) || problem "nuke-again: exit $rc (nuke-again.log)"
            nuke_judge "$ev" "$OUT/.etc-before" nuke-again
            if (( NUKE_DIRTY )); then
                problem "the host is not clean after a second nuke — the run stops (the next pass would start from it)"
                stop=1
            fi
        fi
        if ! reset_folder; then
            problem "the folder could not be reset to a clean clone at $(git rev-parse --short "$START_SHA") ${START_BRANCH:-detached} — the run stops (the next pass would start from it): at $(clone_where | paste -sd' '); $(clone_dirt | sed -n '1,3p' | tr '\n' '|')"
            stop=1
        fi
    fi

    for pc in "${PIECES_RUN[@]}"; do record "$pc" "$([[ -n "${PIECE_BAD[$pc]:-}" ]] && echo FAIL || echo PASS)"; done
    mins=$(( ($(date +%s) - t0 + 59) / 60 )); PASS_MINS[$p]=$mins
    verdict=PASS; (( ${#PROBLEMS[@]} == 0 )) || { verdict=FAIL; overall=1; }
    printf '%s r%d %-28s %3d min\n' "$verdict" "$round" "$p" "$mins" >> "$SUMMARY"
    (( ${#PROBLEMS[@]} == 0 )) || printf '       %s\n' "${PROBLEMS[@]}" >> "$SUMMARY"
    (( ${#NOTES[@]} == 0 )) || printf '       note: %s\n' "${NOTES[@]}" >> "$SUMMARY"
    say "── $p: $verdict (${#PROBLEMS[@]} problem(s), $mins min)"
    notify_run "$verdict $n/$total $p ($mins min)$( (( ${#PROBLEMS[@]} )) && printf '\n- %s' "${PROBLEMS[@]:0:5}")$( (( ${#PROBLEMS[@]} > 5 )) && printf '\n… %d more in summary.txt' $(( ${#PROBLEMS[@]} - 5 )))"
    (( ! stop )) || break 2
done
done

[[ -z "$ended" ]] || say "matrix: $ended"
if (( round > 1 || DEADLINE )); then
    { echo; echo "across rounds:"; tally "$SUMMARY"; [[ -z "$ended" ]] || echo "ended: $ended"; } >> "$SUMMARY.tally"
    cat "$SUMMARY.tally" >> "$SUMMARY"; rm -f "$SUMMARY.tally"
fi
# what the ledger still owes, and the one command that runs only that
led=${RERUN:-$OUT}
if [[ -s "$led/results.tsv" ]]; then
    owed=$(rerun_plan "$led/results.tsv" "$led/services.tsv" "$REPO")
    if [[ -n "$owed" ]]; then
        { echo; echo "owed ($led/results.tsv):"
          awk -F'\t' '$1 == "OWED" { print "  " $2 } $1 != "OWED" { print "  " $1 ": " $2 }' <<<"$owed"
          grep -qv '^OWED' <<<"$owed" && echo "  only those: scripts/matrix.sh --test-box --secrets FILE [--edge FILE] [--tunnel FILE] [--household FILE] --rerun $led"
        } >> "$SUMMARY"
    fi
fi
rm -f "$OUT/pid" "$OUT/stop"
owed=$(sed -n '/^owed /,$p' "$SUMMARY" | sed -n '2,8p')
notify_run "matrix on $(hostname -s): done — $(grep -c '^PASS ' "$SUMMARY" || true) PASS, $(grep -c '^FAIL ' "$SUMMARY" || true) FAIL$([[ -n "$ended" ]] && echo " ($ended)")${owed:+
owed:
$owed}
$SUMMARY"
say "matrix done — $SUMMARY"
echo; cat "$SUMMARY"
exit $overall
