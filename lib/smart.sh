#!/usr/bin/env bash
# lib/smart.sh — the disks' own health (docs/design-host-health.md, section 4).
#
# Which disks: SMART_DISKS — roots (the disks under the stack's folders,
# traced again at every run), all (every disk the box shows), a list of
# stable IDs (/dev/disk/by-id names, comma-separated), or off. Not off:
# smartmontools is installed (apply-timer, recorded in the footprint), its
# own smartd left running as the package starts it.
#
# Doctor reads each disk (smartctl -j -a, a sleeping disk left asleep) and
# judges it: the overall verdict, the counts that mean a dying surface
# (rising since the last run: a failure), the self-test log, the coverage of
# the long test this cycle and the tests that keep being interrupted.
#
# Self-tests (smart: the mediastack-smart timer, SMART_SCHEDULE) start only
# when nobody streams and no other run holds the stack (an update, a backup,
# the checksums); a night that cannot start is skipped, the cycle stretched.
# Short (~2 min): SMART_SHORT. The long one, the whole surface once a cycle
# (SMART_LONG): in nightly slices where the drive can (selective self-tests,
# sized to SMART_WINDOW_MIN from the drive's own estimate), whole where it
# cannot (an NVMe's takes minutes). A running test is never aborted; one
# that was interrupted is started again the next night.
#
# Each disk's progress is state (smart-<id>): the slice's position, the
# cycle's start, a pending slice. The doctor checks read state and the
# drive; only `smart` starts anything. Sourced by the entrypoint.

SMART_PKG=smartmontools
SMART_UNIT=mediastack-smart
SMART_INTERRUPTS_WARN=3      # interruptions of the long test in one cycle: doctor says why
SMART_WEAR_WARN_PCT=90       # an NVMe's own "percentage used"
SMART_WAIT_SHORT_MAX=600     # seconds the night waits for short tests to end before the long ones start

SMART_BIN_DIRS="/usr/sbin /usr/bin /sbin"   # where the package puts smartctl: /usr/sbin, outside a user's PATH on Debian (found live 15 Dec 2026)
smart_installed() { local d; for d in $SMART_BIN_DIRS; do [[ -x "$d/smartctl" ]] && return 0; done; return 1; }
smart_ctl() { sudo smartctl "$@" 2>/dev/null; }   # smartctl's own exit bits are read from its JSON (.smartctl.exit_status)
smart_cycle_days() { case "$(env_get SMART_LONG)" in quarterly) echo 91 ;; off) echo 0 ;; *) echo 30 ;; esac; }
smart_short_days() { case "$(env_get SMART_SHORT)" in weekly) echo 7 ;; off) echo 0 ;; *) echo 1 ;; esac; }
smart_on() { [[ "$(env_get SMART_DISKS)" != off ]]; }
smart_key() { local k=${1##*/}; k=${k,,}; echo "${k//[^a-z0-9._-]/_}"; }   # smart_key DEV -> its name in state and the record

smart_disks_problem() { # smart_disks_problem VALUE -> why it is refused ("" when it is fine)
    local v=$1 id
    case "$v" in roots|all|off) return 0 ;; "") echo "empty: roots, all, off, or disks by ID"; return 0 ;; esac
    [[ "$v" =~ ^[A-Za-z0-9._:,-]+$ ]] || { echo "'$v' is not roots, all, off, or disk IDs (names under /dev/disk/by-id, comma-separated, no spaces)"; return 0; }
    for id in ${v//,/ }; do
        [[ "$id" =~ ^[A-Za-z0-9._:-]+$ ]] || { echo "'$id' is not a disk's ID (a name under /dev/disk/by-id)"; return 0; }
    done
}

# ---- which disks ----
smart_by_id() { # smart_by_id NAME (sdb, nvme0n1) -> its stable /dev/disk/by-id path, the most telling kind first; the plain /dev path when it has none
    local dev=/dev/$1 l best="" rank r=9
    for l in "${SMART_BYID_DIR:-/dev/disk/by-id}"/*; do
        [[ ( -L "$l" || -e "$l" ) && "$l" != *-part* ]] || continue
        [[ "$(readlink -f "$l")" == "$dev" ]] || continue
        case "${l##*/}" in ata-*|nvme-[!e]*|scsi-[!0-9]*) rank=1 ;; usb-*) rank=2 ;; nvme-eui*|scsi-*) rank=3 ;; *) rank=4 ;; esac
        (( rank < r )) && { r=$rank; best=$l; }
    done
    echo "${best:-$dev}"
}
smart_existing() { local p=$1; while [[ -n "$p" && "$p" != / && ! -e "$p" ]]; do p=$(dirname "$p"); done; echo "${p:-/}"; }   # disk_existing without sudo: configure asks it, and asks no sudo
smart_root_disks() { # the physical disks under the stack's folders -> NAME<TAB>labels, one disk a line; a folder on a share or no disk: "-<TAB>label: why"
    local r p src d l
    local -A labels=()
    for r in "${ROOTS[@]}"; do
        p=${Q_ROOT[$r]:-$(env_get "$r")}; [[ -n "$p" ]] || continue   # configure's new answer first
        if path_in_hung "$p"; then printf -- '-\t%s: does not answer — a hung share, not read\n' "$(l=${r%_ROOT}; echo "${l,,}")"; continue; fi
        src=$(with_limit findmnt -no SOURCE --target "$(smart_existing "$p")" 2>/dev/null | sed -n 1p) || src=""
        src=${src%%\[*}   # btrfs: /dev/sda1[/@]
        l=${r%_ROOT}; l=${l,,}
        if [[ "$src" != /dev/* ]]; then printf -- '-\t%s: on %s — not a disk read here (a share'"'"'s disks are its own to watch; a pool'"'"'s: choose them by ID)\n' "$l" "${src:-?}"; continue; fi
        for d in $(lsblk -nrso NAME,TYPE "$src" 2>/dev/null | awk '$2 == "disk" { print $1 }' | sort -u); do
            labels[$d]+="${labels[$d]:+, }$l"
        done
    done
    for d in "${!labels[@]}"; do printf '%s\t%s\n' "$d" "${labels[$d]}"; done | sort
}
smart_all_disks() { lsblk -dnro NAME,TYPE 2>/dev/null | awk '$2 == "disk" && $1 !~ /^(loop|zram|ram|sr|fd)/ { print $1 }'; }
smart_disks() { # -> DEV<TAB>labels for every disk SMART_DISKS names (DEV a by-id path); a chosen one gone: "gone<TAB>ID"
    local v id d l
    v=$(env_get SMART_DISKS)
    case "$v" in
        off) return 0 ;;
        roots) while IFS=$'\t' read -r d l; do
                   if [[ "$d" == - ]]; then printf 'share\t%s\n' "$l"; else printf '%s\t%s\n' "$(smart_by_id "$d")" "$l"; fi
               done < <(smart_root_disks) ;;
        all) for d in $(smart_all_disks); do printf '%s\t%s\n' "$(smart_by_id "$d")" "$(smart_held_by "$d")"; done ;;
        *) for id in ${v//,/ }; do
               if [[ -L "${SMART_BYID_DIR:-/dev/disk/by-id}/$id" || -e "${SMART_BYID_DIR:-/dev/disk/by-id}/$id" ]]; then
                   d=$(readlink -f "${SMART_BYID_DIR:-/dev/disk/by-id}/$id"); printf '%s\t%s\n' "${SMART_BYID_DIR:-/dev/disk/by-id}/$id" "$(smart_held_by "${d##*/}")"
               else printf 'gone\t%s\n' "$id"; fi
           done ;;
    esac
}
smart_held_by() { awk -F'\t' -v d="$1" '$1 == d { print $2 }' <(smart_root_disks); }   # smart_held_by NAME -> the stack's folders on it ("" when none)

# ---- reading one disk ----
SMART_ASLEEP_RC=61   # smartctl's exit status when it left a sleeping disk asleep (-n standby,61)
smart_read() { sudo smartctl -j -a -n "standby,$SMART_ASLEEP_RC" "$1" 2>/dev/null; }   # smart_read DEV -> smartctl's JSON; a disk asleep stays asleep (rc SMART_ASLEEP_RC)
smart_method() { # smart_method JSON -> sliced | whole | reading | asleep | none<TAB>why
    jq -r '
        (.smartctl.exit_status // 0) as $x
        | ([.smartctl.messages[]?.string] | join("; ")) as $why
        | if $x == 61 or ($why | test("STANDBY mode|SLEEP mode"; "i")) then "asleep"
          elif ($x % 4 >= 2) or (.smart_support.available == false) or ($x % 8 >= 4 and .smart_status == null) then "none\t\($why | if . == "" then "SMART is not reachable" else . end)"
          elif .device.protocol == "NVMe" then "whole"
          elif .device.protocol == "ATA" then
              (if (.ata_smart_data.capabilities.self_tests_supported // false) | not then "reading"
               elif .ata_smart_selective_self_test_log then "sliced" else "whole" end)
          elif .device.protocol == "SCSI" then "whole"
          else "none\t\(if $why == "" then "the drive answers in a way this does not read" else $why end)" end' <<<"$1" 2>/dev/null || printf 'none\tsmartctl gave nothing to read\n'
}
smart_running() { # smart_running JSON -> the percent left of a test running now ("" when none)
    jq -r 'if .device.protocol == "NVMe" then
               (.nvme_self_test_log.current_self_test_operation.value // 0) as $o
               | if $o != 0 then "\(100 - (.nvme_self_test_log.current_self_test_completion_percent // 0))" else "" end
           else
               (.ata_smart_data.self_test.status.value // 0) as $v
               | if ($v / 16 | floor) == 15 then "\(.ata_smart_data.self_test.status.remaining_percent // ($v % 16 * 10))" else "" end
           end' <<<"$1" 2>/dev/null
}
smart_label() { # smart_label JSON NAME -> "sdb (WDC WD80EFAX, 8.00 TB)": never the serial
    jq -r --arg n "$2" '"\($n) (\(.model_name // .model_family // "unknown model"), \((.user_capacity.bytes // 0) / 1e12 * 100 | floor / 100) TB)"' <<<"$1" 2>/dev/null || echo "$2"
}
smart_power_hours() { jq -r '.power_on_time.hours // empty' <<<"$1" 2>/dev/null; }

# ---- doctor ----
_doctor_smart() {
    hr "doctor: disks (SMART)"
    if ! smart_on; then info "SMART is off (SMART_DISKS=off) — the disks' own health is not read; choose disks: ./mediastack.sh configure"; return 0; fi
    if ! smart_installed; then
        d_fail "SMART_DISKS is $(env_get SMART_DISKS), but smartmontools is not installed" "the disks' own health cannot be read" "./mediastack.sh apply-timer"
        return 0
    fi
    local dev labels n=0 chosen=" "
    while IFS=$'\t' read -r dev labels; do
        case "$dev" in
            gone)  warn "a disk chosen for SMART is not here: $labels — choose again: ./mediastack.sh configure"; continue ;;
            share) info "SMART: $labels"; continue ;;
        esac
        n=$((n + 1)); chosen+="$(readlink -f "$dev") "
        smart_doctor_disk "$dev" "$labels"
    done < <(smart_disks)
    (( n )) || info "SMART: no disk to read (SMART_DISKS=$(env_get SMART_DISKS))"
    if [[ "$(env_get SMART_DISKS)" != all ]]; then   # a disk not chosen, the choice made before it came
        local d
        for d in $(smart_all_disks); do
            [[ "$chosen" == *" /dev/$d "* ]] && continue
            [[ "$(env_get SMART_DISKS)" == roots && -z "$(smart_held_by "$d")" ]] && continue   # roots: only the stack's disks were asked for
            info "SMART: /dev/$d is not checked (chosen before it came?) — choose again: ./mediastack.sh configure"
        done
    fi
    return 0
}

smart_doctor_disk() { # smart_doctor_disk DEV LABELS — read and judge one disk
    local dev=$1 labels=$2 j m why name key rc=0
    name=$(readlink -f "$dev"); name=${name##*/}; key=$(smart_key "$dev")
    j=$(smart_read "$dev") || rc=$?
    if (( rc == SMART_ASLEEP_RC )); then m=asleep; else IFS=$'\t' read -r m why <<<"$(smart_method "$j")"; fi
    local label; label="$(smart_label "$j" "$name")${labels:+ — $labels}"
    case "$m" in
        asleep) info "SMART: $label is asleep — not woken to be read (read the next time it is awake)"; return 0 ;;
        none)   UNTRUSTED=$why info "SMART: $label — none: $why (a VM's disk, or a bridge that does not pass SMART on)"; return 0 ;;
    esac
    smart_judge "$j" "$label" "$key"
    smart_judge_log "$j" "$label" "$key" "$m"
}

smart_judge() { # smart_judge JSON LABEL KEY — the verdict and the counts; rising since the last run: a failure
    local j=$1 label=$2 key=$3 passed temp fails=0 c v prev
    passed=$(jq -r '.smart_status.passed | tostring' <<<"$j")   # not // : false is a value
    temp=$(jq -r '.temperature.current // .nvme_smart_health_information_log.temperature // empty' <<<"$j")
    # for the report (lib/report.sh): the verdict, the temperature, and NVMe's wear, as data
    doctor_metric "smart.$key.passed" "$passed"
    [[ -z "$temp" ]] || doctor_metric "smart.$key.temp" "$temp"
    jq -e '.device.protocol == "NVMe"' <<<"$j" >/dev/null 2>&1 \
        && doctor_metric "smart.$key.wear" "$(jq -r '.nvme_smart_health_information_log.percentage_used // empty' <<<"$j")"
    if [[ "$passed" == false ]]; then
        d_fail "SMART: $label says it is FAILING (its own overall verdict)" "the drive itself predicts its failure" \
            "copy what is on it now; replace it — then: ./mediastack.sh configure (choose the new disk)"
        fails=1
    fi
    # the counts: NAME<TAB>VALUE<TAB>what (warn when > 0, fail when it rose); and NVMe's limits
    while IFS=$'\t' read -r c v what; do
        [[ "$v" =~ ^[0-9]+$ ]] || continue
        prev=$(doctor_prev "smart.$key.$c"); doctor_metric "smart.$key.$c" "$v"
        (( v > 0 )) || continue
        if [[ -n "$prev" ]] && (( v > prev )) && [[ "$c" != crc ]]; then
            d_fail "SMART: $label — $what $v, rising (was $prev at the last doctor run)" "a surface dying grows these counts; once they rise, the disk is going" \
                "copy what is on it now and replace it; until then nothing new on it"
        elif [[ "$c" == crc ]]; then warn "SMART: $label — $what $v${prev:+ (was $prev)}: usually the cable or its connector — reseat or replace it"
        else warn "SMART: $label — $what $v (not rising since the last run: watch it)"; fi
        fails=1
    done < <(jq -r '
        if .device.protocol == "NVMe" then
            .nvme_smart_health_information_log as $h
            | ["media", ($h.media_errors // 0), "media errors"]
        elif .device.protocol == "SCSI" then
            ["grown", (.scsi_grown_defect_list // 0), "grown defects"]
        else
            (.ata_smart_attributes.table // []) as $t
            | (["realloc", 5, "reallocated sectors"], ["pending", 197, "sectors pending reallocation"],
               ["offline", 198, "uncorrectable sectors"], ["crc", 199, "interface (CRC) errors"]) as [$k, $id, $w]
            | [$k, ([$t[] | select(.id == $id) | .raw.value][0] // 0), $w]
        end | @tsv' <<<"$j" 2>/dev/null)
    if jq -e '.device.protocol == "NVMe"' <<<"$j" >/dev/null 2>&1; then
        local cw sp th used
        read -r cw sp th used < <(jq -r '.nvme_smart_health_information_log | "\(.critical_warning // 0) \(.available_spare // 100) \(.available_spare_threshold // 0) \(.percentage_used // 0)"' <<<"$j")
        if (( cw > 0 )); then
            d_fail "SMART: $label — critical warning $cw (its own)" "the drive flags a critical condition: spare, temperature, reliability or read-only" "copy what is on it now; replace it"; fails=1
        fi
        if (( sp < th )); then
            d_fail "SMART: $label — spare $sp% below its threshold $th%" "it has run out of the blocks it replaces worn ones with" "copy what is on it now; replace it"; fails=1
        fi
        (( used >= SMART_WEAR_WARN_PCT )) && { warn "SMART: $label — $used% of its rated wear used: plan its replacement"; fails=1; }
    fi
    (( fails )) || ok "SMART: $label — healthy${temp:+, ${temp}°C}"
    return 0
}

smart_judge_log() { # smart_judge_log JSON LABEL KEY METHOD — the last test's result, the cycle's coverage and interruptions
    local j=$1 label=$2 key=$3 m=$4 last st days now=$EPOCHSECONDS left
    last=$(jq -r '
        if .device.protocol == "NVMe" then (.nvme_self_test_log.table[0] // empty) | "\(.self_test_result.value // 0)\t\(.self_test_result.string // "")\t\(.lba // "")"
        else (.ata_smart_self_test_log.standard.table[0] // empty) | "\(if .status.passed == false then 1 else 0 end)\t\(.status.string // "")\t\(.lba // "")" end' <<<"$j" 2>/dev/null) || last=""
    if [[ -n "$last" ]]; then
        local bad what lba; IFS=$'\t' read -r bad what lba <<<"$last"
        if [[ "$bad" != 0 && ! "$what" =~ [Ii]nterrupt|[Aa]bort ]]; then
            UNTRUSTED=$what d_fail "SMART: $label — its last self-test failed: $what${lba:+, first bad sector $lba}" \
                "a self-test that cannot read the surface found it unreadable there" "copy what is on it now; replace it"
        fi
    fi
    left=$(smart_running "$j")
    [[ -n "$left" ]] && info "SMART: $label — a self-test is running, $left% left"
    days=$(smart_cycle_days)
    (( days )) || return 0
    case "$m" in
        reading) info "SMART: $label — reading only: the drive (or its bridge) runs no self-tests; its values are judged, its surface is not read"; return 0 ;;
    esac
    st=$(state_get "smart-$key")
    local cstart pos total pend done_at
    read -r cstart pos total pend done_at <<<"$st"
    if [[ -z "$cstart" ]]; then info "SMART: $label — long test ($m): not started yet (the first night it can, under SMART_SCHEDULE)"; return 0; fi
    if [[ "$m" == sliced ]]; then
        local pct=$(( total > 0 ? pos * 100 / total : 0 )); (( pct > 100 )) && pct=100
        if (( pos >= total )); then ok "SMART: $label — the whole surface read this cycle (since $(date -d "@$cstart" '+%d %b'))"
        elif (( now - cstart > days * 86400 )); then
            warn "SMART: $label — no complete surface read in $(( (now - cstart) / 86400 )) days ($pct% this cycle): nights skipped (streams, other runs) or slices interrupted — or the cycle cannot keep up: SMART_LONG=quarterly"
        else ok "SMART: $label — $pct% of its surface read this cycle (since $(date -d "@$cstart" '+%d %b'))"; fi
    else
        if [[ -n "$done_at" && "$done_at" != - ]] && (( now - done_at <= days * 86400 )); then ok "SMART: $label — long test complete $(date -d "@$done_at" '+%d %b')"
        elif (( now - cstart > days * 86400 )); then warn "SMART: $label — no complete long test in $(( (now - cstart) / 86400 )) days"
        else ok "SMART: $label — long test started $(date -d "@$cstart" '+%d %b'), not complete yet"; fi
    fi
    smart_interrupts "$j" "$label" "$key"
}

smart_interrupts() { # smart_interrupts JSON LABEL KEY — long tests interrupted this cycle: from SMART_INTERRUPTS_WARN, said with the drive's reason
    local j=$1 label=$2 hours n why
    hours=$(state_get "smart-$3-h0") || true
    read -r n why < <(jq -r --argjson h "${hours:-0}" '
        [(.ata_smart_self_test_log.standard.table // [])[]
         | select((.lifetime_hours // 0) >= $h)
         | select(.type.string | test("Extended|Selective|long"; "i"))
         | select(.status.string | test("interrupt|abort"; "i"))] as $i
        | "\($i | length) \($i[0].status.string // "")"' <<<"$j" 2>/dev/null) || return 0
    (( ${n:-0} >= SMART_INTERRUPTS_WARN )) || return 0
    UNTRUSTED=$why warn "SMART: $label — its long test interrupted $n times this cycle ($why): often the disk's own spin-down timer (hdparm -S; the stack leaves it alone), a reboot, or power — a surface read that never completes proves nothing"
}

# ---- the night's self-tests ----
cmd_smart() { # the night's self-tests (mediastack-smart.timer)
    load_env
    smart_on || return 0
    smart_installed || die "SMART_DISKS is $(env_get SMART_DISKS), but smartmontools is not installed — ./mediastack.sh apply-timer"
    if maint_held; then info "another run holds the stack (an update, a backup, the checksums) — no self-test starts tonight"; return 0; fi
    local who
    # shellcheck disable=SC2046  # a word list of services
    who=$(inuse_lines $(svc_enabled_managed) 2>/dev/null | cut -f2 | paste -sd';') || true
    if [[ -n "$who" ]]; then info "someone is using the stack ($who) — no self-test starts tonight"; return 0; fi
    local dev labels shorts=() longs=()
    while IFS=$'\t' read -r dev labels; do
        [[ "$dev" == gone || "$dev" == share ]] && continue
        smart_night_short "$dev" && shorts+=("$dev")
        longs+=("$dev")
    done < <(smart_disks)
    (( ${#shorts[@]} )) && smart_wait_short "${shorts[@]}"
    for dev in "${longs[@]}"; do smart_night_long "$dev"; done
    return 0
}

smart_night_short() { # smart_night_short DEV -> rc 0 when a short test started
    local dev=$1 key days last j m
    days=$(smart_short_days); (( days )) || return 1
    key=$(smart_key "$dev"); last=$(state_get "smart-$key-short")
    [[ -n "$last" ]] && (( EPOCHSECONDS - last < days * 86400 - 3600 )) && return 1   # an hour's slack: the timer's own drift
    j=$(smart_ctl -j -a "$dev") || true
    IFS=$'\t' read -r m _ <<<"$(smart_method "$j")"
    [[ "$m" == none || "$m" == reading ]] && return 1
    [[ -n "$(smart_running "$j")" ]] && { info "SMART: $dev — a test is running: left to finish"; return 1; }
    if smart_ctl -t short "$dev" >/dev/null; then state_set "smart-$key-short" "$EPOCHSECONDS"; ok "SMART: $dev — short self-test started"; return 0; fi
    warn "SMART: $dev — the short self-test did not start: sudo smartctl -t short $dev"; return 1
}
smart_wait_short() { # smart_wait_short DEV... — until their short tests end (SMART_WAIT_SHORT_MAX at most): the long ones start after
    local dev t=0 busy
    while (( t < SMART_WAIT_SHORT_MAX )); do
        busy=0
        for dev in "$@"; do [[ -n "$(smart_running "$(smart_ctl -j -c "$dev")")" ]] && busy=1; done
        (( busy )) || return 0
        sleep 15; t=$((t + 15))
    done
    info "SMART: a short test still runs after $(( SMART_WAIT_SHORT_MAX / 60 )) min — its disk's long test waits for the next night"
}

smart_night_long() { # smart_night_long DEV — the next slice, or the whole test once a cycle; never over a running test
    local dev=$1 key days j m st cstart pos total pend done_at ext slice end now=$EPOCHSECONDS
    days=$(smart_cycle_days); (( days )) || return 0
    key=$(smart_key "$dev")
    j=$(smart_ctl -j -a "$dev") || true
    IFS=$'\t' read -r m _ <<<"$(smart_method "$j")"
    [[ "$m" == sliced || "$m" == whole ]] || return 0
    if [[ -n "$(smart_running "$j")" ]]; then info "SMART: $dev — a test is running: left to finish (never aborted)"; return 0; fi
    st=$(state_get "smart-$key"); read -r cstart pos total pend done_at <<<"$st"
    total=$(jq -r '.user_capacity.blocks // 0' <<<"$j")
    (( total > 0 )) || { warn "SMART: $dev — its size cannot be read: no long test"; return 0; }
    # a new cycle: none yet, or the last one's days are over and its surface was read
    if [[ -z "$cstart" ]] || { (( now - cstart >= days * 86400 )) && { (( pos >= total )) || [[ "$m" == whole && -n "$done_at" && "$done_at" != - ]]; }; }; then
        cstart=$now; pos=0; pend=-; done_at=-
        state_set "smart-$key-h0" "$(smart_power_hours "$j")"
    fi
    if [[ "$m" == whole ]]; then
        smart_whole_outcome "$j" "$key" "$cstart" "$done_at" && done_at=$SMART_DONE
        if [[ "$done_at" != - ]] || [[ "$pend" != - && "$pend" == running ]]; then
            state_set "smart-$key" "$cstart 0 $total - $done_at"; return 0
        fi
        if smart_ctl -t long "$dev" >/dev/null; then
            state_set "smart-$key" "$cstart 0 $total running -"; ok "SMART: $dev — long self-test started (the whole surface, $(jq -r '.ata_smart_data.self_test.polling_minutes.extended // "a few"' <<<"$j") min)"
        else warn "SMART: $dev — the long self-test did not start: sudo smartctl -t long $dev"; state_set "smart-$key" "$cstart 0 $total - -"; fi
        return 0
    fi
    # sliced: a pending slice that completed moves the position on; one interrupted is read again
    if [[ "$pend" != - && -n "$pend" ]]; then
        if smart_slice_done "$j" "${pend%%:*}" "${pend#*:}"; then pos=$(( ${pend#*:} + 1 )); fi
        pend=-
    fi
    if (( pos >= total )); then state_set "smart-$key" "$cstart $pos $total - $done_at"; return 0; fi
    ext=$(jq -r '.ata_smart_data.self_test.polling_minutes.extended // 0' <<<"$j")
    slice=$(smart_slice_lbas "$total" "$ext" "$(env_get SMART_WINDOW_MIN)")
    end=$(( pos + slice - 1 )); (( end >= total )) && end=$(( total - 1 ))
    if smart_ctl -t "select,$pos-$end" "$dev" >/dev/null; then
        state_set "smart-$key" "$cstart $pos $total $pos:$end $done_at"
        ok "SMART: $dev — long test, the next slice: $(( (end + 1) * 100 / total ))% of its surface once it ends"
    else
        state_set "smart-$key" "$cstart $pos $total - $done_at"
        warn "SMART: $dev — the slice did not start: sudo smartctl -t select,$pos-$end $dev"
    fi
}
smart_slice_lbas() { # smart_slice_lbas TOTAL EXTENDED-MINUTES WINDOW-MINUTES -> the blocks a night's slice reads: the window's share of the whole test
    local total=$1 ext=$2 win=${3:-120}
    (( ext > 0 )) || { echo "$total"; return 0; }
    (( win >= ext )) && { echo "$total"; return 0; }
    echo $(( total * win / ext > 0 ? total * win / ext : 1 ))
}
smart_slice_done() { # smart_slice_done JSON START END -> rc 0 when the drive's log says that span was read without error
    jq -e --argjson s "$2" --argjson e "$3" '
        any((.ata_smart_selective_self_test_log.table // [])[]; (.lba_min // -1) == $s and (.lba_max // -1) == $e)
        and ((.ata_smart_self_test_log.standard.table[0] // {}) | (.type.string | test("Selective"; "i")) and .status.passed == true)' <<<"$1" >/dev/null 2>&1
}
SMART_DONE=""
smart_whole_outcome() { # smart_whole_outcome JSON KEY CYCLE-START DONE -> rc 0 and SMART_DONE=now when an extended test completed this cycle
    [[ "$4" != - && -n "$4" ]] && return 1
    local h0; h0=$(state_get "smart-$2-h0")
    jq -e --argjson h "${h0:-0}" '
        if .device.protocol == "NVMe" then any((.nvme_self_test_log.table // [])[]; (.self_test_code.string | test("Extended"; "i")) and (.self_test_result.value // 1) == 0 and (.power_on_hours // 0) >= $h)
        else any((.ata_smart_self_test_log.standard.table // [])[]; (.type.string | test("Extended"; "i")) and .status.passed == true and (.lifetime_hours // 0) >= $h) end' <<<"$1" >/dev/null 2>&1 || return 1
    SMART_DONE=$EPOCHSECONDS
}

# ---- the package and the timer (apply-timer) ----
smart_apply() { # SMART_DISKS not off: smartmontools and the timer; off: neither (the package only when this install put it there)
    if smart_on; then
        if ! host_pkg_installed "$SMART_PKG"; then
            info "Installing $SMART_PKG (SMART_DISKS=$(env_get SMART_DISKS))..."
            # no recommends: they pull a mailer, and through it a mail server (exim4) a purge leaves behind
            host_apt install -y -qq --no-install-recommends "$SMART_PKG" >/dev/null || die "apt could not install $SMART_PKG (its error is above)."
            host_pkg_mark "$SMART_PKG"
        fi
        apply_timer "$SMART_UNIT" "Mediastack disk self-tests" "smart" SMART_SCHEDULE "Disk self-tests"
    else
        sudo systemctl disable --now "$SMART_UNIT.timer" 2>/dev/null || true
        if host_pkg_ours "$SMART_PKG" && host_pkg_installed "$SMART_PKG"; then
            host_apt purge -y -qq "$SMART_PKG" >/dev/null || die "apt could not remove $SMART_PKG (its error is above)."
            host_pkg_unmark "$SMART_PKG"; ok "$SMART_PKG removed (SMART_DISKS=off; this install had put it there)"
        fi
        ok "Disk self-tests off (SMART_DISKS=off)."
    fi
}

# ---- the checksums' night (lib/checksum.sh) ----
smart_testing_under() { # smart_testing_under PATH -> rc 0 when a self-test runs now on a disk under PATH (the checksums read elsewhere that night)
    smart_on && smart_installed || return 1
    local src d
    path_in_hung "$1" && return 1
    src=$(with_limit findmnt -no SOURCE --target "$(smart_existing "$1")" 2>/dev/null | sed -n 1p) || return 1
    src=${src%%\[*}
    [[ "$src" == /dev/* ]] || return 1
    for d in $(lsblk -nrso NAME,TYPE "$src" 2>/dev/null | awk '$2 == "disk" { print $1 }'); do
        [[ -n "$(smart_running "$(smart_ctl -j -c "/dev/$d")")" ]] && return 0
    done
    return 1
}
