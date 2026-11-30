#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-ll-client.sh — wire_lazylibrarian's download client
# (services/lazylibrarian/lazylibrarian.sh) follows the stack's choice:
#   * qBittorrent, Deluge or Transmission chosen: that client's settings
#     applied (ll_settings_apply, tested in test-wire: written to config.ini
#     under its real names, read back) and said
#   * no client running: its folders still set, said that it sends nothing
#   * settings not taken: no OK line (the failure is ll_settings_apply's)
# This test held the old contract until 29 Nov 2026 — it checked that the
# writeCFG names were SENT, never that LazyLibrarian took them; it took none.
# Sources the real entrypoint (minus its last line, main "$@"); the settings
# and the service lookups are stubs.
#
#   scripts/test-ll-client.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

lib=$(mktemp .test-ll-client.XXXXXX)
T=$(mktemp -d)
trap 'rm -rf "$lib" "$T"' EXIT
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

DL=qbittorrent; AP=0
svc_enabled() { [[ $1 == lazylibrarian ]]; }
wire_gate()   { :; }
http_ready()  { :; }
ll_url()      { echo http://ll; }
ll_key()      { echo k; }
ll_login()    { :; }
role_pick()   { echo "$DL"; }
ll_settings_apply() { echo "APPLY [$1]" >> "$T/calls"; return "$AP"; }
run() { rm -f "$T/calls"; WIRE_FAILS=0; wire_lazylibrarian > "$T/out" 2>&1 || true; }

for DL in qbittorrent deluge transmission; do
    run
    [[ "$(cat "$T/calls")" == "APPLY [$DL]" ]] || fail_ "$DL chosen: its settings applied — $(cat "$T/calls")"; pass
    grep -q "OK lazylibrarian: sends to $DL (label 'books', /data/torrent/books)" "$T/out" && ! grep -q WARN "$T/out" \
        || fail_ "$DL: said, no warning about a client it cannot set — $(cat "$T/out")"; pass
done
DL=""; run
[[ "$(cat "$T/calls")" == "APPLY []" ]] && grep -q "no download client runs" "$T/out" && grep -q "OK lazylibrarian: files into" "$T/out" \
    || fail_ "no client: its folders still set, said it sends nothing — $(cat "$T/out")"; pass
DL=qbittorrent AP=1; run
! grep -q "OK lazylibrarian: sends" "$T/out" || fail_ "settings not taken: no OK line — $(cat "$T/out")"; pass

echo "test-ll-client: $checks checks passed"
