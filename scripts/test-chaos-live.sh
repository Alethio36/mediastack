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

# a scenario that does not recover (the matrix, 22 Dec 2026: one stuck scenario cost a pass 8 of its 14): the moment kept,
# then — unattended only — the stack put back with up and the rest run, each line saying so; by hand, the box left as it is
ar=$(awk '/^await_recovery\(\)/,/^}/' scripts/chaos-live.sh)
o=$(awk '/snapshot "\$name"/ { print "snapshot" } /reset_stack "\$name"/ { print "reset" } /box is left as it is for you/ { print "left" }' <<<"$ar" | paste -sd' ')
[[ "$o" == "snapshot reset left" ]] && grep -q 'if (( UNATTENDED )); then reset_stack' <<<"$ar" || fail_ "not recovered: snapshotted first, then reset unattended or left by hand: $o"; pass
sn=$(awk '/^snapshot\(\)/,/^}/' scripts/chaos-live.sh)
grep -q 'mediastack.sh support --note' <<<"$sn" && grep -q "journalctl -u 'mediastack-\*' --since \"@\$SCEN_T0\"" <<<"$sn" && grep -q 'EVIDENCE/support-\$1.txt' <<<"$sn" \
    || fail_ "the moment it failed: a support bundle and mediastack's journal since the scenario began, into the evidence folder"; pass
rs=$(awk '/^reset_stack\(\)/,/^}/' scripts/chaos-live.sh)
grep -q 'mediastack.sh up' <<<"$rs" && grep -q 'RESET_AT=\$1' <<<"$rs" && grep -q 'stop=1' <<<"$rs" && grep -q 'up did not put the stack back either' <<<"$rs" \
    || fail_ "the reset: up, then back at the baseline (the rest run) or a finding of its own and a stop"; pass
grep -q 'pass() { echo "PASS \$\*\${RESET_AT:+ (after the reset at \$RESET_AT)}"; }' scripts/chaos-live.sh \
    && grep -q 'flunk() { echo "FAIL \$\*\${RESET_AT:+ (after the reset at \$RESET_AT)}"' scripts/chaos-live.sh || fail_ "after a reset, every line says so"; pass
grep -q 'SCEN_T0=\$EPOCHSECONDS' <(sed -n '/^for s in "\${want\[@\]}"; do/,/^done/p' scripts/chaos-live.sh) || fail_ "each scenario's start kept, for its journal"; pass
grep -q 'MSMATRIX_EVIDENCE=\$ev' scripts/matrix.sh && grep -q "journalctl -u 'mediastack-\*' --since \"@\$t0\"" scripts/matrix.sh \
    || fail_ "the matrix: its pass folder given to chaos-live, and the pass's journal kept on a problem"; pass

# the matrix's known list reaches it: a fresh install's by-design FAIL lines never count against a scenario
# (the matrix, 23 Dec 2026: radarr-4k's "No indexers available" after gluetun-restart failed a pass)
rc=0; PATH="$T/bin:$PATH" scripts/chaos-live.sh --test-box --unattended --known "$T/no-such-file" gluetun-restart > "$T/out" 2>&1 < /dev/null || rc=$?
[[ "$rc" == 2 && "$(cat "$T/out")" == *"--known needs a readable file"* && ! -e "$T/sudo" ]] || fail_ "--known unreadable: refused, nothing run: rc=$rc $(cat "$T/out")"; pass
eval "$(awk '/^known_out\(\)/,/\}$/' scripts/chaos-live.sh | sed -n 1p)"
in=$'FAIL radarr-4k: No indexers available with RSS sync enabled\nFAIL jellyfin: not answering'
KNOWN_PATS='No indexers (available|enabled)|^FAIL doctor: [0-9]+ problem'
[[ "$(known_out <<<"$in")" == "FAIL jellyfin: not answering" ]] || fail_ "a known line left out, the rest kept: $(known_out <<<"$in")"; pass
# shellcheck disable=SC2034  # read by known_out, eval'd above
KNOWN_PATS=""
[[ "$(known_out <<<"$in")" == "$in" ]] || fail_ "no --known: every line kept"; pass
grep -q '| known_out | sort -u' <(sed -n '/^fails_of() {/,/^}/p' scripts/chaos-live.sh) || fail_ "doctor's lines pass through known_out, baseline and after alike"; pass
grep -q 'chaos-live.sh" --test-box --unattended --known "\$OUT/known.txt"' scripts/matrix.sh || fail_ "the matrix passes its known list to chaos-live"; pass

# the gate check is the portal's: with SIGNIN=none a tool's own sign-in page answers 200 (13-upstream, 23 Dec 2026: OliveTin)
idn=$(sed -n '/^sc_internet_down() {/,/^}/p' scripts/chaos-live.sh)
o=$(awk '/signin_is authentik/ { print "portal?" } /gate_refuses/ { print "gate" }' <<<"$idn" | paste -sd' ')
[[ "$o" == "portal? gate" ]] && grep -q 'if ! signin_is authentik; then note' <<<"$idn" || fail_ "internet-down: the gate checked only with the portal on, a note otherwise: $o"; pass
grep -q 'signin_is authentik ||' <(sed -n '/^sc_portal_db_hang() {/,/^}/p' scripts/chaos-live.sh) || fail_ "portal-db-hang: skipped without the portal"; pass

# a scheduled job that fired while a scenario had something broken (the 03:30 manifest in nas-empty, 04 and g10, 23 Dec 2026):
# its failed unit is the outage seen, not the stack failing to recover — one that failed before the scenario still counts
eval "$(sed -n '/^during_drop() {/,/^}/p; /^said_during() {/,/^}/p' scripts/chaos-live.sh)"
work=$(mktemp -d)
# shellcheck disable=SC2034  # read by during_drop, eval'd above
SCEN_T0=2000
systemctl() { case "$5" in mediastack-manifest.service) echo "@3000" ;; mediastack-backup.service) echo "@1000" ;; esac; }
note() { echo "NOTE $*"; }
in=$'FAIL systemd: mediastack-manifest.service failed\nFAIL systemd: mediastack-backup.service failed\nFAIL jellyfin: not answering'
[[ "$(during_drop <<<"$in")" == $'FAIL systemd: mediastack-backup.service failed\nFAIL jellyfin: not answering' ]] \
    || fail_ "during_drop: the unit whose failed run began in the scenario left out, the rest kept: $(during_drop <<<"$in")"; pass
o=$(said_during); [[ "$o" == "NOTE mediastack-manifest ran while the scenario had something broken"* && ! -e "$work/during" ]] || fail_ "said_during: named once, then forgotten: $o"; pass
[[ -z "$(said_during)" ]] || fail_ "said_during: nothing dropped, nothing said"; pass
grep -q 'comm -13 <(echo "$baseline_fails") <(fails_of) | during_drop' <(sed -n '/^recovered() {/,/^}/p' scripts/chaos-live.sh) || fail_ "recovery's look drops them"; pass
[[ "$(grep -c 'said_during' <(sed -n '/^await_recovery() {/,/^}/p' scripts/chaos-live.sh))" == 2 ]] || fail_ "await_recovery names them, recovered or not"; pass
unset -f systemctl note; rm -rf "$work"
# a container that never started (an install that failed): its crash a finding, not the script's own error (g11, 24 Dec 2026)
grep -q 'CRASHED\[$c\]=$(sudo docker inspect -f .{{.State.StartedAt}}. "$c" 2>/dev/null) || { flunk "crash: $c is not there to crash' <(sed -n '/^crash() {/,/^}/p' scripts/chaos-live.sh) \
    || fail_ "crash: a missing container flunks, named"; pass

echo "OK chaos-live: $checks checks"
