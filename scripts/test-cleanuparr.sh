#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-cleanuparr.sh — Cleanuparr's sign-in through the portal
# (services/cleanuparr/cleanuparr.sh, docs/design-logins.md):
#   * cup_oidc: our settings written with the secret, read back, never
#     exclusive; a rotated secret noticed by its digest; another provider's
#     never touched; proven by its button leading to the portal
#   * cup_oidc_off (no portal, or disable authentik): our button and exclusive
#     mode off, the masked secret sent back as it came; another's untouched
#   * cleanuparr_gate_login: needs its API key
#   * ak_signin_rule: its sign-in admits whoever its card does
#   * cup_malware_blocker: on once with mediastack's allow-lists (copied into
#     its config folder first), the rest of its settings sent back; on
#     already, or set once, untouched; refused, a failure; the lists only
#     extensions, no archive or program on them; LazyLibrarian's books list
#     with the rest at the first set-up, or on its own once (cup_malware_books)
#   * cup_lazylibrarian: connected under its name, version 1; disable
#     lazylibrarian takes its connection out
#   * the blueprint, authentik's compose and secrets, wire's order
# Sources the real entrypoint (minus its last line, main "$@"); Cleanuparr's
# and authentik's APIs are stubs.
#
#   scripts/test-cleanuparr.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

lib=$(mktemp .test-cleanuparr.XXXXXX)
T=$(mktemp -d)
trap 'rm -rf "$lib" "$T"' EXIT
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

ENV_FILE=$T/.env
AK=yes
svc_enabled()   { [[ $1 == cleanuparr ]]; }
signin_is()     { [[ $1 == authentik && $AK == yes ]]; }
svc_subdomain() { echo portal; }
svc_url()       { echo "https://cleanup.media.example.com"; }
state_get() { cat "$T/state-$1" 2>/dev/null || true; }; state_set() { printf '%s\n' "$2" > "$T/state-$1"; }
info() { echo ":: $*"; }; ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; wfail() { WIRE_FAILS=$((WIRE_FAILS + 1)); echo "FAIL $*"; }
MASK='••••••••'
ISSUER=https://portal.media.example.com/application/o/mediastack-signin-cleanuparr/

# Cleanuparr's OIDC settings in $T/oidc (its secret shown masked); KEEP=no: it answers 200 and keeps nothing; START: its button's answer
KEEP=yes START=ok CODE=200
cup_code() { echo "$CODE"; }
cup_api() {
    echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /account/oidc") CODE=200; cat "$T/oidc" ;;
        "PUT /account/oidc") CODE=200; echo "$4" > "$T/put"
            [[ $KEEP == yes ]] && jq -c --arg m "$MASK" '.clientSecret = $m' <<<"$4" > "$T/oidc"
            echo '{"message":"OIDC configuration updated"}' ;;
        "POST /auth/oidc/start")
            if [[ $START == ok ]]; then CODE=200; echo '{"authorizationUrl":"https://portal.media.example.com/application/o/authorize/?client_id=mediastack-cleanuparr"}'
            else CODE=503; echo '{"title":"OIDC provider unreachable"}'; return 1; fi ;;
        *) CODE=404; return 1 ;;
    esac
}
fresh() { jq -cn '{enabled:false, issuerUrl:"", clientId:"", clientSecret:"", scopes:"openid profile email", authorizedSubject:"", providerName:"OIDC", redirectUrl:"", exclusiveMode:false}' > "$T/oidc"; }
run() { # run [VAR=value...] -> "fails=N" ($T/out: its output, $T/calls: Cleanuparr's)
    ( WIRE_FAILS=0; rm -f "$T/calls" "$T/put"; for a in "$@"; do export "${a?}"; done
      cup_oidc "X-Api-Key: K" > "$T/out" 2>&1; echo "fails=$WIRE_FAILS" )
}
printf 'STACK_DOMAIN=media.example.com\nPORTAL_TITLE=Home\nAUTHENTIK_CLEANUPARR_CLIENT_SECRET=CSEC\n' > "$ENV_FILE"

# ---- cup_oidc: the portal's button ----
fresh; rm -f "$T"/state-*
[[ "$(run)" == fails=0 ]] || fail_ "fresh: no failure: $(cat "$T/out")"; pass
[[ "$(jq -c '[.enabled, .issuerUrl, .clientId, .clientSecret, .scopes, .providerName, .redirectUrl, .exclusiveMode]' "$T/put")" \
    == "[true,\"$ISSUER\",\"mediastack-cleanuparr\",\"CSEC\",\"openid profile email\",\"Home\",\"https://cleanup.media.example.com\",false]" ]] \
    || fail_ "written: its own issuer, our client and secret, the portal's name, its https address, never exclusive: $(cat "$T/put")"; pass
grep -q 'OK cleanuparr: sign-in through the portal set up' "$T/out" && [[ "$(tail -1 "$T/calls")" == "POST /auth/oidc/start" ]] \
    || fail_ "set up, then proven by its button: $(cat "$T/out") $(cat "$T/calls")"; pass
[[ "$(run)" == fails=0 ]] && [[ ! -f "$T/put" ]] && grep -q 'OK cleanuparr: sign-in through the portal$' "$T/out" \
    || fail_ "already right: nothing written: $(cat "$T/out")"; pass
sed -i 's/=CSEC$/=ROTATED/' "$ENV_FILE"
[[ "$(run)" == fails=0 ]] && [[ "$(jq -r '.clientSecret' "$T/put" 2>/dev/null)" == ROTATED ]] \
    || fail_ "a rotated secret (read back masked) is noticed by its digest and written: $(cat "$T/out")"; pass
[[ "$(run WIRE_DRY=1)" == fails=0 ]] && [[ ! -f "$T/put" ]] || fail_ "dry run, nothing to do: nothing written"; pass
fresh; rm -f "$T"/state-*
[[ "$(run WIRE_DRY=1)" == fails=0 ]] && [[ ! -f "$T/put" ]] && grep -q 'would: cleanuparr: sign in through the portal' "$T/out" \
    || fail_ "dry run, fresh: said, not written: $(cat "$T/out")"; pass
fresh
[[ "$(run KEEP=no)" == fails=1 ]] && grep -q 'did not keep its sign-in settings' "$T/out" && [[ ! -s "$T/state-CLEANUPARR_OIDC_SECRET" ]] \
    || fail_ "answered 200 but kept nothing: a failure, its secret not marked applied: $(cat "$T/out")"; pass
fresh
[[ "$(run START=no)" == fails=1 ]] && grep -q 'does not lead to the portal' "$T/out" && grep -q "${ISSUER}.well-known/openid-configuration" "$T/out" \
    || fail_ "its button cannot reach the portal: a failure naming what it reads: $(cat "$T/out")"; pass
jq -c '.enabled = true | .clientId = "my-keycloak" | .providerName = "Keycloak" | .issuerUrl = "https://kc.example.com/"' "$T/oidc" > "$T/o2"; mv "$T/o2" "$T/oidc"
[[ "$(run)" == fails=0 ]] && [[ ! -f "$T/put" ]] && grep -q 'a provider you set up (Keycloak) — untouched' "$T/out" \
    && ! grep -q 'oidc/start' "$T/calls" || fail_ "another provider: untouched: $(cat "$T/out")"; pass

# ---- cup_oidc_off: no portal, or disable authentik ----
ours_on() { jq -cn --arg i "$ISSUER" --arg m "$MASK" --argjson x "${1:-false}" '{enabled:true, issuerUrl:$i, clientId:"mediastack-cleanuparr", clientSecret:$m, scopes:"openid profile email", authorizedSubject:"", providerName:"Home", redirectUrl:"https://cleanup.media.example.com", exclusiveMode:$x}' > "$T/oidc"; }
ours_on
[[ "$(run AK=no)" == fails=0 ]] && [[ "$(jq -c '[.enabled, .exclusiveMode, .clientId, .clientSecret, .issuerUrl]' "$T/put")" == "[false,false,\"mediastack-cleanuparr\",\"$MASK\",\"$ISSUER\"]" ]] \
    && grep -q 'OK cleanuparr: no portal button' "$T/out" && ! grep -q 'oidc/start' "$T/calls" \
    || fail_ "no portal: off, the rest (the masked secret too) sent back as it came: $(cat "$T/out") $(cat "$T/put" 2>/dev/null)"; pass
ours_on
[[ "$(run GATE_UNTRUSTED=1)" == fails=0 ]] && [[ "$(jq -r '.enabled' "$T/put")" == false ]] || fail_ "disable authentik (portal still up): off"; pass
ours_on true
[[ "$(run AK=no)" == fails=0 ]] && [[ "$(jq -c '[.enabled, .exclusiveMode]' "$T/put")" == "[false,false]" ]] || fail_ "exclusive mode goes with it (no portal: nobody could sign in)"; pass
ours_on; jq -c '.enabled = false' "$T/oidc" > "$T/o2"; mv "$T/o2" "$T/oidc"
[[ "$(run AK=no)" == fails=0 ]] && [[ ! -f "$T/put" ]] && [[ ! -s "$T/out" ]] || fail_ "ours, already off: nothing written, nothing said: $(cat "$T/out")"; pass
jq -c '.clientId = "my-keycloak"' "$T/oidc" > "$T/o2"; jq -c '.enabled = true' "$T/o2" > "$T/oidc"
[[ "$(run AK=no)" == fails=0 ]] && [[ ! -f "$T/put" ]] || fail_ "another provider's, no portal: untouched"; pass
ours_on
[[ "$(run AK=no KEEP=no)" == fails=1 ]] && grep -q 'still shows its portal button' "$T/out" || fail_ "off not kept: a failure: $(cat "$T/out")"; pass

# ---- cup_status_off: its update check (cleanuparr-status.pages.dev, every 10 minutes) off once ----
sco() { # sco ON [DONE] -> "fails=N|its PUT's statusCheckEnabled|state"
    ( WIRE_FAILS=0; rm -f "$T/put" "$T/state-CUP_STATUS_OFF"; [[ -z "${2:-}" ]] || echo 1 > "$T/state-CUP_STATUS_OFF"
      echo "{\"statusCheckEnabled\":$1,\"dryRun\":false,\"log\":{\"level\":\"Information\"}}" > "$T/general"
      cup_api() { case "$1 $2" in
          "GET /configuration/general") CODE=200; cat "$T/general" ;;
          "PUT /configuration/general") CODE=200; echo "$4" > "$T/put"; echo "$4" > "$T/general"; echo '{}' ;;
          *) CODE=404; return 1 ;; esac; }
      cup_status_off "X-Api-Key: K" > "$T/out" 2>&1
      echo "fails=$WIRE_FAILS|$(jq -c '[.statusCheckEnabled, .log.level]' "$T/put" 2>/dev/null || echo none)|$(cat "$T/state-CUP_STATUS_OFF" 2>/dev/null || echo -)" )
}
[[ "$(sco true)" == 'fails=0|[false,"Information"]|1' ]] || fail_ "its update check on: off, the rest of its settings sent back as they were, remembered: $(sco true)"; pass
[[ "$(sco true 1)" == 'fails=0|none|1' ]] || fail_ "turned back on in its UI after ours: untouched: $(sco true 1)"; pass
[[ "$(sco false)" == 'fails=0|none|1' ]] || fail_ "already off: no write, remembered: $(sco false)"; pass
grep -q 'cup_status_off "\$KH"' <(awk '/^wire_cleanuparr\(\)/,/^}/' services/cleanuparr/cleanuparr.sh) || fail_ "wire cleanuparr stops its update check"; pass

# ---- cup_malware_blocker: on once, our allow-lists in its config folder first ----
mb() { # mb ON [DONE] [REFUSE] -> "fails=N|its PUT|state|lists"
    ( WIRE_FAILS=0; rm -f "$T/put" "$T/state-CUP_MALWARE_SET" "$T/sudo"; [[ -z "${2:-}" ]] || echo 1 > "$T/state-CUP_MALWARE_SET"
      printf 'CONFIG_ROOT=%s\nCLEANUPARR_UID=13007\nMEDIA_GROUP_GID=13000\n' "$T/cfg" > "$ENV_FILE"
      echo "{\"enabled\":$1,\"cronExpression\":\"0/5 * * * * ?\",\"deleteIfAnyFileBlocked\":true,\"sonarr\":{\"enabled\":false,\"blocklistType\":\"Blacklist\",\"blocklistPath\":null},\"radarr\":{\"enabled\":false,\"blocklistType\":\"Blacklist\",\"blocklistPath\":null},\"lidarr\":{\"enabled\":false,\"blocklistType\":\"Blacklist\",\"blocklistPath\":null},\"ignoredDownloads\":[\"keep\"]}" > "$T/mb"
      sudo() { echo "$*" >> "$T/sudo"; case "$1" in cmp) return 1 ;; *) return 0 ;; esac; }
      cup_api() { case "$1 $2" in
          "GET /configuration/malware_blocker") CODE=200; cat "$T/mb" ;;
          "PUT /configuration/malware_blocker") [[ -z "$REFUSE" ]] || { CODE=400; echo '{"error":"Sonarr blocklist does not exist"}'; return 1; }
              CODE=200; echo "$4" > "$T/put"; echo "$4" > "$T/mb"; echo '{}' ;;
          *) CODE=404; return 1 ;; esac; }
      REFUSE=${3:-}
      cup_malware_blocker "X-Api-Key: K" > "$T/out" 2>&1
      echo "fails=$WIRE_FAILS|$(jq -c '[.enabled, .deleteIfAnyFileBlocked, .sonarr.blocklistType, .sonarr.blocklistPath, .radarr.blocklistPath, .lidarr.blocklistPath, .cronExpression, .ignoredDownloads[0]]' "$T/put" 2>/dev/null || echo none)|$(cat "$T/state-CUP_MALWARE_SET" 2>/dev/null || echo -)|$(grep -c '^install -m 644 -o 13007 -g 13000 ' "$T/sudo" 2>/dev/null || echo 0)" )
}
V=/config/mediastack-blocklists/video A=/config/mediastack-blocklists/audio
[[ "$(mb false)" == "fails=0|[true,false,\"Whitelist\",\"$V\",\"$V\",\"$A\",\"0/5 * * * * ?\",\"keep\"]|1|3" ]] \
    || fail_ "off: on with our allow-lists (copied first, its user's), delete-if-any off, the rest sent back as it was, remembered: $(mb false)"; pass
[[ "$(mb false 1)" == "fails=0|none|1|3" ]] || fail_ "set up once: turned off in its UI after ours, untouched (the lists still kept current): $(mb false 1)"; pass
[[ "$(mb true)" == "fails=0|none|1|3" ]] || fail_ "already on (yours): untouched, remembered: $(mb true)"; pass
[[ "$(mb false '' 1)" == "fails=1|none|-|3" ]] && grep -q 'refused its malware blocker .*: {"error":"Sonarr blocklist does not exist"}' "$T/out" \
    || fail_ "refused: a failure with its reason, nothing remembered: $(mb false '' 1) $(cat "$T/out")"; pass
grep -q 'cup_malware_blocker "\$KH"' <(awk '/^wire_cleanuparr\(\)/,/^}/' services/cleanuparr/cleanuparr.sh) || fail_ "wire cleanuparr sets up its malware blocker"; pass
# the lists: one pattern a line (Cleanuparr has no comments), every one an extension; no archive, no program
for f in services/cleanuparr/blocklists/*; do
    ! grep -vqE '^\*\.[a-z0-9]+$' "$f" || fail_ "$f: only *.ext lines"; pass
    ! grep -qiE '^\*\.(zip|rar|7z|exe|lnk|scr|bat|cmd|msi|iso|img|bin)$' "$f" || fail_ "$f: no archive, disc image or program"; pass
done
grep -qx '\*\.mkv' services/cleanuparr/blocklists/video && grep -qx '\*\.srt' services/cleanuparr/blocklists/video && grep -qx '\*\.flac' services/cleanuparr/blocklists/audio || fail_ "video with subtitles, audio"; pass
grep -qx '\*\.epub' services/cleanuparr/blocklists/books && grep -qx '\*\.m4b' services/cleanuparr/blocklists/books && grep -qx '\*\.cbz' services/cleanuparr/blocklists/books || fail_ "books: ebooks, audiobooks, comics"; pass
# LazyLibrarian enabled at the blocker's first set-up: its list with the rest, remembered
o=$( svc_enabled() { [[ $1 == cleanuparr || $1 == lazylibrarian ]]; }; mb false; jq -c '.lazyLibrarian' "$T/put"; cat "$T/state-CUP_MALWARE_BOOKS_SET" 2>/dev/null || echo - )
[[ "$o" == *'|1|3'*$'\n''{"enabled":true,"blocklistType":"Whitelist","blocklistPath":"/config/mediastack-blocklists/books"}'$'\n''1' ]] \
    || fail_ "LazyLibrarian on at the first set-up: books with the rest, remembered: $o"; pass

# ---- cup_malware_books: a blocker set up before LazyLibrarian was (this patch on a running stack) ----
mbb() { # mbb ON LLON [DONE] -> "fails=N|its PUT's lazyLibrarian|state"
    ( WIRE_FAILS=0; rm -f "$T/put" "$T/state-CUP_MALWARE_BOOKS_SET"; echo 1 > "$T/state-CUP_MALWARE_SET"; [[ -z "${3:-}" ]] || echo 1 > "$T/state-CUP_MALWARE_BOOKS_SET"
      svc_enabled() { [[ $1 == cleanuparr || $1 == lazylibrarian ]]; }
      echo "{\"enabled\":$1,\"sonarr\":{\"enabled\":true,\"blocklistType\":\"Whitelist\",\"blocklistPath\":\"/config/mediastack-blocklists/video\"},\"lazyLibrarian\":{\"enabled\":$2,\"blocklistType\":\"Blacklist\",\"blocklistPath\":null}}" > "$T/mb"
      cup_api() { case "$1 $2" in
          "GET /configuration/malware_blocker") CODE=200; cat "$T/mb" ;;
          "PUT /configuration/malware_blocker") CODE=200; echo "$4" > "$T/put"; echo "$4" > "$T/mb"; echo '{}' ;;
          *) CODE=404; return 1 ;; esac; }
      cup_malware_books "X-Api-Key: K" > "$T/out" 2>&1
      echo "fails=$WIRE_FAILS|$(jq -c '[.lazyLibrarian.enabled, .lazyLibrarian.blocklistType, .lazyLibrarian.blocklistPath, .sonarr.blocklistPath]' "$T/put" 2>/dev/null || echo none)|$(cat "$T/state-CUP_MALWARE_BOOKS_SET" 2>/dev/null || echo -)" )
}
[[ "$(mbb true false)" == 'fails=0|[true,"Whitelist","/config/mediastack-blocklists/books","/config/mediastack-blocklists/video"]|1' ]] \
    || fail_ "blocker on, LazyLibrarian's list off: books set, the rest sent back as it was, remembered: $(mbb true false)"; pass
[[ "$(mbb true false 1)" == 'fails=0|none|1' ]] || fail_ "set once: turned off in its UI after ours, untouched: $(mbb true false 1)"; pass
[[ "$(mbb true true)" == 'fails=0|none|1' ]] || fail_ "already on (yours): untouched, remembered: $(mbb true true)"; pass
[[ "$(mbb false false)" == 'fails=0|none|-' ]] && grep -q 'blocker is off' "$T/out" || fail_ "the blocker turned off in its UI: LazyLibrarian's list not set, said: $(mbb false false)"; pass
o=$( svc_enabled() { [[ $1 == cleanuparr ]]; }; rm -f "$T/state-CUP_MALWARE_BOOKS_SET"; cup_api() { echo "$1 $2" >> "$T/llcalls"; return 1; }; cup_malware_books K; echo "fails=${WIRE_FAILS:-0}"; cat "$T/llcalls" 2>/dev/null || true )
[[ "$o" == "fails=0" ]] || fail_ "LazyLibrarian not enabled: nothing asked: $o"; pass

# ---- cup_lazylibrarian: connected as an arr is, under its name ----
cll() { # cll INSTANCES-JSON -> "fails=N|its POST"
    ( WIRE_FAILS=0; rm -f "$T/post"; svc_enabled() { [[ $1 == cleanuparr || $1 == lazylibrarian ]]; }
      ll_key() { echo LLKEY; }; svc_addr() { echo "gluetun:5299"; }; INST=$1
      cup_api() { case "$1 $2" in
          "GET /configuration/lazylibrarian") CODE=200; echo "{\"instances\":$INST}" ;;
          "POST /configuration/lazylibrarian/instances") CODE=201; echo "$4" > "$T/post"; echo '{}' ;;
          "POST /configuration/lazylibrarian/instances/test") CODE=200; echo '{}' ;;
          *) CODE=404; return 1 ;; esac; }
      cup_lazylibrarian "X-Api-Key: K" > "$T/out" 2>&1
      echo "fails=$WIRE_FAILS|$(cat "$T/post" 2>/dev/null || echo none)" )
}
[[ "$(cll '[]')" == 'fails=0|{"enabled":true,"name":"lazylibrarian","url":"http://gluetun:5299","apiKey":"LLKEY","version":1}' ]] \
    || fail_ "not connected: connected by name, at its address, its key, version 1 (Cleanuparr's 'latest'): $(cll '[]')"; pass
[[ "$(cll '[{"id":"i1","name":"lazylibrarian","url":"http://gluetun:5299/","apiKey":"'"$MASK"'","version":1}]')" == 'fails=0|none' ]] && grep -q 'already connected' "$T/out" \
    || fail_ "connected: untouched, its key tested: $(cat "$T/out")"; pass
grep -q 'cup_lazylibrarian "\$KH"' <(awk '/^wire_cleanuparr\(\)/,/^}/' services/cleanuparr/cleanuparr.sh) \
    && grep -q 'cup_malware_books "\$KH"' <(awk '/^wire_cleanuparr\(\)/,/^}/' services/cleanuparr/cleanuparr.sh) \
    || fail_ "wire cleanuparr connects LazyLibrarian and sets its list"; pass
# disable lazylibrarian: its connection is what Cleanuparr holds for it (lib/unwire.sh)
o=$( ENV_FILE=$T/env-links; printf 'CLEANUPARR_API_KEY=K\n' > "$ENV_FILE"; cup_api() { CODE=200; echo '{"instances":[{"id":"i1","name":"lazylibrarian"},{"id":"i2","name":"other"}]}'; }; cleanuparr_links lazylibrarian )
[[ "$o" == '{"kind":"lazylibrarian","entry":{"id":"i1","name":"lazylibrarian"}}' ]] || fail_ "disable lazylibrarian: its connection taken out (saved): $o"; pass

# its log's level, not the word: a failure with its stack trace counts once (found live 2 Dec 2026: 5544 lines, 1340 failures)
re=$(sed -n "s/^      mediastack.errors: '\(.*\)'$/\1/p" services/cleanuparr/compose.yml)
sample='[2026-12-01 23:55:15.037 ERR]  [MalwareBlocker]        [Radarr] Error creating download service for qbittorrent
   at System.Net.Sockets.Socket.AwaitableSocketAsyncEventArgs.ThrowException(SocketError error, CancellationToken cancellationToken)
[2026-12-01 23:55:16.001 WRN] Arr instance e1 (radarr) is unhealthy: Error: Connection refused (gluetun:7878)
[2026-12-01 23:55:17.001 INF] [QueueCleaner] no error here
[2026-12-01 23:55:18.001 FTL] fatal'
[[ -n "$re" && "$(grep -ciE -- "$re" <<<"$sample")" == 2 ]] || fail_ "cleanuparr's errors: its ERR and FTL lines, not stack lines or the word: ${re:-none} counted $(grep -ciE -- "$re" <<<"$sample")"; pass

# ---- cleanuparr_gate_login ----
o=$( WIRE_FAILS=0; GATE_UNTRUSTED=1 cleanuparr_gate_login 2>&1; echo "fails=$WIRE_FAILS" )
[[ "$o" == *"no API key in .env"*"fails=1" ]] || fail_ "no API key: a failure, nothing guessed: $o"; pass
o=$( WIRE_FAILS=0; printf 'CLEANUPARR_API_KEY=K\n' >> "$ENV_FILE"; ours_on; http_ready() { :; }; cup_url() { echo http://x; }
     GATE_UNTRUSTED=1 cleanuparr_gate_login 2>&1; echo "fails=$WIRE_FAILS" )
[[ "$o" == *"OK cleanuparr: no portal button"*"fails=0" ]] || fail_ "disable authentik: its button goes: $o"; pass

# ---- ak_signin_rule: its sign-in admits whoever its card does ----
sr() { # sr ALL TIER -> the binding calls
    ( TIER=$2; svc_tier() { echo "$TIER"; }; ak_app_group() { APP_GROUP=G-app; }
      ak_rule_bind() { echo "BIND $*"; }; ak_card_unbind() { echo "UNBIND $*"; }
      ak_signin_rule "$1" cleanuparr G-adm G-mu )
}
WITH='{"results":[{"slug":"mediastack-app-cleanuparr"},{"slug":"mediastack-signin-cleanuparr"}]}'
[[ -z "$(sr '{"results":[{"slug":"mediastack-app-cleanuparr"}]}' admin)" ]] || fail_ "no sign-in application: nothing"; pass
[[ "$(sr "$WITH" admin)" == $'BIND mediastack-signin-cleanuparr cleanuparr\'s sign-in G-adm G-app\nUNBIND mediastack-signin-cleanuparr G-mu cleanuparr\'s sign-in' ]] \
    || fail_ "admin tier: admin and its own group; the household's binding goes: $(sr "$WITH" admin)"; pass
[[ "$(sr "$WITH" frontend)" == "BIND mediastack-signin-cleanuparr cleanuparr's sign-in G-adm G-mu G-app" ]] \
    || fail_ "household tier: the household too: $(sr "$WITH" frontend)"; pass
grep -q 'for s in $(authentik_gate_apps); do ak_signin_rule "$all" "$s" "$adm" "$mu"; done' services/authentik/authentik.sh \
    || fail_ "wire authentik mirrors every gated tool's sign-in rule"; pass

# ---- the blueprint, authentik's compose and secrets, wire's order ----
bp=services/authentik/blueprints/mediastack-portal.yaml
awk '/id: provider-oidc-cleanuparr/,/^  - model: authentik_core.application/' "$bp" > "$T/prov"
grep -qx '      client_id: mediastack-cleanuparr' "$T/prov" && grep -qF 'client_secret: !Env [MEDIASTACK_CLEANUPARR_CLIENT_SECRET, ""]' "$T/prov" \
    && grep -qF 'url: !Format ["%s/api/auth/oidc/callback", !Env [MEDIASTACK_CLEANUPARR_URL, ""]]' "$T/prov" \
    && grep -qx '      grant_types: \[authorization_code\]' "$T/prov" \
    || fail_ "blueprint: its provider — our client, its secret, its one callback, strict"; pass
awk '/id: app-signin-cleanuparr/,/order: 0/' "$bp" > "$T/app"
grep -qx '      slug: mediastack-signin-cleanuparr' "$T/app" && grep -qx '      meta_launch_url: blank://blank' "$T/app" \
    && grep -qx '      provider: !KeyOf provider-oidc-cleanuparr' "$T/app" && grep -qx '      group: !KeyOf group-admin' "$T/app" \
    || fail_ "blueprint: its sign-in application — on no dashboard, admin bound: $(cat "$T/app")"; pass
grep -qF 'MEDIASTACK_CLEANUPARR_URL: https://${CLEANUPARR_HOST:-cleanup}.${STACK_DOMAIN:-unset.invalid}' services/authentik/compose.yml \
    && grep -qF 'MEDIASTACK_CLEANUPARR_CLIENT_SECRET: ${AUTHENTIK_CLEANUPARR_CLIENT_SECRET}' services/authentik/compose.yml \
    || fail_ "authentik's compose: its address and secret for the blueprint"; pass
grep -q 'AUTHENTIK_KAVITA_CLIENT_SECRET AUTHENTIK_CLEANUPARR_CLIENT_SECRET; do' services/authentik/authentik.sh \
    && grep -q 'AUTHENTIK_CLEANUPARR_CLIENT_SECRET:48' services/authentik/rotate.sh \
    || fail_ "its secret generated like the others, and rotated with authentik's settings"; pass
[[ " ${WIRE_ROLES[*]} " == *" authentik cleanuparr "* ]] || fail_ "wire: authentik before cleanuparr (its button is proven against the portal's setup)"; pass
[[ "$(awk '/^wire_cleanuparr\(\)/,/^}/' services/cleanuparr/cleanuparr.sh | grep -c 'cup_oidc "\$KH"')" == 1 ]] || fail_ "wire cleanuparr sets its sign-in"; pass

echo "OK cleanuparr: $checks checks"
