#!/usr/bin/env bash
# test-matrix-run.sh — scripts/matrix.sh's own judges and its reset, on a
# throwaway clone (the passes themselves run on a test box only):
#   * a clean clone has no dirt; what a pass makes — .env, data/, an own
#     service under custom/ (a list of folders missed it, Dec 2026), a changed
#     tracked file — is dirt, and the reset takes all of it away, an empty
#     folder too (git shows none: it is no dirt, but goes)
#   * a folder the reset cannot clean says so (the run stops on it)
#   * what nuke's own closing check found left (lib/footprint.sh) is read
#     from its log, path by path; a clean nuke's log yields nothing
#   * --until: the next such time, tomorrow's when earlier than now, a
#     malformed time refused; a pass's estimate (its last time, the longest,
#     45); --first's order; the tally across rounds
#   * a pass's answers: its fixture and the secrets, the edge's domain and
#     certificate lines only for a pass that says "# needs: edge", the
#     tunnel's token only for one that says "# needs: tunnel", mode 600;
#     every fixture with Traefik on says the one, the tunnel on the other
#   * the household's pass (--household): its choices kept, production's
#     names, certificate, tunnel token and VPN login replaced by the box's,
#     each key once, its needs read from what it enables
#   * the install's FAIL lines a problem; an upgrade pass's old version's a
#     note (old-install-fails.txt), never its verdict
#   * an upgrade pass: its "# from:" ref, refused when unknown, not behind,
#     or the clone is on no branch, rc 2 when it is this very version; the
#     old version on its own branch following the run's, so upgrade's own
#     pull brings exactly the version under test; the reset comes back to
#     the run's commit and branch, the upgrade's branch gone, and a folder
#     left at another commit is not reset
#   * /etc before and after: a changed file, an added one and a removed one
#     each named once, the dynamic linker's cache and useradd's backups
#     (KNOWN_ETC) not; the same
#     /etc twice: nothing
#   * --stop --now: the run's whole session stopped (a step under timeout is
#     a process group of its own), then the stack nuked and the folder reset
#     to the run's start (written beside its pid); the disks' teardown reachable
#     before the run's own code; a signal told to the channel; a run that
#     died without an end (only the newest, its pid maybe another's now):
#     found by --stop, cleaned up by --now with nothing killed, its end
#     written last
#   * --notify: the webhook file read and refused by its form; Discord's
#     body (2000 characters, no mention pinged); the webhook handed to curl in
#     a config it reads, never in its arguments; a refused post said in
#     progress.log and the run goes on; no webhook, no post
#   * the ledger (results.tsv): the newest line of a piece is its verdict;
#     chaos-live's log read scenario by scenario (PASS, FAIL, N/A when it
#     skipped itself, NOT-RUN when never reached, FAIL when cut off); what a
#     changed file can disturb (harness, a pass's fixture, a service, shared);
#     a rerun's plan: the failed and unreached pieces, the whole pass after a
#     failed install, install and churn again for the passes that run a
#     changed service, the final short run owed — never planned — for shared
#     code, nothing for a harness change
#
#   scripts/test-matrix-run.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
repo=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }
g init -q "$T/clone"
printf 'local/\ndata/\n.env\n' > "$T/clone/.gitignore"; mkdir -p "$T/clone/custom"; echo tracked > "$T/clone/custom/README.md"
g -C "$T/clone" add -A; g -C "$T/clone" commit -qm base

sudo() { "$@"; }   # the reset's root-owned roots: here, the clone's own
# shellcheck disable=SC1091  # the script itself, its functions only
MATRIX_SOURCED=1 MATRIX_CHILD=1 MATRIX_STACK=$T/clone source "$repo/scripts/matrix.sh"
set +e +E

[[ -z "$(clone_dirt)" ]] || fail_ "a clean clone: no dirt: $(clone_dirt)"; pass
echo x > .env; mkdir -p data/movies custom/services/myapp; echo m > data/movies/film.mkv; mkdir -p custom/empty; echo y > custom/services/myapp/compose.yml; echo changed > custom/README.md
d=$(clone_dirt | paste -sd'|')
[[ "$d" == *".env"* && "$d" == *"data/"* && "$d" == *"custom/services/myapp/compose.yml"* && "$d" == *"custom/README.md"* ]] \
    || fail_ "what a pass makes is dirt — .env, data/, an own service, a changed tracked file: $d"; pass
reset_folder || fail_ "the reset: a clean clone again: $(clone_dirt)"; pass
[[ -z "$(clone_dirt)" && "$(cat custom/README.md)" == tracked && ! -e custom/services && ! -e custom/empty ]] || fail_ "the reset: every file back as committed, the own service gone, an empty folder too (git cannot show one)"; pass

mkdir -p custom/stuck; echo z > custom/stuck/file
git() { if [[ " $* " == *" clean "* ]]; then return 1; fi; command git "$@"; }   # a file the reset cannot remove
reset_folder && fail_ "a folder the reset cannot clean: rc 1"; pass
[[ "$(clone_dirt)" == *"custom/stuck/file"* ]] || fail_ "and what is left is named: $(clone_dirt)"; pass
unset -f git; reset_folder || fail_ "cleaned up after: $(clone_dirt)"

# nuke's closing check, as its log has it (lib/footprint.sh footprint_leftovers, through warn)
printf '%s\n' "21:02:11 OK Nuked. Media and backups untouched." \
    "21:02:12 WARN still on this host, though uninstall removes it:" \
    "  /etc/systemd/system/mediastack-update.timer (timers)" \
    "  /etc/sudoers.d/mediastack-panel (panel)" \
    "21:02:13 OK done" > "$T/nuke.log"
[[ "$(nuke_left "$T/nuke.log" | paste -sd'|')" == "/etc/systemd/system/mediastack-update.timer (timers)|/etc/sudoers.d/mediastack-panel (panel)" ]] \
    || fail_ "nuke's leftovers read from its log, one a line: $(nuke_left "$T/nuke.log")"; pass
printf '%s\n' "21:02:12 OK nothing mediastack placed outside this folder is left, apart from what is listed as kept" > "$T/nuke.log"
[[ -z "$(nuke_left "$T/nuke.log")" ]] || fail_ "a clean nuke: nothing left"; pass

# the host after a nuke: a failed unit or a timer's stamp left is a host not
# clean — the pass gets one nuke more, and the run stops if that fails too (16 Dec 2026)
nj() { # nj FAILED STAMPS -> NUKE_DIRTY and the problem said
    ( PROBLEMS=(); OUT=$T; ev=$T/ev; mkdir -p "$ev"; : > "$ev/nuke.log"
      stack_containers() { :; }; etc_snapshot() { : > "$1"; }; etc_changed() { :; }; pgrep() { :; }
      systemctl() { [[ "$1" == list-units && -n "$FAILED" ]] && echo "$FAILED loaded failed failed x"; return 0; }
      sudo() { case "$1" in docker) return 0 ;; find) [[ -n "$STAMPS" ]] && printf 'stamp-mediastack-leaktest.timer '; return 0 ;; esac; }
      say() { :; }; nuke_judge "$ev" "$T/before"; echo "$NUKE_DIRTY ${PROBLEMS[*]}" )
}
r=$(FAILED='' STAMPS='' nj); [[ "$r" == "0 " ]] || fail_ "a clean host: not dirty, nothing said: $r"; pass
r=$(FAILED=mediastack-leaktest.service STAMPS='' nj); [[ "$r" == "1 nuke left: failed-units(mediastack-leaktest.service ) " ]] || fail_ "a failed unit left: dirty, named: $r"; pass
r=$(FAILED='' STAMPS=1 nj); [[ "$r" == "1 nuke left: timer-stamps(stamp-mediastack-leaktest.timer ) " ]] || fail_ "a timer's stamp left: dirty, named: $r"; pass
grep -q 'nuke again (the host was not clean)' "$repo/scripts/matrix.sh" && grep -q 'the host is not clean after a second nuke — the run stops' "$repo/scripts/matrix.sh" \
    || fail_ "a dirty host: one nuke more, then the run stops"; pass

# /etc before and after
h() { printf '%064d' "$1"; }
{ echo "d /etc"; echo "f /etc/fstab"; echo "f /etc/group"; echo "f /etc/ld.so.cache"; echo "f /etc/old.conf"; echo "f /etc/passwd-"
  echo "$(h 1)  /etc/fstab"; echo "$(h 2)  /etc/group"; echo "$(h 3)  /etc/ld.so.cache"; echo "$(h 4)  /etc/old.conf"; echo "$(h 6)  /etc/passwd-"; } | LC_ALL=C sort > "$T/before"
{ echo "d /etc"; echo "f /etc/fstab"; echo "f /etc/group"; echo "f /etc/ld.so.cache"; echo "f /etc/sudoers.d/new"; echo "f /etc/passwd-"
  echo "$(h 1)  /etc/fstab"; echo "$(h 9)  /etc/group"; echo "$(h 8)  /etc/ld.so.cache"; echo "$(h 5)  /etc/sudoers.d/new"; echo "$(h 7)  /etc/passwd-"; } | LC_ALL=C sort > "$T/after"
[[ "$(etc_changed "$T/before" "$T/after" | paste -sd'|')" == "/etc/group|/etc/old.conf|/etc/sudoers.d/new" ]] \
    || fail_ "/etc: a changed, a removed and an added file each named once, the linker's cache and passwd- (useradd's backup) not: $(etc_changed "$T/before" "$T/after" | paste -sd'|')"; pass
etc_snapshot "$T/e1"; etc_snapshot "$T/e2"
[[ -s "$T/e1" && -z "$(etc_changed "$T/e1" "$T/e2")" ]] || fail_ "the same /etc twice: nothing changed: $(etc_changed "$T/e1" "$T/e2" | sed -n '1,3p')"; pass
grep -qE '^[0-9a-f]{64}  /etc/' "$T/e1" && ! grep -qvE '^([a-z] /etc|[0-9a-f]{64}  /etc)' "$T/e1" || fail_ "a snapshot holds types, paths and checksums only — no contents"; pass

# a pass's answers: its fixture and your secrets; the edge's lines only for a pass that needs them; yours alone
mkdir -p "$T/fix"; FIX=$T/fix
printf '# matrix pass plain — x\nSIGNIN=none\n' > "$FIX/plain.answers"
printf '# matrix pass portal — x\n# needs: edge\nSIGNIN=authentik\n' > "$FIX/portal.answers"
SECRETS=$T/secrets EDGE=$T/edge
echo 'VPN_PROVIDER=nordvpn' > "$SECRETS"; echo 'STACK_DOMAIN=media.example.com' > "$EDGE"
! needs_edge plain && needs_edge portal || fail_ "needs_edge: the fixture's '# needs: edge' line, and only it"; pass
pass_answers plain "$T/a1"; pass_answers portal "$T/a2"
[[ "$(grep -c . "$T/a1")" == 3 ]] && grep -q '^VPN_PROVIDER=' "$T/a1" && ! grep -q STACK_DOMAIN "$T/a1" \
    && grep -q '^VPN_PROVIDER=' "$T/a2" && grep -q '^STACK_DOMAIN=media.example.com' "$T/a2" \
    && [[ "$(stat -c %a "$T/a1")" == 600 && "$(stat -c %a "$T/a2")" == 600 ]] \
    || fail_ "a pass's answers: fixture + secrets, the edge's lines only where needed, mode 600: $(paste -sd'|' "$T/a1") / $(paste -sd'|' "$T/a2")"; pass
# the tunnel's line only for a pass that runs the tunnel
printf '# matrix pass tun — x\n# needs: tunnel\nENABLE_CLOUDFLARED=yes\n' > "$FIX/tun.answers"; TUNNEL=$T/tunnel; echo 'CLOUDFLARE_TUNNEL_TOKEN=test-box-tunnel' > "$TUNNEL"
pass_answers tun "$T/a3"
needs_tunnel tun && ! needs_tunnel plain && grep -q '^CLOUDFLARE_TUNNEL_TOKEN=test-box-tunnel' "$T/a3" && ! grep -q CLOUDFLARE "$T/a1" \
    || fail_ "a tunnel pass: the box's own tunnel token, and only there: $(paste -sd'|' "$T/a3")"; pass
# the household's own answers: the box's names, certificate, tunnel and VPN login in place of its own (a test box never claims production's)
printf '# my notes\n# needs: nothing\nSIGNIN=authentik\nENABLE_TRAEFIK="yes"\nENABLE_CLOUDFLARED=yes\nSTACK_DOMAIN=media.mine.example\nTLS_SOURCE=letsencrypt\nCF_DNS_API_TOKEN=prod-token\nCLOUDFLARE_TUNNEL_TOKEN=prod-tunnel\nVPN_PROVIDER=mullvad\nENABLE_JELLYFIN=yes\nDATA_ROOT=/mnt/prod-share/data\nCONFIG_ROOT=/srv/prod-config\n' > "$T/house.env"
household_fixture "$T/house.env" "$FIX/household.answers"
h=$(cat "$FIX/household.answers")
[[ "$(sed -n 1p <<<"$h")" == "# matrix pass household — "* ]] && needs_edge household && needs_tunnel household \
    && grep -q '^ENABLE_JELLYFIN=yes' <<<"$h" && grep -q '^# my notes' <<<"$h" && ! grep -qE '^# needs: nothing' <<<"$h" \
    && ! grep -qE '^(STACK_DOMAIN|TLS_SOURCE|CF_DNS_API_TOKEN|CLOUDFLARE_TUNNEL_TOKEN|VPN_PROVIDER|DATA_ROOT|CONFIG_ROOT)=' <<<"$h" \
    || fail_ "the household's pass: its choices kept, production's names, certificate, tunnel and the VPN login taken out, its needs read from what it enables: $h"; pass
pass_answers household "$T/a4"
grep -q '^STACK_DOMAIN=media.example.com' "$T/a4" && grep -q '^CLOUDFLARE_TUNNEL_TOKEN=test-box-tunnel' "$T/a4" && grep -q '^VPN_PROVIDER=nordvpn' "$T/a4" \
    && [[ "$(grep -c '^VPN_PROVIDER=' "$T/a4")" == 1 && "$(grep -c '^STACK_DOMAIN=' "$T/a4")" == 1 ]] && ! grep -q 'prod-' "$T/a4" \
    || fail_ "the household's answers: each key once, the box's own values: $(paste -sd'|' "$T/a4")"; pass
# the long run: each pass installed onto its own small disks — the config root and restore points on the small disk, the data root on the share
LONG=1 pass_answers plain "$T/a5"
grep -qx "CONFIG_ROOT=$LONG_CFG/config" "$T/a5" && grep -qx "BACKUP_ROOT=$LONG_CFG/backups" "$T/a5" && grep -qx "DATA_ROOT=$LONG_DATA/data" "$T/a5" \
    && [[ "$LONG_CFG" == /mnt/msmatrix-* && "$LONG_DATA" == /mnt/msmatrix-* && "$LONG_EXPORT" == /srv/msmatrix-* ]] \
    || fail_ "a long pass's answers: its roots on the run's own disks, never a path of yours: $(paste -sd'|' "$T/a5")"; pass
! grep -q ROOT= "$T/a1" || fail_ "a pass without --long: its roots where the answers put them"; pass
LONG=1 pass_answers household "$T/a6"
[[ "$(grep -c '^DATA_ROOT=' "$T/a6")" == 1 && "$(grep -c '^CONFIG_ROOT=' "$T/a6")" == 1 ]] && grep -qx "DATA_ROOT=$LONG_DATA/data" "$T/a6" && ! grep -q 'prod-' "$T/a6" \
    || fail_ "the household's long pass: each root once, the run's own disks, never production's: $(paste -sd'|' "$T/a6")"; pass
rm -f "$FIX/tun.answers" "$FIX/household.answers"
# a generated pass that runs the tunnel says so, as one with Traefik says it needs the edge
for f in "$repo"/scripts/fixtures/matrix/*.answers; do
    if grep -q '^ENABLE_CLOUDFLARED=yes' "$f"; then grep -q '^# needs: tunnel' "$f" || fail_ "$(basename "$f"): the tunnel on, but no '# needs: tunnel' line"; fi
done; pass
for f in "$repo"/scripts/fixtures/matrix/*.answers; do
    n=$(basename "$f" .answers)
    if [[ "$n" == 12-portal ]]; then grep -q '^# needs: edge' "$f" || fail_ "$n: the portal pass says it needs the edge"
    elif grep -q '^ENABLE_TRAEFIK=yes' "$f"; then grep -q '^# needs: edge' "$f" || fail_ "$n: Traefik on, but no '# needs: edge' line"; fi
done; pass

# --until: the next such time; earlier than now is tomorrow's; a malformed time refused
now=$(date -d '2026-12-13 02:00' +%s)
[[ "$(until_epoch 17:00 "$now")" == "$(date -d '2026-12-13 17:00' +%s)" ]] || fail_ "--until 17:00 at 02:00: today at 17:00"; pass
now=$(date -d '2026-12-13 18:30' +%s)
[[ "$(until_epoch 17:00 "$now")" == "$(date -d '2026-12-14 17:00' +%s)" ]] || fail_ "--until 17:00 at 18:30: tomorrow at 17:00"; pass
! until_epoch 25:00 "$now" >/dev/null && ! until_epoch 5pm "$now" >/dev/null || fail_ "--until refuses a malformed time"; pass
# a pass's estimate: its own last time, else the longest so far, else 45
declare -A PASS_MINS=()
[[ "$(pass_estimate a)" == 45 ]] || fail_ "nothing run yet: 45 minutes"; pass
PASS_MINS[a]=12 PASS_MINS[b]=31
[[ "$(pass_estimate a)" == 12 && "$(pass_estimate c)" == 31 ]] || fail_ "its own last time, else the longest so far"; pass
# --first: those named first, in the order named; the rest after, in theirs; a name not run left out
[[ "$(first_order 12-portal 05-wide -- 01 05-wide 09 12-portal | paste -sd' ' -)" == "12-portal 05-wide 01 09" ]] || fail_ "--first order: $(first_order 12-portal 05-wide -- 01 05-wide 09 12-portal | paste -sd' ' -)"; pass
[[ "$(first_order nope -- 01 02 | paste -sd' ' -)" == "01 02" ]] || fail_ "--first naming a pass not run adds nothing"; pass
# the tally across rounds
printf 'PASS r1 06-wizarr                12 min\nPASS r1 12-portal               41 min\nFAIL r2 06-wizarr                12 min\n       a problem\nPASS r2 12-portal               40 min\nPASS r3 06-wizarr                11 min\n' > "$T/sum"
[[ "$(tally "$T/sum" | tr -s ' ')" == $'06-wizarr 2 of 3 PASS\n12-portal 2 of 2 PASS' ]] || fail_ "the tally: $(tally "$T/sum")"; pass

# the evidence keeps each container's whole log: a race at install time was lost with --tail 300 (13 Dec 2026)
T2=$(mktemp -d); mkdir -p "$T2/ev"
( sudo() { case "$1 $2" in "docker ps") echo mediastack-x ;; "docker logs") printf 'line %s\n' $(seq 1 1000) ;; esac; }
  evidence_logs "$T2/ev" )
[[ "$(zcat "$T2/ev/logs/mediastack-x.log.gz" | wc -l)" == 1000 && "$(declare -f evidence_logs)" == *--timestamps* ]] \
    || fail_ "the evidence keeps each container's whole log, timestamped"; pass
rm -rf "$T2"

# doctor judged from its record (Dec 2026): its failures beyond the known; a record missing, older
# than the run, incomplete, or holding other failures than its screen showed is a problem itself
T3=$(mktemp -d); mkdir -p "$T3/local" "$T3/ev"
dr() { ( cd "$T3" && doctor_record_fails "$T3/ev" t "$1" ); }
rec() { jq -n --argjson c "$1" --argjson complete "${2:-true}" '{schema: 1, complete: $complete, checks: $c}' > "$T3/local/doctor-latest.json"; }
printf '10:00:01 OK fine\n10:00:02 FAIL radarr: No indexers available with RSS sync enabled\n10:00:03 FAIL vpn: broke\n10:00:04 FAIL doctor: 2 problem(s) — fixes listed above.\n' > "$T3/ev/doctor-t.log"
t0=$(( $(date +%s) - 5 ))
[[ "$(dr "$t0")" == "doctor wrote no record (local/doctor-latest.json)" ]] || fail_ "no record: $(dr "$t0")"; pass
rec '[{"status":"ok","message":"fine"},{"status":"fail","message":"radarr: No indexers available with RSS sync enabled"},{"status":"fail","message":"vpn: broke"}]'
[[ "$(dr "$t0")" == "FAIL vpn: broke" && -f "$T3/ev/doctor-t.json" ]] || fail_ "the unknown failure, the known left out, the record kept as evidence: $(dr "$t0")"; pass
[[ "$(dr $(( t0 + 3600 )))" == *"not this run's"* ]] || fail_ "a record older than the run: $(dr $(( t0 + 3600 )))"; pass
rec '[{"status":"fail","message":"vpn: broke"}]' false
[[ "$(dr "$t0")" == *"not a complete schema-1 record"* ]] || fail_ "an incomplete record"; pass
rec '[{"status":"fail","message":"vpn: broke"}]'
[[ "$(dr "$t0")" == *"holds 1 failure(s), its screen showed 2"* ]] || fail_ "a record and a screen that disagree: $(dr "$t0")"; pass
rm -rf "$T3"

# an upgrade pass (a fixture's "# from: REF"): the old version checked out on its own branch,
# which follows the run's — upgrade's own `git pull --ff-only` brings exactly the version under
# test, from no network; every reset comes back to where the run started, the branch gone
cd "$T/clone"
printf '# matrix pass up — x\n# needs: edge\n# from: v-old\nSIGNIN=none\n' > "$FIX/up.answers"
[[ "$(upgrade_from up)" == v-old && -z "$(upgrade_from plain)" ]] || fail_ "upgrade_from: the fixture's '# from:' ref, none for an ordinary pass"; pass
g tag v-old; echo two > two; g add two; g commit -qm two; g checkout -q -b side; echo s > s; g add s; g commit -qm side; g checkout -q main
START_SHA=$(git rev-parse HEAD) START_BRANCH=main
[[ -z "$(upgrade_ref_problem v-old)" ]] || fail_ "an older commit on this branch: an upgrade's start: $(upgrade_ref_problem v-old)"; pass
w=$(upgrade_ref_problem main); rc=$?
[[ $rc == 2 && "$w" == *"this very version"* ]] || fail_ "this very version: rc 2, nothing to upgrade ($rc: $w)"; pass
[[ "$(upgrade_ref_problem nope)" == *"no commit"* && "$(upgrade_ref_problem side)" == *"not behind"* ]] || fail_ "a ref unknown, a ref not behind: refused"; pass
g checkout -q --detach; [[ "$(upgrade_ref_problem v-old)" == *"on no branch"* ]] || fail_ "a detached clone: refused"; pass; g checkout -q main
upgrade_old_checkout v-old || fail_ "the old version checked out"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse v-old)" && "$(git symbolic-ref --short HEAD)" == "$UPGRADE_BRANCH" && ! -e two ]] || fail_ "the old version, on its own branch: $(clone_where | paste -sd' ')"; pass
git -c user.name=t -c user.email=t@t pull -q --ff-only 2>/dev/null || fail_ "upgrade's own pull, from the run's branch"
[[ "$(git rev-parse HEAD)" == "$START_SHA" && -e two ]] || fail_ "upgrade's pull brings exactly the version under test: $(clone_where | paste -sd' ')"; pass
g checkout -q v-old; echo x > .env   # a pass stopped part way: the old version, detached, its files
reset_folder || fail_ "the reset after an upgrade pass: $(clone_where | paste -sd' ') $(clone_dirt)"; pass
[[ "$(git symbolic-ref --short HEAD)" == main && "$(git rev-parse HEAD)" == "$START_SHA" && -z "$(git branch --list "$UPGRADE_BRANCH")" ]] || fail_ "back where the run started, the upgrade's branch gone"; pass
START_SHA=$(git rev-parse v-old)
reset_folder && fail_ "a folder at another commit than the run's start: not reset (rc 1)"; pass
START_SHA=$(git rev-parse main)
# what the upgrade notes ask first (a fixture's "# restore: PATH"): the file as git has it, its mode too; none: nothing done
echo h > hb.sh; chmod 755 hb.sh; g add hb.sh; g commit -qm hb; START_SHA=$(git rev-parse HEAD)
printf '# matrix pass up — x\n# from: v-old\n# restore: hb.sh\nSIGNIN=none\n' > "$FIX/up.answers"
chmod 644 hb.sh; [[ -n "$(git status --porcelain -uno)" ]] || fail_ "a mode changed: git sees it"
o=$(upgrade_restore up) || fail_ "upgrade_restore: rc $?"
[[ -z "$(git status --porcelain -uno)" && -x hb.sh && "$o" == *"git checkout -- hb.sh"* ]] || fail_ "the restore: the mode back, said: $o $(git status --porcelain -uno)"; pass
[[ -z "$(upgrade_restore plain)" ]] || fail_ "no '# restore:': nothing done"; pass
grep -q 'upgrade_restore "\$p" || problem' <(sed -n '/^upgrade_check() {/,/^}/p' "$repo/scripts/matrix.sh") || fail_ "upgrade_check restores first, a failure its problem"; pass
grep -q "tracked files changed in the folder" <(sed -n '/^upgrade_check() {/,/^}/p' "$repo/scripts/matrix.sh") || fail_ "upgrade_check names the tracked files it found changed"; pass
for f in "$repo"/scripts/fixtures/matrix/*.answers; do
    r=$(sed -n 's/^# from: //p' "$f")
    [[ -z "$r" ]] || [[ "$r" == origin/stable ]] || fail_ "$(basename "$f"): an upgrade pass starts from stable, what its users run (got $r)"
done; pass
grep -q '^# from: ' "$repo"/scripts/fixtures/matrix/*.answers || fail_ "a pass upgrades from stable"; pass

# the install's FAIL lines: a problem — but an upgrade pass's old version's are a note, never its
# verdict (stable's own flaw, fixed in the version under test, held back the promote that ships it: 17 Dec 2026)
T4=$(mktemp -d)
printf '10:00:01 OK All 4 steps done.\n10:00:02 FAIL authentik: its own sign-in blueprint is on\n10:00:03 FAIL radarr: No indexers available with RSS sync enabled\n' > "$T4/install.log"
( PROBLEMS=() NOTES=(); install_fails "$T4" install ""
  [[ ${#PROBLEMS[@]} == 1 && ${#NOTES[@]} == 0 && "${PROBLEMS[0]}" == *"sign-in blueprint"* && "${PROBLEMS[0]}" != *"No indexers"* ]] ) \
    || fail_ "an ordinary pass: the unknown FAIL line a problem, the known left out"; pass
( PROBLEMS=() NOTES=(); install_fails "$T4" "install at origin/stable" origin/stable
  [[ ${#PROBLEMS[@]} == 0 && ${#NOTES[@]} == 1 && "${NOTES[0]}" == *"not judged"* && "$(cat "$T4/old-install-fails.txt")" == *"sign-in blueprint"* ]] ) \
    || fail_ "an upgrade pass: the old version's FAIL line a note, kept in old-install-fails.txt, no problem"; pass
printf '10:00:01 OK All 4 steps done.\n' > "$T4/install.log"; rm -f "$T4/old-install-fails.txt"
( PROBLEMS=() NOTES=(); install_fails "$T4" "install at origin/stable" origin/stable
  [[ ${#PROBLEMS[@]} == 0 && ${#NOTES[@]} == 0 && ! -e "$T4/old-install-fails.txt" ]] ) || fail_ "a clean old install: no note, no file"; pass
rm -rf "$T4"

# upstream set: its follow-up wire failing only for Wizarr's key (made in its UI: no unattended install has it) is no failure of it (g13, 24 Dec 2026)
T5=$(mktemp -d)
us() { # us SET-LOG-LINES -> the problems, |-joined (upstream kit stood in to fail: the step after set)
    ( cd "$T5"; printf 'STACK_DOMAIN=example.test\nCONFIG_ROOT=%s\n' "$T5" > .env; PROBLEMS=() NOTES=(); ev=$T5; say() { :; }
      ms() { case "$2" in */upstream-set.log) printf '%b' "$SETLOG" > "$2"; return 1 ;; *) return 1 ;; esac; }
      LIMIT_STEP=10 SETLOG=$1 upstream_check "$T5" nginx-cache terminate; printf '%s|' "${PROBLEMS[@]}" )
}
o=$(us 'OK upstream mode on: x (terminate)\nFAIL wizarr has no API key it takes — ./mediastack.sh wire wizarr (at a terminal) stores one\nFAIL wire finished with 1 failure(s):\n')
[[ "$o" == "upstream kit: exit 1 (upstream-kit.log)|" ]] || fail_ "upstream set: only Wizarr's key — carried on to the kit: $o"; pass
o=$(us 'OK upstream mode on: x (terminate)\nFAIL jellyfin: known proxies not set\nFAIL wire finished with 1 failure(s):\n')
[[ "$o" == "upstream set: exit 1 (upstream-set.log)|" ]] || fail_ "upstream set: another failure — a problem: $o"; pass
o=$(us 'FAIL wizarr has no API key it takes\n')
[[ "$o" == "upstream set: exit 1 (upstream-set.log)|" ]] || fail_ "upstream set: the mode never recorded — a problem: $o"; pass
# upstream off: judged the same (g13, 25 Dec 2026: its follow-up wire failed only for Wizarr's key)
uo() { # uo OFF-LOG-LINES -> "problems|notes"
    ( PROBLEMS=() NOTES=(); say() { :; }; printf '%b' "$1" > "$T5/upstream-off.log"
      upstream_judged off 1 "$T5/upstream-off.log" '^OK upstream mode off' || true
      IFS=';'; echo "${PROBLEMS[*]}|${NOTES[*]}" )
}
o=$(uo 'OK upstream mode off\nFAIL wizarr has no API key it takes — ./mediastack.sh wire wizarr (at a terminal) stores one\nFAIL wire finished with 1 failure(s):\n')
[[ "$o" == "|upstream off: exit 1 — only for known reasons (upstream-off.log); carried on" ]] || fail_ "upstream off: only Wizarr's key — a note: $o"; pass
o=$(uo 'OK upstream mode off\nFAIL jellyfin: known proxies not cleared\nFAIL wire finished with 1 failure(s):\n')
[[ "$o" == "upstream off: exit 1 (upstream-off.log)|" ]] || fail_ "upstream off: another failure — a problem: $o"; pass
o=$(uo 'FAIL wizarr has no API key it takes\n')
[[ "$o" == "upstream off: exit 1 (upstream-off.log)|" ]] || fail_ "upstream off: the mode never cleared — a problem: $o"; pass
grep -q 'upstream_judged off "$rc" "$ev/upstream-off.log"' "$repo/scripts/matrix.sh" || fail_ "upstream_check judges its off step through upstream_judged"; pass
# a pass without Jellyfin: Jellyfin through the upstream is not asked (g08, 25 Dec 2026: "HTTP/2 404")
uc=$(declare -f upstream_check)
[[ "$uc" == *'!= *",jellyfin,"*'*'no Jellyfin in this pass'*'Jellyfin did not answer through it'* ]] || fail_ "the Jellyfin probe only when the pass has Jellyfin"; pass
rm -rf "$T5"

# ---- the long run's disks (found live, 22 Dec 2026) ----
trapline=$(grep -E "^trap '.*' EXIT$" "$repo/scripts/matrix.sh")
[[ "${trapline%%long_disks_down*}" != "$trapline" && "${trapline%%SUDOERS*}" == *long_disks_down* ]] || fail_ "the disks come down before the sudoers drop-in goes: $trapline"; pass
awk '/^long_disks_up\(\)/,/^}/' "$repo/scripts/matrix.sh" | grep 'if long_disks_left; then' >/dev/null || fail_ "a run before's disks taken down before new ones are made"; pass
awk '/^die\(\)/,/^}/' "$repo/scripts/matrix.sh" | grep 'progress.log' >/dev/null || fail_ "a stop said in progress.log, where it is watched"; pass

# ---- the ledger and a rerun's plan (docs/testing.md, "Fixing during validation") ----
T5=$(mktemp -d); OUT=$T5/matrix-20261222-010000
ledger_add "$T5/r.tsv" 01-a install PASS aaa; ledger_add "$T5/r.tsv" 01-a disturb:nas-hang FAIL aaa
ledger_add "$T5/r.tsv" 01-a disturb:nas-hang PASS bbb
[[ "$(sed -n 1p "$T5/r.tsv")" == "$LEDGER_HEAD" && $(wc -l < "$T5/r.tsv") == 4 ]] || fail_ "the ledger: its header once, a line a piece"; pass
[[ "$(ledger_latest "$T5/r.tsv" | paste -sd'|')" == $'01-a\tinstall\tPASS\taaa|01-a\tdisturb:nas-hang\tPASS\tbbb' ]] \
    || fail_ "the newest line of a piece is its verdict: $(ledger_latest "$T5/r.tsv")"; pass
[[ "$(cut -f6 "$T5/r.tsv" | sed -n 2p)" == matrix-20261222-010000 ]] || fail_ "each line names the run it came from"; pass

cat > "$T5/dist.log" <<'LOG'
== baseline (03:00)
  .. 40 containers; doctor's FAIL lines kept as the baseline: 0
== gluetun-restart (03:01)
PASS gluetun-restart: the VPN'd client back
== portal-db-hang (03:05)
  .. no portal — skipped
== nas-hang (03:06)
PASS nas-hang: contained
FAIL nas-hang: doctor hung
== offline-update (03:20)
  .. cutting the internet
LOG
r=$(disturb_results "$T5/dist.log" gluetun-restart portal-db-hang nas-hang offline-update dns-down | paste -sd'|')
[[ "$r" == $'gluetun-restart\tPASS|portal-db-hang\tN/A|nas-hang\tFAIL|offline-update\tFAIL|dns-down\tNOT-RUN' ]] \
    || fail_ "chaos-live's log, scenario by scenario — passed, skipped, failed, cut off, never reached: $r"; pass

[[ "$(change_kind scripts/chaos-live.sh) $(change_kind docs/testing.md) $(change_kind services/sonarr/README.md)" == "harness harness harness" ]] || fail_ "the harness and the docs disturb no pass"; pass
[[ "$(change_kind drafts/whisparr/compose.yml) $(change_kind drafts/matrix/synapse/homeserver.yaml)" == "harness harness" ]] || fail_ "a draft disturbs no pass: none installs it"; pass   # [names, never reads]
[[ "$(change_kind scripts/fixtures/matrix/03-arrs.answers)" == pass:03-arrs ]] || fail_ "a fixture: its own pass"; pass
[[ "$(change_kind services/jellyfin/compose.yml) $(change_kind services/_arr/env.tsv)" == "service:jellyfin service:_arr" ]] || fail_ "a service's folder: that service"; pass
[[ "$(change_kind lib/doctor.sh) $(change_kind mediastack.sh) $(change_kind docker-compose.yml)" == "shared shared shared" ]] || fail_ "the core: shared"; pass
pass_runs_service "jellyfin,sonarr" sonarr && ! pass_runs_service "jellyfin,sonarr-anime" sonarr && pass_runs_service "jellyfin,radarr-4k" _arr \
    && ! pass_runs_service "jellyfin" _arr || fail_ "which passes run a service (_arr: any arr)"; pass

# a rerun's plan against a clone: the run on its first commit, then changes after it
P=$T5/plan; g init -q "$P"; mkdir -p "$P/services/sonarr" "$P/services/jellyfin" "$P/lib" "$P/scripts"
echo a > "$P/services/sonarr/compose.yml"; echo a > "$P/services/jellyfin/compose.yml"; echo a > "$P/lib/x.sh"; echo a > "$P/scripts/chaos-live.sh"
g -C "$P" add -A; g -C "$P" commit -qm one; c1=$(git -C "$P" rev-parse --short HEAD)
L=$T5/run; mkdir -p "$L"
printf '01-a\tjellyfin,sonarr\n02-b\tjellyfin\n03-c\tjellyfin\n' > "$L/services.tsv"
for x in install churn nights disturb:gluetun-restart; do ledger_add "$L/results.tsv" 01-a "$x" PASS "$c1"; done
ledger_add "$L/results.tsv" 01-a disturb:nas-hang FAIL "$c1"; ledger_add "$L/results.tsv" 01-a disturb:dns-down NOT-RUN "$c1"
for x in install nights; do ledger_add "$L/results.tsv" 02-b "$x" PASS "$c1"; done
ledger_add "$L/results.tsv" 03-c install FAIL "$c1"; ledger_add "$L/results.tsv" 03-c disturb:nas-hang NOT-RUN "$c1"
[[ "$(rerun_plan "$L/results.tsv" "$L/services.tsv" "$P" | paste -sd'|')" == $'01-a\tdisturb:nas-hang disturb:dns-down|03-c\tall' ]] \
    || fail_ "nothing changed: the failed and unreached disturbances, and the whole pass after a failed install: $(rerun_plan "$L/results.tsv" "$L/services.tsv" "$P")"; pass
echo b > "$P/scripts/chaos-live.sh"; g -C "$P" commit -qam harness
[[ "$(rerun_plan "$L/results.tsv" "$L/services.tsv" "$P" | paste -sd'|')" == $'01-a\tdisturb:nas-hang disturb:dns-down|03-c\tall' ]] \
    || fail_ "a harness change: only what failed"; pass
echo b > "$P/services/sonarr/compose.yml"; g -C "$P" commit -qam sonarr
r=$(rerun_plan "$L/results.tsv" "$L/services.tsv" "$P")
[[ "$(grep -v ^OWED <<<"$r" | paste -sd'|')" == $'01-a\tdisturb:nas-hang disturb:dns-down install churn|03-c\tall' ]] \
    || fail_ "a service changed: install and churn again for the pass that runs it, none for one that does not: $r"; pass
grep -q $'^OWED\tservices changed since.*sonarr' <<<"$r" || fail_ "the changed service said: $r"; pass
! grep -q 'shared code' <<<"$r" || fail_ "a service's change owes no final run: $r"; pass
echo b > "$P/lib/x.sh"; g -C "$P" commit -qam core
r=$(rerun_plan "$L/results.tsv" "$L/services.tsv" "$P")
grep -q $'^OWED\tshared code changed since — the final short run over every pass is owed: lib/x.sh' <<<"$r" || fail_ "shared code: the final short run owed, said: $r"; pass
[[ "$(grep -vc '^OWED' <<<"$r")" == 2 ]] || fail_ "shared code plans no pass of its own (the final run is started by hand): $r"; pass
# the rerun's own lines settle what it owed
for x in install churn disturb:nas-hang disturb:dns-down; do ledger_add "$L/results.tsv" 01-a "$x" PASS "$(git -C "$P" rev-parse --short HEAD)"; done
r=$(rerun_plan "$L/results.tsv" "$L/services.tsv" "$P")
! grep -q '^01-a' <<<"$r" || fail_ "a pass rerun on this commit, every piece PASS: owes nothing: $r"; pass
grep -q '^OWED.*shared code' <<<"$r" || fail_ "the passes not rerun still owe the final run: $r"; pass
ledger_add "$T5/old.tsv" 01-a install PASS 0000000
[[ "$(rerun_plan "$T5/old.tsv" /dev/null "$P")" == *"does not know"* ]] || fail_ "a commit the clone does not know: said, owed"; pass
grep -q -- '--rerun' "$repo/docs/testing.md" && grep -q 'Fixing during validation' "$repo/docs/testing.md" || fail_ "docs/testing.md: the rules for fixing during validation, and --rerun"; pass
rm -rf "$T5"

# ---- --notify: the run told to a Discord channel ----
T6=$(mktemp -d); OUT=$T6; : > "$OUT/progress.log"
hook='https://discord.com/api/webhooks/123456789/AbC_d-ef'
printf 'DISCORD_WEBHOOK="%s"\n' "$hook" > "$T6/n.env"
( notify_load "$T6/n.env" && [[ "$NOTIFY_URL" == "$hook" ]] ) || fail_ "the webhook file read, quotes or not"; pass
for bad in 'DISCORD_WEBHOOK=http://discord.com/api/webhooks/1/x' 'DISCORD_WEBHOOK=https://evil.example/api/webhooks/1/x' 'WEBHOOK=https://discord.com/api/webhooks/1/x' 'DISCORD_WEBHOOK=https://discord.com/api/webhooks/1/x y'; do
    printf '%s\n' "$bad" > "$T6/bad.env"
    why=$(notify_load "$T6/bad.env") && fail_ "not a webhook, refused: $bad"
    [[ "$why" == *"DISCORD_WEBHOOK=https://discord.com/api/webhooks/"* && "$why" != *evil* ]] || fail_ "the refusal says the form, never echoes the value: $why"
done; pass
b=$(notify_body "$(printf 'x%.0s' {1..2500})")
(( $(jq -r '.content | length' <<<"$b") <= 2000 )) && [[ "$(jq -c '.allowed_mentions' <<<"$b")" == '{"parse":[]}' ]] || fail_ "Discord's body: under its limit, no mention pinged"; pass
curl() { # a stand-in: its arguments and the config it was handed kept, the body read, a code answered
    local a k=""; printf '%s\n' "$@" > "$T6/args"; while (( $# )); do [[ "$1" == -K ]] && k=$2; shift; done
    cat "$k" > "$T6/config"; cat > "$T6/body"; printf '%s' "${CURL_CODE:-204}"
}
rm -f "$T6/args"
( NOTIFY_URL=""; notify_post "nothing" >/dev/null ) && [[ ! -e "$T6/args" ]] || fail_ "no webhook: no post, rc 0"; pass
code=$( NOTIFY_URL=$hook; notify_post 'PASS 1/2 01-a (20 min)' ) || fail_ "a 204 is taken"
[[ "$code" == 204 ]] && ! grep -qF "$hook" "$T6/args" && grep -qF "url = \"$hook\"" "$T6/config" && [[ "$(jq -r .content "$T6/body")" == 'PASS 1/2 01-a (20 min)' ]] \
    || fail_ "the webhook in curl's config, never its arguments; the text the body: $(paste -sd' ' "$T6/args")"; pass
code=$( NOTIFY_URL=$hook CURL_CODE=404; notify_post x ) && fail_ "a 404 is not taken"
[[ "$code" == 404 ]] || fail_ "the refusing code said: $code"; pass
( NOTIFY_URL=$hook CURL_CODE=500; notify_run "x" ) || fail_ "a refused post: the run goes on"
grep -q 'notify: Discord did not take the message (HTTP 500)' "$OUT/progress.log" || fail_ "a refused post said in progress.log"; pass
! grep -qF "$hook" "$OUT/progress.log" || fail_ "the webhook never in progress.log"; pass
unset -f curl
awk '/^die\(\)/,/^}/' "$repo/scripts/matrix.sh" | grep 'notify_post' >/dev/null || fail_ "a stop told to the channel too"; pass
grep -q 'Discord refused the start message' "$repo/scripts/matrix.sh" || fail_ "a webhook that refuses stops the run before it starts"; pass
rm -rf "$T6"

# ---- --stop --now (found live, 22 Dec 2026: a kill by process group left the step under timeout running) ----
m=$repo/scripts/matrix.sh
sn=$(awk '/^stop_now\(\)/,/^}/' "$m")
grep -q 'pkill -TERM -s "$sid"' <<<"$sn" && grep -q 'pgrep -s "$sid"' <<<"$sn" && grep -q 'pkill -KILL -s "$sid"' <<<"$sn" \
    || fail_ "--stop --now ends the run's whole session (TERM, waited for, then KILL), never a process group"; pass
[[ "$(grep -n 'long_disks_down$\|long_disks_down;' <<<"$sn" | wc -l)" -ge 1 ]] && (( $(grep -n '^long_disks_down()' "$m" | cut -d: -f1) < $(grep -n 'MATRIX_SOURCED:-}" ]] || return 0' "$m" | cut -d: -f1) )) \
    || fail_ "a killed run's disks taken down by --stop --now, its teardown defined before --stop runs"; pass
o=$(awk '/uninstall --nuke/ { print "nuke" } /reset_folder/ { print "reset" } /stack_containers\)" \]\] \|\| die/ { print "check" }' <<<"$sn" | paste -sd' ')
[[ "$o" == "nuke reset check" ]] || fail_ "then the stack nuked, the folder reset, the box checked — in that order: $o"; pass
n=$(grep -E "printf 'nuke mediastack\\\\n' \\|.*uninstall --nuke" <<<"$sn")
[[ -n "$n" && "$n" != *"</dev/null"* ]] || fail_ "the nuke's confirmation comes from the pipe — nothing on its line takes stdin's place: $n"; pass
grep -q 'read -r START_SHA START_BRANCH < "$d/start"' <<<"$sn" && grep -q "printf '%s\\\\t%s\\\\n' \"\$START_SHA\" \"\$START_BRANCH\" > \"\$OUT/start\"" "$m" \
    || fail_ "the folder reset to the run's own start, written beside its pid"; pass
grep -qE "^trap 'notify_post .*STOPPED.*exit 130' INT TERM" "$m" || fail_ "a run stopped by a signal tells the channel"; pass
grep -q 'if (( STOPNOW )); then stop_now "$d"' "$m" && grep -q -- '--now goes with --stop' "$m" || fail_ "--now only with --stop"; pass

# ---- a run that died without an end (a power cut, a kill -9): --stop finds it, --now cleans up what it left ----
H=$T/home; mkdir -p "$H/matrix-20260101-000000" "$H/matrix-20260102-000000"
old_run=$H/matrix-20260101-000000 new_run=$H/matrix-20260102-000000
sleep 300 >/dev/null 2>&1 & SL=$!   # a live pid that is no matrix run: a pid reused after the reboot
echo "$SL" > "$old_run/pid"; echo "$SL" > "$new_run/pid"
echo "10:00:00 matrix done — x" > "$new_run/progress.log"
o=$(HOME=$H "$m" --stop 2>&1) && fail_ "the newest ended, the old one long gone: nothing to stop — $o"
[[ "$o" == *"no matrix run is running"* ]] || fail_ "an old folder with no end is never taken for a dead run: $o"; pass
: > "$new_run/progress.log"
o=$(HOME=$H "$m" --stop 2>&1) || fail_ "a dead run is found: $o"
[[ "$o" == *"matrix-20260102-000000 is not running and wrote no end"*"--stop --now"* && ! -e "$new_run/stop" ]] \
    || fail_ "the newest run, no end written, its pid reused: dead, and --now named to clean up: $o"; pass
echo "10:00:00 matrix: STOPPED — x" > "$new_run/progress.log"
o=$(HOME=$H "$m" --stop 2>&1) && fail_ "a run that wrote STOPPED ended: $o"; pass
kill "$SL" 2>/dev/null || true; wait "$SL" 2>/dev/null || true
mkdir -p "$T/live"; printf 'while :; do sleep 1; done\n' > "$T/live/matrix.sh"
bash "$T/live/matrix.sh" >/dev/null 2>&1 & LV=$!
echo "$LV" > "$new_run/pid"; : > "$new_run/progress.log"
o=$(HOME=$H "$m" --stop 2>&1) || fail_ "a live run is found: $o"
[[ "$o" == *"stops after its current pass"* && -e "$new_run/stop" ]] || fail_ "a live matrix run: told to stop after its pass: $o"; pass
kill "$LV" 2>/dev/null || true; wait "$LV" 2>/dev/null || true
sn=$(awk '/^stop_now\(\)/,/^}/' "$m")
dead=$(awk '/if \[\[ -n "\$dead" \]\]; then/,/else/' <<<"$sn")
[[ -n "$dead" && "$dead" != *pkill* && "$dead" == *long_disks_down* && "$dead" == *'rm -f "$SUDOERS"'* ]] \
    || fail_ "a dead run: nothing killed (its session id may be another's now), its disks and drop-in gone: $dead"; pass
o=$(awk '/reset_folder \|\|/ { print "reset" } /matrix: STOPPED/ { print "end" }' <<<"$sn" | paste -sd' ')
[[ "$o" == "reset end" ]] || fail_ "its end written after the box is clean — a cleanup that dies is found again: $o"; pass
grep -q 'upstream_clean' <<<"$sn" || fail_ "an upstream stand-in left mid-check removed too"; pass

echo "test-matrix-run: $checks checks passed"
