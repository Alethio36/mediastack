#!/usr/bin/env bash
# lib/system.sh — the host's own updates, the owner's choice (step 12a.6):
# SYSTEM_UPDATES=off|docker|os-tool|full, off by default, set by
# ./mediastack.sh system-updates (which warns and asks before anything past
# docker: the host is the owner's, and this reaches outside the stack).
#   off      nothing done; doctor and the update run say what waits (ops told)
#   docker   the Docker engine's packages, in the update window, before the
#            image pulls: one downtime, ending in the update's own recreate,
#            leak gate and rewire (an engine upgrade restarts the daemon —
#            found live 17 Nov 2026, it was the one package that hit the stack)
#   os-tool  docker, and the OS's own unattended-upgrades — security only by
#            default (SYSTEM_UPDATES_ORIGINS=all: everything) — run by the
#            update window instead of apt's own daily timer
#   full     the host's whole `apt-get upgrade`, its config files kept, held
#            packages left alone. Never a dist-upgrade or a release upgrade:
#            what is held back for one (new or removed packages) is told to ops
# A reboot the host asks for: SYSTEM_REBOOT=on, the update window's last step,
# through the interruption gate; the boot guard proves the VPN again.
# apt only (Debian, Ubuntu): any other host refuses every level but off.
#
# Nothing is rolled back by uninstall: what was upgraded stays, and so does
# unattended-upgrades. Only mediastack's own glue goes (SYSTEM_UU_OVERRIDE),
# which hands the OS's own daily security run back to the OS.

SYSTEM_UU_OVERRIDE=/etc/apt/apt.conf.d/52mediastack-updates   # ours: the window runs unattended-upgrades (uninstall removes it)
SYSTEM_UU_AUTO=/etc/apt/apt.conf.d/20auto-upgrades           # the OS's own switch for it: written only when missing, kept
SYSTEM_DOCKER_PKGS="docker-ce docker-ce-cli containerd.io docker-compose-plugin docker-buildx-plugin"
SYSTEM_REBOOT_FILE=/var/run/reboot-required
SYSTEM_APT=(env DEBIAN_FRONTEND=noninteractive apt-get -q -y -o DPkg::Lock::Timeout=120
            -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

system_apt_why() { # "" on a host apt updates; else why not
    command -v apt-get >/dev/null 2>&1 && [[ -f /etc/debian_version ]] && return 0
    echo "this host is not updated with apt (Debian, Ubuntu) — only SYSTEM_UPDATES=off fits it"
}

# ---- what waits, read from apt's simulation (its Inst lines: the same in apt 2 and 3) ----
# "Inst NAME [OLD] (NEW ORIGIN [ARCH])" -> NAME<TAB>OLD<TAB>NEW<TAB>ORIGIN
system_inst_parse() {
    sed -nE 's/^Inst ([^ ]+) (\[([^]]*)\] )?\(([^ ]+) ([^[]*)\[[^]]*\]\).*/\1\t\3\t\4\t\5/p' | sed -E 's/[[:space:]]+$//'
}
system_pending() { apt-get -s upgrade 2>/dev/null | system_inst_parse; }   # what `apt-get upgrade` would install now
system_kept_back() { # what only a dist-upgrade would bring (new or removed packages): never mediastack's to do
    comm -13 <(system_pending | cut -f1 | sort) <(apt-get -s dist-upgrade 2>/dev/null | system_inst_parse | cut -f1 | sort)
}
# What changed is dpkg's own record, before and after — never apt's preview: a
# kernel's security update is a new package, which `apt-get upgrade`'s preview
# never lists, and unattended-upgrades installs anyway (found live 8 Dec 2026:
# "nothing to upgrade", then a reboot wanted for linux-image-6.12.121)
system_installed() { # -> NAME<TAB>VERSION of every installed package, sorted
    dpkg-query -W -f='${db:Status-Abbrev}\t${Package}\t${Version}\n' 2>/dev/null | awk -F'\t' '$1 ~ /^ii/ { print $2 "\t" $3 }' | LC_ALL=C sort
}
system_changes() { # BEFORE AFTER (system_installed's) -> NAME<TAB>OLD<TAB>NEW for each moved or new ("-": new)
    LC_ALL=C join -t $'\t' -a 2 -e - -o 0,1.2,2.2 <(printf '%s\n' "$1" | sed '/^$/d') <(printf '%s\n' "$2" | sed '/^$/d') | awk -F'\t' '$2 != $3'
}
system_security() { awk -F'\t' 'tolower($4) ~ /security/' <<<"$1"; }   # PENDING -> its security updates
system_lists_age() { # days since apt last fetched its lists ("?" when it never did)
    local t; t=$(find /var/lib/apt/lists -maxdepth 1 -type f -name '*Packages*' -printf '%T@\n' 2>/dev/null | sort -n | tail -1)
    [[ -n "$t" ]] && echo $(( ($(date +%s) - ${t%.*}) / 86400 )) || echo "?"
}
system_auto_on() { # 0 when the OS's own unattended-upgrades installs on its own (APT::Periodic)
    host_pkg_installed unattended-upgrades || return 1
    [[ "$(apt-config shell v APT::Periodic::Unattended-Upgrade 2>/dev/null | sed -nE "s/^v='?([0-9]+)'?$/\1/p")" =~ ^[1-9] ]]
}

system_tell_once() { # system_tell_once KEY TITLE BODY TYPE — ops told when BODY changes, not every night
    local key=$1 h; h=$(printf '%s' "$3" | cksum | cut -d' ' -f1)
    [[ "$(state_get "$key")" == "$h" ]] && return 0
    notify ops "$2" "$3" "$4"
    state_set "$key" "$h"
}

# ---- the update window's step: before the image pulls, a full update only ----
SYSTEM_REBOOT_WANTED=""   # the packages that asked for a reboot this run ("" none)
system_update_step() { # (changed — cmd_update's) the host's updates as SYSTEM_UPDATES says; every outcome told to ops
    local level why before snap0 snap1 up kept out rc=0 eng0 eng1 audit
    level=$(env_get SYSTEM_UPDATES)
    if [[ "$level" == off ]]; then system_report; return 0; fi
    why=$(system_apt_why); [[ -z "$why" ]] || { warn "host updates: $why"; notify ops "Host updates not run" "SYSTEM_UPDATES=$level, but $why." failure; return 0; }
    hr "The host's updates (SYSTEM_UPDATES=$level)"
    audit=$(sudo dpkg --audit 2>&1 || true)
    if [[ -n "$audit" ]]; then
        warn "host updates: dpkg has unfinished work — nothing installed until it is finished (sudo dpkg --configure -a)"
        notify ops "Host updates refused" "dpkg has unfinished work, so nothing was installed: \`$(oneline "$audit")\`"$'\n'"Finish it: \`sudo dpkg --configure -a\`" failure
        changed+=("host: not updated — dpkg has unfinished work (sudo dpkg --configure -a)")
        return 0
    fi
    out=$(sudo "${SYSTEM_APT[@]}" update 2>&1) || {
        warn "host updates: apt could not read its lists — skipped tonight: $(oneline "$out")"
        notify ops "Host updates skipped" "apt could not read its package lists: \`$(oneline "$out")\`" warning
        changed+=("host: not updated — apt's lists unreadable (skipped tonight)"); return 0; }
    before=$(system_pending); snap0=$(system_installed); eng0=$(sudo docker version -f '{{.Server.Version}}' 2>/dev/null || true)
    case "$level" in
        docker)  system_docker_upgrade "$before" || rc=$? ;;
        os-tool) system_docker_upgrade "$before" || rc=$?
                 (( rc )) || { out=$(sudo env DEBIAN_FRONTEND=noninteractive unattended-upgrade 2>&1) || rc=$?; } ;;
        full)    out=$(sudo "${SYSTEM_APT[@]}" upgrade 2>&1) || rc=$? ;;
    esac
    if (( rc )); then
        if grep -qiE 'could not get lock|unable to acquire|is held by process' <<<"$out"; then
            warn "host updates: apt is busy (another run holds its lock) — skipped tonight"
            notify ops "Host updates skipped" "apt was busy — another run held its lock for 2 minutes. Tried again tomorrow." warning
            changed+=("host: not updated — apt was busy (skipped tonight)")
        else
            fail "host updates failed: $(oneline "$out")"
            notify ops "Host updates failed" "\`$(oneline "$(tail -5 <<<"$out")")\`"$'\n'"Look: \`sudo dpkg --audit\`, \`sudo apt-get -s upgrade\`" failure
            changed+=("host: updates failed (ops told)")
        fi
    fi
    snap1=$(system_installed)
    up=$(system_changes "$snap0" "$snap1")
    if [[ -n "$up" ]]; then
        changed+=("host: $(wc -l <<<"$up") package(s) upgraded or installed — $(awk -F'\t' '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $1, ($2 == "-" ? "(new) " $3 : $2 " -> " $3) }' <<<"$up" | cut -c1-400)")
        eng1=$(sudo docker version -f '{{.Server.Version}}' 2>/dev/null || true)
        if [[ -n "$eng0" && "$eng1" != "$eng0" ]]; then
            changed+=("docker engine: $eng0 -> ${eng1:-?} (the daemon restarted: the update's recreate and leak gate follow)")
            system_docker_wait
        fi
    else
        ok "host: nothing to upgrade$( [[ "$level" == os-tool ]] && echo " (unattended-upgrades: $(env_get SYSTEM_UPDATES_ORIGINS))")"
    fi
    if [[ "$level" == full ]]; then
        kept=$(system_kept_back)
        if [[ -n "$kept" ]]; then
            system_tell_once system-kept-back "Host: packages held back" "Not upgraded — each needs a dist-upgrade (new or removed packages), which mediastack never does: **$(paste -sd' ' <<<"$kept")**. Yours: \`sudo apt full-upgrade\` when you choose." warning
        else state_del system-kept-back; fi
    fi
    system_reboot_note
}

system_docker_upgrade() { # PENDING — the Docker engine's packages among it, upgraded (rc 1 with apt's words in $out)
    local pk
    pk=$(awk -F'\t' -v want=" $SYSTEM_DOCKER_PKGS " 'index(want, " " $1 " ") > 0 { print $1 }' <<<"$1" | paste -sd' ')
    [[ -n "$pk" ]] || return 0
    info "the Docker engine's packages: $pk — the daemon restarts, and the stack with it; the update's recreate and leak gate follow"
    # shellcheck disable=SC2086  # a word list
    out=$(sudo "${SYSTEM_APT[@]}" install --only-upgrade $pk 2>&1)
}

system_docker_wait() { # the daemon answers again after its upgrade (up to 2 minutes), or the run stops saying so
    local i
    for (( i = 0; i < 60; i++ )); do sudo docker info >/dev/null 2>&1 && return 0; sleep 2; done
    die "the Docker daemon did not answer within 2 minutes of its upgrade — inspect: sudo systemctl status docker"
}

system_reboot_note() { # the host asks for a reboot: SYSTEM_REBOOT_WANTED for the run's end, ops told (once per list when it is yours)
    [[ -e "$SYSTEM_REBOOT_FILE" ]] || { state_del system-reboot-told; SYSTEM_REBOOT_WANTED=""; return 0; }
    SYSTEM_REBOOT_WANTED=$(paste -sd' ' "$SYSTEM_REBOOT_FILE.pkgs" 2>/dev/null || true); SYSTEM_REBOOT_WANTED=${SYSTEM_REBOOT_WANTED:-the system}
    [[ "$(env_get SYSTEM_REBOOT)" == on ]] && return 0
    system_tell_once system-reboot-told "Host: a reboot is wanted" "For: **$SYSTEM_REBOOT_WANTED**. SYSTEM_REBOOT=off — the reboot is yours (\`sudo reboot\`; the boot guard proves the VPN before the VPN'd apps start)." warning
}

system_reboot_last() { # the update run's last step: with SYSTEM_REBOOT=on and a reboot wanted, the host reboots (through the gate)
    [[ -n "$SYSTEM_REBOOT_WANTED" && "$(env_get SYSTEM_REBOOT)" == on ]] || return 0
    if ! interrupt_gate "the host's reboot" everyone; then
        notify ops "Host reboot put off" "Wanted for: $SYSTEM_REBOOT_WANTED. Someone was using an app — the next update window tries again." warning
        return 0
    fi
    notify ops "Host rebooting" "Wanted for: **$SYSTEM_REBOOT_WANTED** (SYSTEM_REBOOT=on). The stack starts by itself; the boot guard proves the VPN before the VPN'd apps start." info
    warn "rebooting the host now (wanted for: $SYSTEM_REBOOT_WANTED)"
    sudo systemctl reboot   # gate-ok: asked just above (interrupt_gate everyone)
}

system_report() { # SYSTEM_UPDATES=off: what waits on the host, told to ops when it changes
    [[ -z "$(system_apt_why)" ]] || return 0
    local pend sec
    pend=$(system_pending); sec=$(system_security "$pend" | sed '/^$/d')
    if [[ -n "$sec" ]] && ! system_auto_on; then
        system_tell_once system-pending-told "Host: security updates waiting" "$(wc -l <<<"$sec") security update(s) wait on the host (apt's lists $(system_lists_age) day(s) old): **$(cut -f1 <<<"$sec" | paste -sd' ' | cut -c1-300)**. Nothing installs them: SYSTEM_UPDATES=off and the OS's own unattended-upgrades is off. \`./mediastack.sh system-updates\` shows the choices." warning
    else state_del system-pending-told; fi
    system_reboot_note
}

# ---- the choice: system-updates [LEVEL] [--reboot on|off] ----
SYSTEM_WARN_OUTSIDE="This reaches outside mediastack, onto the host — which is yours, and may run
more than the stack. Mediastack's rule is to change the host only for the stack;
this setting relaxes it, by your choice."
cmd_system_updates() {
    load_env
    local level="" reboot="" why
    while (( $# )); do case "$1" in
        off|docker|os-tool|full) [[ -z "$level" ]] || die "one level at a time (got $level and $1)"; level=$1; shift ;;
        --reboot) [[ "${2:-}" =~ ^(on|off)$ ]] || die "--reboot takes on or off"; reboot=$2; shift 2 ;;
        *) die "usage: system-updates [off|docker|os-tool|full] [--reboot on|off]" ;;
    esac; done
    if [[ -z "$level$reboot" ]]; then system_show; return 0; fi   # reading: no lock, nothing waited for
    maint_lock system-updates 0   # a change: never while an update or a backup has the stack
    level=${level:-$(env_get SYSTEM_UPDATES)}; reboot=${reboot:-$(env_get SYSTEM_REBOOT)}
    if [[ "$level" != off ]]; then why=$(system_apt_why); [[ -z "$why" ]] || die "$why"; fi
    system_choice_warn "$level" "$reboot"
    system_uu_apply "$level"
    env_set SYSTEM_UPDATES "$level"; env_set SYSTEM_REBOOT "$reboot"
    ok "host updates: $level, reboots $reboot — in the update window ($(env_get UPDATE_SCHEDULE)), ops told of each"
    notify ops "Host updates set" "SYSTEM_UPDATES=$level, SYSTEM_REBOOT=$reboot (by $(id -un) on $(hostname))." info
}

system_choice_warn() { # LEVEL REBOOT — moving to a level past docker, or turning reboots on: every warning, then a y/n at a terminal
    # only what this changes is asked about: lowering the level, or keeping a
    # choice already made, asks nothing (found live 8 Dec 2026: "off" asked
    # again about the reboots it left on)
    local level=$1 reboot=$2 lines=()
    [[ "$level" != "$(env_get SYSTEM_UPDATES)" ]] || level=same
    [[ "$(env_get SYSTEM_REBOOT)" != on ]] || reboot=same
    case "$level" in
        os-tool) lines+=("os-tool: mediastack installs unattended-upgrades if it is missing, and runs it in its update window instead of apt's own daily run — $( [[ "$(env_get SYSTEM_UPDATES_ORIGINS)" == all ]] && echo "every package (SYSTEM_UPDATES_ORIGINS=all)" || echo "security updates only (SYSTEM_UPDATES_ORIGINS=all: everything)"). Software of yours on this host is updated with it.") ;;
        full) lines+=("full: mediastack runs the host's whole 'apt-get upgrade' in its update window — every package, yours too. Your config files are kept (no prompt), held packages left alone, and it never runs a dist-upgrade or a release upgrade: what needs one is told to ops.") ;;
    esac
    [[ "$reboot" != on ]] || lines+=("reboot on: when an upgrade asks for it, the host reboots at the end of the update window (waiting, like the update, for whoever is using an app). Everything else on this host restarts too; shares mounted at boot must come back by themselves.")
    (( ${#lines[@]} )) || return 0
    [[ -t 0 ]] || die "this choice reaches outside mediastack and asks first — run it at a terminal"
    warn "$SYSTEM_WARN_OUTSIDE"
    printf '  - %s\n' "${lines[@]}"
    echo "  Uninstall rolls nothing back: what was upgraded stays, and the OS's own security updates carry on."
    confirm "Go ahead?" || die "nothing changed — host updates stay $(env_get SYSTEM_UPDATES), reboots $(env_get SYSTEM_REBOOT)"
}

system_uu_apply() { # LEVEL — os-tool: unattended-upgrades on, run by the window; any other: the window lets go of it (the OS's own run carries on)
    local tmp
    if [[ "$1" != os-tool ]]; then
        if sudo test -e "$SYSTEM_UU_OVERRIDE"; then
            sudo rm -f "$SYSTEM_UU_OVERRIDE"
            info "unattended-upgrades: back on the OS's own schedule (mediastack's window lets go of it)"
        fi
        return 0
    fi
    if ! host_pkg_installed unattended-upgrades; then
        info "installing unattended-upgrades (it stays if mediastack is ever removed: the host keeps its security updates)"
        sudo "${SYSTEM_APT[@]}" install unattended-upgrades >/dev/null || die "apt could not install unattended-upgrades (its words are above)"
    fi
    # the OS's own switch, as the package's own setup would write it: kept by uninstall
    if ! sudo test -e "$SYSTEM_UU_AUTO"; then
        printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' | sudo tee "$SYSTEM_UU_AUTO" >/dev/null
    fi
    tmp=$(mktemp)
    {   echo "// mediastack (system-updates os-tool): its update window runs unattended-upgrades, not apt's"
        echo "// own daily run. Removed by uninstall or another level: the OS's own run takes over again."
        echo 'APT::Periodic::Unattended-Upgrade "0";'
        echo 'Unattended-Upgrade::Automatic-Reboot "false";   // a reboot is SYSTEM_REBOOT'"'"'s'
        if [[ "$(env_get SYSTEM_UPDATES_ORIGINS)" == all ]]; then echo 'Unattended-Upgrade::Origins-Pattern { "origin=*"; };'; fi
    } > "$tmp"
    sudo install -m 644 "$tmp" "$SYSTEM_UU_OVERRIDE"; rm -f "$tmp"
    ok "unattended-upgrades: run by mediastack's update window ($(env_get SYSTEM_UPDATES_ORIGINS))"
}

system_show() { # what is set, what the host does on its own, what waits
    local pend sec kept why
    echo "host updates: $(env_get SYSTEM_UPDATES), reboots: $(env_get SYSTEM_REBOOT), unattended-upgrades origins: $(env_get SYSTEM_UPDATES_ORIGINS)"
    why=$(system_apt_why); [[ -z "$why" ]] || { echo "$why"; return 0; }
    if system_auto_on; then echo "the OS's own unattended-upgrades: on"; else echo "the OS's own unattended-upgrades: off"; fi
    pend=$(system_pending); sec=$(system_security "$pend" | sed '/^$/d'); kept=$(system_kept_back)
    echo "waiting (apt's lists $(system_lists_age) day(s) old): $(sed '/^$/d' <<<"$pend" | wc -l) upgrade(s), $(sed '/^$/d' <<<"$sec" | wc -l) of them security$( [[ -z "$kept" ]] || echo "; held back (a dist-upgrade's): $(paste -sd' ' <<<"$kept")")"
    [[ ! -e "$SYSTEM_REBOOT_FILE" ]] || echo "a reboot is wanted, for: $(paste -sd' ' "$SYSTEM_REBOOT_FILE.pkgs" 2>/dev/null || echo the system)"
    echo "change: ./mediastack.sh system-updates off|docker|os-tool|full [--reboot on|off]"
}

system_doctor() { # doctor: who updates this host, and what waits — warned, never acted on
    local level why pend sec
    level=$(env_get SYSTEM_UPDATES)
    why=$(system_apt_why); if [[ -n "$why" ]]; then [[ "$level" == off ]] && info "host updates: $why" || warn "host updates: SYSTEM_UPDATES=$level, but $why"; return 0; fi
    pend=$(system_pending); sec=$(system_security "$pend" | sed '/^$/d')
    if [[ "$level" == off ]] && ! system_auto_on; then
        warn "nothing updates this host: SYSTEM_UPDATES=off and the OS's own unattended-upgrades is off$( [[ -z "$sec" ]] || echo " — $(wc -l <<<"$sec") security update(s) wait") (./mediastack.sh system-updates)"
    else
        ok "host updates: $level$(system_auto_on && echo ", the OS's own unattended-upgrades on")$( [[ -z "$sec" ]] || echo " — $(wc -l <<<"$sec") security update(s) wait for the next window")"
    fi
    if [[ "$level" == os-tool ]] && ! sudo test -e "$SYSTEM_UU_OVERRIDE"; then
        warn "host updates: os-tool, but mediastack's window does not run unattended-upgrades ($SYSTEM_UU_OVERRIDE missing) — ./mediastack.sh system-updates os-tool"
    fi
    [[ ! -e "$SYSTEM_REBOOT_FILE" ]] || warn "the host wants a reboot (for: $(paste -sd' ' "$SYSTEM_REBOOT_FILE.pkgs" 2>/dev/null || echo the system))$( [[ "$(env_get SYSTEM_REBOOT)" == on ]] && echo " — the next update window does it" || echo " — yours: SYSTEM_REBOOT=off")"
}
