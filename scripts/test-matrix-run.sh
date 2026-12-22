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
printf '# my notes\n# needs: nothing\nSIGNIN=authentik\nENABLE_TRAEFIK="yes"\nENABLE_CLOUDFLARED=yes\nSTACK_DOMAIN=media.mine.example\nTLS_SOURCE=letsencrypt\nCF_DNS_API_TOKEN=prod-token\nCLOUDFLARE_TUNNEL_TOKEN=prod-tunnel\nVPN_PROVIDER=mullvad\nENABLE_JELLYFIN=yes\n' > "$T/house.env"
household_fixture "$T/house.env" "$FIX/household.answers"
h=$(cat "$FIX/household.answers")
[[ "$(sed -n 1p <<<"$h")" == "# matrix pass household — "* ]] && needs_edge household && needs_tunnel household \
    && grep -q '^ENABLE_JELLYFIN=yes' <<<"$h" && grep -q '^# my notes' <<<"$h" && ! grep -qE '^# needs: nothing' <<<"$h" \
    && ! grep -qE '^(STACK_DOMAIN|TLS_SOURCE|CF_DNS_API_TOKEN|CLOUDFLARE_TUNNEL_TOKEN|VPN_PROVIDER)=' <<<"$h" \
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

# ---- the long run's disks (found live, 22 Dec 2026) ----
trapline=$(grep -E "^trap '.*' EXIT$" "$repo/scripts/matrix.sh")
[[ "${trapline%%long_disks_down*}" != "$trapline" && "${trapline%%SUDOERS*}" == *long_disks_down* ]] || fail_ "the disks come down before the sudoers drop-in goes: $trapline"; pass
awk '/^long_disks_up\(\)/,/^}/' "$repo/scripts/matrix.sh" | grep 'if long_disks_left; then' >/dev/null || fail_ "a run before's disks taken down before new ones are made"; pass
awk '/^die\(\)/,/^}/' "$repo/scripts/matrix.sh" | grep 'progress.log' >/dev/null || fail_ "a stop said in progress.log, where it is watched"; pass

echo "test-matrix-run: $checks checks passed"
