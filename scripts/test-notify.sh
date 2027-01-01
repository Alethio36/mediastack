#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-notify.sh — the notification hub's routing and the `notify` verb.
#   * every Seerr event goes to exactly one stream, and the agent's types are
#     the sum of their bits; the payload tags each event with its own name
#   * the configuration: a line is mediastack's only when its tags are one
#     stream plus event names — `set`/`clear`/re-tagging touch those lines and
#     never yours (your own tags, two streams on a line, untagged URLs)
#   * URLs are shown without their secrets
#   * a send's outcome is judged by the hub's answer (a 204/424 is not
#     "delivered") and recorded per stream; `send` checks its arguments
#   * an arr's hub entry carries mediastack's tag (ops) and the app's own key
#     (mediastack-<app>): --verify names a stale one, wire re-tags it and
#     changes nothing else; the app's copy of the configuration (its name in
#     each card's footer) is stored before any entry posts under its key; mediastack's own writes
#     to it skip the app's test (forceSave; a new one made with its events
#     off, then given them), a download client's do not
#   * Apprise defaults outside the VPN; the schema-32 migration marks its
#     callers for re-pointing only where it actually moves
#   * the hub is reached only through its interface (hub_*): nothing outside
#     services/apprise/ speaks its HTTP API, and every interface name exists
#   * doctor reads the hub's own log for sends it could not deliver, whoever
#     sent them (an app posting straight to it), and names the sender: a
#     container, the VPN group (all as gluetun), this host, or an address
#     nobody holds now — and the tag, with why it failed
#
#   scripts/test-notify.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
# shellcheck source=scripts/testlib.sh
source scripts/testlib.sh   # as_run: the code under test as a run runs it

STATE_DIR=$T/state; LOCAL_DIR=$T; warn() { echo "WARN $*" >> "$T/out"; }

# ---- routing ----
declare -A seen=()
for s in "${NOTIFY_STREAMS[@]}"; do for e in ${NOTIFY_EVENTS[$s]}; do
    [[ -z "${seen[$e]:-}" ]] || fail_ "$e is routed to two streams"
    seen[$e]=$s
done; done; pass
for e in "${!SEERR_EVENT_BIT[@]}"; do [[ -n "${seen[$e]:-}" ]] || fail_ "Seerr sends $e but no stream receives it"; done; pass
for e in "${!seen[@]}"; do [[ "$e" == TEST_NOTIFICATION || -n "${SEERR_EVENT_BIT[$e]:-}" ]] || fail_ "$e is routed but Seerr has no such event"; done; pass
[[ "$(seerr_hub_types)" == 8158 ]] || fail_ "agent types: $(seerr_hub_types) (every event but the test: 8158)"; pass
[[ "$(jq -r .tag <<<"$SEERR_HUB_PAYLOAD")" == '{{notification_type}}' ]] || fail_ "the payload must tag each event with its own name"; pass
for p in "${SEERR_HUB_PAYLOADS_BEFORE[@]}"; do
    jq -e . <<<"$p" >/dev/null || fail_ "a template mediastack wrote before is JSON: $p"; pass
    [[ "$p" != "$SEERR_HUB_PAYLOAD" ]] || fail_ "the current template is not among the earlier ones"; pass
done
[[ "$(jq -r '.title, .format, .template.poster' <<<"$SEERR_HUB_PAYLOAD" | paste -sd'|')" == '{{subject}}|markdown|{{image}}' ]] \
    || fail_ "Seerr's card: its title, markdown, the poster as the hub's per-message value"; pass
# found live on the test box: Seerr's own test has no event and nobody asking, and
# "**{{event}}** · {{requestedBy_username}}" in its text showed as "**·" —
# the event and who are per-message values now, a blank one the default's
[[ "$(jq -r '.template.event, .template.who' <<<"$SEERR_HUB_PAYLOAD" | paste -sd'|')" == '{{event}}|{{requestedBy_username}}{{reportedBy_username}}' ]] \
    || fail_ "Seerr's event and who asked: the hub's per-message values"; pass
[[ "$(jq -r .body <<<"$SEERR_HUB_PAYLOAD")" == $'{{message}}\xe2\x80\x8b' ]] \
    || fail_ "Seerr's text: its overview alone, never empty (the hub refuses an empty text)"; pass

# ---- Seerr's agent: the template is mediastack's, the events and poster are yours ----
agent() { jq -cn --arg p "$1" --argjson t "$2" --argjson e "$3" \
    '{enabled:true, embedPoster:$e, types:$t, options:{webhookUrl:"http://gluetun:8000/notify/mediastack", jsonPayload:$p, authHeader:"", customHeaders:[], supportVariables:false}}'; }
# found live on testhost: the first template (tag activity), events and poster changed in Seerr's UI
got=$(seerr_agent_next "$(agent "${SEERR_HUB_PAYLOADS_BEFORE[0]}" 4062 true)")
[[ "$(jq -r .options.jsonPayload <<<"$got")" == "$SEERR_HUB_PAYLOAD" && "$(jq -c '[.types, .embedPoster, .options.customHeaders, .options.webhookUrl]' <<<"$got")" == '[4062,true,[],"http://gluetun:8000/notify/mediastack"]' ]] \
    || fail_ "an old template with events you chose: template updated, your events and poster kept: $got"; pass
got=$(seerr_agent_next "$(agent "${SEERR_HUB_PAYLOADS_BEFORE[1]}" 222 false)")
[[ "$(jq -r .types <<<"$got")" == 8158 && "$(jq -r .options.jsonPayload <<<"$got")" == "$SEERR_HUB_PAYLOAD" ]] || fail_ "still the old default events: raised to the current ones: $got"; pass
[[ "$(seerr_agent_next "$(agent "$SEERR_HUB_PAYLOAD" 8158 false)")" == same ]] || fail_ "current agent: nothing to change"; pass
[[ "$(seerr_agent_next "$(agent "$SEERR_HUB_PAYLOAD" 4062 true)")" == same ]] || fail_ "current template, your events: nothing to change"; pass
[[ "$(seerr_agent_next "$(agent '{"title":"mine","tag":"x"}' 222 false)")" == yours ]] || fail_ "a template of yours: never touched"; pass

# ---- leftover lines for streams mediastack no longer has ----
[[ "$(notify_legacy_lines <<<$'activity=discord://1/tokenX
activity,ops=discord://2/tokenY
ops=discord://3/tokenZ' | tr '\n' ' ')" == "activity " ]] \
    || fail_ "only a line tagged just 'activity' is a leftover — and its URL is never printed"; pass
[[ "$(notify_legacy_lines <<<$'  - "discord://1/tokenX":\n      - tag: activity\n  - "discord://2/tokenY":\n      - tag: activity, ops' | tr '\n' ' ')" == "activity " ]] \
    || fail_ "the same in YAML"; pass

# ---- the configuration: a text-format one read, YAML written ----
hostname() { echo testhost; }
HUB_TEMPLATES_DIR=mediastack-templates
cfg='# my hub
ops=discord://111/tokenA
users=https://discord.com/api/webhooks/222/tokenB
ops,MEDIA_PENDING=ntfy://ntfy.sh/ops-topic
mine,alerts=ntfy://ntfy.sh/mine
users,ops=mailto://me:pw@example.com
ops,custom=discord://333/tokenC
json://hook.example.com/in?x=1'
notify_cfg_read "$cfg" || fail_ "a text-format configuration reads: $NOTIFY_CFG_WHY"
[[ "$NOTIFY_MODEL" == $'ops\tdiscord://111/tokenA\nusers\tdiscord://222/tokenB\nops\tntfy://ntfy.sh/ops-topic\n' ]] \
    || fail_ "mediastack's lines: each stream's URLs, a Discord webhook as discord://ID/TOKEN: [$NOTIFY_MODEL]"; pass
[[ "$NOTIFY_YOURS" == *'  # my hub'* && "$NOTIFY_YOURS" == *$'  - "ntfy://ntfy.sh/mine":\n      - tag: mine, alerts'* && "$NOTIFY_YOURS" == *$'  - "mailto://me:pw@example.com":\n      - tag: users, ops'* \
   && "$NOTIFY_YOURS" == *$'  - "discord://333/tokenC":\n      - tag: ops, custom'* && "$NOTIFY_YOURS" == *'  - "json://hook.example.com/in?x=1"'* ]] \
    || fail_ "your lines become YAML entries one for one (comment, tags, an untagged URL): [$NOTIFY_YOURS]"; pass
got=$(notify_cfg_edit retag <<<"$cfg")
grep -qx 'version: 1' <<<"$got" && grep -qxF "  poster: \"$NOTIFY_NO_POSTER\"" <<<"$got" && grep -qxF "$NOTIFY_MARK_BEGIN" <<<"$got" && grep -qxF "$NOTIFY_MARK_END" <<<"$got" \
    || fail_ "YAML, the placeholder poster as its default, mediastack's markers: $got"; pass
grep -qxF '  event: "Seerr"' <<<"$got" && grep -qxF '  who: "test"' <<<"$got" \
    || fail_ "YAML: Seerr's test reads \"Seerr · test\" (the event and who's defaults): $got"; pass
# The owner, on the first live card: the thumbnail (Discord's ~80 px) is too small — the large image slot
grep -qF '"image":{"url":"{{poster}}"}' services/apprise/discord/poster.json && ! grep -q thumbnail services/apprise/discord/poster.json \
    || fail_ "Seerr's poster: the card's large image, not the thumbnail"; pass
for t in services/apprise/discord/*.json; do   # every {{token}} a template uses is Apprise's own or one the entries pass
    while read -r k; do [[ "$k" == app_* || " footer poster event who color " == *" $k "* ]] || fail_ "$t uses {{$k}}, which no entry passes"; done \
        < <(grep -oE '\{\{[a-z_]+\}\}' "$t" | tr -d '{}' | sort -u)
    pass
done
d=$(sed -n "/^  - \"discord:\/\/111\/tokenA?/{p;n;p}" <<<"$got")
plain="  - \"discord://111/tokenA?avatar=no&template=/config/mediastack-templates/plain.json&:footer=testhost%20%C2%B7%20ops\":"$'\n'"      - tag: ops"
[[ "$d" == "$plain"* ]] || fail_ "a Discord URL: the stream's own messages as a card (no avatar of Apprise's, its footer): [$d]"; pass
for ty in success info warning failure; do
    evs=$(notify_stream_events_of ops "$ty"); [[ -n "$evs" ]] || continue
    grep -qF "template=/config/mediastack-templates/poster.json&:poster=\${POSTER}&:event=\${EVENT}&:who=\${WHO}&:color=$((16#$(env_get "BRAND_COLOUR_${ty^^}")))&" <<<"$got" && grep -qxF "      - tag: $evs" <<<"$got" \
        || fail_ "ops's $ty Seerr events ($evs): one card entry with the poster and that colour"; pass
done
[[ "$(grep -c 'discord://222/tokenB' <<<"$got")" == 2 ]] && grep -qxF '      - tag: MEDIA_AVAILABLE' <<<"$got" || fail_ "users on Discord: its messages, and Seerr's one event with the poster"; pass
grep -qxF '      - tag: ops, MEDIA_PENDING, MEDIA_APPROVED, MEDIA_AUTO_APPROVED, MEDIA_DECLINED, MEDIA_FAILED, MEDIA_AUTO_REQUESTED, ISSUE_CREATED, ISSUE_COMMENT, ISSUE_RESOLVED, ISSUE_REOPENED, TEST_NOTIFICATION' <<<"$got" \
    && grep -q '^  - "ntfy://ntfy.sh/ops-topic":$' <<<"$got" || fail_ "any other URL: one entry, the stream and its events: $got"; pass
for e in "${!NOTIFY_EVENT_TYPE[@]}"; do [[ -n "${SEERR_EVENT_BIT[$e]:-}" || "$e" == TEST_NOTIFICATION ]] || fail_ "$e has a colour and Seerr has no such event"; pass; done
for e in "${!SEERR_EVENT_BIT[@]}"; do [[ -n "${NOTIFY_EVENT_TYPE[$e]:-}" ]] || fail_ "Seerr's $e has no outcome (its card's colour)"; pass; done
[[ "$(sed -n "/^$(sed 's/[^^]/[&]/g; s/\^/\\^/g' <<<"$NOTIFY_MARK_END")$/,\$p" <<<"$got" | tail -n +2)" == "${NOTIFY_YOURS%$'\n'}" ]] || fail_ "your entries follow mediastack's block, as converted"; pass
[[ "$(notify_cfg_edit retag <<<"$got")" == "$got" ]] || fail_ "read back and written again: the same (YAML round trip)"; pass
got2=$(notify_cfg_edit set users "ntfy://ntfy.sh/family, https://discord.com/api/webhooks/444/tokenD" <<<"$got")
notify_cfg_read "$got2"
[[ "$NOTIFY_MODEL" == $'ops\tdiscord://111/tokenA\nops\tntfy://ntfy.sh/ops-topic\nusers\tntfy://ntfy.sh/family\nusers\tdiscord://444/tokenD\n' && "$got2" != *tokenB* && "$got2" == *"mailto://me:pw@example.com"* ]] \
    || fail_ "set: that stream's URLs replaced, the rest and yours kept: [$NOTIFY_MODEL]"; pass
got2=$(notify_cfg_edit clear ops <<<"$got"); notify_cfg_read "$got2"
[[ "$NOTIFY_MODEL" == $'users\tdiscord://222/tokenB\n' && "$got2" == *"discord://333/tokenC"* ]] || fail_ "clear: that stream's URLs only: [$NOTIFY_MODEL]"; pass
[[ "$(notify_cfg_urls users <<<"$got" | tr '\n' ' ')" == "discord://222/tokenB " ]] || fail_ "a stream's URLs, from mediastack's block"; pass
[[ -z "$(notify_cfg_edit clear users <<<"$(notify_cfg_edit clear ops <<<'ops=ntfy://ntfy.sh/a
users=ntfy://ntfy.sh/b')")" ]] || fail_ "nothing left: no configuration (the hub's is removed)"; pass
( notify_cfg_edit retag <<<$'version: 1\nurls:\n  - "ntfy://ntfy.sh/x"' ) 2>"$T/err" && fail_ "YAML without mediastack's markers: refused"
grep -q "without mediastack's marker lines" "$T/err" || fail_ "saying why: $(cat "$T/err")"; pass
( notify_cfg_edit retag <<<$'ops=ntfy://ntfy.sh/a\ninclude http://example.com/more.cfg' ) 2>"$T/err" && fail_ "an include: refused"
grep -q "line 2 is an include" "$T/err" || fail_ "naming the line: $(cat "$T/err")"; pass
[[ "$(notify_url_canon 'discord://bot@111/tokA?avatar=yes')" == discord://111/tokA && "$(notify_url_canon https://discordapp.com/api/webhooks/9/t-k)" == discord://9/t-k \
   && "$(notify_url_canon 'ntfys://ntfy.example/t?priority=5')" == 'ntfys://ntfy.example/t?priority=5' ]] || fail_ "a Discord URL's own options are mediastack's; any other kept as given"; pass
unset -f hostname

# ---- the templates: valid JSON once filled, where the hub reads them ----
for f in services/apprise/discord/*.json; do
    sed 's/{{app_color_int}}/1/; s/{{color}}/1/' "$f" | jq -e '.embeds[0].title and .embeds[0].description and .embeds[0].footer.text' >/dev/null || fail_ "$f: a card once filled"; pass
done
sudo() { echo "$*" >> "$T/sudo"; [[ "$1" != cmp ]]; }   # cmp: differs
eval "real_$(declare -f env_get)"
: > "$T/sudo"; env_get() { case "$1" in CONFIG_ROOT) echo /cfg ;; APPRISE_UID) echo 13010 ;; MEDIA_GROUP_GID) echo 13000 ;; esac; }
hub_templates_sync
grep -q "install -d -m 755 -o 13010 -g 13000 /cfg/apprise/mediastack-templates" "$T/sudo" && grep -q "install -m 644 -o 13010 -g 13000 .*/plain.json /cfg/apprise/mediastack-templates/plain.json" "$T/sudo" \
    || fail_ "the templates go to the hub's folder, its own: $(cat "$T/sudo")"; pass
unset -f sudo; eval "$(declare -f real_env_get | sed '1s/^real_//')"

# ---- the sender on Discord: the webhook's own name and icon ----
DREQ=$T/dreq; : > "$DREQ"; DGET='{"name":"mediastack","avatar":null}'; DPATCH='{"name":"Mediastack","avatar":"abc123"}'; DCODE=200
scurl() {
    local a; for a in "$@"; do [[ "$a" == PATCH ]] && { cat > "$T/dbody"; echo PATCH >> "$DREQ"; printf '%s\n%s' "$DPATCH" "$DCODE"; return 0; }; done
    echo GET >> "$DREQ"; printf '%s\n200' "$DGET"
}
ENV_FILE=$T/brand.env; : > "$ENV_FILE"
out=$(discord_sender_sync discord://555/tok); [[ "$out" == "set: Mediastack, with mediastack's icon" && "$(paste -sd' ' "$DREQ")" == "GET PATCH" ]] || fail_ "first time: name and icon set ($out)"; pass
jq -e '.name == "Mediastack" and (.avatar | startswith("data:image/png;base64,iVBOR"))' "$T/dbody" >/dev/null || fail_ "the icon goes up as image data, from this host — no public address"; pass
DGET=$DPATCH; : > "$DREQ"; out=$(discord_sender_sync discord://555/tok)
[[ "$out" == "current: Mediastack, with its icon (already set)" && "$(paste -sd' ' "$DREQ")" == GET ]] || fail_ "the same again: nothing sent ($out)"; pass
DGET='{"name":"Our house","avatar":"mine99"}'; : > "$DREQ"; out=$(discord_sender_sync discord://555/tok)
[[ "$out" == yours:* && "$(paste -sd' ' "$DREQ")" == GET ]] || fail_ "changed in Discord: yours, left alone ($out)"; pass
DCODE=400; state_del discord-sender-555; out=$(discord_sender_sync discord://555/tok) && fail_ "refused: said"
[[ "$out" == *"HTTP 400"* ]] || fail_ "with Discord's answer: $out"; pass
discord_sender_sync ntfy://x >/dev/null && fail_ "not a Discord webhook: no"; pass
# the kit: a new name or icon is sent again (mediastack set the one there); one Discord refuses is not
DCODE=200; DPATCH='{"name":"Our House","avatar":"def456"}'; DGET='{"name":"Mediastack","avatar":"abc123"}'
state_set discord-sender-555 "Mediastack"$'\t'"abc123"$'\t'"$(discord_sender_want)"
echo 'PORTAL_TITLE="Our House"' > "$ENV_FILE"; : > "$DREQ"; out=$(discord_sender_sync discord://555/tok)
[[ "$out" == "set: Our House, with mediastack's icon" && "$(paste -sd' ' "$DREQ")" == "GET PATCH" ]] && jq -e '.name == "Our House"' "$T/dbody" >/dev/null \
    || fail_ "the kit's name changed: the webhook takes it ($out)"; pass
BRAND_DIR=$T/branding; mkdir -p "$BRAND_DIR"; cp services/apprise/assets/icon.png "$BRAND_DIR/icon.png"; printf 'x' >> "$BRAND_DIR/icon.png"
DGET=$DPATCH; DPATCH='{"name":"Our House","avatar":"ghi789"}'; : > "$DREQ"; out=$(discord_sender_sync discord://555/tok)
[[ "$out" == "set: Our House, with your icon" && "$(paste -sd' ' "$DREQ")" == "GET PATCH" ]] || fail_ "your icon in custom/branding/: the webhook takes it ($out)"; pass
echo 'PORTAL_TITLE="Discord Night"' > "$ENV_FILE"; DGET=$DPATCH; : > "$DREQ"; out=$(discord_sender_sync discord://555/tok) && fail_ "a name Discord refuses: not sent"
[[ "$out" == *"the name 'Discord Night' (PORTAL_TITLE)"*configure* && "$(paste -sd' ' "$DREQ")" == GET ]] || fail_ "a name Discord refuses: said before anything is sent ($out)"; pass
rm -rf "$BRAND_DIR"; BRAND_DIR=$CUSTOM_DIR/branding; : > "$ENV_FILE"
unset -f scurl

# ---- a message too long for a card is cut, never refused whole ----
svc_enabled() { return 0; }; svc_cname() { echo x; }; c_state() { echo running; }
real_hub_send=$(declare -f hub_send)
hub_send() { printf '%s' "$2" > "$T/title"; printf '%s' "$3" > "$T/body"; printf '200\tok\n'; }
notify ops "$(printf 'T%.0s' {1..300})" "$(printf 'b%.0s' {1..5000})"
(( $(wc -m < "$T/title") <= 256 && $(wc -m < "$T/body") <= 4096 )) && grep -q 'cut: the rest is on the host' "$T/body" || fail_ "title and text cut to fit a card, saying so"; pass
eval "$real_hub_send"

# ---- URLs without their secrets ----
for u in discord://111/tokenA https://discord.com/api/webhooks/222/tokenB mailto://me:pw@example.com ntfy://user:pw@ntfy.sh/topic \
         tgram://123:tokenbot/-100chat pover://userkey@tokenapp; do
    shown=$(notify_url_shown "$u")
    [[ "$shown" != *token* && "$shown" != *pw* && "$shown" != *topic* && "$shown" != *userkey* ]] || fail_ "a secret shows: $u -> $shown"; pass
done
[[ "$(notify_url_shown ntfy://ntfy.sh/topic)" == "ntfy (ntfy.sh)" ]] || fail_ "the service and host should show"; pass

# ---- sending: judged by the hub's answer, recorded per stream ----
svc_enabled() { return 0; }; svc_cname() { echo x; }; c_state() { echo running; }; hub_local_url() { echo http://hub; }
CODE=200
scurl() { printf 'body\n%s' "$CODE"; }
notify ops "t" "b"
[[ -n "$(state_get notify-ops-ok)" && -z "$(state_get notify-ops-fail)" && $NOTIFY_UNDELIVERED == 0 ]] || fail_ "a 200 must be recorded as delivered"; pass
CODE=424; rm -f "$T/out"; notify users "t" "b"; notify users "t" "b"
(( NOTIFY_UNDELIVERED == 1 )) || fail_ "a 424: the caller can tell it was not delivered"; pass
[[ "$(state_get notify-users-fail)" == *"HTTP 424"* && -z "$(state_get notify-users-ok)" ]] || fail_ "a 424 is not delivered: $(state_get notify-users-fail)"; pass
( hub_running() { return 1; }; NOTIFY_UNDELIVERED=0; notify ops t b; (( NOTIFY_UNDELIVERED == 1 )) ) || fail_ "the hub stopped: not delivered, and the caller can tell"; pass
[[ "$(grep -c WARN "$T/out")" == 1 ]] || fail_ "one warning per run, not one per send"; pass
[[ "$(hub_outcome 204 '')" == *"notify set"* ]] || fail_ "204: nothing set up for the stream — say how to fix it"; pass
# a hub with no endpoints at all (the hub with no URLs, a choice): no failed send — doctor says nothing was sent (the matrix, 22 Dec 2026)
state_del notify-ops-ok; state_del notify-ops-fail; scurl() { printf '{"error": "There was no configuration found"}\n404'; }
notify ops "t" "b" > "$T/o" 2>&1
[[ -z "$(state_get notify-ops-fail)" && -z "$(state_get notify-ops-ok)" ]] && ! grep -q WARN "$T/o" || fail_ "a hub with no endpoints: neither failed nor delivered: $(state_get notify-ops-fail) $(cat "$T/o")"; pass
# one recorded by a version before that (an upgrade from it): doctor says what it is, not a failed send (14-upgrade, 25 Dec 2026)
state_set notify-ops-fail "$(date +%s) the hub answered HTTP 404: {\"error\": \"There was no configuration found\"}"
o=$( ( hub_enabled() { return 0; }; hub_running() { return 1; }; hr() { :; }
      warn() { echo "WARN $*"; }; info() { echo "INFO $*"; }; ok() { echo "OK $*"; }; _doctor_notify ) 2>&1 )
[[ "$o" == *"INFO ops: the hub holds no endpoints"* && "$o" != *"WARN ops"* ]] || fail_ "an old no-endpoints record: no failed send in doctor: $o"; pass
state_set notify-ops-fail "$(date +%s) the hub answered HTTP 404: {\"error\": \"not found\"}"
o=$( ( hub_enabled() { return 0; }; hub_running() { return 1; }; hr() { :; }
      warn() { echo "WARN $*"; }; info() { echo "INFO $*"; }; ok() { echo "OK $*"; }; _doctor_notify ) 2>&1 )
[[ "$o" == *"WARN ops: the last notification failed"* ]] || fail_ "any other failed send: still warned: $o"; pass
state_del notify-ops-fail
scurl() { printf '{"error": "not found"}\n404'; }; notify ops "t" "b" > /dev/null 2>&1
[[ -n "$(state_get notify-ops-fail)" ]] || fail_ "another 404 (a wrong key, a hub gone): still a failure"; pass
scurl() { printf 'body\n%s' "$CODE"; }; state_del notify-ops-fail
CODE=200; state_del notify-ops-ok; svc_enabled() { return 1; }; notify ops t b
[[ -z "$(state_get notify-ops-ok)" && $NOTIFY_UNDELIVERED == 0 ]] || fail_ "the hub off: nothing sent, nothing recorded, nothing owed"; pass

# ---- notify send: its arguments ----
for bad in "" "ops" "ops t" "family t m" "ops t m --type loud" "ops t m --bogus"; do
    # shellcheck disable=SC2086  # the cases are word lists
    if (notify_send_cmd $bad) 2>/dev/null; then fail_ "notify send $bad must be refused"; fi; pass
done

# ---- an arr's hub entries: mediastack's tag, their Apprise type, their events (wire apprise) ----
# An entry made before the ops/users split kept "activity", which no hub line
# carries: every arr event was answered 424 and lost. And one entry sends every
# event as its one type: "Health Check Failure" came as a blue info card (24 Nov
# 2026). Three entries: the news (info), a failing check (failure), one restored
# (success). --verify names what differs, a real run changes only that.
notes='[{"id":3,"name":"yours","fields":[{"name":"tags","value":["mine"]}]},
 {"id":7,"name":"mediastack-apprise","onGrab":true,"onDownload":true,"onHealthIssue":true,"onHealthRestored":true,"onApplicationUpdate":true,
  "fields":[{"name":"serverUrl","value":"http://gluetun:8000"},{"name":"configurationKey","value":"mediastack"},{"name":"authPassword","value":"********"},
  {"name":"notificationType","value":0},{"name":"tags","value":["activity"]}]}]'
ALL="$APPRISE_ARR_NEWS onHealthIssue onHealthRestored"
api() { echo "$1 $2" >> "$T/calls"; [[ "$1" == PUT ]] && printf '%s' "$4" > "$T/put"; [[ "$1" == POST ]] && printf '%s\n' "$4" >> "$T/post"; return "${API_RC:-0}"; }
sync_() { apprise_entry_sync radarr http://h/api/v3 k "$1" mediastack-apprise info "$APPRISE_ARR_NEWS" "$ALL"; }
: > "$T/calls"; WIRE_DRY=1; WIRE_CHANGES=0
sync_ "$notes" > "$T/o"
grep -qF 'would: radarr: its hub entry mediastack-apprise: key "mediastack" -> "mediastack-radarr"; re-tag ["activity"] -> ["ops"]; onHealthIssue off, onHealthRestored off' "$T/o" \
    || fail_ "--verify names the shared key, the stale tag and the health events the news entry still sends: $(cat "$T/o")"; pass
(( WIRE_CHANGES == 1 )) && [[ ! -s "$T/calls" ]] || fail_ "--verify counts the drift and writes nothing"; pass
: > "$T/calls"; WIRE_DRY=0; WIRE_CHANGES=0
sync_ "$notes" > "$T/o"
[[ "$(cat "$T/calls")" == "PUT http://h/api/v3/notification/7?forceSave=true" ]] \
    || fail_ "one PUT, to mediastack's entry, without the app's own test (forceSave): $(cat "$T/calls")"; pass
[[ "$(jq -c '.fields | map({(.name): .value}) | add' "$T/put")" == '{"serverUrl":"http://gluetun:8000","configurationKey":"mediastack-radarr","authPassword":"********","notificationType":0,"tags":["ops"]}' ]] \
    && [[ "$(jq -c '[.onGrab, .onDownload, .onApplicationUpdate, .onHealthIssue, .onHealthRestored]' "$T/put")" == '[true,true,true,false,false]' ]] \
    || fail_ "only the key, the tag and the health events change; a masked secret goes back as-is: $(cat "$T/put")"; pass
grep -q 'radarr: its hub entry mediastack-apprise: key .*; re-tag' "$T/o" || fail_ "the change is reported"; pass
: > "$T/calls"; WIRE_CHANGES=0
sync_ "[$(cat "$T/put")]" > "$T/o"
[[ ! -s "$T/calls" ]] && (( WIRE_CHANGES == 0 )) && grep -q 'its hub entry mediastack-apprise is current (info)' "$T/o" || fail_ "a current entry is left alone"; pass
WIRE_FAILS=0; API_RC=1
sync_ "$notes" > "$T/o" 2>&1
(( WIRE_FAILS == 1 )) || fail_ "a refused change is a wire failure"; pass
unset API_RC
# an app whose Apprise form has no type field: a failure, never "current" (nothing to set, nothing to differ)
WIRE_FAILS=0; : > "$T/calls"
sync_ "$(jq -c 'map(if .name == "mediastack-apprise" then .fields |= map(select(.name != "notificationType")) else . end)' <<<"[$(cat "$T/put")]")" > "$T/o" 2>&1
(( WIRE_FAILS == 1 )) && grep -q 'has no notification type' "$T/o" && [[ ! -s "$T/calls" ]] || fail_ "no type field: said as a failure, nothing written: $(cat "$T/o")"; pass
# the two health entries are made when missing, each its own type and event
SCHEMA='[{"implementation":"Apprise","name":"","onGrab":false,"onDownload":false,"onUpgrade":false,"onApplicationUpdate":false,"onHealthIssue":false,"onHealthRestored":false,
  "includeHealthWarnings":false,"fields":[{"name":"serverUrl","value":""},{"name":"configurationKey","value":""},{"name":"notificationType","value":0},{"name":"tags","value":[]}]}]'
hub_() { ( arr_key() { echo k; }; arr_url() { echo http://h; }; arr_apiver() { echo v3; }; svc_addr() { echo apprise:8000; }
           addr_stale() { return 1; }
           api() { echo "$1 $2" >> "$T/calls"
                   case "$1 $2" in
                       "GET http://h/api/v3/notification") printf '%s' "$CUR" ;;
                       "GET http://h/api/v3/notification/schema") printf '%s' "$SCHEMA" ;;
                       # Servarr's create: any event on -> tested, forceSave or not (it
                       # drops only warnings); the test fails with no hub endpoint yet
                       POST*) printf '%s\n' "$4" >> "$T/post"
                              if jq -e 'to_entries | any((.key | startswith("on")) and .value == true)' <<<"$4" >/dev/null; then
                                  echo '[{"errorMessage":"Unable to send test message. Response from API: There was no configuration found"}]'; return 1
                              fi
                              echo "{\"id\":$(wc -l < "$T/post")}" ;;
                       PUT*) printf '%s\n' "$4" >> "$T/hubput"; return "${HUB_PUT_RC:-0}" ;;
                   esac; }
           apprise_arr_hub radarr "$APPRISE_ARR_NEWS" ) > "$T/o" 2>&1; }
CUR="[$(cat "$T/put")]"; : > "$T/calls"; : > "$T/post"; : > "$T/hubput"; WIRE_DRY=0; WIRE_FAILS=0
hub_
[[ "$(grep -c "^POST" "$T/calls")" == 2 ]] && ! grep -q '^FAIL' "$T/o" || fail_ "the two health entries are made, past the app's test: $(cat "$T/calls") $(cat "$T/o")"; pass
# made with every event off (no test), then given them by an update with
# forceSave (no test): a hub with no endpoint yet fails the test "There was no
# configuration found" (the install matrix, 30 Nov 2026)
[[ "$(jq -s -c 'map([to_entries[] | select(.key | startswith("on")) | .value] | any) | unique' "$T/post")" == '[false]' ]] \
    || fail_ "made with every event off: $(cat "$T/post")"; pass
[[ "$(grep -E '^PUT' "$T/calls" | tr '\n' ' ')" == "PUT http://h/api/v3/notification/1?forceSave=true PUT http://h/api/v3/notification/2?forceSave=true " ]] \
    || fail_ "then given their events by the made entry's id, with forceSave: $(cat "$T/calls")"; pass
[[ "$(jq -s -c 'map(.id)' "$T/hubput")" == '[1,2]' ]] || fail_ "the update carries the entry's id: $(cat "$T/hubput")"; pass
[[ "$(jq -c 'select(.name=="mediastack-apprise-health") | [(.fields[]|select(.name=="notificationType").value), .onHealthIssue, .onHealthRestored, .onGrab, .includeHealthWarnings, (.fields[]|select(.name=="tags").value[0]), (.fields[]|select(.name=="serverUrl").value), (.fields[]|select(.name=="configurationKey").value)]' "$T/hubput")" \
    == '[3,true,false,false,false,"ops","http://apprise:8000","mediastack-radarr"]' ]] \
    || fail_ "a failing check: its own entry, type failure (red), errors only: $(cat "$T/hubput")"; pass
[[ "$(jq -c 'select(.name=="mediastack-apprise-restored") | [(.fields[]|select(.name=="notificationType").value), .onHealthRestored, .onHealthIssue]' "$T/hubput")" == '[1,true,false]' ]] \
    || fail_ "a restored check: its own entry, type success (green): $(cat "$T/hubput")"; pass
# made but its events refused: a failure that says the entry exists and the next wire retries
: > "$T/calls"; : > "$T/post"; : > "$T/hubput"; HUB_PUT_RC=1
hub_
unset HUB_PUT_RC
[[ "$(grep -c 'made, but its events were refused (the next wire retries)' "$T/o")" == 2 ]] || fail_ "a refused update after the create is said: $(cat "$T/o")"; pass
[[ "$(grep -c 'notification/schema' "$T/calls")" == 1 ]] || fail_ "the schema read once for both"; pass
# its copy of the configuration (its name on the cards) is stored before any entry posts under its key;
# --verify names it and writes nothing; a stored copy is not written again
keyed_() ( hub_configured() { :; }; hub_key_ready() { return "${READY:-1}"; }; hub_cfg_get() { echo CFG; }
           hub_keys_sync() { echo "SYNC $*" >> "$T/calls"; }; hub_ )
CUR="[$(cat "$T/put")]"; : > "$T/calls"; : > "$T/post"; : > "$T/hubput"; WIRE_DRY=0
keyed_
[[ "$(grep -E '^(SYNC|POST|PUT)' "$T/calls" | sed -n 1p)" == "SYNC CFG" ]] \
    && grep -q 'the hub.s copy for its key mediastack-radarr written' "$T/o" || fail_ "the app's copy is stored before its entries are made: $(cat "$T/calls") $(cat "$T/o")"; pass
: > "$T/calls"; WIRE_DRY=1; keyed_
! grep -q '^SYNC' "$T/calls" && grep -q "would: radarr: the hub's copy for its key mediastack-radarr" "$T/o" || fail_ "--verify names the copy, writes nothing: $(cat "$T/o")"; pass
: > "$T/calls"; WIRE_DRY=0; READY=0 keyed_
! grep -q '^SYNC' "$T/calls" || fail_ "a stored copy is not written again"; pass
# both owners of hub entries (each arr, and Prowlarr) go through the one function, Prowlarr with its own news —
# the arrs' from Apprise's side, Prowlarr's from its own (12b stage 4b: else a cycle)
[[ "$(declare -f apprise_notifications_connect)" == *'apprise_arr_hub "$c" "$APPRISE_ARR_NEWS"'* ]] \
    && [[ "$(declare -f prowlarr_notifications_connect)" == *'apprise_arr_hub prowlarr "$APPRISE_PROWLARR_NEWS"'* ]] \
    || fail_ "the arrs' and Prowlarr's entries go through apprise_arr_hub"; pass
body=$(declare -f apprise_arr_hub)
grep -q 'its hub entries not checked' <<<"$body" || fail_ "a re-point must be re-read before the entry check (else the second PUT undoes it)"; pass
# the hub entry's address is re-pointed without the app's test too; arr_repoint
# adds forceSave only when asked (a download client keeps its connection test)
grep -q 'arr_repoint --force .* notification ' <<<"$body" || fail_ "the hub entries' re-point passes --force"; pass
: > "$T/calls"
arr_repoint --force http://h/api/v3 k notification "$notes" mediastack-apprise "serverUrl=http://apprise:8000" >/dev/null
[[ "$(cat "$T/calls")" == "PUT http://h/api/v3/notification/7?forceSave=true" ]] || fail_ "--force saves with forceSave: $(cat "$T/calls")"; pass
[[ "$(jq -r '.fields[] | select(.name=="serverUrl") | .value' "$T/put")" == http://apprise:8000 ]] || fail_ "--force still changes the field"; pass
: > "$T/calls"
arr_repoint http://h/api/v3 k notification "$notes" mediastack-apprise "serverUrl=http://apprise:8000" >/dev/null
[[ "$(cat "$T/calls")" == "PUT http://h/api/v3/notification/7" ]] || fail_ "without --force the app tests as before: $(cat "$T/calls")"; pass

# ---- Apprise runs outside the VPN by default (schema 32) ----
# The fragment's default moved; an install following the default moves at the
# next `up`, so the migration marks its callers for re-pointing — as `vpn
# apprise off` would. An explicit choice, or Apprise not enabled: no mark.
[[ "$(sed -n 's/^ *mediastack\.vpn: *"\(.*\)"$/\1/p' services/apprise/compose.yml)" == false ]] \
    || fail_ "Apprise's fragment must default outside the VPN"; pass
# shellcheck disable=SC1090  # the real helpers again: svc_enabled was stubbed above
source "$lib"; STATE_DIR=$T/state; LOCAL_DIR=$T
mig() { : > "$ENV_FILE"; printf '%s\n' "$@" > "$ENV_FILE"; rm -rf "$STATE_DIR"; migrate_env_31_to_32 >/dev/null; state_get WIRE_REPOINT; }
ENV_FILE=$T/env
[[ "$(mig COMPOSE_PROFILES=gluetun,apprise,radarr)" == apprise ]] || fail_ "following the default: its callers are marked"; pass
[[ -z "$(mig COMPOSE_PROFILES=gluetun,apprise APPRISE_VPN=true)" ]] || fail_ "an explicit 'inside' stays, nothing to re-point"; pass
[[ -z "$(mig COMPOSE_PROFILES=gluetun,apprise APPRISE_VPN=false)" ]] || fail_ "already outside: nothing to re-point"; pass
[[ -z "$(mig COMPOSE_PROFILES=gluetun,radarr)" ]] || fail_ "Apprise not enabled: nothing to re-point"; pass

# ---- unit-failed: a scheduled or boot run that dies tells ops, once per cooldown ----
(
    STATE_DIR=$(mktemp -d); SENT=$(mktemp -d)
    load_env() { :; }; hostname() { echo testbox; }
    LOCAL_DIR=$(mktemp -d); MAINPID=""
    systemctl() { case "$*" in
        *"-p Result"*) echo exit-code ;; *"-p ExecMainStatus"*) echo 1 ;; *"-p InvocationID"*) echo inv123 ;;
        *"-p ExecMainPID"*) echo "$MAINPID" ;; esac; }
    journalctl() { [[ "$1" == "_SYSTEMD_INVOCATION_ID=inv123" ]] || { echo "journal read without the run's invocation id: $*" >&2; return 1; }
                   printf '    root : PWD=/home/someone/mediastack ; USER=root ; COMMAND=/usr/bin/docker ps\n'
                   printf 'pam_unix(sudo:session): session opened for user root(uid=0) by (uid=0)\n'
                   printf 'ERROR unhandled failure (exit 1) at lib/backup.sh:812 in update_run\n'; }
    notify() { local n; n=$(( $(find "$SENT" -name '*.tag' | wc -l) + 1 ))   # one send = four files
               printf '%s' "$1" > "$SENT/$n.tag"; printf '%s' "$2" > "$SENT/$n.title"
               printf '%s' "$3" > "$SENT/$n.body"; printf '%s' "$4" > "$SENT/$n.type"; }
    sends() { find "$SENT" -name '*.tag' | wc -l; }
    as_run cmd_unit_failed sshd.service; (( RC != 0 )) || fail_ "unit-failed must refuse a unit that is not mediastack's"; pass
    cmd_unit_failed mediastack-update.service >/dev/null
    [[ "$(cat "$SENT/1.tag")" == ops && "$(cat "$SENT/1.type")" == failure ]] || fail_ "unit-failed sends to ops as a failure"; pass
    [[ "$(cat "$SENT/1.title")" == "mediastack-update.service failed" ]] || fail_ "the title names the unit: $(cat "$SENT/1.title")"; pass
    body=$(cat "$SENT/1.body")
    [[ "$body" == *"Result: exit-code, exit status 1, on testbox"* && "$body" == *"lib/backup.sh:812"* && "$body" == *"journalctl -u mediastack-update.service"* ]] \
        || fail_ "the body carries result, exit status, host, that run's lines and where to look: $body"; pass
    [[ "$body" == *"from the journal (no run record)"* && "$body" != *COMMAND=* && "$body" != *pam_unix* && "$body" != */home/* ]] \
        || fail_ "no record: the journal, without sudo's audit lines and their home paths: $body"; pass
    cmd_unit_failed mediastack-update.service >/dev/null
    [[ $(sends) == 1 ]] || fail_ "a second failure inside the cooldown must not send again"; pass
    cmd_unit_failed mediastack-backup.service >/dev/null
    [[ $(sends) == 2 ]] || fail_ "the cooldown is per unit — another unit still sends"; pass
    state_set unit-failed-mediastack-update $(( $(date +%s) - FAILURE_COOLDOWN - 1 ))
    cmd_unit_failed mediastack-update.service >/dev/null
    [[ $(sends) == 3 ]] || fail_ "after the cooldown a failure sends again"; pass
    # with the run's record (lib/runs.sh): its own last lines, and the record to read
    mkdir -p "$LOCAL_DIR/runs"; MAINPID=4242; rec=$LOCAL_DIR/runs/20261113-040000-update--auto-4242.log
    { printf '# mediastack run\nverb:     update --auto\ncommit:   x\nby:       systemd mediastack-update\nstarted:  t\n---\n'
      for i in $(seq 1 20); do printf '04:00:%02d line %d\n' "$i" "$i"; done
      printf '04:00:21 ERROR the pull failed\n---\nexit:     1 after 21s\n'; } > "$rec"
    state_set unit-failed-mediastack-update 0
    cmd_unit_failed mediastack-update.service >/dev/null
    body=$(cat "$SENT/4.body")
    [[ "$body" == *"from its record"* && "$body" == *"04:00:21 ERROR the pull failed"* && "$body" == *"04:00:10 line 10"* \
       && "$body" != *"line 9"$'\n'* && "$body" != *"exit:"* && "$body" == *"Inspect: local/runs/20261113-040000-update--auto-4242.log"* ]] \
        || fail_ "with a record: its last 12 lines (no header, no footer) and where it is: $body"; pass
    rm -rf "$STATE_DIR" "$SENT" "$LOCAL_DIR"
)
checks=$((checks + 9))

# ---- doctor: the hub's own record of failed sends (lines as apprise-api 2.1 writes them, live Nov 2026) ----
cat > "$T/hublog" <<'LOG'
2026-11-11T12:09:54.539442738Z 2026-11-11 04:09:54,539 [INFO] django: NOTIFY - 172.31.250.3 - Delivered Notification(s) - Tags: ops, KEY: mediastack
2026-11-11T12:10:44.393687247Z 2026-11-11 04:10:44,393 [WARNING] django: NOTIFY - 172.31.250.129 - One or more notifications not sent (Tags: doctor-probe) using KEY: mediastack
2026-11-11T12:10:44.395363703Z 2026-11-11 04:10:44,395 [WARNING] django.request: Failed Dependency: /notify/mediastack
2026-11-11T12:10:44.396672241Z [pid: 151|app: 0|req: 13/13] 172.31.250.129 () {28 vars in 344 bytes} [Wed Nov 11 04:10:44 2026] POST /notify/mediastack => generated 67 bytes in 10 msecs (HTTP/1.1 424) 7 headers in 452 bytes (6 switches on core 0)
2026-11-11T12:11:00.000000000Z 2026-11-11 04:11:00,000 [WARNING] django: NOTIFY - 172.31.250.3 - One or more notifications not sent (Tags: activity) using KEY: mediastack
2026-11-11T12:12:00.000000000Z 2026-11-11 04:12:00,000 [WARNING] django: NOTIFY - 172.31.250.3 - One or more notifications not sent (Tags: activity) using KEY: mediastack
2026-11-11T12:13:00.000000000Z 2026-11-11 04:13:00,000 [WARNING] django: NOTIFY - 172.31.250.128 - One or more notifications not sent (Tags: ops) using KEY: mediastack
2026-11-11T12:14:00.000000000Z 2026-11-11 04:14:00,000 [ERROR] django: NOTIFY - 172.31.250.140 - Notification delivery failed using KEY: mediastack: boom
2026-11-11T12:15:00.000000000Z 2026-11-11 04:15:00,000 [WARNING] django: NOTIFY - 172.31.250.141 - One or more notifications not sent (Tags: ops) using KEY: someone-else
LOG
jq -n '[{IPAM:{Config:[{Subnet:"172.31.250.0/24", Gateway:"172.31.250.128"}]},
         Containers:{a:{Name:"mediastack-jellyfin", IPv4Address:"172.31.250.129/24"},
                     b:{Name:"mediastack-gluetun", IPv4Address:"172.31.250.3/24"}}}]' > "$T/net"
hub_doctor() { # -> doctor's lines about the hub's failed sends
    ( sudo() { case "$*" in "docker logs -t --since 168h"*) cat "$T/hublog" ;; "docker network inspect mediastack-backend") cat "$T/net" ;; *) return 1 ;; esac; }
      svc_cname() { echo "mediastack-$1"; }; vpn_group() { printf 'qbittorrent\nradarr\n'; }
      ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; info() { echo "INFO $*"; }
      _doctor_hub_failures )
}
got=$(hub_doctor)
[[ "$(grep -c '^WARN' <<<"$got")" == 4 ]] || fail_ "one line per sender and tag, ours only (another key is not ours): $got"; pass
grep -qE "WARN hub: 1 send\(s\) from mediastack-jellyfin \(tag: doctor-probe\) not delivered in the last 7 days, the last [A-Z][a-z]{2} [0-9]{2} [A-Z][a-z]{2} [0-9:]{5}: no stream carries that tag" <<<"$got" \
    || fail_ "a container by name, an unknown tag said so: $got"; pass
grep -qF "WARN hub: 2 send(s) from the VPN group (qbittorrent radarr, all sending as gluetun) (tag: activity)" <<<"$got" \
    || fail_ "gluetun's address is the VPN group, counted: $got"; pass
grep -qE "from mediastack itself \(this host\) \(tag: ops\) not delivered in the last 7 days, the last .*: its URL\(s\) refused it — ./mediastack.sh notify test ops" <<<"$got" \
    || fail_ "the gateway is this host; a stream's tag: its URLs refused it: $got"; pass
grep -qF "from 172.31.250.140 (nothing on the stack network holds it now) (tag: (an error))" <<<"$got" \
    || fail_ "a delivery error from an address nobody holds now: $got"; pass
# the last of a kind said by Docker's stamp (UTC), shown in local time; delivered on that stream since: stale, not a warning
grep -qF "the last $(printf '%(%a %d %b %H:%M)T' "$(date -d 2026-11-11T12:12:00Z +%s)"): no stream" <<<"$(grep 'tag: activity' <<<"$got")" \
    || fail_ "two failed sends: the later one's time: $got"; pass
got=$(state_set notify-ops-ok "$(date -d 2026-11-11T12:20:00Z +%s)"; hub_doctor; state_del notify-ops-ok)
grep -qF "INFO hub: 1 send(s) from mediastack itself (this host) (tag: ops) not delivered in the last 7 days, the last" <<<"$got" && grep -q "stale: ops delivered since" <<<"$got" \
    && [[ "$(grep -c '^WARN' <<<"$got")" == 3 ]] || fail_ "ops delivered since the failure: stale, said, no warning: $got"; pass
got=$(state_set notify-ops-ok "$(date -d 2026-11-11T12:00:00Z +%s)"; hub_doctor; state_del notify-ops-ok)
[[ "$(grep -c '^WARN' <<<"$got")" == 4 ]] || fail_ "delivered only before the failure: still a warning: $got"; pass
printf '2026-11-11T12:16:00.000000000Z 2026-11-11 04:16:00,000 [WARNING] django: NOTIFY - 172.31.250.129 - One or more notifications not sent using KEY: mediastack\n' >> "$T/hublog"
grep -q "from mediastack-jellyfin (tag: none) not delivered" <<<"$(hub_doctor)" || fail_ "a send with no tags: its line keeps its fields: $(hub_doctor)"; pass
: > "$T/hublog"
[[ "$(hub_doctor)" == "OK hub: every send in the last 7 days was delivered" ]] || fail_ "nothing failed: said so: $(hub_doctor)"; pass
got=$( ( sudo() { echo "permission denied"; return 1; }; svc_cname() { echo "mediastack-$1"; }; warn() { echo "WARN $*"; }; _doctor_hub_failures ) )
[[ "$got" == "WARN hub: its log is unreadable: permission denied" ]] || fail_ "an unreadable log is a warning with its reason, not silence: $got"; pass

# ---- the hub is reached only through its interface (services/apprise/hub.sh) ----
# Only the provider's folder speaks the hub's HTTP API; everything else calls
# hub_*. A second provider defines every name in the interface. Migrations
# are left out: they record what happened to Apprise itself (schema 32 moved
# its VPN default), whatever the hub is later.
leak=$(grep -rnE 'hub_local_url|/(notify|get|add|del)/\$HUB_KEY|svc_(enabled|cname|hostport) "?apprise' lib services mediastack.sh --include=*.sh \
        | grep -vE '^(services/apprise/|lib/migrations\.sh:)' || true)
[[ -z "$leak" ]] || fail_ "the hub's own API used outside services/apprise/: $leak"; pass
for f in hub_enabled hub_running hub_local_url hub_notify_url hub_configured hub_send hub_outcome hub_cfg_get hub_cfg_put hub_failed_sends; do
    grep -qE "^$f\(\)" services/apprise/hub.sh || fail_ "the hub interface lacks $f"; pass
done
[[ "$(sed -n 's/^HUB_SVC=//p' services/apprise/hub.sh)" == apprise ]] || fail_ "HUB_SVC names the hub's service"; pass

# ---- URLs typed blind: their shape checked, their outline shown ----
D=https://discord.com/api/webhooks/1539/QzABCDEFGHIJ
out=$(notify_urls_ok ops "$D" 2>&1) && [[ "$out" == *"ops: 1 URL(s) — https://discord.com/…GHIJ"* && "$out" != *QzABC* ]] \
    || fail_ "a good URL passes, shown as its outline only: $out"; pass
out=$(notify_urls_ok ops "${D}${D}" 2>&1) && fail_ "two pastes run together are refused"
[[ "$out" == *"one entry holds two URLs"* ]] || fail_ "and named: $out"; pass
out=$(notify_urls_ok ops "discord.com/api/webhooks/x" 2>&1) && fail_ "a URL without its scheme is refused"; pass
out=$(notify_urls_ok ops "$D,ntfy://ntfy.sh/mytopic" 2>&1) && [[ "$out" == *"2 URL(s)"* ]] || fail_ "two URLs, comma-separated: $out"; pass
notify_urls_ok users "" >/dev/null 2>&1 || fail_ "empty (no URLs for this stream) is allowed"; pass

# ---- configure's URLs reach the hub once, through wire apprise ----
ENV_FILE=$T/.env; : > "$ENV_FILE"
wa() { # wa 200|204 — wire apprise's endpoint step, the hub configured (200) or not; what it stored in $T/hub
    ( svc_enabled() { [[ "$1" == apprise ]]; }; wire_gate() { :; }; http_ready() { :; }; wire_arrs_ready() { :; }
      arr_instances() { :; }; notify() { echo "SENT $1" >> "$T/hub"; }; hub_cfg_get() { :; }; hub_local_url() { echo http://hub; }
      hub_configured() { [[ $GETCODE == 200 ]]; }; hub_cfg_put() { echo "PUT" >> "$T/hub"; }; discord_senders_sync() { :; }
      GETCODE=$1; apprise_wire ) > "$T/out" 2>&1
}
: > "$T/hub"; state_set "$NOTIFY_URLS_STATE" $'ops\tntfy://ntfy.sh/a,ntfy://ntfy.sh/b\nusers\tdiscord://1/x'
wa 204 || fail_ "wire apprise with configure's URLs runs: $(cat "$T/out")"
grep -q '^PUT' "$T/hub" && [[ -z "$(state_get "$NOTIFY_URLS_STATE")" && -n "$(state_get "$NOTIFY_STORED_STATE")" ]] \
    || fail_ "the URLs are stored in the hub, then deleted here: $(cat "$T/hub")"; pass
state_set "$NOTIFY_URLS_STATE" $'ops\tntfy://ntfy.sh/c'; state_del "$NOTIFY_STORED_STATE"; : > "$T/hub"
wa 200 || fail_ "a hub that has endpoints already"
! grep -q '^PUT' "$T/hub" && grep -q 'were not used: the hub already has endpoints' "$T/out" \
    && [[ -z "$(state_get "$NOTIFY_URLS_STATE")" && -n "$(state_get "$NOTIFY_STORED_STATE")" ]] \
    || fail_ "the hub's endpoints are never overwritten; configure's are dropped, said: $(cat "$T/out")"; pass
state_del "$NOTIFY_STORED_STATE"; : > "$T/hub"
wa 204 </dev/null || fail_ "nothing recorded, no terminal"
! grep -q '^PUT' "$T/hub" && grep -q 'configure asks them' "$T/out" || fail_ "nothing to store: wire asks nothing, says where they come from"; pass
! grep -nE 'ask_hidden|ask_token|ask_secret|read -r -[sp]' services/apprise/apprise.sh || fail_ "wire apprise asks nothing"; pass

# ---- up hands configure's URLs to the hub before its own messages (the leak gate's) ----
# a first install ran up before wire: the gate's ops message met "There was no
# configuration found" and was lost (the install of 1 Dec 2026)
us() { # us RUNNING READY — up's store step, the hub stubbed; its calls in $T/hub
    ( hub_enabled() { :; }; hub_running() { [[ $RUN == 1 ]]; }; http_ready() { [[ $RDY == 1 ]]; }
      notify() { echo "SENT $1" >> "$T/hub"; }; discord_senders_sync() { :; }; hub_local_url() { echo http://hub; }
      hub_cfg_put() { echo "ADD" >> "$T/hub"; }
      RUN=$1 RDY=$2; apprise_up_store ) > "$T/out" 2>&1
}
state_set "$NOTIFY_URLS_STATE" $'ops\tntfy://ntfy.sh/a'; state_del "$NOTIFY_STORED_STATE"; : > "$T/hub"
us 1 1 || fail_ "up's store step runs: $(cat "$T/out")"
grep -q ADD "$T/hub" && grep -q 'SENT ops' "$T/hub" && [[ -z "$(state_get "$NOTIFY_URLS_STATE")" && -n "$(state_get "$NOTIFY_STORED_STATE")" ]] \
    || fail_ "up stores configure's URLs once the hub answers, then ops hears: $(cat "$T/hub" "$T/out")"; pass
: > "$T/hub"; us 1 1; [[ ! -s "$T/hub" ]] || fail_ "stored once: a second up sends nothing more to the hub"; pass
state_set "$NOTIFY_URLS_STATE" $'ops\tntfy://ntfy.sh/a'; state_del "$NOTIFY_STORED_STATE"; : > "$T/hub"
us 0 1; [[ ! -s "$T/hub" && -n "$(state_get "$NOTIFY_URLS_STATE")" ]] || fail_ "a hub not running yet (inside the VPN group): left for up's later call"; pass
us 1 0; [[ ! -s "$T/hub" && -n "$(state_get "$NOTIFY_URLS_STATE")" ]] && grep -q 'wire hands it' "$T/out" \
    || fail_ "a hub that does not answer: kept for wire, and said: $(cat "$T/out")"; pass
state_del "$NOTIFY_URLS_STATE"
grep -A1 'apprise_up_store   # before' mediastack.sh | grep 'leak_gate_up' >/dev/null || fail_ "up stores the URLs before the leak gate's first message"; pass

# ---- the hub locked: its configuration a file mediastack writes (Dec 2026) ----
# its API stores, shows and deletes none (403, proven on v2.2.0): an app that
# reaches it can send, never read the streams' webhook URLs or reroute alerts
grep -qx '      - APPRISE_CONFIG_LOCK=yes' services/apprise/compose.yml && grep -qx '      - APPRISE_STATEFUL_MODE=simple' services/apprise/compose.yml \
    || fail_ "the hub runs locked, one file per key"; pass
# more than one worker: a send that comes back through the hub must not wait on itself (30 s, the test box)
w=$(sed -n 's/^      - UWSGI_PROCESSES=\([0-9]*\)$/\1/p' services/apprise/compose.yml)
[[ -n "$w" ]] && (( w >= 2 )) && grep -qx '      - UWSGI_MASTER=1' services/apprise/compose.yml \
    || fail_ "the hub runs several workers (UWSGI_PROCESSES >= 2) under a master: got '${w:-none}'"; pass
! grep -nE '/(get|add|del)/' services/apprise/*.sh || fail_ "nothing of mediastack's uses the hub's configuration API (it is locked)"; pass
( CONFIG_ROOT=$T/hubcfg; ENV_FILE=$T/hub.env; printf 'CONFIG_ROOT=%s\nAPPRISE_UID=%s\nMEDIA_GROUP_GID=%s\n' "$CONFIG_ROOT" "$(id -u)" "$(id -g)" > "$ENV_FILE"
  sudo() { "$@"; }; hub_enabled() { :; }; hub_templates_sync() { echo SYNC >> "$T/sync"; }; : > "$T/sync"; svc_enabled_managed() { :; }
  [[ -z "$(hub_cfg_get)" ]] && ! hub_configured || { echo "nothing stored: empty, not configured"; exit 1; }
  hub_cfg_put $'urls:\n  - ntfy://x:\n    tag: ops'
  f=$CONFIG_ROOT/apprise/mediastack.yml
  [[ "$(stat -c %a "$f")" == 600 && "$(hub_cfg_get)" == $'urls:\n  - ntfy://x:\n    tag: ops' ]] && hub_configured && [[ -s "$T/sync" ]] \
      || { echo "YAML: its file, the hub's user's alone, read back, templates first: $(stat -c %a "$f" 2>&1)"; exit 1; }
  hub_cfg_put 'ops=ntfy://y'
  [[ ! -e "$f" && "$(hub_cfg_get)" == 'ops=ntfy://y' && "$(hub_cfg_file)" == "$CONFIG_ROOT/apprise/mediastack.cfg" ]] \
      || { echo "text: its .cfg, the .yml gone (one configuration)"; exit 1; }
  hub_cfg_put $'\n  '; [[ -z "$(hub_cfg_file)" ]] && ! hub_configured || { echo "empty: removed"; exit 1; }
  # an install from before the lock: its hash store — gzip inside, whatever its name says (the
  # hub's api/utils.py; read as text it was binary and became a removal: the test box, 6 Dec 2026) —
  # adopted once, decompressed, copied (a rollback finds it); OK only once the file reads back
  h=$CONFIG_ROOT/apprise/63; mkdir -p "$h"; old="$h/667a1d351cf25d1c1f0720bfe879a72a4935071d069d6ce81f4de2.yaml"
  want=$(printf 'urls:\n%s\n  - ntfy://z:\n      tag: ops\n%s' "$NOTIFY_MARK_BEGIN" "$NOTIFY_MARK_END")
  printf '%s\n' "$want" | gzip > "$old"; cp "$old" "$T/old.gz"
  out=$(hub_cfg_adopt 2>&1) && [[ "$(hub_cfg_get)" == "$want" ]] && cmp -s "$old" "$T/old.gz" \
      && [[ "$out" == *"now the file $CONFIG_ROOT/apprise/mediastack.yml "* && "$out" != *"binary"* ]] \
      || { echo "adopted, decompressed: $out"; exit 1; }
  out=$(hub_cfg_adopt 2>&1) && [[ -z "$out" ]] || { echo "once: $out"; exit 1; }
  # two stores: the one with mediastack's markers (read through gzip); none marked: refused, said how
  rm -f "$CONFIG_ROOT/apprise/mediastack.yml"; mkdir -p "$CONFIG_ROOT/apprise/ab"
  printf 'urls:\n  - ntfy://other\n' | gzip > "$CONFIG_ROOT/apprise/ab/$(printf '%054d' 0).yaml"
  hub_cfg_adopt >/dev/null 2>&1 && [[ "$(hub_cfg_get)" == "$want" ]] || { echo "two: ours by its markers"; exit 1; }
  rm -f "$CONFIG_ROOT/apprise/mediastack.yml"; printf 'urls:\n  - ntfy://z\n' | gzip > "$old"
  out=$( (hub_cfg_adopt) 2>&1 ) && { echo "two, none ours: refused"; exit 1; }
  [[ "$out" == *"copy yours to"* && -z "$(hub_cfg_file)" ]] || { echo "said how: $out"; exit 1; }
  # a store that is neither gzip nor text: refused, nothing written, the store kept
  rm -f "$CONFIG_ROOT/apprise/ab/"*; printf 'urls\x01\x02\x1f\x8b binary\x00 data\n' > "$old"; cp "$old" "$T/old.bin"
  out=$( (hub_cfg_adopt) 2>&1 ) && { echo "binary: refused"; exit 1; }
  [[ "$out" == *"is not text"* && "$out" == *"nothing changed"* && -z "$(hub_cfg_file)" ]] && cmp -s "$old" "$T/old.bin" \
      || { echo "binary: said, nothing written, the store kept: $out"; exit 1; }
  # text but for one NUL (bash would drop it silently, a URL changed): refused
  printf 'urls:\n  - ntfy://a\x00b\n' > "$old"
  out=$( (hub_cfg_adopt) 2>&1 ) && { echo "a NUL: refused"; exit 1; }
  [[ "$out" == *"is not text"* && -z "$(hub_cfg_file)" ]] || { echo "a NUL: said, nothing written: $out"; exit 1; }
  # a write that did not land (the file not there after it): no OK, said, the store kept
  printf '%s\n' "$want" | gzip > "$old"
  out=$( (hub_cfg_put() { :; }; hub_cfg_adopt) 2>&1 ) && { echo "unconfirmed: refused"; exit 1; }
  [[ "$out" == *"did not read back"* && "$out" != *"now the file"* ]] || { echo "unconfirmed: no OK: $out"; exit 1; }
  # what is not text never reaches the file, and never removes what is there
  hub_cfg_put $'urls:\n  - ntfy://keep'
  out=$( (hub_cfg_put $'\x01\x02\x1f') 2>&1 ) && { echo "put of binary: refused"; exit 1; }
  [[ "$out" == *"not text"* && "$(hub_cfg_get)" == $'urls:\n  - ntfy://keep' ]] || { echo "put of binary: nothing removed: $out"; exit 1; } ) > "$T/hc" 2>&1 \
    || fail_ "the hub's configuration as a file: written 600, read back, one format, removed when empty, an older store (gzip) adopted once, binary refused — $(cat "$T/hc")"; pass
# each keyed app's copy (the arrs and Prowlarr: their messages name no app): the configuration with
# the app's name in every card's footer, written with it, checked without writing, an app no longer
# enabled losing its copy, every copy gone with the configuration, the format following it
( CONFIG_ROOT=$T/keycfg; ENV_FILE=$T/key.env; printf 'CONFIG_ROOT=%s\nAPPRISE_UID=%s\nMEDIA_GROUP_GID=%s\n' "$CONFIG_ROOT" "$(id -u)" "$(id -g)" > "$ENV_FILE"
  sudo() { "$@"; }; hub_templates_sync() { :; }
  svc_enabled_managed() { printf '%s\n' prowlarr radarr seerr; }
  svc_label() { [[ "$1:$2" == radarr:mediastack.arrtype ]] && echo radarr; return 0; }
  d=$CONFIG_ROOT/apprise
  cfg=$'urls:\n  - "discord://1/tA?avatar=no&template=/config/t/plain.json&:footer=box%20%C2%B7%20ops":\n      - tag: ops\n  - "ntfy://ntfy.sh/x":\n      - tag: ops'
  hub_cfg_put "$cfg"
  [[ -f $d/mediastack.yml && -f $d/mediastack-radarr.yml && -f $d/mediastack-prowlarr.yml && ! -e $d/mediastack-seerr.yml ]] \
      || { echo "a copy for each enabled arr and Prowlarr, none for another app: $(ls "$d")"; exit 1; }
  [[ "$(stat -c %a "$d/mediastack-radarr.yml")" == 600 ]] || { echo "a copy is the hub's user's alone"; exit 1; }
  [[ "$(cat "$d/mediastack-radarr.yml")" == "${cfg/footer=box%20%C2%B7%20ops/footer=box%20%C2%B7%20ops%20%C2%B7%20radarr}" ]] \
      || { echo "radarr's copy: its name after the footer, every other line as stored: $(cat "$d/mediastack-radarr.yml")"; exit 1; }
  [[ -z "$(hub_keys_sync "$cfg" check)" ]] || { echo "current copies: nothing to do"; exit 1; }
  echo stale > "$d/mediastack-radarr.yml"; echo old > "$d/mediastack-lidarr.yml"
  [[ "$(hub_keys_sync "$cfg" check)" == "radarr lidarr" && "$(cat "$d/mediastack-radarr.yml")" == stale && -e $d/mediastack-lidarr.yml ]] \
      || { echo "check: a stale copy and an app no longer enabled named, nothing written"; exit 1; }
  [[ "$(hub_keys_sync "$cfg")" == "radarr lidarr" && ! -e $d/mediastack-lidarr.yml && "$(cat "$d/mediastack-radarr.yml")" != stale ]] \
      || { echo "sync: the stale copy rewritten, the other app's removed"; exit 1; }
  hub_cfg_put 'ops=discord://1/tA?:footer=box'
  [[ "$(cat "$d/mediastack-prowlarr.cfg")" == 'ops=discord://1/tA?:footer=box%20%C2%B7%20prowlarr' && ! -e $d/mediastack-prowlarr.yml ]] \
      || { echo "a text-format configuration: text-format copies, the YAML ones gone: $(ls "$d")"; exit 1; }
  hub_cfg_put ''
  [[ -z "$(find "$d" -maxdepth 1 -type f)" ]] || { echo "nothing stored: no copy left: $(ls "$d")"; exit 1; } ) > "$T/kc" 2>&1 \
    || fail_ "each keyed app's copy of the configuration — $(cat "$T/kc")"; pass
( env_get() { [[ "$1" == BRAND_HOST ]] && echo "$BH"; return 0; }; hostname() { echo box7; }
  BH=""; [[ "$(notify_footer ops)" == "box7 · ops" ]] || { echo "unset: the short hostname: $(notify_footer ops)"; exit 1; }
  BH="Media Hall"; [[ "$(notify_footer users)" == "Media Hall · users" ]] || { echo "BRAND_HOST: yours: $(notify_footer users)"; exit 1; } ) > "$T/bh" 2>&1 \
    || fail_ "a card's footer names the host as BRAND_HOST says, else its hostname — $(cat "$T/bh")"; pass
grep -B1 'if hub_enabled; then hub_cfg_adopt; fi' mediastack.sh | grep '# before the hub starts locked' >/dev/null \
    && [[ "$(awk '/^cmd_up\(\)/,/^}/' mediastack.sh | grep -n 'hub_cfg_adopt\|DC up -d' | awk 'NR == 1')" == *hub_cfg_adopt* ]] \
    || fail_ "up adopts an older store before anything starts"; pass

# ---- doctor tells ops when its problems change, weekly while they stand ----
(
    STATE_DIR=$(mktemp -d); SENT=$(mktemp)
    notify() { printf '%s|%s|%s\n%s\n--\n' "$1" "$2" "$4" "$3" >> "$SENT"; }
    info() { :; }
    told() { grep -c '^ops|' "$SENT" || true; }
    probs() { D_FAIL_LINES=("$@"); D_FAILS=$#; }
    probs "radarr: No indexers" "sonarr: No indexers" "disk /srv: 1.0GiB free of 94GiB (1%)"
    doctor_tell_ops
    [[ $(told) == 1 ]] && grep -q '^ops|Doctor: 3 problem(s)|failure$' "$SENT" && grep -q '^- disk /srv: 1.0GiB free' "$SENT" \
        || fail_ "the first time: ops hears the problems, listed: $(cat "$SENT")"; pass
    probs "radarr: No indexers" "sonarr: No indexers" "disk /srv: 0.9GiB free of 94GiB (0%)"
    doctor_tell_ops; [[ $(told) == 1 ]] || fail_ "the same problems, numbers moved: not again"; pass
    echo $(( EPOCHSECONDS - DOCTOR_REMIND_EVERY - 1 )) > "$STATE_DIR/doctor-told-at"
    doctor_tell_ops; [[ $(told) == 2 ]] || fail_ "a week later: told again"; pass
    probs "radarr: No indexers"
    doctor_tell_ops; [[ $(told) == 3 ]] || fail_ "a different set: told at once"; pass
    probs
    doctor_tell_ops; [[ $(told) == 4 ]] && grep -q '^ops|Doctor: all clear|info$' "$SENT" || fail_ "all fixed: ops hears all clear"; pass
    doctor_tell_ops; [[ $(told) == 4 ]] || fail_ "clear again: nothing more"; pass
    mapfile -t many < <(seq -f 'problem %g' 1 13); probs "${many[@]}"; : > "$SENT"
    doctor_tell_ops; grep -q '^- problem 10$' "$SENT" && ! grep -q '^- problem 11$' "$SENT" && grep -q '^…and 3 more$' "$SENT" \
        || fail_ "at most 10 listed, the rest counted: $(cat "$SENT")"; pass
    # a report the hub did not deliver (the internet down): not remembered, sent again by the next run
    rm -f "$STATE_DIR"/doctor-told*; : > "$SENT"; DOWN=1
    notify() { printf '%s|%s|%s\n%s\n--\n' "$1" "$2" "$4" "$3" >> "$SENT"; NOTIFY_UNDELIVERED=$DOWN; }
    probs "this box does not reach the internet"
    doctor_tell_ops; doctor_tell_ops
    [[ $(told) == 2 && -z "$(state_get doctor-told)" ]] || fail_ "undelivered: tried again by the next run, nothing remembered: $(cat "$SENT")"; pass
    DOWN=0; doctor_tell_ops; doctor_tell_ops
    [[ $(told) == 3 && -n "$(state_get doctor-told)" ]] || fail_ "delivered once the hub could: remembered, not sent again: $(cat "$SENT")"; pass
    DOWN=1; probs; doctor_tell_ops
    [[ -n "$(state_get doctor-told)" ]] || fail_ "an all clear not delivered: what was told is kept, so it is tried again"; pass
    DOWN=0; doctor_tell_ops
    [[ -z "$(state_get doctor-told)" && $(grep -c '^ops|Doctor: all clear' "$SENT") == 2 ]] || fail_ "the all clear sent again, delivered: forgotten: $(cat "$SENT")"; pass
    rm -rf "$STATE_DIR" "$SENT"
)
checks=$((checks + 11))
# the timer's run tells ops and succeeds (a non-zero exit would also set off unit-failed); a manual run still fails
grep -qF '"mediastack-doctor|Mediastack scheduled doctor|doctor --scheduled|DOCTOR_SCHEDULE|' lib/backup.sh \
    && grep -q '(( scheduled )) || exit 1' <(awk '/^cmd_doctor\(\)/,/^}/' lib/doctor.sh) \
    && grep -q 'doctor_tell_ops' <(awk '/^cmd_doctor\(\)/,/^}/' lib/doctor.sh) \
    || fail_ "doctor --scheduled from its timer exits 0 with problems; by hand, 1"; pass

# ---- notify test all: every stream, as no stream does (the panel's choice can't be empty) ----
[[ "$( notify_test() { echo "ARGS[$*]"; }; cmd_notify test all )" == "ARGS[]" && "$( notify_test() { echo "ARGS[$*]"; }; cmd_notify test users )" == "ARGS[users]" ]] \
    || fail_ "notify test all tests every stream; a named one stays itself"; pass
# ---- notify test: a stream with no URL is said as that, never as the hub's answer (found live, 15 Dec 2026) ----
nt=$( ( notify_need_hub() { :; }; notify_test_apps() { :; }; notify_record() { :; }
        NOTIFY_CFG_OPS=$(NOTIFY_MODEL=$'ops\tdiscord://1/x' NOTIFY_YOURS=""; notify_cfg_render)   # ops set, users not
        hub_cfg_get() { printf '%s\n' "$NOTIFY_CFG_OPS"; }
        hub_send() { echo "SENT $1" >&2; printf '200\t{}\n'; }
        notify_test; echo "rc=$?" ) 2>&1 )
[[ "$nt" == *"SENT ops"* && "$nt" != *"SENT users"* && "$nt" == *"users: no URL — nothing to test; set one: ./mediastack.sh notify set users"* && "$nt" == *"rc=0"* ]] \
    || fail_ "notify test: ops sent, users (no URL) said and not sent, no failure: $nt"; pass
nt=$( ( notify_need_hub() { :; }; notify_stream_ok() { :; }; notify_record() { :; }; hub_cfg_get() { :; }; hub_send() { echo SENT; }
        notify_test users; echo "rc=$?" ) 2>&1 )
[[ "$nt" == *"users: no URL"* && "$nt" != *SENT* && "$nt" == *"rc=1"* ]] || fail_ "notify test users with no URL: said, cannot pass: $nt"; pass
# ---- notify test: every app that sends to the hub itself is asked for its own test, found by its name ----
( svc_enabled_managed() { printf '%s\n' sonarr seerr; }
  seerr_notify_test() { echo SEERR >> "$T/apptests"; }
  : > "$T/apptests"; notify_test_apps
  [[ "$(cat "$T/apptests")" == SEERR ]] ) || fail_ "notify test asks Seerr for its own test (seerr_notify_test, its folder)"; pass
( svc_enabled_managed() { printf '%s\n' ghost; }
  eval 'ghost_notify_test() { return 1; }'
  ! notify_test_apps ) || fail_ "an app's failed own test fails notify test"; pass
# a failed test (a stream's, or an app's own) exits 1 after its FAIL line — never as a crash
# (found live 6 Dec 2026: "ERROR unhandled failure (exit 1) at lib/notify.sh:240")
for sub in "test" "test ops" "set ops"; do
    # a process of its own, as a run is: set -E and the ERR trap from the entrypoint, no caller's || around it
    rc=0; out=$(bash -c 'source "$1"; shift
        notify_test() { return 1; }; notify_stream_ok() { :; }; notify_set() { notify_test "$1"; }
        cmd_notify "$@"' _ "$lib" $sub 2>&1) || rc=$?   # $sub unquoted: the sub-command and its stream, as typed
    [[ $rc == 1 && "$out" != *"unhandled failure"* ]] || fail_ "notify $sub: a failed test exits 1, no crash report (rc=$rc): $out"
done; pass
[[ "$(grep -cE 'seerr_[a-z_]+\(\)|SEERR_' lib/notify.sh || true)" == 0 ]] || fail_ "lib/notify.sh holds none of Seerr's parts (services/seerr/): $(grep -nE 'seerr_|SEERR_' lib/notify.sh)"; pass

echo "OK notify: $checks checks"
