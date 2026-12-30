#!/usr/bin/env bash
# services/qbittorrent/qbittorrent.sh — qBittorrent's API client (login,
# tun0 bind) and its `wire qbittorrent` setup. How the arrs, Prowlarr and Cleanuparr
# reach it as a download client: provides/download-client.<consumer>.json.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

qbittorrent_logins() { printf "qBittorrent's WebUI\tQBITTORRENT_USER\tQBITTORRENT_PASSWORD\tuser_min=3 target=qbit ask_user\n"; }   # lib/logins.sh; its WebUI refuses a shorter name

# ---- qbit ----
QB_COOKIE=""
QB_LOGIN_BODY=""
qb_bind_tun0() { # requires QB_COOKIE — behind the VPN: transfers bound to tun0; outside it: a tun0 bind (the stack's) taken off, any other left as set
    [[ -n "$QB_COOKIE" ]] || { info "no qBittorrent session — interface bind skipped"; return 0; }
    local cur
    cur=$(qb_api /app/preferences | jq -r '.current_network_interface // .network_interface // empty' 2>/dev/null || true)
    if ! svc_in_vpn qbittorrent; then
        # there is no tun0 outside gluetun: bound to it, qBittorrent would transfer nothing
        if [[ "$cur" != tun0 ]]; then ok "transfers on ${cur:-any interface} (outside the VPN)"
        elif w_would "unbind qBittorrent's transfers from tun0 (it runs outside the VPN: there is no tun0)"; then
            qb_api /app/setPreferences 'json={"current_network_interface":""}' >/dev/null || true  # read-back below is the verdict
            cur=$(qb_api /app/preferences | jq -r '.current_network_interface // .network_interface // empty' 2>/dev/null || true)
            [[ "$cur" != tun0 ]] && ok "transfers on any interface (outside the VPN)" \
                || wfail "the tun0 bind did not come off (reads back '$cur') — qBittorrent transfers nothing outside the VPN: set it in the UI: Advanced -> Network interface -> Any interface"
        fi
        return 0
    fi
    if [[ "$cur" == tun0 ]]; then
        ok "transfers bound to tun0"
    elif w_would "bind qBittorrent's transfers to tun0 (VPN interface)"; then
        qb_api /app/setPreferences 'json={"current_network_interface":"tun0"}' >/dev/null || true  # read-back below is the verdict
        cur=$(qb_api /app/preferences | jq -r '.current_network_interface // .network_interface // empty' 2>/dev/null || true)
        [[ "$cur" == tun0 ]] && ok "transfers bound to tun0" \
            || wfail "interface bind did not stick (reads back '$cur') — set it in the UI: Advanced -> Network interface"
    fi
}

# Behind a trusted portal gate its WebUI asks no login of the people the gate
# let through: requests from Traefik's fixed address skip it ("bypass
# authentication for clients in whitelisted IP subnets", that one address).
# Every other caller — the script, the arrs, Cleanuparr — still signs in.
# Reverse-proxy support must stay off: with it on, qBittorrent takes the
# client's address from X-Forwarded-For, which a client can write itself
# (webapplication.cpp resolveClientAddress). docs/design-logins.md.
qb_gate_want() { # -> the preferences qBittorrent should hold for the gate (JSON): the bypass for Traefik alone when gate_trusted, off otherwise
    if gate_trusted qbittorrent; then
        jq -cn --arg s "$(env_get TRAEFIK_BACKEND_ADDRESS)/32" '{bypass_auth_subnet_whitelist_enabled: true, bypass_auth_subnet_whitelist: $s, web_ui_reverse_proxy_enabled: false}'
    else
        jq -cn '{bypass_auth_subnet_whitelist_enabled: false}'
    fi
}
qb_gate_trust() { # requires QB_COOKIE — the gate's bypass set (or taken away), read back
    [[ -n "$QB_COOKIE" ]] || { info "no qBittorrent session — its portal sign-in skipped"; return 0; }
    local cur want ours
    cur=$(qb_api /app/preferences) || { wfail "qbittorrent: its preferences are unreadable — its portal sign-in unchecked: $(oneline "$cur")"; return 0; }
    want=$(qb_gate_want)
    ours="$(env_get TRAEFIK_BACKEND_ADDRESS)/32"
    if ! gate_trusted qbittorrent; then
        # only the stack's own bypass is taken away; a whitelist someone set up themselves stays —
        # but one that covers Traefik's address lets anyone through Traefik in without a login
        if jq -e --arg s "$ours" '.bypass_auth_subnet_whitelist_enabled and .bypass_auth_subnet_whitelist == $s' <<<"$cur" >/dev/null; then
            w_would "qbittorrent: its login back for everyone (no portal guards it)" || return 0
            qb_api /app/setPreferences "json=$want" >/dev/null || true   # the read-back below is the verdict
        else
            local e
            if jq -e '.bypass_auth_subnet_whitelist_enabled' <<<"$cur" >/dev/null; then
                while IFS= read -r e; do
                    [[ -n "$e" ]] && ipv4_in_cidr "$(env_get TRAEFIK_BACKEND_ADDRESS)" "$e" || continue
                    wfail "qbittorrent: its bypass list's '$e' covers Traefik's address ($(env_get TRAEFIK_BACKEND_ADDRESS)) — with no portal in front, anyone who reaches Traefik gets in without a login; take it out (Tools → Options → WebUI → Authentication)"
                    return 0
                done < <(jq -r '.bypass_auth_subnet_whitelist // "" | split("\n")[] | split(",")[]' <<<"$cur")
            fi
            ok "qbittorrent: asks everyone for its login"; return 0
        fi
    elif jq -e --argjson w "$want" '. as $c | $w | to_entries | all(.value == $c[.key])' <<<"$cur" >/dev/null; then
        ok "qbittorrent: no login for people the portal let in"; return 0
    else
        if jq -e --arg s "$ours" '.bypass_auth_subnet_whitelist_enabled and (.bypass_auth_subnet_whitelist // "") != "" and .bypass_auth_subnet_whitelist != $s' <<<"$cur" >/dev/null; then
            warn "qbittorrent: its bypass list '$(jq -r '.bypass_auth_subnet_whitelist | gsub("\n"; ",")' <<<"$cur")' becomes Traefik's address alone — behind the portal its port is the host's own, so nothing else reached it that way"
        fi
        w_would "qbittorrent: no login for people the portal let in (requests from Traefik, $ours)" || return 0
        qb_api /app/setPreferences "json=$want" >/dev/null || true   # the read-back below is the verdict
    fi
    cur=$(qb_api /app/preferences) || { wfail "qbittorrent: its preferences are unreadable after the change: $(oneline "$cur")"; return 0; }
    if jq -e --argjson w "$want" '. as $c | $w | to_entries | all(.value == $c[.key])' <<<"$cur" >/dev/null; then
        if gate_trusted qbittorrent; then ok "qbittorrent: no login for people the portal let in"
        else ok "qbittorrent: asks everyone for its login"; fi
    else
        wfail "qbittorrent: took the change but reads back otherwise — check Tools → Options → WebUI → Authentication"
    fi
}

# ---- where downloads land: each in its category's folder, on the data drive ----
# qBittorrent files a torrent in its category's folder only with Automatic
# Torrent Management on — off by default — and the arrs send a category, never
# a folder, so every grab went to the image's default /downloads/: not mounted,
# "Permission denied" (the test box, Dec 2026). Were it writable, the files
# would sit inside the container: gone at the next recreate, never a hardlink
# into the library. The default folder is on the data drive too, for a torrent
# added with no category; no separate incomplete folder (the same drive).
QB_SAVE_ROOT=/data/torrent
qb_save_ok() { # qb_save_ok PREFS-JSON — rc 0 when downloads land by category, the rest under QB_SAVE_ROOT
    jq -e --arg r "$QB_SAVE_ROOT" '.auto_tmm_enabled == true and ((.save_path // "") | rtrimstr("/")) == $r and .temp_path_enabled == false' <<<"$1" >/dev/null
}
qb_save_paths() { # requires QB_COOKIE — automatic management on, the default folder on the data drive; read back
    [[ -n "$QB_COOKIE" ]] || { info "no qBittorrent session — where its downloads land unchecked"; return 0; }
    local cur
    cur=$(qb_api /app/preferences) || { wfail "qbittorrent: its preferences are unreadable — where its downloads land unchecked: $(oneline "$cur")"; return 0; }
    if ! qb_save_ok "$cur"; then
        w_would "qbittorrent: each download in its category's folder (automatic management on), the rest under $QB_SAVE_ROOT" || return 0
        qb_api /app/setPreferences "json=$(jq -cn --arg r "$QB_SAVE_ROOT" '{auto_tmm_enabled: true, save_path: $r, temp_path_enabled: false}')" >/dev/null || true   # the read-back below is the verdict
        cur=$(qb_api /app/preferences) || { wfail "qbittorrent: its preferences are unreadable after the change: $(oneline "$cur")"; return 0; }
        qb_save_ok "$cur" || { wfail "qbittorrent: took the change but reads back otherwise — check Tools → Options → Downloads (Default Torrent Management Mode: Automatic, default save path $QB_SAVE_ROOT, no incomplete folder)"; return 0; }
    fi
    ok "qbittorrent: each download lands in its category's folder, the rest under $QB_SAVE_ROOT"
}

qbittorrent_gate_login() { # `disable authentik` (GATE_UNTRUSTED=1): its login back for everyone, proven — a failure counts in WIRE_FAILS
    qb_login "$(env_get QBITTORRENT_USER)" "$(env_get QBITTORRENT_PASSWORD)" \
        || { wfail "qbittorrent: cannot sign in with the stored login to take its portal bypass away — $QB_LOGIN_BODY"; return 0; }
    qb_gate_trust
}

qbittorrent_listen_port() { # qbittorrent_listen_port PORT [check] — (check: only says whether) it listens on PORT, its random port and UPnP off (port forwarding, services/gluetun/portfwd.sh); read back; rc 1 with the reason on stdout
    local out want rc=0
    vpn_pf_client_ready "$(qb_url)/api/v2/app/webapiVersion" '^[1-9]' || { echo "its WebUI does not answer"; return 1; }
    qb_login "$(env_get QBITTORRENT_USER)" "$(env_get QBITTORRENT_PASSWORD)" || rc=$?
    (( rc == 0 )) || { echo "its login from .env $( (( rc == 1 )) && echo "is refused" || echo "got no answer"): $QB_LOGIN_BODY"; return 1; }
    want='.listen_port == $p and .random_port == false and .upnp == false'
    out=$(qb_api /app/preferences) || { echo "its settings are unreadable: $(oneline "$out")"; return 1; }
    jq -e --argjson p "$1" "$want" <<<"$out" >/dev/null 2>&1 && return 0
    [[ "${2:-}" != check ]] || { echo "it listens on port $(jq -r '.listen_port' <<<"$out" 2>/dev/null) (random $(jq -r '.random_port' <<<"$out" 2>/dev/null), UPnP $(jq -r '.upnp' <<<"$out" 2>/dev/null))"; return 1; }
    qb_api /app/setPreferences "json=$(jq -cn --argjson p "$1" '{listen_port: $p, random_port: false, upnp: false}')" >/dev/null || true   # the read-back is the verdict
    out=$(qb_api /app/preferences) || { echo "its settings are unreadable: $(oneline "$out")"; return 1; }
    jq -e --argjson p "$1" "$want" <<<"$out" >/dev/null 2>&1 || { echo "it reads back port $(jq -r '.listen_port' <<<"$out" 2>/dev/null), random $(jq -r '.random_port' <<<"$out" 2>/dev/null), UPnP $(jq -r '.upnp' <<<"$out" 2>/dev/null)"; return 1; }
}
qb_url() { svc_local_url qbittorrent; }
qb_login() { # rc: 0 = logged in (QB_COOKIE set), 1 = credentials rejected, 2 = unreachable
             # QB_LOGIN_BODY always carries the server's reply / curl error
    local r
    local jar r code
    jar=$(mktemp)
    if ! r=$(scurl -sS -m 10 -c "$jar" -w $'\n%{http_code}' \
        --data-urlencode "username=$1" --data-urlencode "password=$2" \
        "$(qb_url)/api/v2/auth/login" 2>&1); then
        QB_LOGIN_BODY="unreachable: ${r:-<no detail>}"
        rm -f "$jar"; return 2
    fi
    code=${r##*$'\n'}
    QB_LOGIN_BODY="[HTTP ${code}] ${r%%$'\n'*}"; [[ "$QB_LOGIN_BODY" == "[HTTP ${code}] ${code}" ]] && QB_LOGIN_BODY="[HTTP ${code}] <empty body>"
    # qBittorrent >= 5.2 returns 204 on success and names the cookie
    # QBT_SID_<port>; older versions use 200 + "SID". Take name AND value
    # from the jar so we send back exactly what was issued.
    QB_COOKIE=$(awk -F'\t' '$6 ~ /(^|_)SID(_|$)|^SID$/ {print $6"="$7}' "$jar" 2>/dev/null | tail -1 || true)
    rm -f "$jar"
    [[ -n "$QB_COOKIE" ]] || return 1
}
QB_NEWLOGIN_WAITS=(1 2 4)   # seconds before each try of a login just set: three tries, under qBittorrent's ban (5 failed sign-ins from one address)
qb_login_new() { # qb_login_new USER PASS — a login just written with setPreferences signs in; tried until it does (qBittorrent may take the write a moment), rc as qb_login
    # Asked, not waited out: a fixed 2 s used to stand in for "long enough" (found in the
    # audit, 26 Nov 2026). Each failed try counts toward qBittorrent's ban, so few and spaced.
    local w rc=1
    for w in "${QB_NEWLOGIN_WAITS[@]}"; do
        sleep "$w"
        rc=0; qb_login "$1" "$2" || rc=$?
        (( rc != 0 )) || return 0
    done
    return "$rc"
}
qb_api() { # qb_api PATH [data...] (form-encoded) -> body on stdout, rc from http
    local p="$1"; shift
    local args=(); local a; for a in "$@"; do args+=(--data-urlencode "$a"); done
    local out code
    out=$(scurl -sS -m 20 -b "$QB_COOKIE" "${args[@]}" -w '\n%{http_code}' \
          "$(qb_url)/api/v2$p" 2>&1) || { api_timed_out $? && api_unanswered "$( (( $# )) && echo POST || echo GET)" 20 || echo "$out"; return 1; }
    code=${out##*$'\n'}; echo "${out%$'\n'*}"
    [[ "$code" =~ ^2 ]]
}

qbittorrent_wire() {
    hr "wire: qBittorrent"
    svc_enabled qbittorrent || { info "qbittorrent not enabled — skipped"; return 0; }
    wire_gate qbittorrent || return 0
    # auth-free settle: any HTTP status proves the listener (000 = no socket);
    # avoids misreading a boot gap as bad credentials on re-runs
    http_ready qbittorrent "$(qb_url)/api/v2/app/webapiVersion" '^[1-9]' \
        || die "cannot wire qBittorrent without its WebUI (see above)"
    local user pass
    user=$(env_get QBITTORRENT_USER)
    pass=$(env_get QBITTORRENT_PASSWORD)
    # configure records the login (lib/logins.sh); a fresh qBittorrent takes it below
    [[ -n "$user" && -n "$pass" ]] \
        || { wfail "qBittorrent's login is not in .env (QBITTORRENT_USER / QBITTORRENT_PASSWORD) — ./mediastack.sh up records one, then re-run wire"; return 0; }
    if qb_login "$user" "$pass"; then
        ok "credentials from .env work"
    elif (( WIRE_DRY )); then
        w_would "harvest qBittorrent's boot password and set the login from .env" || true
        info "category preview needs credentials — computed on the real run"
        return 0
    else
        # No stored credentials: don't forensically read old boots' logs —
        # restart qBittorrent ourselves and watch for the password THIS
        # restart mints. Deterministic: our restart, our time window.
        local tmp="" t=0 qcn ts
        qcn=$(svc_cname qbittorrent)
        leak_gate_refuse "restarting qBittorrent"   # a raw docker start: DC's chokepoint does not see it
        info "restarting qBittorrent to mint a fresh temporary password (~20s)..."
        ts=$(date +%s)
        sudo docker restart "$qcn" >/dev/null   # gate-ok: a download client — nobody's use
        # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
        INSPECT_JSON=""
        while [[ -z "$tmp" && $t -lt 90 ]]; do
            sleep 2; t=$((t+2))   # its log is cheap to read: a 5-second step lost ~2.5 s a restart
            # relative window covering everything since our restart
            tmp=$(sudo docker logs --since "$(( $(date +%s) - ts + 2 ))s" "$qcn" 2>&1 \
                  | grep -oP 'temporary password .*: \K\S+' | tail -1 || true)
            [[ -n "$tmp" ]] || info "waiting for qBittorrent to boot (${t}s)..."
        done
        [[ -n "$tmp" ]] || die "qBittorrent printed no temporary password within 90s of a fresh
  restart. Either it already has a password set that isn't in .env
  (set QBITTORRENT_USER/QBITTORRENT_PASSWORD there and re-run), or it
  is failing to boot: ./mediastack.sh logs qbittorrent"
        # the password prints BEFORE the WebUI is fully ready: during warmup
        # it can be unreachable (rc2) OR answer with empty non-auth replies
        # (rc1, empty body). Retry BOTH through the window, evidence inline —
        # a real "Fails." repeated to window-end is still a clean diagnosis.
        local lrc=2 lt=0
        while (( lt < 45 )); do
            if qb_login admin "$tmp"; then lrc=0; break; else lrc=$?; fi
            info "login attempt at ${lt}s: rc=$lrc, server said: $QB_LOGIN_BODY"
            sleep 3; lt=$((lt+3))
        done
        case $lrc in
            0) ok "logged in with the freshly minted password" ;;
            2) die "qBittorrent's WebUI never became reachable on port $(svc_port qbittorrent) within 45s.
  Last state: $QB_LOGIN_BODY
  Inspect: ./mediastack.sh logs qbittorrent" ;;
            *) die "qBittorrent rejected the password it just printed — genuinely unexpected
  (restart clears auth bans, so that isn't it). Server said: $QB_LOGIN_BODY
  Inspect: ./mediastack.sh logs qbittorrent" ;;
        esac
        if w_would "set qBittorrent's login from .env (view: credentials)"; then
            qb_api /app/setPreferences \
                "json={\"web_ui_username\":\"$user\",\"web_ui_password\":\"$pass\"}" >/dev/null || true  # re-login below is the verdict
            local vrc=0; qb_login_new "$user" "$pass" || vrc=$?
            (( vrc == 0 )) \
                || die "qBittorrent did not accept the new credentials (rc=$vrc). Server said: $QB_LOGIN_BODY — inspect: logs qbittorrent"
            ok "permanent credentials set and verified"
        fi
    fi
    # bind transfers to the tunnel interface: belt on top of the killswitch —
    # even a firewall wipe inside gluetun cannot make qbit talk past tun0
    qb_bind_tun0
    qb_gate_trust
    qb_save_paths
    # categories: one per service that sends it downloads (mediastack.category:
    # each arr instance, LazyLibrarian's books), distinct save paths = hardlink discipline
    [[ -n "$QB_COOKIE" ]] || { info "no qBittorrent session — its API key and categories skipped"; return 0; }
    qb_key_sync
    local existing s cat
    existing=$(qb_api /torrents/categories || true)
    render   # in this scope: each $(svc_label) below reuses it (render's CACHING SEMANTICS)
    for s in $(svc_enabled_managed); do
        cat=$(svc_label "$s" mediastack.category); [[ -n "$cat" ]] || continue
        qb_category "$existing" "$cat"
    done
    qb_category "$existing" prowlarr "(manual grabs)"   # manual grabs from prowlarr get their own bucket
}

qb_category() { # qb_category CATEGORIES-JSON NAME [NOTE] — the category made, or its folder put back where the stack files it (QB_SAVE_ROOT/NAME)
    local want="$QB_SAVE_ROOT/$2" have cexists=no
    jq -e --arg c "$2" 'has($c)' <<<"$1" >/dev/null 2>&1 && cexists=yes
    if [[ "$cexists" == yes ]]; then
        have=$(jq -r --arg c "$2" '.[$c].savePath // ""' <<<"$1")
        if [[ "${have%/}" != "$want" ]]; then
            ensure_resource no "category '$2': its folder ${have:-(none)} -> $want" \
                "category '$2' files into $want" "category '$2': its folder could not be set" \
                -- qb_api /torrents/editCategory "category=$2" "savePath=$want"
            return 0
        fi
    fi
    ensure_resource "$cexists" "create category '$2' -> $want${3:+ $3}" \
        "category '$2' exists" "category '$2' creation failed" \
        -- qb_api /torrents/createCategory "category=$2" "savePath=$want"
}

# ---- its API key (qBittorrent 5.2+): what the arrs, Prowlarr and Cleanuparr sign in with ----
# qBittorrent holds one key; .env a copy (QBITTORRENT_API_KEY) for the
# templates. Made here only when qBittorrent has none: a key rotated in its
# WebUI is followed, never replaced. A changed key empties the list of the
# clients that hold it (role_key_reset), and each takes the new one at its
# turn (arr_dl_key, cleanuparr_download_client_connect).
qb_post() { # qb_post PATH -> body on stdout, rc from http — a POST with no form (rotateAPIKey takes none)
    local out code
    out=$(scurl -sS -m 20 -b "$QB_COOKIE" -X POST -w '\n%{http_code}' "$(qb_url)/api/v2$1" 2>&1) || { echo "$out"; return 1; }
    code=${out##*$'\n'}; echo "${out%$'\n'*}"
    [[ "$code" =~ ^2 ]]
}
qb_key_sync() { # requires QB_COOKIE — qBittorrent's API key made when it has none; .env follows the one it holds
    local held have prefs out
    held=$(env_get QBITTORRENT_API_KEY)
    prefs=$(qb_api /app/preferences) || { wfail "qBittorrent: its settings are unreadable — its API key not checked [$(oneline "$prefs")]"; return 0; }
    have=$(jq -r '.web_ui_api_key // empty' <<<"$prefs" 2>/dev/null)
    if [[ -z "$have" ]]; then
        w_would "qBittorrent: make its API key (the arrs, Prowlarr and Cleanuparr sign in with it)" || return 0
        out=$(qb_post /app/rotateAPIKey) \
            || { wfail "qBittorrent $(qb_api /app/version 2>/dev/null || echo '(version unread)') made no API key [$(oneline "$out")] — 5.2 or newer makes one; its clients wait for it"; return 0; }
        have=$(jq -r '.apiKey // empty' <<<"$out" 2>/dev/null)
        [[ -n "$have" ]] || { wfail "qBittorrent: asked for an API key, its answer holds none — its clients wait for it"; return 0; }
        ok "qBittorrent: API key made"
    fi
    if [[ "$have" == "$held" ]]; then ok "qBittorrent: its clients' API key is in .env"; return 0; fi
    w_would "qBittorrent: .env takes the API key it holds${held:+ (changed in its WebUI)}" || return 0
    env_set QBITTORRENT_API_KEY "$have"
    role_key_reset qbittorrent   # every client takes it again, at its turn
    if [[ -n "$held" ]]; then info "qBittorrent's API key changed in its WebUI — each client takes the new one at its turn"
    else ok "qBittorrent: its API key stored in .env"; fi
}

sc_explain_qbit() { echo "Changes the WebUI login and updates everything that stores it: LazyLibrarian's
and Lidarr's entries (no key field). The other arrs, Prowlarr and Cleanuparr
sign in with qBittorrent's API key — the login change does not touch them."; }   # set-credentials qbit (lib/access.sh)
sc_rotate_qbit() { # USER PASS — qbit + every place that stores its login
        local user="$1" pass="$2"
        svc_enabled qbittorrent || { info "qbittorrent not enabled — skipped"; return 0; }
        qb_login "$(env_get QBITTORRENT_USER)" "$(env_get QBITTORRENT_PASSWORD)" \
            || die "cannot sign in to qBittorrent with the stored credentials — fix that first (wire qbittorrent)"
        local took=0   # its answer says whether it took the write; the re-login below proves it
        qb_api /app/setPreferences "json=$(jq -cn --arg u "$user" --arg p "$pass" '{web_ui_username:$u,web_ui_password:$p}')" >/dev/null && took=1
        if ! qb_login_new "$user" "$pass"; then
            (( took )) || die "qBittorrent refused the new credentials — unchanged (inspect: logs qbittorrent)"
            # it took them: they are the truth from here, verified or not
            env_set QBITTORRENT_USER "$user"; env_set QBITTORRENT_PASSWORD "$pass"
            die "qBittorrent took the new credentials (stored in .env), but signing in with them failed — inspect: logs qbittorrent"
        fi
        env_set QBITTORRENT_USER "$user"; env_set QBITTORRENT_PASSWORD "$pass"
        ok "qBittorrent login rotated and verified"
        # every copy of the login follows, found by mediastack's own entry name
        # (it matched the first QBittorrent entry once: a second one of yours took the stack's login)
        dl_login_follow qbittorrent
}

# ---- rotate-secrets (lib/rotate.sh) ----
qbittorrent_secrets() { svc_enabled qbittorrent && [[ -n "$(env_get QBITTORRENT_API_KEY)" ]] && printf 'QBITTORRENT_API_KEY\t\n'; return 0; }
qbittorrent_secret_rotate() { # qBittorrent makes its own (rotateAPIKey); .env takes it, its clients at the full wire after the run
    local old new out
    old=$(env_get QBITTORRENT_API_KEY)
    http_ready qbittorrent "$(qb_url)/api/v2/app/webapiVersion" '^[1-9]' || return 1   # after the restore point's restart: up before it is asked
    qb_login "$(env_get QBITTORRENT_USER)" "$(env_get QBITTORRENT_PASSWORD)" \
        || { fail "qBittorrent: its stored login is refused ($QB_LOGIN_BODY) — its key is unchanged"; return 1; }
    rotate_journal_hold QBITTORRENT_API_KEY "$old" ""
    out=$(qb_post /app/rotateAPIKey) \
        || { fail "qBittorrent: refused the rotate [$(oneline "$out")] — its key is unchanged"; rotate_journal_release; return 1; }
    new=$(jq -r '.apiKey // empty' <<<"$out" 2>/dev/null)
    [[ -n "$new" && "$new" != "$old" ]] || { fail "qBittorrent: rotated, but its answer holds no new key — ./mediastack.sh wire qbittorrent stores its current one"; return 2; }
    rotate_journal_hold QBITTORRENT_API_KEY "$old" "$new"
    env_set QBITTORRENT_API_KEY "$new"
    role_key_reset qbittorrent
    rotate_proven qbittorrent "$(qb_url)/api/v2/app/version" "Authorization: Bearer $new" "Authorization: Bearer $old" || return 2
    rotate_journal_release
}

qbittorrent_doctor_tun0() { # qbit must be bound to the tunnel interface (wire sets it; doctor: runtime audit)
if svc_enabled qbittorrent && [[ "$(c_state "$(svc_cname qbittorrent)")" == running ]]; then
    if qb_login "$(env_get QBITTORRENT_USER)" "$(env_get QBITTORRENT_PASSWORD)" 2>/dev/null; then
        local iface
        iface=$(qb_api /app/preferences | jq -r '.current_network_interface // .network_interface // empty' 2>/dev/null || true)
        if ! svc_in_vpn qbittorrent; then
            [[ "$iface" != tun0 ]] && ok "qBittorrent transfers on ${iface:-any interface} (outside the VPN)" \
                || d_fail "qBittorrent is bound to tun0 but runs outside the VPN" "there is no tun0 there: it transfers nothing" "./mediastack.sh wire qbittorrent"
        else
            [[ "$iface" == tun0 ]] && ok "qBittorrent transfers bound to tun0" \
                || warn "qBittorrent is NOT bound to tun0 (currently: '${iface:-unset}') — fix: ./mediastack.sh wire qbittorrent"
        fi
        local prefs; prefs=$(qb_api /app/preferences 2>/dev/null || true)
        if qb_save_ok "$prefs"; then ok "qBittorrent files each download in its category's folder (under $QB_SAVE_ROOT)"
        else d_fail "qBittorrent does not file downloads in their category's folders" \
                "automatic management is off or its default folder is not $QB_SAVE_ROOT — the arrs' grabs land where nothing imports them, or fail" \
                "./mediastack.sh wire qbittorrent"
        fi
    else
        warn "could not sign in to qBittorrent to verify the tun0 bind"
    fi
fi
}

support_qbittorrent() { # support: its version, the interface its transfers are bound to, its categories
    local out
    sp_running qbittorrent || return 0
    qb_login "$(env_get QBITTORRENT_USER)" "$(env_get QBITTORRENT_PASSWORD)" || { echo "it refused the login from .env: $(oneline "${QB_LOGIN_BODY:-}")"; return 0; }
    out=$(qb_api /app/version) && echo "version $out" || echo "version unreadable: $(oneline "$out")"
    out=$(qb_api /app/preferences) && jq -r '"transfers bound to: \(if (.current_network_interface // "") == "" then "ANY interface" else .current_network_interface end); listening on port \(.listen_port)"' <<<"$out" || echo "preferences unreadable: $(oneline "$out")"
    out=$(qb_api /torrents/categories) && jq -r '"categories: \(keys | join(", "))"' <<<"$out" || echo "categories unreadable: $(oneline "$out")"
    return 0
}
