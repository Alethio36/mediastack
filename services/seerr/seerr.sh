#!/usr/bin/env bash
# services/seerr/seerr.sh — Seerr's API client and its `wire seerr` role.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

# ---- seerr (wave 4) ----
# Seerr federates auth to jellyfin (users sign in with their jellyfin logins;
# no seerr-local passwords exist here). Wire bootstraps an UNINITIALISED
# seerr only: first sign-in as the jellyfin admin (which creates seerr's
# owner), library sync + enable, one server entry per arr, initialise. An
# initialised seerr is never touched — its settings are GUI territory.
seerr_url() { svc_local_url seerr; }
SEERR_CODE_F="${TMPDIR:-/tmp}/.mediastack-seerr-code.$$"
seerr_code() { cat "$SEERR_CODE_F" 2>/dev/null || echo 000; }
seerr_api() { # seerr_api METHOD PATH JAR [json-body] -> body; rc = http 2xx
    local m="$1" p="$2" jar="$3" b="${4:-}" out code
    out=$(scurl -sS -m 30 -X "$m" -b "$jar" -c "$jar" -H "Content-Type: application/json" \
          ${b:+-d "$b"} -w $'\n%{http_code}' "$(seerr_url)/api/v1$p" 2>&1) \
        || { local rc=$?; printf '000' > "$SEERR_CODE_F"; api_timed_out "$rc" && api_unanswered "$m" 30 || echo "$out"; return 1; }
    code=${out##*$'\n'}; printf '%s' "$code" > "$SEERR_CODE_F"
    echo "${out%$'\n'*}"
    [[ "$code" =~ ^2 ]]
}

SEERR_ENTRY=""   # seerr_entry_key's entry (a global: a $(…) subshell would lose wire's failure count)
seerr_entry_key() { # seerr_entry_key SVC TYPE JAR — SEERR_ENTRY (one of Seerr's server entries) gets SVC's current API key, fixed in Seerr when stale
    local s="$1" ty="$2" jar="$3" key new out
    key=$(arr_key "$s")
    [[ -n "$key" ]] || { wfail "$s: no ApiKey readable — the copy seerr holds not checked"; return 0; }
    [[ "$(jq -r '.apiKey // ""' <<<"$SEERR_ENTRY")" != "$key" ]] || return 0
    w_would "seerr -> $s: give it $s's current API key (the one it holds is not $s's)" || return 0
    new=$(jq -c --arg k "$key" '.apiKey = $k' <<<"$SEERR_ENTRY")
    out=$(seerr_api POST "/settings/$ty/test" "$jar" "$(jq -c 'del(.id)' <<<"$new")") \
        || { wfail "seerr -> $s: its current API key failed seerr's test [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"; return 0; }
    # the id is in the path: Seerr refuses it in the body (read-only in its API spec)
    out=$(seerr_api PUT "/settings/$ty/$(jq -r '.id' <<<"$new")" "$jar" "$(jq -c 'del(.id)' <<<"$new")") \
        || { wfail "seerr -> $s: its API key was not updated [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"; return 0; }
    SEERR_ENTRY=$new; ok "seerr -> $s: API key updated"
}

seerr_key_store() { # seerr_key_store JAR — .env holds Seerr's own API key (doctor, notify's test, support): one regenerated in its settings follows
    local jar="$1" out skey
    out=$(seerr_api GET /settings/main "$jar") \
        || { wfail "seerr: its main settings are unreadable [HTTP $(seerr_code)] — its API key not checked"; return 0; }
    skey=$(jq -r '.apiKey // empty' <<<"$out" 2>/dev/null)
    [[ -n "$skey" ]] || { wfail "seerr: its main settings hold no API key"; return 0; }
    [[ "$(env_get SEERR_API_KEY)" != "$skey" ]] || return 0
    w_would "seerr: store its current API key (SEERR_API_KEY is not seerr's)" || return 0
    env_set SEERR_API_KEY "$skey"; ok "seerr: its API key stored (SEERR_API_KEY)"
}

seerr_versioncheck_off() { # JAR — its version check off once (the stack owns updates): turned back on in its UI, it stays on
    # versionCheck (on by default) asks GitHub for its latest release whenever
    # an admin's page loads, and at every /status — found by the day-long
    # census, 2 Dec 2026. POST /settings/main merges what it is given
    local jar="$1" cur out
    cur=$(seerr_api GET /settings/main "$jar") || { wfail "seerr: its main settings are unreadable [HTTP $(seerr_code)] — its version check not checked"; return 0; }
    case "$(jq -r '.versionCheck' <<<"$cur" 2>/dev/null)" in
        false) [[ -n "$(state_get SEERR_VERSIONCHECK_OFF)" ]] || (( WIRE_DRY )) || state_set SEERR_VERSIONCHECK_OFF 1
               ok "seerr: no version check (the stack owns updates)"; return 0 ;;
        true)  [[ -z "$(state_get SEERR_VERSIONCHECK_OFF)" ]] || { ok "seerr: its version check was turned on in its UI — untouched"; return 0; } ;;
        *)     wfail "seerr: its version-check setting is unreadable: $(oneline "$cur")"; return 0 ;;
    esac
    w_would "seerr: stop its version check (GitHub, whenever an admin's page loads)" || return 0
    out=$(seerr_api POST /settings/main "$jar" '{"versionCheck":false}') \
        || { wfail "seerr refused to stop its version check [HTTP $(seerr_code)]: $(oneline "$out")"; return 0; }
    cur=$(seerr_api GET /settings/main "$jar") || { wfail "seerr: its main settings are unreadable after the change [HTTP $(seerr_code)]"; return 0; }
    [[ "$(jq -r '.versionCheck' <<<"$cur")" == false ]] || { wfail "seerr answered but still checks for new versions"; return 0; }
    state_set SEERR_VERSIONCHECK_OFF 1; ok "seerr: version check stopped (the stack owns updates)"
}

seerr_locallogin_off() { # JAR — its own sign-in off once (accounts only Seerr knows): turned back on in its UI, it stays on
    # Two ways in: "Login with Jellyfin" (Jellyfin checks the password — the
    # portal's rule holds there) and Seerr's own email-and-password accounts,
    # which neither the portal nor Jellyfin knows: a door around both. Its
    # button wears the application title — the household's name, so it read
    # like the portal's sign-in (the restore drill, 7 Dec 2026). The stack signs
    # in through Jellyfin (seerr_sign_in), so nothing of ours needs it.
    local jar="$1" cur out
    cur=$(seerr_api GET /settings/main "$jar") || { wfail "seerr: its main settings are unreadable [HTTP $(seerr_code)] — its own sign-in not checked"; return 0; }
    case "$(jq -r '.localLogin' <<<"$cur" 2>/dev/null)" in
        false) [[ -n "$(state_get SEERR_LOCALLOGIN_OFF)" ]] || (( WIRE_DRY )) || state_set SEERR_LOCALLOGIN_OFF 1
               ok "seerr: people sign in with their Jellyfin (portal) login only — no Seerr-only accounts"; return 0 ;;
        true)  [[ -z "$(state_get SEERR_LOCALLOGIN_OFF)" ]] || { ok "seerr: its own sign-in was turned on in its UI — untouched (Seerr-only accounts skip the portal)"; return 0; } ;;
        *)     wfail "seerr: its own sign-in setting is unreadable: $(oneline "$cur")"; return 0 ;;
    esac
    w_would "seerr: turn off its own sign-in (Seerr-only accounts — the portal and Jellyfin know nothing of them)" || return 0
    out=$(seerr_api POST /settings/main "$jar" '{"localLogin":false}') \
        || { wfail "seerr refused to turn off its own sign-in [HTTP $(seerr_code)]: $(oneline "$out")"; return 0; }
    cur=$(seerr_api GET /settings/main "$jar") || { wfail "seerr: its main settings are unreadable after the change [HTTP $(seerr_code)]"; return 0; }
    [[ "$(jq -r '.localLogin' <<<"$cur")" == false ]] || { wfail "seerr answered but still offers its own sign-in"; return 0; }
    state_set SEERR_LOCALLOGIN_OFF 1; ok "seerr: its own sign-in turned off — people sign in with their Jellyfin (portal) login"
}

# ---- wire seerr's steps: its session's one cookie jar (seerr_session, below);
# each returns 1 after its own wfail when the rest cannot go on ----
seerr_sign_in() { # seerr_sign_in JAR INITIALISED — the jellyfin admin signs in (seerr's owner); the hostname sent only while seerr has none
    local jar="$1" init="$2" juser jpass jfport out
    juser=$(env_get JELLYFIN_ADMIN_USER); jpass=$(env_get JELLYFIN_ADMIN_PASSWORD)
    # the API demands the hostname iff seerr does not have one yet: a prior
    # partial bootstrap leaves it stored, and re-sending it is a hard 500
    jfport=$(svc_label jellyfin mediastack.port)
    out=$(seerr_api POST /auth/jellyfin "$jar" "$(jq -cn --arg u "$juser" --arg p "$jpass" --arg h "$(svc_host jellyfin)" --argjson port "$jfport" \
          '{username:$u,password:$p,hostname:$h,port:$port,useSsl:false,urlBase:"",serverType:2}')") || {
        if grep -q "already configured" <<<"$out"; then
            [[ "$init" == true ]] || info "seerr already holds the jellyfin hostname (earlier attempt) — signing in without it"
            out=$(seerr_api POST /auth/jellyfin "$jar" "$(jq -cn --arg u "$juser" --arg p "$jpass" \
                  '{username:$u,password:$p,serverType:2}')") \
                || { wfail "seerr rejected the jellyfin sign-in [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"; return 1; }
        else
            wfail "seerr rejected the jellyfin sign-in [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"; return 1
        fi
    }
    ok "signed in — seerr owner is jellyfin admin '$juser'"
}

seerr_libraries_enable() { # seerr_libraries_enable JAR — a first bootstrap: jellyfin's libraries fetched, each enabled
    # v3.5 API (its ?sync= and ?enable= query parameters are gone): POST
    # .../library/sync fetches from jellyfin and returns the list; each library
    # is then enabled on its own, PUT .../library/<id> {"enabled":true}
    local jar="$1" libs id n=0 ids=()
    libs=$(seerr_api POST /settings/jellyfin/library/sync "$jar") \
        || { wfail "library sync failed [HTTP $(seerr_code)]: $(head -c200 <<<"$libs")"; return 1; }
    mapfile -t ids < <(jq -r '.[].id' <<<"$libs" 2>/dev/null)
    (( ${#ids[@]} )) || { wfail "seerr returned no libraries from jellyfin — are the libraries created? re-run 'wire jellyfin' first: $(head -c200 <<<"$libs")"; return 1; }
    for id in "${ids[@]}"; do
        seerr_api PUT "/settings/jellyfin/library/$id" "$jar" '{"enabled":true}' >/dev/null \
            || { wfail "enabling library $id failed [HTTP $(seerr_code)]"; return 1; }
        n=$((n + 1))
    done
    ok "libraries synced — $n enabled"
}

# The quality profile Seerr's entry for an arr asks for: the one trash-sync
# makes in it (by name: trash_profile_of), else — no TRaSH profile chosen —
# the arr's first. Seerr's entries asked for the arr's first, "Any", even with
# a TRaSH profile there (found live, 29 Nov 2026): every request downloaded
# any quality. An entry made before its profile exists waits for trash-sync
# (local/state/seerr-waits), which adds it when it has made the profile.
SEERR_PROFILES_STATE=seerr-profiles   # the entries whose profile mediastack has set: from then on, theirs to change
SEERR_WAITS_STATE=seerr-waits         # the arrs whose entry waits for trash-sync's profile
SEERR_WAITS=""                        # this connect's arr waits (seerr_waits_note)
seerr_arr_profiles() { api GET "$(arr_url "$1")/api/$(arr_apiver "$1")/qualityprofile" "$2"; }   # seerr_arr_profiles ARR KEY -> its quality profiles (JSON)
seerr_arr_profile() { # seerr_arr_profile ARR PROFILES-JSON -> "ID<TAB>NAME"; rc 2: its TRaSH profile is not made yet, rc 1: unreadable
    local want line
    want=$(trash_profile_of "$1")
    if [[ -n "$want" ]]; then
        line=$(jq -r --arg n "$want" '[.[]? | select(.name == $n)][0] // empty | "\(.id)\t\(.name)"' <<<"$2" 2>/dev/null) || return 1
        [[ -n "$line" ]] || { jq -e 'type == "array"' <<<"$2" >/dev/null 2>&1 && return 2; return 1; }
    else
        line=$(jq -r '.[0]? // empty | "\(.id)\t\(.name)"' <<<"$2" 2>/dev/null) || return 1
        [[ -n "$line" ]] || return 1
    fi
    echo "$line"
}
seerr_profile_mark() { # seerr_profile_mark ARR — its entry's profile has been set by mediastack: not touched again
    local have; have=" $(state_get "$SEERR_PROFILES_STATE") "
    [[ "$have" == *" $1 "* ]] || state_set "$SEERR_PROFILES_STATE" "$(xargs <<<"$have $1")"
}
seerr_entry_profile() { # seerr_entry_profile ARR TYPE JAR — SEERR_ENTRY, made before this was fixed, asks for the TRaSH profile: once, then the entry's profile is yours
    local s="$1" ty="$2" jar="$3" key profs prof rc=0 first cur new out
    [[ " $(state_get "$SEERR_PROFILES_STATE") " == *" $s "* ]] && return 0
    [[ -n "$(trash_profile_of "$s")" ]] || { seerr_profile_mark "$s"; return 0; }   # no TRaSH profile: the one it has stays
    key=$(arr_key "$s"); [[ -n "$key" ]] || return 0   # seerr_entry_key already said so
    profs=$(seerr_arr_profiles "$s" "$key") || { wfail "$s: its quality profiles unreadable — Seerr's profile for it not checked"; return 0; }
    prof=$(seerr_arr_profile "$s" "$profs") || rc=$?
    if (( rc == 2 )); then
        info "$s: trash-sync has not made '$(trash_profile_of "$s")' yet — Seerr's entry moves to it after the next trash-sync"
        SEERR_WAITS+="$s "; return 0
    fi
    (( rc == 0 )) || { wfail "$s: its quality profiles unreadable — Seerr's profile for it not checked"; return 0; }
    first=$(jq -r '.[0].id' <<<"$profs"); cur=$(jq -r '.activeProfileId' <<<"$SEERR_ENTRY")
    # only the fallback an earlier mediastack set is moved; any other is a choice made in Seerr
    if [[ "$cur" == "$first" && "$cur" != "${prof%%$'\t'*}" ]]; then
        w_would "seerr -> $s: requests use '${prof#*$'\t'}', not '$(jq -r '.activeProfileName // .activeProfileId' <<<"$SEERR_ENTRY")' (the arr's first, which an earlier mediastack set)" || return 0
        new=$(jq -c --argjson id "${prof%%$'\t'*}" --arg n "${prof#*$'\t'}" '.activeProfileId = $id | .activeProfileName = $n' <<<"$SEERR_ENTRY")
        out=$(seerr_api PUT "/settings/$ty/$(jq -r '.id' <<<"$new")" "$jar" "$(jq -c 'del(.id)' <<<"$new")") \
            || { wfail "seerr -> $s: its profile was not changed [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"; return 0; }
        SEERR_ENTRY=$new; ok "seerr -> $s: requests use '${prof#*$'\t'}'"
    fi
    seerr_profile_mark "$s"
}

seerr_arr_current() { # seerr_arr_current JAR ARR TYPE SERVERS-JSON — an entry already there is yours: its address and the arr's key kept current
    local jar="$1" s="$2" ty="$3" sentry sst
    ok "$s already in seerr — yours to manage in the GUI (its address and API key kept current)"
    sentry=$(jq -c --arg n "$s" '[.[]? | select(.name == $n)][0] // empty' <<<"$4")
    SEERR_ENTRY=$sentry; seerr_entry_key "$s" "$ty" "$jar"   # the key first: the PUTs below carry it
    seerr_entry_profile "$s" "$ty" "$jar"; sentry=$SEERR_ENTRY
    sst="$(jq -r '.hostname // ""' <<<"$sentry"):$(jq -r '.port // ""' <<<"$sentry")"
    if addr_stale "seerr -> $s" "$s" "$sst"; then
        addr_repoint "seerr -> $s" "$sst" "$(svc_addr "$s")" -- \
            seerr_api PUT "/settings/$ty/$(jq -r '.id' <<<"$sentry")" "$jar" \
            "$(jq -c --arg h "$(svc_host "$s")" --argjson p "$(svc_cport "$s")" '.hostname = $h | .port = $p | del(.id)' <<<"$sentry")"   # id: read-only in the body
    fi
}

seerr_arr_add() { # seerr_arr_add JAR ARR TYPE — a new server entry, connection straight from the stack's labels and keys, tested first
    local jar="$1" s="$2" ty="$3" key port root profs prof rc=0 pid pname is4k body ep out
    key=$(arr_key "$s"); port=$(svc_label "$s" mediastack.port); root=$(svc_label "$s" mediastack.rootfolder)
    [[ -n "$key" ]] || { wfail "$s: no ApiKey readable — is it initialised? re-run wire in a minute"; return 0; }
    profs=$(seerr_arr_profiles "$s" "$key") || profs=""
    prof=$(seerr_arr_profile "$s" "$profs") || rc=$?
    case $rc in
        0) ;;
        2) info "$s: Seerr's entry waits for trash-sync to make '$(trash_profile_of "$s")' — trash-sync adds it, asking for that profile"
           SEERR_WAITS+="$s "; return 0 ;;
        *) wfail "$s: could not read its quality profiles from its API — seerr entry skipped"; return 0 ;;
    esac
    pid=${prof%%$'\t'*}; pname=${prof#*$'\t'}
    [[ -n "$(trash_profile_of "$s")" ]] || info "$s: no TRaSH profile chosen — Seerr asks for its first, '$pname'"
    is4k=false; [[ "$s" == *-4k ]] && is4k=true
    body=$(jq -cn --arg name "$s" --argjson port "$port" --arg key "$key" \
                 --argjson pid "$pid" --arg pname "$pname" --arg root "$root" --argjson is4k "$is4k" \
                 --arg host "$(svc_host "$s")" \
          '{name:$name,hostname:$host,port:$port,apiKey:$key,useSsl:false,baseUrl:"",
            activeProfileId:$pid,activeProfileName:$pname,activeDirectory:$root,
            tags:[],is4k:$is4k,isDefault:true,syncEnabled:true,preventSearch:false,
            tagRequests:false,overrideRule:[]}')
    ep="/settings/$ty"
    [[ "$ty" == radarr ]] && body=$(jq -c '. + {minimumAvailability:"released"}' <<<"$body")
    [[ "$ty" == sonarr ]] && body=$(jq -c '. + {enableSeasonFolders:true}' <<<"$body")
    # seerr's default server per type: the base instance, or the 4K one
    # (4K has its own default slot); any other extra instance is opt-in
    [[ "$s" == "$ty" || "$is4k" == true ]] || body=$(jq -c '. + {isDefault:false}' <<<"$body")
    out=$(seerr_api POST "$ep/test" "$jar" "$body") \
        || { wfail "$s: seerr could not reach it [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"; return 0; }
    if out=$(seerr_api POST "$ep" "$jar" "$body"); then
        ok "$s added to seerr (profile '$pname'${is4k:+, 4k=$is4k})"; seerr_profile_mark "$s"
    else
        wfail "$s: seerr rejected the server entry [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"
    fi
    return 0
}

seerr_media_manager_connect() { # PROVIDER CONSUMER — the arr's server entry in Seerr: existing (by name) yours, its address and key kept current; missing, made
    # The arrs live in gluetun's network namespace, so 'gluetun' is their in-network hostname.
    local s=$1 ty have
    ty=$(svc_label "$s" mediastack.arrtype)
    [[ "$ty" == radarr || "$ty" == sonarr ]] || return 0   # Seerr asks for films and series only: nothing to say for the others
    have=$(seerr_api GET "/settings/$ty" "$SEERR_JAR") \
        || { wfail "seerr: could not read its $ty servers — $s not connected [HTTP $(seerr_code)]"; wire_halt; return 0; }
    SEERR_WAITS=""
    if [[ " $(jq -r '[.[].name] | join(" ")' <<<"$have" 2>/dev/null || true) " == *" $s "* ]]; then
        seerr_arr_current "$SEERR_JAR" "$s" "$ty" "$have"
    else
        seerr_arr_add "$SEERR_JAR" "$s" "$ty"
    fi
    seerr_waits_note "$s"
}
seerr_waits_note() { # seerr_waits_note ARR — its entry waiting for trash-sync's profile kept in local/state (trash-sync adds it), or taken out
    local have; have=" $(state_get "$SEERR_WAITS_STATE") "
    if [[ -n "$SEERR_WAITS" ]]; then
        [[ "$have" == *" $1 "* ]] || state_set "$SEERR_WAITS_STATE" "$(xargs <<<"$have $1")"
    elif [[ "$have" == *" $1 "* ]]; then
        have=$(xargs <<<"${have/ $1 / }")
        if [[ -n "$have" ]]; then state_set "$SEERR_WAITS_STATE" "$have"; else state_del "$SEERR_WAITS_STATE"; fi
    fi
    return 0
}

seerr_hub_agent() { # seerr_hub_agent JAR — request/media/issue events -> the hub, each tagged with its event name (routed per stream)
    # An agent mediastack made is kept current (the one from before per-event
    # routing is upgraded); one edited in Seerr's UI is left alone — except
    # its address, when mediastack made it and a VPN toggle moved apprise.
    local jar="$1" wh want_t hub next out wst
    hub_configured || return 0
    want_t=$(seerr_hub_types); hub="http://$(svc_addr apprise)/notify/mediastack"
    if ! wh=$(seerr_api GET /settings/notifications/webhook "$jar"); then
        wfail "seerr: could not read its webhook settings — left as they are [HTTP $(seerr_code)]"
    elif [[ "$(jq -r '.enabled' <<<"$wh" 2>/dev/null)" == true ]]; then
        next=$(seerr_agent_next "$wh")
        case "$next" in
            same)  ok "seerr sends its events to the hub, routed per stream" ;;
            yours) ok "seerr's webhook agent has a template set in its UI — untouched (per-stream routing needs the tag {{notification_type}})" ;;
            *)     if w_would "seerr: route its events per stream (${NOTIFY_EVENTS[users]// /, } -> users, the rest -> ops) — the events it has on and its poster setting stay as they are"; then
                       out=$(seerr_api POST /settings/notifications/webhook "$jar" "$next") \
                           && { ok "seerr's events now route per stream"; wh=$next; } \
                           || wfail "seerr rejected the updated webhook agent [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"
                   fi ;;
        esac
        wst=$(addr_of "$(jq -r '.options.webhookUrl // ""' <<<"$wh")")
        if addr_stale "seerr -> apprise" apprise "$wst"; then
            addr_repoint "seerr -> apprise" "$wst" "$(svc_addr apprise)" -- \
                seerr_api POST /settings/notifications/webhook "$jar" \
                "$(jq -c --arg u "$hub" '.options.webhookUrl = $u' <<<"$wh")"
        fi
    elif w_would "notify the hub on requests, availability and issues, routed per stream"; then
        out=$(seerr_api POST /settings/notifications/webhook "$jar" "$(jq -cn --arg u "$hub" --arg p "$SEERR_HUB_PAYLOAD" --argjson t "$want_t" '
            {enabled:true, embedPoster:false, types:$t,
             options:{webhookUrl:$u, authHeader:"", jsonPayload:$p}}')") \
            && ok "seerr now notifies the hub" \
            || wfail "seerr rejected the webhook agent [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"
    fi
    return 0
}

seerr_session() { # wire's session (lib/wire.sh): Seerr ready and the jellyfin admin signed in as its owner — SEERR_JAR, SEERR_INIT; none: wire_halt (said)
    [[ -z "$SEERR_JAR" ]] || return 0
    # /settings/public, not /status: /status asks GitHub for the latest release
    # on every call, so without outbound DNS it outlasts the probe (seen live:
    # EAI_AGAIN on api.github.com, HTTP 000 for 90s on a healthy seerr)
    http_ready seerr "$(seerr_url)/api/v1/settings/public" '^200$' || { wire_halt; return 0; }
    jf_ready || { wire_halt; return 0; }   # seerr checks jellyfin's address as it signs in: its API must answer
    local jar pub init=false
    jar=$(mktemp)
    pub=$(seerr_api GET /settings/public "$jar" || true)   # soft read: unread = uninitialised: the hostname re-send is handled as already configured
    [[ "$(jq -r '.initialized' <<<"$pub" 2>/dev/null)" == true ]] && init=true
    if [[ -z "$(env_get JELLYFIN_ADMIN_USER)" || -z "$(env_get JELLYFIN_ADMIN_PASSWORD)" ]]; then
        if (( WIRE_DRY )); then
            w_would "bootstrap seerr (sign in as the jellyfin admin, sync + enable libraries, add the arrs, initialise)" || true
        else
            wfail "seerr bootstrap needs the jellyfin admin login — run 'wire jellyfin' first (a full 'wire' does both in order)"
        fi
        rm -f "$jar"; wire_halt; return 0
    fi
    if [[ "$init" == true ]]; then
        # initialised = its settings are yours; wire only CREATES missing arr
        # entries (matched by name), mirroring the jellyfin library contract
        w_would "verify seerr's arr entries (the missing ones created; existing ones keep their address and the arr's API key current)" || { rm -f "$jar"; wire_halt; return 0; }
    else
        w_would "bootstrap seerr: jellyfin sign-in ('$(env_get JELLYFIN_ADMIN_USER)'), libraries, arr servers, initialise" || { rm -f "$jar"; wire_halt; return 0; }
    fi
    seerr_sign_in "$jar" "$init" || { rm -f "$jar"; wire_halt; return 0; }
    SEERR_JAR=$jar SEERR_INIT=$init
    on_exit seerr_jar_cleanup
}
seerr_jar_cleanup() { [[ -z "$SEERR_JAR" ]] || rm -f "$SEERR_JAR"; return 0; }

seerr_wire_done() { # after its connects (the libraries, the arrs, the hub): a first bootstrap initialised — last, so one that stopped half-way runs as a bootstrap again — then its own settings
    local out
    if [[ "$SEERR_INIT" == true ]]; then
        seerr_key_store "$SEERR_JAR"
        ok "seerr arr entries verified"
    else
        out=$(seerr_api POST /settings/initialize "$SEERR_JAR") \
            || { wfail "seerr initialise call failed [HTTP $(seerr_code)]: $(head -c200 <<<"$out")"; return 0; }
        seerr_key_store "$SEERR_JAR"
        ok "seerr initialised — users sign in with their jellyfin logins"
    fi
    seerr_versioncheck_off "$SEERR_JAR"
    seerr_locallogin_off "$SEERR_JAR"
    seerr_brand_apply   # its title: the household's name (services/seerr/kit.sh)
    if signin_is authentik; then people_follow_on seerr; seerr_people_follow; ok "seerr: admin rights follow the portal's $PORTAL_ADMIN group — any change is above"; fi
}

# ---- its admins follow the portal (Dec 2026) ----
# Portal admins are Seerr admins: they approve requests and manage its users.
# Its ADMIN permission (2) grants every other (server/lib/permissions.ts), so
# that one bit is kept in step — in wire, every 15 minutes (people-sync), and
# at once after `access admin`. Its accounts are made from Jellyfin's at a
# first sign-in, with its default permissions, so a portal admin who has a
# Jellyfin account and none here gets one ahead (its import from Jellyfin),
# already admin; one who opens Seerr before Jellyfin ever saw them is admin at
# the next sync. Only accounts tied to a portal account (by Jellyfin name) are
# touched; its owner (user 1, the stack's Jellyfin admin) never — and only its
# owner may grant ADMIN (canMakePermissionsChange): the stack's key is its
# owner's. Who may sign in stays Jellyfin's, which follows the portal; ending a
# session already open waits on Seerr (docs/watchlist.md).
SEERR_ADMIN=2
seerr_people_follow() { # lib/people.sh: portal admins are Seerr admins, made ahead where Jellyfin knows them
    local key base portal why users jf ids out u name pu want has perms new id back
    key=$(env_get SEERR_API_KEY); [[ -n "$key" ]] || { info "seerr: no API key stored yet (wire seerr) — its admins wait"; return 0; }
    base="$(seerr_url)/api/v1"
    portal=$(signin_people) || { wfail "authentik: its people are unreadable — Seerr's admins not checked: $(oneline "$portal")"; return 0; }
    why=$(people_rule_ready) || { wfail "$why — Seerr's admin rights left as they are"; return 0; }
    users=$(api GET "$base/user?take=1000" "$key") || { wfail "seerr: its users are unreadable: $(oneline "$users")"; return 0; }
    # ahead: each active portal admin Jellyfin knows, with no account here — read through Jellyfin, so
    # not while it is down (a share gone holds it): doctor says why it is, not a Seerr failure (the matrix, 22 Dec 2026)
    if [[ "$(c_state "$(svc_cname jellyfin)")" != running ]]; then
        info "seerr: Jellyfin is not running — accounts made ahead wait for it (the next sync)"
    elif jf=$(api GET "$base/settings/jellyfin/users" "$key"); then
        ids=$(jq -c --argjson s "$users" --argjson j "$jf" --arg g "$PORTAL_ADMIN" "[.results[]? | select($PORTAL_PERSON_JQ)"'
            | select(.is_active == true and ([.groups_obj[]?.name] | index($g) != null)) | (.username | ascii_downcase) as $n
            | select([$s.results[]? | (.jellyfinUsername // "") | ascii_downcase] | index($n) == null)
            | ($j[]? | select((.username | ascii_downcase) == $n) | .id)]' <<<"$portal")
        if [[ "$ids" != "[]" ]] && w_would "seerr: an account for $(jq length <<<"$ids") portal admin(s) before their first visit (from Jellyfin)"; then
            out=$(api POST "$base/user/import-from-jellyfin" "$key" "$(jq -cn --argjson i "$ids" '{jellyfinUserIds: $i}')") \
                || wfail "seerr: no accounts made ahead ($(oneline "$out")) — admin at the next sync after their first visit"
            users=$(api GET "$base/user?take=1000" "$key") || { wfail "seerr: its users are unreadable: $(oneline "$users")"; return 0; }
        fi
    else wfail "seerr: Jellyfin's users unreadable through it ($(oneline "$jf")) — no accounts made ahead"; fi
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        name=$(jq -r '.jellyfinUsername' <<<"$u")
        pu=$(jq -c --arg n "${name,,}" '[.results[]? | select((.username | ascii_downcase) == $n)][0] // empty' <<<"$portal")
        [[ -n "$pu" ]] || continue   # not a portal person: theirs
        want=false
        jq -e --arg g "$PORTAL_ADMIN" '.is_active == true and ([.groups_obj[]?.name] | index($g) != null)' <<<"$pu" >/dev/null && want=true
        perms=$(jq -r '.permissions // 0' <<<"$u"); has=false; (( perms & SEERR_ADMIN )) && has=true
        [[ "$want" == "$has" ]] && continue
        w_would "seerr: '$name' $( [[ $want == true ]] && echo becomes || echo 'is no longer' ) admin (the portal's $PORTAL_ADMIN group)" || continue
        if [[ $want == true ]]; then new=$(( perms | SEERR_ADMIN )); else new=$(( perms & ~SEERR_ADMIN )); fi
        id=$(jq -r '.id' <<<"$u")
        # its own permissions route (what its settings page sends): PUT /user/<id> also takes the
        # username, which a Jellyfin account has as null and its schema refuses (400, found live 6 Dec 2026)
        out=$(api POST "$base/user/$id/settings/permissions" "$key" "$(jq -cn --argjson p "$new" '{permissions: $p}')") || true
        if back=$(api GET "$base/user/$id" "$key") && [[ "$(jq -r '.permissions' <<<"$back")" == "$new" ]]; then
            ok "seerr: '$name' $( [[ $want == true ]] && echo 'is admin' || echo 'is no longer admin' )"
        else wfail "seerr: '$name' admin rights did not hold — Seerr answered: $(oneline "$out")"; fi
    done < <(jq -c '.results[]? | select(.id != 1 and (.jellyfinUsername // "") != "")' <<<"$users")
    return 0
}

# lib/inapp.sh: every account's permissions, by name (server/lib/permissions.ts,
# develop, 25 Nov 2026). A portal person's admin follows the portal
# (seerr_people_follow); its owner (id 1) and the rest are theirs. ADMIN grants
# every other, so an admin's list is what was ticked besides it.
# shellcheck disable=SC2034  # read by name (lib/inapp.sh, inapp_rights_managed)
SEERR_RIGHTS_MANAGED="admin"
SEERR_PERMISSIONS='[["admin",2],["manage-settings",4],["manage-users",8],["manage-requests",16],["request",32],["vote",64],["auto-approve",128],["auto-approve-movies",256],["auto-approve-tv",512],["request-4k",1024],["request-4k-movies",2048],["request-4k-tv",4096],["request-advanced",8192],["view-requests",16384],["auto-approve-4k",32768],["auto-approve-4k-movies",65536],["auto-approve-4k-tv",131072],["request-movies",262144],["request-tv",524288],["manage-issues",1048576],["view-issues",2097152],["create-issues",4194304],["auto-request",8388608],["auto-request-movies",16777216],["auto-request-tv",33554432],["view-recent",67108864],["view-watchlists",134217728],["manage-blocklist",268435456],["view-blocklist",1073741824]]'
seerr_rights() {
    local key people users
    key=$(env_get SEERR_API_KEY); [[ -n "$key" ]] || { echo "no API key stored yet (wire seerr)"; return 1; }
    people=$(inapp_portal_people) || { echo "$people"; return 1; }
    users=$(api GET "$(seerr_url)/api/v1/user?take=1000" "$key") || { echo "its users are unreadable: $(oneline "$users")"; return 1; }
    # jq has no bitwise and: a bit is set when floor(p / bit) is odd
    jq -r --argjson pp "$people" --argjson bits "$SEERR_PERMISSIONS" '.results[]? | (.jellyfinUsername // .displayName // .email // ("#" + (.id | tostring))) as $n
        | (.permissions // 0) as $p | [$n,
        (if $pp != null and .id != 1 and (.jellyfinUsername // "") != "" and ($pp | has($n | ascii_downcase))
         then "=" + (if $pp[$n | ascii_downcase] then "admin" else "" end) else "-" end),
        ([$bits[] | select((($p / .[1]) | floor) % 2 == 1) | .[0]] | sort | join(","))] | @tsv' <<<"$users"
}

seerr_wire() { # wire's setup (lib/wire.sh): signed in, an arr enabled again put back; its connects, then seerr_wire_done
    hr "wire: seerr"
    svc_enabled seerr || { info "seerr not enabled — skipped"; wire_halt; return 0; }
    svc_enabled jellyfin || { wfail "seerr is enabled but jellyfin is not — seerr cannot function without it"; wire_halt; return 0; }
    wire_gate seerr jellyfin || { wire_halt; return 0; }
    seerr_session
    (( ! WIRE_HALT )) || return 0
    [[ "$SEERR_INIT" != true ]] || unwire_restore seerr   # an arr enabled again: its server back as it was (lib/unwire.sh)
    seerr_waits_prune
    wire_arrs_ready || true
}
seerr_waits_prune() { # an arr no longer enabled waits for nothing
    local s keep=""
    for s in $(state_get "$SEERR_WAITS_STATE"); do if svc_enabled "$s"; then keep+="$s "; fi; done
    if [[ -n "$keep" ]]; then state_set "$SEERR_WAITS_STATE" "${keep% }"; else state_del "$SEERR_WAITS_STATE"; fi
}

seerr_doctor() { # doctor: apps — initialised
    local spub
    spub=$(scurl -s -m 10 "$(seerr_url)/api/v1/settings/public" 2>/dev/null || true)
    case "$(jq -r '.initialized' <<<"$spub" 2>/dev/null)" in
        true)  ok "seerr initialised"; seerr_doctor_key ;;
        false) warn "seerr not initialised yet — run: ./mediastack.sh wire seerr" ;;
        *)     warn "seerr public settings unreadable — API may still be warming up" ;;
    esac
}

seerr_doctor_key() { # doctor: the stored key opens Seerr's API (notify's test and support ride on it)
    local key code
    key=$(env_get SEERR_API_KEY)
    [[ -n "$key" ]] || { warn "seerr: no API key stored yet — ./mediastack.sh wire seerr"; return 0; }
    code=$(scurl -s -m 10 -o /dev/null -w '%{http_code}' -H "X-Api-Key: $key" "$(seerr_url)/api/v1/settings/main" 2>/dev/null || true)
    case "$code" in
        2*)      ok "seerr accepts the stack API key (SEERR_API_KEY)" ;;
        401|403) d_fail "seerr rejects the stack API key (HTTP $code)" "it was regenerated in Seerr's settings" "./mediastack.sh wire seerr  # stores Seerr's current key" ;;
        *)       warn "seerr API key check inconclusive (HTTP ${code:-none})" ;;
    esac
}

support_seerr() { # support: its version and the servers it sends requests to
    local key out k
    sp_running seerr || return 0
    out=$(api GET "$(seerr_url)/api/v1/status" "") && jq -r '"version \(.version)\(if .updateAvailable then " (an update exists)" else "" end)"' <<<"$out" || echo "status unreadable: $(oneline "$out")"
    key=$(env_get SEERR_API_KEY); [[ -n "$key" ]] || { echo "no API key in .env yet (wire seerr records it)"; return 0; }
    out=$(api GET "$(seerr_url)/api/v1/settings/jellyfin" "$key") && jq -r '"jellyfin: \(.hostname // .ip // "?"):\(.port // "?"), \(.libraries // [] | map(select(.enabled)) | length) libraries enabled"' <<<"$out" || echo "jellyfin settings unreadable: $(oneline "$out")"
    for k in radarr sonarr; do
        out=$(api GET "$(seerr_url)/api/v1/settings/$k" "$key") && jq -r --arg k "$k" '.[] | "\($k) \(.name): \(.hostname):\(.port)\(if .is4k then ", 4K" else "" end)\(if .isDefault then ", default" else "" end), profile \(.activeProfileName // .activeProfileId), folder \(.activeDirectory)"' <<<"$out" || echo "$k settings unreadable: $(oneline "$out")"
    done
    return 0
}

# ---- rotate-secrets (lib/rotate.sh) ----
seerr_secrets() { svc_enabled seerr && [[ -n "$(env_get SEERR_API_KEY)" ]] && printf 'SEERR_API_KEY\tcompanion\n'; return 0; }
seerr_secret_rotate() { # Seerr makes its own (regenerate); .env takes it
    local old new out code
    old=$(env_get SEERR_API_KEY)
    http_ready seerr "$(seerr_url)/api/v1/settings/public" '^200$' || return 1   # after the restore point's restart: up before it is asked
    rotate_journal_hold SEERR_API_KEY "$old" ""
    out=$(scurl -sS -m 20 -X POST -H "X-Api-Key: $old" -w $'\n%{http_code}' "$(seerr_url)/api/v1/settings/main/regenerate" 2>&1) || true
    code=${out##*$'\n'}; out=${out%$'\n'*}
    if ! [[ "$code" =~ ^2 ]]; then fail "seerr: refused the regenerate (HTTP $code) — its key is unchanged"; rotate_journal_release; return 1; fi
    new=$(jq -r '.apiKey // empty' <<<"$out" 2>/dev/null)
    [[ -n "$new" && "$new" != "$old" ]] || { fail "seerr: regenerated, but its answer holds no new key — ./mediastack.sh wire seerr stores its current one"; return 2; }
    rotate_journal_hold SEERR_API_KEY "$old" "$new"
    env_set SEERR_API_KEY "$new"
    rotate_proven seerr "$(seerr_url)/api/v1/settings/main" "X-Api-Key: $new" "X-Api-Key: $old" || return 2
    rotate_journal_release
}

seerr_credentials() { echo "its owner is Jellyfin's admin; every Seerr sign-in is a Jellyfin account (Seerr keeps no passwords of its own)"; }   # credentials (lib/access.sh)
seerr_api_key() { env_get SEERR_API_KEY; }   # credentials' companion apps (lib/access.sh)

seerr_notify_test() { # `notify test`: Seerr sends its own test through its hub agent — proves Seerr -> hub -> ops
    [[ "$(c_state "$(svc_cname seerr)")" == running ]] || return 0
    local key cur out code
    key=$(env_get SEERR_API_KEY)
    [[ -n "$key" ]] || { info "seerr: no API key stored yet (wire seerr) — its test skipped"; return 0; }
    cur=$(scurl -sS -m 10 -H "X-Api-Key: $key" "$(seerr_url)/api/v1/settings/notifications/webhook" 2>&1) \
        || { fail "seerr: unreachable — $(oneline "$cur")"; return 1; }
    jq -e '.enabled' <<<"$cur" >/dev/null 2>&1 || { info "seerr: its hub agent is off — its test skipped (wire seerr sets it up)"; return 0; }
    out=$(scurl -sS -m 20 -X POST -H "X-Api-Key: $key" -H "Content-Type: application/json" -d "$cur" \
          -w $'\n%{http_code}' "$(seerr_url)/api/v1/settings/notifications/webhook/test" 2>&1) || true   # judged by its code
    code=${out##*$'\n'}
    if [[ "$code" =~ ^2 ]]; then ok "seerr: sent its own test through the hub — it should arrive on ops (the route Seerr's events take)"
    else fail "seerr: its test failed [HTTP $code]: $(oneline "${out%$'\n'*}")"; return 1; fi
}

# ---- what it holds for a service, taken out at disable (lib/unwire.sh) ----
seerr_links() { # PROVIDER -> its server entry for that Radarr or Sonarr instance, by name
    local p="$1" ty key out
    ty=$(svc_label "$p" mediastack.arrtype)
    [[ "$ty" == radarr || "$ty" == sonarr ]] || return 0
    key=$(env_get SEERR_API_KEY); [[ -n "$key" ]] || { echo "no SEERR_API_KEY in .env yet"; return 1; }
    out=$(api GET "$(seerr_url)/api/v1/settings/$ty" "$key") || { echo "$out"; return 1; }
    jq -c --arg n "$p" --arg k "$ty" '.[]? | select(.name == $n) | {kind: $k, entry: .}' <<<"$out"
}
seerr_link_drop() { api DELETE "$(seerr_url)/api/v1/settings/$1/$(jq -r '.id' <<<"$2")" "$(env_get SEERR_API_KEY)" >/dev/null; }   # KIND ENTRY
seerr_link_restore() { # PROVIDER KIND ENTRY — as saved (its profile, tags, folder, 4K and default flags), with the arr's current key; rc 1 with Seerr's answer on stdout
    local base key e cur id out
    base="$(seerr_url)/api/v1/settings/$2"; key=$(env_get SEERR_API_KEY)
    e=$(jq -c --arg k "$(arr_key "$1")" 'del(.id) | .apiKey = $k' <<<"$3")
    # one by its name made since (a put-back that failed, then a wire that made
    # it new): the saved settings go onto it, never a twin (as Prowlarr's, 11 Dec 2026)
    cur=$(api GET "$base" "$key") || { echo "its $2 servers are unreadable: $(oneline "$cur")"; return 1; }
    id=$(jq -r --arg n "$(jq -r '.name' <<<"$e")" '[.[]? | select(.name == $n) | .id][0] // empty' <<<"$cur")
    if [[ -n "$id" ]]; then
        out=$(api PUT "$base/$id" "$key" "$e") || { echo "onto its entry #$id: $(oneline "$out")"; return 1; }
    else
        out=$(api POST "$base" "$key" "$e") || { oneline "$out"; return 1; }
    fi
}

SEERR_JAR="" SEERR_INIT=false   # its session (seerr_session) and whether Seerr was initialised, for the connects
seerr_media_server_connect() { # PROVIDER CONSUMER — signed in by its session; a first bootstrap enables the media server's libraries, or the rest of wire seerr waits
    [[ "$SEERR_INIT" == true ]] || seerr_libraries_enable "$SEERR_JAR" || wire_halt
}
seerr_notifications_connect() { seerr_hub_agent "$SEERR_JAR"; }   # PROVIDER CONSUMER — request, media and issue events to the hub, each tagged with its event name
