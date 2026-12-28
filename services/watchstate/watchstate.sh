#!/usr/bin/env bash
# services/watchstate/watchstate.sh — WatchState's own login behind the portal
# (docs/design-logins.md). Sourced by the entrypoint; relies on the
# entrypoint's helpers at call time.

# Behind the portal WatchState asks no login of the people the portal let in:
# its WS_TRUST_LOCAL signs in whoever comes from WS_TRUST_LOCAL_NET, and that
# is Traefik's fixed address alone (compose). It reads both only at its start,
# so .env decides before `up`. Its own forwarded-header trust (WS_TRUST_PROXY)
# stays off: with it on, a caller could name Traefik's address in a header.
watchstate_gate_sync() { # WATCHSTATE_TRUST_TRAEFIK: true while the portal guards it, absent otherwise — applied at its next start
    if gate_planned watchstate; then
        grep -qE '^WATCHSTATE_TRUST_TRAEFIK=true$' "$ENV_FILE" 2>/dev/null && return 0
        env_set WATCHSTATE_TRUST_TRAEFIK true
        info "watchstate: no login of its own for the portal's people from its next start — the portal guards it"
    else
        grep -qE '^WATCHSTATE_TRUST_TRAEFIK=' "$ENV_FILE" 2>/dev/null || return 0
        env_del WATCHSTATE_TRUST_TRAEFIK
        info "watchstate: its own login again from its next start — no portal guards it"
    fi
}

# ---- its one account: the stack's, made at wire when it has none ----
# Without one its sign-up page is open: whoever reaches it first makes the
# account (the checklist on the test box, Dec 2026: "Create the first
# administrator account", behind the portal — and on the LAN without it).
# An account the stack did not make is yours and left alone.
ws_url() { svc_local_url watchstate; }
ws_call() { # ws_call METHOD PATH [JSON on stdin] -> body, then the HTTP code on its own last line; rc 1 no answer
    local -a d=(); [[ "$1" == GET ]] || d=(-H 'Content-Type: application/json' --data-binary @-)
    scurl -sS -m 30 -X "$1" "${d[@]}" -w '\n%{http_code}' "$(ws_url)$2" 2>&1
}
watchstate_has_account() { # rc 0 it has one, 1 none (204: its sign-up is open), 2 unreadable (the answer on stdout)
    local out code
    out=$(ws_call GET /v1/api/system/auth/has_user </dev/null) || { echo "$out"; return 2; }
    code=${out##*$'\n'}
    case "$code" in 200) return 0 ;; 204) return 1 ;; *) echo "HTTP $code: $(oneline "${out%$'\n'*}")"; return 2 ;; esac
}
watchstate_login_works() { # watchstate_login_works USER PASS — rc 0 when its login takes them (the password on stdin, never a command line)
    local out
    out=$(jq -cn --arg u "$1" --arg p "$2" '{username: $u, password: $p}' | ws_call POST /v1/api/system/auth/login) || return 1
    [[ "${out##*$'\n'}" == 200 ]]
}

watchstate_wire() { # wire's setup: its account (made when it has none), then whether Traefik's callers need it proven
    hr "wire: watchstate"
    svc_enabled watchstate || { info "watchstate not enabled — skipped"; return 0; }
    wire_gate watchstate || return 0
    http_ready watchstate "$(ws_url)/v1/api/system/auth/has_user" '^(200|204)$' || { wire_halt; return 0; }
    local rc=0 why user pw out t
    why=$(watchstate_has_account) || rc=$?
    if (( rc == 2 )); then wfail "watchstate: cannot tell whether it has an account: $why"; return 0; fi
    user=$(env_get WATCHSTATE_ADMIN_USER); pw=$(env_get WATCHSTATE_ADMIN_PASSWORD)
    if (( rc == 0 )); then
        if [[ -z "$pw" ]]; then
            ok "watchstate: has an account the stack did not make — yours, left as it is"
        elif watchstate_login_works "$user" "$pw"; then
            ok "watchstate: its account (the stack's) signs in"
        else
            warn "watchstate: its account no longer takes the stored password — changed in WatchState? Put the new one in .env (WATCHSTATE_ADMIN_PASSWORD): ./mediastack.sh credentials watchstate shows what is stored"
        fi
    else
        user=$(env_get STACK_USER)
        [[ -n "$user" ]] || { wfail "watchstate: its sign-up is open and the stack's username is not chosen yet — run: ./mediastack.sh configure"; return 0; }
        if [[ -z "$pw" ]]; then pw=$(gen_secret 32); env_set WATCHSTATE_ADMIN_PASSWORD "$pw"; fi
        env_set WATCHSTATE_ADMIN_USER "$user"
        out=$(jq -cn --arg u "$user" --arg p "$pw" '{username: $u, password: $p}' | ws_call POST /v1/api/system/auth/signup) \
            || { wfail "watchstate: its sign-up did not answer: $(oneline "$out")"; return 0; }
        [[ "${out##*$'\n'}" == 201 ]] || { wfail "watchstate: making its account was refused (HTTP ${out##*$'\n'}): $(oneline "${out%$'\n'*}")"; return 0; }
        for (( t = 0; t < 10; t++ )); do watchstate_has_account >/dev/null && break; sleep 1; done
        watchstate_login_works "$user" "$pw" \
            || { wfail "watchstate: its account was made, but does not sign in with the password just set — inspect: ./mediastack.sh logs watchstate"; return 0; }
        ok "watchstate: its sign-up was open — its account made, the stack's ($user; the password: ./mediastack.sh credentials watchstate)"
    fi
    watchstate_trust_prove
}

watchstate_trust_prove() { # what the portal's people meet, asked from Traefik's own address: no login while the portal guards it, its own login otherwise
    [[ "$(c_state "$(svc_cname traefik)")" == running ]] || { info "watchstate: Traefik is not running — what its callers meet is not proven"; return 0; }
    local out
    out=$(watchstate_from_traefik) || { wfail "watchstate: did not answer Traefik: $(oneline "$out")"; return 0; }
    if [[ "$(env_get WATCHSTATE_TRUST_TRAEFIK)" == true ]]; then
        if jq -e '.auto_login == true' <<<"$out" >/dev/null 2>&1; then ok "watchstate: the portal's people get in without its own login"
        else wfail "watchstate: still asks the portal's people for its own login — it reads its trust of Traefik at its start: ./mediastack.sh up"; fi
    elif jq -e '.auto_login == true' <<<"$out" >/dev/null 2>&1; then
        wfail "watchstate: signs in Traefik's callers with no login, and no portal guards it — its own settings (Env page; /config/config/.env) set WS_TRUST_LOCAL or WS_TRUST_LOCAL_NET: take them out there"
    else ok "watchstate: asks for its own login"; fi
}

watchstate_doctor() { # doctor: an open sign-up is anyone's account
    local rc=0 why
    why=$(watchstate_has_account) || rc=$?
    case $rc in
        0) ok "watchstate: has its account" ;;
        1) d_fail "watchstate has no account: its sign-up page is open to whoever reaches it first" \
               "WatchState makes its one account on the first visit" "./mediastack.sh wire watchstate   (the stack makes it: credentials watchstate)" ;;
        *) warn "watchstate: cannot tell whether it has an account: $why" ;;
    esac
}

watchstate_credentials() { # credentials (lib/access.sh): its one account, when the stack made it
    if [[ -n "$(env_get WATCHSTATE_ADMIN_PASSWORD)" ]]; then
        printf "login\tits one account — the stack made it (its sign-up was open)\n"
        printf 'user\t%s\n' "$(env_get WATCHSTATE_ADMIN_USER)"
        printf 'password\t%s\n' "$(env_get WATCHSTATE_ADMIN_PASSWORD)"
        echo "behind the portal nobody needs it: it is the way in once the portal is off. Changed in WatchState's settings: put the same in .env (wire says when they differ)"
    else
        echo "its one account is yours (the stack made none) — none yet: ./mediastack.sh wire watchstate makes it"
    fi
}

watchstate_from_traefik() { # -> its has_user answer to a caller at Traefik's own address (empty: it has no account yet); rc 1, the reason in its place
    # asked from inside Traefik's container: the one address it trusts, so
    # the answer is the one the portal's people get. By its service name: a
    # probe, not an address wire writes, and WatchState never rides the VPN
    sudo docker exec "$(svc_cname traefik)" wget -qO- --timeout=5 \
        "http://watchstate:$(svc_label watchstate mediastack.port)/v1/api/system/auth/has_user" 2>&1
}

WATCHSTATE_TRUST_WAIT=180   # seconds a recreated WatchState may take to answer (its start runs database maintenance)
watchstate_gate_login() { # `disable authentik` (GATE_UNTRUSTED=1): its login back while its port is still local — recreated, then proven from Traefik's address
    local out t=0
    [[ "$(c_state "$(svc_cname traefik)")" == running ]] \
        || { wfail "watchstate: Traefik is not running, so its login cannot be proven from Traefik's address — start it: ./mediastack.sh up"; return 0; }
    watchstate_gate_sync
    DC up -d watchstate >/dev/null 2>&1 || { wfail "watchstate: could not recreate it with its own login — inspect: ./mediastack.sh logs watchstate"; return 0; }   # gate-ok: WatchState — background sync, nobody's use
    until out=$(watchstate_from_traefik); do
        (( t >= WATCHSTATE_TRUST_WAIT )) && { wfail "watchstate: did not answer Traefik within ${WATCHSTATE_TRUST_WAIT}s of its recreate ($(oneline "$out")) — inspect: ./mediastack.sh logs watchstate"; return 0; }
        sleep 2; t=$((t + 2))   # one request through Traefik: cheap to ask, a 5-second step lost ~2.5 s
    done
    if [[ -z "$out" ]]; then
        warn "watchstate: it has no account yet — once the portal is gone, whoever opens it first makes one: open $(svc_url watchstate) now and make yours"
    elif jq -e '.auto_login == true' <<<"$out" >/dev/null 2>&1; then
        wfail "watchstate: still signs in Traefik's callers with no login after its recreate — its own settings (Env page; /config/config/.env) set WS_TRUST_LOCAL or WS_TRUST_LOCAL_NET: take them out there"
    elif jq -e 'type == "object"' <<<"$out" >/dev/null 2>&1; then
        ok "watchstate: asks for its own login again"
    else
        wfail "watchstate: its answer to Traefik is unreadable: $(oneline "$out")"
    fi
}
