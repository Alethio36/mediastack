#!/usr/bin/env bash
# test-arr-health.sh — arr_doctor (services/_arr/arr.sh), doctor's view of each
# arr's and Prowlarr's own health list:
#   * an error entry is a doctor problem (counted), naming the app and its words
#   * a warning is a WARN, a notice is information; neither is counted
#   * an empty list is OK; an unreadable or non-list reply is a WARN, never "clear"
#   * an app not running, or without its API key yet, is skipped or warned
#   * its own "update available" (UpdateCheck) is left out: the stack updates the image
#   * a secret URL parameter an app put in its own message (an indexer test's
#     ?apikey=) is masked in every line the stack prints, the report included
#   * each app re-checks its health first, and the list is read once that is done
#     (found live Nov 2026: after a restart a list held 1 of its 3 findings)
# Sources the real entrypoint (minus its last line, main "$@"); the service
# lookups and the API are stubs answering from $T.
#
#   scripts/test-arr-health.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

arr_instances() { echo radarr sonarr; }
svc_enabled()   { [[ "$1" == prowlarr ]]; }
svc_cname()     { echo "mediastack-$1"; }
c_state()       { cat "$T/state.${1#mediastack-}" 2>/dev/null || echo running; }
arr_key()       { [[ -e "$T/nokey.$1" ]] || echo "key-$1"; }
arr_url()       { echo "http://stub/$1"; }
arr_apiver()    { echo v3; }
api() { # api METHOD URL KEY — answers $T/<app>.json; $T/<app>.down fails the call; its re-check command is logged
    local app; app=$(cut -d/ -f4 <<<"$2")
    [[ -e "$T/$app.down" ]] && { echo "connection refused"; return 1; }
    echo "$1 ${2#http://stub/}" >> "$T/calls"
    case "$1 $2" in
        "POST "*/command) echo '{"id": 7, "status": "queued"}' ;;
        "GET "*/command/7) if [[ -e "$T/$app.polled" ]]; then echo '{"id": 7, "status": "completed"}'; else : > "$T/$app.polled"; echo '{"id": 7, "status": "started"}'; fi ;;
        "GET "*/prowlarr/api/v3/indexer) cat "$T/prowlarr.indexers" 2>/dev/null || echo '[{"id": 1}]' ;;
        *) cat "$T/$app.json" ;;
    esac
}
sleep() { :; }
reset() { rm -f "$T"/*; D_FAILS=0; }
doc() { arr_doctor > "$T/out" 2>&1; }

reset
echo '[{"source":"IndexerRssCheck","type":"error","message":"No indexers available with RSS sync enabled","wikiUrl":"https://wiki.servarr.com/radarr/system#no-indexers"},
      {"source":"IndexerSearchCheck","type":"warning","message":"No indexers available with Automatic Search enabled","wikiUrl":"https://wiki.servarr.com/x"}]' > "$T/radarr.json"
echo '[{"source":"NotificationStatusCheck","type":"error","message":"Notifications unavailable due to failures: mediastack-hub","wikiUrl":""}]' > "$T/sonarr.json"
echo '[]' > "$T/prowlarr.json"
doc
(( D_FAILS == 2 )) || fail_ "each error entry is one doctor problem (got $D_FAILS): $(cat "$T/out")"; pass
grep -q 'FAIL.*radarr: No indexers available with RSS sync enabled' "$T/out" || fail_ "an error names the app and its words: $(cat "$T/out")"; pass
grep -q 'wiki.servarr.com/radarr/system#no-indexers' "$T/out" || fail_ "its fix points at the app's own help page"; pass
grep -q 'FAIL.*sonarr: Notifications unavailable due to failures' "$T/out" || fail_ "a dead connection to the hub is a problem"; pass
grep -q 'WARN.*radarr: No indexers available with Automatic Search' "$T/out" || fail_ "a warning is a WARN, not counted"; pass
grep -q 'OK.*prowlarr: its health list is clear' "$T/out" || fail_ "Prowlarr is checked too; an empty list is OK"; pass
[[ "$(grep '^[A-Z]* radarr/' "$T/calls" | paste -sd'|' -)" == "POST radarr/api/v3/command|GET radarr/api/v3/command/7|GET radarr/api/v3/command/7|GET radarr/api/v3/health" ]] \
    || fail_ "radarr re-checks first, its list is read once the re-check completed: $(grep radarr/ "$T/calls" | paste -sd'|' -)"; pass

reset; echo '[]' > "$T/sonarr.json"; echo '[]' > "$T/prowlarr.json"; : > "$T/radarr.down"
doc
(( D_FAILS == 0 )) && grep -q 'WARN.*radarr: its health list is unreadable: connection refused' "$T/out" \
    || fail_ "an unreachable app is a WARN with the evidence: $(cat "$T/out")"; pass
reset; echo '{"message":"Unauthorized"}' > "$T/radarr.json"; echo '[]' > "$T/sonarr.json"; echo '[]' > "$T/prowlarr.json"
doc
grep -q 'WARN.*radarr: its health list is not a list' "$T/out" && ! grep -q 'radarr: its health list is clear' "$T/out" \
    || fail_ "a reply that is not a list is never read as clear: $(cat "$T/out")"; pass

# Prowlarr with no indexers at all (a fresh install): one line, not each app's "no indexers" (the checklist, Dec 2026: 6 FAILs, 5 WARNs)
reset
echo '[{"source":"IndexerRssCheck","type":"error","message":"No indexers available with RSS sync enabled","wikiUrl":"x"},
      {"source":"IndexerSearchCheck","type":"warning","message":"No indexers available with Automatic Search enabled","wikiUrl":"x"}]' > "$T/radarr.json"
echo '[{"source":"NotificationStatusCheck","type":"error","message":"Notifications unavailable due to failures: mediastack-hub","wikiUrl":""}]' > "$T/sonarr.json"
echo '[{"source":"IndexerCheck","type":"error","message":"No indexers enabled, Prowlarr will not return search results","wikiUrl":"x"}]' > "$T/prowlarr.json"
echo '[]' > "$T/prowlarr.indexers"
doc
(( D_FAILS == 1 )) && [[ "$(grep -c 'no indexers yet' "$T/out")" == 1 ]] && grep -q '^WARN no indexers yet: nothing can be searched or grabbed — add them in Prowlarr' "$T/out" \
    && ! grep -qi 'No indexers available\|No indexers enabled' "$T/out" && grep -q 'OK.*radarr: its health list is clear' "$T/out" && grep -q 'FAIL.*sonarr: Notifications unavailable' "$T/out" \
    || fail_ "no indexers in Prowlarr: one WARN, each app's indexer checks left out, anything else still said (fails=$D_FAILS): $(cat "$T/out")"; pass
echo '[{"id": 1}]' > "$T/prowlarr.indexers"; D_FAILS=0; doc
(( D_FAILS == 3 )) && ! grep -q 'no indexers yet' "$T/out" || fail_ "Prowlarr has some: each app's own indexer checks said as they are (fails=$D_FAILS): $(cat "$T/out")"; pass

# every indexer in Prowlarr failing: one line naming them, each app's indexer checks left out (the unplug test, 30 Dec 2026: 16 lines, one indexer)
reset
ALLDOWN='{"source":"IndexerLongTermStatusCheck","type":"error","message":"All indexers are unavailable due to failures for more than 6 hours","wikiUrl":"x"}'
echo "[$ALLDOWN,
      {\"source\":\"IndexerRssCheck\",\"type\":\"warning\",\"message\":\"All rss-capable indexers are temporarily unavailable due to recent indexer errors\",\"wikiUrl\":\"x\"},
      {\"source\":\"IndexerSearchCheck\",\"type\":\"warning\",\"message\":\"All search-capable indexers are temporarily unavailable due to recent indexer errors\",\"wikiUrl\":\"x\"}]" > "$T/radarr.json"
echo "[$ALLDOWN, {\"source\":\"NotificationStatusCheck\",\"type\":\"error\",\"message\":\"Notifications unavailable due to failures: mediastack-hub\",\"wikiUrl\":\"\"}]" > "$T/sonarr.json"
echo "[${ALLDOWN/IndexerLongTermStatusCheck/IndexerStatusCheck}]" > "$T/prowlarr.json"
echo '[{"id": 1, "name": "Internet Archive", "enable": true}, {"id": 2, "name": "Old One", "enable": false}]' > "$T/prowlarr.indexers"
doc
(( D_FAILS == 2 )) && [[ "$(grep -c 'every indexer in Prowlarr is failing (Internet Archive): nothing can be searched or grabbed' "$T/out")" == 1 ]] \
    && ! grep -q 'All indexers are unavailable\|temporarily unavailable' "$T/out" && grep -q 'OK.*radarr: its health list is clear' "$T/out" \
    && grep -q 'FAIL.*sonarr: Notifications unavailable' "$T/out" && grep -q 'OK.*prowlarr: its health list is clear' "$T/out" \
    || fail_ "every indexer down: one problem naming the enabled ones, the apps' indexer lines left out, the rest still said (fails=$D_FAILS): $(cat "$T/out")"; pass
D_FAILS=0; DOCTOR_OFFLINE=1 doc
(( D_FAILS == 1 )) && grep -q "WARN every indexer in Prowlarr is failing (Internet Archive) — this box reaches no internet (above), which explains it" "$T/out" \
    || fail_ "every indexer down with the box offline: explained by it, a warning, not a problem of its own (fails=$D_FAILS): $(cat "$T/out")"; pass
echo '[{"source":"IndexerStatusCheck","type":"warning","message":"Indexers unavailable due to failures: Internet Archive","wikiUrl":"x"}]' > "$T/prowlarr.json"; D_FAILS=0; doc
! grep -q 'every indexer in Prowlarr' "$T/out" && grep -q 'WARN.*prowlarr: Indexers unavailable due to failures: Internet Archive' "$T/out" && (( D_FAILS == 3 )) \
    || fail_ "only some failing: each app says its own, as before (fails=$D_FAILS): $(cat "$T/out")"; pass

# its own "update available" is not the stack's: the image is updated by update (a WARN on every fresh install, Dec 2026)
reset; echo '[]' > "$T/sonarr.json"; echo '[]' > "$T/prowlarr.json"
echo '[{"source":"UpdateCheck","type":"warning","message":"New update is available","wikiUrl":"x"}]' > "$T/radarr.json"
doc
! grep -q 'New update is available' "$T/out" && grep -q 'OK.*radarr: its health list is clear' "$T/out" \
    || fail_ "UpdateCheck left out; nothing else there: clear: $(cat "$T/out")"; pass

reset; echo exited > "$T/state.radarr"; : > "$T/nokey.sonarr"; echo '[]' > "$T/prowlarr.json"
doc
! grep -q 'radarr' "$T/out" || fail_ "an app not running is skipped: $(cat "$T/out")"; pass
grep -q 'WARN.*sonarr: no API key yet' "$T/out" || fail_ "an app without its key yet says so"; pass

# ---- a secret in an app's own words never printed (an indexer re-test printed Prowlarr's API key, the test box, Dec 2026) ----
RES='[{"id":3,"isValid":false,"validationFailures":[{"errorMessage":"Unable to connect to indexer: HTTP request failed: [429:TooManyRequests] [GET] at [http://gluetun:9696/1/api?t=tvsearch&cat=5000&extended=1&apikey=c0ffee0123456789&offset=0&limit=100]. Check the log"}]}]'
api() { echo '[{"id":3,"name":"Internet Archive (Prowlarr)"}]'; }
out=$(indexer_test_report sonarr http://stub/sonarr/api/v3 key "$RES" 2>&1) || true
[[ "$out" == *"sonarr: indexers still failing after the start: Internet Archive (Prowlarr) (Unable to connect"*"&apikey=***&offset=0"* && "$out" != *c0ffee0123456789* ]] \
    || fail_ "the indexer re-test names what failed, its key masked: $out"; pass
for f in info ok warn fail; do
    out=$("$f" "x at [http://h:9696/api?apikey=s3cr3t&token=t0k&q=1] and ?api_key=k3y" 2>&1)
    [[ "$out" == *"?apikey=***&token=***&q=1]"*"?api_key=***" && "$out" != *s3cr3t* && "$out" != *t0k* && "$out" != *k3y* ]] || fail_ "$f masks a secret URL parameter: $out"; pass
done
out=$( (die "refused at http://h/x?password=hunter2") 2>&1 ) || true
[[ "$out" == *"?password=***"* && "$out" != *hunter2* ]] || fail_ "die masks it too: $out"; pass
[[ "$(ok 'nothing secret: a=1 key name in prose' 2>&1)" == *"nothing secret: a=1 key name in prose" ]] || fail_ "a line without one is unchanged"; pass

echo "test-arr-health: $checks checks passed"
