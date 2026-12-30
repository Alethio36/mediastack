#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-jf-store.sh — Jellyfin's art and trickplay on the data drive
# (services/jellyfin/jellyfin.sh, docs/design-libraries.md section 1):
#   * an older install's copies in its config: copied to the data drive,
#     checked, then removed from the config; the running Jellyfin that still
#     uses them stopped first (up recreates it next)
#   * a leftover (a restore point from before brought them back) while
#     Jellyfin already mounts the data drive: merged without overwriting the
#     newer copies, and Jellyfin is not stopped
#   * a failed copy: a failure, and nothing removed from the config
#   * nothing in the config: nothing done
#   * doctor: a metadata path set in its dashboard is a failure; a library set
#     to write beside the read-only media is named; a leftover is named
#   * doctor: its inotify watches against the host's limit — a failure when its
#     log says the limit was reached, or at 90% (ops hears failures), the sysctl line given
#   * provision: a nested mount's folders it makes are the service's, the
#     ones between too (Jellyfin's data/ holds its database)
# Sources the real entrypoint (minus its last line, main "$@"); sudo, Docker
# and Jellyfin's API are stubs.
#
#   scripts/test-jf-store.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
command -v rsync >/dev/null || { echo "test-jf-store: rsync is needed (a base package of the stack)" >&2; exit 1; }

sudo() { "$@"; }
env_get() { case "$1" in CONFIG_ROOT) echo "$T/config" ;; DATA_ROOT) echo "$T/data" ;; JELLYFIN_UID) echo 13001 ;; esac; }
svc_enabled() { [[ "$1" == jellyfin ]]; }
svc_cname() { echo "mediastack-$1"; }
STATE=running MOUNTED=""
c_state() { echo "$STATE"; }
c_inspect_all() { # MOUNTED=yes: the running Jellyfin mounts the data drive's folders already
    INSPECT_JSON=$(jq -cn --arg m "$MOUNTED" --arg d "$T/data/jellyfin" '[{Name: "/mediastack-jellyfin", Mounts: (if $m == "" then []
        else [{Destination: "/config/metadata", Source: ($d + "/metadata")}, {Destination: "/config/data/trickplay", Source: ($d + "/trickplay")}] end)}]'); }
DC() { echo "DC $*" >> "$T/dc"; }

fresh() { # a config with art and trickplay in it, empty folders on the data drive
    rm -rf "$T/config" "$T/data" "$T/dc"
    mkdir -p "$T/config/jellyfin/metadata/library/ab" "$T/config/jellyfin/data/trickplay/cd" "$T/data/jellyfin/metadata" "$T/data/jellyfin/trickplay"
    echo poster > "$T/config/jellyfin/metadata/library/ab/poster.jpg"
    echo tiles > "$T/config/jellyfin/data/trickplay/cd/0.jpg"
    STATE=running MOUNTED=""
}
run() { ( jellyfin_store_move ) > "$T/out" 2>&1; }

# ---- an older install: moved, Jellyfin stopped first ----
fresh
run || fail_ "the move ran: $(cat "$T/out")"; pass
[[ "$(cat "$T/data/jellyfin/metadata/library/ab/poster.jpg")" == poster && "$(cat "$T/data/jellyfin/trickplay/cd/0.jpg")" == tiles ]] || fail_ "art and trickplay on the data drive"; pass
[[ -z "$(ls -A "$T/config/jellyfin/metadata")" && -z "$(ls -A "$T/config/jellyfin/data/trickplay")" ]] || fail_ "the config's copies removed"; pass
[[ -d "$T/config/jellyfin/metadata" && -d "$T/config/jellyfin/data/trickplay" ]] || fail_ "the config's folders stay (they are the mountpoints)"; pass
[[ "$(grep -c 'DC stop jellyfin' "$T/dc")" == 1 ]] || fail_ "the Jellyfin using them stopped, once: $(cat "$T/dc" 2>/dev/null)"; pass
grep -q "its art is on the data drive now" "$T/out" && grep -q "its trickplay is on the data drive now" "$T/out" || fail_ "each move said: $(cat "$T/out")"; pass

# ---- a leftover, Jellyfin on the data drive already: merged, the newer copy kept, nothing stopped ----
fresh; MOUNTED=yes
mkdir -p "$T/data/jellyfin/metadata/library/ab"; echo newer > "$T/data/jellyfin/metadata/library/ab/poster.jpg"
echo older-only > "$T/config/jellyfin/metadata/library/ab/fanart.jpg"
run || fail_ "the leftover merged: $(cat "$T/out")"; pass
[[ "$(cat "$T/data/jellyfin/metadata/library/ab/poster.jpg")" == newer && "$(cat "$T/data/jellyfin/metadata/library/ab/fanart.jpg")" == older-only ]] \
    || fail_ "the newer copy kept, the missing one added"; pass
[[ ! -e "$T/dc" ]] || fail_ "Jellyfin not stopped for a leftover it does not use: $(cat "$T/dc")"; pass

# ---- a stopped Jellyfin: nothing to stop ----
fresh; STATE=exited
run || fail_ "moved with Jellyfin stopped"; pass
[[ ! -e "$T/dc" ]] || fail_ "nothing stopped when it is not running"; pass

# ---- a failed copy: nothing removed ----
fresh
( rsync() { [[ "$*" == *-n* ]] && command rsync "$@" || return 23; }; jellyfin_store_move ) > "$T/out" 2>&1 && fail_ "a failed copy is a failure"
grep -q "nothing was removed" "$T/out" || fail_ "a failed copy says nothing was removed: $(cat "$T/out")"; pass
[[ "$(cat "$T/config/jellyfin/metadata/library/ab/poster.jpg")" == poster ]] || fail_ "a failed copy leaves the config's copy"; pass

# ---- nothing in the config: nothing done ----
fresh; rm -rf "$T/config/jellyfin/metadata/library" "$T/config/jellyfin/data/trickplay/cd"
run || fail_ "nothing to move"; pass
[[ ! -s "$T/out" && ! -e "$T/dc" ]] || fail_ "nothing to move: silent, nothing stopped: $(cat "$T/out")"; pass

# ---- doctor: where its art is, and nothing set to write beside the media ----
D_FAILS=0
d_fail() { echo "DFAIL $1"; }
CFG='{"MetadataPath":""}'
VF='[{"Name":"Movies","LibraryOptions":{"MetadataSavers":["Nfo"],"SaveLocalMetadata":true,"SaveTrickplayWithMedia":false}},{"Name":"Shows","LibraryOptions":{"MetadataSavers":[],"SaveLocalMetadata":false}}]'
jf_api() { case "$2" in /System/Configuration) echo "$CFG" ;; /Library/VirtualFolders) echo "$VF" ;; esac; }
jf_code() { echo 200; }
fresh; rm -rf "$T/config/jellyfin/metadata/library" "$T/config/jellyfin/data/trickplay/cd"
out=$(jellyfin_doctor_store key 2>&1)
[[ "$out" == *"OK jellyfin keeps its art on the data drive"* && "$out" == *"Movies: Nfo metadata saver, Save artwork into media folders"* && "$out" != *"Shows:"* \
    && "$out" != *"no list of metadata savers"* ]] || fail_ "doctor: its art in place, the library that writes beside the media named: $out"; pass
VF='[{"Name":"Music","LibraryOptions":{"SaveLocalMetadata":false}},{"Name":"Books","LibraryOptions":{"MetadataSavers":null}},{"Name":"Films","LibraryOptions":{"MetadataSavers":[]}}]'
out=$(jellyfin_doctor_store key 2>&1)
[[ "$out" == *"no list of metadata savers"*": Music, Books — open each"* ]] || fail_ "doctor: a library with no saver list named (Jellyfin's default decides): $out"; pass
VF='[{"Name":"Movies","LibraryOptions":{"MetadataSavers":["Nfo"],"SaveLocalMetadata":true,"SaveTrickplayWithMedia":false}},{"Name":"Shows","LibraryOptions":{"MetadataSavers":[],"SaveLocalMetadata":false}}]'
# wire's libraries say every write beside the media is off
[[ "$(jq -c '.LibraryOptions | [.MetadataSavers, .SaveLocalMetadata, .SaveTrickplayWithMedia, .SaveSubtitlesWithMedia, .SaveLyricsWithMedia]' <<<"$JF_LIB_OPTIONS")" == '[[],false,false,false,false]' ]] \
    || fail_ "wire's library options: nothing beside the media, each said"; pass
# real-time monitoring: said, or the API's LibraryOptions starts it off — no import appeared until a scan (the test box, Dec 2026)
[[ "$(jq -c '.LibraryOptions.EnableRealtimeMonitor' <<<"$JF_LIB_OPTIONS")" == true ]] || fail_ "wire's libraries watch their folders (EnableRealtimeMonitor said true)"; pass
( VF='[{"Name":"Movies","LibraryOptions":{"MetadataSavers":[],"EnableRealtimeMonitor":false}},{"Name":"Anime","LibraryOptions":{"MetadataSavers":[]}},{"Name":"Music","LibraryOptions":{"MetadataSavers":[],"EnableRealtimeMonitor":true}}]'
  out=$(jellyfin_doctor_store key 2>&1)
  [[ "$out" == *"WARN jellyfin libraries that do not watch their folders (real-time monitoring off): Movies, Anime — "*"Enable real-time monitoring"* && "$out" != *"off): Movies, Anime, Music"* ]] \
      || { echo "doctor: libraries not watching their folders named, with the way to turn it on: $out"; exit 1; }
  VF='[{"Name":"Movies","LibraryOptions":{"MetadataSavers":[],"EnableRealtimeMonitor":true}}]'
  out=$(jellyfin_doctor_store key 2>&1)
  [[ "$out" == *"OK jellyfin libraries watch their folders"* ]] || { echo "doctor: all watching: OK: $out"; exit 1; } ) || fail_ "doctor: real-time monitoring judged per library"; pass
grep -q '"$tok" "$JF_LIB_OPTIONS")' services/jellyfin/jellyfin.sh && ! grep -q "'{\"LibraryOptions\":{}}'" services/jellyfin/jellyfin.sh || fail_ "every library wire makes carries them"; pass
CFG='{"MetadataPath":"/config/elsewhere"}'; VF='[]'
out=$(jellyfin_doctor_store key 2>&1)
[[ "$out" == *"DFAIL jellyfin keeps its art at /config/elsewhere"* && "$out" == *"OK jellyfin libraries write nothing beside the media"* ]] || fail_ "doctor: a metadata path of its dashboard: $out"; pass
fresh; CFG='{"MetadataPath":"/config/metadata/"}'
out=$(jellyfin_doctor_store key 2>&1)
[[ "$out" == *"WARN jellyfin: its config still holds its art"*"up moves it"* && "$out" == *"OK jellyfin keeps its art on the data drive"* ]] || fail_ "doctor: a leftover named, the default path with its slash fine: $out"; pass

# ---- doctor: inotify ----
out=$(jf_inotify_judge 596884 524288 3 2>&1)
[[ "$out" == *"DFAIL jellyfin: its log says the inotify limit was reached (3 times in 24 h)"* ]] || fail_ "inotify: errors in its log are a failure: $out"; pass
D_WHY="" D_FIX=""; d_fail() { echo "DFAIL $1 | $3"; }
out=$(jf_inotify_judge 596884 524288 1 2>&1)
[[ "$out" == *"fs.inotify.max_user_watches=1193768 "* ]] || fail_ "inotify: the line asks for twice what it uses: $out"; pass
out=$(jf_inotify_judge 480000 524288 0 2>&1)
[[ "$out" == *"DFAIL jellyfin holds 480000 of the host's 524288 inotify watches (91%)"*"max_user_watches=960000"* ]] || fail_ "inotify: 90% used is a failure ops hears: $out"; pass
out=$(jf_inotify_judge 1200 8192 0 2>&1)
[[ "$out" == *"OK jellyfin's real-time monitor: 1200 of 8192"* ]] || fail_ "inotify: well under the limit: $out"; pass
grep -q 'max=$(cat /proc/sys/fs/inotify/max_user_watches' services/jellyfin/jellyfin.sh || fail_ "inotify: the limit read from the kernel's file (sysctl is off a user's PATH)"; pass
out=$(jf_inotify_judge 100 200000 1 2>&1)
[[ "$out" == *"max_user_watches=524288 "* ]] || fail_ "inotify: never asks for less than 524288: $out"; pass

# ---- provision: a nested mount's new folders are the service's ----
if [[ "$(id -u)" == 0 ]]; then
    mkdir -p "$T/p/jellyfin"; chown 0:0 "$T/p/jellyfin"
    getent group mediacenter >/dev/null || groupadd -g 13999 mediacenter
    stub=$(sed -n "s/^ *sudo sh -c '\(test -e \"\$1\" && exit 0; a=\$1;.*\)' \\\\$/\1/p" mediastack.sh)
    [[ -n "$stub" ]] || fail_ "provision's stub line found"
    sh -c "$stub" _ "$T/p/jellyfin/data/trickplay" 4242 </dev/null
    [[ "$(stat -c %u "$T/p/jellyfin/data")|$(stat -c %u "$T/p/jellyfin/data/trickplay")|$(stat -c %u "$T/p/jellyfin")" == "4242|4242|0" ]] \
        || fail_ "provision: data/ and trickplay/ the service's, the folder above untouched"; pass
fi

echo "test-jf-store: $checks checks passed"
