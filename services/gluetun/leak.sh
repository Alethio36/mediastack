#!/usr/bin/env bash
# services/gluetun/leak.sh — leak-test's checks (cmd_leak_test in vpn.sh runs
# them in order) and the record of this host's own address they compare the
# tunnel against. Sourced by the entrypoint; relies on lib/common.sh and
# oneline (lib/wire.sh) at call time.
#
# Verdicts — every check ends in exactly one of:
#   PASS      proven, with what was seen
#   FAIL      a leak, or a safeguard that is not in place — proven
#   UNPROVEN  the check could not run (a third party down or rate-limited, no
#             record of the host's address): never counted as a pass, always
#             says why, with the evidence
# leak-test exits 0 (all PASS), 1 (any FAIL) or 2 (no FAIL, something
# UNPROVEN): the caller decides what an unproven check means.
#
# Privacy — no party is asked about both of your addresses:
#   host side    RIPEstat: your address, its network (ASN) and that network's
#                IPv4 blocks, kept in local/host-identity, refreshed once a day
#   tunnel side  Mullvad's checker (the exit address), Google's resolver (the
#                UDP client subnet; Akamai's nameserver the UDP address when
#                Google names none), bash.ws (which resolvers answer) — asked
#                from inside gluetun, so they only ever see the VPN's address
# The comparison is local: a tunnel address that is one of yours, or inside
# your network's blocks, is a leak. docs/privacy.md lists every flow.

LT_FAIL=0
LT_UNPROVEN=0
# shellcheck disable=SC2034  # LT_FIRST is read by gate.sh (leak_verdict)
LT_FIRST=""   # the first FAIL (else the first UNPROVEN): what a notification names
lt_reset()     { LT_FAIL=0; LT_UNPROVEN=0; LT_FIRST=""; LT_EXIT_IP=""; }
lt_pass()      { ok "$*"; }
lt_fail()      { fail "$*"; (( LT_FAIL )) || LT_FIRST="$*"; LT_FAIL=$((LT_FAIL + 1)); }
# shellcheck disable=SC2034  # LT_FIRST: read by gate.sh
lt_unproven()  { warn "UNPROVEN: $*"; (( LT_FAIL || LT_UNPROVEN )) || LT_FIRST="$*"; LT_UNPROVEN=$((LT_UNPROVEN + 1)); }
lt_exit_code() { # 1 any FAIL, 2 no FAIL but something UNPROVEN, 0 all PASS
    if (( LT_FAIL )); then echo 1; elif (( LT_UNPROVEN )); then echo 2; else echo 0; fi
}

# the host tools the traffic checks read with — `install` adds them, uninstall
# removes them only if it added them (lib/footprint.sh: fp_leakcheck)
# shellcheck disable=SC2034  # read by lib/footprint.sh and lib/lifecycle.sh
LEAK_TOOLS="conntrack tcpdump"
leak_tool() { # leak_tool NAME -> 0 when present; otherwise UNPROVEN, naming the fix
    # looked up on sudo's path, where it runs: conntrack lives in /usr/sbin,
    # off a normal user's path (found live: installed, yet "not installed")
    sudo sh -c 'command -v "$1"' _ "$1" >/dev/null 2>&1 && return 0
    lt_unproven "$2: $1 is not installed on this host — ./mediastack.sh install adds it (and uninstall removes it again)"
    return 1
}

# ------------------------------------------------------------- IPv4 math --
ip4_valid() { # ip4_valid A.B.C.D -> 0 when it is a dotted IPv4 address
    awk -F. 'NF == 4 { for (i = 1; i <= 4; i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1; exit 0 } { exit 1 }' <<<"$1"
}
ip4_cidr_inside() { # ip4_cidr_inside A.B.C.D[/n] NET/m -> 0 when the address (or the whole block) lies inside NET/m
    local addr=${1%/*} n=${1#*/} m=${2#*/}
    [[ "$1" == */* ]] || n=32
    (( n >= m )) && printf '%s\n' "$2" | ip4_in_prefixes "$addr" >/dev/null
}
ip4_in_prefixes() { # ip4_in_prefixes IP < a.b.c.d/n lines -> 0 and the first prefix holding IP; 1 when none does
    awk -v ip="$1" '
        function toint(a,  p) { split(a, p, "."); return ((p[1] * 256 + p[2]) * 256 + p[3]) * 256 + p[4] }
        BEGIN { x = toint(ip) }
        /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/ {
            split($0, c, "/"); size = 2 ^ (32 - c[2])
            if (int(x / size) == int(toint(c[1]) / size)) { print; found = 1; exit }
        }
        END { exit !found }'
}

# ------------------------------------------------- this host's own address --
HOSTID_FILE="$LOCAL_DIR/host-identity"
HOSTID_STALE_AGE=172800     # older than two days (the daily refresh failing): comparisons are UNPROVEN
HOSTID_KEEP_IPS=50          # every address the host has had, newest first: a leak on an old one still matches
RIPESTAT=https://stat.ripe.net/data
RIPESTAT_ERR=""
HOSTID_WHY=""

hostid_get() { # hostid_get KIND -> the record's values of that kind, one per line
    [[ -r "$HOSTID_FILE" ]] || return 0
    awk -v k="$1" '$1 == k { print $2 }' "$HOSTID_FILE"
}
hostid_holder() { # the name RIPEstat gives the record's network ("" when the record has none)
    [[ -r "$HOSTID_FILE" ]] || return 0
    awk '$1 == "holder" { sub(/^holder /, ""); print; exit }' "$HOSTID_FILE"
}
hostid_network() { # "AS4739 (INTERNODE-AS Internode Pty Ltd)" — the AS alone when the record names no holder
    local h; h=$(hostid_holder)
    echo "AS$(hostid_get asn)${h:+ ($h)}"
}
hostid_age() { # seconds since the record was refreshed; "" when there is none
    local u; u=$(hostid_get updated)
    [[ "$u" =~ ^[0-9]+$ ]] && echo $(( $(date +%s) - u )) || true
}

RIPESTAT_BODY=""
ripestat() { # ripestat PATH — asked from the host (IPv4): the JSON answer in RIPESTAT_BODY; non-zero with the evidence in RIPESTAT_ERR
    local out code   # (globals, not stdout: a $( ) subshell would lose the error)
    RIPESTAT_BODY=""
    # three tries: a single slow answer left an install without its record
    # (a 15 s timeout, found by the install matrix, 30 Nov 2026)
    local try
    for try in 1 2 3; do
        out=$(scurl -4 -sS -m 15 -w '\n%{http_code}' "$RIPESTAT/$1" 2>&1) && break
        RIPESTAT_ERR="RIPEstat ${1%%/*}: $(oneline "${out%$'\n'*}")"
        (( try < 3 )) || return 1
        sleep "${RIPESTAT_PAUSE:-5}"
    done
    code=${out##*$'\n'}; out=${out%$'\n'*}
    if [[ "$code" != 200 ]] || ! jq -e '.data' >/dev/null 2>&1 <<<"$out"; then
        RIPESTAT_ERR="RIPEstat ${1%%/*}: HTTP $code $(oneline "$out")"; return 1
    fi
    RIPESTAT_BODY=$out
}

hostid_ips_merged() { # hostid_ips_merged IP NOW -> the record's ip lines with IP seen NOW, newest first
    { awk '$1 == "ip"' "$HOSTID_FILE" 2>/dev/null || true; echo "ip $1 $2 $2"; } \
        | awk '{ if (!($2 in first) || $3 < first[$2]) first[$2] = $3; if ($4 > last[$2]) last[$2] = $4 }
               END { for (a in last) print "ip", a, first[a], last[a] }' \
        | sort -k4,4nr -k2,2 | sed -n "1,${HOSTID_KEEP_IPS}p"
}

hostid_refresh() { # ask RIPEstat for this host's address, network (its name too) and IPv4 blocks; rewrite the record. Non-zero with RIPESTAT_ERR
    local j ip asn own blocks holder now tmp
    ripestat "whats-my-ip/data.json" || return 1; j=$RIPESTAT_BODY
    ip=$(jq -r '.data.ip // empty' <<<"$j")
    ip4_valid "$ip" || { RIPESTAT_ERR="RIPEstat whats-my-ip: no IPv4 address in its answer ($(oneline "$j"))"; return 1; }
    ripestat "network-info/data.json?resource=$ip" || return 1; j=$RIPESTAT_BODY
    asn=$(jq -r '.data.asns[0] // empty' <<<"$j"); own=$(jq -r '.data.prefix // empty' <<<"$j")
    [[ "$asn" =~ ^[0-9]+$ ]] || { RIPESTAT_ERR="RIPEstat network-info: no network for this host's address ($(oneline "$j"))"; return 1; }
    ripestat "announced-prefixes/data.json?resource=AS$asn" || return 1; j=$RIPESTAT_BODY
    blocks=$( { jq -r '.data.prefixes[].prefix' <<<"$j"; echo "$own"; } \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$' | sort -u || true)
    [[ -n "$blocks" ]] || { RIPESTAT_ERR="RIPEstat announced-prefixes: no IPv4 block for AS$asn"; return 1; }
    # the network's name, so you can tell it is yours: only shown, never compared —
    # a failed lookup is said and the record is made without it
    holder=""
    if ripestat "as-overview/data.json?resource=AS$asn"; then
        holder=$(jq -r '.data.holder // empty' <<<"$RIPESTAT_BODY" | tr -cd '[:print:]' | cut -c1-80)
    else
        warn "your network's name not fetched — $RIPESTAT_ERR (the record is complete without it)"
    fi
    now=$(date +%s); tmp=$(mktemp)
    {
        echo "# mediastack: this host's own internet address, its network and that network's"
        echo "# IPv4 blocks — leak-test compares the tunnel against them (services/gluetun/leak.sh)."
        echo "# Private: never commit it, never paste it. Rebuilt once a day (host-identity)."
        echo "updated $now"
        echo "asn $asn"
        [[ -z "$holder" ]] || echo "holder $holder"
        hostid_ips_merged "$ip" "$now"
        sed 's/^/prefix /' <<<"$blocks"
    } >"$tmp"
    mkdir -p "$LOCAL_DIR"; repo_owned "$LOCAL_DIR"
    install -m 600 "$tmp" "$HOSTID_FILE"; rm -f "$tmp"; repo_owned "$HOSTID_FILE"
}

# The record is refreshed once a day at a random time (host-identity, its
# timer), never by leak-test: RIPEstat sees your home address, the tunnel's
# checkers the VPN's — asked in the same run, a party watching both would
# see the two questions side by side in time.
hostid_ensure() { # the record usable? -> 0; 1 with the reason in HOSTID_WHY (nothing is asked here)
    local age; age=$(hostid_age)
    if [[ -z "$age" ]]; then
        HOSTID_WHY="no record of this host's own address yet — the daily refresh makes one (now: ./mediastack.sh host-identity)"; return 1
    fi
    if (( age >= HOSTID_STALE_AGE )); then
        HOSTID_WHY="the record of this host's own address is $(( age / 3600 ))h old — the daily refresh is failing (journalctl -u mediastack-hostid; now: ./mediastack.sh host-identity)"; return 1
    fi
    return 0
}

cmd_host_identity() { # refresh the record of this host's own address (its daily timer, or by hand)
    load_env
    if hostid_refresh; then
        ok "record of this host's address refreshed (RIPEstat): your ISP's network is $(hostid_network), $(hostid_get prefix | wc -l) IPv4 blocks"
        info "leak-test fails any tunnel exit inside them — kept in local/host-identity, refreshed daily"
        return 0
    fi
    # the timer's failure is not news yet: the record serves two days, then
    # leak-test turns UNPROVEN and says so; by hand, the failure is the answer
    scheduled_run && { warn "record of this host's address not refreshed — $RIPESTAT_ERR"; return 0; }
    die "record of this host's address not refreshed — $RIPESTAT_ERR"
}

# ------------------------------------------------- who the internet sees --
lt_tunnel_ip() { # lt_tunnel_ip GLUETUN HOSTID_OK — the exit address (Mullvad's checker, inside the tunnel) against the record
    local gcn=$1 hok=$2 out ip org m
    # tried VPN_TRIES times: a VPN server's path dropping for a while is not
    # an unproven tunnel (the install matrix, 13 Dec 2026 — services/gluetun/vpn.sh)
    vpn_try out gluetun_probe "$gcn" wget -qO- --timeout=10 https://am.i.mullvad.net/json \
        || { lt_unproven "tunnel address: Mullvad's checker did not answer through the tunnel in $VPN_TRIES tries ($(oneline "${out:-no reply within 10 s}"))"; return 0; }
    (( VPN_TRIED == 1 )) || warn "tunnel address: Mullvad's checker answered on try $VPN_TRIED of $VPN_TRIES (the VPN server's path dropping for a while)"
    ip=$(jq -r '.ip // empty' <<<"$out" 2>/dev/null || true); org=$(jq -r '.organization // "?"' <<<"$out" 2>/dev/null || true)
    ip4_valid "$ip" || { lt_unproven "tunnel address: unreadable answer from Mullvad's checker ($(oneline "$out"))"; return 0; }
    LT_EXIT_IP=$ip   # Unbound, recursive, asks from here: the resolver bash.ws sees (lt_dns_resolvers)
    (( hok )) || { lt_unproven "tunnel address $ip ($org) not compared: $HOSTID_WHY"; return 0; }
    if hostid_get ip | grep -xF "$ip" >/dev/null; then
        lt_fail "tunnel address $ip is THIS HOST'S OWN address — traffic is leaving outside the VPN"
    elif m=$(hostid_get prefix | ip4_in_prefixes "$ip"); then
        lt_fail "tunnel address $ip is inside your own network's block $m — traffic is leaving outside the VPN"
    else
        lt_pass "tunnel exits at $ip ($org): not your ISP's (AS$(hostid_get asn), $(hostid_get prefix | wc -l) blocks)"
    fi
}

lt_udp_google() { # lt_udp_google GLUETUN -> the subnet Google's resolver saw the UDP query from; rc 1 with its answer when it names none
    local out net
    out=$(gluetun_probe "$1" nslookup -type=txt o-o.myaddr.l.google.com 8.8.8.8 2>&1 || true)
    net=$(grep -oE 'edns0-client-subnet [0-9.]+/[0-9]+' <<<"$out" | awk 'NR == 1 { print $2 }' || true)
    [[ -n "$net" ]] || { printf '%s' "$out"; return 1; }
    echo "$net"
}
lt_udp_akamai() { # lt_udp_akamai GLUETUN -> the address Akamai's own nameserver saw the UDP query from; rc 1 with its answer when it gives none
    local out ip
    out=$(gluetun_probe "$1" nslookup whoami.akamai.net ns1-1.akamaitech.net 2>&1 || true)
    # the answer's Address, after its Name (the first Address line is the server asked)
    ip=$(awk '/^Name:[[:space:]]*whoami\.akamai\.net/ { n = 1; next } n && /^Address:/ { print $2; exit }' <<<"$out")
    ip4_valid "$ip" || { printf '%s' "$out"; return 1; }
    echo "$ip"
}
lt_udp_identity() { # lt_udp_identity GLUETUN HOSTID_OK — where a plain UDP query leaves from: Google's resolver names its subnet,
    # Akamai's nameserver its address when Google does not (Google leaves the subnet out now and then: the test box,
    # 30 Dec 2026, one run in many — UNPROVEN on one answer alone)
    local gcn=$1 hok=$2 out net m from gwhy
    if vpn_try out lt_udp_google "$gcn"; then net=$out; from="Google's resolver"
    else
        gwhy=$(oneline "$out")
        out=$(lt_udp_akamai "$gcn") \
            || { lt_unproven "UDP exit: Google's resolver reported no client subnet in $VPN_TRIED tries ($gwhy), and Akamai's nameserver gave no address ($(oneline "$out"))"; return 0; }
        net=$out; from="Akamai's nameserver (Google's resolver named no subnet in $VPN_TRIED tries)"
    fi
    (( hok )) || { lt_unproven "UDP exit $net not compared: $HOSTID_WHY"; return 0; }
    if [[ "$net" != */* ]] && hostid_get ip | grep -xF "$net" >/dev/null; then
        lt_fail "UDP leaves from $net, THIS HOST'S OWN address ($from) — UDP (torrents' main protocol) bypasses the VPN"
    elif m=$(hostid_get prefix | ip4_in_prefixes "${net%/*}"); then
        lt_fail "UDP leaves from $net, inside your own network's block $m ($from) — UDP (torrents' main protocol) bypasses the VPN"
    else
        lt_pass "UDP exits from $net ($from): the VPN's side, not yours"
    fi
}

# --------------------------------------------------------------------- DNS --
lt_dns_config() { # lt_dns_config GLUETUN — gluetun's DNS as configured
    local gcn=$1 j env dns kind plain
    j=$(sudo docker inspect "$gcn" 2>&1) || { lt_unproven "DNS settings: cannot inspect $gcn ($(oneline "$j"))"; return 0; }
    dns=$(jq -r '.[0].HostConfig.Dns // [] | join(",")' <<<"$j")
    env=$(jq -r '.[0].Config.Env[]' <<<"$j")
    kind=$(sed -n 's/^DNS_UPSTREAM_RESOLVER_TYPE=//p' <<<"$env"); kind=${kind:-dot}   # gluetun's default
    kind=${kind,,}   # the image itself sets it as "DoT" (found live, Oct 2026)
    plain=$(sed -n 's/^DNS_UPSTREAM_PLAIN_ADDRESSES=//p' <<<"$env")
    # Docker's own resolver answers the namespace's container names; a name it
    # does not know it forwards to its upstream — the host's DNS, from the host
    # itself, unless gluetun's dns setting points that upstream back inside
    # (found live, Oct 2026: a short name left the host to the LAN router)
    if [[ "$dns" == 127.0.0.1 ]]; then lt_pass "DNS: names Docker does not know go back to gluetun, never to the host's DNS"   # addr-ok: a message, no address
    else lt_fail "DNS: gluetun's dns setting is '${dns:-unset}', not 127.0.0.1 — Docker forwards names it does not know to the host's DNS, outside the tunnel (services/gluetun/compose.yml sets it: check custom/override.yml)"; fi   # addr-ok: a message, no address
    if [[ "$kind" == plain && "$plain" == "$UNBOUND_UPSTREAM" ]] && svc_enabled unbound; then
        # the one plain upstream allowed: Unbound, on loopback in this namespace (services/unbound)
        lt_pass "DNS: gluetun asks Unbound on loopback ($plain), inside the namespace"
        lt_unbound_config
    else
        case "$kind" in
            dot|doh) lt_pass "DNS: gluetun asks its upstream resolvers encrypted ($kind)" ;;
            *) lt_fail "DNS: gluetun's upstream is '$kind' — plaintext DNS can be read and changed on the VPN's path (remove DNS_UPSTREAM_RESOLVER_TYPE from your override)" ;;
        esac
        [[ -z "$plain" ]] || lt_fail "DNS: plaintext upstreams set (DNS_UPSTREAM_PLAIN_ADDRESSES=$plain) — a private address there sends every query outside the tunnel (gluetun's wiki)"
    fi
    if sudo docker exec "$gcn" sh -c 'grep -q "^nameserver 127.0.0.1" /etc/resolv.conf' 2>/dev/null; then   # addr-ok: gluetun's own resolver, read for the leak-test
        lt_pass "DNS: the namespace asks gluetun's own resolver"
    else
        lt_fail "DNS: the namespace's resolv.conf does not point at gluetun's resolver — queries may go to the LAN"
    fi
}

host_lan_resolvers() { # this host's DNS servers on a private network — where a stray query would go
    local f=/etc/resolv.conf
    [[ -r /run/systemd/resolve/resolv.conf ]] && f=/run/systemd/resolve/resolv.conf   # systemd-resolved: its real upstreams
    awk '$1 == "nameserver" { print $2 }' "$f" 2>/dev/null \
        | grep -E '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' || true
}

lt_unbound_config() { # Unbound as it runs: listening on loopback alone, its config the generated one, and with tls every server over TLS with a name to check
    local ucn j src conf addrs
    ucn=$(svc_cname unbound)
    j=$(sudo docker inspect "$ucn" 2>&1) || { lt_unproven "DNS: cannot inspect Unbound ($(oneline "$j"))"; return 0; }
    src=$(jq -r '.[0].Mounts[]? | select(.Destination == "/etc/unbound/unbound.conf") | "\(.Source) \(.RW)"' <<<"$j")
    [[ "$src" == "$UNBOUND_CONF_FILE false" ]] \
        || { lt_fail "DNS: Unbound does not run mediastack's config read-only (its mount: ${src:-none}) — check custom/override.yml"; return 0; }
    conf=$(cat "$UNBOUND_CONF_FILE" 2>/dev/null) || { lt_unproven "DNS: Unbound's config ($UNBOUND_CONF_FILE) is unreadable"; return 0; }
    # what it runs is what the file says: it reads the file once, at start
    local run want; run=$(jq -r --arg l "$UNBOUND_CONF_LABEL" '.[0].Config.Labels[$l] // ""' <<<"$j"); want=$(unbound_conf_sum)
    [[ -n "$run" && "$run" == "$want" ]] \
        || { lt_fail "DNS: Unbound runs another config than local/unbound.conf (its label ${run:-none}, the file $want) — it reads it at start: ./mediastack.sh up recreates it"; return 0; }
    addrs=$(sed -n 's/^[[:space:]]*interface:[[:space:]]*//p' <<<"$conf" | paste -sd' ' -)
    if [[ "$addrs" == "$UNBOUND_LISTEN" ]]; then lt_pass "DNS: Unbound listens on loopback alone ($addrs)"   # addr-ok: a message
    else lt_fail "DNS: Unbound listens on '${addrs:-its default, every address}' — loopback alone, or another container could ask it"; fi
    grep -q '^[[:space:]]*forward-zone:' <<<"$conf" || return 0   # recursive: no server of anyone's in between
    if ! grep -q '^[[:space:]]*forward-tls-upstream:[[:space:]]*yes' <<<"$conf"; then
        lt_fail "DNS: Unbound forwards without TLS — the servers would read and could change every query"
    elif grep -E '^[[:space:]]*forward-addr:' <<<"$conf" | grep -v '#' >/dev/null; then
        lt_fail "DNS: Unbound forwards to a server without a name to check its certificate against — anyone on the way could answer"
    else
        lt_pass "DNS: Unbound asks its servers over TLS, each certificate checked against its name"
    fi
}

lt_dns_lan_path() { # lt_dns_lan_path GLUETUN — the namespace must route the host's LAN resolvers into the tunnel, never onto the LAN
    # Decided by the route, not by asking the resolver: something on the
    # tunnel's side answers port 53 for any private address, even one where
    # no resolver exists (found live, Oct 2026) — an answer proves nothing
    local gcn=$1 r out dev rs
    rs=$(host_lan_resolvers)
    [[ -n "$rs" ]] || { info "DNS: this host's resolvers are not on a private network — no LAN resolver to check"; return 0; }
    for r in $rs; do
        out=$(sudo docker exec "$gcn" ip route get "$r" 2>&1 || true)
        dev=$(grep -oE ' dev [^ ]+' <<<"$out" | awk 'NR == 1 { print $2 }' || true)
        case "$dev" in
            tun*|wg*) lt_pass "DNS: your LAN resolver $r is routed into the tunnel ($dev) from the namespace — never onto your LAN" ;;
            "") lt_unproven "DNS: no route read for your LAN resolver $r inside the namespace ($(oneline "$out"))" ;;
            *) lt_fail "DNS: the namespace routes your LAN resolver $r over $dev — a path for queries outside the tunnel (a FIREWALL_OUTBOUND_SUBNETS in your override?)" ;;
        esac
    done
}

lt_dns_resolvers() { # lt_dns_resolvers GLUETUN HOSTID_OK — bash.ws's extended test: ten never-seen names, every resolver that asked
    local gcn=$1 hok=$2 id i out json n bad who
    id=$(gluetun_probe "$gcn" wget -qO- --timeout=10 https://bash.ws/id 2>&1 || true)
    [[ "$id" =~ ^[0-9a-f]+$ ]] || { lt_unproven "DNS resolvers: bash.ws gave no test id ($(oneline "$id"))"; return 0; }
    # never-seen names: no cache can answer, so every resolver in the path shows
    for i in 1 2 3 4 5 6 7 8 9 10; do gluetun_probe "$gcn" nslookup "$i.$id.bash.ws" >/dev/null 2>&1 || true; done
    out=$(gluetun_probe "$gcn" wget -qO- --timeout=10 "https://bash.ws/dnsleak/test/$id?json" 2>&1 || true)
    json=$(jq -c '[.[] | select(.type == "dns")]' <<<"$out" 2>/dev/null || echo '[]')
    n=$(jq 'length' <<<"$json")
    (( n > 0 )) || { lt_unproven "DNS resolvers: bash.ws saw no resolver ($(oneline "$out"))"; return 0; }
    who=$(jq -r '[.[].asn | sub("^AS[0-9]+ *"; "")] | unique | join(", ")' <<<"$json")
    (( hok )) || { lt_unproven "DNS resolvers ($n: $who) not compared: $HOSTID_WHY"; return 0; }
    # bash.ws's own verdict line is not used: it flags any resolver outside the
    # exit's network, which encrypted DNS to a public resolver always is
    bad=$(jq -r --arg a "AS$(hostid_get asn)" '.[] | select((.asn | split(" ")[0]) == $a) | "\(.ip) (\(.asn))"' <<<"$json" | paste -sd, - || true)
    if [[ -n "$bad" ]]; then lt_fail "DNS: resolvers in your own network answered — $bad: queries leave outside the VPN"; return 0; fi
    lt_pass "DNS: $n resolver(s) answered ten never-seen names, none in your network ($who)"
    lt_dns_recursion "$json"
}
lt_dns_recursion() { # lt_dns_recursion BASHWS-JSON — Unbound recursive: every resolver bash.ws saw is the tunnel's exit itself
    svc_enabled unbound && [[ "$(env_get UNBOUND_MODE)" == recursive ]] || return 0
    [[ -n "${LT_EXIT_IP:-}" ]] || { lt_unproven "DNS: Unbound's recursion not compared — the tunnel's exit address is unknown (Mullvad's checker, above)"; return 0; }
    local net others
    net=${LT_EXIT_IP%.*}.   # its /24: a VPN server may send UDP from a neighbour of its TCP address
    others=$(jq -r --arg n "$net" '.[] | select((.ip | startswith($n)) | not) | "\(.ip) (\(.asn))"' <<<"$1" | paste -sd, - || true)
    if [[ -z "$others" ]]; then lt_pass "DNS: Unbound resolves by itself — every name asked from the tunnel's exit (${net}0/24)"
    else lt_unproven "DNS: Unbound's recursion not proven — $others answered, not the tunnel's exit: your VPN provider may answer DNS itself (UNBOUND_MODE=tls avoids it: docs/privacy.md)"; fi
}

# ------------------------------------------------- the firewall, the traffic --
lt_ns_subnet() { # lt_ns_subnet GLUETUN -> the namespace's LAN-side subnet (eth0's), e.g. 172.31.250.0/24
    sudo docker exec "$1" ip -o -4 addr show dev eth0 2>/dev/null \
        | awk '{ split($4, a, "/"); split(a[1], o, "."); m = a[2]; ip = ((o[1]*256+o[2])*256+o[3])*256+o[4]
                 size = 2 ^ (32 - m); net = int(ip / size) * size
                 printf "%d.%d.%d.%d/%d\n", int(net/16777216)%256, int(net/65536)%256, int(net/256)%256, net%256, m; exit }'
}

LT_ENDPOINTS=""      # the VPN servers gluetun's firewall lets out on the LAN side (lt_firewall fills it)
LT_TUNNEL_PORTS=""   # their protocol/port, e.g. "udp/51820" (lt_firewall fills it)
lt_firewall() { # lt_firewall GLUETUN — every way out of the namespace: the policy DROP, and each ACCEPT accounted for
    # Through the tunnel, to loopback, replies to a connection already made,
    # into the namespace's own docker subnet, or to one VPN server (a single
    # address on one port): anything else out the LAN side is a path that
    # skips the tunnel. A rule this cannot read is UNPROVEN, shown as written.
    local gcn=$1 rules sub r d unknown=() bad=()
    LT_ENDPOINTS="" LT_TUNNEL_PORTS=""
    rules=$(sudo docker exec "$gcn" iptables -S OUTPUT 2>&1) || { lt_unproven "firewall: cannot read gluetun's rules ($(oneline "$rules"))"; return 0; }
    sub=$(lt_ns_subnet "$gcn")
    [[ -n "$sub" ]] || { lt_unproven "firewall: cannot read the namespace's own subnet (eth0)"; return 0; }
    if grep -qx -- '-P OUTPUT DROP' <<<"$rules"; then lt_pass "firewall: everything leaving the namespace is dropped unless a rule lets it out"
    else lt_fail "firewall: gluetun's outbound policy is not DROP ($(grep -- '^-P OUTPUT' <<<"$rules" | sed -n 1p)) — traffic no rule names leaves anyway"; fi
    while IFS= read -r r; do
        [[ "$r" == "-A OUTPUT "* && "$r" == *" -j ACCEPT"* ]] || continue
        d=$(grep -oE -- '-d [0-9./]+' <<<"$r" | awk '{print $2}' || true)
        if [[ "$r" == *" -o lo "* || "$r" =~ \ -o\ (tun|wg)[^\ ]*\  ]]; then continue
        elif [[ "$r" == *"--ctstate RELATED,ESTABLISHED"* && "$r" != *" -o "* ]]; then continue
        elif [[ "$r" == *" -o eth"* && -n "$d" ]] && ip4_cidr_inside "$d" "$sub"; then continue
        elif [[ "$r" == *" -o eth"* && "$d" == */32 && "$r" == *"--dport "* ]]; then
            LT_ENDPOINTS+="${d%/32} "
            LT_TUNNEL_PORTS+="$(grep -oE -- '-p [a-z]+' <<<"$r" | awk '{print $2}' | sed -n 1p)/$(grep -oE -- '--dport [0-9]+' <<<"$r" | awk '{print $2}') "
        elif [[ "$r" == *" -o eth"* ]]; then bad+=("$r")
        else unknown+=("$r"); fi
    done <<<"$rules"
    if (( ${#bad[@]} )); then lt_fail "firewall: lets traffic out the LAN side, past the tunnel: $(printf '%s; ' "${bad[@]}")(a FIREWALL_OUTBOUND_SUBNETS in your override?)"
    elif (( ${#unknown[@]} )); then lt_unproven "firewall: rules this check cannot account for: $(printf '%s; ' "${unknown[@]}")"
    elif [[ -z "$LT_ENDPOINTS" ]]; then lt_unproven "firewall: no VPN server among the rules — cannot tell the tunnel's own traffic from a leak"
    else lt_pass "firewall: out the LAN side only to the VPN server (${LT_ENDPOINTS% }) and the stack's own network ($sub)"; fi
}

lt_firewall_in() { # lt_firewall_in GLUETUN — every way into the namespace: the policy DROP, and the tunnel open to the forwarded port alone (nothing, without forwarding)
    # Loopback, replies to a connection already made, and the namespace's own
    # docker subnet on its LAN side (the stack reaching the VPN'd services)
    # are expected. From the tunnel — the internet — only the port the VPN
    # forwards (portfwd.sh), TCP and UDP; anything else in from it is a FAIL.
    local gcn=$1 rules sub r port want="" kind opened="" bad=() unknown=() stray=()
    rules=$(sudo docker exec "$gcn" iptables -S INPUT 2>&1) || { lt_unproven "firewall in: cannot read gluetun's rules ($(oneline "$rules"))"; return 0; }
    sub=$(lt_ns_subnet "$gcn")
    [[ -n "$sub" ]] || { lt_unproven "firewall in: cannot read the namespace's own subnet (eth0)"; return 0; }
    kind=$(vpn_pf_kind); if [[ -n "$kind" ]]; then vpn_pf_read; want=$VPN_PF_PORT; fi
    if grep -qx -- '-P INPUT DROP' <<<"$rules"; then :
    else lt_fail "firewall in: gluetun's inbound policy is not DROP ($(grep -- '^-P INPUT' <<<"$rules" | sed -n 1p)) — anything may reach the VPN'd services"; return 0; fi
    while IFS= read -r r; do
        [[ "$r" == "-A INPUT "* && "$r" == *" -j ACCEPT"* ]] || continue
        port=$(grep -oE -- '--dport [0-9]+' <<<"$r" | awk '{print $2}' || true)
        if [[ "$r" == *" -i lo "* ]]; then continue
        elif [[ "$r" == *"--ctstate RELATED,ESTABLISHED"* || "$r" == *"--ctstate ESTABLISHED,RELATED"* ]]; then continue
        elif [[ "$r" =~ \ -i\ (tun|wg)[^\ ]*\  ]]; then
            if [[ -n "$port" && -n "$want" && "$port" == "$want" ]]; then opened="$port"
            elif [[ -n "$port" && "$kind" == native && -z "$want" ]]; then stray+=("$r")   # a port gluetun opened that its file does not name yet
            else bad+=("$r"); fi
        elif [[ "$r" == *" -i eth"* ]] && [[ "$r" =~ -d\ ([0-9./]+) ]] && ip4_cidr_inside "${BASH_REMATCH[1]}" "$sub"; then continue
        else unknown+=("$r"); fi
    done <<<"$rules"
    if (( ${#bad[@]} )); then lt_fail "firewall in: lets traffic in from the tunnel$( [[ -n "$want" ]] && echo " beyond the forwarded port $want" || echo " with no port forwarded" ): $(printf '%s; ' "${bad[@]}")(a FIREWALL_VPN_INPUT_PORTS in your override?)"
    elif (( ${#unknown[@]} )); then lt_unproven "firewall in: rules this check cannot account for: $(printf '%s; ' "${unknown[@]}")"
    elif (( ${#stray[@]} )); then lt_unproven "firewall in: the tunnel open on a port gluetun's file does not name yet ($VPN_PF_WHY): $(printf '%s; ' "${stray[@]}")"
    elif [[ -n "$kind" && -n "$want" && -z "$opened" ]]; then lt_unproven "firewall in: port $want is forwarded but not open on the tunnel — peers cannot connect in (no leak)"
    elif [[ -n "$opened" ]]; then lt_pass "firewall in: from the tunnel, only port $opened (the port the VPN forwards); the rest dropped"
    else lt_pass "firewall in: nothing comes in from the tunnel but replies (no port forwarded)"; fi
}

# A tracked connection outlives its session: after gluetun changes servers
# (it does on its own, found live Nov 2026: five times in an hour of
# restarts), the old server's entry stays tracked until its timeout runs out
# (~2 min for UDP) while the firewall already names the new one. Such an entry
# is excused only when it cannot be a leak: the tunnel's own protocol and
# port, and nothing sent to it while it is waited out. A tracked entry is
# renewed by a packet either way, so it alone cannot say who is talking (a
# boot after a Docker upgrade, 17 Nov 2026: the gate stopped on an entry it
# could not explain): the wait is watched on the host, before Docker's
# address translation, and a packet from gluetun's address to the old server
# is the FAIL. Anything off the tunnel's port — even a one-off that expires,
# which is what a leaked DNS query looks like — is a FAIL at once.
LT_FLOW_WAIT_MAX=180   # seconds: an entry tracked longer cannot be waited out
lt_flows_read() { # lt_flows_read GIP -> "proto dst dport timeout" per destination (its longest timeout)
    local out
    out=$(sudo conntrack -L -s "$1" 2>/dev/null) || true
    awk '{ d = ""; dp = "-"; for (i = 1; i <= NF; i++) { if ($i ~ /^dst=/ && d == "") d = substr($i, 5); if ($i ~ /^dport=/ && dp == "-") dp = substr($i, 7) }
           if (d == "") next
           k = $1 " " d " " dp; t = ($3 ~ /^[0-9]+$/) ? $3 + 0 : 0
           if (!(k in m) || t > m[k]) m[k] = t }
         END { for (k in m) print k, m[k] }' <<<"$out" | sort
}
gluetun_addr() { # gluetun's address on the stack network, "" when it is not running
    # the exec fails on a stopped gluetun: under pipefail that ended restore and update (found live Nov 2026)
    sudo docker exec "$(svc_cname gluetun)" ip -o -4 addr show dev eth0 2>/dev/null | awk 'NR == 1 { split($4, a, "/"); print a[1] }' || true
}
lt_flows_forget() { # lt_flows_forget GIP — gluetun was stopped on purpose, so forget what the host tracked from its address
    # all of it is from before the stop; kept, the next run would wait each
    # old tunnel session out (~2 min). Without conntrack the run waits instead.
    [[ -n "$1" ]] || return 0
    sudo sh -c 'command -v conntrack' >/dev/null 2>&1 || return 0
    sudo conntrack -D -s "$1" >/dev/null 2>&1 || true   # exit 1 = nothing was tracked
}
lt_flow_allowed() { # lt_flow_allowed DST SUBNET -> 0 when DST is a VPN server the firewall names, or in the stack's network
    local e
    for e in $LT_ENDPOINTS; do [[ "$1" == "$e" ]] && return 0; done
    ip4_cidr_inside "$1" "$2"
}

LT_WATCH_PID="" LT_WATCH_CAP="" LT_WATCH_ERR="" LT_WATCH_WHY="" LT_WATCH_OUT="" LT_WATCH_IN="" LT_WATCH_FIRST=""
lt_flows_watch() { # lt_flows_watch GIP SECONDS "proto dst dport"... — capture what passes between gluetun's address and these servers
    # gluetun's own address only shows before Docker's address translation
    # (its bridge and veth), so a line from it is gluetun sending; the same
    # packet after translation carries the host's address and is not matched.
    local gip=$1 secs=$2 f p d dp hosts="" n; shift 2
    LT_WATCH_PID="" LT_WATCH_WHY="" LT_WATCH_OUT="" LT_WATCH_IN="" LT_WATCH_FIRST=""
    sudo sh -c 'command -v "$1"' _ tcpdump >/dev/null 2>&1 || { LT_WATCH_WHY="tcpdump is not installed — ./mediastack.sh install adds it"; return 0; }
    # each server on its own tunnel's protocol: WireGuard and OpenVPN over UDP, OpenVPN over TCP
    for f in "$@"; do read -r p d dp <<<"$f"; hosts+="${hosts:+ or }($p and host $d)"; done
    LT_WATCH_CAP=$(mktemp); LT_WATCH_ERR=$(mktemp)
    # shellcheck disable=SC2024  # the capture lands in our own temp files, read by lt_flows_watched
    sudo timeout "$secs" tcpdump -lni any "host $gip and ($hosts)" >"$LT_WATCH_CAP" 2>"$LT_WATCH_ERR" & LT_WATCH_PID=$!
    for n in 1 2 3 4 5 6 7 8 9 10; do grep -q 'listening on' "$LT_WATCH_ERR" && return 0; sleep 0.5; done
    LT_WATCH_WHY="the capture did not start ($(oneline "$(cat "$LT_WATCH_ERR")"))"
    wait "$LT_WATCH_PID" 2>/dev/null || true; LT_WATCH_PID=""; rm -f "$LT_WATCH_CAP" "$LT_WATCH_ERR"
}
lt_flows_watched() { # lt_flows_watched GIP "proto dst dport"... — the capture's count each way (LT_WATCH_OUT/IN, LT_WATCH_FIRST: the first line out)
    local gip=$1 f p d dp olds=""; shift
    [[ -n "$LT_WATCH_PID" ]] || return 0
    wait "$LT_WATCH_PID" 2>/dev/null || true   # timeout ends it: exit 124
    for f in "$@"; do read -r p d dp <<<"$f"; olds+="$d "; done
    # "<time> <iface> <In|Out> IP <src>.<port> > <dst>.<port>: UDP, ..." (TCP: ": Flags [...]") — a line from the bridge and the veth alike
    read -r LT_WATCH_OUT LT_WATCH_IN < <(awk -v g="$gip" -v o=" $olds" '
        { for (i = 2; i < NF; i++) if ($i == ">") { s = $(i-1); d = $(i+1); sub(/\.[0-9]+$/, "", s); sub(/\.[0-9]+:?$/, "", d)
              if (s == g && index(o, " " d " ")) out++; else if (d == g && index(o, " " s " ")) in_++; break } }
        END { print out + 0, in_ + 0 }' "$LT_WATCH_CAP")
    LT_WATCH_FIRST=$(awk -v g="$gip" '{ for (i = 2; i < NF; i++) if ($i == ">") { s = $(i-1); sub(/\.[0-9]+$/, "", s); if (s == g) { print; exit } break } }' "$LT_WATCH_CAP")
    LT_WATCH_FIRST=$(oneline "$LT_WATCH_FIRST")
    LT_WATCH_PID=""; rm -f "$LT_WATCH_CAP" "$LT_WATCH_ERR"
}
lt_flows() { # lt_flows GLUETUN — the connections the host tracks from gluetun go only to the VPN server and the stack network
    local gcn=$1 gip sub flows now bad=() old=() newold=() kept=() proto dst dport t wait=0 left2=0 k o seen ev
    leak_tool conntrack "traffic" || return 0
    [[ -n "$LT_ENDPOINTS" ]] || { lt_unproven "traffic: no VPN server known (the firewall check could not name one)"; return 0; }
    sub=$(lt_ns_subnet "$gcn"); gip=$(sudo docker exec "$gcn" ip -o -4 addr show dev eth0 2>/dev/null | awk 'NR == 1 { split($4, a, "/"); print a[1] }')
    [[ -n "$gip" && -n "$sub" ]] || { lt_unproven "traffic: cannot read gluetun's own address"; return 0; }
    flows=$(lt_flows_read "$gip")
    [[ -n "$flows" ]] || { lt_unproven "traffic: the host tracks no connection from gluetun ($gip) — not even the tunnel's"; return 0; }
    while read -r proto dst dport t; do
        lt_flow_allowed "$dst" "$sub" && continue
        if [[ " $LT_TUNNEL_PORTS " == *" $proto/$dport "* ]]; then old+=("$proto $dst $dport"); (( t > wait )) && wait=$t
        else bad+=("$proto $dst:$dport"); fi
    done <<<"$flows"
    if (( ${#bad[@]} )); then lt_fail "traffic: gluetun's address is talking past the tunnel — ${bad[*]}"; return 0; fi
    if (( ${#old[@]} )); then
        if (( wait > LT_FLOW_WAIT_MAX )); then
            lt_unproven "traffic: $(lt_flow_names "${old[@]}") on the tunnel's own port is not the current VPN server and stays tracked ${wait}s — too long to tell an old session from a live one"
            return 0
        fi
        lt_flows_watch "$gip" $(( wait + 5 )) "${old[@]}"
        info "traffic: $(lt_flow_names "${old[@]}") is on the tunnel's own port but not the current VPN server — waiting $(( wait + 5 ))s, $( [[ -n "$LT_WATCH_PID" ]] && echo "watching what gluetun's address sends it" || echo "with no capture (${LT_WATCH_WHY}): a renewal counts as a live path")"
        sleep $(( wait + 5 ))
        lt_flows_watched "$gip" "${old[@]}"
        now=$(lt_flows_read "$gip")
        while read -r proto dst dport t; do
            [[ -n "$proto" ]] || continue
            lt_flow_allowed "$dst" "$sub" && continue
            k="$proto $dst $dport"
            if [[ " $LT_TUNNEL_PORTS " != *" $proto/$dport "* ]]; then bad+=("$proto $dst:$dport")
            else
                seen=0; for o in "${old[@]}"; do [[ "$o" == "$k" ]] && seen=1; done
                if (( seen )); then kept+=("$k"); left2=$(( t > left2 ? t : left2 )); else newold+=("$k"); fi
            fi
        done <<<"$now"
        ev="${wait}s left before the wait, $( (( ${#kept[@]} )) && echo "${left2}s after" || echo "gone after")"
        [[ -n "$LT_WATCH_OUT" ]] && ev+="; captured: $LT_WATCH_OUT out from gluetun's address, $LT_WATCH_IN in to it"
        if (( ${#bad[@]} )); then lt_fail "traffic: gluetun's address is talking past the tunnel — ${bad[*]}"; return 0; fi
        if [[ -n "$LT_WATCH_OUT" ]] && (( LT_WATCH_OUT > 0 )); then
            lt_fail "traffic: gluetun's address sent to $(lt_flow_names "${old[@]}") past the current VPN server while it was waited out ($ev): $LT_WATCH_FIRST"; return 0
        fi
        if (( ${#kept[@]} )) && [[ -z "$LT_WATCH_OUT" ]]; then
            lt_fail "traffic: gluetun's address still talks to $(lt_flow_names "${kept[@]}") past the current VPN server — refreshed, not an old session ($ev; no capture: ${LT_WATCH_WHY})"; return 0
        fi
        if (( ${#newold[@]} )); then lt_unproven "traffic: gluetun changed servers again while this waited ($(lt_flow_names "${newold[@]}")) — run leak-test again"; return 0; fi
        if (( ${#kept[@]} )); then
            lt_pass "traffic: every connection the host tracks from gluetun goes to the VPN server or the stack's own network ($(wc -l <<<"$flows") seen); the old session to $(lt_flow_names "${kept[@]}") stays tracked, but gluetun's address sent it nothing while it was waited out — $( (( LT_WATCH_IN > 0 )) && echo "renewed from its side" || echo "no packet either way") ($ev)"
            return 0
        fi
        lt_pass "traffic: every connection the host tracks from gluetun goes to the VPN server or the stack's own network ($(wc -l <<<"$flows") seen); the old session to $(lt_flow_names "${old[@]}") ended (gluetun changed servers; $ev)"
        return 0
    fi
    lt_pass "traffic: every connection the host tracks from gluetun goes to the VPN server or the stack's own network ($(wc -l <<<"$flows") seen)"
}
lt_flow_names() { # lt_flow_names "proto dst dport"... -> "udp 1.2.3.4:51820, ..."
    local f p d dp out=()
    for f in "$@"; do read -r p d dp <<<"$f"; out+=("$p $d:$dp"); done
    local IFS=,; echo "${out[*]}" | sed 's/,/, /g'
}

lt_dns_host_path() { # lt_dns_host_path GLUETUN — a name nobody knows, looked up inside the namespace, must never leave the host as a query
    # The path found live (Oct 2026): gluetun hands a short name to Docker's
    # resolver, which asks the host's own DNS, from the host — outside the
    # tunnel, where no firewall in the namespace can see it. Watched from the
    # host, which is the only place it shows.
    local gcn=$1 name cap err pid n
    leak_tool tcpdump "DNS outside the tunnel" || return 0
    name="leaktest$RANDOM$RANDOM"; cap=$(mktemp); err=$(mktemp)
    # shellcheck disable=SC2024  # the capture lands in our own temp files, read below
    sudo timeout 10 tcpdump -lni any 'port 53' >"$cap" 2>"$err" & pid=$!
    for n in 1 2 3 4 5 6 7 8 9 10; do grep -q 'listening on' "$err" && break; sleep 0.5; done
    if ! grep -q 'listening on' "$err"; then
        lt_unproven "DNS outside the tunnel: the capture did not start ($(oneline "$(cat "$err")"))"
        wait "$pid" 2>/dev/null || true; rm -f "$cap" "$err"; return 0
    fi
    gluetun_probe "$gcn" nslookup "$name" >/dev/null 2>&1 || true
    gluetun_probe "$gcn" nslookup "$name.example.com" >/dev/null 2>&1 || true
    wait "$pid" 2>/dev/null || true
    n=$(grep -c -- "$name" "$cap" || true)
    if (( n > 0 )); then lt_fail "DNS outside the tunnel: a lookup inside the namespace left the host as a query ($(oneline "$(grep -- "$name" "$cap" | sed -n 1p)"))"
    else lt_pass "DNS outside the tunnel: names nobody knows, looked up inside the namespace, never left the host"; fi
    rm -f "$cap" "$err"
}

# ------------------------------------------------------------------ the rest --
lt_control_server() { # lt_control_server GLUETUN — gluetun's control API: refused from the stack network, a password inside
    local gcn=$1 img r code out
    # the probe: gluetun's own image (the one running, by its ID: nothing pulled), its
    # wget, on the stack network; busybox wget has one exit code, so its words say which
    img=$(sudo docker inspect -f '{{.Image}}' "$gcn" 2>/dev/null) || img=""
    if [[ -z "$img" ]]; then lt_unproven "control server: gluetun's image is unreadable — no probe from the stack network"
    else
        r=$(sudo docker run --rm --network "${NET_PREFIX}backend" --label mediastack.probe=leak-test --entrypoint wget "$img" \
            -S -O /dev/null -T 5 http://gluetun:8008/v1/vpn/status 2>&1 || true)   # addr-ok: gluetun's control server, probed from the stack network
        code=$(sed -n 's/^ *HTTP\/[0-9.]* \([0-9][0-9]*\).*/\1/p' <<<"$r" | sed -n 1p)
        if [[ -n "$code" ]]; then lt_fail "control server: answers the whole stack network (HTTP $code) — any container can reach the VPN's controls (HTTP_CONTROL_SERVER_ADDRESS must be 127.0.0.1:8008)"   # addr-ok: a message, no address
        elif grep -qi 'refused' <<<"$r"; then lt_pass "control server: refused from the stack network (bound to gluetun's own localhost)"   # addr-ok: a message, no address
        else lt_unproven "control server: the probe from the stack network ended unclear ($(oneline "$r"))"; fi
    fi
    out=$(gluetun_probe "$gcn" wget -qS -O /dev/null --timeout=5 http://127.0.0.1:8008/v1/vpn/status 2>&1 || true)   # addr-ok: gluetun's control server, probed from inside its namespace
    if grep -q ' 401' <<<"$out"; then lt_pass "control server: asks for credentials from inside the namespace (401)"
    elif grep -q ' 200' <<<"$out"; then lt_fail "control server: answers WITHOUT credentials from inside the namespace (HTTP 200) — gluetun's auth default changed"
    else lt_unproven "control server: no readable answer from inside the namespace ($(oneline "$out"))"; fi
}

lt_ipv6() { # lt_ipv6 GLUETUN [LOCAL] — the namespace has no IPv6 at all; where the host has IPv6, none of it gets out either (not tried with LOCAL=1: it asks Google)
    local gcn=$1 off addrs
    # its sysctls (services/gluetun/compose.yml): all, default and the tunnel's
    # own, which is made after the container starts and takes default's
    off=$(sudo docker exec "$gcn" sh -c 'for i in all default tun0; do printf "%s=%s " "$i" "$(cat /proc/sys/net/ipv6/conf/$i/disable_ipv6 2>/dev/null || echo none)"; done' 2>&1) \
        || { lt_unproven "IPv6: cannot read the namespace's settings ($(oneline "$off"))"; return 0; }
    off=${off% }
    if [[ "$off" == "all=1 default=1 tun0=1" ]]; then lt_pass "IPv6: off in the tunnel's namespace ($off)"
    elif [[ "$off" == "all=1 default=1 tun0=none" ]]; then
        # no tunnel interface (gluetun reconnecting): the interface check above fails it; the new one takes default's
        lt_unproven "IPv6: off for all and default, the tunnel's interface not there to read ($off)"
    else lt_fail "IPv6: not off in the tunnel's namespace ($off) — an app there can reach the internet around the tunnel over IPv6 (services/gluetun/compose.yml, sysctls: check custom/override.yml)"; fi
    addrs=$(sudo docker exec "$gcn" cat /proc/net/if_inet6 2>/dev/null || true)
    if [[ -n "$addrs" ]]; then lt_fail "IPv6: the namespace has IPv6 addresses ($(awk '{ printf "%s ", $6 }' <<<"$addrs"| sed 's/ $//')) — it should have none"
    else lt_pass "IPv6: no IPv6 address in the namespace"; fi
    [[ "${2:-0}" != 1 ]] || return 0
    if ! ip -6 route show default 2>/dev/null | grep . >/dev/null; then
        info "IPv6: this host has no IPv6 route — no IPv6 to leak out of it (egress not tried)"; return 0
    fi
    # ipv6.google.com has only an IPv6 address: reaching it from the namespace means IPv6 gets out
    if gluetun_probe "$gcn" wget -q -T 8 -O /dev/null https://ipv6.google.com >/dev/null 2>&1; then
        lt_fail "IPv6 egress SUCCEEDED inside the tunnel's namespace — IPv6 leaks past the VPN"
    else
        lt_pass "IPv6: the host has it, the tunnel's namespace has none"
    fi
}
