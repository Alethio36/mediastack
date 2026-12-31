#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-recycle.sh — the arr recycle bin's contract.
#   * placement: inside DATA_ROOT, outside the media library, no whitespace;
#     the arr's view of the path comes from its own DATA_ROOT mount
#   * a library on another drive than the bin gets no bin (a copy, not a move)
#   * wire only changes a bin it set: unset -> set (with the on-by-default
#     warning, once), ours -> kept or its days corrected, one set in the arr's
#     UI -> left alone, off -> ours cleared and a hand-set one kept; --dry-run
#     writes nothing; days go out as a number
#   * space: the bin's share of the drive and the drive's free space warn at
#     their thresholds, the nightly watch notifies ops with the advice, and
#     mediastack never deletes from the bin on its own: only the operator's
#     recycle empty does
#   * the verb: status per arr; days and on/off written and applied; empty
#     names what goes, asks (or needs --yes), keeps what is younger than
#     --older-than, and tells ops; the nightly digest says what moved in
#     since the last one, once, and nothing when nothing did
#
#   scripts/test-recycle.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ok() { echo "OK $*" >> "$T/out"; }; info() { echo "INFO $*" >> "$T/out"; }; warn() { echo "WARN $*" >> "$T/out"; }
explain() { echo "EXPLAIN $1" >> "$T/out"; }
sudo() { "$@"; }; chown() { :; }
getent() { if [[ "$1 ${2:-}" == "group mediacenter" ]]; then echo "mediacenter:x:$(id -g):"; else command getent "$@"; fi; }   # the stack's group: this user's here

ENV_FILE=$T/env
envf() { printf 'DATA_ROOT=%s\nRECYCLE_ENABLED=%s\nRECYCLE_ROOT=%s\nRECYCLE_DAYS=%s\n' "$T/data" "$1" "${2:-}" "${3:-7}" > "$ENV_FILE"; }
envf true
mkdir -p "$T/data/media"

# ---- placement ----
[[ "$(recycle_root)" == "$T/data/recycle" ]] || fail_ "default RECYCLE_ROOT: $(recycle_root)"; pass
recycle_check_place /d/recycle /d /d/media >/dev/null || fail_ "inside DATA_ROOT must be allowed"; pass
for bad in /elsewhere/recycle /d /d/media /d/media/recycle "/d/re cycle"; do
    if recycle_check_place "$bad" /d /d/media >/dev/null; then fail_ "$bad must be refused"; fi; pass
done
[[ -z "$(recycle_place_problem)" ]] || fail_ "the default placement must be fine: $(recycle_place_problem)"; pass
envf true "$T/data/media/bin"
[[ "$(recycle_place_problem)" == *"inside the media library"* ]] || fail_ "a bin in the library must be refused"; pass
envf true
for d in 0 7 30; do envf true "" "$d"; [[ "$(recycle_days)" == "$d" ]] || fail_ "RECYCLE_DAYS=$d"; pass; done
for d in -1 abc 07; do envf true "" "$d"; if recycle_days 2>/dev/null; then fail_ "RECYCLE_DAYS=$d must be refused"; fi; pass; done
envf true

# ---- the arr's view of the bin: through its own DATA_ROOT mount ----
RENDERED_JSON=$(jq -n --arg d "$T/data" '{services: {
    radarr: {volumes: [{type: "bind", source: "/cfg/radarr", target: "/config"}, {type: "bind", source: $d, target: "/data"}]},
    sonarr: {volumes: [{type: "bind", source: ($d + "/"), target: "/mnt/lib/"}]},
    other:  {volumes: [{type: "bind", source: "/x", target: "/data"}]} }}')
[[ "$(recycle_cpath radarr)" == /data/recycle/radarr ]] || fail_ "radarr's view: $(recycle_cpath radarr)"; pass
[[ "$(recycle_cpath sonarr)" == /mnt/lib/recycle/sonarr ]] || fail_ "a custom mount target (and trailing slashes): $(recycle_cpath sonarr)"; pass
if recycle_cpath other >/dev/null; then fail_ "an arr without a DATA_ROOT mount must be refused"; fi; pass

# ---- wire: only a bin it set is changed ----
api() { # a fake arr: GET returns $CUR, PUT is logged
    case "$1" in GET) echo "$CUR" ;; PUT) echo "$4" >> "$T/put" ;; POST) echo "$2 $4" >> "$T/post" ;; esac
}
arr_apiver() { echo v3; }
WIRE_DRY=0; WIRE_CHANGES=0; WIRE_FAILS=0
run() { # run CUR -> PUT (last body, or "none") in $PUT, output in $OUT
    CUR=$1; rm -f "$T/put" "$T/out"; RECYCLE_WARNED=0
    arr_recycle radarr http://x key
    PUT=$( [[ -e "$T/put" ]] && tail -1 "$T/put" || echo none ); OUT=$(cat "$T/out" 2>/dev/null || true)
}
run '{"id":1,"recycleBin":"","recycleBinCleanupDays":7,"other":"kept"}'
[[ "$(jq -c '{recycleBin, recycleBinCleanupDays, other}' <<<"$PUT")" == '{"recycleBin":"/data/recycle/radarr","recycleBinCleanupDays":7,"other":"kept"}' ]] \
    || fail_ "unset: must set path + days (a number), keep the rest: $PUT"; pass
[[ "$OUT" == *"EXPLAIN Arr recycle bin (on by default)"* ]] || fail_ "the first set must warn: $OUT"; pass
[[ -d "$T/data/recycle/radarr" ]] || fail_ "the arr's folder must be created"; pass
RECYCLE_WARNED=1; CUR='{"id":1,"recycleBin":"","recycleBinCleanupDays":7}'; rm -f "$T/out"; arr_recycle radarr http://x key
[[ "$(cat "$T/out")" != *EXPLAIN* ]] || fail_ "the warning must show once per run"; pass
run '{"id":1,"recycleBin":"/data/recycle/radarr","recycleBinCleanupDays":7}'
[[ "$PUT" == none ]] || fail_ "already right: nothing to write"; pass
# already set, its folder gone (restored onto a host without the old data, found live Nov 2026)
rm -rf "$T/data/recycle/radarr"
run '{"id":1,"recycleBin":"/data/recycle/radarr","recycleBinCleanupDays":7}'
[[ -d "$T/data/recycle/radarr" && "$PUT" == none ]] || fail_ "the setting already right, its folder missing: the folder made, nothing written ($PUT)"; pass
grep -qx 'http://x/api/v3/command {"name":"CheckHealth"}' "$T/post" \
    || fail_ "a folder made: the arr re-checks its health, or it reports the bin unwritable until its next scheduled check (found live Nov 2026): $(cat "$T/post" 2>/dev/null)"; pass
rm -f "$T/post"; run '{"id":1,"recycleBin":"/data/recycle/radarr","recycleBinCleanupDays":7}'
[[ ! -e "$T/post" ]] || fail_ "nothing made: no re-check asked"; pass
rm -rf "$T/data/recycle/radarr"; WIRE_CHANGES=0
WIRE_DRY=1; run '{"id":1,"recycleBin":"/data/recycle/radarr","recycleBinCleanupDays":7}'; WIRE_DRY=0
[[ ! -d "$T/data/recycle/radarr" ]] && (( WIRE_CHANGES == 1 )) || fail_ "--verify: a missing folder is drift, and nothing is made ($WIRE_CHANGES)"; pass
mkdir -p "$T/data/recycle/radarr"
run '{"id":1,"recycleBin":"/data/recycle/radarr","recycleBinCleanupDays":30}'
[[ "$(jq -c '.recycleBinCleanupDays' <<<"$PUT")" == 7 ]] || fail_ "ours with other days: days corrected: $PUT"; pass
run '{"id":1,"recycleBin":"/data/my-bin","recycleBinCleanupDays":3}'
[[ "$PUT" == none && "$OUT" == *"left alone"* ]] || fail_ "set in the UI: left alone and said: $PUT / $OUT"; pass
WIRE_DRY=1; run '{"id":1,"recycleBin":"","recycleBinCleanupDays":7}'; WIRE_DRY=0
[[ "$PUT" == none ]] || fail_ "--dry-run must write nothing"; pass
envf false
run '{"id":1,"recycleBin":"/data/recycle/radarr","recycleBinCleanupDays":7}'
[[ "$(jq -c '{recycleBin, recycleBinCleanupDays}' <<<"$PUT")" == '{"recycleBin":"","recycleBinCleanupDays":7}' ]] || fail_ "off: ours cleared: $PUT"; pass
run '{"id":1,"recycleBin":"/data/my-bin","recycleBinCleanupDays":3}'
[[ "$PUT" == none ]] || fail_ "off: a hand-set bin is kept"; pass
envf true

# ---- a library on another drive than the bin: refused per arr ----
svc_label() { [[ "$2" == mediastack.rootfolder ]] && echo /data/media/movies; }
mkdir -p "$T/data/media/movies"
[[ "$(recycle_arr_library radarr)" == "$T/data/media/movies" ]] || fail_ "radarr's library on the host: $(recycle_arr_library radarr)"; pass
fsdev_of() { case "$1" in *media/movies*) echo 2 ;; *) echo 1 ;; esac; }   # movies is a second disk
run '{"id":1,"recycleBin":"","recycleBinCleanupDays":7}'
[[ "$PUT" == none && "$OUT" != *EXPLAIN* ]] || fail_ "a library on another drive must not get a bin: $PUT"; pass
fsdev_of() { echo 1; }
run '{"id":1,"recycleBin":"","recycleBinCleanupDays":7}'
[[ "$PUT" != none ]] || fail_ "the same drive must get its bin"; pass
unset -f svc_label fsdev_of

# ---- space ----
GB=$((1024**3))
[[ -z "$(recycle_problems $((9*GB)) $((100*GB)) $((50*GB)))" ]] || fail_ "9% of the drive, half free: no warning"; pass
[[ "$(recycle_problems $((11*GB)) $((100*GB)) $((50*GB)))" == *"11% of the media drive"* ]] || fail_ "11% of the drive must warn"; pass
p=$(recycle_problems $((2*GB)) $((100*GB)) $((5*GB)))
[[ "$p" == *"5.0GiB free"* && "$p" == *"holds 2.0GiB of it"* ]] || fail_ "low free space must say what the bin holds: $p"; pass
[[ "$(recycle_problems 0 $((100*GB)) $((5*GB)))" == *"not the cause"* ]] || fail_ "an empty bin must not be blamed"; pass
recycle_usage() { echo $((20*GB)) $((100*GB)) $((5*GB)); }
notify() { printf '%s\n%s\n' "$2" "$3" > "$T/notified"; }
recycle_watch
grep -q 'Recycle bin needs attention' "$T/notified" && grep -q 'recycle empty' "$T/notified" \
    || fail_ "the nightly watch must notify ops with the advice: $(cat "$T/notified" 2>/dev/null)"; pass
envf false; rm -f "$T/notified"; recycle_watch
[[ ! -e "$T/notified" ]] || fail_ "off: the watch stays quiet"; pass

# ---- mediastack never deletes from the bin on its own: only recycle empty, the operator's verb ----
dels=$(awk '/^[a-z_]+\(\) *\{/ { fn = $1 } /(^|[^a-z_-])rm( |$)|find .*-delete|unlink / { print fn ": " $0 }' lib/recycle.sh)
[[ -z "$(grep -v '^recycle_empty()' <<<"$dels")" ]] || fail_ "lib/recycle.sh deletes outside recycle empty — emptying the bin is the operator's call: $dels"; pass
[[ "$(grep -rn 'recycle_empty ' lib services mediastack.sh | grep -v '^lib/recycle.sh:.*recycle_empty() {' | cut -d: -f1 | sort -u)" == lib/recycle.sh ]] \
    && grep -q 'empty)  recycle_empty "$@"' lib/recycle.sh || fail_ "recycle_empty is reached by the verb alone"; pass

# ---- the verb ----
STATE_DIR=$T/state; mkdir -p "$STATE_DIR"
maint_lock() { :; }; load_env() { :; }; hr() { :; }
arr_instances() { printf '%s\n' radarr sonarr; }
envf true; rm -rf "$T/data/recycle"; mkdir -p "$T/data/recycle/radarr/Movie (2020)" "$T/data/recycle/sonarr"
head -c 3000 /dev/zero > "$T/data/recycle/radarr/Movie (2020)/old.mkv"; head -c 500 /dev/zero > "$T/data/recycle/sonarr/ep.mkv"
recycle_usage() { echo 3500 $((100*GB)) $((50*GB)); }
st=$(cmd_recycle 2>&1; cat "$T/out" 2>/dev/null); rm -f "$T/out"
[[ "$st" =~ radarr[[:space:]]+1[[:space:]]+3.0KiB && "$st" =~ sonarr[[:space:]]+1[[:space:]]+500B && "$st" == *"after 7 days"* ]] || fail_ "status: per arr, files and size: $st"; pass
( cmd_recycle days x ) >/dev/null 2>&1 && fail_ "days: a number or nothing"; pass
applied=0; recycle_apply() { applied=$((applied + 1)); }
cmd_recycle days 14 >/dev/null 2>&1
[[ "$(env_get RECYCLE_DAYS)" == 14 && $applied == 1 ]] || fail_ "days 14: written, and applied to the arrs"; pass
cmd_recycle off >/dev/null 2>&1
[[ "$(env_get RECYCLE_ENABLED)" == false && $applied == 2 ]] || fail_ "off: written, and applied (ours cleared)"; pass
cmd_recycle on >/dev/null 2>&1; [[ "$(env_get RECYCLE_ENABLED)" == true ]] || fail_ "on"; pass
unset -f recycle_apply
notify() { printf '%s\n%s\n' "$2" "$3" > "$T/notified"; }
# empty: nothing older than a day yet — nothing deleted
out=$(recycle_empty --older-than 1 --yes 2>&1; cat "$T/out" 2>/dev/null); rm -f "$T/out"
[[ "$out" == *"nothing to empty older than 1 days"* && -e "$T/data/recycle/radarr/Movie (2020)/old.mkv" ]] || fail_ "--older-than: what moved in since stays: $out"; pass
# without a terminal and without --yes: named, refused, nothing deleted
rc=0; out=$( ( recycle_empty radarr </dev/null ) 2>&1 ) || rc=$?
[[ $rc != 0 && "$out" == *"1 file(s), 3.0KiB — not deleted without a terminal"* && -e "$T/data/recycle/radarr/Movie (2020)/old.mkv" ]] || fail_ "no terminal, no --yes: refused, nothing deleted: $out"; pass
( recycle_empty nosuch --yes ) >/dev/null 2>&1 && fail_ "an arr that is not enabled is refused"; pass
rm -f "$T/notified"; recycle_empty radarr --yes >/dev/null 2>&1; cat "$T/out" > /dev/null 2>&1; rm -f "$T/out"
[[ ! -e "$T/data/recycle/radarr/Movie (2020)" && -d "$T/data/recycle/radarr" && -e "$T/data/recycle/sonarr/ep.mkv" ]] \
    || fail_ "empty radarr: its files and emptied folders gone, its own folder and sonarr's bin kept: $(find "$T/data/recycle")"; pass
grep -q 'Recycle bin emptied' "$T/notified" && grep -q 'radarr: 1 file(s), 3.0KiB' "$T/notified" || fail_ "ops told what went: $(cat "$T/notified" 2>/dev/null)"; pass
# the digest: what moved in since the last one, once
rm -f "$T/notified"; state_del "$RECYCLE_DIGEST_STATE"; recycle_digest
grep -q '1 file(s) moved in since' "$T/notified" && grep -q '(sonarr 1)' "$T/notified" || fail_ "the digest: what moved in, per arr: $(cat "$T/notified" 2>/dev/null)"; pass
rm -f "$T/notified"   # a second on: since the last digest, nothing moved in (whole minutes, and whole seconds, told it again: CI, 31 Dec 2026)
sleep 1; recycle_digest
[[ ! -e "$T/notified" ]] || fail_ "nothing moved in since: no digest: $(cat "$T/notified")"; pass

# no arr enabled: no recycle bin to have, and doctor does not ask for one
# (the install matrix: Jellyfin alone failed doctor on its missing folder, 30 Nov 2026)
out=$( ( arr_instances() { :; }; recycle_on() { true; }; hr() { :; }; D_FAILS=0
         recycle_place_problem() { :; }; recycle_days() { echo 7; }; recycle_root() { echo /nonexistent/recycle; }
         d_fail() { D_FAILS=$((D_FAILS + 1)); echo "DFAIL $1"; }
         _doctor_recycle; echo "fails=$D_FAILS" ) 2>&1 )
[[ "$out" == *"fails=0"* && "$out" != *DFAIL* ]] || fail_ "no arr: nothing to check: $out"; pass

# dir_ensure (lib/common.sh), the bin's folders' way: written only when the folder, its mode or its group
# differ — a settled wire re-applied the same mode and group on every run (scripts/settled-live.sh, Dec 2026)
de() { # de DIR MODE [OWNER] [GROUP] -> "rc=N installs=N mode=…" (stat as the folder now is)
    ( rc=0; : > "$T/de"; install() { echo i >> "$T/de"; command install "$@"; }
      ( dir_ensure "$@" ) >/dev/null 2>&1 || rc=$?
      echo "rc=$rc installs=$(wc -l < "$T/de") mode=$(stat -c '%a' "$1" 2>/dev/null)" )
}
me=$(id -u); grp=$(id -gn)
[[ "$(de "$T/de1/a/b" 2775 "" "$grp")" == "rc=0 installs=1 mode=2775" ]] || fail_ "missing: made, parents too, with its mode: $(de "$T/de1/a/b" 2775 "" "$grp")"; pass
[[ "$(stat -c '%g' "$T/de1/a/b")" == "$(id -g)" ]] || fail_ "the group named is set (by its gid)"; pass
[[ "$(de "$T/de1/a/b" 2775 "" "$grp")" == "rc=0 installs=0 mode=2775" ]] || fail_ "as wanted: nothing written: $(de "$T/de1/a/b" 2775 "" "$grp")"; pass
[[ "$(de "$T/de1/a/b" 2775 "$me" "$(id -g)")" == "rc=0 installs=0 mode=2775" ]] || fail_ "owner and gid as wanted: nothing written"; pass
chmod 755 "$T/de1/a/b"
[[ "$(de "$T/de1/a/b" 2775 "" "$grp")" == "rc=0 installs=1 mode=2775" ]] || fail_ "another mode: put right: $(de "$T/de1/a/b" 2775 "" "$grp")"; pass
[[ "$(de "$T/de1/a/b" 2775 $((me + 1)) "" | cut -d' ' -f2)" == "installs=1" ]] || fail_ "another owner: written"; pass
[[ "$(de "$T/de1/a/b" 2775 "" no-such-group-xyz)" == "rc=1 "* ]] || fail_ "a group the host lacks: stopped"; pass

echo "OK recycle: $checks checks"
