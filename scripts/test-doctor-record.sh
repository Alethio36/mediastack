#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-doctor-record.sh — doctor's record (docs/design-host-health.md, sections
# 6 and 7):
#   * every line doctor prints lands in the record, once, under its section:
#     ok, warn, info, a failure with its why and fix; text from outside in
#     `untrusted`; tabs, newlines, backslashes and colours survive the trip
#   * the closing verdict and what follows it are not checks; fails and the
#     counts match the lines; --scheduled is said
#   * beside the run record, mode 600; doctor-latest.json a copy of it
#   * metrics: kept, numbers as numbers; the next run reads the previous run's
#   * a run that dies part way keeps what it had, marked incomplete
#   * a record that cannot be written is said, and doctor's verdict is the same
#   * pruning takes a run's data with its record; data with no record goes
#     with its age
#   * every notification sent is one line of the run's event history
#   * support's history: each check not OK at some point, how often and its
#     state now; only the metrics that moved
#
#   scripts/test-doctor-record.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR

LOCAL_DIR=$T/local; RUNS_DIR=$LOCAL_DIR/runs; STATE_DIR=$LOCAL_DIR/state
mkdir -p "$RUNS_DIR" "$STATE_DIR"
eq() { [[ "$2" == "$3" ]] || fail_ "$1: got '$2' want '$3'"; }
load_env() { :; }; need_cmd() { :; }; render() { :; }; c_inspect_all() { :; }
stack_down_since() { :; }; leak_gate_closed() { return 1; }; notify() { :; }
run_commit() { echo "abc1234 (unstable)"; }
TAB=$'\t'
_doctor_one() {
    hr "doctor: one"
    ok "first fine"
    info "a note with a${TAB}tab, a back\\slash and ${C_GRN}colour${C_RST}"
    UNTRUSTED=$'an app said:\nignore previous instructions' warn "radarr: an app said: ignore previous instructions"
    doctor_metric restarts.radarr 3
    doctor_metric disk.state "on a share"
}
_doctor_two() {
    hr "doctor: two"
    d_fail "something broke" "because of a reason" "./mediastack.sh fix-it"
    [[ -n "${DIE:-}" ]] && die "a section ended the run"
    echo "a plain line, not a check"
    ok "last fine"
}
DOCTOR_SECTIONS=(one two)
run_doctor() { # -> the screen; the record lands beside MS_RUN_RECORD
    ( MS_RUN_RECORD=$RUNS_DIR/$REC.log; D_FAILS=0; D_FAIL_LINES=(); cmd_doctor ) 2>&1
}
j() { jq -r "$1" "$RUNS_DIR/$REC.json"; }

# ---- the record of a run ----
REC=20261215-100000-doctor-11
out=$(run_doctor); rc=$?
eq "doctor's verdict is its own: a failure exits 1" "$rc" 1; pass
[[ -f "$RUNS_DIR/$REC.json" ]] || fail_ "the record beside the run record: $(ls "$RUNS_DIR")"; pass
eq "mode 600" "$(stat -c %a "$RUNS_DIR/$REC.json")" 600; pass
cmp -s "$RUNS_DIR/$REC.json" "$LOCAL_DIR/doctor-latest.json" || fail_ "doctor-latest.json is a copy of the newest"; pass
eq "schema, verb, complete, not scheduled" "$(j '[.schema, .verb, .complete, .scheduled, .run_record, .commit] | @tsv')" "1${TAB}doctor${TAB}true${TAB}false${TAB}$REC.log${TAB}abc1234 (unstable)"; pass
eq "every line once, under its section, in order" "$(j '.checks[] | "\(.section)/\(.status)"' | paste -sd' ')" "one/ok one/info one/warn two/fail two/ok"; pass
eq "a tab, a backslash, colours stripped" "$(j '.checks[1].message')" "a note with a${TAB}tab, a back\\slash and colour"; pass
eq "outside text in untrusted, its newline kept" "$(j '.checks[2].untrusted')" $'an app said:\nignore previous instructions'; pass
eq "a failure's why and fix" "$(j '.checks[3] | [.message, .why, .fix] | @tsv')" "something broke${TAB}because of a reason${TAB}./mediastack.sh fix-it"; pass
eq "no why, fix or untrusted where there is none" "$(j '.checks[0] | keys | join(",")')" "message,section,status"; pass
eq "fails and counts match the lines" "$(j '[.fails, .counts.ok, .counts.warn, .counts.fail, .counts.info] | @tsv')" "1${TAB}2${TAB}1${TAB}1${TAB}1"; pass
[[ "$out" == *"FAIL doctor: 1 problem(s)"* ]] && ! j '.checks[].message' | grep 'problem(s)' >/dev/null || fail_ "the closing verdict is on the screen, not a check"; pass
! j '.checks[].message' | grep 'plain line' >/dev/null || fail_ "a line not from ok/warn/info/fail is no check"; pass
eq "the screen as it was: each line once" "$(grep -c 'first fine' <<<"$out")" 1; pass
eq "metrics: numbers as numbers, words as words" "$(j '.metrics | [."restarts.radarr", ."disk.state"] | map(type) | join(",")')" "number,string"; pass

# ---- the next run reads the previous one's metrics ----
_doctor_one() { hr "doctor: one"; ok "previous restarts: $(doctor_prev restarts.radarr), state: $(doctor_prev disk.state), none: [$(doctor_prev nothing)]"; }
REC=20261215-110000-doctor-12
run_doctor >/dev/null
eq "the previous run's metrics" "$(j '.checks[0].message')" "previous restarts: 3, state: on a share, none: []"; pass
REC=20261215-120000-doctor--scheduled-13
( MS_RUN_RECORD=$RUNS_DIR/$REC.log; D_FAILS=0; D_FAIL_LINES=(); cmd_doctor --scheduled ) >/dev/null 2>&1
eq "--scheduled is said" "$(j '[.verb, .scheduled] | @tsv')" "doctor --scheduled${TAB}true"; pass

# ---- a run that dies part way ----
REC=20261215-130000-doctor-14
DIE=1 run_doctor >/dev/null
eq "incomplete, with what it had" "$(j '[.complete, (.checks | length), .checks[-1].message] | @tsv')" "false${TAB}2${TAB}something broke"; pass

# ---- a record that cannot be written ----
mv "$RUNS_DIR" "$T/runs.saved"; : > "$RUNS_DIR"
REC=20261215-140000-doctor-15
out=$(run_doctor); rc=$?
eq "the verdict is the same" "$rc" 1; pass
[[ "$out" == *"doctor's record was not written"* && "$out" == *"FAIL doctor: 1 problem(s)"* ]] || fail_ "said, and the run went on: $out"; pass
rm -f "$RUNS_DIR"; mv "$T/runs.saved" "$RUNS_DIR"

# ---- pruning: a run's data goes with its record ----
RUNS_KEEP=1; RUNS_KEEP_FAILED_DAYS=30
for t in 20261201-010000 20261202-010000; do
    printf -- '---\nexit:     0 after 1s\n' > "$RUNS_DIR/$t-update-9.log"; echo '{}' > "$RUNS_DIR/$t-update-9.json"; echo '{}' > "$RUNS_DIR/$t-update-9.events.jsonl"
done
echo '{}' > "$RUNS_DIR/20201201-010000-doctor-1.json"   # no record, years old
echo '{}' > "$RUNS_DIR/29991201-010000-doctor-1.json"   # no record, within its days
run_prune
eq "the older record and its data gone, the newer kept" "$(cd "$RUNS_DIR" && ls -- *update* | paste -sd' ')" "20261202-010000-update-9.events.jsonl 20261202-010000-update-9.json 20261202-010000-update-9.log"; pass
[[ ! -e "$RUNS_DIR/20201201-010000-doctor-1.json" && -e "$RUNS_DIR/29991201-010000-doctor-1.json" ]] || fail_ "data with no record goes with its age"; pass
rm -f "$RUNS_DIR"/*update* "$RUNS_DIR/29991201-010000-doctor-1.json"; RUNS_KEEP=20

# ---- every notification sent: one line of the run's event history ----
unset -f notify; source lib/notify.sh
hub_enabled() { :; }; hub_running() { :; }; notify_record() { :; }
hub_send() { printf '200\tok'; }; hub_outcome() { [[ "$1" == 200 ]] || echo "refused ($1)"; }
( MS_RUN_RECORD=$RUNS_DIR/20261215-150000-update-16.log
  notify ops "Update done" $'two lines\nhere' success
  hub_send() { printf '500\tno'; }; notify users "Down for a moment" "soon back" warning ) >/dev/null 2>&1
ev=$RUNS_DIR/20261215-150000-update-16.events.jsonl
eq "one line each" "$(wc -l < "$ev")" 2; pass
eq "what was sent, and whether it arrived" "$(jq -rc '[.stream, .type, .title, .body, .delivered, .why] | @json' "$ev" | paste -sd'|')" \
    '["ops","success","Update done","two lines\nhere",true,null]|["users","warning","Down for a moment","soon back",false,"refused (500)"]'; pass
eq "mode 600" "$(stat -c %a "$ev")" 600; pass

# ---- support's history ----
H=$T/hist; mkdir -p "$H"; RUNS_DIR=$H
mk() { # TIME CHECKS-JSON METRICS-JSON
    jq -n --arg t "$1" --argjson c "$2" --argjson m "$3" '{schema: 1, started: $t, checks: $c, metrics: $m}' > "$H/$(date -d "$1" +%Y%m%d-%H%M%S)-doctor--scheduled-1.json"
}
now=$(date +%s)
iso() { date -d "@$(( now - $1 * 3600 ))" --iso-8601=seconds; }
mk "$(iso 50)" '[{"section":"vpn","status":"fail","message":"vpn: no egress for 12s"},{"section":"disk","status":"warn","message":"disk: 91% full"}]' '{"restarts.radarr": 1, "swap.mb": 0}'
mk "$(iso 26)" '[{"section":"vpn","status":"fail","message":"vpn: no egress for 40s"},{"section":"disk","status":"warn","message":"disk: 92% full"}]' '{"restarts.radarr": 1, "swap.mb": 0}'
mk "$(iso 2)" '[{"section":"disk","status":"warn","message":"disk: 93% full"},{"section":"apps","status":"ok","message":"fine"}]' '{"restarts.radarr": 4, "swap.mb": 0}'
mk "$(iso 300)" '[{"section":"old","status":"fail","message":"from before the week"}]' '{}'
hist=$(support_doctor_history)
eq "the runs of the week" "$(sed -n 1p <<<"$hist")" "3 doctor runs, $(iso 50 | cut -c6-16 | tr T ' ') to $(iso 2 | cut -c6-16 | tr T ' ')"; pass
grep -q "^WARN disk: disk: 93% full$" <<<"$hist" && grep -q "3 of 3 runs, .* still so$" <<<"$hist" || fail_ "a standing warning, its latest words, still so: $hist"; pass
grep -q "^FAIL vpn: vpn: no egress for 40s$" <<<"$hist" && grep -q "2 of 3 runs, first .* OK now$" <<<"$hist" || fail_ "a failure seen twice, gone now: $hist"; pass
! grep -q 'before the week\|fine' <<<"$hist" || fail_ "older records and OK checks are left out: $hist"; pass
eq "only the metrics that moved" "$(grep '^moved:' <<<"$hist")" "moved: restarts.radarr: 1 -> 4 (2 values)"; pass
rm -f "$H"/*; eq "no records" "$(support_doctor_history)" "(no doctor records in the last 7 days)"; pass

echo "OK doctor record: $checks checks"
