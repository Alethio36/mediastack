#!/usr/bin/env bash
# drift-live.sh — scripts/drift-sample.sh every --every minutes for --hours,
# appended to one file, then scripts/drift-report.sh over it. Read-only: it
# changes nothing on the stack. Stop it any time (Ctrl-C) and run it again
# with the same --out: samples are appended, the report reads them all.
#   short runs (an hour) prove every series reads on this box: NA and limits
#   are judged, the trend needs --min-span (24 h) and is reported as not judged
#   long runs (48 h+, the long-term validation step: docs/roadmap.md) judge the trend
#
#   scripts/drift-live.sh --hours N [--every MIN] [--out FILE]   (default every 15 min, ~/drift-<time>.tsv)
# Run it on the box, from the repo, in a terminal (tmux for long runs).
set -eEuo pipefail
trap 'echo "ERROR drift-live stopped at line $LINENO (exit $?): $BASH_COMMAND" >&2' ERR
cd "$(dirname "${BASH_SOURCE[0]}")/.."
hours="" every=15 out="$HOME/drift-$(date +%Y%m%d-%H%M%S).tsv"
while (( $# )); do
    case "$1" in
        --hours) hours=${2:?}; shift 2 ;;
        --every) every=${2:?}; shift 2 ;;
        --out)   out=${2:?}; shift 2 ;;
        *) echo "ERROR unknown argument '$1' (accepts: --hours N, --every MIN, --out FILE)" >&2; exit 2 ;;
    esac
done
[[ "$hours" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR --hours N (a whole number, 1 or more)" >&2; exit 2; }
[[ "$every" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR --every MIN (a whole number, 1 or more)" >&2; exit 2; }
[[ -t 0 ]] || { echo "ERROR run it in a terminal (sudo is asked once, then kept alive)" >&2; exit 2; }
sudo -v
( while kill -0 $$ 2>/dev/null; do sudo -n -v 2>/dev/null; sleep 60; done ) </dev/null >/dev/null 2>&1 &
keepalive=$!
trap 'kill $keepalive 2>/dev/null || true' EXIT

end=$(( $(date +%s) + hours * 3600 )); n=0
echo "drift-live: a sample every ${every} min for ${hours} h, into $out"
while :; do
    t0=$(date +%s)
    scripts/drift-sample.sh >> "$out" 2> >(sed 's/^/  sampler: /' >&2)
    n=$((n + 1)); echo "  $(date +%H:%M) sample $n: $(awk -F'\t' -v t="$t0" '$1 >= t' "$out" | wc -l) series, $(awk -F'\t' -v t="$t0" '$1 >= t && $3 == "NA"' "$out" | wc -l) unreadable"
    (( $(date +%s) + every * 60 <= end )) || break
    sleep $(( every * 60 - ($(date +%s) - t0) > 0 ? every * 60 - ($(date +%s) - t0) : 1 ))
done
echo
echo "== the report ($n samples)"
scripts/drift-report.sh "$out"
