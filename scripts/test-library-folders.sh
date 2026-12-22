#!/usr/bin/env bash
# test-library-folders.sh — what the extra library folders do (lib/libraries.sh;
# docs/design-libraries.md, sections 4-9), against stand-ins for the apps,
# Docker and the host. Each check guards a way to lose media, write to the
# wrong disk, or leave an app pointing at nothing:
#   * the mounts: each app of the kind gets the folder where it looks, read-only
#     where its own mount is; a folder in the data root adds nothing an app
#     sees already; one with a path, /data/media/<name> for the arrs and Bazarr
#     and /media/<name> for Jellyfin; once per app; a path's $ kept literal
#   * letting go: refused while an arr has titles there (naming them); kept
#     mounted while an arr cannot say; then queued for each app wire put it in
#   * the 5-minute check: a folder gone holds every service mounting it (Jellyfin
#     too — a scan of an empty folder drops its library), the running stopped,
#     the ones Docker refused named; tells ops once; back, it starts them (the
#     VPN group's left to the supervisor), not one another folder still holds;
#     the supervisor leaves what it holds alone
#   * the marker as a mount: each service mounting a marked folder (its own
#     mount, or a library folder the overlay adds) mounts its marker, read-only,
#     never created — only a folder whose marker is recorded
#   * wire: a root folder per extra folder in its kind's arrs, a let-go one
#     removed; Jellyfin joins the kind's library or makes its own, and takes a
#     let-go folder out (the library itself when it was its only one);
#     Navidrome a library each, given to everyone but its admins, a let-go one
#     removed
#   * up: a path folder not there is refused, never made; one the media group
#     cannot write is said
#   * the manifest: a title moved onto another drive is a move, not a loss;
#     the deletion watch covers each folder of its own place
#   * doctor: hardlinks and moves proven per folder — a failure only where
#     they must work; a pool's settings and boot order read and judged
#
#   scripts/test-library-folders.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

# shellcheck disable=SC2034  # read by the sourced code (RENDERED_JSON, WIRE_DRY, WIRE_FAILS and D_FAILS below too)
LOCAL_DIR=$T/local; STATE_DIR=$T/local/state; ENV_FILE=$T/.env; CUSTOM_DIR=$T/custom; LIBRARIES_FILE=$T/custom/libraries.ini
mkdir -p "$STATE_DIR" "$CUSTOM_DIR"
printf 'DATA_ROOT=/srv/d\nCONFIG_ROOT=/srv/c\n' > "$ENV_FILE"
lib() { printf '%s\n' "$@" > "$LIBRARIES_FILE"; }
info() { echo "INFO $*"; }; warn() { echo "WARN $*"; }; ok() { echo "OK $*"; }
err() { local o; o=$( ("$@") </dev/null 2>&1 ) && { echo "PASSED $o"; return 0; }; printf '%s\n' "$o"; }   # err CMD... -> what it died saying

# ---- the mounts ----
lib '[films-nas]' 'kind = movies' 'path = /mnt/nas/my $films' '[music-2]' 'kind = music' '[pods-x]' 'kind = podcasts' 'path = /mnt/p'
bj=$(jq -n --arg d /srv/d '{services: {
    radarr:   {labels: {"mediastack.kinds": "movies"}, volumes: [{type: "bind", source: $d, target: "/data"}]},
    bazarr:   {labels: {"mediastack.kinds": "movies movies-4k tv tv-anime"}, volumes: [{type: "bind", source: $d, target: "/data"}]},
    lidarr:   {labels: {"mediastack.kinds": "music"}, volumes: [{type: "bind", source: $d, target: "/data"}]},
    jellyfin: {volumes: [{type: "bind", source: ($d + "/media"), target: "/media", read_only: true}]},
    navidrome: {labels: {"mediastack.kinds": "music:/music:ro"}, volumes: [{type: "bind", source: ($d + "/media/music"), target: "/music", read_only: true}]},
    audiobookshelf: {labels: {"mediastack.kinds": "audiobooks:/audiobooks podcasts:/podcasts"}, volumes: [{type: "bind", source: ($d + "/media/podcasts"), target: "/podcasts"}]},
    myreader: {labels: {"mediastack.kinds": "movies:/films:ro"}, volumes: []},
    qbittorrent: {volumes: [{type: "bind", source: ($d + "/torrent"), target: "/data/torrent"}]} }}')
libraries_load
got=$(libraries_binds "$bj")
b() { printf '%s\t      %s' "$1" "$(bind_item "$2" "$3" "${4:-}")"; }   # each a bind Docker never creates
want=$(printf '%s\n' \
    "$(b radarr '/mnt/nas/my $films' /data/media/films-nas)" \
    "$(b bazarr '/mnt/nas/my $films' /data/media/films-nas)" \
    "$(b myreader '/mnt/nas/my $films' /films-nas ro)" \
    "$(b jellyfin '/mnt/nas/my $films' /media/films-nas ro)" \
    "$(b navidrome /srv/d/media/music-2 /music-2 ro)" \
    "$(b audiobookshelf /mnt/p /pods-x)" \
    "$(b jellyfin /mnt/p /media/pods-x ro)")
[[ "$(sed -n 1p <<<"$want")" == 'radarr	      - {type: bind, source: "/mnt/nas/my $$films", target: "/data/media/films-nas", bind: {create_host_path: false}}' ]] || fail_ "a library bind: one line, \$ kept literal, never created: $(sed -n 1p <<<"$want")"; pass
[[ "$got" == "$want" ]] || fail_ "each app gets each folder where it looks (its mediastack.kinds; a service of yours alike), once:"$'\n'"$got"; pass
[[ "$got" != *lidarr* && "$got" != *qbittorrent* ]] || fail_ "a folder in the data root adds nothing /data shows already; download clients never see the library"; pass
printf 'old-films\tmovies\t/mnt/old\n' > "$STATE_DIR/libraries-active"
[[ "$(libraries_binds "$bj")" == *"$(b radarr /mnt/old /data/media/old-films)"* ]] || fail_ "a folder leaving the file keeps its mounts until up lets it go"; pass

# ---- letting go ----
lib '[films-nas]' 'kind = movies' 'path = /mnt/nas'
printf 'films-nas\tmovies\t/mnt/nas\nold-films\tmovies\t-\nold-books\tbooks\t/mnt/b\n' > "$STATE_DIR/libraries-active"
echo 1234567890abcdef > "$STATE_DIR/library-id-old-books"
lib_arrs() { [[ "$1" == movies ]] && echo radarr; return 0; }
svc_enabled() { :; }
before=$(cat "$STATE_DIR/libraries-active")
out=$( lib_titles_in() { printf 'Alien\nBrazil\n'; }; err libraries_retire )
[[ "$out" == *"[old-films] left custom/libraries.ini, but radarr still has 2 title(s) there: Alien, Brazil"*"Nothing was changed"* ]] \
    && [[ "$(cat "$STATE_DIR/libraries-active")" == "$before" ]] || fail_ "titles still there: refused, naming them, nothing changed: $out"; pass
out=$( lib_titles_in() { echo "it is not running"; return 1; }; libraries_retire; echo "changed=$LIB_CHANGED" ) 2>&1
[[ "$out" == *"WARN library folder [old-films]"*"cannot say"*"stays mounted"* && "$out" == *"changed=1"* ]] || fail_ "an arr that cannot say: kept, said: $out"; pass
[[ "$(cut -f1 "$STATE_DIR/libraries-active" | paste -sd' ')" == "films-nas old-films" && ! -e "$STATE_DIR/library-id-old-books" ]] \
    || fail_ "the kept one stays in use, the book folder (no arr to ask) is let go: $(cat "$STATE_DIR/libraries-active")"; pass
[[ ! -e "$STATE_DIR/libraries-retired-radarr" && ! -e "$STATE_DIR/libraries-retired-jellyfin" ]] || fail_ "a book folder is queued for no arr and no Jellyfin"; pass
out=$( lib_titles_in() { :; }; libraries_retire; echo "changed=$LIB_CHANGED" ) 2>&1
[[ "$(cat "$STATE_DIR/libraries-active")" == "films-nas	movies	/mnt/nas" && "$out" == *"changed=1"* ]] || fail_ "no titles left: let go"; pass
[[ "$(lib_retired radarr)" == old-films && "$(lib_retired jellyfin)" == old-films && -z "$(lib_retired navidrome)" ]] || fail_ "queued for its kind's arrs and Jellyfin"; pass
out=$( libraries_retire; echo "changed=$LIB_CHANGED" ) 2>&1
[[ "$out" == *"changed=0"* ]] || fail_ "nothing leaving: nothing changed (up renders once)"; pass
unset -f lib_arrs svc_enabled

# ---- the 5-minute check ----
printf 'films-nas\tmovies\t/mnt/nas\n' > "$STATE_DIR/libraries-active"; echo aaaaaaaaaaaaaaaa > "$STATE_DIR/library-id-films-nas"
# shellcheck disable=SC2034  # the render's cache, read by libraries_watch
RENDERED_JSON=$(jq -n '{services: {
    radarr:   {volumes: [{type: "bind", source: "/mnt/nas", target: "/data/media/films-nas"}]},
    bazarr:   {volumes: [{type: "bind", source: "/mnt/nas", target: "/data/media/films-nas"}]},
    jellyfin: {volumes: [{type: "bind", source: "/mnt/nas", target: "/media/films-nas", read_only: true}]},
    sonarr:   {volumes: [{type: "bind", source: "/srv/d", target: "/data"}]} }}')
render() { :; }; svc_cname() { echo "c-$1"; }; c_state() { [[ " ${EXITED:-} " == *" ${1#c-} "* ]] && echo exited || echo running; }; sudo() { "$@"; }
docker() { echo "docker $*" >> "$T/calls"; }; notify() { echo "notify $1|$2|$4" >> "$T/calls"; echo "$3" >> "$T/bodies"; }
svc_enabled() { return 0; }; vpn_group() { echo bazarr; }; DC() { echo "DC $*" >> "$T/calls"; [[ -z "${DC_FAIL:-}" ]]; }
real_mount_hint=$(declare -f data_mount_hint); data_mount_hint() { echo "HINT for $1"; }   # never this host's own /etc/fstab (a CI runner lists /mnt there)
data_mark_verify() { [[ ! -e "$T/gone" ]] && return 0; echo "it has no marker"; return 1; }
: > "$T/calls"; touch "$T/gone"
libraries_watch >/dev/null
[[ "$(grep -c '^docker stop c-bazarr c-jellyfin c-radarr$' "$T/calls")" == 1 && "$(grep -c 'notify ops|Media folder missing|failure' "$T/calls")" == 1 ]] \
    || fail_ "a folder gone: every service mounting it stopped, Jellyfin's read-only mount too (a scan of an empty folder drops its library); not Sonarr, elsewhere; ops told: $(cat "$T/calls")"; pass
[[ "$(cat "$T/bodies")" == "[films-nas] (/mnt/nas) has no marker: its drive or share is not mounted there. Stopped: bazarr jellyfin radarr. They start again on their own once it is back (checked every 5 minutes); until then nothing writes to the system disk and no library scan runs. To bring it back: HINT for /mnt/nas." ]] \
    || fail_ "the notice: what is wrong, Jellyfin among those stopped, that they come back, how to bring it back — once, no terminal 'then retry': $(cat "$T/bodies")"; pass
[[ "$(libraries_held | paste -sd' ')" == "bazarr jellyfin radarr" ]] || fail_ "the held services are known: $(libraries_held)"; pass
libraries_watch >/dev/null
[[ "$(wc -l < "$T/calls")" == 2 ]] || fail_ "still gone: told once, stopped once: $(cat "$T/calls")"; pass
rm "$T/gone"; : > "$T/calls"; : > "$T/bodies"; libraries_watch >/dev/null; libraries_watch >/dev/null
[[ "$(grep -c 'notify ops|Media folder back|info' "$T/calls")" == 1 && "$(grep -c '^DC up -d --no-recreate jellyfin radarr$' "$T/calls")" == 1 && -z "$(libraries_held)" ]] \
    || fail_ "back: started once on its own (Bazarr, behind the VPN, left to the supervisor), said once, nothing held: $(cat "$T/calls")"; pass
grep -q 'Started: jellyfin radarr\..*Behind the VPN, started next through its gate: bazarr' "$T/bodies" || fail_ "the notice says what started and what the supervisor starts: $(cat "$T/bodies")"; pass
# at boot: Docker refused what mounts the folder (its marker missing) — held, named, nothing to stop
: > "$T/calls"; : > "$T/bodies"; touch "$T/gone"; EXITED="jellyfin radarr"
libraries_watch >/dev/null
[[ "$(grep -c '^docker stop c-bazarr$' "$T/calls")" == 1 && "$(libraries_held | paste -sd' ')" == "bazarr jellyfin radarr" ]] \
    && grep -q 'Stopped: bazarr\. Not started (Docker refuses them while it is missing): jellyfin radarr\.' "$T/bodies" \
    || fail_ "refused at boot: held and named, the running one stopped: $(cat "$T/calls") / $(cat "$T/bodies")"; pass
# the start fails: said loudly, up named
rm "$T/gone"; : > "$T/calls"; : > "$T/bodies"; EXITED=""; DC_FAIL=1
libraries_watch >/dev/null 2>&1
[[ "$(grep -c 'notify ops|Media folder back — start failed|failure' "$T/calls")" == 1 ]] && grep -q 'did not start: jellyfin radarr\. Run ./mediastack.sh up' "$T/bodies" \
    || fail_ "back, the start failed: ops told, up named: $(cat "$T/calls")"; pass
DC_FAIL=""
# the wrong drive mounted there: said as such, its fix the right drive
rm -f "$STATE_DIR/libraries-held"; : > "$T/calls"; : > "$T/bodies"
( data_mark_verify() { echo "it carries another drive's marker (id bbbb; this install's is aaaa) — the wrong drive is mounted there. Mount the right one, then retry."; return 1; }; libraries_watch >/dev/null 2>&1 )
[[ "$(cat "$T/bodies")" == "[films-nas] (/mnt/nas) carries another drive's marker (id bbbb; this install's is aaaa) — the wrong drive is mounted there. Stopped: "*" Mount the right drive there." ]] \
    || fail_ "the wrong drive: said, its fix the right one: $(cat "$T/bodies")"; pass
rm -f "$STATE_DIR/libraries-held"
# a service two folders hold: one back, the other still gone — it stays held, not started
printf 'films-nas\tmovies\t/mnt/nas\nfilms-2\tmovies\t/mnt/nas2\n' > "$STATE_DIR/libraries-active"; echo bbbbbbbbbbbbbbbb > "$STATE_DIR/library-id-films-2"
printf '[films-nas]\tjellyfin radarr\n[films-2]\tjellyfin\n' > "$STATE_DIR/libraries-held"
data_mark_verify() { [[ "$1" != /mnt/nas2 ]] && return 0; echo "it has no marker"; return 1; }
: > "$T/calls"; libraries_watch >/dev/null
[[ "$(grep -c '^DC up -d --no-recreate radarr$' "$T/calls")" == 1 && "$(libraries_held | paste -sd' ')" == jellyfin ]] \
    || fail_ "one folder back: what it alone held starts, one the other still holds stays: $(cat "$T/calls") / held $(libraries_held)"; pass
# a share that hangs: what it holds stays held
printf '[films-nas]\tradarr\n' > "$STATE_DIR/libraries-held"; rm -f "$STATE_DIR/library-id-films-2"; printf 'films-nas\tmovies\t/mnt/nas\n' > "$STATE_DIR/libraries-active"
data_mark_verify() { echo "its marker could not be read in 5 seconds — a stale or hung network mount."; return 1; }
: > "$T/calls"; libraries_watch >/dev/null 2>&1
[[ ! -s "$T/calls" && "$(libraries_held)" == radarr ]] || fail_ "held, then hung: still held, nothing started: $(cat "$T/calls")"; pass
data_mark_verify() { [[ ! -e "$T/gone" ]] && return 0; echo "it has no marker"; return 1; }
rm -f "$STATE_DIR/libraries-held"; : > "$T/calls"; unset -f svc_enabled vpn_group DC; eval "$real_mount_hint"
( data_mark_verify() { echo "its marker could not be read in 5 seconds — a stale or hung network mount."; return 1; }; libraries_watch >/dev/null )
[[ ! -s "$T/calls" && -z "$(libraries_held)" ]] || fail_ "a share that hangs: said, nothing stopped (writes there wait, they do not reach the system disk): $(cat "$T/calls")"; pass
# a folder of yours on a share (new-service): held to its marker like a library folder, while its service is enabled
printf '/srv/scans\tbbbbbbbbbbbbbbbb\tpaperless\n/srv/old\tcccccccccccccccc\tgone-app\n' > "$STATE_DIR/own-folders"; rm -f "$STATE_DIR/libraries-active"
# shellcheck disable=SC2034  # the render's cache, read by the code under test
RENDERED_JSON=$(jq -n '{services: {paperless: {volumes: [{type: "bind", source: "/srv/scans", target: "/consume"}]}}}')
svc_enabled() { [[ "$1" == paperless ]]; }; : > "$T/calls"; touch "$T/gone"
data_mark_verify() { echo "$1 $2 $3" >> "$T/verified"; [[ ! -e "$T/gone" ]] && return 0; echo "it has no marker"; return 1; }
libraries_watch >/dev/null
[[ "$(grep -c '^docker stop c-paperless$' "$T/calls")" == 1 && "$(grep -c "notify ops|Media folder missing|failure" "$T/calls")" == 1 ]] && grep -qx '/srv/scans own:paperless bbbbbbbbbbbbbbbb' "$T/verified" && ! grep -q /srv/old "$T/verified" \
    || fail_ "a folder of yours on a share gone: its service stopped, ops told; one whose service is off not checked: $(cat "$T/calls")"; pass
out=$( libraries_mounts_check 2>&1 ) && fail_ "up starts with a folder of yours gone"
[[ "$out" == *"paperless's folder (/srv/scans): it has no marker"* ]] || fail_ "up refuses with a folder of yours gone, saying which: $out"; pass
# disable --purge: its rows go, another service's stay (found on the test box: the row outlived the service)
own_folder_forget paperless >/dev/null
[[ "$(cat "$STATE_DIR/own-folders")" == $'/srv/old\tcccccccccccccccc\tgone-app' ]] || fail_ "purge forgets its folders of yours, keeps another's: $(cat "$STATE_DIR/own-folders")"; pass
own_folder_forget gone-app >/dev/null; [[ ! -e "$STATE_DIR/own-folders" ]] || fail_ "the last row gone: the state removed"; pass
own_folder_forget nobody >/dev/null || fail_ "a service holding none: nothing to do"; pass
rm -f "$STATE_DIR/own-folders" "$STATE_DIR/libraries-held" "$T/gone"; unset -f svc_enabled
grep -q '^    local held; held=" $(libraries_held' services/gluetun/gate.sh && grep -q 'held" != \*" $s "\*' services/gluetun/gate.sh \
    || fail_ "the VPN supervisor leaves the held services stopped"; pass
grep -q 'state_del "$LIB_HELD"' <(awk '/^cmd_up\(\)/,/^}/' mediastack.sh) || fail_ "up ends the hold, after the markers"; pass
unset -f render svc_cname c_state docker notify sudo; rm -f "$STATE_DIR/libraries-held"
# shellcheck source=lib/datamark.sh
source lib/datamark.sh   # the real marker check back (unset -f would leave none)

# ---- the marker as a mount: Docker refuses to start a service whose folder is gone ----
printf 'DATA_ROOT=/srv/d\nCONFIG_ROOT=/srv/c\nDATA_ROOT_ID=aaaaaaaaaaaaaaaa\n' > "$ENV_FILE"
printf 'films-nas\tmovies\t/mnt/nas\nnew-one\tmovies\t/mnt/new\nm2\tmovies\t-\n' > "$STATE_DIR/libraries-active"
echo aaaaaaaaaaaaaaaa > "$STATE_DIR/library-id-films-nas"; rm -f "$STATE_DIR/library-id-new-one"
printf '/srv/scans\tbbbbbbbbbbbbbbbb\tpaperless\n' > "$STATE_DIR/own-folders"
bj=$(jq -n '{services: {
    radarr:    {volumes: [{type: "bind", source: "/srv/c/radarr", target: "/config"}, {type: "bind", source: "/srv/d", target: "/data"}]},
    jellyfin:  {volumes: [{type: "bind", source: "/srv/d/media", target: "/media", read_only: true}]},
    paperless: {volumes: [{type: "bind", source: "/srv/scans", target: "/consume"}]},
    pihole:    {volumes: [{type: "bind", source: "/srv/c/pihole", target: "/etc/pihole"}]},
    lookalike: {volumes: [{type: "bind", source: "/srv/dx", target: "/x"}]} }}')
lb=$(printf 'radarr\t      %s\njellyfin\t      %s\nsonarr\t      %s\n' "$(bind_item /mnt/nas /data/media/films-nas)" "$(bind_item /mnt/nas /media/films-nas ro)" "$(bind_item /mnt/nasty /data/x)")
[[ "$(data_marks_roots)" == $'data-root\t/srv/d\nlib-films-nas\t/mnt/nas\nown-1\t/srv/scans' ]] \
    || fail_ "the folders held to a marker: the data root, a path folder whose marker is recorded (not one still to be marked, not one inside the data root), one of yours: $(data_marks_roots)"; pass
[[ "$(data_marks_items "$bj" "$lb")" == $'jellyfin\tdata-root\t/srv/d\nradarr\tdata-root\t/srv/d\njellyfin\tlib-films-nas\t/mnt/nas\nradarr\tlib-films-nas\t/mnt/nas\npaperless\town-1\t/srv/scans' ]] \
    || fail_ "each service mounting a held folder (its own mount, below it, or a library folder the overlay adds) mounts its marker; not Pi-hole, not /srv/dx: $(data_marks_items "$bj" "$lb")"; pass
[[ "$(data_mark_volume data-root '/srv/my $d')" == '      - type: bind   # data-root: Docker starts this only while the folder carries its marker
        source: "/srv/my $$d/.mediastack-data"
        target: /.mediastack-marks/data-root
        read_only: true
        bind:
          create_host_path: false' ]] || fail_ "the mount: the marker file, read-only, never created (a missing file: Docker refuses the start), a \$ kept literal: $(data_mark_volume data-root '/srv/my $d')"; pass
# the service's own binds below a held folder: the same bind, never created; the folder itself, the marker and other folders not
[[ "$(data_binds_items "$(jq '.services.jellyfin.volumes += [{type: "bind", source: "/srv/d/.mediastack-data", target: "/.mediastack-marks/data-root", read_only: true}]' <<<"$bj")")" \
    == "$(printf 'jellyfin\t      %s' "$(bind_item /srv/d/media /media ro)")" ]] \
    || fail_ "a bind below the data root re-made never to be created, and only it: $(data_binds_items "$bj")"; pass
grep -q 'markvol\[\$1\]' <(awk '/^vpn_gen\(\)/,/^}/' services/gluetun/vpn.sh) && grep -q '"${!markvol\[@\]}"' services/gluetun/vpn.sh \
    || fail_ "vpn_gen writes each service's markers, a service with no stanza of its own too"; pass
grep -q 'data_marks_roots)" != "$marks"' <(awk '/^cmd_up\(\)/,/^}/' mediastack.sh) || fail_ "up writes the overlay again when a marker is recorded for the first time"; pass
# doctor: a service mounting a held folder without its marker mount fails, naming it
render() { :; }; svc_enabled() { [[ "$1" != lookalike ]]; }; fstype_of() { echo nfs4; }; sudo() { "$@"; }; fail() { echo "FAIL $*"; }
printf 'DATA_ROOT=/srv/d\nDATA_ROOT_ID=aaaaaaaaaaaaaaaa\n' > "$ENV_FILE"; rm -f "$STATE_DIR/libraries-active" "$STATE_DIR/own-folders"
RENDERED_JSON=$(jq '.services.radarr.volumes += [{type: "bind", source: "/srv/d/.mediastack-data", target: "/.mediastack-marks/data-root", read_only: true}]' <<<"$bj")
out=$(_doctor_data_marks 2>&1)
[[ "$out" == *"FAIL data-root /srv/d: jellyfin mount it without its marker"* ]] || fail_ "doctor: one mounting the data root without its marker named: $out"; pass
RENDERED_JSON=$(jq '.services.jellyfin.volumes += [{type: "bind", source: "/srv/d/.mediastack-data", target: "/.mediastack-marks/data-root", read_only: true}]' <<<"$RENDERED_JSON")
out=$(_doctor_data_marks 2>&1)
[[ "$out" == "OK data-root /srv/d (nfs4, NO MARKER): jellyfin radarr" ]] || fail_ "doctor: each held, the table line — what it is on, its marker, who needs it: $out"; pass
# doctor: a root off its drive is a FAIL naming it, and doctor goes on (up dies there; doctor must report — found Dec 2026: it died)
real_require_mounts=$(declare -f require_mounts)
require_mounts() { die "DATA_ROOT (/srv/d): it has no marker (.mediastack-data): its drive or share is not mounted there."; }
out=$( (_doctor_mounts; echo "WENT ON") 2>&1 )
[[ "$out" == *"FAIL DATA_ROOT (/srv/d): it has no marker"* && "$out" == *"the 5-minute check starts what it held on its own"* && "$out" == *"WENT ON"* ]] \
    || fail_ "doctor: the root off its drive a FAIL, doctor going on: $out"; pass
require_mounts() { :; }
[[ "$(_doctor_mounts 2>&1)" == "OK mount identity checks pass" ]] || fail_ "doctor: every root in place, said once"; pass
unset -f render svc_enabled fstype_of sudo fail; eval "$real_require_mounts"
rm -f "$STATE_DIR/library-id-films-nas"; printf 'DATA_ROOT=/srv/d\nCONFIG_ROOT=/srv/c\n' > "$ENV_FILE"

# ---- wire: the arrs ----
lib '[films-nas]' 'kind = movies' 'path = /mnt/nas' '[m2]' 'kind = movies' '[music-2]' 'kind = music' 'label = Lossless'
lib_retired_add radarr gone-x
api() { echo "api $*" >> "$T/calls"; echo '{}'; }
arr_kind() { echo movies; }
# shellcheck disable=SC2034  # wire's switches, read by ensure_resource
WIRE_DRY=0
# shellcheck disable=SC2034
WIRE_FAILS=0; : > "$T/calls"
cur='[{"id":3,"path":"/data/media/movies/"},{"id":4,"path":"/data/media/m2/"},{"id":7,"path":"/data/media/gone-x/"}]'
out=$(arr_library_folders radarr http://r/api/v3 K radarr "$cur" 2>&1)
[[ "$(cat "$T/calls")" == "api POST http://r/api/v3/rootfolder K {\"path\":\"/data/media/films-nas\"}"$'\n'"api DELETE http://r/api/v3/rootfolder/7 K" ]] \
    || fail_ "radarr: a root folder for the missing one, the let-go one removed: $(cat "$T/calls")"; pass
[[ "$out" == *"registered ([films-nas] — its own mount: imports and deletes there are copies)"* && -z "$(lib_retired radarr)" ]] || fail_ "a path folder's copies said; the queue cleared: $out"; pass
: > "$T/calls"; arr_kind() { echo music; }
arr_library_folders lidarr http://l/api/v1 K lidarr '[]' >/dev/null 2>&1
grep -q '"name":"Lossless","path":"/data/media/music-2"' "$T/calls" || fail_ "lidarr: its root folder named by the label: $(cat "$T/calls")"; pass
: > "$T/calls"; WIRE_DRY=1; lib_retired_add radarr gone-x; arr_kind() { echo movies; }
arr_library_folders radarr http://r/api/v3 K radarr "$cur" >/dev/null 2>&1 || true
[[ ! -s "$T/calls" && "$(lib_retired radarr)" == gone-x ]] || fail_ "a dry run changes nothing, the queue kept"; pass
# shellcheck disable=SC2034  # read by the wire functions below
WIRE_DRY=0; state_del libraries-retired-radarr; unset -f api arr_kind

# ---- wire: Jellyfin ----
lib '[films-nas]' 'kind = movies' 'path = /mnt/nas' '[tv-old]' 'kind = tv' 'jellyfin = own' 'label = Old Shows' '[books-2]' 'kind = books'
lib_retired_add jellyfin old-x; lib_retired_add jellyfin old-tv
jf_api() {
    echo "$1 $2${4:+ $4}" >> "$T/calls"
    [[ "$1 $2" == "GET /Library/VirtualFolders" ]] && echo '[{"Name":"Movies","Locations":["/media/movies"]},{"Name":"TV","Locations":["/media/tv","/media/old-tv"]},{"Name":"Old (x)","Locations":["/media/old-x"]}]'
    return 0
}
lib_arrs() { case "$1" in movies) echo radarr ;; tv) echo sonarr ;; esac; return 0; }
svc_label() { [[ "$2" == mediastack.arrtype ]] && { [[ "$1" == radarr ]] && echo radarr || echo sonarr; }; return 0; }
: > "$T/calls"
jf_library_folders TOK >/dev/null 2>&1
want=$(printf '%s\n' 'GET /Library/VirtualFolders' \
    'POST /Library/VirtualFolders/Paths?refreshLibrary=true {"Name":"Movies","PathInfo":{"Path":"/media/films-nas"}}' \
    'POST /Library/VirtualFolders?name=Old%20Shows&collectionType=tvshows&paths=%2Fmedia%2Ftv-old&refreshLibrary=true {"LibraryOptions":{}}' \
    'DELETE /Library/VirtualFolders?name=Old%20%28x%29&refreshLibrary=true' \
    'DELETE /Library/VirtualFolders/Paths?name=TV&path=%2Fmedia%2Fold-tv&refreshLibrary=true')
[[ "$(cat "$T/calls")" == "$want" ]] || fail_ "Jellyfin: joined, its own, a let-go folder out (its library when it was the only one); books not Jellyfin's:"$'\n'"$(cat "$T/calls")"; pass
[[ -z "$(lib_retired jellyfin)" ]] || fail_ "Jellyfin's queue cleared"; pass
unset -f jf_api lib_arrs svc_label

# ---- wire: Navidrome ----
lib '[music-2]' 'kind = music' '[films-nas]' 'kind = movies'
lib_retired_add navidrome old-m
echo '[{"id":1,"path":"/music"},{"id":5,"path":"/old-m"}]' > "$T/ndlibs"
nd_api() {
    echo "$1 $2${4:+ $4}" >> "$T/calls"
    case "$1 $2" in
        "GET /api/library") cat "$T/ndlibs" ;;
        "POST /api/library") echo '[{"id":1,"path":"/music"},{"id":5,"path":"/old-m"},{"id":6,"path":"/music-2"}]' > "$T/ndlibs"; echo '{"id":6}' ;;
        "GET /api/user") echo '[{"id":"a","userName":"adm","isAdmin":true},{"id":"b","userName":"bob","isAdmin":false},{"id":"c","userName":"cy","isAdmin":false}]' ;;
        "GET /api/user/b/library") echo '[{"id":1}]' ;;
        "GET /api/user/c/library") echo '[{"id":1},{"id":6}]' ;;
    esac
    return 0
}
: > "$T/calls"
nd_library_folders TOK >/dev/null 2>&1
want=$(printf '%s\n' 'GET /api/library' 'POST /api/library {"name":"music-2","path":"/music-2"}' 'DELETE /api/library/5' \
    'GET /api/library' 'GET /api/user' 'GET /api/user/b/library' 'PUT /api/user/b/library {"libraryIds":[1,6]}' 'GET /api/user/c/library')
[[ "$(cat "$T/calls")" == "$want" ]] || fail_ "Navidrome: a library made, a let-go one removed, given to who lacks it (admins never):"$'\n'"$(cat "$T/calls")"; pass
lib '[films-nas]' 'kind = movies'; : > "$T/calls"
nd_library_folders TOK >/dev/null 2>&1; nd_library_grant TOK >/dev/null 2>&1
[[ ! -s "$T/calls" ]] || fail_ "no extra music folder: Navidrome is asked nothing: $(cat "$T/calls")"; pass
unset -f nd_api

# ---- up: a path folder ----
lib '[films-nas]' 'kind = movies' 'path = /mnt/none-such'
out=$(err libraries_mark)
[[ "$out" == *"[films-nas] (/mnt/none-such) is not there"*"Nothing was started"* ]] || fail_ "a path folder not there: refused, never made: $out"; pass
[[ ! -e /mnt/none-such ]] || fail_ "the missing folder was made"; pass
mkdir -p "$T/share"; echo x > "$T/share/a"; state_del library-id-films-nas
lib '[films-nas]' 'kind = movies' "path = $T/share"
out=$( sudo() { "$@"; }; libraries_mark 2>&1 )
[[ -n "$(state_get library-id-films-nas)" && -s "$T/share/.mediastack-data" ]] && grep -qx 'role=folder:films-nas' "$T/share/.mediastack-data" \
    || fail_ "a path folder with files: marked, its id recorded"; pass
[[ "$out" == *"WARN library folder [films-nas]"*"the media group (mediacenter) cannot write there"* ]] || fail_ "a folder the media group cannot write: said: $out"; pass

# the question about an empty folder reads the run's own input — a loop fed the folder list gave it that, no terminal (the test box, 8 Dec 2026)
echo answer > "$T/stdin"
( data_mark_ensure() { readlink "/proc/$BASHPID/fd/0" > "$T/fd0"; DATA_MARK_ID=x; }; state_set() { :; }; libraries_mark < "$T/stdin" >/dev/null 2>&1 )
[[ "$(cat "$T/fd0")" == "$T/stdin" ]] || fail_ "the marker's question reads what the run reads, not the folder list: $(cat "$T/fd0")"; pass

# a start that is not up (update, restore, enable) checks the folders in use too
printf 'films-nas\tmovies\t%s\n' "$T/share" > "$STATE_DIR/libraries-active"
printf 'DATA_ROOT=%s\n' "$T" > "$ENV_FILE"
out=$(err require_mounts); [[ "$out" == PASSED* ]] || fail_ "a marked folder in use passes the mount check: $out"; pass
mv "$T/share/.mediastack-data" "$T/mark"
out=$(err require_mounts)
[[ "$out" == *"library folder [films-nas] ($T/share): it has no marker"* ]] || fail_ "a folder in use without its marker: refused: $out"; pass
mv "$T/mark" "$T/share/.mediastack-data"; printf 'DATA_ROOT=/srv/d\n' > "$ENV_FILE"; rm -f "$STATE_DIR/libraries-active"

# ---- the manifest and the deletion watch ----
printf '100\t1\t11\tmovies/A (2001)/A.mkv\n50\t1\t12\tmovies/B (2002)/B.mkv\n' | gzip -n > "$T/old.gz"
printf '100\t2\t99\tfilms-nas/A (2001)/A.mkv\n' | gzip -n > "$T/new.gz"
out=$( sudo() { "$@"; }; manifest_compare "$T/old.gz" "$T/new.gz" )
[[ "$(head -n1 <<<"$out")" == "SUMMARY	2	1	1	0	1" ]] || fail_ "a title moved onto another drive: a move (2 -> 1, 1 gone, 0 arrived, 1 moved): $(head -n1 <<<"$out")"; pass
[[ "$out" == *"LOSS	movies/B (2002)	1	B.mkv"* && "$out" != *"A (2001)"*LOSS* ]] || fail_ "a real loss is still one: $out"; pass
awk -v c="$AUDIT_CANARY_RE" 'BEGIN { exit !("/srv/d/media/movies/.mediastack-probe.123" ~ c && "/srv/d/torrent/.mediastack-probe-moved.9" ~ c && "/srv/d/media/x.mkv" !~ c) }' \
    || fail_ "doctor's probe is never a deletion in the log; a real file is"; pass
[[ "$(audit_rules_render $'/srv/d/media\n/mnt/nas' yes unlink | grep -c '^-a .* dir=/mnt/nas ')" == 1 ]] || fail_ "the deletion watch covers a folder of its own place"; pass
out=$(printf 'E\t5\t1\t1000\t1000\tdelete\t/mnt/nas/A/a.mkv\t\n' | audit_attribute $'/srv/d/media\n/mnt/nas' /dev/null /dev/null /dev/null)
[[ "$(cut -f4 <<<"$out")" == /mnt/nas/A/a.mkv ]] || fail_ "a delete in a watched extra folder keeps its host path: $out"; pass

# ---- doctor: hardlinks and moves proven, the pool ----
lib '[films-nas]' 'kind = movies' 'path = /mnt/nas' '[m2]' 'kind = movies'
# shellcheck disable=SC2034  # doctor's count, read by d_fail
D_FAILS=0
out=$( arr_instances() { echo radarr; }; c_state() { echo running; }; svc_cname() { echo "c-$1"; }; arr_kind() { echo movies; }
       svc_label() { echo /data/media/movies; }; data_mark_verify() { :; }; fstype_of() { echo ext4; }; _doctor_pool() { :; }
       lib_probe() { printf '/data/media/movies\tsame\tsame\n/data/media/films-nas\trefused: cross-device\tcopy\n/data/media/m2\trefused: cross-device\tcopy\n'; }
       d_fail() { echo "DFAIL $1"; }
       _doctor_libraries 2>&1 )
[[ "$out" == *"OK radarr: /data/media/movies — imports are hardlinks"* && "$out" == *"INFO radarr: /data/media/films-nas is a mount of its own"* \
    && "$out" == *"DFAIL radarr: /data/media/m2 — hardlink refused: cross-device, move copy"* ]] || fail_ "the probe: a failure only where hardlinks must work: $out"; pass
args="mergerfs -o cache.files=partial,category.create=epmfs,minfreespace=50G /mnt/d1:/mnt/d2 /mnt/pool"
[[ "$(pool_opt "$args" category.create)|$(pool_opt "$args" cache.files)|$(pool_opt "$args" moveonenospc)" == "epmfs|partial|" ]] || fail_ "a pool's options read"; pass
[[ "$(pool_branches "$args" | paste -sd' ')" == "/mnt/d1 /mnt/d2" ]] || fail_ "a pool's member drives read"; pass
pool_doc() { # pool_doc KERNEL DATA_ROOT_ID -> _doctor_pool's verdicts on an epmfs pool, no cache.files, nofail, qBittorrent on
    ( findmnt() { [[ "$*" == *--fstab* ]] && echo 'defaults,nofail' || echo /mnt/pool; }; fstype_of() { echo fuse.mergerfs; }
      pool_args() { echo "mergerfs -o category.create=epmfs /mnt/d1:/mnt/d2 /mnt/pool"; }; svc_enabled() { [[ "$1" == qbittorrent ]]; }
      systemctl() { echo "network-online.target"; }; d_fail() { echo "DFAIL $1"; }
      uname() { echo "$K"; }; env_get() { [[ "$1" == DATA_ROOT_ID ]] && echo "$ID"; return 0; }
      K=$1 ID=$2 _doctor_pool 2>&1 )
}
out=$(pool_doc 6.1.0-28-amd64 "")
[[ "$out" == *"WARN pool /mnt/pool: category.create=epmfs"*"copy"* && "$out" == *"DFAIL pool /mnt/pool: cache.files=off on Linux 6.1.0-28-amd64"* \
    && "$out" == *"DFAIL pool /mnt/pool: nothing makes Docker wait for it at boot"* ]] || fail_ "a pool: its policy, its page cache and its boot order judged: $out"; pass
# since 6.6 the kernel caches a mapped file with cache.files=off (mergerfs's quickstart); a marked data root holds the apps until the pool is there
out=$(pool_doc 6.12.48+deb13-amd64 f1f1f1f1)
[[ "$out" == *"OK pool /mnt/pool: cache.files=off on Linux 6.12.48+deb13-amd64"* && "$out" != *DFAIL* \
    && "$out" == *"OK pool /mnt/pool: may mount after Docker starts — its marker holds every app"* ]] || fail_ "a pool on 6.6+ with off, its data root marked: no failure: $out"; pass
( uname() { echo 6.6.0; }; kernel_at_least 6 6 ) && ! ( uname() { echo 6.5.13; }; kernel_at_least 6 6 ) && ( uname() { echo 7.0.1; }; kernel_at_least 6 6 ) \
    && ! ( uname() { echo garbage; }; kernel_at_least 6 6 ) || fail_ "kernel_at_least compares major and minor"; pass

echo "test-library-folders: $checks checks passed"
