#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-ll-client.sh — lazylibrarian_wire's download client
# (services/lazylibrarian/lazylibrarian.sh) follows the stack's choice:
#   * qBittorrent, Deluge or Transmission chosen: that client's settings
#     applied (ll_settings_apply, tested in test-wire: written to config.ini
#     under its real names, read back) and said
#   * no client running: its folders still set, said that it sends nothing
#   * settings not taken: no OK line (the failure is ll_settings_apply's)
#   * one write a run: its connects (download-client, notifications) find it
#     made after its setup, and make it where its setup did not run
#   * its client as the client's template says: chosen, the others off, the
#     address, user and password (as it is)
# This test held the old contract until 29 Nov 2026 — it checked that the
# writeCFG names were SENT, never that LazyLibrarian took them; it took none.
# Sources the real entrypoint (minus its last line, main "$@"); the settings
# and the service lookups are stubs.
#
#   scripts/test-ll-client.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

DL=qbittorrent; AP=0
svc_enabled() { [[ $1 == lazylibrarian ]]; }
wire_gate()   { :; }
http_ready()  { :; }
ll_url()      { echo http://ll; }
ll_key()      { echo k; }
ll_login()    { :; }
role_pick()   { echo "$DL"; }; role_pick_set() { ROLE_PICKED=$DL; }
ll_settings_apply() { echo "APPLY [$1]" >> "$T/calls"; return "$AP"; }
dir_ensure()  { :; }   # its drop folder: tested in test-wire
run() { rm -f "$T/calls"; WIRE_FAILS=0 LL_APPLIED=0; lazylibrarian_wire > "$T/out" 2>&1 || true; }   # LL_APPLIED: once a run (ll_settings_once)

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

# one write a run carries both relations (12b stage 4b): its connects find it made after
# its setup; where its setup did not run (`wire qbittorrent`), the first makes it
DL=qbittorrent AP=0; run; lazylibrarian_download_client_connect qbittorrent lazylibrarian; lazylibrarian_notifications_connect apprise lazylibrarian
[[ "$(cat "$T/calls")" == "APPLY [qbittorrent]" ]] || fail_ "after its setup: its connects write nothing more — $(cat "$T/calls")"; pass
rm -f "$T/calls"; LL_APPLIED=0; lazylibrarian_notifications_connect apprise lazylibrarian; lazylibrarian_download_client_connect qbittorrent lazylibrarian
[[ "$(cat "$T/calls")" == "APPLY [qbittorrent]" ]] || fail_ "without its setup: one write, for the client picked — $(cat "$T/calls")"; pass

# its client as the client's template says (services/<client>/provides/download-client.lazylibrarian.json)
unset -f role_pick role_pick_set
lines=$( svc_host() { echo "host-$1"; }; svc_addr() { echo "host-$1:1"; }; svc_cport() { echo 1234; }
         env_get() { case $1 in DELUGE_PASSWORD) echo 'p{a}ss\1&x' ;; TRANSMISSION_USER) echo tu ;; TRANSMISSION_PASSWORD) echo tp ;; esac; }
         ll_dl_settings deluge )
want=$'TORRENT\ttor_downloader_deluge\t1\nTORRENT\ttor_downloader_qbittorrent\t0\nTORRENT\ttor_downloader_transmission\t0\nDELUGE\tdeluge_host\thost-deluge\nDELUGE\tdeluge_port\t1234\nDELUGE\tdeluge_user\t\nDELUGE\tdeluge_pass\tp{a}ss\\1&x\nDELUGE\tdeluge_label\tbooks\nDELUGE\tdeluge_dir\t/data/torrent/books'
[[ "$lines" == "$want" ]] || fail_ "Deluge: chosen, the others off; its address, no user, its password as it is: $lines"; pass
lines=$( svc_host() { echo h; }; svc_addr() { echo h:1; }; svc_cport() { echo 1; }; env_get() { :; }; ll_dl_settings "" )
[[ "$lines" == $'TORRENT\ttor_downloader_deluge\t0\nTORRENT\ttor_downloader_qbittorrent\t0\nTORRENT\ttor_downloader_transmission\t0' ]] || fail_ "no client: every one off, nothing else: $lines"; pass

echo "test-ll-client: $checks checks passed"
