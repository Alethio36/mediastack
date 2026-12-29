#!/usr/bin/env bash
# lib/footprint.sh — everything mediastack puts on the host outside this
# folder, in one registry. Each feature lists what it placed (a provider,
# because some entries only exist at runtime: one fstab entry per add-mount);
# uninstall removes through it, doctor shows it, and CI fails a write outside
# the repo that no provider owns (scripts/test-footprint.sh).
# Sourced by the entrypoint; relies on lib/common.sh, lib/frontdoor.sh
# (FRONTDOOR_*), services/gluetun/vpn.sh (VPNGUARD_UNIT, DOCKERWAIT_*), services/gluetun/leak.sh
# (LEAK_TOOLS) and lib/audit.sh at call time.
#
# One line per entry:  feature <TAB> kind <TAB> path <TAB> action
#   kind   unit (a systemd unit file) | dropin (a file in another unit's .d:
#          systemd reads it again once removed) | file | user | group | fstab | pkg
#   action remove  uninstall removes it
#          audit   removed by the audit feature's own teardown (it unloads
#                  kernel rules and knows whether it installed the package)
#          users   the service users + group: uninstall's tier 2 asks first
#          ask     a mount: uninstall offers it one at a time, default No
#          keep    a host dependency (docker, packages): listed, never removed
#          (a pkg) remove: one install put on this host itself (HOST_PKGS_FILE),
#                  purged by uninstall; one that was already here is keep

FSTAB=/etc/fstab
TIMER_STAMP_DIR=/var/lib/systemd/timers   # systemd's record of a Persistent= timer's last run: left behind, a reinstall's timer fires at once (the matrix, 16 Dec 2026)
FSTAB_MARK="# mediastack add-mount"   # the line add-mount writes above each entry it adds
CIFS_CRED_PREFIX=/etc/mediastack-cifs-   # an SMB mount's login file: this, then its mountpoint (add-mount)
# every place a mediastack write outside the repo may land — CI holds every
# literal outside-repo write path in lib/ to this list (scripts/test-footprint.sh)
# shellcheck disable=SC2034  # read by scripts/test-footprint.sh
FOOTPRINT_PREFIXES=(
    "$SYSTEMD_DIR/mediastack-" /etc/sudoers.d/mediastack- /usr/local/bin/olivetin-
    /etc/audit/rules.d/99-mediastack "$FSTAB" "$CIFS_CRED_PREFIX" /var/log/audit
    /etc/apt/keyrings /etc/apt/sources.list.d/docker
    /etc/apt/apt.conf.d/52mediastack- /etc/apt/apt.conf.d/20auto-upgrades
    /etc/logrotate.d/mediastack-
    "$TIMER_STAMP_DIR/stamp-mediastack-"
    "$SYSTEMD_DIR/docker.service.d/50-mediastack-" /usr/local/libexec/mediastack-
)
FOOTPRINT_FEATURES=(timers panel audit mounts mountpkgs users deps leakcheck system edgelog smart dockerwait)

# the packages `install` added because they were missing — only these are
# purged on uninstall; one you already had stays yours. Inside the repo, so
# an uninstall reads it before the folder goes; deleted, every package
# counts as yours (the safe direction).
HOST_PKGS_FILE="$LOCAL_DIR/host-packages"
host_pkg_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep 'install ok installed' >/dev/null; }
host_pkg_ours()      { grep -qxF -- "$1" "$HOST_PKGS_FILE" 2>/dev/null; }
host_pkg_mark()      { mkdir -p "$LOCAL_DIR"; host_pkg_ours "$1" || echo "$1" >> "$HOST_PKGS_FILE"; repo_owned "$LOCAL_DIR" "$HOST_PKGS_FILE"; }
host_pkg_unmark()    { [[ -e "$HOST_PKGS_FILE" ]] || return 0; sed -i "/^$1\$/d" "$HOST_PKGS_FILE"; }

fp_timers() {
    local u
    for u in mediastack-update.timer mediastack-update.service mediastack-backup.timer \
             mediastack-backup.service mediastack-manifest.timer \
             mediastack-manifest.service mediastack-checksums.timer \
             mediastack-checksums.service mediastack-vpnguard.service \
             mediastack-leakcheck.timer mediastack-leakcheck.service \
             mediastack-leaktest.timer mediastack-leaktest.service \
             mediastack-hostid.timer mediastack-hostid.service \
             mediastack-people.timer mediastack-people.service \
             mediastack-activity.timer mediastack-activity.service \
             mediastack-doctor.timer mediastack-doctor.service \
             mediastack-smart.timer mediastack-smart.service \
             mediastack-report.timer mediastack-report.service \
             mediastack-heartbeat.timer mediastack-heartbeat.service \
             mediastack-failure@.service; do
        printf 'timers\tunit\t%s/%s\tremove\n' "$SYSTEMD_DIR" "$u"
        [[ "$u" == *.timer ]] && printf 'timers\tfile\t%s/stamp-%s\tremove\n' "$TIMER_STAMP_DIR" "$u"
    done
    return 0
}
fp_panel() {
    printf 'panel\tunit\t%s/mediastack-frontdoor-refresh.timer\tremove\n' "$SYSTEMD_DIR"
    printf 'panel\tunit\t%s/mediastack-frontdoor-refresh.service\tremove\n' "$SYSTEMD_DIR"
    printf 'panel\tfile\t%s/stamp-mediastack-frontdoor-refresh.timer\tremove\n' "$TIMER_STAMP_DIR"
    printf 'panel\tfile\t%s\tremove\n' "$FRONTDOOR_SUDOERS" "$FRONTDOOR_WRAPPER"
    printf 'panel\tuser\t%s\tremove\n' "$FRONTDOOR_USER"
}
fp_audit() {
    local p
    for p in "${AUDIT_FOOTPRINT[@]}"; do printf 'audit\t%s\t%s\taudit\n' "$([[ "$p" == "$SYSTEMD_DIR"/* ]] && echo unit || echo file)" "$p"; done
    [[ "$(audit_marker)" == yes ]] && printf 'audit\tpkg\tauditd\taudit\n'
    return 0
}
fp_mounts() { # the entries add-mount marked: the fstab entry, its credentials file (SMB), its mountpoint
    local m line cred
    while IFS=$'\t' read -r m line; do
        printf 'mounts\tfstab\t%s\task\n' "$m"
        cred=$(grep -oE 'credentials=[^, ]+' <<<"$line" | cut -d= -f2 || true)   # NFS entries have none
        [[ -n "$cred" ]] && printf 'mounts\tfile\t%s\task\n' "$cred"
    done < <(fstab_marked)
    return 0
}
fp_mountpkgs() { # the share clients add-mount installed: removed once no marked mount of their kind is left (a mount you kept keeps its client)
    local p t
    for p in nfs-common:nfs4 cifs-utils:cifs; do
        t=${p#*:}; p=${p%%:*}
        host_pkg_ours "$p" || continue
        if (( $(fstab_marked | awk -F'\t' -v t="$t" '{ split($2, f, /[ \t]+/); if (f[3] == t) n++ } END { print n + 0 }') > 0 )); then
            printf 'mountpkgs\tpkg\t%s\tkeep\n' "$p"
        else
            printf 'mountpkgs\tpkg\t%s\tremove\n' "$p"
        fi
    done
    return 0
}
fp_users() {
    local gid u
    gid=$(getent group mediacenter | cut -d: -f3 || true)   # no group: no service users either
    [[ -n "$gid" ]] || return 0
    printf 'users\tgroup\tmediacenter\tusers\n'
    for u in $(awk -F: -v g="$gid" '$4 == g { print $1 }' /etc/passwd); do printf 'users\tuser\t%s\tusers\n' "$u"; done
}
fp_deps() { # what `install` added for docker; other packages are named in the inventory text
    printf 'deps\tfile\t/etc/apt/keyrings/docker.asc\tkeep\n'
    printf 'deps\tfile\t/etc/apt/sources.list.d/docker.list\tkeep\n'
}

fp_system() { # system-updates (lib/system.sh): only its own glue goes — upgrades, the OS's switch and unattended-upgrades stay (the host keeps its security updates)
    printf 'system\tfile\t%s\tremove\n' "$SYSTEM_UU_OVERRIDE"
    printf 'system\tfile\t%s\tkeep\n' "$SYSTEM_UU_AUTO"
    printf 'system\tpkg\tunattended-upgrades\tkeep\n'
}

fp_edgelog() { # CrowdSec (services/crowdsec): the trimming of Traefik's access log — logrotate itself is the host's
    printf 'edgelog\tfile\t%s\tremove\n' "$CROWDSEC_LOGROTATE"
    printf 'edgelog\tpkg\tlogrotate\tkeep\n'
}

fp_smart() { # SMART (lib/smart.sh): smartmontools, when this install put it there (its smartd goes with it)
    if host_pkg_ours "$SMART_PKG"; then printf 'smart\tpkg\t%s\tremove\n' "$SMART_PKG"
    elif host_pkg_installed "$SMART_PKG"; then printf 'smart\tpkg\t%s\tkeep\n' "$SMART_PKG"; fi
    return 0
}

fp_dockerwait() { # Docker's start held until the host has its resolver (services/gluetun/vpn.sh: DOCKERWAIT_*)
    printf 'dockerwait\tdropin\t%s\tremove\n' "$DOCKERWAIT_DROPIN"
    printf 'dockerwait\tfile\t%s\tremove\n' "$DOCKERWAIT_SCRIPT"
}

fp_leakcheck() { # the host tools leak-test reads the traffic with (services/gluetun/leak.sh: LEAK_TOOLS)
    local p
    for p in $LEAK_TOOLS; do
        if host_pkg_ours "$p"; then printf 'leakcheck\tpkg\t%s\tremove\n' "$p"
        else printf 'leakcheck\tpkg\t%s\tkeep\n' "$p"; fi
    done
}

fstab_marked() { # mountpoint <TAB> fstab entry, for every entry add-mount marked
    awk -v mark="$FSTAB_MARK" '
        index($0, mark " ") == 1 { m = substr($0, length(mark) + 2); next }
        m != "" { if ($2 == m) print m "\t" $0; m = "" }' "$FSTAB" 2>/dev/null
    return 0
}

footprint_list() { # footprint_list [feature...] -> every entry (all features by default)
    local f
    for f in "${@:-${FOOTPRINT_FEATURES[@]}}"; do "fp_$f"; done
}

fp_present() { # fp_present KIND PATH -> 0 when it is on this host
    case "$1" in
        unit|dropin|file) sudo test -e "$2" ;;
        user)  getent passwd "$2" >/dev/null ;;
        group) getent group "$2" >/dev/null ;;
        fstab) fstab_marked | cut -f1 | grep -xF -- "$2" >/dev/null ;;
        pkg)   host_pkg_installed "$2" ;;
        *) die "footprint: unknown kind '$1'" ;;
    esac
}

footprint_present() { # footprint_present [feature...] -> the entries that are on this host
    local feat kind path act
    while IFS=$'\t' read -r feat kind path act; do
        fp_present "$kind" "$path" && printf '%s\t%s\t%s\t%s\n' "$feat" "$kind" "$path" "$act"
    done < <(footprint_list "$@")
    return 0
}

footprint_remove() { # footprint_remove feature... — remove every present entry whose action is remove
    local feat kind path act reload=0
    while IFS=$'\t' read -r feat kind path act; do
        [[ "$act" == remove ]] || continue
        case "$kind" in
            unit) sudo systemctl disable --now "${path##*/}" >/dev/null 2>&1 || true   # a unit that was never enabled
                  sudo rm -f "$path"; reload=1 ;;
            dropin) sudo rm -f "$path"; reload=1 ;;
            file) sudo rm -f "$path" ;;
            user) sudo userdel -r "$path" 2>/dev/null || sudo userdel "$path" ;;
            pkg)  host_apt purge -y -qq "$path" >/dev/null || die "apt could not remove $path (its error is above)."
                  host_pkg_unmark "$path"; ok "$path removed (mediastack installed it)" ;;
            *) die "footprint: '$kind' entries are not removed this way ($feat $path)" ;;
        esac
    done < <(footprint_present "$@")
    (( reload )) && sudo systemctl daemon-reload
    return 0
}

footprint_leftovers() { # after an uninstall: whatever it should have removed and did not
    local left failed
    left=$(footprint_present | awk -F'\t' '$4 == "remove" || $4 == "audit" { print "  " $3 " (" $1 ")" }')
    # a unit's failed record outlives its file until reset (the matrix, 16 Dec 2026)
    failed=$(systemctl list-units --all --failed --plain --no-legend 'mediastack-*' 2>/dev/null | awk '{ print "  " $1 " (marked failed: sudo systemctl reset-failed " $1 ")" }')
    left+=${failed:+${left:+$'\n'}$failed}
    if [[ -n "$left" ]]; then
        warn "still on this host, though uninstall removes it:"$'\n'"$left"
    else
        ok "nothing mediastack placed outside this folder is left, apart from what is listed as kept"
    fi
}

# ---------------------------------------------------------------- mounts --
mount_unit() { systemd-escape -p --suffix=automount "$1"; }   # add-mount's entries attach through this

mount_remove() { # mount_remove MOUNTPOINT — unmount, drop the fstab entry, its credentials and the empty folder
    local m="$1" line cred
    line=$(fstab_marked | awk -F'\t' -v m="$m" '$1 == m { print $2 }')
    [[ -n "$line" ]] || { warn "$m: no marked fstab entry — left alone"; return 0; }
    sudo systemctl stop "$(mount_unit "$m")" >/dev/null 2>&1 || true   # not attached yet: nothing to stop
    if findmnt -rn "$m" >/dev/null 2>&1 && ! sudo umount "$m" 2>/dev/null; then
        warn "$m is in use by something on this host — kept, nothing changed. Find it: sudo lsof +f -- $m"
        return 0
    fi
    cred=$(grep -oE 'credentials=[^, ]+' <<<"$line" | cut -d= -f2 || true)
    fstab_drop "$m" "$line"
    sudo systemctl daemon-reload
    [[ -n "$cred" ]] && sudo rm -f "$cred"
    sudo chattr -i "$m" 2>/dev/null || true   # set by add-mount only where the filesystem supports it
    if sudo rmdir "$m" 2>/dev/null; then
        ok "$m unmounted and removed (its fstab entry${cred:+, stored credentials} and folder; the share itself is untouched)"
    else
        ok "$m unmounted (its fstab entry${cred:+ and stored credentials} removed; the share itself is untouched)"
        warn "$m is not empty after unmounting — the folder is kept"
    fi
}

fstab_drop() { # fstab_drop MOUNTPOINT ENTRY — the marked entry and its marker line out of fstab, nothing else
    local tmp; tmp=$(mktemp)
    awk -v mark="$FSTAB_MARK $1" -v entry="$2" '$0 == mark || $0 == entry { next } { print }' "$FSTAB" > "$tmp"
    sudo install -m 0644 -o root -g root "$tmp" "$FSTAB"; rm -f "$tmp"
}

footprint_mounts_offer() { # uninstall: each marked mount, offered one at a time (default No)
    local m any=0
    while IFS=$'\t' read -r m _; do
        any=1
        echo "  $m — a share added by add-mount (your media may live here)."
        if confirm "  Remove this mount (and any credentials stored for it)? Media on the share is not touched"; then
            mount_remove "$m"
        else
            info "  $m kept (remove it later: README, \"Removing a mount\")"
        fi
    done < <(fstab_marked)
    (( any )) || info "no mounts made by add-mount"
    footprint_unmarked_note
}

footprint_mounts_list() { # nuke: mounts are never part of its single confirmation — listed only
    local m
    while IFS=$'\t' read -r m _; do
        info "kept: the mount $m (add-mount) — remove it by hand: README, \"Removing a mount\""
    done < <(fstab_marked)
    footprint_unmarked_note
}

footprint_unmarked_note() { # entries for the stack's roots that add-mount did not mark (made before the marker, or by hand)
    local r p
    for r in DATA_ROOT BACKUP_ROOT; do
        [[ -f "$ENV_FILE" ]] || return 0
        # || true: findmnt fails on a root whose folder is gone (its share's mount point removed), and under
        # pipefail that ended the whole nuke half done (found live, 22 Dec 2026); with_limit: a hung share waits
        p=$(with_limit findmnt -rn -o TARGET --target "$(env_get "$r")" 2>/dev/null | sed -n 1p) || true
        [[ -n "$p" && "$p" != / ]] || continue
        fstab_marked | cut -f1 | grep -xF -- "$p" >/dev/null && continue
        awk -v p="$p" '$2 == p { f = 1 } END { exit !f }' "$FSTAB" 2>/dev/null \
            && info "$r lives on $p, an fstab entry mediastack did not mark (made before add-mount marked its entries, or by hand) — left alone"
    done
    return 0
}

# ------------------------------------------------------------------ doctor --
_doctor_footprint() {
    hr "doctor: on this host, outside this folder"
    local feat kind path act n=0 users=0
    while IFS=$'\t' read -r feat kind path act; do
        n=$((n + 1))
        [[ "$feat" == users && "$kind" == user ]] && { users=$((users + 1)); continue; }   # one line for all of them, below
        case "$act" in
            keep) info "$feat: $path (kept by uninstall)" ;;
            ask)  info "$feat: $path (uninstall asks before removing it)" ;;
            *)    info "$feat: $path" ;;
        esac
    done < <(footprint_present)
    (( users )) && info "users: $users service users in the mediacenter group (uninstall asks, tier 2)"
    (( n )) || info "nothing"
    local r m
    while IFS=$'\t' read -r m _; do   # a marked mount that no longer holds any root
        for r in "${ROOTS[@]}"; do
            path_in_hung "$m" && continue 2   # it does not answer: what it holds cannot be told, and asking waits
            [[ "$(with_limit findmnt -rn -o TARGET --target "$(env_get "$r")" 2>/dev/null | sed -n 1p)" == "$m" ]] && continue 2
        done
        info "the mount $m (add-mount) holds none of this stack's folders — remove it if nothing else uses it: README, \"Removing a mount\""
    done < <(fstab_marked)
    return 0
}
