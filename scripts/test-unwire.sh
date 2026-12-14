#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-unwire.sh — what other apps hold for a service, at disable and enable
# (lib/unwire.sh, the consumers' adapters, cmd_disable's options):
#   * disable: each running consumer's entries for it saved (mode 600), then
#     taken out; a consumer not running or unreadable keeps them, said
#   * a drop that fails keeps nothing saved for it, said
#   * --purge: nothing saved, and what was saved before deleted
#   * enable (wire): put back for providers enabled again, the file removed;
#     a failed put-back stays saved, said with the app's answer; a dry run
#     says it and calls nothing
#   * doctor: names a consumer still holding entries for a service that is off
#   * the adapters: each finds its entry by the name mediastack gave it, and
#     puts it back without its old id and with the provider's current key;
#     Prowlarr's onto an entry of the same name made since (never a twin),
#     and a refusal carries its answer
#   * disable's arguments: one service, --yes only with --purge, --purge asks
# Sources the real entrypoint (minus its last line, main "$@"); the apps and
# the service lookups are stubs.
#
#   scripts/test-unwire.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

# --- the stack: prowlarr and seerr hold entries; radarr is the provider ---
STATE_DIR=$T/state; mkdir -p "$STATE_DIR"
ENABLED="prowlarr seerr"; DOWN=""; UNREAD=""; NODROP=""; NORESTORE=""
svc_managed()          { echo prowlarr seerr radarr; }
svc_enabled()          { [[ " $ENABLED " == *" $1 "* ]]; }
svc_disabled_managed() { local s; for s in $(svc_managed); do svc_enabled "$s" || echo "$s"; done; }
svc_cname()  { echo "$1"; }
c_state()    { [[ " $DOWN " == *" $1 "* ]] && echo exited || echo running; }
repo_owned() { :; }
sudo()       { "$@"; }
env_get()    { case "$1" in CONFIG_ROOT) echo "$T/config" ;; *) echo "k-$1" ;; esac; }
mkdir -p "$T/config/radarr"

# the consumers' adapters, stubbed: two entries in prowlarr, one in seerr
unset -f prowlarr_links seerr_links
prowlarr_links() {
    [[ " $UNREAD " != *" prowlarr "* ]] || { echo "HTTP 500"; return 1; }
    [[ "$1" == radarr ]] || return 0
    echo '{"kind":"applications","entry":{"id":7,"name":"radarr (mediastack)"}}'
    echo '{"kind":"applications","entry":{"id":8,"name":"radarr-4k (mediastack)"}}'
}
seerr_links() { [[ "$1" == radarr ]] && echo '{"kind":"radarr","entry":{"id":0,"name":"radarr","is4k":false}}'; return 0; }
prowlarr_link_drop()    { echo "DROP prowlarr $1 $(jq -r .id <<<"$2")" >> "$T/calls"; [[ " $NODROP " != *" prowlarr "* ]]; }
seerr_link_drop()       { echo "DROP seerr $1 $(jq -r .id <<<"$2")" >> "$T/calls"; [[ " $NODROP " != *" seerr "* ]]; }
prowlarr_link_restore() { echo "RESTORE prowlarr $1 $2 $(jq -r .name <<<"$3")" >> "$T/calls"; [[ " $NORESTORE " != *" prowlarr "* ]] || { echo "HTTP 400 refused"; return 1; }; }
seerr_link_restore()    { echo "RESTORE seerr $1 $2 $(jq -r .name <<<"$3")" >> "$T/calls"; [[ " $NORESTORE " != *" seerr "* ]] || { echo "HTTP 400 refused"; return 1; }; }
saved() { find "$STATE_DIR/unwired" -name '*.json' 2>/dev/null | wc -l; }
drop()  { rm -f "$T/calls"; WIRE_FAILS=0; unwire_service radarr "$1" > "$T/out" 2>&1; }

[[ "$(unwire_consumers | paste -sd' ' -)" == "prowlarr seerr" ]] || fail_ "consumers: the services defining _links — $(unwire_consumers)"; pass

# --- disable: saved, then taken out ---
drop save
[[ "$(grep -c '^DROP' "$T/calls")" == 3 && "$UNWIRE_COUNT" == 3 && "$(saved)" == 3 ]] \
    || fail_ "save: three taken out, three saved — $(cat "$T/calls"; cat "$T/out")"; pass
[[ "$(find "$STATE_DIR/unwired" -name '*.json' -perm 600 | wc -l)" == 3 ]] || fail_ "saved files are mode 600"; pass
[[ "$(stat -c %a "$STATE_DIR/unwired" "$STATE_DIR/unwired/radarr" | paste -sd' ' -)" == "700 700" ]] || fail_ "their folders are 700"; pass
grep -q "prowlarr: 'radarr-4k (mediastack)' taken out (saved — enable radarr puts it back" "$T/out" || fail_ "said, with how to get it back — $(cat "$T/out")"; pass
[[ -f $(find "$STATE_DIR/unwired/radarr" -name 'seerr.radarr.*.json') ]] || fail_ "named <consumer>.<kind>.*.json under the provider"; pass
jq -e '.entry.is4k == false and .kind == "radarr"' "$(find "$STATE_DIR/unwired/radarr" -name 'seerr.*')" >/dev/null || fail_ "saved whole"; pass

# --- a consumer not running, or unreadable: keeps them ---
rm -rf "$STATE_DIR/unwired"
DOWN=seerr; drop save; DOWN=""
! grep -q "DROP seerr" "$T/calls" && grep -q "WARN.*seerr is not running: what it holds for radarr stays" "$T/out" && [[ "$UNWIRE_COUNT" == 2 ]] \
    || fail_ "not running: kept, said — $(cat "$T/out")"; pass
rm -rf "$STATE_DIR/unwired"
UNREAD=prowlarr; drop save; UNREAD=""
! grep -q "DROP prowlarr" "$T/calls" && grep -q "prowlarr: what it holds for radarr is unreadable — nothing taken out: HTTP 500" "$T/out" && (( WIRE_FAILS == 1 )) \
    || fail_ "unreadable: nothing taken out, failed loud — $(cat "$T/out")"; pass

# --- a drop that fails keeps nothing saved for it ---
rm -rf "$STATE_DIR/unwired"
NODROP=seerr; drop save; NODROP=""
[[ "$(saved)" == 2 ]] && grep -q "seerr: 'radarr' for radarr could not be taken out" "$T/out" && (( WIRE_FAILS == 1 )) \
    || fail_ "failed drop: its save removed, said — $(saved) $(cat "$T/out")"; pass

# --- purge: nothing saved, earlier saves deleted ---
drop purge
[[ "$(grep -c '^DROP' "$T/calls")" == 3 && ! -d "$STATE_DIR/unwired/radarr" ]] && grep -q "prowlarr: 'radarr (mediastack)' deleted" "$T/out" \
    || fail_ "purge: deleted, nothing saved, the old saves gone — $(saved) $(cat "$T/out")"; pass

# --- enable: put back for providers enabled again ---
rm -rf "$STATE_DIR/unwired"; drop save
rst() { rm -f "$T/calls"; WIRE_FAILS=0; WIRE_CHANGES=0; unwire_restore "$1" > "$T/out" 2>&1; }
rst prowlarr
[[ ! -s "$T/calls" ]] || fail_ "provider still off: nothing put back — $(cat "$T/calls")"; pass
ENABLED="prowlarr seerr radarr"
WIRE_DRY=1; rst prowlarr; WIRE_DRY=0
[[ ! -s "$T/calls" ]] && [[ "$(grep -c 'would: prowlarr: put back' "$T/out")" == 2 && "$(saved)" == 3 ]] \
    || fail_ "dry run: said, nothing called, nothing removed — $(cat "$T/out")"; pass
NORESTORE=seerr; rst seerr; NORESTORE=""
[[ "$(saved)" == 3 ]] && grep -q "could not be put back (HTTP 400 refused) — it stays saved" "$T/out" && (( WIRE_FAILS == 1 )) \
    || fail_ "failed put-back: stays saved, said with the app's answer — $(cat "$T/out")"; pass
rst prowlarr
[[ "$(cat "$T/calls")" == $'RESTORE prowlarr radarr applications radarr (mediastack)\nRESTORE prowlarr radarr applications radarr-4k (mediastack)' && "$(saved)" == 1 ]] \
    || fail_ "put back: each, by provider and kind, its file removed — $(cat "$T/calls")"; pass
rst seerr
[[ "$(saved)" == 0 && ! -d "$STATE_DIR/unwired/radarr" ]] || fail_ "the provider's folder goes with its last entry"; pass

# --- doctor ---
ENABLED="prowlarr seerr"
doc() { D_FAILS=0; D_FAIL_LINES=(); unwire_doctor > "$T/out" 2>&1; }
doc
(( D_FAILS == 2 )) && grep -q "prowlarr still holds 2 entries for radarr, which is not enabled" "$T/out" \
    && grep -q "./mediastack.sh disable radarr" "$T/out" || fail_ "doctor: named, with the fix — $(cat "$T/out")"; pass
rmdir "$T/config/radarr"; doc
(( D_FAILS == 0 )) && grep -q "OK no app holds entries" "$T/out" || fail_ "doctor: a service never run is not checked — $(cat "$T/out")"; pass

# --- the real adapters: found by name, put back without id, current key ---
source services/prowlarr/prowlarr.sh
source services/seerr/seerr.sh
source services/cleanuparr/cleanuparr.sh
source services/jellyfin/livetv.sh
arr_key()   { echo "key-$1"; }
ll_key()    { echo key-ll; }
arr_url()   { echo "http://$1"; }
seerr_url() { echo http://seerr; }
svc_label() { case "$1/$2" in radarr/mediastack.arrtype) echo radarr ;; *) ;; esac; }
PROXIES='[]'
api() {
    echo "API $1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET http://prowlarr/api/v1/applications") echo '[{"id":3,"name":"radarr (mediastack)"},{"id":4,"name":"radarr"}]' ;;
        "GET http://prowlarr/api/v1/indexerproxy") echo "$PROXIES" ;;
        "POST http://prowlarr/api/v1/indexerproxy?forceSave=true") [[ -z "${PROXY_REFUSED:-}" ]] || { echo '[{"errorMessage":"Unable to connect"}]'; return 1; } ;;
        "GET http://seerr/api/v1/settings/radarr") if [[ -n "${SEERR_RADARR:-}" ]]; then echo "$SEERR_RADARR"; else echo '[{"id":0,"name":"radarr"},{"id":1,"name":"radarr-4k"}]'; fi ;;
    esac
}
rm -f "$T/calls"
[[ "$(prowlarr_links radarr | jq -r '.entry.id')" == 3 ]] || fail_ "prowlarr: its app by the name mediastack gave it, not a user's own"; pass
[[ "$(seerr_links radarr | jq -r '.entry.id')" == 0 ]] || fail_ "seerr: its server by the arr's name"; pass
[[ -z "$(prowlarr_links sabnzbd)" && -z "$(seerr_links lidarr)" ]] || fail_ "a service they hold nothing for: nothing"; pass
rm -f "$T/calls"
# radarr's app is there (id 3): the saved one goes onto it, not beside it
prowlarr_link_restore radarr applications '{"id":3,"name":"radarr (mediastack)","fields":[{"name":"apiKey","value":"********"},{"name":"baseUrl","value":"http://radarr:7878"}]}'
body=$(sed -n 's/^API PUT http:\/\/prowlarr\/api\/v1\/applications\/3?forceSave=true //p' "$T/calls")
[[ "$(jq -r '.id' <<<"$body")" == 3 && "$(jq -r '.fields[] | select(.name == "apiKey") | .value' <<<"$body")" == key-radarr ]] && ! grep -q '^API POST' "$T/calls" \
    || fail_ "prowlarr: onto the entry of its name made since (no twin), with radarr's current key — $(cat "$T/calls")"; pass
rm -f "$T/calls"
prowlarr_link_restore flaresolverr indexerproxy '{"id":2,"name":"FlareSolverr (mediastack)","tags":[1]}'
grep -q '^API POST http://prowlarr/api/v1/indexerproxy?forceSave=true {"name":"FlareSolverr (mediastack)","tags":\[1\]}$' "$T/calls" \
    || fail_ "prowlarr: a proxy put back as saved, minus its id — $(cat "$T/calls")"; pass
out=$(PROXY_REFUSED=1 prowlarr_link_restore flaresolverr indexerproxy '{"id":2,"name":"FlareSolverr (mediastack)"}') && fail_ "prowlarr: a refused put-back returned 0"
[[ "$out" == *"Unable to connect"* ]] || fail_ "prowlarr: a refused put-back says Prowlarr's answer — $out"; pass
rm -f "$T/calls"
SEERR_RADARR='[{"id":1,"name":"radarr-4k"}]' seerr_link_restore radarr radarr '{"id":0,"name":"radarr","apiKey":"old","is4k":true,"activeProfileId":7}'
body=$(sed -n 's/^API POST http:\/\/seerr\/api\/v1\/settings\/radarr //p' "$T/calls")
jq -e '(has("id") | not) and .apiKey == "key-radarr" and .is4k and .activeProfileId == 7' <<<"$body" >/dev/null \
    || fail_ "seerr: its server put back as it was, current key — $(cat "$T/calls")"; pass
# one of its name made since: the saved settings go onto it, never a twin (as Prowlarr's)
rm -f "$T/calls"
seerr_link_restore radarr radarr '{"id":5,"name":"radarr","apiKey":"old","activeProfileId":7}'
body=$(sed -n 's/^API PUT http:\/\/seerr\/api\/v1\/settings\/radarr\/0 //p' "$T/calls")
jq -e '(has("id") | not) and .apiKey == "key-radarr" and .activeProfileId == 7' <<<"$body" >/dev/null && ! grep -q '^API POST' "$T/calls" \
    || fail_ "seerr: onto the server of its name (id 0), no twin — $(cat "$T/calls")"; pass
cup_api() { echo "CUP $1 $2 ${4:-}" >> "$T/calls"; [[ "$1 $2" == "GET /configuration/radarr" ]] && { if [[ -n "${CUP_RADARR:-}" ]]; then echo "$CUP_RADARR"; else echo '{"instances":[]}'; fi; }; return 0; }
cup_khdr() { echo "X-Api-Key: k"; }
rm -f "$T/calls"
cleanuparr_link_restore radarr radarr '{"id":"a1","name":"radarr","apiKey":"old","enabled":true}'
body=$(sed -n 's/^CUP POST \/configuration\/radarr\/instances //p' "$T/calls")
jq -e '(has("id") | not) and .apiKey == "key-radarr" and .enabled' <<<"$body" >/dev/null || fail_ "cleanuparr: put back, current key — $(cat "$T/calls")"; pass
rm -f "$T/calls"
CUP_RADARR='{"instances":[{"id":"b7","name":"radarr"}]}' cleanuparr_link_restore radarr radarr '{"id":"a1","name":"radarr","apiKey":"old","enabled":true}'
body=$(sed -n 's/^CUP PUT \/configuration\/radarr\/instances\/b7 //p' "$T/calls")
jq -e '.id == "b7" and .apiKey == "key-radarr" and .enabled' <<<"$body" >/dev/null && ! grep -q '^CUP POST' "$T/calls" \
    || fail_ "cleanuparr: onto the connection of its name (b7, its id in the body as it is), no twin — $(cat "$T/calls")"; pass
rm -f "$T/calls"
cleanuparr_link_drop radarr '{"id":"a1"}'; cleanuparr_link_drop download_client '{"id":"d2"}'
[[ "$(cat "$T/calls")" == $'CUP DELETE /configuration/radarr/instances/a1 \nCUP DELETE /configuration/download_client/d2 ' ]] \
    || fail_ "cleanuparr: an arr's instance, a client's entry — $(cat "$T/calls")"; pass
svc_cport() { echo 9191; }
jf_api() {
    echo "JF $1 $2 ${4:-}" >> "$T/calls"
    [[ "$2" == /System/Configuration/livetv ]] && echo '{"TunerHosts":[{"Id":"t1","Url":"http://dispatcharr:9191/hdhr"},{"Id":"t2","Url":"http://other:5004"}],
      "ListingProviders":[{"Id":"g1","Type":"xmltv","Path":"http://dispatcharr:9191/output/epg","ChannelMappings":[{"Name":"a","Value":"b"}]},{"Id":"g2","Type":"schedulesdirect"}]}'
    return 0
}
[[ "$(jellyfin_links dispatcharr | jq -r '.kind + ":" + (.entry.Id)' | paste -sd' ' -)" == "tuner:t1 guide:g1" ]] \
    || fail_ "jellyfin: the source's tuner and guide by port and path, no other — $(jellyfin_links dispatcharr)"; pass
rm -f "$T/calls"
jellyfin_link_drop tuner '{"Id":"a b"}'
grep -q '^JF DELETE /LiveTv/TunerHosts?id=a%20b ' "$T/calls" || fail_ "jellyfin: the id URL-encoded — $(cat "$T/calls")"; pass
rm -f "$T/calls"
jellyfin_link_restore dispatcharr guide '{"Id":"old","Type":"xmltv","ChannelMappings":[{"Name":"a","Value":"b"}]}'
grep -q '^JF POST /LiveTv/ListingProviders?validateListings=false&validateLogin=false {"Id":"g1","Type":"xmltv","ChannelMappings":\[{"Name":"a","Value":"b"}\]}$' "$T/calls" \
    || fail_ "jellyfin: the guide put back with its channel mappings onto the one of that source made since (g1), no twin — $(cat "$T/calls")"; pass
rm -f "$T/calls"
jellyfin_link_restore dispatcharr tuner '{"Id":"old","Url":"http://dispatcharr:9191/hdhr"}'
grep -q '^JF POST /LiveTv/TunerHosts {"Id":"t1","Url":"http://dispatcharr:9191/hdhr"}$' "$T/calls" || fail_ "jellyfin: the tuner onto its own (t1) — $(cat "$T/calls")"; pass
jf_api() { echo "JF $1 $2 ${4:-}" >> "$T/calls"; [[ "$2" == /System/Configuration/livetv ]] && echo '{"TunerHosts":[],"ListingProviders":[]}'; return 0; }
rm -f "$T/calls"
jellyfin_link_restore dispatcharr guide '{"Id":"old","Type":"xmltv"}'
grep -q '^JF POST /LiveTv/ListingProviders?validateListings=false&validateLogin=false {"Type":"xmltv"}$' "$T/calls" \
    || fail_ "jellyfin: none of that source: put back new, without its old id — $(cat "$T/calls")"; pass

# --- disable's arguments ---
svc_exists() { [[ "$1" == radarr ]]; }
load_env() { :; }
disable_rewire() { echo REWIRE >> "$T/calls"; }   # never the real wire from a test
UC=0; unwire_service() { echo "UNWIRE $1 $2" >> "$T/calls"; UNWIRE_COUNT=$UC; }
dis() { ( cmd_disable "$@" ) > "$T/out" 2>&1 </dev/null && return 0; return 1; }
! dis radarr --yes && grep -q "\-\-yes answers --purge's question only" "$T/out" || fail_ "--yes without --purge refused — $(cat "$T/out")"; pass
! dis radarr --force && grep -q "unknown option '--force'" "$T/out" || fail_ "an unknown option refused"; pass
! dis radarr sonarr && grep -q "disable takes one service" "$T/out" || fail_ "two services refused"; pass
! dis --purge && grep -q "usage: disable <svc>" "$T/out" || fail_ "no service refused"; pass
# already off: what others hold taken out, the stack rewired only when something was
rm -f "$T/calls"; UC=2; dis radarr || fail_ "already off: runs — $(cat "$T/out")"
[[ "$(cat "$T/calls")" == $'UNWIRE radarr save\nREWIRE' ]] || fail_ "already off: taken out (saved), then rewired — $(cat "$T/calls")"; pass
rm -f "$T/calls"; UC=0; dis radarr || fail_ "already off, nothing held: runs"
[[ "$(cat "$T/calls")" == "UNWIRE radarr save" ]] && grep -q "no app holds anything for radarr" "$T/out" \
    || fail_ "nothing held: no rewire, said — $(cat "$T/calls")"; pass
svc_shard() { echo "$1"; }
mkdir -p "$T/config/radarr"
rm -f "$T/calls"
! dis radarr --purge && grep -q "Without a terminal: --purge --yes" "$T/out" && [[ -d "$T/config/radarr" && ! -s "$T/calls" ]] \
    || fail_ "--purge without a terminal: refused before anything is deleted — $(cat "$T/out")"; pass
grep -q "Kept: your media and downloads, radarr's settings in .env, and its copies in the restore points" "$T/out" \
    || fail_ "--purge says what it keeps — $(cat "$T/out")"; pass
mkdir -p "$T/config/radarr.pre-restore.1" "$T/config/radarr-keep"
arr_instances() { :; }; rm -f "$T/calls"
dis radarr --purge --yes || fail_ "--purge --yes: runs — $(cat "$T/out")"
[[ ! -d "$T/config/radarr" && ! -d "$T/config/radarr.pre-restore.1" && -d "$T/config/radarr-keep" ]] \
    || fail_ "--purge: its config and set-aside copies deleted, another's folder kept — $(ls "$T/config")"; pass
[[ "$(cat "$T/calls")" == $'UNWIRE radarr purge\nREWIRE' ]] || fail_ "--purge: deleted, not saved, then rewired — $(cat "$T/calls")"; pass

echo "test-unwire: $checks checks passed"
