#!/usr/bin/env bash
# test-runs.sh — every run recorded in local/runs/ (lib/runs.sh, docs/design-runs.md):
#   * a record: header (verb, commit, who started it, when), every line the run
#     printed, timestamped in the stack's time zone, colours stripped; the
#     footer with the run's own exit code
#   * a record never changes a run: stdout byte for byte when it goes elsewhere
#     than stderr, stdout and stderr in their order when they share a place,
#     the exit code as before; a record that cannot be made is said once
#   * exec keeps one record (upgrade's hand-over); a child process that
#     inherits it writes into it and ends nothing
#   * Ctrl-C, a stop and a hang-up end the record with 130, 143, 129; a killed
#     run has no footer
#   * the verbs whose output is a secret or other people's activity record
#     their header and footer only; a secret .env holds never stays in a record
#   * retention: the newest 20 per verb and options; a failed or unfinished one
#     beyond them stays 30 days
#   * who started it: terminal, panel, systemd <unit>, other
#   * one EXIT trap: hooks only (a second `trap … EXIT` would drop the footer);
#     the sudo keepalive does not hold the record open
# The checks under script(1) read /dev/null: script copies its stdin into
# the terminal it makes, and swallowed whatever the caller piped (a CI loop's list).
# Each case runs main() in its own bash that sources the real entrypoint
# (minus its last line, main "$@"), with fixture verbs added to the registry.
#
#   scripts/test-runs.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
command -v script >/dev/null || { echo "FAIL: needs script(1) (util-linux)" >&2; exit 1; }

lib=$(mktemp .test-runs.XXXXXX)
T=$(mktemp -d); export T
trap 'rm -rf "$lib" "$T"' EXIT
sed '$d' mediastack.sh > "$lib"

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; for f in "$T"/local/runs/*.log; do [[ -e "$f" ]] && { echo "--- $f" >&2; cat "$f" >&2; }; done; exit 1; }

cat > "$T/fx.sh" <<EOF
source "$PWD/$lib"
LOCAL_DIR=\$T/local; ENV_FILE=\$T/env; CGROUP_FILE=\$T/cgroup
repo_owned() { :; }
sudo() { :; }
VERBS+=("fx~fx~free~Internal~fixture~read" "fxexec~fxexec~free~Internal~fixture~read" "fxchild~fxchild~free~Internal~fixture~read" "fxsleep~fxsleep~free~Internal~fixture~read")
cmd_fx() {
    echo "out one"; echo "err one" >&2; printf '\e[32mOK\e[0m green\n'; echo "out two"
    echo "secret: hunter2hunter2"
    [[ "\${1:-}" == fail ]] && die "boom"
    printf 'a\\\\b  \n\ttab \n{"j":[1]}\nno-newline'   # last: a run's output need not end its line
    return 0
}
cmd_fxexec()  { echo "before exec"; exec bash "\$T/after.sh"; }
cmd_fxchild() { echo "parent"; bash "\$T/child.sh"; echo "parent again"; }
cmd_fxsleep() { echo "started"; sleep 5; echo "never"; }
EOF
cat > "$T/after.sh" <<EOF
source "\$T/fx.sh"; cmd_fx() { echo "after exec"; exit 3; }; main fx
EOF
cp "$T/after.sh" "$T/child.sh"; sed -i 's/exit 3/return 0/; s/after exec/child/' "$T/child.sh"
printf 'TZ=America/Los_Angeles\nARR_PASSWORD=hunter2hunter2\n' > "$T/env"

reset() { rm -rf "$T/local" "$T/cgroup"; mkdir -p "$T/local"; }
started() { # started — wait (up to 10s) until fxsleep's record says it is running: a signal before that finds no handler yet (a fixed sleep did, under load)
    local i; for (( i = 0; i < 100; i++ )); do grep -qs ' started$' "$T"/local/runs/*-fxsleep-*.log && return 0; sleep 0.1; done
    echo "FAIL: fxsleep never started (10s)" >&2; return 1
}
run() { bash -c "source \"\$T/fx.sh\"; main $*"; }   # run VERB ARG... — stdout and stderr where the caller sends them
rec() { ls "$T"/local/runs/*-"$1"-*.log 2>/dev/null | tail -n 1; }
footer() { # footer FILE -> its exit line, once the stamper has written it (it may come a moment after the run)
    local i; for (( i = 0; i < 200; i++ )); do [[ "$(tail -n 1 "$1")" == exit:* ]] && break; sleep 0.05; done   # up to 10s: a loaded machine
    tail -n 1 "$1"
}

# ---- a record ----
reset; run fx > "$T/o" 2> "$T/e"; rc=$?
f=$(rec fx); [[ -n "$f" && $rc == 0 ]] || fail_ "fx ran and was recorded (rc=$rc)"; pass
[[ "$(footer "$f")" == "exit:     0 after "*s ]] || fail_ "the footer has the exit code"; pass
head -6 "$f" > "$T/h"
grep -qx '# mediastack run' "$T/h" && grep -qx 'verb:     fx' "$T/h" && grep -qE '^commit:   ' "$T/h" \
    && grep -qx 'by:       other' "$T/h" && grep -qE '^started:  2[0-9-]+T[0-9:]+-0[78]:00$' "$T/h" \
    || fail_ "the header: verb, commit, who, when (in .env's TZ, with its offset)"; pass
grep -qE '^[0-9]{2}:[0-9]{2}:[0-9]{2} out one$' "$f" && grep -qE '^[0-9:]{8} err one$' "$f" \
    || fail_ "every line, stdout and stderr, timestamped"; pass
grep -qE '^[0-9:]{8} OK green$' "$f" && ! grep -q $'\e' "$f" || fail_ "colours stripped"; pass
grep -qE '^[0-9:]{8} secret: <secret:ARR_PASSWORD>$' "$f" && ! grep -q hunter2 "$f" || fail_ "a secret .env holds never stays in the record"; pass
[[ "$(stat -c %a "$f")" == 600 ]] || fail_ "the record is its owner's alone"; pass
reset; run fx fail > /dev/null 2>&1 && fail_ "fx fail fails"
[[ "$(footer "$(rec fx)")" == "exit:     1 after "* ]] && grep -qE '^[0-9:]{8} ERROR boom$' "$(rec fx)" \
    || fail_ "a failed run: its error line and exit 1"; pass

# ---- a record never changes a run ----
reset; run fx > "$T/o1" 2> "$T/e1"
bash -c "source \"\$T/fx.sh\"; run_record_start() { :; }; main fx" > "$T/o0" 2> "$T/e0"
cmp -s "$T/o0" "$T/o1" && cmp -s "$T/e0" "$T/e1" || fail_ "stdout and stderr byte for byte, recorded or not"; pass
reset; run fx > "$T/m1" 2>&1
bash -c "source \"\$T/fx.sh\"; run_record_start() { :; }; main fx" > "$T/m0" 2>&1
cmp -s "$T/m0" "$T/m1" || fail_ "stdout and stderr in one place keep their order"; pass
# a terminal in raw mode (a sudo in the foreground, use_pty): the screen's
# lines still end at the left edge; the record has no \r
reset; script -qec "bash -c 'stty -opost; source \"$T/fx.sh\"; main fx'" "$T/tty" < /dev/null > /dev/null 2>&1 || true
f=$(rec fx); footer "$f" > /dev/null
grep -qa $'out one\r$' "$T/tty" && grep -qa $'err one\r$' "$T/tty" && ! grep -qa $'\r' "$f" \
    || fail_ "a raw terminal gets \\r\\n, the record \\n: $(od -c "$T/tty" | sed -n 1,5p)"; pass
grep -qaE $'^[0-9]{2}:[0-9]{2}:[0-9]{2} out one\r$' "$T/tty" && grep -qaE $'^[0-9]{2}:[0-9]{2}:[0-9]{2} err one\r$' "$T/tty" \
    || fail_ "the screen's lines start with the time, as the record's do: $(od -c "$T/tty" | sed -n 1,5p)"; pass
# the filter itself: a finished line stamped, a prompt (no newline yet) shown at once and unstamped, a blank line blank
scr() { bash -c 'source lib/runs.sh; perl -e "$RUN_SCREEN_PL"' | sed -E 's/[0-9]{2}:[0-9]{2}:[0-9]{2} /T /g'; }
[[ "$(printf 'one\n\nPath [x]: ' | scr)" == $'T one\r\n\r\nPath [x]: ' ]] || fail_ "the screen's filter: lines stamped, the prompt as is: $(printf 'one\n\nPath [x]: ' | scr | od -c | sed -n 1,3p)"; pass
[[ "$( { printf 'Path [x]: '; sleep 0.2; printf 'typed\nnext\n'; } | scr)" == $'Path [x]: typed\r\nT next\r' ]] || fail_ "the line a prompt began is left as typed, the next one stamped"; pass
reset; script -qec "bash -c 'source \"$T/fx.sh\"; main fx' > \"$T/o3\" 2>&1" /dev/null < /dev/null > /dev/null 2>&1 || true
cmp -s "$T/m0" "$T/o3" || fail_ "not a terminal: no \\r added"; pass
# the run ends only once its record has its footer: a systemd unit kills what
# is left of it when its main process exits (found live Nov 2026: a scrub cut off,
# no footer, its .end and temp file left behind, root's)
for how in '> "$T/o4" 2>&1' '> "$T/o4" 2> "$T/e4"'; do
    reset; eval "bash -c 'source \"\$T/fx.sh\"; run_secret_pairs() { sleep 1; }; main fx' $how"
    f=$(rec fx); [[ "$(tail -n 1 "$f")" == "exit:     0 after "* ]] && [[ -z "$(ls "$T"/local/runs/*.log.* 2>/dev/null)" ]] \
        || fail_ "a slow scrub: the footer is written before the run ends ($how): $(tail -n 2 "$f"; ls "$T/local/runs")"; pass
done
reset; : > "$T/local/runs"; run fx > "$T/o2" 2> "$T/e2"; rc=$?   # a file where the folder goes: no record, even for root
[[ $rc == 0 ]] && cmp -s "$T/o0" "$T/o2" && grep -qF 'this run is not recorded' "$T/e2" \
    || fail_ "no record possible: the run is the same, and says so (rc=$rc)"; pass
reset; run nosuchverb > /dev/null 2>&1 || true
[[ -z "$(ls "$T/local/runs" 2>/dev/null)" ]] || fail_ "an unknown verb is refused before anything is recorded"; pass

# ---- exec and children ----
reset; rc=0; run fxexec > "$T/o" 2>&1 || rc=$?
[[ $rc == 3 && $(ls "$T"/local/runs/*.log | wc -l) == 1 ]] || fail_ "exec keeps one record (rc=$rc)"; pass
f=$(rec fxexec); [[ "$(footer "$f")" == "exit:     3 after "* ]] && grep -q 'before exec' "$f" && grep -q 'after exec' "$f" \
    || fail_ "the exec'd script writes into it and ends it with its own exit code"; pass
reset; run fxchild > "$T/o" 2>&1
f=$(rec fxchild); [[ $(ls "$T"/local/runs/*.log | wc -l) == 1 && "$(footer "$f")" == exit:* && $(grep -c '^exit:' "$f") == 1 ]] \
    && grep -qE '[0-9:]{8} child$' "$f" && grep -q 'parent again' "$f" \
    || fail_ "a child writes into the parent's record and ends nothing"; pass

# ---- how a run ends ----
for s in TERM:143 HUP:129; do
    reset; bash -c "source \"\$T/fx.sh\"; main fxsleep" > /dev/null 2>&1 & p=$!
    started; kill -"${s%%:*}" "$p"; pkill -"${s%%:*}" -P "$p" sleep 2>/dev/null || true; wait "$p" 2>/dev/null || true
    [[ "$(footer "$(rec fxsleep)")" == "exit:     ${s#*:} after "* ]] || fail_ "SIG${s%%:*} ends the record with ${s#*:}"; pass
done
reset; (started; printf '\003'; sleep 1) | script -qec "bash -c 'source \"$T/fx.sh\"; main fxsleep'" /dev/null > /dev/null 2>&1 || true
f=$(rec fxsleep); [[ "$(footer "$f")" == "exit:     130 after "* ]] && grep -qx 'by:       terminal' "$f" \
    || fail_ "Ctrl-C at a terminal ends the record with 130"; pass
reset; bash -c "source \"\$T/fx.sh\"; main fxsleep" > /dev/null 2>&1 & p=$!
started; kill -KILL "$p"; wait "$p" 2>/dev/null || true; sleep 0.5
f=$(rec fxsleep); grep -q 'started' "$f" && ! grep -q '^exit:' "$f" || fail_ "a killed run has no footer: it never finished"; pass

# ---- verbs whose output is not recorded ----
bash -c "source \"$PWD/$lib\"; for v in \"\${RUNS_HEADER_ONLY[@]}\"; do verb_entry \"\$v\" >/dev/null || { echo \"\$v\"; exit 1; }; done" \
    || fail_ "every header-only verb is a verb"; pass
reset; bash -c "source \"\$T/fx.sh\"; VERBS+=(\"credentials~credentials~free~Internal~x\"); cmd_credentials() { echo 'admin: s3cr3t-value'; }; main credentials" > "$T/o" 2>&1
f=$(rec credentials); grep -q 's3cr3t-value' "$T/o" && ! grep -q 's3cr3t' "$f" && grep -q '^output: not recorded' "$f" \
    && [[ "$(footer "$f")" == "exit:     0 after "* ]] || fail_ "credentials: shown, never recorded; header and footer kept"; pass

# ---- retention ----
# a record's age is the date in its name (when it started): the names here are
# written relative to today, so the case holds whatever day it runs
day() { date -d "$1 days ago" +%Y%m%d; }
runs_fixture() {
    reset; mkdir -p "$T/local/runs"; cd "$T/local/runs"
    for i in $(seq -w 1 25); do printf 'x\n---\nexit:     0 after 1s\n' > "$(day $((26 - 10#$i)))-0000${i}-vw-1$i.log"; done
    printf 'x\n---\nexit:     1 after 1s\n' > "$(day 29)-000001-vw-901.log"   # failed, 29 days old
    printf 'x\n' > "$(day 29)-000002-vw-902.log"                             # unfinished, 29 days old
    printf 'x\n' > "$(day 31)-000003-vw-903.log"                             # unfinished, 31 days old
    printf 'x\n---\nexit:     0 after 1s\n' > "$(day 40)-000000-vw--full-1.log"
    for i in $(seq -w 1 22); do printf 'x\n---\nexit:     0 after 1s\n' > "$(day 2)-0000${i}-other-$i.log"; done
    cd - > /dev/null
}
runs_fixture
bash -c "source \"\$T/fx.sh\"; RUNS_DIR=\$T/local/runs; run_prune"
ls "$T/local/runs" > "$T/kept"
[[ $(grep -c -- '-vw-1' "$T/kept") == 20 ]] && ! grep -q -- '-vw-101.log' "$T/kept" && grep -q -- '-vw-125.log' "$T/kept" \
    || fail_ "the newest 20 successful runs per verb: $(tr '\n' ' ' < "$T/kept")"; pass
grep -q vw-901 "$T/kept" && grep -q vw-902 "$T/kept" && ! grep -q vw-903 "$T/kept" \
    || fail_ "beyond them, failed and unfinished runs stay 30 days — by the date in the name: $(tr '\n' ' ' < "$T/kept")"; pass
grep -q 'vw--full-1' "$T/kept" || fail_ "a verb's options count apart"; pass
[[ $(grep -c -- '-other-' "$T/kept") == 20 ]] || fail_ "the full sweep: every verb's"; pass
# a run prunes only its own verb's records: they are what it adds to
runs_fixture
bash -c "source \"\$T/fx.sh\"; RUNS_DIR=\$T/local/runs; run_prune vw"
ls "$T/local/runs" > "$T/kept"
[[ $(grep -c -- '-vw-1' "$T/kept") == 20 ]] && ! grep -q vw-903 "$T/kept" && grep -q vw-901 "$T/kept" \
    || fail_ "its own verb pruned as before: $(tr '\n' ' ' < "$T/kept")"; pass
[[ $(grep -c -- '-other-' "$T/kept") == 22 ]] && grep -q 'vw--full-1' "$T/kept" \
    || fail_ "another verb's, and its own with other options, left for the sweep: $(tr '\n' ' ' < "$T/kept")"; pass
grep -q 'run_prune "$key"' lib/runs.sh && grep -q 'run_prune )' <(awk '/^_doctor_runs\(\)/,/^}/' lib/doctor.sh) \
    || fail_ "a run prunes its own verb's; doctor (its nightly timer) sweeps every verb's"; pass

# ---- doctor: runs that never finished ----
reset; mkdir -p "$T/local/runs"; d=$T/local/runs
hdr() { printf '# mediastack run\nverb:     %s\ncommit:   x\nby:       %s\nstarted:  %s\n---\n' "$1" "$2" "$3"; }
{ hdr wire terminal 2026-11-12T21:46:32-08:00; echo "21:46:33 working"; } > "$d/20261112-214632-wire-999999.log"     # dead pid, no footer
{ hdr doctor terminal t; echo x; printf -- '---\nexit:     0 after 1s\n'; } > "$d/20261112-214700-doctor-999998.log"
{ hdr update other t; } > "$d/20261101-000000-update-999997.log"; touch -d '8 days ago' "$d/20261101-000000-update-999997.log"
bash -c 'exec -a mediastack.sh sleep 5' & alive=$!
{ hdr up terminal t; } > "$d/20261112-214800-up-$alive.log"
out=$(bash -c "source \"\$T/fx.sh\"; _doctor_runs")
kill "$alive" 2>/dev/null || true
[[ "$out" == *"a run never finished: wire (started 2026-11-12T21:46:32-08:00, by terminal)"*"local/runs/20261112-214632-wire-999999.log"* ]] \
    || fail_ "doctor names a run that never finished, when and by whom, and its record: $out"; pass
[[ "$out" != *doctor* || "$out" == *"never finished: wire"* ]] && [[ "$out" != *"never finished: up"* && "$out" != *"never finished: update"* && "$out" != *"never finished: doctor"* ]] \
    || fail_ "not a finished run, one still going, or one older than 7 days: $out"; pass
reset; mkdir -p "$T/local/runs"; out=$(bash -c "source \"\$T/fx.sh\"; _doctor_runs")
[[ "$out" == *"every run of the last 7 days finished"* ]] || fail_ "none unfinished: said so: $out"; pass
# a run a signal ended has its footer, yet what came after never ran (the test box, 29 Dec 2026: the night's
# update, killed by a reboot while it pulled, read "every run finished")
reset; mkdir -p "$T/local/runs"; d=$T/local/runs
{ hdr "update --auto" "systemd mediastack-update" 2026-12-29T04:00:05-08:00; echo "04:00:12 ── Update: restore point first ────────"
  echo "04:04:17 ── Pulling images ────────────────────────────"; echo "04:04:17 :: pulling from registries"; printf -- '---\nexit:     143 after 295s\n'; } > "$d/20261229-040005-update--auto-815923.log"
{ hdr "leak-test" terminal t; printf -- '---\nexit:     2 after 9s\n'; } > "$d/20261229-050000-leak-test-1.log"
{ hdr "wire" terminal t; echo "01:00:00 ── wire: jellyfin (1 of 2) ──────"; printf -- '---\nexit:     130 after 3s\n'; } > "$d/20261229-010000-wire-2.log"
out=$(bash -c "source \"\$T/fx.sh\"; _doctor_runs")
[[ "$out" == *"a run was stopped part way: update --auto (started 2026-12-29T04:00:05-08:00, by systemd mediastack-update) — exit 143, a reboot, a shutdown or a kill, in \"Pulling images\": what came after did not run — its record: local/runs/20261229-040005-update--auto-815923.log"* ]] \
    || fail_ "a run a signal ended: named, its signal, the step it was in, its record: $out"; pass
[[ "$out" == *"wire (started t, by terminal) — exit 130, Ctrl-C, in \"wire: jellyfin (1 of 2)\""* && "$out" != *leak-test* && "$out" != *"every run"* ]] \
    || fail_ "Ctrl-C said as such; a run that failed on its own is not one: $out"; pass

# ---- who started it ----
by() { local f; f=$(rec fx); footer "$f" >/dev/null; sed -n 4p "$f"; }   # read once finished: its last step rewrites it (the scrub), and a read then found it empty
seen() { printf '%s (records: %s)' "$1" "$(ls -l --time-style=+%T.%N "$T"/local/runs/ 2>&1 | tr '\n' ';')"; }   # what the check itself read, and the folder then
reset; echo "0::/system.slice/mediastack-people.service" > "$T/cgroup"; run fx > /dev/null 2>&1
r=$(by); [[ "$r" == "by:       systemd mediastack-people" ]] || fail_ "a timer's run names its unit: $(seen "$r")"; pass
reset; SUDO_USER=olivetin run fx > /dev/null 2>&1 < /dev/null
r=$(by); [[ "$r" == "by:       panel" ]] || fail_ "the panel's: $(seen "$r")"; pass

# ---- run_gone: read in bash, quiet when the run is gone between its two looks ----
# (2>/dev/null after the < came too late: the failed open spoke, into dispatch's output — found by coverage.sh's timing, Dec 2026)
bash -c "source lib/runs.sh; sleep 0.2 & p=\$!; ! run_gone \$p && wait && run_gone \$p && run_gone 999999" || fail_ "run_gone: live, then reaped, then none"; pass
late=$(grep -rnE '\bread -r[^#]*[^<]<[[:space:]]*"[^"]*"[[:space:]]*2>/dev/null' lib services mediastack.sh || true)
[[ -z "$late" ]] || fail_ "a read whose 2>/dev/null comes after its < (a file gone in between still speaks): $late"; pass

# ---- one EXIT trap; the keepalive lets go ----
traps=$(grep -rnE '^[[:space:]]*\(?[[:space:]]*trap .*EXIT' mediastack.sh lib services | grep -vE '^lib/common\.sh:.*trap run_exit_hooks EXIT' || true)
[[ "$(wc -l <<<"$traps")" == 2 && "$traps" == *"lib/backup.sh"*"stopped_restart EXIT"* && "$traps" == *"audiobookshelf.sh"*"link_abs_close"* ]] \
    || fail_ "EXIT traps only in subshells (stopped_run, link-account); the main shell's go through on_exit: $traps"; pass
reset; script -qec "bash -c 'source \"$T/fx.sh\"; id() { echo 1000; }; main fx'" /dev/null < /dev/null > /dev/null 2>&1 || true
f=$(rec fx); sleep 0.3; [[ "$(tail -n 1 "$f")" == exit:* ]] || fail_ "with the sudo keepalive running, the footer comes at once"; pass

echo "OK runs: $checks checks"
