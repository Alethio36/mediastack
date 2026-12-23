#!/usr/bin/env bash
# test-disk.sh — room on every filesystem the stack writes to (lib/disk.sh):
#   * each root, Docker's data and this folder, one finding per filesystem
#     naming everything that lives on it; a root not made yet is judged where
#     it will be
#   * fail under 2 GiB free or 5% of inodes; warn under 10% free unless more
#     than 50 GiB is left; where the media live, a room warning under room for
#     3 of the library's large files (the 10th largest in the newest manifest:
#     outliers aside; no manifest, no such bar); otherwise ok
#   * doctor counts a fail as a problem; the nightly manifest run tells ops —
#     a failure every night, a warning once a week, the mark cleared once ok
# Sources the real entrypoint (minus its last line, main "$@"); df, sudo and
# docker are stubs reading fixtures.
#
#   scripts/test-disk.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR


G=$(( 1024 ** 3 ))
ENV_FILE=$T/env; STATE_DIR=$T/state; SCRIPT_DIR_REAL=$SCRIPT_DIR
mkdir -p "$T/media" "$T/repo" "$T/var-docker"
printf 'CONFIG_ROOT=%s/repo/config\nDATA_ROOT=%s/media\nCACHE_ROOT=%s/repo/cache\nTRANSCODE_ROOT=%s/repo/transcodes\nBACKUP_ROOT=%s/repo/backups\n' "$T" "$T" "$T" "$T" "$T" > "$ENV_FILE"
SCRIPT_DIR=$T/repo
repo_owned() { :; }
sudo() { "$@"; }
docker() { [[ "$*" == "info --format {{.DockerRootDir}}" ]] && echo "$T/var-docker"; }
# the real df takes exactly what disk_df passes (a stub of df hid -P with --output, found live 13 Nov)
[[ "$(disk_df /)" =~ ^/\ +[0-9]+\ +[0-9]+\ +[0-9]+\ +[0-9]+$ ]] || fail_ "disk_df on / with the real df: '$(disk_df /)'"; pass
# then each path's filesystem from $T/fs.<name> -> "mount size avail inodes free"
fs() { printf '%s %s %s %s %s\n' "$2" "$3" "$4" "$5" "$6" > "$T/fs.$1"; }
disk_df() {
    local f
    case "$1" in "$T"/media*) f=media ;; "$T"/var-docker*) f=docker ;; "$T"/repo*) f=repo ;; *) return 1 ;; esac
    cat "$T/fs.$f"
}
notify() { printf '%s|%s|%s\n' "$1" "$2" "$4" >> "$T/sent"; }
sent() { [[ -e "$T/sent" ]] && wc -l < "$T/sent" || echo 0; }

# ---- the targets and how they group ----
fs repo /srv 100000000000 60000000000 1000000 900000
fs media /mnt/media 20000000000000 15000000000000 0 0
fs docker /var 50000000000 30000000000 1000000 900000
rep=$(disk_report)
[[ $(wc -l <<<"$rep") == 3 ]] || fail_ "one line per filesystem: $rep"; pass
grep -qP '^ok\t/srv\tCONFIG_ROOT, CACHE_ROOT, TRANSCODE_ROOT, BACKUP_ROOT, this folder\t' <<<"$rep" \
    && grep -qP "^ok\t/var\tDocker's data\t" <<<"$rep" && grep -qP '^ok\t/mnt/media\tDATA_ROOT\t' <<<"$rep" \
    || fail_ "each names what lives on it: $rep"; pass
[[ "$(disk_existing "$T/repo/config/not/made")" == "$T/repo" ]] || fail_ "a root not made yet is judged where it will be"; pass

# ---- the levels ----
lvl() { disk_report | awk -F'\t' -v m="$1" '$2 == m { print $1 }'; }
fs repo /srv 100000000000 $(( 2 * G - 1 )) 1000000 900000;           [[ $(lvl /srv) == fail ]] || fail_ "under 2 GiB free: fail"; pass
fs repo /srv 100000000000 $(( 3 * G )) 1000000 40000;                 [[ $(lvl /srv) == fail ]] || fail_ "4% of inodes left: fail"; pass
fs repo /srv 100000000000 $(( 9 * G )) 1000000 900000;                [[ $(lvl /srv) == warn ]] || fail_ "9% free, 9 GiB: warn"; pass
fs media /mnt/media 20000000000000 1000000000000 0 0;                 [[ $(lvl /mnt/media) == ok ]] || fail_ "5% free but 1 TB left: ok"; pass
fs repo /srv 100000000000 $(( 20 * G )) 1000000 900000;               [[ $(lvl /srv) == ok ]] || fail_ "20% free: ok"; pass
fs repo /srv 100000000000 $(( 20 * G )) 0 0;                          [[ $(lvl /srv) == ok ]] || fail_ "a filesystem without inode counts (btrfs, NFS) is judged by space alone"; pass

# ---- room for downloads where the media live: the library's own large files the measure ----
real_manifest=$(declare -f manifest_dir manifest_list)
manifest_dir() { echo "$T/manifest"; }; manifest_list() { ls "$T/manifest" 2>/dev/null | sort; }
mkdir -p "$T/manifest"
fs media /mnt/media 20000000000000 $(( 100 * G )) 0 0
[[ $(lvl /mnt/media) == ok ]] || fail_ "no manifest yet: no such bar (100 GiB left, more than 50 GiB: ok)"; pass
{ for i in 1 2; do printf '%s	0	%s	big/remux%s.mkv
' $(( 90 * G )) "$i" "$i"; done      # two giant remuxes: not the measure
  for i in $(seq 1 12); do printf '%s	0	1%s	films/f%s.mkv
' $(( 40 * G )) "$i" "$i"; done
  for i in $(seq 1 50); do printf '%s	0	2%s	tv/e%s.mkv
' $(( 2 * G )) "$i" "$i"; done; } | gzip > "$T/manifest/20261220-030000.tsv.gz"
[[ "$(disk_room_file)" == $(( 40 * G )) ]] || fail_ "the measure: the 10th largest file, two outliers aside: $(disk_room_file)"; pass
[[ $(lvl /mnt/media) == room ]] || fail_ "100 GiB left, the library's large files 40 GiB: under room for 3 (120 GiB) — a room warning"; pass
fs media /mnt/media 20000000000000 $(( 130 * G )) 0 0;  [[ $(lvl /mnt/media) == ok ]] || fail_ "130 GiB: room for 3 — ok"; pass
fs repo /srv 100000000000 $(( 60 * G )) 1000000 900000;  [[ $(lvl /srv) == ok ]] || fail_ "only where the media live: the config disk is judged by its own rule"; pass
fs media /mnt/media 20000000000000 $(( 1 * G )) 0 0;    [[ $(lvl /mnt/media) == fail ]] || fail_ "under 2 GiB a fail still, room or not"; pass
fs media /mnt/media 20000000000000 $(( 100 * G )) 0 0
out=$(_doctor_disk); [[ "$out" == *"WARN disk /mnt/media (DATA_ROOT)"*"room for fewer than 3 of the library's large files (about 40GiB each)"* ]] || fail_ "doctor: the room warning says how big the library's files are: $out"; pass
rm -f "$T/sent"; rm -rf "$STATE_DIR"; disk_watch > /dev/null; disk_watch > /dev/null
[[ $(sent) == 1 ]] && grep -q '^ops|Little room for downloads|warning$' "$T/sent" || fail_ "nightly: ops told once a week, as a warning: $(cat "$T/sent" 2>/dev/null)"; pass
{ for i in 1 2 3; do printf '%s	0	%s	a%s.mkv
' $(( 10 * G )) "$i" "$i"; done; } | gzip > "$T/manifest/20261221-030000.tsv.gz"
[[ "$(disk_room_file)" == $(( 10 * G )) ]] || fail_ "the newest manifest, fewer than 10 files: its smallest of them: $(disk_room_file)"; pass
rm -rf "$T/manifest" "$STATE_DIR"; rm -f "$T/sent"; eval "$real_manifest"
fs media /mnt/media 20000000000000 15000000000000 0 0

# ---- a filesystem that does not answer (a share whose server is gone, mounted hard): said, never waited on ----
real_df=$(declare -f disk_df)
disk_df() { [[ "$1" == "$T"/media* ]] && return 124; local f; case "$1" in "$T"/var-docker*) f=docker ;; "$T"/repo*) f=repo ;; *) return 1 ;; esac; cat "$T/fs.$f"; }
[[ "$(lvl "$T/media")" == hung ]] || fail_ "a share that does not answer is a line of its own, never skipped: $(disk_report)"; pass
D_FAILS=0; out=$(_doctor_disk); _doctor_disk > /dev/null
(( D_FAILS == 1 )) && [[ "$out" == *"FAIL disk $T/media (DATA_ROOT): does not answer in 10s"* && "$out" == *"bring the server back"* ]] || fail_ "doctor: a FAIL saying it does not answer: $out"; pass
rm -f "$T/sent"; rm -rf "$STATE_DIR"; disk_watch > /dev/null; disk_watch > /dev/null
[[ $(sent) == 2 ]] && grep -q '^ops|A share does not answer|failure$' "$T/sent" || fail_ "nightly: ops told every night: $(cat "$T/sent" 2>/dev/null)"; pass
eval "$real_df"
grep -q 'sudo timeout "$DISK_ANSWER_SECS" df ' <(sed -n '/^disk_df() {/,/^}/p' lib/disk.sh) || fail_ "df itself is time-limited: a dead server never hangs it"; pass
# finding a root's filesystem never waits either: test -e timing out stops the walk there, it never climbs to the local parent
sudo() { [[ "$1 $3 $4" == "timeout test -e" && "$5" == /mnt/dead* ]] && return 124; "$@"; }
[[ "$(disk_existing /mnt/dead/media/x)" == /mnt/dead/media/x ]] || fail_ "a root that does not answer is judged where it is, not on the disk under it: $(disk_existing /mnt/dead/media/x)"; pass
sudo() { "$@"; }
rm -f "$T/sent"; rm -rf "$STATE_DIR"

# ---- doctor ----
fs repo /srv 100000000000 $(( 1 * G )) 1000000 900000
D_FAILS=0; out=$(_doctor_disk); _doctor_disk > /dev/null
(( D_FAILS == 1 )) && [[ "$out" == *"FAIL disk /srv (CONFIG_ROOT, CACHE_ROOT, TRANSCODE_ROOT, BACKUP_ROOT, this folder): 1.0GiB free of 94GiB (1%)"* && "$out" == *"fix : free space there"* ]] \
    || fail_ "doctor: a fail is a problem, named with what lives there and how to fix it ($D_FAILS): $out"; pass
fs repo /srv 100000000000 $(( 9 * G )) 1000000 900000
D_FAILS=0; out=$(_doctor_disk); _doctor_disk > /dev/null
(( D_FAILS == 0 )) && [[ "$out" == *"WARN disk /srv"*"under 10% free; it fails below 2.0GiB"* ]] || fail_ "doctor: a warning, not a problem: $out"; pass
grep -q '_doctor_disk' <(awk '/^_doctor_resources\(\)/,/^}/' lib/doctor.sh) || fail_ "doctor's host resources run it"; pass

# ---- nightly ----
rm -f "$T/sent"; rm -rf "$STATE_DIR"
fs repo /srv 100000000000 $(( 1 * G )) 1000000 900000
disk_watch > /dev/null; disk_watch > /dev/null
[[ $(sent) == 2 ]] && grep -q '^ops|A disk is nearly full|failure$' "$T/sent" || fail_ "a failure reaches ops every night: $(cat "$T/sent")"; pass
rm -f "$T/sent"; fs repo /srv 100000000000 $(( 9 * G )) 1000000 900000
disk_watch > /dev/null; disk_watch > /dev/null
[[ $(sent) == 1 ]] && grep -q '^ops|A disk is getting full|warning$' "$T/sent" || fail_ "a warning reaches ops once: $(cat "$T/sent")"; pass
for f in "$STATE_DIR"/disk-warned-*; do echo $(( EPOCHSECONDS - DISK_WARN_EVERY - 1 )) > "$f"; done
disk_watch > /dev/null; [[ $(sent) == 2 ]] || fail_ "and again a week later"; pass
fs repo /srv 100000000000 $(( 20 * G )) 1000000 900000; disk_watch > /dev/null
[[ -z "$(ls "$STATE_DIR"/disk-warned-* 2>/dev/null)" ]] || fail_ "back to ok: the mark goes, so the next warning is told at once"; pass
# nothing readable: loud in doctor and at night, never silent
disk_df() { return 1; }
D_FAILS=0; _doctor_disk > /dev/null; (( D_FAILS == 1 )) || fail_ "doctor: a space check that cannot run is a problem"; pass
rm -f "$T/sent"; disk_watch > /dev/null; grep -q '^ops|The disk check could not run|failure$' "$T/sent" || fail_ "nightly: ops hears the check did not run"; pass
SCRIPT_DIR=$SCRIPT_DIR_REAL
awk '/^manifest_take\(\)/ { f = 1 } f && /^    disk_watch/ { ok = 1 } f && /scan/ { exit } END { exit !ok }' lib/manifest.sh || fail_ "the nightly manifest checks the disks first"; pass
# a backup at a share's outage: the lock first, then the folder held as the 5-minute check would, then the mounts held-ok (the matrix, 23 Dec 2026)
o=$(awk '/^backup_take\(\)/ { f = 1 } f && /maint_lock backup/ { print "lock" } f && /^    libraries_watch$/ { print "held" } f && /require_mounts held-ok/ { print "mounts"; exit }' lib/backup.sh | paste -sd' ')
[[ "$o" == "lock held mounts" ]] || fail_ "backup: the lock, the hold, then the mounts held-ok — in that order: $o"; pass

# disk_used: a file vanishing mid-count (du exits 1, still totals) is no error; no total is "" (13 Dec 2026: a live -wal stopped wire)
out=$( sudo() { shift; echo "du: cannot access 'x.db-wal': No such file or directory" >&2; printf '4242\t/c\n'; return 1; }; set -o pipefail; disk_used -k /c ) \
    || fail_ "disk_used: du's exit 1 on a vanished file must not fail the caller"
[[ "$out" == 4242 ]] || fail_ "disk_used: du's total even when it exits 1 (got: $out)"; pass
out=$( sudo() { return 1; }; set -o pipefail; disk_used -k /c ) || fail_ "disk_used: no total must not fail either"
[[ -z "$out" ]] || fail_ "disk_used: no total is empty (got: $out)"; pass
grep -q 'need=$(disk_used -k "$croot")' lib/backup.sh && ! grep -qE '\$\(sudo du -s[a-z]* "\$croot"' lib/backup.sh \
    || fail_ "a restore point measures the configs with disk_used"; pass

# ---- a share that does not answer: doctor probes once, then every check skips it (found live, 22 Dec 2026) ----
HP="$T/hung-share"; mkdir -p "$HP/media"
( HUNG_PATHS=("$HP")
  path_in_hung "$HP" && path_in_hung "$HP/media/movies" && ! path_in_hung "$T/other" && ! path_in_hung "${HP}2" ) || fail_ "path_in_hung: the path and below it, never a neighbour"; pass
( HUNG_PATHS=("$HP"); findmnt() { echo CALLED >> "$T/looked"; }; stat() { echo CALLED >> "$T/looked"; }
  [[ "$(fstype_of "$HP/media")|$(fsdev_of "$HP")|$(host_mount_opts "$HP")" == "unknown|0|" ]] && [[ ! -e "$T/looked" ]] ) \
    || fail_ "a path that did not answer: fstype_of, fsdev_of and host_mount_opts look at nothing"; pass
grep -q 'with_limit stat -c %d -- "$1"' <(awk '/^path_answers\(\)/,/^}/' lib/common.sh) && grep -q 'timeout -k 2 "$PATH_WAIT" "$@"' <(awk '/^with_limit\(\)/,/^}/' lib/common.sh) \
    || fail_ "the probe is time-limited, killed if it will not stop"; pass
( PATH_WAIT=1; s=$SECONDS; rc=0; : "$PATH_WAIT"; with_limit sleep 30 || rc=$?; (( rc == 124 && SECONDS - s < 5 )) ) || fail_ "a look that waits is stopped at its limit"; pass
( stat() { echo stand-in; }; [[ "$(with_limit stat x)" == stand-in ]] ) || fail_ "a test's stand-in runs as it is"; pass
out=$( HUNG_PATHS=(); env_get() { case "$1" in DATA_ROOT) echo "$HP" ;; esac; }; data_marks_roots() { printf 'lib-x\t%s\n' "$T/other"; }
       path_answers() { [[ "$1" != "$HP" ]]; }; doctor_hung_probe 2>&1; echo "HUNG=${HUNG_PATHS[*]}" )
[[ "$out" == *"does not answer: $HP"* && "$out" == *"HUNG=$HP" ]] || fail_ "doctor's probe: the one that did not answer named and kept, the rest not: $out"; pass
for fn in _doctor_libraries _doctor_recycle _doctor_audit; do
    out=$( HUNG_PATHS=("$HP"); env_get() { case "$1" in DATA_ROOT) echo "$HP" ;; RECYCLE_ROOT) echo "" ;; esac; }; hr() { :; }; "$fn" 2>&1 )
    [[ "$out" == *"skipped"*"does not answer"* ]] || fail_ "$fn skips a data root that does not answer: $out"
done; pass
grep -q 'doctor_hung_probe' <(awk '/^cmd_doctor\(\)/,/^}/' lib/doctor.sh) || fail_ "doctor probes before its sections"; pass

# resolving a path reads every folder of it: realpath -m waited in the kernel on the share inside doctor's own
# skip of the recycle bin (found live, 22 Dec 2026) — a path in or below a hung one is only tidied (-ms reads nothing)
rp_standin='realpath() { [[ " $* " == *" -ms "* ]] || echo "realpath $*" >> "$T/resolved"; command realpath "$@"; }'
rm -f "$T/resolved"
( eval "$rp_standin"; HUNG_PATHS=(); path_resolve "$HP/x" >/dev/null ); [[ -s "$T/resolved" ]] || fail_ "the stand-in sees a resolve (else the checks below prove nothing)"; pass
rm -f "$T/resolved"
( eval "$rp_standin"; HUNG_PATHS=("$HP"); env_get() { case "$1" in DATA_ROOT) echo "$HP" ;; RECYCLE_ROOT) echo "" ;; esac; }
  [[ "$(path_resolve "$HP//media/../media/")" == "$HP/media" && "$(recycle_root)" == "$HP/recycle" ]] || exit 1
  recycle_place_problem >/dev/null; path_resolve "$T/other" >/dev/null ) || fail_ "a hung path tidied as spelled"
[[ "$(cat "$T/resolved")" == "realpath -m -- $T/other" ]] || fail_ "below a hung path nothing is resolved, a path elsewhere still is: $(cat "$T/resolved")"; pass
( HUNG_PATHS=("$HP"); path_in_hung "$HP/" && path_in_hung "$HP//media/./x" && ! path_in_hung "$HP/../other" ) || fail_ "path_in_hung compares the tidied spelling"; pass
( HUNG_PATHS=(); realpath() { echo CALLED >> "$T/looked2"; }; path_in_hung "$HP"; [[ ! -e "$T/looked2" ]] ) || fail_ "no hung path: path_in_hung forks nothing (the speed budget)"; pass
out=$( HUNG_PATHS=(); env_get() { case "$1" in DATA_ROOT) echo "$HP//" ;; esac; }; data_marks_roots() { :; }
       path_answers() { [[ "$1" != "$HP" ]]; }; doctor_hung_probe >/dev/null 2>&1; echo; echo "HUNG=${HUNG_PATHS[*]}" )
[[ "$out" == *$'\n'"HUNG=$HP" ]] || fail_ "the probe keeps the tidied spelling: $out"; pass
rm -f "$T/resolved"
for fn in _doctor_libraries _doctor_recycle; do
    ( eval "$rp_standin"; HUNG_PATHS=("$HP"); env_get() { case "$1" in DATA_ROOT) echo "$HP" ;; RECYCLE_ROOT) echo "" ;; esac; }; hr() { :; }; "$fn" >/dev/null 2>&1 )
done
[[ ! -e "$T/resolved" ]] || fail_ "doctor's skips resolve nothing on a hung share: $(cat "$T/resolved")"; pass
rm -f "$T/looked"
out=$( HUNG_PATHS=("$HP"); footprint_present() { :; }; fstab_marked() { printf '%s\tentry\n' "$HP"; }; findmnt() { echo CALLED >> "$T/looked"; }
       env_get() { echo "$HP"; }; hr() { :; }; _doctor_footprint 2>&1 )
[[ ! -e "$T/looked" && "$out" != *"holds none"* ]] || fail_ "a marked mount that does not answer: not looked at, not called empty: $out"; pass
rm -f "$T/resolved"
out=$( eval "$rp_standin"; disk_targets() { printf 'DATA_ROOT\t%s\n' "$HP"; }; path_answers() { return 1; }; env_get() { :; }; report_sec_storage )
[[ ! -e "$T/resolved" && "$(jq -r '.roots[0].mounted, .status' <<<"$out" | paste -sd' ')" == "false fail" ]] || fail_ "the report: a root that does not answer is not mounted, never resolved: $out"; pass

echo "OK disk: $checks checks"
