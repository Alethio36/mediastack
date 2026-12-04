#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-sc-rotate.sh — set-credentials' own rotation per app (sc_rotate_<target>),
# the seven no test ran (scripts/coverage.sh, Dec 2026): Jellyfin, Deluge,
# qBittorrent, Dispatcharr, Audiobookshelf, Traefik, Transmission. Each:
#   * an app that is off is skipped, nothing changed
#   * a stored login the app refuses stops it, nothing changed
#   * a change the app refuses stops it, .env unchanged
#   * a change it takes and proves: .env holds the new one, every copy follows
#   * a change it took that does not prove: .env holds what the app holds
#     (the new one), and the run stops saying so — never .env left on a
#     password the app no longer takes
#   * no password is ever printed
# Every app's API is a stub.
#
#   scripts/test-sc-rotate.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

env_get() { sed -n "s/^$1=//p" "$T/env" 2>/dev/null; }
env_set() { sed -i "/^$1=/d" "$T/env"; echo "$1=$2" >> "$T/env"; }
svc_enabled() { [[ -z "${OFF:-}" ]]; }
dl_login_follow() { echo "follow $1" >> "$T/calls"; }
sleep() { :; }
# run CODE -> "rc=N" and what the case echoes after; the screen in $T/out (a password in it: LEAK)
run() {
    local rc=0
    ( eval "$1" ) > "$T/out" 2>&1 || rc=$?
    grep -qE 'OLDPW|NEWPW' "$T/out" && echo "LEAK $(cat "$T/out")"
    echo "rc=$rc"
}
fresh() { rm -f "$T/calls"; touch "$T/calls"; printf '%s\n' "$@" > "$T/env"; }
calls() { paste -sd, "$T/calls"; }

# ---- Jellyfin: its admin through its API ----
jf_code() { echo 401; }
jf_api() { # POST /Users/AuthenticateByName "" BODY | POST /Users/Password TOKEN BODY
    case "$2" in
        /Users/AuthenticateByName)
            if [[ "$4" == *'"Pw":"OLDPW"'* ]]; then [[ "${JF_OLD:-yes}" == yes ]] && echo '{"AccessToken":"tok"}'; [[ "${JF_OLD:-yes}" == yes ]]
            else [[ "${JF_NEW:-yes}" == yes ]]; fi ;;
        /Users/Password) echo "pw $4" >> "$T/calls"; [[ "${JF_CHG:-yes}" == yes ]] ;;
    esac
}
jf() { fresh JELLYFIN_ADMIN_USER=admin JELLYFIN_ADMIN_PASSWORD=OLDPW; r=$(run "$(printf '%q ' export "$@"); sc_rotate_jellyfin NEWPW"); echo "$r env=$(env_get JELLYFIN_ADMIN_PASSWORD)"; }
[[ "$(jf X=1)" == "rc=0 env=NEWPW" ]] || fail_ "jellyfin: taken and proven: .env holds the new one: $(jf X=1)"; pass
[[ "$(jf OFF=1)" == "rc=0 env=OLDPW" ]] && grep -q skipped "$T/out" || fail_ "jellyfin off: skipped, unchanged: $(jf OFF=1)"; pass
[[ "$(jf JF_OLD=no)" == "rc=1 env=OLDPW" && "$(calls)" == "" ]] || fail_ "jellyfin: the stored login refused: stops, nothing asked to change: $(jf JF_OLD=no)"; pass
[[ "$(jf JF_CHG=no)" == "rc=1 env=OLDPW" ]] || fail_ "jellyfin: the change refused: .env unchanged: $(jf JF_CHG=no)"; pass
[[ "$(jf JF_NEW=no)" == "rc=1 env=NEWPW" ]] && grep -q 'changed' "$T/out" || fail_ "jellyfin: changed, the new one not proven: .env holds what Jellyfin holds, said: $(jf JF_NEW=no) $(cat "$T/out")"; pass
r=$(jf X=1); grep -q '"CurrentPw":"OLDPW","NewPw":"NEWPW"' "$T/calls" || fail_ "jellyfin: the change names the current password and the new: $(calls)"; pass

# ---- Deluge: its web password over its JSON-RPC ----
DELUGE_JAR=$T/jar
deluge_login() { if [[ "$1" == OLDPW ]]; then [[ "${DL_OLD:-yes}" == yes ]]; else [[ "${DL_NEW:-yes}" == yes ]]; fi; }
deluge_rpc() { echo "rpc $1 $2" >> "$T/calls"; [[ "${DL_CHG:-yes}" == yes ]] || { echo "refused"; return 1; }; echo true; }
dl() { fresh DELUGE_PASSWORD=OLDPW; r=$(run "$(printf '%q ' export "$@"); sc_rotate_deluge NEWPW"); echo "$r env=$(env_get DELUGE_PASSWORD) $(calls | sed 's/rpc auth.change_password \[[^]]*\]/change/')"; }
[[ "$(dl X=1)" == "rc=0 env=NEWPW change,follow deluge" ]] || fail_ "deluge: taken and proven: stored, every copy follows: $(dl X=1)"; pass
[[ "$(dl OFF=1)" == "rc=0 env=OLDPW " ]] || fail_ "deluge off: skipped, unchanged: $(dl OFF=1)"; pass
[[ "$(dl DL_OLD=no)" == "rc=1 env=OLDPW " ]] || fail_ "deluge: the stored password refused: stops, nothing changed: $(dl DL_OLD=no)"; pass
[[ "$(dl DL_CHG=no)" == "rc=1 env=OLDPW change" ]] || fail_ "deluge: the change refused: .env unchanged, nobody follows: $(dl DL_CHG=no)"; pass
[[ "$(dl DL_NEW=no)" == "rc=1 env=NEWPW change" ]] && grep -q 'changed' "$T/out" || fail_ "deluge: changed, the new one not proven: .env holds what Deluge holds, said: $(dl DL_NEW=no) $(cat "$T/out")"; pass

# ---- qBittorrent: its Web UI login, re-signed in as the proof ----
qb_login() { [[ "$2" == OLDPW && "${QB_OLD:-yes}" == yes ]]; }
qb_api() { echo "api $1" >> "$T/calls"; [[ "${QB_SET:-yes}" == yes ]]; }
qb_login_new() { [[ "$2" == NEWPW && "${QB_NEW:-yes}" == yes ]]; }
qb() { fresh QBITTORRENT_USER=admin QBITTORRENT_PASSWORD=OLDPW; r=$(run "$(printf '%q ' export "$@"); sc_rotate_qbit newuser NEWPW"); echo "$r env=$(env_get QBITTORRENT_USER)/$(env_get QBITTORRENT_PASSWORD) $(calls)"; }
[[ "$(qb X=1)" == "rc=0 env=newuser/NEWPW api /app/setPreferences,follow qbittorrent" ]] || fail_ "qbittorrent: taken and proven: both stored, every copy follows: $(qb X=1)"; pass
[[ "$(qb OFF=1)" == "rc=0 env=admin/OLDPW " ]] || fail_ "qbittorrent off: skipped, unchanged: $(qb OFF=1)"; pass
[[ "$(qb QB_OLD=no)" == "rc=1 env=admin/OLDPW " ]] || fail_ "qbittorrent: the stored login refused: stops, nothing changed: $(qb QB_OLD=no)"; pass
[[ "$(qb QB_NEW=no QB_SET=no)" == "rc=1 env=admin/OLDPW api /app/setPreferences" ]] && grep -q unchanged "$T/out" || fail_ "qbittorrent: the write refused, the new login does not sign in: .env unchanged, nobody follows: $(qb QB_NEW=no QB_SET=no)"; pass
[[ "$(qb QB_NEW=no)" == "rc=1 env=newuser/NEWPW api /app/setPreferences" ]] && grep -q 'took the new credentials' "$T/out" || fail_ "qbittorrent: the write taken, the new login not proven: .env holds what it took, said: $(qb QB_NEW=no)"; pass

# ---- Dispatcharr: its admin, changed signed in with the old one ----
dsp_login() { if [[ "$2" == OLDPW ]]; then [[ "${DS_OLD:-yes}" == yes ]] && echo tok || { echo "refused"; return 1; }; else [[ "${DS_NEW:-yes}" == yes ]]; fi; }
dsp_api() { echo "api $1 $2" >> "$T/calls"; [[ "${DS_CHG:-yes}" == yes ]]; }
ds() { fresh DISPATCHARR_ADMIN_USER=admin DISPATCHARR_ADMIN_PASSWORD=OLDPW; r=$(run "$(printf '%q ' export "$@"); sc_rotate_dispatcharr NEWPW"); echo "$r env=$(env_get DISPATCHARR_ADMIN_PASSWORD)"; }
[[ "$(ds X=1)" == "rc=0 env=NEWPW" ]] || fail_ "dispatcharr: taken and proven: stored: $(ds X=1)"; pass
[[ "$(ds OFF=1)" == "rc=0 env=OLDPW" ]] || fail_ "dispatcharr off: skipped: $(ds OFF=1)"; pass
[[ "$(ds DS_OLD=no)" == "rc=1 env=OLDPW" ]] || fail_ "dispatcharr: the stored login refused: unchanged: $(ds DS_OLD=no)"; pass
[[ "$(ds DS_CHG=no)" == "rc=1 env=OLDPW" ]] || fail_ "dispatcharr: the change refused: unchanged: $(ds DS_CHG=no)"; pass
[[ "$(ds DS_NEW=no)" == "rc=1 env=NEWPW" ]] || fail_ "dispatcharr: changed, not proven: .env holds the new one: $(ds DS_NEW=no)"; pass
fresh DISPATCHARR_ADMIN_USER=admin; [[ "$(run 'sc_rotate_dispatcharr NEWPW')" == rc=1 && "$(env_get DISPATCHARR_ADMIN_PASSWORD)" == "" ]] || fail_ "dispatcharr: no admin stored: stops"; pass

# ---- Audiobookshelf: its root account (abs_root_rotate has its own test) ----
ab() { fresh; r=$(run "$(printf '%q ' export "$@"); abs_root_rotate() { echo \"root \$1\" >> \"\$T/calls\"; [[ \"\${AB:-yes}\" == yes ]]; }; sc_rotate_audiobookshelf NEWPW"); echo "$r $(calls | sed 's/NEWPW/new/')"; }
[[ "$(ab X=1)" == "rc=0 root new" ]] || fail_ "audiobookshelf: root's password rotated: $(ab X=1)"; pass
[[ "$(ab AB=no)" == "rc=1 root new" ]] || fail_ "audiobookshelf: refused: the run stops: $(ab AB=no)"; pass
[[ "$(ab OFF=1)" == "rc=0 " ]] || fail_ "audiobookshelf off: skipped: $(ab OFF=1)"; pass

# ---- Traefik: its dashboard password, into the config it watches ----
traefik_gen() { echo gen >> "$T/calls"; [[ "${TG:-yes}" == yes ]]; }
tr_() { fresh "$@"; r=$(run "$(printf '%q ' export "${EXTRA[@]}"); sc_rotate_traefik NEWPW"); echo "$r env=$(env_get TRAEFIK_DASH_PASSWORD) $(calls)"; }
EXTRA=(X=1); [[ "$(tr_ TRAEFIK_DASH_USER=ops TRAEFIK_DASH_PASSWORD=OLDPW)" == "rc=0 env=NEWPW gen" ]] || fail_ "traefik: stored, its config regenerated: $(tr_ TRAEFIK_DASH_USER=ops TRAEFIK_DASH_PASSWORD=OLDPW)"; pass
EXTRA=(X=1); [[ "$(tr_ TRAEFIK_DASH_PASSWORD=OLDPW)" == "rc=0 env=OLDPW " ]] && grep -q 'never configured' "$T/out" || fail_ "traefik: no dashboard set up: skipped, nothing written: $(tr_ TRAEFIK_DASH_PASSWORD=OLDPW)"; pass
EXTRA=(OFF=1); [[ "$(tr_ TRAEFIK_DASH_USER=ops TRAEFIK_DASH_PASSWORD=OLDPW)" == "rc=0 env=OLDPW " ]] || fail_ "traefik off: skipped"; pass
EXTRA=(TG=no); r=$(W_FAILS=0; tr_ TRAEFIK_DASH_USER=ops TRAEFIK_DASH_PASSWORD=OLDPW); grep -q 'regeneration failed' "$T/out" || fail_ "traefik: the config not regenerated: said: $r"; pass

# ---- Transmission: its login, applied by recreating it ----
DC() { echo "DC $*" >> "$T/calls"; [[ "${TR_DC:-yes}" == yes ]]; }
http_ready() { [[ "${TR_UP:-yes}" == yes ]]; }
transmission_url() { echo http://t; }
transmission_login_live() { [[ "$(env_get TRANSMISSION_PASSWORD)" == NEWPW && "${TR_LIVE:-yes}" == yes ]]; }
traefik_ensure() { echo ensure >> "$T/calls"; }
tm() { fresh TRANSMISSION_USER=ops TRANSMISSION_PASSWORD=OLDPW; r=$(run "$(printf '%q ' export "$@"); sc_rotate_transmission NEWPW"); echo "$r env=$(env_get TRANSMISSION_PASSWORD) $(calls)"; }
[[ "$(tm X=1)" == "rc=0 env=NEWPW DC up -d transmission,ensure,follow transmission" ]] || fail_ "transmission: recreated, proven, Traefik's copy and every other follow: $(tm X=1)"; pass
[[ "$(tm OFF=1)" == "rc=0 env=OLDPW " ]] || fail_ "transmission off: skipped: $(tm OFF=1)"; pass
[[ "$(tm TR_DC=no)" == "rc=1 env=NEWPW DC up -d transmission" ]] && grep -q 'apply with: ./mediastack.sh up' "$T/out" || fail_ "transmission: the recreate failed: .env holds the new one, up applies it, said: $(tm TR_DC=no)"; pass
[[ "$(tm TR_LIVE=no)" == "rc=1 env=NEWPW DC up -d transmission" ]] || fail_ "transmission: the new one not taken: stops before anyone follows: $(tm TR_LIVE=no)"; pass
fresh TRANSMISSION_PASSWORD=OLDPW; [[ "$(run 'sc_rotate_transmission NEWPW')" == rc=1 && "$(env_get TRANSMISSION_PASSWORD)" == OLDPW ]] || fail_ "transmission: no login set up yet: stops, nothing written"; pass

echo "OK sc-rotate: $checks checks"
