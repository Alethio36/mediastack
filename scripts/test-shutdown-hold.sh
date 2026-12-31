#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-shutdown-hold.sh — a reboot refused while the stack is half changed
# (lib/runs.sh; the test box, 29 Dec 2026: a reboot typed during the night's
# update killed it part way):
#   * a hold asks systemd for a block lock on shutdown, named for this run,
#     saying why and how to override, held until this process ends (tail
#     --pid: an upgrade's exec, a kill -9); one it does not get is said
#   * holds nest: the lock goes with the outermost release, and only in the
#     shell that took it (a subshell's copy never ends its parent's)
#   * no systemd here: nothing asked, nothing said
#   * restore, rollback, upgrade and rotate-secrets are held for their whole
#     run; an update's or a restore's recreate, and a backup with services
#     stopped, only for that part
#   * at boot, a run the shutdown stopped part way is told to ops once
#
#   scripts/test-shutdown-hold.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR

mkdir -p "$T/systemd"; SHUTDOWN_SYSTEMD=$T/systemd
warn() { echo "WARN $*" >> "$T/out"; }
# the lock, as programs (the hold execs them): sudo -n systemd-inhibit ARGS... — recorded; --list answers from $T/held
mkdir -p "$T/bin"
printf '#!/bin/bash\n[ "$1" = -n ] && shift\nexec "$@"\n' > "$T/bin/sudo"
cat > "$T/bin/systemd-inhibit" <<'B'
#!/bin/bash
if [ "$1" = --list ]; then cat "$T/held" 2>/dev/null; exit 0; fi
printf '%s\n' "$@" > "$T/args"
[ -n "${REFUSE:-}" ] || printf 'mediastack (%s) 0 root 1 systemd-inhibit shutdown x block\n' "$PARENT" > "$T/held"
exec sleep 30
B
chmod +x "$T/bin/sudo" "$T/bin/systemd-inhibit"; export PATH="$T/bin:$PATH" T PARENT=$$
unset -f sudo
reset() { rm -f "$T/args" "$T/held" "$T/out"; SHUTDOWN_DEPTH=0; SHUTDOWN_PID=""; SHUTDOWN_OWNER=""; }

reset; shutdown_hold "mediastack restore"
for i in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$T/args" ]] && break; command sleep 0.1; done
mapfile -t A < "$T/args"
[[ "${A[*]}" == "--what=shutdown --mode=block --who=mediastack ($$) --why=mediastack restore is running — wait for it to finish, or: systemctl reboot -i tail --pid=$$ -f /dev/null" ]] \
    || fail_ "a block lock on shutdown, named for this run, why and the override, until this process ends: ${A[*]}"; pass
[[ ! -s "$T/out" && -n "$SHUTDOWN_PID" ]] || fail_ "taken: nothing said: $(cat "$T/out" 2>/dev/null)"; pass
p=$SHUTDOWN_PID
shutdown_hold "mediastack update (recreating containers)"; shutdown_release
kill -0 "$p" 2>/dev/null || fail_ "an inner hold's release keeps the outer lock"; pass
( shutdown_hold x; shutdown_release; shutdown_release ); kill -0 "$p" 2>/dev/null || fail_ "a subshell never ends its parent's lock"; pass
shutdown_release; command sleep 0.2; ! kill -0 "$p" 2>/dev/null || fail_ "the outermost release ends it"; pass
reset; export REFUSE=1; shutdown_hold "mediastack upgrade"; shutdown_release; unset REFUSE
grep -q "WARN a reboot is not refused while mediastack upgrade runs: systemd did not take the stack's shutdown lock" "$T/out" || fail_ "a lock not taken: said: $(cat "$T/out" 2>/dev/null)"; pass
reset; SHUTDOWN_SYSTEMD=$T/none shutdown_hold x; [[ ! -e "$T/args" && ! -s "$T/out" ]] || fail_ "no systemd: nothing asked, nothing said"; pass
SHUTDOWN_SYSTEMD=$T/systemd; shutdown_release

# which runs, and which parts
for v in restore rollback upgrade rotate-secrets; do
    ( shutdown_hold() { echo "$1" > "$T/held-for"; }; rm -f "$T/held-for"; shutdown_hold_for "$v"; [[ "$(cat "$T/held-for" 2>/dev/null)" == "mediastack $v" ]] ) || fail_ "$v: held for its whole run"
done; pass
for v in update backup doctor wire up; do
    ( shutdown_hold() { echo "$1" > "$T/held-for"; }; rm -f "$T/held-for"; shutdown_hold_for "$v"; [[ ! -e "$T/held-for" ]] ) || fail_ "$v: not held for its whole run"
done; pass
grep -q '    shutdown_hold_for "$cmd"' mediastack.sh || fail_ "main holds them"; pass
f=$(awk '/^update_apply\(\)/,/^}/' lib/backup.sh); [[ "$f" == *'shutdown_hold "mediastack $APPLY_VERB (recreating containers)"'* && "$f" == *$'shutdown_release\n}' ]] || fail_ "an update's recreate: held, released"; pass
f=$(awk '/^stopped_run\(\)/,/^}/' lib/backup.sh); [[ "$f" == *'shutdown_hold "mediastack $what (services stopped)"'* && "$f" == *$'shutdown_release\n    return "$rc"\n}' ]] || fail_ "a backup's stop: held until they are up, released"; pass

# at boot: a run the shutdown cut, told once
LOCAL_DIR=$T/local; STATE_DIR=$T/local/state; RUNS_DIR=$T/local/runs; mkdir -p "$RUNS_DIR" "$STATE_DIR"
declare -A ST=(); state_get() { echo "${ST[$1]:-}"; }; state_set() { ST[$1]=$2; }
notify() { printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$T/sent"; }
hdr() { printf '# mediastack run\nverb:     %s\ncommit:   x\nby:       %s\nstarted:  %s\n---\n' "$1" "$2" "$3"; }
{ hdr "update --auto" "systemd mediastack-update" 2026-12-29T04:00:05-08:00; echo "04:04:17 ── Pulling images ────────"; printf -- '---\nexit:     143 after 295s\n'; } > "$RUNS_DIR/20261229-040005-update--auto-815923.log"
{ hdr "restore --all" terminal 2026-12-29T03:00:00-08:00; echo "03:00:10 extracting"; } > "$RUNS_DIR/20261229-030000-restore--all-999999.log"   # no footer: cut
{ hdr "wire" terminal t; printf -- '---\nexit:     130 after 3s\n'; } > "$RUNS_DIR/20261229-050000-wire-2.log"; touch -d '+1 hour' "$RUNS_DIR/20261229-050000-wire-2.log"   # after this boot
bt=$(awk '$1 == "btime" { print $2 }' /proc/stat)
touch -d "@$(( bt - 60 ))" "$RUNS_DIR/20261229-040005-update--auto-815923.log" "$RUNS_DIR/20261229-030000-restore--all-999999.log"
: > "$T/out"; rm -f "$T/sent"; runs_cut_notify
[[ "$(cat "$T/sent")" == "ops|Restarted during a run|"* && "$(cat "$T/sent")" == *'- update --auto (started 2026-12-29T04:00:05-08:00, by systemd mediastack-update), in "Pulling images" — its record: local/runs/20261229-040005-update--auto-815923.log'* \
   && "$(cat "$T/sent")" == *'- restore --all (started 2026-12-29T03:00:00-08:00, by terminal) — its record'* && "$(cat "$T/sent")" != *wire* ]] \
    || fail_ "at boot: the runs the shutdown cut (a signal, or no footer), told to ops; one after the boot not: $(cat "$T/sent" 2>/dev/null)"; pass
grep -q "the host restarted while 2 run(s) were going" "$T/out" || fail_ "and said"; pass
rm -f "$T/sent"; runs_cut_notify; [[ ! -e "$T/sent" ]] || fail_ "told once: $(cat "$T/sent")"; pass
grep -q '(( boot )) && runs_cut_notify' services/gluetun/vpn.sh || fail_ "the boot guard runs it"; pass

echo "OK shutdown-hold: $checks checks"
