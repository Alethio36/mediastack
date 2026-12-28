#!/usr/bin/env bash
# services/prowlarr/prowlarr.sh — the `wire prowlarr` role: applications (the
# arrs), the FlareSolverr proxy and Prowlarr's download client.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

# ---- prowlarr: applications + flaresolverr proxy ----
prowlarr_app_repoint() { # <target> <entry name> <applications JSON> <prowlarr api url> <prowlarr key>
    # an application entry holds BOTH directions; re-point only the fields that
    # are stale AND mediastack-made, so a hand-set other direction survives
    local t="$1" name="$2" cur="$3" purl="$4" pkey="$5" b pr
    local -a fields=() was=() want=()
    b=$(addr_of "$(arr_entry_field "$cur" "$name" baseUrl)")
    pr=$(addr_of "$(arr_entry_field "$cur" "$name" prowlarrUrl)")
    if addr_stale "prowlarr -> $t" "$t" "$b"; then
        fields+=("baseUrl=http://$(svc_addr "$t")"); was+=("$b"); want+=("$(svc_addr "$t")")
    fi
    if addr_stale "$t -> prowlarr" prowlarr "$pr"; then
        fields+=("prowlarrUrl=http://$(svc_addr prowlarr)"); was+=("$pr"); want+=("$(svc_addr prowlarr)")
    fi
    (( ${#fields[@]} )) || return 0
    addr_repoint "prowlarr <-> $t" "${was[*]}" "${want[*]}" -- \
        arr_repoint "$purl/api/v1" "$pkey" applications "$cur" "$name" "${fields[@]}"
}
prowlarr_app_key() { # <target> <entry name> <prowlarr api url> <prowlarr key> <target's key>
    # Prowlarr masks the key an entry holds ("********"), so it is tested, not
    # read: refused as "ApiKey" -> the target's current key goes in (a key
    # regenerated in the target's UI, or by rotate-secrets). The list is read
    # here, after any re-point, so the PUT carries the entry as it is now.
    local t="$1" name="$2" purl="$3" pkey="$4" key="$5" cur entry out
    cur=$(api GET "$purl/api/v1/applications" "$pkey") \
        || { wfail "prowlarr -> $t: its apps are unreadable — its API key not checked [$(oneline "$cur")]"; return 0; }
    entry=$(jq -c --arg n "$name" '[.[]? | select(.name == $n)][0] // empty' <<<"$cur")
    [[ -n "$entry" ]] || return 0
    out=$(api POST "$purl/api/v1/applications/test" "$pkey" "$entry") && return 0
    if ! jq -e 'any(.[]?; (.propertyName // "" | ascii_downcase) == "apikey")' <<<"$out" >/dev/null 2>&1; then
        wfail "prowlarr -> $t: its connection test failed: $(oneline "$out")"; return 0
    fi
    w_would "prowlarr -> $t: give it $t's current API key (the one it holds is refused)" || return 0
    out=$(arr_repoint "$purl/api/v1" "$pkey" applications "$cur" "$name" "apiKey=$key") \
        && ok "prowlarr -> $t: API key updated" \
        || wfail "prowlarr -> $t: its API key was not updated — API said: $(oneline "$out")"
}
prowlarr_download_client_connect() { # PROVIDER CONSUMER — manual grabs in prowlarr's UI go to the download client (category 'prowlarr'); the others' entries switched off
    local dl=$1 key url ver base dcs e name impl schema tmpl body resp p other out keyed
    key=$(arr_key prowlarr); url=$(arr_url prowlarr); ver=$(arr_apiver prowlarr); base="$url/api/$ver"
    [[ -n "$key" ]] || { wfail "prowlarr: no ApiKey readable — re-run wire in a minute"; return 0; }
    dcs=$(api GET "$base/downloadclient" "$key") \
        || { wfail "prowlarr: could not read its download clients — nothing created [$(oneline "$dcs")]"; return 0; }
    e=$(role_entry "$dl" download-client prowlarr); name=$(jq -r '.name' <<<"$e"); impl=$(jq -r '.implementation' <<<"$e")
    if [[ -n "$(jq -r --arg n "$name" '.[]? | select(.name == $n) | .id' <<<"$dcs")" ]]; then
        ok "prowlarr download client $name registered"
        local dst; dst="$(arr_entry_field "$dcs" "$name" host):$(arr_entry_field "$dcs" "$name" port)"
        if addr_stale "prowlarr -> $dl" "$dl" "$dst"; then
            local -a login; mapfile -t login < <(role_login_fields "$dcs" "$name" "$e")
            addr_repoint "prowlarr -> $dl" "$dst" "$(svc_addr "$dl")" -- \
                arr_repoint "$base" "$key" downloadclient "$dcs" "$name" \
                "host=$(svc_host "$dl")" "port=$(svc_cport "$dl")" "${login[@]}"
            if (( ! WIRE_DRY )); then
                dcs=$(api GET "$base/downloadclient" "$key") \
                    || { wfail "prowlarr: could not re-read its download clients [$(oneline "$dcs")]"; return 0; }
            fi
        fi
        if [[ "$(jq -r --arg n "$name" '.[]? | select(.name == $n) | .enable' <<<"$dcs")" == false ]] \
            && w_would "prowlarr: switch $name back on — it is the download client"; then
            out=$(arr_entry_enable "$base" "$key" downloadclient "$dcs" "$name" true) \
                && ok "prowlarr: $name switched back on" || wfail "prowlarr: switching $name back on was rejected — $(oneline "$out")"
        fi
        arr_dl_key prowlarr "$base" "$key" "$dcs" "$name" "$e" "$dl"
    elif w_would "prowlarr: register $impl as its download client (manual grabs -> category 'prowlarr')"; then
        schema=$(api GET "$base/downloadclient/schema" "$key" || true)   # soft read: create path only: an empty schema FAILs below, nothing created
        tmpl=$(jq -c --arg i "$impl" '[.[] | select(.implementation == $i)][0] // empty' <<<"$schema" 2>/dev/null)
        [[ -n "$tmpl" ]] || { wfail "prowlarr: its API offers no $impl client type — is the image very old?"; return 0; }
        # an API key alone when its client of this kind takes one, else the login (arr_dl_signin);
        # the entry reaches jq as a file, never its command line: it holds the key or the password
        keyed=0; jq -e 'any(.fields[]?; .name == "apiKey")' <<<"$tmpl" >/dev/null && [[ -n "$(jq -r '.fields.apiKey // empty' <<<"$e")" ]] && keyed=1
        body=$(jq -c --slurpfile e <(arr_dl_signin "$e" "$keyed") '
            $e[0] as $e
            | .name = $e.name | .enable = true
            | .fields = [ .fields[]
                | .name as $n
                | if ($e.fields | has($n)) then .value = $e.fields[$n]
                  elif .name == "category" then .value = "prowlarr"
                  else . end ]' <<<"$tmpl")
        resp=$(api POST "$base/downloadclient" "$key" "$body") \
            && ok "prowlarr download client $name registered" \
            || { wfail "prowlarr: download client $name rejected: $(head -c200 <<<"$resp")"; return 0; }
        (( ! keyed )) || role_key_mark "$dl" prowlarr
    fi
    for p in $(role_all_providers download-client prowlarr); do
        [[ "$p" == "$dl" ]] && continue
        other=$(role_entry_name "$p" download-client prowlarr)
        [[ "$(jq -r --arg n "$other" '.[]? | select(.name == $n) | .enable' <<<"$dcs")" == true ]] || continue
        w_would "prowlarr: switch off '$other' — the download client is $dl" || continue
        out=$(arr_entry_enable "$base" "$key" downloadclient "$dcs" "$other" false) \
            && ok "prowlarr: '$other' switched off (kept, not deleted)" || wfail "prowlarr: switching off '$other' was rejected — $(oneline "$out")"
    done
    return 0
}

# its own side (12b stage 4b): Apprise's side made the arrs' and its entries,
# which put Prowlarr after Apprise and Apprise after LazyLibrarian (its
# config.ini) — after Prowlarr, which registers it: a cycle
prowlarr_notifications_connect() { apprise_arr_hub prowlarr "$APPRISE_PROWLARR_NEWS"; }   # PROVIDER CONSUMER — its hub entries (tag: ops): indexer and health events are ops signal
prowlarr_wire() { # wire's setup (lib/wire.sh): its key and login, what disable took out put back; the apps it feeds, FlareSolverr and the download client are its connects
    hr "wire: Prowlarr"
    svc_enabled prowlarr || { info "prowlarr not enabled — skipped"; wire_halt; return 0; }
    wire_gate prowlarr || { wire_halt; return 0; }
    wire_arrs_ready || true
    [[ -n "$(arr_key prowlarr)" ]] || { wfail "prowlarr: no ApiKey yet — re-run wire shortly"; wire_halt; return 0; }
    # prowlarr has no arrtype label so arr_wire's loop never sees it: its login
    # here — its own, or trusting the portal (gate_trusted), like the arrs
    arr_login prowlarr
    unwire_restore prowlarr   # what disable took out, back as it was before anything is made new (lib/unwire.sh)
}

prowlarr_indexer_connect() { # PROVIDER CONSUMER — the consumer (an arr, LazyLibrarian) as a Prowlarr app, Full Sync: its indexers come from Prowlarr; address and key kept current
    local c=$2 purl pkey cur name impl key t aexists abody
    pkey=$(arr_key prowlarr); purl=$(arr_url prowlarr)
    if [[ "$c" == lazylibrarian ]]; then
        # a first-class Prowlarr app: its book indexers sync like the arrs' (its key from config.ini)
        name="LazyLibrarian (mediastack)"; impl=LazyLibrarian; key=$(ll_key)
        [[ -n "$key" ]] || { info "prowlarr -> lazylibrarian: skipped (no API key yet — run 'wire lazylibrarian' first)"; return 0; }
    else
        t=$(svc_label "$c" mediastack.arrtype)
        arr_known "$t" || return 0
        name="$c (mediastack)"; impl=$(arr_meta "$t" impl); key=$(arr_key "$c") || true
        [[ -n "$key" ]] || { wfail "prowlarr<-$c: $c has no ApiKey yet"; return 0; }
    fi
    cur=$(api GET "$purl/api/v1/applications" "$pkey") \
        || { wfail "prowlarr: could not read its apps — $c not registered [$(oneline "$cur")]"; return 0; }
    aexists=no; grep -q "\"$name\"" <<<"$cur" && aexists=yes
    if [[ "$aexists" == yes ]]; then
        prowlarr_app_repoint "$c" "$name" "$cur" "$purl" "$pkey"
        prowlarr_app_key "$c" "$name" "$purl" "$pkey" "$key"
    fi
    abody=$(cat <<JSON
{"name":"$name","syncLevel":"fullSync",
 "implementation":"$impl","configContract":"${impl}Settings",
 "fields":[{"name":"prowlarrUrl","value":"http://$(svc_addr prowlarr)"},
   {"name":"baseUrl","value":"http://$(svc_addr "$c")"},
   {"name":"apiKey","value":"$key"}]}
JSON
)
    ensure_resource "$aexists" "register $c in prowlarr (Full Sync)" \
        "prowlarr -> $c registered" "prowlarr -> $c failed — check: logs prowlarr" \
        -- api POST "$purl/api/v1/applications" "$pkey" "$abody"
}

prowlarr_captcha_solver_connect() { # PROVIDER CONSUMER — FlareSolverr as Prowlarr's indexer proxy, under the tag 'flared'; re-pointed when its address moves
    local purl pkey cur
    pkey=$(arr_key prowlarr); purl=$(arr_url prowlarr)
    {
        # tag 'flared': put it on any indexer that needs FlareSolverr and
        # prowlarr routes that indexer through the proxy. Nothing carries it
        # by default — only Cloudflare-protected indexers should pay the tax.
        local fid
        local tags; tags=$(api GET "$purl/api/v1/tag" "$pkey") \
            || { wfail "prowlarr: could not read its tags — flaresolverr not set up [$(oneline "$tags")]"; return 0; }
        fid=$(jq -r '.[] | select(.label=="flared") | .id' <<<"$tags" 2>/dev/null | sed -n 1p)
        if [[ -n "$fid" ]]; then
            ok "tag 'flared' exists"
        elif w_would "create prowlarr tag 'flared' (attach to indexers needing FlareSolverr)"; then
            fid=$(api POST "$purl/api/v1/tag" "$pkey" '{"label":"flared"}' | jq -r '.id' 2>/dev/null || true)
            [[ -n "$fid" && "$fid" != null ]] && ok "tag 'flared' created" \
                || { wfail "prowlarr tag 'flared' creation failed — check: logs prowlarr"; fid=""; }
        fi
        if ! cur=$(api GET "$purl/api/v1/indexerproxy" "$pkey"); then
            wfail "prowlarr: could not read its indexer proxies — nothing created [$(oneline "$cur")]"
        elif grep -q '"FlareSolverr (mediastack)"' <<<"$cur"; then
            if [[ -n "$fid" ]] && jq -e --argjson id "$fid" \
                    '.[] | select(.name=="FlareSolverr (mediastack)") | .tags | index($id) | not' \
                    <<<"$cur" >/dev/null 2>&1; then
                if w_would "attach tag 'flared' to the FlareSolverr proxy"; then
                    local fbody
                    fbody=$(jq -c --argjson id "$fid" \
                        '[.[] | select(.name=="FlareSolverr (mediastack)")][0] | .tags += [$id]' <<<"$cur")
                    api PUT "$purl/api/v1/indexerproxy/$(jq -r '.id' <<<"$fbody")" "$pkey" "$fbody" >/dev/null \
                        && ok "flaresolverr proxy tagged 'flared'" \
                        || wfail "could not tag the flaresolverr proxy — check: logs prowlarr"
                fi
            else
                ok "flaresolverr proxy registered"
            fi
            local fst; fst=$(addr_of "$(arr_entry_field "$cur" "FlareSolverr (mediastack)" host)")
            if addr_stale "prowlarr -> flaresolverr" flaresolverr "$fst"; then
                addr_repoint "prowlarr -> flaresolverr" "$fst" "$(svc_addr flaresolverr)" -- \
                    arr_repoint "$purl/api/v1" "$pkey" indexerproxy "$cur" "FlareSolverr (mediastack)" \
                    "host=http://$(svc_addr flaresolverr)/"
            fi
        elif w_would "register FlareSolverr as indexer proxy"; then
            # Prowlarr tests a proxy before saving it — through FlareSolverr,
            # which starts its browser on that first request. On a fresh stack
            # that outlasts api's default 20s (the first wire failed, a re-run
            # minutes later passed, Oct 2026): the re-test's wait applies here
            # too, and a failure keeps Prowlarr's answer as the evidence
            # Its own first fetch can outlast that test's 60s too (the install
            # matrix, 30 Nov 2026): asked to fetch the same page first
            # (services/flaresolverr/flaresolverr.sh)
            local fout
            if ! flaresolverr_fetch_ready; then
                wfail "flaresolverr proxy not registered: FlareSolverr cannot fetch a page through the VPN ($FLARESOLVERR_WHY) — check: ./mediastack.sh logs flaresolverr; then: ./mediastack.sh wire prowlarr"
            elif fout=$(API_TIMEOUT=$PROWLARR_TEST_WAIT api POST "$purl/api/v1/indexerproxy" "$pkey" "$(cat <<JSON
{"name":"FlareSolverr (mediastack)","implementation":"FlareSolverr",
 "configContract":"FlareSolverrSettings","tags":[${fid:-}],
 "fields":[{"name":"host","value":"http://$(svc_addr flaresolverr)/"},
   {"name":"requestTimeout","value":60}]}
JSON
)"); then ok "flaresolverr proxy registered (tag 'flared')"
            else wfail "flaresolverr proxy registration failed — $(oneline "${fout:-no answer}")"; fi
        fi
    }
}

PROWLARR_TEST_WAIT=300   # seconds a re-test may take: challenges solved one indexer at a time
prowlarr_indexers_retest() { # after a stack start: once FlareSolverr is up, Prowlarr re-tests its proxies and indexers
    # A cold start fails Prowlarr's first requests (FlareSolverr launches a
    # browser), Prowlarr backs those indexers off, and the arrs report "all
    # indexers unavailable" until the backoff runs out. A test that passes
    # once FlareSolverr answers says what really works now.
    svc_enabled prowlarr && [[ "$(c_state "$(svc_cname prowlarr)")" == running ]] || return 0
    # held stopped by the leak gate: nothing to wait for (found live: a backup
    # whose restart closed the gate waited out 90s for a Prowlarr that could not start)
    if leak_gate_closed; then info "prowlarr: indexers not re-tested — the leak gate holds the VPN group stopped ($(leak_gate_reason))"; return 0; fi
    local key url out
    key=$(arr_key prowlarr); url="$(arr_url prowlarr)/api/$(arr_apiver prowlarr)"
    [[ -n "$key" ]] || { warn "prowlarr: no API key readable — indexers not re-tested"; return 0; }
    http_ready prowlarr "$url/system/status" '^200$' -H "X-Api-Key: $key" || return 0
    # none yet (a fresh install): nothing to re-test — asked before FlareSolverr is
    # waited for (the checklist, Dec 2026: minutes waited, then "no indexers yet")
    out=$(api GET "$url/indexer" "$key") || { warn "prowlarr: its indexers are unreadable — not re-tested: $(oneline "$out")"; return 0; }
    if [[ "$(jq 'if type == "array" then length else -1 end' <<<"$out" 2>/dev/null)" == 0 ]]; then
        info "prowlarr: no indexers yet — nothing to re-test (add them in Prowlarr; the arrs get them from it)"
        return 0
    fi
    if svc_enabled flaresolverr; then
        wait_verdict flaresolverr \
            || { warn "prowlarr: indexers not re-tested — flaresolverr ${VERDICT_WHY[flaresolverr]} (check: ./mediastack.sh logs flaresolverr)"; return 0; }
        # healthy is its browser up, not a page fetched (services/flaresolverr/flaresolverr.sh)
        flaresolverr_fetch_ready \
            || { warn "prowlarr: indexers not re-tested — flaresolverr cannot fetch a page yet ($FLARESOLVERR_WHY; check: ./mediastack.sh logs flaresolverr)"; return 0; }
    fi
    # a test through FlareSolverr waits on a Cloudflare challenge (up to its
    # 60s maxTimeout, per indexer): far past api's default 20s (found live)
    if svc_enabled flaresolverr; then
        if out=$(API_TIMEOUT=$PROWLARR_TEST_WAIT api POST "$url/indexerproxy/testall" "$key" '{}'); then
            # a passing test leaves "all indexer proxies are unavailable" in
            # its health list until Prowlarr's own health check runs (proven
            # live, Oct 2026: still there after the test, gone after the
            # check) — so run that check now
            api POST "$url/command" "$key" '{"name":"CheckHealth"}' >/dev/null \
                || warn "prowlarr: could not ask it to re-check its health — its list may show the proxy failed until its next own check"
        else
            warn "prowlarr: re-testing its proxies failed — $(oneline "$out")"
        fi
    fi
    out=$(API_TIMEOUT=$PROWLARR_TEST_WAIT api POST "$url/indexer/testall" "$key" '{}') || true   # soft read: a failing indexer answers 400 with the results; the report reads them
    # each arr keeps its own failure record for what Prowlarr syncs it, and
    # Prowlarr's passing test does not clear it (found live: radarr stayed
    # "all indexers unavailable" after Prowlarr passed); an arr's own passing
    # test does. Only once Prowlarr's pass: an arr testing a still-failing
    # indexer would only add to its record.
    indexer_test_report prowlarr "$url" "$key" "$out" || return 0
    arr_indexers_retest
}

support_prowlarr() { support_arr prowlarr; }   # support: its own view, as the arrs give theirs (services/_arr/arr.sh)

prowlarr_api_key() { arr_key prowlarr; }   # credentials' companion apps (lib/access.sh)

# ---- what it holds for a service, taken out at disable (lib/unwire.sh) ----
prowlarr_links() { # PROVIDER -> its app (an arr, LazyLibrarian) or its proxy (FlareSolverr), by the names mediastack gave them; a download client's entry at --purge
    local p="$1" key base kind name out
    case "$p" in
        flaresolverr)  kind=indexerproxy; name="FlareSolverr (mediastack)" ;;
        lazylibrarian) kind=applications; name="LazyLibrarian (mediastack)" ;;
        *)  if [[ -n "$(svc_label "$p" mediastack.arrtype)" ]]; then kind=applications; name="$p (mediastack)"
            elif [[ "${UNWIRE_MODE:-}" == purge && -f "$(role_file "$p" download-client prowlarr)" ]]; then
                kind=downloadclient; name=$(role_entry_name "$p" download-client prowlarr)
            else return 0; fi ;;
    esac
    key=$(arr_key prowlarr); [[ -n "$key" ]] || { echo "no Prowlarr API key readable"; return 1; }
    base="$(arr_url prowlarr)/api/v1"
    out=$(api GET "$base/$kind" "$key") || { echo "$out"; return 1; }
    jq -c --arg n "$name" --arg k "$kind" '.[]? | select(.name == $n) | {kind: $k, entry: .}' <<<"$out"
}
prowlarr_link_drop() { api DELETE "$(arr_url prowlarr)/api/v1/$1/$(jq -r '.id' <<<"$2")" "$(arr_key prowlarr)" >/dev/null; }   # KIND ENTRY
prowlarr_link_restore() { # PROVIDER KIND ENTRY — as saved, with the provider's current key (Prowlarr shows it masked); rc 1 with Prowlarr's answer on stdout
    local p="$1" kind="$2" e="$3" k="" base key cur id out
    if [[ "$kind" == applications ]]; then
        if [[ "$p" == lazylibrarian ]]; then k=$(ll_key); else k=$(arr_key "$p"); fi
        e=$(jq -c --arg k "$k" '(.fields[]? | select(.name == "apiKey") | .value) = $k' <<<"$e")
    fi
    base="$(arr_url prowlarr)/api/v1"; key=$(arr_key prowlarr)
    # one by its name made since (a put-back that failed, then a wire that made
    # it new — the matrix, 11 Dec 2026): the saved settings go onto it, never a twin
    cur=$(api GET "$base/$kind" "$key") || { echo "its $kind are unreadable: $(oneline "$cur")"; return 1; }
    id=$(jq -r --arg n "$(jq -r '.name' <<<"$e")" '[.[]? | select(.name == $n) | .id][0] // empty' <<<"$cur")
    # forceSave: its test reaches the provider, which may still be starting
    if [[ -n "$id" ]]; then
        out=$(api PUT "$base/$kind/$id?forceSave=true" "$key" "$(jq -c --argjson i "$id" '.id = $i' <<<"$e")") \
            || { echo "onto its entry #$id: $(oneline "$out")"; return 1; }
    else
        out=$(api POST "$base/$kind?forceSave=true" "$key" "$(jq -c 'del(.id)' <<<"$e")") || { oneline "$out"; return 1; }
    fi
}
