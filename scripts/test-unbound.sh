#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-unbound.sh — Unbound, the VPN'd apps' resolver inside the tunnel
# (services/unbound, services/gluetun):
#   * its servers for DNS over TLS: address#tls-name, tidy, public, IPv4
#   * its config: loopback alone, no IPv6, DNSSEC; recursive has no forward
#     zone, tls every server over TLS with its name (853 unless said);
#     written while it is enabled, removed when not, byte-stable
#   * gluetun asks it on loopback while it is enabled, never otherwise; up
#     refuses a tls list it cannot use
#   * leak-test: the plain upstream allowed only as Unbound on loopback; its
#     mount, its address, its TLS checked; recursion proven by the exit
#   * the gate: a part of the tunnel, never held by it — started, re-made in
#     the live namespace, removed when gluetun is recreated
#   * before anything VPN'd starts it resolves; why not, when a provider
#     answers or blocks plain DNS (recursive); its config's hash on it, so a
#     changed config recreates it, and leak-test holds the two equal
#   * doctor: it resolves, refuses broken signatures, and gluetun asks it
#   * the answers file: its mode and servers checked
# Sources the real entrypoint (minus its last line, main "$@"); docker and
# compose are stubs — no network.
#
#   scripts/test-unbound.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status


LOCAL_DIR=$T/local; STATE_DIR=$LOCAL_DIR/state; PROVIDER_FILE=$LOCAL_DIR/vpn-provider.yml; ENV_FILE=$T/.env; CUSTOM_DIR=$T/custom
UNBOUND_CONF_FILE=$LOCAL_DIR/unbound.conf
mkdir -p "$STATE_DIR"; : > "$ENV_FILE"
repo_owned() { :; }
env_defaults_load
setenv() { : > "$ENV_FILE"; local kv; for kv in "$@"; do env_set "${kv%%=*}" "${kv#*=}"; done; }

# ---- the servers for DNS over TLS ----
[[ "$(unbound_tls_tidy ' 194.242.2.2#dns.mullvad.net , 9.9.9.9@8853#dns.quad9.net,194.242.2.2#dns.mullvad.net,, ')" == "194.242.2.2#dns.mullvad.net,9.9.9.9@8853#dns.quad9.net" ]] \
    || fail_ "tidy: no space, each once"; pass
[[ -z "$(unbound_tls_problem '194.242.2.2#dns.mullvad.net,9.9.9.9@8853#dns.quad9.net')" ]] || fail_ "a public address with its name, a port when not 853: taken"; pass
for bad in "dns.mullvad.net" "194.242.2.2" "194.242.2.2#localhost" "2a07:e340::2#dns.mullvad.net" "194.242.2.2@99999#dns.mullvad.net"; do
    [[ -n "$(unbound_tls_problem "$bad")" ]] || fail_ "'$bad' refused"; pass
done
for priv in 10.64.0.1 172.16.5.5 192.168.1.1 100.64.0.7 127.0.0.1 169.254.1.1 0.1.2.3 224.0.0.1; do
    [[ "$(unbound_tls_problem "$priv#x.example")" == *"is not a public address"* ]] || fail_ "$priv refused: not public ($(unbound_tls_problem "$priv#x.example"))"; pass
done
[[ "$(unbound_tls_problem '')" == "no server named"* ]] || fail_ "none: refused"; pass
setenv UNBOUND_MODE=tls 'UNBOUND_TLS_SERVERS=9.9.9.9#dns.quad9.net, 1.1.1.1#one.one.one.one'
[[ "$(unbound_problems)" == *"write it as 9.9.9.9#dns.quad9.net,1.1.1.1#one.one.one.one"* ]] || fail_ "up: an untidy list refused, tidy one given: $(unbound_problems)"; pass
setenv UNBOUND_MODE=tls; [[ "$(unbound_problems)" == *"no server named"* ]] || fail_ "up: tls with no server refused"; pass
setenv UNBOUND_MODE=recursive 'UNBOUND_TLS_SERVERS=junk'; [[ -z "$(unbound_problems)" ]] || fail_ "recursive: the servers are not read"; pass

# ---- its config ----
setenv COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=recursive
c=$(unbound_conf_render)
grep -qx '    interface: 127.0.0.1@5335' <<<"$c" && grep -qx '    do-ip6: no' <<<"$c" && grep -qx '    trust-anchor-file: "/var/unbound/root.key"' <<<"$c" \
    && ! grep -q 'auto-trust-anchor' <<<"$c" \
    && grep -qx '    qname-minimisation: yes' <<<"$c" && grep -qx '    access-control: 127.0.0.0/8 allow' <<<"$c" \
    && grep -qx '    log-servfail: yes' <<<"$c" && grep -qx '    val-log-level: 2' <<<"$c" \
    || fail_ "loopback alone, no IPv6, DNSSEC from a fixed key (nothing probed at start, before gluetun's firewall), each server told only its part: $c"; pass
grep -A2 '^    depends_on:' services/unbound/compose.yml | grep 'condition: service_started' >/dev/null \
    || fail_ "started with gluetun, not once healthy: gluetun's DNS asks it as the tunnel comes up (its block lists)"; pass
[[ "$(grep -c '^ *interface:' <<<"$c")" == 1 ]] && ! grep -q 'forward-zone' <<<"$c" || fail_ "recursive: one interface, no forward zone"; pass
setenv COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=tls UNBOUND_TLS_SERVERS=194.242.2.2#dns.mullvad.net,9.9.9.9@8853#dns.quad9.net
c=$(unbound_conf_render)
grep -qx '    forward-tls-upstream: yes' <<<"$c" && grep -qx '    forward-addr: 194.242.2.2@853#dns.mullvad.net' <<<"$c" && grep -qx '    forward-addr: 9.9.9.9@8853#dns.quad9.net' <<<"$c" \
    || fail_ "tls: every name to the servers, over TLS, 853 unless said: $c"; pass
unbound_conf_gen; [[ -f "$UNBOUND_CONF_FILE" && "$(stat -c %a "$UNBOUND_CONF_FILE")" == 644 ]] || fail_ "written 0644 while enabled"; pass
t0=$(stat -c %Y "$UNBOUND_CONF_FILE"); sleep 1; unbound_conf_gen; [[ "$(stat -c %Y "$UNBOUND_CONF_FILE")" == "$t0" ]] || fail_ "byte-stable: unchanged, not rewritten"; pass
sum=$(unbound_conf_sum); [[ "$sum" =~ ^[0-9a-f]{16}$ ]] || fail_ "its config's hash: $sum"; pass
[[ "$(unbound_overlay_stanza)" == $'  unbound:\n    labels:\n      mediastack.unbound-conf: "'"$sum"'"' ]] || fail_ "the overlay labels it with its config's hash: a changed config recreates it — $(unbound_overlay_stanza)"; pass
grep -q 'unbound_overlay_stanza   #' services/gluetun/vpn.sh || fail_ "vpn_gen writes the stanza into the overlay"; pass
unbound_conf_gen gluetun,sonarr; [[ ! -e "$UNBOUND_CONF_FILE" ]] || fail_ "removed while it is not enabled (the profiles vpn_gen is given)"; pass
[[ -z "$(unbound_overlay_stanza)" ]] || fail_ "off: no stanza"; pass
grep -q '../../local/unbound.conf:/etc/unbound/unbound.conf:ro' services/unbound/compose.yml && grep -q 'network_mode: "service:gluetun"' services/unbound/compose.yml \
    && grep -q 'mediastack.tunnel: "true"' services/unbound/compose.yml || fail_ "its fragment: the config read-only, in gluetun's namespace, a part of the tunnel"; pass
grep -q 'unbound_conf_gen "${1:-}"' services/gluetun/vpn.sh || fail_ "vpn_gen writes its config before anything renders it to start"; pass

# ---- gluetun asks it ----
[[ "$(unbound_gluetun_env gluetun,unbound)" == $'DNS_UPSTREAM_RESOLVER_TYPE\tplain\nDNS_UPSTREAM_PLAIN_ADDRESSES\t127.0.0.1:5335\nHEALTH_TARGET_ADDRESSES\t1.1.1.1:443,8.8.8.8:443' ]] \
    || fail_ "enabled: gluetun's upstream is Unbound on loopback, its health check by address (it needs no DNS: Unbound starts once gluetun is healthy)"; pass
[[ -z "$(unbound_gluetun_env gluetun,sonarr)" ]] || fail_ "not enabled: gluetun keeps its resolvers"; pass
setenv VPN_PROVIDER=nordvpn WIREGUARD_PRIVATE_KEY=wOEI9rqqbDwnN8/Bpp22sVz48T71vJ4fYmFWujulwUU= COMPOSE_PROFILES=gluetun,unbound
vpn_provider_gen gluetun,unbound
grep -qx '      DNS_UPSTREAM_RESOLVER_TYPE: "plain"' "$PROVIDER_FILE" && grep -qx '      DNS_UPSTREAM_PLAIN_ADDRESSES: "127.0.0.1:5335"' "$PROVIDER_FILE" \
    && grep -qx '      HEALTH_TARGET_ADDRESSES: "1.1.1.1:443,8.8.8.8:443"' "$PROVIDER_FILE" || fail_ "the provider file points gluetun at Unbound: $(cat "$PROVIDER_FILE")"; pass
vpn_provider_gen gluetun; ! grep -qE 'DNS_UPSTREAM|HEALTH_TARGET' "$PROVIDER_FILE" || fail_ "turned off: gluetun asks its resolvers again"; pass
setenv VPN_PROVIDER=nordvpn WIREGUARD_PRIVATE_KEY=wOEI9rqqbDwnN8/Bpp22sVz48T71vJ4fYmFWujulwUU= COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=tls VPN_DNS_RESOLVERS=opennic
p=$(vpn_provider_problems); [[ "$p" == *"UNBOUND_TLS_SERVERS: no server named"* && "$p" != *opennic* ]] || fail_ "up: Unbound's servers checked, gluetun's unused resolvers not: $p"; pass

# ---- leak-test ----
UB_MOUNT="$UNBOUND_CONF_FILE false" UB_ENV=""
sudo() {
    case "$*" in
        "docker inspect mediastack-gluetun") printf '[{"HostConfig":{"Dns":["127.0.0.1"]},"Config":{"Env":[%s]}}]' "$UB_ENV" ;;
        "docker inspect mediastack-unbound") printf '[{"Mounts":[{"Destination":"/etc/unbound/unbound.conf","Source":"%s","RW":%s}],"Config":{"Labels":{"mediastack.unbound-conf":"%s"}}}]' "${UB_MOUNT% *}" "${UB_MOUNT#* }" "${UB_SUM-$(unbound_conf_sum)}" ;;
        *resolv.conf*) return 0 ;;
    esac
}
svc_cname() { echo "mediastack-$1"; }
dnscfg() { lt_reset; lt_dns_config mediastack-gluetun > "$T/out" 2>&1; }
setenv COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=recursive; unbound_conf_gen
UB_ENV='"DNS_UPSTREAM_RESOLVER_TYPE=plain","DNS_UPSTREAM_PLAIN_ADDRESSES=127.0.0.1:5335"'
dnscfg; [[ $(lt_exit_code) == 0 ]] && grep -q 'gluetun asks Unbound on loopback (127.0.0.1:5335)' "$T/out" && grep -q 'Unbound listens on loopback alone' "$T/out" \
    || fail_ "Unbound on loopback: PASS, its address checked — $(cat "$T/out")"; pass
setenv COMPOSE_PROFILES=gluetun
dnscfg; [[ $(lt_exit_code) == 1 ]] && grep -q "upstream is 'plain'" "$T/out" || fail_ "the same upstream with Unbound off: FAIL — $(cat "$T/out")"; pass
setenv COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=recursive
UB_ENV='"DNS_UPSTREAM_RESOLVER_TYPE=plain","DNS_UPSTREAM_PLAIN_ADDRESSES=192.168.1.1:53"'
dnscfg; [[ $(lt_exit_code) == 1 ]] && grep -q 'plaintext upstreams set' "$T/out" || fail_ "another plain upstream with Unbound on: FAIL"; pass
UB_ENV='"DNS_UPSTREAM_RESOLVER_TYPE=plain","DNS_UPSTREAM_PLAIN_ADDRESSES=127.0.0.1:5335"' UB_MOUNT="$T/mine.conf true"
dnscfg; [[ $(lt_exit_code) == 1 ]] && grep -q "does not run mediastack's config read-only" "$T/out" || fail_ "a config of someone else's, or writable: FAIL — $(cat "$T/out")"; pass
UB_MOUNT="$UNBOUND_CONF_FILE false" UB_SUM=0123456789abcdef
dnscfg; [[ $(lt_exit_code) == 1 ]] && grep -q 'Unbound runs another config than local/unbound.conf (its label 0123456789abcdef' "$T/out" \
    || fail_ "running an older config than the file (it reads it at start): FAIL — $(cat "$T/out")"; pass
unset UB_SUM
sed -i 's/^    interface: .*/    interface: 0.0.0.0@5335/' "$UNBOUND_CONF_FILE"
dnscfg; [[ $(lt_exit_code) == 1 ]] && grep -q "Unbound listens on '0.0.0.0@5335'" "$T/out" || fail_ "listening beyond loopback: FAIL — $(cat "$T/out")"; pass
setenv COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=tls UNBOUND_TLS_SERVERS=194.242.2.2#dns.mullvad.net; unbound_conf_gen
dnscfg; [[ $(lt_exit_code) == 0 ]] && grep -q 'over TLS, each certificate checked against its name' "$T/out" || fail_ "tls as generated: PASS — $(cat "$T/out")"; pass
sed -i 's/#dns.mullvad.net$//' "$UNBOUND_CONF_FILE"
dnscfg; [[ $(lt_exit_code) == 1 ]] && grep -q 'without a name to check its certificate' "$T/out" || fail_ "a server with no name: FAIL"; pass
sed -i '/forward-tls-upstream/d' "$UNBOUND_CONF_FILE"
dnscfg; [[ $(lt_exit_code) == 1 ]] && grep -q 'forwards without TLS' "$T/out" || fail_ "no TLS: FAIL"; pass
# recursion: every resolver bash.ws saw is the tunnel's exit (its /24)
rec() { lt_reset; LT_EXIT_IP=${2-203.0.113.91}; lt_dns_recursion "$1" > "$T/out" 2>&1; }
setenv COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=recursive
rec '[{"ip":"203.0.113.88","asn":"AS60068 Datacamp"}]'; [[ $(lt_exit_code) == 0 ]] && grep -q 'Unbound resolves by itself' "$T/out" || fail_ "from the exit's /24: PASS — $(cat "$T/out")"; pass
rec '[{"ip":"203.0.113.88","asn":"AS60068 Datacamp"},{"ip":"103.86.96.100","asn":"AS136787 Tefincom"}]'
[[ $(lt_exit_code) == 2 ]] && grep -q '103.86.96.100 (AS136787 Tefincom) answered' "$T/out" || fail_ "another resolver: UNPROVEN, named (the provider answering) — $(cat "$T/out")"; pass
rec '[]' ''; [[ $(lt_exit_code) == 2 ]] && grep -q "exit address is unknown" "$T/out" || fail_ "no exit known: UNPROVEN"; pass
setenv COMPOSE_PROFILES=gluetun,unbound UNBOUND_MODE=tls; rec '[{"ip":"194.242.2.2","asn":"AS39351 Mullvad"}]'; [[ $(lt_exit_code) == 0 && ! -s "$T/out" ]] || fail_ "tls: no recursion to prove"; pass
grep -q 'lt_dns_recursion "$json"' services/gluetun/leak.sh || fail_ "the resolvers check runs it"; pass
unset -f sudo svc_cname

# ---- the gate: a part of the tunnel ----
RENDERED_JSON='{"services":{"gluetun":{},"unbound":{"network_mode":"service:gluetun","labels":{"mediastack.tunnel":"true"}},"sonarr":{"network_mode":"service:gluetun","labels":{}}}}'
render() { :; }
svc_enabled() { [[ " $ON " == *" $1 "* ]]; }; ON="gluetun unbound sonarr"
[[ "$(vpn_namespace_services | paste -sd' ' -)" == sonarr && "$(vpn_group | paste -sd' ' -)" == sonarr ]] || fail_ "the gate holds the VPN'd apps, never the tunnel's parts"; pass
[[ "$(vpn_tunnel_parts)" == unbound ]] || fail_ "the tunnel's parts: Unbound"; pass
ON="gluetun sonarr"; [[ -z "$(vpn_tunnel_parts)" ]] || fail_ "not enabled: none"; pass
LEAK_GATE=leak-gate; state_set "$LEAK_GATE" "a test"
leak_gate_guards up -d unbound || fail_ "the gate closed: Unbound may still start (the checks that reopen it need it)"; pass
! leak_gate_guards up -d sonarr || fail_ "the gate closed: a VPN'd app may not"; pass
state_del "$LEAK_GATE"
ON="gluetun unbound sonarr"
te() { # te STATE JOIN HEALTHY -> what vpn_tunnel_ensure did, and its status
    ( UST=$1 UJ=$2 UH=$3
      c_state() { [[ "$1" == mediastack-unbound ]] && echo "$UST" || echo running; }; c_id() { echo GID; }; c_netns() { echo NS; }
      vpn_join() { echo "$UJ"; }; svc_cname() { echo "mediastack-$1"; }
      DC() { echo "DC $*" >> "$T/te"; }; wait_verdict() { (( UH )) || { VERDICT_WHY[$1]="is unhealthy"; return 1; }; }
      info() { :; }; fail() { echo "FAIL $*" >> "$T/te"; }
      unbound_tunnel_ready() { echo READY >> "$T/te"; (( ${UR:-1} )); }
      : > "$T/te"; vpn_tunnel_ensure; echo "rc=$?" >> "$T/te" ) >/dev/null 2>&1
    sed 's/ —.*//' "$T/te" | paste -sd'|' -
}
[[ "$(te running ok 1)" == "READY|rc=0" ]] || fail_ "running in the live namespace, healthy, resolving: nothing done: $(te running ok 1)"; pass
[[ "$(te running stale 1)" == "DC up -d --force-recreate --no-deps unbound|READY|rc=0" ]] || fail_ "in a namespace gluetun left: made again there: $(te running stale 1)"; pass
[[ "$(te absent ok 1)" == "DC up -d --force-recreate --no-deps unbound|READY|rc=0" ]] || fail_ "not running: started: $(te absent ok 1)"; pass
[[ "$(UR=0 te running ok 1)" == "READY|rc=1" ]] || fail_ "healthy but resolving nothing: a failure (its own words), nothing VPN'd started: $(UR=0 te running ok 1)"; pass
[[ "$(te running ok 0)" == "FAIL unbound (part of the tunnel) is unhealthy|rc=1" ]] || fail_ "unhealthy: a failure, named: $(te running ok 0)"; pass
grep -q 'vpn_tunnel_ensure || die' mediastack.sh && [[ "$(grep -c 'vpn_tunnel_ensure || return 1' services/gluetun/gate.sh)" == 2 ]] \
    || fail_ "up, a gated start and the supervisor make sure of it before any check"; pass
grep -q 'DC rm -s -f "${run\[@\]}"' services/gluetun/gate.sh || fail_ "a recreated gluetun takes it with it (removed, made again)"; pass
grep -q '"service:gluetun" and $l\["mediastack.tunnel"\] != "true"' services/gluetun/vpn.sh || fail_ "vpn_gen leaves its restart policy: Docker restarts it with gluetun"; pass
unset -f render svc_enabled

# ---- it resolves, and why not: a provider that answers or blocks plain DNS ----
ROOT_OUT=""
ui() { ( sudo() { [[ "$*" == *"drill @198.41.0.4 example.com A"* ]] && printf '%s\n' "$ROOT_OUT"; return 0; }; svc_cname() { echo "mediastack-$1"; }; unbound_intercepted ) }
ROOT_OUT=$';; ->>HEADER<<- opcode: QUERY, rcode: NOERROR, id: 1\n;; flags: qr ; QUERY: 1, ANSWER: 0, AUTHORITY: 13, ADDITIONAL: 0'
[[ -z "$(ui)" ]] || fail_ "a root server's own answer (no ra, the .com servers): nothing in the way"; pass
ROOT_OUT=$';; ->>HEADER<<- opcode: QUERY, rcode: NOERROR, id: 2\n;; flags: qr rd ra ; QUERY: 1, ANSWER: 2, AUTHORITY: 0, ADDITIONAL: 0'
[[ "$(ui)" == answers ]] || fail_ "answered, recursion available (NordVPN, live 2 Dec 2026): the provider answers it"; pass
ROOT_OUT='Error: error sending query: Could not send or receive, because of network error'
[[ "$(ui)" == blocked ]] || fail_ "no answer: plain DNS blocked"; pass
ur() { # ur MODE RCODE INTERCEPTED -> unbound_tunnel_ready's status and what it said
    ( setenv "UNBOUND_MODE=$1"; RC=$2 IC=$3
      unbound_rcode() { echo "$RC"; }; unbound_intercepted() { echo "$IC"; }; sleep() { :; }; fail() { echo "FAIL $*"; }
      unbound_tunnel_ready; echo "rc=$?" ) 2>&1
}
[[ "$(ur recursive NOERROR '')" == "rc=0" ]] || fail_ "it resolves: ready"; pass
o=$(ur recursive SERVFAIL answers); [[ "$o" == *"unbound resolves nothing (nlnetlabs.nl: SERVFAIL) — your VPN provider answers plain DNS itself"*"UNBOUND_MODE=tls"*"rc=1" ]] || fail_ "recursive behind a provider that answers DNS: refused, the reason and the way round — $o"; pass
o=$(ur recursive '' blocked); [[ "$o" == *"(nlnetlabs.nl: no answer) — your VPN provider lets no plain DNS out"*"rc=1" ]] || fail_ "recursive, plain DNS blocked: said — $o"; pass
o=$(ur tls SERVFAIL answers); [[ "$o" == *"unbound resolves nothing (nlnetlabs.nl: SERVFAIL) — nothing VPN'd is started without DNS. its log says why"*"rc=1" && "$o" != *"plain DNS"* ]] \
    || fail_ "tls: no interception story (it does not apply), its log — $o"; pass

# ---- doctor ----
dr() { # dr GOOD-RCODE BROKEN-RCODE GLUETUN-UPSTREAM -> fails, and the lines said
    ( G=$1 B=$2 U=$3 D_FAILS=0
      sudo() { case "$*" in
          *"drill -p 5335 nlnetlabs.nl"*) echo ";; ->>HEADER<<- opcode: QUERY, rcode: $G, id: 1" ;;
          *"drill -p 5335 dnssec-failed.org"*) echo ";; ->>HEADER<<- opcode: QUERY, rcode: $B, id: 2" ;;
          *"docker inspect"*) echo "DNS_UPSTREAM_PLAIN_ADDRESSES=$U" ;;
      esac; }
      svc_cname() { echo "mediastack-$1"; }
      ok() { echo "OK $*"; }; d_fail() { D_FAILS=$((D_FAILS+1)); echo "FAIL $1"; }
      unbound_doctor; echo "fails=$D_FAILS" ) 2>&1
}
o=$(dr NOERROR SERVFAIL 127.0.0.1:5335); [[ "$o" == *"OK unbound: resolves"*"OK unbound: refuses a name whose DNSSEC"*"OK unbound: gluetun asks it"*"fails=0" ]] || fail_ "all well: three OKs — $o"; pass
o=$(dr NOERROR NOERROR 127.0.0.1:5335); [[ "$o" == *"FAIL unbound: dnssec-failed.org answered NOERROR, not SERVFAIL"*"fails=1" ]] || fail_ "no DNSSEC check: a failure — $o"; pass
o=$(dr SERVFAIL SERVFAIL 127.0.0.1:5335); [[ "$o" == *"FAIL unbound: nlnetlabs.nl did not resolve (SERVFAIL)"*"fails=1" && "$o" != *"refuses a name whose DNSSEC"* ]] \
    || fail_ "no resolution: one failure, and no DNSSEC pass from a resolver that refuses everything — $o"; pass
o=$(dr NOERROR SERVFAIL ""); [[ "$o" == *"FAIL unbound: gluetun does not ask it"*"fails=1" ]] || fail_ "gluetun not pointed at it: a failure — $o"; pass
grep -qE '^unbound_doctor\(\)' services/unbound/*.sh && grep -q 'declare -F "${s}_doctor"' <(awk '/^_doctor_apps\(\)/,/^}/' lib/doctor.sh) || fail_ "doctor runs it (unbound_doctor, found by its name)"; pass

# ---- the answers file ----
ua() { # ua "KEY=VALUE..." -> its refusals, then UNBOUND_ lines
    ( declare -gA ANSWER=(); local kv; for kv in "$@"; do ANSWER[${kv%%=*}]=${kv#*=}; done
      answer() { [[ -n "${ANSWER[$1]:-}" ]] && REPLY_VAL=${ANSWER[$1]}; }; answer_refused() { echo "REFUSED $*"; }
      setenv UNBOUND_MODE=recursive; unbound_from_answers; grep '^UNBOUND' "$ENV_FILE" | paste -sd' ' - )
}
[[ "$(ua UNBOUND_MODE=TLS UNBOUND_TLS_SERVERS='9.9.9.9#dns.quad9.net , 1.1.1.1#one.one.one.one')" == "UNBOUND_MODE=tls UNBOUND_TLS_SERVERS=9.9.9.9#dns.quad9.net,1.1.1.1#one.one.one.one" ]] \
    || fail_ "tls and its servers, recorded tidy: $(ua UNBOUND_MODE=TLS UNBOUND_TLS_SERVERS='9.9.9.9#dns.quad9.net , 1.1.1.1#one.one.one.one')"; pass
[[ "$(ua UNBOUND_MODE=tls)" == *"REFUSED UNBOUND_MODE=tls needs UNBOUND_TLS_SERVERS"* ]] || fail_ "tls with no servers: refused"; pass
[[ "$(ua UNBOUND_TLS_SERVERS=9.9.9.9#dns.quad9.net)" == *"REFUSED UNBOUND_TLS_SERVERS: only with UNBOUND_MODE=tls"* ]] || fail_ "servers with recursive: refused"; pass
[[ "$(ua UNBOUND_MODE=tls UNBOUND_TLS_SERVERS=10.64.0.1#x.example)" == *"REFUSED UNBOUND_TLS_SERVERS: '10.64.0.1#x.example': 10.64.0.1 is not a public address"* ]] || fail_ "a private server: refused"; pass
[[ "$(ua UNBOUND_MODE=fast)" == *"REFUSED UNBOUND_MODE=fast: recursive or tls"* ]] || fail_ "a mode it has not: refused"; pass
# behind a provider that answers plain DNS itself, recursive is refused before anything is installed (found live, 22 Dec 2026)
ub() { # ub PROVIDER "KEY=VALUE..." -> refusals and UNBOUND_ lines, the mode left unset (a fresh install)
    local prov=$1; shift
    ( declare -gA ANSWER=(); local kv; for kv in "$@"; do ANSWER[${kv%%=*}]=${kv#*=}; done
      answer() { [[ -n "${ANSWER[$1]:-}" ]] && REPLY_VAL=${ANSWER[$1]}; }; answer_refused() { echo "REFUSED $*"; }
      answers_any() { local k; for k in "$@"; do [[ -n "${ANSWER[$k]+set}" ]] && return 0; done; return 1; }
      setenv VPN_PROVIDER="$prov"; unbound_from_answers; grep '^UNBOUND' "$ENV_FILE" | paste -sd' ' - )
}
[[ "$(ub nordvpn)" == *"REFUSED UNBOUND_MODE left blank, so recursive (the default): recursive cannot work behind nordvpn"*"UNBOUND_MODE=tls and UNBOUND_TLS_SERVERS"* ]] || fail_ "NordVPN, the mode left at its default: refused, the cure named — $(ub nordvpn)"; pass
[[ "$(ub NordVPN UNBOUND_MODE=recursive)" == *"REFUSED UNBOUND_MODE=recursive: recursive cannot work behind NordVPN"* ]] || fail_ "NordVPN, recursive written: refused, in any case"; pass
[[ "$(ub nordvpn UNBOUND_MODE=tls UNBOUND_TLS_SERVERS=9.9.9.10#dns10.quad9.net)" != *REFUSED* ]] || fail_ "NordVPN with tls: taken"; pass
[[ "$(ub mullvad)" != *REFUSED* ]] || fail_ "a provider that lets plain DNS through: recursive taken"; pass
for p in "${UNBOUND_DNS_ANSWERING_PROVIDERS[@]}"; do [[ -d "services/gluetun/providers/$p" ]] || fail_ "$p: a provider folder of gluetun's"; done; pass
grep -q 'unbound_recursive_problem' <(awk '/^vpn_ask_dns\(\)/,/^}/' services/gluetun/questions.sh) && grep -q 'unbound_recursive_problem' <(awk '/^unbound_ask\(\)/,/^}/' services/unbound/unbound.sh) \
    && grep -q 'unbound_recursive_problem' <(awk '/^unbound_questions\(\)/,/^}/' services/unbound/unbound.sh) || fail_ "configure's questions refuse it too: the VPN step, enable unbound, quick"; pass

echo "test-unbound: $checks checks passed"
