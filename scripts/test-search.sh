#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-search.sh — Jellyfin's search through Meilisearch (services/jellyfin/
# search.sh, services/meilisearch/meilisearch.sh) and JellySearch's retirement:
#   * the plugin's stable feed listed beside Jellyfin's own repositories, once;
#     refused or not kept: a wire failure, and no plugin asked for
#   * the plugin wanted while Meilisearch runs, not otherwise
#   * wire: the loaded plugin pointed at Meilisearch with a key of its own
#     (merged into its settings, read back), set once; its first index started
#     while the index is empty, never again; not loaded: said, nothing else
#   * the key: its own uid, its index and the rebuild one, the plugin's actions;
#     one that differs is made again; Meilisearch refusing: said
#   * doctor: not installed, not loaded, unreachable, refused, empty, indexed
#   * after an update: an index gone fails, an empty one is said, one with items passes
#   * the migration: JellySearch out of the profiles (Meilisearch kept), its
#     settings and its hold gone, said only where it ran; an old answers
#     file's ENABLE_JELLYSEARCH: blank skipped, answered refused, naming its successor
#
#   scripts/test-search.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state; PINS_FILE=$LOCAL_DIR/pins.yml; mkdir -p "$STATE_DIR"; : > "$ENV_FILE"
WIRE_DRY=0
ENABLED="jellyfin meilisearch"
svc_enabled() { [[ " $ENABLED " == *" $1 "* ]]; }
svc_cname()   { echo "mediastack-$1"; }
ok()    { echo "OK $*" >> "$T/out"; }
info()  { echo "INFO $*" >> "$T/out"; }
warn()  { echo "WARN $*" >> "$T/out"; }
wfail() { echo "WFAIL $*" >> "$T/out"; }
d_fail() { echo "DFAIL $1" >> "$T/out"; }

# ---- Jellyfin's API: answers from $T files; POSTs logged, applied unless $T/refuse or $T/ignore ----
OFFICIAL='[{"Name":"Jellyfin Stable","Url":"https://repo.jellyfin.org/files/plugin/manifest.json","Enabled":true}]'
JFC=200
jf_code() { echo "$JFC"; }
jf_api() {
    echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /Repositories") cat "$T/repos" ;;
        "GET /Plugins")      cat "$T/plugins" ;;
        "GET /Plugins/$JF_MEILI_GUID/Configuration") cat "$T/pconf" ;;
        "GET /Plugins/Meilisearch/Stats") cat "$T/stats" ;;
        POST*) [[ -e "$T/refuse" ]] && { JFC=400; return 1; }
               case "$2" in
                   /Repositories) [[ -e "$T/ignore" ]] || printf '%s' "$4" > "$T/repos" ;;
                   "/Plugins/$JF_MEILI_GUID/Configuration") [[ -e "$T/ignore" ]] || printf '%s' "$4" > "$T/pconf" ;;
               esac ;;
    esac
}
# ---- Meilisearch's API: its key and its index ----
meili_code() { cat "$T/mcode" 2>/dev/null || echo 200; }
meili_api() {
    echo "MEILI $1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /keys/$MEILI_SEARCH_KEY_UID") [[ -s "$T/key" ]] || { echo 404 > "$T/mcode"; return 1; }; echo 200 > "$T/mcode"; cat "$T/key" ;;
        "DELETE /keys/$MEILI_SEARCH_KEY_UID") : > "$T/key"; echo 204 > "$T/mcode" ;;
        "POST /keys") [[ -e "$T/mrefuse" ]] && { echo 403 > "$T/mcode"; echo '{"message":"no"}'; return 1; }
                      jq -c '. + {key: "derived-value"}' <<<"$3" > "$T/key"; echo 201 > "$T/mcode"; cat "$T/key" ;;
        "GET /indexes/jellyfin/stats") [[ -e "$T/noindex" ]] && { echo 404 > "$T/mcode"; return 1; }; echo 200 > "$T/mcode"; echo "{\"numberOfDocuments\": $(cat "$T/docs" 2>/dev/null || echo 0)}" ;;
    esac
}
reset() { rm -f "$T"/{out,calls,refuse,ignore,noindex,mrefuse,mcode}; JFC=200; }
active() { echo "[{\"Id\":\"${JF_MEILI_GUID//-/}\",\"Name\":\"Meilisearch\",\"Status\":\"$1\",\"CanUninstall\":true,\"Version\":\"1.0.0.0\"}]" > "$T/plugins"; }

# ---- the repository ----
reset; echo "$OFFICIAL" > "$T/repos"; jf_meili_repo tok
[[ "$(jq -r 'map(.Url) | join(" ")' "$T/repos")" == "https://repo.jellyfin.org/files/plugin/manifest.json $JF_MEILI_REPO_URL" ]] && grep -q "OK jellyfin: the search plugin's repository listed" "$T/out" \
    || fail_ "its stable feed listed after Jellyfin's own, which stays: $(cat "$T/repos")"; pass
[[ "$JF_MEILI_REPO_URL" == */metadata/stable/manifest.json ]] || fail_ "the stable feed, never unstable: $JF_MEILI_REPO_URL"; pass
reset; jf_meili_repo tok; ! grep -q '^POST' "$T/calls" || fail_ "listed already: nothing written"; pass
reset; echo "$OFFICIAL" > "$T/repos"; : > "$T/refuse"; jf_meili_repo tok; rc=$?
(( rc == 1 )) && grep -q "WFAIL jellyfin refused the search plugin's repository" "$T/out" || fail_ "refused: a failure, rc 1"; pass
reset; echo "$OFFICIAL" > "$T/repos"; : > "$T/ignore"; jf_meili_repo tok; rc=$?
(( rc == 1 )) && grep -q "did not list the search plugin's repository" "$T/out" || fail_ "answered, not kept: a failure, rc 1"; pass

# ---- wanted while Meilisearch runs ----
got=$( jf_plugins_ensure() { shift; printf '%s\n' "$@"; }; signin_is() { return 1; }; echo "$OFFICIAL" > "$T/repos"; reset; jf_plugins_wanted tok )
[[ "$got" == "Meilisearch|$JF_MEILI_GUID|instant, typo-tolerant search" ]] || fail_ "Meilisearch on: its plugin wanted: $got"; pass
got=$( jf_plugins_ensure() { shift; printf '%s\n' "$@"; }; signin_is() { return 1; }; ENABLED=jellyfin; reset; jf_plugins_wanted tok; cat "$T/calls" 2>/dev/null )
[[ -z "$got" ]] || fail_ "Meilisearch off: no plugin, no repository asked: $got"; pass
got=$( jf_plugins_ensure() { shift; printf '%s\n' "$@"; }; signin_is() { return 1; }; echo "$OFFICIAL" > "$T/repos"; reset; : > "$T/refuse"; jf_plugins_wanted tok )
[[ -z "$got" ]] || fail_ "its repository refused: the plugin not asked for (a 404 with no reason): $got"; pass

# ---- wire: the plugin pointed at Meilisearch, its first index ----
reset; active Active; : > "$T/key"; echo '{"MeilisearchUrl":"http://localhost:7700","ApiKey":"","IndexName":"jellyfin","EnableRealTimeSync":true,"EnableHealthMonitor":true,"Synonyms":"lotr=lord of the rings","MinimumMatchScore":50}' > "$T/pconf"; echo 0 > "$T/docs"
jf_search tok
jq -e '.MeilisearchUrl == "http://meilisearch:7700" and .ApiKey == "derived-value" and .IndexName == "jellyfin" and .Synonyms == "lotr=lord of the rings" and .MinimumMatchScore == 50' "$T/pconf" >/dev/null \
    && grep -q "OK jellyfin: search through Meilisearch set up" "$T/out" || fail_ "pointed at Meilisearch with its own key, your settings kept: $(cat "$T/pconf")"; pass
grep -qx 'POST /Plugins/Meilisearch/Reindex' "$T/calls" && grep -q "its search index is being built" "$T/out" || fail_ "an empty index: its first index started: $(cat "$T/calls")"; pass
jq -e --arg u "$MEILI_SEARCH_KEY_UID" '.uid == $u and .indexes == ["jellyfin", "jellyfin_rebuild"] and (.actions | index("search")) and (.actions | index("indexes.*")) and (.actions | index("stats.get")) and .expiresAt == null' "$T/key" >/dev/null \
    || fail_ "its key: its own uid, its index and the rebuild one, the plugin's actions, no expiry: $(cat "$T/key")"; pass
reset; echo 120 > "$T/docs"; jf_search tok
! grep -q '^POST' "$T/calls" && grep -q "OK jellyfin: search through Meilisearch (its plugin, its own key)" "$T/out" && grep -q "its search index holds 120 items" "$T/out" \
    && ! grep -q '^MEILI POST /keys' "$T/calls" || fail_ "set once: nothing written, no key made again, no index started: $(cat "$T/calls")"; pass
reset; active NotSupported; jf_search tok
grep -q "WFAIL jellyfin: its search plugin is NotSupported, not loaded" "$T/out" && ! grep -q '^MEILI' "$T/calls" || fail_ "not loaded: said, nothing else asked: $(cat "$T/out")"; pass
reset; active Active; echo '{"MeilisearchUrl":"http://localhost:7700","ApiKey":""}' > "$T/pconf"; : > "$T/refuse"; jf_search tok
grep -q "WFAIL jellyfin refused its search plugin's settings" "$T/out" && ! grep -q 'Meilisearch/Reindex' "$T/calls" || fail_ "settings refused: a failure, no index started"; pass
reset; echo '{"MeilisearchUrl":"http://localhost:7700","ApiKey":""}' > "$T/pconf"; WIRE_DRY=1; jf_search tok >/dev/null; WIRE_DRY=0
! grep -q '^POST' "$T/calls" || fail_ "a dry run writes nothing"; pass
reset; ENABLED=jellyfin; jf_search tok; ENABLED="jellyfin meilisearch"; [[ ! -s "$T/calls" ]] || fail_ "Meilisearch off: nothing asked"; pass

# ---- its key: made again when it differs; refused: said ----
reset; echo '{"uid":"x","key":"old","actions":["*"],"indexes":["*"]}' > "$T/key"; k=$(meili_search_key)
[[ "$k" == derived-value ]] && grep -q "MEILI DELETE /keys/$MEILI_SEARCH_KEY_UID" "$T/calls" || fail_ "a key with other rights: made again, as mediastack's ($k)"; pass
reset; : > "$T/key"; : > "$T/mrefuse"; k=$(meili_search_key); rc=$?
(( rc == 1 )) && [[ "$k" == *"Meilisearch refused the key [HTTP 403]"* ]] || fail_ "refused: rc 1, why: $k"; pass

# the real call: the master key reaches curl on stdin, never on a command line
o=$( source services/meilisearch/meilisearch.sh; env_set MEILI_MASTER_KEY sekrit-master
     sudo() { printf '%s\n' "$*" > "$T/argv"; cat > "$T/stdin"; printf '{"key":"k"}\n201'; }
     meili_api POST /keys '{"uid":"u"}'; echo " rc=$? code=$(meili_code)" )
[[ "$o" == '{"key":"k"} rc=0 code=201' ]] && ! grep -q sekrit "$T/argv" && [[ "$(head -n1 "$T/stdin")" == sekrit-master ]] && grep -q '"uid":"u"' "$T/stdin" \
    || fail_ "the master key on stdin only, the body after it, the code kept: $o / $(cat "$T/argv")"; pass

# the real calls in the real order, a made-up Meilisearch behind docker exec: its first key made, then kept.
# Each call runs inside $( ) and its caller reads the code after — every code read 000 when the code file
# was named inside the $( ) (the first wire on the test box, 31 Dec 2026: "did not answer [HTTP 000]")
o=$( source services/meilisearch/meilisearch.sh; env_set MEILI_MASTER_KEY sekrit-master; rm -f "$T/fk" "$T/fcalls"
     sudo() { local m=${*: -2:1} p=${*: -1} k body; IFS= read -r k; body=$(cat)
              echo "$m $p" >> "$T/fcalls"; [[ "$k" == sekrit-master ]] || { printf '{"message":"bad key"}\n403'; return 0; }
              case "$m $p" in
                  "GET /keys/$MEILI_SEARCH_KEY_UID") if [[ -s "$T/fk" ]]; then cat "$T/fk"; printf '\n200'; else printf '{"code":"api_key_not_found"}\n404'; fi ;;
                  "POST /keys") jq -c '. + {key: "made-by-meili"}' <<<"$body" > "$T/fk"; cat "$T/fk"; printf '\n201' ;;
                  *) printf '{}\n500' ;;
              esac; }
     k1=$(meili_search_key); r1=$?; k2=$(meili_search_key); r2=$?
     echo "$r1 $k1 $r2 $k2 | $(paste -sd'|' "$T/fcalls")" )
[[ "$o" == "0 made-by-meili 0 made-by-meili | GET /keys/$MEILI_SEARCH_KEY_UID|POST /keys|GET /keys/$MEILI_SEARCH_KEY_UID" ]] \
    || fail_ "the real calls: no key yet (404) makes it, the next run keeps it: $o"; pass
o=$( source services/meilisearch/meilisearch.sh; env_set MEILI_MASTER_KEY x; sudo() { cat >/dev/null; return 1; }
     m=$(meili_search_key); echo "$m rc=$?" )
[[ "$o" == "Meilisearch did not answer for its keys [HTTP 000] rc=1" ]] || fail_ "nothing answers: 000, said: $o"; pass

# ---- doctor ----
doc() { reset; jellyfin_doctor_search key; }
rm -f "$T/plugins"; echo '[]' > "$T/plugins"; doc; grep -q "DFAIL jellyfin: its search plugin is not installed" "$T/out" || fail_ "doctor: not installed: $(cat "$T/out")"; pass
active Malfunctioned; doc; grep -q "DFAIL jellyfin: its search plugin is Malfunctioned, not loaded" "$T/out" || fail_ "doctor: not loaded"; pass
active Active
echo '{"IsHealthy":false,"IsAuthenticated":false,"Error":"Connection refused","DocumentCount":null}' > "$T/stats"; doc
grep -q "DFAIL jellyfin: its search plugin does not reach Meilisearch (Connection refused)" "$T/out" || fail_ "doctor: unreachable, with its words: $(cat "$T/out")"; pass
echo '{"IsHealthy":true,"IsAuthenticated":false,"DocumentCount":null}' > "$T/stats"; doc
grep -q "DFAIL jellyfin: Meilisearch refuses its search plugin's key" "$T/out" || fail_ "doctor: its key refused"; pass
echo '{"IsHealthy":true,"IsAuthenticated":true,"DocumentCount":0,"IsIndexing":false}' > "$T/stats"; doc
grep -q "WARN jellyfin: its search index is empty" "$T/out" || fail_ "doctor: an empty index, a warning"; pass
echo '{"IsHealthy":true,"IsAuthenticated":true,"DocumentCount":4321,"IsIndexing":true}' > "$T/stats"; doc
grep -q "OK jellyfin: search through Meilisearch — 4321 items indexed, indexing now" "$T/out" || fail_ "doctor: indexed: $(cat "$T/out")"; pass
o=$( jf_needed_ids() { echo '[]'; }; ok() { echo "OK $*"; }; jellyfin_doctor_plugins_others "$(cat "$T/plugins")" )
[[ "$o" != *Meilisearch* ]] || fail_ "the search plugin is the stack's: not listed as yours: $o"; pass

# ---- after an update ----
reset; echo 50 > "$T/docs"; meilisearch_update_probe && grep -q "OK search index: 50 documents" "$T/out" || fail_ "after an update: an index with items passes"; pass
reset; echo 0 > "$T/docs"; meilisearch_update_probe && grep -q "INFO search index: empty" "$T/out" || fail_ "an empty index (an empty library): said, not a failure"; pass
reset; : > "$T/noindex"; meilisearch_update_probe; rc=$?
(( rc == 1 )) && grep -q "WARN search index GONE after the update" "$T/out" || fail_ "an index gone: the update's check fails"; pass
reset; rc=0; ( meili_api() { echo 000 > "$T/mcode"; return 1; }; meilisearch_update_probe ) || rc=$?
(( rc == 1 )) && grep -q "WARN search index unconfirmed after the update: Meilisearch did not answer (HTTP 000)" "$T/out" && ! grep -q GONE "$T/out" \
    || fail_ "Meilisearch not answering is not an index gone: $(cat "$T/out")"; pass

# ---- JellySearch retired: the migration ----
: > "$ENV_FILE"; env_set COMPOSE_PROFILES jellyfin,meilisearch,jellysearch,seerr; env_set JELLYSEARCH_INDEX_CRON "0 0 0/2 ? * * *"; env_set JELLYSEARCH_UPDATE true
printf 'services:\n  jellysearch: # held since 1\n    image: domistyle/jellysearch:x\n  sonarr: # held since 2\n    image: lscr.io/linuxserver/sonarr:4\n' > "$PINS_FILE"
reset; migrate_env_72_to_73
[[ "$(env_get COMPOSE_PROFILES)" == jellyfin,meilisearch,seerr ]] && ! grep -q '^JELLYSEARCH' "$ENV_FILE" && ! grep -q jellysearch "$PINS_FILE" && grep -q '^  sonarr:' "$PINS_FILE" \
    && grep -q "INFO New: instant search is Jellyfin's own Meilisearch plugin" "$T/out" || fail_ "the migration: out of the profiles, its settings and hold gone, others kept, said: $(env_get COMPOSE_PROFILES) / $(cat "$PINS_FILE")"; pass
: > "$ENV_FILE"; env_set COMPOSE_PROFILES jellyfin,jellysearch; printf 'services:\n  jellysearch: # held since 1\n    image: x\n' > "$PINS_FILE"; reset; migrate_env_72_to_73
[[ "$(env_get COMPOSE_PROFILES)" == jellyfin,meilisearch && ! -e "$PINS_FILE" ]] || fail_ "Meilisearch brought along where it was missing; a hold file left empty is removed: $(env_get COMPOSE_PROFILES)"; pass
reset; migrate_env_72_to_73; [[ ! -s "$T/out" && "$(env_get COMPOSE_PROFILES)" == jellyfin,meilisearch ]] || fail_ "run twice: nothing more, nothing said"; pass

# ---- an older answers file ----
printf 'ENABLE_JELLYSEARCH=\nENABLE_MEILISEARCH=yes\n' > "$T/a1"; chmod 600 "$T/a1"
o=$( ANSWERS_PROBLEMS=$T/p1; : > "$T/p1"; ANSWERS_PASS=check; answers_load "$T/a1"; cat "$T/p1"; echo "M=${ANSWER[ENABLE_MEILISEARCH]:-}" )
[[ "$o" == "M=yes" ]] || fail_ "an old answers file's blank ENABLE_JELLYSEARCH: skipped: $o"; pass
printf 'ENABLE_JELLYSEARCH=yes\n' > "$T/a2"; chmod 600 "$T/a2"
o=$( ANSWERS_PROBLEMS=$T/p2; : > "$T/p2"; ANSWERS_PASS=check; answers_load "$T/a2"; cat "$T/p2" )
[[ "$o" == *"ENABLE_JELLYSEARCH: JellySearch is retired"*"ENABLE_MEILISEARCH"* ]] || fail_ "answered: refused, naming what took its place: $o"; pass

echo "OK search: $checks checks"
