#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables the sourced code reads (ENV_BACKUP_DIR, SCRIPT_SCHEMA, ENV_LOCK_WAIT, D_FAIL_LINES)
# test-exposure.sh — doctor's exposure section (lib/doctor.sh): on a host with
# an address the internet routes to, what listens on every interface is a FAIL
# (a code review, Dec 2026: Docker's published ports pass before ufw's rules).
#   * public addresses: a public IPv4 and a global IPv6 count; private,
#     CGNAT, loopback, link-local and ULA ones do not
#   * no public address: OK, whatever listens
#   * a public one: an app on every interface FAILs, naming it and its port;
#     one on 127.0.0.1 does not; the edge's 80 and 443 do not, the edge's
#     other ports do (NPM's admin); DNS on every interface is a FAIL of its
#     own; a service not enabled is not counted
#
#   scripts/test-exposure.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

# ---- which addresses are public ----
ip() { printf '%s\n' "$IP_OUT"; }   # ip -o addr show scope global, as the host would answer
IP_OUT='2: eth0    inet 192.168.1.5/24 brd 192.168.1.255 scope global eth0
2: eth0    inet 10.0.0.2/8 scope global eth0
3: wg0    inet 100.64.3.4/10 scope global wg0
4: docker0    inet 172.17.0.1/16 scope global docker0
2: eth0    inet6 fd12:3456::5/64 scope global
2: eth0    inet6 fe80::1/64 scope global'
[[ -z "$(host_public_addrs)" ]] || fail_ "private, CGNAT, Docker's, ULA and link-local addresses are not public: $(host_public_addrs)"; pass
IP_OUT='2: eth0    inet 203.0.113.7/24 scope global eth0
2: eth0    inet 172.32.0.1/16 scope global eth0
2: eth0    inet6 2001:db8::7/64 scope global'
[[ "$(host_public_addrs | tr '\n' ' ')" == "203.0.113.7 172.32.0.1 2001:db8::7 " ]] || fail_ "a public IPv4 (172.32 is outside 172.16/12) and a global IPv6 count: $(host_public_addrs | tr '\n' ' ')"; pass

# ---- the section ----
RENDERED_JSON='{"services":{
  "jellyfin":{"ports":[{"published":"8096","target":8096,"protocol":"tcp"}]},
  "kavita":{"ports":[{"host_ip":"127.0.0.1","published":"5000","target":5000,"protocol":"tcp"}]},
  "traefik":{"labels":{"mediastack.zone":"edge"},"ports":[{"published":"80","target":80,"protocol":"tcp"},{"published":"443","target":443,"protocol":"tcp"}]},
  "npm":{"labels":{"mediastack.zone":"edge"},"ports":[{"published":"81","target":81,"protocol":"tcp"}]},
  "pihole":{"ports":[{"published":"53","target":53,"protocol":"udp"},{"published":"53","target":53,"protocol":"tcp"}]},
  "seerr":{"ports":[{"published":"5055","target":5055,"protocol":"tcp"}]}}}'
render() { :; }
svc_enabled() { [[ "$1" != seerr ]]; }   # seerr rendered, not enabled
doctor_out() { ( D_FAILS=0; D_FAIL_LINES=(); _doctor_exposure; echo "fails=$D_FAILS" ) 2>&1; }

IP_OUT='2: eth0    inet 192.168.1.5/24 scope global eth0'
out=$(doctor_out)
[[ "$out" == *"no public address"* && "$out" == *"fails=0" ]] || fail_ "behind a router: OK, whatever listens: $out"; pass

IP_OUT='2: eth0    inet 203.0.113.7/24 scope global eth0'
out=$(doctor_out)
[[ "$out" == *"fails=2" ]] || fail_ "a public address: two FAILs (the apps, DNS): $out"; pass
apps=$(grep -m1 'listen on every interface' <<<"$out" || true)
[[ "$apps" == *"jellyfin 8096/tcp"* && "$apps" == *"npm 81/tcp"* && "$apps" == *"203.0.113.7"* ]] || fail_ "the apps' FAIL names each, its port and the address: $apps"; pass
[[ "$apps" != *kavita* && "$apps" != *"traefik"* && "$apps" != *seerr* ]] || fail_ "127.0.0.1, the edge's 80 and 443, and a service not enabled are not counted: $apps"; pass
[[ "$(grep -m1 'DNS answers' <<<"$out" || true)" == *"pihole 53/udp"*"pihole 53/tcp"* ]] || fail_ "DNS on every interface is a FAIL of its own: $out"; pass

RENDERED_JSON='{"services":{"traefik":{"labels":{"mediastack.zone":"edge"},"ports":[{"published":"443","target":443,"protocol":"tcp"}]},"kavita":{"ports":[{"host_ip":"127.0.0.1","published":"5000","target":5000}]}}}'
out=$(doctor_out)
[[ "$out" == *"nothing but the edge's 80 and 443"* && "$out" == *"fails=0" ]] || fail_ "a public address with only the edge open: OK: $out"; pass

echo "OK exposure: $checks checks"
