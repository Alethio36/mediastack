#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-add-mount.sh — `add-mount`, run whole (scripts/coverage.sh found it run
# by no test, Dec 2026). The fstab, the mountpoint and the credentials file
# are scratch files; sudo is a stand-in that writes only inside the scratch
# directory; the answers come from an answers file (--answers, mode 600):
#   * NFS: tried on its own first, in a scratch folder, with mount's options
#     only; then a marked, boot-safe entry (automount, hard, nofail); its
#     client installed and recorded as the install's (uninstall removes it
#     once no marked mount needs it); the empty mountpoint made immutable;
#     mounted and said
#   * SMB: the same with a root-only credentials file, named for the whole
#     mountpoint — two shares mounted at .../a/media and .../b/media never
#     share one — and one already there is never overwritten; the password
#     from the answers file, never on screen
#   * refused before anything is written: a mountpoint fstab already has (its
#     own field, a trailing / or not, a commented-out line aside), one that
#     is mounted, one that is not empty, a system folder, a share type other
#     than nfs or cifs, a remote of the wrong form, no remote, an SMB share
#     with no password, an answers file others can read, no terminal and no
#     answers file
#   * a share that does not mount on its own: nothing in fstab, no login
#     stored, no folder made (10 Dec 2026: it wrote fstab first and kept the
#     entry); one that mounts on its own but not from fstab: every step undone
#   * a client already on the host is yours: not installed, not recorded
#
#   scripts/test-add-mount.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

FSTAB=$T/fstab; CIFS_CRED_PREFIX=$T/etc/mediastack-cifs-; MOUNT_TRIAL_BASE=$T/run
HOST_PKGS_FILE=$T/local/host-packages; LOCAL_DIR=$T/local
explain() { :; }; repo_owned() { :; }
env_get() { [[ "$1" == MEDIA_GROUP_GID ]] && echo 13000; return 0; }
host_pkg_installed() { [[ " ${HAVE_PKGS:-} " == *" $1 "* ]]; }
findmnt() { [[ " ${MOUNTED:-} " == *" ${*: -1} "* ]]; }   # findmnt -rn PATH: mounted when listed
sudo() { # writes only inside $T; the system's own tools recorded
    echo "sudo $*" >> "$T/calls"
    case "$1" in
        apt-get|systemctl|chattr) return 0 ;;
        timeout) [[ "$3" == mount ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }
                 [[ -z "${TRIAL_FAILS:-}" ]] ;;
        umount)  return 0 ;;
        mount)   [[ -z "${MOUNT_FAILS:-}" ]] && MOUNTED="${MOUNTED:-} $2"; [[ -z "${MOUNT_FAILS:-}" ]] ;;
        mktemp)  [[ "${*: -1}" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; mkdir -p "$T/run"; command mktemp "${@:2}" ;;
        install) [[ "${*: -1}" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; command cp "${*: -2:1}" "${*: -1}" ;;   # the destination is what it writes
        test|ls|mkdir|chmod|rmdir|rm)
                 for a in "${@:2}"; do [[ "$a" == -* || "$a" =~ ^[0-7]+$ || "$a" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; done
                 "$@" ;;
        tee) local f=${*: -1}; [[ "$f" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; command tee "${@:2}" ;;
        sh) local f=${*: -1}; [[ "$2" == -c && "$f" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; command sh "${@:2}" ;;
        *) echo "BLOCKED $*" >> "$T/calls"; return 1 ;;
    esac
}
am() { # am KEY=VALUE... — add-mount with this answers file (mode 600); rc in $rc, the screen in $T/out
    : > "$T/calls"; rm -f "$T/ans"; ( umask 077; printf '%s\n' "$@" > "$T/ans" )
    rc=0; ( cmd_add_mount --answers "$T/ans" ) < /dev/null > "$T/out" 2>&1 || rc=$?
    ! grep -q BLOCKED "$T/calls" || fail_ "sudo was asked to write outside the scratch folder: $(grep BLOCKED "$T/calls")"
}
fresh() { rm -rf "${T:?}/m" "${T:?}/etc" "${T:?}/local" "${T:?}/run"; mkdir -p "$T/m" "$T/etc"; printf 'UUID=abc / ext4 defaults 0 1\n' > "$FSTAB"; MOUNTED=""; HAVE_PKGS=""; }
untouched() { cmp -s "$FSTAB" "$T/before" && [[ -z "$(ls -A "$T/etc")" && ! -e "$T/m/media" ]]; }

# ---- NFS ----
fresh; am type=nfs remote=192.168.1.50:/volume1/media "mountpoint=$T/m/media"
[[ $rc == 0 ]] && grep -qxF "# mediastack add-mount $T/m/media" "$FSTAB" \
    && grep -qxF "192.168.1.50:/volume1/media $T/m/media nfs4 _netdev,x-systemd.automount,hard,nfsvers=4.2,nofail 0 0" "$FSTAB" \
    || fail_ "nfs: a marked, boot-safe entry (rc=$rc): $(cat "$FSTAB") $(cat "$T/out")"; pass
grep -qE "^sudo timeout 90 mount -t nfs4 -o hard,nfsvers=4.2 192.168.1.50:/volume1/media $T/run/mediastack-mount\.[A-Za-z0-9]+$" "$T/calls" \
    && [[ "$(grep -n 'timeout 90 mount' "$T/calls" | cut -d: -f1)" -lt "$(grep -n 'sudo tee -a' "$T/calls" | cut -d: -f1)" ]] \
    && [[ -z "$(ls -A "$T/run")" ]] || fail_ "nfs: tried on its own first, with mount's own options, before fstab; the scratch folder gone: $(paste -sd'|' "$T/calls")"; pass
grep -q 'sudo apt-get -o DPkg::Lock::Timeout=600 install -y -qq nfs-common' "$T/calls" && [[ "$(cat "$HOST_PKGS_FILE")" == nfs-common ]] && grep -qF "sudo chattr +i $T/m/media" "$T/calls" \
    && grep -qF "sudo mount $T/m/media" "$T/calls" && grep -q 'mounted from 192.168.1.50' "$T/out" \
    || fail_ "nfs: its client installed and recorded as the install's, the poison layer, mounted and said: $(paste -sd'|' "$T/calls")"; pass
fresh; HAVE_PKGS=nfs-common; am type=nfs remote=nas:/y "mountpoint=$T/m/media"
[[ $rc == 0 ]] && ! grep -q 'apt-get install' "$T/calls" && [[ ! -e "$HOST_PKGS_FILE" ]] || fail_ "a client already on the host: yours — not installed, not recorded (rc=$rc)"; pass

# ---- refused before anything is written ----
fresh; printf '# mediastack add-mount %s\nnas:/x %s nfs4 defaults 0 0\n' "$T/m/media" "$T/m/media" >> "$FSTAB"; cp "$FSTAB" "$T/before"
am type=nfs remote=nas:/y "mountpoint=$T/m/media"; [[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already has an fstab entry' "$T/out" || fail_ "a mountpoint fstab has: refused, nothing written (rc=$rc)"; pass
am type=nfs remote=nas:/y "mountpoint=$T/m/media/"; [[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already has an fstab entry' "$T/out" \
    || fail_ "the same mountpoint with a trailing /: refused too, never a second entry (rc=$rc): $(cat "$FSTAB")"; pass
fresh; printf '#nas:/old %s nfs4 defaults 0 0\nnas:/z %s/deeper nfs4 defaults 0 0\n' "$T/m/media" "$T/m/media" >> "$FSTAB"
am type=nfs remote=nas:/y "mountpoint=$T/m/media"; [[ $rc == 0 ]] || fail_ "a commented-out line, or another mountpoint below it, is no entry for it (rc=$rc): $(cat "$T/out")"; pass
fresh; cp "$FSTAB" "$T/before"; MOUNTED=" $T/m/media"; am type=nfs remote=nas:/y "mountpoint=$T/m/media"
[[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already a mountpoint' "$T/out" || fail_ "a mountpoint already mounted: refused (rc=$rc)"; pass
fresh; mkdir -p "$T/m/media"; echo x > "$T/m/media/file"; cp "$FSTAB" "$T/before"; am type=nfs remote=nas:/y "mountpoint=$T/m/media"
[[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'is not empty' "$T/out" || fail_ "a mountpoint with files in it: refused, they would be hidden (rc=$rc)"; pass
for bad in "remote=" "remote=nas/y" "type=smb" "mountpoint=/etc" "mountpoint=relative/path"; do
    fresh; cp "$FSTAB" "$T/before"; am type=nfs remote=nas:/y "mountpoint=$T/m/media" "$bad"
    [[ $rc != 0 ]] && untouched && grep -q "the answers file's ${bad%%=*}=" "$T/out" && ! grep -q 'apt-get' "$T/calls" \
        || fail_ "a wrong answer ($bad): refused naming the key, nothing written or installed (rc=$rc): $(cat "$T/out")"; pass
done
fresh; cp "$FSTAB" "$T/before"; am type=cifs remote=//nas/media "mountpoint=$T/m/media" smb_user=ann
[[ $rc != 0 ]] && untouched && grep -q "no answer for 'smb_password'" "$T/out" || fail_ "SMB with no password in the answers file: refused, nothing written (rc=$rc): $(cat "$T/out")"; pass
fresh; cp "$FSTAB" "$T/before"; printf 'type=nfs\nremote=nas:/y\nmountpoint=%s\n' "$T/m/media" > "$T/ans"; chmod 644 "$T/ans"
rc=0; ( cmd_add_mount --answers "$T/ans" ) < /dev/null > "$T/out" 2>&1 || rc=$?
[[ $rc != 0 ]] && untouched && grep -q 'can be read by others (644)' "$T/out" || fail_ "an answers file others can read: refused — it can hold the share's password (rc=$rc)"; pass
rc=0; ( cmd_add_mount ) < /dev/null > "$T/out" 2>&1 || rc=$?
[[ $rc != 0 ]] && untouched && grep -q 'run it at a terminal, or give it --answers' "$T/out" || fail_ "no terminal, no answers file: refused (rc=$rc)"; pass
rc=0; ( cmd_add_mount --bogus ) < /dev/null > "$T/out" 2>&1 || rc=$?; [[ $rc != 0 ]] && grep -q 'usage: add-mount' "$T/out" || fail_ "an unknown argument: refused"; pass

# ---- SMB: a credentials file per mountpoint, root-only, never overwritten ----
fresh; am type=cifs remote=//nas/media "mountpoint=$T/m/a/media" smb_user=ann 'smb_password=s3cret pw'
cred=$(grep -oE 'credentials=[^,]+' "$FSTAB" | cut -d= -f2)
# made 600, never 644 then chmod (a code review, Dec 2026: tee made it under root's umask, the password readable)
[[ $rc == 0 && -n "$cred" && "$(cat "$cred")" == $'username=ann\npassword=s3cret pw' && "$(stat -c %a "$cred")" == 600 ]] \
    && grep -qF "sudo sh -c umask 077; cat > \"\$1\" sh $cred" "$T/calls" && ! grep -qF "sudo tee $cred" "$T/calls" \
    || fail_ "cifs: the login in a root-only credentials file the entry names (rc=$rc): $(cat "$FSTAB") $(cat "$T/out")"; pass
grep -qE "^//nas/media $T/m/a/media cifs _netdev,x-systemd.automount,hard,nofail,credentials=[^,]+,uid=0,gid=13000,file_mode=0664,dir_mode=2775,iocharset=utf8 0 0$" "$FSTAB" \
    && grep -qE "^sudo timeout 90 mount -t cifs -o hard,credentials=$cred,uid=0,gid=13000,file_mode=0664,dir_mode=2775,iocharset=utf8 //nas/media " "$T/calls" \
    && ! grep -q 's3cret' "$FSTAB" "$T/out" "$T/calls" && grep -q 'sudo apt-get -o DPkg::Lock::Timeout=600 install -y -qq cifs-utils' "$T/calls" \
    || fail_ "cifs: tried with its login file; the media group's files; the password in no entry, no command line and nowhere on screen: $(cat "$FSTAB") $(paste -sd'|' "$T/calls")"; pass
MOUNTED=""; am type=cifs remote=//nas2/media "mountpoint=$T/m/b/media" smb_user=bob smb_password=other
[[ $rc == 0 && "$(cat "$cred")" == $'username=ann\npassword=s3cret pw' && "$(grep -c 'credentials=' "$FSTAB")" == 2 && "$(grep -oE 'credentials=[^,]+' "$FSTAB" | sort -u | wc -l)" == 2 ]] \
    || fail_ "a second share at another .../media: its own credentials file, the first one's untouched (rc=$rc): $(grep -oE 'credentials=[^,]+' "$FSTAB" | paste -sd' ' -)"; pass
fresh; c2="${CIFS_CRED_PREFIX}$(f=$T/m/c/media; f=${f#/}; echo "${f//\//-}")"; echo keep > "$c2"; cp "$FSTAB" "$T/before"
am type=cifs remote=//nas/media "mountpoint=$T/m/c/media" smb_user=ann smb_password=pw
[[ $rc != 0 && "$(cat "$c2")" == keep ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already exists' "$T/out" \
    || fail_ "a credentials file already there: never overwritten, nothing written (rc=$rc): $(cat "$c2") $(cat "$T/out")"; pass

# ---- a share that does not mount: nothing left behind ----
fresh; cp "$FSTAB" "$T/before"; TRIAL_FAILS=1 am type=cifs remote=//nas/media "mountpoint=$T/m/media" smb_user=ann smb_password=pw
[[ $rc != 0 ]] && untouched && grep -q 'nothing was written to' "$T/out" && grep -q 'add-mount: undone' "$T/out" && ! grep -q 'sudo tee -a' "$T/calls" \
    || fail_ "a share that does not mount on its own: no fstab entry, no stored login, no folder (rc=$rc): $(cat "$FSTAB") $(ls -A "$T/etc") $(cat "$T/out")"; pass
fresh; cp "$FSTAB" "$T/before"; MOUNT_FAILS=1 am type=nfs remote=nas:/y "mountpoint=$T/m/media"
[[ $rc != 0 ]] && untouched && grep -q 'did not mount from its fstab entry' "$T/out" && grep -qF "sudo chattr -i $T/m/media" "$T/calls" \
    || fail_ "one that mounts on its own but not from fstab: the entry, its marker and the folder it made undone (rc=$rc): $(cat "$FSTAB") $(cat "$T/out")"; pass

# ---- the clients add-mount installed: removed once no marked mount of their kind is left ----
fresh; mkdir -p "$T/local"; printf 'nfs-common\ncifs-utils\n' > "$HOST_PKGS_FILE"
printf '# mediastack add-mount /mnt/a\nnas:/x /mnt/a nfs4 defaults 0 0\n' >> "$FSTAB"
[[ "$(fp_mountpkgs | paste -sd'|')" == $'mountpkgs\tpkg\tnfs-common\tkeep|mountpkgs\tpkg\tcifs-utils\tremove' ]] \
    || fail_ "a marked NFS mount kept: its client kept, the SMB one removed: $(fp_mountpkgs)"; pass
printf 'cifs-utils\n' > "$HOST_PKGS_FILE"; [[ "$(fp_mountpkgs)" == $'mountpkgs\tpkg\tcifs-utils\tremove' ]] || fail_ "a client that was yours is not listed"; pass

echo "OK add-mount: $checks checks"
