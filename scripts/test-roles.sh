#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-roles.sh — wiring by role (lib/roles.sh). Pins:
#   * every template parses, is named <role>.<consumer>.json for a known role
#     and consumer, and uses only the placeholder vocabulary
#   * a provider of a role ships a template for every consumer of it; every
#     role has consumers, and each consumer connects it from its own code (the
#     loop runs it, and `wire <provider>` re-points it)
#   * placeholders resolve once: .env values are never read as placeholders
#     (braces, backslashes and & in a password survive), {self.port} is a number
#   * providers are the enabled ones, in their priority order; missing
#     credentials are named; the stack uses one (DOWNLOAD_CLIENT, else the
#     first), a setting it cannot honour stops it, and its allowed values are
#     exactly the providers; switching an entry off changes .enable only
#   * what the consumers send for qBittorrent: its API key alone where the
#     app's client has the field, the login where it has none (Lidarr)
#   * qBittorrent's API key: made only when it holds none, one made in its
#     WebUI followed; each client given it once (role_key_*), never re-read;
#     re-points carry values on jq's stdin, never its command line
#
#   scripts/test-roles.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/env
printf '%s\n' 'COMPOSE_PROFILES=gluetun,qbittorrent,radarr' 'QBITTORRENT_USER=admin' 'QBITTORRENT_PASSWORD=p{a}ss\1&x' 'QBITTORRENT_API_KEY=qbt_k{1}' > "$ENV_FILE"
svc_host()  { echo gluetun; }
svc_cport() { echo 8085; }
svc_addr()  { echo gluetun:8085; }

# ---- the templates themselves ----
rel_load
for f in services/*/provides/*.json; do
    [[ -e "$f" ]] || continue
    b=$(basename "$f" .json); role=${b%.*}; cons=${b#*.}
    [[ -n "${REL_SHAPE[$role]:-}" ]] || fail_ "$f: unknown role '$role' (lib/relations.tsv: ${REL_NAMES[*]})"
    [[ " $(role_consumers "$role") " == *" $cons "* ]] || fail_ "$f: $cons is no consumer of $role (its consumers: $(role_consumers "$role"))"
    p=${f#services/}; p=${p%%/*}
    (role_entry "$p" "$role" "$cons" >/dev/null) 2>/dev/null || fail_ "$f: does not resolve (bad JSON or an unknown placeholder)"
done; pass
for d in services/*/provides; do
    [[ -d "$d" ]] || continue
    for role in "${REL_NAMES[@]}"; do
        ls "$d/$role".*.json >/dev/null 2>&1 || continue
        for cons in $(role_consumers "$role"); do
            [[ -e "$d/$role.$cons.json" ]] || fail_ "$d provides $role but ships no template for $cons"
        done
    done
done; pass
for role in download-client live-tv; do
    [[ -n "$(role_consumers "$role")" ]] || fail_ "role $role has no consumers: no wire.tsv wants or needs it"
    for cons in $(role_consumers "$role"); do
        declare -F "${cons}_${role//-/_}_connect" >/dev/null || fail_ "$role's consumer $cons has no ${cons}_${role//-/_}_connect"
    done
done; pass

# ---- resolution ----
e=$(role_entry qbittorrent download-client arr)
[[ "$(jq -c '.fields.port' <<<"$e")" == 8085 ]] || fail_ "{self.port} must become a number"; pass
[[ "$(jq -r '.fields.password' <<<"$e")" == 'p{a}ss\1&x' ]] || fail_ "a .env value is taken as it is: $(jq -r '.fields.password' <<<"$e")"; pass
[[ "$(jq -r '.host' <<<"$(role_entry qbittorrent download-client cleanuparr)")" == http://gluetun:8085 ]] || fail_ "{self.addr} inside a string"; pass
mkdir -p "$T/services/x/provides"
printf '{"fields":{"host":"{self.hots}"}}\n' > "$T/services/x/provides/download-client.arr.json"
(cd "$T" && SCRIPT_DIR=$T role_entry x download-client arr >/dev/null 2>&1) && fail_ "an unknown placeholder must fail"; pass
printf '{"fields":{"empty":{}, "host":"{self.host}"}}\n' > "$T/services/x/provides/download-client.arr.json"
(cd "$T" && SCRIPT_DIR=$T role_entry x download-client arr >/dev/null 2>&1) || fail_ "an empty JSON object is not a placeholder"; pass

# ---- providers and their credentials ----
offers() { # DIR REL SVC... — each SVC's wire.tsv in DIR offers REL, the registry beside them (a stack of its own: SCRIPT_DIR=DIR)
    local d=$1 r=$2 s; shift 2; mkdir -p "$d/lib"; cp lib/relations.tsv "$d/lib/"
    for s in "$@"; do mkdir -p "$d/services/$s"; printf 'format\t1\noffer\t%s\n' "$r" > "$d/services/$s/wire.tsv"; done
}
[[ "$(role_providers download-client)" == qbittorrent ]] || fail_ "the enabled provider: $(role_providers download-client)"; pass
mkdir -p "$T/services/a/provides" "$T/services/b/provides"
printf '{"priority":2}\n' > "$T/services/a/provides/download-client.arr.json"
printf '{"priority":1}\n' > "$T/services/b/provides/download-client.arr.json"
printf 'COMPOSE_PROFILES=a,b\n' > "$T/env2"
offers "$T" download-client a b
[[ "$(cd "$T" && SCRIPT_DIR=$T REL_LOADED=0 ENV_FILE=$T/env2 role_providers download-client | paste -sd' ' -)" == "b a" ]] || fail_ "providers come in priority order"; pass
[[ "$(cd "$T" && SCRIPT_DIR=$T REL_LOADED=0 ENV_FILE=$T/env role_providers download-client)" == "" ]] || fail_ "a disabled provider is no provider"; pass
# a relation with no templates: its offerers all the same (media-server: Seerr found no Jellyfin, 13 Dec 2026)
printf 'COMPOSE_PROFILES=jellyfin,flaresolverr\n' > "$T/env7"
[[ "$(ENV_FILE=$T/env7 role_pick media-server)|$(ENV_FILE=$T/env7 role_pick captcha-solver)" == "jellyfin|flaresolverr" ]] \
    || fail_ "a relation with no templates picks its enabled offerer: $(ENV_FILE=$T/env7 role_pick media-server)|$(ENV_FILE=$T/env7 role_pick captcha-solver)"; pass
[[ -z "$(role_env_missing qbittorrent download-client arr)" ]] || fail_ "credentials present: nothing missing"; pass
printf 'COMPOSE_PROFILES=qbittorrent\nQBITTORRENT_USER=admin\n' > "$T/env3"
[[ "$(ENV_FILE=$T/env3 role_env_missing qbittorrent download-client arr | paste -sd' ' -)" == "QBITTORRENT_API_KEY QBITTORRENT_PASSWORD" ]] || fail_ "a missing credential is named"; pass

# ---- the one the stack uses ----
[[ "$(role_pick download-client)" == qbittorrent ]] || fail_ "empty setting: the first enabled"; pass
printf 'COMPOSE_PROFILES=qbittorrent\nDOWNLOAD_CLIENT=qbittorrent\n' > "$T/env4"
[[ "$(ENV_FILE=$T/env4 role_pick download-client)" == qbittorrent ]] || fail_ "the setting is honoured"; pass
printf 'COMPOSE_PROFILES=radarr\nDOWNLOAD_CLIENT=qbittorrent\n' > "$T/env5"
(ENV_FILE=$T/env5 role_pick download-client >/dev/null 2>&1) && fail_ "a setting naming a client that is not enabled must stop wire"; pass
[[ -z "$(ENV_FILE=$T/env5 role_providers download-client)" ]] || fail_ "nothing enabled: no provider"; pass
# the note runs inside wire under set -e: one provider (nothing to say) must not
# stop it — a grep finding no other provider once ended wire silently
# (a fresh shell: inside a condition bash ignores set -e, and would hide it)
out=$(ENV_FILE=$ENV_FILE bash -c 'set -euo pipefail; source "$1"; svc_cport() { echo 8085; }; role_pick_note download-client; echo reached' _ "$lib" 2>&1 || true)
[[ "$out" == reached ]] || fail_ "one provider: no note, and wire carries on (got: $out)"; pass
mkdir -p "$T/n/services/a/provides" "$T/n/services/b/provides"
printf '{"priority":1}\n' > "$T/n/services/a/provides/download-client.arr.json"
printf '{"priority":2}\n' > "$T/n/services/b/provides/download-client.arr.json"
printf 'COMPOSE_PROFILES=a,b\n' > "$T/env6"
offers "$T/n" download-client a b
[[ "$(cd "$T/n" && SCRIPT_DIR=$T/n REL_LOADED=0 ENV_FILE=$T/env6 role_pick_note download-client)" == *"download-client: a (also enabled: b)"* ]] || fail_ "two providers: the note names both"; pass
# a template without .env settings: none is no error
printf '{"fields":{"host":"{self.host}"}}\n' > "$T/n/services/a/provides/download-client.prowlarr.json"
[[ -z "$(cd "$T/n" && role_env_names a download-client prowlarr)" ]] || fail_ "no settings read: none named"; pass
# the setting's allowed values are exactly the role's providers, in priority order
allowed=$(awk -F'\t' '$1 == "DOWNLOAD_CLIENT" {sub(/^enum:/, "", $2); print $2}' lib/env.schema.tsv)
want=$(for p in $(role_all_providers download-client arr); do printf '%s\t%s\n' "$(jq -r '.priority // 50' "$(role_file "$p" download-client arr)")" "$p"; done | sort -n -k1,1 -k2,2 | cut -f2 | paste -sd'|' -)
[[ "$allowed" == "$want" ]] || fail_ "DOWNLOAD_CLIENT's enum ($allowed) must list the providers ($want)"; pass
# switching an entry off or on changes .enable only; off skips the app's test
api() { echo "$1 $2" >> "$T/calls"; [[ "$1" == PUT ]] && printf '%s' "$4" > "$T/put"; return 0; }
lst='[{"id":4,"name":"Deluge (mediastack)","enable":true,"fields":[{"name":"password","value":"********"}]}]'
: > "$T/calls"; arr_entry_enable http://h/api/v3 k downloadclient "$lst" "Deluge (mediastack)" false >/dev/null
[[ "$(cat "$T/calls")" == "PUT http://h/api/v3/downloadclient/4?forceSave=true" ]] || fail_ "off: one PUT, forceSave: $(cat "$T/calls")"; pass
[[ "$(jq -c '[.enable, .fields]' "$T/put")" == '[false,[{"name":"password","value":"********"}]]' ]] || fail_ "off changes .enable only: $(cat "$T/put")"; pass
: > "$T/calls"; arr_entry_enable http://h/api/v3 k downloadclient "$lst" "Deluge (mediastack)" true >/dev/null
[[ "$(cat "$T/calls")" == "PUT http://h/api/v3/downloadclient/4" ]] || fail_ "on: the app tests the client as it saves: $(cat "$T/calls")"; pass
arr_entry_enable http://h/api/v3 k downloadclient "$lst" gone true >/dev/null && fail_ "a missing entry is an error"; pass
for f in services/_arr/arr.sh services/prowlarr/prowlarr.sh services/cleanuparr/cleanuparr.sh services/lazylibrarian/lazylibrarian.sh; do
    grep -qE '^[a-z]+_download_client_connect\(\)' "$f" && grep -q 'role_all_providers download-client' "$f" \
        || fail_ "$f must connect the picked client (its download-client connect) and switch the others off"
done; pass

# ---- categories as each client names them ----
# Transmission takes a-z and - only (Radarr refuses movies-4k for it, found
# live): its template maps every arr category that breaks the rule
tr=services/transmission/provides/download-client.arr.json
for c in $(grep -hoE 'mediastack\.category: *"[^"]+"' services/*/compose.yml | sed -E 's/.*"([^"]+)"/\1/' | sort -u); do
    m=$(jq -r --arg c "$c" '.categories[$c] // $c' "$tr")
    [[ "$m" =~ ^[a-z-]+$ ]] || fail_ "Transmission cannot take category '$m' (from '$c') — map it in $tr"
done; pass
grep -qF '.categories[$c] // $c' services/_arr/arr.sh || fail_ "arr_wire must use the client's own name for a category"; pass
# the others go off only once the chosen one is there (found live: a failed
# Transmission entry left radarr-4k with no client at all)
grep -q 'WIRE_FAILS > fails_before' services/_arr/arr.sh && grep -q 'if (( dl_ok )); then for p in' services/cleanuparr/cleanuparr.sh \
    || fail_ "a failed registration must keep the other clients on"; pass

# ---- what the consumers send for qBittorrent: its API key alone, or its login where the app has no key field ----
cat='movies'; catfield='movieCategory'
arrbody() { # KEYED -> the body arr_download_client_connect builds
    arr_dl_signin "$e" "$1" | jq -c --arg cf "$catfield" --arg cat "$cat" '{enable: true, protocol, priority,
        removeCompletedDownloads, removeFailedDownloads, name, implementation, implementationName, configContract,
        fields: ([.fields | to_entries[] | {name: .key, value}] + [{name: $cf, value: $cat}])}'
}
head='"enable":true,"protocol":"torrent","priority":1,"removeCompletedDownloads":true,"removeFailedDownloads":true,"name":"qBittorrent (mediastack)","implementation":"QBittorrent","implementationName":"qBittorrent","configContract":"QBittorrentSettings"'
hp='{"name":"host","value":"gluetun"},{"name":"port","value":8085},{"name":"useSsl","value":false}'
[[ "$(arrbody 1)" == "{$head,\"fields\":[$hp,{\"name\":\"apiKey\",\"value\":\"qbt_k{1}\"},{\"name\":\"movieCategory\",\"value\":\"movies\"}]}" ]] \
    || fail_ "an arr with the key field: the key alone, no login: $(arrbody 1)"; pass
[[ "$(arrbody 0)" == "{$head,\"fields\":[$hp,{\"name\":\"username\",\"value\":\"admin\"},{\"name\":\"password\",\"value\":\"p{a}ss\\\\1&x\"},{\"name\":\"movieCategory\",\"value\":\"movies\"}]}" ]] \
    || fail_ "an arr without it (Lidarr): the login, no key: $(arrbody 0)"; pass
grep -qF 'arr_dl_signin "$e" "$keyed" | jq -c --arg cf "$catfield" --arg cat "$cat"' services/_arr/arr.sh || fail_ "the test's body must be the one arr_download_client_connect builds"; pass
c=$(jq -c '{enabled: true} + del(.priority)' <<<"$(role_entry qbittorrent download-client cleanuparr)")
[[ "$c" == "$(jq -cn '{enabled:true,name:"qbittorrent",typeName:"qBittorrent",type:"Torrent",host:"http://gluetun:8085",urlBase:"",apiKey:"qbt_k{1}",username:"",password:""}')" ]] \
    || fail_ "cleanuparr's qBittorrent entry: the key, an empty login: $c"; pass
schema='[{"implementation":"QBittorrent","fields":[{"name":"host","value":"localhost"},{"name":"port","value":8080},{"name":"apiKey","value":""},{"name":"username","value":""},{"name":"password","value":""},{"name":"category","value":""},{"name":"useSsl","value":false}]}]'
pe=$(role_entry qbittorrent download-client prowlarr)
body=$(jq -c --slurpfile e <(arr_dl_signin "$pe" 1) '$e[0] as $e | .name = $e.name | .enable = true | .fields = [ .fields[] | .name as $n
    | if ($e.fields | has($n)) then .value = $e.fields[$n] elif .name == "category" then .value = "prowlarr" else . end ]' <<<"$(jq -c '.[0]' <<<"$schema")")
[[ "$(jq -c '[.name, .enable, (.fields | map({(.name): .value}) | add)]' <<<"$body")" == '["qbittorrent",true,{"host":"gluetun","port":8085,"apiKey":"qbt_k{1}","username":"","password":"","category":"prowlarr","useSsl":false}]' ]] \
    || fail_ "prowlarr's qBittorrent entry: the key, the login left empty: $body"; pass
grep -qF -- '--slurpfile e <(arr_dl_signin "$e" "$keyed")' services/prowlarr/prowlarr.sh || fail_ "the test's prowlarr body must be the one prowlarr_download_client_connect builds"; pass

# ---- qBittorrent's API key ----
STATE_DIR=$T/state; mkdir -p "$STATE_DIR"
# the list of clients that hold it
role_key_reset qbittorrent
role_key_given qbittorrent sonarr && fail_ "an empty list holds no one"; pass
role_key_mark qbittorrent sonarr; role_key_mark qbittorrent sonarr-4k; role_key_mark qbittorrent sonarr
[[ "$(state_get role-key-given-qbittorrent)" == "sonarr sonarr-4k" ]] || fail_ "marked once each, in order: $(state_get role-key-given-qbittorrent)"; pass
role_key_given qbittorrent sonarr-4k && ! role_key_given qbittorrent sonarr-anime || fail_ "a name is matched whole"; pass
role_key_reset qbittorrent; role_key_given qbittorrent sonarr && fail_ "reset: no one holds the new key"; pass
# a re-point's values reach jq on stdin, never its command line (a key, a password)
lst='[{"id":7,"name":"q","fields":[{"name":"host","value":"old"},{"name":"port","value":1},{"name":"apiKey","value":""},{"name":"password","value":"********"}]}]'
api() { echo "$1 $2" >> "$T/calls"; [[ "$1" == PUT ]] && printf '%s' "$4" > "$T/put"; return 0; }
jq() { printf '%s\n' "$*" >> "$T/jqargs"; command jq "$@"; }
: > "$T/calls"; : > "$T/jqargs"
arr_repoint http://h/api/v3 k downloadclient "$lst" q "host=new" "port=8085" $'apiKey=qbt_s\tx' "password=" >/dev/null
unset -f jq
[[ "$(command jq -c '[.fields[] | .value]' "$T/put")" == '["new",8085,"qbt_s\tx",""]' ]] || fail_ "re-point: each value set, a number kept a number: $(cat "$T/put")"; pass
! grep -q qbt_s "$T/jqargs" || fail_ "re-point: a value on jq's command line: $(cat "$T/jqargs")"; pass
[[ "$(cat "$T/calls")" == "PUT http://h/api/v3/downloadclient/7" ]] || fail_ "re-point: one PUT, with the app's test: $(cat "$T/calls")"; pass
# whether an app's client of a kind signs in with a key: its own schema says
sch='[{"implementation":"QBittorrent","fields":[{"name":"host"},{"name":"apiKey"}]},{"implementation":"Deluge","fields":[{"name":"password"}]}]'
api() { echo "$1 $2" >> "$T/calls"; case "$1 $2" in "GET http://h/api/v3/downloadclient/schema") echo "$SCH"; [[ -n "$SCH" ]] ;; PUT*) printf '%s' "$4" > "$T/put"; [[ "${PUTRC:-0}" == 0 ]] || { echo "refused"; return 1; } ;; esac; }
krc() { local rc=0; SCH=$1 arr_dl_keyed http://h/api/v3 k "$2" || rc=$?; echo $rc; }
[[ "$(krc "$sch" QBittorrent)|$(krc "$sch" Deluge)|$(krc '[]' QBittorrent)|$(krc '' QBittorrent)" == "0|1|1|2" ]] \
    || fail_ "keyed: the field there 0, absent 1, schema unreadable 2: $(krc "$sch" QBittorrent)|$(krc "$sch" Deluge)|$(krc '[]' QBittorrent)|$(krc '' QBittorrent)"; pass
# an existing entry takes the key once: converted from its login, marked, then left alone
el='[{"id":3,"name":"qBittorrent (mediastack)","implementation":"QBittorrent","fields":[{"name":"host","value":"gluetun"},{"name":"apiKey","value":""},{"name":"username","value":"admin"},{"name":"password","value":"********"}]}]'
dk() { # SCHEMA [dry] -> what arr_dl_key did: its PUT body's values, the list after
    : > "$T/calls"; rm -f "$T/put"
    ( SCH=$1; WIRE_DRY=${2:-0}; WIRE_FAILS=0; WIRE_CHANGES=0
      arr_dl_key sonarr http://h/api/v3 k "$el" "qBittorrent (mediastack)" "$e" qbittorrent >/dev/null 2>&1
      echo "fails=$WIRE_FAILS" ) > "$T/dk"
    echo "$(cat "$T/dk") put=$( [[ -f "$T/put" ]] && command jq -c '[.fields[] | .value]' "$T/put") given=$(state_get role-key-given-qbittorrent)"
}
role_key_reset qbittorrent
[[ "$(dk "$sch")" == 'fails=0 put=["gluetun","qbt_k{1}","",""] given=sonarr' ]] || fail_ "converted: the key in, the login emptied, marked: $(dk "$sch")"; pass
[[ "$(dk "$sch"; cat "$T/calls")" == "fails=0 put= given=sonarr" ]] || fail_ "marked: nothing asked, nothing written: $(dk "$sch"; cat "$T/calls")"; pass
role_key_reset qbittorrent
[[ "$(dk '[{"implementation":"QBittorrent","fields":[{"name":"username"}]}]')" == "fails=0 put= given=" ]] || fail_ "no key field (Lidarr): the login stays, unmarked"; pass
[[ "$(dk "$sch" 1)" == "fails=0 put= given=" ]] || fail_ "dry: nothing written, nothing marked: $(dk "$sch" 1)"; pass
[[ "$(PUTRC=1 dk "$sch")" == fails=1*"given=" ]] || fail_ "refused by the app: a failure, unmarked: $(PUTRC=1 dk "$sch")"; pass
[[ "$(dk '')" == "fails=1 put= given=" ]] || fail_ "its kinds unreadable: a failure, nothing written"; pass
[[ "$(e=$(arr_dl_signin "$e" 0) dk "$sch")" == "fails=0 put= given=" ]] || fail_ "a template without a key (Deluge's): the login, untouched"; pass
# qBittorrent's side: made when it holds none, followed when its WebUI made one
qks() { # HELD-IN-QBIT ENV-BEFORE [dry] [rotate-fails] -> "env=K given=G posts=N fails=F"
    printf 'QBITTORRENT_API_KEY=%s\n' "$2" > "$T/envq"
    state_set role-key-given-qbittorrent "sonarr"; : > "$T/posts"
    ( ENV_FILE=$T/envq; WIRE_DRY=${3:-0}; WIRE_FAILS=0; WIRE_CHANGES=0; HELD=$1; RF=${4:-0}
      qb_api() { case "$1" in /app/preferences) printf '{"web_ui_api_key":"%s","listen_port":1}' "$HELD" ;; /app/version) echo v5.3.1 ;; esac; }
      qb_post() { echo "$1" >> "$T/posts"; (( RF )) && { echo "Not Found"; return 1; }; echo '{"apiKey":"qbt_new"}'; }
      qb_key_sync >/dev/null 2>&1; echo "fails=$WIRE_FAILS" ) > "$T/qks"
    echo "env=$(ENV_FILE=$T/envq env_get QBITTORRENT_API_KEY) given=$(state_get role-key-given-qbittorrent) posts=$(wc -l < "$T/posts") $(cat "$T/qks")"
}
[[ "$(qks "" "")" == "env=qbt_new given= posts=1 fails=0" ]] || fail_ "none held: made, stored, no client holds it yet: $(qks "" "")"; pass
[[ "$(qks qbt_a qbt_a)" == "env=qbt_a given=sonarr posts=0 fails=0" ]] || fail_ "the same key: nothing changes: $(qks qbt_a qbt_a)"; pass
[[ "$(qks qbt_b qbt_a)" == "env=qbt_b given= posts=0 fails=0" ]] || fail_ "made in its WebUI: followed, never replaced, the clients take it again: $(qks qbt_b qbt_a)"; pass
[[ "$(qks "" "" 1)" == "env= given=sonarr posts=0 fails=0" ]] || fail_ "dry: nothing made, nothing stored: $(qks "" "" 1)"; pass
[[ "$(qks "" "" 0 1)" == "env= given=sonarr posts=1 fails=1" ]] || fail_ "a qBittorrent that makes no key: a failure, said: $(qks "" "" 0 1)"; pass
# Cleanuparr's entry: tested with the key before it is saved
cl='{"clients":[{"id":"c1","name":"qbittorrent","host":"http://gluetun:8085","apiKey":"","username":"admin","password":"••••••••"}]}'
ce=$(role_entry qbittorrent download-client cleanuparr)
cdk() { # TEST-RC -> calls and the saved entry
    : > "$T/cc"; rm -f "$T/cput"
    ( WIRE_DRY=0; WIRE_FAILS=0; WIRE_CHANGES=0; TR=$1
      cup_api() { echo "$1 $2" >> "$T/cc"; case "$1" in POST) return "$TR" ;; PUT) printf '%s' "$4" > "$T/cput" ;; esac; }
      cup_code() { echo 400; }
      cup_dl_key qbittorrent "X-Api-Key: c" "$cl" qbittorrent "$ce" >/dev/null 2>&1; echo "fails=$WIRE_FAILS" ) > "$T/cdk"
    echo "$(cat "$T/cdk") $(paste -sd, "$T/cc") saved=$( [[ -f "$T/cput" ]] && command jq -c '[.apiKey, .username, .password]' "$T/cput") given=$(state_get role-key-given-qbittorrent)"
}
role_key_reset qbittorrent
[[ "$(cdk 0)" == 'fails=0 POST /configuration/download_client/test,PUT /configuration/download_client/c1 saved=["qbt_k{1}","",""] given=cleanuparr' ]] \
    || fail_ "cleanuparr: tested, saved with the key and no login, marked: $(cdk 0)"; pass
[[ "$(cdk 0)" == "fails=0  saved= given=cleanuparr" ]] || fail_ "cleanuparr, marked: nothing asked: $(cdk 0)"; pass
role_key_reset qbittorrent
[[ "$(cdk 1)" == "fails=1 POST /configuration/download_client/test saved= given=" ]] || fail_ "cleanuparr: a failed test saves nothing: $(cdk 1)"; pass
# set-credentials qbit: a client holding the key keeps it
{ cat "$ENV_FILE"; echo CLEANUPARR_API_KEY=c; } > "$T/envc"
r=$( ( ENV_FILE=$T/envc; svc_enabled() { :; }
       cup_api() { echo "$1 $2" >> "$T/cc"; [[ "$1" == GET ]] && echo "$cl"; return 0; }
       : > "$T/cc"; cleanuparr_dl_login_resync qbittorrent 2>&1; cat "$T/cc" ) )
[[ "$r" == *"signs in with qbittorrent's API key — the login change does not apply"* && "$r" != *PUT* ]] || fail_ "cleanuparr's entry on the key: the login change passes it by: $r"; pass

# ---- disable takes a provider out of the setting naming it, enable puts it back ----
# (the install matrix, 30 Nov 2026: `disable deluge` with DOWNLOAD_CLIENT=deluge
# left a setting naming a client that no longer ran, and the rewire stopped on it)
STATE_DIR=$T/state; mkdir -p "$STATE_DIR"
rc_env() { printf 'COMPOSE_PROFILES=%s\nDOWNLOAD_CLIENT=%s\n' "$1" "$2" > "$T/env7"; }
rc_env qbittorrent,transmission deluge     # deluge just left COMPOSE_PROFILES
out=$(ENV_FILE=$T/env7 role_choice_release deluge save 2>&1)
[[ "$(ENV_FILE=$T/env7 env_get DOWNLOAD_CLIENT)" == "" && "$(ENV_FILE=$T/env7 role_pick download-client)" == qbittorrent ]] \
    || fail_ "disabled, the chosen client is cleared and wire takes the next by priority: $out"; pass
[[ "$out" == *"DOWNLOAD_CLIENT was deluge: cleared"*"now is qbittorrent"*"enabling deluge makes it deluge again"* ]] || fail_ "the release is said: $out"; pass
[[ "$(state_get role-choice.DOWNLOAD_CLIENT)" == deluge ]] || fail_ "the choice is saved for enable"; pass
rc_env qbittorrent,transmission,deluge ""
ENV_FILE=$T/env7 role_choice_restore deluge >/dev/null
[[ "$(ENV_FILE=$T/env7 env_get DOWNLOAD_CLIENT)" == deluge && -z "$(state_get role-choice.DOWNLOAD_CLIENT)" ]] \
    || fail_ "enabled again, it is the chosen client again, and the saved choice is spent"; pass
# another chosen in between: kept
state_set role-choice.DOWNLOAD_CLIENT deluge; rc_env qbittorrent,transmission,deluge transmission
out=$(ENV_FILE=$T/env7 role_choice_restore deluge 2>&1)
[[ "$(ENV_FILE=$T/env7 env_get DOWNLOAD_CLIENT)" == transmission && "$out" == *"stays transmission"* ]] || fail_ "a choice made since is kept: $out"; pass
# another provider disabled: the setting is not touched; purged: nothing saved, an old save dropped
rc_env qbittorrent,deluge deluge
ENV_FILE=$T/env7 role_choice_release transmission save >/dev/null
[[ "$(ENV_FILE=$T/env7 env_get DOWNLOAD_CLIENT)" == deluge && -z "$(state_get role-choice.DOWNLOAD_CLIENT)" ]] || fail_ "a provider the setting does not name changes nothing"; pass
state_set role-choice.DOWNLOAD_CLIENT deluge; rc_env qbittorrent ""
ENV_FILE=$T/env7 role_choice_release deluge purge >/dev/null
[[ -z "$(state_get role-choice.DOWNLOAD_CLIENT)" ]] || fail_ "purged: a saved choice for it is dropped"; pass
# both verbs call them: disable (either path) before its rewire, enable before its questions and again on a cancel
body=$(declare -f cmd_disable)
[[ "$(grep -c 'role_choice_release "$svc" "$mode"' <<<"$body")" == 2 ]] || fail_ "disable releases the setting, enabled or already off"; pass
[[ "$(sed -n '/role_choice_release "$svc" "$mode"/,$p' <<<"$body" | grep -c 'disable_rewire')" -ge 1 ]] || fail_ "released before the rewire"; pass
body=$(declare -f cmd_enable)
[[ "$body" == *'role_choice_restore "$svc"'*'questionnaire --for'*'role_choice_release "$svc" save'* ]] || fail_ "enable restores before its questions, and releases again when they are cancelled"; pass

echo "OK roles: $checks checks"
