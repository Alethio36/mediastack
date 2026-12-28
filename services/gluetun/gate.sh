#!/usr/bin/env bash
# services/gluetun/gate.sh — the leak gate: the VPN group (every enabled
# service in gluetun's namespace) runs only once gluetun is proven.
#   * a leak-test verdict is acted on, whoever ran it (leak_verdict): a FAIL
#     stops the VPN group — gluetun stays up for inspection — and the stop is
#     remembered; an UNPROVEN only warns; ops hears each change once
#   * while the gate is closed nothing starts a member of the group (DC refuses,
#     leak_gate_refuse for raw docker calls); only `up` re-opens it, after
#     its own full leak-test passes (leak_gate_up)
# Sourced by the entrypoint; relies on lib/common.sh, lib/notify.sh and the
# entrypoint's render/inspect helpers at call time.

LEAK_GATE=leak-gate         # local/state: why and when a proven leak closed the gate; absent = open
LEAK_VERDICT=leak-verdict   # local/state: the last verdict (0 pass, 1 fail, 2 unproven) — ops hears changes only

vpn_namespace_services() { # every service in gluetun's namespace the gate holds, enabled or not (recyclarr runs without its profile enabled) — the tunnel's own parts apart
    render
    jq -r '.services | to_entries[] | select((.value.network_mode // "") == "service:gluetun" and .value.labels["mediastack.tunnel"] != "true") | .key' <<<"$RENDERED_JSON" | sort
}
# ---- the tunnel's own parts (mediastack.tunnel: Unbound) ----
# In gluetun's namespace, but part of the tunnel rather than behind it: the
# leak gate's own checks need them (its DNS checks need Unbound to answer), so
# they start with gluetun and are never held by the gate. Safe for the same
# reason gluetun is: its firewall lets nothing out but the tunnel — and the
# gate's checks are what prove that, Unbound's queries included. A recreated
# gluetun takes them with it (they hold nothing: removed, made again).
vpn_tunnel_parts() { # the enabled ones, one per line
    local s
    render
    for s in $(jq -r '.services | to_entries[] | select((.value.network_mode // "") == "service:gluetun" and .value.labels["mediastack.tunnel"] == "true") | .key' <<<"$RENDERED_JSON" | sort); do
        if svc_enabled "$s"; then echo "$s"; fi
    done
}
vpn_tunnel_ensure() { # each enabled part running, in the live gluetun's namespace, and healthy — before any leak-test asks it; 1 when one is not
    local -a parts; local s cn gid gns j
    mapfile -t parts < <(vpn_tunnel_parts)
    (( ${#parts[@]} )) || return 0
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    gid=$(c_id "$(svc_cname gluetun)"); gns=$(c_netns "$(svc_cname gluetun)")
    for s in "${parts[@]}"; do
        cn=$(svc_cname "$s")
        if [[ "$(c_state "$cn")" == running ]]; then
            j=$(vpn_join "$cn" "$gid" "$gns")
            [[ "$j" == ok ]] && continue
            info "$s: not in the live gluetun's namespace ($j) — made again there"
        fi
        DC up -d --force-recreate --no-deps "$s" >/dev/null || { fail "$s (part of the tunnel) could not be started — see compose's message above"; return 1; }   # gate-ok: a repair — not in the live tunnel, it serves nobody
        INSPECT_JSON=""
    done
    for s in "${parts[@]}"; do
        wait_verdict "$s" || { fail "$s (part of the tunnel) ${VERDICT_WHY[$s]} — the leak-test's DNS checks need it: ./mediastack.sh logs $s"; return 1; }
        # healthy is only that it answers: its own proof that it does its job (<name>_tunnel_ready, its folder)
        if declare -F "${s//-/_}_tunnel_ready" >/dev/null; then "${s//-/_}_tunnel_ready" || return 1; fi
    done
}
vpn_group() { # the VPN group: the enabled ones, one per line
    local s
    for s in $(vpn_namespace_services); do
        if svc_enabled "$s"; then echo "$s"; fi
    done
}

leak_gate_closed() { [[ -n "$(state_get "$LEAK_GATE")" ]]; }
leak_gate_reason() { state_get "$LEAK_GATE"; }   # when and why it closed ("" while open)

leak_gate_refuse() { # leak_gate_refuse WHAT — die before WHAT starts a member of the VPN group while the gate is closed
    leak_gate_closed || return 0
    die "$1: the leak gate stopped the VPN group ($(leak_gate_reason)). Find the leak: ./mediastack.sh leak-test — fix it, then: ./mediastack.sh up"
}

leak_gate_guards() { # leak_gate_guards COMPOSE-ARGS... -> 0 when DC may run them (DC's chokepoint)
    # a start (up, start, restart, run, create) of the whole stack or of a
    # group member is refused while the gate is closed; stop, ps, config... pass
    leak_gate_closed || return 0
    local verb=$1 a targets=() g t
    case $verb in up|start|restart|run|create) ;; *) return 0 ;; esac
    shift
    for a in "$@"; do
        [[ "$a" == -* ]] && continue
        targets+=("$a")
        [[ "$verb" == run ]] && break   # run SERVICE [COMMAND...]: only the service counts
    done
    (( ${#targets[@]} )) || return 1    # no service named: the whole stack, the group with it
    for g in $(vpn_namespace_services); do
        for t in "${targets[@]}"; do [[ "$t" == "$g" ]] && return 1; done
    done
    return 0
}

leak_gate_close() { # leak_gate_close WHY — stop the VPN group (gluetun stays up for inspection) and remember why
    local running=() s
    state_set "$LEAK_GATE" "$(date '+%F %T'): $1"
    edge_pages_refresh   # what someone opening a download app sees: stopped on purpose (services/traefik/pages.sh)
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    for s in $(vpn_group); do
        if [[ "$(c_state "$(svc_cname "$s")")" == running ]]; then running+=("$s"); fi
    done
    (( ${#running[@]} )) || return 0
    # gate-ok: a proven leak stops them at once — it waits for nobody
    DC stop "${running[@]}" >/dev/null \
        || die "leak gate: could not stop ${running[*]} — stop the stack by hand: ./mediastack.sh down"
    fail "leak gate: stopped the VPN group (${running[*]}) — gluetun stays up for inspection"
}

leak_verdict() { # leak_verdict RC — act on a leak-test verdict (LT_FIRST names its first problem)
    local rc=$1 prev
    prev=$(state_get "$LEAK_VERDICT")
    state_set "$LEAK_VERDICT" "$rc"
    case $rc in
        1)  leak_gate_close "$LT_FIRST"
            [[ "$prev" == 1 ]] || notify ops "VPN leak — downloads stopped" \
                "leak-test proved a problem: \`$LT_FIRST\`"$'\n'"The VPN'd services are stopped; gluetun stays up for inspection."$'\n'"Fix it, then: \`./mediastack.sh up\` (it runs the checks again first)" failure ;;
        2)  [[ "$prev" == 2 ]] || notify ops "Leak test: not everything proven" \
                "Nothing failed, but: \`$LT_FIRST\`"$'\n'"Nothing was stopped. Check: \`./mediastack.sh leak-test\`" warning ;;
        0)  if [[ -n "$prev" && "$prev" != 0 ]]; then
                if leak_gate_closed; then
                    notify ops "Leak checks pass again" "Every check proven. The VPN'd services stay stopped until: \`./mediastack.sh up\`" success
                else
                    notify ops "Leak checks pass again" "Every check proven." success
                fi
            fi ;;
    esac
}

leak_gate_up() { # up's gate: the full leak-test before the VPN group starts; a FAIL keeps it stopped and ends up
    local rc=0
    hr "Leak gate: proving gluetun before the VPN'd services start"
    leak_test_run 0 0 || rc=$?
    # opened before the verdict is told: its recovery message reads the gate
    if (( rc != 1 )) && leak_gate_closed; then state_del "$LEAK_GATE"; edge_pages_refresh; fi
    leak_verdict "$rc"
    case $rc in
        0) ok "leak gate: every check proven — starting the VPN'd services" ;;
        2) warn "leak gate: nothing failed, but not everything was proven (UNPROVEN above) — starting the VPN'd services" ;;
        *) die "leak gate: a problem is proven (FAIL above) — the VPN'd services stay stopped, gluetun stays up for inspection. Fix it, then: ./mediastack.sh up" ;;
    esac
}

# ---- proven: which gluetun the last full run vouched for ----
# A full leak-test that found no leak records gluetun's container and start
# time. Until gluetun restarts, a VPN'd service may start after the local
# checks alone; after a restart (a crash, a backup, a boot) the full run first.
LEAK_PROVEN=leak-proven   # local/state: "<container id> <started at>" of the gluetun last proven
gluetun_instance() { local cn; cn=$(svc_cname gluetun); echo "$(c_id "$cn") $(c_get "$cn" '.State.StartedAt')"; }
leak_proof_record() { INSPECT_JSON=""; state_set "$LEAK_PROVEN" "$(gluetun_instance)"; }
# ---- gluetun's DNS: up after its tunnel ----
# gluetun points its namespace's resolv.conf at its own resolver only once its DNS is up — after the
# tunnel, and after its blocklists are fetched (over 2 minutes once). Checked before that, the leak test
# found the namespace asking elsewhere and closed the gate for good: no leak, only too early, and nobody
# came to open it (found by the matrix, 22 Dec 2026: a restarted gluetun, its group held all along). So a
# young gluetun's DNS is waited for — its group held meanwhile, never started — and judged a leak only past
# GLUETUN_DNS_SETTLE: then the leak test's FAIL stands, the gate closed, as before.
GLUETUN_DNS_SETTLE=600   # seconds from gluetun's start its DNS may still be coming up
VPN_DNS_WAIT=60          # seconds a start waits for it (the 5-minute check holds the stack's lock meanwhile: test-gate keeps it short)
gluetun_dns_up() { # rc 0 when the namespace asks gluetun's own resolver
    sudo docker exec "$(svc_cname gluetun)" sh -c 'grep -q "^nameserver 127.0.0.1" /etc/resolv.conf' 2>/dev/null   # addr-ok: gluetun's own resolver
}
gluetun_age() { # -> seconds since gluetun started (a large number when unreadable: judged as settled)
    local s; s=$(date -d "$(c_get "$(svc_cname gluetun)" .State.StartedAt)" +%s 2>/dev/null) || { echo 999999; return 0; }
    echo $(( $(date +%s) - s ))
}
gluetun_dns_wait() { # gluetun_dns_wait SECONDS — rc 0: its DNS is up, or gluetun is past settling (the leak test judges); rc 1: young and not up yet
    local t0=$SECONDS
    while :; do
        gluetun_dns_up && return 0
        (( $(gluetun_age) >= GLUETUN_DNS_SETTLE )) && return 0
        (( SECONDS - t0 < $1 )) || return 1
        sleep 5
    done
}

gluetun_proven() { local p; p=$(state_get "$LEAK_PROVEN"); [[ -n "$p" && "$p" == "$(gluetun_instance)" ]]; }

# ---- gluetun recreated: its group stops first ----
# A recreated gluetun is a new namespace: members left running in the old one
# have no network until they are re-pinned, and meanwhile the arrs'
# notifications and indexers fail and back off (found live Nov 2026: radarr's
# "notifications unavailable" after a provider switch). So they stop first,
# gluetun after them, and what the host tracked from gluetun's address is
# forgotten (kept, the next full run waits the old tunnel session out).
# Compose does not recreate a stopped member whose own config is unchanged —
# it would start in the removed namespace — so one stopped while joined to a
# gluetun since removed is recreated, unstarted, onto the live one before it
# starts (vpn_rejoin_stopped).
gluetun_recreate_prepare() { # the running VPN group stopped, then gluetun; gluetun's flows forgotten
    local -a group run=(); local s gip
    mapfile -t group < <(vpn_group)
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    for s in "${group[@]}"; do
        if [[ "$(c_state "$(svc_cname "$s")")" == running ]]; then run+=("$s"); fi
    done
    if (( ${#run[@]} )); then
        info "stopping the VPN'd services while gluetun is recreated (their network goes with it): ${run[*]}"
        DC stop "${run[@]}" >/dev/null || return 1   # gate-ok: its callers asked (up, update; a moved VPN server is a repair)
    fi
    # the tunnel's parts hold nothing: removed, so the next up makes them in the new namespace
    mapfile -t run < <(vpn_tunnel_parts)
    if (( ${#run[@]} )); then DC rm -s -f "${run[@]}" >/dev/null || return 1; fi   # gate-ok: the tunnel's parts — nobody's use; asked with gluetun
    gip=$(gluetun_addr)
    DC stop gluetun >/dev/null || return 1   # gate-ok: its callers asked (up, update; a moved VPN server is a repair)
    lt_flows_forget "$gip"
}
vpn_rejoin_stopped() { # vpn_rejoin_stopped SVC... — those stopped while joined to a gluetun since removed: recreated, not started, onto the live one
    local -a stale=(); local s cn gid nm
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    gid=$(c_id "$(svc_cname gluetun)")
    [[ -n "$gid" ]] || return 0   # without a gluetun there is nothing to join (the caller's wait for it says so)
    for s in "$@"; do
        cn=$(svc_cname "$s")
        case "$(c_state "$cn")" in running|absent) continue ;; esac
        nm=$(c_netmode "$cn")
        if [[ "$nm" == container:* && "$nm" != "container:$gid" ]]; then stale+=("$s"); fi
    done
    (( ${#stale[@]} )) || return 0
    info "onto the live gluetun (stopped while it was recreated): ${stale[*]}"
    DC up --no-start --force-recreate --no-deps "${stale[@]}" >/dev/null   # gate-ok: stopped ones, made again — nothing started, nobody in them
}

vpn_start_group() { # vpn_start_group [--no-recreate] SVC... — start these VPN'd services through the gate: 0 started, 3 held by it, 1 failed
    # gluetun must be up (the caller waits for it). The gate open, the tier
    # follows gluetun: proven since its last start -> the local checks, else
    # the full run. A FAIL closes the gate (leak_verdict) and nothing starts.
    # --no-recreate: a restart (a backup's, the supervisor's) starts them as
    # they were; a pending change (a released pin, a new image) is update's.
    local rc=0 lonly=0 how=()
    if [[ "${1:-}" == --no-recreate ]]; then how=(--no-recreate); shift; fi
    if leak_gate_closed; then
        warn "leak gate closed ($(state_get "$LEAK_GATE")) — not starting: $*"
        return 3
    fi
    vpn_tunnel_ensure || return 1
    if ! gluetun_dns_wait "$VPN_DNS_WAIT"; then
        warn "gluetun's DNS is not up yet ($(gluetun_age)s since it started) — not starting: $* (the 5-minute check starts them once it is)"
        return 3
    fi
    if gluetun_proven; then lonly=1; fi
    hr "Leak gate: $( (( lonly )) && echo "local checks (gluetun proven since it started)" || echo "full checks (gluetun started since it was last proven)") before starting $*"
    leak_test_run 0 "$lonly" || rc=$?
    leak_verdict "$rc"
    (( rc != 1 )) || return 3
    vpn_rejoin_stopped "$@" || { fail "recreating $* onto the live gluetun failed — see compose's message above"; return 1; }
    DC up -d "${how[@]}" "$@" >/dev/null || { fail "starting $* failed — see compose's message above"; return 1; }   # gate-ok: starts them; a recreate here was asked by its caller (up, update)
    vpn_reattach_guard
}

# ---- the supervisor: the 5-minute check, and the boot ----
# The VPN group is off Docker's restart policy (vpn_gen: restart "no") so that
# nothing starts it before gluetun is proven — at boot, Docker starts gluetun
# and the rest, never the group. This puts back what that policy did: every
# enabled member that is not running is started, through the gate, whether it
# crashed or the host just booted. To keep one stopped: disable it, or down.
VPN_WATCH_WAIT=60   # seconds the 5-minute check waits for gluetun to recover: well inside MAINT_SHORT_WAIT (test-gate holds it there)
vpn_supervise() { # vpn_supervise [full] — local or full checks (as gluetun's state needs, or full), then any member not running
    local full=${1:-} group=() missing=() s rc=0 lonly=0
    mapfile -t group < <(vpn_group)
    (( ${#group[@]} )) || return 0
    svc_enabled gluetun || return 0
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    if [[ "$(c_state "$(svc_cname gluetun)")" != running ]]; then
        info "vpn-watch: gluetun is not running — Docker restarts it; checked again in 5 minutes"
        return 0
    fi
    # a short wait, never START_WAIT: this run holds the stack's lock, and a
    # command you start waits only MAINT_SHORT_WAIT for it — a broken gluetun
    # held it 400s of every run and refused up's fix (found live Nov 2026)
    START_WAIT=$VPN_WATCH_WAIT wait_verdict --recover gluetun \
        || { warn "vpn-watch: gluetun ${VERDICT_WHY[gluetun]} — checked again in 5 minutes"; return 0; }
    # its own parts (Unbound) before any check asks them: one that crashed, or sits in a namespace gluetun left
    vpn_tunnel_ensure || return 1
    # a VPN server given by name that now answers elsewhere: the tunnel moves (services/gluetun/provider.sh)
    local erc=0; vpn_endpoint_refresh || erc=$?
    if (( erc == 10 )); then vpn_endpoint_move; return $?; fi
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    local held; held=" $(libraries_held | paste -sd' ') "   # held for a folder gone: never started while it is (libraries_watch, just before this, lets go of those back)
    for s in "${group[@]}"; do
        [[ "$held" != *" $s "* ]] || continue
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || missing+=("$s")
    done
    if (( ${#missing[@]} )); then
        vpn_start_group --no-recreate "${missing[@]}" || rc=$?
        (( rc != 1 )) || return 1
        return 0
    fi
    # all running: their checks wait for gluetun's DNS as a start does (a check before it is up is no leak, only too early)
    if ! gluetun_dns_wait "$VPN_DNS_WAIT"; then
        info "vpn-watch: gluetun's DNS is not up yet ($(gluetun_age)s since it started) — checked again in 5 minutes"
        return 0
    fi
    if [[ "$full" != full ]] && gluetun_proven; then lonly=1; fi
    leak_test_run 0 "$lonly" || rc=$?
    local vrc=0; leak_verdict "$rc" || vrc=$?
    (( rc == 1 )) || vpn_pf_sync   # the forwarded port, kept in the download client (portfwd.sh): a new one after a reconnect
    return "$vrc"
}

cmd_vpn_watch() { # the 5-minute check (mediastack-leakcheck.timer); --full: the hourly run (mediastack-leaktest.timer)
    load_env; render   # once, here: < <(vpn_group) and every $(svc_cname) would each render again in their subshells
    local full=""; [[ "${1:-}" == --full ]] && full=full
    # a backup, an update or `up` has the stack: they start the group
    # themselves. The hourly run waits a while for its turn; the 5-minute one is next soon
    if [[ -n "$full" ]]; then
        maint_lock "the hourly leak-test" 600 || { info "vpn-watch: the stack was held for 10 minutes — the full run waits for the next hour"; return 0; }
    else
        maint_try_lock || { info "vpn-watch: an update, a backup or up has the stack — checked again in 5 minutes"; return 0; }
    fi
    [[ ! -e "$STOP_MARKER" ]] || { info "vpn-watch: a backup is mid-copy — checked again later"; return 0; }
    # its own news went to ops (leak_verdict, one message per change): a
    # failed unit would only tell it again, so only a check that could not run fails
    libraries_watch   # a data drive or library share gone: every service mounting it held stopped; back: started (lib/libraries.sh)
    health_sample || warn "vpn-watch: the apps' health sample could not be taken — tried again next run"   # every 15 minutes (lib/apphealth.sh)
    vpn_supervise "$full" || die "vpn-watch: the VPN'd services could not be started — see above"
}

# The gate's three timers, one line each: UNIT|DESCRIPTION|VERB|ONCALENDAR|RANDOM DELAY (s)
#   every 5 minutes  the local checks, and the supervisor
#   hourly           the full run, at a random minute: who the internet sees
#   daily            this host's own address (RIPEstat), at a random time —
#                    never in the same run as the tunnel's checkers
# Fixed: the safety cadence is not a setting.
GATE_TIMERS=(
    "mediastack-leakcheck|Mediastack leak check and VPN group supervisor|vpn-watch|*:0/5|"
    "mediastack-leaktest|Mediastack hourly leak-test (the full run)|vpn-watch --full|hourly|3000"
    "mediastack-hostid|Mediastack record of this host's own address|host-identity|daily|43200"
)
gate_timer_field() { # gate_timer_field UNIT N -> field N (1-based) of its GATE_TIMERS line
    local l; for l in "${GATE_TIMERS[@]}"; do [[ "${l%%|*}" == "$1" ]] && { cut -d'|' -f"$2" <<<"$l"; return; }; done
}
gate_service_render() { timer_service_render "$(gate_timer_field "$1" 2)" "$(gate_timer_field "$1" 3)"; }
gate_timer_render()   { timer_timer_render "$(gate_timer_field "$1" 2)" "$(gate_timer_field "$1" 4)" "$(gate_timer_field "$1" 5)"; }
gate_timers_ensure() { # write, enable and start the gate's timers; reloads systemd only when a file changed
    local l u svc tim changed=0
    svc=$(mktemp); tim=$(mktemp)
    for l in "${GATE_TIMERS[@]}"; do
        u=${l%%|*}
        gate_service_render "$u" > "$svc"; gate_timer_render "$u" > "$tim"
        sudo cmp -s "$svc" "$SYSTEMD_DIR/$u.service" 2>/dev/null || { sudo install -m 644 "$svc" "$SYSTEMD_DIR/$u.service"; changed=1; }
        sudo cmp -s "$tim" "$SYSTEMD_DIR/$u.timer" 2>/dev/null || { sudo install -m 644 "$tim" "$SYSTEMD_DIR/$u.timer"; changed=1; }
    done
    rm -f "$svc" "$tim"
    (( changed )) || return 0
    failure_unit_ensure
    sudo systemctl daemon-reload
    for l in "${GATE_TIMERS[@]}"; do
        u=${l%%|*}
        sudo systemctl enable --now "$u.timer" >/dev/null 2>&1 \
            || die "could not enable $u.timer — check: systemctl status $u.timer"
    done
    info "leak checks scheduled: local every 5 minutes, the full run hourly, this host's own address daily"
}
