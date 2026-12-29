#!/usr/bin/env bash
# services/audiobookshelf/audiobookshelf.sh — Audiobookshelf's API client,
# portal sign-in (OIDC) and its `wire audiobookshelf` role.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

audiobookshelf_logins() { printf "Audiobookshelf's root\tABS_ADMIN_USER\tABS_ADMIN_PASSWORD\treserve\n"; }   # lib/logins.sh

# ---- Audiobookshelf: the stack's own root account, then sign-in through the portal ----
abs_url() { svc_local_url audiobookshelf; }
abs_api() { # abs_api METHOD PATH TOKEN [json] -> body; rc from HTTP
    local out code
    out=$(scurl -sS -m 20 -X "$1" -H "Content-Type: application/json" ${3:+-H "Authorization: Bearer $3"} \
          ${4:+-d "$4"} -w '\n%{http_code}' "$(abs_url)$2" 2>&1) || { api_timed_out $? && api_unanswered "$1" 20 || echo "$out"; return 1; }
    code=${out##*$'\n'}; echo "${out%$'\n'*}"
    [[ "$code" =~ ^2 ]]
}

abs_login() { # abs_login [USER PASS] -> a token for the stack's root account (or USER); rc 1, the reason in its place — the one way in (wire, people-sync, link-account, rotation)
    local u=${1-$(env_get ABS_ADMIN_USER)} p=${2-$(env_get ABS_ADMIN_PASSWORD)} out tok
    out=$(abs_api POST /login "" "$(jq -cn --arg u "$u" --arg p "$p" '{username:$u, password:$p}')") \
        || { echo "audiobookshelf rejected the root login from .env: $(oneline "$out")"; return 1; }
    tok=$(jq -r '.user.accessToken // .user.token // empty' <<<"$out")
    [[ -n "$tok" ]] || { echo "audiobookshelf's login returned no token"; return 1; }
    echo "$tok"
}

abs_oidc_want() { # the sign-in settings mediastack manages in Audiobookshelf (JSON)
    local base issuer
    base=$(authentik_portal); issuer=$(authentik_oidc_issuer audiobookshelf)
    jq -cn --arg b "$base" --arg i "$issuer" --arg s "$(env_get AUTHENTIK_ABS_CLIENT_SECRET)" --arg t "$(env_get PORTAL_TITLE)" '{
        authActiveAuthMethods: ["local", "openid"],
        authOpenIDIssuerURL: $i,
        authOpenIDAuthorizationURL: ($b + "/application/o/authorize/"),
        authOpenIDTokenURL: ($b + "/application/o/token/"),
        authOpenIDUserInfoURL: ($b + "/application/o/userinfo/"),
        authOpenIDJwksURL: ($i + "jwks/"),
        authOpenIDLogoutURL: ($i + "end-session/"),
        authOpenIDClientID: "mediastack-audiobookshelf",
        authOpenIDClientSecret: $s,
        authOpenIDTokenSigningAlgorithm: "RS256",
        authOpenIDButtonText: ("Log in with " + $t),
        authOpenIDAutoRegister: true,
        # its role from the portal at every sign-in (the claim the portal sends:
        # its blueprint, scope-abs-role) — an admin is one from the first visit
        authOpenIDGroupClaim: "mediastack_abs_role",
        # its login page goes straight to the portal; the password form (the
        # root account: the script and the way in with the portal down) stays
        # behind /audiobookshelf/login?autoLaunch=0 — removing "local" instead
        # would switch off POST /login, which wire signs in with
        authOpenIDAutoLaunch: true,
        # no matching: by username it links a portal sign-in to any unlinked
        # account of that name, the root account included (sign up as its name
        # and you are root). Accounts are made on first sign-in, linked by sub.
        authOpenIDMatchExistingBy: null,
        authOpenIDMobileRedirectURIs: ["audiobookshelf://oauth"],
        # its own subdomain: no subfolder. Unset, Audiobookshelf builds its
        # callback as "undefined/auth/openid/callback" (found live)
        authOpenIDSubfolderForRedirectURLs: "" }'
}

abs_oidc_holds() { # abs_oidc_holds CURRENT-JSON WANT-JSON -> 0 when every managed setting is as wanted
    jq -e --argjson w "$2" '. as $c | $w | to_entries | all(.value == $c[.key])' <<<"$1" >/dev/null 2>&1
}

abs_oidc() { # Audiobookshelf signs people in through the portal (its own login stays for the stack's root account)
    local tok="$1" cur want
    cur=$(abs_api GET /api/auth-settings "$tok") || { wfail "audiobookshelf: its sign-in settings are unreadable"; return 1; }
    want=$(abs_oidc_want)
    if abs_oidc_holds "$cur" "$want"; then
        ok "audiobookshelf: sign-in through the portal"; return 0
    fi
    w_would "audiobookshelf: sign in through the portal (accounts made on first sign-in, never matched to an existing one)" || return 0
    abs_api PATCH /api/auth-settings "$tok" "$want" >/dev/null || { wfail "audiobookshelf rejected its sign-in settings"; return 1; }
    # it answers 200 while skipping a value it doesn't accept: read back
    cur=$(abs_api GET /api/auth-settings "$tok") || { wfail "audiobookshelf: its sign-in settings are unreadable after the change"; return 1; }
    abs_oidc_holds "$cur" "$want" || { wfail "audiobookshelf did not keep these sign-in settings: $(jq -r --argjson w "$want" '. as $c | $w | to_entries | map(select(.value != $c[.key]) | .key) | join(", ")' <<<"$cur")"; return 1; }
    ok "audiobookshelf: sign-in through the portal set up"
}

abs_root_rotate() { # abs_root_rotate NEW-PASSWORD — root's password, and with it every root session ends
    # Audiobookshelf ends a user's sessions only on a password change (not on
    # an unlink): refresh sessions go at once, an issued access token lasts
    # its hour. rc 1 after printing why.
    local new="$1" user old out tok
    user=$(env_get ABS_ADMIN_USER); old=$(env_get ABS_ADMIN_PASSWORD)
    [[ -n "$user" && -n "$old" ]] || { fail "no Audiobookshelf root login in .env — run: ./mediastack.sh wire audiobookshelf"; return 1; }
    tok=$(abs_login "$user" "$old") || { fail "$tok"; return 1; }
    out=$(abs_api PATCH /api/me/password "$tok" "$(jq -cn --arg c "$old" --arg n "$new" '{password:$c, newPassword:$n}')") \
        || { fail "audiobookshelf refused the password change: $(oneline "$out")"; return 1; }
    env_set ABS_ADMIN_PASSWORD "$new"   # changed: the new one is the truth from here, verified or not
    out=$(abs_login "$user" "$new") \
        || { fail "audiobookshelf's root password changed (stored in .env), but signing in with it failed: $out"; return 1; }
    return 0
}

abs_root_unlink() { # the root account is the stack's, never a portal identity — undo a link a username match made
    local tok="$1" out id
    out=$(abs_api GET /api/users "$tok") || { wfail "audiobookshelf: users unreadable"; return 0; }
    for id in $(jq -r '.users[] | select(.type == "root" and .hasOpenIDLink == true) | .id' <<<"$out"); do
        w_would "audiobookshelf: unlink the root account from the portal identity it was matched to, and rotate its password (ends every root session)" || continue
        abs_api PATCH "/api/users/$id/openid-unlink" "$tok" >/dev/null \
            || { wfail "audiobookshelf refused to unlink its root account from the portal — unlink it in its UI (Users → root)"; return 0; }
        if abs_root_rotate "$(gen_secret 24)"; then
            wfail "audiobookshelf: its root account had been linked to a portal sign-in (a username match) — unlinked, and its password rotated: every root session has ended (a page already open keeps working up to an hour). Someone may have signed in as root: check authentik's events for logins to Audiobookshelf"
        else
            wfail "audiobookshelf: its root account had been linked to a portal sign-in — unlinked, but its password was NOT rotated, so anyone signed in as root stays signed in: ./mediastack.sh set-credentials audiobookshelf"
        fi
    done
    return 0
}

abs_admin_sync() { # portal-linked accounts follow the admin group between sign-ins (each sign-in sets it too: its group claim); the root account (the stack's) is never touched
    local tok="$1" out admins u want
    out=$(signin_admins) || { wfail "authentik: the $PORTAL_ADMIN group is unreadable — Audiobookshelf rights not synced: $(oneline "$out")"; return 0; }
    admins=" $(jq -r '[.results[].username] | join(" ")' <<<"$out") "
    out=$(abs_api GET /api/users "$tok") || { wfail "audiobookshelf: users unreadable"; return 0; }
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        # the portal decides, as its sign-in does (a guest set by hand is user again at the next sign-in)
        if [[ "$admins" == *" $(jq -r '.username' <<<"$u") "* ]]; then want="admin"; else want="user"; fi
        [[ "$(jq -r '.type' <<<"$u")" == "$want" ]] && continue
        w_would "audiobookshelf: $(jq -r '.username' <<<"$u") becomes $want" || continue
        abs_api PATCH "/api/users/$(jq -r '.id' <<<"$u")" "$tok" "$(jq -cn --arg t "$want" '{type:$t}')" >/dev/null \
            && ok "audiobookshelf: $(jq -r '.username' <<<"$u") is $want" || wfail "audiobookshelf rejected the change for $(jq -r '.username' <<<"$u")"
    done < <(jq -c '.users[] | select(.hasOpenIDLink == true and .type != "root")' <<<"$out")
    return 0
}

audiobookshelf_wire() { # wire's setup (lib/wire.sh): its root account made, signed in (audiobookshelf_session), its portal sign-in; its hub entry is its connect
    hr "wire: audiobookshelf"
    svc_enabled audiobookshelf || { info "audiobookshelf not enabled — skipped"; wire_halt; return 0; }
    wire_gate audiobookshelf || { wire_halt; return 0; }
    http_ready audiobookshelf "$(abs_url)/healthcheck" '^2' || { wire_halt; return 0; }
    local st user pass out tok
    st=$(abs_api GET /status "") || { wfail "audiobookshelf: status unreadable"; wire_halt; return 0; }
    user=$(env_get ABS_ADMIN_USER); pass=$(env_get ABS_ADMIN_PASSWORD)
    if [[ "$(jq -r '.isInit' <<<"$st")" != true ]]; then
        w_would "create Audiobookshelf's root account — the stack's own (see: credentials)" || { wire_halt; return 0; }
        [[ -n "$user" && -n "$pass" ]] \
            || { wfail "audiobookshelf's root login is not in .env (ABS_ADMIN_USER / ABS_ADMIN_PASSWORD) — ./mediastack.sh up records one, then re-run wire"; wire_halt; return 0; }
        abs_api POST /init "" "$(jq -cn --arg u "$user" --arg p "$pass" '{newRoot:{username:$u, password:$p}}')" >/dev/null \
            || { wfail "audiobookshelf refused its first-run setup"; wire_halt; return 0; }
        ok "audiobookshelf: root account '$user' created (the stack's own — people sign in with their own accounts)"
    elif [[ -z "$user" || -z "$pass" ]]; then
        wfail "audiobookshelf was set up by hand and its root login is not in .env. Either put it there (ABS_ADMIN_USER / ABS_ADMIN_PASSWORD), or start it fresh — this deletes its users, libraries and progress:
       ./mediastack.sh disable audiobookshelf && sudo mv \"$(env_get CONFIG_ROOT)/audiobookshelf\" \"$(env_get CONFIG_ROOT)/audiobookshelf.old\" && ./mediastack.sh enable audiobookshelf && ./mediastack.sh wire audiobookshelf"
        wire_halt; return 0
    fi
    audiobookshelf_session
    (( ! WIRE_HALT )) || return 0
    ok "audiobookshelf: root login works"
    tok=$ABS_TOK
    signin_is authentik || return 0
    abs_oidc "$tok" || return 0
    abs_root_unlink "$tok"
    people_follow_on audiobookshelf
    abs_admin_sync "$tok"
}

# ---- its notifications: to the hub (Dec 2026) ----
# Audiobookshelf posts each notification's URL list, title and body to one
# Apprise address (NotificationManager.sendNotification; its events in
# utils/notifications.js, read 6 Dec 2026). That address is the hub's plain
# /notify, and each entry of mediastack's holds one URL, the hub's own for its
# stream. Its events: a podcast episode downloaded (the household), a backup
# failed and a podcast feed failing or turned off (ops). It has none for a book
# added — that comes from LazyLibrarian. Its own test event (onTest) goes to ops
# too: `notify test` sends it, so the test reads as a test — a failed backup's
# test data ("Backup Failed … Example error message") read as a real failure on
# the ops channel (the test box, Dec 2026). An Apprise address of your own is left
# alone, and mediastack's entries with it. Its API checks nothing it is given:
# every entry is read back.
ABS_HUB_EVENTS=("onPodcastEpisodeDownloaded users" "onBackupFailed ops" "onRSSFeedFailed ops" "onRSSFeedDisabled ops" "onTest ops")
abs_hub_wording() { # CURRENT-JSON EVENT -> {titleTemplate, bodyTemplate}: its own wording for EVENT ("" when it has none)
    # each event's defaults: {title, body} (utils/notifications.js, read 6 Dec 2026). An entry
    # with none sends an empty title and body, which the hub refuses ("Payload lacks minimum
    # requirements": found live, 6 Dec 2026 — wire had read fields it does not have)
    jq -c --arg e "$2" '[.data.events[]? | select(.name == $e)][0] // empty | .defaults // empty
        | select((.title | type) == "string" and .title != "" and (.body | type) == "string" and .body != "")
        | {titleTemplate: .title, bodyTemplate: .body}' <<<"$1"
}
abs_hub_mine() { # CURRENT-JSON EVENT -> mediastack's entry for EVENT ("" when none)
    jq -c --arg e "$2" --arg k "$HUB_KEY" \
        '[.settings.notifications[]? | select(.eventName == $e and any(.urls[]?; test("^apprise://[^/]+/" + $k + "\\?tags=(ops|users)$")))][0] // empty' <<<"$1"
}
abs_hub_holds() { # CURRENT-JSON -> 0 when its address is the hub's and every event's entry of ours sends to its stream
    local e ev stream m
    [[ "$(jq -r '.settings.appriseApiUrl // ""' <<<"$1")" == "$(hub_stateless_url)" ]] || return 1
    for e in "${ABS_HUB_EVENTS[@]}"; do
        read -r ev stream <<<"$e"; m=$(abs_hub_mine "$1" "$ev")
        [[ -n "$m" ]] && jq -e --arg u "$(hub_apprise_url "$stream")" '.urls == [$u] and .enabled == true
            and ((.titleTemplate // "") != "") and ((.bodyTemplate // "") != "")' <<<"$m" >/dev/null || return 1
    done
}
abs_hub() { # TOKEN — its notifications to the hub, read back
    hub_enabled || { info "audiobookshelf: no notification hub (apprise) — it tells no one"; return 0; }
    # it reaches the hub on the notify link (lib/networks.tsv) — a hub moved
    # into the VPN is in gluetun's namespace, on the backend alone: out of its
    # reach unless it is behind the VPN too
    if [[ "$(vpn_effective "$HUB_SVC" "$(svc_label "$HUB_SVC" mediastack.vpn)")" == true \
          && "$(vpn_effective audiobookshelf "$(svc_label audiobookshelf mediastack.vpn)")" != true ]]; then
        info "audiobookshelf: the hub is behind the VPN, out of its reach — its notifications not set (vpn $HUB_SVC off, or vpn audiobookshelf on)"; return 0
    fi
    local tok="$1" cur api want e ev stream m u def out
    cur=$(abs_api GET /api/notifications "$tok") || { wfail "audiobookshelf: its notification settings unreadable — $(oneline "$cur")"; return 0; }
    want=$(hub_stateless_url); api=$(jq -r '.settings.appriseApiUrl // ""' <<<"$cur")
    # ours: empty, the hub's now, or the one mediastack set before (the hub moved with the VPN)
    if [[ -n "$api" && "$api" != "$want" && "$api" != "$(state_get ABS_APPRISE_URL)" ]]; then
        ok "audiobookshelf: its notifications go to an Apprise address of yours ($api) — untouched"; return 0
    fi
    if abs_hub_holds "$cur"; then ok "audiobookshelf: tells the hub (a podcast episode to the household; a failed backup or feed to ops)"; return 0; fi
    w_would "audiobookshelf: tell the hub (a podcast episode to the household; a failed backup or feed to ops)" || return 0
    if [[ "$api" != "$want" ]]; then
        abs_api PATCH /api/notifications "$tok" "$(jq -cn --arg u "$want" '{appriseApiUrl: $u}')" >/dev/null \
            || { wfail "audiobookshelf: refused the hub as its Apprise address"; return 0; }
        state_set ABS_APPRISE_URL "$want"
    fi
    for e in "${ABS_HUB_EVENTS[@]}"; do
        read -r ev stream <<<"$e"; u=$(hub_apprise_url "$stream"); m=$(abs_hub_mine "$cur" "$ev")
        # its own wording for the event, as its UI starts a new entry
        def=$(abs_hub_wording "$cur" "$ev")
        [[ -n "$def" ]] || { wfail "audiobookshelf: it has no $ev event, or no wording for it (a new version changed it?) — its notifications left as they are"; return 0; }
        if [[ -n "$m" ]]; then
            jq -e --arg u "$u" '.urls == [$u] and .enabled == true and ((.titleTemplate // "") != "") and ((.bodyTemplate // "") != "")' <<<"$m" >/dev/null && continue
            # pointed at the hub and on; an entry left without wording gets its wording (yours, once set, stays).
            # It finds the entry by the id in the BODY, not the path, and answers 200 whatever it found
            # (NotificationSettings.updateNotification: "not found", nothing changed — found live, 6 Dec 2026)
            out=$(abs_api PATCH "/api/notifications/$(jq -r '.id' <<<"$m")" "$tok" "$(jq -c --arg u "$u" --argjson m "$m" \
                    '{id: $m.id, urls: [$u], enabled: true} + (if ($m.titleTemplate // "") == "" or ($m.bodyTemplate // "") == "" then . else {} end)' <<<"$def")") \
                || { wfail "audiobookshelf: refused its $ev entry — $(oneline "$out")"; return 0; }
        else
            out=$(abs_api POST /api/notifications "$tok" "$(jq -c --arg e "$ev" --arg u "$u" '. + {libraryId: null, eventName: $e, urls: [$u], enabled: true, type: "info"}' <<<"$def")") \
                || { wfail "audiobookshelf: refused a $ev entry — $(oneline "$out")"; return 0; }
        fi
    done
    cur=$(abs_api GET /api/notifications "$tok") && abs_hub_holds "$cur" \
        && ok "audiobookshelf: now tells the hub (a podcast episode to the household; a failed backup or feed to ops)" \
        || wfail "audiobookshelf: its notifications do not read back as set — inspect them in its Settings → Notifications"
}
audiobookshelf_notify_test() { # `notify test`: Audiobookshelf sends its own test through the hub — proves Audiobookshelf -> hub -> ops
    [[ "$(c_state "$(svc_cname audiobookshelf)")" == running ]] && hub_enabled || return 0
    local tok cur m out
    tok=$(abs_login) || { fail "audiobookshelf: $tok"; return 1; }
    cur=$(abs_api GET /api/notifications "$tok") || { fail "audiobookshelf: its notification settings unreadable — $(oneline "$cur")"; return 1; }
    m=$(abs_hub_mine "$cur" onTest)
    [[ -n "$m" ]] || { info "audiobookshelf: no test entry of mediastack's yet (wire audiobookshelf sets it up) — its test skipped"; return 0; }
    out=$(abs_api GET "/api/notifications/$(jq -r '.id' <<<"$m")/test" "$tok") \
        && ok "audiobookshelf: sent its own test through the hub — it should arrive on ops (\"Test Notification on Abs …\")" \
        || { fail "audiobookshelf: its test failed — $(oneline "$out")"; return 1; }
}

audiobookshelf_people_follow() { # lib/people.sh: the root account signs in, then who may sign in, then admin rights
    local tok
    tok=$(abs_login) || { wfail "$tok — ./mediastack.sh wire audiobookshelf says why"; return 0; }
    abs_people_access "$tok"
    abs_admin_sync "$tok"
}

# lib/inapp.sh: every account's type and permissions — but isActive, which is
# who may sign in (the portal's rule, abs_people_access, reported by
# people-sync). A portal-linked account's type follows the portal's admin
# group, admin or user (abs_admin_sync: a guest becomes user again); the root
# account (the stack's) and local accounts are theirs.
# shellcheck disable=SC2034  # read by name (lib/inapp.sh, inapp_rights_managed)
AUDIOBOOKSHELF_RIGHTS_MANAGED="admin guest"
audiobookshelf_rights() {
    local tok admins users
    tok=$(abs_login) || { echo "$tok"; return 1; }
    admins=$(inapp_portal_admins) || { echo "$admins"; return 1; }
    users=$(abs_api GET /api/users "$tok") || { echo "its users are unreadable"; return 1; }
    jq -r --argjson a "$admins" '.users[] | .username as $n | [$n,
        (if $a != null and .hasOpenIDLink == true and .type != "root" then "=" + (if any($a[]; . == ($n | ascii_downcase)) then "admin" else "" end) else "-" end),
        ([ (if .type == "root" then "owner" elif .type == "admin" then "admin" elif .type == "guest" then "guest" else empty end),
           (.permissions // {} | to_entries[] | select(.value == true) | .key
              | gsub("(?<c>[A-Z])"; "-" + (.c | ascii_downcase)))] | sort | join(","))] | @tsv' <<<"$users"
}

# who may sign in (docs/design-access.md, decisions 11-12): the portal refuses
# a sign-in first (Audiobookshelf's card is its OIDC application, bound by the
# rule). An account the portal no longer lets open it is made inactive, which
# Audiobookshelf checks on every request: an open tab is cut at its next click
# (proven live 18 Nov 2026: "socket disconnected", then its login page).
# Allowed again, only someone the stack made inactive (local/audiobookshelf-
# people) is made active again; someone an admin turned off stays off. A
# person deleted from the portal is also renamed removed-<name>-<date>:
# Audiobookshelf's usernames are unique, so a newcomer under that name could
# not otherwise be registered (it links by the portal's id, never by name).
# Portal-linked accounts only; the root account (the stack's) never.
abs_person_set() { # abs_person_set TOKEN USER-JSON PATCH-JSON CHECK — the account changed, then read back (CHECK on it)
    local id out
    id=$(jq -r '.id' <<<"$2")
    out=$(abs_api PATCH "/api/users/$id" "$1" "$3") || { echo "Audiobookshelf refused it: $(oneline "$out")"; return 1; }
    out=$(abs_api GET "/api/users/$id" "$1") || { echo "it answered, but the account is unreadable now"; return 1; }
    jq -e "$4" <<<"$out" >/dev/null || { echo "it answered, but the change did not hold"; return 1; }
}

abs_people_access() { # abs_people_access TOKEN — portal-linked accounts follow the rule (see above)
    local tok=$1 portal users u name pu st why out new
    portal=$(signin_people) || { wfail "authentik: its people are unreadable — Audiobookshelf's sign-ins not checked: $(oneline "$portal")"; return 0; }
    # a group the rule reads missing: nobody would be in it — everyone turned off, unasked
    why=$(people_rule_ready) || { wfail "$why — Audiobookshelf's sign-ins left as they are"; return 0; }
    users=$(abs_api GET /api/users "$tok") || { wfail "audiobookshelf: users unreadable"; return 0; }
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        name=$(jq -r '.username' <<<"$u")
        st=$(people_get audiobookshelf "$name")
        [[ "$st" == removed ]] && continue   # a deleted person's, renamed: never looked at again
        pu=$(jq -c --arg n "${name,,}" '[.results[]? | select((.username | ascii_downcase) == $n)][0] // empty' <<<"$portal")
        if [[ -n "$pu" ]] && people_may "$pu" audiobookshelf; then
            [[ "$st" == off ]] || continue
            if [[ "$(jq -r '.isActive' <<<"$u")" == true ]]; then (( WIRE_DRY )) || people_set audiobookshelf "$name" ""; continue; fi   # an admin turned them on already
            w_would "audiobookshelf: '$name' may sign in again" || continue
            if out=$(abs_person_set "$tok" "$u" '{"isActive":true}' '.isActive == true'); then
                people_set audiobookshelf "$name" ""
                ok "audiobookshelf: '$name' may sign in again — through the portal, their listening as they left it"
            else wfail "audiobookshelf: '$name' may open Audiobookshelf again, but is still turned off — $out"; fi
            continue
        fi
        if [[ -z "$pu" ]]; then   # deleted from the portal: off, then renamed — even one an admin had turned off (the name is the risk)
            people_removal_held audiobookshelf "$name" && continue   # a portal restore, not a deletion: the operator decides
            new="removed-$name-$(date +%Y%m%d)"
            w_would "audiobookshelf: '$name' (portal account deleted) is turned off and kept as '$new' — their listening stays, the name free for someone new" || continue
            if ! out=$(abs_person_set "$tok" "$u" "$(jq -cn --arg n "$new" '{isActive:false, username:$n}')" \
                       ".isActive == false and .username == $(jq -cn --arg n "$new" '$n')"); then
                wfail "audiobookshelf: '$name' (portal account deleted) still signs in — $out"; continue
            fi
            people_set audiobookshelf "$name" ""; people_set audiobookshelf "$new" removed
            ok "audiobookshelf: '$name' can no longer sign in (portal account deleted) — kept as '$new'"
            notify ops "Audiobookshelf" "$name can no longer sign in to Audiobookshelf: their portal account was deleted. Their account is kept as $new." info
            continue
        fi
        [[ "$(jq -r '.isActive' <<<"$u")" == true ]] || continue   # off already: the stack's (recorded) or an admin's (left)
        if [[ "$(jq -r '.is_active' <<<"$pu")" != true ]]; then why="portal account deactivated"
        else why="may no longer open Audiobookshelf"; fi
        w_would "audiobookshelf: '$name' ($why) is turned off — an open tab ends at its next click; their listening stays" || continue
        if ! out=$(abs_person_set "$tok" "$u" '{"isActive":false}' '.isActive == false'); then
            wfail "audiobookshelf: '$name' ($why) still signs in — $out"; continue
        fi
        people_set audiobookshelf "$name" off
        ok "audiobookshelf: '$name' can no longer sign in ($why) — an open tab ends at its next click"
        notify ops "Audiobookshelf" "$name can no longer sign in to Audiobookshelf: $why. Allowed again, they sign in through the portal as before." info
    done < <(jq -c '.users[]? | select(.hasOpenIDLink == true and .type != "root")' <<<"$users")
    return 0
}

sc_explain_audiobookshelf() { echo "The root account is the stack's own (people sign in with their own
accounts). A password change ends every session signed in as root: other
browsers and apps must sign in again (a page already open keeps working up
to an hour)."; }   # set-credentials audiobookshelf (lib/access.sh)
audiobookshelf_credentials() { # credentials (lib/access.sh): where root signs in, past the portal's redirect
    if signin_is authentik; then
        printf 'at\t%s\n' "$(svc_url audiobookshelf)/audiobookshelf/login?autoLaunch=0"
        echo "root signs in there: its login page otherwise goes straight to the portal"
    fi
    return 0
}
sc_rotate_audiobookshelf() { # PASS — its root account; every root session ends
        svc_enabled audiobookshelf || { info "audiobookshelf not enabled — skipped"; return 0; }
        abs_root_rotate "$1" || die "Audiobookshelf's root password was not rotated (see above)"
        ok "Audiobookshelf root password rotated and verified — every root session has ended"
}

# ---- link-account: Audiobookshelf's part (the verb: services/authentik/link.sh) ----
LINK_ABS_WAIT=600   # seconds the Audiobookshelf window stays open for the person's sign-in
# shellcheck disable=SC2034  # LINK_GOT_*: read by link-account (services/authentik/link.sh)
audiobookshelf_link_users() { # -> LINK_GOT_TOK, LINK_GOT_USERS; rc 1 when it cannot be linked here (no stored admin login)
    [[ -n "$(env_get ABS_ADMIN_PASSWORD)" ]] || return 1
    LINK_GOT_TOK=$(abs_login) || die "$LINK_GOT_TOK"
    LINK_GOT_USERS=$(abs_api GET /api/users "$LINK_GOT_TOK") || die "audiobookshelf: users unreadable"
}
audiobookshelf_link_candidates() { # USERS-JSON -> its unlinked accounts, root left out
    jq -c '[.users[] | select(.type != "root" and .hasOpenIDLink != true) | {name: .username, id: .id, admin: (.type == "admin")}]' <<<"$1"
}
# shellcheck disable=SC2154  # LINK_NAMES: set by link-account (services/authentik/link.sh)
audiobookshelf_link_conflict() { # USERS-JSON CANDIDATE PORTAL-USER -> why the window is unsafe ("" = none); the portal's LINK_NAMES
    # while username matching is on, an unlinked account whose name any portal
    # account has would be claimed by it (Audiobookshelf compares in lower case)
    local why
    why=$(jq -r --arg id "$(jq -r '.id' <<<"$2")" --arg w "${3,,}" --argjson p "$LINK_NAMES" '
        ($p | map(ascii_downcase)) as $pl | [.users[] | select(.id != $id) |
        if (.username | ascii_downcase) == $w then "Audiobookshelf already has an account named \(.username)"
        elif .hasOpenIDLink != true and ((.username | ascii_downcase) as $u | $pl | index($u)) != null
            then "Audiobookshelf account \(.username) is unlinked and a portal account has that name — it would be claimed while the window is open"
        else empty end] | first // empty' <<<"$1")
    [[ -z "$why" ]] || echo "$why."
}
audiobookshelf_link_plan() { echo "'$(jq -r .name <<<"$1")' → $2 — renamed, its own password replaced; linked when $2 signs in during a $((LINK_ABS_WAIT / 60))-minute window"; }   # CANDIDATE PORTAL-USER
link_abs_match() { # TOKEN "username"|null — set username matching, and read it back
    local tok="$1" v="$2" cur
    abs_api PATCH /api/auth-settings "$tok" "$(jq -cn --argjson v "$v" '{authOpenIDMatchExistingBy: $v}')" >/dev/null || return 1
    cur=$(abs_api GET /api/auth-settings "$tok") && jq -e --argjson v "$v" '.authOpenIDMatchExistingBy == $v' <<<"$cur" >/dev/null
}
link_abs_close() { # TOKEN — the window shuts, whatever happened
    link_abs_match "$1" null && info "audiobookshelf: username matching is off again" \
        || fail "audiobookshelf: username matching could NOT be turned off — do it now: ./mediastack.sh wire audiobookshelf"
}
audiobookshelf_link_do() { # TOKEN CANDIDATE PORTAL-USER
    local tok="$1" id who="$3" out
    id=$(jq -r '.id' <<<"$2")
    if [[ "$(jq -r '.name' <<<"$2")" != "$who" ]]; then
        out=$(abs_api PATCH "/api/users/$id" "$tok" "$(jq -cn --arg n "$who" '{username:$n}')") \
            || { fail "audiobookshelf refused the rename to '$who': $(oneline "$out")"; return 1; }
    fi
    out=$(abs_api PATCH "/api/users/$id" "$tok" "$(jq -cn --arg p "$(link_secret)" '{password:$p}')") \
        || { fail "audiobookshelf refused to replace the account's own password: $(oneline "$out")"; return 1; }
    # the window lives in a subshell whose EXIT trap closes it — on a link, a
    # timeout, Ctrl-C or any exit — and leaves the caller's traps alone
    (
        trap 'link_abs_close "$tok"' EXIT
        trap 'exit 130' INT TERM
        link_abs_match "$tok" '"username"' || { fail "audiobookshelf did not accept username matching"; exit 1; }
        info "audiobookshelf: ask $who to sign in to Audiobookshelf now (web or app, with the portal button) — waiting up to $((LINK_ABS_WAIT / 60)) minutes (Ctrl-C closes the window)"
        waited=0
        while :; do
            out=$(abs_api GET /api/users "$tok") || out='{"users":[]}'
            jq -e --arg i "$id" '.users[] | select(.id == $i) | .hasOpenIDLink == true' <<<"$out" >/dev/null && exit 0
            if (( waited >= LINK_ABS_WAIT )); then
                fail "audiobookshelf: $who did not sign in within $((LINK_ABS_WAIT / 60)) minutes — the account is renamed and ready; run link-account again when they can sign in"
                exit 1
            fi
            sleep 5; waited=$((waited + 5))
        done
    ) || return 1
    ok "audiobookshelf: '$who' is linked (same account: listening progress kept)"
}

ABS_TOK=""   # its root session (audiobookshelf_session), for the connect below
audiobookshelf_session() { # wire's session (lib/wire.sh): the root account from .env signed in — ABS_TOK; none: wire_halt (said)
    [[ -z "$ABS_TOK" ]] || return 0
    local tok
    if (( WIRE_DRY )) && [[ -z "$(env_get ABS_ADMIN_PASSWORD)" ]]; then wire_halt; return 0; fi   # a dry run before its account is made: said by its setup
    http_ready audiobookshelf "$(abs_url)/healthcheck" '^2' || { wire_halt; return 0; }
    tok=$(abs_login) || { wfail "$tok — set up by hand? Put its root login in .env (ABS_ADMIN_USER / ABS_ADMIN_PASSWORD)"; wire_halt; return 0; }
    ABS_TOK=$tok
}
audiobookshelf_notifications_connect() { # PROVIDER CONSUMER — its notifications to the hub, read back
    abs_hub "$ABS_TOK"
}
