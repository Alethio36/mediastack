#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-checksum.sh — checksum manifests (lib/checksum.sh), on real files:
#   * a first night reads what its share allows, a whole cycle reads it all;
#     each sum is the file's sha256
#   * a rename keeps its sum (known by device and inode), never read again as new
#   * a file whose contents changed while its size and time did not: found,
#     kept on the list, ops told once, its old sum kept; replaced (a new
#     time): off the list; accepted: off the list, its new sum kept
#   * the nights: new and changed files first, then the ones read longest ago,
#     a night's share of the bytes (at least one file)
#   * a name with a line break, a backslash or a tab: read and matched
#   * CHECKSUM_SKIP: a folder never read; a library folder of its own place read
#   * doctor: each file found changed a FAIL, with its fix; how far reading has got
#
#   scripts/test-checksum.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ok() { echo "OK $*" >> "$T/out"; }; info() { echo "INFO $*" >> "$T/out"; }; warn() { echo "WARN $*" >> "$T/out"; }; fail() { echo "FAIL $*" >> "$T/out"; }
d_fail() { echo "DFAIL $1 | $3" >> "$T/out"; }
sudo() { "$@"; }
load_env() { :; }; require_mounts() { :; }; guard_gitignored() { :; }
notify() { echo "NOTIFY $1 $2 $3 $4" >> "$T/notes"; }
manifest_root() { echo "$T/media"; }; manifest_dir() { echo "$T/manifest"; }
systemctl() { return 0; }
LIBS=""; state_get() { [[ "$1" == "$LIB_ACTIVE" ]] && printf '%b' "$LIBS"; return 0; }
CYCLE=1 SKIP=""
env_get() { case "$1" in CHECKSUM_CYCLE_DAYS) echo "$CYCLE" ;; CHECKSUM_MAX_HOURS) echo 1 ;; CHECKSUM_SKIP) echo "$SKIP" ;; CHECKSUM_SCHEDULE) echo '*-*-* 00:30' ;; esac; }
run() { : > "$T/out"; sums_run; }
db() { cat "$T/manifest/sums.tsv"; }
field_of() { P=$2 awk -F '\t' -v f="$1" '{ q = $0; for (i = 1; i < 6; i++) sub(/^[^\t]*\t/, "", q); if (q == ENVIRON["P"]) print $f }' "$T/manifest/sums.tsv"; }   # the path: the last field, tabs and all (ENVIRON: -v would undo its escapes)
sum_of() { field_of 4 "$1"; }
read_at() { field_of 5 "$1"; }

mkdir -p "$T/media/movies/A" "$T/media/tv"
printf 'aaaa' > "$T/media/movies/A/a.mkv"
printf 'bbbb' > "$T/media/movies/A/b.mkv"
printf 'cccc' > "$T/media/tv/c.mkv"
weird="$T/media/tv/odd"$'\n'"name\\with"$'\t'"tab.mkv"; printf 'dddd' > "$weird"

# ---- a first night, a one-day cycle: everything read ----
run
[[ "$(db | wc -l)" == 4 ]] || fail_ "one line a file: $(db)"; pass
[[ "$(sum_of "$T/media/movies/A/a.mkv")" == "$(sha256sum "$T/media/movies/A/a.mkv" | cut -c1-64)" ]] || fail_ "the sum is the file's sha256: $(db)"; pass
esc=${weird//\\/\\\\}; esc=${esc//$'\n'/\\n}
[[ "$(sum_of "$esc")" == "$(printf 'dddd' | sha256sum | cut -c1-64)" ]] || fail_ "a name with a line break, a backslash and a tab: read, matched, escaped as the manifest's: $(db)"; pass
[[ "$(stat -c %a "$T/manifest/sums.tsv")" == 600 ]] || fail_ "the sums are root's alone (600)"; pass

# ---- a rename keeps its sum ----
before=$(read_at "$T/media/movies/A/b.mkv")
mv "$T/media/movies/A/b.mkv" "$T/media/movies/A/b2.mkv"
CYCLE=1000; sleep 1; run   # a long cycle: a night reads one file at most — the renamed one is not new
[[ "$(sum_of "$T/media/movies/A/b2.mkv")" == "$(printf 'bbbb' | sha256sum | cut -c1-64)" && -z "$(sum_of "$T/media/movies/A/b.mkv")" ]] \
    || fail_ "a rename: its sum kept under its new name, the old name gone: $(db)"; pass
grep -q 'not read yet (new, changed, or a first cycle.s backlog: 0 before tonight)' "$T/out" || fail_ "a rename is not new: $(cat "$T/out")"; pass

# ---- the order: new first, then the one read longest ago ----
printf 'eeee' > "$T/media/tv/e.mkv"
run
[[ "$(sum_of "$T/media/tv/e.mkv")" != - && "$(grep -c 'file(s) read tonight' "$T/out")" == 1 ]] && grep -q '1 file(s) read tonight' "$T/out" \
    || fail_ "a new file is read first, alone on a long cycle's night: $(cat "$T/out") $(db)"; pass
oldest=$(db | awk -F '\t' '$4 != "-"' | sort -t $'\t' -k5,5n | sed -n 1p | cut -f6)
sleep 1; run
[[ "$(read_at "$oldest")" -gt "$(read_at "$T/media/tv/e.mkv")" ]] || fail_ "then the one read longest ago: $(db)"; pass

# ---- contents changed, size and time the same: found ----
CYCLE=1
m=$(stat -c %Y "$T/media/tv/c.mkv"); printf 'cXcc' > "$T/media/tv/c.mkv"; touch -d "@$m" "$T/media/tv/c.mkv"
: > "$T/notes"; run
grep -qx "$T/media/tv/c.mkv" <(cut -f5 "$T/manifest/sums-bad.tsv") || fail_ "found: on the list: $(cat "$T/manifest/sums-bad.tsv")"; pass
[[ "$(sum_of "$T/media/tv/c.mkv")" == "$(printf 'cccc' | sha256sum | cut -c1-64)" ]] || fail_ "its old sum kept (it stays found until replaced or accepted)"; pass
grep -q '^NOTIFY ops Media changed on the disk 1 file(s)' "$T/notes" && grep -q '• tv/c.mkv' "$T/notes" && grep -q 'failure$' "$T/notes" \
    || fail_ "ops told, the file named as the library names it: $(cat "$T/notes")"; pass
grep -q '^FAIL checksums: 1 file(s) changed on the disk' "$T/out" || fail_ "the run says it: $(cat "$T/out")"; pass
: > "$T/notes"; sleep 1; run
[[ ! -s "$T/notes" && "$(wc -l < "$T/manifest/sums-bad.tsv")" == 1 ]] || fail_ "the next night: still on the list, told once: $(cat "$T/notes")"; pass

# ---- doctor ----
: > "$T/out"; sums_doctor
grep -q "^DFAIL tv/c.mkv changed on the disk (found $(date +%F)) | replace it from a backup or a fresh download; if the change was yours: ./mediastack.sh manifest checksums accept 'tv/c.mkv'" "$T/out" \
    || fail_ "doctor: a FAIL naming it, with its fix: $(cat "$T/out")"; pass
grep -q '^OK checksums: all 5 file(s) read; the longest ago 0 day(s) ago (a 1-day cycle)' "$T/out" || fail_ "doctor: how far reading has got: $(cat "$T/out")"; pass

# ---- accepted: off the list, its new sum kept ----
: > "$T/out"; sums_accept tv/c.mkv
[[ ! -s "$T/manifest/sums-bad.tsv" && "$(sum_of "$T/media/tv/c.mkv")" == "$(printf 'cXcc' | sha256sum | cut -c1-64)" ]] || fail_ "accepted: off the list, its new sum: $(db)"; pass
( sums_accept nothing-like-it ) 2>/dev/null && fail_ "accept with no match: refused"; pass

# ---- replaced (a new time): off the list ----
m=$(stat -c %Y "$T/media/tv/c.mkv"); printf 'cYcc' > "$T/media/tv/c.mkv"; touch -d "@$m" "$T/media/tv/c.mkv"
sleep 1; run
[[ -s "$T/manifest/sums-bad.tsv" ]] || fail_ "set up: found again"
printf 'cZcc' > "$T/media/tv/c.mkv"; touch -d "@$(( m + 60 ))" "$T/media/tv/c.mkv"
run
[[ ! -s "$T/manifest/sums-bad.tsv" && "$(sum_of "$T/media/tv/c.mkv")" == "$(printf 'cZcc' | sha256sum | cut -c1-64)" ]] || fail_ "replaced: off the list, read as new: $(db)"; pass

# ---- the nights: a share of the bytes, a whole cycle reads it all ----
rm -f "$T/manifest/sums.tsv"; CYCLE=5
for i in 1 2 3 4 5; do sleep 1; run; done
[[ -z "$(db | awk -F '\t' '$4 == "-"')" ]] || fail_ "a five-day cycle: five nights read it all: $(db)"; pass

# ---- library folders: one of its own place read, CHECKSUM_SKIP never ----
mkdir -p "$T/lib2"; printf 'ffff' > "$T/lib2/f.mkv"
LIBS="extra\tmovies\t$T/lib2\n"; CYCLE=1; run
[[ -n "$(sum_of "$T/lib2/f.mkv")" ]] || fail_ "a library folder of its own place: read"; pass
SKIP="$T/lib2"; run
[[ -z "$(sum_of "$T/lib2/f.mkv")" ]] || fail_ "CHECKSUM_SKIP: never read, and off the sums: $(db)"; pass
SKIP=""; rm -rf "$T/lib2"
( run ) 2>/dev/null && fail_ "a library folder not there: refused, nothing read"; pass

echo "OK checksum: $checks checks"
