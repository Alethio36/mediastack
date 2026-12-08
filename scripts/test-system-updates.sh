#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-system-updates.sh — the host's own updates, the owner's choice
# (lib/system.sh, step 12a.6):
#   * apt's simulation read: name, old and new version, origin; security
#     ones by their origin; held back = what only a dist-upgrade brings
#   * off: nothing installed; security updates waiting with nothing else
#     updating the host told to ops once, again when they change
#   * docker: only the engine's packages, --only-upgrade; the daemon waited
#     for; the engine's move said
#   * full: apt-get upgrade (config files kept), never dist-upgrade; held
#     back told to ops once
#   * what changed read from dpkg's record, before and after — a new package
#     (a kernel's security update) included, which apt's preview never lists
#     (found live 8 Dec 2026)
#   * every outcome told to ops: upgraded (the summary), apt busy (skipped),
#     dpkg half-configured (refused), apt's lists unreadable, not an apt host
#   * a reboot wanted: told to ops when it is yours; with reboots on, the
#     run's last step, through the gate
#   * the choice: moving past docker, or turning reboots on, it warns and
#     asks — at a terminal only; what it does not change is not asked again
#     (a lower level, a level or reboots already chosen); no: nothing changes; os-tool writes the window's glue
#     (and the OS's own switch only when missing); another level removes it
#   * uninstall removes only that glue: the OS's switch and unattended-upgrades
#     stay (nothing rolled back)
#   * the update run: after the restore point, before the pulls; the reboot
#     last — a full update only
#
#   scripts/test-system-updates.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
: > "$ENV_FILE"; mkdir -p "$STATE_DIR"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }; fail() { echo "FAIL $*"; }; hr() { :; }
notify() { echo "$2|$4" >> "$T/ops"; }
eq() { [[ "$2" == "$3" ]] || fail_ "$1: got [$2], want [$3]"; }
SYSTEM_UU_OVERRIDE=$T/52mediastack-updates SYSTEM_UU_AUTO=$T/20auto-upgrades SYSTEM_REBOOT_FILE=$T/reboot-required
system_apt_why() { :; }

# ---- apt's simulation ----
SIM_UP='Inst docker-ce [5:29.9.3-1~debian.13~trixie] (5:29.10.0-1~debian.13~trixie Docker CE:trixie [amd64])
Conf docker-ce (5:29.10.0-1~debian.13~trixie Docker CE:trixie [amd64])
Inst libssl3t64 [3.5.1-1] (3.5.1-1+deb13u1 Debian-Security:13/trixie-security [amd64])
Inst tzdata [2025a-1] (2025b-0+deb13u1 Debian:13.2/stable [all])'
SIM_DIST="$SIM_UP
Inst linux-image-amd64 [6.12.38-1] (6.12.41-1 Debian:13.2/stable [amd64])"
# the simulation and the engine in files: apt runs in $( ), and what it changes must outlive it
up() { printf '%s\n' "$1" > "$T/sim-up"; }; dist() { printf '%s\n' "$1" > "$T/sim-dist"; }
up "$SIM_UP"; dist "$SIM_DIST"
apt-get() { case "$*" in "-s upgrade") cat "$T/sim-up" ;; "-s dist-upgrade") cat "$T/sim-dist" ;; esac; }
eq "Inst lines read" "$(system_pending | sed -n 1p)" $'docker-ce\t5:29.9.3-1~debian.13~trixie\t5:29.10.0-1~debian.13~trixie\tDocker CE:trixie'; pass
eq "security ones by their origin" "$(system_security "$(system_pending)" | cut -f1)" libssl3t64; pass
eq "held back: what only a dist-upgrade brings" "$(system_kept_back)" linux-image-amd64; pass

# ---- off: nothing installed, what waits told when it changes ----
printf 'SYSTEM_UPDATES=off\nSYSTEM_REBOOT=off\n' > "$ENV_FILE"
system_auto_on() { return 1; }
sudo() { echo "sudo $*" >> "$T/sudo"; }
rm -f "$T/ops" "$T/sudo"; changed=(); system_update_step >/dev/null
[[ ! -e "$T/sudo" ]] || fail_ "off: nothing run as root [$(cat "$T/sudo")]"; pass
[[ "$(cat "$T/ops")" == "Host: security updates waiting|warning" ]] || fail_ "off, nothing updating the host: the waiting security updates told [$(cat "$T/ops")]"; pass
rm -f "$T/ops"; system_update_step >/dev/null; [[ ! -e "$T/ops" ]] || fail_ "off: the same list again, not told again"; pass
system_auto_on() { return 0; }; rm -f "$T/ops"; system_update_step >/dev/null
[[ ! -e "$T/ops" ]] || fail_ "off, but the OS's own unattended-upgrades on: nothing to tell"; pass
system_auto_on() { return 1; }

# ---- docker: the engine's packages only ----
printf 'SYSTEM_UPDATES=docker\nSYSTEM_REBOOT=off\n' > "$ENV_FILE"
echo 29.9.3 > "$T/engine"; AUDIT=""; UPD_RC=0; INS_RC=0; INS_OUT=""
# dpkg's record (what is installed), which the stubs below change as apt would
printf 'ii \tdocker-ce\t5:29.9.3-1~debian.13~trixie\nii \tlibssl3t64\t3.5.1-1\nii \ttzdata\t2025a-1\nii \tlinux-image-amd64\t6.12.38-1\nrc \told-gone\t1.0\n' > "$T/dpkg"
dpkg-query() { cat "$T/dpkg"; }
dpkg_set() { awk -F'\t' -v n="$1" -v v="$2" 'BEGIN { OFS = "\t" } $2 == n { $3 = v; f = 1 } { print } END { if (!f) print "ii ", n, v }' "$T/dpkg" > "$T/x"; mv "$T/x" "$T/dpkg"; }
sudo() { case "$1 $2" in
    "dpkg --audit") printf '%s' "$AUDIT" ;;
    "docker version") cat "$T/engine" ;;
    "docker info") return 0 ;;
    "env DEBIAN_FRONTEND=noninteractive")
        echo "$*" >> "$T/apt"
        case "$*" in
            *" update") return "$UPD_RC" ;;
            *"install --only-upgrade"*) [[ $INS_RC == 0 ]] || { echo "$INS_OUT"; return "$INS_RC"; }
                grep -v docker-ce "$T/sim-up" > "$T/x" || true; mv "$T/x" "$T/sim-up"; echo 29.10.0 > "$T/engine"
                dpkg_set docker-ce 5:29.10.0-1~debian.13~trixie ;;
            *" upgrade") [[ $INS_RC == 0 ]] || { echo "$INS_OUT"; return "$INS_RC"; }
                grep -vxFf "$T/sim-up" "$T/sim-dist" > "$T/x" || true; mv "$T/x" "$T/sim-dist"
                while IFS=$'\t' read -r n _ v _; do [[ -n "$n" ]] && dpkg_set "$n" "$v"; done < <(system_inst_parse < "$T/sim-up"); : > "$T/sim-up" ;;
        esac ;;
    *) echo "sudo $*" >> "$T/sudo" ;;
esac; }
run() { rm -f "$T/ops" "$T/apt"; changed=(); system_update_step > "$T/out" 2>&1; }
run
grep -q 'install --only-upgrade docker-ce$' "$T/apt" && ! grep -qE ' upgrade$' "$T/apt" || fail_ "docker: the engine's packages alone, --only-upgrade [$(cat "$T/apt")]"; pass
grep -q 'DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold' "$T/apt" || fail_ "apt waits for its lock, keeps config files"; pass
[[ "${changed[*]}" == *"host: 1 package(s) upgraded or installed — docker-ce 5:29.9.3-1~debian.13~trixie -> 5:29.10.0-1~debian.13~trixie"*"docker engine: 29.9.3 -> 29.10.0"* ]] \
    || fail_ "the upgrade and the engine's move said [${changed[*]}]"; pass

# ---- full: apt-get upgrade, never dist-upgrade; held back told ----
printf 'SYSTEM_UPDATES=full\nSYSTEM_REBOOT=off\n' > "$ENV_FILE"
SIM_UP='Inst libssl3t64 [3.5.1-1] (3.5.1-1+deb13u1 Debian-Security:13/trixie-security [amd64])
Inst tzdata [2025a-1] (2025b-0+deb13u1 Debian:13.2/stable [all])'; up "$SIM_UP"; dist "$SIM_UP
Inst linux-image-amd64 [6.12.38-1] (6.12.41-1 Debian:13.2/stable [amd64])"
run
grep -qE ' upgrade$' "$T/apt" && ! grep -q 'dist-upgrade\|full-upgrade' "$T/apt" || fail_ "full: apt-get upgrade, never a dist-upgrade [$(cat "$T/apt")]"; pass
[[ "${changed[*]}" == *"host: 2 package(s) upgraded or installed — libssl3t64 3.5.1-1 -> 3.5.1-1+deb13u1, tzdata 2025a-1 -> 2025b-0+deb13u1"* ]] || fail_ "what was upgraded, for the summary [${changed[*]}]"; pass

[[ "$(cat "$T/ops")" == "Host: packages held back|warning" ]] || fail_ "held back for a dist-upgrade: told [$(cat "$T/ops")]"; pass
up 'Inst tzdata [2025a-1] (2025b-0+deb13u1 Debian:13.2/stable [all])'; dist "$(cat "$T/sim-up")
Inst linux-image-amd64 [6.12.38-1] (6.12.41-1 Debian:13.2/stable [amd64])"; run
[[ ! -e "$T/ops" ]] || fail_ "the same held-back list: not told again [$(cat "$T/ops")]"; pass

# os-tool: unattended-upgrades installs a new kernel package, which apt-get upgrade's preview never lists (found live 8 Dec 2026)
printf 'SYSTEM_UPDATES=os-tool\nSYSTEM_REBOOT=off\nSYSTEM_UPDATES_ORIGINS=security\n' > "$ENV_FILE"
up ""; dist ""
eval "$(declare -f sudo | sed '1s/^sudo /sudo_full /')"   # the full level's stub, back after this
sudo() { case "$1 $2" in
    "dpkg --audit") : ;; "docker version") cat "$T/engine" ;;
    "env DEBIAN_FRONTEND=noninteractive") echo "$*" >> "$T/apt"; [[ "$*" != *unattended-upgrade ]] || { dpkg_set linux-image-6.12.121+deb13-amd64 6.12.121-1; dpkg_set linux-image-amd64 6.12.121-1; } ;;
    *) echo "sudo $*" >> "$T/sudo" ;;
esac; }
run
grep -q 'unattended-upgrade$' "$T/apt" || fail_ "os-tool: unattended-upgrades run in the window [$(cat "$T/apt")]"; pass
[[ "${changed[*]}" == *"host: 2 package(s) upgraded or installed — linux-image-6.12.121+deb13-amd64 (new) 6.12.121-1, linux-image-amd64 6.12.38-1 -> 6.12.121-1"* ]] \
    || fail_ "a new kernel package, which no preview listed: said, for ops [${changed[*]}]"; pass
printf 'SYSTEM_UPDATES=full\nSYSTEM_REBOOT=off\n' > "$ENV_FILE"; eval "$(declare -f sudo_full | sed '1s/^sudo_full /sudo /')"

# ---- every outcome told ----
up 'Inst tzdata [2025a-1] (2025b-0+deb13u1 Debian:13.2/stable [all])'; dist "$(cat "$T/sim-up")"
AUDIT="The following packages are only half configured: foo"; run
[[ "$(cat "$T/ops")" == "Host updates refused|failure" && ! -e "$T/apt" ]] || fail_ "dpkg half-configured: refused before apt runs, ops told"; pass
AUDIT=""; INS_RC=100; INS_OUT="E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 123 (apt)"; run
[[ "$(cat "$T/ops")" == "Host updates skipped|warning" && "${changed[*]}" == *"apt was busy"* ]] || fail_ "apt busy: skipped tonight, ops told [$(cat "$T/ops")]"; pass
INS_OUT="E: Sub-process /usr/bin/dpkg returned an error code (1)"; run
[[ "$(cat "$T/ops")" == "Host updates failed|failure" ]] || fail_ "apt failed: ops told, with its words"; pass
INS_RC=0; UPD_RC=100; run
[[ "$(cat "$T/ops")" == "Host updates skipped|warning" && "${changed[*]}" == *"lists unreadable"* ]] || fail_ "apt's lists unreadable: skipped, told"; pass
UPD_RC=0
system_apt_why() { echo "this host is not updated with apt"; }; run
[[ "$(cat "$T/ops")" == "Host updates not run|failure" && ! -e "$T/apt" ]] || fail_ "not an apt host: nothing run, told"; pass
system_apt_why() { :; }

# ---- a reboot wanted ----
printf 'libssl3t64\n' > "$T/reboot-required.pkgs"; : > "$T/reboot-required"
up ""; dist ""; run
[[ "$SYSTEM_REBOOT_WANTED" == libssl3t64 && "$(cat "$T/ops")" == "Host: a reboot is wanted|warning" ]] || fail_ "a reboot wanted, reboots off: ops told it is yours [$(cat "$T/ops")]"; pass
rm -f "$T/ops"; system_reboot_last; [[ ! -e "$T/ops" ]] || fail_ "reboots off: never rebooted"; pass
sed -i 's/SYSTEM_REBOOT=off/SYSTEM_REBOOT=on/' "$ENV_FILE"; run
interrupt_gate() { return 0; }; rm -f "$T/ops" "$T/sudo"
system_reboot_last >/dev/null
grep -q 'sudo systemctl reboot' "$T/sudo" && [[ "$(cat "$T/ops")" == "Host rebooting|info" ]] || fail_ "reboots on: the last step, ops told first [$(cat "$T/sudo" 2>/dev/null)]"; pass
interrupt_gate() { return 1; }; rm -f "$T/ops" "$T/sudo"; system_reboot_last >/dev/null
[[ ! -e "$T/sudo" && "$(cat "$T/ops")" == "Host reboot put off|warning" ]] || fail_ "someone in an app: the reboot waits for the next window, told"; pass
rm -f "$T/reboot-required" "$T/reboot-required.pkgs"; unset -f interrupt_gate

# ---- the choice ----
printf 'SYSTEM_UPDATES=off\nSYSTEM_REBOOT=off\nSYSTEM_UPDATES_ORIGINS=security\nUPDATE_SCHEDULE=04:00\n' > "$ENV_FILE"
load_env() { :; }; die() { echo "DIE $*"; exit 1; }
host_pkg_installed() { :; }
sudo() { case "$1" in
    test) test "${@:2}" ;; rm) rm "${@:2}" ;; install) install "${@:2}" ;; tee) tee "${@:2}" ;;
    *) echo "sudo $*" >> "$T/sudo" ;; esac; }
out=$( (cmd_system_updates os-tool </dev/null) 2>&1 ) && fail_ "os-tool without a terminal: refused"
[[ "$out" == *"asks first — run it at a terminal"* ]] || fail_ "says why [$out]"; pass
grep -q '^SYSTEM_UPDATES=off' "$ENV_FILE" || fail_ "refused: nothing changed"; pass
out=$( (cmd_system_updates docker </dev/null) 2>&1 ) || fail_ "docker: no question, no terminal needed [$out]"
grep -q '^SYSTEM_UPDATES=docker' "$ENV_FILE" && [[ ! -e "$SYSTEM_UU_OVERRIDE" ]] || fail_ "docker: set, no glue written"; pass
confirm() { echo "asked: $1" >> "$T/asked"; [[ "$ANSWER" == y ]]; }
# a terminal: the check on stdin forced true from here
eval "$(declare -f system_choice_warn | sed 's/\[\[ -t 0 \]\]/true/')"
ANSWER=n; out=$( (cmd_system_updates os-tool) 2>&1 ) && fail_ "no: refused"
[[ "$out" == *"reaches outside mediastack"*"unattended-upgrades"*"Uninstall rolls nothing back"*"nothing changed"* ]] || fail_ "every warning before the question, then nothing changed [$out]"; pass
grep -q '^SYSTEM_UPDATES=docker' "$ENV_FILE" && [[ ! -e "$SYSTEM_UU_OVERRIDE" ]] || fail_ "no: nothing changed"; pass
ANSWER=y; printf 'APT::Periodic::Unattended-Upgrade "0";\n' > "$SYSTEM_UU_AUTO"; rm -f "$T/ops"
out=$( (cmd_system_updates os-tool --reboot on) 2>&1 ) || fail_ "yes: set [$out]"
grep -q '^SYSTEM_UPDATES=os-tool' "$ENV_FILE" && grep -q '^SYSTEM_REBOOT=on' "$ENV_FILE" || fail_ "yes: both set"; pass
grep -q 'APT::Periodic::Unattended-Upgrade "0";' "$SYSTEM_UU_OVERRIDE" && grep -q 'Automatic-Reboot "false"' "$SYSTEM_UU_OVERRIDE" && ! grep -q 'origin=\*' "$SYSTEM_UU_OVERRIDE" \
    || fail_ "os-tool: the window runs it, no reboot of its own, security only [$(cat "$SYSTEM_UU_OVERRIDE")]"; pass
eq "the OS's own switch, there already: left as it was" "$(cat "$SYSTEM_UU_AUTO")" 'APT::Periodic::Unattended-Upgrade "0";'; pass
[[ "$(cat "$T/ops")" == "Host updates set|info" ]] || fail_ "the choice told to ops"; pass
rm -f "$SYSTEM_UU_AUTO"; sed -i 's/=security/=all/' "$ENV_FILE"; out=$( (cmd_system_updates os-tool) 2>&1 )
grep -q 'origin=\*' "$SYSTEM_UU_OVERRIDE" && grep -q 'Unattended-Upgrade "1"' "$SYSTEM_UU_AUTO" || fail_ "all: every origin; the OS's switch written when missing"; pass
rm -f "$T/asked"; out=$( (cmd_system_updates os-tool) 2>&1 ) || fail_ "os-tool again: set [$out]"
[[ ! -e "$T/asked" ]] || fail_ "the level it has already: not asked again"; pass
sed -i 's/^SYSTEM_REBOOT=.*/SYSTEM_REBOOT=on/' "$ENV_FILE"; rm -f "$T/asked"
out=$( (cmd_system_updates off) 2>&1 ) || fail_ "off, reboots left on: set without a question [$out]"
[[ ! -e "$T/asked" ]] && grep -q '^SYSTEM_UPDATES=off' "$ENV_FILE" || fail_ "lowering the level, reboots already on: nothing asked (found live 8 Dec 2026)"; pass
ANSWER=y; out=$( (cmd_system_updates full) 2>&1 ) || fail_ "full: set [$out]"
[[ "$(grep -c asked "$T/asked" 2>/dev/null)" == 1 && "$out" == *"full: mediastack runs"* && "$out" != *"reboot on:"* ]] || fail_ "up to full: asked about full alone, not the reboots already on [$out]"; pass
[[ ! -e "$SYSTEM_UU_OVERRIDE" && -e "$SYSTEM_UU_AUTO" ]] || fail_ "another level: the window lets go of unattended-upgrades; the OS's own switch stays"; pass

# ---- uninstall rolls nothing back ----
eq "only the window's glue is removed" "$(fp_system | awk -F'\t' '{print $3 ":" $4}' | sed "s|$T/||" | paste -sd' ')" "52mediastack-updates:remove 20auto-upgrades:keep unattended-upgrades:keep"; pass
[[ "$(grep -c 'footprint_remove system' lib/lifecycle.sh)" == 2 ]] || fail_ "uninstall and nuke both take the glue away"; pass

# ---- the update run ----
u=$(awk '/^cmd_update\(\)/,/^}/' lib/backup.sh)
n_point=$(grep -n 'backup_take update ""' <<<"$u" | cut -d: -f1); n_sys=$(grep -n 'system_update_step' <<<"$u" | cut -d: -f1)
n_pull=$(grep -n '^    update_pull_apply' <<<"$u" | cut -d: -f1); n_sum=$(grep -n 'update_summary "${changed' <<<"$u" | cut -d: -f1); n_rb=$(grep -n 'system_reboot_last' <<<"$u" | cut -d: -f1)
(( n_point < n_sys && n_sys < n_pull && n_sum < n_rb )) || fail_ "the host's updates after the restore point, before the pulls; the reboot after the summary ($n_point/$n_sys/$n_pull/$n_sum/$n_rb)"; pass
grep -q 'if \[\[ -z "$one" \]\]; then system_update_step; fi' <<<"$u" && grep -q 'if \[\[ -z "$one" \]\]; then system_reboot_last; fi' <<<"$u" || fail_ "a full update only"; pass

echo "OK test-system-updates: $checks checks"
