#!/usr/bin/env bash
# services/transmission/transmission.sh — Transmission's RPC client, its
# `wire transmission` role (its login, carried by the container's environment;
# downloads on the data tree), doctor's note on its bind and
# `set-credentials transmission`. How the arrs, Prowlarr and Cleanuparr reach
# it as a download client: provides/download-client.*.json.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/roles.sh and the
# entrypoint's helpers at call time.

transmission_logins() { printf "Transmission's web UI\tTRANSMISSION_USER\tTRANSMISSION_PASSWORD\n"; }   # lib/logins.sh

TRANSMISSION_SAVE=/data/torrent               # the data tree's torrent folder, as every app mounts it
TRANSMISSION_SID=""                           # the RPC's X-Transmission-Session-Id (its CSRF guard)

# Behind the portal it asks no login of the people the gate let through:
# Traefik adds its stored login (HTTP Basic) to their requests
# (mediastack.auth.inject). Transmission's own auth stays on for every other
# caller — its one switch covers its page and its RPC alike, so dropping it
# would open the RPC to the whole stack network. docs/design-logins.md.
transmission_login_middleware() { # Traefik's transmission-login: its stored login while it runs and the portal guards it, a no-op otherwise — decided from .env (gate_planned), with the gate it follows
    if svc_enabled transmission && gate_planned transmission; then
        printf '    transmission-login:\n      headers:\n        customRequestHeaders:\n          Authorization: "Basic %s"\n' \
            "$(printf '%s:%s' "$(env_get TRANSMISSION_USER)" "$(env_get TRANSMISSION_PASSWORD)" | base64 -w0)"
    else
        printf '    transmission-login:\n      headers:\n        customResponseHeaders:\n          X-Mediastack-Login: "own"\n'
    fi
}
transmission_gate_login() { # `disable authentik` (GATE_UNTRUSTED=1): its own login never went; proven to still ask (Traefik's copy goes with the regenerated gate)
    local code; code=$(transmission_code_anon)
    if [[ "$code" == 401 ]]; then ok "transmission: asks everyone for its login (Traefik's copy of it goes with the portal)"
    else wfail "transmission: answers without a login (HTTP $code) — check TRANSMISSION_USER / TRANSMISSION_PASSWORD, then: ./mediastack.sh up"; fi
}

transmission_url() { local u; u=$(svc_local_url transmission) || return 1; echo "$u/transmission/rpc"; }
transmission_code_anon() { # -> the RPC's HTTP status without a login: 401 when it asks for one
    scurl -s -m 10 -o /dev/null -w '%{http_code}' "$(transmission_url)" 2>/dev/null || echo 000
}
transmission_rpc() { # transmission_rpc METHOD ARGUMENTS-JSON -> its .arguments (JSON); rc 1 with the reason on stdout
    local body out code
    body=$(jq -cn --arg m "$1" --argjson a "$2" '{method: $m, arguments: $a}')
    for _ in 1 2; do   # the first answer may be 409 with the session id to use
        out=$(scurl -sS -m 20 -u "$(env_get TRANSMISSION_USER):$(env_get TRANSMISSION_PASSWORD)" \
              -H "X-Transmission-Session-Id: $TRANSMISSION_SID" -D - --data "$body" "$(transmission_url)" 2>&1) \
            || { api_timed_out $? && api_unanswered POST 20 || echo "unreachable: $out"; return 1; }
        code=$(sed -n '1s/^HTTP\/[0-9.]* \([0-9]*\).*/\1/p' <<<"$out")
        if [[ "$code" == 409 ]]; then
            TRANSMISSION_SID=$(sed -n 's/^X-Transmission-Session-Id: *\([^[:space:]]*\).*/\1/Ip' <<<"$out" | sed -n 1p); continue
        fi
        out=$(sed '1,/^\r\{0,1\}$/d' <<<"$out")
        [[ "$code" == 200 ]] || { echo "HTTP $code"; return 1; }
        jq -e '.result == "success"' <<<"$out" >/dev/null 2>&1 || { echo "$(jq -r '.result // .' <<<"$out" 2>/dev/null)"; return 1; }
        jq -c '.arguments' <<<"$out"; return 0
    done
    echo "no session id after a 409"; return 1
}
transmission_listen_port() { # transmission_listen_port PORT [check] — (check: only says whether) it listens on PORT, its random port and UPnP/NAT-PMP off (port forwarding, services/gluetun/portfwd.sh); read back; rc 1 with the reason on stdout
    local cur out want fields='{"fields": ["peer-port", "peer-port-random-on-start", "port-forwarding-enabled"]}'
    vpn_pf_client_ready "$(transmission_url)" '^(401|409)$' || { echo "its RPC does not answer"; return 1; }
    want='.["peer-port"] == $p and .["peer-port-random-on-start"] == false and .["port-forwarding-enabled"] == false'
    cur=$(transmission_rpc session-get "$fields") || { echo "its settings are unreadable: $cur"; return 1; }
    jq -e --argjson p "$1" "$want" <<<"$cur" >/dev/null 2>&1 && return 0
    [[ "${2:-}" != check ]] || { echo "it reads $(oneline "$cur")"; return 1; }
    out=$(transmission_rpc session-set "$(jq -cn --argjson p "$1" '{"peer-port": $p, "peer-port-random-on-start": false, "port-forwarding-enabled": false}')") \
        || { echo "it refused the port: $out"; return 1; }
    cur=$(transmission_rpc session-get "$fields") || { echo "its settings are unreadable: $cur"; return 1; }
    jq -e --argjson p "$1" "$want" <<<"$cur" >/dev/null 2>&1 || { echo "it reads back $(oneline "$cur")"; return 1; }
}
transmission_login_live() { # -> rc 0 when the running container asks for a login and takes .env's
    [[ "$(transmission_code_anon)" == 401 ]] && transmission_rpc session-get '{"fields": ["version"]}' >/dev/null
}

transmission_wire() {
    hr "wire: Transmission"
    svc_enabled transmission || { info "transmission not enabled — skipped"; return 0; }
    wire_gate transmission || return 0
    http_ready transmission "$(transmission_url)" '^(401|409)$' || return 0
    local cur out k want
    # --- its login: recorded by configure (lib/logins.sh), carried by the container's environment (USER/PASS)
    if [[ -z "$(env_get TRANSMISSION_USER)" || -z "$(env_get TRANSMISSION_PASSWORD)" ]]; then
        wfail "transmission's login is not in .env (TRANSMISSION_USER / TRANSMISSION_PASSWORD) — ./mediastack.sh up records one, then re-run wire"; return 0
    fi
    if transmission_login_live; then
        ok "transmission: login from .env works"
    elif w_would "transmission: recreate it so it takes its login from .env"; then
        DC up -d transmission >/dev/null 2>&1 || { wfail "transmission: recreate failed — apply with: ./mediastack.sh up"; return 0; }   # gate-ok: a download client — nobody's use
        http_ready transmission "$(transmission_url)" '^(401|409)$' || return 0
        transmission_login_live && ok "transmission: login from .env works (recreated)" \
            || { wfail "transmission does not take the login from .env after a recreate — inspect: logs transmission"; return 0; }
    else
        return 0
    fi
    # --- downloads on the data tree, in progress too (the arrs import from there)
    cur=$(transmission_rpc session-get '{"fields": ["download-dir", "incomplete-dir-enabled"]}') \
        || { wfail "transmission: its settings are unreadable — $cur"; return 0; }
    for k in download-dir incomplete-dir-enabled; do
        case "$k" in download-dir) want="\"$TRANSMISSION_SAVE\"" ;; incomplete-dir-enabled) want=false ;; esac
        if [[ "$(jq -c --arg k "$k" '.[$k]' <<<"$cur")" == "$want" ]]; then ok "transmission: $k $want"
        elif w_would "transmission: set $k to $want"; then
            out=$(transmission_rpc session-set "$(jq -cn --arg k "$k" --argjson v "$want" '{($k): $v}')") \
                && ok "transmission: $k $want" || wfail "transmission: $k not set — $out"
        fi
    done
}

# Its web port and RPC on IPv4. Transmission 4.1's default rpc-bind-address
# is "[::]", which never binds where IPv6 is off — gluetun's namespace turns
# it off on purpose — so the RPC never opened and every app using it failed
# (the install matrix, 11 Dec 2026). The stack's networks carry IPv4 only, so
# 0.0.0.0 wherever it runs. Kept the same way as an image's root-made files
# (docs/adding-a-service.md): before it starts.
TRANSMISSION_BIND=0.0.0.0
transmission_settings() { echo "$(env_get CONFIG_ROOT)/transmission/settings.json"; }
transmission_bind_read() { # -> its settings.json's rpc-bind-address ("absent" without one); rc 1 when there is no file
    local f; f=$(transmission_settings)
    sudo test -f "$f" || return 1
    sudo jq -r '.["rpc-bind-address"] // "absent"' "$f" 2>/dev/null || echo "(unreadable)"
}
transmission_provision() { # before its start: settings.json binding IPv4 — made when missing, its one key set when it says anything else
    local f uid cur
    f=$(transmission_settings); uid=$(env_get TRANSMISSION_UID)
    [[ -n "$uid" ]] || return 0
    if ! cur=$(transmission_bind_read); then
        sudo sh -c 'umask 077; jq -n --arg b "$3" "$4" > "$1" && chown "$2:mediacenter" "$1"' _ "$f" "$uid" "$TRANSMISSION_BIND" '{"rpc-bind-address": $b}' </dev/null
        return 0
    fi
    [[ "$cur" == "$TRANSMISSION_BIND" ]] && return 0
    # it writes settings.json back when it stops: an edit while it runs is undone (doctor says so)
    [[ "$(c_state "$(svc_cname transmission)")" == running ]] && return 0
    sudo sh -c 'jq --arg b "$2" "$3" "$1" > "$1.new" && chown --reference="$1" "$1.new" && chmod --reference="$1" "$1.new" && mv "$1.new" "$1"' _ "$f" "$TRANSMISSION_BIND" '.["rpc-bind-address"] = $b' </dev/null \
        && ok "transmission: its web port set to bind $TRANSMISSION_BIND (it said $cur)"
}
transmission_doctor_bind() { # its web port on IPv4; it binds by address, not interface: say what guards it instead (doctor: runtime audit)
    svc_enabled transmission || return 0
    local b
    if b=$(transmission_bind_read); then
        if [[ "$b" == "$TRANSMISSION_BIND" ]]; then ok "transmission: its web port binds $b"
        else d_fail "transmission: its web port binds '$b', not $TRANSMISSION_BIND" \
            "the stack's networks carry IPv4 only (gluetun's namespace has no IPv6): with another address its web page and RPC never open, and every app using it fails" \
            "./mediastack.sh down && ./mediastack.sh up (before it starts, the stack sets it)"; fi
    fi
    [[ "$(c_state "$(svc_cname transmission)")" == running ]] || return 0
    info "Transmission cannot be bound to tun0 (it binds to an address, and the tunnel's changes) — gluetun's kill switch keeps its traffic in the tunnel; check: ./mediastack.sh leak-test"
}

sc_rotate_transmission() { # PASS — its login (applied by recreating it) + every download-client entry holding it
        local pass="$1"
        svc_enabled transmission || { info "transmission not enabled — skipped"; return 0; }
        [[ -n "$(env_get TRANSMISSION_USER)" ]] || die "Transmission has no login yet — set it up first: ./mediastack.sh wire transmission"
        env_set TRANSMISSION_PASSWORD "$pass"
        DC up -d transmission >/dev/null 2>&1 || die "Transmission recreate failed — apply with: ./mediastack.sh up"   # gate-ok: a download client — nobody's use
        http_ready transmission "$(transmission_url)" '^(401|409)$' || die "Transmission did not come back — inspect: logs transmission"
        transmission_login_live || die "Transmission does not take the new password — inspect: logs transmission"
        ok "Transmission password rotated and verified (container recreated)"
        traefik_ensure   # Traefik's copy of it behind the portal (transmission-login)
        dl_login_follow transmission
}
