#!/usr/bin/env bash
# drift-report.sh — the judge of scripts/drift-sample.sh's samples (EPOCH
# SERIES VALUE LIMIT, TAB-separated; any number of files). Per series:
#   unreadable  any NA: FAIL (a series that cannot be read proves nothing)
#   limit       a value past its LIMIT: FAIL (a retention that did not hold,
#               a log past its cap, a full disk)
#   trend       only over at least --min-span hours (24) and 6 samples:
#               split in thirds, a series whose medians rise third over
#               third, by more than half its own
#               swing within a third (a sawtooth swings and comes back), grows,
#               by the middle third to the last (a start-up is the first).
#               With a LIMIT it FAILs when that growth reaches it within
#               --horizon days (180); without one, when it grows more than
#               --rate % a day (5) of where it was. Flat, noisy, levelled off
#               and sawtooth (a log that rotates, a prune that runs) pass. A
#               pile/ series with a LIMIT is its retention: it grows to it by
#               design, so only the limit rule judges it.
#   --runs      a run/<name> series (VALUE: when that container started) splits
#               every <kind>/<name> series by run: only its latest run is
#               judged for trend — a restart drops memory, and an app that
#               steps up from idle to busy across restarts is no leak (the test
#               box, Dec 2026). Samples taken before run/ was recorded are left
#               out once it is; with no run/ series at all, every sample counts.
# Exit 0 = no FAIL, 1 = a FAIL, 2 = no samples.
#
#   scripts/drift-report.sh [--min-span HOURS] [--horizon DAYS] [--rate PCT] [--only PREFIX] [--runs] FILE...
set -euo pipefail
minspan=24 horizon=180 rate=5 only="" runs=0
while (( $# )); do
    case "$1" in
        --min-span) minspan=${2:?}; shift 2 ;;
        --horizon)  horizon=${2:?}; shift 2 ;;
        --rate)     rate=${2:?}; shift 2 ;;
        --only)     only=${2:?}; shift 2 ;;
        --runs)     runs=1; shift ;;
        --) shift; break ;;
        -*) echo "ERROR unknown option '$1'" >&2; exit 2 ;;
        *) break ;;
    esac
done
(( $# )) || { echo "usage: drift-report.sh [--min-span HOURS] [--horizon DAYS] [--rate PCT] [--only PREFIX] [--runs] FILE..." >&2; exit 2; }
for f in "$@"; do [[ -r "$f" ]] || { echo "ERROR cannot read $f" >&2; exit 2; }; done

awk -F'\t' -v minspan="$minspan" -v horizon="$horizon" -v rate="$rate" -v only="$only" -v runs="$runs" '
function median(lo, hi, s,    i, j, n, a, t) {   # the median of v[s, lo..hi]
    n = 0; for (i = lo; i <= hi; i++) a[++n] = V[s, i]
    for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] > t; j--) a[j + 1] = a[j]; a[j + 1] = t }
    return (n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2
}
function human(x) {
    if (x < 0) return "-" human(-x)
    if (x >= 1024 ^ 3) return sprintf("%.1fG", x / 1024 ^ 3)
    if (x >= 1024 ^ 2) return sprintf("%.1fM", x / 1024 ^ 2)
    if (x >= 1024 * 10) return sprintf("%.0fK", x / 1024)
    return sprintf("%.4g", x)
}
NF < 3 || $1 !~ /^[0-9]+$/ { next }
runs && index($2, "run/") == 1 { r = substr($2, 5); RUN[r, $1] = $3; HASRUN[r] = 1; next }   # when <name> started: marks its runs, never judged
index($2, "run/") == 1 { next }
only != "" && index($2, only) != 1 { next }
{
    s = $2; if (!(s in N)) { order[++ns] = s }
    i = ++N[s]; T[s, i] = $1; RAW[s, i] = $3; L[s, i] = (NF >= 4 ? $4 : "-")
}
END {
    if (ns == 0) { print "drift-report: no samples"; exit 2 }
    fails = 0; judged = 0
    for (k = 1; k <= ns; k++) {
        s = order[k]; n = N[s]
        # in time order (files may be concatenated out of order)
        for (i = 2; i <= n; i++) { tt = T[s, i]; rv = RAW[s, i]; lv = L[s, i]
            for (j = i - 1; j >= 1 && T[s, j] > tt; j--) { T[s, j + 1] = T[s, j]; RAW[s, j + 1] = RAW[s, j]; L[s, j + 1] = L[s, j] }
            T[s, j + 1] = tt; RAW[s, j + 1] = rv; L[s, j + 1] = lv }
        na = 0; m = 0; over = 0; maxv = ""; lim = ""
        # --runs: its name (kind/<name>[/...]) and the run of its newest sample; older runs left out
        svc = s; sub(/^[^\/]*\//, "", svc); sub(/\/.*/, "", svc); latest = ""
        if (runs && (svc in HASRUN)) latest = ((svc, T[s, n]) in RUN) ? RUN[svc, T[s, n]] : "-none-"
        for (i = 1; i <= n; i++) {
            if (latest != "" && !(((svc, T[s, i]) in RUN) && RUN[svc, T[s, i]] == latest)) continue
            if (RAW[s, i] !~ /^[0-9]+(\.[0-9]+)?$/) { na++; continue }
            m++; V[s, m] = RAW[s, i] + 0; TM[s, m] = T[s, i]
            if (L[s, i] ~ /^[0-9]+$/) { lim = L[s, i] + 0; if (V[s, m] > lim) { over++; if (maxv == "" || V[s, m] > maxv) maxv = V[s, m] } }
        }
        bad = 0
        if (na) { printf "FAIL %s: unreadable in %d of %d samples\n", s, na, n; bad = 1 }
        if (over) { printf "FAIL %s: past its limit in %d sample(s) — up to %s, limit %s\n", s, over, human(maxv), human(lim); bad = 1 }
        if (m < 6 || (TM[s, m] - TM[s, 1]) < minspan * 3600) {
            if (!bad) printf "--   %s: trend not judged (%d samples over %.1fh; needs 6 over %sh)\n", s, m, (m ? (TM[s, m] - TM[s, 1]) / 3600 : 0), minspan
            fails += bad; continue
        }
        judged++
        # thirds; growth is measured from the middle one to the last, so a start-up (the first) never counts as growth
        a1 = 1; a2 = int(m / 3); b1 = a2 + 1; b2 = int(2 * m / 3); c1 = b2 + 1; c2 = m
        mA = median(a1, a2, s); mB = median(b1, b2, s); mC = median(c1, c2, s)
        dt = (TM[s, int((c1 + c2) / 2)] - TM[s, int((b1 + b2) / 2)]) / 86400
        growth = (dt > 0) ? (mC - mB) / dt : 0
        # its swing within the middle third: a sawtooth (a log that rotates) swings wide and comes back;
        # growth counts only when the thirds move apart by more than half that swing. And it must go on
        # into the last third: a step up before the middle, then level, moves the first two apart and
        # leaves only noise between the last two (qBittorrent getting work: a leak half the time on noise
        # alone, found by its test, 31 Dec 2026). Steady growth, even slowing, keeps moving: the last two
        # apart by more than a quarter of the first two
        lo = V[s, b1]; hi = V[s, b1]
        for (i = b1; i <= b2; i++) { if (V[s, i] < lo) lo = V[s, i]; if (V[s, i] > hi) hi = V[s, i] }
        rising = (mC > mB && mB > mA && growth > 0 && (mC - mA) > (hi - lo) / 2 && (mC - mB) > (mB - mA) / 4)
        if (bad) { fails++; continue }   # past its limit or unreadable already: that is the finding
        # a pile with a retention: it grows to its limit by design, and the limit rule above holds it
        if (index(s, "pile/") == 1 && lim != "") { printf "ok   %s: within its retention (%s of %s)\n", s, human(V[s, m]), human(lim); continue }
        if (!rising) { printf "ok   %s: no steady growth (now %s)\n", s, human(V[s, m]); continue }
        if (lim != "") {
            days = (lim - V[s, m]) / growth
            if (days <= horizon) { printf "FAIL %s: grows ~%s/day — reaches its limit (%s) in ~%d days\n", s, human(growth), human(lim), days; fails++ }
            else printf "ok   %s: grows ~%s/day, its limit (%s) ~%d days away\n", s, human(growth), human(lim), days
        } else {
            rel = 100 * growth / (mB > 1 ? mB : 1)
            if (rel > rate) { printf "FAIL %s: grows ~%s/day (%.1f%% a day), no limit\n", s, human(growth), rel; fails++ }
            else printf "ok   %s: grows slowly (~%.2f%% a day)\n", s, rel
        }
    }
    printf "drift-report: %d series, %d judged for trend, %d FAIL\n", ns, judged, fails
    exit (fails ? 1 : 0)
}' "$@"
