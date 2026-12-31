#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-internet.sh — doctor's three checks of the internet (lib/doctor.sh,
# _doctor_internet), so a failure says where the break is (the matrix, 25 Dec
# 2026: without the VPN, nothing noticed every container cut off):
#   * the box (the host itself): fine is OK; down is a FAIL naming which part
#     failed (a name looked up, a connection by address)
#   * the stack, from inside a running stack container outside the VPN: one
#     with curl or wget is found (one with neither passed over, the VPN group
#     and gluetun never asked); cut off while the box is fine is a FAIL; cut
#     off with the box down is the box's (a warning, no second FAIL); no
#     container to ask from is said, never a pass
#   * a container without curl is asked with wget, and Docker's "not found"
#     for curl is left out of what is said
#   * a try that fails and one that then works is intermittent: a warning
#   * the tunnel's own check stays in the vpn section; doctor runs this one
#     before it
#
#   scripts/test-internet.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap 'rm -rf "$lib" "$T"' EXIT; trap - ERR

VPN_TRY_GAP=0
hr() { :; }; ok() { echo "OK $*"; }; info() { echo "INFO $*"; }; warn() { echo "WARN $*"; }; fail() { echo "FAIL $*"; }
oneline() { tr '\n' ' ' <<<"$1"; }
svc_enabled_managed() { printf '%s\n' $ENABLED; }
vpn_group() { printf '%s\n' $VPNG; }
vpn_off() { [[ -z "$VPNG" ]]; }
svc_cname() { echo "mediastack-$1"; }
c_state() { echo running; }
# the host: BOX up|down|flaky (down: the first try in $T/box-tries fails, flaky: only the first)
net_box_probe() { local n; n=$(( $(cat "$T/box-tries" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/box-tries"
    case "$BOX" in up) return 0 ;; flaky) (( n > 1 )) ;; *) echo "Could not resolve host"; return 6 ;; esac; }
getent() { return 2; }
# the stack's resolvers and Docker's boot wait are test-dockerdns.sh's: here they would ask this machine's
# compose and systemd (CI red from the commit that put them in this check: compose absent, a systemd host)
dns_defaulted() { :; }; dockerwait_doctor() { :; }
# a container: TOOLS (who has a tool), STACK up|down|flaky; the probe's container in $T/asked
timeout() { shift 3; "$@"; }
sudo() { [[ "$1 $2" == "docker exec" ]] || return 9; local cn=$3 tool=$4 url=${*: -1}
    [[ " $TOOLS " == *" ${cn#mediastack-}:$tool "* ]] || { echo "OCI runtime exec failed: exec: \"$tool\": executable file not found in \$PATH"; return 127; }
    [[ "$url" != http://127.0.0.1:9 ]] || return 7
    echo "${cn#mediastack-}" >> "$T/asked"
    local n; n=$(( $(cat "$T/stack-tries" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/stack-tries"
    case "$STACK" in up) return 0 ;; flaky) (( n > 1 )) ;; *) echo "Connection timed out"; return 28 ;; esac; }
run() { rm -f "$T"/*-tries "$T/asked"; _doctor_internet 2>&1; }

ENABLED="gluetun jellyfin kavita qbittorrent radarr" VPNG="qbittorrent" TOOLS="gluetun:wget qbittorrent:curl kavita:curl radarr:curl"
BOX=up STACK=up
o=$(run)
[[ "$o" == *"OK this box reaches the internet"* && "$o" == *"OK the stack reaches the internet (asked from kavita)"* && "$o" != *FAIL* && "$o" != *WARN* ]] \
    || fail_ "all fine: the box and the stack, each OK: $o"; pass
[[ "$(sort -u "$T/asked")" == kavita ]] || fail_ "asked from the first outside the VPN with a tool — jellyfin has none, gluetun and the VPN group never: $(cat "$T/asked")"; pass
[[ "$o" == *"the tunnel: checked in the vpn section"* ]] || fail_ "the tunnel's own check named where it is: $o"; pass

# the stack cut off, the box fine: Docker's way out (internet-down, the matrix)
BOX=up STACK=down; o=$(run)
[[ "$o" == *"FAIL the stack does not reach the internet, though this box does (asked from kavita in 3 tries: Connection timed out"* && "$o" == *"Docker's way out is broken"* ]] \
    || fail_ "the stack cut off: a FAIL that says Docker's way out: $o"; pass
[[ "$(cat "$T/stack-tries")" == 3 ]] || fail_ "tried VPN_TRIES times before failing: $(cat "$T/stack-tries")"; pass

# the box down: its own FAIL, and the stack's is explained by it, not a second FAIL
BOX=down STACK=down; o=$(run)
[[ "$o" == *"FAIL this box does not reach the internet in 3 tries"*"a name does not resolve, a connection by address fails too"* ]] \
    || fail_ "the box down: a FAIL naming which part failed: $o"; pass
[[ "$(grep -c '^FAIL' <<<"$o")" == 1 && "$o" == *"WARN the stack does not reach the internet either"*"explains it"* ]] \
    || fail_ "the box down: one FAIL, the stack's said as explained by it: $o"; pass

# the box down marks the run offline: later checks that only fail with it say so (the unplug test, 30 Dec 2026)
[[ "$(DOCTOR_OFFLINE=0; BOX=down STACK=down; run >/dev/null; echo "$DOCTOR_OFFLINE")" == 1 && "$(DOCTOR_OFFLINE=0; BOX=up STACK=up; run >/dev/null; echo "$DOCTOR_OFFLINE")" == 0 ]] \
    || fail_ "the box down marks the run offline; up does not"; pass
o=$( DOCTOR_OFFLINE=1; d_fail() { echo "FAIL $1"; }; vpn_egress_why mediastack-gluetun https://github.com "no reply" 2>&1 )
[[ "$o" == "WARN no egress through the tunnel either (https://github.com) — this box reaches no internet (above), which explains it" ]] \
    || fail_ "offline: the tunnel's egress explained by the box, no second FAIL, no probes: $o"; pass
o=$( DOCTOR_OFFLINE=1; script_behind() { SB_STATE=unknown SB_WHY="git fetch failed: Could not resolve host" SB_AHEAD=0; }; _doctor_upstream 2>&1 )
[[ "$o" == "INFO mediastack could not check its branch — this box reaches no internet (above), which explains it" ]] || fail_ "offline: the branch check explained, no warning: $o"; pass
o=$( DOCTOR_OFFLINE=0; script_behind() { SB_STATE=unknown SB_WHY="git fetch failed: auth" SB_AHEAD=0; }; _doctor_upstream 2>&1 )
[[ "$o" == "WARN mediastack could not check its branch: git fetch failed: auth" ]] || fail_ "online: the branch check's failure still a warning: $o"; pass

# intermittent: one failed try, then through
BOX=flaky STACK=flaky; o=$(run)
[[ "$o" == *"OK this box reaches"* && "$o" == *"WARN this box's way out is intermittent: 1 of 2 tries failed"* \
    && "$o" == *"WARN the stack's way out is intermittent: 1 of 2 tries from kavita failed"* && "$o" != *FAIL* ]] \
    || fail_ "a failed try, then through: OK and a warning, no FAIL: $o"; pass

# nothing to ask from: said, never a pass
TOOLS="gluetun:wget qbittorrent:curl" BOX=up STACK=up; o=$(run)
[[ "$o" == *"INFO the stack's way out: not checked — no running stack container outside the VPN has curl or wget"* && "$o" != *"OK the stack"* ]] \
    || fail_ "no container with a tool: not checked, said so: $o"; pass
# wget alone does
TOOLS="radarr:wget" BOX=up STACK=up; o=$(run)
[[ "$o" == *"OK the stack reaches the internet (asked from radarr)"* ]] || fail_ "a container with wget alone is asked: $o"; pass

# a container without curl: Docker's "not found" for it is no news, left out (g02, 27 Dec 2026)
TOOLS="radarr:wget" BOX=up STACK=down; o=$(run)
[[ "$o" == *"FAIL the stack does not reach the internet"*"asked from radarr in 3 tries: Connection timed out"* && "$o" != *"executable file not found"* ]] \
    || fail_ "curl absent: only wget's answer is said: $o"; pass

# no VPN: the tunnel has none, the stack's check is the one that sees a cut
ENABLED="jellyfin radarr" VPNG="" TOOLS="radarr:curl" BOX=up STACK=down; o=$(run)
[[ "$o" == *"FAIL the stack does not reach the internet"* && "$o" == *"the tunnel: none (VPN=off)"* ]] || fail_ "VPN=off: the cut seen, the tunnel said to be none: $o"; pass

# doctor runs it, before the vpn section
[[ " ${DOCTOR_SECTIONS[*]} " == *" internet vpn_backups "* ]] || fail_ "doctor runs the internet's checks right before the vpn section"; pass

echo "OK internet: $checks checks"
