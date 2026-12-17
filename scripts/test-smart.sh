#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-smart.sh — the disks' own health (lib/smart.sh, docs/design-host-health.md
# section 4), against recorded smartctl answers:
#   * each drive's method: sliced (selective self-tests), whole (none; an
#     NVMe; SAS), reading only (no self-tests), none (a VM's disk, a USB
#     bridge that passes nothing), asleep (left asleep)
#   * judged: healthy is one OK line; the drive's own FAILED verdict fails;
#     sector counts warn, and fail once they rise since the last run; CRC
#     errors name the cable; NVMe's critical warning and spare fail, its wear
#     warns; a failed self-test fails with its first bad sector
#   * coverage this cycle, an overdue cycle, three interruptions with the
#     drive's reason; a chosen disk gone; a share named, never read
#   * the night: nothing while a run holds the stack or someone streams; the
#     short test when due; the long test's slices — sized from the drive's
#     estimate, moving on only once the drive's log shows the span read, the
#     same slice again after an interruption, the cycle closed and begun
#     again; the whole test once a cycle; a running test never touched
#   * the disks: roots traced through the mount to the disk, by stable ID
#   * apply-timer: the package and the timer when on; off purges the package
#     only when this install put it there
#   * the checksums wait on a night a self-test reads their disk
#   * support redacts the disks' IDs and serials, in either case
#   * configure: a written answer checked; quick takes roots on a first run,
#     keeps the choice on a re-run; the upgrade to 66 leaves SMART off
#
#   scripts/test-smart.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR

FX=$T/fx; mkdir -p "$FX"; STATE_DIR=$T/state; mkdir -p "$STATE_DIR"; ENV_FILE=$T/env   # never the repo's own .env
printf 'SMART_DISKS=roots\nSMART_SHORT=daily\nSMART_LONG=monthly\nSMART_WINDOW_MIN=120\nDATA_ROOT=/srv/data\n' > "$ENV_FILE"
DOCTOR_REC=$T/rec; : > "$DOCTOR_REC"; D_FAILS=0; D_FAIL_LINES=()
sudo() { # smartctl answers from the fixtures (DEV.json, its exit status in DEV.rc); a test it starts is recorded
    if [[ "$1" == smartctl ]]; then
        local a dev; for a in "$@"; do dev=$a; done; dev=${dev##*/}
        if [[ " $* " == *" -t "* ]]; then echo "${*:2}" >> "$T/started"; return "${START_RC:-0}"; fi
        cat "$FX/$dev.json" 2>/dev/null; return "$(cat "$FX/$dev.rc" 2>/dev/null || echo 0)"
    fi
    "$@"
}
run() { ( "$@" ) 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' | grep -E '^(OK|WARN|FAIL|::) '; }
st() { run "$@" | awk '{ print $1 }' | paste -sd' '; }
prev() { DOCTOR_PREV=(); local kv; for kv in "$@"; do DOCTOR_PREV[${kv%%=*}]=${kv#*=}; done; }

# a SATA disk: one JSON, its parts changed per case
ata() { # ata DEV [JQ-EDIT]
    jq -n '{smartctl: {exit_status: 0}, device: {name: "/dev/sdb", protocol: "ATA"}, model_name: "WDC WD80EFAX-68KNBN0",
        serial_number: "VAJ12345", user_capacity: {blocks: 15628053168, bytes: 8001563222016},
        power_on_time: {hours: 20000}, smart_support: {available: true, enabled: true}, smart_status: {passed: true},
        temperature: {current: 34},
        ata_smart_data: {capabilities: {self_tests_supported: true}, self_test: {status: {value: 0, passed: true}, polling_minutes: {short: 2, extended: 1200}}},
        ata_smart_attributes: {table: [{id: 5, raw: {value: 0}}, {id: 197, raw: {value: 0}}, {id: 198, raw: {value: 0}}, {id: 199, raw: {value: 0}}]},
        ata_smart_self_test_log: {standard: {table: [{type: {string: "Short offline"}, status: {string: "Completed without error", passed: true}, lifetime_hours: 19990}]}},
        ata_smart_selective_self_test_log: {table: [{lba_min: 0, lba_max: 0, status: {string: "Not_testing"}}]}}' \
        | jq "${2:-.}" > "$FX/$1.json"; rm -f "$FX/$1.rc"
}
nvme() { # nvme DEV [JQ-EDIT]
    jq -n '{smartctl: {exit_status: 0}, device: {name: "/dev/nvme0n1", protocol: "NVMe"}, model_name: "Samsung SSD 980",
        user_capacity: {blocks: 1953525168, bytes: 1000204886016}, smart_support: {available: true, enabled: true}, smart_status: {passed: true},
        nvme_smart_health_information_log: {critical_warning: 0, temperature: 41, available_spare: 100, available_spare_threshold: 10, percentage_used: 3, media_errors: 0},
        nvme_self_test_log: {current_self_test_operation: {value: 0}, table: []}}' | jq "${2:-.}" > "$FX/$1.json"; rm -f "$FX/$1.rc"
}
judge() { smart_doctor_disk "/dev/$1" "data"; }

# ---- each drive's method ----
ata sdb; [[ "$(smart_method "$(cat "$FX/sdb.json")")" == sliced ]] || fail_ "selective self-tests: sliced"; pass
ata sdc 'del(.ata_smart_selective_self_test_log)'; [[ "$(smart_method "$(cat "$FX/sdc.json")")" == whole ]] || fail_ "no selective: whole"; pass
nvme nvme0n1; [[ "$(smart_method "$(cat "$FX/nvme0n1.json")")" == whole ]] || fail_ "NVMe: whole"; pass
ata sdd '.ata_smart_data.capabilities.self_tests_supported = false'; [[ "$(smart_method "$(cat "$FX/sdd.json")")" == reading ]] || fail_ "no self-tests: reading only"; pass
echo '{"smartctl":{"exit_status":2,"messages":[{"string":"/dev/sde: Unknown USB bridge [0x1234:0x5678]","severity":"error"}]}}' > "$FX/sde.json"; echo 2 > "$FX/sde.rc"
[[ "$(smart_method "$(cat "$FX/sde.json")")" == $'none\t/dev/sde: Unknown USB bridge [0x1234:0x5678]' ]] || fail_ "a USB bridge: none, with its words"; pass
echo '{"smartctl":{"exit_status":1,"messages":[{"string":"/dev/vda: Unable to detect device type","severity":"error"}]}}' > "$FX/vda.json"; echo 1 > "$FX/vda.rc"
[[ "$(st judge vda)" == "::" && "$(run judge vda)" == *"none: /dev/vda: Unable to detect device type (a VM's disk"* ]] || fail_ "a VM's disk: info, never a failure: $(run judge vda)"; pass
grep -q $'^info\t.*\t/dev/vda: Unable to detect device type\t' "$DOCTOR_REC" || fail_ "smartctl's words in untrusted"; pass
echo '{}' > "$FX/sdf.json"; echo 61 > "$FX/sdf.rc"
[[ "$(run judge sdf)" == ":: SMART: sdf"*"is asleep — not woken to be read"* ]] || fail_ "asleep: left asleep, said: $(run judge sdf)"; pass

# ---- judged ----
prev; ata sdb
[[ "$(run judge sdb | grep -v 'long test')" == "OK SMART: sdb (WDC WD80EFAX-68KNBN0, 8 TB) — data — healthy, 34°C" ]] || fail_ "healthy: one OK line, no serial: $(run judge sdb)"; pass
ata sdb '.smart_status.passed = false'; [[ "$(run judge sdb)" == "FAIL SMART: sdb"*"says it is FAILING"* ]] || fail_ "its own verdict fails"; pass
ata sdb '.ata_smart_attributes.table[0].raw.value = 8'
prev; [[ "$(run judge sdb | sed -n 1p)" == "WARN SMART: sdb"*"reallocated sectors 8 (not rising"* ]] || fail_ "sectors on first sight: warn: $(run judge sdb)"; pass
key=$(smart_key /dev/sdb)
prev "smart.$key.realloc=8"; [[ "$(st judge sdb | cut -d' ' -f1)" == WARN ]] || fail_ "the same count: warn"; pass
prev "smart.$key.realloc=2"; [[ "$(run judge sdb | sed -n 1p)" == "FAIL SMART: sdb"*"reallocated sectors 8, rising (was 2"* ]] || fail_ "rising: fails"; pass
ata sdb '.ata_smart_attributes.table[3].raw.value = 40'; prev "smart.$key.crc=1"
[[ "$(run judge sdb | sed -n 1p)" == "WARN SMART: sdb"*"interface (CRC) errors 40 (was 1): usually the cable"* ]] || fail_ "CRC: the cable, a warning even rising"; pass
ata sdb '.ata_smart_self_test_log.standard.table[0] = {type: {string: "Extended offline"}, status: {string: "Completed: read failure", passed: false}, lba: 123456789, lifetime_hours: 19999}'
[[ "$(run judge sdb)" == *"FAIL SMART: sdb"*"its last self-test failed: Completed: read failure, first bad sector 123456789"* ]] || fail_ "a failed self-test, its sector"; pass
nvme nvme0n1 '.nvme_smart_health_information_log.percentage_used = 95'; prev
[[ "$(run judge nvme0n1)" == "WARN SMART: nvme0n1"*"95% of its rated wear used"* ]] || fail_ "NVMe wear warns: $(run judge nvme0n1)"; pass
nvme nvme0n1 '.nvme_smart_health_information_log.critical_warning = 4 | .nvme_smart_health_information_log.available_spare = 5'
[[ "$(st judge nvme0n1 | grep -o FAIL | wc -l)" == 2 ]] || fail_ "NVMe: critical warning and spare below its threshold both fail"; pass
nvme nvme0n1 '.nvme_smart_health_information_log.media_errors = 3'; prev "smart.$(smart_key /dev/nvme0n1).media=1"
[[ "$(run judge nvme0n1 | sed -n 1p)" == "FAIL SMART: nvme0n1"*"media errors 3, rising"* ]] || fail_ "NVMe media errors rising fail"; pass

# ---- coverage, interruptions ----
ata sdb; prev; now=$EPOCHSECONDS
state_set "smart-$key" "$(( now - 5 * 86400 )) 9845673496 15628053168 - -"
[[ "$(run judge sdb | grep 'surface')" == "OK SMART: sdb"*"63% of its surface read this cycle"* ]] || fail_ "coverage this cycle: $(run judge sdb)"; pass
state_set "smart-$key" "$(( now - 34 * 86400 )) 9845673496 15628053168 - -"
[[ "$(run judge sdb | grep 'surface')" == "WARN SMART: sdb"*"no complete surface read in 34 days (63% this cycle)"* ]] || fail_ "an overdue cycle warns"; pass
state_set "smart-$key" "$(( now - 34 * 86400 )) 15628053168 15628053168 - -"
[[ "$(run judge sdb | grep 'surface')" == "OK SMART: sdb"*"the whole surface read this cycle"* ]] || fail_ "complete"; pass
state_set "smart-$key-h0" 19000
ata sdb '.ata_smart_self_test_log.standard.table = [range(3) | {type: {string: "Selective offline"}, status: {string: "Interrupted (host reset)", passed: false}, lifetime_hours: (19500 + .)}]'
[[ "$(run judge sdb)" == *"WARN SMART: sdb"*"interrupted 3 times this cycle (Interrupted (host reset)): often the disk's own spin-down timer"* ]] || fail_ "three interruptions: said, with the drive's reason: $(run judge sdb)"; pass
! run judge sdb | grep 'last self-test failed' >/dev/null || fail_ "an interrupted test is no failed one"; pass

# ---- which disks ----
B=$T/byid; mkdir -p "$B"; SMART_BYID_DIR=$B
ln -s /dev/sdb "$B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345"; ln -s /dev/sdb "$B/wwn-0x5000cca264c6f0e1"; ln -s /dev/sdb1 "$B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345-part1"
[[ "$(smart_by_id sdb)" == "$B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345" ]] || fail_ "the most telling stable ID: $(smart_by_id sdb)"; pass
[[ "$(smart_by_id sdz)" == /dev/sdz ]] || fail_ "none: the plain path"; pass
findmnt() { case "${*: -1}" in /srv/data*) echo "/dev/mapper/vg-data" ;; /srv/share*) echo "nas:/media" ;; *) echo "/dev/sda2[/@]" ;; esac; }
lsblk() { case "$*" in *vg-data*) printf 'vg-data lvm\nsdb1 part\nsdb disk\nsdc1 part\nsdc disk\n' ;; *sda2*) printf 'sda2 part\nsda disk\n' ;; *-dnro*) printf 'sda disk\nsdb disk\nsdc disk\nloop0 loop\nsr0 rom\n' ;; esac; }
smart_existing() { echo "$1"; }
printf 'SMART_DISKS=roots\nCONFIG_ROOT=/opt/ms\nDATA_ROOT=/srv/data\nBACKUP_ROOT=/srv/share/backups\n' > "$ENV_FILE"
[[ "$(smart_root_disks | tr '\t' '|' | paste -sd' ')" == "-|backup: on nas:/media — not a disk read here (a share's disks are its own to watch; a pool's: choose them by ID) sda|config sdb|data sdc|data" ]] \
    || fail_ "roots traced to their disks, through LVM and btrfs, a share named: $(smart_root_disks | tr '\t' '|' | paste -sd' ')"; pass
[[ "$(smart_disks | cut -f1 | paste -sd' ')" == "share /dev/sda $B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345 /dev/sdc" ]] || fail_ "roots: by stable ID: $(smart_disks | cut -f1 | paste -sd' ')"; pass
env_set SMART_DISKS "ata-WDC_WD80EFAX-68KNBN0_VAJ12345,ata-GONE_123"
[[ "$(smart_disks | tr '\t' '|' | paste -sd' ')" == "$B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345|data gone|ata-GONE_123" ]] || fail_ "a list: a chosen disk gone: $(smart_disks)"; pass
SMART_BIN_DIRS=$T/nobin
[[ "$(run _doctor_smart)" == *"FAIL SMART_DISKS is "*"but smartmontools is not installed"* ]] || fail_ "no smartctl: a failure with its fix"; pass
mkdir -p "$T/sbin"; printf '#!/bin/sh\n' > "$T/sbin/smartctl"; chmod +x "$T/sbin/smartctl"
SMART_BIN_DIRS="$T/nobin $T/sbin"   # outside PATH, as /usr/sbin is for a user on Debian: still found
! command -v smartctl >/dev/null 2>&1 || fail_ "this test needs smartctl outside PATH"; pass
out=$(run _doctor_smart)
[[ "$out" == *"WARN a disk chosen for SMART is not here: ata-GONE_123"* && "$out" == *":: SMART: /dev/sda is not checked"* ]] || fail_ "doctor: the gone disk warns, one not chosen is said: $out"; pass
[[ -z "$(smart_disks_problem roots)$(smart_disks_problem "ata-X_1,nvme-Y_2")" && -n "$(smart_disks_problem 'sd b')" && -n "$(smart_disks_problem '')" ]] || fail_ "the setting's check"; pass

# ---- the night ----
printf 'SMART_DISKS=ata-WDC_WD80EFAX-68KNBN0_VAJ12345\nSMART_SHORT=daily\nSMART_LONG=monthly\nSMART_WINDOW_MIN=120\n' > "$ENV_FILE"
cp "$FX/sdb.json" "$FX/ata-WDC_WD80EFAX-68KNBN0_VAJ12345.json"
load_env() { :; }; svc_enabled_managed() { echo jellyfin; }
inuse_lines() { [[ -n "${WHO:-}" ]] && printf 'jellyfin\t%s\n' "$WHO"; return 0; }
maint_held() { [[ -n "${HELD:-}" ]]; }
night() { : > "$T/started"; run cmd_smart >/dev/null; cat "$T/started"; }
ata ata-WDC_WD80EFAX-68KNBN0_VAJ12345; rm -f "$STATE_DIR"/smart-*
[[ "$(HELD=1 run cmd_smart)" == *"another run holds the stack"* && ! -s "$T/started" ]] || fail_ "a run holding the stack: nothing starts"; pass
[[ "$(WHO="alice playing" run cmd_smart)" == *"someone is using the stack (alice playing)"* && ! -s "$T/started" ]] || fail_ "someone streaming: nothing starts"; pass
sleep() { :; }
SMART_WAIT_SHORT_MAX=0
slice=$(smart_slice_lbas 15628053168 1200 120)
[[ "$slice" == 1562805316 ]] || fail_ "a slice: the window's share of the drive's own estimate: $slice"; pass
[[ "$(smart_slice_lbas 1000 60 120)" == 1000 && "$(smart_slice_lbas 1000 0 120)" == 1000 ]] || fail_ "a drive faster than the window, or with no estimate: the whole"; pass
[[ "$(night)" == "-t short $B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345"$'\n'"-t select,0-1562805315 $B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345" ]] || fail_ "the first night: short, then the first slice: $(cat "$T/started")"; pass
k=$(smart_key "$B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345")
read -r c0 pos tot pend _ <<<"$(state_get "smart-$k")"
[[ "$pos $tot $pend" == "0 15628053168 0:1562805315" && "$(state_get "smart-$k-h0")" == 20000 ]] || fail_ "its state: the cycle, the pending slice, the power-on hours: $(state_get "smart-$k")"; pass
[[ "$(night)" == "-t select,0-1562805315 $B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345" ]] || fail_ "no short again within the day; the slice not read yet: read again: $(cat "$T/started")"; pass
ata ata-WDC_WD80EFAX-68KNBN0_VAJ12345 '.ata_smart_selective_self_test_log.table[0] |= (.lba_min = 0 | .lba_max = 1562805315) | .ata_smart_self_test_log.standard.table[0] = {type: {string: "Selective offline"}, status: {string: "Completed without error", passed: true}, lifetime_hours: 20002}'
[[ "$(night)" == "-t select,1562805316-3125610631 $B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345" ]] || fail_ "the span read: the next one: $(cat "$T/started")"; pass
ata ata-WDC_WD80EFAX-68KNBN0_VAJ12345 '.ata_smart_data.self_test.status = {value: 249, remaining_percent: 90}'
[[ "$(night)" == "" ]] || fail_ "a test running: never touched"; pass
ata ata-WDC_WD80EFAX-68KNBN0_VAJ12345
state_set "smart-$k" "$(( EPOCHSECONDS - 3 * 86400 )) 15628053168 15628053168 - -"
[[ "$(night)" == "" ]] || fail_ "the surface read, the cycle's days not over: nothing: $(cat "$T/started")"; pass
state_set "smart-$k" "$(( EPOCHSECONDS - 31 * 86400 )) 15628053168 15628053168 - -"
[[ "$(night)" == "-t select,0-1562805315 $B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345" ]] || fail_ "a new cycle, from the start: $(cat "$T/started")"; pass
# a drive with no selective self-tests: the whole test once a cycle
ata ata-WDC_WD80EFAX-68KNBN0_VAJ12345 'del(.ata_smart_selective_self_test_log)'; rm -f "$STATE_DIR"/smart-*
[[ "$(night | tail -1)" == "-t long $B/ata-WDC_WD80EFAX-68KNBN0_VAJ12345" ]] || fail_ "whole: the long test: $(cat "$T/started")"; pass
ata ata-WDC_WD80EFAX-68KNBN0_VAJ12345 'del(.ata_smart_selective_self_test_log) | .ata_smart_self_test_log.standard.table[0] = {type: {string: "Extended offline"}, status: {string: "Completed without error", passed: true}, lifetime_hours: 20020}'
[[ "$(night)" == "" ]] || fail_ "whole, completed this cycle: not again: $(cat "$T/started")"; pass
read -r _ _ _ _ done_at <<<"$(state_get "smart-$k")"; [[ "$done_at" =~ ^[0-9]+$ ]] || fail_ "its completion kept: $(state_get "smart-$k")"; pass
printf 'SMART_DISKS=off\n' > "$ENV_FILE"; [[ "$(night)" == "" ]] || fail_ "off: nothing"; pass
unset -f sleep

# ---- apply-timer: the package and the timer ----
host_pkg_installed() { [[ -n "${INST:-}" ]]; }; host_pkg_mark() { echo "mark $1" >> "$T/pkg"; }; host_pkg_unmark() { echo "unmark $1" >> "$T/pkg"; }
host_pkg_ours() { [[ -n "${OURS:-}" ]]; }
apply_timer() { echo "timer $1 $3 $4" >> "$T/pkg"; }
sudo() { echo "sudo $*" >> "$T/pkg"; }
ap() { : > "$T/pkg"; ( smart_apply ) >/dev/null 2>&1; paste -sd'|' "$T/pkg"; }
printf 'SMART_DISKS=roots\n' > "$ENV_FILE"
[[ "$(ap)" == "sudo apt-get -o DPkg::Lock::Timeout=600 install -y -qq --no-install-recommends smartmontools|mark smartmontools|timer mediastack-smart smart SMART_SCHEDULE" ]] || fail_ "on: installed, marked ours, the timer: $(ap)"; pass
[[ "$(INST=1 ap)" == "timer mediastack-smart smart SMART_SCHEDULE" ]] || fail_ "on, already there: the timer only: $(INST=1 ap)"; pass
printf 'SMART_DISKS=off\n' > "$ENV_FILE"
[[ "$(INST=1 OURS=1 ap)" == "sudo systemctl disable --now mediastack-smart.timer|sudo apt-get -o DPkg::Lock::Timeout=600 purge -y -qq smartmontools|unmark smartmontools" ]] || fail_ "off: the timer, and the package this install put there: $(INST=1 OURS=1 ap)"; pass
[[ "$(INST=1 ap)" == "sudo systemctl disable --now mediastack-smart.timer" ]] || fail_ "off: a package that was yours stays: $(INST=1 ap)"; pass
[[ "$(OURS=1 fp_smart)" == $'smart\tpkg\tsmartmontools\tremove' && "$(INST=1 fp_smart)" == $'smart\tpkg\tsmartmontools\tkeep' ]] || fail_ "the footprint: removed when ours, kept when yours"; pass
[[ " ${FOOTPRINT_FEATURES[*]} " == *" smart "* ]] && fp_timers | grep 'mediastack-smart.timer' >/dev/null || fail_ "the footprint lists the feature and its units"; pass

# ---- the checksums' night ----
printf 'SMART_DISKS=roots\nDATA_ROOT=/srv/data\n' > "$ENV_FILE"
sudo() { [[ "$1" == smartctl ]] && { cat "$FX/$(basename "${*: -1}").json"; return 0; }; "$@"; }
ata sdb; ata sdc
smart_testing_under /srv/data/media && fail_ "no test running: the checksums read"; pass
ata sdc '.ata_smart_data.self_test.status = {value: 249, remaining_percent: 40}'
smart_testing_under /srv/data/media || fail_ "a test on one of its disks: they wait"; pass
grep -qF 'smart_testing_under "$(manifest_root)"' lib/checksum.sh || fail_ "the checksums' night asks"; pass

# ---- support: the disks' IDs and serials redacted ----
rules=$(support_redaction_rules 2>/dev/null | awk -F'\t' '$3 == "disks" { print $1 "=" $2 }' | paste -sd' ')
for want in "ata-WDC_WD80EFAX-68KNBN0_VAJ12345=<disk-" "ata-wdc_wd80efax-68knbn0_vaj12345=<disk-" "VAJ12345=<serial-" "vaj12345=<serial-" "wwn-0x5000cca264c6f0e1=<disk-"; do
    [[ "$rules" == *"$want"* ]] || fail_ "support redacts $want: $rules"
done; pass
[[ "$rules" != *part1* ]] || fail_ "a partition's link is no disk"; pass

# ---- configure, the upgrade ----
printf 'ENV_SCHEMA=65\n' > "$ENV_FILE"
( migrate_env_65_to_66 ) >/dev/null
[[ "$(env_get SMART_DISKS) | $(env_get SMART_SCHEDULE)" == "off | *-*-* 03:45" ]] || fail_ "the upgrade: off until chosen, the schedule set"; pass
( printf 'SMART_DISKS=all\n' > "$ENV_FILE"; migrate_env_65_to_66 ) >/dev/null; [[ "$(env_get SMART_DISKS)" == all ]] || fail_ "the upgrade keeps a choice already made"; pass
printf 'SMART_DISKS=off\n' > "$ENV_FILE"
( Q_MODE=quick; CONFIGURE_FRESH=1; _configure_smart ) >/dev/null; [[ "$(env_get SMART_DISKS)" == roots ]] || fail_ "quick, a first run: roots"; pass
printf 'SMART_DISKS=off\n' > "$ENV_FILE"
( Q_MODE=quick; CONFIGURE_FRESH=0; _configure_smart ) >/dev/null; [[ "$(env_get SMART_DISKS)" == off ]] || fail_ "quick, a re-run: the choice kept"; pass
( declare -gA ANSWER=([SMART_DISKS]="sd b"); ANSWERS_PASS=check; ANSWERS_PROBLEMS=$T/probs; : > "$T/probs"; _configure_smart; cat "$T/probs" ) | grep "SMART_DISKS: 'sd b' is not roots, all, off, or disk IDs" >/dev/null || fail_ "a written answer is checked"; pass
[[ "$(env_recommended SMART_DISKS)" == roots ]] || fail_ "roots is the recommended answer"; pass

echo "OK smart: $checks checks"
