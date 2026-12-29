#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-footprint.sh — everything mediastack puts on the host outside its folder.
#   * CI guard: every literal outside-repo path a lib writes with sudo (tee,
#     install, cp, mv, mkdir, ln) and every path constant for such a write
#     falls under FOOTPRINT_PREFIXES — a new feature cannot add clutter the
#     registry does not know about
#   * add-mount's marker: only marked fstab entries are mediastack's; your own
#     lines, and a marker whose next line is not its entry, are never claimed
#   * a mount is removed whole (fstab entry + marker, credentials, empty
#     folder), only on a yes (default No), and a busy one is kept untouched
#   * removal through the registry: every present "remove" entry, units
#     stopped first, nothing marked keep/ask/users touched
#   * leak-test's tools: only a package install added is purged on uninstall,
#     and its mark goes with it; one already on the host is kept
#   * uninstall removes every docker network docker-compose.yml names
#   * Docker's wait for the host's resolver: listed, under the prefixes, removed
#     by uninstall and nuke with a daemon-reload (a drop-in)
#
#   scripts/test-footprint.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
# the units uninstall removes, read before any check stubs the providers
UNITS_LISTED=$( { fp_timers; fp_panel; } | awk -F'\t' '$2 == "unit" { n = split($3, p, "/"); print p[n] }'; for u in "${AUDIT_FOOTPRINT[@]}"; do basename "$u"; done)

TIMERS_LISTED=$( { fp_timers; fp_panel; } )   # the real providers, before a check stubs them
ok() { echo "OK $*" >> "$T/out"; }; info() { echo "INFO $*" >> "$T/out"; }; warn() { echo "WARN $*" >> "$T/out"; }
under_prefix() { local p; for p in "${FOOTPRINT_PREFIXES[@]}"; do [[ "$1" == "$p"* ]] && return 0; done; return 1; }

# ---- CI guard: writes outside the repo land where the registry looks ----
bad=$(grep -nE 'sudo (tee( -a)?|install|cp|mv|mkdir|ln)( |$)' mediastack.sh lib/*.sh \
      | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' \
      | grep -oE '^[^:]+:[0-9]+:|"?/(etc|usr|var|opt|srv|lib|boot)/[^" ;|)]*' \
      | awk '/:$/ { loc = $0; next } { gsub(/"/, ""); print loc " " $0 }' \
      | while read -r loc p; do under_prefix "$p" || echo "$loc $p"; done)
[[ -z "$bad" ]] || fail_ "a write outside the repo that no footprint provider owns (add it to a provider and FOOTPRINT_PREFIXES):
$bad"; pass
for v in FRONTDOOR_SUDOERS FRONTDOOR_WRAPPER AUDIT_RULES VPNGUARD_UNIT DOCKERWAIT_DROPIN DOCKERWAIT_SCRIPT AUDIT_LOGDIR FSTAB; do
    under_prefix "${!v}" || fail_ "$v=${!v} is outside FOOTPRINT_PREFIXES"; pass
done
for u in "${AUDIT_FOOTPRINT[@]}" "$SYSTEMD_DIR/mediastack-x.timer"; do under_prefix "$u" || fail_ "$u is outside FOOTPRINT_PREFIXES"; pass; done
out=$( (sudo() { echo "WROTE $*"; }; timer_write foo d v hourly) 2>&1 ) && fail_ "a timer not named mediastack-* must be refused"
[[ "$out" == *"must be named mediastack-"* && "$out" != *WROTE* ]] || fail_ "the refusal must come before anything is written: $out"; pass

# ---- the fstab marker ----
FSTAB=$T/fstab
cat > "$FSTAB" <<EOF
UUID=abc / ext4 defaults 0 1
nas:/tv /mnt/mine nfs4 defaults 0 0
# mediastack add-mount /mnt/media
nas:/media /mnt/media nfs4 _netdev,x-systemd.automount,hard,nfsvers=4.2,nofail 0 0
# mediastack add-mount /mnt/smb
//nas/share /mnt/smb cifs _netdev,x-systemd.automount,hard,nofail,credentials=/etc/mediastack-cifs-smb,uid=0 0 0
# mediastack add-mount /mnt/orphan
nas:/other /mnt/elsewhere nfs4 defaults 0 0
EOF
[[ "$(fstab_marked | cut -f1 | tr '\n' ' ')" == "/mnt/media /mnt/smb " ]] || fail_ "marked mounts: $(fstab_marked | cut -f1)"; pass
# a root whose folder is gone (its share's mount point removed): findmnt fails on it, and nuke must go on (found live, 22 Dec 2026)
set +e   # errexit must hold inside the subshell: a || after it would turn it off there
out=$( set -euo pipefail; : > "$T/env-gone"; ENV_FILE=$T/env-gone; env_get() { echo "$T/no/such/mount/data"; }; footprint_unmarked_note; echo "WENT ON" 2>&1 ); rc=$?
set -e
[[ "$rc" == 0 && "$out" == *"WENT ON"* ]] || fail_ "a root whose folder is gone must not end the nuke (rc $rc): $out"; pass
got=$(fp_mounts | cut -f2,3 | tr '\t\n' ': ')
[[ "$got" == "fstab:/mnt/media fstab:/mnt/smb file:/etc/mediastack-cifs-smb " ]] || fail_ "mount entries: $got"; pass

# ---- removing a mount ----
sudo() { # the host, faked: root-owned places become $T/root, commands are logged
    case "$1" in
        systemctl|umount|chattr|rmdir) echo "$*" >> "$T/log"; [[ "$1" != umount || ! -e "$T/busy" ]] ;;
        rm) shift; local a; for a in "$@"; do [[ "$a" == -* ]] || echo "rm $a" >> "$T/log"; done ;;
        install) shift 7; cp "$1" "$2" ;;   # install -m 0644 -o root -g root SRC DST
        *) "$@" ;;
    esac
}
findmnt() { [[ "$*" == *"-rn /mnt/"* ]]; }   # every marked mount is mounted
systemd-escape() { echo "mnt-${3##*/}.automount"; }
: > "$T/log"; mount_remove /mnt/smb
grep -q '^umount /mnt/smb$' "$T/log" && grep -q '^rm /etc/mediastack-cifs-smb$' "$T/log" && grep -q '^rmdir /mnt/smb$' "$T/log" \
    || fail_ "a removed mount must be unmounted, lose its credentials and folder: $(cat "$T/log")"; pass
grep -q '/mnt/smb' "$FSTAB" && fail_ "the fstab entry and its marker must be gone: $(cat "$FSTAB")"
grep -q '^nas:/tv /mnt/mine' "$FSTAB" && grep -q '^# mediastack add-mount /mnt/media$' "$FSTAB" || fail_ "other lines must stay: $(cat "$FSTAB")"; pass
touch "$T/busy"; cp "$FSTAB" "$T/before"; : > "$T/log"; rm -f "$T/out"
mount_remove /mnt/media
cmp -s "$FSTAB" "$T/before" && ! grep -q '^rm ' "$T/log" && grep -q 'in use' "$T/out" || fail_ "a busy mount must be kept untouched and said so"; pass
rm "$T/busy"
confirm() { return 1; }; : > "$T/log"; footprint_mounts_offer
cmp -s "$FSTAB" "$T/before" && ! grep -q umount "$T/log" || fail_ "No (the default) must keep the mount"; pass
confirm() { return 0; }; footprint_mounts_offer
[[ -z "$(fstab_marked)" ]] || fail_ "yes must remove the offered mount"; pass
grep -q '^nas:/tv /mnt/mine' "$FSTAB" || fail_ "your own fstab entry must never be offered or touched"; pass

# ---- removing through the registry ----
fp_present() { [[ "$2" != *absent* ]]; }   # everything is present except what says otherwise
fp_timers() { printf 'timers\tunit\t%s\tremove\n' /etc/systemd/system/mediastack-a.timer /etc/systemd/system/mediastack-absent.timer; }
fp_panel() { printf 'panel\tfile\t/etc/sudoers.d/mediastack-x\tremove\npanel\tuser\tolivetin\tremove\n'; }
fp_deps() { printf 'deps\tfile\t/etc/apt/sources.list.d/docker.list\tkeep\n'; }
userdel() { echo "userdel $*" >> "$T/log"; }
: > "$T/log"; footprint_remove timers panel deps
[[ "$(cat "$T/log")" == $'systemctl disable --now mediastack-a.timer\nrm /etc/systemd/system/mediastack-a.timer\nrm /etc/sudoers.d/mediastack-x\nuserdel -r olivetin\nsystemctl daemon-reload' ]] \
    || fail_ "registry removal: $(cat "$T/log")"; pass
# Docker's wait for the host's resolver: its drop-in and script go, systemd reads docker.service again
[[ "$( (unset -f fp_present; DOCKERWAIT_DROPIN=/x/docker.service.d/50-mediastack-wait-resolver.conf DOCKERWAIT_SCRIPT=/x/libexec/mediastack-wait-resolver; fp_dockerwait) )" \
   == $'dockerwait\tdropin\t/x/docker.service.d/50-mediastack-wait-resolver.conf\tremove\ndockerwait\tfile\t/x/libexec/mediastack-wait-resolver\tremove' ]] || fail_ "fp_dockerwait: its drop-in and script, both removed"; pass
[[ " ${FOOTPRINT_FEATURES[*]} " == *" dockerwait "* ]] || fail_ "the registry lists Docker's wait"; pass
fp_dockerwait() { printf 'dockerwait\tdropin\t/etc/systemd/system/docker.service.d/50-mediastack-wait-resolver.conf\tremove\ndockerwait\tfile\t/usr/local/libexec/mediastack-wait-resolver\tremove\n'; }
: > "$T/log"; footprint_remove dockerwait
[[ "$(cat "$T/log")" == $'rm /etc/systemd/system/docker.service.d/50-mediastack-wait-resolver.conf\nrm /usr/local/libexec/mediastack-wait-resolver\nsystemctl daemon-reload' ]] \
    || fail_ "Docker's wait removed, then systemd reloaded (a drop-in is read only on a reload): $(cat "$T/log")"; pass
grep -qw 'footprint_remove dockerwait' <(declare -f cmd_uninstall) && grep -qw 'footprint_remove dockerwait' <(declare -f cmd_nuke) \
    || fail_ "uninstall and nuke both take Docker's wait away"; pass

# a network the stack creates is one uninstall removes (mediastack-panel was added later)
# ---- leak-test's tools: purged only when install put them there ----
LOCAL_DIR="$T/local"; HOST_PKGS_FILE="$LOCAL_DIR/host-packages"; mkdir -p "$LOCAL_DIR"
repo_owned() { :; }
echo tcpdump > "$HOST_PKGS_FILE"
[[ "$(fp_leakcheck)" == $'leakcheck\tpkg\tconntrack\tkeep\nleakcheck\tpkg\ttcpdump\tremove' ]] \
    || fail_ "fp_leakcheck: the one install added is removed, the one you had is kept — got: $(fp_leakcheck)"; pass
host_pkg_installed() { [[ "$1" == conntrack || "$1" == tcpdump ]]; }
sudo() { echo "SUDO $*" >> "$T/sudo"; }
: > "$T/sudo"; footprint_remove leakcheck
grep -qx 'SUDO apt-get -o DPkg::Lock::Timeout=600 purge -y -qq tcpdump' "$T/sudo" && ! grep -q conntrack "$T/sudo" \
    || fail_ "uninstall purged the wrong packages: $(cat "$T/sudo")"; pass
! host_pkg_ours tcpdump || fail_ "a purged package is still marked as installed by mediastack"; pass
host_pkg_mark conntrack; host_pkg_mark conntrack
[[ "$(grep -c conntrack "$HOST_PKGS_FILE")" == 1 ]] || fail_ "host_pkg_mark recorded a package twice"; pass
unset -f sudo host_pkg_installed

want=$(awk '/^networks:/{n=1; next} n && /^[^ #]/{n=0} n && /^    name:/{print $2}' docker-compose.yml | sort | tr '\n' ' ')
# uninstall removes every network the registry lists (lib/networks.tsv) and the one before the zones
grep -qF 'for net in "${NET_LEGACY[@]}" $(net_names | sed "s/^/$NET_PREFIX/"); do' lib/lifecycle.sh || fail_ "uninstall takes its networks from the registry"; pass
got=$(net_names | sed "s/^/$NET_PREFIX/" | sort | tr '\n' ' ')
[[ -n "$want" && "$want" == "$got" ]] || fail_ "uninstall removes networks '$got', docker-compose.yml names '$want'"; pass
[[ " ${NET_LEGACY[*]} " == *" mediastack "* ]] || fail_ "uninstall removes the network from before the zones too"; pass

# ---- uninstall and nuke remove mediastack's users only, and say what happened (the audit, 26 Nov 2026:
#      uninstall removed users by service name — a host's own "jellyfin" too — and said "users removed" whatever) ----
ur() { # ur USERDEL-FAILS-FOR GROUPDEL-RC -> calls and words
    ( getent() { case "$1" in group) echo "mediacenter:x:13000:" ;;
                     passwd) printf '%s\n' 'jellyfin:x:997:997::/var/lib/jellyfin:/usr/sbin/nologin' 'sonarr:x:13001:13000::/:/usr/sbin/nologin' 'radarr:x:13002:13000::/:/usr/sbin/nologin' ;; esac; }
      sudo() { echo "$*" >> "$T/ur"; case "$1" in userdel) [[ "$2" != "$FAILU" ]] ;; groupdel) return "$GRC" ;; esac; }
      ok() { echo "OK $*" >> "$T/ur"; }; warn() { echo "WARN $*" >> "$T/ur"; }
      rm -f "$T/ur"; FAILU=$1 GRC=$2; stack_users_remove; cat "$T/ur" )
}
r=$(ur none 0)
[[ "$r" != *"userdel jellyfin"* && "$r" == *"OK user sonarr removed"*"OK user radarr removed"*"OK group mediacenter removed"* ]] \
    || fail_ "only users whose own group is mediacenter, each said, then the group: $r"; pass
r=$(ur radarr 0)
[[ "$r" == *"WARN user radarr was not removed"*"WARN group mediacenter kept: users of its are left (radarr)"* && "$r" != *groupdel* ]] \
    || fail_ "a user that stays: said, and the group kept, never claimed: $r"; pass
r=$(ur none 1)
[[ "$r" == *"WARN group mediacenter was not removed"* && "$r" != *"OK group"* ]] || fail_ "a group that stays: said: $r"; pass
! grep -nE 'userdel "\$s"|users removed"' lib/lifecycle.sh || fail_ "no removal by service name, no blanket 'users removed'"; pass
# a mount whose folder stays (not empty) is not called removed
mb=$(awk '/sudo rmdir "\$m"/,/^    fi$/' lib/footprint.sh)
[[ "$mb" == *'if sudo rmdir "$m"'*"and folder"*else*"the folder is kept"* ]] || fail_ "the folder named removed only when rmdir took it: $mb"; pass
# a unit that does not enable stops the run, never a silent || true
! grep -nE 'systemctl enable[^|]*\|\| true' lib/*.sh services/*/*.sh || fail_ "a unit's enable is checked"; pass

# every systemd unit the code writes is one uninstall removes (the install
# matrix found mediastack-failure@.service left by every nuke, 30 Nov 2026)
for u in $(grep -rhoE 'mediastack-[a-z@-]+\.(service|timer)' lib services mediastack.sh | sort -u); do
    grep -qxF "$u" <<<"$UNITS_LISTED" || fail_ "$u is written but uninstall never removes it (lib/footprint.sh)"; pass
done

# no mode set by number on the repo's own files: git tracks the execute bit, a
# changed one leaves the tree dirty and upgrade refuses it (chmod 644 lib/*.sh
# took report-heartbeat.sh's — the matrix's upgrade pass, 23 Dec 2026)
bad=$(grep -nE 'chmod [0-7]{3,4} "?\$SCRIPT_DIR"?/' mediastack.sh lib/*.sh services/*/*.sh || true)
[[ -z "$bad" ]] || fail_ "a tracked file's mode set by number (use go-w): $bad"; pass

# every apt run goes through host_apt, which waits for the host's own apt run
# to let go of its lock (unattended-upgrades held it as nuke ran — the matrix, 16 Dec 2026)
bad=$(grep -nE '(^|[;&|{]|\)|then|do)[[:space:]]*sudo apt-get ' mediastack.sh lib/*.sh services/*/*.sh | grep -v '^lib/common.sh:[0-9]*:host_apt()' || true)   # as a command, not in a message
[[ -z "$bad" ]] || fail_ "apt run directly, not through host_apt (it would fail at once on the host's own apt lock):
$bad"; pass
[[ "$(declare -f host_apt)" == *'DPkg::Lock::Timeout=$APT_LOCK_WAIT'* ]] || fail_ "host_apt waits for the lock"; pass

# every timer's Persistent= stamp is the registry's too: left behind, a
# reinstall's timer fired at once (the matrix, 16 Dec 2026)
for u in $(awk -F'\t' '$2 == "unit" && $3 ~ /\.timer$/ { n = split($3, p, "/"); print p[n] }' <<<"$TIMERS_LISTED"); do
    awk -F'\t' -v f="$TIMER_STAMP_DIR/stamp-$u" '$2 == "file" && $3 == f && $4 == "remove" { found = 1 } END { exit !found }' <<<"$TIMERS_LISTED" \
        || fail_ "$u: its stamp in $TIMER_STAMP_DIR is not removed with it"; pass
done

# the units go in an order that leaves nothing running, failed or told: the
# timers stopped, the failure hook gone, the units, then the failed records
# (a run nuke stopped while it waited for the lock: a failed unit in every
# doctor after, and ops told — the matrix, 16 Dec 2026)
td=$( systemctl() { [[ "$1" == list-units ]] && echo 'mediastack-leaktest.timer loaded active waiting x'; return 0; }
      sudo() { echo "sudo $*" >> "$T/td"; }; footprint_remove() { echo "footprint_remove $*" >> "$T/td"; }; ok() { :; }
      rm -f "$T/td"; SYSTEMD_DIR=$T/sd; mkdir -p "$SYSTEMD_DIR"; touch "$SYSTEMD_DIR/$FAILURE_UNIT"; systemd_units_teardown; cat "$T/td" )
order=$(awk '/systemctl stop mediastack-leaktest.timer/ { print "stop" } /rm -f .*mediastack-failure@/ { print "hook" }
             /^footprint_remove timers/ { print "units" } /reset-failed/ { print "reset" }' <<<"$td" | paste -sd' ')
[[ "$order" == "stop hook units reset" ]] || fail_ "units teardown: timers stopped, the failure hook gone, the units, the failed records — got '$order': $td"; pass

echo "OK footprint: $checks checks"
