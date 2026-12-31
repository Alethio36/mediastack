#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-leak.sh — leak-test's checks (services/gluetun/leak.sh):
#   * the IPv4 math: a valid address, an address inside a block or not
#   * the record of the host's own address: every address it has had, newest
#     first; refreshed from RIPEstat when a day old; too old = UNPROVEN, never
#     a pass
#   * verdicts: 0 all PASS, 1 any FAIL, 2 nothing failed but something UNPROVEN
#   * each check's three outcomes: the tunnel address (Mullvad's checker, tried
#     3 times: answered on a later try is a pass with a warning), the
#     UDP client subnet (Google's resolver), the resolvers (bash.ws), the DNS
#     settings (gluetun's dns, encrypted upstream — the image's own "DoT" — no
#     plaintext one), the LAN resolvers routed into the tunnel, the control
#     server (refused from the network, 401 inside)
#   * traffic: an entry to a VPN server the firewall no longer names is excused
#     only on the tunnel's own port and only once it expires (gluetun changed
#     servers); refreshed, or on any other port, it is a FAIL
#   * attachment: a VPN'd service in gluetun's current namespace (not just
#     joined to its container ID — a restart keeps the ID, not the namespace)
#   * migrations 36 -> 37: VPN_DNS_ADDRESS retired (a value is named), the
#     resolvers' setting added; 58 -> 59: the install keeps its resolver
#     (empty: Cloudflare), tidied
#   * IPv6: off in the namespace (all, default, the tunnel's interface), no
#     address there, egress tried only where the host has IPv6 and never
#     with --local
#   * the resolvers: gluetun's names only (resolvers.tsv), tidy, the
#     filtering ones named; up refuses an unknown or untidy list
# Sources the real entrypoint (minus its last line, main "$@"); docker, curl
# and the clock are stubs — no network.
#
#   scripts/test-leak.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status


# ---- IPv4 math ----
ip4_valid 203.0.113.9 || fail_ "a dotted address is valid"; pass
for bad in "" 203.0.113 203.0.113.256 2400:cb00::1 "a.b.c.d"; do
    ip4_valid "$bad" && fail_ "'$bad' is not an IPv4 address"; pass
done
m=$(printf '10.0.0.0/8\n198.51.100.0/22\n' | ip4_in_prefixes 198.51.103.200) || fail_ "inside a /22"; pass
[[ "$m" == 198.51.100.0/22 ]] || fail_ "names the block it is in ($m)"; pass
printf '198.51.100.0/22\n' | ip4_in_prefixes 198.51.104.1 >/dev/null && fail_ "just past the /22: outside"; pass
printf '0.0.0.0/0\n' | ip4_in_prefixes 255.255.255.255 >/dev/null || fail_ "a /0 holds everything"; pass
printf '203.0.113.9/32\n' | ip4_in_prefixes 203.0.113.9 >/dev/null || fail_ "a /32 holds its one address"; pass
printf '2001:db8::/32\nnot-a-prefix\n' | ip4_in_prefixes 203.0.113.9 >/dev/null && fail_ "IPv6 and junk lines never match"; pass

# ---- the host record ----
LOCAL_DIR="$T/local"; HOSTID_FILE="$LOCAL_DIR/host-identity"
NOW=1000000
date() { [[ "${1:-}" == +%s ]] && echo "$NOW" || command date "$@"; }
RIPE_IP=198.51.100.7 RIPE_ASN=64500 RIPE_FAIL=""
scurl() { # curl -4 -sS -m 15 -w ... URL: RIPEstat's three answers, then the HTTP code
    local url=${*: -1}
    echo "$url" >> "$T/curl"   # who was asked, and how often
    [[ -n "$RIPE_FAIL" ]] && { printf 'curl: (6) Could not resolve host: stat.ripe.net\n000'; return 6; }
    # RIPE_SLOW=N: the first N asks time out, as one did on an install (30 Nov 2026)
    # (counted in a file: each ask runs in a subshell)
    local slow; slow=$(cat "$T/slow" 2>/dev/null || echo 0)
    if (( slow > 0 )); then echo $((slow - 1)) > "$T/slow"; printf 'curl: (28) Operation timed out after 15000 milliseconds\n000'; return 28; fi
    case "$url" in
        */whats-my-ip/*)         printf '{"data":{"ip":"%s"}}\n200' "$RIPE_IP" ;;
        */network-info/*)        printf '{"data":{"asns":["%s"],"prefix":"198.51.100.0/24"}}\n200' "$RIPE_ASN" ;;
        */announced-prefixes/*)  printf '{"data":{"prefixes":[{"prefix":"198.51.100.0/22"},{"prefix":"2001:db8::/32"}]}}\n200' ;;
        */as-overview/*)         if [[ -n "${RIPE_NONAME:-}" ]]; then printf 'busy\n500'; else printf '{"data":{"holder":"EXAMPLE-AS Example\\u0007 Net"}}\n200'; fi ;;
    esac
}
grep -q . <<<"$(hostid_get asn)" && fail_ "no record yet: nothing to read"; pass
[[ -z "$(hostid_age)" ]] || fail_ "no record: no age"; pass
# judging the record never asks RIPEstat: the daily refresh does (host-identity),
# never in the same run as the tunnel's checkers
curl_calls() { if [[ -s "$T/curl" ]]; then grep -c . "$T/curl"; else echo 0; fi; }
load_env() { :; }
hostid_ensure && fail_ "no record: not usable"; pass
[[ "$HOSTID_WHY" == *"no record"*"./mediastack.sh host-identity"* ]] || fail_ "names the way to make one ($HOSTID_WHY)"; pass
(( $(curl_calls) == 0 )) || fail_ "and asked nobody"; pass
scheduled_run() { return 1; }
cmd_host_identity > "$T/out" 2>&1 || fail_ "host-identity: refreshed — $(cat "$T/out")"; pass
[[ "$(hostid_get asn)" == 64500 ]] || fail_ "the network is recorded"; pass
# one slow answer is asked again, not a missing record; three are an honest failure
RIPESTAT_PAUSE=0
echo 2 > "$T/slow"; hostid_refresh || fail_ "two timeouts, then an answer: the record is made ($RIPESTAT_ERR)"; pass
echo 3 > "$T/slow"; ! hostid_refresh && [[ "$RIPESTAT_ERR" == *"timed out"* ]] || fail_ "three timeouts: no record, the evidence kept ($RIPESTAT_ERR)"; pass
rm -f "$T/slow"
[[ "$(hostid_get prefix | sort | paste -sd' ')" == "198.51.100.0/22 198.51.100.0/24" ]] || fail_ "IPv4 blocks only, the host's own included ($(hostid_get prefix | paste -sd' '))"; pass
[[ "$(stat -c %a "$HOSTID_FILE")" == 600 ]] || fail_ "the record is private (600)"; pass
[[ "$(hostid_holder)" == "EXAMPLE-AS Example Net" ]] || fail_ "the network's name is recorded, unprintables dropped ($(hostid_holder))"; pass
grep -q "your ISP's network is AS64500 (EXAMPLE-AS Example Net), 2 IPv4 blocks" "$T/out" && grep -q 'leak-test fails any tunnel exit inside them' "$T/out" \
    || fail_ "host-identity names the network, not just a count — $(cat "$T/out")"; pass
RIPE_NONAME=1; cmd_host_identity > "$T/out" 2>&1 || fail_ "no name: still refreshed"
[[ -z "$(hostid_holder)" && "$(hostid_get asn)" == 64500 ]] && grep -q "your network's name not fetched — RIPEstat as-overview: HTTP 500" "$T/out" \
    && grep -q "your ISP's network is AS64500, 2 IPv4 blocks" "$T/out" || fail_ "a failed name lookup is said; the record is made without it — $(cat "$T/out")"; pass
RIPE_NONAME=""
: > "$T/curl"; NOW=$((NOW + 86400 + 3600))
hostid_ensure || fail_ "a day and an hour old: still usable"; pass
(( $(curl_calls) == 0 )) || fail_ "and not refreshed by being judged"; pass
RIPE_IP=198.51.101.9; cmd_host_identity > /dev/null 2>&1
[[ "$(hostid_get ip | paste -sd' ')" == "198.51.101.9 198.51.100.7" ]] || fail_ "a new address joins, newest first, the old one kept ($(hostid_get ip | paste -sd' '))"; pass
RIPE_FAIL=1
(cmd_host_identity) > "$T/out" 2>&1 && fail_ "by hand, a failed refresh: an error"; pass
grep -qE "not refreshed — RIPEstat whats-my-ip: curl: \(6\) Could not resolve host: stat.ripe.net ?$" "$T/out" || fail_ "says why, with the evidence — $(cat "$T/out")"; pass
scheduled_run() { return 0; }
(cmd_host_identity) > "$T/out" 2>&1 || fail_ "its timer: a failed refresh is not a failed unit (the record serves two days; leak-test says when it no longer does)"; pass
grep -q "not refreshed" "$T/out" || fail_ "but the journal says so"; pass
NOW=$((NOW + HOSTID_STALE_AGE))
hostid_ensure && fail_ "two days without a refresh: unusable"; pass
[[ "$HOSTID_WHY" == *"h old — the daily refresh is failing"*"host-identity"* ]] || fail_ "the reason names its age and the fix ($HOSTID_WHY)"; pass
RIPE_FAIL=""; cmd_host_identity > /dev/null 2>&1; hostid_ensure || fail_ "refreshed again: usable"; pass
unset -f scheduled_run

# ---- verdicts ----
lt_reset; [[ $(lt_exit_code) == 0 ]] || fail_ "nothing found: 0"; pass
lt_unproven x > /dev/null; [[ $(lt_exit_code) == 2 ]] || fail_ "an unproven check: 2, never 0"; pass
lt_fail x > /dev/null; [[ $(lt_exit_code) == 1 ]] || fail_ "a failure outranks it: 1"; pass

# ---- the tunnel address ----
EXEC_OUT="" EXEC_RC=0
sudo() { [[ "$2" == exec ]] || return 1; echo "$EXEC_OUT"; return "$EXEC_RC"; }
tun() { EXEC_OUT=$1; EXEC_RC=${2:-0}; lt_reset; lt_tunnel_ip mediastack-gluetun "${HOK:-1}" > "$T/out" 2>&1; }
tun '{"ip":"203.0.113.9","organization":"Example VPN"}'
[[ $(lt_exit_code) == 0 ]] && grep -q "OK tunnel exits at 203.0.113.9 (Example VPN)" "$T/out" || fail_ "a VPN address: PASS — $(cat "$T/out")"; pass
tun '{"ip":"198.51.100.7"}'
[[ $(lt_exit_code) == 1 ]] && grep -q "THIS HOST'S OWN address" "$T/out" || fail_ "an old address of the host's: FAIL — $(cat "$T/out")"; pass
tun '{"ip":"198.51.103.1"}'
[[ $(lt_exit_code) == 1 ]] && grep -q "inside your own network's block 198.51.100.0/22" "$T/out" || fail_ "an address of the host's network: FAIL — $(cat "$T/out")"; pass
sleep() { :; }   # vpn_try's gap between tries
tun 'wget: server returned error: HTTP/1.1 429 Too Many Requests' 1
[[ $(lt_exit_code) == 2 ]] && grep -q "UNPROVEN: tunnel address: Mullvad's checker did not answer through the tunnel in 3 tries.*429" "$T/out" \
    || fail_ "a rate limit, every try: UNPROVEN with the evidence — $(cat "$T/out")"; pass
# a drop for a while: answered on a later try — proven, with a warning (the matrix, 13 Dec 2026)
echo 0 > "$T/tun_n"   # a file: vpn_try runs each try in a subshell
sudo() { [[ "$2" == exec ]] || return 1; local n; n=$(( $(cat "$T/tun_n") + 1 )); echo "$n" > "$T/tun_n"; (( n >= 2 )) && { echo '{"ip":"203.0.113.9","organization":"Example VPN"}'; return 0; }; echo "no reply"; return 1; }
lt_reset; lt_tunnel_ip mediastack-gluetun 1 > "$T/out" 2>&1
[[ $(lt_exit_code) == 0 ]] && grep -q "OK tunnel exits at 203.0.113.9" "$T/out" && grep -q "answered on try 2 of 3" "$T/out" \
    || fail_ "answered on the second try: PASS, the drop said — $(cat "$T/out")"; pass
sudo() { [[ "$2" == exec ]] || return 1; echo "$EXEC_OUT"; return "$EXEC_RC"; }
unset -f sleep
HOK=0 tun '{"ip":"203.0.113.9"}'
[[ $(lt_exit_code) == 2 ]] || fail_ "no usable host record: UNPROVEN, not a pass"; pass

# ---- UDP ----
# Google's resolver names the subnet; Akamai's nameserver the address, asked only when Google names none
# (the test box, 30 Dec 2026: Google left the subnet out once — UNPROVEN on one answer alone)
AKAMAI_OUT=""
sudo() { [[ "$2" == exec ]] || return 1; echo "$*" >> "$T/udp_asked"
    case "$*" in *akamai*) echo "$AKAMAI_OUT" ;; *) echo "$EXEC_OUT" ;; esac; }
sleep() { :; }   # vpn_try's gap between tries
udp() { EXEC_OUT=$1; AKAMAI_OUT=${2:-}; rm -f "$T/udp_asked"; lt_reset; lt_udp_identity mediastack-gluetun 1 > "$T/out" 2>&1; }
AK_OK=$'Server:\t\tns1-1.akamaitech.net\nAddress:\t193.108.88.1:53\n\nNon-authoritative answer:\nName:\twhoami.akamai.net\nAddress: 203.0.113.77\n'
udp $'o-o.myaddr.l.google.com\ttext = "172.253.11.26"\no-o.myaddr.l.google.com\ttext = "edns0-client-subnet 203.0.113.0/24"'
[[ $(lt_exit_code) == 0 ]] && grep -q "OK UDP exits from 203.0.113.0/24 (Google's resolver)" "$T/out" && ! grep -q akamai "$T/udp_asked" \
    || fail_ "the VPN's subnet: PASS, Akamai never asked — $(cat "$T/out")"; pass
udp 'o-o.myaddr.l.google.com text = "edns0-client-subnet 198.51.101.0/24"'
[[ $(lt_exit_code) == 1 ]] || fail_ "the host network's subnet: FAIL"; pass
udp 'o-o.myaddr.l.google.com text = "172.253.11.26"' "$AK_OK"
[[ $(lt_exit_code) == 0 ]] && grep -q "OK UDP exits from 203.0.113.77 (Akamai's nameserver (Google's resolver named no subnet in 3 tries))" "$T/out" \
    && [[ "$(grep -c myaddr "$T/udp_asked")" == 3 ]] || fail_ "no subnet from Google in 3 tries: Akamai's address judged, PASS — $(cat "$T/out")"; pass
udp 'o-o.myaddr.l.google.com text = "172.253.11.26"' "${AK_OK/203.0.113.77/198.51.100.7}"
[[ $(lt_exit_code) == 1 ]] && grep -q "THIS HOST'S OWN address (Akamai's nameserver" "$T/out" || fail_ "Akamai names the host's own address: FAIL — $(cat "$T/out")"; pass
udp 'o-o.myaddr.l.google.com text = "172.253.11.26"' "${AK_OK/203.0.113.77/198.51.103.9}"
[[ $(lt_exit_code) == 1 ]] && grep -q "inside your own network's block 198.51.100.0/22 (Akamai's nameserver" "$T/out" || fail_ "Akamai names an address of the host's network: FAIL — $(cat "$T/out")"; pass
udp 'o-o.myaddr.l.google.com text = "172.253.11.26"' $'Server:\t\tns1-1.akamaitech.net\nAddress:\t193.108.88.1:53\n\n** server can\'t find whoami.akamai.net: REFUSED'
[[ $(lt_exit_code) == 2 ]] && grep -q "UNPROVEN: UDP exit: Google's resolver reported no client subnet in 3 tries (.*172.253.11.26.*), and Akamai's nameserver gave no address (.*REFUSED" "$T/out" \
    || fail_ "neither names one: UNPROVEN with both answers (the server's own Address line is never taken) — $(cat "$T/out")"; pass
# the subnet on a later try: Google's, no Akamai
echo 0 > "$T/g_n"
sudo() { [[ "$2" == exec ]] || return 1; echo "$*" >> "$T/udp_asked"; local n; n=$(( $(cat "$T/g_n") + 1 )); echo "$n" > "$T/g_n"
    (( n >= 2 )) && { echo 'o-o.myaddr.l.google.com text = "edns0-client-subnet 203.0.113.0/24"'; return 0; }; echo 'text = "172.253.11.26"'; }
rm -f "$T/udp_asked"; lt_reset; lt_udp_identity mediastack-gluetun 1 > "$T/out" 2>&1
[[ $(lt_exit_code) == 0 ]] && grep -q "(Google's resolver)" "$T/out" && ! grep -q akamai "$T/udp_asked" || fail_ "the subnet on the second try: PASS — $(cat "$T/out")"; pass
unset -f sleep
sudo() { [[ "$2" == exec ]] || return 1; echo "$EXEC_OUT"; return "$EXEC_RC"; }

# ---- resolvers (bash.ws) ----
BWS_ID=c11558d8cf7d7d5f BWS_JSON=""
sudo() { # docker exec gluetun wget|nslookup ...
    case "$*" in
        *bash.ws/id*) echo "$BWS_ID" ;;
        *dnsleak/test*) echo "$BWS_JSON" ;;
        *nslookup*) : ;;
    esac
}
bws() { BWS_JSON=$1; lt_reset; lt_dns_resolvers mediastack-gluetun 1 > "$T/out" 2>&1; }
bws '[{"ip":"198.51.100.52","asn":"AS25369 Hydra","type":"ip"},{"ip":"172.68.178.76","asn":"AS13335 CloudFlare Inc","type":"dns"},{"ip":"DNS may be leaking.","asn":"","type":"conclusion"}]'
[[ $(lt_exit_code) == 0 ]] && grep -q "1 resolver(s) answered ten never-seen names, none in your network (CloudFlare Inc)" "$T/out" \
    || fail_ "a public resolver: PASS (bash.ws's own verdict line ignored) — $(cat "$T/out")"; pass
bws '[{"ip":"198.51.100.53","asn":"AS64500 Example ISP","type":"dns"},{"ip":"172.68.178.76","asn":"AS13335 CloudFlare Inc","type":"dns"}]'
[[ $(lt_exit_code) == 1 ]] && grep -q "198.51.100.53 (AS64500 Example ISP)" "$T/out" || fail_ "your ISP's resolver: FAIL, named — $(cat "$T/out")"; pass
bws '[]'; [[ $(lt_exit_code) == 2 ]] || fail_ "no resolver seen: UNPROVEN"; pass
BWS_ID="wget: bad address 'bash.ws'"; bws '[]'
[[ $(lt_exit_code) == 2 ]] && grep -q "bash.ws gave no test id (wget: bad address" "$T/out" || fail_ "bash.ws down: UNPROVEN with the evidence"; pass

# ---- DNS settings ----
INSPECT='[{"HostConfig":{"Dns":["127.0.0.1"]},"Config":{"Env":["VPN_TYPE=wireguard"]}}]' RESOLV_OK=0
sudo() {
    case "$2" in
        inspect) echo "$INSPECT" ;;
        exec) return "$RESOLV_OK" ;;
    esac
}
dnscfg() { lt_reset; lt_dns_config mediastack-gluetun > "$T/out" 2>&1; }
dnscfg; [[ $(lt_exit_code) == 0 ]] || fail_ "dns 127.0.0.1, encrypted by default, no plaintext: PASS — $(cat "$T/out")"; pass
INSPECT='[{"HostConfig":{"Dns":["127.0.0.1"]},"Config":{"Env":["DNS_UPSTREAM_RESOLVER_TYPE=DoT","DNS_UPSTREAM_PLAIN_ADDRESSES="]}}]'; dnscfg
[[ $(lt_exit_code) == 0 ]] || fail_ "the image's own DNS_UPSTREAM_RESOLVER_TYPE=DoT (capitals, empty plain list): PASS — $(cat "$T/out")"; pass
INSPECT='[{"HostConfig":{"Dns":null},"Config":{"Env":[]}}]'; dnscfg
[[ $(lt_exit_code) == 1 ]] && grep -q "dns setting is 'unset'" "$T/out" || fail_ "no dns setting: FAIL (Docker forwards to the host)"; pass
INSPECT='[{"HostConfig":{"Dns":["127.0.0.1"]},"Config":{"Env":["DNS_UPSTREAM_RESOLVER_TYPE=plain","DNS_UPSTREAM_PLAIN_ADDRESSES=192.168.1.1:53"]}}]'; dnscfg
[[ $LT_FAIL == 2 ]] || fail_ "plaintext type and a plaintext upstream: two FAILs ($LT_FAIL)"; pass
INSPECT='[{"HostConfig":{"Dns":["127.0.0.1"]},"Config":{"Env":[]}}]' RESOLV_OK=1; dnscfg
[[ $(lt_exit_code) == 1 ]] || fail_ "resolv.conf not gluetun's: FAIL"; pass

# ---- the LAN resolver path: decided by the route ----
host_lan_resolvers() { echo 192.168.10.1; }
ROUTE_OUT=""
sudo() { echo "$ROUTE_OUT"; }
lan() { ROUTE_OUT=$1; lt_reset; lt_dns_lan_path mediastack-gluetun > "$T/out" 2>&1; }
lan '192.168.10.1 dev tun0 table 51820 src 10.5.0.2 uid 0'
[[ $(lt_exit_code) == 0 ]] && grep -q "routed into the tunnel (tun0)" "$T/out" || fail_ "routed into the tunnel (the test box's live output): PASS — $(cat "$T/out")"; pass
lan '192.168.10.1 via 172.31.250.1 dev eth0 src 172.31.250.131 uid 0'
[[ $(lt_exit_code) == 1 ]] || fail_ "routed over eth0: FAIL"; pass
lan 'OCI runtime exec failed: exec: "ip": executable file not found in $PATH'
[[ $(lt_exit_code) == 2 ]] || fail_ "no route read: UNPROVEN, never a pass"; pass

# ---- the firewall: every way out accounted for ----
ip4_cidr_inside 172.31.250.0/24 172.31.250.0/24 || fail_ "a subnet lies inside itself"; pass
ip4_cidr_inside 172.31.250.7 172.31.250.0/24 || fail_ "an address of the subnet lies inside it"; pass
ip4_cidr_inside 172.31.0.0/16 172.31.250.0/24 && fail_ "a wider block is not inside a narrower one"; pass
ip4_cidr_inside 192.168.10.0/24 172.31.250.0/24 && fail_ "the LAN is not the stack's subnet"; pass
GLUETUN_RULES="" ADDR_OUT='4: eth0    inet 172.31.250.131/24 brd 172.31.250.255 scope global eth0'
sudo() { # docker exec gluetun iptables -S OUTPUT | ip -o -4 addr show dev eth0
    case "$*" in
        *iptables*) printf '%s\n' "$GLUETUN_RULES" ;;
        *"ip -o -4 addr"*) echo "$ADDR_OUT" ;;
    esac
}
fw() { GLUETUN_RULES=$1; lt_reset; lt_firewall mediastack-gluetun > "$T/out" 2>&1; }
GOOD=$'-P OUTPUT DROP\n-A OUTPUT -o lo -j ACCEPT\n-A OUTPUT -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT\n-A OUTPUT -s 172.31.250.131/32 -d 172.31.250.0/24 -o eth0 -j ACCEPT\n-A OUTPUT -d 198.51.100.45/32 -o eth0 -p udp -m udp --dport 51820 -j ACCEPT\n-A OUTPUT -o tun0 -j ACCEPT'
fw "$GOOD"
[[ $(lt_exit_code) == 0 && "$LT_ENDPOINTS" == "198.51.100.45 " ]] || fail_ "gluetun's own rules: PASS, its VPN server named — $(cat "$T/out")"; pass
[[ "$LT_TUNNEL_PORTS" == "udp/51820 " ]] || fail_ "the tunnel's protocol and port read from the same rule ($LT_TUNNEL_PORTS)"; pass
fw "${GOOD/-P OUTPUT DROP/-P OUTPUT ACCEPT}"; [[ $(lt_exit_code) == 1 ]] || fail_ "policy ACCEPT: FAIL"; pass
fw "$GOOD"$'\n-A OUTPUT -d 192.168.10.0/24 -o eth0 -j ACCEPT'
[[ $(lt_exit_code) == 1 ]] && grep -q "past the tunnel: -A OUTPUT -d 192.168.10.0/24" "$T/out" || fail_ "the LAN let out the LAN side: FAIL, the rule shown — $(cat "$T/out")"; pass
fw "$GOOD"$'\n-A OUTPUT -o eth0 -j ACCEPT'; [[ $(lt_exit_code) == 1 ]] || fail_ "everything out the LAN side: FAIL"; pass
fw "$GOOD"$'\n-A OUTPUT -j ACCEPT'; [[ $(lt_exit_code) == 2 ]] && grep -q -- "cannot account for: -A OUTPUT -j ACCEPT" "$T/out" || fail_ "a rule it cannot read: UNPROVEN, shown"; pass
fw "${GOOD/-A OUTPUT -d 198.51.100.45\/32 -o eth0 -p udp -m udp --dport 51820 -j ACCEPT/}"
[[ $(lt_exit_code) == 2 ]] || fail_ "no VPN server among the rules: UNPROVEN — $(cat "$T/out")"; pass

# ---- the traffic: what the host tracks from gluetun ----
CT_OUT="" CT_OUT2="" ON_SUDO_PATH="conntrack tcpdump" WATCH="" WATCH_LISTENING=1
sudo() {
    case "$*" in
        "sh -c"*) [[ " $ON_SUDO_PATH " == *" ${*: -1} "* ]] ;;   # command -v, as root sees the path
        conntrack*) # the first read, then CT_OUT2 for every later one (a re-read after the wait)
            if [[ -e "$T/ct_read" ]]; then printf '%s\n' "${CT_OUT2-$CT_OUT}"; else : > "$T/ct_read"; printf '%s\n' "$CT_OUT"; fi ;;
        *"ip -o -4 addr"*) echo "$ADDR_OUT" ;;
        timeout*tcpdump*) # the wait's capture: the filter kept, WATCH as what it saw
            echo "${*: -1}" > "$T/watch_filter"
            (( WATCH_LISTENING )) && echo "tcpdump: listening on any, link-type LINUX_SLL2" >&2
            [[ -n "$WATCH" ]] && printf '%s\n' "$WATCH"
            return 124 ;;
    esac
}
sleep() { if [[ "$1" == 0.5 ]]; then command sleep 0.05; else echo "$1" >> "$T/slept"; fi; }   # the capture's start poll runs for real
fl() { CT_OUT=$1; LT_ENDPOINTS=${2-198.51.100.45 }; LT_TUNNEL_PORTS=${FL_PORTS-udp/51820 }; rm -f "$T/ct_read" "$T/slept" "$T/watch_filter"; lt_reset; lt_flows mediastack-gluetun > "$T/out" 2>&1; }
fl 'udp      17 179 src=172.31.250.131 dst=198.51.100.45 sport=51820 dport=51820 src=198.51.100.45 dst=192.168.20.36 sport=51820 dport=51820 [ASSURED] mark=0 use=1
tcp      6 86390 ESTABLISHED src=172.31.250.131 dst=172.31.250.134 sport=40122 dport=8096 src=172.31.250.134 dst=172.31.250.131 sport=8096 dport=40122 [ASSURED] mark=0 use=1'
[[ $(lt_exit_code) == 0 ]] || fail_ "the tunnel and the stack network (the test box's live flow): PASS — $(cat "$T/out")"; pass
fl 'udp      17 29 src=172.31.250.131 dst=192.168.10.1 sport=40000 dport=53 src=192.168.10.1 dst=192.168.20.36 sport=53 dport=40000 mark=0 use=1'
[[ $(lt_exit_code) == 1 ]] && grep -q "udp 192.168.10.1:53" "$T/out" || fail_ "a flow to the LAN resolver: FAIL, named — $(cat "$T/out")"; pass
[[ ! -e "$T/slept" ]] || fail_ "a flow off the tunnel's port: FAIL at once, never waited out (a one-off leaked query expires too)"; pass
# gluetun changed servers (the test box, Nov 2026): the firewall names the new one, the old session is still tracked
CUR='udp      17 115 src=172.31.250.138 dst=198.51.100.24 sport=36984 dport=51820 src=198.51.100.24 dst=192.168.20.36 sport=51820 dport=36984 [ASSURED] mark=0 use=1'
OLD='udp      17 104 src=172.31.250.138 dst=203.0.113.4 sport=51820 dport=51820 src=203.0.113.4 dst=192.168.20.36 sport=51820 dport=51820 [ASSURED] mark=0 use=1'
CT_OUT2=$CUR; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 0 ]] && grep -q "the old session to udp 203.0.113.4:51820 ended" "$T/out" || fail_ "an old session that expires: PASS, named — $(cat "$T/out")"; pass
[[ "$(cat "$T/slept")" == 109 ]] || fail_ "waited its timeout out, plus 5s ($(cat "$T/slept" 2>/dev/null))"; pass
# still tracked after its wait (the test box's boot after a Docker upgrade, 17 Nov 2026): who renewed it decides
IN1='21:01:30.100000 veth3c2d Out IP 203.0.113.4.51820 > 172.31.250.131.51820: UDP, length 32'
NAT='21:01:30.100000 ens18 Out IP 192.168.20.36.51820 > 203.0.113.4.51820: UDP, length 32'
OUT1='21:01:31.200000 veth3c2d In  IP 172.31.250.131.51820 > 203.0.113.4.51820: UDP, length 148'
CT_OUT2="$CUR"$'\n'"$OLD"; WATCH="$IN1"$'\n'"$IN1"$'\n'"$NAT"; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 0 ]] && grep -q "stays tracked, but gluetun's address sent it nothing .* renewed from its side" "$T/out" \
    || fail_ "renewed only by the old server calling in: PASS, said so — $(cat "$T/out")"; pass
grep -q "104s left before the wait, 104s after; captured: 0 out from gluetun's address, 2 in to it" "$T/out" \
    || fail_ "the evidence in the line: both times left and the capture each way (the host's own translated address is not gluetun) — $(cat "$T/out")"; pass
[[ "$(cat "$T/watch_filter")" == "host 172.31.250.131 and ((udp and host 203.0.113.4))" ]] || fail_ "the capture: gluetun's address and the old server only, on its protocol ($(cat "$T/watch_filter"))"; pass
[[ "$(cat "$T/slept")" == 109 ]] || fail_ "the capture runs inside the same wait, not a second one ($(cat "$T/slept"))"; pass
WATCH="$IN1"$'\n'"$OUT1"; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 1 ]] && grep -q "gluetun's address sent to udp 203.0.113.4:51820 past the current VPN server while it was waited out" "$T/out" \
    && grep -q "1 out from gluetun's address, 1 in to it.*172.31.250.131.51820 > 203.0.113.4.51820" "$T/out" \
    || fail_ "gluetun's address sending to the old server: FAIL, the packet shown — $(cat "$T/out")"; pass
CT_OUT2=$CUR; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 1 ]] && grep -q "gone after; captured: 1 out" "$T/out" || fail_ "sent to the old server, then expired: still FAIL — $(cat "$T/out")"; pass
CT_OUT2="$CUR"$'\n'"$OLD"; WATCH=""; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 0 ]] && grep -q "no packet either way" "$T/out" || fail_ "tracked, nothing captured either way: nothing sent, PASS — $(cat "$T/out")"; pass
# OpenVPN over TCP (slice 2): an old session on the tunnel's TCP port is waited out and watched on TCP
TCUR='tcp      6 431999 ESTABLISHED src=172.31.250.138 dst=198.51.100.24 sport=40312 dport=443 src=198.51.100.24 dst=192.168.20.36 sport=443 dport=40312 [ASSURED] mark=0 use=1'
TOLD='tcp      6 110 TIME_WAIT src=172.31.250.138 dst=203.0.113.4 sport=40300 dport=443 src=203.0.113.4 dst=192.168.20.36 sport=443 dport=40300 [ASSURED] mark=0 use=1'
CT_OUT2=$TCUR; WATCH=""; FL_PORTS="tcp/443 " fl "$TCUR"$'\n'"$TOLD" "198.51.100.24 "
[[ $(lt_exit_code) == 0 ]] && grep -q "the old session to tcp 203.0.113.4:443 ended" "$T/out" || fail_ "OpenVPN over TCP, an old session closing: PASS — $(cat "$T/out")"; pass
[[ "$(cat "$T/watch_filter")" == "host 172.31.250.131 and ((tcp and host 203.0.113.4))" ]] || fail_ "the capture follows the tunnel's protocol: TCP ($(cat "$T/watch_filter"))"; pass
FL_PORTS="tcp/443 " fl "$TCUR"$'\n''tcp 6 431990 ESTABLISHED src=172.31.250.138 dst=203.0.113.4 sport=40300 dport=443 [ASSURED]' "198.51.100.24 "
[[ $(lt_exit_code) == 2 ]] || fail_ "an old TCP session still established (days to its timeout): UNPROVEN, never waited — $(cat "$T/out")"; pass
FL_PORTS="tcp/443 " fl "$TCUR"$'\n''udp 17 29 src=172.31.250.138 dst=203.0.113.4 sport=40000 dport=443' "198.51.100.24 "
[[ $(lt_exit_code) == 1 ]] || fail_ "the tunnel's port over the other protocol is no tunnel: FAIL — $(cat "$T/out")"; pass
CT_OUT2="$CUR"$'\n'"$OLD"; WATCH=""   # back to the WireGuard case the next checks build on
ON_SUDO_PATH="conntrack"; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "; ON_SUDO_PATH="conntrack tcpdump"
[[ $(lt_exit_code) == 1 ]] && grep -q "still talks to udp 203.0.113.4:51820 .* refreshed.*no capture: tcpdump is not installed" "$T/out" \
    || fail_ "no tcpdump: a renewal stays a live path — FAIL, saying why — $(cat "$T/out")"; pass
WATCH_LISTENING=0; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "; WATCH_LISTENING=1
[[ $(lt_exit_code) == 1 ]] && grep -q "refreshed.*no capture: the capture did not start" "$T/out" \
    || fail_ "a capture that never started: a renewal stays a live path — FAIL — $(cat "$T/out")"; pass
CT_OUT2="$CUR"$'\n''udp 17 60 src=172.31.250.138 dst=203.0.113.50 sport=51820 dport=51820 [ASSURED]'; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 2 ]] && grep -q "changed servers again while this waited" "$T/out" || fail_ "another server switch during the wait: UNPROVEN — $(cat "$T/out")"; pass
CT_OUT2="$CUR"$'\n''udp 17 20 src=172.31.250.138 dst=192.168.10.1 sport=40000 dport=53'; fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 1 ]] && grep -q "udp 192.168.10.1:53" "$T/out" || fail_ "a leak that shows up during the wait: FAIL — $(cat "$T/out")"; pass
unset CT_OUT2; fl "$CUR"$'\n''udp 17 300 src=172.31.250.138 dst=203.0.113.4 sport=51820 dport=51820 [ASSURED]' "198.51.100.24 "
[[ $(lt_exit_code) == 2 && ! -e "$T/slept" ]] || fail_ "tracked longer than can be waited out: UNPROVEN, no wait — $(cat "$T/out")"; pass
FL_PORTS="" fl "$CUR"$'\n'"$OLD" "198.51.100.24 "
[[ $(lt_exit_code) == 1 ]] || fail_ "the tunnel's port unknown: nothing excused, FAIL"; pass
unset -f sleep   # the DNS capture's stub below sequences on a real sleep
fl ''; [[ $(lt_exit_code) == 2 ]] || fail_ "no flow at all, not even the tunnel's: UNPROVEN"; pass
fl 'x' ''; [[ $(lt_exit_code) == 2 ]] || fail_ "no VPN server known: UNPROVEN"; pass
command -v conntrack >/dev/null 2>&1 && fail_ "this test needs conntrack off the test runner's own path"
fl 'udp      17 179 src=172.31.250.131 dst=198.51.100.45 sport=51820 dport=51820 [ASSURED]'
[[ $(lt_exit_code) == 0 ]] || fail_ "conntrack only on sudo's path (/usr/sbin, found live): present, not UNPROVEN — $(cat "$T/out")"; pass
ON_SUDO_PATH="tcpdump"; fl 'x'; ON_SUDO_PATH="conntrack tcpdump"
[[ $(lt_exit_code) == 2 ]] && grep -q "conntrack is not installed on this host — ./mediastack.sh install adds it" "$T/out" || fail_ "conntrack missing: UNPROVEN, naming the fix — $(cat "$T/out")"; pass

# ---- DNS that leaves from the host itself ----
CAPTURE="" LISTENING=1
sudo() {
    [[ "$1 $2" == "sh -c" ]] && return 0   # tcpdump is on sudo's path
    if [[ "$1" == timeout ]]; then
        (( LISTENING )) && echo "tcpdump: listening on any, link-type LINUX_SLL2" >&2
        local i; for i in $(seq 1 30); do [[ -s "$T/name" ]] && break; sleep 0.1; done   # the lookup runs after "listening"
        [[ -n "$CAPTURE" ]] && echo "06:12:01.1 ens18 Out IP 192.168.20.36.58105 > 192.168.10.1.53: 1+ A? $(cat "$T/name"). (32)"
        return 124
    fi
    [[ "$*" == *nslookup* ]] && echo "${*##* }" > "$T/name"
    return 0
}
dh() { CAPTURE=$1; LISTENING=${2:-1}; : > "$T/name"; lt_reset; lt_dns_host_path mediastack-gluetun > "$T/out" 2>&1; }
dh ""; [[ $(lt_exit_code) == 0 ]] || fail_ "no query left the host: PASS — $(cat "$T/out")"; pass
dh hit; [[ $(lt_exit_code) == 1 ]] && grep -q "left the host as a query" "$T/out" || fail_ "a query left the host: FAIL — $(cat "$T/out")"; pass
dh "" 0; [[ $(lt_exit_code) == 2 ]] && grep -q "the capture did not start" "$T/out" || fail_ "a capture that never started: UNPROVEN, never a pass — $(cat "$T/out")"; pass

# ---- control server ----
# the probe from the stack network: gluetun's own image (by its ID: nothing pulled), busybox wget
RUN_OUT="" WGET_OUT="" IMG=sha256:abc
sudo() { case "$2" in inspect) echo "$IMG" ;; run) echo "$*" > "$T/run.args"; echo "$RUN_OUT" ;; exec) echo "$WGET_OUT" ;; esac; }
ctl() { RUN_OUT=$1 WGET_OUT=$2; lt_reset; lt_control_server mediastack-gluetun > "$T/out" 2>&1; }
REFUSED="wget: can't connect to remote host (172.31.250.130): Connection refused"
ctl "$REFUSED" "  HTTP/1.1 401 Unauthorized"; [[ $(lt_exit_code) == 0 ]] || fail_ "refused outside, 401 inside: PASS — $(cat "$T/out")"; pass
[[ "$(cat "$T/run.args")" == "docker run --rm --network mediastack-backend --label mediastack.probe=leak-test --entrypoint wget sha256:abc "* && "$(cat "$T/run.args")" != *curlimages* ]] \
    || fail_ "the probe is gluetun's own image, by ID — no image pulled for it, labelled a probe (doctor knows it): $(cat "$T/run.args")"; pass
ctl "  HTTP/1.1 401 Unauthorized
wget: server returned error: HTTP/1.1 401 Unauthorized" "  HTTP/1.1 401 Unauthorized"; [[ $(lt_exit_code) == 1 ]] || fail_ "answers the network: FAIL"; pass
ctl "wget: bad address 'gluetun'" "  HTTP/1.1 401 Unauthorized"; [[ $(lt_exit_code) == 2 ]] || fail_ "name unresolved: UNPROVEN, not a pass"; pass
ctl "wget: download timed out" "  HTTP/1.1 401 Unauthorized"; [[ $(lt_exit_code) == 2 ]] || fail_ "a timeout: UNPROVEN, not a pass"; pass
ctl "$REFUSED" "  HTTP/1.1 200 OK"; [[ $(lt_exit_code) == 1 ]] || fail_ "no password inside: FAIL"; pass
IMG="" ctl "$REFUSED" "  HTTP/1.1 401 Unauthorized"; [[ $(lt_exit_code) == 2 ]] && grep -q "gluetun's image is unreadable" "$T/out" || fail_ "no image to probe with: UNPROVEN"; pass
! grep -rn 'curlimages' lib services || fail_ "no probe pulls an image of its own: gluetun's is the one"; pass
unset -f sudo scurl date

# ---- attachment: the container joined, then the namespace itself ----
# gluetun restarted in place keeps its ID but builds a new namespace; the
# joined ones stay in the old one (found live, Nov 2026)
declare -A NS=([100]="net:[4026533156]" [200]="net:[4026533156]" [300]="net:[4026532621]" [400]="")
ns_sudo() { sudo() { [[ "$1" == readlink ]] || return 1; local p=${2#/proc/}; p=${p%%/*}; [[ -n "${NS[$p]:-}" ]] && echo "${NS[$p]}"; }; }
ns_sudo
GID=aaaa1111
INSPECT_JSON='[{"Name":"/g","Id":"aaaa1111","State":{"Pid":100}},
  {"Name":"/live","HostConfig":{"NetworkMode":"container:aaaa1111"},"State":{"Pid":200}},
  {"Name":"/old","HostConfig":{"NetworkMode":"container:aaaa1111"},"State":{"Pid":300}},
  {"Name":"/elsewhere","HostConfig":{"NetworkMode":"container:bbbb2222"},"State":{"Pid":200}},
  {"Name":"/orphan","HostConfig":{"NetworkMode":"container:cccc3333"},"State":{"Pid":500}},
  {"Name":"/unreadable","HostConfig":{"NetworkMode":"container:aaaa1111"},"State":{"Pid":400}},
  {"Name":"/stopped","HostConfig":{"NetworkMode":"container:aaaa1111"},"State":{"Pid":0}}]'
GNS=$(c_netns g)
[[ "$GNS" == "net:[4026533156]" ]] || fail_ "gluetun's namespace read from its pid ($GNS)"; pass
[[ $(vpn_join live "$GID" "$GNS") == ok ]] || fail_ "same container, same namespace: ok"; pass
[[ $(vpn_join old "$GID" "$GNS") == stale ]] || fail_ "same container ID, gluetun's old namespace: stale, never ok"; pass
# what a container a dependent names is doing: bbbb2222 runs; cccc3333 was a gluetun, recreated away
sudo() { if [[ "$*" == "docker inspect -f {{.State.Running}} bbbb2222" ]]; then echo true; else return 1; fi; }
[[ $(vpn_join elsewhere "$GID" "$GNS") == other ]] || fail_ "joined to another running container: other"; pass
[[ $(vpn_join orphan "$GID" "$GNS") == stale ]] || fail_ "joined to a container that is gone (gluetun recreated under it): stale, no way out — not a leak path"; pass
# back to the namespace stub, never the real sudo: the fixtures' pids are made up,
# and a real process with one of them (pid 400 on a CI runner) made this flaky
ns_sudo
[[ $(vpn_join unreadable "$GID" "$GNS") == unknown ]] || fail_ "namespace unreadable: unknown, never ok"; pass
[[ $(vpn_join stopped "$GID" "$GNS") == unknown ]] || fail_ "no pid: unknown, never ok"; pass
[[ $(vpn_join live "$GID" "") == unknown ]] || fail_ "gluetun's namespace unknown: unknown, never ok"; pass
# the inspect cache carries the pid (c_get reads only what the projection keeps)
RENDERED_JSON='{"services":{"live":{"container_name":"live","labels":{"mediastack.managed":"true"}}}}'
c_inspect() { echo '[{"Name":"/live","Id":"x","State":{"Status":"running","Pid":200},"HostConfig":{"NetworkMode":"container:aaaa1111"},"Config":{"Labels":{}},"Mounts":[]}]'; }
INSPECT_JSON=""; c_inspect_all
[[ $(c_pid live) == 200 ]] || fail_ "the cached inspect keeps .State.Pid ($(c_pid live))"; pass
unset -f sudo c_inspect; INSPECT_JSON=""; RENDERED_JSON=""

# ---- migration 36 -> 37 ----
ENV_FILE="$T/env"
printf 'ENV_SCHEMA=36\nVPN_DNS_ADDRESS=10.64.0.1\n' > "$ENV_FILE"
migrate_env_36_to_37 > "$T/out" 2>&1
! grep -q VPN_DNS_ADDRESS "$ENV_FILE" && grep -qx 'VPN_DNS_RESOLVERS=cloudflare' "$ENV_FILE" || fail_ "retired, the new setting added — $(cat "$ENV_FILE")"; pass
grep -q "VPN_DNS_ADDRESS=10.64.0.1 removed" "$T/out" || fail_ "a value that was set is named"; pass
printf 'VPN_DNS_ADDRESS=\nVPN_DNS_RESOLVERS=quad9\n' > "$ENV_FILE"
migrate_env_36_to_37 > "$T/out" 2>&1
[[ ! -s "$T/out" ]] && grep -qx 'VPN_DNS_RESOLVERS=quad9' "$ENV_FILE" || fail_ "empty: removed quietly; a choice already made is kept"; pass
# 58 -> 59: the new default is for new installs — this one keeps its resolver
m59() { printf '%b' "$1" > "$ENV_FILE"; migrate_env_58_to_59 > "$T/out" 2>&1; grep '^VPN_DNS_RESOLVERS=' "$ENV_FILE"; }
[[ "$(m59 'X=1\n')" == VPN_DNS_RESOLVERS=cloudflare && "$(m59 'VPN_DNS_RESOLVERS=\n')" == VPN_DNS_RESOLVERS=cloudflare ]] || fail_ "absent or empty meant Cloudflare: written"; pass
[[ "$(m59 'VPN_DNS_RESOLVERS=quad9,google\n')" == VPN_DNS_RESOLVERS=quad9,google && ! -s "$T/out" ]] || fail_ "a choice kept as it is, quietly"; pass
[[ "$(m59 'VPN_DNS_RESOLVERS=Cloudflare, Quad9\n')" == VPN_DNS_RESOLVERS=cloudflare,quad9 ]] && grep -q "written as gluetun reads it" "$T/out" || fail_ "a hand-written list tidied, and said: $(cat "$ENV_FILE")"; pass

# gluetun's control server is closed by the stack, not left to the image's
# default (v3.41.3's left /v1/vpn/status open — found live Nov 2026)
grep -qF "HTTP_CONTROL_SERVER_AUTH_DEFAULT_ROLE={\"name\":\"mediastack\",\"auth\":\"apikey\",\"apikey\":\"\${GLUETUN_CONTROL_APIKEY:-}\"}" services/gluetun/compose.yml \
    || fail_ "every control-server route needs the stack's key"; pass
printf 'X=1\n' > "$ENV_FILE"; gluetun_control_key; k=$(env_get GLUETUN_CONTROL_APIKEY)
[[ "$k" =~ ^[A-Za-z0-9]{32}$ ]] || fail_ "the key is made when missing: $k"; pass
gluetun_control_key; [[ "$(env_get GLUETUN_CONTROL_APIKEY)" == "$k" ]] || fail_ "and kept once made"; pass
grep -q '^    gluetun_control_key' <<<"$(awk '/^vpn_gen\(\)/,/^}/' services/gluetun/vpn.sh)" && grep -q 'gluetun_control_key' <<<"$(awk '/^migrate_env_40_to_41\(\)/,/^}/' lib/migrations.sh)" \
    || fail_ "made before gluetun renders: a fresh install (vpn_gen) and an existing one, before any command (the migration)"; pass

# gluetun keeps one address outside the pool: a dynamic one was another container's
# moments before, and the host still tracked that container's connections (found live Nov 2026)
grep -q 'ipv4_address: ${GLUETUN_ADDRESS:-172.31.250.3}' services/gluetun/compose.yml \
    || fail_ "gluetun's address is fixed outside the pool (GLUETUN_ADDRESS)"; pass
# the tunnel-drop proof leaves the tunnel to gluetun's restart: setting tun0 up by
# hand raced it (RTNETLINK "Address in use", seen live Nov 2026)
! grep -q 'ip link set dev tun0 up' services/gluetun/vpn.sh || fail_ "the tunnel-drop proof sets tun0 up itself"; pass
grep -q "ip link set dev tun0 down" services/gluetun/vpn.sh && grep -q 'DC restart gluetun' services/gluetun/vpn.sh \
    || fail_ "the tunnel-drop proof drops tun0, then restarts gluetun"; pass
# ---- the tunnel drop proves something only after egress worked, and only when tun0 went down ----
# ---- what got out is judged by where from: the VPN's exit again, or tun0 back up, is gluetun's ----
# ---- own healthcheck restoring the tunnel mid-probe, not a leak (the checklist, Dec 2026)      ----
ks() { # ks EXIT-BEFORE EXIT-AFTER DROP-RC TUN-UP-AFTER -> what the proof said and did ("" = nothing got out)
    ( before=$1 after=$2 drop=$3 tun=$4; rm -f "$T/ks.n"
      # called in $( ): its count in a file
      killswitch_exit() { local a=$after; [[ -e "$T/ks.n" ]] || { a=$before; : > "$T/ks.n"; }; [[ -n "$a" ]] || return 1; echo "$a"; }
      killswitch_tun_up() { (( tun )); }
      killswitch_witness() { echo WITNESS >> "$T/ks"; }
      sudo() { [[ "$*" == *"ip link set dev tun0 down"* ]] && { echo DROP >> "$T/ks"; (( drop == 0 )) || echo "RTNETLINK: Operation not permitted"; return "$drop"; }; return 0; }
      DC() { echo "DC $*" >> "$T/ks"; }; wait_verdict() { :; }; vpn_reattach_guard() { :; }; c_id() { echo G2; }
      lt_pass() { echo "PASS $*" >> "$T/ks"; }; lt_fail() { echo "FAIL $*" >> "$T/ks"; }; lt_unproven() { echo "UNPROVEN $*" >> "$T/ks"; }
      warn() { :; }; info() { :; }
      : > "$T/ks"; killswitch_tunnel_drop c-gluetun ) > /dev/null 2>&1
    sed 's/ —.*//' "$T/ks" | paste -sd'|'
}
V=203.0.113.7 ISP=198.51.100.9
[[ "$(ks "" "" 0 0)" == "UNPROVEN tunnel drop: nothing gets out even with the tunnel up (https://1.1.1.1/cdn-cgi/trace)" ]] \
    || fail_ "no egress before the drop: unproven, and nothing dropped: $(ks "" "" 0 0)"; pass
[[ "$(ks $V "" 1 0)" == "DROP|UNPROVEN tunnel drop: tun0 could not be taken down (RTNETLINK: Operation not permitted)" ]] \
    || fail_ "a drop that failed: unproven, never 'NOT working', and no restart: $(ks $V "" 1 0)"; pass
[[ "$(ks $V "" 0 0)" == "DROP|PASS egress blocked with the tunnel down (it got out a moment before)|DC restart gluetun" ]] \
    || fail_ "blocked after the drop, tun0 still down: the switch works, then a clean tunnel: $(ks $V "" 0 0)"; pass
[[ "$(ks $V $ISP 0 0)" == "DROP|FAIL egress SUCCEEDED with the tunnel down, from $ISP (the VPN's exit is $V)|DC restart gluetun" ]] \
    || fail_ "out from another address with tun0 down: the switch is broken, the address named: $(ks $V $ISP 0 0)"; pass
[[ "$(ks $V $V 0 1)" == "DROP|UNPROVEN tunnel drop: the probe got out through the VPN again ($V)|WITNESS|DC restart gluetun" ]] \
    || fail_ "the race: tun0 restored mid-probe, out through the VPN — unproven with gluetun's word, never FAIL: $(ks $V $V 0 1)"; pass
[[ "$(ks $V $V 0 0)" == "DROP|UNPROVEN tunnel drop: the probe got out through the VPN again ($V)|WITNESS|DC restart gluetun" ]] \
    || fail_ "out from the VPN's own exit: the tunnel, not a leak: $(ks $V $V 0 0)"; pass
[[ "$(ks $V $ISP 0 1)" == "DROP|UNPROVEN tunnel drop: the probe got out through the VPN again ($ISP)|WITNESS|DC restart gluetun" ]] \
    || fail_ "tun0 back up (a new server's exit): unproven: $(ks $V $ISP 0 1)"; pass
[[ "$(ks $V "" 0 1)" == "DROP|UNPROVEN tunnel drop: nothing got out, but the tunnel was back up by the end of the probe|WITNESS|DC restart gluetun" ]] \
    || fail_ "blocked, but tun0 back by the end: not proven with it down: $(ks $V "" 0 1)"; pass
[[ "$KS_PROBE" =~ ^https://[0-9.]+/ ]] || fail_ "the probe asks an address, not a name (no lookup to wait on): $KS_PROBE"; pass
grep -q 'timeout "$KS_PROBE_WAIT" sudo docker exec "$1" wget -q -T 3 ' <<<"$(declare -f killswitch_exit)" && (( KS_PROBE_WAIT <= 5 )) \
    || fail_ "the whole probe bounded from the host (wget's -T bounds reads, not its connect — the checklist, Dec 2026: ~25 s with the tunnel down)"; pass
( sudo() { echo "$KS_PROBE_OUT"; }; timeout() { echo "$1" > "$T/ks.t"; shift; "$@"; }
  KS_PROBE_OUT=$'fl=1f1\nh=1.1.1.1\nip=203.0.113.7\nts=1'; [[ "$(killswitch_exit g)" == 203.0.113.7 ]] || exit 1
  KS_PROBE_OUT='garbage'; ! killswitch_exit g >/dev/null ) || fail_ "killswitch_exit: the trace's ip= line; nothing readable is nothing got out"; pass
( sudo() { echo "$F"; }; F=0x1091; killswitch_tun_up g || exit 1; F=0x1090; ! killswitch_tun_up g || exit 1; F=""; ! killswitch_tun_up g ) \
    || fail_ "killswitch_tun_up: IFF_UP from its flags; unreadable is not up"; pass

# ---- IPv6: off in the namespace (sysctls), no address there, egress only without --local ----
V6OFF="all=1 default=1 tun0=1 " V6ADDR="" V6OUT=1 V6CALLS=""
sudo() {
    case "$*" in
        *disable_ipv6*) printf '%s' "$V6OFF" ;;
        *if_inet6*) printf '%s' "$V6ADDR" ;;
        *ipv6.google.com*) V6CALLS+=w; return "$V6OUT" ;;
    esac
}
ip() { [[ "$*" == "-6 route show default" ]] && echo "default via fe80::1 dev eth0"; }
v6() { lt_reset; V6CALLS=""; lt_ipv6 mediastack-gluetun "${1:-0}" > "$T/out" 2>&1; }
v6; [[ $(lt_exit_code) == 0 && "$V6CALLS" == w ]] && grep -q "IPv6: off in the tunnel's namespace (all=1 default=1 tun0=1)" "$T/out" \
    || fail_ "IPv6 off, no address, nothing out: PASS, egress tried — $(cat "$T/out")"; pass
v6 1; [[ $(lt_exit_code) == 0 && -z "$V6CALLS" ]] || fail_ "--local: the namespace checked, Google never asked"; pass
V6OFF="all=1 default=0 tun0=0 "; v6
[[ $(lt_exit_code) == 1 ]] && grep -q "not off in the tunnel's namespace (all=1 default=0 tun0=0)" "$T/out" || fail_ "the tunnel's interface with IPv6 on: FAIL, named — $(cat "$T/out")"; pass
V6OFF="all=1 default=1 tun0=none "; v6
[[ $(lt_exit_code) == 2 ]] && grep -q "the tunnel's interface not there to read" "$T/out" || fail_ "no tunnel interface (reconnecting): UNPROVEN, not a FAIL — $(cat "$T/out")"; pass
V6OFF="all=1 default=1 tun0=1 " V6ADDR="fe80000000000000000000000000abcd 02 40 20 80 eth0"; v6
[[ $(lt_exit_code) == 1 ]] && grep -q "has IPv6 addresses (eth0)" "$T/out" || fail_ "an IPv6 address in the namespace: FAIL — $(cat "$T/out")"; pass
V6ADDR="" V6OUT=0; v6; [[ $(lt_exit_code) == 1 ]] || fail_ "IPv6 out of the namespace: FAIL"; pass
V6OUT=1; ip() { :; }; v6; [[ $(lt_exit_code) == 0 && -z "$V6CALLS" ]] || fail_ "a host with no IPv6: the namespace checked, egress not tried"; pass
unset -f ip
# the compose fragment keeps them: all and default (the tunnel's interface comes later), the resolvers over IPv4
grep -q 'net.ipv6.conf.all.disable_ipv6=1' services/gluetun/compose.yml && grep -q 'net.ipv6.conf.default.disable_ipv6=1' services/gluetun/compose.yml \
    && grep -q 'DNS_UPSTREAM_IPV6=off' services/gluetun/compose.yml || fail_ "gluetun's fragment turns IPv6 off (all, default) and asks its resolvers over IPv4"; pass

# ---- the resolvers: gluetun's names only, tidy, every row a name gluetun has ----
[[ "$(vpn_dns_tidy ' Quad9  Unsecured , cira private,quad9 unsecured,, ')" == "quad9 unsecured,cira private" ]] || fail_ "tidy: lowercase, one space inside, none around a comma, each once: $(vpn_dns_tidy ' Quad9  Unsecured , cira private,quad9 unsecured,, ')"; pass
[[ -z "$(vpn_dns_problem 'quad9 unsecured,cira private')" ]] || fail_ "the default is gluetun's"; pass
[[ "$(vpn_dns_problem 'quad9,mullvad')" == "'mullvad' is no resolver gluetun can ask"* ]] || fail_ "a name gluetun lacks: refused, named: $(vpn_dns_problem 'quad9,mullvad')"; pass
[[ "$(vpn_dns_problem 'cloudflare mozilla')" == *"DNS over HTTPS only"* ]] || fail_ "Cloudflare Mozilla: refused, over HTTPS only"; pass
[[ "$(vpn_dns_problem '')" == "no resolver named"* ]] || fail_ "none: refused"; pass
[[ "$(vpn_dns_filtered 'quad9 unsecured,cloudflare family,quad9')" == "cloudflare family (malware, adult), quad9 (malware)" ]] || fail_ "the filtering ones named, with what they block: $(vpn_dns_filtered 'quad9 unsecured,cloudflare family,quad9')"; pass
bad=$(vpn_resolvers | awk -F'\t' 'NF != 3 || $2 !~ /^(none|malware|adult|malware,adult)$/')
[[ "$(vpn_resolvers | wc -l)" == 16 && -z "$bad" ]] \
    || fail_ "resolvers.tsv: gluetun's sixteen over TLS, three columns, filters as documented"; pass
grep -q 'DNS_UPSTREAM_RESOLVERS=${VPN_DNS_RESOLVERS:-quad9 unsecured,cira private}' services/gluetun/compose.yml || fail_ "compose's default is the schema's"; pass
# up refuses what gluetun would not start with, and an untidy list gluetun would read as written
chk() { vpn_dns_env_problem "$1"; }
[[ -z "$(chk 'quad9 unsecured,cira private')" ]] || fail_ "up: the default passes: $(chk 'quad9 unsecured,cira private')"; pass
[[ "$(chk 'Quad9,Cloudflare')" == "" ]] || fail_ "up: a name in another case passes (gluetun matches any case): $(chk 'Quad9,Cloudflare')"; pass
[[ "$(chk 'quad9 , cloudflare')" == *"write it as quad9,cloudflare"* ]] || fail_ "up: an untidy list refused with the tidy one: $(chk 'quad9 , cloudflare')"; pass
[[ "$(chk 'quad9,opennic')" == *"'opennic' is no resolver gluetun can ask"* ]] || fail_ "up: an unknown name refused: $(chk 'quad9,opennic')"; pass
grep -q 'vpn_dns_env_problem "$(env_get VPN_DNS_RESOLVERS)"' services/gluetun/provider.sh || fail_ "up's provider check holds the resolvers to it"; pass

# ---- through the tunnel, tried 3 times: a server's path drops for minutes at a time (the install matrix, 13 Dec 2026) ----
vt() { local n; n=$(( $(cat "$T/vt_n") + 1 )); echo "$n" > "$T/vt_n"   # a file: each try runs in a subshell
       (( n >= ${VT_OK_AT:-99} )) && { echo "answer $n"; return 0; }; echo "down $n"; return 4; }
try3() { ( echo 0 > "$T/vt_n"; VT_OK_AT=$1; got=""; sleep() { echo "slept $1" >> "$T/slept3"; }; rm -f "$T/slept3"
          if vpn_try got vt; then echo "ok|$got|$VPN_TRIED|$(grep -c . "$T/slept3" 2>/dev/null || echo 0)"
          else echo "rc$?|$got|$VPN_TRIED|$(grep -c . "$T/slept3")"; fi ) }
[[ "$(try3 1)" == "ok|answer 1|1|0" ]] || fail_ "a first try that works: one try, no wait: $(try3 1)"; pass
[[ "$(try3 3)" == "ok|answer 3|3|2" ]] || fail_ "works on the third: its answer, 3 tries, 2 waits: $(try3 3)"; pass
[[ "$(try3 99)" == "rc4|down 3|3|2" ]] || fail_ "never: the last try's rc and output, 3 tries, no wait after the last: $(try3 99)"; pass
# no egress in 3 tries: which part failed, told apart by a lookup alone and a connection by address alone
eg() { # eg DNS-RC IP-RC -> what doctor says
    ( eg_dns_rc=$1 eg_ip_rc=$2   # not "dns": vpn_egress_why has a local of that name, which the stub would read
      sudo() { case "$*" in *"/sys/class/net/tun0/mtu"*) echo 1440 ;; *nslookup*) return "$eg_dns_rc" ;; *"https://1.1.1.1"*) return "$eg_ip_rc" ;; esac; }
      d_fail() { printf '%s|%s|%s\n' "$1" "$2" "$3"; }
      vpn_egress_why c-gluetun https://github.com "no reply within 8 s" )
}
out=$(eg 1 0)
[[ "$out" == *"no egress through the tunnel in 3 tries (https://github.com: no reply within 8 s; DNS fails, a connection by address works; tunnel MTU 1440)"* \
   && "$out" == *"gluetun's DNS"* && "$out" == *"VPN_DNS_RESOLVERS"* ]] || fail_ "DNS alone failing: its resolvers named, their setting the fix: $out"; pass
out=$(eg 0 1)
[[ "$out" == *"DNS answers, a connection by address fails too"* && "$out" == *"another server: VPN_SERVER_*"* && "$out" == *"WIREGUARD_MTU"* ]] \
    || fail_ "connections failing, DNS answering: another server first, the packet size if every one does: $out"; pass
out=$(eg 1 1)
[[ "$out" == *"DNS fails, a connection by address fails too"* && "$out" == *"the tunnel carries nothing"* ]] || fail_ "both failing: the VPN down: $out"; pass
out=$(eg 0 0)
[[ "$out" == *"both work now"* && "$out" == *"came back right after"* ]] || fail_ "both working by then: it came back, said so: $out"; pass
# doctor and leak-test take their tunnel checks through vpn_try
grep -q 'vpn_try out gluetun_probe "$gcn" wget -q --spider --timeout=8 "$VPN_EGRESS_URL"' <(declare -f gluetun_doctor) \
    && grep -q 'tunnel egress intermittent' <(declare -f gluetun_doctor) || fail_ "doctor's egress: 3 tries, a later success a warning"; pass
# the packet size is gluetun's own again: the 1400 pin rested on a wrong diagnosis (failures went on with it, 13 Dec 2026)
! grep -q 'WIREGUARD_MTU' services/gluetun/compose.yml || fail_ "gluetun's packet size is not pinned"; pass

# a probe into gluetun that goes out is bounded from the host: wget's --timeout misses its name lookup, and doctor
# hung 4 minutes a try while the tunnel was down behind Unbound (found by the matrix, 22 Dec 2026)
mkdir -p "$T/slowbin"; printf '#!/bin/sh\nsleep 30\n' > "$T/slowbin/sudo"; chmod +x "$T/slowbin/sudo"
rc=0; t0=$SECONDS
( unset -f sudo; PATH=$T/slowbin:$PATH; VPN_PROBE_LIMIT=1; gluetun_probe c-gluetun wget -q --spider --timeout=8 https://github.com ) || rc=$?
(( rc == 124 && SECONDS - t0 < 10 )) || fail_ "a probe that does not answer is stopped at its limit (rc $rc, $((SECONDS - t0)) s)"; pass
! grep -nE 'sudo docker exec "\$(gcn|\(svc_cname gluetun\))" (wget|nslookup)' services/gluetun/*.sh || fail_ "every probe into gluetun that goes out is bounded (gluetun_probe)"; pass

echo "test-leak: $checks checks passed"
