#!/usr/bin/env bash
# test-datamark.sh — the data drive's marker and the kinds' folders
# (lib/datamark.sh, lib/kinds.sh; docs/design-libraries.md, sections 2 and 3),
# against a throwaway tree. sudo, the group's install and the terminal are
# stand-ins; the real code runs. Each check guards a way to write to the wrong
# disk, or to lose the right one:
#   * the first time, a folder with files is marked and its id recorded; a
#     second run changes nothing; a marker already there is adopted, never
#     rewritten
#   * an empty, unmarked folder (what an unmounted drive leaves) is never
#     marked without asking: refused without a terminal, written by configure
#     (the folder it just chose)
#   * once recorded, the mount check is the marker's: gone, another id,
#     another role, or a hung share — refused, saying why; the device name no
#     longer counts (sdb1 today, sdc1 tomorrow), and still counts before it
#   * configure replaces a recorded marker only after asking; a DATA_ROOT it
#     moves gets the new folder's marker
#   * every kind's folder follows its setting; the migration adds the six new
#     settings, keeping one you set
#
#   scripts/test-datamark.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

# shellcheck disable=SC2034  # read by the sourced code
LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
ENV_FILE=$T/.env
mkdir -p "$STATE_DIR" "$T/data/media/movies" "$T/cfg"
sudo() { "$@"; }
info() { :; }
reset_env() { printf 'ENV_SCHEMA=%s\nDATA_ROOT=%s/data\nCONFIG_ROOT=%s/cfg\n' "$SCRIPT_SCHEMA" "$T" "$T" > "$ENV_FILE"; }
mark() { cat "$T/data/.mediastack-data"; }
err() { local o; o=$( ("$@") </dev/null 2>&1 >/dev/null ) && { echo PASSED; return 0; }; printf '%s\n' "$o"; }   # err CMD... -> what it died saying (PASSED when it did not)
reset_env

# --- the first time: a folder with files is marked
( data_root_mark </dev/null )
id=$(env_get DATA_ROOT_ID)
[[ "$id" =~ ^[0-9a-f]{16}$ ]] && grep -qx "id=$id" <(mark) && grep -qx role=data-root <(mark) && grep -qx layout=1 <(mark) \
    || fail_ "a folder with files is marked and its id recorded: $(mark 2>&1)"; pass
[[ "$(stat -c %a "$T/data/.mediastack-data")" == 644 ]] || fail_ "the marker is readable by all, written by root alone"; pass
before=$(mark); ( data_root_mark </dev/null )
[[ "$(mark)" == "$before" && "$(env_get DATA_ROOT_ID)" == "$id" ]] || fail_ "a second run changes nothing"; pass
( require_mounts ) || fail_ "the recorded marker passes the mount check"; pass

# --- once recorded, the marker decides
mv "$T/data/.mediastack-data" "$T/mark.keep"
out=$(err require_mounts)
[[ "$out" == *"has no marker"*"not mounted there"* ]] || fail_ "no marker: refused as an unmounted drive: $out"; pass
out=$(err data_root_mark)
[[ "$out" == *"has no marker"* && ! -e "$T/data/.mediastack-data" ]] || fail_ "up never marks a folder over a recorded id: $out"; pass
# held-ok (a backup): the 5-minute check holding DATA_ROOT, its marker's absence is said and passed; not held, still refused
# (the matrix, 23 Dec 2026: a backup at a NAS's reboot refused whole, though it copies no media)
out=$(err require_mounts held-ok)
[[ "$out" == *"has no marker"* ]] || fail_ "held-ok, the folder not held: still refused: $out"; pass
state_set "$LIB_HELD" "DATA_ROOT"$'\t'"jellyfin sonarr"
out=$( (require_mounts held-ok) </dev/null 2>&1 ) || fail_ "held-ok, DATA_ROOT held: passed: $out"
[[ "$out" == *"DATA_ROOT ("*"has no marker"*"what mounts it stays held; this goes on without it"* ]] || fail_ "held-ok: the missing share said: $out"; pass
out=$(err require_mounts)
[[ "$out" == *"has no marker"* ]] || fail_ "held, but no held-ok (up, update, restore): still refused"; pass
state_del "$LIB_HELD"
sed "s/^id=.*/id=0123456789abcdef/" "$T/mark.keep" > "$T/data/.mediastack-data"
out=$(err require_mounts)
[[ "$out" == *"another drive's marker (id 0123456789abcdef; this install's is $id)"* ]] || fail_ "another drive: refused, naming both ids: $out"; pass
sed "s/^role=.*/role=pool-member/" "$T/mark.keep" > "$T/data/.mediastack-data"
out=$(err require_mounts)
[[ "$out" == *"says it is 'pool-member', not 'data-root'"* ]] || fail_ "another role: refused: $out"; pass
cp "$T/mark.keep" "$T/data/.mediastack-data"
printf 'DATA_ROOT_SOURCE=/dev/sdz9\n' >> "$ENV_FILE"
( require_mounts ) || fail_ "with a marker recorded, the device name no longer counts"; pass
out=$( timeout() { return 124; }; err require_mounts )
[[ "$out" == *"could not be read in 5 seconds"* ]] || fail_ "a hung share: refused, not waited on: $out"; pass

# --- before a marker is recorded, the device name still guards
reset_env; printf 'DATA_ROOT_SOURCE=/dev/sdz9\n' >> "$ENV_FILE"
out=$(err require_mounts)
[[ "$out" == *"expected on '/dev/sdz9'"* ]] || fail_ "no id yet: the device check stands: $out"; pass

# --- adopted, never rewritten
reset_env; before=$(mark)
( data_root_mark </dev/null )
[[ "$(env_get DATA_ROOT_ID)" == "$id" && "$(mark)" == "$before" ]] || fail_ "a marker already there is adopted (a restored host, a moved drive)"; pass

# --- an empty, unmarked folder: asked, never assumed
reset_env; rm -rf "$T/data"; mkdir "$T/data"
out=$(err data_root_mark)
[[ "$out" == *"is empty and has no marker"* && ! -e "$T/data/.mediastack-data" && -z "$(env_get DATA_ROOT_ID)" ]] \
    || fail_ "an empty folder is not marked without a terminal to ask on: $out"; pass
( data_root_mark configure </dev/null )
[[ -s "$T/data/.mediastack-data" && -n "$(env_get DATA_ROOT_ID)" ]] || fail_ "configure marks the empty folder it just chose"; pass

# --- configure replaces a recorded marker only after asking
id=$(env_get DATA_ROOT_ID); mv "$T/data/.mediastack-data" "$T/mark.keep"
out=$( confirm() { return 1; }; err data_root_mark configure )
[[ "$out" == *"nothing changed"* && "$(env_get DATA_ROOT_ID)" == "$id" && ! -e "$T/data/.mediastack-data" ]] || fail_ "a no keeps the recorded marker: $out"; pass
( confirm() { return 0; }; data_root_mark configure </dev/null )
[[ "$(env_get DATA_ROOT_ID)" != "$id" ]] && grep -qx "id=$(env_get DATA_ROOT_ID)" <(mark) || fail_ "a yes marks this folder and records it"; pass
id=$(env_get DATA_ROOT_ID); sed "s/^id=.*/id=0123456789abcdef/" "$T/data/.mediastack-data" > "$T/x"; mv "$T/x" "$T/data/.mediastack-data"
out=$( confirm() { return 1; }; err data_root_mark configure )
[[ "$out" == *"nothing changed"* && "$(env_get DATA_ROOT_ID)" == "$id" ]] || fail_ "another drive: a no keeps the recorded id: $out"; pass
( confirm() { return 0; }; data_root_mark configure </dev/null )
[[ "$(env_get DATA_ROOT_ID)" == 0123456789abcdef ]] || fail_ "another drive: a yes records its id, the marker untouched"; pass

# --- configure moves DATA_ROOT: the new folder's marker
mkdir -p "$T/new"; printf 'DATA_ROOT\t%s/new\tnew\n' "$T" > "$STATE_DIR/roots"
( root_move_apply() { :; }; findmnt() { echo /dev/x; }; roots_apply )
[[ -z "$(env_get DATA_ROOT_ID)" && "$(env_get DATA_ROOT)" == "$T/new" ]] || fail_ "a DATA_ROOT moved elsewhere drops the old drive's id"; pass

# --- the kinds' folders follow their settings
reset_env; printf 'MEDIA_DIR_MUSIC=songs\nMEDIA_DIR_RECORDINGS=dvr\n' >> "$ENV_FILE"
got=$( data_dir_ensure() { echo "${1#"$T"/t/}"; }; data_tree "$T/t" | sort | paste -sd' ' )
want="media/audiobooks media/books media/comics media/dvr media/manga media/movies media/movies-4k media/other media/podcasts media/songs media/tv media/tv-anime torrent/books torrent/movies torrent/movies-4k torrent/music torrent/other torrent/tv torrent/tv-anime"
[[ "$got" == "$want" ]] || fail_ "the tree follows the kinds and their settings: $got"; pass
[[ "$(kind_dir music)" == songs && "$(kind_dir comics)" == comics ]] || fail_ "a kind's folder: its setting, else its default"; pass
out=$(err kind_dir films)
[[ "$out" == *"'films' is not a kind"* ]] || fail_ "an unknown kind dies, naming it: $out"; pass

# --- the migration: the six new settings, one you set kept
printf 'ENV_SCHEMA=62\nMEDIA_DIR_COMICS=bd\n' > "$ENV_FILE"
( migrate_env_62_to_63 )
[[ "$(grep -c '^MEDIA_DIR_' "$ENV_FILE")" == 6 && "$(env_get MEDIA_DIR_COMICS)" == bd && "$(grep -c '^MEDIA_DIR_BOOKS=books$' "$ENV_FILE")" == 1 ]] \
    || fail_ "62 -> 63 adds the six settings, keeping yours: $(grep MEDIA_DIR_ "$ENV_FILE" | paste -sd' ')"; pass

# --- the way back names the mount, not the folder below it (found on the test box: "sudo mount /mnt/ms-proof/scans" for a drive at /mnt/ms-proof)
findmnt() { printf '/\n/mnt/drive\n/mnt/drive/inner\n/mnt/my\\x20nas\n'; }
[[ "$(data_mount_hint /mnt/drive/scans)" == "'sudo mount /mnt/drive', or check the NAS" ]] || fail_ "a folder below a mount: its fstab mount point named: $(data_mount_hint /mnt/drive/scans)"; pass
[[ "$(data_mount_hint /mnt/drive/inner/x)" == "'sudo mount /mnt/drive/inner', or check the NAS" && "$(data_mount_hint "/mnt/my nas/tv")" == "'sudo mount /mnt/my nas', or check the NAS" ]] \
    || fail_ "the longest mount holding it; a space in fstab's target read back: $(data_mount_hint /mnt/drive/inner/x) / $(data_mount_hint "/mnt/my nas/tv")"; pass
[[ "$(data_mount_hint /srv/scans)" == "no line in /etc/fstab mounts it"* ]] || fail_ "no fstab line holding it (/ never counts): said: $(data_mount_hint /srv/scans)"; pass
unset -f findmnt

echo "test-datamark: $checks checks passed"
