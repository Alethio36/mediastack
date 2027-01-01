#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-upgrade.sh — what `upgrade` tells you, and who tells it. It used to say
# "Compose definitions changed — apply them" for any file under compose.d/
# (a comment edit included), and ran migrations in the process that did the
# pull — the OLD code, which cannot know the new ones. Pins: compose_pending
# is Compose's own dry run of up (changed, new, removed, stopped; Running /
# Waiting / Healthy are no change; a failed dry run fails loud), the
# hand-over (a real pull re-runs the pulled script with the old commit; up to
# date does not; the second half never pulls), and the three verdicts.
# Then wire after every up it runs, and the version applied: recorded once
# its steps ran, a gap said at a terminal and by doctor, and `upgrade` with
# nothing to pull finishing a version whose steps never ran.
#
#   scripts/test-upgrade.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
# shellcheck source=scripts/testlib.sh
source scripts/testlib.sh   # as_run: the code under test as a run runs it

eq()    { [[ "$2" == "$3" ]] || fail_ "$1: got '$2' want '$3'"; }

# ---- compose_pending: stub compose's dry run with the output format seen live
DRY=""; DC_FAILS=0
DC()   { [[ "$*" == "--dry-run up -d --remove-orphans" ]] || fail_ "unexpected DC call: $*"; printf '%s' "$DRY"; (( ! DC_FAILS )); }
pending() { compose_pending | paste -sd'|'; }
unchanged=$' Container mediastack-radarr Running\n Container mediastack-gluetun Running\n Container mediastack-gluetun Waiting\n Container mediastack-gluetun Healthy\n'

DRY=$unchanged
eq "nothing changed (Running / Waiting / Healthy)" "$(pending)" ""; pass
DRY=$unchanged$' Container mediastack-sonarr Recreate\n Container mediastack-sonarr Recreated\n Container mediastack-sonarr Starting\n Container mediastack-sonarr Started\n'
eq "a changed definition (its restart is not a second verdict)" "$(pending)" "sonarr"; pass
DRY=$unchanged$' Container mediastack-kavita Creating\n Container mediastack-kavita Created\n Container mediastack-kavita Starting\n'
eq "a new service (Creating/Created)" "$(pending)" "kavita (new)"; pass
DRY=$unchanged$' Container mediastack-kavita Creating\n'
eq "Creating alone still counts (stems, not whole words)" "$(pending)" "kavita (new)"; pass
DRY=$unchanged$' Container mediastack-deluge Stopping\n Container mediastack-deluge Removing\n Container mediastack-deluge Removed\n'
eq "a removed service" "$(pending)" "deluge (removed)"; pass
DRY=$unchanged$' Container mediastack-bazarr Starting\n Container mediastack-bazarr Started\n'
eq "a stopped service" "$(pending)" "bazarr (stopped)"; pass
DRY=$' Container mediastack-radarr Recreate\n Container mediastack-apprise Created\n'
eq "several, sorted" "$(pending)" "apprise (new)|radarr"; pass
# seen live: Compose pads some lines — trailing spaces, a CR, a prefix
DRY=$' Container mediastack-radarr Recreate   \n Container mediastack-sonarr Recreated\r\nDRY-RUN MODE -  Container mediastack-lidarr  Recreate\n Container mediastack-traefik Running  \n'
eq "padded lines still read (and a padded Running is still no change)" "$(pending)" "lidarr|radarr|sonarr"; pass
DRY="error: something broke"; DC_FAILS=1
set +e; (compose_pending >/dev/null 2>&1); rc=$?; set -e
(( rc != 0 )) || fail_ "a failed dry run must fail loud, never read as 'nothing to apply'"; pass
DC_FAILS=0

# ---- the hand-over (exec is stubbed below, and maint_lock uses exec: the lock
# counts as held here; the lock's own check runs in a subshell with the real exec)
MAINT_LOCKED=1
unset -f DC
REV=(); LOG=$T/log
# rev-parse runs inside $(...) — a subshell — so its position lives in a file
git() {
    case "$1" in
        status)    return 0 ;;
        rev-parse) local p; p=$(cat "$T/pos"); echo "${REV[$p]}"; echo $((p+1)) > "$T/pos" ;;
        pull)      echo pull >> "$LOG" ;;
        log|diff)  return 0 ;;
    esac
}
exec() { echo "exec MS_UPGRADE_FROM=${MS_UPGRADE_FROM:-} $*" >> "$LOG"; }
: > "$LOG"; REV=(aaa111 bbb222); echo 0 > "$T/pos"
cmd_upgrade >/dev/null
grep -q "^exec MS_UPGRADE_FROM=aaa111 $SCRIPT_DIR/mediastack.sh upgrade$" "$LOG" \
    || fail_ "a real pull must hand over to the pulled script with the old commit: $(cat "$LOG")"; pass
: > "$LOG"; REV=(aaa111 aaa111); echo 0 > "$T/pos"
cmd_upgrade >/dev/null
! grep -q '^exec' "$LOG" || fail_ "already up to date must not hand over"; pass
: > "$LOG"
upgrade_finish() { echo "finish $1" >> "$LOG"; }
MS_UPGRADE_FROM=aaa111 cmd_upgrade
eq "the second half finishes, never pulls" "$(paste -sd'|' "$LOG")" "finish aaa111"; pass

# ---- the maintenance lock: held by an update/backup/wire elsewhere -> upgrade
# refuses before pulling (a pull once landed mid-update)
(
    unset -f exec
    # shellcheck disable=SC2034  # read by maint_lock
    MAINT_LOCKED=0
    # shellcheck disable=SC2034  # read by maint_lock: a held lock refuses within a second
    MAINT_SHORT_WAIT=1
    MAINT_LOCK=$T/maint.lock; : > "$LOG"
    ( flock 9; sleep 5 ) 9>"$MAINT_LOCK" & holder=$!
    sleep 0.3
    as_run cmd_upgrade; out=$OUT
    if (( RC == 0 )); then kill "$holder"; fail_ "upgrade must refuse while the maintenance lock is held"; fi
    kill "$holder" 2>/dev/null || true
    [[ "$out" == *"upgrade refused"* ]] || fail_ "the refusal must say what was refused: $out"
    ! grep -q pull "$LOG" || fail_ "upgrade pulled while the lock was held"
); pass
grep -q 'MS_UPGRADE_FROM="$before" MAINT_LOCKED=1 exec' lib/lifecycle.sh \
    || fail_ "the hand-over must tell the pulled script it already holds the lock"; pass

# ---- the verdicts (re-source for the real upgrade_finish; no .env here, so no restore point)
# shellcheck disable=SC1090
source "$lib"
ENV_FILE=$T/no-env; UPGRADE_KEEP=$T/keep; STATE_DIR=$T/state; mkdir -p "$STATE_DIR"
load_env() { :; }; provision() { :; }; vpn_gen() { :; }
CHANGED=""; PENDING=""; HEAD_NOW=ccc3333dddd4444
git() { [[ "$1" != -c ]] || shift 2; case "$1 ${3:-}" in "diff "*) printf '%s\n' "$CHANGED" ;; "-C rev-parse") echo "$HEAD_NOW" ;; *) return 1 ;; esac; }
compose_pending() { [[ -z "$PENDING" ]] || printf '%s\n' $PENDING; }
# the overlay first: provision renders, and an overlay naming a service this
# version removed stops every render (traefik-socket, found live 7 Dec 2026)
provision() { echo provision >> "$T/order"; }; vpn_gen() { echo vpn_gen >> "$T/order"; }
: > "$T/order"; upgrade_finish x >/dev/null
[[ "$(sed -n 1,2p "$T/order" | tr '\n' ' ')" == "vpn_gen provision " ]] || fail_ "upgrade regenerates the overlay before provision renders: $(tr '\n' ' ' < "$T/order")"; pass
provision() { :; }; vpn_gen() { :; }
CHANGED="services/apprise/compose.yml"; PENDING=""
[[ "$(upgrade_finish x)" == *"nothing to apply"* ]] || fail_ "a comment-only fragment change must not ask for up"; pass
CHANGED="services/radarr/compose.yml"; PENDING="radarr"
[[ "$(upgrade_finish x)" == *"Apply with ./mediastack.sh up — it changes: radarr"* ]] || fail_ "a real change must name what up changes"; pass
CHANGED="services/kavita/kavita.sh"; PENDING=""
[[ "$(upgrade_finish x)" == *"New tooling is live"* ]] || fail_ "a service's code is tooling"; pass
CHANGED="docs/x.md"; PENDING=""
[[ "$(upgrade_finish x)" == *"Docs/templates only"* ]] || fail_ "docs-only"; pass
# the portal's setup files reach authentik only at up, its flows at wire (found building password reset by email)
svc_enabled() { [[ "$1" == authentik ]]; }
CHANGED=$'services/authentik/templates/mediastack-password-reset.html\nlib/x.sh'; PENDING=""
[[ "$(upgrade_finish x)" == *"The portal's setup changed — apply: ./mediastack.sh up && ./mediastack.sh wire authentik"* ]] \
    || fail_ "a portal setup change asks for up and wire authentik, not 'nothing to apply'"; pass
CHANGED="services/authentik/blueprints/mediastack-portal.yaml"; PENDING="radarr"
[[ "$(upgrade_finish x 2>&1)" == *"it changes: radarr"*"after up, ./mediastack.sh wire authentik"* ]] || fail_ "with pending changes too: both said"; pass
svc_enabled() { return 1; }
[[ "$(upgrade_finish x)" != *"wire authentik"* ]] || fail_ "no portal: nothing said about it"; pass
[[ "$(upgrade_finish x 2>&1)" != *"way back"* ]] || fail_ "no .env: no restore point, so no way back to print"; pass

# ---- the way back: .env kept before the migrations, a full point after, the undo printed
# The first half of upgrade is the old code, so the point is the new code's
# first act: an upgrade from a version without this still gets one.
B=$T/backups; PT=20261202-190000; before=aaa1111bbbb2222
sudo() { "$@"; }
env_get() { [[ "$1" == BACKUP_ROOT ]] && echo "$B"; }
latest_restore_point() { echo "$PT"; }
load_env() { echo migrate >> "$LOG"; echo 'ENV_SCHEMA=59' > "$ENV_FILE"; }
vpn_gen() { echo vpn_gen >> "$LOG"; }
POINT_FAILS=0
backup_take() {
    echo "point $1 $2" >> "$LOG"
    (( ! POINT_FAILS )) || die "Not enough space at $B"
    mkdir -p "$B/$PT"; echo data > "$B/$PT/env"; ( cd "$B/$PT" && sha256sum env > SHA256SUMS )
}
PINS_FILE=$T/pins.yml; STOP_MARKER=$T/stopped
fresh() { rm -rf "$B" "$UPGRADE_KEEP" "$STOP_MARKER"; ENV_FILE=$T/env; printf 'ENV_SCHEMA=57\nOLD=1\n' > "$ENV_FILE"; : > "$LOG"; }

fresh; CHANGED="lib/x.sh"; PENDING=""
as_run upgrade_finish "$before"
(( RC == 0 )) || fail_ "an upgrade with a point must finish: $OUT"; pass
eq "the order: migrate, the overlay, then the point" "$(paste -sd'|' "$LOG")" "migrate|vpn_gen|point upgrade before the upgrade from aaa1111"; pass
eq "the point holds .env as the old code left it" "$(cat "$B/$PT/env.pre-upgrade")" $'ENV_SCHEMA=57\nOLD=1'; pass
eq "readable by its owner alone" "$(stat -c %a "$B/$PT/env.pre-upgrade")" 600; pass
( cd "$B/$PT" && sha256sum -c --quiet SHA256SUMS ) && grep -q ' env.pre-upgrade$' "$B/$PT/SHA256SUMS" \
    || fail_ "the old .env is in the point's checksums (restore checks them first)"; pass
[[ ! -e "$UPGRADE_KEEP" ]] || fail_ "the copy leaves local/ once the point holds it"; pass
# in this order, as rehearsed live (2 Dec 2026): the old code rendered with
# this version's generated compose files and refused, and wire was left to do
got=$(sed -n '/The way back to/,$p' <<<"$OUT" | sed '1d; s/^ *//; s/ *#.*$//')
want="git -C $SCRIPT_DIR reset --hard $before
sudo cat $B/$PT/env.pre-upgrade > $ENV_FILE
rm -f $OVERLAY_FILE $PROVIDER_FILE
sudo rm -f $(edge_generated_files | sed 's/ *$//')
./mediastack.sh restore --all --from $PT
rm -f $PINS_FILE
./mediastack.sh up
./mediastack.sh wire"
eq "the way back, line by line" "$got" "$want"; pass
[[ "$got" == *"/traefik/dynamic/10-routes.yml"*"/traefik/dynamic/05-pages.yml"* ]] \
    || fail_ "the way back removes Traefik's generated routes and pages: an older version reads its routes another way, and would serve each twice"; pass
[[ "$OUT" == *"New tooling is live"*"way back"* ]] || fail_ "the verdict first, the way back after it"; pass

fresh; backup_take() { mkdir -p "$B/$PT"; echo 'services:' > "$B/$PT/pins.yml"; ( cd "$B/$PT" && sha256sum pins.yml > SHA256SUMS ); }
as_run upgrade_finish "$before"
[[ "$OUT" == *"sudo cat $B/$PT/pins.yml > $PINS_FILE"* ]] || fail_ "pins in the point: the way back puts them back, not removes them: $OUT"; pass

fresh; POINT_FAILS=1
backup_take() { (( ! POINT_FAILS )) || die "Not enough space at $B"; }
as_run upgrade_finish "$before"
(( RC != 0 )) || fail_ "no restore point: the upgrade stops"; pass
[[ "$OUT" == *"git -C $SCRIPT_DIR reset --hard $before && cp $UPGRADE_KEEP $ENV_FILE"* ]] || fail_ "no point: the way back from the copy in local/: $OUT"; pass
[[ "$OUT" != *"Upgrade complete"* ]] || fail_ "no point: no verdict, nothing said to apply"; pass
eq "no point: the copy stays where the message says" "$(cat "$UPGRADE_KEEP")" $'ENV_SCHEMA=57\nOLD=1'; pass

# an upgrade that did not finish (put off while someone was using an app): its
# kept .env stays, and the way back is to the version applied before it — not
# the one that stopped (found live 8 Dec 2026)
POINT_FAILS=0; backup_take() { mkdir -p "$B/$PT"; : > "$B/$PT/SHA256SUMS"; }
fresh; printf 'ENV_SCHEMA=56\nOLDER=1\n' > "$UPGRADE_KEEP"; state_set applied eee5555fff6666
git() { [[ "$1" != -c ]] || shift 2; case "$1 ${3:-}" in "diff "*) printf '%s\n' "$CHANGED" ;; "-C rev-parse") echo "$HEAD_NOW" ;; "cat-file eee5555fff6666^{commit}") return 0 ;; *) return 1 ;; esac; }
as_run upgrade_finish "$before"
[[ "$OUT" == *"stays the way back's"* && "$OUT" == *"reset --hard eee5555fff6666"* && "$OUT" != *"reset --hard $before"* ]] \
    || fail_ "an unfinished upgrade's .env: kept, and the way back names the version applied: $OUT"; pass
eq "the point holds the older .env" "$(cat "$B/$PT/env.pre-upgrade")" $'ENV_SCHEMA=56\nOLDER=1'; pass
git() { [[ "$1" != -c ]] || shift 2; case "$1 ${3:-}" in "diff "*) printf '%s\n' "$CHANGED" ;; "-C rev-parse") echo "$HEAD_NOW" ;; *) return 1 ;; esac; }
state_del applied

# ---- applied: what the point stopped is started by up, on this version
# Restarted as they were, the old containers met the new leak gate's rules
# (found live, 2 Dec 2026: gluetun held for IPv6 until up recreated it).
POINT_FAILS=0
backup_take() {   # a point that stopped the stack and, asked to, left it stopped
    echo point >> "$LOG"; [[ "${STOPPED_LEAVE_DOWN:-}" == "the upgrade's up" ]] || echo "not left down" >> "$LOG"
    mkdir -p "$B/$PT"; : > "$B/$PT/SHA256SUMS"; printf 'backup\nradarr\n' > "$STOP_MARKER"
}
UP_RC=0; WIRE_RC=0
bash() { case "$*" in
    "$SCRIPT_DIR/mediastack.sh up") echo up >> "$LOG"; (( UP_RC )) && return 1; rm -f "$STOP_MARKER"; return 0 ;;
    "$SCRIPT_DIR/mediastack.sh wire") echo wire >> "$LOG"; return "$WIRE_RC" ;;
    *) command bash "$@" ;;
esac; }
fresh; CHANGED=$'lib/x.sh\nservices/radarr/compose.yml'; PENDING="radarr"
as_run upgrade_finish "$before"
(( RC == 0 )) || fail_ "an applied upgrade finishes: $OUT"; pass
eq "the order: migrate, the overlay, the point (left down), up, then wire" "$(paste -sd'|' "$LOG")" "migrate|vpn_gen|point|up|wire"; pass
[[ "$OUT" == *"Upgrade applied: a restore point, then up (it changed: radarr)."* ]] || fail_ "applied: says what up changed: $OUT"; pass
[[ "$OUT" != *"Next: ./mediastack.sh wire"* ]] || fail_ "applied: wire ran, nothing left to remember: $OUT"; pass
eq "applied: this version recorded as applied" "$(state_get applied)" "$HEAD_NOW"; pass
[[ "$OUT" != *"Apply with ./mediastack.sh up"* ]] || fail_ "applied: never asks for the up it ran: $OUT"; pass
[[ "$OUT" == *"way back"* ]] || fail_ "applied: the way back still printed: $OUT"; pass
fresh; CHANGED="docs/x.md"; PENDING=""
as_run upgrade_finish "$before"
[[ "$OUT" == *"then up (nothing to recreate)."* && "$(paste -sd'|' "$LOG")" == *"up|wire" ]] || fail_ "docs only: up ran, nothing to recreate, wire still run (versions skipped before this one): $OUT"; pass
fresh; state_del applied; CHANGED="lib/x.sh"; PENDING=""; WIRE_RC=1
as_run upgrade_finish "$before"
(( RC != 0 )) && [[ "$OUT" == *"applied and running, but wire reported failures"* && "$OUT" == *"way back"* ]] || fail_ "wire failed after up: the upgrade fails, says what to run, the way back printed: $OUT"; pass
eq "wire failed: the version is still recorded (it is applied and running)" "$(state_get applied)" "$HEAD_NOW"; pass
WIRE_RC=0
fresh; state_del applied; CHANGED="lib/x.sh"; PENDING="radarr"; UP_RC=1
as_run upgrade_finish "$before"
(( RC != 0 )) || fail_ "up failed on the new version: the upgrade fails"; pass
[[ "$OUT" == *"the restore point is kept"* && "$OUT" == *"restore --all --from $PT"* ]] || fail_ "up failed: the point kept, the way back printed: $OUT"; pass
[[ "$OUT" != *"Upgrade applied"* ]] || fail_ "up failed: never says applied: $OUT"; pass
[[ "$(paste -sd'|' "$LOG")" != *wire* && -z "$(state_get applied)" ]] || fail_ "up failed: no wire, nothing recorded as applied (the next command says so): $(paste -sd'|' "$LOG")"; pass
UP_RC=0

# ---- the version applied: a gap said, doctor's finding, upgrade with nothing to pull finishes it ----
fresh; state_del applied
[[ "$(applied_gap)" == "this version (ccc3333) has no record of its upgrade steps having run" ]] || fail_ "no record, a .env: a gap: $(applied_gap)"; pass
state_set applied aaa1111bbbb2222; [[ "$(applied_gap)" == *"arrived without its upgrade steps — the version applied is aaa1111" ]] || fail_ "another version recorded: a gap naming it: $(applied_gap)"; pass
state_set applied "$HEAD_NOW"; [[ -z "$(applied_gap)" ]] || fail_ "this version recorded: no gap"; pass
state_del applied; ( ENV_FILE=$T/none; [[ -z "$(applied_gap)" ]] ) || fail_ "no .env: nothing was ever applied, nothing owed"; pass
D_FAILS=0; state_set applied aaa1111bbbb2222; r=$(_doctor_applied 2>&1; echo "fails=$D_FAILS")
[[ "$r" == *"arrived without its upgrade steps"*"./mediastack.sh upgrade"* ]] || fail_ "doctor: the gap a finding, with the command: $r"; pass
r=$(applied_warn 2>&1); [[ "$r" == *"arrived without its upgrade steps"*"./mediastack.sh upgrade finishes it"* ]] || fail_ "a command at a terminal: the gap said: $r"; pass
grep -q 'case "$cmd" in help|upgrade|install|configure) ;; \*) \[\[ ! -t 1 \]\] || applied_warn ;; esac' mediastack.sh || fail_ "every command but help, upgrade, install and configure says the gap, at a terminal only"; pass
# upgrade, nothing to pull: finishes from the version recorded, or this one when git no longer knows it
exec() { echo "exec MS_UPGRADE_FROM=${MS_UPGRADE_FROM:-} $*" >> "$LOG"; exit 0; }   # the hand-over ends this process
maint_lock() { :; }   # MAINT_LOCKED is already 1 here (the hand-over section)
git() { [[ "$1" != -c ]] || shift 2; case "$1 ${3:-}" in "status "*|"pull "*) return 0 ;; "rev-parse "*|"-C rev-parse") echo "$HEAD_NOW" ;; "cat-file "*) [[ "$3" == "aaa1111bbbb2222^{commit}" ]] ;; *) return 1 ;; esac; }
: > "$LOG"; state_set applied aaa1111bbbb2222; out=$(cmd_upgrade 2>&1)
[[ "$(cat "$LOG")" == "exec MS_UPGRADE_FROM=aaa1111bbbb2222 $SCRIPT_DIR/mediastack.sh upgrade" && "$out" == *"finishing it now"* ]] || fail_ "up to date, another version applied: finished from it: $(cat "$LOG") $out"; pass
: > "$LOG"; state_set applied 9999999deadbeef; ( cmd_upgrade ) >/dev/null 2>&1
[[ "$(cat "$LOG")" == "exec MS_UPGRADE_FROM=$HEAD_NOW $SCRIPT_DIR/mediastack.sh upgrade" ]] || fail_ "the version recorded unknown to git: this version's steps, whole: $(cat "$LOG")"; pass
: > "$LOG"; state_set applied "$HEAD_NOW"; out=$(cmd_upgrade 2>&1); [[ ! -s "$LOG" && "$out" == *"Already up to date."* ]] || fail_ "up to date and applied: nothing to do: $out"; pass
# the way back when this version's own steps finished: the data goes back, the code stays
UPGRADE_POINT=$T/pt; UPGRADE_OLD_ENV=$T/old.env; sudo() { return 1; }
r=$(upgrade_undo_say "$HEAD_NOW" 2>&1); [[ "$r" != *"reset --hard"* && "$r" == *"restore --all --from pt"* ]] || fail_ "the steps of this same version: no git reset in the way back: $r"; pass
r=$(upgrade_undo_say aaa1111bbbb2222 2>&1); [[ "$r" == *"reset --hard aaa1111bbbb2222"* ]] || fail_ "from an older version: the git reset first: $r"; pass

echo "OK upgrade: $checks checks"
