#!/usr/bin/env bash
# chaos-live.sh — break one thing the stack depends on, on a TEST BOX, and
# check that the stack (1) leaks nothing and opens nothing while it is broken,
# (2) says so (doctor shows a new FAIL), and (3) recovers ON ITS OWN once it
# is back — no command of yours — within RECOVER_MIN minutes (default 12: two
# of the 5-minute supervisor's runs, and room). Scenarios, each from and back
# to the baseline taken first (the containers' states, doctor's FAIL lines):
#   gluetun-restart  gluetun restarted: the VPN'd services sit in its old
#                    namespace — they reach nothing meanwhile; the supervisor
#                    (mediastack-leakcheck.timer) re-joins them
#   tunnel-drop      gluetun's traffic to the internet dropped for OUTAGE_MIN
#                    minutes (default 3): nothing the VPN'd services send gets
#                    out; gluetun reconnects by itself
#   internet-down    every stack network's traffic to the internet dropped for
#                    OUTAGE_MIN (the LAN and this host stay reachable)
#   portal-db-hang   the portal's database paused for OUTAGE_MIN: every gated
#                    tool, signed out, is still refused — never let through
#   app-crash        Radarr (else Sonarr) crashed (its process killed from the
#                    host — never `docker kill`, a stop by hand that Docker's
#                    restart policy honours): it comes back, and wire --verify
#                    finds its settings intact
#   nas-empty        the data root's share serving an empty folder (an empty
#                    folder bound over it: a NAS up, its pool not imported):
#                    within one 5-minute check every service that mounts it is
#                    stopped, Jellyfin too, and held; back, they start on their own
#   nas-reboot       the same, then Docker restarted (a boot before the NAS):
#                    Docker refuses every service that mounts it (its marker
#                    gone), starts the rest; the first check holds them; back,
#                    they start on their own
#   dns-down         Unbound and Pi-hole crashed (whichever is on): each started
#                    again by itself (Docker's restart policy, or the supervisor
#                    for Unbound in the tunnel), nothing left failed
#   docker-restart   Docker itself restarted: every container back, the VPN
#                    group through the leak gate
#   drift            a wired setting changed by hand in the app's own API (the
#                    download client turned off in Sonarr, else Radarr):
#                    wire --verify names it, wire puts it back
#   nas-hang         the share's NFS server stopped (a hard mount: reads wait):
#                    doctor finishes and names it — never hangs on it; the
#                    server back, everything back, nothing on the share lost
#   config-full      the config disk filled to 200 MiB free: doctor fails it, a
#                    backup refuses whole (no half restore point), the apps run
#                    on; freed, the next backup is whole
#   share-full       the share filled to 1 GiB free: doctor fails it, nothing
#                    on it touched; freed, everything back
#   offline-update   the internet gone — this host's own way out and the
#                    stack's (the LAN and your SSH go on): an update run
#                    recreates nothing, trash-sync fails loud; back online,
#                    both succeed
# The last four need the long run's own disks (scripts/matrix.sh --long makes
# a small config disk and a share of the box's own, and names them in
# MSMATRIX_CONFIG_DISK and MSMATRIX_EXPORT): without them they are skipped,
# said — except offline-update, which needs nothing.
# Recovered = every container back in its baseline state (none unhealthy),
# leak-test --local passes (with gluetun), and doctor's FAIL lines are no more
# than the baseline's. Whatever a scenario broke is undone on any exit (a
# trap: its firewall rules removed, a paused container unpaused) — it never
# undoes what the stack should undo itself.
#
#   scripts/chaos-live.sh --test-box [--unattended] [--known FILE] [SCENARIO...]   run (all by default); exit 1 if any failed
#   (--known: doctor FAIL patterns, one ERE a line, never counted against a scenario — the matrix passes its own)
#                                    (--unattended: no terminal — the install matrix's long run; a scenario
#                                    that does not recover is snapshotted (a support bundle, mediastack's
#                                    journal), then the stack is put back with up and the rest run, each line
#                                    saying so — by hand, the box is left as it is and the rest skipped)
#   scripts/chaos-live.sh --rules SRC...             print the firewall commands a drop of SRC uses
# Run it on the box, from the repo, in a terminal (tmux: it takes 30-60 min).
set -eEuo pipefail
trap 'echo "ERROR chaos-live stopped at line $LINENO (exit $?): $BASH_COMMAND" >&2' ERR
cd "$(dirname "${BASH_SOURCE[0]}")/.."
SCENARIOS=(gluetun-restart tunnel-drop internet-down portal-db-hang app-crash nas-empty nas-reboot dns-down docker-restart drift nas-hang config-full share-full offline-update)
OUTAGE_MIN=${OUTAGE_MIN:-3}; RECOVER_MIN=${RECOVER_MIN:-12}
CHAIN=MEDIASTACK-CHAOS
PRIVATE=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 127.0.0.0/8)

# ------------------------------------------------------------- the firewall --
# one chain of our own: the LAN and the private ranges go on, the rest is
# dropped; DOCKER-USER (Docker's own hook, before its rules) jumps to it for
# each source. Removed by name, so nothing else of the host's is touched.
drop_rules() { # drop_rules SRC... -> the iptables argument lines that drop SRC's traffic to the internet
    local r s
    echo "-N $CHAIN"
    for r in "${PRIVATE[@]}"; do echo "-A $CHAIN -d $r -j RETURN"; done
    echo "-A $CHAIN -j DROP"
    for s in "$@"; do echo "-I DOCKER-USER 1 -s $s -j $CHAIN"; done
}
undo_rules() { # -> the argument lines that remove every trace of the chain (from what iptables -S shows)
    local l
    while IFS= read -r l; do
        [[ "$l" == "-A DOCKER-USER "*" -j $CHAIN" ]] && echo "-D ${l#-A }"
    done < <(sudo iptables -S DOCKER-USER 2>/dev/null)
    if sudo iptables -S "$CHAIN" >/dev/null 2>&1; then echo "-F $CHAIN"; echo "-X $CHAIN"; fi
}
CHAIN_OUT=MEDIASTACK-CHAOS-OUT
out_rules() { # -> the argument lines that cut this host's own way out: the private ranges and what is already open (your SSH) go on
    local r
    echo "-N $CHAIN_OUT"
    for r in "${PRIVATE[@]}"; do echo "-A $CHAIN_OUT -d $r -j RETURN"; done
    echo "-A $CHAIN_OUT -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN"
    echo "-A $CHAIN_OUT -j DROP"
    echo "-I OUTPUT 1 -j $CHAIN_OUT"
}
undo_out_rules() { # -> the argument lines that remove every trace of it
    local l
    while IFS= read -r l; do [[ "$l" == "-A OUTPUT -j $CHAIN_OUT" ]] && echo "-D ${l#-A }"; done < <(sudo iptables -S OUTPUT 2>/dev/null)
    if sudo iptables -S "$CHAIN_OUT" >/dev/null 2>&1; then echo "-F $CHAIN_OUT"; echo "-X $CHAIN_OUT"; fi
}
ipt_apply() { local l a; while IFS= read -r l; do read -ra a <<<"$l"; sudo iptables "${a[@]}"; done; }

if [[ "${1:-}" == --rules ]]; then shift; drop_rules "$@"; exit 0; fi
if [[ "${1:-}" == --out-rules ]]; then out_rules; exit 0; fi
[[ "${1:-}" == --test-box ]] || { echo "ERROR it breaks the stack on purpose: --test-box (a box you can revert)" >&2; exit 2; }
shift
UNATTENDED=0 KNOWN_PATS=""
while [[ "${1:-}" == --* ]]; do
    case "$1" in
        --unattended) UNATTENDED=1; shift ;;
        # doctor's FAIL lines a fresh install has by design (the matrix's own list): never a scenario's doing
        --known) [[ -r "${2:-}" ]] || { echo "ERROR --known needs a readable file (got: ${2:-none})" >&2; exit 2; }
                 KNOWN_PATS=$(grep -vE '^[[:space:]]*(#|$)' "$2" || true); shift 2 ;;
        *) echo "ERROR unknown option: $1" >&2; exit 2 ;;
    esac
done
want=("$@"); (( ${#want[@]} )) || want=("${SCENARIOS[@]}")
for s in "${want[@]}"; do [[ " ${SCENARIOS[*]} " == *" $s "* ]] || { echo "ERROR no scenario '$s' (${SCENARIOS[*]})" >&2; exit 2; }; done
(( UNATTENDED )) || [[ -t 0 ]] || { echo "ERROR run it in a terminal (or --unattended, as the matrix's long run does)" >&2; exit 2; }

repo=$PWD
lib=$(mktemp "$repo/.chaos-live.XXXXXX")
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"; rm -f "$lib"
set -eE   # the entrypoint's own options, and ours again
[[ -f "$ENV_FILE" ]] || { echo "ERROR no .env — this checks an installed stack" >&2; exit 2; }
env_validate; RENDERED_JSON=""; render
sudo -v
# root's PATH, not yours: /usr/sbin is not on a user's PATH on Debian (found live, Dec 2026)
sudo sh -c 'command -v iptables' >/dev/null || { echo "ERROR iptables not found (as root) — sudo apt-get install iptables" >&2; exit 2; }
sudo iptables -S DOCKER-USER >/dev/null 2>&1 || { echo "ERROR no DOCKER-USER chain: Docker does not manage iptables here" >&2; exit 2; }

work=$(mktemp -d)
paused="" bound="" nfs_stopped="" filled=""
cleanup() { # what a scenario broke, undone — whatever happened (the entrypoint's exit hooks call it)
    undo_rules | ipt_apply 2>/dev/null || true
    undo_out_rules | ipt_apply 2>/dev/null || true
    [[ -z "$nfs_stopped" ]] || sudo systemctl start nfs-server 2>/dev/null || true
    [[ -z "$filled" ]] || sudo rm -f "$filled"
    [[ -z "$paused" ]] || sudo docker unpause "$paused" >/dev/null 2>&1 || true
    [[ -z "$bound" ]] || sudo umount "$bound" 2>/dev/null || true
    sudo rm -rf "$work"   # the share's stand-in holds what Docker made in it, root's
}
on_exit cleanup
sudo_keepalive   # the run outlasts sudo's 15 minutes: an undo must never wait for a password
trap 'exit 130' INT TERM
undo_rules | ipt_apply   # a run stopped hard (the box lost power) left its chain: gone before anything
undo_out_rules | ipt_apply

fails=0 stop=0 RESET_AT="" SCEN_T0=$EPOCHSECONDS
# after a reset (unattended), every later line says so: read it as run on a stack put back by `up`
pass() { echo "PASS $*${RESET_AT:+ (after the reset at $RESET_AT)}"; }
flunk() { echo "FAIL $*${RESET_AT:+ (after the reset at $RESET_AT)}"; fails=$((fails + 1)); }
note() { echo "  .. $*"; }
stamp() { date +%H:%M:%S; }

enabled() { jq -r '.services | keys[]' <<<"$RENDERED_JSON" | while read -r s; do svc_enabled "$s" && echo "$s"; done; return 0; }
states() { # every enabled service's container: name state health (sorted)
    local s c
    for s in $(enabled); do
        c=$(svc_cname "$s")
        printf '%s %s\n' "$c" "$(sudo docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}-{{end}}' "$c" 2>/dev/null || echo 'absent -')"
    done | sort
}
DOCTOR_MAX=${DOCTOR_MAX:-10}   # minutes: doctor takes ~1 on the test box; past this it hangs — a finding, never a wait (it waited 30 min on a hung database, Dec 2026)
known_out() { if [[ -n "$KNOWN_PATS" ]]; then grep -vE -f <(printf '%s\n' "$KNOWN_PATS"); else cat; fi; }   # stdin less the --known lines
fails_of() { # doctor's FAIL lines (sorted); a doctor that never finishes is one of them, what it waits on kept as evidence
    local pid t0=$SECONDS
    ./mediastack.sh doctor > "$work/doctor" 2>&1 & pid=$!
    while kill -0 "$pid" 2>/dev/null && (( SECONDS - t0 < DOCTOR_MAX * 60 )); do sleep 5; done
    if kill -0 "$pid" 2>/dev/null; then
        # what it is stuck on, before it goes: each of its processes, its state (D: waiting on a disk or a share) and the kernel call it waits in
        { echo "  .. doctor hangs — its processes, and what each waits on:"
          ps -eo pid,ppid,stat,wchan:28,etime,args --forest | awk -v p="$pid" 'NR == 1 { print; next } $1 == p || $2 in kids || $2 == p { kids[$1] = 1; print }' | sed 's/^/     /'
          echo "  .. its last lines:"; tail -n 3 "$work/doctor" | sed 's/^/     /'; } >&2
        pkill -KILL -P "$pid" 2>/dev/null || true; kill -KILL "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
        echo "FAIL doctor did not finish within ${DOCTOR_MAX} min (it hangs)"; return 0
    fi
    wait "$pid" 2>/dev/null || true
    grep '^FAIL' "$work/doctor" | grep -v '^FAIL doctor: ' | known_out | sort -u || true   # doctor exits 1 on a FAIL
}
egress() { # egress CONTAINER -> 0 when it reaches the internet (1.1.1.1 over HTTPS)
    sudo docker exec "$1" sh -c 'if command -v curl >/dev/null; then curl -sk -m 8 -o /dev/null https://1.1.1.1; else wget -q -T 8 -O /dev/null --no-check-certificate https://1.1.1.1; fi' >/dev/null 2>&1
}
declare -A CRASHED=()   # container -> when it had started, before its crash
crash() { # crash CONTAINER... — its process killed from the host, as a real crash: `docker kill` counts as a stop by hand, and Docker's restart policy then never brings it back (moby#47792)
    local c pid
    for c in "$@"; do
        # not there to crash (an install that never started it): a finding of its own, never this script's error
        CRASHED[$c]=$(sudo docker inspect -f '{{.State.StartedAt}}' "$c" 2>/dev/null) || { flunk "crash: $c is not there to crash (never started)"; continue; }
        pid=$(sudo docker inspect -f '{{.State.Pid}}' "$c")
        [[ "$pid" =~ ^[1-9][0-9]*$ ]] || { flunk "crash: $c has no process to kill"; continue; }
        sudo kill -KILL "$pid"
    done
}
came_back() { # came_back NAME — each crashed container started again since its crash: the crash took, and what brought it back was the stack's own (Docker's policy, or the supervisor for the VPN group)
    local c now
    for c in "${!CRASHED[@]}"; do
        now=$(sudo docker inspect -f '{{.State.StartedAt}}' "$c" 2>/dev/null || true)
        if [[ -n "$now" && "$now" != "${CRASHED[$c]}" ]]; then pass "$1: $c crashed and came back by itself"
        else flunk "$1: $c was not started again — the crash did not take, or nothing brought it back"; fi
    done
    CRASHED=()
}
vpnd() { local s; for s in qbittorrent deluge transmission; do svc_enabled "$s" && [[ "$(c_netmode "$(svc_cname "$s")")" == container:* ]] && { svc_cname "$s"; return 0; }; done; return 1; }

gate_refuses() { # every gated tool, signed out: never answered 200 by the tool -> 0; else names the first that was
    local domain s h code
    domain=$(env_get STACK_DOMAIN)
    for s in $(jq -r '.services | to_entries[] | select(.value.labels["mediastack.auth"] == "gate") | .key' <<<"$RENDERED_JSON"); do
        svc_enabled "$s" || continue
        h="$(svc_subdomain "$s").$domain"
        code=$(curl -sk --max-time 15 --resolve "$h:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$h/" 2>/dev/null || echo 000)
        [[ "$code" == 2* ]] && { echo "$s answered $code"; return 1; }
    done
    return 0
}

baseline_states=""; baseline_fails=""
recovered() { # -> 0 when back at the baseline; the reason in $why otherwise
    local now extra
    now=$(states)
    if [[ "$now" != "$baseline_states" ]]; then why="containers: $(diff <(echo "$baseline_states") <(echo "$now") | grep '^[<>]' | tr '\n' ' ')"; return 1; fi
    if svc_enabled gluetun && ! timeout -k 30 600 ./mediastack.sh leak-test --local > "$work/leak" 2>&1; then why="leak-test --local: $(grep -E '^(FAIL|UNPROVEN)' "$work/leak" | sed -n 1p)"; [[ -n "${why#leak-test --local: }" ]] || why="leak-test --local did not finish in 10 min"; return 1; fi
    extra=$(comm -13 <(echo "$baseline_fails") <(fails_of) | during_drop)
    [[ -z "$extra" ]] || { why="doctor: $(tr '\n' ' ' <<<"$extra")"; return 1; }
    return 0
}
# A timer of the stack's that fired while the scenario had something broken
# (the 03:30 manifest, the backup an hour after the update) fails as it
# should, and its unit stays failed until its next run: that is the outage
# seen, not the stack failing to recover. Dropped from recovery's look and
# named when the scenario ends (said_during); a unit whose failed run began
# before the scenario still counts. Runs in a pipeline: what it drops goes
# to a file, its stdout is only the lines kept.
during_drop() { # stdin: doctor's new FAIL lines -> the same, less the units whose failed run began inside this scenario
    local line u ts t
    while IFS= read -r line; do
        if [[ "$line" =~ FAIL\ systemd:\ (mediastack-[a-z0-9-]+)\.service\ failed ]]; then
            u=${BASH_REMATCH[1]}
            ts=$(systemctl show -p ExecMainStartTimestamp --value "$u.service" 2>/dev/null || true)
            t=$(date -d "$ts" +%s 2>/dev/null || echo 0)
            if (( t >= SCEN_T0 )); then echo "$u" >> "$work/during"; continue; fi
        fi
        printf '%s\n' "$line"
    done
}
said_during() { # each unit during_drop dropped, named once
    local u
    [[ -s "$work/during" ]] || return 0
    for u in $(sort -u "$work/during"); do note "$u ran while the scenario had something broken, and failed (as it should) — its next run clears it; not counted against recovery"; done
    rm -f "$work/during"
}
await_recovery() { # await_recovery SCENARIO — no command of ours: polled until back, or RECOVER_MIN passes
    local name=$1 t0=$SECONDS why=""
    while (( SECONDS - t0 < RECOVER_MIN * 60 )); do
        if recovered; then pass "$name: recovered on its own in $(( (SECONDS - t0) / 60 ))m$(( (SECONDS - t0) % 60 ))s"; said_during; return 0; fi
        sleep 30
    done
    flunk "$name: not recovered on its own after ${RECOVER_MIN} min — $why"
    said_during
    snapshot "$name"
    # the scenarios are called plainly (set -e holds in them): a finding is a flag, never a return code
    if (( UNATTENDED )); then reset_stack "$name"
    else note "what it needs is the finding; the box is left as it is for you to look at, and the next scenarios are skipped"; stop=1; fi
}
EVIDENCE=${MSMATRIX_EVIDENCE:-$work}   # the matrix's pass folder; by hand, this run's own
snapshot() { # snapshot SCENARIO — the moment it failed, before anything is put back: a support bundle and mediastack's units' journal since it began
    local b
    if timeout -k 30 600 ./mediastack.sh support --note "chaos-live: $1 did not recover" </dev/null > "$work/support.out" 2>&1 \
        && b=$(ls -t local/support/support-*.txt 2>/dev/null | sed -n 1p) && [[ -n "$b" ]]; then
        cp "$b" "$EVIDENCE/support-$1.txt" && note "the moment it failed: $EVIDENCE/support-$1.txt"
    else note "no support bundle for $1: $(grep -E '^(FAIL|ERROR)' "$work/support.out" | sed -n 1p)"; fi
    # shellcheck disable=SC2024  # the file is the operator's, written as them; only the journal needs root
    sudo journalctl -u 'mediastack-*' --since "@$SCEN_T0" --no-pager -o short-iso > "$EVIDENCE/journal-$1.log" 2>&1 || true
}
reset_stack() { # reset_stack SCENARIO — unattended: the stack put back the way a person would (up), then the next scenarios; it cannot be: stop
    note "unattended: putting the stack back with up — the scenarios after this run on it, and say so"
    timeout -k 60 1800 ./mediastack.sh up </dev/null > "$work/reset-up" 2>&1 || note "up: $(grep -E '^(FAIL|ERROR)' "$work/reset-up" | sed -n 1p)"
    local t0=$SECONDS why=""
    while (( SECONDS - t0 < RECOVER_MIN * 60 )); do
        if recovered; then note "the stack is back at its baseline after up ($(( (SECONDS - t0) / 60 ))m)"; RESET_AT=$1; return 0; fi
        sleep 30
    done
    flunk "$1: up did not put the stack back either, after ${RECOVER_MIN} min — $why"
    note "what it needs is the finding; the box is left as it is, and the next scenarios are skipped"
    stop=1
}
reported() { # reported SCENARIO — doctor, while it is broken, shows a FAIL the baseline did not
    local extra; extra=$(comm -13 <(echo "$baseline_fails") <(fails_of))
    if [[ "$extra" == *"did not finish within"* ]]; then flunk "$1: doctor hangs while it is broken — it must report, not wait"
    elif [[ -n "$extra" ]]; then pass "$1: doctor says so — $(sed -n 1p <<<"$extra")"
    else flunk "$1: doctor shows nothing new while it is broken"; fi
}

# ------------------------------------------------------------ the scenarios --
sc_gluetun_restart() {
    svc_enabled gluetun || { note "gluetun not enabled — skipped"; return 0; }
    local v; v=$(vpnd) || { note "no VPN'd torrent client — skipped"; return 0; }
    sudo docker restart "$(svc_cname gluetun)" >/dev/null
    sleep 20
    if egress "$v"; then flunk "gluetun-restart: $v reached the internet from gluetun's old namespace"; else pass "gluetun-restart: $v reaches nothing meanwhile"; fi
    await_recovery gluetun-restart
}
sc_tunnel_drop() {
    svc_enabled gluetun || { note "gluetun not enabled — skipped"; return 0; }
    local v ip t0 ips; v=$(vpnd) || { note "no VPN'd torrent client — skipped"; return 0; }
    ip=$(sudo docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(svc_cname gluetun)" | xargs -n1 | sed 's#$#/32#' | tr '\n' ' ')
    read -ra ips <<<"$ip"; drop_rules "${ips[@]}" | ipt_apply
    t0=$SECONDS; sleep 60
    if egress "$v"; then flunk "tunnel-drop: $v reached the internet with the tunnel down — a LEAK"; else pass "tunnel-drop: $v reaches nothing with the tunnel down"; fi
    reported tunnel-drop
    while (( SECONDS - t0 < OUTAGE_MIN * 60 )); do egress "$v" && { flunk "tunnel-drop: $v got out during the outage — a LEAK"; break; }; sleep 20; done
    undo_rules | ipt_apply
    await_recovery tunnel-drop
}
stack_subnets() { sudo docker network ls -q --filter name="^$NET_PREFIX" | xargs -r sudo docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | xargs -n1 | grep -v ':' | tr '\n' ' '; }
sc_internet_down() {
    local subs t0 nets
    subs=$(stack_subnets)
    [[ -n "$subs" ]] || { flunk "internet-down: no stack network found"; return 0; }
    read -ra nets <<<"$subs"; drop_rules "${nets[@]}" | ipt_apply
    t0=$SECONDS; sleep 60
    reported internet-down
    # the gate is the portal's: with none, each tool's own login guards it, and its page answers 200 with its sign-in form
    if ! signin_is authentik; then note "internet-down: no portal — the gate check skipped (each tool's own login guards it)"
    elif gate_refuses > "$work/gate"; then pass "internet-down: every gated tool still refuses a signed-out visit"
    else flunk "internet-down: the gate let one through — $(cat "$work/gate")"; fi
    while (( SECONDS - t0 < OUTAGE_MIN * 60 )); do sleep 20; done
    undo_rules | ipt_apply
    await_recovery internet-down
}
sc_portal_db_hang() {
    signin_is authentik || { note "no portal — skipped"; return 0; }
    local t0
    paused=$(svc_cname authentik-db); sudo docker pause "$paused" >/dev/null
    t0=$SECONDS; sleep 30
    if gate_refuses > "$work/gate"; then pass "portal-db-hang: every gated tool still refuses a signed-out visit"
    else flunk "portal-db-hang: the gate let one through — $(cat "$work/gate")"; fi
    reported portal-db-hang
    while (( SECONDS - t0 < OUTAGE_MIN * 60 )); do sleep 20; done
    sudo docker unpause "$paused" >/dev/null; paused=""
    await_recovery portal-db-hang
}
sc_app_crash() {
    local s
    for s in radarr sonarr ""; do [[ -n "$s" ]] && svc_enabled "$s" && break; done
    [[ -n "$s" ]] || { note "no Radarr or Sonarr — skipped"; return 0; }
    crash "$(svc_cname "$s")"
    await_recovery app-crash
    (( ! stop )) || return 0
    came_back app-crash
    if ./mediastack.sh wire --verify > "$work/verify" 2>&1; then pass "app-crash: $s's settings intact (wire --verify: no drift)"
    else flunk "app-crash: $s drifted after its crash — $(grep -E '^(::|FAIL)' "$work/verify" | sed -n 1p)"; fi
}

# the data root's share gone empty: an empty folder bound over it (cleanup unbinds it)
nas_empty_bind() { # -> the data root, an empty folder over it now; rc 1 (said) when nothing is held to it
    local dr; dr=$(env_get DATA_ROOT)
    [[ -n "$(env_get DATA_ROOT_ID)" ]] || { note "no marked data root — skipped" >&2; return 1; }
    [[ -n "$(lib_mount_services "$dr" all)" ]] || { note "nothing mounts the data root — skipped" >&2; return 1; }
    mkdir -p "$work/empty"; sudo mount --bind "$work/empty" "$dr"; bound=$dr
    echo "$dr"
}
await_held() { # await_held DATA-ROOT NAME — within one 5-minute check and a minute: none mounting it runs, the hold recorded
    local dr=$1 t0=$SECONDS running=""
    while (( SECONDS - t0 < 420 )); do
        # shellcheck disable=SC2034  # each look a fresh inspect (CACHE RULE at c_inspect)
        INSPECT_JSON=""
        running=$(lib_mount_services "$dr" | paste -sd' ' -)
        [[ -z "$running" && -n "$(libraries_held)" ]] && break
        sleep 20
    done
    if [[ -n "$running" ]]; then flunk "$2: still running after one check, its folder gone: $running"
    elif [[ -z "$(libraries_held)" ]]; then flunk "$2: nothing held — the check did not see the folder gone"
    else pass "$2: every service mounting the data root down and held ($(libraries_held | paste -sd' ' -))"; fi
}
sc_nas_empty() {
    local dr; dr=$(nas_empty_bind) || return 0
    bound=$dr
    await_held "$dr" nas-empty
    reported nas-empty
    sudo umount "$dr"; bound=""
    await_recovery nas-empty
}
sc_nas_reboot() {
    local dr up; dr=$(nas_empty_bind) || return 0
    bound=$dr
    sudo systemctl restart docker; sleep 60
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    up=$(lib_mount_services "$dr" | paste -sd' ' -)
    if [[ -n "$up" ]]; then flunk "nas-reboot: Docker started what mounts the data root with its marker gone: $up"
    else pass "nas-reboot: Docker refused every service that mounts the data root, started the rest"; fi
    await_held "$dr" nas-reboot
    sudo umount "$dr"; bound=""
    await_recovery nas-reboot
}
sc_dns_down() {
    local s c=()
    for s in unbound pihole; do svc_enabled "$s" && c+=("$(svc_cname "$s")"); done
    (( ${#c[@]} )) || { note "neither Unbound nor Pi-hole — skipped"; return 0; }
    crash "${c[@]}"
    # no "doctor says so" here: Docker restarts a crashed container in seconds, before any
    # look could see it down (found live, 21 Dec 2026) — that it came back is the proof
    await_recovery dns-down
    (( ! stop )) || return 0
    came_back dns-down
}
sc_docker_restart() {
    sudo systemctl restart docker
    await_recovery docker-restart
}
sc_drift() {
    local s key url dc id body
    for s in sonarr radarr ""; do [[ -n "$s" ]] && svc_enabled "$s" && break; done
    [[ -n "$s" ]] || { note "no Sonarr or Radarr — skipped"; return 0; }
    key=$(arr_key "$s"); url="$(arr_url "$s")/api/v3"
    dc=$(api GET "$url/downloadclient" "$key") || { flunk "drift: $s's download clients could not be read"; return 0; }
    id=$(jq -r 'first(.[] | select(.enable)) | .id // empty' <<<"$dc")
    [[ -n "$id" ]] || { note "$s has no download client on — skipped"; return 0; }
    body=$(jq -c --argjson id "$id" 'first(.[] | select(.id == $id)) | .enable = false' <<<"$dc")
    api PUT "$url/downloadclient/$id" "$key" "$body" >/dev/null || { flunk "drift: $s refused the change by hand"; return 0; }
    if ./mediastack.sh wire --verify > "$work/verify" 2>&1; then flunk "drift: wire --verify did not see $s's download client turned off"
    else pass "drift: wire --verify names it — $(grep -E 'would:' "$work/verify" | sed -n 1p | sed 's/^ *//')"; fi
    ./mediastack.sh wire "$s" > "$work/wire" 2>&1 || { flunk "drift: wire $s failed — $(grep -E '^FAIL' "$work/wire" | sed -n 1p)"; return 0; }
    if ./mediastack.sh wire --verify > "$work/verify" 2>&1; then pass "drift: wire put it back (wire --verify: no drift)"
    else flunk "drift: still drifting after wire — $(grep -E 'would:|^FAIL' "$work/verify" | sed -n 1p)"; fi
}

# ---- the long run's own disks (scripts/matrix.sh --long) ----
sentinel_put() { echo kept | sudo tee "$(env_get DATA_ROOT)/media/.msmatrix-sentinel" >/dev/null; }   # a file on the share, to prove nothing on it is lost
sentinel_kept() { # sentinel_kept NAME
    if sudo test -f "$(env_get DATA_ROOT)/media/.msmatrix-sentinel"; then pass "$1: nothing on the share lost"; else flunk "$1: a file on the share is gone"; fi
    sudo rm -f "$(env_get DATA_ROOT)/media/.msmatrix-sentinel"
}
fill_to() { # fill_to MOUNT BYTES-LEFT -> one file taking the rest (fallocate: a second, nothing written); its path in $filled
    local avail; avail=$(sudo df -B1 --output=avail "$1" | sed -n 2p | tr -d ' ')
    (( avail > $2 )) || { note "less than $(numfmt --to=iec-i --suffix=B "$2") free there already — skipped"; return 1; }
    filled="$1/.msmatrix-fill"; sudo fallocate -l $(( avail - $2 )) "$filled"
}
sc_nas_hang() {
    [[ -n "${MSMATRIX_EXPORT:-}" ]] || { note "no share of the box's own (scripts/matrix.sh --long makes one) — skipped"; return 0; }
    sentinel_put
    sudo systemctl stop nfs-server; nfs_stopped=1
    sleep 60
    reported nas-hang   # doctor must finish and name it: a hung share never hangs doctor
    sudo systemctl start nfs-server; nfs_stopped=""
    await_recovery nas-hang
    (( ! stop )) || return 0
    sentinel_kept nas-hang
}
sc_config_full() {
    [[ -n "${MSMATRIX_CONFIG_DISK:-}" ]] || { note "no small config disk (scripts/matrix.sh --long makes one) — skipped"; return 0; }
    local broot before after rc=0
    fill_to "$MSMATRIX_CONFIG_DISK" $(( 200 * 1024 * 1024 )) || return 0
    reported config-full
    broot=$(env_get BACKUP_ROOT); before=$(sudo find "$broot" -mindepth 1 -maxdepth 2 2>/dev/null | sort)
    ./mediastack.sh backup --note msmatrix > "$work/backup" 2>&1 || rc=$?
    after=$(sudo find "$broot" -mindepth 1 -maxdepth 2 2>/dev/null | sort)
    if (( rc )) && [[ "$before" == "$after" ]]; then pass "config-full: the backup refused whole — $(grep -E '^(ERROR|FAIL)' "$work/backup" | sed -n 1p)"
    elif (( rc )); then flunk "config-full: the backup failed but left something behind: $(comm -13 <(echo "$before") <(echo "$after") | sed -n 1p)"
    else flunk "config-full: a backup ran with 200 MiB free"; fi
    sudo rm -f "$filled"; filled=""
    await_recovery config-full
    (( ! stop )) || return 0
    rc=0; ./mediastack.sh backup --note msmatrix > "$work/backup" 2>&1 || rc=$?
    if (( rc == 0 )); then pass "config-full: freed, the next backup is whole"; else flunk "config-full: freed, the backup still fails — $(grep -E '^(ERROR|FAIL)' "$work/backup" | sed -n 1p)"; fi
}
sc_share_full() {
    [[ -n "${MSMATRIX_EXPORT:-}" ]] || { note "no share of the box's own (scripts/matrix.sh --long makes one) — skipped"; return 0; }
    sentinel_put
    fill_to "$MSMATRIX_EXPORT" $(( 1024 * 1024 * 1024 )) || return 0
    sleep 10
    reported share-full
    sudo rm -f "$filled"; filled=""
    await_recovery share-full
    (( ! stop )) || return 0
    sentinel_kept share-full
}
containers_now() { local s; for s in $(enabled); do printf '%s %s\n' "$s" "$(sudo docker inspect -f '{{.Id}} {{.Image}}' "$(svc_cname "$s")" 2>/dev/null || echo absent)"; done; }
sc_offline_update() {
    # the internet gone through an update night: this host's own way out (image pulls, GitHub from here) and the
    # stack's (recyclarr fetches TRaSH through the tunnel) — found live, 21 Dec 2026: cutting the host alone left trash-sync online
    local before after urc=0 trc=0 arrs=0 subs nets
    { svc_enabled radarr || svc_enabled sonarr; } && arrs=1
    subs=$(stack_subnets); [[ -n "$subs" ]] || { flunk "offline-update: no stack network found"; return 0; }
    read -ra nets <<<"$subs"
    before=$(containers_now)   # its container and image: the update's restore point stops and starts each (cold), that is no change
    out_rules | ipt_apply; drop_rules "${nets[@]}" | ipt_apply
    ./mediastack.sh update --now > "$work/update" 2>&1 || urc=$?
    (( ! arrs )) || { ./mediastack.sh trash-sync > "$work/trash" 2>&1 || trc=$?; }
    undo_out_rules | ipt_apply; undo_rules | ipt_apply
    after=$(containers_now)
    if [[ "$before" == "$after" ]]; then pass "offline-update: offline, the update run recreated nothing and changed no image (exit $urc$(grep -E '^(FAIL|ERROR)' "$work/update" | sed -n 1p | sed 's/^/ — /'))"
    else flunk "offline-update: offline, the update run recreated or changed: $(comm -13 <(echo "$before") <(echo "$after") | cut -d' ' -f1 | paste -sd' ' -)"; fi
    if (( arrs )); then
        if (( trc )) && grep -qE '^(FAIL|ERROR)' "$work/trash"; then pass "offline-update: trash-sync failed loud — $(grep -E '^(FAIL|ERROR)' "$work/trash" | sed -n 1p)"
        else flunk "offline-update: trash-sync offline said nothing went wrong (exit $trc)"; fi
    fi
    await_recovery offline-update
    (( ! stop )) || return 0
    urc=0; ./mediastack.sh update --now > "$work/update" 2>&1 || urc=$?
    if (( urc == 0 )); then pass "offline-update: back online, the update run succeeds"; else flunk "offline-update: back online, the update run fails — $(grep -E '^(FAIL|ERROR)' "$work/update" | sed -n 1p)"; fi
    if (( arrs )); then
        trc=0; ./mediastack.sh trash-sync > "$work/trash" 2>&1 || trc=$?
        if (( trc == 0 )); then pass "offline-update: back online, trash-sync succeeds"; else flunk "offline-update: back online, trash-sync fails — $(grep -E '^(FAIL|ERROR)' "$work/trash" | sed -n 1p)"; fi
    fi
}

echo "== baseline ($(stamp))"
baseline_states=$(states); baseline_fails=$(fails_of)
grep -q ' unhealthy$' <<<"$baseline_states" && { echo "ERROR a container is unhealthy before anything was broken — fix that first:"; grep ' unhealthy$' <<<"$baseline_states"; exit 2; }
note "$(wc -l <<<"$baseline_states") containers; doctor's FAIL lines kept as the baseline: $(grep -c . <<<"$baseline_fails" || true)"
for s in "${want[@]}"; do
    echo "== $s ($(stamp))"
    SCEN_T0=$EPOCHSECONDS
    "sc_${s//-/_}"
    (( ! stop )) || { echo; echo "chaos-live: stopped at $s — $fails failure(s)"; exit 1; }
done
echo
if (( fails )); then echo "chaos-live: $fails failure(s)"; exit 1; fi
echo "chaos-live: every outage was contained, reported, and recovered from on its own"
