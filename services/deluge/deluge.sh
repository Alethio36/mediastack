#!/usr/bin/env bash
# services/deluge/deluge.sh — Deluge's web API client, its `wire deluge` role
# (its password, its web UI connected to its daemon, downloads on the data
# tree, the Label plugin the arrs' categories need, transfers bound to tun0),
# doctor's tun0 check and `set-credentials deluge`. How the arrs, Prowlarr and
# Cleanuparr reach it as a download client: provides/download-client.*.json.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/roles.sh and the
# entrypoint's helpers at call time.

deluge_logins() { printf "Deluge's web UI (a password, no name)\t-\tDELUGE_PASSWORD\n"; }   # lib/logins.sh

DELUGE_FIRST_PASSWORD=deluge                  # the image's first-run web password
DELUGE_SAVE=/data/torrent                     # the data tree's torrent folder, as every app mounts it
DELUGE_JAR="${TMPDIR:-/tmp}/.mediastack-deluge.$$"

deluge_url() { svc_local_url deluge; }
deluge_rpc() { # deluge_rpc METHOD PARAMS-JSON-ARRAY -> its .result (JSON); rc 1 with the reason on stdout
    local out
    out=$(scurl -sS -m 20 -b "$DELUGE_JAR" -c "$DELUGE_JAR" -H 'Content-Type: application/json' \
          --data "$(jq -cn --arg m "$1" --argjson p "$2" '{method: $m, params: $p, id: 1}')" \
          "$(deluge_url)/json" 2>&1) || { api_timed_out $? && api_unanswered POST 20 || echo "unreachable: $out"; return 1; }
    jq -e '.error == null' <<<"$out" >/dev/null 2>&1 || { echo "$(jq -r '.error.message // .' <<<"$out" 2>/dev/null || echo "$out")"; return 1; }
    jq -c '.result' <<<"$out"
}
deluge_login() { # deluge_login PASSWORD -> rc 0 when accepted (the session cookie is kept for deluge_rpc)
    rm -f "$DELUGE_JAR"
    [[ "$(deluge_rpc auth.login "$(jq -cn --arg p "$1" '[$p]')" 2>/dev/null)" == true ]]
}
deluge_connect() { # deluge_connect -> rc 0 when its web UI talks to its daemon (connecting it when it does not)
    local hosts hid
    [[ "$(deluge_rpc web.connected '[]')" == true ]] && return 0
    hosts=$(deluge_rpc web.get_hosts '[]') && hid=$(jq -r '.[0][0] // empty' <<<"$hosts")
    [[ -n "$hid" ]] || return 1
    deluge_rpc web.connect "$(jq -cn --arg h "$hid" '[$h]')" >/dev/null && [[ "$(deluge_rpc web.connected '[]')" == true ]]
}

deluge_listen_port() { # deluge_listen_port PORT [check] — (check: only says whether) it listens on PORT, its random port, UPnP and NAT-PMP off (port forwarding, services/gluetun/portfwd.sh); read back; rc 1 with the reason on stdout
    local cur out want keys='[["listen_ports", "random_port", "upnp", "natpmp"]]'
    vpn_pf_client_ready "$(deluge_url)/" '^200$' || { echo "its web UI does not answer"; return 1; }
    deluge_login "$(env_get DELUGE_PASSWORD)" || { echo "its password from .env is refused"; return 1; }
    deluge_connect || { echo "its web UI does not reach its daemon"; return 1; }
    want='.listen_ports == [$p, $p] and .random_port == false and .upnp == false and .natpmp == false'
    cur=$(deluge_rpc core.get_config_values "$keys") || { echo "its settings are unreadable: $cur"; return 1; }
    jq -e --argjson p "$1" "$want" <<<"$cur" >/dev/null 2>&1 && return 0
    [[ "${2:-}" != check ]] || { echo "it reads $(oneline "$cur")"; return 1; }
    out=$(deluge_rpc core.set_config "$(jq -cn --argjson p "$1" '[{listen_ports: [$p, $p], random_port: false, upnp: false, natpmp: false}]')") \
        || { echo "it refused the port: $out"; return 1; }
    cur=$(deluge_rpc core.get_config_values "$keys") || { echo "its settings are unreadable: $cur"; return 1; }
    jq -e --argjson p "$1" "$want" <<<"$cur" >/dev/null 2>&1 || { echo "it reads back $(oneline "$cur")"; return 1; }
}

deluge_wire() {
    hr "wire: Deluge"
    svc_enabled deluge || { info "deluge not enabled — skipped"; return 0; }
    wire_gate deluge || return 0
    http_ready deluge "$(deluge_url)/" '^200$' || return 0
    local pass out hosts hid dd cur k want plugins
    # --- its password: the image's first-run one is replaced, the new one kept in .env
    pass=$(env_get DELUGE_PASSWORD)
    [[ -n "$pass" ]] || { wfail "deluge's password is not in .env (DELUGE_PASSWORD) — ./mediastack.sh up records one, then re-run wire"; return 0; }
    if deluge_login "$pass"; then
        ok "deluge: password from .env works"
    elif deluge_login "$DELUGE_FIRST_PASSWORD"; then
        w_would "deluge: replace its first-run password (stored in .env — view: credentials)" || return 0
        out=$(deluge_rpc auth.change_password "$(jq -cn --arg o "$DELUGE_FIRST_PASSWORD" --arg n "$pass" '[$o, $n]')") \
            || { wfail "deluge refused the new password — $out"; return 0; }
        deluge_login "$pass" || { wfail "deluge did not accept its new password — inspect: logs deluge"; return 0; }
        ok "deluge: password set and verified (view: credentials)"
    else
        wfail "deluge rejects DELUGE_PASSWORD and its first-run password — put its current web password in .env (DELUGE_PASSWORD), then re-run"
        return 0
    fi
    # --- its web UI talks to its daemon: now, and by itself after a restart
    hosts=$(deluge_rpc web.get_hosts '[]') || { wfail "deluge: its daemon list is unreadable — $hosts"; return 0; }
    hid=$(jq -r '.[0][0] // empty' <<<"$hosts")
    [[ -n "$hid" ]] || { wfail "deluge: its web UI lists no daemon — inspect: logs deluge"; return 0; }
    if [[ "$(deluge_rpc web.connected '[]')" == true ]]; then
        ok "deluge: web UI connected to its daemon"
    elif w_would "deluge: connect its web UI to its daemon"; then
        deluge_connect && ok "deluge: web UI connected to its daemon" \
            || { wfail "deluge: its web UI could not connect to its daemon — inspect: logs deluge"; return 0; }
    else
        info "deluge: its daemon settings are checked once it is connected (the real run)"; return 0
    fi
    dd=$(deluge_rpc web.get_config '[]' | jq -r '.default_daemon // ""')
    if [[ "$dd" == "$hid" ]]; then ok "deluge: connects to its daemon at every start"
    elif w_would "deluge: connect to its daemon at every start"; then
        out=$(deluge_rpc web.set_config "$(jq -cn --arg h "$hid" '[{default_daemon: $h}]')") \
            && ok "deluge: connects to its daemon at every start" || wfail "deluge: default daemon not set — $out"
    fi
    # --- downloads on the data tree (the arrs import from there), transfers on tun0
    cur=$(deluge_rpc core.get_config_values '[["download_location", "outgoing_interface"]]') \
        || { wfail "deluge: its settings are unreadable — $cur"; return 0; }
    for k in download_location outgoing_interface; do
        case "$k" in download_location) want=$DELUGE_SAVE ;; outgoing_interface) want=tun0 ;; esac
        # outside the VPN there is no tun0: a tun0 bind (the stack's) comes off, any other stays as set
        if [[ "$k" == outgoing_interface ]] && ! svc_in_vpn deluge; then
            [[ "$(jq -r '.outgoing_interface // ""' <<<"$cur")" == tun0 ]] || { ok "deluge: transfers on any interface (outside the VPN)"; continue; }
            want=""
        fi
        if [[ "$(jq -r --arg k "$k" '.[$k] // ""' <<<"$cur")" == "$want" ]]; then ok "deluge: $k ${want:-(any interface)}"
        elif w_would "deluge: set $k to $want"; then
            out=$(deluge_rpc core.set_config "$(jq -cn --arg k "$k" --arg v "$want" '[{($k): $v}]')") \
                && ok "deluge: $k $want" || wfail "deluge: $k not set — $out"
        fi
    done
    # --- the arrs' categories are Deluge labels
    plugins=$(deluge_rpc core.get_enabled_plugins '[]') || { wfail "deluge: its plugins are unreadable — $plugins"; return 0; }
    if jq -e 'index("Label")' <<<"$plugins" >/dev/null; then ok "deluge: Label plugin on (the arrs' categories)"
    elif w_would "deluge: switch its Label plugin on (the arrs' categories need it)"; then
        out=$(deluge_rpc core.enable_plugin '["Label"]') && ok "deluge: Label plugin on (the arrs' categories)" \
            || wfail "deluge: Label plugin not switched on — $out"
    fi
}

deluge_doctor_tun0() { # deluge must be bound to the tunnel interface (wire sets it; doctor: runtime audit)
    svc_enabled deluge && [[ "$(c_state "$(svc_cname deluge)")" == running ]] || return 0
    local iface
    if deluge_login "$(env_get DELUGE_PASSWORD)" && deluge_connect; then
        iface=$(deluge_rpc core.get_config_value '["outgoing_interface"]' | jq -r '. // ""')
        if ! svc_in_vpn deluge; then
            [[ "$iface" != tun0 ]] && ok "Deluge transfers on ${iface:-any interface} (outside the VPN)" \
                || d_fail "Deluge is bound to tun0 but runs outside the VPN" "there is no tun0 there: it transfers nothing" "./mediastack.sh wire deluge"
        else
            [[ "$iface" == tun0 ]] && ok "Deluge transfers bound to tun0" \
                || warn "Deluge is NOT bound to tun0 (currently: '${iface:-unset}') — fix: ./mediastack.sh wire deluge"
        fi
    else
        warn "could not sign in to Deluge to verify the tun0 bind — ./mediastack.sh wire deluge"
    fi
}

sc_rotate_deluge() { # PASS — Deluge's web password + every download-client entry holding it
        local pass="$1"
        svc_enabled deluge || { info "deluge not enabled — skipped"; return 0; }
        deluge_login "$(env_get DELUGE_PASSWORD)" \
            || die "cannot sign in to Deluge with the stored password — fix that first (wire deluge)"
        local out
        out=$(deluge_rpc auth.change_password "$(jq -cn --arg o "$(env_get DELUGE_PASSWORD)" --arg n "$pass" '[$o, $n]')") \
            || die "Deluge refused the new password — $out"
        env_set DELUGE_PASSWORD "$pass"   # changed: the new one is the truth from here, verified or not
        deluge_login "$pass" || die "Deluge's password changed (stored in .env), but signing in with it failed — inspect: logs deluge"
        ok "Deluge password rotated and verified"
        dl_login_follow deluge
}
