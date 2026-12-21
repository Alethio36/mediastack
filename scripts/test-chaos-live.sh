#!/usr/bin/env bash
# test-chaos-live.sh — the parts of scripts/chaos-live.sh a CI box can prove
# (the outages themselves need a running stack):
#   * its firewall drop: the private ranges (the LAN, Docker's own, this host)
#     go on before anything is dropped, every source jumps to the one chain,
#     and nothing but that chain and DOCKER-USER is named
#   * it refuses to run without --test-box, an unknown scenario, and with no
#     terminal unless --unattended (the matrix's long run), before touching
#     anything (no sudo)
#   * cleanup undoes the share's stand-in (an empty folder bound over the data root)
#   * every scenario it lists has its function
#
#   scripts/test-chaos-live.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
checks=0
pass()  { checks=$((checks + 1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

rules=$(scripts/chaos-live.sh --rules 172.31.250.3/32 172.31.251.0/24)
drop=$(grep -n -- '-j DROP$' <<<"$rules" | cut -d: -f1 || true); [[ -n "$drop" ]] || fail_ "the chain drops nothing: $rules"; pass
for r in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.0/8; do
    n=$(grep -n -- "-d $r -j RETURN$" <<<"$rules" | cut -d: -f1 || true)
    [[ -n "$n" && "$n" -lt "$drop" ]] || fail_ "$r goes on before the drop: $rules"; pass
done
[[ "$(grep -c -- '-j DROP$' <<<"$rules")" == 1 ]] || fail_ "one drop, at the chain's end"; pass
for s in 172.31.250.3/32 172.31.251.0/24; do
    grep -qx -- "-I DOCKER-USER 1 -s $s -j MEDIASTACK-CHAOS" <<<"$rules" || fail_ "$s jumps to the chain from DOCKER-USER"; pass
done
bad=$(grep -vE -- '^-(N|A|I) (MEDIASTACK-CHAOS|DOCKER-USER)( |$)' <<<"$rules" || true)
[[ -z "$bad" ]] || fail_ "only its own chain and DOCKER-USER are touched: $bad"; pass

# this host's own way out cut (offline-update): the LAN and what is open (your SSH session) go on, nothing but its chain and OUTPUT named
out=$(scripts/chaos-live.sh --out-rules)
d=$(grep -n -- '-j DROP$' <<<"$out" | cut -d: -f1 || true); e=$(grep -n -- '--ctstate ESTABLISHED,RELATED -j RETURN$' <<<"$out" | cut -d: -f1 || true)
[[ -n "$d" && -n "$e" && "$e" -lt "$d" ]] || fail_ "what is already open goes on before the drop: $out"; pass
for r in 10.0.0.0/8 192.168.0.0/16 127.0.0.0/8; do n=$(grep -n -- "-d $r -j RETURN$" <<<"$out" | cut -d: -f1 || true); [[ -n "$n" && "$n" -lt "$d" ]] || fail_ "$r goes on before the drop"; pass; done
[[ -z "$(grep -vE -- '^-(N|A|I) (MEDIASTACK-CHAOS-OUT|OUTPUT)( |$)' <<<"$out" || true)" ]] && grep -qx -- '-I OUTPUT 1 -j MEDIASTACK-CHAOS-OUT' <<<"$out" \
    || fail_ "only its own chain and OUTPUT are touched: $out"; pass
grep -q 'undo_out_rules | ipt_apply' <(sed -n '/^cleanup() {/,/^}/p' scripts/chaos-live.sh) && grep -q 'systemctl start nfs-server' <(sed -n '/^cleanup() {/,/^}/p' scripts/chaos-live.sh) \
    && grep -q 'rm -f "$filled"' <(sed -n '/^cleanup() {/,/^}/p' scripts/chaos-live.sh) || fail_ "cleanup undoes the cut, the stopped NFS server and the fill"; pass

# refusals, before anything: a sudo stub records any call
mkdir "$T/bin"; printf '#!/bin/sh\necho "$@" >> %q\nexit 1\n' "$T/sudo" > "$T/bin/sudo"; chmod +x "$T/bin/sudo"
rc=0; PATH="$T/bin:$PATH" scripts/chaos-live.sh > "$T/out" 2>&1 < /dev/null || rc=$?
[[ "$rc" == 2 && "$(cat "$T/out")" == *"--test-box"* && ! -e "$T/sudo" ]] || fail_ "without --test-box: refused (exit 2), nothing run: rc=$rc $(cat "$T/out")"; pass
rc=0; PATH="$T/bin:$PATH" scripts/chaos-live.sh --test-box no-such-thing > "$T/out" 2>&1 < /dev/null || rc=$?
[[ "$rc" == 2 && "$(cat "$T/out")" == *"no scenario 'no-such-thing'"* && ! -e "$T/sudo" ]] || fail_ "an unknown scenario: refused, nothing run: rc=$rc $(cat "$T/out")"; pass
# no terminal: refused, unless --unattended (the matrix's long run), which still refuses an unknown scenario first
rc=0; PATH="$T/bin:$PATH" scripts/chaos-live.sh --test-box gluetun-restart > "$T/out" 2>&1 < /dev/null || rc=$?
[[ "$rc" == 2 && "$(cat "$T/out")" == *"run it in a terminal"*"--unattended"* && ! -e "$T/sudo" ]] || fail_ "no terminal: refused, --unattended named: rc=$rc $(cat "$T/out")"; pass
rc=0; PATH="$T/bin:$PATH" scripts/chaos-live.sh --test-box --unattended no-such-thing > "$T/out" 2>&1 < /dev/null || rc=$?
[[ "$rc" == 2 && "$(cat "$T/out")" == *"no scenario 'no-such-thing'"* && ! -e "$T/sudo" ]] || fail_ "--unattended: an unknown scenario still refused, nothing run: rc=$rc $(cat "$T/out")"; pass
# what a scenario breaks is undone on any exit: the share's empty stand-in unbound, as the firewall's chain is removed
grep -q 'sudo umount "$bound"' <(sed -n '/^cleanup() {/,/^}/p' scripts/chaos-live.sh) || fail_ "cleanup unbinds the share's stand-in"; pass

# a crash is the process killed from the host: `docker kill` is a stop by hand, which Docker's restart policy honours (found live, 21 Dec 2026: Pi-hole never came back)
! grep -nE '^[^#]*docker (container )?kill' scripts/chaos-live.sh || fail_ "a scenario crashes a container with docker kill — use crash()"; pass

read -ra scen <<<"$(sed -n 's/^SCENARIOS=(\(.*\))$/\1/p' scripts/chaos-live.sh)"
(( ${#scen[@]} >= 5 )) || fail_ "the scenarios were not read"; pass
for s in "${scen[@]}"; do
    grep -q "^sc_${s//-/_}() {" scripts/chaos-live.sh || fail_ "scenario $s has no sc_${s//-/_}"; pass
done

echo "OK chaos-live: $checks checks"
