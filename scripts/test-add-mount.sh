#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-add-mount.sh — `add-mount`, run whole (scripts/coverage.sh found it run
# by no test, Dec 2026). The fstab, the mountpoint and the credentials file
# are scratch files; sudo is a stand-in that writes only inside the scratch
# directory; the questions are answered from a list:
#   * NFS: a marked, boot-safe entry (automount, hard, nofail); the package
#     installed; the empty mountpoint made immutable; mounted and said
#   * SMB: the same with a root-only credentials file, named for the whole
#     mountpoint — two shares mounted at .../a/media and .../b/media never
#     share one — and one already there is never overwritten
#   * refused before anything is written: a mountpoint fstab already has (its
#     own field, a trailing / or not, a commented-out line aside), one that
#     is mounted, one that is not empty, a share type other than nfs or cifs
#     (asked again), no remote
#   * a mount that fails keeps the entry (boot-safe) and fails the run
#
#   scripts/test-add-mount.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

FSTAB=$T/fstab; CIFS_CRED_PREFIX=$T/etc/mediastack-cifs-; mkdir -p "$T/etc"
explain() { :; }
env_get() { [[ "$1" == MEDIA_GROUP_GID ]] && echo 13000; return 0; }
ask() { # the answers, in order, from $T/answers (one a line)
    REPLY_VAL=$(sed -n 1p "$T/answers"); sed -i 1d "$T/answers"
    [[ -n "$REPLY_VAL" ]] || REPLY_VAL=$3
}
findmnt() { [[ " ${MOUNTED:-} " == *" ${*: -1} "* ]]; }   # findmnt -rn PATH: mounted when listed
sudo() { # writes only inside $T; the system's own tools recorded
    echo "sudo $*" >> "$T/calls"
    case "$1" in
        apt-get|systemctl|chattr) return 0 ;;
        mount) [[ -z "${MOUNT_FAILS:-}" ]] && MOUNTED="${MOUNTED:-} $2"; [[ -z "${MOUNT_FAILS:-}" ]] ;;
        mkdir|ls|chmod) for a in "${@:2}"; do [[ "$a" == -* || "$a" =~ ^[0-7]+$ || "$a" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; done; "$@" ;;
        tee) local f=${*: -1}; [[ "$f" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; command tee "${@:2}" ;;
        sh) local f=${*: -1}; [[ "$2" == -c && "$f" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; return 1; }; command sh "${@:2}" ;;
        *) echo "BLOCKED $*" >> "$T/calls"; return 1 ;;
    esac
}
am() { # am ANSWER... [-- PASSWORD] — add-mount with these answers; rc in $rc, the screen in $T/out
    local pw=""; : > "$T/calls"; : > "$T/answers"
    while (( $# )); do [[ "$1" == -- ]] && { pw=$2; break; }; echo "$1" >> "$T/answers"; shift; done
    rc=0; printf '%s\n' "$pw" | ( cmd_add_mount ) > "$T/out" 2>&1 || rc=$?
    ! grep -q BLOCKED "$T/calls" || fail_ "sudo was asked to write outside the scratch folder: $(grep BLOCKED "$T/calls")"
}
fresh() { rm -rf "${T:?}/m" "${T:?}/etc"; mkdir -p "$T/m" "$T/etc"; printf 'UUID=abc / ext4 defaults 0 1\n' > "$FSTAB"; MOUNTED=""; }

# ---- NFS ----
fresh; am nfs 192.168.1.50:/volume1/media "$T/m/media"
[[ $rc == 0 ]] && grep -qxF "# mediastack add-mount $T/m/media" "$FSTAB" \
    && grep -qxF "192.168.1.50:/volume1/media $T/m/media nfs4 _netdev,x-systemd.automount,hard,nfsvers=4.2,nofail 0 0" "$FSTAB" \
    || fail_ "nfs: a marked, boot-safe entry (rc=$rc): $(cat "$FSTAB") $(cat "$T/out")"; pass
grep -q 'sudo apt-get install -y -qq nfs-common' "$T/calls" && grep -qF "sudo chattr +i $T/m/media" "$T/calls" && grep -qF "sudo mount $T/m/media" "$T/calls" \
    && grep -q 'mounted from 192.168.1.50' "$T/out" || fail_ "nfs: its package, the poison layer, mounted and said: $(paste -sd'|' "$T/calls")"; pass

# ---- refused before anything is written ----
fresh; printf '# mediastack add-mount %s\nnas:/x %s nfs4 defaults 0 0\n' "$T/m/media" "$T/m/media" >> "$FSTAB"; cp "$FSTAB" "$T/before"
am nfs nas:/y "$T/m/media"; [[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already has an fstab entry' "$T/out" || fail_ "a mountpoint fstab has: refused, nothing written (rc=$rc)"; pass
am nfs nas:/y "$T/m/media/"; [[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already has an fstab entry' "$T/out" \
    || fail_ "the same mountpoint with a trailing /: refused too, never a second entry (rc=$rc): $(cat "$FSTAB")"; pass
fresh; printf '#nas:/old %s nfs4 defaults 0 0\nnas:/z %s/deeper nfs4 defaults 0 0\n' "$T/m/media" "$T/m/media" >> "$FSTAB"
am nfs nas:/y "$T/m/media"; [[ $rc == 0 ]] || fail_ "a commented-out line, or another mountpoint below it, is no entry for it (rc=$rc): $(cat "$T/out")"; pass
fresh; MOUNTED=" $T/m/media"; cp "$FSTAB" "$T/before"; am nfs nas:/y "$T/m/media"
[[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already a mountpoint' "$T/out" || fail_ "a mountpoint already mounted: refused (rc=$rc)"; pass
fresh; mkdir -p "$T/m/media"; echo x > "$T/m/media/file"; cp "$FSTAB" "$T/before"; am nfs nas:/y "$T/m/media"
[[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'is not empty' "$T/out" || fail_ "a mountpoint with files in it: refused, they would be hidden (rc=$rc)"; pass
fresh; cp "$FSTAB" "$T/before"; am nfs "" "$T/m/media"; [[ $rc != 0 ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'Remote path is required' "$T/out" || fail_ "no remote: refused (rc=$rc)"; pass
fresh; am smb nfs nas:/y "$T/m/media"; [[ $rc == 0 ]] && grep -q "Answer 'nfs' or 'cifs'" "$T/out" || fail_ "a share type other than nfs or cifs: asked again (rc=$rc)"; pass

# ---- SMB: a credentials file per mountpoint, root-only, never overwritten ----
fresh; am cifs //nas/media "$T/m/a/media" ann -- 's3cret pw'
cred=$(grep -oE 'credentials=[^,]+' "$FSTAB" | cut -d= -f2)
# made 600, never 644 then chmod (a code review, Dec 2026: tee made it under root's umask, the password readable)
[[ $rc == 0 && -n "$cred" && "$(cat "$cred")" == $'username=ann\npassword=s3cret pw' && "$(stat -c %a "$cred")" == 600 ]] \
    && grep -qF "sudo sh -c umask 077; cat > \"\$1\" sh $cred" "$T/calls" && ! grep -qF "sudo tee $cred" "$T/calls" \
    || fail_ "cifs: the login in a root-only credentials file the entry names (rc=$rc): $(cat "$FSTAB")"; pass
grep -qE "^//nas/media $T/m/a/media cifs _netdev,x-systemd.automount,hard,nofail,credentials=[^,]+,uid=0,gid=13000,file_mode=0664,dir_mode=2775,iocharset=utf8 0 0$" "$FSTAB" \
    && ! grep -q 's3cret' "$FSTAB" "$T/out" || fail_ "cifs: the media group's files, the password in no entry and nowhere on screen: $(cat "$FSTAB")"; pass
MOUNTED=""; am cifs //nas2/media "$T/m/b/media" bob -- other
[[ $rc == 0 && "$(cat "$cred")" == $'username=ann\npassword=s3cret pw' && "$(grep -c 'credentials=' "$FSTAB")" == 2 && "$(grep -oE 'credentials=[^,]+' "$FSTAB" | sort -u | wc -l)" == 2 ]] \
    || fail_ "a second share at another .../media: its own credentials file, the first one's untouched (rc=$rc): $(grep -oE 'credentials=[^,]+' "$FSTAB" | paste -sd' ' -)"; pass
fresh; mkdir -p "$T/etc"; c2="${CIFS_CRED_PREFIX}$(f=$T/m/c/media; f=${f#/}; echo "${f//\//-}")"; echo keep > "$c2"; cp "$FSTAB" "$T/before"
am cifs //nas/media "$T/m/c/media" ann -- pw
[[ $rc != 0 && "$(cat "$c2")" == keep ]] && cmp -s "$FSTAB" "$T/before" && grep -q 'already exists' "$T/out" \
    || fail_ "a credentials file already there: never overwritten, nothing written (rc=$rc): $(cat "$c2") $(cat "$T/out")"; pass

# ---- a mount that fails: the entry stays (boot-safe), the run fails ----
fresh; MOUNT_FAILS=1 am nfs nas:/y "$T/m/media"
[[ $rc == 1 ]] && grep -qF "nas:/y $T/m/media nfs4" "$FSTAB" && grep -q 'Mount FAILED' "$T/out" || fail_ "a failed mount: entry kept, the run fails, how to retry said (rc=$rc)"; pass

echo "OK add-mount: $checks checks"
