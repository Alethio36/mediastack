#!/usr/bin/env bash
# test-drift.sh — scripts/drift-report.sh on generated series whose answer is
# known (48 hours, a sample every 15 minutes, noise from a fixed seed):
#   * pass: flat with noise, a sawtooth (a log that rotates), one that levels
#     off after start-up, slow growth far from its limit
#   * FAIL: steady growth with no limit (a leak), growth that reaches its limit
#     within the horizon, a value past its limit, a series with an NA
#   * not judged: a series of one hour (too short) — never a FAIL by itself
#   * samples out of order are put in order; --only keeps one prefix
#   * --runs: only a series' latest run (run/<name>) is judged; none recorded: all
#   * over 20 seeds: a sawtooth and a slow start-up pass, a leak fails
# and the sampler's size parser (scripts/drift-sample.sh --to-bytes).
#
#   scripts/test-drift.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
checks=0
pass()  { checks=$((checks + 1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# gen NAME KIND [SEED] -> 48h of samples ("EPOCH NAME VALUE LIMIT")
gen() {
    awk -v name="$1" -v kind="$2" -v seed="${3:-7}" 'function rnd() { seed = (seed * 16807) % 2147483647; return seed / 2147483647 }   # its own: mawk ignores the srand seed (Debian mawk 1.3.4: random on every run)
    BEGIN {
        t0 = 1764000000
        for (i = 0; i < 192; i++) {
            t = t0 + i * 900; h = i / 4; d = h / 24; lim = "-"; v = 0
            noise = (rnd() - 0.5) * 10
            if (kind == "flat")      v = 100 + noise
            if (kind == "leak")      v = 100 + 20 * d + noise                                # ~20 a day on 100: 20%/day
            if (kind == "sawtooth")  v = (i % 24) * 4 + noise / 5                        # up for 6 h, then reset
            if (kind == "levels")    v = 1000 * (1 - exp(-h / 3)) + noise
            if (kind == "startup")   v = (h < 12 ? 1000 * h / 12 : 1000) + noise            # a 12-hour start-up (a library scan), then flat
            if (kind == "fills")     { v = 100e9 + d * 1e9; lim = sprintf("%.0f", 140e9) }   # 1 GB/day, 40 GB left
            if (kind == "slow")      { v = 100e9 + d * 1e6; lim = sprintf("%.0f", 1e12) }    # 1 MB/day, 900 GB left
            if (kind == "over")      { v = 18 + int(i / 60); lim = 20 }                       # reaches 21
            if (kind == "na")        v = (i == 50 ? "NA" : 100 + noise)
            if (kind == "short" && i >= 4) break
            if (kind == "short")     v = 100 + i * 50
            if (v != "NA" && v < 0) v = 0   # bytes and counts: never below 0
            printf "%d\t%s\t%s\t%s\n", t, name, (v == "NA" ? "NA" : sprintf("%.0f", v)), lim
        } }'
}
for k in flat leak sawtooth levels fills slow over na short; do gen "s/$k" "$k"; done > "$T/all.tsv"
gen pile/points fills >> "$T/all.tsv"   # restore points growing to their retention: by design, never a trend FAIL
shuf --random-source=<(yes) "$T/all.tsv" > "$T/shuffled.tsv"   # out of order, as concatenated files can be

rc=0; scripts/drift-report.sh "$T/shuffled.tsv" > "$T/out" || rc=$?
line() { grep -E "^[A-Za-z-]+ +s/$1:" "$T/out" || true; }
for k in flat sawtooth levels slow; do
    [[ "$(line "$k")" == "ok   s/$k:"* ]] || fail_ "$k passes: $(line "$k")"; pass
done
[[ "$(line leak)" == "FAIL s/leak: grows"*"no limit" ]] || fail_ "steady growth with no limit: a FAIL: $(line leak)"; pass
[[ "$(line fills)" == "FAIL s/fills: grows"*"reaches its limit"* ]] || fail_ "growth that reaches its limit within the horizon: a FAIL: $(line fills)"; pass
[[ "$(line over)" == "FAIL s/over: past its limit"* ]] || fail_ "a value past its limit: a FAIL: $(line over)"; pass
[[ "$(line na)" == "FAIL s/na: unreadable in 1 of 192 samples" ]] || fail_ "an NA: a FAIL: $(line na)"; pass
[[ "$(line short)" == "--   s/short: trend not judged"* ]] || fail_ "one hour: not judged, not a FAIL: $(line short)"; pass
[[ "$(grep '^[a-zA-Z-]* *pile/points:' "$T/out")" == "ok   pile/points: within its retention"* ]] || fail_ "a pile growing to its retention passes: $(grep 'pile/points' "$T/out")"; pass
[[ "$rc" == 1 && "$(tail -1 "$T/out")" == "drift-report: 10 series, 9 judged for trend, 4 FAIL" ]] || fail_ "4 FAILs, exit 1: rc=$rc $(tail -1 "$T/out")"; pass

# the horizon decides: the same filling disk, 30 days of horizon instead of 180
[[ "$(scripts/drift-report.sh --horizon 30 --only s/fills "$T/all.tsv" | sed -n 1p)" == "ok   s/fills: grows"*"days away" ]] || fail_ "40 days to its limit is beyond a 30-day horizon"; pass
# --only, and a clean run exits 0
rc=0; out=$(scripts/drift-report.sh --only s/flat "$T/all.tsv") || rc=$?
[[ "$rc" == 0 && "$out" == *"1 series, 1 judged"* ]] || fail_ "--only keeps one prefix; no FAIL: exit 0: rc=$rc $out"; pass
# too short a window: nothing judged for trend, the limit and NA rules still hold
rc=0; scripts/drift-report.sh --min-span 100 "$T/all.tsv" > "$T/out2" || rc=$?
[[ "$rc" == 1 && "$(tail -1 "$T/out2")" == *", 0 judged for trend, 2 FAIL" ]] || fail_ "under --min-span: only limits and NAs fail: $(tail -1 "$T/out2")"; pass
# no samples at all
rc=0; : > "$T/empty"; scripts/drift-report.sh "$T/empty" > /dev/null || rc=$?
[[ "$rc" == 2 ]] || fail_ "no samples: exit 2 (rc=$rc)"; pass

# however the noise falls: a sawtooth (its swing) and a slow start-up (growth is measured past it) never
# read as growth, and a leak always does — one seed alone missed both rules (Dec 2026)
for seed in $(seq 1 20); do
    for k in sawtooth startup leak; do gen "s/$k" "$k" "$seed"; done > "$T/seed.tsv"
    r=$(scripts/drift-report.sh "$T/seed.tsv" || true)
    [[ "$r" == *"ok   s/sawtooth:"* && "$r" == *"ok   s/startup:"* && "$r" == *"FAIL s/leak:"* ]] \
        || fail_ "seed $seed: sawtooth and start-up pass, the leak fails: $(grep -E '^(ok|FAIL)' <<<"$r" | tr '\n' ' ')"
done; pass

# the sampler's parser: docker's units (disk decimal, memory binary) and compose's log caps
# --runs: with no run/ series every sample counts (samples from before it was recorded); a run/ series is never judged
gen m leak > "$T/runs.tsv"
out=$(scripts/drift-report.sh --runs "$T/runs.tsv" 2>&1) && rc=0 || rc=$?
[[ $rc == 1 && "$out" == *"FAIL m: grows"* ]] || fail_ "--runs, no run/ series: judged as before: $out"; pass
awk -F'\t' '{ printf "%s\trun/m\t%s\t-\n", $1, ($1 < 1764000000 + 30 * 3600 ? 1 : 2) }' "$T/runs.tsv" >> "$T/runs.tsv"
out=$(scripts/drift-report.sh --runs "$T/runs.tsv" 2>&1) && rc=0 || rc=$?
[[ "$out" == *"--   m: trend not judged"* && "$out" != *"run/m"* ]] || fail_ "--runs: only the latest run (18 h) of a 48 h series: $out"; pass
out=$(scripts/drift-report.sh --runs --min-span 12 "$T/runs.tsv" 2>&1) && rc=0 || rc=$?
[[ $rc == 1 && "$out" == *"FAIL m: grows"* ]] || fail_ "--runs: a leak within its latest run still FAILs: $out"; pass

for p in 1.5GiB:1610612736 12.3MB:12300000 10m:10485760 0B:0 512k:524288 4096:4096 garbage:NA; do
    [[ "$(scripts/drift-sample.sh --to-bytes "${p%%:*}")" == "${p#*:}" ]] || fail_ "--to-bytes ${p%%:*} is ${p#*:}: $(scripts/drift-sample.sh --to-bytes "${p%%:*}")"; pass
done

echo "OK drift: $checks checks"
