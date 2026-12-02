#!/usr/bin/env bash
# test-ownership.sh — repo state stays the operator's, whoever ran the script.
# The panel and every timer run mediastack.sh as root, the CLI as the operator;
# a root run that created local/, .pins.yml or an .env backup locked the
# operator out of it (their overlay, pin or backup read was refused). Pins
# repo_owned (root hands what it made to the repo's owner; a no-op for a normal
# user) and, statically, that every repo-local creation outside sudo calls it.
#
#   scripts/test-ownership.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

lib=$(mktemp .test-ownership.XXXXXX)
T=$(mktemp -d)
trap 'rm -rf "$lib" "$T"' EXIT
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

# shellcheck disable=SC2034  # read by the sourced repo_owned
SCRIPT_DIR=$T
want=$(stat -c '%u:%g' "$T")
chown() { echo "$*" > "$T/chown"; }

UID_IS=0; id() { [[ "$1" == -u ]] && echo "$UID_IS"; }
repo_owned "$T/x"
[[ "$(cat "$T/chown" 2>/dev/null)" == "$want $T/x" ]] || fail_ "as root, repo_owned must give the path to the repo's owner ($want): got '$(cat "$T/chown" 2>/dev/null)'"; pass

rm -f "$T/chown"; UID_IS=1000
repo_owned "$T/x"
[[ ! -e "$T/chown" ]] || fail_ "as a normal user, repo_owned must do nothing"; pass

# static guard: a repo-local folder or file the script creates without sudo is
# handed over on the same line (folders, the migration backup, the wired
# marker, pins — in local/ and custom/ since schema 28)
if grep -nE '(^|[;&|] *|^\s+)(install -d|mkdir -p|cp "\$ENV_FILE"|touch "\$(SCRIPT_DIR|LOCAL_DIR|CUSTOM_DIR|WIRED_FILE|PINS_FILE))' lib/*.sh mediastack.sh \
        | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -v 'sudo ' | grep -v 'repo_owned'; then
    fail_ "a repo-local creation outside sudo (above) does not call repo_owned — a root run would lock the operator out"
fi; pass

# ---- CONFIG_ROOT: every app's keys, closed to this host's other accounts ----
# (an arr's config.xml is 644 inside; proven on the test box, 28 Nov 2026: only a
# 700 home folder above it kept another account out)
mkdir -p "$T/cfg"; chmod 755 "$T/cfg"   # SCRIPT_DIR is $T (above): the repo owner is $want
env_get() { [[ "$1" == CONFIG_ROOT ]] && echo "$T/cfg"; return 0; }
sudo() { echo "$*" >> "$T/sudo"; "$@"; }
info() { echo "INFO $*"; }; fail() { echo "FAIL $*"; }
rm -f "$T/sudo"; o=$(config_root_close 2>&1)
[[ "$(stat -c '%u:%g %a' "$T/cfg")" == "$want 700" ]] && grep -q "^INFO $T/cfg closed to this host's other accounts" <<<"$o" \
    || fail_ "an open CONFIG_ROOT: its owner the repo's, mode 700, said: $(stat -c '%u:%g %a' "$T/cfg") / $o"; pass
grep -q "^chmod 700 $T/cfg$" "$T/sudo" || fail_ "closed through sudo (root's folder): $(cat "$T/sudo")"; pass
rm -f "$T/sudo"; o=$(config_root_close 2>&1)
[[ -z "$o" && "$(grep -c '^ch' "$T/sudo")" == 0 ]] || fail_ "closed already: nothing changed, nothing said: $o $(cat "$T/sudo" 2>/dev/null)"; pass
chmod 755 "$T/cfg"; o=$( sudo() { [[ "$1" != chmod ]] && "$@"; }; config_root_close 2>&1 >/dev/null )
grep -q "^FAIL could not close $T/cfg" <<<"$o" || fail_ "a refused chmod: said, where up shows it: $o"; pass
grep -q '^    config_root_close ' <(sed -n '/^provision() {/,/^}/p' mediastack.sh) || fail_ "provision (up, enable) closes it"; pass
chmod 700 "$T/cfg"

# ---- BACKUP_ROOT: closed too, but a share may refuse — said, not failed (the live audit, 1 Dec 2026) ----
mkdir -p "$T/bk"; chmod 755 "$T/bk"
env_get() { case "$1" in CONFIG_ROOT) echo "$T/cfg" ;; BACKUP_ROOT) echo "$T/bk" ;; esac; return 0; }
warn() { echo "WARN $*"; }
o=$(backup_root_close 2>&1)
[[ "$(stat -c '%u:%g %a' "$T/bk")" == "$want 700" && "$o" == *"$T/bk closed to this host's other accounts"* ]] \
    || fail_ "an open BACKUP_ROOT: the repo owner's, mode 700, said: $(stat -c '%u:%g %a' "$T/bk") / $o"; pass
chmod 755 "$T/bk"; o=$( sudo() { [[ "$1" != chmod ]] && "$@"; }; backup_root_close 2>&1 >/dev/null )
grep -q "^WARN could not close $T/bk" <<<"$o" || fail_ "a share that refuses: a warning, never a failure: $o"; pass
rmdir "$T/bk"; o=$(backup_root_close 2>&1); [[ -z "$o" ]] || fail_ "no BACKUP_ROOT yet: nothing done: $o"; pass
grep -q '^    backup_root_close$' <(sed -n '/^provision() {/,/^}/p' mediastack.sh) || fail_ "provision closes it once it exists"; pass

# ---- local/state: its owner's alone (a pending Discord URL is a secret) ----
( STATE_DIR=$T/state; export LOCAL_DIR=$T; mkdir -p "$STATE_DIR"; printf 'x\n' > "$STATE_DIR/old"; chmod 644 "$STATE_DIR/old"
  state_set fresh v; state_set old v; stat -c '%a' "$STATE_DIR/fresh" "$STATE_DIR/old" | paste -sd' ' ) > "$T/modes"
[[ "$(cat "$T/modes")" == "600 600" ]] || fail_ "state files: 600, an old 644 one closed when written: $(cat "$T/modes")"; pass

echo "OK ownership: $checks checks"
