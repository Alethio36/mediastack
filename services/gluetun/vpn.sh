#!/usr/bin/env bash
# services/gluetun/vpn.sh — everything about the gluetun tunnel: the reattach
# guard (script paths) and its boot unit (daemon/boot paths), the leak-test,
# doctor's tunnel checks (gluetun_doctor), and per-service VPN membership
# (vpn_gen renders local/vpn-overlay.yml, with each route's labels from the
# edge; the vpn/vpn-apply verbs). Sourced by the entrypoint; relies on lib/common.sh and the
# entrypoint's service/render/inspect helpers at call time.

# ---------------------------------------------------------- vpn guard --
# Fail-CLOSED enforcement for gluetun's netns model. Any path that recreates
# gluetun gives it a new container ID; compose does NOT recreate the
# network_mode:service:gluetun dependents whose own config is unchanged, so
# they stay joined to the dead namespace and lose egress silently (health
# stays green — the app runs fine offline). This guard is the single source
# of truth: enumerate dependents from the rendered config (effective
# membership, <SVC>_VPN overrides included), check each running one sits in
# the live gluetun's network namespace (vpn_join: the ID it joined, then the
# namespace itself — a gluetun restarted in place keeps its ID but builds a
# new namespace), and force-recreate any that drifted. Loud on drift, self-heals, dies only if a
# re-pin fails to take. Stopped dependents are skipped — doctor/leak-test
# catch them when started. Called from cmd_up and cmd_update so neither path
# can leave a ghost behind.
vpn_join() { # vpn_join CNAME GLUETUN_ID GLUETUN_NETNS -> ok | other | stale | unknown
    # other: joined to some other running container (a leak path); stale:
    # in a namespace no running container has any more — gluetun restarted or
    # was recreated under it: no egress at all; unknown: its namespace could
    # not be read
    local ns nm
    nm=$(c_netmode "$1")
    if [[ "$nm" != "container:$2" ]]; then
        # a recreated gluetun has a new ID: its dependents still name the old,
        # removed one (found live Nov 2026: called a leak path, it had no way out)
        if [[ "$nm" == container:* && "$(sudo docker inspect -f '{{.State.Running}}' "${nm#container:}" 2>/dev/null)" != true ]]; then echo stale; else echo other; fi
        return
    fi
    ns=$(c_netns "$1")
    if [[ -z "$ns" || -z "$3" ]]; then echo unknown
    elif [[ "$ns" == "$3" ]]; then echo ok
    else echo stale; fi
}

vpn_reattach_guard() {
    render; c_inspect_all
    local gid gns vd nm vdeps=() stale=() on
    # the enabled ones only: the render is the whole catalogue, and a disabled service in gluetun's
    # namespace (Unbound, any switch at its default) made an install without gluetun die here (g16, 24 Dec 2026)
    on=",$(env_get COMPOSE_PROFILES),"
    mapfile -t vdeps < <(jq -r '.services | to_entries[]
        | select((.value.network_mode // "") == "service:gluetun") | .key' \
        <<<"$RENDERED_JSON" | sort | awk -v on="$on" 'index(on, "," $0 ",")')
    (( ${#vdeps[@]} )) || { info "vpn guard: nothing enabled runs behind the VPN — nothing to verify"; return 0; }
    gid=$(c_id "$(svc_cname gluetun)")
    [[ -n "$gid" ]] || die "vpn guard: cannot resolve the live gluetun container — VPN attachment unverifiable. Inspect gluetun, then re-run."
    gns=$(c_netns "$(svc_cname gluetun)")
    [[ -n "$gns" ]] || die "vpn guard: cannot read the live gluetun's network namespace — VPN attachment unverifiable. Inspect gluetun, then re-run."
    local running=0
    for vd in "${vdeps[@]}"; do
        [[ "$(c_state "$(svc_cname "$vd")")" == running ]] || continue
        running=$((running + 1))
        nm=$(vpn_join "$(svc_cname "$vd")" "$gid" "$gns")
        [[ "$nm" == unknown ]] && die "vpn guard: cannot read $vd's network namespace — its VPN attachment is unverifiable. Inspect it, then re-run."
        [[ "$nm" == ok ]] || stale+=("$vd")
    done
    if (( ${#stale[@]} )); then
        warn "dependents not in the live gluetun's namespace (gluetun recreated or restarted under them — no egress): ${stale[*]}"
        info "re-pinning them onto the live gluetun..."
        # each as it is: one naming the live gluetun (restarted in place) only
        # needs a restart to join its new namespace; a recreate would also apply
        # a pending change (a released pin, a new image), here unproven (found
        # Nov 2026). One naming a removed gluetun is recreated onto the new one.
        local rejoin=() recreate=()
        for vd in "${stale[@]}"; do
            if [[ "$(c_netmode "$(svc_cname "$vd")")" == "container:$gid" ]]; then rejoin+=("$(svc_cname "$vd")"); else recreate+=("$vd"); fi
        done
        if (( ${#rejoin[@]} )); then
            # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
            INSPECT_JSON=""
            sudo docker restart "${rejoin[@]}" >/dev/null || die "vpn guard: restarting ${rejoin[*]} into the live gluetun failed — VPN egress is broken. Inspect: ./mediastack.sh status"   # gate-ok: a repair — in a dead namespace they serve nobody
        fi
        if (( ${#recreate[@]} )); then DC up -d --force-recreate --no-deps "${recreate[@]}"; fi   # gate-ok: a repair — in a dead namespace they serve nobody
        for vd in "${stale[@]}"; do
            nm=$(vpn_join "$(svc_cname "$vd")" "$gid" "$gns")
            [[ "$nm" == ok ]] && continue
            notify ops "VPN re-pin failed" "VPN dependents detached from gluetun and re-pin FAILED: **${stale[*]}**"$'\n'"Fix now: \`./mediastack.sh up\` then \`./mediastack.sh leak-test\`" failure
            die "vpn guard: $vd is still not joined to the live gluetun after its re-join — VPN egress is broken. Fix this before anything else."
        done
        ok "re-pinned ${#stale[@]} dependent(s) onto the live gluetun"
    fi
    # what was checked, not what the config lists: a stopped member is not
    # verified (recyclarr, run only by trash-sync, is not a member). Counted
    # from the list checked: the VPN group leaves out Unbound, which runs in
    # gluetun's namespace too (found live 28 Dec 2026: "9 not running", ten named)
    local idle=$(( ${#vdeps[@]} - running ))
    if (( idle <= 0 )); then ok "VPN attachment verified: all $running dependent(s) on the live gluetun"
    else ok "VPN attachment verified: $running running dependent(s) on the live gluetun ($idle not running — checked when they start)"; fi
}

# --------------------------------------------------------- vpn boot guard --
# The reattach guard (vpn_reattach_guard) only runs when the script runs. A
# reboot or `systemctl restart docker` brings containers back by restart-policy
# WITHOUT the script, so a gluetun recreated on boot could leave borrowers on a
# dead namespace with nothing to catch it until the next manual up/update. This
# oneshot unit runs the guard on every boot and docker restart, closing that
# out-of-band window. It does NOT cover a raw `docker compose up` while the
# system is already running — only script paths and daemon/boot events. Install
# is unconditional (pure safety, no reason to gate) and idempotent, refreshed on
# every cmd_up so a removed unit reappears. At boot it first starts what a
# cut-off backup left stopped (stopped_recover: a power cut, kill -9).
VPNGUARD_UNIT=$SYSTEMD_DIR/mediastack-vpnguard.service

vpnguard_ensure() {
    # Write/refresh the boot-guard unit. Cheap and idempotent; only reloads
    # systemd when the file actually changed, to avoid needless daemon-reloads
    # on every up.
    local tmp; tmp=$(mktemp)
    cat >"$tmp" <<EOF
[Unit]
Description=Mediastack boot guard (services a cut-off backup stopped; the VPN group through the leak gate)
After=docker.service
Requires=docker.service
$FAILURE_HOOK
[Service]
Type=oneshot
WorkingDirectory=$SCRIPT_DIR
ExecStart=$SCRIPT_DIR/mediastack.sh vpn-guard --boot
[Install]
WantedBy=multi-user.target
EOF
    # 644 like every unit: mktemp makes 600, and a 600 unit refuses `systemctl
    # cat` to users (found live) — an existing 600 one is repaired too
    if ! sudo cmp -s "$tmp" "$VPNGUARD_UNIT" 2>/dev/null || [[ "$(stat -c %a "$VPNGUARD_UNIT" 2>/dev/null)" != 644 ]]; then
        sudo install -m 644 "$tmp" "$VPNGUARD_UNIT"
        failure_unit_ensure
        sudo systemctl daemon-reload
        # said, never assumed: without it, a boot starts the VPN'd services before gluetun is proven
        sudo systemctl enable mediastack-vpnguard.service >/dev/null 2>&1 \
            || die "the VPN boot guard did not enable — at boot the VPN'd services would start unproven: systemctl status mediastack-vpnguard.service"
        info "VPN boot-guard unit installed/updated"
    fi
    rm -f "$tmp"
}

vpnguard_running() { # rc 0 while the boot guard runs (a oneshot is "activating" until it ends)
    [[ "$(systemctl show -p ActiveState --value mediastack-vpnguard.service 2>/dev/null)" == activating ]]
}

# ---- Docker's resolver for the containers ----
# Docker hands each container the host's resolver as it was when it started
# that container, and never changes it after. At boot, Docker can start the
# stack before the host has its resolver (DHCP's lease after Docker): every app
# outside the VPN is then left without DNS until it is restarted (the
# checklist on the test box, Dec 2026: "Used default nameservers", nothing
# resolving 10 minutes after boot). The VPN group and gluetun ask gluetun's own.
DNS_WAIT=120   # at boot: how long the host's resolver is waited for

host_resolver_usable() { # rc 0 when the host's resolv.conf names a resolver Docker can hand on (not loopback; systemd-resolved's stub counts: Docker reads its servers)
    local ns
    while read -r ns; do
        case "$ns" in 127.0.0.53) return 0 ;; 127.*|::1) ;; *) return 0 ;; esac
    done < <(sed -n 's/^nameserver[[:space:]][[:space:]]*\([^[:space:]]*\).*/\1/p' "${HOST_RESOLV_CONF:-/etc/resolv.conf}" 2>/dev/null)
    return 1
}

host_resolver_loopback_only() { # rc 0 when the host's resolv.conf names resolvers, every one on loopback (a local dnsmasq, unbound, a Pi-hole on this host) — none Docker can hand on, ever
    grep -qE '^nameserver[[:space:]]' "${HOST_RESOLV_CONF:-/etc/resolv.conf}" 2>/dev/null && ! host_resolver_usable
}

# ---- Docker held until the host has its resolver: the cause above, removed ----
# Docker's own unit waits for network-online.target, but with a hotplug
# interface (Debian's default: allow-hotplug, DHCP) systemd reaches that target
# as DHCP starts, not when it has its lease: on the test box (Dec 2026) Docker
# started 1.1 s after it and the lease came 6.6 s later. A drop-in holds
# Docker's start until resolv.conf names a server containers can use, at most
# DNS_WAIT seconds. It can never keep Docker from starting: its script stands
# alone (never this folder — a moved repo must not break Docker), always exits
# 0, and the unit ignores its failure (the leading -). dns_heal stays as the
# backstop. Not placed where the wait could never pass or could fail Docker's
# start: a resolver on loopback (a Pi-hole on this host runs inside Docker
# itself), no system docker.service (Snap, rootless), or a start timeout on
# docker.service (Docker's own packages set none).
DOCKERWAIT_SCRIPT=/usr/local/libexec/mediastack-wait-resolver
DOCKERWAIT_DROPIN=$SYSTEMD_DIR/docker.service.d/50-mediastack-wait-resolver.conf
DOCKERWAIT_UNIT=docker.service
IFUPDOWN_INTERFACES=/etc/network/interfaces

dockerwait_script() { # the wait, as the file Docker's start runs (standalone POSIX sh)
    cat <<EOF
#!/bin/sh
# mediastack: holds Docker's start until /etc/resolv.conf names a DNS
# server containers can use — not loopback; systemd-resolved's 127.0.0.53
# counts — at most $DNS_WAIT seconds. Never fails: Docker starts either way.
# Placed by mediastack (services/gluetun/vpn.sh); its uninstall removes it.
f=\${MEDIASTACK_RESOLV_CONF:-/etc/resolv.conf}
wait=\${MEDIASTACK_RESOLVER_WAIT:-$DNS_WAIT}
usable() {
    awk '\$1 == "nameserver" && (\$2 == "127.0.0.53" || (\$2 !~ /^127\\./ && \$2 != "::1")) { found = 1 } END { exit !found }' "\$f" 2>/dev/null
}
n=0
while [ "\$n" -lt "\$wait" ]; do
    if usable; then
        [ "\$n" -eq 0 ] || echo "mediastack: \$f names a DNS server after \${n}s — Docker starts"
        exit 0
    fi
    sleep 1
    n=\$((n + 1))
done
echo "mediastack: \$f named no DNS server containers can use within \${wait}s — Docker starts anyway (the stack's boot guard restarts what started without one)"
exit 0
EOF
}

dockerwait_dropin() {
    cat <<EOF
# mediastack: Docker's start held until this host names a DNS server its
# containers can use (services/gluetun/vpn.sh); its uninstall removes it.
[Service]
ExecStartPre=-$DOCKERWAIT_SCRIPT
EOF
}

dockerwait_skip_reason() { # -> why Docker is not held here ("" when it is)
    local ld to
    ld=$(systemctl show -p LoadState --value "$DOCKERWAIT_UNIT" 2>/dev/null || true)
    if [[ "$ld" != loaded ]]; then echo "no system $DOCKERWAIT_UNIT (Docker from Snap, or rootless) — nothing to hold"; return 0; fi
    to=$(systemctl show -p TimeoutStartUSec --value "$DOCKERWAIT_UNIT" 2>/dev/null || true)
    if [[ "$to" != infinity ]]; then echo "$DOCKERWAIT_UNIT gives its start ${to:-a limit} to finish — a wait inside it could make Docker fail to start"; return 0; fi
    if host_resolver_loopback_only; then echo "this host's resolver is on loopback (${HOST_RESOLV_CONF:-/etc/resolv.conf}) — Docker's containers can never be handed it, so a wait for it could never pass"; return 0; fi
    return 0
}

dockerwait_ensure() { # place (or refresh) Docker's wait for the host's resolver; take it away where it must not be. Never restarts Docker: the next boot uses it
    local why tmp changed=0
    why=$(dockerwait_skip_reason)
    if [[ -n "$why" ]]; then
        if sudo test -e "$DOCKERWAIT_DROPIN" || sudo test -e "$DOCKERWAIT_SCRIPT"; then
            sudo rm -f "$DOCKERWAIT_DROPIN" "$DOCKERWAIT_SCRIPT"
            sudo systemctl daemon-reload
            info "Docker no longer waits for this host's resolver at boot: $why"
        fi
        return 0
    fi
    tmp=$(mktemp)
    dockerwait_script > "$tmp"
    if ! sudo cmp -s "$tmp" "$DOCKERWAIT_SCRIPT" 2>/dev/null; then
        sudo mkdir -p "${DOCKERWAIT_SCRIPT%/*}"
        sudo install -m 755 "$tmp" "$DOCKERWAIT_SCRIPT"; changed=1
    fi
    dockerwait_dropin > "$tmp"
    if ! sudo cmp -s "$tmp" "$DOCKERWAIT_DROPIN" 2>/dev/null; then
        sudo mkdir -p "${DOCKERWAIT_DROPIN%/*}"
        sudo install -m 644 "$tmp" "$DOCKERWAIT_DROPIN"; changed=1
    fi
    rm -f "$tmp"
    (( changed )) || return 0
    sudo systemctl daemon-reload
    info "at boot, Docker now waits for this host's DNS server (up to ${DNS_WAIT}s) before it starts the stack — from the next boot; Docker is not restarted for it"
}

dockerwait_hotplug_dhcp() { # -> the interfaces ifupdown brings up on hotplug with DHCP, space-separated ("" when none, or no ifupdown)
    local files=() f
    for f in "$IFUPDOWN_INTERFACES" "$IFUPDOWN_INTERFACES".d/*; do [[ -f "$f" ]] && files+=("$f"); done
    (( ${#files[@]} )) || return 0
    awk '$1 == "allow-hotplug" { for (i = 2; i <= NF; i++) h[$i] = 1 }
         $1 == "iface" && $3 == "inet" && $4 == "dhcp" { d[$2] = 1 }
         END { for (n in h) if (n in d) printf "%s%s", (o++ ? " " : ""), n }' "${files[@]}" 2>/dev/null || true
}

dockerwait_doctor() { # doctor: Docker held for the host's resolver — placed and loaded, or why not; the host-level cause, when it is there
    local why nic
    why=$(dockerwait_skip_reason)
    if [[ -n "$why" ]]; then
        info "at boot Docker is not held for this host's resolver: $why"
    elif ! sudo test -x "$DOCKERWAIT_SCRIPT" || ! sudo test -f "$DOCKERWAIT_DROPIN"; then
        warn "at boot Docker is not held for this host's resolver: its drop-in is missing (${DOCKERWAIT_DROPIN}, ${DOCKERWAIT_SCRIPT}) — Docker can start the stack before the host has a DNS server. Put back: ./mediastack.sh up"
    elif [[ " $(systemctl show -p DropInPaths --value "$DOCKERWAIT_UNIT" 2>/dev/null || true) " != *" $DOCKERWAIT_DROPIN "* ]]; then
        warn "Docker's wait for this host's resolver is written but systemd has not read it — sudo systemctl daemon-reload"
    else
        ok "at boot Docker waits for this host's DNS server (up to ${DNS_WAIT}s) before it starts the stack"
    fi
    nic=$(dockerwait_hotplug_dhcp)
    [[ -z "$nic" ]] || info "the cause on this host: $nic is allow-hotplug with DHCP, so systemd calls the network online before the lease — the host-level fix is 'auto' in place of 'allow-hotplug' in $IFUPDOWN_INTERFACES (the stack never changes it; the wait above covers it either way)"
    return 0
}

dns_defaulted() { # -> the running services Docker gave its default resolvers (it found none usable when it started them)
    local s f vg; vg=" gluetun $(vpn_group | paste -sd' ') "
    INSPECT_JSON=""; c_inspect_all
    for s in $(dc_running 2>/dev/null); do
        [[ "$vg" == *" $s "* ]] && continue
        f=$(c_get "$(svc_cname "$s")" '.ResolvConfPath')
        [[ -n "$f" ]] || continue
        if sudo grep -q 'Used default nameservers' "$f"; then echo "$s"; fi
    done
}

DNS_HEAL_SETTLE=180   # how long a container still starting is waited for before its restart
dns_settle() { # dns_settle SVC... — wait (at most DNS_HEAL_SETTLE) until none of them is still starting: a restart mid-start cancels it (Jellyfin's, the test box, Dec 2026)
    local t s busy=""
    for (( t = 0; t < DNS_HEAL_SETTLE; t += 5 )); do
        busy=""; INSPECT_JSON=""; c_inspect_all
        for s in "$@"; do [[ "$(c_health "$(svc_cname "$s")")" == starting ]] && busy+=" $s"; done
        [[ -n "$busy" ]] || return 0
        sleep 5
    done
    info "still starting after ${DNS_HEAL_SETTLE}s:$busy — restarted anyway (without the host's resolver they resolve nothing)"
}

dns_heal() { # dns_heal [--wait] — restart what Docker started before the host had its resolver; --wait (boot): wait for it first
    local t list
    if [[ "${1:-}" == --wait ]]; then
        for (( t = 0; t < DNS_WAIT; t += 5 )); do host_resolver_usable && break; sleep 5; done
    fi
    if ! host_resolver_usable; then
        list=$(dns_defaulted | paste -sd' ' -)
        [[ -z "$list" ]] || warn "this host names no resolver Docker can hand on (${HOST_RESOLV_CONF:-/etc/resolv.conf}: loopback only, or none) — $list cannot resolve names"
        return 0
    fi
    list=$(dns_defaulted | paste -sd' ' -)
    [[ -n "$list" ]] || return 0
    # shellcheck disable=SC2086  # a word list
    dns_settle $list
    # shellcheck disable=SC2086  # a word list
    DC restart $list >/dev/null || { fail "restarting $list for the host's resolver failed — they cannot resolve names: ./mediastack.sh up"; return 1; }   # gate-ok: none of the VPN group (dns_defaulted leaves it out)
    INSPECT_JSON=""
    ok "restarted $list: Docker started them before this host had its resolver (the network came up after Docker) — they resolve names again"
}

cmd_vpn_guard() {
    load_env
    local boot=0; [[ "${1:-}" == --boot ]] && boot=1
    # one start of the group at a time: the 5-minute check skips while this
    # runs (at boot its timer catches up at once: Persistent=true)
    if (( boot )); then maint_lock "the boot guard" "$MAINT_WAIT" || die "vpn-guard: an update or backup held the stack for $(( MAINT_WAIT / 3600 )) hours"
    else maint_lock vpn-guard 0; fi
    (( boot )) && stopped_recover
    (( boot )) && runs_cut_notify   # a run the shutdown stopped part way: ops told now (lib/runs.sh)
    (( boot )) && dns_heal --wait
    local gcn; gcn=$(svc_cname gluetun)
    if [[ $(c_state "$gcn") == absent ]]; then
        (( boot )) && { info "vpn-guard: gluetun not present — stack not up, nothing to guard"; return 0; }
        die "vpn-guard: gluetun container not found — is the stack up?"
    fi
    # Docker started gluetun and the rest, never the VPN group (restart "no"):
    # the supervisor waits for gluetun (Docker starts it asynchronously),
    # proves it, then starts the group (gate.sh)
    vpn_supervise
}

# --------------------------------------------------------------- leak-test --
# The checks and their verdicts (PASS / FAIL / UNPROVEN) are in leak.sh;
# leak_test_run runs them in order and returns the verdict, and the verb acts
# on it (leak_verdict, gate.sh: a FAIL stops the VPN group). Exit 0 all
# proven, 1 a leak or a missing safeguard, 2 nothing failed but something
# could not be proven. --local: only what this host can see for itself — no
# outside party is asked anything (the 5-minute check).
cmd_leak_test() {
    load_env; render   # once, here: its $(svc_cname) and helpers would each render again in their subshells
    local a killswitch=0 lonly=0 rc=0
    for a in "$@"; do case $a in
        --killswitch) killswitch=1 ;;
        --local) lonly=1 ;;
        *) die "usage: leak-test [--killswitch|--local]" ;;
    esac; done
    # no tunnel to test, by the household's choice — said so, never called a pass
    if vpn_off; then info "leak-test: this stack runs without a VPN (VPN=off) — there is no tunnel to test: every service uses this home's address"; return 0; fi
    leak_test_run "$killswitch" "$lonly" || rc=$?
    leak_verdict "$rc"
    echo
    case $rc in
        0) ok "leak-test passed: every check proven." ;;
        1) fail "leak-test FOUND PROBLEMS: $LT_FAIL check(s) failed — see above."; exit 1 ;;
        *) warn "leak-test: no leak found, but $LT_UNPROVEN check(s) UNPROVEN — see above. Not a pass."; exit 2 ;;
    esac
}

killswitch_tunnel_drop() { # killswitch_tunnel_drop GLUETUN-CONTAINER — the tunnel-drop proof (leak-test --killswitch); a restart sets the caller's gid
    # the drop proves something only when egress worked through the tunnel
    # just before it, and only when the tunnel really went down (found in
    # the whole-code audit: either miss read as a pass or a broken switch).
    # The probe asks a fixed address (no DNS: a lookup's wait let gluetun's own
    # healthcheck restore the tunnel mid-probe and read as a FAIL — the checklist
    # on the test box, Dec 2026), and what got out is judged by where it came
    # from: the VPN's exit again is the tunnel back, not a leak.
    local gcn="$1" dout vexit out t0
    if ! vexit=$(killswitch_exit "$gcn"); then
        lt_unproven "tunnel drop: nothing gets out even with the tunnel up ($KS_PROBE) — skipped, it would prove nothing"
        return 0
    fi
    warn "Disruptive proof: dropping the tunnel interface for ~10s..."
    t0=$(date +%s)
    if ! dout=$(sudo docker exec "$gcn" sh -c 'ip link set dev tun0 down' 2>&1); then
        lt_unproven "tunnel drop: tun0 could not be taken down ($(oneline "$dout")) — nothing was dropped, nothing proven"
        return 0
    fi
    if out=$(killswitch_exit "$gcn"); then
        if [[ "$out" == "$vexit" ]] || killswitch_tun_up "$gcn"; then
            lt_unproven "tunnel drop: the probe got out through the VPN again ($out) — gluetun brought the tunnel back during the proof; run it again"
            killswitch_witness "$gcn" "$t0"
        else
            lt_fail "egress SUCCEEDED with the tunnel down, from $out (the VPN's exit is $vexit) — kill-switch NOT working"
        fi
    elif killswitch_tun_up "$gcn"; then
        lt_unproven "tunnel drop: nothing got out, but the tunnel was back up by the end of the probe — not proven with it down; run it again"
        killswitch_witness "$gcn" "$t0"
    else
        lt_pass "egress blocked with the tunnel down (it got out a moment before) — kill-switch works"
    fi
    # no `ip link ... up`: the restart below brings a clean tunnel back
    # (setting it up by hand only raised RTNETLINK "Address in use")
    info "Restarting gluetun to restore a clean tunnel..."
    DC restart gluetun >/dev/null   # gate-ok: the kill-switch proof — leak-test --killswitch by request, or the update that asked
    # the restart left every dependent in the old namespace: re-join them,
    # or the hard stop below probes from a namespace that is already dead
    wait_verdict --recover gluetun || die "gluetun ${VERDICT_WHY[gluetun]} after the tunnel-drop proof — inspect: ./mediastack.sh logs gluetun"
    vpn_reattach_guard
    gid=$(c_id "$gcn")
}

KS_PROBE="https://1.1.1.1/cdn-cgi/trace"   # an address, not a name: no lookup to wait on; it answers with the address it saw ("ip=")
KS_PROBE_WAIT=5   # the whole probe, from the host: wget's -T bounds its reads, not its connect — with the tunnel down
                  # the connect waited until gluetun put the tunnel back (the checklist on the test box, Dec 2026: ~25 s)
killswitch_exit() { # killswitch_exit GLUETUN-CONTAINER -> the address the probe got out from, from inside gluetun's namespace; rc 1 nothing got out within KS_PROBE_WAIT s
    local out
    out=$(timeout "$KS_PROBE_WAIT" sudo docker exec "$1" wget -q -T 3 -O - "$KS_PROBE" 2>/dev/null) || return 1
    out=$(sed -n 's/^ip=//p' <<<"$out")
    [[ -n "$out" ]] || return 1
    echo "$out"
}
killswitch_tun_up() { # killswitch_tun_up GLUETUN-CONTAINER — rc 0 when tun0 exists and is up (IFF_UP), inside gluetun
    local f
    f=$(sudo docker exec "$1" cat /sys/class/net/tun0/flags 2>/dev/null) || return 1
    [[ "$f" =~ ^0x[0-9a-fA-F]+$ ]] && (( f & 1 ))
}
killswitch_witness() { # killswitch_witness GLUETUN-CONTAINER SINCE — gluetun's own word on restarting the tunnel since SINCE (epoch), for an UNPROVEN
    local l
    while IFS= read -r l; do info "  gluetun's log — $l"; done < <(sudo docker logs --since "$2" "$1" 2>&1 | sed -nE '/healthcheck|restart/Ip' | tail -n 4)
}

leak_test_run() { # leak_test_run KILLSWITCH LOCAL -> returns the verdict (0/1/2); dies when it cannot run at all
    local killswitch=$1 lonly=$2
    local gcn; gcn=$(svc_cname gluetun)
    c_inspect_all
    [[ "$(c_state "$gcn")" == running ]] || die "gluetun is not running — start the stack first."
    lt_reset

    hr "leak-test: the tunnel's namespace"
    # the namespace must hold exactly lo + one LAN-side interface + the tunnel:
    # a second ethN means another docker network is attached
    local links eth_n
    links=$(sudo docker exec "$gcn" ip -o link 2>/dev/null | awk -F': ' '{print $2}' | cut -d@ -f1 | grep -v '^lo$' || true)
    eth_n=$(grep -c '^eth' <<<"$links" || true)
    if [[ "$eth_n" == 1 ]]; then lt_pass "exactly one LAN-side interface in the namespace"
    else lt_fail "unexpected interface set in the namespace: $(tr '\n' ' ' <<<"$links") — a second network is attached"; fi
    if grep -qE '^(tun|wg)' <<<"$links"; then lt_pass "tunnel interface present"
    else lt_fail "no tunnel interface in the namespace"; fi
    lt_ipv6 "$gcn" "$lonly"
    if (( lonly )); then
        info "--local: who the internet sees, IPv6 getting out, and the DNS a stranger answers are asked of outside parties — the hourly run does them"
    else
        hr "leak-test: who the internet sees"
        local hok=0
        hostid_ensure && hok=1
        lt_tunnel_ip "$gcn" "$hok"
        lt_udp_identity "$gcn" "$hok"
    fi

    hr "leak-test: DNS"
    lt_dns_config "$gcn"
    lt_dns_lan_path "$gcn"
    if (( ! lonly )); then
        lt_dns_host_path "$gcn"
        lt_dns_resolvers "$gcn" "$hok"
    fi

    hr "leak-test: gluetun's control server"
    lt_control_server "$gcn"

    hr "leak-test: the firewall and the traffic"
    lt_firewall "$gcn"
    lt_firewall_in "$gcn"
    lt_flows "$gcn"

    hr "leak-test: attachment audit"
    # after gluetun's own checks, never before: a restarted gluetun leaves its
    # dependents in its old namespace, and re-joining them starts their
    # traffic — only once nothing above failed (the leak gate)
    if (( LT_FAIL == 0 )); then
        vpn_reattach_guard
        c_inspect_all
    else
        info "a check above failed — the dependents are not re-joined to this gluetun"
    fi
    # Netns-joined containers report an EMPTY SandboxKey, so key equality can
    # never verify the join. NetworkMode names the container joined; the
    # namespace itself (vpn_join) proves it is gluetun's current one.
    local gid gns s cn nm
    gid=$(c_id "$gcn"); gns=$(c_netns "$gcn")
    for s in $(svc_managed_where mediastack.vpn true); do
        svc_enabled "$s" || continue
        cn=$(svc_cname "$s"); [[ "$(c_state "$cn")" == running ]] || { info "$s not running — skipped"; continue; }
        case $(vpn_join "$cn" "$gid" "$gns") in
            ok)    lt_pass "$s routed through the gluetun tunnel" ;;
            stale) lt_fail "$s sits in gluetun's old namespace (gluetun restarted or was recreated under it): no egress at all, not a leak — ./mediastack.sh up re-joins it" ;;
            other) nm=$(c_netmode "$cn"); lt_fail "$s is NOT joined to gluetun (mode: ${nm:0:40}...) — this IS a leak path" ;;
            *)     lt_unproven "$s: its network namespace could not be read — attachment unverifiable" ;;
        esac
    done

    hr "leak-test: kill-switch"
    if (( lonly )); then
        info "--local runs no disruptive proof"
    elif (( ! killswitch )); then
        info "the disruptive proofs (tunnel dropped, gluetun stopped) run with --killswitch"
    else
        killswitch_tunnel_drop "$gcn"

        # any running torrent client in gluetun's live namespace probes it — not
        # just qBittorrent; one moved out of the VPN (vpn ... --i-know) is no
        # probe. It must reach out BEFORE the stop: a probe with no egress to
        # begin with proves nothing by having none after (found live, Nov 2026).
        local pcn="" ts tcn
        INSPECT_JSON=""; gns=$(c_netns "$gcn")
        for ts in $(svc_managed_where mediastack.torrent true); do
            tcn=$(svc_cname "$ts")
            [[ "$(c_state "$tcn")" == running && "$(vpn_join "$tcn" "$gid" "$gns")" == ok ]] && { pcn=$tcn; break; }
        done
        if [[ -z "$pcn" ]]; then lt_unproven "hard stop: no torrent client is running in the tunnel to probe from"
        elif ! sudo docker exec "$pcn" curl -fsS --max-time 10 https://github.com -o /dev/null >/dev/null 2>&1; then   # curl-ok: inside a container
            lt_unproven "hard stop: the probe $pcn cannot reach out even with gluetun up — skipped (it would prove nothing)"
        else
            warn "Hard-stop proof: stopping gluetun ENTIRELY (~30s of downtime)..."
            sudo docker stop "$gcn" >/dev/null; INSPECT_JSON=""   # gate-ok: the kill-switch proof — leak-test --killswitch by request, or the update that asked
            if sudo docker exec "$pcn" curl -fsS --max-time 6 https://github.com -o /dev/null >/dev/null 2>&1; then   # curl-ok: inside a container
                lt_fail "egress SUCCEEDED from a dependent with gluetun STOPPED — containment broken"
            else lt_pass "zero egress from dependents with gluetun dead (they reached out a moment before — fail-safe)"; fi
            if sudo docker exec "$pcn" sh -c 'ip route 2>/dev/null | grep default >/dev/null'; then
                lt_fail "a default route appeared inside the dead namespace"
            else lt_pass "no fallback route appeared — docker cannot re-home a joined container"; fi
            info "Restarting gluetun and re-joining dependents..."
            sudo docker start "$gcn" >/dev/null
            # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
            INSPECT_JSON=""
            wait_verdict --recover gluetun \
                || die "gluetun ${VERDICT_WHY[gluetun]} after the hard-stop proof — its dependents are offline. Inspect: ./mediastack.sh logs gluetun, then ./mediastack.sh up"
            vpn_reattach_guard   # every running dependent is in the stopped gluetun's namespace: re-joined and verified
        fi
    fi

    hr "leak-test: host port sweep"
    render
    for s in $(svc_managed_where mediastack.vpn true); do
        svc_enabled "$s" || continue   # the catalogue's others are not on this host (CI checks every compose file)
        if jq -e --arg s "$s" '.services[$s].ports // [] | length == 0' <<<"$RENDERED_JSON" >/dev/null; then
            lt_pass "$s publishes no ports of its own"
        else lt_fail "$s publishes host ports directly — must go through gluetun"; fi
    done
    # a full run that found no leak proves this gluetun: until it restarts,
    # the local checks are enough before a VPN'd service starts (gate.sh)
    if (( ! lonly && LT_FAIL == 0 )); then leak_proof_record; fi
    return "$(lt_exit_code)"
}

# --------------------------------------------------------- vpn membership --
# VPN membership is operator-selectable per service. A service opts in by
# carrying the label mediastack.vpntoggle="true"; only those are handled here,
# so services still using static wiring are left untouched. Effective
# membership = ${<STEM>_VPN} from .env if set, else the fragment's
# mediastack.vpn default. vpn_gen materialises the wiring into
# local/vpn-overlay.yml (loaded by DC) additively — no compose !reset needed —
# and deterministically (sorted services), so identical inputs yield an
# identical file and never trigger a spurious recreate. .env stays the single
# source of truth for ports/hosts: the overlay emits ${VAR} placeholders, not
# resolved values.
# a torrent client outside the VPN leaks its traffic on the host IP: the
# mediastack.torrent label marks one (vpn_gen warns, `vpn ... off` refuses)
is_torrent_client() { [[ "$(svc_label "$1" mediastack.torrent)" == true ]]; }

vpn_onoff() { [[ "$1" == true ]] && echo "on" || echo "off"; }   # membership -> on/off

# ---- running without a VPN (VPN=off) ----
# A household may run with no VPN at all: every service outside, gluetun not
# enabled. Chosen once, in configure (its VPN question, or VPN=off in the
# answers file), never assumed: VPN=on with gluetun off and services behind it
# is refused, by name. docs/vpn-membership.md, "No VPN at all".
vpn_off() { [[ "$(env_get VPN)" == off ]]; }
svc_in_vpn() { [[ "$(vpn_effective "$1" "$(svc_label "$1" mediastack.vpn)")" == true ]]; }   # svc_in_vpn SVC -> 0 when it runs behind the VPN now
vpn_effective_on() { local v; v=$(env_get "$(uvar "$1")_VPN"); [[ -n "$v" ]] && echo "$v" || echo "$2"; }   # vpn_effective_on SVC DEFAULT — its membership were the VPN on
vpn_side_rows() { # every service with a side to take: name TAB toggle|follow|tunnel TAB its fragment's mediastack.vpn (the base: the overlay's label is the side it is on now)
    local bj; bj=$(vpn_base_json) || die "vpn: your compose files do not render — ./mediastack.sh up says why"
    jq -r '.services | to_entries[] | (.value.labels // {}) as $l
        | [.key, (if $l["mediastack.vpntoggle"] == "true" then "toggle" elif $l["mediastack.vpnfollow"] == "true" then "follow"
                  elif $l["mediastack.tunnel"] == "true" then "tunnel" else "" end), ($l["mediastack.vpn"] // "false")]
        | select(.[1] != "") | @tsv' <<<"$bj" | sort
}
vpn_wanted() { # vpn_wanted [PROFILES] -> the enabled services that run behind the VPN with it on (by their membership), one per line
    local on=",${1:-$(env_get COMPOSE_PROFILES)}," s kind defv
    while IFS=$'\t' read -r s kind defv; do
        [[ "$on" == *",$s,"* ]] || continue
        case "$kind" in
            toggle) [[ "$(vpn_effective_on "$s" "$defv")" == true ]] && echo "$s" ;;
            *) echo "$s" ;;
        esac
    done < <(vpn_side_rows)
}
vpn_mode_problem() { # vpn_mode_problem [PROFILES] -> why the VPN choice and the services contradict ("" when they agree)
    # PROFILES given (configure, before the overlay is written): who would run behind the VPN, from the
    # fragments; none (up, after vpn_gen): who does, from the render (vpn_group)
    local on=",${1:-$(env_get COMPOSE_PROFILES)}," want t g=0
    if [[ -n "${1:-}" ]]; then [[ "$on" == *",gluetun,"* ]] && g=1; else svc_enabled gluetun && g=1; fi
    if vpn_off; then
        (( ! g )) || { echo "VPN=off, but gluetun is enabled — run without a VPN (disable gluetun) or with one (VPN=on)"; return 0; }
        render
        t=$(jq -r '[.services | to_entries[] | select(.value.labels["mediastack.tunnel"] == "true") | .key] | .[]' <<<"$RENDERED_JSON" \
            | awk -v on="$on" 'index(on, "," $0 ",")' | paste -sd' ' -)
        [[ -z "$t" ]] || echo "VPN=off, but $t is enabled — it is part of the VPN's tunnel: disable it, or run with a VPN (VPN=on)"
        return 0
    fi
    (( g )) && return 0
    if [[ -n "${1:-}" ]]; then want=$(vpn_wanted "$1" | paste -sd' ' -); else want=$(vpn_group | paste -sd' ' -); fi
    [[ -z "$want" ]] || echo "these run behind the VPN, but gluetun is not enabled: $want — enable gluetun, run without a VPN (VPN=off: ./mediastack.sh configure), or move them out one by one (./mediastack.sh vpn)"
}
vpn_mode_set() { # vpn_mode_set on|off — VPN in .env; what moves sides has its callers re-pointed at the next up (svc_addr)
    local was s; was=$(env_get VPN)
    [[ "${was:-on}" != "$1" ]] || { env_set VPN "$1"; return 0; }
    for s in $(vpn_wanted); do repoint_mark "$s"; done
    env_set VPN "$1"
}

vpn_base_json() {   # base compose ONLY — never include the overlay (no self-reference)
    # Your files ARE base: a toggle-enabled service of yours (custom/) must be
    # seen, or vpn_gen never generates its network/port/route. (Run inside
    # $( ): a misplaced file prints its reason here and the caller dies.)
    user_compose_files
    local files=(-f docker-compose.yml "${USER_FILES[@]}")
    sudo docker compose --project-directory "$SCRIPT_DIR" "${files[@]}" \
        --profile "*" config --format json 2>"${VPN_BASE_STDERR:-/dev/null}"   # vpn_gen keeps compose's words
}

vpn_effective() {   # vpn_effective <svc> <default> -> true|false (VPN=off: false for every service)
    vpn_off && { echo false; return; }
    local v; v=$(env_get "$(uvar "$1")_VPN")
    [[ -n "$v" ]] && { echo "$v"; return; }
    echo "$2"
}

vpn_port_line() {   # <stem> <cport> <auth> [local|people] -> one published port (a gated tool binds where MEDIASTACK_GATE_BIND says)
    local bind=""; [[ "$3" == gate ]] && bind='${MEDIASTACK_GATE_BIND:-}'
    [[ "${4:-}" == people ]] && bind='${MEDIASTACK_DOMAIN_BIND:-}'   # mediastack.hostport: people — an app people sign in to themselves (domain_bind_sync)
    [[ "${4:-}" == local ]] && bind='127.0.0.1:'   # mediastack.hostport: local — the script only (addr-ok: host bind)
    echo "      - \"${bind}\${${1}_PORT:-${2}}:${2}\""
}

EXTRA_TCP=""; EXTRA_UDP=""
vpn_extra_split() { # vpn_extra_split "[host:]port/proto …" -> EXTRA_TCP, EXTRA_UDP: the label's ports by protocol, in its order
    local e; EXTRA_TCP=""; EXTRA_UDP=""
    for e in $1; do if [[ "$e" == */udp ]]; then EXTRA_UDP+="${EXTRA_UDP:+ }$e"; else EXTRA_TCP+="${EXTRA_TCP:+ }$e"; fi; done
}
vpn_extra_port_lines() { # vpn_extra_port_lines "[host:]port/proto …" (mediastack.ports.extra) -> its published lines, on the LAN
    local e h
    for e in $1; do
        h=${e%%/*}; [[ "$h" == *:* ]] || h="$h:$h"   # the host side: the container's own, unless the label maps it
        echo "      - \"${h}/${e##*/}\""
    done
}

gluetun_control_key() { # the control server's closing key: made once (its compose line refuses an empty one)
    [[ -n "$(env_get GLUETUN_CONTROL_APIKEY)" ]] || env_set GLUETUN_CONTROL_APIKEY "$(gen_secret 32)"
}

# vpn_gen [PROFILES] — PROFILES (comma-separated): the services to publish on
# gluetun, default COMPOSE_PROFILES (enable passes the set it is about to write).
# Only an enabled app behind the VPN has its port and routes on gluetun: every
# VPN-capable app's used to be there, so a host program on a disabled app's
# port (9091, Transmission off) stopped gluetun and every app behind it, and a
# service of yours on it was refused as a collision with gluetun (found by the
# install matrix, 30 Nov 2026). Enabling or disabling an app behind the VPN
# changes gluetun's ports, so it is recreated (its group restarts with it), as
# a VPN toggle already does. The app's own stanza is written either way.
# shellcheck disable=SC2120  # cmd_enable passes PROFILES (mediastack.sh); every other caller takes the default
vpn_gen() {
    local on=",${1:-$(env_get COMPOSE_PROFILES)},"
    gluetun_control_key   # a fresh install: before its first up renders gluetun
    vpn_provider_gen "${1:-}"   # the provider's settings (services/gluetun/provider.sh), wherever membership is rendered
    unbound_conf_gen "${1:-}"   # Unbound's config, before anything renders it to start (services/unbound)
    install -d -m 755 "$LOCAL_DIR"; repo_owned "$LOCAL_DIR"
    local bj berr; berr=$(mktemp)
    if ! bj=$(VPN_BASE_STDERR=$berr vpn_base_json); then
        # compose's own words: a file of yours naming the old network is the likely one
        die "vpn: your compose files do not render — compose said: $(oneline "$(cat "$berr")"; rm -f "$berr")
  A file of yours in custom/ naming the network 'mediastack' (gone since the zones, lib/networks.tsv)? Drop its networks: line and label the service instead — mediastack.zone: \"backend\" (or \"frontend\" for an app the household opens)."
    fi
    rm -f "$berr"
    # the extra library folders' mounts (lib/libraries.sh): a file with a problem stops here, every problem listed
    libraries_require
    local lb lsvc lline mname mpath; local -A libvol=() volsaid=() markvol=()
    lb=$(libraries_binds "$bj")
    while IFS=$'\t' read -r lsvc lline; do [[ -z "$lsvc" ]] || libvol[$lsvc]+="$lline"$'\n'; done <<<"$lb"
    # each folder's marker, mounted where the folder is: Docker refuses to start the service without it (lib/libraries.sh)
    while IFS=$'\t' read -r lsvc mname mpath; do [[ -z "$lsvc" ]] || markvol[$lsvc]+="$(data_mark_volume "$mname" "$mpath")"$'\n'; done < <(data_marks_items "$bj" "$lb")
    # and its own binds below such a folder: never created by Docker (lib/libraries.sh data_binds_items)
    while IFS=$'\t' read -r lsvc lline; do [[ -z "$lsvc" ]] || markvol[$lsvc]+="$lline"$'\n'; done < <(data_binds_items "$bj")
    vol_block() { # vol_block SVC [CLAMAV-LINES] — its volumes onto the stanza being written (vpn_gen's stanzas): the import gate's, its library folders', then its markers
        local items="${2:+$(sed 1d <<<"$2")$'\n'}${libvol[$1]:-}${markvol[$1]:-}"
        volsaid[$1]=1
        [[ -z "$items" ]] || stanzas+="    volumes:"$'\n'"$items"
    }
    # every service's labels in one jq, one row each (a jq per label per service
    # was ~1 s of every up): fields split by \x1f, where an empty one stays a
    # field (a tab would not); sorted by name as each loop below was
    local rows; rows=$(jq -r '.services | to_entries[] | .key as $k | .value as $v | ($v.labels // {}) as $l
        | [ $k,
            (if $l["mediastack.vpntoggle"] == "true" then "toggle"
             elif $l["mediastack.vpnfollow"] == "true" then "follow"
             elif ($v.network_mode // "") == "" and $l["mediastack.networks.fixed"] != "true" then "net"
             elif ($v.network_mode // "") == "service:gluetun" and $l["mediastack.tunnel"] != "true" then "ns"
             else "" end),
            ($l["mediastack.port"] // ""), ($l["mediastack.subdomain"] // ""), ($l["mediastack.vpn"] // "false"),
            ($l["mediastack.hostport"] // "true"), ($l["mediastack.auth"] // ""), ($l["mediastack.auth.bypass"] // ""),
            ($l["mediastack.auth.ownlogin"] // ""), ($l["mediastack.auth.inject"] // ""), ($l["mediastack.zone"] // ""),
            ($l["mediastack.bridges"] // ""), ($l["mediastack.links"] // ""), ($l["mediastack.reached_by"] // ""),
            ($l["mediastack.torrent"] // ""), ($l["mediastack.arrtype"] // ""), ($l["mediastack.ports.extra"] // ""), ($l["mediastack.auth.header"] // "") ] | join("\u001f")' <<<"$bj" | sort -t $'\x1f' -k1,1)
    local NET_KNOWN
    # shellcheck disable=SC2034  # read by net_members_of, called below (dynamic scope): it checks names against it, in bash
    NET_KNOWN=" $(net_names | paste -sd' ') "
    # Build the sections up front so empty ones can be omitted (an empty
    # `ports:` mapping is invalid YAML). Routes are not here: they are a file
    # of Traefik's (edge_routes_gen, below), never a container's labels.
    local gports="" stanzas="" s kind stem cport sub defv eff hp auth ownlogin zone bridges links reach torrent arrtype extra header c
    local -A bridged=()   # a consumer that joins the backend to reach a provider behind the VPN -> those providers
    # hostport=false => traefik-only, no host port published (serving apps
    # whose container port would collide on the host, e.g. :80 vs Traefik).
    # Default true preserves direct host access for the acquisition apps.
    while IFS=$'\x1f' read -r s kind cport sub defv hp auth _ ownlogin _ zone bridges links reach torrent arrtype extra header; do   # the gate's bypass and inject: the routes file's (edge_routes_json)
        [[ "$kind" == toggle ]] || continue
        stem=$(uvar "$s")
        # no login of its own: its port is this host's only, portal or not
        [[ "$ownlogin" == false && "$hp" != false ]] && hp=local
        # it trusts a header as a sign-in: anything reaching its port past Traefik could fake it — this host's only
        [[ -n "$header" && "$hp" != false ]] && hp=local
        [[ -n "$cport" ]] || die "vpn: $s carries no mediastack.port label"
        # an address only for what someone opens: one with no host port (nobody opens it: a helper of yours) needs none
        [[ -n "$sub" || "$hp" == false ]] || die "vpn: $s carries no mediastack.subdomain label (a helper nobody opens: mediastack.hostport: \"false\")"
        eff=$(vpn_effective "$s" "$defv")
        if [[ "$eff" == true ]]; then
            # gluetun's namespace is on the backend: a frontend app there shares it with the tools
            [[ "$zone" == backend ]] || warn "vpn: $s is behind the VPN — it shares gluetun's namespace on the backend, with the tools behind the portal"
            for c in $reach; do
                bridged[$c]+="${bridged[$c]:+, }$s"
            done
            if [[ "$on" == *",$s,"* ]]; then   # enabled: published on gluetun (see above)
                [[ "$hp" != false ]] && gports+="$(vpn_port_line "$stem" "$cport" "$auth" "$hp")"$'\n'
                # its other ports: TCP on gluetun, UDP nowhere. A TCP reply leaves from gluetun's own stack
                # address, which gluetun routes back out eth0 (ip rule: from <it> lookup 200); a UDP reply
                # from a socket on every address takes the tunnel's route and never reaches the LAN
                # (both proven on the test box, 9-10 Dec 2026)
                if [[ -n "$extra" ]]; then
                    vpn_extra_split "$extra"
                    [[ -z "$EXTRA_TCP" ]] || gports+="$(vpn_extra_port_lines "$EXTRA_TCP")"$'\n'
                    [[ -z "$EXTRA_UDP" ]] || warn "vpn: $s is behind the VPN — its UDP ports ($EXTRA_UDP) are not published: a UDP reply leaves by the tunnel, so nothing on your LAN would get an answer (its TCP ones are). Take it off the VPN if they matter: ./mediastack.sh vpn $s off" >&2
                fi
            fi
            stanzas+="  ${s}:"$'\n'"    network_mode: \"service:gluetun\""$'\n'
            stanzas+="    depends_on:"$'\n'"      gluetun:"$'\n'"        condition: service_healthy"$'\n'   # addr-ok: a YAML key, no address
            stanzas+="    labels:"$'\n'"      mediastack.vpn: \"true\""$'\n'
            stanzas+="    restart: \"no\""$'\n'   # the leak gate starts it, not Docker (services/gluetun/gate.sh)
        else
            [[ "$torrent" == true ]] && ! vpn_off \
                && warn "vpn: $s (torrent client) is OUTSIDE the VPN — its traffic exits on the host IP"
            # off the VPN it has its own resolv.conf: no host search domain
            # (docs/adding-a-service.md); on it, gluetun's is shared instead.
            # Its networks: its labels' (lib/networks.sh)
            stanzas+="  ${s}:"$'\n'"    networks: [$(net_members_of "$s" "$zone" "$bridges" "$links")]"$'\n'"    dns_search: [\".\"]"$'\n'
            if [[ "$hp" != false || -n "$extra" ]]; then
                stanzas+="    ports:"$'\n'
                [[ "$hp" == false ]] || stanzas+="$(vpn_port_line "$stem" "$cport" "$auth" "$hp")"$'\n'
                [[ -z "$extra" ]] || stanzas+="$(vpn_extra_port_lines "$extra")"$'\n'
            fi
            stanzas+="    labels:"$'\n'"      mediastack.vpn: \"false\""$'\n'
        fi
        # an app that imports downloads, while ClamAV is on: the import gate and ClamAV's folder (services/clamav)
        c=$(clamav_overlay_volumes "$s" "$arrtype" "$on")
        vol_block "$s" "$c"
    done <<<"$rows"
    # the helpers that follow the stack's VPN (mediastack.vpnfollow: FlareSolverr,
    # Recyclarr): no switch of their own — in gluetun's namespace with the VPN,
    # on their zone's networks without it (VPN=off). Their callers reach them at
    # their address (svc_addr), with a VPN or without.
    while IFS=$'\x1f' read -r s kind _ _ _ _ _ _ _ _ zone bridges links _; do
        [[ "$kind" == follow ]] || continue
        if vpn_off; then
            stanzas+="  ${s}:"$'\n'"    networks: [$(net_members_of "$s" "$zone" "$bridges" "$links")]"$'\n'"    dns_search: [\".\"]"$'\n'
            stanzas+="    labels:"$'\n'"      mediastack.vpn: \"false\""$'\n'
        else
            stanzas+="  ${s}:"$'\n'"    network_mode: \"service:gluetun\""$'\n'
            stanzas+="    depends_on:"$'\n'"      gluetun:"$'\n'"        condition: service_healthy"$'\n'   # addr-ok: a YAML key, no address
            stanzas+="    restart: \"no\""$'\n'   # the leak gate starts it, not Docker (services/gluetun/gate.sh)
        fi
        vol_block "$s"
    done <<<"$rows"
    # every other service's networks, from its labels (lib/networks.tsv): not
    # a toggle (written above), not in gluetun's namespace by its fragment,
    # not one whose networks are its own (fixed addresses: Traefik, gluetun).
    # A provider behind the VPN is on the backend: its consumers join it there
    while IFS=$'\x1f' read -r s kind _ _ _ _ _ _ _ _ zone bridges links _; do
        [[ "$kind" == net ]] || continue
        if [[ -n "${bridged[$s]:-}" ]]; then
            stanzas+="  ${s}:"$'\n'"    networks: [$(net_members_of "$s" "$zone" "$bridges" "$links" backend)]   # the backend too: ${bridged[$s]} behind the VPN"$'\n'
        else
            stanzas+="  ${s}:"$'\n'"    networks: [$(net_members_of "$s" "$zone" "$bridges" "$links")]"$'\n'
        fi
        vol_block "$s"
    done <<<"$rows"
    # in gluetun's namespace by their own fragment (no toggle): the gate starts
    # them too — but a part of the tunnel (Unbound) restarts with gluetun
    while IFS=$'\x1f' read -r s kind _; do
        [[ "$kind" == ns ]] || continue
        stanzas+="  ${s}:"$'\n'"    restart: \"no\""$'\n'
        vol_block "$s"
    done <<<"$rows"
    # any other service a library folder or a marker is mounted into (one whose networks are its own)
    for s in $(printf '%s\n' "${!libvol[@]}" "${!markvol[@]}" | sort -u); do
        [[ -z "${volsaid[$s]:-}" ]] || continue
        stanzas+="  ${s}:"$'\n'; vol_block "$s"
    done
    local tmp; tmp=$(mktemp)
    {
        echo "# GENERATED by mediastack vpn_gen — DO NOT EDIT."
        echo "# Per-service VPN membership (flip with: ./mediastack.sh vpn <svc> on|off;"
        echo "# source of truth: <SVC>_VPN in .env, default the fragment's mediastack.vpn),"
        echo "# and every service's networks, from its labels (lib/networks.tsv)."
        echo "services:"
        # gluetun only appears when an enabled service behind the VPN publishes a port
        if [[ -n "$gports" ]]; then
            echo "  gluetun:"   # addr-ok: the overlay's YAML key for the gluetun service, no address
            echo "    ports:"; printf '%s' "$gports"
        fi
        printf '%s' "$stanzas"
        unbound_overlay_stanza   # its config's hash: a changed config recreates it (services/unbound)
    } > "$tmp"
    if ! cmp -s "$tmp" "$OVERLAY_FILE" 2>/dev/null; then
        # -f: the panel runs this as root, the CLI as the operator — a file the
        # other one wrote must be replaced, never questioned (mv prompts on an
        # unwritable target when stdin is a terminal). 0644: no secrets in it,
        # only labels and ${VAR} references, so no mktemp 0600 carried over.
        chmod 644 "$tmp"; mv -f "$tmp" "$OVERLAY_FILE"; repo_owned "$OVERLAY_FILE"
    else
        rm -f "$tmp"
    fi
    edge_routes_gen "$bj" "$on"   # Traefik's routes, from the same labels (services/traefik/edge.sh)
}

vpn_list() {
    local bj; bj=$(vpn_base_json) || die "vpn: could not read base compose config"
    local any; any=$(jq -r '.services|to_entries[]
        | select(.value.labels["mediastack.vpntoggle"]=="true")|.key' <<<"$bj" | sort)
    [[ -n "$any" ]] || { info "No toggle-enabled services yet."; return; }
    if vpn_off; then
        info "This stack runs without a VPN (VPN=off): every service is outside it, and downloads use your home address."
        info "To use one: ./mediastack.sh configure (its VPN question), which enables gluetun."
        return 0
    fi
    cat <<'EOP'
VPN membership
"on" routes a service's internet traffic through the VPN tunnel (hiding your
real IP); "off" connects directly. It matters for downloaders and indexers
(torrent trackers, Prowlarr) — so those run on by default. Apps that only
serve your own media (Jellyfin, music, books) gain nothing and are fixed
outside the VPN, so they aren't shown here.

  VPN          what each service is set to now
  RECOMMENDED  the maintainer's suggested setting

Change one:  ./mediastack.sh vpn <service> on|off   then   ./mediastack.sh up
Turning a torrent client off needs --i-know (it exposes your IP).

EOP
    printf '%-16s %-5s %-13s %s\n' SERVICE VPN RECOMMENDED ""
    local s defv eff note
    for s in $any; do
        defv=$(jq -r --arg s "$s" '.services[$s].labels["mediastack.vpn"] // "false"' <<<"$bj")
        eff=$(vpn_effective "$s" "$defv")
        [[ "$eff" != "$defv" ]] && note="changed from recommended" || note=""
        printf '%-16s %-5s %-13s %s\n' "$s" "$(vpn_onoff "$eff")" "$(vpn_onoff "$defv")" "$note"
    done
}

# vpn-apply <svc> on|off — set a service's VPN membership AND apply it, so the
# panel button actually takes effect (bare `vpn` only stages the overlay).
# Delegates validation to cmd_vpn, which also refuses to move a torrent client
# OUT of the tunnel without the CLI's explicit --i-know (that would leak).
cmd_vpn_apply() {
    load_env
    local svc="${1:?usage: vpn-apply <svc> on|off}" act="${2:?usage: vpn-apply <svc> on|off}"
    case "$act" in on|off) ;; *) die "vpn-apply: action must be on or off" ;; esac
    cmd_vpn "$svc" "$act"
    cmd_up
}

cmd_vpn() {
    load_env
    local svc="${1:-}" act="${2:-}" iknow=0 a
    for a in "$@"; do case "$a" in --i-know) iknow=1 ;; -*) die "unknown option '$a' (usage: vpn [<svc> on|off] [--i-know])" ;; esac; done
    [[ "$svc" == --i-know ]] && die "usage: vpn [<svc> on|off] [--i-know]"
    [[ -z "$svc" ]] && { vpn_list; return; }
    svc_exists "$svc" || die "vpn: no such service '$svc'"
    [[ $(svc_label "$svc" mediastack.vpntoggle) == "true" ]] \
        || die "vpn: '$svc' is not toggle-enabled (no mediastack.vpntoggle label — its fragment fixes where it runs)."
    local stem target; stem=$(uvar "$svc")
    case "$act" in
        on|true)   vpn_off && die "vpn: this stack runs without a VPN (VPN=off) — to use one: ./mediastack.sh configure (its VPN question), which enables gluetun"
                   target=true ;;
        off|false)
            if is_torrent_client "$svc" && (( iknow != 1 )); then
                die "vpn: refusing to move torrent client '$svc' OUT of the VPN — that leaks its traffic on the host IP.
  If you really mean it: ./mediastack.sh vpn $svc off --i-know"
            fi
            target=false ;;
        *) die "usage: ./mediastack.sh vpn [<svc> on|off]" ;;
    esac
    # Store an override only when it differs from the shipped default; when it
    # matches, clear any stale override so `vpn` shows OVERRIDE=— (no redundant
    # .env line). Read the default from the base fragment, not the rendered
    # config — the overlay reports the effective value, not the default.
    local default how
    default=$(vpn_base_json | jq -r --arg s "$svc" '.services[$s].labels["mediastack.vpn"] // "false"')
    # its address moves with its side (svc_addr): callers get re-pointed at `up`
    [[ "$(vpn_effective "$svc" "$default")" == "$target" ]] || repoint_mark "$svc"
    if [[ "$target" == "$default" ]]; then
        env_del "${stem}_VPN"; how="matches default"
    else
        env_set "${stem}_VPN" "$target"; how="override"
    fi
    vpn_gen
    ok "vpn: $svc $act ($how) — regenerated local/vpn-overlay.yml. Apply with: ./mediastack.sh up"
}
# A VPN server's path can drop for minutes at a time while the tunnel stays
# up: the install matrix saw windows of 10-30 minutes, a few a day, on
# servers that a later 225 tries across 8 of them never caught failing
# (13 Dec 2026). One 8-second try took such a window for a dead tunnel; a
# check through the tunnel is tried VPN_TRIES times, VPN_TRY_GAP s apart.
VPN_TRIES=3 VPN_TRY_GAP=10
VPN_TRIED=0
vpn_try() { # vpn_try VAR CMD... — CMD until it succeeds, up to VPN_TRIES times; its last output in VAR, the tries used in VPN_TRIED; rc its last
    local _v=$1 _n _out="" _rc=0; shift
    for (( _n = 1; _n <= VPN_TRIES; _n++ )); do
        if _out=$("$@" 2>&1); then _rc=0; break; else _rc=$?; fi
        (( _n < VPN_TRIES )) && sleep "$VPN_TRY_GAP"
    done
    VPN_TRIED=$(( _n > VPN_TRIES ? VPN_TRIES : _n ))
    printf -v "$_v" '%s' "$_out"
    return "$_rc"
}

# A probe into gluetun that goes out (wget, nslookup) is bounded from here: wget's own --timeout does
# not cover its name lookup, and with Unbound as gluetun's DNS and the tunnel down, one 8-second probe
# waited over 4 minutes — doctor hung while the tunnel was down (found by the matrix, 22 Dec 2026)
VPN_PROBE_LIMIT=20   # seconds
gluetun_probe() { # gluetun_probe CONTAINER CMD... — docker exec into gluetun, stopped after VPN_PROBE_LIMIT seconds (rc 124); a test's sudo stand-in runs as it is
    if declare -F sudo >/dev/null; then sudo docker exec "$@"; else timeout -k 2 "$VPN_PROBE_LIMIT" sudo docker exec "$@"; fi
}
VPN_EGRESS_IP_URL=https://1.1.1.1   # addr-ok: Cloudflare answers HTTPS at its resolver's address — a connection that needs no DNS
vpn_egress_why() { # GLUETUN URL ITS-ANSWER — no egress, said with which part failed: a name looked up alone, a connection by address alone
    local gcn=$1 url=$2 ans=$3 host mtu dns=0 conn=0 what why fix
    if (( ${DOCTOR_OFFLINE:-0} )); then warn "no egress through the tunnel either ($url)$(doctor_offline_note)"; return 0; fi
    host=${url#*://}; host=${host%%/*}
    mtu=$(sudo docker exec "$gcn" cat /sys/class/net/tun0/mtu 2>/dev/null) || mtu="unreadable"
    gluetun_probe "$gcn" nslookup "$host" 127.0.0.1 >/dev/null 2>&1 && dns=1   # addr-ok: gluetun's own resolver, asked from inside its namespace
    gluetun_probe "$gcn" wget -q --spider --timeout=8 "$VPN_EGRESS_IP_URL" >/dev/null 2>&1 && conn=1
    case "$dns$conn" in
        01) what="DNS fails, a connection by address works"
            why="names do not resolve through the tunnel — gluetun's DNS (its resolvers, asked through the tunnel) is failing; the tunnel itself carries — downloads are dead (not leaking — kill-switch)"
            fix="./mediastack.sh logs gluetun; other resolvers: VPN_DNS_RESOLVERS (services/gluetun/README.md)" ;;
        10) what="DNS answers, a connection by address fails too"
            why="small packets get through (DNS), connections do not: the VPN server is failing, or the tunnel's packet size (MTU $mtu) is too big for its path — downloads are dead (not leaking — kill-switch)"
            fix="./mediastack.sh logs gluetun; another server: VPN_SERVER_* (services/gluetun/README.md); if every server does this, a smaller packet size: WIREGUARD_MTU in custom/override.yml" ;;
        00) what="DNS fails, a connection by address fails too"
            why="the tunnel carries nothing: the VPN is down or its server unreachable — downloads are dead (not leaking — kill-switch)"
            fix="./mediastack.sh logs gluetun; ./mediastack.sh leak-test" ;;
        11) what="DNS and a connection by address both work now"
            why="the tunnel came back right after: the VPN server's path dropped for a while — downloads stalled meanwhile (not leaking — kill-switch)"
            fix="nothing if it stays so (doctor again); if it keeps happening, another server: VPN_SERVER_* (services/gluetun/README.md)" ;;
    esac
    d_fail "no egress through the tunnel in $VPN_TRIES tries ($url: $(oneline "$ans"); $what; tunnel MTU $mtu)" "$why" "$fix"
}


gluetun_doctor() { # doctor: every VPN'd service joined to the live tunnel, and the tunnel's public IP
    if [[ "$(c_state "$(svc_cname gluetun)")" == running ]]; then
        local dgid dgns dbad="" dstale="" dunk="" dchecked=0
        dgid=$(c_id "$(svc_cname gluetun)"); dgns=$(c_netns "$(svc_cname gluetun)")
        for s in $(svc_managed_where mediastack.vpn true); do
            svc_enabled "$s" || continue
            [[ $(c_state "$(svc_cname "$s")") == running ]] || continue
            dchecked=1
            case $(vpn_join "$(svc_cname "$s")" "$dgid" "$dgns") in
                ok) ;;
                stale) dstale+="$s " ;;
                other) dbad+="$s " ;;
                *) dunk+="$s " ;;
            esac
        done
        if (( dchecked == 0 )); then info "no running VPN'd services to audit"
        elif [[ -z "$dbad$dstale$dunk" ]]; then ok "all VPN'd services routed through the gluetun tunnel"; fi
        [[ -z "$dbad" ]] || d_fail "VPN'd services NOT attached to gluetun: $dbad" "their traffic bypasses the VPN entirely" "./mediastack.sh up   (recreates with correct attachment), then ./mediastack.sh leak-test"   # addr-ok: a message, no address
        [[ -z "$dstale" ]] || d_fail "VPN'd services in gluetun's old namespace: $dstale" "gluetun restarted under them: they have no network at all (not a leak)" "./mediastack.sh up   (re-joins them), then ./mediastack.sh leak-test"
        [[ -z "$dunk" ]] || warn "cannot read the network namespace of: $dunk— their attachment is unverified"
    fi
    if [[ "$(c_state "$(svc_cname gluetun)")" == running ]]; then
        # egress first (what the apps need), then who the internet sees: an
        # address-lookup service failing is not the tunnel failing
        local gcn out ip; gcn=$(svc_cname gluetun)
        if ! vpn_try out gluetun_probe "$gcn" wget -q --spider --timeout=8 "$VPN_EGRESS_URL"; then
            vpn_egress_why "$gcn" "$VPN_EGRESS_URL" "${out:-no reply within 8 s}"
        else
            (( VPN_TRIED == 1 )) || warn "tunnel egress intermittent: $((VPN_TRIED - 1)) of $VPN_TRIED tries failed — the VPN server's path dropping for a while; if it keeps happening, another server: VPN_SERVER_* (services/gluetun/README.md)"
            vpn_pf_doctor
            vpn_try out gluetun_probe "$gcn" wget -qO- --timeout=8 https://am.i.mullvad.net/json || true
            ip=$(jq -r '.ip // empty' <<<"$out" 2>/dev/null || true)
            if [[ -n "$ip" ]]; then ok "tunnel egress works; public IP $ip ($(jq -r '.organization // "?"' <<<"$out"))"
            else warn "tunnel egress works; its public IP is unknown — Mullvad's checker: $(oneline "${out:-no answer}")"; fi
        fi
    fi
}

# A service on gluetun's network reaches the internet only once the tunnel's
# DNS serves and its route holds: gluetun reports healthy before that (found
# by the soak, Oct 2026: right after the VPN group restarted, recyclarr got
# "Could not resolve host", then "Connection reset", wiped its guide copy and
# failed). Ready = a name resolves and HTTPS answers through the tunnel twice
# in a row; a service not on gluetun's network needs no wait. The probe asks
# for what recyclarr (the caller) fetches, not an address-lookup service: one
# rate-limited a shared VPN exit (HTTP 429, found live Oct 2026) and would
# have held recyclarr back on a healthy tunnel.
VPN_EGRESS_WAIT=120   # seconds
VPN_EGRESS_URL=https://github.com
vpn_egress_ready() { # vpn_egress_ready SVC -> 0 when SVC may go out; else a FAIL with the last error
    local who=$1 gcn t0 good=0 out=""
    render
    [[ "$(jq -r --arg s "$who" '.services[$s].network_mode // ""' <<<"$RENDERED_JSON")" == service:gluetun ]] || return 0
    gcn=$(svc_cname gluetun); t0=$(date +%s)
    while (( $(date +%s) - t0 < VPN_EGRESS_WAIT )); do
        if out=$(gluetun_probe "$gcn" wget -q --spider --timeout=8 "$VPN_EGRESS_URL" 2>&1); then
            good=$((good + 1)); (( good >= 2 )) && return 0
        else
            good=0
        fi
        sleep 5
    done
    out=$(oneline "${out:-no answer}")
    fail "$who: the tunnel still cannot reach the internet after ${VPN_EGRESS_WAIT}s (last: ${out% }) — not started. Check: ./mediastack.sh logs gluetun"
    return 1
}

support_gluetun() { # support: the provider and servers asked for, the last leak-test verdict, whether this gluetun was proven
    local v
    local k w p; p=$(env_get VPN_PROVIDER); w="provider $p ($(env_get VPN_TYPE)"
    [[ "$(env_get VPN_TYPE)" == openvpn ]] && w+=" over $(vpnp_load "$p" && [[ -z "$(vpnp_protocols "$p")" ]] && echo "what its config file says" || env_get OPENVPN_PROTOCOL)"
    if vpnp_load "$p"; then w+=", $( [[ -n "$(vpnp_call "$p" proven)" ]] && echo "proven $(vpnp_call "$p" proven)" || echo "not tested live by mediastack")"; else w+=", no such provider folder"; fi
    w+=")"
    for k in CATEGORIES REGIONS COUNTRIES CITIES ISPS FLAGS HOSTNAMES; do v=$(env_get "VPN_SERVER_$k"); w+="; ${k,,} ${v:-any}"; done
    echo "$w; DNS $(vpn_dns_words)"
    vpn_pf_support
    v=$(state_get "$LEAK_VERDICT")
    case "$v" in 0) echo "last leak-test: passed" ;; 1) echo "last leak-test: FAILED" ;; 2) echo "last leak-test: unproven" ;; *) echo "last leak-test: none recorded" ;; esac
    echo "leak gate: $(leak_gate_closed && echo "CLOSED ($(state_get "$LEAK_GATE"))" || echo open)"
    if gluetun_proven; then echo "the running gluetun was proven before the VPN'd services started"
    else echo "the running gluetun has not been proven since it started"; fi
    return 0
}

# ---- rotate-secrets (lib/rotate.sh) ----
gluetun_secrets() { svc_enabled gluetun && printf 'GLUETUN_CONTROL_APIKEY\tvpn\n'; return 0; }
gluetun_secret_rotate() { rotate_env GLUETUN_CONTROL_APIKEY "$(gen_secret 32)" gluetun_control_key_proven; }
gluetun_control_code() { # gluetun_control_code KEY -> the HTTP code gluetun's control server answers KEY with ("" when it does not answer)
    local out
    # the key on stdin, into a request the shell writes itself (printf is its own) and busybox nc sends:
    # sudo logs a command line and ps shows one — wget would take the header as an argument
    out=$(printf '%s' "$1" | sudo docker exec -i "$(svc_cname gluetun)" sh -c \
          'printf "GET /v1/vpn/status HTTP/1.0\r\nHost: 127.0.0.1\r\nX-API-Key: %s\r\n\r\n" "$(cat)" | nc -w 5 127.0.0.1 8008' 2>/dev/null) || true   # addr-ok: gluetun's control server, from inside its namespace
    sed -n 's/^ *HTTP\/[0-9.]* \([0-9][0-9]*\).*/\1/p' <<<"$out" | sed -n 1p
}
gluetun_control_key_proven() { # gluetun_control_key_proven NEW OLD — the control server opens to NEW and refuses OLD
    local code _
    for _ in $(seq 1 30); do code=$(gluetun_control_code "$1"); [[ "$code" == 200 ]] && break; sleep 2; done
    [[ "$code" == 200 ]] || { fail "gluetun: the control server refuses the key it should take (HTTP ${code:-none})"; return 1; }   # addr-ok: a message, no address
    code=$(gluetun_control_code "$2")
    [[ "$code" == 401 ]] || { fail "gluetun: the control server does not refuse the other key (HTTP ${code:-none})"; return 1; }   # addr-ok: a message, no address
    ok "gluetun: its control server takes the key it should, refuses the other"   # addr-ok: a message, no address
}
