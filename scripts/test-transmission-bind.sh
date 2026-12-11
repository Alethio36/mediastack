#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-transmission-bind.sh — Transmission's web port on IPv4 (services/transmission/transmission.sh):
#   * before its first start, settings.json is made binding 0.0.0.0 (4.1's
#     default "[::]" never binds where IPv6 is off: gluetun's namespace)
#   * one saying "[::]" (or nothing) is set to 0.0.0.0 while it is stopped,
#     its other settings, owner and mode kept
#   * while it runs, nothing is touched (it writes the file back when it stops)
#   * one already binding 0.0.0.0 is left as it is
#   * doctor: 0.0.0.0 is OK; "[::]" is a FAIL with its why and fix
# Sources the real entrypoint (minus its last line, main "$@"); sudo runs
# commands directly, chown only records.
#
#   scripts/test-transmission-bind.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +E; trap - ERR

mkdir -p "$T/bin" "$T/config/transmission"
printf '#!/bin/sh\necho "chown $*" >> "%s/chowns"\n' "$T" > "$T/bin/chown"
chmod +x "$T/bin/chown"
PATH="$T/bin:$PATH"
sudo() { "$@"; }
env_get() { case $1 in CONFIG_ROOT) echo "$T/config" ;; TRANSMISSION_UID) echo 13015 ;; esac; }
svc_enabled() { [[ $1 == transmission ]]; }
svc_cname() { echo "mediastack-$1"; }
STATE=exited
c_state() { echo "$STATE"; }
F=$T/config/transmission/settings.json

# 1) first start: made, binding 0.0.0.0, owned by its user
transmission_provision >/dev/null
[[ "$(jq -r '.["rpc-bind-address"]' "$F")" == 0.0.0.0 ]] || fail_ "a new settings.json binds $(jq -c . "$F")"
grep -q "chown 13015:mediacenter $F" "$T/chowns" || fail_ "the new settings.json was not given to its user: $(cat "$T/chowns")"
[[ "$(stat -c %a "$F")" == 600 ]] || fail_ "the new settings.json is mode $(stat -c %a "$F"), not 600"
pass

# 2) "[::]" while stopped: set, the rest kept
printf '{"rpc-bind-address": "[::]", "download-dir": "/data/torrent", "rpc-port": 9091}\n' > "$F"; chmod 640 "$F"
out=$(transmission_provision)
[[ "$(jq -r '.["rpc-bind-address"]' "$F")" == 0.0.0.0 ]] || fail_ "\"[::]\" was not set to 0.0.0.0: $(jq -c . "$F")"
[[ "$(jq -r '.["download-dir"]' "$F")" == /data/torrent && "$(jq -r '.["rpc-port"]' "$F")" == 9091 ]] || fail_ "its other settings were not kept: $(jq -c . "$F")"
[[ "$(stat -c %a "$F")" == 640 ]] || fail_ "its mode was not kept: $(stat -c %a "$F")"
grep -q -- "--reference=$F $F.new" "$T/chowns" || fail_ "its owner was not carried over: $(cat "$T/chowns")"
[[ "$out" == *"set to bind 0.0.0.0 (it said [::])"* ]] || fail_ "the change was not said: $out"
pass

# 3) no key at all (4.1's default then is "[::]"): set
printf '{"download-dir": "/data/torrent"}\n' > "$F"
transmission_provision >/dev/null
[[ "$(jq -r '.["rpc-bind-address"]' "$F")" == 0.0.0.0 ]] || fail_ "a settings.json without the key was not given one: $(jq -c . "$F")"
pass

# 4) running: untouched (it writes the file back when it stops)
printf '{"rpc-bind-address": "[::]"}\n' > "$F"
STATE=running; transmission_provision >/dev/null; STATE=exited
[[ "$(jq -r '.["rpc-bind-address"]' "$F")" == "[::]" ]] || fail_ "settings.json was edited while Transmission ran"
pass

# 5) already 0.0.0.0: left alone (no write, nothing said)
printf '{"rpc-bind-address": "0.0.0.0", "x": 1}\n' > "$F"; : > "$T/chowns"
out=$(transmission_provision)
[[ -z "$out" && ! -s "$T/chowns" ]] || fail_ "a right settings.json was rewritten: $out $(cat "$T/chowns")"
pass

# 6) doctor: OK on 0.0.0.0, FAIL with why and fix on "[::]"
D_FAILS=0 D_FAIL_LINES=()
out=$(transmission_doctor_bind)
[[ "$out" == *"OK"*"binds 0.0.0.0"* ]] || fail_ "doctor on 0.0.0.0 said: $out"
printf '{"rpc-bind-address": "[::]"}\n' > "$F"
out=$(transmission_doctor_bind 2>&1 || true)
[[ "$out" == *"FAIL"*"binds '[::]'"* && "$out" == *"why :"*"IPv4 only"* && "$out" == *"fix :"*"down && ./mediastack.sh up"* ]] \
    || fail_ "doctor on [::] said: $out"
pass

echo "OK test-transmission-bind: $checks checks"
