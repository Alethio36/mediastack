#!/usr/bin/env bash
# services/bazarr/bazarr.sh — Bazarr's API key and its `wire bazarr` role.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

bazarr_key() { # bazarr_key -> api key from its config.yaml ("" while initialising)
    sudo grep -oP 'apikey:\s*\K\S+' "$(env_get CONFIG_ROOT)/bazarr/config/config.yaml" 2>/dev/null | sed -n 1p || true
}

# ---- its own login (docs/design-logins.md) ----
# Behind a trusted portal gate it needs none (auth type None); otherwise it
# takes the shared arr login as its form login. Its API asks for the API key
# whatever the login (Bazarr's api/utils.py authenticate), so dropping the
# login never opens the API.
# shellcheck disable=SC2120  # force arrives from sc_rotate_arr (services/_arr/arr.sh), another file
bazarr_arr_login_follow() { bazarr_login force || true; }   # set-credentials arr: its page takes the same login (none behind the portal); bazarr_login reports a failure
bazarr_login() { # bazarr_login [force] — Bazarr's own login follows gate_trusted, read back; force: push the stored password even when the name already matches (set-credentials)
    local key url cur u p want out code form=()
    key=$(bazarr_key); url=$(arr_url bazarr)
    [[ -n "$key" ]] || { info "bazarr: no API key yet — 'wire bazarr' sets its login"; return 0; }
    u=$(env_get ARR_USER); p=$(env_get ARR_PASSWORD)
    if gate_trusted bazarr; then
        want='.auth.type == null'
    else
        [[ -n "$u" && -n "$p" ]] || { info "bazarr: the shared arr login is not set yet — 'wire arr' creates it"; return 0; }
        want='.auth.type == "form" and .auth.username == $u'
    fi
    cur=$(scurl -sS -m 20 -H "X-API-KEY: $key" "$url/api/system/settings" 2>&1) && jq -e '.auth | type == "object"' <<<"$cur" >/dev/null 2>&1 \
        || { wfail "bazarr: could not read its settings to check its login — $(oneline "$cur")"; return 0; }
    # the password is stored hashed: a match is the type and the name; force never matches
    if [[ "${1:-}" != force ]] && jq -e --arg u "$u" "$want" <<<"$cur" >/dev/null; then
        if gate_trusted bazarr; then ok "bazarr: no login of its own — the portal guards it"
        else ok "bazarr: its page asks for the arr login ('$u')"; fi
        return 0
    fi
    if gate_trusted bazarr; then
        w_would "bazarr: drop its own login — the portal guards it" || return 0
        form=(--data-urlencode "settings-auth-type=null")   # Bazarr reads null as None (config.py empty_values)
    else
        w_would "bazarr: its page asks for the arr login ('$u')" || return 0
        form=(--data-urlencode "settings-auth-type=form" --data-urlencode "settings-auth-username=$u" --data-urlencode "settings-auth-password=$p")
    fi
    out=$(scurl -sS -m 20 -w $'\n%{http_code}' -X POST -H "X-API-KEY: $key" "${form[@]}" "$url/api/system/settings" 2>&1) || out+=$'\n000'
    code=${out##*$'\n'}
    [[ "$code" =~ ^2 ]] || { wfail "bazarr: its login change was refused [HTTP $code]: $(oneline "${out%$'\n'*}")"; return 0; }
    cur=$(scurl -sS -m 20 -H "X-API-KEY: $key" "$url/api/system/settings" 2>&1)
    if jq -e --arg u "$u" "$want" <<<"$cur" >/dev/null 2>&1; then
        if gate_trusted bazarr; then ok "bazarr: no login of its own — the portal guards it"
        else ok "bazarr: its page asks for the arr login ('$u')"; fi
    else
        wfail "bazarr: took its login change [HTTP $code] but reads back otherwise — check its Settings → General → Security"
    fi
}

bazarr_gate_login() { bazarr_login; bazarr_allowed_hosts; }   # `disable authentik` (GATE_UNTRUSTED=1): its login back, its host names freed for the reopened port, read back — a failure counts in WIRE_FAILS

# ---- the host names it answers (Bazarr 1.6: general.allowed_hosts) ----
# Empty, Bazarr answers any Host header — open to DNS rebinding, its health
# list says (app/host_check.py, v1.6.3). Behind the portal its port is the
# host's own (gate_trusted: published on 127.0.0.1 alone), so the names it is
# reached by are known: its HTTPS name through Traefik, which passes the Host
# on, and 127.0.0.1 for its health check and the stack's own calls (wire,
# doctor). Those are added; a name of yours stays. With its port open to your
# network the names are yours (an address, a host name): the stack's are taken
# off again, never guessed at — a wrong list answers 400 to everyone but it.
bazarr_hosts_ours() { # -> the names the stack reaches it by, one a line
    local d; d=$(env_get STACK_DOMAIN)
    [[ -z "$d" ]] || echo "$(svc_subdomain bazarr).$d"
    printf '%s\n' 127.0.0.1 localhost   # addr-ok: the Host its health check and the stack's own calls (svc_local_url) carry, not app-to-app
}
bazarr_allowed_hosts() { # its host names follow gate_trusted, read back
    local key url cur have want h out code form=() ours
    key=$(bazarr_key); url=$(arr_url bazarr)
    [[ -n "$key" ]] || return 0
    cur=$(scurl -sS -m 20 -H "X-API-KEY: $key" "$url/api/system/settings" 2>&1) && jq -e '.general | type == "object"' <<<"$cur" >/dev/null 2>&1 \
        || { wfail "bazarr: could not read its settings to check the host names it answers — $(oneline "$cur")"; return 0; }
    have=$(jq -r '.general.allowed_hosts // [] | .[]' <<<"$cur" | tr 'A-Z' 'a-z' | sed 's/\.$//' | grep -v '^$' || true)
    ours=$(bazarr_hosts_ours)
    if gate_trusted bazarr; then
        want=$(printf '%s\n%s\n' "$have" "$ours" | grep -v '^$' | awk '!seen[$0]++')
        if [[ "$(sort <<<"$want")" == "$(sort <<<"$have")" ]]; then
            ok "bazarr: answers only the names it is reached by ($(paste -sd' ' <<<"$want"))"; return 0
        fi
        w_would "bazarr: answer only the names it is reached by ($(paste -sd' ' <<<"$want"))" || return 0
        while IFS= read -r h; do form+=(--data-urlencode "settings-general-allowed_hosts=$h"); done <<<"$want"
    else
        if [[ -z "$have" ]]; then
            info "bazarr: answers any host name — its port is open to your network, where the names it is reached by are yours (its Settings → General → Allowed hosts)"; return 0
        fi
        want=$(grep -vxF -f <(printf '%s\n' "$ours") <<<"$have" || true)
        if [[ "$want" == "$have" ]]; then ok "bazarr: answers the host names you set ($(paste -sd' ' <<<"$have"))"; return 0; fi
        w_would "bazarr: the stack's host names taken off — its port is open to your network again" || return 0
        if [[ -n "$want" ]]; then while IFS= read -r h; do form+=(--data-urlencode "settings-general-allowed_hosts=$h"); done <<<"$want"
        else form=(--data-urlencode "settings-general-allowed_hosts="); fi
    fi
    out=$(scurl -sS -m 20 -w $'\n%{http_code}' -X POST -H "X-API-KEY: $key" "${form[@]}" "$url/api/system/settings" 2>&1) || out+=$'\n000'
    code=${out##*$'\n'}
    [[ "$code" =~ ^2 ]] || { wfail "bazarr: its host names were refused [HTTP $code]: $(oneline "${out%$'\n'*}")"; return 0; }
    cur=$(scurl -sS -m 20 -H "X-API-KEY: $key" "$url/api/system/settings" 2>&1)
    have=$(jq -r '.general.allowed_hosts // [] | .[]' <<<"$cur" 2>/dev/null | tr 'A-Z' 'a-z' | sed 's/\.$//' | grep -v '^$' || true)
    if [[ "$(sort <<<"$have")" == "$(sort <<<"$want")" ]]; then
        if gate_trusted bazarr; then ok "bazarr: answers only the names it is reached by ($(paste -sd' ' <<<"$want"))"
        elif [[ -n "$want" ]]; then ok "bazarr: answers the host names you set ($(paste -sd' ' <<<"$want")) — the stack's taken off"
        else ok "bazarr: answers any host name again — its port is open to your network"; fi
    else
        wfail "bazarr: took its host names [HTTP $code] but reads back otherwise — check its Settings → General → Allowed hosts"
    fi
}

# ---- bazarr ----
BAZARR_KEY_WAIT=90   # seconds a first start may take to write its key
bazarr_wire() { # wire's setup (lib/wire.sh): its key and readiness, analytics off, its login; the hub and the arrs are its connects
    hr "wire: Bazarr"
    svc_enabled bazarr || { info "bazarr not enabled — skipped"; wire_halt; return 0; }
    wire_gate bazarr || { wire_halt; return 0; }
    local bkey burl kw=0
    bkey=$(bazarr_key)
    if [[ -z "$bkey" ]] && (( ! WIRE_DRY )); then
        # a first start: Bazarr writes config.yaml, its key in it, a while after
        # its container starts (found live: `enable bazarr` wired it too soon)
        info "waiting for bazarr to write its API key (budget ${BAZARR_KEY_WAIT}s)..."
        until bkey=$(bazarr_key); [[ -n "$bkey" ]] || (( kw >= BAZARR_KEY_WAIT )); do sleep 3; kw=$((kw + 3)); done
    fi
    [[ -n "$bkey" ]] || { wfail "bazarr: no api key in config/config.yaml$( ((kw)) && echo " after ${kw}s") — re-run wire shortly; check: logs bazarr"; wire_halt; return 0; }
    burl=$(arr_url bazarr)
    # readiness gate: on a virgin install bazarr is still migrating its DB when
    # wire reaches it and resets the connection (HTTP 000). Poll before posting.
    if (( ! WIRE_DRY )); then
        local waited=0 bprobe
        until bprobe=$(scurl -sS -m 5 -o /dev/null -w '%{http_code}' \
                -H "X-API-KEY: $bkey" "$burl/api/system/status" 2>&1) \
                && [[ "$bprobe" == 200 ]]; do
            if (( waited >= 90 )); then
                wfail "bazarr not ready after ${waited}s (last probe: $(head -c120 <<<"$bprobe")) — re-run wire once it settles; check: logs bazarr"
                wire_halt; return 0
            fi
            (( waited == 0 )) && info "waiting for bazarr to come up (budget 90s)..."
            sleep 3; waited=$((waited+3))
        done
    fi
    bazarr_analytics_off "$bkey" "$burl"
    bazarr_login
    bazarr_allowed_hosts
}

bazarr_analytics_read() { # KEY URL -> true|false (anything else: Bazarr's answer, rc 1)
    local out v
    out=$(scurl -sS -m 20 -H "X-API-KEY: $1" "$2/api/system/settings" 2>&1) || { echo "$out"; return 1; }
    v=$(jq -r '.analytics.enabled' <<<"$out" 2>/dev/null) || v=""
    [[ "$v" == true || "$v" == false ]] || { echo "$out"; return 1; }
    echo "$v"
}
bazarr_analytics_off() { # KEY URL — Bazarr's Google Analytics (an event per subtitle download), off once: turned back on in its UI, it stays on
    local cur code
    cur=$(bazarr_analytics_read "$1" "$2") || { wfail "bazarr: its analytics setting is unreadable: $(oneline "$cur")"; return 0; }
    if [[ "$cur" == false ]]; then
        [[ -n "$(state_get BAZARR_ANALYTICS_OFF)" ]] || state_set BAZARR_ANALYTICS_OFF 1
        ok "bazarr: no analytics sent"; return 0
    fi
    [[ -z "$(state_get BAZARR_ANALYTICS_OFF)" ]] || { ok "bazarr: analytics were turned on in its UI — untouched"; return 0; }
    w_would "bazarr: stop its analytics (Google Analytics: an event for every subtitle download)" || return 0
    code=$(scurl -s -m 20 -o /dev/null -w '%{http_code}' -X POST -H "X-API-KEY: $1" \
           --data-urlencode "settings-analytics-enabled=false" "$2/api/system/settings" 2>/dev/null) || true
    cur=$(bazarr_analytics_read "$1" "$2") || cur=""
    [[ "$cur" == false ]] || { wfail "bazarr did not stop its analytics (HTTP ${code:-000}; it reads: ${cur:-unreadable})"; return 0; }
    state_set BAZARR_ANALYTICS_OFF 1; ok "bazarr: analytics stopped"
}

# ---- rotate-secrets (lib/rotate.sh) ----
# ---- its notifications: to the hub (Dec 2026) ----
# Bazarr sends through Apprise itself, from a fixed list of providers (its
# table_settings_notifier); one of them is "Apprise API" (read live 6 Dec 2026).
# That row is pointed at the hub's own address, tag ops (subtitles found, as the
# arrs' news), and read back: its settings API lists the rows (name, enabled, url)
# and takes one back by name (api/system/settings.py, v1.6.2). A URL there that is
# not mediastack's is yours, and stays.
BAZARR_HUB_ROW="Apprise API"
bazarr_hub_row() { # KEY URL -> that row as JSON ("" when it has none); rc 1, the reason in its place, when unreadable
    local cur
    cur=$(scurl -sS -m 20 -H "X-API-KEY: $1" "$2/api/system/settings" 2>&1) || { oneline "$cur"; return 1; }
    jq -ce --arg n "$BAZARR_HUB_ROW" '[.notifications.providers[]? | select(.name == $n)][0] // ""' <<<"$cur" 2>/dev/null \
        || { echo "its settings answer is not what Bazarr sends: $(oneline "$cur")"; return 1; }
}
bazarr_hub() { # KEY URL — its "Apprise API" notifications to the hub (ops), read back
    hub_enabled || { info "bazarr: no notification hub (apprise) — it tells no one"; return 0; }
    local row url want code
    row=$(bazarr_hub_row "$1" "$2") || { wfail "bazarr: its settings unreadable — $row"; return 0; }
    [[ "$row" != '""' ]] || { wfail "bazarr: it has no '$BAZARR_HUB_ROW' notification provider (a new version renamed it?) — its notifications not set"; return 0; }
    want=$(hub_apprise_url ops); url=$(jq -r '.url // ""' <<<"$row")
    if [[ -n "$url" ]] && ! hub_apprise_ours "$url"; then ok "bazarr: its '$BAZARR_HUB_ROW' notifications send where you set them — untouched"; return 0; fi
    if [[ "$url" == "$want" && "$(jq -r '.enabled' <<<"$row")" == true ]]; then ok "bazarr: tells the hub (ops: subtitles found)"; return 0; fi
    w_would "bazarr: tell the hub (ops: subtitles found) through its '$BAZARR_HUB_ROW' notifications" || return 0
    code=$(scurl -s -m 20 -o /dev/null -w '%{http_code}' -X POST -H "X-API-KEY: $1" \
           --data-urlencode "notifications-providers=$(jq -cn --arg n "$BAZARR_HUB_ROW" --arg u "$want" '{name: $n, enabled: true, url: $u}')" \
           "$2/api/system/settings" 2>/dev/null) || true
    row=$(bazarr_hub_row "$1" "$2") || row=""
    if [[ "$(jq -r '.url // ""' <<<"$row" 2>/dev/null)" == "$want" && "$(jq -r '.enabled' <<<"$row" 2>/dev/null)" == true ]]; then
        ok "bazarr: now tells the hub (ops: subtitles found)"
    else wfail "bazarr: did not take the hub as its '$BAZARR_HUB_ROW' notifications [HTTP $code] — set it in its Settings → Notifications: $want"; fi
}

bazarr_secrets() { svc_enabled bazarr && [[ -n "$(bazarr_key)" ]] && printf 'bazarr API key\tcompanion\n'; return 0; }
bazarr_secret_rotate() { # a new key through its settings form; config.yaml follows
    local old new url code
    old=$(bazarr_key); new=$(rotate_hex); url=$(arr_url bazarr)
    # after the restore point's restart: Bazarr is the slowest to answer (found live: HTTP 000, 31s after it)
    http_ready bazarr "$url/api/system/status" '^200$' -H "X-API-KEY: $old" || return 1
    rotate_journal_hold "bazarr API key" "$old" "$new"
    code=$(scurl -s -m 20 -o /dev/null -w '%{http_code}' -X POST -H "X-API-KEY: $old" \
           --data-urlencode "settings-auth-apikey=$new" "$url/api/system/settings" 2>/dev/null) || true
    if ! [[ "$code" =~ ^2 ]]; then fail "bazarr: refused the new key (HTTP ${code:-000}) — its key is unchanged"; rotate_journal_release; return 1; fi
    rotate_proven bazarr "$url/api/system/status" "X-API-KEY: $new" "X-API-KEY: $old" || return 2
    rotate_journal_release
}

bazarr_api_key() { bazarr_key; }   # credentials' companion apps (lib/access.sh)

bazarr_notifications_connect() { bazarr_hub "$(bazarr_key)" "$(arr_url bazarr)"; }   # PROVIDER CONSUMER — its "Apprise API" notifications to the hub (ops)
bazarr_media_manager_connect() { # PROVIDER CONSUMER — Bazarr paired with the base Sonarr or Radarr (extra instances are out of its scope)
    local t=$1 skey bkey burl a bresp bcode
    local -a args=()
    [[ "$t" == sonarr || "$t" == radarr ]] || return 0
    skey=$(arr_key "$t"); [[ -n "$skey" ]] || { wfail "$t: no ApiKey readable — bazarr not paired with it; re-run wire in a minute"; return 0; }
    w_would "point bazarr at $t" || return 0
    bkey=$(bazarr_key); burl=$(arr_url bazarr)
    # its login is bazarr_login's (bazarr_wire), never in this form
    for a in "settings-general-use_${t}=true" "settings-${t}-ip=$(svc_host "$t")" "settings-${t}-port=$(svc_cport "$t")" \
             "settings-${t}-base_url=/" "settings-${t}-ssl=false" "settings-${t}-apikey=${skey}"; do
        args+=(--data-urlencode "$a")
    done
    bresp=$(scurl -sS -m 20 -w $'\n%{http_code}' -X POST -H "X-API-KEY: $bkey" \
            "${args[@]}" "$burl/api/system/settings" 2>&1) || bresp="${bresp}"$'\n000'
    bcode=${bresp##*$'\n'}
    if [[ "$bcode" =~ ^2 ]]; then ok "bazarr paired with $t"
    else wfail "bazarr: pairing with $t rejected [HTTP $bcode]: $(head -c200 <<<"${bresp%$'\n'*}") — pair it by hand meanwhile (Settings -> ${t^})"; fi
}
