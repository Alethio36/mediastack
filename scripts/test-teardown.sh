#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-teardown.sh — `nuke` and `uninstall`, each run whole (scripts/coverage.sh
# found neither run by a test, Dec 2026). The folders are real, in a scratch
# directory; every system action is a stub, and sudo is a stand-in that runs
# rm only inside the scratch directory (anything else it refuses, and says):
#   * nuke: anything but "nuke mediastack" touches nothing; typed, it removes
#     the units, the watch, the containers by their compose project, every
#     network, the users, the pins and the config, cache and transcode roots
#     whole — never DATA_ROOT or BACKUP_ROOT, never a root that holds them
#   * nuke: a step that fails is said, the rest still runs, and it ends
#     non-zero naming what did not finish (never "Nuked.")
#   * nuke with no .env: the roots configure suggests, inside the repo folder;
#     media and backups still inside it are said before the folder is deleted
#   * uninstall: tier 1 declined touches nothing; tier 2 only when asked; the
#     configs only when "delete my configs" is typed, and only the config
#     root; a config root holding the media is never offered; --nuke is nuke
#
#   scripts/test-teardown.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

# sudo: docker answers from the stand-in, rm runs only inside $T
mkdir -p "$T/bin"
cat > "$T/bin/sudo" <<'SUDO'
#!/usr/bin/env bash
echo "sudo $*" >> "$T/calls"
case "$1" in
    docker) [[ "$2" == ps ]] && printf 'c1\nc2\n'; exit 0 ;;
    rm) for a in "${@:2}"; do [[ "$a" == -* || "$a" == "$T"/* ]] || { echo "BLOCKED $*" >> "$T/calls"; exit 1; }; done; exec "$@" ;;
    *) echo "BLOCKED $*" >> "$T/calls"; exit 1 ;;
esac
SUDO
chmod +x "$T/bin/sudo"; export T; PATH=$T/bin:$PATH

# every system action a stub that says it ran
for f in systemd_units_teardown frontdoor_teardown audit_off footprint_mounts_list footprint_mounts_offer footprint_leftovers stack_users_remove load_env; do
    eval "$f() { echo $f >> \"\$T/calls\"; }"
done
audit_teardown() { echo "audit_teardown $*" >> "$T/calls"; }
footprint_remove() { echo "footprint_remove $*" >> "$T/calls"; }
DC() { echo "DC $*" >> "$T/calls"; }
net_names() { printf 'backend\nvpn\n'; }

world() { # world [holds] — the roots, each with a file; holds: the config root holds the media
    rm -rf "${T:?}/r" "$T/calls"; touch "$T/calls"
    mkdir -p "$T/r/cache" "$T/r/tc" "$T/r/backups" "$T/r/local"
    if [[ "${1:-}" == holds ]]; then mkdir -p "$T/r/cfg/data"; DATA=$T/r/cfg/data; else mkdir -p "$T/r/cfg" "$T/r/data"; DATA=$T/r/data; fi
    for d in "$T/r/cfg" "$T/r/cache" "$T/r/tc" "$DATA" "$T/r/backups"; do echo x > "$d/f"; done
    printf 'CONFIG_ROOT=%s\nCACHE_ROOT=%s\nTRANSCODE_ROOT=%s\nDATA_ROOT=%s\nBACKUP_ROOT=%s\n' \
        "$T/r/cfg" "$T/r/cache" "$T/r/tc" "$DATA" "$T/r/backups" > "$T/r/.env"
    ENV_FILE=$T/r/.env; PINS_FILE=$T/r/local/pins.yml; echo pins > "$PINS_FILE"
}
go() { # go INPUT CMD... -> rc in $rc, the screen in $T/out
    rc=0; printf '%b' "$1" | ( "${@:2}" ) > "$T/out" 2>&1 || rc=$?
}
has() { grep -qxF -- "$1" "$T/calls"; }
blocked() { ! grep -q BLOCKED "$T/calls" || fail_ "sudo was asked for something outside the scratch folder: $(grep BLOCKED "$T/calls")"; }

# ---- nuke ----
world; go 'yes\n' cmd_nuke
[[ $rc == 1 && ! -s "$T/calls" && -e "$T/r/cfg/f" && -e "$PINS_FILE" ]] && grep -q 'Aborted — nothing touched' "$T/out" \
    || fail_ "nuke, anything but 'nuke mediastack': nothing touched (rc=$rc): $(paste -sd'|' "$T/calls")"; pass
world; go 'nuke mediastack\n' cmd_nuke; blocked
[[ $rc == 0 && ! -e "$T/r/cfg" && ! -e "$T/r/cache" && ! -e "$T/r/tc" && ! -e "$PINS_FILE" ]] \
    || fail_ "nuke: the config, cache and transcode roots and the pins gone (rc=$rc): $(ls "$T/r")"; pass
[[ -e "$T/r/data/f" && -e "$T/r/backups/f" && -e "$T/r/.env" ]] || fail_ "nuke: the media, the backups and .env kept"; pass
has systemd_units_teardown && has frontdoor_teardown && has "audit_teardown yes" && has "footprint_remove leakcheck" && has stack_users_remove \
    || fail_ "nuke: the units, the panel, the watch, leak-test's tools and the users: $(paste -sd'|' "$T/calls")"; pass
has "sudo docker ps -aq --filter label=com.docker.compose.project=mediastack" && has "sudo docker rm -f -v c1 c2" \
    || fail_ "nuke: the containers found by their compose project, removed with their volumes: $(grep docker "$T/calls" | paste -sd'|' -)"; pass
has "sudo docker network rm mediastack" && has "sudo docker network rm mediastack-backend" && has "sudo docker network rm mediastack-vpn" \
    || fail_ "nuke: every network the stack makes, and the one before the zones: $(grep network "$T/calls" | paste -sd'|' -)"; pass
grep -q 'Safe to delete this folder now' "$T/out" || fail_ "nuke: says the folder may go: $(tail -n 3 "$T/out")"; pass
world holds; go 'nuke mediastack\n' cmd_nuke; blocked
[[ $rc == 0 && -e "$T/r/cfg/data/f" && ! -e "$T/r/cache" ]] && grep -qF "(kept: $T/r/cfg" "$T/out" && grep -qF "$T/r/cfg left in place" "$T/out" \
    || fail_ "nuke: a config root holding the media is kept, said before and after; the rest go (rc=$rc)"; pass

# a step that fails is said, and the rest still goes: a host's apt holding
# its lock once stopped nuke after the units, every container and folder
# left (the matrix, 16 Dec 2026)
world; ( footprint_remove() { [[ "$1" == leakcheck ]] && { echo "ERROR apt could not remove conntrack"; exit 1; }; echo "footprint_remove $*" >> "$T/calls"; }
         go 'nuke mediastack\n' cmd_nuke; echo "$rc" > "$T/rc" ); rc=$(cat "$T/rc"); blocked
[[ $rc == 1 && ! -e "$T/r/cfg" && ! -e "$T/r/cache" ]] && has "sudo docker rm -f -v c1 c2" && has stack_users_remove && has "footprint_remove smart" \
    || fail_ "nuke: a failed step leaves the rest done (rc=$rc): $(paste -sd'|' "$T/calls")"; pass
grep -q "nuke: leak-test's tools did not finish" "$T/out" && grep -q "nuke did not finish: leak-test's tools" "$T/out" && ! grep -q 'Nuked.' "$T/out" \
    || fail_ "nuke: the failed step is said where it failed and at the end, never 'Nuked.': $(tail -n 4 "$T/out")"; pass

# with no .env: the roots configure suggests, in the repo folder
world; mkdir -p "$T/repo/config" "$T/repo/cache" "$T/repo/transcodes" "$T/repo/data" "$T/repo/backups"; echo m > "$T/repo/data/f"
r=$( ENV_FILE=$T/none.env; SCRIPT_DIR=$T/repo; go 'nuke mediastack\n' cmd_nuke; echo "rc=$rc" ); blocked
[[ "$r" == rc=0 && ! -e "$T/repo/config" && ! -e "$T/repo/cache" && ! -e "$T/repo/transcodes" && -e "$T/repo/data/f" && -e "$T/repo/backups" ]] \
    || fail_ "nuke with no .env: the suggested roots in the repo folder go, its media and backups stay ($r): $(ls "$T/repo")"; pass
grep -qF "Still INSIDE this folder: media ($T/repo/data) backups ($T/repo/backups)" "$T/out" && ! grep -q 'Safe to delete' "$T/out" \
    || fail_ "nuke: media and backups still inside the folder are said, and the folder not called safe to delete: $(tail -n 3 "$T/out")"; pass

# ---- uninstall ----
world; go 'n\n' cmd_uninstall
[[ $rc == 0 && "$(paste -sd'|' "$T/calls")" == load_env && -e "$T/r/cfg/f" ]] || fail_ "uninstall, tier 1 declined: nothing touched (rc=$rc): $(paste -sd'|' "$T/calls")"; pass
world; go 'y\nn\nkeep them\n' cmd_uninstall; blocked
[[ $rc == 0 ]] && has "DC down --remove-orphans --volumes" && has systemd_units_teardown && has audit_off && has "footprint_remove leakcheck" && has footprint_mounts_offer \
    || fail_ "uninstall, tier 1: the containers down with their volumes, the units, the watch, leak-test's tools, the mounts offered (rc=$rc): $(paste -sd'|' "$T/calls")"; pass
! has stack_users_remove && [[ -e "$T/r/cfg/f" ]] && grep -q 'Configs kept' "$T/out" || fail_ "uninstall: users kept when declined, configs kept unless typed"; pass
world; go 'y\ny\ndelete my configs\n' cmd_uninstall; blocked
[[ $rc == 0 ]] && has stack_users_remove && [[ ! -e "$T/r/cfg" && -e "$T/r/cache/f" && -e "$T/r/tc/f" && -e "$T/r/data/f" && -e "$T/r/backups/f" && -e "$PINS_FILE" ]] \
    || fail_ "uninstall, every tier: the users, and the config root alone (rc=$rc): $(ls "$T/r")"; pass
world holds; go 'y\nn\ndelete my configs\n' cmd_uninstall; blocked
[[ $rc == 0 && -e "$T/r/cfg/data/f" ]] && grep -q 'Tier 3 skipped' "$T/out" && ! grep -q "Type 'delete my configs'" "$T/out" \
    || fail_ "uninstall: a config root holding the media is never offered for deletion (rc=$rc)"; pass
world; go 'no\n' cmd_uninstall --nuke
[[ $rc == 1 && -e "$T/r/cfg/f" ]] && grep -q 'NUKE' "$T/out" && ! grep -q 'Tier 1' "$T/out" || fail_ "uninstall --nuke is nuke (rc=$rc)"; pass

echo "OK teardown: $checks checks"
