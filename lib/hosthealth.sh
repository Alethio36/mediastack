#!/usr/bin/env bash
# lib/hosthealth.sh — what doctor learns about the box the stack runs on
# (docs/design-host-health.md, sections 2 and 3): read only, no package.
#
# host:        memory pressure and swap, OOM kills, a root gone read-only,
#              the clock, failed units, a pending reboot, CPU steal,
#              restarts since the last run, containers near their memory
#              limit (inodes: lib/disk.sh, with the free space)
# temperature: each sensor against its own max and crit (a default where the
#              hardware gives none), throttling since the last run
#
# What moves is judged against the previous run (doctor_metric/doctor_prev,
# lib/doctor.sh): a count since boot is compared only within one boot.
# Everything is read through HH_PROC, HH_SYS, HH_BOOT and a few one-line
# wrappers (host_kernel_log, host_mount_opts, host_ntp, host_failed_units,
# host_mem_stats), so scripts/test-hosthealth.sh can hand it any host.
# Sourced by the entrypoint.

HH_PROC=/proc
HH_SYS=/sys
HH_BOOT=/boot
HH_RUN=/run
HOST_PSI_WARN=10           # % of the last minute some task waited for memory (avg60): sustained pressure
HOST_SWAP_WARN_PCT=50      # % of swap in use: filling
HOST_STEAL_WARN_PCT=10     # % of CPU time the hypervisor took (a VM): starved
HOST_MEMLIMIT_WARN_PCT=90  # % of a container's own memory limit: its next OOM kill, before it happens
HOST_TEMP_WARN_C=85        # a sensor that names no limits of its own
HOST_TEMP_FAIL_C=95

host_kernel_log() { sudo journalctl -k -b -q --no-pager -o cat 2>/dev/null; }   # this boot's kernel messages
host_mount_opts() { path_in_hung "$1" && return 0; with_limit findmnt -no OPTIONS --target "$1" 2>/dev/null; }   # host_mount_opts PATH -> its filesystem's mount options (a path that did not answer: none)
host_ntp() { timedatectl show -p NTPSynchronized --value 2>/dev/null; }          # -> yes | no | "" (unreadable)
host_failed_units() { systemctl --failed --no-legend --plain 2>/dev/null | awk '{ print $1 }'; }
host_unit_failed() { systemctl is-failed --quiet "$1" 2>/dev/null; }   # host_unit_failed UNIT -> rc 0 when it is failed now
host_mem_stats() { # -> NAME<TAB>MEMPERC<TAB>USAGE for each running container of the stack
    # shellcheck disable=SC2046  # the container ids, one word each
    sudo docker stats --no-stream --format '{{.Name}}	{{.MemPerc}}	{{.MemUsage}}' \
        $(sudo docker ps -q --filter label=com.docker.compose.project=mediastack) 2>/dev/null
}
hh_ge() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }   # hh_ge A B — A >= B, decimals too
hh_gt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 > b + 0) }'; }
hh_btime() { awk '$1 == "btime" { print $2 }' "$HH_PROC/stat" 2>/dev/null; }   # this boot's start: a count since boot compares only within it
hh_same_boot() { [[ -n "$(doctor_prev host.btime)" && "$(doctor_prev host.btime)" == "$(hh_btime)" ]]; }

_doctor_host() {
    hr "doctor: host"
    local b; b=$(hh_btime); [[ -n "$b" ]] && doctor_metric host.btime "$b"
    host_memory; host_oom; host_readonly; host_clock; host_units; host_reboot; host_steal; host_restarts; host_memlimits
    return 0
}

host_memory() { # pressure sustained or swap filling: warn; both, and both rising since the last run: fail
    local st sf pct="" psi="" pp ps hp=0 hs=0
    read -r st sf < <(awk '/^SwapTotal:/ { t = $2 } /^SwapFree:/ { f = $2 } END { print t + 0, f + 0 }' "$HH_PROC/meminfo" 2>/dev/null) || true
    (( ${st:-0} > 0 )) && pct=$(( (st - sf) * 100 / st ))
    psi=$(awk '$1 == "some" { for (i = 2; i <= NF; i++) if ($i ~ /^avg60=/) { sub(/^avg60=/, "", $i); print $i } }' "$HH_PROC/pressure/memory" 2>/dev/null) || true
    pp=$(doctor_prev mem.psi60); ps=$(doctor_prev mem.swap_pct)
    [[ -n "$psi" ]] && { doctor_metric mem.psi60 "$psi"; hh_ge "$psi" "$HOST_PSI_WARN" && hp=1; }
    [[ -n "$pct" ]] && { doctor_metric mem.swap_pct "$pct"; (( pct >= HOST_SWAP_WARN_PCT )) && hs=1; }
    local sw="none"; [[ -n "$pct" ]] && sw="$pct% used"
    local words="memory pressure ${psi:-unread}% (tasks waiting for memory, the last minute), swap $sw"
    if (( hp && hs )) && [[ -n "$pp" && -n "$ps" ]] && hh_gt "$psi" "$pp" && (( pct > ps )); then
        d_fail "$words — both rising since the last doctor run ($pp%, $ps%)" \
            "the host is short of memory and getting shorter: the kernel kills processes next (OOM), and a container killed and restarted looks healthy afterwards" \
            "what uses it: sudo docker stats --no-stream; turn off what you do not use (./mediastack.sh disable SVC), or give the host more memory"
    elif (( hp )); then warn "$words — sustained pressure: the host is short of memory (sudo docker stats --no-stream shows who uses it)"
    elif (( hs )); then warn "$words — swap filling: memory is tight, and swapped-out apps answer slowly"
    else ok "$words"; fi
}

host_oom() { # any OOM kill this boot: warn, naming the process
    local log names n
    log=$(host_kernel_log) || true
    if [[ -z "$log" ]]; then info "OOM kills: the kernel's log cannot be read (journalctl -k) — not checked"; return 0; fi
    names=$(grep -oE 'Killed process [0-9]+ \([^)]*\)' <<<"$log" | sed -E 's/^Killed process [0-9]+ \((.*)\)$/\1/' | sort | uniq -c | awk '{ c = $1; $1 = ""; printf "%s%s (%d)", (n++ ? ", " : ""), substr($0, 2), c }') || true
    n=$(grep -cE 'Killed process [0-9]+ \(' <<<"$log" || true)
    if (( n > 0 )); then
        UNTRUSTED=$names warn "the kernel killed $n process(es) for lack of memory since boot: $names — a container killed and restarted looks healthy afterwards (when: sudo journalctl -k -b | grep -i 'killed process')"
    else ok "no OOM kills since boot"; fi
}

host_readonly() { # a root's filesystem mounted read-only: what a failing disk or a dropped share becomes
    local mnt opts n=0 ro=0 seen=" "
    while IFS=$'\t' read -r _ mnt _; do
        [[ -n "$mnt" && "$seen" != *" $mnt "* ]] || continue
        seen+="$mnt "; n=$((n + 1))
        opts=$(host_mount_opts "$mnt") || true
        if [[ ",$opts," == *",ro,"* ]]; then
            ro=$((ro + 1))
            d_fail "$mnt is mounted read-only" \
                "nothing can be written there: a failing disk or a dropped share turns read-only, and the apps on it stop saving" \
                "what happened: sudo dmesg | tail -50; a disk: check it before anything else; then: sudo mount -o remount,rw $mnt"
        fi
    done < <(disk_report)
    (( n && ! ro )) && ok "every filesystem the stack writes to is writable ($n)"
    return 0
}

host_clock() {
    case "$(host_ntp)" in
        yes) ok "the clock is synchronised (NTP)" ;;
        no)  d_fail "the clock is not synchronised (NTP)" \
                 "certificates, sign-in codes and Let's Encrypt break on a clock that drifts" \
                 "sudo timedatectl set-ntp true; then: timedatectl status (System clock synchronized: yes)" ;;
        *)   info "the clock's synchronisation cannot be read (timedatectl) — not checked" ;;
    esac
}

host_units() { # the stack's own units failed: fail; anything else of the host's: warn
    local u ours="" others="" said=""
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        if [[ "$u" == smartmontools.service || "$u" == smartd.service ]]; then   # the package SMART_DISKS installed (lib/smart.sh)
            info "systemd: $u (smartd) failed — on a VM it finds no disk with SMART to watch, and stops; nothing is lost, doctor reads the disks itself (on real disks, why: sudo journalctl -u $u -n 20)"
            said=" other"; continue
        fi
        if [[ "$u" == mediastack-failure@*.service ]]; then
            # the hook that tells ops a unit failed: stopped mid-send (a stop, a shutdown) it stays failed
            # until that unit fails again, whatever runs fine since (found live, 15 Dec 2026)
            local w=${u#mediastack-failure@}; w=${w%.service}
            if ! host_unit_failed "$w"; then
                warn "systemd: the notice that $w failed was cut off ($u was stopped mid-send — a stop or a shutdown): ops may not have heard of it; $w has run fine since — clear it: sudo systemctl reset-failed $u"
                said=" other"; continue
            fi
        fi
        if [[ "$u" == mediastack-* ]]; then ours+="${ours:+ }$u"; else others+="${others:+, }$u"; fi
    done < <(host_failed_units)
    for u in $ours; do
        d_fail "systemd: $u failed" "the stack's own job ended in an error, and stays marked failed until it runs again" \
            "why: sudo journalctl -u $u -n 50 --no-pager; once fixed: sudo systemctl reset-failed $u"
    done
    [[ -n "$others" ]] && warn "systemd: the host's own units failed: $others (not the stack's — systemctl --failed)"
    [[ -z "$ours$others" ]] && ok "no$said failed systemd units"
    return 0
}

host_reboot() { # the running kernel older than the newest installed, or the distribution says so
    local run new pkgs
    run=$(uname -r)
    new=$(find "$HH_BOOT" -maxdepth 1 -name 'vmlinuz-*' -printf '%f\n' 2>/dev/null | sed 's/^vmlinuz-//' | sort -V | tail -n 1) || true
    if [[ -e "$HH_RUN/reboot-required" ]]; then
        pkgs=$(sort -u "$HH_RUN/reboot-required.pkgs" 2>/dev/null | paste -sd' ') || true
        warn "a reboot is pending${pkgs:+ ($pkgs)} — security updates are not live until the host restarts"
    elif [[ -n "$new" && "$new" != "$run" ]] && [[ "$(printf '%s\n' "$run" "$new" | sort -V | tail -n 1)" == "$new" ]]; then
        warn "a reboot is pending: kernel $new is installed, $run is running — its fixes are not live until the host restarts"
    else ok "no reboot pending (kernel $run)"; fi
}

host_steal() { # the share of CPU time the hypervisor took: since the last run, within one boot; otherwise over a second
    local a b total steal pt ps pct since="the last doctor run"
    a=$(awk '$1 == "cpu" { t = 0; for (i = 2; i <= 9 && i <= NF; i++) t += $i; print t, (NF >= 9 ? $9 : "") }' "$HH_PROC/stat" 2>/dev/null) || true
    read -r total steal <<<"$a"
    [[ -n "$steal" ]] || return 0   # no steal column: not a VM's kernel
    doctor_metric cpu.total "$total"; doctor_metric cpu.steal "$steal"
    pt=$(doctor_prev cpu.total); ps=$(doctor_prev cpu.steal)
    if ! hh_same_boot || [[ -z "$pt" || -z "$ps" ]] || (( total <= pt )); then
        sleep 1
        b=$(awk '$1 == "cpu" { t = 0; for (i = 2; i <= 9; i++) t += $i; print t, $9 }' "$HH_PROC/stat" 2>/dev/null) || true
        pt=$total; ps=$steal; read -r total steal <<<"$b"; since="the last second"
        (( total > pt )) || return 0
    fi
    pct=$(( (steal - ps) * 100 / (total - pt) ))
    if (( pct >= HOST_STEAL_WARN_PCT )); then
        warn "CPU steal $pct% since $since: on a VM, the host it runs on is starving this box (its other VMs, or too few cores given)"
    else ok "CPU steal $pct% since $since"; fi
}

host_restarts() { # a container that restarted between two runs crash-looped, though it looks healthy now
    local p s cn r prev n=0 first=1
    for p in $(svc_managed); do
        for s in $(svc_shard "$p"); do
            cn=$(svc_cname "$s")
            [[ "$(c_state "$cn")" == absent ]] && continue
            r=$(c_restarts "$cn"); [[ "$r" =~ ^[0-9]+$ ]] || continue
            prev=$(doctor_prev "restarts.$s"); doctor_metric "restarts.$s" "$r"
            [[ -n "$prev" ]] && first=0
            if [[ -n "$prev" ]] && (( r > prev )); then
                warn "$s restarted $(( r - prev )) time(s) since the last doctor run — it crash-looped, though it may look healthy now (why: ./mediastack.sh logs $p)"
                n=$((n + 1))
            fi
        done
    done
    if (( first )); then info "restart counts noted — compared at the next doctor run"
    elif (( ! n )); then ok "no container restarted since the last doctor run"; fi
    return 0
}

host_memlimits() { # a container near its own memory limit (one with a limit: Docker's percent is of it)
    local name perc use cn lim n=0 near=0
    while IFS=$'\t' read -r name perc use; do
        [[ -n "$name" ]] || continue
        lim=$(c_get "$name" '.HostConfig.Memory' 2>/dev/null) || lim=0
        [[ "$lim" =~ ^[0-9]+$ ]] && (( lim > 0 )) || continue
        n=$((n + 1)); perc=${perc%\%}
        if hh_ge "$perc" "$HOST_MEMLIMIT_WARN_PCT"; then
            warn "$name uses $perc% of its memory limit ($use) — at the limit the kernel kills it: raise the limit (custom/compose.d) or find what grew"
            near=$((near + 1))
        fi
    done < <(host_mem_stats)
    if (( n && ! near )); then ok "every container with a memory limit is below ${HOST_MEMLIMIT_WARN_PCT}% of it ($n)"; fi
    return 0
}

# ---- temperature ----
_doctor_temperature() {
    hr "doctor: temperature"
    HH_SENSORS=0
    hh_hwmon
    (( HH_SENSORS )) || hh_thermal_zones
    (( HH_SENSORS )) || info "this host shows no temperature sensors (most VMs) — nothing to judge"
    hh_throttle
    return 0
}

hh_judge_temp() { # hh_judge_temp WHAT MILLI-C MAX-MILLI CRIT-MILLI -> rc 0 when it was a warning or a failure (said); 1: fine
    local what=$1 t=$(( $2 / 1000 )) max=$(( ${3:-0} / 1000 )) crit=$(( ${4:-0} / 1000 )) lim
    lim="max ${max}°C, crit ${crit}°C"; (( max || crit )) || lim="no limits of its own: ${HOST_TEMP_WARN_C}/${HOST_TEMP_FAIL_C}°C"
    if { (( crit > 0 )) && (( t >= crit )); } || { (( ! max && ! crit )) && (( t >= HOST_TEMP_FAIL_C )); }; then
        d_fail "temperature: $what at ${t}°C ($lim)" "at its critical point the hardware shuts down or damages itself" \
            "now: lighten the load (./mediastack.sh down if it keeps rising); then: clean its fans and vents, check the case's airflow"
    elif { (( max > 0 )) && (( t >= max )); } || { (( crit > 0 && max == 0 )) && (( t >= crit - 10 )); } || { (( ! max && ! crit )) && (( t >= HOST_TEMP_WARN_C )); }; then
        warn "temperature: $what at ${t}°C ($lim) — clean its fans and vents, check the case's airflow"
    else return 1; fi
}

HH_SENSORS=0   # the sensors read this run (hh_hwmon, hh_thermal_zones: never in a $( ), their lines are checks)
hh_hwmon() { # every hwmon chip: a sensor over its limits said, the rest one line per chip
    local d f i t name label max crit hot ht tot
    for d in "$HH_SYS"/class/hwmon/hwmon*; do
        [[ -d "$d" ]] || continue
        name=$(cat "$d/name" 2>/dev/null) || name=${d##*/}
        hot=""; ht=-999; tot=0
        for f in "$d"/temp*_input; do
            [[ -r "$f" ]] || continue
            t=$(cat "$f" 2>/dev/null) || continue
            [[ "$t" =~ ^-?[0-9]+$ ]] || continue
            i=${f##*/}; i=${i%_input}
            label=$(cat "$d/${i}_label" 2>/dev/null) || label=$i
            max=$(cat "$d/${i}_max" 2>/dev/null) || max=0; crit=$(cat "$d/${i}_crit" 2>/dev/null) || crit=0
            [[ "$max" =~ ^[0-9]+$ ]] || max=0; [[ "$crit" =~ ^[0-9]+$ ]] || crit=0
            HH_SENSORS=$((HH_SENSORS + 1)); tot=$((tot + 1))
            hh_judge_temp "$name $label" "$t" "$max" "$crit" && continue
            (( t / 1000 > ht )) && { ht=$(( t / 1000 )); hot=$label; }
        done
        (( tot )) && [[ -n "$hot" ]] && ok "temperature: $name — the warmest $hot at ${ht}°C ($tot sensor(s))"
    done
    return 0
}

hh_thermal_zones() { # the kernel's thermal zones, when no hwmon chip shows a sensor
    local z t type crit tp
    for z in "$HH_SYS"/class/thermal/thermal_zone*; do
        [[ -r "$z/temp" ]] || continue
        t=$(cat "$z/temp" 2>/dev/null) || continue
        [[ "$t" =~ ^-?[0-9]+$ ]] || continue
        type=$(cat "$z/type" 2>/dev/null) || type=${z##*/}
        crit=0
        for tp in "$z"/trip_point_*_type; do
            [[ "$(cat "$tp" 2>/dev/null)" == critical ]] || continue
            crit=$(cat "${tp%_type}_temp" 2>/dev/null) || crit=0
        done
        HH_SENSORS=$((HH_SENSORS + 1))
        hh_judge_temp "$type" "$t" 0 "$crit" || ok "temperature: $type at $(( t / 1000 ))°C"
    done
    return 0
}

hh_throttle() { # the CPUs slowing themselves for heat since the last run (within one boot): the earlier warning
    local f c=0 any=0 prev
    for f in "$HH_SYS"/devices/system/cpu/cpu*/thermal_throttle/*_throttle_count; do
        [[ -r "$f" ]] || continue
        any=1; c=$(( c + $(cat "$f" 2>/dev/null || echo 0) ))
    done
    (( any )) || return 0
    prev=$(doctor_prev cpu.throttle); doctor_metric cpu.throttle "$c"
    if hh_same_boot && [[ -n "$prev" ]] && (( c > prev )); then
        warn "the CPU slowed itself for heat $(( c - prev )) time(s) since the last doctor run — the earlier warning: clean its fans and vents, check the case's airflow"
    else ok "the CPU has not slowed itself for heat since the last doctor run"; fi
}
