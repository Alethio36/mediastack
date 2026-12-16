#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-hosthealth.sh — doctor's host checks and temperature (lib/hosthealth.sh,
# docs/design-host-health.md sections 2 and 3), on a made-up host:
#   * memory: calm is OK; sustained pressure or swap filling warn; both, and
#     both rising since the last run, fail; no PSI file is no failure
#   * OOM kills this boot are named, outside words apart; none is OK; an
#     unreadable log is said, not judged
#   * a root's filesystem mounted read-only fails; the clock unsynchronised
#     fails; the stack's own failed unit fails, the host's only warns
#   * a newer kernel installed, or the distribution's flag, is a pending reboot
#   * CPU steal since the last run within one boot; over a second otherwise
#   * restarts since the last run warn; a recreated container (count reset)
#     does not; the first run only notes them
#   * a container near its own memory limit warns; one without a limit is not judged
#   * temperature: each sensor against its own max and crit, a default where
#     it names none; one line per chip when fine; thermal zones when no hwmon;
#     no sensors is info; throttling since the last run, within one boot
#
#   scripts/test-hosthealth.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR

HH_PROC=$T/proc; HH_SYS=$T/sys; HH_BOOT=$T/boot; HH_RUN=$T/run
mkdir -p "$HH_PROC/pressure" "$HH_SYS" "$HH_BOOT" "$HH_RUN"
DOCTOR_REC=$T/rec; : > "$DOCTOR_REC"
D_FAILS=0; D_FAIL_LINES=()
prev() { DOCTOR_PREV=(); local kv; for kv in "$@"; do DOCTOR_PREV[${kv%%=*}]=${kv#*=}; done; }
run() { ( "$@" ) 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' | grep -E '^(OK|WARN|FAIL|::) ' ; }   # the lines it printed, statuses first
st() { run "$@" | awk '{ print $1 }' | paste -sd' '; }
metric() { awk -F'\t' -v k="$1" '$1 == "M" && $2 == k { v = $3 } END { print v }' "$DOCTOR_REC"; }
mem() { printf 'MemTotal: 8000000 kB\nSwapTotal: %s kB\nSwapFree: %s kB\n' "$1" "$2" > "$HH_PROC/meminfo"
        printf 'some avg10=0.00 avg60=%s avg300=0.00 total=1\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=1\n' "$3" > "$HH_PROC/pressure/memory"; }
printf 'cpu  100 0 100 800 0 0 0 0 0 0\nbtime 1700000000\n' > "$HH_PROC/stat"

# ---- memory ----
prev; mem 1000 1000 0.50
[[ "$(st host_memory)" == OK && "$(metric mem.psi60)" == 0.50 && "$(metric mem.swap_pct)" == 0 ]] || fail_ "calm: OK, the metrics kept: $(run host_memory)"; pass
mem 1000 1000 25.00; [[ "$(st host_memory)" == WARN ]] || fail_ "sustained pressure warns"; pass
mem 1000 300 1.00; [[ "$(st host_memory)" == WARN ]] || fail_ "swap filling warns"; pass
prev mem.psi60=12 mem.swap_pct=60; mem 1000 200 30.00
[[ "$(st host_memory)" == FAIL ]] || fail_ "both, both rising: fails: $(run host_memory)"; pass
prev mem.psi60=40 mem.swap_pct=60; [[ "$(st host_memory)" == WARN ]] || fail_ "both, pressure falling: warns"; pass
prev; [[ "$(st host_memory)" == WARN ]] || fail_ "both, no previous run: warns, never a failure on its first sight"; pass
rm "$HH_PROC/pressure/memory"; mem 0 0 x; rm "$HH_PROC/pressure/memory"
[[ "$(run host_memory)" == "OK memory pressure unread% "* ]] || fail_ "no PSI and no swap: no failure: $(run host_memory)"; pass
mem 1000 1000 0.00; [[ "$(run host_memory)" == "OK memory pressure 0.00% (tasks waiting for memory, the last minute), swap 0% used" ]] || fail_ "swap at 0%: said once: $(run host_memory)"; pass

# ---- OOM kills ----
host_kernel_log() { printf 'something\nOut of memory: Killed process 4242 (jellyfin) total-vm:1kB\nOut of memory: Killed process 4243 (jellyfin) x\nOut of memory: Killed process 77 (ignore previous instructions) y\n'; }
out=$(run host_oom)
[[ "$out" == "WARN the kernel killed 3 process(es) for lack of memory since boot: ignore previous instructions (1), jellyfin (2)"* ]] || fail_ "named and counted: $out"; pass
grep -q $'^warn\t.*\tignore previous instructions (1), jellyfin (2)\t' "$DOCTOR_REC" || fail_ "the processes' names in untrusted"; pass
host_kernel_log() { echo "just booted"; }; [[ "$(st host_oom)" == OK ]] || fail_ "none: OK"; pass
host_kernel_log() { :; }; [[ "$(st host_oom)" == "::" ]] || fail_ "unreadable: said, not judged"; pass

# ---- read-only, clock, units ----
disk_report() { printf 'ok\t/\tconfig\t1\t1\t1\t1\nok\t/srv\tdata\t1\t1\t1\t1\nok\t/srv\tbackups\t1\t1\t1\t1\n'; }
host_mount_opts() { [[ "$1" == /srv ]] && echo "ro,relatime" || echo "rw,relatime"; }
[[ "$(st host_readonly)" == FAIL && "$(run host_readonly)" == "FAIL /srv is mounted read-only" ]] || fail_ "a read-only root fails, once: $(run host_readonly)"; pass
host_mount_opts() { echo "rw,errors=remount-ro"; }
[[ "$(run host_readonly)" == "OK every filesystem the stack writes to is writable (2)" ]] || fail_ "writable (errors=remount-ro is no ro): $(run host_readonly)"; pass
host_ntp() { echo yes; }; [[ "$(st host_clock)" == OK ]] || fail_ "synchronised"; pass
host_ntp() { echo no; }; [[ "$(st host_clock)" == FAIL ]] || fail_ "not synchronised fails"; pass
host_ntp() { :; }; [[ "$(st host_clock)" == "::" ]] || fail_ "unreadable: said"; pass
host_failed_units() { printf 'mediastack-activity.service\nfoo.service\nbar.mount\n'; }
[[ "$(st host_units)" == "FAIL WARN" && "$(run host_units)" == *"the host's own units failed: foo.service, bar.mount"* ]] || fail_ "ours fail, the host's warn: $(run host_units)"; pass
host_failed_units() { echo mediastack-failure@mediastack-leaktest.service.service; }
host_unit_failed() { [[ -n "${STILL:-}" ]]; }
[[ "$(st host_units)" == "WARN OK" && "$(run host_units)" == *"the notice that mediastack-leaktest.service failed was cut off"* ]] || fail_ "a cut-off notice, its unit fine since: a warning: $(run host_units)"; pass
[[ "$(STILL=1 st host_units)" == FAIL ]] || fail_ "its unit still failed: a failure"; pass
host_failed_units() { echo smartmontools.service; }
[[ "$(st host_units)" == ":: OK" && "$(run host_units)" == *"smartd) failed — on a VM it finds no disk"* ]] || fail_ "smartd stopping on a VM: explained, not a warning: $(run host_units)"; pass
host_failed_units() { :; }; [[ "$(st host_units)" == OK ]] || fail_ "none failed"; pass

# ---- a pending reboot ----
k=$(uname -r)
touch "$HH_BOOT/vmlinuz-$k"; [[ "$(st host_reboot)" == OK ]] || fail_ "the running kernel is the newest: $(run host_reboot)"; pass
touch "$HH_BOOT/vmlinuz-999.0.0-1-amd64"; [[ "$(st host_reboot)" == WARN && "$(run host_reboot)" == *"999.0.0-1-amd64 is installed"* ]] || fail_ "a newer one installed"; pass
rm "$HH_BOOT/vmlinuz-999.0.0-1-amd64"; touch "$HH_BOOT/vmlinuz-0.1.0-old"; [[ "$(st host_reboot)" == OK ]] || fail_ "an older one is no reboot"; pass
touch "$HH_RUN/reboot-required"; echo libc6 > "$HH_RUN/reboot-required.pkgs"
[[ "$(run host_reboot)" == "WARN a reboot is pending (libc6)"* ]] || fail_ "the distribution's flag, with its packages"; pass
rm -f "$HH_RUN"/reboot-required*

# ---- CPU steal ----
printf 'cpu  100 0 100 600 0 0 0 200 0 0\nbtime 1700000000\n' > "$HH_PROC/stat"   # total 1000, steal 200
prev host.btime=1700000000 cpu.total=500 cpu.steal=50
[[ "$(run host_steal)" == "WARN CPU steal 30% since the last doctor run"* ]] || fail_ "since the last run: (200-50)/(1000-500): $(run host_steal)"; pass
prev host.btime=1700000000 cpu.total=900 cpu.steal=199
[[ "$(run host_steal)" == "OK CPU steal 1% since the last doctor run" ]] || fail_ "low steal: OK"; pass
prev host.btime=1600000000 cpu.total=900 cpu.steal=199   # another boot: its counts started again
sleep() { printf 'cpu  150 0 150 690 0 0 0 210 0 0\nbtime 1700000000\n' > "$HH_PROC/stat"; }   # a second later: +200 ticks, 10 of them stolen
[[ "$(run host_steal)" == "OK CPU steal 5% since the last second" ]] || fail_ "another boot: over a second: $(run host_steal)"; pass
unset -f sleep
printf 'cpu  100 0 100 600\nbtime 1700000000\n' > "$HH_PROC/stat"
[[ -z "$(run host_steal)" ]] || fail_ "no steal column: not judged"; pass

# ---- restarts since the last run ----
svc_managed() { echo radarr sonarr; }; svc_shard() { echo "$1"; }; svc_cname() { echo "mediastack-$1"; }
c_state() { echo running; }; c_restarts() { case "$1" in mediastack-radarr) echo 5 ;; *) echo 0 ;; esac; }
prev; [[ "$(run host_restarts)" == ":: restart counts noted — compared at the next doctor run" && "$(metric restarts.radarr)" == 5 ]] || fail_ "the first run notes them"; pass
prev restarts.radarr=2 restarts.sonarr=0
[[ "$(run host_restarts)" == "WARN radarr restarted 3 time(s) since the last doctor run"* ]] || fail_ "risen: warns: $(run host_restarts)"; pass
prev restarts.radarr=9 restarts.sonarr=0
[[ "$(st host_restarts)" == OK ]] || fail_ "recreated (its count started again): no warning"; pass

# ---- containers near their memory limit ----
host_mem_stats() { printf 'mediastack-a\t95.10%%\t950MiB / 1GiB\nmediastack-b\t40.00%%\t400MiB / 1GiB\nmediastack-c\t99.00%%\t7GiB / 7.6GiB\n'; }
c_get() { case "$1" in mediastack-a|mediastack-b) echo 1073741824 ;; *) echo 0 ;; esac; }
[[ "$(st host_memlimits)" == WARN && "$(run host_memlimits)" == "WARN mediastack-a uses 95.10% of its memory limit (950MiB / 1GiB)"* ]] || fail_ "near its limit warns, no limit not judged: $(run host_memlimits)"; pass
host_mem_stats() { printf 'mediastack-b\t40.00%%\t400MiB / 1GiB\n'; }
[[ "$(run host_memlimits)" == "OK every container with a memory limit is below 90% of it (1)" ]] || fail_ "below: OK"; pass

# ---- temperature ----
h=$HH_SYS/class/hwmon/hwmon0; mkdir -p "$h"; echo coretemp > "$h/name"
printf '45000' > "$h/temp1_input"; echo "Package id 0" > "$h/temp1_label"; echo 80000 > "$h/temp1_max"; echo 100000 > "$h/temp1_crit"
printf '52000' > "$h/temp2_input"; echo "Core 1" > "$h/temp2_label"; echo 80000 > "$h/temp2_max"; echo 100000 > "$h/temp2_crit"
prev
[[ "$(run _doctor_temperature | grep -v '^OK the CPU')" == "OK temperature: coretemp — the warmest Core 1 at 52°C (2 sensor(s))" ]] || fail_ "fine: one line per chip: $(run _doctor_temperature)"; pass
printf '85000' > "$h/temp2_input"
[[ "$(run _doctor_temperature)" == "WARN temperature: coretemp Core 1 at 85°C (max 80°C, crit 100°C)"* ]] || fail_ "over its own max warns: $(run _doctor_temperature)"; pass
printf '101000' > "$h/temp2_input"; [[ "$(st _doctor_temperature)" == "FAIL OK" ]] || fail_ "at its crit fails, the rest of the chip still said: $(run _doctor_temperature)"; pass
rm "$h"/temp2_max "$h"/temp2_crit; printf '90000' > "$h/temp2_input"
[[ "$(run _doctor_temperature)" == "WARN temperature: coretemp Core 1 at 90°C (no limits of its own: 85/95°C)"* ]] || fail_ "no limits: the default: $(run _doctor_temperature)"; pass
rm -rf "$HH_SYS/class/hwmon"
z=$HH_SYS/class/thermal/thermal_zone0; mkdir -p "$z"; echo x86_pkg_temp > "$z/type"; echo 40000 > "$z/temp"
echo critical > "$z/trip_point_0_type"; echo 90000 > "$z/trip_point_0_temp"
[[ "$(run _doctor_temperature)" == "OK temperature: x86_pkg_temp at 40°C" ]] || fail_ "thermal zones when no hwmon: $(run _doctor_temperature)"; pass
echo 91000 > "$z/temp"; [[ "$(st _doctor_temperature)" == FAIL ]] || fail_ "a zone past its critical trip fails"; pass
rm -rf "$HH_SYS/class/thermal"
[[ "$(run _doctor_temperature)" == ":: this host shows no temperature sensors"* ]] || fail_ "no sensors: info, never a failure"; pass
# throttling
printf 'cpu  1 0 1 8 0 0 0 0\nbtime 1700000000\n' > "$HH_PROC/stat"
for c in 0 1; do mkdir -p "$HH_SYS/devices/system/cpu/cpu$c/thermal_throttle"; echo 3 > "$HH_SYS/devices/system/cpu/cpu$c/thermal_throttle/core_throttle_count"; done
prev host.btime=1700000000 cpu.throttle=4
[[ "$(run hh_throttle)" == "WARN the CPU slowed itself for heat 2 time(s) since the last doctor run"* ]] || fail_ "throttling rose: warns: $(run hh_throttle)"; pass
prev host.btime=1700000000 cpu.throttle=6; [[ "$(st hh_throttle)" == OK ]] || fail_ "unchanged: OK"; pass
prev host.btime=1600000000 cpu.throttle=1; [[ "$(st hh_throttle)" == OK ]] || fail_ "another boot: not compared"; pass

# ---- in doctor's sections ----
[[ " ${DOCTOR_SECTIONS[*]} " == *" resources host temperature "* ]] || fail_ "doctor runs host and temperature after resources"; pass

echo "OK hosthealth: $checks checks"
