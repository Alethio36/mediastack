#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-hub-apps.sh — the apps that speak Apprise themselves send to the hub
# (Dec 2026): LazyLibrarian (services/lazylibrarian), Bazarr (services/bazarr)
# and Audiobookshelf (services/audiobookshelf), each through the hub's own
# address for a stream (hub_apprise_url, services/apprise/hub.sh):
#   * LazyLibrarian: two entries of mediastack's, found by name in its Apprise
#     list; a new one takes a free index, yours are never taken (its write into
#     config.ini and the read-back are test-wire's)
#   * Bazarr: its "Apprise API" row pointed at the hub, read back; a URL of
#     yours untouched; refused, missing or dry: said, nothing claimed
#   * Audiobookshelf: its Apprise address the hub's, an entry per event, read
#     back; re-pointed when the hub moved; an address of yours untouched; its
#     own test through the hub (`notify test`)
# Sources the real entrypoint (minus its last line, main "$@"); the apps' APIs
# are stubs over a JSON file each.
#
#   scripts/test-hub-apps.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

STATE_DIR=$T/state; mkdir -p "$STATE_DIR"
HUB=1; hub_enabled() { (( HUB )); }
ADDR=apprise:8000; svc_addr() { echo "$ADDR"; }; HUBVPN=0
sudo() { "$@"; }
hr() { :; }
fresh() { WIRE_FAILS=0; WIRE_FAIL_LIST=(); : > "$T/calls"; }

# ---- the hub's address, and what mediastack wrote ----
[[ "$(hub_apprise_url users)" == "apprise://apprise:8000/mediastack?tags=users" ]] || fail_ "the hub's Apprise URL: $(hub_apprise_url users)"; pass
hub_apprise_ours "apprise://10.0.0.9:8000/mediastack?tags=ops" && ! hub_apprise_ours "apprise://x:8000/mine?tags=ops" \
    && ! hub_apprise_ours "ntfy://x/mediastack?tags=ops" && ! hub_apprise_ours "apprise://x/mediastack?tags=ops&x=1" \
    || fail_ "mediastack's own URL known at any address, nothing else taken for it"; pass

# ---- LazyLibrarian: where its two entries go ----
ll_ini() { echo "$T/ll.ini"; }
slots() { ll_apprise_slots | tr '\n' ' '; }
: > "$T/ll.ini"
[[ "$(slots)" == "0 1 " ]] || fail_ "no entries: the first two indexes — $(slots)"; pass
cat > "$T/ll.ini" <<'INI'
[GENERAL]
ebook_dir = /books

[APPRISE_0]
dispname = My phone
url = ntfy://x

[APPRISE_2]
dispname = Apprise
url =

[APPRISE_3]
dispname = Half made
url =
INI
[[ "$(slots)" == "1 2 " ]] || fail_ "yours kept (one with a URL, one you named), a free index and the empty default taken — $(slots)"; pass
printf '\n[APPRISE_5]\ndispname = mediastack-users\nurl = apprise://old:8000/mediastack?tags=users\n' >> "$T/ll.ini"
[[ "$(slots)" == "1 5 " ]] || fail_ "ours found by name, where it is — $(slots)"; pass
ll_hub_settings > "$T/llh"
grep -qx $'APPRISE_5\turl\tapprise://apprise:8000/mediastack?tags=users' "$T/llh" \
    && grep -qx $'APPRISE_5\tdownload\t1' "$T/llh" && grep -qx $'APPRISE_5\tsnatch\t0' "$T/llh" \
    && grep -qx $'APPRISE_1\tdispname\tmediastack-ops' "$T/llh" && grep -qx $'APPRISE_1\tsnatch\t1' "$T/llh" \
    && grep -qx $'APPRISE_1\turl\tapprise://apprise:8000/mediastack?tags=ops' "$T/llh" && [[ "$(wc -l < "$T/llh")" == 8 ]] \
    || fail_ "grabs and failures to ops, a book filed to the household, the hub's address now: $(cat "$T/llh")"; pass
! grep -q 'APPRISE_[023]' "$T/llh" || fail_ "your entries are not written"; pass
[[ -z "$(HUB=0 ll_hub_settings)" ]] || fail_ "no hub: no entries"; pass

# ---- Bazarr: its "Apprise API" row ----
BZ=$T/bz.json; BZ_REFUSE=0
scurl() {
    local a post=""
    for a in "$@"; do [[ "$a" == notifications-providers=* ]] && post=${a#*=}; done
    if [[ -n "$post" ]]; then
        echo POST >> "$T/calls"; (( BZ_REFUSE )) || jq -c '{name, enabled, url}' <<<"$post" > "$BZ"; echo 204; return 0
    fi
    if [[ -s "$BZ" ]]; then jq -c '{notifications: {providers: [{name: "Discord", enabled: false, url: ""}, .]}}' "$BZ"
    else echo '{"notifications": {"providers": [{"name": "Discord", "enabled": false, "url": ""}]}}'; fi
}
row() { printf '{"name": "Apprise API", "enabled": %s, "url": "%s"}\n' "$1" "$2" > "$BZ"; }
bz() { fresh; bazarr_hub K http://b > "$T/out" 2>&1; echo "fails=$WIRE_FAILS posts=$(grep -c POST "$T/calls")"; }
OPS="apprise://apprise:8000/mediastack?tags=ops"
row false ""
[[ "$(bz)" == "fails=0 posts=1" && "$(jq -r '"\(.enabled) \(.url)"' "$BZ")" == "true $OPS" ]] && grep -q 'now tells the hub' "$T/out" \
    || fail_ "bazarr: its row on and pointed at the hub, read back — $(cat "$T/out")"; pass
[[ "$(bz)" == "fails=0 posts=0" ]] && grep -q 'OK bazarr: tells the hub' "$T/out" || fail_ "bazarr: current: nothing written — $(cat "$T/out")"; pass
[[ "$(ADDR=10.9.9.9:8000 bz)" == "fails=0 posts=1" && "$(jq -r .url "$BZ")" == "apprise://10.9.9.9:8000/mediastack?tags=ops" ]] \
    || fail_ "bazarr: the hub moved (a VPN toggle): its row follows"; pass
row true "ntfy://mine"
[[ "$(bz)" == "fails=0 posts=0" && "$(jq -r .url "$BZ")" == "ntfy://mine" ]] && grep -q 'untouched' "$T/out" \
    || fail_ "bazarr: a URL of yours in the row: untouched — $(cat "$T/out")"; pass
row false ""; BZ_REFUSE=1
[[ "$(bz)" == "fails=1 posts=1" ]] && grep -q 'did not take the hub' "$T/out" || fail_ "bazarr: refused: a failure, the URL to set by hand — $(cat "$T/out")"; pass
BZ_REFUSE=0; rm -f "$BZ"
[[ "$(bz)" == "fails=1 posts=0" ]] && grep -q "no 'Apprise API' notification provider" "$T/out" || fail_ "bazarr: no such row: a failure, nothing sent — $(cat "$T/out")"; pass
row false ""
[[ "$(WIRE_DRY=1 bz)" == "fails=0 posts=0" ]] && grep -q 'would: bazarr: tell the hub' "$T/out" || fail_ "bazarr: dry: said, nothing written — $(cat "$T/out")"; pass
[[ "$(HUB=0 bz)" == "fails=0 posts=0" ]] && grep -q 'tells no one' "$T/out" || fail_ "bazarr: no hub: said, nothing written"; pass
grep -qxP 'want\tnotifications' services/bazarr/wire.tsv && [[ "$(declare -f bazarr_notifications_connect)" == *bazarr_hub* ]] \
    || fail_ "bazarr sets its notifications (the notifications relation: wire's loop runs its connect)"; pass

# ---- Audiobookshelf: its Apprise address and an entry per event ----
ABS=$T/abs.json; ABS_REFUSE=0
abs_api() { # METHOD PATH TOKEN [JSON] — its notification API over $ABS
    local t; t=$(mktemp)
    echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /api/notifications") cat "$ABS" ;;
        "PATCH /api/notifications") (( ABS_REFUSE )) && return 1; jq --argjson b "$4" '.settings += $b' "$ABS" > "$t" && mv "$t" "$ABS" ;;
        "POST /api/notifications") jq --argjson b "$4" --arg id "n$(jq '.settings.notifications | length' "$ABS")" \
                                       '.settings.notifications += [$b + {id: $id}]' "$ABS" > "$t" && mv "$t" "$ABS"; cat "$ABS" ;;
        # as it does: the entry found by the id in the body (the path's is not read), 200 whatever it found
        "PATCH /api/notifications/"*) jq --argjson b "$4" '(.settings.notifications[] | select(.id == ($b.id // "-"))) |= . + $b' "$ABS" > "$t" \
                                       && mv "$t" "$ABS"; cat "$ABS" ;;
        "GET /api/notifications/"*/test) echo OK ;;
        *) echo "unexpected: $1 $2"; return 1 ;;
    esac
    rm -f "$t"
}
abs_fresh() { # its settings as a fresh install has them, and one entry of yours
    # its real shape (utils/notifications.js): each event's wording under defaults {title, body}
    jq -n '{data: {events: [{name: "onPodcastEpisodeDownloaded", defaults: {title: "New {{podcastTitle}} Episode!", body: "{{episodeTitle}} has been added"}, testData: {}},
                            {name: "onBackupCompleted", defaults: {title: "Backup Completed", body: "b"}, testData: {}},
                            {name: "onBackupFailed", defaults: {title: "Backup Failed", body: "f"}, testData: {errorMsg: "x"}},
                            {name: "onRSSFeedFailed", defaults: {title: "RSS Feed Failed", body: "r"}, testData: {}},
                            {name: "onRSSFeedDisabled", defaults: {title: "RSS Feed Disabled", body: "d"}, testData: {}},
                            {name: "onTest", defaults: {title: "Test Notification on Abs {{version}}", body: "t"}, testData: {version: "v2"}}]},
            settings: {appriseApiUrl: null, notifications: [{id: "u1", eventName: "onBackupCompleted", urls: ["ntfy://mine"], enabled: true}]}}' > "$ABS"
    rm -f "$STATE_DIR"/*
}
ab() { fresh; abs_hub TOK > "$T/out" 2>&1; echo "fails=$WIRE_FAILS writes=$(grep -cvE '^GET' "$T/calls")"; }
ours() { jq -r --arg e "$1" '.settings.notifications[] | select(.eventName == $e and .id != "u1") | "\(.urls | join(",")) \(.enabled) \(.titleTemplate)"' "$ABS"; }
abs_fresh
[[ "$(ab)" == "fails=0 writes=6" && "$(jq -r .settings.appriseApiUrl "$ABS")" == "http://apprise:8000/notify" ]] && grep -q 'now tells the hub' "$T/out" \
    || fail_ "audiobookshelf: the hub its address, five entries made, read back — $(cat "$T/out"; cat "$T/calls")"; pass
[[ "$(ours onTest)" == "$OPS true Test Notification on Abs {{version}}" ]] || fail_ "audiobookshelf: its test event to ops, in its own wording (a test that reads as one)"; pass
[[ "$(ours onPodcastEpisodeDownloaded)" == "apprise://apprise:8000/mediastack?tags=users true New {{podcastTitle}} Episode!" \
   && "$(ours onBackupFailed)" == "$OPS true Backup Failed" && "$(ours onRSSFeedDisabled)" == "$OPS true RSS Feed Disabled" ]] \
    || fail_ "audiobookshelf: a podcast episode to the household, the failures to ops, in its own wording — $(jq -c .settings.notifications "$ABS")"; pass
[[ -z "$(ours onBackupCompleted)" && "$(jq -c '.settings.notifications[] | select(.id == "u1") | .urls' "$ABS")" == '["ntfy://mine"]' ]] \
    || fail_ "audiobookshelf: your entry untouched, no entry of ours for a backup completed"; pass
[[ "$(ab)" == "fails=0 writes=0" ]] && grep -q 'OK audiobookshelf: tells the hub' "$T/out" || fail_ "audiobookshelf: current: nothing written — $(cat "$T/calls")"; pass
[[ "$(ADDR=10.9.9.9:8000 ab)" == "fails=0 writes=6" && "$(jq -r .settings.appriseApiUrl "$ABS")" == "http://10.9.9.9:8000/notify" \
   && "$(ours onBackupFailed)" == "apprise://10.9.9.9:8000/mediastack?tags=ops true Backup Failed" ]] && ! grep -q '^POST' "$T/calls" \
    || fail_ "audiobookshelf: the hub moved: its address and each entry follow, none made twice — $(cat "$T/calls")"; pass
# entries an earlier wire made without wording (their sends empty, refused by the hub: the test box,
# 6 Dec 2026): given their wording, nothing made twice; wording you set stays
ours() { jq -r --arg e "$1" '.settings.notifications[] | select(.eventName == $e and .id != "u1") | "\(.urls | join(",")) \(.enabled) \(.titleTemplate)"' "$ABS"; }
abs_fresh; ab >/dev/null
jq '(.settings.notifications[] | select(.id != "u1")) |= (.titleTemplate = null | .bodyTemplate = null)
    | (.settings.notifications[] | select(.eventName == "onRSSFeedFailed")) |= (.titleTemplate = "Mine" | .bodyTemplate = "my body")' "$ABS" > "$T/a" && mv "$T/a" "$ABS"
[[ "$(ab)" == "fails=0 writes=4" && "$(ours onBackupFailed)" == "$OPS true Backup Failed" && "$(ours onRSSFeedFailed)" == "$OPS true Mine" ]] \
    && ! grep -q '^POST' "$T/calls" || fail_ "audiobookshelf: entries without wording given theirs, yours kept — $(cat "$T/calls"; jq -c .settings.notifications "$ABS")"; pass
abs_fresh; jq '(.data.events[] | select(.name == "onBackupFailed")) |= del(.defaults)' "$ABS" > "$T/a" && mv "$T/a" "$ABS"
[[ "$(ab)" == fails=1* ]] && grep -q 'no wording for it' "$T/out" || fail_ "audiobookshelf: an event without wording: a failure, never an empty entry — $(cat "$T/out")"; pass
abs_fresh; jq '.settings.appriseApiUrl = "http://mine:8000/notify"' "$ABS" > "$T/a" && mv "$T/a" "$ABS"
[[ "$(ab)" == "fails=0 writes=0" ]] && grep -q 'an Apprise address of yours' "$T/out" || fail_ "audiobookshelf: an address of yours: untouched — $(cat "$T/out")"; pass
abs_fresh; jq 'del(.data.events[] | select(.name == "onRSSFeedDisabled"))' "$ABS" > "$T/a" && mv "$T/a" "$ABS"
[[ "$(ab)" == fails=1* ]] && grep -q 'has no onRSSFeedDisabled event' "$T/out" || fail_ "audiobookshelf: an event it no longer has: a failure — $(cat "$T/out")"; pass
abs_fresh; ABS_REFUSE=1
[[ "$(ab)" == "fails=1 writes=1" ]] && grep -q 'refused the hub' "$T/out" || fail_ "audiobookshelf: its address refused: a failure, nothing more — $(cat "$T/out")"; pass
ABS_REFUSE=0; abs_fresh
[[ "$(WIRE_DRY=1 ab)" == "fails=0 writes=0" ]] && grep -q 'would: audiobookshelf: tell the hub' "$T/out" || fail_ "audiobookshelf: dry: said, nothing written"; pass
[[ "$(HUB=0 ab)" == "fails=0 writes=0" ]] && grep -q 'tells no one' "$T/out" || fail_ "audiobookshelf: no hub: said, nothing written"; pass
# the hub behind the VPN (gluetun's namespace, the backend alone): out of its reach on the notify link
vpn_effective() { case "$1" in apprise) (( HUBVPN )) ;; audiobookshelf) (( ${ABSVPN:-0} )) ;; *) false ;; esac && echo true || echo false; }
abs_fresh
[[ "$(HUBVPN=1 ab)" == "fails=0 writes=0" ]] && grep -q 'the hub is behind the VPN, out of its reach' "$T/out" \
    || fail_ "audiobookshelf: a hub behind the VPN: said, nothing written — $(cat "$T/out")"; pass
[[ "$(HUBVPN=0 ab)" == "fails=0 writes=6" ]] || fail_ "audiobookshelf: the hub outside the VPN: wired"; pass
abs_fresh; [[ "$(HUBVPN=1 ABSVPN=1 ab)" == "fails=0 writes=6" ]] || fail_ "audiobookshelf: both behind the VPN (one namespace): wired"; pass
unset -f vpn_effective
# `notify test`: its own test event, so it reads as a test — never a failed backup's sample (the test box, Dec 2026)
abs_fresh; ab >/dev/null
c_state() { echo running; }; svc_cname() { echo "mediastack-$1"; }; abs_login() { echo TOK; }
fresh; id=$(jq -r '.settings.notifications[] | select(.eventName == "onTest") | .id' "$ABS")
audiobookshelf_notify_test > "$T/out" 2>&1 && grep -qx "GET /api/notifications/$id/test" "$T/calls" && grep -q 'should arrive on ops' "$T/out" \
    || fail_ "audiobookshelf: notify test asks its own test through the hub — $(cat "$T/out" "$T/calls")"; pass
grep -qxP 'want\tnotifications' services/audiobookshelf/wire.tsv && [[ "$(declare -f audiobookshelf_notifications_connect)" == *abs_hub* ]] \
    || fail_ "audiobookshelf sets its notifications (the notifications relation: wire's loop runs its connect)"; pass

echo "test-hub-apps: $checks checks passed"
