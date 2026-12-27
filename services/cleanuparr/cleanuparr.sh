#!/usr/bin/env bash
# services/cleanuparr/cleanuparr.sh — Cleanuparr's API client and its
# `wire cleanuparr` role.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

# ---- cleanuparr (wave 5) ----
# Bootstrap the account (reusing the stack's arr login), store the API key,
# point it at qBittorrent, every arr and LazyLibrarian, and switch the queue cleaner on
# with its conservative upstream defaults. Existing entries: untouched.
cup_url() { svc_local_url cleanuparr; }
CUP_CODE_F="${TMPDIR:-/tmp}/.mediastack-cup-code.$$"
cup_code() { cat "$CUP_CODE_F" 2>/dev/null || echo 000; }
CUP_MASKED='••••••••'   # how Cleanuparr shows a stored secret; sent back, it means "keep the one you hold"
cup_instance_key() { # cup_instance_key SVC TYPE KEY AUTHHDR — the arr's key Cleanuparr holds (masked) is tested, then replaced when only the current one passes
    # A failed test alone does not say why (one message for every cause):
    # the arr's current key, tested the same way, tells a stale key from an
    # arr Cleanuparr cannot reach at all.
    local s="$1" ty="$2" key="$3" hdr="$4" cfg inst out
    cfg=$(cup_api GET "/configuration/$ty" "$hdr") \
        || { wfail "cleanuparr -> $s: its $ty connections are unreadable — its API key not checked [HTTP $(cup_code)]"; return 0; }
    inst=$(jq -c --arg n "$s" '[.instances[]? | select(.name == $n)][0] // empty' <<<"$cfg")
    [[ -n "$inst" ]] || return 0
    out=$(cup_api POST "/configuration/$ty/instances/test" "$hdr" "$(jq -c --arg m "$CUP_MASKED" '{url, version, apiKey: $m, instanceId: .id}' <<<"$inst")") && return 0
    if ! out=$(cup_api POST "/configuration/$ty/instances/test" "$hdr" "$(jq -c --arg k "$key" '{url, version, apiKey: $k}' <<<"$inst")"); then
        wfail "cleanuparr -> $s: its connection test failed, with $s's current key too [HTTP $(cup_code)]: $(head -c200 <<<"$out")"; return 0
    fi
    w_would "cleanuparr -> $s: give it $s's current API key (the one it holds is refused)" || return 0
    out=$(cup_api PUT "/configuration/$ty/instances/$(jq -r '.id' <<<"$inst")" "$hdr" "$(jq -c --arg k "$key" '.apiKey = $k' <<<"$inst")") \
        && ok "cleanuparr -> $s: API key updated" \
        || wfail "cleanuparr -> $s: its API key was not updated [HTTP $(cup_code)]: $(head -c200 <<<"$out")"
}

cup_api() { # cup_api METHOD PATH AUTHHDR [json-body] -> body; rc = http 2xx
    local m="$1" p="$2" hdr="$3" b="${4:-}" out code
    out=$(scurl -sS -m 20 -X "$m" ${hdr:+-H "$hdr"} -H "Content-Type: application/json" \
          ${b:+-d "$b"} -w $'\n%{http_code}' "$(cup_url)/api$p" 2>&1) \
        || { local rc=$?; printf '000' > "$CUP_CODE_F"; api_timed_out "$rc" && api_unanswered "$m" 20 || echo "$out"; return 1; }
    code=${out##*$'\n'}; printf '%s' "$code" > "$CUP_CODE_F"
    echo "${out%$'\n'*}"
    [[ "$code" =~ ^2 ]]
}

# ---- wire cleanuparr's steps: cleanuparr_wire (below) runs them in order;
# a step returning 1 has said why (wfail) and the rest cannot go on ----
cup_account_setup() { # cup_account_setup USER PASS — its account (the arr login) made and its setup completed, once
    local user="$1" pass="$2" st out
    st=$(cup_api GET /auth/status "" || true)   # soft read: unread = not set up: the setup call below answers 409 when it is, which is accepted
    if [[ "$(jq -r '.setupCompleted' <<<"$st" 2>/dev/null)" != true ]]; then
        if w_would "create cleanuparr's account ('$user' — same login as the arrs) and complete setup"; then
            out=$(cup_api POST /auth/setup/account "" "$(jq -cn --arg u "$user" --arg p "$pass" '{username:$u,password:$p}')")
            [[ "$(cup_code)" =~ ^2 || "$(cup_code)" == 409 ]] \
                || { wfail "cleanuparr account creation rejected [HTTP $(cup_code)]: $(head -c200 <<<"$out")"; return 1; }
            out=$(cup_api POST /auth/setup/complete "")
            [[ "$(cup_code)" =~ ^2 || "$(cup_code)" == 409 ]] \
                || { wfail "cleanuparr setup completion rejected [HTTP $(cup_code)]: $(head -c200 <<<"$out")"; return 1; }
            ok "account created — sign in with the arr login (view: credentials)"
        fi
    else
        ok "account already set up"
    fi
}

CUP_KEY=""
cup_wire_key() { # cup_wire_key USER PASS -> CUP_KEY: its durable API key (a dry run only reads the stored one)
    local user="$1" pass="$2" out tok
    CUP_KEY=""
    if (( WIRE_DRY )); then
        # a dry run does not sign in: the stored key reads Cleanuparr (a key
        # refused or missing is drift, never a quiet stop)
        CUP_KEY=$(env_get CLEANUPARR_API_KEY)
        if [[ -z "$CUP_KEY" ]] || ! cup_api GET /account/api-key "X-Api-Key: $CUP_KEY" >/dev/null; then
            w_would "cleanuparr: sign in and store its API key (CLEANUPARR_API_KEY $([[ -n "$CUP_KEY" ]] && echo "is refused" || echo "is not stored yet"))" || true
            return 1
        fi
    else
        # login -> bearer -> durable API key
        out=$(cup_api POST /auth/login "" "$(jq -cn --arg u "$user" --arg p "$pass" '{username:$u,password:$p}')") \
            || { wfail "cleanuparr rejected the arr login [HTTP $(cup_code)]: $(head -c200 <<<"$out")
     if you changed its password in the UI, this is expected — its config stays yours"; return 1; }
        tok=$(jq -r '.tokens.accessToken // empty' <<<"$out")
        [[ -n "$tok" ]] || { wfail "cleanuparr login gave no access token: $(head -c200 <<<"$out")"; return 1; }
        CUP_KEY=$(cup_api GET /account/api-key "Authorization: Bearer $tok" | jq -r '.apiKey // empty' 2>/dev/null || true)   # soft read: checked on the next line
        [[ -n "$CUP_KEY" ]] || { wfail "could not read cleanuparr's API key [HTTP $(cup_code)]"; return 1; }
        [[ "$(env_get CLEANUPARR_API_KEY)" == "$CUP_KEY" ]] || env_set CLEANUPARR_API_KEY "$CUP_KEY"
    fi
}

cup_dl_key() { # cup_dl_key PROVIDER KEY-HEADER CLIENTS-JSON NAME ENTRY-JSON — the existing entry signs in with the provider's current API key (given once: role_key_given)
    local p=$1 hdr=$2 name=$4 e=$5 body out
    [[ -n "$(jq -r '.apiKey // empty' <<<"$e")" ]] || return 0   # the provider has no key: its login it is
    role_key_given "$p" cleanuparr && return 0
    w_would "cleanuparr: '$name' signs in with $p's current API key, not a login" || return 0
    body=$(jq -c --arg n "$name" --slurpfile e <(printf '%s' "$e") \
        '$e[0] as $e | [.clients[]? | select(.name == $n)][0] | .apiKey = $e.apiKey | .username = "" | .password = ""' <<<"$3")
    # tested first: a key it cannot use leaves the entry as it was
    out=$(cup_api POST /configuration/download_client/test "$hdr" "$body") \
        || { wfail "cleanuparr: '$name' cannot reach $p with its API key [HTTP $(cup_code)]: $(head -c200 <<<"$out") — the entry left as it was"; return 0; }
    out=$(cup_api PUT "/configuration/download_client/$(jq -r '.id' <<<"$body")" "$hdr" "$body") \
        || { wfail "cleanuparr: '$name' did not take $p's API key [HTTP $(cup_code)]: $(head -c200 <<<"$out")"; return 0; }
    role_key_mark "$p" cleanuparr
    ok "cleanuparr: '$name' signs in with $p's API key"
}

cleanuparr_download_client_connect() { # PROVIDER CONSUMER — the download client connected by name (made when absent), the others switched off once it is
    local dl=$1 KH cdc="" p e name other cst cbody dc out dl_ok=1
    KH="X-Api-Key: ${CUP_KEY:-$(env_get CLEANUPARR_API_KEY)}"
    if ! cdc=$(cup_api GET /configuration/download_client "$KH"); then
        wfail "cleanuparr: could not read its download clients — nothing created [HTTP $(cup_code)]"
    else
        e=$(role_entry "$dl" download-client cleanuparr); name=$(jq -r '.name' <<<"$e")
        if [[ " $(jq -r '[.clients[]?.name] | join(" ")' <<<"$cdc" 2>/dev/null) " == *" $name "* ]]; then
            ok "$name already connected — untouched"
            cst=$(addr_of "$(jq -r --arg n "$name" '.clients[]? | select(.name == $n) | .host' <<<"$cdc" 2>/dev/null | sed -n 1p)")
            if addr_stale "cleanuparr -> $dl" "$dl" "$cst"; then
                cbody=$(jq -c --arg n "$name" --slurpfile e <(printf '%s' "$e") \
                    '$e[0] as $e | [.clients[]? | select(.name == $n)][0] | .host = $e.host | .username = $e.username | .password = $e.password
                     | if ($e.apiKey // "") != "" then .apiKey = $e.apiKey else . end' <<<"$cdc")
                addr_repoint "cleanuparr -> $dl" "$cst" "$(svc_addr "$dl")" -- \
                    cup_api PUT "/configuration/download_client/$(jq -r '.id' <<<"$cbody")" "$KH" "$cbody"
                # the re-point changed the entry: what follows works from what it is now
                if (( ! WIRE_DRY )); then
                    cdc=$(cup_api GET /configuration/download_client "$KH") \
                        || { wfail "cleanuparr: could not re-read its download clients [HTTP $(cup_code)]"; return 0; }
                fi
            fi
            if [[ "$(jq -r --arg n "$name" '.clients[]? | select(.name == $n) | .enabled' <<<"$cdc")" == false ]] \
                && w_would "cleanuparr: switch $name back on — it is the download client"; then
                cbody=$(jq -c --arg n "$name" '[.clients[]? | select(.name == $n)][0] | .enabled = true' <<<"$cdc")
                out=$(cup_api PUT "/configuration/download_client/$(jq -r '.id' <<<"$cbody")" "$KH" "$cbody") \
                    && ok "cleanuparr: $name switched back on" || wfail "cleanuparr: switching $name back on was rejected [HTTP $(cup_code)]"
            fi
            cup_dl_key "$dl" "$KH" "$cdc" "$name" "$e"
        elif w_would "cleanuparr: connect $name (the download client)"; then
            dc=$(jq -c '{enabled: true} + del(.priority)' <<<"$e")
            out=$(cup_api POST /configuration/download_client/test "$KH" "$dc") \
                || { wfail "cleanuparr could not reach $(jq -r '.typeName' <<<"$e") [HTTP $(cup_code)]: $(head -c200 <<<"$out")"; wire_halt; return 0; }   # the rest of wire cleanuparr waits for it, as before
            if out=$(cup_api POST /configuration/download_client "$KH" "$dc"); then
                ok "$name connected"
                [[ -z "$(jq -r '.apiKey // empty' <<<"$e")" ]] || role_key_mark "$dl" cleanuparr
            else
                wfail "$name entry rejected [HTTP $(cup_code)]: $(head -c200 <<<"$out")"; dl_ok=0
            fi
        fi
        # the others go off only once the chosen one is there: never no client at all
        (( dl_ok )) || warn "cleanuparr: the other download clients stay on — $name could not be connected"
        if (( dl_ok )); then for p in $(role_all_providers download-client cleanuparr); do
            [[ "$p" == "$dl" ]] && continue
            other=$(role_entry_name "$p" download-client cleanuparr)
            [[ "$(jq -r --arg n "$other" '.clients[]? | select(.name == $n) | .enabled' <<<"$cdc")" == true ]] || continue
            w_would "cleanuparr: switch off '$other' — the download client is $dl" || continue
            cbody=$(jq -c --arg n "$other" '[.clients[]? | select(.name == $n)][0] | .enabled = false' <<<"$cdc")
            out=$(cup_api PUT "/configuration/download_client/$(jq -r '.id' <<<"$cbody")" "$KH" "$cbody") \
                && ok "cleanuparr: '$other' switched off (kept, not deleted)" || wfail "cleanuparr: switching off '$other' was rejected [HTTP $(cup_code)]"
        done; fi
    fi
}



cup_instance() { # cup_instance SVC TYPE KEY VERSION KEY-HEADER — SVC connected under its name (create-if-missing); an existing one's address and key kept current
    local s="$1" ty="$2" key="$3" ver="$4" KH="$5" cfg names out ist ibody
    cfg=$(cup_api GET "/configuration/$ty" "$KH") \
        || { wfail "cleanuparr: could not read its $ty connections — nothing created [HTTP $(cup_code)]"; return 0; }
    names=$(jq -r '[.instances[]?.name] | join(" ")' <<<"$cfg" 2>/dev/null)
    if [[ " $names " == *" $s "* ]]; then
        ok "$s already connected — yours to manage (its address and API key kept current)"
        cup_instance_key "$s" "$ty" "$key" "$KH"
        ist=$(addr_of "$(jq -r --arg n "$s" '.instances[]? | select(.name==$n) | .url' <<<"$cfg" 2>/dev/null | sed -n 1p)")
        if addr_stale "cleanuparr -> $s" "$s" "$ist"; then
            ibody=$(jq -c --arg n "$s" --arg u "http://$(svc_addr "$s")" '[.instances[]? | select(.name==$n)][0] | .url = $u' <<<"$cfg")
            addr_repoint "cleanuparr -> $s" "$ist" "$(svc_addr "$s")" -- \
                cup_api PUT "/configuration/$ty/instances/$(jq -r '.id' <<<"$ibody")" "$KH" "$ibody"
        fi
        return 0
    fi
    w_would "cleanuparr: connect $s" || return 0
    out=$(cup_api POST "/configuration/$ty/instances" "$KH" \
          "$(jq -cn --arg n "$s" --arg u "http://$(svc_addr "$s")" --arg k "$key" --argjson v "$ver" \
             '{enabled:true,name:$n,url:$u,apiKey:$k,version:$v}')") \
        && ok "$s connected" \
        || wfail "$s: cleanuparr rejected it [HTTP $(cup_code)]: $(head -c200 <<<"$out")"
}

cup_queue_cleaner() { # cup_queue_cleaner KEY-HEADER — its queue cleaner on, upstream's conservative defaults kept
    local KH="$1"
    local cfg out
    # queue cleaner: switch on, keep upstream's conservative defaults
    cfg=$(cup_api GET /configuration/queue_cleaner "$KH" || true)   # soft read: unread = nothing written: the PUT needs the config it read
    if [[ "$(jq -r '.enabled' <<<"$cfg" 2>/dev/null)" == true ]]; then
        ok "queue cleaner already on — its settings are yours to manage in the UI"
    elif [[ -n "$cfg" ]]; then
        if w_would "cleanuparr: switch its queue cleaner on (conservative defaults)"; then
            out=$(cup_api PUT /configuration/queue_cleaner "$KH" "$(jq -c '.enabled = true' <<<"$cfg")") \
                && ok "queue cleaner enabled (conservative defaults — tune in its UI)" \
                || wfail "could not enable the queue cleaner [HTTP $(cup_code)]: $(head -c200 <<<"$out")"
        fi
    else
        wfail "could not read the queue-cleaner config [HTTP $(cup_code)]"
    fi

}

# ---- the malware blocker: each download keeps only the files its arr imports ----
# Fake releases are the threat: an "episode" that is a Windows shortcut or a
# program (.mkv.lnk, .exe). Cleanuparr checks each download in an arr's queue
# (only those: a torrent added by hand is never touched) against a list per
# arr type; mediastack's lists are allow-lists of the types each arr imports
# (services/cleanuparr/blocklists: video and subtitles for Sonarr and Radarr,
# audio for Lidarr, books and audiobooks for LazyLibrarian) — every other
# file is skipped, an archive included. A
# download with nothing left is removed from the client, blocklisted in the
# arr and searched again. Ours, not Cleanuparr's official lists: those it
# fetches from cleanuparr.pages.dev every 5 minutes, and its allow-list
# lacks .ts, .webm and others. qBittorrent's own excluded file names stay
# off: they apply to every torrent, the ones added by hand too.
CUP_LISTS_DIR=mediastack-blocklists   # under its /config (CONFIG_ROOT/cleanuparr)
cup_blocklists_sync() { # the lists in the repo, copied into its config folder when they differ (its user's, read-only to it) — before the blocker is pointed at them: it refuses a path with no file
    local src="$SCRIPT_DIR/services/cleanuparr/blocklists" dst f uid gid
    dst="$(env_get CONFIG_ROOT)/cleanuparr/$CUP_LISTS_DIR"; uid=$(env_get CLEANUPARR_UID); gid=$(env_get MEDIA_GROUP_GID)
    for f in "$src"/*; do
        sudo cmp -s "$f" "$dst/${f##*/}" 2>/dev/null && continue
        w_would "cleanuparr: its list of the files ${f##*/} downloads keep ($dst)" || continue
        sudo install -d -m 755 -o "$uid" -g "$gid" "$dst"
        sudo install -m 644 -o "$uid" -g "$gid" "$f" "$dst/${f##*/}"
    done
}
cup_malware_blocker() { # KEY-HEADER — its malware blocker on once, with mediastack's allow-lists; changed in its UI afterwards, it is yours
    local KH="$1" cur body out ll=false
    cup_blocklists_sync
    cur=$(cup_api GET /configuration/malware_blocker "$KH") || { wfail "cleanuparr: its malware blocker settings are unreadable [HTTP $(cup_code)]: $(oneline "$cur")"; return 0; }
    if [[ -n "$(state_get CUP_MALWARE_SET)" ]]; then ok "cleanuparr: malware blocker set up — yours to manage in its UI"; return 0; fi
    case "$(jq -r '.enabled' <<<"$cur" 2>/dev/null)" in
        true)  state_set CUP_MALWARE_SET 1; ok "cleanuparr: its malware blocker was already on — its lists left as you set them"; return 0 ;;
        false) ;;
        *)     wfail "cleanuparr: its malware blocker setting is unreadable: $(oneline "$cur")"; return 0 ;;
    esac
    if svc_enabled lazylibrarian; then ll=true; fi
    w_would "cleanuparr: switch its malware blocker on — a download keeps only video and subtitles (Sonarr, Radarr), audio (Lidarr)$([[ $ll == true ]] && echo " or books and audiobooks (LazyLibrarian)"); one with nothing left is removed, blocklisted and searched again" || return 0
    # its settings go back whole (the PUT takes all); its schedule its own
    body=$(jq -c --arg v "/config/$CUP_LISTS_DIR/video" --arg a "/config/$CUP_LISTS_DIR/audio" --arg b "/config/$CUP_LISTS_DIR/books" --argjson ll "$ll" '
        .enabled = true | .deleteIfAnyFileBlocked = false
        | .sonarr = {enabled: true, blocklistType: "Whitelist", blocklistPath: $v}
        | .radarr = {enabled: true, blocklistType: "Whitelist", blocklistPath: $v}
        | .lidarr = {enabled: true, blocklistType: "Whitelist", blocklistPath: $a}
        | if $ll then .lazyLibrarian = {enabled: true, blocklistType: "Whitelist", blocklistPath: $b} else . end' <<<"$cur")
    out=$(cup_api PUT /configuration/malware_blocker "$KH" "$body") \
        || { wfail "cleanuparr refused its malware blocker [HTTP $(cup_code)]: $(oneline "$out")"; return 0; }
    cur=$(cup_api GET /configuration/malware_blocker "$KH") || { wfail "cleanuparr: its malware blocker settings are unreadable after the change [HTTP $(cup_code)]"; return 0; }
    jq -e --arg v "/config/$CUP_LISTS_DIR/video" '.enabled and .sonarr.blocklistType == "Whitelist" and .sonarr.blocklistPath == $v' <<<"$cur" >/dev/null 2>&1 \
        || { wfail "cleanuparr answered, but its malware blocker is not as sent: $(oneline "$cur")"; return 0; }
    state_set CUP_MALWARE_SET 1
    if [[ $ll == true ]]; then state_set CUP_MALWARE_BOOKS_SET 1; fi
    ok "cleanuparr: malware blocker on — downloads keep only the files their app imports"
}

cup_malware_books() { # KEY-HEADER — LazyLibrarian's downloads keep only books and audiobooks: its list on once, in a blocker set up before it was (patch-time stacks); yours afterwards
    local KH="$1" cur out
    svc_enabled lazylibrarian || return 0
    [[ -n "$(state_get CUP_MALWARE_SET)" ]] || return 0   # the blocker not set up yet: cup_malware_blocker sets LazyLibrarian's list with the rest
    if [[ -n "$(state_get CUP_MALWARE_BOOKS_SET)" ]]; then ok "cleanuparr: LazyLibrarian's downloads keep only books — yours to manage in its UI"; return 0; fi
    cur=$(cup_api GET /configuration/malware_blocker "$KH") || { wfail "cleanuparr: its malware blocker settings are unreadable [HTTP $(cup_code)]: $(oneline "$cur")"; return 0; }
    if [[ "$(jq -r '.lazyLibrarian.enabled' <<<"$cur" 2>/dev/null)" == true ]]; then
        state_set CUP_MALWARE_BOOKS_SET 1; ok "cleanuparr: LazyLibrarian's list was already on — left as you set it"; return 0
    fi
    if [[ "$(jq -r '.enabled' <<<"$cur" 2>/dev/null)" != true ]]; then
        info "cleanuparr: its malware blocker is off (turned off in its UI) — LazyLibrarian's list not set; switch the blocker on there to use it"; return 0
    fi
    w_would "cleanuparr: LazyLibrarian's downloads keep only books and audiobooks (its malware blocker list)" || return 0
    out=$(cup_api PUT /configuration/malware_blocker "$KH" "$(jq -c --arg b "/config/$CUP_LISTS_DIR/books" '.lazyLibrarian = {enabled: true, blocklistType: "Whitelist", blocklistPath: $b}' <<<"$cur")") \
        || { wfail "cleanuparr refused LazyLibrarian's list [HTTP $(cup_code)]: $(oneline "$out")"; return 0; }
    cur=$(cup_api GET /configuration/malware_blocker "$KH") || { wfail "cleanuparr: its malware blocker settings are unreadable after the change [HTTP $(cup_code)]"; return 0; }
    jq -e --arg b "/config/$CUP_LISTS_DIR/books" '.lazyLibrarian.enabled and .lazyLibrarian.blocklistType == "Whitelist" and .lazyLibrarian.blocklistPath == $b' <<<"$cur" >/dev/null 2>&1 \
        || { wfail "cleanuparr answered, but LazyLibrarian's list is not as sent: $(oneline "$(jq -c '.lazyLibrarian' <<<"$cur")")"; return 0; }
    state_set CUP_MALWARE_BOOKS_SET 1; ok "cleanuparr: LazyLibrarian's downloads keep only books and audiobooks"
}

cup_status_off() { # KEY-HEADER — its update check off once (the stack owns updates): turned back on in its UI, it stays on
    # it asks cleanuparr-status.pages.dev every 10 minutes (StatusCheckEnabled,
    # on by default: AppStatusRefreshService) — found by the live audit's
    # outbound census, 1 Dec 2026. Its settings go back whole: the PUT takes all
    local KH="$1" cur out
    cur=$(cup_api GET /configuration/general "$KH") || { wfail "cleanuparr: its general settings are unreadable [HTTP $(cup_code)]: $(oneline "$cur")"; return 0; }
    case "$(jq -r '.statusCheckEnabled' <<<"$cur" 2>/dev/null)" in
        false) [[ -n "$(state_get CUP_STATUS_OFF)" ]] || state_set CUP_STATUS_OFF 1; ok "cleanuparr: no update check (the stack owns updates)"; return 0 ;;
        true)  [[ -z "$(state_get CUP_STATUS_OFF)" ]] || { ok "cleanuparr: its update check was turned on in its UI — untouched"; return 0; } ;;
        *)     wfail "cleanuparr: its update-check setting is unreadable: $(oneline "$cur")"; return 0 ;;
    esac
    w_would "cleanuparr: stop its update check (cleanuparr-status.pages.dev, every 10 minutes)" || return 0
    out=$(cup_api PUT /configuration/general "$KH" "$(jq -c '.statusCheckEnabled = false' <<<"$cur")") \
        || { wfail "cleanuparr refused to stop its update check [HTTP $(cup_code)]: $(oneline "$out")"; return 0; }
    cur=$(cup_api GET /configuration/general "$KH") || { wfail "cleanuparr: its general settings are unreadable after the change [HTTP $(cup_code)]"; return 0; }
    [[ "$(jq -r '.statusCheckEnabled' <<<"$cur")" == false ]] || { wfail "cleanuparr answered but still checks for updates"; return 0; }
    state_set CUP_STATUS_OFF 1; ok "cleanuparr: update check stopped (the stack owns updates)"
}

cup_hub() { # cup_hub KEY-HEADER — ops notifications via the hub, when the hub is wired
    local KH="$1"
    # ops notifications via the hub, when the hub is wired
    hub_configured || return 0
    local cnp="" out ast abody
    if ! cnp=$(cup_api GET /configuration/notification_providers "$KH"); then
        wfail "cleanuparr: could not read its notification providers — nothing created [HTTP $(cup_code)]"
    elif [[ " $(jq -r '[.providers[]?.name] | join(" ")' <<<"$cnp" 2>/dev/null) " == *" mediastack-apprise "* ]]; then
        ok "already notifies the hub — untouched"
        ast=$(addr_of "$(jq -r '.providers[]? | select(.name=="mediastack-apprise") | (.url // .configuration.url // "")' <<<"$cnp" 2>/dev/null | sed -n 1p)")
        if addr_stale "cleanuparr -> apprise" apprise "$ast"; then
            # GET nests events{} and configuration{}; PUT takes them flat —
            # a naive round trip would reset every event toggle to false
            abody=$(jq -c --arg u "http://$(svc_addr apprise)" '[.providers[]? | select(.name=="mediastack-apprise")][0]
                | {name, isEnabled} + .events
                  + (.configuration | {mode, url: $u, key, tags: (.tags // ""), serviceUrls})' <<<"$cnp")
            addr_repoint "cleanuparr -> apprise" "$ast" "$(svc_addr apprise)" -- \
                cup_api PUT "/configuration/notification_providers/apprise/$(jq -r --arg n mediastack-apprise '.providers[]? | select(.name==$n) | .id' <<<"$cnp" | sed -n 1p)" "$KH" "$abody"
        fi
    elif w_would "cleanuparr: notify the hub (tag: ops)"; then
        out=$(cup_api POST /configuration/notification_providers/apprise "$KH" \
              "$(jq -cn --arg u "http://$(svc_addr apprise)" '{name:"mediastack-apprise",isEnabled:true,mode:"Api",
                          url:$u,key:"mediastack",tags:"ops",
                          onQueueItemDeleted:true,onDownloadCleaned:true,
                          onStalledStrike:true,onFailedImportStrike:true}')") \
            && ok "now notifies the hub (tag: ops)" \
            || wfail "hub connection rejected [HTTP $(cup_code)]: $(head -c200 <<<"$out")"
    fi
}

cleanuparr_wire() { # wire's setup (lib/wire.sh): its account and key, its portal sign-in; the download client, the arrs and the hub are its connects, its cleaners then cleanuparr_wire_done
    hr "wire: cleanuparr"
    svc_enabled cleanuparr || { info "cleanuparr not enabled — skipped"; wire_halt; return 0; }
    wire_gate cleanuparr || { wire_halt; return 0; }
    http_ready cleanuparr "$(cup_url)/health" '^2' || { wire_halt; return 0; }

    local user pass
    user=$(env_get ARR_USER); pass=$(env_get ARR_PASSWORD)
    [[ -n "$user" && -n "$pass" ]] || { wfail "cleanuparr bootstrap reuses the arr login — run 'wire arr' first (a full 'wire' does both in order)"; wire_halt; return 0; }
    cup_account_setup "$user" "$pass" || { wire_halt; return 0; }
    cup_wire_key "$user" "$pass" || { wire_halt; return 0; }
    unwire_restore cleanuparr   # an arr enabled again: its connection back as it was (lib/unwire.sh)
    cup_oidc "X-Api-Key: $CUP_KEY"
    wire_arrs_ready || true
}
cleanuparr_wire_done() { # after its connects, as before them (12b stage 4b): the cleaners its connected clients and arrs are cleaned by
    local KH="X-Api-Key: $CUP_KEY"
    cup_queue_cleaner "$KH"
    cup_malware_blocker "$KH"
    cup_malware_books "$KH"
    cup_status_off "$KH"
}

# ---- sign-in through the portal (docs/design-logins.md) ----
# Its own OIDC, never exclusive: its login page gets a button to the portal,
# its password stays (the way in with the portal down, and the script's). Its
# sign-in is the blueprint's application mediastack-signin-cleanuparr, which
# admits whoever its card does (ak_signin_rule). With no linked identity,
# anyone that application lets through signs in as its one account. Its
# "disable auth for local addresses" is never used: it trusts every private
# range, and its API key with it.
CUP_CLIENT=mediastack-cleanuparr
cup_oidc_want() { # -> the sign-in settings mediastack manages (its /api/account/oidc keys; the secret apart)
    jq -cn --arg i "$(authentik_signin_issuer cleanuparr)" --arg t "$(env_get PORTAL_TITLE)" --arg r "$(svc_url cleanuparr)" --arg c "$CUP_CLIENT" \
        '{enabled: true, issuerUrl: $i, clientId: $c, scopes: "openid profile email", providerName: $t,
          # behind Traefik it would guess http:// from the request
          redirectUrl: $r, exclusiveMode: false}'
}
cup_oidc_holds() { jq -e --argjson w "$2" '. as $c | $w | to_entries | all(.value == $c[.key])' <<<"$1" >/dev/null 2>&1; }   # CUR WANT
cup_secret_mark() { sha256sum <<<"$(env_get AUTHENTIK_CLEANUPARR_CLIENT_SECRET)" | cut -c1-16; }   # its secret reads back masked

cup_oidc() { # KEYHDR — the portal's button while the portal runs; ours taken away when it does not (GATE_UNTRUSTED: disable authentik); another provider's never touched
    local KH="$1" cur want out
    cur=$(cup_api GET /account/oidc "$KH") || { wfail "cleanuparr: its sign-in settings are unreadable [HTTP $(cup_code)]: $(oneline "$cur")"; return 0; }
    if ! signin_is authentik || [[ -n "${GATE_UNTRUSTED:-}" ]]; then cup_oidc_off "$KH" "$cur"; return 0; fi
    if [[ "$(jq -r '.enabled' <<<"$cur")" == true && "$(jq -r '.clientId' <<<"$cur")" != "$CUP_CLIENT" ]]; then
        ok "cleanuparr: signs in through a provider you set up ($(jq -r '.providerName' <<<"$cur")) — untouched"; return 0
    fi
    want=$(cup_oidc_want)
    if cup_oidc_holds "$cur" "$want" && [[ "$(state_get CLEANUPARR_OIDC_SECRET)" == "$(cup_secret_mark)" ]]; then
        ok "cleanuparr: sign-in through the portal"
    else
        w_would "cleanuparr: sign in through the portal (a button on its login page; its password stays)" || return 0
        out=$(cup_api PUT /account/oidc "$KH" "$(jq -c --arg s "$(env_get AUTHENTIK_CLEANUPARR_CLIENT_SECRET)" '. + {clientSecret: $s}' <<<"$want")") \
            || { wfail "cleanuparr refused its sign-in settings [HTTP $(cup_code)]: $(oneline "$out")"; return 0; }
        cur=$(cup_api GET /account/oidc "$KH") && cup_oidc_holds "$cur" "$want" \
            || { wfail "cleanuparr answered, but did not keep its sign-in settings: $(oneline "$cur")"; return 0; }
        state_set CLEANUPARR_OIDC_SECRET "$(cup_secret_mark)"
        ok "cleanuparr: sign-in through the portal set up"
    fi
    # proven: its button leads to the portal — it reads the portal's
    # discovery document from inside the stack to build that address
    out=$(cup_api POST /auth/oidc/start "") && [[ "$(jq -r '.authorizationUrl // empty' <<<"$out" 2>/dev/null)" == "$(authentik_portal)/"* ]] \
        || wfail "cleanuparr: its portal button does not lead to the portal [HTTP $(cup_code)]: $(oneline "$out") — it reads $(authentik_signin_issuer cleanuparr).well-known/openid-configuration from inside the stack (production certificates are required; the portal's setup applied: ./mediastack.sh doctor)"
}

cup_oidc_off() { # KEYHDR CUR — our button off, and exclusive mode with it (with the portal gone it would lock everyone out); not ours: untouched
    local KH="$1" cur="$2" out
    [[ "$(jq -r '.clientId' <<<"$cur")" == "$CUP_CLIENT" ]] || return 0
    [[ "$(jq -r '.enabled' <<<"$cur")" == true || "$(jq -r '.exclusiveMode' <<<"$cur")" == true ]] || return 0
    w_would "cleanuparr: take its portal button away — its own password is the way in" || return 0
    # the masked secret goes back as it came: Cleanuparr keeps the one it holds
    out=$(cup_api PUT /account/oidc "$KH" "$(jq -c '{enabled: false, exclusiveMode: false, issuerUrl, clientId, clientSecret, scopes, providerName, redirectUrl}' <<<"$cur")") \
        || { wfail "cleanuparr refused to take its portal button away [HTTP $(cup_code)]: $(oneline "$out")"; return 0; }
    cur=$(cup_api GET /account/oidc "$KH") && jq -e '.enabled == false and .exclusiveMode == false' <<<"$cur" >/dev/null 2>&1 \
        && ok "cleanuparr: no portal button — it signs in with its own password" \
        || wfail "cleanuparr answered, but still shows its portal button: $(oneline "$cur")"
}

cleanuparr_gate_login() { # `disable authentik` (GATE_UNTRUSTED=1): its portal button goes before the portal does
    local akey; akey=$(env_get CLEANUPARR_API_KEY)
    [[ -n "$akey" ]] || { wfail "cleanuparr: no API key in .env, so its sign-in settings cannot be read — run: ./mediastack.sh wire cleanuparr"; return 0; }
    http_ready cleanuparr "$(cup_url)/health" '^2' || return 0
    cup_oidc "X-Api-Key: $akey"
}

cleanuparr_arr_login_follow() { # cleanuparr_arr_login_follow OLD-USER OLD-PASS — set-credentials arr: its account's password follows (the new one in .env)
    local olduser="$1" oldpass="$2" user pass lout ltok
    user=$(env_get ARR_USER); pass=$(env_get ARR_PASSWORD)
    lout=$(cup_api POST /auth/login "" "$(jq -cn --arg u "$olduser" --arg p "$oldpass" '{username:$u,password:$p}')" || true)
    ltok=$(jq -r '.tokens.accessToken // empty' <<<"$lout" 2>/dev/null)
    if [[ -n "$ltok" ]]; then
        cup_api PUT /account/password "Authorization: Bearer $ltok" \
            "$(jq -cn --arg c "$oldpass" --arg n "$pass" '{currentPassword:$c,newPassword:$n}')" >/dev/null \
            && ok "cleanuparr account password rotated in step" \
            || warn "cleanuparr refused the password change [HTTP $(cup_code)] — change it in its UI (login: '$olduser' + the OLD password)"
    else
        warn "could not sign in to cleanuparr with the previous login — rotate its password in its UI"
    fi
    [[ "$user" == "$olduser" ]] || warn "cleanuparr's username stays '$olduser' (no API to change it)"
}

cleanuparr_dl_login_resync() { # cleanuparr_dl_login_resync PROVIDER — after its login changed: Cleanuparr's entry for it takes the new one
    local p="$1" KH dcs name e id ent
    svc_enabled cleanuparr && [[ -n "$(env_get CLEANUPARR_API_KEY)" ]] || return 0
    KH="X-Api-Key: $(env_get CLEANUPARR_API_KEY)"
    name=$(role_entry_name "$p" download-client cleanuparr)
    dcs=$(cup_api GET /configuration/download_client "$KH") \
        || { wfail "cleanuparr: could not read its download clients — its $p login was NOT updated; fix in its UI [HTTP $(cup_code)]"; return 0; }
    id=$(jq -r --arg n "$name" '.clients[]? | select(.name == $n) | .id' <<<"$dcs" 2>/dev/null | sed -n 1p)
    [[ -n "$id" ]] || return 0
    e=$(role_entry "$p" download-client cleanuparr)
    [[ -z "$(jq -r '.apiKey // empty' <<<"$e")" ]] || { info "cleanuparr: '$name' signs in with $p's API key — the login change does not apply"; return 0; }
    ent=$(jq -c --arg i "$id" --slurpfile e <(printf '%s' "$e") '$e[0] as $e | .clients[] | select(.id == $i) | .username = $e.username | .password = $e.password' <<<"$dcs")
    cup_api PUT "/configuration/download_client/$id" "$KH" "$ent" >/dev/null \
        && ok "cleanuparr: '$name' connection updated" \
        || wfail "cleanuparr: '$name' connection not updated [HTTP $(cup_code)] — fix in its UI"
}

# ---- rotate-secrets (lib/rotate.sh) ----
cleanuparr_secrets() { svc_enabled cleanuparr && [[ -n "$(env_get CLEANUPARR_API_KEY)" ]] && printf 'CLEANUPARR_API_KEY\t\n'; return 0; }
cleanuparr_secret_rotate() { # Cleanuparr makes its own (regenerate); .env takes it
    local old new out
    old=$(env_get CLEANUPARR_API_KEY)
    http_ready cleanuparr "$(cup_url)/health" '^2' || return 1   # after the restore point's restart: up before it is asked
    rotate_journal_hold CLEANUPARR_API_KEY "$old" ""
    out=$(cup_api POST /account/api-key/regenerate "X-Api-Key: $old") \
        || { fail "cleanuparr: refused the regenerate [HTTP $(cup_code)] — its key is unchanged"; rotate_journal_release; return 1; }
    new=$(jq -r '.apiKey // empty' <<<"$out" 2>/dev/null)
    [[ -n "$new" && "$new" != "$old" ]] || { fail "cleanuparr: regenerated, but its answer holds no new key — ./mediastack.sh wire cleanuparr stores its current one"; return 2; }
    rotate_journal_hold CLEANUPARR_API_KEY "$old" "$new"
    env_set CLEANUPARR_API_KEY "$new"
    rotate_proven cleanuparr "$(cup_url)/api/account/api-key" "X-Api-Key: $new" "X-Api-Key: $old" || return 2
    rotate_journal_release
}

# ---- what it holds for a service, taken out at disable (lib/unwire.sh) ----
cup_khdr() { echo "X-Api-Key: $(env_get CLEANUPARR_API_KEY)"; }
cleanuparr_links() { # PROVIDER -> its connection to that arr (or LazyLibrarian), by name; a download client's entry at --purge
    local p="$1" ty out name
    [[ -n "$(env_get CLEANUPARR_API_KEY)" ]] || { echo "no CLEANUPARR_API_KEY in .env yet"; return 1; }
    if [[ "$p" == lazylibrarian ]]; then ty=lazylibrarian; else ty=$(svc_label "$p" mediastack.arrtype); fi
    if [[ "$ty" == lazylibrarian ]] || { [[ -n "$ty" ]] && arr_known "$ty"; }; then
        out=$(cup_api GET "/configuration/$ty" "$(cup_khdr)") || { echo "its $ty connections: HTTP $(cup_code)"; return 1; }
        jq -c --arg n "$p" --arg t "$ty" '.instances[]? | select(.name == $n) | {kind: $t, entry: .}' <<<"$out"
    elif [[ "${UNWIRE_MODE:-}" == purge && -f "$(role_file "$p" download-client cleanuparr)" ]]; then
        name=$(role_entry_name "$p" download-client cleanuparr)
        out=$(cup_api GET /configuration/download_client "$(cup_khdr)") || { echo "its download clients: HTTP $(cup_code)"; return 1; }
        jq -c --arg n "$name" '.clients[]? | select(.name == $n) | {kind: "download_client", entry: .}' <<<"$out"
    fi
    return 0
}
cleanuparr_link_drop() { # KIND ENTRY
    if [[ "$1" == download_client ]]; then cup_api DELETE "/configuration/download_client/$(jq -r '.id' <<<"$2")" "$(cup_khdr)" >/dev/null
    else cup_api DELETE "/configuration/$1/instances/$(jq -r '.id' <<<"$2")" "$(cup_khdr)" >/dev/null; fi
}
cleanuparr_link_restore() { # PROVIDER KIND ENTRY — as saved, with the app's current key (Cleanuparr shows it masked); rc 1 with Cleanuparr's answer on stdout
    local key e cfg id out
    if [[ "$1" == lazylibrarian ]]; then key=$(ll_key); else key=$(arr_key "$1"); fi
    e=$(jq -c --arg k "$key" 'del(.id) | .apiKey = $k' <<<"$3")
    # one by its name made since (a put-back that failed, then a wire that made
    # it new): the saved settings go onto it, never a twin (as Prowlarr's, 11 Dec 2026)
    cfg=$(cup_api GET "/configuration/$2" "$(cup_khdr)") || { echo "its $2 connections are unreadable [HTTP $(cup_code)]"; return 1; }
    id=$(jq -c --arg n "$(jq -r '.name' <<<"$e")" '[.instances[]? | select(.name == $n) | .id][0] // empty' <<<"$cfg")   # as JSON: its own type
    if [[ -n "$id" ]]; then
        out=$(cup_api PUT "/configuration/$2/instances/$(jq -r . <<<"$id")" "$(cup_khdr)" "$(jq -c --argjson i "$id" '.id = $i' <<<"$e")") \
            || { echo "onto its entry $id [HTTP $(cup_code)]: $(oneline "$out")"; return 1; }
    else
        out=$(cup_api POST "/configuration/$2/instances" "$(cup_khdr)" "$e") || { echo "[HTTP $(cup_code)] $(oneline "$out")"; return 1; }
    fi
}

cleanuparr_notifications_connect() { cup_hub "X-Api-Key: ${CUP_KEY:-$(env_get CLEANUPARR_API_KEY)}"; }   # PROVIDER CONSUMER — ops notifications via the hub
cleanuparr_media_manager_connect() { # PROVIDER CONSUMER — the app connected under its name (create-if-missing, per type); an existing one's address and key kept current
    local s=$1 ty key KH="X-Api-Key: ${CUP_KEY:-$(env_get CLEANUPARR_API_KEY)}"
    if [[ "$s" == lazylibrarian ]]; then
        # connected as an arr is: its downloads checked (its queue), its blocker list books; its one version "latest" (1), as Cleanuparr's UI offers
        key=$(ll_key)
        [[ -n "$key" ]] || { wfail "lazylibrarian: no API key yet — run: ./mediastack.sh wire lazylibrarian"; return 0; }
        cup_instance lazylibrarian lazylibrarian "$key" 1 "$KH"
        return 0
    fi
    ty=$(svc_label "$s" mediastack.arrtype)
    arr_known "$ty" || return 0
    key=$(arr_key "$s")
    [[ -n "$key" ]] || { wfail "$s: no ApiKey readable — re-run wire in a minute"; return 0; }
    cup_instance "$s" "$ty" "$key" "$(arr_meta "$ty" major)" "$KH"   # version: the arr's major, what Cleanuparr's own UI offers per type
}
