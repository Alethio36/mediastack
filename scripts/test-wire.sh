#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-wire.sh — wire goes on past a failed app, and the pieces of this that
# run without the apps:
#   * no wire step (wire_<role>) returns 1: it reports with wfail and returns
#     0, so one refusing app never ends the run at the error trap (the
#     summary counts the failure and exits 1)
#   * Jellyfin's plugin list read softly: a startup page is no plugin seen
#   * LazyLibrarian's API switched on in config.ini while it is stopped: the
#     two keys under [GENERAL], an old api_enabled replaced, the owner kept
#   * LazyLibrarian's first start: a config.ini with its update check off,
#     made before it when it has none (one there is never touched)
#   * the closing summary lists every failure again, named by its step
#   * settings wire wrote to .env reach the containers that read them at
#     start: what became pending during the run is recreated, nothing else
#   * an arr's API key that Prowlarr or Seerr holds is kept current: Prowlarr's
#     (masked) is tested and replaced only when refused as the key; Seerr's is
#     compared; --verify only reports
#   * Seerr's own key in .env follows Seerr (one regenerated in its settings)
#   * an arr's key Cleanuparr holds (masked) follows the arr: replaced only
#     when the stored key fails and the arr's current key passes
#   * --verify checks Cleanuparr with its stored key and writes nothing
#   * Bazarr's first start: wire waits (bounded) for the key it writes
#   * Wizarr's API key: stored only once Wizarr takes it; a refused paste is
#     asked again, Enter skips; a refused stored key is a failure
#   * Wizarr's Jellyfin entry sends people to the stack's Jellyfin (its
#     External URL): checked, said how to set (only its UI can)
#   * reset-password with Wizarr: Wizarr's single-use reset link, its id
#     found case-insensitively among its Jellyfin users; the stack's admin,
#     an unknown or doubled name refused before any link exists; a disabled
#     account said (asked first), never re-enabled; a reply off-contract fails
#   * telemetry: Bazarr's analytics and Kavita's stats turned off once, read
#     back, remembered — turned back on in the app, left on
#   * signout: the person's own sign-ins only (each device entry's owner,
#     never ?userId=), IDs URL-encoded, read back after; the stack's admin
#     refused; a shared device names the other person; none is not a failure
#
#   scripts/test-wire.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status
# shellcheck source=scripts/testlib.sh
source scripts/testlib.sh   # as_run: the code under test as a run runs it


# ---- no wire step returns 1: a setup, a done hook, a session, a relation's
# connect or disconnect (lib/wire.sh: one that must stop what follows says
# wire_halt) ----
rels=$(awk -F'\t' '!/^#/ && NF { gsub(/-/, "_", $1); print $1 }' lib/relations.tsv | paste -sd'|' -)
hooks="^[a-z0-9_]+_(wire|wire_done|session)\$|^[a-z0-9_]+_($rels)_(connect|disconnect)\$"
bad=$(for f in services/*/*.sh; do awk -v F="$f" -v R="$hooks" '
    /^[a-z_]+\(\) *\{/ { fn=$1; sub(/\(\).*/, "", fn) }
    fn ~ R && /return 1/ { print F ":" NR ": " $0 }
    /^}/ { fn="" }' "$f"; done)
[[ -z "$bad" ]] || fail_ "a wire step returns 1 — report with wfail and return 0 (lib/wire.sh):"$'\n'"$bad"; pass
# nor does a helper one calls bare: set -e ends the whole run on it (found live, Oct 2026)
returners=$(awk '/^[a-z_]+\(\) *\{/ { fn=$1; sub(/\(\).*/, "", fn) }
    fn != "" && /return 1/ { print fn }
    /^}/ { fn="" }' mediastack.sh lib/*.sh services/*/*.sh | sort -u | tr '\n' ' ')
bad=$(for f in services/*/*.sh; do awk -v F="$f" -v R="$hooks" -v L="$returners" '
    BEGIN { n = split(L, a, " "); for (i = 1; i <= n; i++) ret[a[i]] = 1 }
    /^[a-z_]+\(\) *\{/ { fn=$1; sub(/\(\).*/, "", fn) }
    /^}/ { fn=""; st=""; next }
    { st = st $0 }                       # one statement: continued lines joined
    /\\$/ { sub(/\\$/, "", st); next }
    st ~ /<</ { st=""; next }           # a here-document: its guard follows the terminator, out of sight here
    { split(st, w, " ") }
    fn ~ R && (w[1] in ret) && st !~ /\|\||&&/ { print F ":" NR ": " st }
    { st="" }' "$f"; done)
[[ -z "$bad" ]] || fail_ "a wire step calls a helper that can return 1, unguarded — the helper reports with wfail and returns 0:"$'\n'"$bad"; pass

# ---- every wire step and every credential rotation skips a service that is
# off: on a stack without it, the step otherwise waits out its API and dies
# (qbittorrent_wire on a Deluge-only stack, found Oct 2026) ----
unguarded=$(for f in services/*/*.sh; do awk -v F="$f" -v R="^([a-z0-9_]+_wire|sc_rotate_[a-z_]+)\$" '
    /^[a-z_]+\(\) *\{/ { fn=$1; sub(/\(\).*/, "", fn); n=0; g=0; next }
    fn ~ R { n++; if ($0 ~ /svc_enabled|arr_instances|signin_is/) g=1
             if (n == 4) { if (!g) print F ": " fn; fn="" } }' "$f"; done)
[[ -z "$unguarded" ]] || fail_ "a wire step or credential rotation does not first check its service is enabled:"$'\n'"$unguarded"; pass

# ---- Jellyfin's plugins, read softly ----
[[ "$(jf_plugin_ids '<html>Jellyfin is starting</html>')" == "||" ]] || fail_ "a startup page is no plugin seen"; pass
[[ "$(jf_plugin_ids '[{"Id":"A-B"},{"Id":"c"}]')" == "|ab|c|" ]] || fail_ "ids, dashes gone, lower case"; pass
# the Webhook plugin only for WatchState, its one consumer; LDAP with the portal (and its outpost's token); together
wanted=$( svc_enabled() { [[ $1 == watchstate ]]; }; signin_is() { return 1; }; jf_plugins_ensure() { shift; printf 'ENSURE %s\n' "${@%%|*}"; }; jf_plugins_wanted tok )
[[ "$wanted" == "ENSURE Webhook" ]] || fail_ "WatchState on: the Webhook plugin is ensured ($wanted)"; pass
wanted=$( svc_enabled() { return 1; }; signin_is() { return 1; }; jf_plugins_ensure() { echo ENSURE; }; jf_plugins_wanted tok )
[[ -z "$wanted" ]] || fail_ "WatchState off, no portal: no plugin, no restart ($wanted)"; pass
wanted=$( svc_enabled() { [[ $1 == watchstate ]]; }; signin_is() { [[ $1 == authentik ]]; }; env_get() { [[ $1 == AUTHENTIK_LDAP_TOKEN ]] && echo t; return 0; }
          jf_plugins_ensure() { shift; echo "ENSURE $#"; }; jf_plugins_wanted tok )
[[ "$wanted" == "ENSURE 2" ]] || fail_ "both plugins in one call, so one restart loads them ($wanted)"; pass
# ---- Jellyfin restarts once for all it reads at start (the audit, 26 Nov 2026: a first wire
#      restarted it for its proxies, the Webhook plugin and the LDAP plugin, a household notice each) ----
jr=$( ( DC() { echo "DC $*" >> "$T/jr"; }; jf_ready() { :; }; interrupt_gate() { :; }
        interrupt_notice() { echo NOTICE >> "$T/jr"; }; jf_known_proxies() { echo "PROXIES-READBACK" >> "$T/jr"; }
        jf_api() { echo '[{"Id":"71552a5a5c5c4350a2aeebe451a30173"},{"Id":"958aad6637844d2ab89aa7b6fab6e25c"}]'; }
        rm -f "$T/jr"; JF_RESTART_FOR=("its proxies" "plugins (Webhook LDAP Authentication)"); JF_PROXIES_CHANGED=1
        JF_PLUGINS_LOADED=("Webhook|71552A5A-5C5C-4350-A2AE-EBE451A30173" "LDAP Authentication|958aad66-3784-4d2a-b89a-a7b6fab6e25c")
        jf_restart_pending tok >/dev/null 2>&1; cat "$T/jr"
        jf_restart_pending tok >/dev/null 2>&1; echo "again:$(wc -l < "$T/jr")" ) )
[[ "$jr" == $'NOTICE\nDC restart jellyfin\nPROXIES-READBACK\nagain:3' ]] || fail_ "one notice, one restart, the proxies read back; nothing left for a second call: $jr"; pass
# someone watching, not now: no restart, nothing read back, the next wire's to do (lib/interrupt.sh)
jr=$( ( DC() { echo "DC $*" >> "$T/jr"; }; interrupt_gate() { return 1; }; interrupt_notice() { echo NOTICE >> "$T/jr"; }
        rm -f "$T/jr"; JF_RESTART_FOR=("its proxies"); JF_PROXIES_CHANGED=1; JF_PLUGINS_LOADED=("Webhook|x")
        rc=0; jf_restart_pending tok > "$T/jo" 2>&1 || rc=$?; out=$(cat "$T/jo"); echo "rc $rc|${#JF_RESTART_FOR[@]}${#JF_PLUGINS_LOADED[@]}${JF_PROXIES_CHANGED:-0}|$(cat "$T/jr" 2>/dev/null)|$out" ) )
[[ "$jr" == "rc 0|000||WARN jellyfin: its proxies take effect at its next restart"* ]] || fail_ "someone watching: no restart, its next wire does it: $jr"; pass
[[ "$(grep -c 'DC restart jellyfin' services/jellyfin/jellyfin.sh)" == 1 && "$(grep -c 'jf_restart_pending' <(awk '/^jellyfin_wire\(\)/,/^}/' services/jellyfin/jellyfin.sh))" == 1 ]] \
    || fail_ "jellyfin is restarted in one place only (jf_restart_pending), called once in wire"; pass

# ---- LazyLibrarian's API switched on ----
ENV_FILE=$T/.env; printf 'CONFIG_ROOT=%s\n' "$T/cfg" > "$ENV_FILE"
mkdir -p "$T/cfg/lazylibrarian"; ini=$T/cfg/lazylibrarian/config.ini
printf '[GENERAL]\nimp_preflang = en\napi_enabled = 0\n\n[LOGGING]\nlog_dir = /config/log\n' > "$ini"
sudo()       { "$@"; }
DC()         { echo "DC $*" >> "$T/dc"; }
http_ready() { :; }; render() { :; }; ll_url() { echo http://127.0.0.1:5299; }
scurl()       { [[ "$*" == *"apikey=$(ll_key)&cmd=getVersion"* ]] && echo '{"Success": true, "current_version":"x"}' || echo '{"Success": false, "Error": {"Code": 401, "Message": "Incorrect API key"}}'; }
out=$(ll_api_enable 2>&1) || fail_ "switching the API on runs: $out"
[[ "$(grep -E '^DC (stop|start) ' "$T/dc")" == $'DC stop lazylibrarian\nDC start lazylibrarian' ]] || fail_ "written while stopped: $(cat "$T/dc")"; pass
[[ "$(sed -n 2p "$ini")" == "api_enabled = 1" && "$(sed -n 3p "$ini")" =~ ^api_key\ =\ [0-9a-f]{32}$ ]] \
    || fail_ "the two keys right under [GENERAL]: $(cat "$ini")"; pass
[[ "$(grep -c '^api_enabled' "$ini")" == 1 && "$(sed -n '/^\[LOGGING\]/,$p' "$ini" | grep -c '^api_')" == 0 ]] \
    || fail_ "the old api_enabled replaced, nothing in other sections: $(cat "$ini")"; pass
[[ "$(ll_key)" =~ ^[0-9a-f]{32}$ ]] || fail_ "ll_key reads the key back"; pass
scurl() { echo 'API not enabled'; }; : > "$T/dc"
LL_KEY_WAIT=0
ll_api_enable >/dev/null 2>&1 && fail_ "an API that does not answer after the write is a failure"
(( WIRE_FAILS > 0 )) || fail_ "and it is counted"; pass
# after its restart (behind a gluetun just started: the matrix, 23 Dec 2026) it is asked again, a while;
# never taken: what it last answered is in the FAIL line, the key never
o=$( ( LL_KEY_WAIT=30; sleep() { SECONDS=$((SECONDS + 5)); }; : > "$T/asks"   # asked in a subshell each time: counted in a file
       scurl() { echo x >> "$T/asks"; (( $(wc -l < "$T/asks") < 3 )) && echo 'API not enabled' || echo '{"Success": true}'; }
       ll_api_enable 2>&1 ) ) || fail_ "taken on its third ask: a success: $o"
[[ "$o" =~ "took its key after 1"[0-9]"s (3 asks)" ]] || fail_ "a late take is said, with how long: $o"; pass
o=$( ( LL_KEY_WAIT=10; sleep() { SECONDS=$((SECONDS + 5)); }
       scurl() { echo "{\"Success\": false, \"Error\": {\"Code\": 401, \"Message\": \"Incorrect API key ${*##*apikey=}\"}}"; }
       ll_api_enable 2>&1 ) ) && fail_ "never taken: a failure"
[[ "$o" == *"in 10s — it answered: {"*"Incorrect API key"*"<key>"* && ! "$o" =~ [0-9a-f]{32} ]] || fail_ "never taken: its last answer said, the key masked: $o"; pass
# a wrong key gets JSON too (found live Nov 2026): only Success true proves the key written
scurl() { echo '{"Success": false, "Data": "", "Error": {"Code": 401, "Message": "Incorrect API key"}}'; }; : > "$T/dc"
ll_api_enable >/dev/null 2>&1 && fail_ "LazyLibrarian refusing the written key (JSON, Success false) is a failure"; pass
unset -f scurl

# ---- LazyLibrarian before its first start: its update check off (it held its
#      web page shut 5 minutes at each start with GitLab unreachable, 17 Dec 2026) ----
( mkdir -p "$T/llp/cfg/lazylibrarian" "$T/llp/bin"
  printf '#!/bin/sh\necho "$@" >> %s/chown\n' "$T/llp" > "$T/llp/bin/chown"; chmod +x "$T/llp/bin/chown"
  ENV_FILE=$T/llp/.env; printf 'CONFIG_ROOT=%s\nLAZYLIBRARIAN_UID=13044\n' "$T/llp/cfg" > "$ENV_FILE"
  sudo() { env PATH="$T/llp/bin:$PATH" "$@"; }
  f=$T/llp/cfg/lazylibrarian/config.ini
  lazylibrarian_provision
  [[ "$(cat "$f")" == $'[SEARCHSCAN]\nversioncheck_interval = 0' && "$(stat -c %a "$f")" == 600 ]] \
      && grep -qx "13044:mediacenter $f" "$T/llp/chown" || { echo "none yet: its update check off, its own, private: $(cat "$f"; cat "$T/llp/chown")"; exit 1; }
  printf '[GENERAL]\napi_enabled = 1\n' > "$f"; : > "$T/llp/chown"
  lazylibrarian_provision
  [[ "$(cat "$f")" == $'[GENERAL]\napi_enabled = 1' && ! -s "$T/llp/chown" ]] || { echo "one already there: untouched"; exit 1; }
  rm -f "$f"; printf 'CONFIG_ROOT=%s\n' "$T/llp/cfg" > "$ENV_FILE"
  lazylibrarian_provision
  [[ ! -e "$f" ]] || { echo "no UID yet (not provisioned): nothing made"; exit 1; } ) || fail_ "lazylibrarian_provision"; pass

# ---- LazyLibrarian's download client and folders: its own setting names,
#      written to config.ini while it is stopped, read back through its API.
#      wire wrote them with writeCFG under names it has not (HOST, USER,
#      TOR_DOWNLOADER…), threw the refusals away and said OK: it never had a
#      download client (found live, 29 Nov 2026) ----
cat > "$ini" <<'INI'
[API]
api_enabled = 1

[GENERAL]
imp_preflang = English
ebook_dir = /books
download_dir = /downloads

[LOGGING]
[POSTPROCESS]
ebook_dest_folder = /data/media/books
audiobook_dest_folder = $Author/$Title

[GEN_0]
host = https://libgen.li
INI
LLPW='p&w d#1=x'
STATE_DIR=$T/llstate; mkdir -p "$STATE_DIR"; repo_owned() { :; }
printf 'CONFIG_ROOT=%s\nQBITTORRENT_USER=qu\nQBITTORRENT_PASSWORD="%s"\nDELUGE_PASSWORD=dpw\nTRANSMISSION_USER=tu\nTRANSMISSION_PASSWORD=tpw\n' "$T/cfg" "$LLPW" > "$ENV_FILE"
sudo() { printf '%s\n' "$*" >> "$T/sudo-argv"; "$@"; }
svc_host() { echo gluetun; }; svc_cport() { case "$1" in qbittorrent) echo 8085 ;; deluge) echo 8112 ;; transmission) echo 9091 ;; esac; }
ll_api() { # LazyLibrarian's readCFG: what it took is what its file says; a switch reads '1' on, '' off (its ConfigBool.get_str, read live)
    [[ "$1" == readCFG ]] || return 0
    local v; v=$(ll_ini_get "${3#group=}" "${2#name=}")
    local d; d=$(ll_bool_default "$(tr 'A-Z' 'a-z' <<<"${2#name=}")")   # a switch: '1' on, '' off; left out, its default
    [[ -n "$d" ]] && { [[ -z "$v" ]] && v=$d; case "$v" in 1|True|true) v=1 ;; *) v="" ;; esac; }
    [[ -n "${LL_REFUSE:-}" && "${2#name=}" == "$LL_REFUSE" ]] && v="refused"
    echo "[$v]"
}
lla() { : > "$T/dc"; : > "$T/sudo-argv"; WIRE_FAILS=0; WIRE_CHANGES=0; ll_settings_apply "$1" >/dev/null 2>&1; echo "rc=$? dc=$(grep -cE '^DC (stop|start) lazylibrarian$' "$T/dc") fails=$WIRE_FAILS"; }
sect() { sed -n "/^\[$1\]$/,/^\[/p" "$ini" | grep -v '^\[' | grep -v '^$'; }
[[ "$(lla qbittorrent)" == "rc=0 dc=2 fails=0" ]] || fail_ "qBittorrent written, stopped and started once: $(lla qbittorrent)"; pass
[[ "$(sect TORRENT | tr '\n' '|')" == "tor_downloader_qbittorrent = 1|" ]] || fail_ "the client switched on by its own name (the others off: its default, left out): $(sect TORRENT)"; pass
[[ "$(sect QBITTORRENT | tr '\n' '|')" == "qbittorrent_host = gluetun|qbittorrent_port = 8085|qbittorrent_user = qu|qbittorrent_pass = $LLPW|qbittorrent_label = books|qbittorrent_dir = /data/torrent/books|" ]] \
    || fail_ "qBittorrent's settings, its password as it is: $(sect QBITTORRENT)"; pass
[[ "$(sect GENERAL | tr '\n' '|')" == "imp_preflang = English|ebook_dir = /data/media/books|download_dir = /data/torrent/books|audio_dir = /data/media/audiobooks|alternate_dir = /data/intake/books|" ]] \
    || fail_ "the library and download folders, set where they are or added to their section: $(sect GENERAL)"; pass
[[ "$(sect POSTPROCESS | tr '\n' '|')" == 'ebook_dest_folder = $Author/$Title|audiobook_dest_folder = $Author/$Title|' ]] \
    || fail_ "the per-book folder pattern an earlier wire set to the library: its default again: $(sect POSTPROCESS)"; pass
[[ "$(sect TELEMETRY | tr '\n' '|')" == "telemetry_enable = 0|telemetry_notice_ack = 1|" ]] \
    || fail_ "its telemetry off (on by default, seen live), its notice acknowledged: $(sect TELEMETRY)"; pass
[[ "$(sect SEARCHSCAN)" == "versioncheck_interval = 0" ]] || fail_ "its update check off (0: its 'disabled'), read back as the number it is: $(sect SEARCHSCAN)"; pass
[[ "$(sect GEN_0)" == "host = https://libgen.li" && "$(grep -c '^\[' "$ini")" == 9 ]] || fail_ "another section's 'host' untouched, each section once: $(cat "$ini")"; pass
! grep -qF "$LLPW" "$T/sudo-argv" || fail_ "the password reached a command line (sudo logs it)"; pass
[[ "$(lla qbittorrent)" == "rc=0 dc=0 fails=0" ]] || fail_ "nothing changed: not stopped again: $(lla qbittorrent)"; pass
# the settings it writes are named section.key (a key alone repeats: each notifier's dispname and url), never a value
sed -i '/^qbittorrent_label = books$/d; /^telemetry_enable = 0$/d' "$ini"
said=$( WIRE_DRY=1; ll_settings_apply qbittorrent 2>&1 || true )
[[ "$said" == *"2 setting(s) to write: qbittorrent.qbittorrent_label telemetry.telemetry_enable"* && "$said" != *books* ]] || fail_ "drift named section.key, no value: $said"; pass
lla qbittorrent >/dev/null
sed -i 's/^tor_downloader_qbittorrent = 1/tor_downloader_qbittorrent = True/' "$ini"
[[ "$(lla qbittorrent)" == "rc=0 dc=0 fails=0" ]] || fail_ "a switch it saved as True, or left out while off, is no change: $(lla qbittorrent)"; pass
[[ "$(lla deluge)" == "rc=0 dc=2 fails=0" ]] || fail_ "Deluge as the client: $(lla deluge)"; pass
[[ "$(sect TORRENT | tr '\n' '|')" == "tor_downloader_qbittorrent = 0|tor_downloader_deluge = 1|" && "$(sect DELUGE | grep -c '^deluge_user = .')" == 0 && "$(sect DELUGE | grep -c '^deluge_pass = dpw$')" == 1 ]] \
    || fail_ "Deluge on, the others off, no user (its web UI, as the arrs): $(sect TORRENT; sect DELUGE)"; pass
[[ "$(lla transmission)" == "rc=0 dc=2 fails=0" && "$(sect TRANSMISSION | sed -n 2p)" == "transmission_port = 9091" ]] || fail_ "Transmission as the client: $(sect TRANSMISSION)"; pass
[[ "$(LL_REFUSE=TOR_DOWNLOADER_DELUGE lla deluge)" == "rc=1 dc=2 fails=1" ]] || fail_ "a setting it did not take, read back, is a failure"; pass
[[ "$(WIRE_DRY=1 lla qbittorrent)" == "rc=1 dc=0 fails=0" ]] || fail_ "--verify: the drift said, nothing written, no stop"; pass
WIRE_DRY=0
# telemetry: off once, remembered; on again in its UI, left on and said
( ok() { echo "OK $*"; }; wfail() { echo "WFAIL $*"; }
  [[ "$(ll_telemetry_said)" == $'OK lazylibrarian: no telemetry\nOK lazylibrarian: no update checks (the stack owns updates)' && -n "$(state_get LL_TELEMETRY_OFF)" && -n "$(state_get LL_VERSIONCHECK_OFF)" ]] \
      || fail_ "off read back: remembered: $(ll_telemetry_said)"
  [[ "$(ll_settings qbittorrent | grep -cE 'telemetry|versioncheck')" == 0 ]] || fail_ "remembered: wire no longer writes them"
  sed -i 's/^telemetry_enable = 0/telemetry_enable = True/; s/^versioncheck_interval = 0/versioncheck_interval = 24/' "$ini"
  [[ "$(ll_telemetry_said)" == $'OK lazylibrarian: telemetry turned back on in its UI — untouched\nOK lazylibrarian: update checks (the stack owns updates) turned back on in its UI — untouched' ]] || fail_ "turned back on: said, left: $(ll_telemetry_said)"
  [[ -z "$(ll_settings qbittorrent | ll_settings_stale | grep telemetry)" ]] || fail_ "and not stale" ) || exit 1; pass
# a book source (Dec 2026): a fresh one has none on, so every search and import finds nothing
# (the test box: The Canterville Ghost found and filed only once OpenLibrary was on). OpenLibrary on
# once when none is, remembered; a source of yours (Hardcover, a Google key) never overridden;
# all of them off again in its UI: warned, left
( ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; wfail() { echo "WFAIL $*"; }; state_del LL_BOOKSOURCE_ON
  cp "$ini" "$T/ini.src"
  sed -i '/^ol_api\|^hc_api\|^gb_api/d' "$ini"
  grep -qx $'API\tol_api\t1' <(ll_settings qbittorrent) || { echo "none on: OpenLibrary turned on"; exit 1; }
  [[ "$(lla qbittorrent)" == rc=0*fails=0 && "$(sect API | grep ol_api)" == "ol_api = 1" ]] || { echo "written: $(sect API)"; exit 1; }
  [[ "$(ll_source_said)" == "OK lazylibrarian: a book source is on"* && -n "$(state_get LL_BOOKSOURCE_ON)" ]] || { echo "on: said, remembered: $(ll_source_said)"; exit 1; }
  sed -i 's/^ol_api = 1/ol_api = False/' "$ini"
  ! grep -q ol_api <(ll_settings qbittorrent) || { echo "remembered: turned off later, never back on"; exit 1; }
  [[ "$(ll_source_said)" == "WARN lazylibrarian: no book source is on"* ]] || { echo "off later: warned: $(ll_source_said)"; exit 1; }
  state_del LL_BOOKSOURCE_ON; sed -i '/^ol_api/d' "$ini"
  sed -i 's/^\[API\]$/[API]\nhc_api = True/' "$ini"
  ! grep -q ol_api <(ll_settings qbittorrent) || { echo "Hardcover on: OpenLibrary left off"; exit 1; }
  sed -i '/^hc_api/d; s/^\[API\]$/[API]\ngb_api = SOMEKEY/' "$ini"
  ! grep -q ol_api <(ll_settings qbittorrent) || { echo "a Google key: OpenLibrary left off"; exit 1; }
  sed -i '/^gb_api/d' "$ini"
  [[ "$(ll_source_said)" == "WFAIL lazylibrarian: its book source did not stay on"* ]] || { echo "written but not there: a failure: $(ll_source_said)"; exit 1; }
  cp "$T/ini.src" "$ini" ) > "$T/src-out" 2>&1 \
    || fail_ "LazyLibrarian's book source: OpenLibrary on once when none is, remembered, yours kept, warned when all are off — $(cat "$T/src-out")"; pass
state_del LL_BOOKSOURCE_ON
# remembered only if wire says it: without the call a source you turned off would come back at the next wire
grep -qE '^ +ll_source_said;?$' <(declare -f lazylibrarian_wire) || fail_ "lazylibrarian_wire says (and remembers) its book source"; pass
[[ "$(printf 'TELEMETRY\ttelemetry_enable\t0\n' | ( ll_ini_get() { :; }; ll_settings_stale ))" == $'TELEMETRY\ttelemetry_enable\t0' ]] \
    || fail_ "left out of config.ini, its telemetry is on (its default): stale"; pass
! grep -q 'll_api writeCFG' services/lazylibrarian/lazylibrarian.sh || fail_ "no writeCFG: it logs the value it is given (a password would land in its log)"; pass
! wire_is_blind lazylibrarian || fail_ "LazyLibrarian is read back: --verify checks it"; pass
wire_is_blind bazarr && wire_is_blind seerr || fail_ "Bazarr and Seerr write without reading back: their wire.tsv says blind"; pass
! grep -q '^WIRE_BLIND=' lib/wire.sh || fail_ "no WIRE_BLIND list: each service says so in its wire.tsv"; pass
( role_pick() { echo deluge; }; svc_enabled() { return 0; }; ll_key() { echo k; }; ll_settings_apply() { echo "APPLY $1"; }; ok() { :; }
  [[ "$(lazylibrarian_dl_login_resync qbittorrent)" == "" && "$(lazylibrarian_dl_login_resync deluge)" == "APPLY deluge" ]] ) \
    || fail_ "a changed login follows into LazyLibrarian for the client it uses only"; pass
# its drop folder (Dec 2026): a dry run makes nothing and says so; a real one makes it the media
# group's; a second writes nothing (a settled wire leaves its folders alone)
( svc_enabled() { return 0; }; wire_gate() { :; }; http_ready() { :; }; ll_key() { echo k; }; ll_login() { :; }
  role_pick() { echo qbittorrent; }; ll_settings_apply() { :; }; ll_telemetry_said() { :; }; info() { :; }; ok() { echo "OK $*"; }
  env_get() { [[ "$1" == DATA_ROOT ]] && echo "$T/llroot"; }
  getent() { [[ "$1 ${2:-}" == "group mediacenter" ]] && echo "mediacenter:x:$(id -g):"; }
  sudo() { printf '%s\n' "$*" >> "$T/ll-sudo"; "$@"; }
  WIRE_DRY=1 WIRE_CHANGES=0; out=$(lazylibrarian_wire 2>&1)
  [[ ! -e "$T/llroot/intake/books" && "$out" == *"make its drop folder $T/llroot/intake/books"* ]] || { echo "dry: $out"; exit 1; }
  WIRE_DRY=0; out=$(lazylibrarian_wire 2>&1)
  [[ "$(stat -c %a "$T/llroot/intake/books")" == 2775 && "$out" == *"its drop folder is $T/llroot/intake/books"* ]] || { echo "real: $out $(stat -c %a "$T/llroot/intake/books" 2>&1)"; exit 1; }
  : > "$T/ll-sudo"; lazylibrarian_wire >/dev/null 2>&1
  ! grep -q '^install ' "$T/ll-sudo" || { echo "second run wrote: $(cat "$T/ll-sudo")"; exit 1; } ) > "$T/ll-out" 2>&1 \
    || fail_ "LazyLibrarian's drop folder: drift when dry, made 2775 when real, untouched once there — $(cat "$T/ll-out")"; pass
grep -qx $'GENERAL\talternate_dir\t/data/intake/books' <(ll_settings qbittorrent) && ! grep -qi destination_copy <(ll_settings qbittorrent) \
    || fail_ "its import folder is the drop folder, and keep-originals is left alone (it would keep every download's source too)"; pass
# its notifications (Dec 2026): mediastack's two Apprise entries written into config.ini
# beside yours (a switch at its default, off, left out as it does), read back from the file (its
# API reads no list entry), current on a second run
cp "$ini" "$T/ini.keep"
( hub_enabled() { return 0; }; svc_addr() { echo apprise:8000; }
  printf '\n[APPRISE_0]\ndispname = My phone\nurl = ntfy://x\n' >> "$ini"
  [[ "$(lla qbittorrent)" == rc=0*fails=0 ]] || { echo "written: $(lla qbittorrent)"; exit 1; }
  [[ "$(sect APPRISE_0 | tr '\n' '|')" == "dispname = My phone|url = ntfy://x|" ]] || { echo "yours: $(sect APPRISE_0)"; exit 1; }
  [[ "$(sect APPRISE_1 | tr '\n' '|')" == "dispname = mediastack-ops|url = apprise://apprise:8000/mediastack?tags=ops|snatch = 1|" ]] || { echo "ops: $(sect APPRISE_1)"; exit 1; }
  [[ "$(sect APPRISE_2 | tr '\n' '|')" == "dispname = mediastack-users|url = apprise://apprise:8000/mediastack?tags=users|download = 1|" ]] || { echo "users: $(sect APPRISE_2)"; exit 1; }
  [[ -z "$(ll_settings qbittorrent | ll_settings_stale | grep APPRISE)" ]] || { echo "stale after: $(ll_settings qbittorrent | ll_settings_stale)"; exit 1; }
  # gone from the file after its start (an entry it could not load, saved without): the read-back says so
  DC() { echo "DC $*" >> "$T/dc"; [[ "$*" != "start lazylibrarian" ]] || sed -i '/^url = apprise:.*tags=users$/d' "$ini"; }
  sed -i '/^url = apprise:.*tags=users$/d' "$ini"
  out=$(lla qbittorrent); [[ "$out" == "rc=1 dc=2 fails=1" ]] || { echo "dropped at its start: $out"; exit 1; } ) > "$T/ll-out" 2>&1 \
    || fail_ "LazyLibrarian's hub entries: written beside yours, read back from config.ini, current after — $(cat "$T/ll-out")"; pass
cp "$T/ini.keep" "$ini"
unset -f ll_api svc_host svc_cport

# ---- the summary names every failure by its step, once ----
# a message that already starts with its step is not named again (seen live:
# "jellyfin: jellyfin: …", "wizarr: wizarr: …")
WIRE_FAILS=0; WIRE_FAIL_LIST=()
WIRE_STEP=seerr; wfail $'library sync failed [HTTP 400]\n     a second line' >/dev/null
WIRE_STEP=kavita; wfail "kavita refused" >/dev/null
WIRE_STEP=jellyfin; wfail "jellyfin: its tuner did not hold" >/dev/null; wfail "jellyfin's guide refused" >/dev/null
wfail "jellyfinish is another word" >/dev/null; WIRE_STEP=""
[[ "$(wire_fail_summary)" == $'  - seerr: library sync failed [HTTP 400]\n  - kavita refused\n  - jellyfin: its tuner did not hold\n  - jellyfin\'s guide refused\n  - jellyfin: jellyfinish is another word' ]] \
    || fail_ "one line per failure, its step first and once: $(wire_fail_summary)"; pass

# ---- what wire wrote to .env reaches the containers that read it at start;
# a failed recreate says compose's reason ----
: > "$T/dc"
compose_pending() { printf 'traefik\nauthentik-worker\n'; }
wire_apply_settings "traefik" >/dev/null
[[ "$(grep -E '^DC up' "$T/dc")" == "DC up -d authentik-worker" ]] || fail_ "only what became pending during wire is recreated: $(cat "$T/dc")"; pass
: > "$T/dc"; compose_pending() { echo traefik; }
wire_apply_settings "traefik" >/dev/null
! grep -q '^DC up' "$T/dc" || fail_ "nothing new pending: nothing recreated"; pass
compose_pending() { printf 'authentik-worker\n'; }; WIRE_FAILS=0; WIRE_FAIL_LIST=()
( DC() { echo "Error response from daemon: container mediastack-authentik-ldap is restarting" >&2; return 1; }
  wire_apply_settings "" >/dev/null 2>&1; printf '%s\n' "${WIRE_FAIL_LIST[@]}" ) > "$T/out"
grep -q 'recreating authentik-worker failed — compose: Error response from daemon: container mediastack-authentik-ldap is restarting — apply with' "$T/out" \
    || fail_ "a failed recreate says compose's own reason: $(cat "$T/out")"; pass
# only a changed definition is wire's to apply: a stopped or new service is not (found live:
# "authentik-ldap (stopped)" went to compose as a name)
: > "$T/dc"; compose_pending() { printf 'authentik-ldap (stopped)\nauthentik-worker\nkavita (new)\n'; }
wire_apply_settings "" >/dev/null
[[ "$(grep -E '^DC up' "$T/dc")" == "DC up -d authentik-worker" ]] || fail_ "only the bare names are recreated: $(cat "$T/dc")"; pass

# ensure_resource prints its success text after it already existed AND after it wrote it:
# that text must be true both ways (found live Nov 2026: "enable forms login", then "already set")
bad=$(grep -rn -A2 'ensure_resource "' lib services | grep -iE '^[^:]+-[0-9]+-.*"[^"]*already[^"]*"' || true)
[[ -z "$bad" ]] || fail_ "an ensure_resource success text says 'already' — it is also printed after a write: $bad"; pass

# a call that times out is unanswered, not refused: a write may still have been made (found live Nov 2026)
tmo() { ( scurl() { echo "curl: (28) Operation timed out after 20002 milliseconds"; return 28; }; api "$1" http://x k ) 2>&1; }
[[ "$(tmo PUT)" == "no answer within 20s — the change may still have been made: wire reads it back at the end" ]] \
    || fail_ "a write that timed out: unanswered, maybe made ($(tmo PUT))"; pass
[[ "$(tmo GET)" == "no answer within 20s" ]] || fail_ "a read that timed out: unanswered ($(tmo GET))"; pass
[[ "$( ( scurl() { echo "curl: (7) Failed to connect"; return 7; }; api GET http://x k ) 2>&1)" == *"Failed to connect"* ]] \
    || fail_ "any other failure: curl's own words"; pass

# ---- an arr's key in Prowlarr and Seerr follows the arr (found live Nov 2026:
#      a key regenerated in Sonarr left both refused, wire --verify clean) ----
APPS='[{"id":7,"name":"sonarr (mediastack)","fields":[{"name":"baseUrl","value":"http://gluetun:8989"},{"name":"apiKey","value":"********"}]}]'
pk() { # pk DRY TEST-ANSWER -> the calls made, then "fails=N"
    ( WIRE_DRY=$1 WIRE_FAILS=0 WIRE_CHANGES=0 ANSWER=$2; rm -f "$T/c"
      api() { echo "$1 ${2##*/v1/} ${4:-}" >> "$T/c"
          case "$1 $2" in
              "GET "*/applications) echo "$APPS" ;;
              "POST "*/applications/test) [[ "$ANSWER" == ok ]] && return 0; echo "$ANSWER"; return 1 ;;
              "PUT "*) echo '{}' ;;
          esac; }
      prowlarr_app_key sonarr "sonarr (mediastack)" http://p/api/v1 pkey NEWKEY >/dev/null 2>&1
      grep -v '^GET' "$T/c" | cut -d' ' -f1,2 | paste -sd' ' -; grep '^PUT' "$T/c" | cut -d' ' -f3- ; echo "fails=$WIRE_FAILS" )
}
refused='[{"propertyName":"ApiKey","errorMessage":"API Key is invalid"}]'
r=$(pk 0 "$refused")
[[ "$(sed -n 1p <<<"$r")" == "POST applications/test PUT applications/7" ]] || fail_ "refused as the key: tested, then put back: $r"; pass
jq -e '.fields[] | select(.name=="apiKey") | .value == "NEWKEY"' <<<"$(sed -n 2p <<<"$r")" >/dev/null \
    && jq -e '.fields[] | select(.name=="baseUrl") | .value == "http://gluetun:8989"' <<<"$(sed -n 2p <<<"$r")" >/dev/null \
    || fail_ "the PUT carries the arr's current key, the rest of the entry as it was: $(sed -n 2p <<<"$r")"; pass
[[ "$(pk 1 "$refused")" == $'POST applications/test\nfails=0' ]] || fail_ "--verify: tested and reported, nothing written: $(pk 1 "$refused")"; pass
[[ "$(pk 0 ok)" == $'POST applications/test\nfails=0' ]] || fail_ "the key works: nothing written: $(pk 0 ok)"; pass
[[ "$(pk 0 '[{"propertyName":"BaseUrl","errorMessage":"cannot connect"}]')" == $'POST applications/test\nfails=1' ]] \
    || fail_ "refused for another reason: a failure, the key left alone"; pass
sk() { # sk DRY HELD -> the calls made, SEERR_ENTRY's key, fails=N
    ( WIRE_DRY=$1 WIRE_FAILS=0 WIRE_CHANGES=0; rm -f "$T/c"
      arr_key() { echo NEWKEY; }
      seerr_api() { echo "$1 $2 ${4:-}" >> "$T/c"; echo '{}'; }; seerr_code() { echo 200; }
      SEERR_ENTRY=$(jq -cn --arg k "$2" '{id:3,name:"sonarr",hostname:"gluetun",apiKey:$k}')
      seerr_entry_key sonarr sonarr jar >/dev/null 2>&1
      { cut -d' ' -f1,2 "$T/c" 2>/dev/null || true; } | paste -sd' ' -; jq -r '.apiKey' <<<"$SEERR_ENTRY"; echo "fails=$WIRE_FAILS"
      cp "$T/c" "$T/sk" 2>/dev/null || rm -f "$T/sk" )
}
[[ "$(sk 0 OLDKEY)" == $'POST /settings/sonarr/test PUT /settings/sonarr/3\nNEWKEY\nfails=0' ]] || fail_ "seerr holds an old key: tested, then updated: $(sk 0 OLDKEY)"; pass
# Seerr refuses the id in a body (read-only in its API spec; found live Nov 2026): it goes in the path only
sk 0 OLDKEY >/dev/null
! cut -d' ' -f3- "$T/sk" | jq -e 'has("id")' >/dev/null 2>&1 && [[ "$(sed -n 2p "$T/sk" | cut -d' ' -f2)" == /settings/sonarr/3 ]] \
    || fail_ "no id in the test's or the PUT's body, the PUT's path names it: $(cat "$T/sk")"; pass
grep -q "'.hostname = \$h | .port = \$p | del(.id)'" services/seerr/seerr.sh || fail_ "the address re-point's PUT leaves the id out of its body too"; pass
[[ "$(sk 1 OLDKEY)" == $'\nOLDKEY\nfails=0' ]] || fail_ "a dry run: reported, nothing written: $(sk 1 OLDKEY)"; pass
[[ "$(sk 0 NEWKEY)" == $'\nNEWKEY\nfails=0' ]] || fail_ "seerr holds the current key: nothing written: $(sk 0 NEWKEY)"; pass

# ---- Seerr's own key in .env follows Seerr (found live Nov 2026: regenerated in
#      Seerr, .env kept the dead key, wire and doctor both silent) ----
ks() { # ks DRY STORED -> SEERR_API_KEY after, fails=N
    ( WIRE_DRY=$1 WIRE_FAILS=0 WIRE_CHANGES=0; echo "$2" > "$T/ek"
      seerr_api() { [[ "$1 $2" == "GET /settings/main" ]] && echo '{"apiKey":"SEERRNEW"}'; }; seerr_code() { echo 200; }
      env_get() { cat "$T/ek"; }; env_set() { echo "$2" > "$T/ek"; }
      seerr_key_store jar >/dev/null 2>&1; echo "$(cat "$T/ek") fails=$WIRE_FAILS" )
}
[[ "$(ks 0 SEERROLD)" == "SEERRNEW fails=0" ]] || fail_ "a key regenerated in Seerr: stored: $(ks 0 SEERROLD)"; pass
[[ "$(ks 1 SEERROLD)" == "SEERROLD fails=0" ]] || fail_ "a dry run: reported, .env untouched: $(ks 1 SEERROLD)"; pass
[[ "$(ks 0 SEERRNEW)" == "SEERRNEW fails=0" ]] || fail_ "already Seerr's: nothing to do: $(ks 0 SEERRNEW)"; pass
( SEERR_INIT=true SEERR_JAR=/tmp/jar; ok() { :; }; seerr_brand_apply() { :; }; signin_is() { return 1; }
  seerr_key_store() { echo KEYSTORE; }; seerr_versioncheck_off() { echo VCOFF; }; seerr_locallogin_off() { echo LLOFF; }   # their own tests: test-phone-home.sh
  [[ "$(seerr_wire_done)" == $'KEYSTORE\nVCOFF\nLLOFF' ]] ) \
    || fail_ "an initialised Seerr has its key checked on every wire, not only at its first"; pass

# ---- an arr's key in Cleanuparr follows the arr (found live Nov 2026: a new
#      Sonarr key, Cleanuparr's test 400, wire and --verify silent) ----
ck() { # ck DRY STORED-TEST CURRENT-TEST -> the calls made (method + path), then the PUT body, then fails=N
    ( WIRE_DRY=$1 WIRE_FAILS=0 WIRE_CHANGES=0 ST=$2 CT=$3; rm -f "$T/c"
      cup_code() { echo 400; }
      cup_api() { echo "$1 $2 ${4:-}" >> "$T/c"
          case "$1 $2" in
              "GET /configuration/sonarr") echo '{"instances":[{"id":"g-1","name":"sonarr","url":"http://gluetun:8989","version":4,"enabled":true,"apiKey":"••••••••"}]}' ;;
              "POST /configuration/sonarr/instances/test")
                  if [[ "${4:-}" == *instanceId* ]]; then [[ "$ST" == ok ]]; else [[ "$CT" == ok ]]; fi ;;
              "PUT "*) echo '{}' ;;
          esac; }
      cup_instance_key sonarr sonarr NEWKEY "X-Api-Key: k" >/dev/null 2>&1
      grep -v '^GET' "$T/c" | cut -d' ' -f1,2 | paste -sd' ' -; grep '^PUT' "$T/c" | cut -d' ' -f3- ; echo "fails=$WIRE_FAILS" )
}
r=$(ck 0 bad ok)
[[ "$(sed -n 1p <<<"$r")" == "POST /configuration/sonarr/instances/test POST /configuration/sonarr/instances/test PUT /configuration/sonarr/instances/g-1" ]] \
    || fail_ "the stored key fails, the current passes: replaced: $r"; pass
jq -e '.apiKey == "NEWKEY" and .url == "http://gluetun:8989" and .name == "sonarr"' <<<"$(sed -n 2p <<<"$r")" >/dev/null \
    || fail_ "the PUT carries the current key, the rest of the instance as it was: $(sed -n 2p <<<"$r")"; pass
grep -q '"apiKey":"NEWKEY"' "$T/c" && ! grep '/instances/test' "$T/c" | sed -n 1p | grep NEWKEY >/dev/null \
    || fail_ "the first test sends the masked value (Cleanuparr's stored key), not the current one"; pass
[[ "$(ck 1 bad ok)" == $'POST /configuration/sonarr/instances/test POST /configuration/sonarr/instances/test\nfails=0' ]] || fail_ "--verify: both tests, nothing written: $(ck 1 bad ok)"; pass
[[ "$(ck 0 ok ok)" == $'POST /configuration/sonarr/instances/test\nfails=0' ]] || fail_ "the stored key passes: one test, nothing written: $(ck 0 ok ok)"; pass
[[ "$(ck 0 bad bad)" == $'POST /configuration/sonarr/instances/test POST /configuration/sonarr/instances/test\nfails=1' ]] \
    || fail_ "the current key fails too (the arr unreachable): a failure, the key left alone: $(ck 0 bad bad)"; pass

# ---- --verify checks Cleanuparr instead of stopping quietly (found live Nov
#      2026: its stale copy of Sonarr's key, and "no drift") ----
cv() { # cv STORED-KEY-STATE(ok|refused|none) -> the writes a dry run sent, then its would: lines
    ( WIRE_DRY=1 WIRE_FAILS=0 WIRE_CHANGES=0 KS=$1; rm -f "$T/c"
      svc_enabled() { [[ " cleanuparr sonarr apprise " == *" $1 "* ]]; }; wire_gate() { :; }; http_ready() { :; }; hr() { :; }
      wire_arrs_ready() { :; }; arr_instances() { echo sonarr; }; arr_known() { :; }; arr_key() { echo K; }; arr_meta() { echo 4; }
      svc_label() { echo sonarr; }; hub_configured() { :; }; cup_code() { echo 200; }
      sudo() { return 1; }; state_get() { :; }   # the malware blocker's lists not there yet, nothing set up
      role_pick() { echo qbittorrent; }; role_pick_set() { ROLE_PICKED=qbittorrent; }; role_env_missing() { :; }
      role_entry() { echo '{"name":"qBittorrent","typeName":"qBittorrent","host":"http://gluetun:8080"}'; }
      env_get() { case "$1" in ARR_USER) echo admin ;; ARR_PASSWORD) echo pw ;; CLEANUPARR_API_KEY) [[ "$KS" == none ]] || echo CK ;; esac; }
      cup_api() { echo "$1 $2" >> "$T/c"
          case "$1 $2" in
              "GET /auth/status") echo '{"setupCompleted":true}' ;;
              "GET /account/api-key") [[ "$KS" == ok ]] ;;
              "GET /configuration/download_client") echo '{"clients":[]}' ;;
              "GET /configuration/sonarr") echo '{"instances":[]}' ;;
              "GET /configuration/queue_cleaner") echo '{"enabled":false}' ;;
              "GET /configuration/malware_blocker") echo '{"enabled":false}' ;;
              "GET /configuration/notification_providers") echo '{"providers":[]}' ;;
              *) echo '{}' ;;
          esac; }
      as_run wire_run cleanuparr; out=$OUT   # its setup, its connects, then its done hook (lib/wire.sh)
      { grep -vE '^GET' "$T/c" 2>/dev/null || true; } | paste -sd' ' -; grep -o 'would: cleanuparr: [A-Za-z ]*' <<<"$out" | paste -sd'|' - )
}
r=$(cv ok)
[[ "$(sed -n 1p <<<"$r")" == "" ]] || fail_ "a dry run writes nothing (no sign-in, no create, no switch): $(sed -n 1p <<<"$r")"; pass
[[ "$(sed -n 2p <<<"$r")" == "would: cleanuparr: connect qBittorrent |would: cleanuparr: connect sonarr|would: cleanuparr: notify the hub |would: cleanuparr: switch its queue cleaner on |would: cleanuparr: its list of the files audio downloads keep |would: cleanuparr: its list of the files books downloads keep |would: cleanuparr: its list of the files video downloads keep |would: cleanuparr: switch its malware blocker on " ]] \
    || fail_ "--verify reads on with the stored key and reports each missing piece: $(sed -n 2p <<<"$r")"; pass
[[ "$(cv refused)" == $'\nwould: cleanuparr: sign in and store its API key ' ]] || fail_ "the stored key refused: drift, not a quiet stop: $(cv refused)"; pass
[[ "$(cv none)" == $'\nwould: cleanuparr: sign in and store its API key ' ]] || fail_ "no stored key: drift, not a quiet stop: $(cv none)"; pass

# ---- Bazarr's first start: wire waits (bounded) for its key (found live Nov
#      2026: `enable bazarr` failed — config.yaml had no key yet) ----
bw() { # bw DRY KEY-AFTER-N-LOOKS -> "fails=N looks=N"
    ( WIRE_DRY=$1 WIRE_FAILS=0 AFTER=$2; echo 0 > "$T/looks"
      svc_enabled() { [[ "$1" == bazarr ]]; }; wire_gate() { :; }; hr() { :; }; sleep() { :; }
      bazarr_key() { n=$(( $(cat "$T/looks") + 1 )); echo "$n" > "$T/looks"; (( n > AFTER )) && echo BK; return 0; }
      arr_url() { echo http://b; }; scurl() { echo 200; }; bazarr_analytics_off() { :; }; bazarr_login() { :; }; bazarr_allowed_hosts() { :; }   # past the key: the rest is not this check's
      bazarr_wire >/dev/null 2>&1; echo "fails=$WIRE_FAILS looks=$(cat "$T/looks")" )
}
[[ "$(bw 0 3)" == "fails=0 looks=4" ]] || fail_ "no key yet: wire waits for it, then goes on: $(bw 0 3)"; pass
[[ "$(bw 0 9999)" == "fails=1 looks=$(( BAZARR_KEY_WAIT / 3 + 2 ))" ]] || fail_ "never written: bounded, then a failure: $(bw 0 9999)"; pass
[[ "$(bw 1 9999)" == "fails=1 looks=1" ]] || fail_ "a dry run never waits: $(bw 1 9999)"; pass

# ---- Bazarr's own login follows gate_trusted (docs/design-logins.md, step 6) ----
bl() { # bl TRUSTED(0|1) TYPE USER DRY NOTAKE [force] -> "fails=N posts=N type=T user=U" (each post's fields in $T/bl-posts)
    ( WIRE_DRY=$4 WIRE_FAILS=0 TR=$1 NOTAKE=$5; rm -f "$T/bl-posts"
      printf '{"auth":{"type":%s,"username":"%s","password":"HASH","apikey":"BK"}}' "$2" "$3" > "$T/bl"
      bazarr_key() { echo BK; }; arr_url() { echo http://b; }; gate_trusted() { (( TR )); }
      env_get() { case "$1" in ARR_USER) echo "${BU-admin}" ;; ARR_PASSWORD) echo "${BP-secretpass12}" ;; esac; }
      scurl() { [[ " $* " == *" X-API-KEY: BK "* ]] || { echo 401; return 0; }
          if [[ " $* " == *" -X POST "* ]]; then
              local a f=() t="" un=""; for a in "$@"; do [[ "$a" == settings-* ]] && f+=("$a"); done
              printf '%s\n' "${f[*]}" >> "$T/bl-posts"
              for a in "${f[@]}"; do case "$a" in settings-auth-type=*) t=${a#*=} ;; settings-auth-username=*) un=${a#*=} ;; esac; done
              if (( ! NOTAKE )); then
                  [[ "$t" == null ]] && t=null || t="\"$t\""
                  jq -c --argjson t "$t" --arg u "$un" '.auth.type = $t | if $u != "" then .auth.username = $u else . end' "$T/bl" > "$T/bl.n" && mv "$T/bl.n" "$T/bl"
              fi
              printf '{}\n200'
          else [[ -z "${UNREAD:-}" ]] || { echo 'curl: (7) refused'; return 7; }; cat "$T/bl"; fi; }
      bazarr_login "${6:-}" > "$T/bl-out" 2>&1
      echo "fails=$WIRE_FAILS posts=$( [[ -f "$T/bl-posts" ]] && wc -l < "$T/bl-posts" || echo 0) type=$(jq -r '.auth.type' "$T/bl") user=$(jq -r '.auth.username' "$T/bl")" )
}
[[ "$(bl 1 '"form"' admin 0 0)" == "fails=0 posts=1 type=null user=admin" && "$(cat "$T/bl-posts")" == "settings-auth-type=null" ]] \
    && grep -q 'OK bazarr: no login of its own — the portal guards it\|no login of its own' "$T/bl-out" \
    || fail_ "trusted, a form login: dropped (type None), read back: $(bl 1 '"form"' admin 0 0) $(cat "$T/bl-posts")"; pass
[[ "$(bl 1 null admin 0 0)" == "fails=0 posts=0 type=null user=admin" ]] || fail_ "trusted, none already: nothing written: $(bl 1 null admin 0 0)"; pass
[[ "$(bl 0 null '' 0 0)" == "fails=0 posts=1 type=form user=admin" && "$(cat "$T/bl-posts")" == "settings-auth-type=form settings-auth-username=admin settings-auth-password=secretpass12" ]] \
    || fail_ "not trusted (the portal gone), none: the arr login put back, read back: $(bl 0 null '' 0 0) $(cat "$T/bl-posts")"; pass
[[ "$(bl 0 '"form"' admin 0 0)" == "fails=0 posts=0 type=form user=admin" ]] || fail_ "not trusted, the arr login there: nothing written: $(bl 0 '"form"' admin 0 0)"; pass
[[ "$(bl 0 '"form"' admin 0 0 force)" == "fails=0 posts=1 type=form user=admin" ]] || fail_ "set-credentials (force): the stored password pushed though the name matches: $(bl 0 '"form"' admin 0 0 force)"; pass
[[ "$(bl 0 '"form"' olduser 0 0)" == "fails=0 posts=1 type=form user=admin" ]] || fail_ "not trusted, another name: the arr login written: $(bl 0 '"form"' olduser 0 0)"; pass
[[ "$(BU='' bl 0 null '' 0 0)" == "fails=0 posts=0 type=null user=" ]] && grep -q "the shared arr login is not set yet" "$T/bl-out" \
    || fail_ "not trusted, no arr login yet: said so, nothing written: $(cat "$T/bl-out")"; pass
[[ "$(bl 1 '"form"' admin 1 0)" == "fails=0 posts=0 type=form user=admin" ]] && grep -q "would: bazarr: drop its own login" "$T/bl-out" \
    || fail_ "a dry run: says what it would do, writes nothing: $(cat "$T/bl-out")"; pass
[[ "$(bl 1 '"form"' admin 0 1)" == "fails=1 posts=1 type=form user=admin" ]] && grep -q "reads back otherwise" "$T/bl-out" \
    || fail_ "accepted but not taken: a failure, never assumed: $(cat "$T/bl-out")"; pass
[[ "$(UNREAD=1 bl 1 '"form"' admin 0 0)" == "fails=1 posts=0 type=form user=admin" ]] && grep -q "could not read its settings" "$T/bl-out" \
    || fail_ "its settings unreadable: a failure, nothing written: $(cat "$T/bl-out")"; pass
awk '/^bazarr_wire\(\)/,/^}/' services/bazarr/bazarr.sh | grep '^    bazarr_login$' >/dev/null && ! grep -q 'settings-auth-' <(awk '/^bazarr_wire\(\)/,/^}/' services/bazarr/bazarr.sh) \
    || fail_ "wire bazarr: its login is bazarr_login's, and the pairing form carries none"; pass
declare -f bazarr_arr_login_follow | grep 'bazarr_login force' >/dev/null || fail_ "set-credentials arr: Bazarr takes the new login too"; pass

# ---- Bazarr's host names (1.6: general.allowed_hosts) follow gate_trusted ----
# empty, it answers any Host (DNS rebinding, its health list says); behind the portal its port is the host's own,
# so the names it is reached by are known — with its port open to the network they are yours, never guessed
bh() { # bh TRUSTED(0|1) HOSTS-JSON DRY NOTAKE -> "fails=N posts=N hosts=a,b"
    ( WIRE_DRY=$3 WIRE_FAILS=0 TR=$1 NOTAKE=$4; rm -f "$T/bh-posts"
      printf '{"general":{"allowed_hosts":%s,"ip":"*"}}' "$2" > "$T/bh"
      bazarr_key() { echo BK; }; arr_url() { echo http://b; }; gate_trusted() { (( TR )); }; svc_subdomain() { echo bazarr; }
      env_get() { [[ "$1" == STACK_DOMAIN ]] && echo media.example.com; return 0; }
      scurl() { [[ " $* " == *" X-API-KEY: BK "* ]] || { echo 401; return 0; }
          if [[ " $* " == *" -X POST "* ]]; then
              local a v=(); for a in "$@"; do [[ "$a" == settings-general-allowed_hosts=* ]] && v+=("${a#*=}"); done
              printf '%s\n' "${v[*]}" >> "$T/bh-posts"
              (( NOTAKE )) || { jq -c --args '.general.allowed_hosts = ([$ARGS.positional[] | select(. != "")])' "${v[@]}" < "$T/bh" > "$T/bh.n" && mv "$T/bh.n" "$T/bh"; }
              printf '{}\n200'
          else cat "$T/bh"; fi; }
      bazarr_allowed_hosts > "$T/bh-out" 2>&1
      echo "fails=$WIRE_FAILS posts=$( [[ -f "$T/bh-posts" ]] && wc -l < "$T/bh-posts" || echo 0) hosts=$(jq -r '.general.allowed_hosts | join(",")' "$T/bh")" )
}
[[ "$(bh 1 '[]' 0 0)" == "fails=0 posts=1 hosts=bazarr.media.example.com,127.0.0.1,localhost" ]] && grep -q "OK bazarr: answers only the names it is reached by" "$T/bh-out" \
    || fail_ "trusted, none set: its HTTPS name and loopback, read back: $(bh 1 '[]' 0 0) $(cat "$T/bh-out")"; pass
[[ "$(bh 1 '["localhost","bazarr.media.example.com","127.0.0.1"]' 0 0)" == "fails=0 posts=0 hosts=localhost,bazarr.media.example.com,127.0.0.1" ]] || fail_ "trusted, set already (any order): nothing written"; pass
[[ "$(bh 1 '["Bazarr.LAN."]' 0 0)" == "fails=0 posts=1 hosts=bazarr.lan,bazarr.media.example.com,127.0.0.1,localhost" ]] || fail_ "trusted, a name of yours: kept, the stack's added: $(bh 1 '["Bazarr.LAN."]' 0 0)"; pass
[[ "$(bh 0 '["bazarr.media.example.com","127.0.0.1","localhost"]' 0 0)" == "fails=0 posts=1 hosts=" && "$(cat "$T/bh-posts")" == "" ]] && grep -q "answers any host name again" "$T/bh-out" \
    || fail_ "not trusted (the portal gone, its port open), the stack's names: taken off, read back: $(bh 0 '["bazarr.media.example.com","127.0.0.1","localhost"]' 0 0) $(cat "$T/bh-out")"; pass
[[ "$(bh 0 '[]' 0 0)" == "fails=0 posts=0 hosts=" ]] && grep -q "its port is open to your network, where the names it is reached by are yours" "$T/bh-out" \
    || fail_ "not trusted, none set: nothing guessed, said why: $(cat "$T/bh-out")"; pass
[[ "$(bh 0 '["bazarr.lan","127.0.0.1","localhost","bazarr.media.example.com"]' 0 0)" == "fails=0 posts=1 hosts=bazarr.lan" ]] || fail_ "not trusted, a name of yours among the stack's: yours kept: $(bh 0 '["bazarr.lan","127.0.0.1","localhost","bazarr.media.example.com"]' 0 0)"; pass
[[ "$(bh 0 '["bazarr.lan"]' 0 0)" == "fails=0 posts=0 hosts=bazarr.lan" ]] || fail_ "not trusted, yours alone: untouched"; pass
[[ "$(bh 1 '[]' 1 0)" == "fails=0 posts=0 hosts=" ]] && grep -q "would: bazarr: answer only the names it is reached by" "$T/bh-out" || fail_ "a dry run: says, writes nothing: $(cat "$T/bh-out")"; pass
[[ "$(bh 1 '[]' 0 1)" == "fails=1 posts=1 hosts=" ]] && grep -q "reads back otherwise" "$T/bh-out" || fail_ "accepted but not taken: a failure: $(cat "$T/bh-out")"; pass
awk '/^bazarr_wire\(\)/,/^}/' services/bazarr/bazarr.sh | grep -A1 '^    bazarr_login$' | grep '^    bazarr_allowed_hosts$' >/dev/null && grep -q 'bazarr_allowed_hosts' <(declare -f bazarr_gate_login) \
    || fail_ "wire sets its host names after its login; the portal's going takes the stack's off"; pass
# set-credentials arr: every running app with <svc>_arr_login_follow follows, found by its name, with the old login
( arr_instances() { :; }; svc_enabled() { return 1; }; env_set() { :; }; env_get() { echo "old-$1"; }; info() { :; }; ok() { :; }
  svc_enabled_managed() { printf '%s\n' bazarr cleanuparr lazylibrarian sonarr; }
  svc_cname() { echo "c-$1"; }; c_state() { [[ "$1" == c-lazylibrarian ]] && echo exited || echo running; }
  bazarr_arr_login_follow() { echo "bazarr $*" >> "$T/alf"; }; cleanuparr_arr_login_follow() { echo "cleanuparr $*" >> "$T/alf"; }
  lazylibrarian_arr_login_follow() { echo lazylibrarian >> "$T/alf"; }
  : > "$T/alf"; sc_rotate_arr newu newp
  [[ "$(paste -sd, "$T/alf")" == "bazarr old-ARR_USER old-ARR_PASSWORD,cleanuparr old-ARR_USER old-ARR_PASSWORD" ]] ) \
    || fail_ "set-credentials arr: each running follower, with the old login; a stopped one is skipped: $(paste -sd, "$T/alf")"; pass

# ---- the download clients' transfer interface: tun0 behind the VPN, none outside it (there is no tun0 there) ----
qi() { # qi INVPN(0|1) IFACE DRY NOTAKE -> "fails=N posts=N iface=I"
    ( WIRE_DRY=$3 WIRE_FAILS=0 IN=$1 NOTAKE=$4 QB_COOKIE=jar; rm -f "$T/qi-posts"; printf '{"current_network_interface":"%s"}' "$2" > "$T/qi"
      svc_in_vpn() { (( IN )); }
      qb_api() { case "$1" in
          /app/preferences) cat "$T/qi" ;;
          /app/setPreferences) echo "${2#json=}" >> "$T/qi-posts"
              (( NOTAKE )) || { jq -c --argjson w "${2#json=}" '. + $w' "$T/qi" > "$T/qi.n" && mv "$T/qi.n" "$T/qi"; } ;;
          esac; }
      qb_bind_tun0 > "$T/qi-out" 2>&1
      echo "fails=$WIRE_FAILS posts=$( [[ -f "$T/qi-posts" ]] && wc -l < "$T/qi-posts" || echo 0) iface=$(jq -r '.current_network_interface' "$T/qi")" )
}
[[ "$(qi 1 "" 0 0)" == "fails=0 posts=1 iface=tun0" ]] || fail_ "qBittorrent behind the VPN: bound to tun0: $(qi 1 "" 0 0)"; pass
[[ "$(qi 1 tun0 0 0)" == "fails=0 posts=0 iface=tun0" ]] || fail_ "qBittorrent behind the VPN, bound already: nothing written"; pass
[[ "$(qi 0 tun0 0 0)" == "fails=0 posts=1 iface=" ]] && grep -q 'transfers on any interface (outside the VPN)' "$T/qi-out" \
    || fail_ "qBittorrent outside the VPN, bound to tun0 (where there is none): the bind taken off, read back: $(qi 0 tun0 0 0) $(cat "$T/qi-out")"; pass
[[ "$(qi 0 "" 0 0)" == "fails=0 posts=0 iface=" ]] || fail_ "qBittorrent outside the VPN, unbound: nothing written (never bound to tun0 there): $(qi 0 "" 0 0)"; pass
[[ "$(qi 0 eth1 0 0)" == "fails=0 posts=0 iface=eth1" ]] || fail_ "qBittorrent outside the VPN, an interface of yours: left as set: $(qi 0 eth1 0 0)"; pass
[[ "$(qi 0 tun0 1 0)" == "fails=0 posts=0 iface=tun0" ]] && grep -q 'would: unbind' "$T/qi-out" || fail_ "a dry run outside the VPN: says it, writes nothing: $(cat "$T/qi-out")"; pass
[[ "$(qi 0 tun0 0 1)" == "fails=1 posts=1 iface=tun0" ]] && grep -q 'transfers nothing outside the VPN' "$T/qi-out" \
    || fail_ "outside the VPN, the unbind not taken: a failure saying what it costs: $(cat "$T/qi-out")"; pass
di() { # di INVPN(0|1) IFACE -> "fails=N sets=S" — deluge_wire, its RPC stood in for
    ( WIRE_DRY=0 WIRE_FAILS=0 IN=$1; rm -f "$T/di-sets"
      svc_in_vpn() { (( IN )); }; env_get() { echo pw; }; deluge_login() { return 0; }; ok() { :; }; info() { :; }; hr() { :; }
      svc_enabled() { return 0; }; wire_gate() { :; }; http_ready() { return 0; }; deluge_url() { echo http://deluge; }
      deluge_rpc() { case "$1" in
          web.get_hosts) echo '[["h1"]]' ;; web.connected) echo true ;; web.get_config) echo '{"default_daemon":"h1"}' ;;
          core.get_config_values) jq -cn --arg i "$IF" --arg d "$DELUGE_SAVE" '{download_location: $d, outgoing_interface: $i}' ;;
          core.set_config) echo "$2" >> "$T/di-sets"; echo null ;;
          core.get_enabled_plugins) echo '["Label"]' ;;
          esac; }
      IF=$2 deluge_wire > "$T/di-out" 2>&1
      echo "fails=$WIRE_FAILS sets=$( [[ -f "$T/di-sets" ]] && paste -sd' ' "$T/di-sets" || echo none)" )
}
[[ "$(di 1 "")" == 'fails=0 sets=[{"outgoing_interface":"tun0"}]' ]] || fail_ "Deluge behind the VPN: bound to tun0: $(di 1 "")"; pass
[[ "$(di 0 tun0)" == 'fails=0 sets=[{"outgoing_interface":""}]' ]] || fail_ "Deluge outside the VPN, bound to tun0: the bind taken off: $(di 0 tun0)"; pass
[[ "$(di 0 "")" == "fails=0 sets=none" ]] || fail_ "Deluge outside the VPN, unbound: never bound to tun0 there: $(di 0 "")"; pass
[[ "$(di 0 eth1)" == "fails=0 sets=none" ]] || fail_ "Deluge outside the VPN, an interface of yours: left as set: $(di 0 eth1)"; pass

# ---- qBittorrent: no login for the portal's requests alone (docs/design-logins.md) ----
qg() { # qg TRUSTED(0|1) PREFS-JSON DRY NOTAKE -> "fails=N posts=N en=E list=L rp=R"
    ( WIRE_DRY=$3 WIRE_FAILS=0 TR=$1 NOTAKE=$4 QB_COOKIE=${NOCOOKIE-jar}; rm -f "$T/qg-posts"; printf '%s' "$2" > "$T/qg"
      gate_trusted() { (( TR )); }; env_get() { [[ "$1" == TRAEFIK_BACKEND_ADDRESS ]] && echo 172.31.250.2; return 0; }
      qb_api() { case "$1" in
          /app/preferences) cat "$T/qg" ;;
          /app/setPreferences) echo "${2#json=}" >> "$T/qg-posts"
              (( NOTAKE )) || { jq -c --argjson w "${2#json=}" '. + $w' "$T/qg" > "$T/qg.n" && mv "$T/qg.n" "$T/qg"; } ;;
          esac; }
      qb_gate_trust > "$T/qg-out" 2>&1
      echo "fails=$WIRE_FAILS posts=$( [[ -f "$T/qg-posts" ]] && wc -l < "$T/qg-posts" || echo 0) $(jq -r '"en=\(.bypass_auth_subnet_whitelist_enabled) list=\(.bypass_auth_subnet_whitelist) rp=\(.web_ui_reverse_proxy_enabled)"' "$T/qg")" )
}
QD='{"bypass_auth_subnet_whitelist_enabled":false,"bypass_auth_subnet_whitelist":"","web_ui_reverse_proxy_enabled":false,"bypass_local_auth":false}'
QS='{"bypass_auth_subnet_whitelist_enabled":true,"bypass_auth_subnet_whitelist":"172.31.250.2/32","web_ui_reverse_proxy_enabled":false,"bypass_local_auth":false}'
[[ "$(qg 1 "$QD" 0 0)" == "fails=0 posts=1 en=true list=172.31.250.2/32 rp=false" ]] && grep -q 'OK qbittorrent: no login for people the portal let in' "$T/qg-out" \
    || fail_ "trusted: the bypass for Traefik's address alone, read back: $(qg 1 "$QD" 0 0) $(cat "$T/qg-out")"; pass
! grep -q 'bypass_local_auth' "$T/qg-posts" || fail_ "the localhost bypass is never touched (the arrs in gluetun's namespace call on localhost)"; pass
[[ "$(qg 1 "$QS" 0 0)" == "fails=0 posts=0 en=true list=172.31.250.2/32 rp=false" ]] || fail_ "trusted, set already: nothing written: $(qg 1 "$QS" 0 0)"; pass
[[ "$(qg 1 "${QS/\"web_ui_reverse_proxy_enabled\":false/\"web_ui_reverse_proxy_enabled\":true}" 0 0)" == "fails=0 posts=1 en=true list=172.31.250.2/32 rp=false" ]] \
    || fail_ "trusted, reverse-proxy support on (a client could write its own address): turned off: $(qg 1 "${QS/\"web_ui_reverse_proxy_enabled\":false/\"web_ui_reverse_proxy_enabled\":true}" 0 0)"; pass
QU='{"bypass_auth_subnet_whitelist_enabled":true,"bypass_auth_subnet_whitelist":"192.168.1.0/24","web_ui_reverse_proxy_enabled":false}'
[[ "$(qg 1 "$QU" 0 0)" == "fails=0 posts=1 en=true list=172.31.250.2/32 rp=false" ]] && grep -q "its bypass list '192.168.1.0/24' becomes Traefik's address alone" "$T/qg-out" \
    || fail_ "trusted, someone's own list: replaced, and said so: $(cat "$T/qg-out")"; pass
[[ "$(qg 0 "$QS" 0 0)" == "fails=0 posts=1 en=false list=172.31.250.2/32 rp=false" ]] && grep -q 'OK qbittorrent: asks everyone for its login' "$T/qg-out" \
    || fail_ "not trusted (the portal gone), the stack's bypass: taken away, read back: $(qg 0 "$QS" 0 0)"; pass
[[ "$(qg 0 "$QU" 0 0)" == "fails=0 posts=0 en=true list=192.168.1.0/24 rp=false" ]] || fail_ "not trusted, someone's own list: left as it is: $(qg 0 "$QU" 0 0)"; pass
[[ "$(qg 0 "$QD" 0 0)" == "fails=0 posts=0 en=false list= rp=false" ]] || fail_ "not trusted, no bypass: nothing written: $(qg 0 "$QD" 0 0)"; pass
[[ "$(qg 1 "$QD" 1 0)" == "fails=0 posts=0 en=false list= rp=false" ]] && grep -q 'would: qbittorrent: no login for people the portal let in' "$T/qg-out" \
    || fail_ "a dry run: says what it would do, writes nothing: $(cat "$T/qg-out")"; pass
[[ "$(qg 1 "$QD" 0 1)" == "fails=1 posts=1 en=false list= rp=false" ]] && grep -q 'reads back otherwise' "$T/qg-out" \
    || fail_ "accepted but not taken: a failure: $(cat "$T/qg-out")"; pass
[[ "$(NOCOOKIE='' qg 1 "$QD" 0 0)" == "fails=0 posts=0 en=false list= rp=false" ]] || fail_ "no session: skipped, said so"; pass
QC='{"bypass_auth_subnet_whitelist_enabled":true,"bypass_auth_subnet_whitelist":"192.168.1.0/24\n172.31.250.0/24","web_ui_reverse_proxy_enabled":false}'
[[ "$(qg 0 "$QC" 0 0)" == "fails=1 posts=0 en=true list=192.168.1.0/24"$'\n'"172.31.250.0/24 rp=false" ]] && grep -q "its bypass list's '172.31.250.0/24' covers Traefik's address" "$T/qg-out" \
    || fail_ "not trusted, someone's own list covering Traefik: a failure (anyone through Traefik would get in), nothing overwritten: $(cat "$T/qg-out")"; pass
for c in "172.31.250.2 172.31.250.2/32 0" "172.31.250.2 172.31.250.0/24 0" "172.31.250.2 172.31.251.0/24 1" "172.31.250.2 0.0.0.0/0 0" \
         "172.31.250.2 172.31.250.2 0" "172.31.250.2 fd00::/8 1" "172.31.250.2 10.0.0.0/33 1" "172.31.250.2 10.0.0.0/x 1" "10.255.255.255 10.0.0.0/8 0" "11.0.0.0 10.0.0.0/8 1"; do
    read -r ip net want <<<"$c"; got=0; ipv4_in_cidr "$ip" "$net" || got=1
    [[ "$got" == "$want" ]] || fail_ "ipv4_in_cidr $ip $net: want rc $want, got $got"; pass
done
awk '/^qbittorrent_wire\(\)/,/^}/' services/qbittorrent/qbittorrent.sh | grep -A1 '^    qb_bind_tun0$' | grep '^    qb_gate_trust$' >/dev/null || fail_ "wire qbit: the gate's bypass after the tunnel bind"; pass

# ---- qBittorrent: each download in its category's folder, on the data drive ----
# Automatic management was off (qBittorrent's default) and the arrs send a category, never a folder:
# every grab went to the image's /downloads/ — not mounted, "Permission denied" (the test box, Dec 2026)
qs() { # qs PREFS-JSON DRY NOTAKE -> "fails=N posts=N tmm=T path=P temp=E"
    ( WIRE_DRY=$2 WIRE_FAILS=0 NOTAKE=$3 QB_COOKIE=${NOCOOKIE-jar}; rm -f "$T/qs-posts"; printf '%s' "$1" > "$T/qs"
      qb_api() { case "$1" in
          /app/preferences) cat "$T/qs" ;;
          /app/setPreferences) echo "${2#json=}" >> "$T/qs-posts"
              (( NOTAKE )) || { jq -c --argjson w "${2#json=}" '. + $w' "$T/qs" > "$T/qs.n" && mv "$T/qs.n" "$T/qs"; } ;;
          esac; }
      qb_save_paths > "$T/qs-out" 2>&1
      echo "fails=$WIRE_FAILS posts=$( [[ -f "$T/qs-posts" ]] && wc -l < "$T/qs-posts" || echo 0) $(jq -r '"tmm=\(.auto_tmm_enabled) path=\(.save_path) temp=\(.temp_path_enabled)"' "$T/qs")" )
}
QI='{"auto_tmm_enabled":false,"save_path":"/downloads/","temp_path_enabled":false,"temp_path":"/downloads/incomplete/"}'
[[ "$(qs "$QI" 0 0)" == "fails=0 posts=1 tmm=true path=/data/torrent temp=false" ]] && grep -q "OK qbittorrent: each download lands in its category's folder, the rest under /data/torrent" "$T/qs-out" \
    || fail_ "the image's defaults: automatic management on, the data drive the default, read back: $(qs "$QI" 0 0) $(cat "$T/qs-out")"; pass
[[ "$(qs '{"auto_tmm_enabled":true,"save_path":"/data/torrent/","temp_path_enabled":false}' 0 0)" == "fails=0 posts=0 tmm=true path=/data/torrent/ temp=false" ]] \
    || fail_ "set already (its trailing slash is the same folder): nothing written"; pass
[[ "$(qs '{"auto_tmm_enabled":true,"save_path":"/data/torrent","temp_path_enabled":true,"temp_path":"/data/torrent/incomplete"}' 0 0)" == "fails=0 posts=1 tmm=true path=/data/torrent temp=false" ]] \
    || fail_ "an incomplete folder of its own: taken off"; pass
[[ "$(qs "$QI" 1 0)" == "fails=0 posts=0 tmm=false path=/downloads/ temp=false" ]] && grep -q "would: qbittorrent: each download in its category's folder" "$T/qs-out" \
    || fail_ "a dry run: says what it would do, writes nothing: $(cat "$T/qs-out")"; pass
[[ "$(qs "$QI" 0 1)" == "fails=1 posts=1 tmm=false path=/downloads/ temp=false" ]] && grep -q 'reads back otherwise' "$T/qs-out" \
    || fail_ "accepted but not taken: a failure: $(cat "$T/qs-out")"; pass
[[ "$(NOCOOKIE='' qs "$QI" 0 0)" == "fails=0 posts=0 tmm=false path=/downloads/ temp=false" ]] || fail_ "no session: skipped"; pass
awk '/^qbittorrent_wire\(\)/,/^}/' services/qbittorrent/qbittorrent.sh | grep -A1 '^    qb_gate_trust$' | grep '^    qb_save_paths$' >/dev/null || fail_ "wire qbit: where downloads land, set every wire"; pass
grep -q 'qb_save_ok' <(declare -f qbittorrent_doctor_tun0) || fail_ "doctor judges where qBittorrent's downloads land"; pass
# its categories: made, or their folder put back (a folder of its own sent every grab elsewhere)
qc() { # qc CATEGORIES-JSON NAME -> "fails=N calls=..."
    ( WIRE_DRY=0 WIRE_FAILS=0; rm -f "$T/qc-calls"
      qb_api() { echo "$*" >> "$T/qc-calls"; }
      qb_category "$1" "$2" > "$T/qc-out" 2>&1
      echo "fails=$WIRE_FAILS calls=$( [[ -f "$T/qc-calls" ]] && paste -sd'|' "$T/qc-calls" || echo none)" )
}
[[ "$(qc '{}' movies)" == "fails=0 calls=/torrents/createCategory category=movies savePath=/data/torrent/movies" ]] || fail_ "missing: made with its folder: $(qc '{}' movies)"; pass
[[ "$(qc '{"movies":{"name":"movies","savePath":"/data/torrent/movies"}}' movies)" == "fails=0 calls=none" ]] || fail_ "there, its folder right: untouched"; pass
[[ "$(qc '{"movies":{"name":"movies","savePath":"/data/torrent/movies/"}}' movies)" == "fails=0 calls=none" ]] || fail_ "there, its folder with a trailing slash: the same, untouched"; pass
[[ "$(qc '{"movies":{"name":"movies","savePath":"/downloads/movies"}}' movies)" == "fails=0 calls=/torrents/editCategory category=movies savePath=/data/torrent/movies" ]] \
    && grep -q "category 'movies' files into /data/torrent/movies" "$T/qc-out" || fail_ "there, its folder elsewhere: put back: $(qc '{"movies":{"name":"movies","savePath":"/downloads/movies"}}' movies)"; pass
[[ "$(qc '{"movies":{"name":"movies","savePath":""}}' movies)" == "fails=0 calls=/torrents/editCategory category=movies savePath=/data/torrent/movies" ]] || fail_ "there, no folder at all: put back"; pass

# ---- invite with Wizarr: --link-only prints the link alone (the panel's copy button copies all) ----
wi() { # wi [EXPIRES] [LINK-ONLY] -> what wizarr_invite printed
    ( env_get() { case "$1" in WIZARR_API_KEY) echo KEY ;; STACK_DOMAIN) echo media.example.com ;; esac; }
      c_state() { echo running; }; svc_cname() { echo "c-$1"; }; wizarr_url() { echo http://w; }; svc_subdomain() { echo invites; }
      scurl() { case " $* " in *" -d {} "*) printf '{"available_servers":[{"id":1}]}\n400' ;;
                               *) printf '{"invitation":{"url":"/j/INV42"}}\n201' ;; esac; }
      wizarr_invite "$@" 2>&1 )
}
[[ "$(wi 7 1)" == "https://invites.media.example.com/j/INV42" ]] || fail_ "wizarr invite --link-only: the link alone: $(wi 7 1)"; pass
[[ "$(wi 7)" == *"Invitation ready"*"  https://invites.media.example.com/j/INV42"*"expires in 7 day(s)"* ]] || fail_ "wizarr invite: as before: $(wi 7)"; pass

# ---- reset-password with Wizarr: Wizarr's own single-use link (decided 14 Nov 2026, proven live first) ----
wr() { # wr USERS-JSON RESET-REPLY DISABLED(0|1) NAME -> "rc=N calls" (output in $T/wr)
    ( rm -f "$T/c"; UJ=$1 RJ=$2 DIS=$3
      env_get() { case "$1" in WIZARR_API_KEY) echo KEY ;; JELLYFIN_ADMIN_USER) echo Admin ;; STACK_DOMAIN) echo media.example.com ;; esac; }
      c_state() { echo running; }; svc_cname() { echo "c-$1"; }; wizarr_url() { echo http://w; }; svc_subdomain() { echo invites; }
      jellyfin_disabled() { echo "jf-disabled $1" >> "$T/c"; (( DIS )); }
      scurl() { local m=GET a; for a in "$@"; do [[ "$a" == POST ]] && m=POST; done
          [[ " $* " == *" X-API-Key: KEY "* ]] || { printf '{}\n401'; return 0; }
          case "$m ${*: -1}" in
              "GET http://w/api/users") echo "GET users" >> "$T/c"; printf '%s\n200' "$UJ" ;;
              "POST http://w/api/users/"*"/reset-password") a=${*: -1}; a=${a#http://w/api/users/}; echo "POST ${a%%/*}" >> "$T/c"; printf '%s\n200' "$RJ" ;;
          esac; }
      rc=0; (wizarr_reset_link "$4") > "$T/wr" 2>&1 || rc=$?
      echo "rc=$rc $(paste -sd'|' "$T/c" 2>/dev/null)" )
}
US='{"users":[{"id":3,"username":"admin","server_type":"jellyfin"},{"id":7,"username":"Viewer","server_type":"jellyfin"},{"id":9,"username":"viewer","server_type":"plex"}]}'
RR='{"url":"/reset/ABCDE12345","code":"ABCDE12345","expires_at":"2026-11-15T03:12:44.123456+00:00"}'
[[ "$(wr "$US" "$RR" 0 viewer)" == "rc=0 GET users|jf-disabled viewer|POST 7" ]] \
    || fail_ "reset-password (Wizarr): its Jellyfin user found (any case, Jellyfin's only), then one link: $(wr "$US" "$RR" 0 viewer)"; pass
grep -qxF '  https://invites.media.example.com/reset/ABCDE12345' "$T/wr" || fail_ "the link printed once, on the public address: $(cat "$T/wr")"; pass
grep -q 'single-use, until 2026-11-1[45] ' "$T/wr" || fail_ "its expiry said, as a time: $(cat "$T/wr")"; pass
[[ "$(wr "$US" "$RR" 1 viewer)" == "rc=0 GET users|jf-disabled viewer|POST 7" ]] && grep -q 'disabled in Jellyfin' "$T/wr" \
    || fail_ "a disabled account: the link made, the state said, nothing re-enabled: $(cat "$T/wr")"; pass
[[ "$(wr "$US" "$RR" 0 admin)" == "rc=1 " ]] || fail_ "the stack's own admin (any case): refused before Wizarr is asked: $(wr "$US" "$RR" 0 admin)"; pass
[[ "$(wr "$US" "$RR" 0 nobody)" == "rc=1 GET users" ]] && grep -q "has no Jellyfin user 'nobody'" "$T/wr" \
    || fail_ "an unknown name: refused, no link made: $(cat "$T/wr")"; pass
D='{"users":[{"id":7,"username":"viewer","server_type":"jellyfin"},{"id":8,"username":"Viewer","server_type":"jellyfin"}]}'
[[ "$(wr "$D" "$RR" 0 viewer)" == "rc=1 GET users" ]] || fail_ "two Jellyfin users of that name: refused, never a guess: $(wr "$D" "$RR" 0 viewer)"; pass
[[ "$(wr "$US" '{"url":"/r/X","expires_at":"2026-11-15T03:12:44+00:00"}' 0 viewer)" == rc=1* ]] \
    || fail_ "a reply without a /reset/ path: a failure, nothing printed as a link"; pass
! grep -q '^  http.*/r/X' "$T/wr" || fail_ "an off-contract link is never shown as one: $(cat "$T/wr")"; pass
[[ "$(wr "$US" '{"url":"/reset/ABCDE12345"}' 0 viewer)" == rc=1* ]] || fail_ "a reply without its expiry: a failure"; pass
o=$( ( export TZ=America/Los_Angeles; wr "$US" '{"url":"/reset/ABCDE12345","expires_at":"2026-11-15T03:12:44"}' 0 viewer >/dev/null; grep 'single-use' "$T/wr" ) )
[[ "$o" == *"until 2026-11-14 19:12 PST"* ]] || fail_ "an expiry without an offset is read as UTC (Wizarr's times are), shown in the stack's time: $o"; pass
grep -n 'jellyfin_reset_password\|Temporary password' mediastack.sh lib/*.sh services/*/*.sh >/dev/null && fail_ "the temporary-password reset is gone (Wizarr's link replaced it)"; pass

# ---- telemetry off by default (Nov 2026): Bazarr's and Kavita's live in their own
#      settings, so wire turns them off once; turned back on in the UI, they stay on ----
ba() { # ba MARKED(0|1) ENABLED(true|false) DRY NOTAKE -> "fails=N posts=N now=V marked=M"
    ( WIRE_DRY=$3 WIRE_FAILS=0 NOTAKE=$4 STATE_DIR="$T/st-ba"; rm -rf "$STATE_DIR" "$T/bp"; mkdir -p "$STATE_DIR"
      (( $1 )) && echo 1 > "$STATE_DIR/BAZARR_ANALYTICS_OFF"; echo "$2" > "$T/bv"
      scurl() { if [[ " $* " == *" -X POST "* ]]; then echo p >> "$T/bp"
                   [[ " $* " == *" settings-analytics-enabled=false "* ]] && (( ! NOTAKE )) && echo false > "$T/bv"; echo 200
               else printf '{"analytics":{"enabled":%s},"general":{}}' "$(cat "$T/bv")"; fi; }
      bazarr_analytics_off KEY http://b >/dev/null 2>&1
      echo "fails=$WIRE_FAILS posts=$( [[ -f "$T/bp" ]] && wc -l < "$T/bp" || echo 0) now=$(cat "$T/bv") marked=$(cat "$STATE_DIR/BAZARR_ANALYTICS_OFF" 2>/dev/null || echo -)" )
}
[[ "$(ba 0 true 0 0)" == "fails=0 posts=1 now=false marked=1" ]] || fail_ "bazarr: analytics on, never set: turned off, read back, remembered: $(ba 0 true 0 0)"; pass
[[ "$(ba 1 true 0 0)" == "fails=0 posts=0 now=true marked=1" ]] || fail_ "bazarr: turned back on in its UI after wire set it: left on: $(ba 1 true 0 0)"; pass
[[ "$(ba 0 false 0 0)" == "fails=0 posts=0 now=false marked=1" ]] || fail_ "bazarr: already off: nothing written, remembered: $(ba 0 false 0 0)"; pass
[[ "$(ba 0 true 1 0)" == "fails=0 posts=0 now=true marked=-" ]] || fail_ "bazarr: a dry run writes nothing: $(ba 0 true 1 0)"; pass
[[ "$(ba 0 true 0 1)" == "fails=1 posts=1 now=true marked=-" ]] || fail_ "bazarr: a write that did not take is a failure, not remembered: $(ba 0 true 0 1)"; pass

ks() { # ks MARKED(0|1) ALLOW(true|false) DRY NOTAKE -> "fails=N posts=N now=V marked=M secret=S"
    ( WIRE_DRY=$3 WIRE_FAILS=0 NOTAKE=$4 STATE_DIR="$T/st-ks"; rm -rf "$STATE_DIR" "$T/kp"; mkdir -p "$STATE_DIR"
      (( $1 )) && echo 1 > "$STATE_DIR/KAVITA_STATS_OFF"
      printf '{"allowStatCollection":%s,"totalBackups":7,"oidcConfig":{"secret":"****"}}' "$2" > "$T/kv"
      kav_api() { case "$1 $2" in
          "GET /api/settings") cat "$T/kv" ;;
          "POST /api/settings") echo p >> "$T/kp"; (( NOTAKE )) || printf '%s' "$4" > "$T/kv"; echo '{}' ;;
          *) return 1 ;; esac; }
      kav_stats_off TOK >/dev/null 2>&1
      echo "fails=$WIRE_FAILS posts=$( [[ -f "$T/kp" ]] && wc -l < "$T/kp" || echo 0) now=$(jq -r .allowStatCollection "$T/kv") marked=$(cat "$STATE_DIR/KAVITA_STATS_OFF" 2>/dev/null || echo -) rest=$(jq -c '[.totalBackups, .oidcConfig.secret]' "$T/kv")" )
}
[[ "$(ks 0 true 0 0)" == 'fails=0 posts=1 now=false marked=1 rest=[7,"****"]' ]] || fail_ "kavita: stats on, never set: off, the rest of its settings sent back as read: $(ks 0 true 0 0)"; pass
[[ "$(ks 1 true 0 0)" == 'fails=0 posts=0 now=true marked=1 rest=[7,"****"]' ]] || fail_ "kavita: turned back on in its UI after wire set it: left on: $(ks 1 true 0 0)"; pass
[[ "$(ks 0 false 0 0)" == 'fails=0 posts=0 now=false marked=1 rest=[7,"****"]' ]] || fail_ "kavita: already off: nothing written, remembered: $(ks 0 false 0 0)"; pass
[[ "$(ks 0 true 1 0)" == 'fails=0 posts=0 now=true marked=- rest=[7,"****"]' ]] || fail_ "kavita: a dry run writes nothing: $(ks 0 true 1 0)"; pass
[[ "$(ks 0 true 0 1)" == 'fails=1 posts=1 now=true marked=- rest=[7,"****"]' ]] || fail_ "kavita: a write that did not take is a failure, not remembered: $(ks 0 true 0 1)"; pass

# ---- signout: a person's own sign-ins end, nobody else's (proven live 16 Nov 2026;
#      ?userId= lists every device the person MAY use — never used for this) ----
so() { # so NAME [STUCK-ID] -> "rc=N calls" (output in $T/so); devices in $T/dev: encoded<TAB>id<TAB>ownerId<TAB>ownerName
    ( rm -f "$T/c"; STUCK=${2:-}
      env_get() { case "$1" in JELLYFIN_API_KEY) echo KEY ;; JELLYFIN_ADMIN_USER) echo Admin ;; esac; }
      jf_code() { cat "$T/code" 2>/dev/null; }
      jf_api() { echo "$1 $2" >> "$T/c"; echo 200 > "$T/code"
          case "$1 $2" in
              "GET /Users") echo '[{"Name":"Admin","Id":"a0"},{"Name":"SpikeUser","Id":"u1"},{"Name":"bob","Id":"u2"}]' ;;
              "GET /Devices") jq -Rn '{Items: [inputs | split("\t") | {Id: .[1], LastUserId: .[2], LastUserName: .[3]}]}' < "$T/dev" ;;
              "DELETE /Devices?id="*)
                  [[ "${2#*=}" == "$STUCK" ]] && { echo 500 > "$T/code"; echo '{"error":"boom"}'; return 1; }
                  awk -F'\t' -v e="${2#*=}" '$1 != e' "$T/dev" > "$T/dev.n"; mv "$T/dev.n" "$T/dev"; echo 204 > "$T/code" ;;
              *) echo 404 > "$T/code"; return 1 ;;
          esac; }
      rc=0; (jellyfin_signout "$1") > "$T/so" 2>&1 || rc=$?
      echo "rc=$rc $(paste -sd'|' "$T/c" 2>/dev/null)" )
}
devs() { printf '%s\t%s\t%s\t%s\n' web1 web1 u1 SpikeUser 'a%2Bb%2Fc%3D' 'a+b/c=' u1 SpikeUser BOT_seerr BOT_seerr a0 Admin \
    mediastack-wire mediastack-wire a0 Admin tv tv u1 SpikeUser tv tv u2 bob > "$T/dev"; }
devs; r=$(so spikeuser)
[[ "$r" == "rc=0 GET /Users|GET /Devices|DELETE /Devices?id=a%2Bb%2Fc%3D|DELETE /Devices?id=tv|DELETE /Devices?id=web1|GET /Devices" ]] \
    || fail_ "signout: the person found in any case, each of their own devices removed once (the ID URL-encoded), then read back: $r"; pass
[[ "$(cut -f1 "$T/dev" | paste -sd, -)" == "BOT_seerr,mediastack-wire" ]] || fail_ "signout: the admin's devices (Seerr, wire) are never touched: $(cut -f1 "$T/dev" | paste -sd, -)"; pass
grep -q 'shared — signed out for bob too' "$T/so" && grep -q 'signed out of 3 device(s)' "$T/so" \
    || fail_ "signout: a shared device names the other person; the count is the person's devices: $(cat "$T/so")"; pass
r=$(so ADMIN); [[ "$r" == "rc=1 " ]] && grep -q "stack's own Jellyfin admin" "$T/so" || fail_ "signout: the stack's admin is refused (any case) before any call: $r"; pass
[[ "$(so nobody)" == "rc=1 GET /Users" ]] && grep -q "jellyfin has no user 'nobody'" "$T/so" || fail_ "signout: an unknown name stops, said: $(cat "$T/so")"; pass
[[ "$(so bob)" == "rc=0 GET /Users|GET /Devices" ]] && grep -q 'signed in on no device' "$T/so" || fail_ "signout: no devices is not a failure: $(cat "$T/so")"; pass
devs; [[ "$(so spikeuser web1)" == rc=1* ]] && grep -q 'still signed in on 1 of 3 device(s) — Jellyfin said: 500' "$T/so" \
    || fail_ "signout: a device that stays is a failure, with Jellyfin's code: $(cat "$T/so")"; pass
! grep -q 'userId=' "$T/c" || fail_ "signout never lists by ?userId= (that is every device the person may use)"; pass

# ---- Wizarr's key: stored only once Wizarr takes it; refused, asked again; Enter skips (found live Nov 2026) ----
wk() { # wk "ANSWERS (space-separated, - = Enter)" [refused] -> "stored=KEY fails=N asks=N"
    ( echo "WIZARR_API_KEY=" > "$T/wenv"; echo 0 > "$T/asks"; WIRE_FAILS=0; read -r -a ANS <<<"$1"
      env_set() { echo "$1=$2" > "$T/wenv"; }
      ask_token() { local n; n=$(cat "$T/asks"); echo $((n + 1)) > "$T/asks"; REPLY_VAL=${ANS[$n]:-}; [[ "$REPLY_VAL" == - ]] && REPLY_VAL=""; return 0; }
      wizarr_key_works() { WZ_CODE=401; [[ "$1" == GOOD ]] && WZ_CODE=200; [[ "$1" == GOOD ]]; }; relation_connect() { :; }
      wizarr_key_ask "${2:-}" >/dev/null 2>&1; echo "stored=$(sed -n 's/^WIZARR_API_KEY=//p' "$T/wenv") fails=$WIRE_FAILS asks=$(cat "$T/asks")" )
}
[[ "$(wk "GOOD")" == "stored=GOOD fails=0 asks=1" ]] || fail_ "a good key: verified, then stored: $(wk GOOD)"; pass
[[ "$(wk "GOO GOOD")" == "stored=GOOD fails=0 asks=2" ]] || fail_ "a paste cut short: nothing stored, asked again: $(wk "GOO GOOD")"; pass
[[ "$(wk "GOO -")" == "stored= fails=0 asks=2" ]] || fail_ "refused, then Enter: nothing stored, skipped: $(wk "GOO -")"; pass
[[ "$(wk "-" refused)" == "stored= fails=1 asks=1" ]] || fail_ "a refused stored key left as it is: a failure, not a quiet skip: $(wk "-" refused)"; pass
r=$( ( prompt_guard() { :; }; REPLY_VAL="unset"; rc=0; ask_token "x" "" optional <<<"" || rc=$?; echo "[$REPLY_VAL] rc=$rc" ) 2>/dev/null | tail -n 1 )
[[ "$r" == "[] rc=0" ]] || fail_ "ask_token optional: Enter answers empty, never 'required': $r"; pass
grep -n 'API Keys' services/wizarr/wizarr.sh >/dev/null && fail_ "Wizarr's keys are made in Settings → General, at the bottom — not an 'API Keys' page"; pass

# ---- Wizarr's Jellyfin entry: its External URL is where a new user lands (found live: empty, they landed elsewhere) ----
ws() { # ws SERVERS-JSON -> "rc=N why"
    ( svc_url() { echo https://jellyfin.media.example.com; }; svc_addr() { echo jellyfin:8096; }; wizarr_url() { echo http://w; }
      scurl() { echo "$SJ"; }; SJ=$1; rc=0; why=$(wizarr_server_problem KEY) || rc=$?; echo "rc=$rc $why" )
}
[[ "$(ws '{"servers":[{"server_type":"jellyfin","external_url":"https://jellyfin.media.example.com/"}]}')" == "rc=0 " ]] || fail_ "the stack's Jellyfin as its External URL (a trailing slash too): right"; pass
[[ "$(ws '{"servers":[{"server_type":"jellyfin","external_url":null}]}')" == *"External URL is empty"*"set it to https://jellyfin.media.example.com"* ]] || fail_ "no External URL: said, with the address to set"; pass
[[ "$(ws '{"servers":[{"server_type":"jellyfin","external_url":"http://old:8096"}]}')" == *'is "http://old:8096", so'* ]] || fail_ "another address: said, quoted"; pass
r=$(ws '{"servers":[{"server_type":"jellyfin","external_url":" https://jellyfin.media.example.com"}]}')
[[ "$r" == *'is " https://jellyfin.media.example.com" — it has spaces around it'* ]] || fail_ "a pasted space: still wrong, and said so visibly (found live Nov 2026): $r"; pass
[[ "$(ws '{"servers":[]}')" == *"no Jellyfin server yet"* ]] || fail_ "no Jellyfin server: said how to add one"; pass
[[ "$(ws 'not json')" == "rc=0 its servers are unreadable"* ]] || fail_ "an unreadable answer: said, never right, never a failure of its own"; pass

# ---- qBittorrent: a login just set is asked for, not waited out (the audit, 26 Nov 2026:
#      a fixed 2 s stood in for "long enough"); few tries, under its ban of 5 ----
qn() { # qn TAKES-AT — the login works from try TAKES-AT on (0: never) -> "rc=N tries=M slept=S"
    ( n=0; slept=0; sleep() { slept=$((slept + $1)); }
      qb_login() { n=$((n + 1)); if (( $1 > 0 && n >= $1 )); then return 0; fi; QB_LOGIN_BODY="[HTTP 401] Fails."; return 1; }
      rc=0; qb_login_new "$1" p || rc=$?; echo "rc=$rc tries=$n slept=$slept" )
}
qb_login_orig=$(declare -f qb_login)
[[ "$(qn 1)" == "rc=0 tries=1 slept=1" ]] || fail_ "taken at once: one try: $(qn 1)"; pass
[[ "$(qn 3)" == "rc=0 tries=3 slept=7" ]] || fail_ "taken late: tried again, spaced: $(qn 3)"; pass
[[ "$(qn 0)" == "rc=1 tries=3 slept=7" ]] || fail_ "never taken: three tries (qBittorrent bans at 5), its refusal kept: $(qn 0)"; pass
eval "$qb_login_orig"
! grep -nE '^\s*sleep [0-9]+\s*(#.*)?$' services/qbittorrent/qbittorrent.sh || fail_ "no bare sleep left in qBittorrent's wiring"; pass

# ---- Seerr asks the arr for the profile trash-sync makes, by its name in the
#      arr — not the choice ("1080p"), which matched nothing and left every
#      entry on the arr's first, "Any" (found live, 29 Nov 2026) ----
[[ "$(trash_profile_name radarr 1080p)|$(trash_profile_name radarr uhd)|$(trash_profile_name sonarr anime)|$(trash_profile_name sonarr 720p)|$(trash_profile_name radarr skip)" \
   == "[synced] HD Bluray + WEB|[synced] UHD Bluray + WEB|[synced] Anime Remux-1080p|[synced] 720p Space Saver|" ]] \
    || fail_ "the TRaSH profiles' names"; pass
[[ -z "$(awk '/^trash_profile_name\(\)/,/^}/ { next } /\[synced\]/' services/recyclarr/recyclarr.sh)" ]] \
    || fail_ "the generated config names its profiles through trash_profile_name only (one source, Seerr reads the same)"; pass
PR='[{"id":1,"name":"Any"},{"id":7,"name":"[synced] HD Bluray + WEB"}]'
spf() { ( trash_profile_of() { echo "$W"; }; out=$(seerr_arr_profile radarr "$1"); echo "rc=$? $out" ) | tr '\t' '/'; }   # spf PROFILES -> "rc=N ID/NAME"
[[ "$(W='[synced] HD Bluray + WEB' spf "$PR")" == "rc=0 7/[synced] HD Bluray + WEB" ]] || fail_ "the TRaSH profile, by name: $(W='[synced] HD Bluray + WEB' spf "$PR")"; pass
[[ "$(W='[synced] HD Bluray + WEB' spf '[{"id":1,"name":"Any"}]')" == "rc=2 " ]] || fail_ "not made yet: it waits (rc 2), never 'Any'"; pass
[[ "$(W='' spf "$PR")" == "rc=0 1/Any" ]] || fail_ "no TRaSH profile chosen: the arr's first"; pass
[[ "$(W='[synced] HD Bluray + WEB' spf '<html>')" == "rc=1 " ]] || fail_ "unreadable is not 'not made yet'"; pass
sa() { # sa PROFILES -> POST bodies' profile, then waits and marks
    ( STATE_DIR=$T/st; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; rm -f "$T/posts"
      repo_owned() { :; }; ok() { :; }; info() { :; }; wfail() { echo "WFAIL $*"; }
      arr_key() { echo K; }; svc_label() { case "$2" in mediastack.port) echo 7878 ;; mediastack.rootfolder) echo /data/media/movies ;; esac; }
      svc_host() { echo gluetun; }; trash_profile_of() { echo '[synced] HD Bluray + WEB'; }
      seerr_arr_profiles() { echo "$P"; }; seerr_code() { echo 200; }
      seerr_api() { [[ "$2" == */test ]] || echo "$1 $2 $(jq -c '{activeProfileId,activeProfileName}' <<<"$4")" >> "$T/posts"; echo '{}'; }
      SEERR_WAITS=""; seerr_arr_add jar radarr radarr
      cat "$T/posts" 2>/dev/null; echo "waits=[$SEERR_WAITS] marked=[$(state_get seerr-profiles)]" )
}
[[ "$(P=$PR sa)" == 'POST /settings/radarr {"activeProfileId":7,"activeProfileName":"[synced] HD Bluray + WEB"}'$'\n''waits=[] marked=[radarr]' ]] \
    || fail_ "a new entry asks for the TRaSH profile and is marked as set: $(P=$PR sa)"; pass
[[ "$(P='[{"id":1,"name":"Any"}]' sa)" == 'waits=[radarr ] marked=[]' ]] || fail_ "before trash-sync made it: no entry, it waits: $(P='[{"id":1,"name":"Any"}]' sa)"; pass
se() { # se ENTRY-PROFILE-ID MARKED -> the PUTs, then the marks
    ( STATE_DIR=$T/st; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; rm -f "$T/puts"; [[ -n "$2" ]] && echo "$2" > "$STATE_DIR/seerr-profiles"
      repo_owned() { :; }; ok() { :; }; info() { :; }; wfail() { echo "WFAIL $*"; }; w_would() { return 0; }; WIRE_DRY=0
      arr_key() { echo K; }; trash_profile_of() { echo '[synced] HD Bluray + WEB'; }; seerr_arr_profiles() { echo "$PR"; }; seerr_code() { echo 200; }
      seerr_api() { echo "$1 $2 $(jq -c '{activeProfileId,activeProfileName,hostname}' <<<"$4")" >> "$T/puts"; echo '{}'; }
      SEERR_ENTRY=$(jq -cn --argjson p "$1" '{id:3,name:"radarr",hostname:"gluetun",activeProfileId:$p,activeProfileName:"x"}')
      seerr_entry_profile radarr radarr jar; cat "$T/puts" 2>/dev/null; echo "marked=[$(state_get seerr-profiles)]" )
}
[[ "$(se 1 '')" == 'PUT /settings/radarr/3 {"activeProfileId":7,"activeProfileName":"[synced] HD Bluray + WEB","hostname":"gluetun"}'$'\n''marked=[radarr]' ]] \
    || fail_ "an entry an earlier mediastack left on the arr's first moves to the TRaSH profile, once: $(se 1 '')"; pass
[[ "$(se 5 '')" == 'marked=[radarr]' ]] || fail_ "a profile chosen in Seerr stays: $(se 5 '')"; pass
[[ "$(se 1 'radarr')" == 'marked=[radarr]' ]] || fail_ "after the once, even the arr's first is a choice: $(se 1 radarr)"; pass
[[ "$(declare -f cmd_trash_sync)" == *SEERR_WAITS_STATE* && "$(declare -f seerr_media_manager_connect)" == *seerr_waits_note* && "$(declare -f seerr_waits_note)" == *SEERR_WAITS_STATE* ]] \
    || fail_ "seerr_media_manager_connect records each entry that waits; trash-sync adds them when it made the profiles"; pass
# each arr's wait kept or taken out on its own: `wire radarr` connects one arr alone (12b stage 4b)
w=$( st=""; state_get() { echo "$st"; }; state_set() { st=$2; }; state_del() { st=""; }
     SEERR_WAITS="radarr "; seerr_waits_note radarr; SEERR_WAITS="sonarr "; seerr_waits_note sonarr; a=$st
     SEERR_WAITS=""; seerr_waits_note radarr; b=$st; seerr_waits_note sonarr; echo "$a|$b|$st" )
[[ "$w" == "radarr sonarr|sonarr|" ]] || fail_ "each arr's wait added and taken out on its own: $w"; pass

# ---- a step only a person can take: said by --verify, never drift (the matrix, 22 Dec 2026: Wizarr's key) ----
o=$( WIRE_CHANGES=0 WIRE_PENDING_YOU=0 WIRE_DRY=1; w_pending_you "a key, pasted"; echo "changes=$WIRE_CHANGES pending=$WIRE_PENDING_YOU" )
[[ "$o" == *"  pending you: a key, pasted"*"changes=0 pending=1" ]] || fail_ "a pending step is counted apart from drift: $o"; pass
awk '/^wizarr_wire\(\)/,/^}/' services/wizarr/wizarr.sh | grep -A1 'if (( WIRE_DRY )); then' | grep 'w_pending_you' >/dev/null \
    || fail_ "Wizarr's key, never pasted yet: pending you, not drift"; pass
awk '/^wizarr_wire\(\)/,/^}/' services/wizarr/wizarr.sh | grep 'w_would "replace the stored wizarr API key' >/dev/null \
    || fail_ "a stored key Wizarr refuses is still drift"; pass
grep -q 'step(s) only you can take, pending' lib/wire.sh || fail_ "--verify's verdict says the pending steps"; pass

echo "OK wire: $checks checks"
