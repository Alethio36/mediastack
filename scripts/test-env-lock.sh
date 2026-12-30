#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables the sourced code reads (ENV_BACKUP_DIR, SCRIPT_SCHEMA, ENV_LOCK_WAIT, D_FAIL_LINES)
# test-env-lock.sh — .env's write lock (env_locked, lib/common.sh): two runs at
# once never lose each other's change.
#   * two processes rewriting 100 keys each in one .env at once: all 200 changes kept
#   * two processes migrating the same .env at once: each step runs once — the
#     one that waited reads the schema again and finds the work done
#   * a process holding the lock writes again without waiting (re-entrant), and
#     lets go when its write ends: the next process gets it at once
#   * a lock held past ENV_LOCK_WAIT stops the writer, naming the lock file
#   * env_set and env_del refuse a name that is not a variable's
# (Dec 2026, a code review: access tier wrote .env outside the stack's lock,
# and every command migrates .env on load — the 5-minute VPN check too.)
#
#   scripts/test-env-lock.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
ENV_FILE=$T/.env LOCAL_DIR=$T/local ENV_BACKUP_DIR=$T/local/env-backups
repo_owned() { :; }

# ---- two writers at once ----
# both rewrite keys already there (sed -i's rename): appending a new key is atomic, a rewrite is not
for i in $(seq 1 100); do printf 'LOCK_A_%s=old\nLOCK_B_%s=old\n' "$i" "$i"; done > "$ENV_FILE"
writer() { local i; for i in $(seq 1 100); do env_set "LOCK_${1}_$i" "v$i"; done; }
( writer A ) & a=$!
( writer B ) & b=$!
wait "$a" "$b"
n=$(grep -cE '^LOCK_[AB]_[0-9]+=v[0-9]+$' "$ENV_FILE" || true)
[[ "$n" == 200 ]] || fail_ "two writers at once: all 200 changes kept (found $n — the rest lost to the other's rewrite)"; pass

# ---- two migrations at once ----
( SCRIPT_SCHEMA=3
  printf 'ENV_SCHEMA=1\n' > "$ENV_FILE"
  migrate_env_1_to_2() { echo 1-2 >> "$T/steps"; sleep 0.4; }
  migrate_env_2_to_3() { echo 2-3 >> "$T/steps"; sleep 0.4; }
  info() { :; }
  ( migrate_env ) & m1=$!
  sleep 0.1
  ( migrate_env ) & m2=$!
  wait "$m1" "$m2" )
[[ "$(sort "$T/steps" | tr '\n' ' ')" == "1-2 2-3 " && "$(env_get ENV_SCHEMA)" == 3 ]] \
    || fail_ "two migrations at once: each step once, schema 3 (steps: $(tr '\n' ' ' < "$T/steps"), schema $(env_get ENV_SCHEMA))"; pass

# ---- re-entrant, and let go ----
( env_locked env_set INNER yes ) || fail_ "a write inside the lock's hold: no wait for itself"
[[ "$(env_get INNER)" == yes ]] || fail_ "the write inside the hold landed"; pass
t0=$SECONDS; ( ENV_LOCK_WAIT=5; env_set AFTER yes ); (( SECONDS - t0 < 3 )) || fail_ "the lock is let go when a write ends"; pass

# ---- a lock held too long stops the writer, naming it ----
exec {hold}<"$LOCAL_DIR/env.lock"; flock "$hold"
out=$( ( ENV_LOCK_WAIT=1; env_set BLOCKED yes ) 2>&1 ) && fail_ "a lock held elsewhere: the writer stops"
exec {hold}<&-
[[ "$out" == *"held .env's lock ($LOCAL_DIR/env.lock) for 1s"* && -z "$(env_get BLOCKED)" ]] || fail_ "it names the lock, and writes nothing: $out"; pass
# who holds it, with no fuser: flock (the locker) has exited, this shell keeps it by its descriptor
[[ "$out" == *"took the lock and has exited"* && "$out" == *"pid $$ "*"test-env-lock"*"has it open"* && "$out" != *fuser* ]] \
    || fail_ "it names who holds the lock: $out"; pass

# the stack's own runs in progress named first, by unit, with when they started (a backup's hold was found by hand: the test box, 30 Dec 2026)
out=$( systemctl() { case "$1 $*" in "list-units "*) printf 'mediastack-backup.service loaded activating start Mediastack nightly backup\nother.service loaded activating start x\n' ;;
           *"-p Description"*) echo "Mediastack nightly backup" ;; *"-p ExecMainStartTimestamp"*) echo "Wed 2026-12-30 05:00:04 PST" ;; esac; }
       exec {hold}<"$LOCAL_DIR/env.lock"; flock "$hold"; lock_holders "$LOCAL_DIR/env.lock" )
[[ "$(sed -n 1p <<<"$out")" == "  mediastack-backup.service is running (since 05:00:04): Mediastack nightly backup — the likely holder (systemctl status mediastack-backup.service)" \
    && "$out" != *other.service* && "$out" == *"took the lock and has exited (a flock run for its caller): its caller holds it now"* ]] \
    || fail_ "the stack's run in progress named first, nothing else's: $out"; pass
[[ -z "$( systemctl() { :; }; lock_units )" ]] || fail_ "no run of the stack's in progress: no line"; pass

# ---- names ----
out=$( ( env_set 'BAD NAME' x ) 2>&1 ) && fail_ "env_set refuses a name with a space"
[[ "$out" == *"not a variable name"* ]] || fail_ "env_set says why: $out"; pass
out=$( ( env_del 'X=.*' ) 2>&1 ) && fail_ "env_del refuses a pattern for a name"
[[ "$out" == *"not a variable name"* && "$(env_get INNER)" == yes ]] || fail_ "env_del says why, and deletes nothing: $out"; pass

echo "OK env-lock: $checks checks"
