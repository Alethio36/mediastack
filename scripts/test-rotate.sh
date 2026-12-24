#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-rotate.sh — rotate-secrets' rules (docs/design-rotate.md):
#   * a secret compose carries moves all-or-nothing: proven on its new value,
#     or put back on its old one and proven there, or the run is told it is
#     stuck — and the journal holds it while it is in flight, never after
#   * no value is ever printed
#   * a rotation that never finished is refused until the stack is put back,
#     and doctor names it; one that stopped between secrets is not in flight
#   * the closing warning: framed at one width, a line per cost that leaves
#     work outside the stack, the outside secrets this install holds
#   * Meilisearch's key is proven by the new one taken and the old refused
#   * coverage: every secret the scripts write (env.tsv, writer script) is
#     rotated, a login (set-credentials), or named in ROTATE_NOT with why
#   * every cost tag a service uses has its words; a key is proven by the new
#     one opening and the old refused
#   * the keys outside authentik: an owner that makes its own (the arrs,
#     Seerr, Cleanuparr) is unchanged when it refuses, held when it took the
#     change but is not proven; Jellyfin's old key goes only once the new one
#     opens; Bazarr's and LazyLibrarian's go back when not taken; the arrs
#     before Prowlarr
#   * the portal: several secrets held in flight together; its API token
#     unchanged when the new key is refused; its settings (the database
#     password first) all new when proven, all back when not, held when
#     neither; every session ended and checked gone
#   * the verb end to end, at a terminal: anything but ROTATE changes nothing;
#     each secret in order after a restore point; one put back fails the run
#     and the rest go on; one stuck stops it there, the journal kept; then
#     wire, its verify and doctor — a failure in either fails the run
#   * Cleanuparr's own key, Meilisearch's and gluetun's through rotate_env,
#     the portal's dispatcher and akadmin, its settings' proof step by step,
#     the database password on stdin, a token's key as JSON
#
#   scripts/test-rotate.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status
# shellcheck source=scripts/testlib.sh
source scripts/testlib.sh   # as_run: the code under test as a run runs it


LOCAL_DIR=$T/local; ROTATE_DIR=$LOCAL_DIR/rotate; ROTATE_JOURNAL=$ROTATE_DIR/journal
repo_owned() { :; }; load_env() { :; }
env_get() { sed -n "s/^$1=//p" "$T/env" 2>/dev/null; }
env_set() { sed -i "/^$1=/d" "$T/env"; echo "$1=$2" >> "$T/env"; }

# ---- one secret, all-or-nothing ----
re() { # re PROVES-NEW PROVES-OLD -> "rc=N env=VALUE inflight=NAME" (and the output in $T/out)
    ( echo "K=OLDVALUE" > "$T/env"; rotate_journal_start 20261113-120000
      rotate_up() { :; }
      prove() { if [[ "$1" == NEWVALUE ]]; then [[ "$PN" == yes ]]; else [[ "$PO" == yes ]]; fi; }
      PN=$1 PO=$2; rc=0; rotate_env K NEWVALUE prove > "$T/out" 2>&1 || rc=$?
      echo "rc=$rc env=$(env_get K) inflight=$(rotate_inflight)" )
}
[[ "$(re yes yes)" == "rc=0 env=NEWVALUE inflight=" ]] || fail_ "proven on the new value: kept, nothing in flight: $(re yes yes)"; pass
[[ "$(re no yes)" == "rc=1 env=OLDVALUE inflight=" ]] || fail_ "the new one not proven: back on the old, nothing in flight: $(re no yes)"; pass
[[ "$(re no no)" == "rc=2 env=OLDVALUE inflight=K" ]] || fail_ "neither proven: stuck, the journal still holds it: $(re no no)"; pass
re no no >/dev/null; ! grep -qE 'OLDVALUE|NEWVALUE' "$T/out" || fail_ "a value was printed: $(cat "$T/out")"; pass
[[ "$(stat -c %a "$ROTATE_JOURNAL")" == 600 && "$(stat -c %a "$ROTATE_DIR")" == 700 ]] \
    || fail_ "the journal holds values: 0600 in a 0700 folder"; pass
[[ "$(rotate_journal_point)" == 20261113-120000 ]] || fail_ "the journal keeps the run's restore point"; pass

# ---- a rotation that never finished ----
rotate_journal_start 20261113-120000; rotate_journal_hold K a b
as_run cmd_rotate_secrets </dev/null; r="$OUT"$'\n'"rc=$RC"
[[ "$r" == *"K was in flight"*"restore --all --from 20261113-120000"*"rc=1" ]] || fail_ "in flight: refused, the way back named: $r"; pass
D_FAILS=0; r=$(run_unfinished() { :; }; _doctor_runs 2>&1)
[[ "$r" == *"a rotation never finished: K"* ]] || fail_ "doctor names a rotation in flight: $r"; pass
rotate_journal_release
[[ -z "$(rotate_inflight)" ]] || fail_ "settled between secrets: nothing in flight"; pass
as_run cmd_rotate_secrets </dev/null; r="$OUT"$'\n'"rc=$RC"
[[ "$r" == *"interactive"*"rc=1" ]] || fail_ "stopped between secrets is no refusal; no terminal is: $r"; pass

# ---- the closing warning ----
echo "CF_DNS_API_TOKEN=x" > "$T/env"
r=$(logins_list() { :; }; rotate_box_lines search)
[[ "$r" == *"Nothing outside the stack held these"* ]] || fail_ "a cost with nothing to do outside: said so: $r"; pass
[[ "$r" == *"Cloudflare's DNS token"* && "$r" != *"tunnel"* && "$r" != *"VPN's key"* ]] \
    || fail_ "the outside secrets this install holds, and only those: $r"; pass
C_YLW=""; C_BLD=""; C_RST=""
w=$(rotate_box "• a line — with dashes" --- "$(printf 'word %.0s' $(seq 1 40))" | while IFS= read -r l; do LC_ALL=C.UTF-8; echo "${#l}"; done | sort -u)
[[ "$(wc -l <<<"$w")" == 1 ]] || fail_ "every line of the frame is one width (long lines fold): $w"; pass

# ---- Meilisearch's key ----
mk() { ( meili_key_code() { case "$1" in NEW) echo "$A" ;; OLD) echo "$B" ;; esac; }; sleep() { :; }
         A=$1 B=$2; meili_key_proven NEW OLD >/dev/null 2>&1; echo $? ) }
[[ "$(mk 200 403)" == 0 ]] || fail_ "meilisearch: new taken, old refused: proven"; pass
[[ "$(mk 200 200)" == 1 ]] || fail_ "meilisearch: the old still taken: not proven"; pass
[[ "$(mk 403 403)" == 1 ]] || fail_ "meilisearch: the new refused: not proven"; pass
[[ "$(svc_enabled() { return 1; }; meilisearch_secrets)" == "" ]] || fail_ "meilisearch off: nothing to rotate"; pass
[[ "$(svc_enabled() { :; }; meilisearch_secrets)" == $'MEILI_MASTER_KEY\tsearch' ]] || fail_ "meilisearch on: its key, tagged search"; pass

# ---- slice 2: the keys outside authentik ----
http_ready() { :; }   # each rotator's readiness wait: up, unless a check says otherwise
for t in $(grep -hoE "printf '[^']*\\\\t[a-z,-]*\\\\n'" services/*/*.sh | sed -n "s/.*\\\\t\([a-z,-]*\)\\\\n'/\1/p" | tr ',' '\n' | sort -u); do
    [[ -n "${ROTATE_COSTS[$t]+x}" && -n "${ROTATE_AFTER[$t]+x}" ]] || fail_ "the cost tag '$t' has no words in ROTATE_COSTS and ROTATE_AFTER"
done; pass
[[ "$(printf '%s\n' "${!ROTATE_COSTS[@]}" | sort | paste -sd' ' -)" == "$(printf '%s\n' "${!ROTATE_AFTER[@]}" | sort | paste -sd' ' -)" ]] \
    || fail_ "every cost tag has its words both before the run and after it"; pass
[[ "$(svc_enabled() { :; }; signin_is() { [[ "$1" == wizarr ]]; }; env_get() { echo k; }; jellyfin_secrets | cut -f2)" == wizarr-jellyfin ]] \
    || fail_ "jellyfin with Wizarr on: its key carries the Wizarr cost"; pass
sleep() { :; }
rp() { ( rotate_http_code() { case "$2" in *NEW) echo "$A" ;; *OLD) echo "$B" ;; esac; }; A=$1 B=$2; rotate_proven x u "H: NEW" "H: OLD" >/dev/null 2>&1; echo $? ); }
[[ "$(rp 200 401)" == 0 && "$(rp 200 403)" == 0 ]] || fail_ "the new one opens, the old one is refused: proven"; pass
[[ "$(rp 200 200)" == 1 && "$(rp 401 401)" == 1 && "$(rp 200 000)" == 1 ]] || fail_ "the old one still opens, the new one refused, or no answer: not proven"; pass

ar() { # ar RESET(ok|no) KEY-AFTER OLD-CODE NEW-CODE -> "rc=N inflight=X"
    ( echo "point	p" > "$ROTATE_JOURNAL"
      arr_key() { if [[ -f "$T/reset" ]]; then echo "$KA"; else echo OLDK; fi; }
      arr_url() { echo http://a; }; arr_apiver() { echo v3; }
      api() { [[ "$RS" == ok ]] && touch "$T/reset"; [[ "$RS" == ok ]]; }
      rotate_http_code() { case "$2" in *OLDK) echo "$OC" ;; *) echo "$NC" ;; esac; }
      rm -f "$T/reset"; RS=$1 KA=$2 OC=$3 NC=$4; rc=0; arr_secret_rotate "sonarr API key" >/dev/null 2>&1 || rc=$?
      echo "rc=$rc inflight=$(rotate_inflight)" )
}
[[ "$(ar no OLDK 200 200)" == "rc=1 inflight=" ]] || fail_ "arr: the reset refused: unchanged, nothing in flight: $(ar no OLDK 200 200)"; pass
[[ "$(ar ok NEWK 401 200)" == "rc=0 inflight=" ]] || fail_ "arr: a new key, proven: done: $(ar ok NEWK 401 200)"; pass
[[ "$(ar ok OLDK 200 200)" == "rc=1 inflight=" ]] || fail_ "arr: the reset took but the key stayed and still opens: kept: $(ar ok OLDK 200 200)"; pass
[[ "$(ar ok OLDK 401 401)" == "rc=2 inflight=sonarr API key" ]] || fail_ "arr: no new key, the old refused: stuck, held: $(ar ok OLDK 401 401)"; pass
[[ "$(ar ok NEWK 200 200)" == "rc=2 inflight=sonarr API key" ]] || fail_ "arr: the old key still opens after the reset: stuck, held: $(ar ok NEWK 200 200)"; pass
r=$(arr_instances() { echo radarr sonarr; }; svc_enabled() { :; }; arr_secrets | cut -f1 | paste -sd, -)
[[ "$r" == "radarr API key,sonarr API key,prowlarr API key" ]] || fail_ "the arrs first, Prowlarr last: $r"; pass

jf() { # jf NEW-OPENS(yes|no) -> "rc=N env=K calls"
    ( echo "JELLYFIN_API_KEY=JOLD" > "$T/env"; echo "point	p" > "$ROTATE_JOURNAL"; rm -f "$T/c"
      jf_url() { echo http://j; }; jf_code() { echo 200; }; svc_enabled() { return 1; }
      jf_api() { echo "$1 $2 $3" >> "$T/c"; [[ "$1 $2" == "GET /Auth/Keys" ]] && echo '{"Items":[{"AppName":"mediastack","AccessToken":"JOLD"},{"AppName":"mediastack","AccessToken":"JNEW"}]}'; return 0; }
      rotate_http_code() { case "$2" in *JNEW*) [[ "$NO" == yes ]] && echo 200 || echo 401 ;; *) echo 401 ;; esac; }
      NO=$1; rc=0; jellyfin_secret_rotate >/dev/null 2>&1 || rc=$?
      echo "rc=$rc env=$(env_get JELLYFIN_API_KEY) $(grep DELETE "$T/c" | paste -sd, -)" )
}
[[ "$(jf yes)" == "rc=0 env=JNEW DELETE /Auth/Keys/JOLD JNEW" ]] || fail_ "jellyfin: the new key opens: stored, the old one deleted with it: $(jf yes)"; pass
[[ "$(jf no)" == "rc=1 env=JOLD DELETE /Auth/Keys/JNEW JOLD" ]] || fail_ "jellyfin: the new key does not open: it is deleted, the old kept: $(jf no)"; pass

sr() { # sr CODE -> "rc=N env=K"
    ( echo "SEERR_API_KEY=SOLD" > "$T/env"; echo "point	p" > "$ROTATE_JOURNAL"
      seerr_url() { echo http://s; }; scurl() { printf '{"apiKey":"SNEW"}\n%s' "$C"; }
      rotate_proven() { :; }; C=$1; rc=0; seerr_secret_rotate >/dev/null 2>&1 || rc=$?
      echo "rc=$rc env=$(env_get SEERR_API_KEY)" )
}
[[ "$(sr 200)" == "rc=0 env=SNEW" ]] || fail_ "seerr: regenerated: .env takes it: $(sr 200)"; pass
[[ "$(sr 403)" == "rc=1 env=SOLD" ]] || fail_ "seerr: the regenerate refused: unchanged: $(sr 403)"; pass

qr() { # qr ROTATE(ok|no|same) PROVEN(0|1) -> "rc=N env=K given=G inflight=X"
    ( printf 'QBITTORRENT_API_KEY=QOLD\nQBITTORRENT_USER=u\nQBITTORRENT_PASSWORD=p\n' > "$T/env"; echo "point	p" > "$ROTATE_JOURNAL"
      STATE_DIR=$T/qstate; state_set role-key-given-qbittorrent "sonarr prowlarr"
      http_ready() { :; }; qb_login() { :; }; R=$1; P=$2
      qb_post() { case "$R" in ok) echo '{"apiKey":"QNEW"}' ;; same) echo '{"apiKey":"QOLD"}' ;; *) echo Forbidden; return 1 ;; esac; }
      rotate_proven() { echo "$3|$4" > "$T/qproof"; return "$P"; }
      rc=0; qbittorrent_secret_rotate >/dev/null 2>&1 || rc=$?
      echo "rc=$rc env=$(env_get QBITTORRENT_API_KEY) given=$(state_get role-key-given-qbittorrent) inflight=$(rotate_inflight)" )
}
[[ "$(qr ok 0)" == "rc=0 env=QNEW given= inflight=" ]] || fail_ "qbittorrent: rotated, proven: .env takes it, every client takes it again: $(qr ok 0)"; pass
[[ "$(cat "$T/qproof")" == "Authorization: Bearer QNEW|Authorization: Bearer QOLD" ]] || fail_ "qbittorrent: proven with its Bearer header: $(cat "$T/qproof")"; pass
[[ "$(qr no 0)" == "rc=1 env=QOLD given=sonarr prowlarr inflight=" ]] || fail_ "qbittorrent: the rotate refused: unchanged: $(qr no 0)"; pass
[[ "$(qr same 0)" == "rc=2 env=QOLD given=sonarr prowlarr inflight=QBITTORRENT_API_KEY" ]] || fail_ "qbittorrent: no new key in its answer: stuck, held: $(qr same 0)"; pass
[[ "$(qr ok 1)" == "rc=2 env=QNEW given= inflight=QBITTORRENT_API_KEY" ]] || fail_ "qbittorrent: the new key not proven: stuck, held: $(qr ok 1)"; pass
[[ "$(svc_enabled() { :; }; env_get() { echo k; }; qbittorrent_secrets)" == "QBITTORRENT_API_KEY	" ]] || fail_ "qbittorrent on, with a key: its key, no cost"; pass
[[ "$(svc_enabled() { :; }; env_get() { :; }; qbittorrent_secrets)" == "" ]] || fail_ "qbittorrent without a key yet: nothing to rotate"; pass

bz() { ( echo "point	p" > "$ROTATE_JOURNAL"; bazarr_key() { echo BOLD; }; arr_url() { echo http://b; }; scurl() { echo "$C"; }
         rotate_proven() { :; }; C=$1; rc=0; bazarr_secret_rotate >/dev/null 2>&1 || rc=$?; echo "rc=$rc inflight=$(rotate_inflight)" ); }
[[ "$(bz 204)" == "rc=0 inflight=" && "$(bz 400)" == "rc=1 inflight=" ]] || fail_ "bazarr: taken -> done; refused -> unchanged: $(bz 204) / $(bz 400)"; pass

ll() { # ll NEW-TAKES -> "rc=N" and the keys written, in order
    ( echo "point	p" > "$ROTATE_JOURNAL"; rm -f "$T/c"; ll_key() { echo LOLD; }
      ll_api_enable() { echo "$1" >> "$T/c"; }
      ll_key_takes() { if [[ "$1" == LOLD ]]; then [[ "$NT" != yes ]]; else [[ "$NT" == yes ]]; fi; }
      NT=$1; rc=0; lazylibrarian_secret_rotate >/dev/null 2>&1 || rc=$?; echo "rc=$rc $(sed 's/^[0-9a-f]\{32\}$/NEW/' "$T/c" | paste -sd, -)" )
}
[[ "$(ll yes)" == "rc=0 NEW" ]] || fail_ "lazylibrarian: the new key taken, the old refused: done: $(ll yes)"; pass
[[ "$(ll no)" == "rc=1 NEW,LOLD" ]] || fail_ "lazylibrarian: the new key not taken: the old one written back: $(ll no)"; pass

r=$(svc_cname() { echo g; }; sudo() { printf 'Connecting to 127.0.0.1:8008\n  HTTP/1.1 401 Unauthorized\n'; }; gluetun_control_code K)
[[ "$r" == 401 ]] || fail_ "gluetun: the control server's code read from wget's headers: $r"; pass
r=$(svc_cname() { echo g; }; sudo() { return 1; }; gluetun_control_code K)
[[ "$r" == "" ]] || fail_ "gluetun: no answer reads as none, never a code: $r"; pass

# an app still starting (after the restore point's restart) is waited for; never answering, nothing changes
r=$( ( echo "point	p" > "$ROTATE_JOURNAL"; rm -f "$T/c"; http_ready() { return 1; }; bazarr_key() { echo BOLD; }; arr_url() { echo http://b; }
       scurl() { echo POST >> "$T/c"; echo 204; }; rc=0; bazarr_secret_rotate >/dev/null 2>&1 || rc=$?; echo "rc=$rc posts=$( { cat "$T/c" 2>/dev/null || true; } | wc -l)" ) )
[[ "$r" == "rc=1 posts=0" ]] || fail_ "an app that never answers: kept, nothing sent: $r"; pass
for f in jellyfin_secret_rotate arr_secret_rotate seerr_secret_rotate cleanuparr_secret_rotate bazarr_secret_rotate lazylibrarian_secret_rotate; do
    declare -f "$f" | grep 'http_ready' >/dev/null || fail_ "$f asks its app without waiting for it to be up"
done; pass
# LazyLibrarian answers a wrong key with JSON too: only Success true is its own (found live)
lk() { ( ll_url() { echo http://l; }; scurl() { echo "$A"; }; A=$1; ll_key_takes K && echo takes || echo refused ); }
[[ "$(lk '{"Success": true, "current_version": "x"}')" == takes ]] || fail_ "lazylibrarian: its own key: taken"; pass
[[ "$(lk '{"Success": false, "Data": "", "Error": {"Code": 401, "Message": "Incorrect API key"}}')" == refused ]] || fail_ "lazylibrarian: a wrong key's JSON: refused"; pass
[[ "$(lk '')" == refused ]] || fail_ "lazylibrarian: no answer: refused"; pass
declare -f ll_api_enable | grep 'll_key_wait "$key"' >/dev/null && declare -f ll_key_wait | grep "jq -e '.Success == true'" >/dev/null \
    || fail_ "ll_api_enable proves the key it wrote, not any JSON answer"; pass

# ---- slice 3: the portal ----
rotate_journal_start p; rotate_journal_hold A a1 a2 B b1 b2
[[ "$(rotate_inflight)" == "A B" ]] || fail_ "several secrets held together are all named in flight: $(rotate_inflight)"; pass
r=$(svc_enabled() { :; }; env_get() { [[ "$1" == AUTHENTIK_LDAP_TOKEN ]] && echo t; return 0; }; authentik_secrets | cut -f1,2 | paste -sd'|' -)
[[ "$r" == $'AUTHENTIK_API_TOKEN\t|AUTHENTIK_ADMIN_PASSWORD\takadmin|AUTHENTIK_LDAP_TOKEN\t|authentik\'s settings\tportal' ]] || fail_ "the portal's secrets, in order: $r"; pass
r=$(svc_enabled() { :; }; env_get() { :; }; authentik_secrets | grep "^authentik's settings" | cut -f3)
[[ "$r" == AUTHENTIK_SECRET_KEY,AUTHENTIK_DB_PASSWORD,AUTHENTIK_LDAP_BIND_PASSWORD,AUTHENTIK_ABS_CLIENT_SECRET,AUTHENTIK_KAVITA_CLIENT_SECRET,AUTHENTIK_CLEANUPARR_CLIENT_SECRET ]] \
    || fail_ "the portal's settings name the .env keys they cover: $r"; pass
r=$(svc_enabled() { :; }; env_get() { :; }; authentik_secrets | cut -f1 | paste -sd'|' -)
[[ "$r" != *LDAP_TOKEN* ]] || fail_ "no LDAP outpost token yet: not listed"; pass

at() { # at SET-KEY(ok|no) -> "rc=N env=K"
    ( echo "AUTHENTIK_API_TOKEN=TOLD" > "$T/env"; rotate_journal_start p
      ak_token_set_key() { [[ "$SK" == ok ]]; }; rotate_proven() { :; }; authentik_url() { echo http://a; }
      SK=$1; rc=0; authentik_rotate_api_token >/dev/null 2>&1 || rc=$?; echo "rc=$rc env=$(env_get AUTHENTIK_API_TOKEN | cut -c1-4)" )
}
[[ "$(at no)" == "rc=1 env=TOLD" ]] || fail_ "API token: the new key refused: unchanged: $(at no)"; pass
[[ "$(at ok)" != *TOLD* && "$(at ok)" == rc=0* ]] || fail_ "API token: a new key taken: .env follows: $(at ok)"; pass

as() { # as DB-SET(ok|no) NEW-PROVEN(yes|no) OLD-PROVEN(yes|no) -> "rc=N secretkey=old|new dbset=calls"
    ( : > "$T/env"; for k in AUTHENTIK_SECRET_KEY AUTHENTIK_DB_PASSWORD AUTHENTIK_LDAP_BIND_PASSWORD AUTHENTIK_ABS_CLIENT_SECRET AUTHENTIK_KAVITA_CLIENT_SECRET AUTHENTIK_CLEANUPARR_CLIENT_SECRET; do echo "$k=OLD$k" >> "$T/env"; done
      rotate_journal_start p; rm -f "$T/c"
      ak_db_password_set() { if [[ "$1" == OLD* ]]; then echo old >> "$T/c"; else echo new >> "$T/c"; fi; [[ "$DS" == ok ]]; }
      rotate_up() { :; }
      authentik_settings_proven() { if [[ "$1" == OLD* ]]; then [[ "$OP" == yes ]]; else [[ "$NP" == yes ]]; fi; }
      DS=$1 NP=$2 OP=$3; rc=0; authentik_rotate_settings >/dev/null 2>&1 || rc=$?
      sk=$(env_get AUTHENTIK_SECRET_KEY); [[ "$sk" == OLD* ]] && sk=old || sk=new
      echo "rc=$rc secretkey=$sk dbset=$(paste -sd, "$T/c") inflight=$(rotate_inflight | wc -w)" )
}
[[ "$(as no yes yes)" == "rc=1 secretkey=old dbset=new inflight=0" ]] || fail_ "settings: the database refuses the new password: nothing changed: $(as no yes yes)"; pass
[[ "$(as ok yes yes)" == "rc=0 secretkey=new dbset=new inflight=0" ]] || fail_ "settings: proven: all new: $(as ok yes yes)"; pass
[[ "$(as ok no yes)" == "rc=1 secretkey=old dbset=new,old inflight=0" ]] || fail_ "settings: not proven: the database and .env back on the old: $(as ok no yes)"; pass
[[ "$(as ok no no)" == "rc=2 secretkey=old dbset=new,old inflight=6" ]] || fail_ "settings: neither proven: stuck, all six held: $(as ok no no)"; pass

ss() { # ss LEFT(none|one) -> "rc=N deletes=N"
    ( rm -f "$T/c"; ak_api() { case "$1" in
          GET) if [[ -f "$T/c" && "$LEFT" == one ]]; then echo '{"results":[{"uuid":"s1"}]}'
               elif [[ -f "$T/c" ]]; then echo '{"results":[{"uuid":"s9"}]}'
               else echo '{"results":[{"uuid":"s1"},{"uuid":"s2"}]}'; fi ;;
          DELETE) echo "$2" >> "$T/c" ;;
      esac; }
      LEFT=$1; rc=0; portal_sessions_secret_rotate >/dev/null 2>&1 || rc=$?; echo "rc=$rc deletes=$(wc -l < "$T/c")" )
}
[[ "$(ss none)" == "rc=0 deletes=2" ]] || fail_ "sessions: every one ended (one opened since is not ours to fail on): $(ss none)"; pass
[[ "$(ss one)" == "rc=1 deletes=2" ]] || fail_ "sessions: one still there after its delete: a failure: $(ss one)"; pass
# authentik caps a page at 100 (found live 28 Nov 2026: 100 of 882): a session on page 2 ends too
s2=$( ( rm -f "$T/c"; ak_api() { case "$1 $2" in
          "GET /core/authenticated_sessions/?page=1&page_size=100")
              if [[ -f "$T/c" ]]; then echo '{"results":[]}'; else echo '{"results":[{"uuid":"s1"},{"uuid":"s2"}],"pagination":{"next":2}}'; fi ;;
          "GET /core/authenticated_sessions/?page=2&page_size=100") echo '{"results":[{"uuid":"s3"}]}' ;;
          DELETE*) echo "$2" >> "$T/c" ;;
          *) return 1 ;;
      esac; }
      rc=0; portal_sessions_secret_rotate >/dev/null 2>&1 || rc=$?; echo "rc=$rc ended=$(paste -sd, "$T/c")" ) )
[[ "$s2" == "rc=0 ended=/core/authenticated_sessions/s1/,/core/authenticated_sessions/s2/,/core/authenticated_sessions/s3/" ]] \
    || fail_ "sessions: every page ended, not the first 100: $s2"; pass

# the LDAP outpost's token: proven by authentik hearing from the outpost after its restart,
# not by its container's health (the audit, 26 Nov 2026: healthy says the process runs)
lt() { # lt HEARD(yes|no) -> "rc=N held=N"
    ( rm -f "$T/c"; sleep() { :; }; env_set() { :; }; gen_secret() { echo NEW; }
      env_get() { [[ "$1" == AUTHENTIK_LDAP_TOKEN ]] && echo OLD; return 0; }
      ak_token_set_key() { :; }; rotate_proven() { :; }
      DC() { touch "$T/c"; }   # the outpost restarted
      c_health() { echo healthy; }   # its container would say healthy either way
      ak_api() { case "$2" in
          "/outposts/instances/?name__iexact=mediastack-ldap") echo '{"results":[{"pk":"op-l"}]}' ;;
          "/outposts/instances/op-l/health/")
              if [[ -f "$T/c" && "$HEARD" == yes ]]; then echo '[{"uid":"a","last_seen":"2026-11-26T08:00:00Z"},{"uid":"b","last_seen":"2026-11-26T08:10:00Z"}]'
              elif [[ -f "$T/c" && "$HEARD" == quiet ]]; then echo '[{"uid":"a","last_seen":null}]'
              else echo '[{"uid":"a","last_seen":"2026-11-26T08:00:00Z"}]'; fi ;;
      esac; }
      HEARD=$1; rc=0; authentik_rotate_ldap_token >/dev/null 2>&1 || rc=$?; echo "rc=$rc held=$(rotate_inflight | wc -w)" )
}
[[ "$(lt yes)" == "rc=0 held=0" ]] || fail_ "LDAP token: authentik heard from the restarted outpost: settled: $(lt yes)"; pass
[[ "$(lt no)" == "rc=2 held=1" ]] || fail_ "LDAP token: a healthy container authentik never heard from: not proven, held: $(lt no)"; pass
[[ "$(lt quiet)" == "rc=2 held=1" ]] || fail_ "LDAP token: the old instance gone quiet (last_seen null), no new one: not proven (found live 26 Nov 2026): $(lt quiet)"; pass

# the database's password check goes where a password is asked (found live: loopback is trusted, any password passes)
r=$(declare -f ak_db_password_opens)
[[ "$r" != *127.0.0.1* && "$r" != *localhost* && "$r" != *"::1"* && "$r" == *'svc_cname authentik-db'* ]] \
    || fail_ "the password is proven over the stack network, never loopback"; pass
r=$( ( svc_cname() { echo mediastack-authentik-db; }
       sudo() { cat >/dev/null; echo "$*" > "$T/c"; echo 1; }; ak_db_password_opens pw >/dev/null; cat "$T/c" ) )
[[ "$r" != *pw* && "$r" == *" mediastack-authentik-db" ]] || fail_ "the password goes on stdin, never the command line; the host is its container name: $r"; pass

# the stack's own logins are set-credentials' job: the end names them, with the command
r=$(logins_list() { printf 'x\tU\tP\n'; }; env_get() { :; }; rotate_box_lines search)
[[ "$r" == *"the stack's own logins"*"set-credentials <target|all>"* ]] || fail_ "logins on this install: named under Not rotated, with the command: $r"; pass
r=$(logins_list() { :; }; env_get() { :; }; rotate_box_lines search)
[[ "$r" != *"stack's own logins"* ]] || fail_ "no logins: no line about them: $r"; pass

# ---- the verb, end to end: three stand-in services, wire and doctor a stub entrypoint ----
# (a terminal for it: script(1); ROTATE typed, or not)
mkdir -p "$T/fake"
cat > "$T/fake/mediastack.sh" <<'FAKE'
#!/usr/bin/env bash
echo "${*:-(none)}" >> "$T/verb.calls"
case "$*" in
    wire)            [[ -z "${WIRE_FAILS:-}" ]] || { echo "FAIL x: broken"; exit 1; }; echo "x: API key updated" ;;
    "wire --verify") exit "${VERIFY_RC:-0}" ;;
    doctor)          echo "OK doctor: all checks passed" ;;
esac
FAKE
chmod +x "$T/fake/mediastack.sh"
cat > "$T/verb.sh" <<'VERB'
source "$LIB"
SCRIPT_DIR=$T/fake; LOCAL_DIR=$T/local; ROTATE_DIR=$LOCAL_DIR/rotate; ROTATE_JOURNAL=$ROTATE_DIR/journal
repo_owned() { :; }; load_env() { :; }; maint_lock() { :; }; logins_list() { :; }; env_get() { :; }
backup_take() { echo "backup $1" >> "$T/verb.calls"; }
latest_restore_point() { [[ -n "${NO_POINT:-}" ]] || echo 20261203-120000; }
ROTATE_ORDER=(one two three)
one_secrets()   { [[ -n "${NONE:-}" ]] || printf 'ONE_KEY\tone\n'; }
two_secrets()   { [[ -n "${NONE:-}" ]] || printf 'TWO_KEY\ttwo\n'; }
three_secrets() { [[ -n "${NONE:-}" ]] || printf 'THREE_KEY\tthree\n'; }
one_secret_rotate()   { echo "rotate $1" >> "$T/verb.calls"; return "${RC_ONE:-0}"; }
two_secret_rotate()   { echo "rotate $1" >> "$T/verb.calls"; return "${RC_TWO:-0}"; }
three_secret_rotate() { echo "rotate $1" >> "$T/verb.calls"; return "${RC_THREE:-0}"; }
ROTATE_COSTS+=([one]="cost of one" [two]="cost of two" [three]="cost of three")
ROTATE_AFTER+=([one]="after one" [two]="after two" [three]="after three")
cmd_rotate_secrets
VERB
verb() { # verb TYPED [VAR=VALUE...] -> rc in $rc, the screen in $T/vout, each call in $T/verb.calls
    rm -rf "${T:?}/local" "${T:?}/verb.calls"; touch "$T/verb.calls"
    printf '%s\n' "$1" | env "${@:2}" LIB="$PWD/$lib" T="$T" script -qec "bash $T/verb.sh" /dev/null 2>&1 | tr -d '\r' > "$T/vout"
    rc=${PIPESTATUS[1]}
}
calls() { paste -sd, "$T/verb.calls"; }
verb nope
[[ $rc == 0 && "$(calls)" == "" ]] && grep -q 'Nothing changed' "$T/vout" || fail_ "anything but ROTATE: nothing changed, no restore point (rc=$rc calls=$(calls))"; pass
grep -q 'cost of one' "$T/vout" && grep -q 'cost of three' "$T/vout" && grep -q '3 on this install' "$T/vout" \
    || fail_ "before asking: how many, and every cost: $(cat "$T/vout")"; pass
verb ROTATE
[[ $rc == 0 && "$(calls)" == "backup rotate,rotate ONE_KEY,rotate TWO_KEY,rotate THREE_KEY,wire,wire --verify,doctor" ]] \
    || fail_ "ROTATE: a restore point, each secret in order, then wire, its verify and doctor (rc=$rc calls=$(calls))"; pass
[[ ! -e "$T/local/rotate/journal" ]] && grep -q 'rotated: ONE_KEY TWO_KEY THREE_KEY' "$T/vout" && grep -q 'after two' "$T/vout" \
    || fail_ "a finished run: the journal gone, what rotated named, what it leaves to do said: $(cat "$T/vout")"; pass
verb ROTATE RC_TWO=1
[[ $rc == 1 && "$(calls)" == *"rotate THREE_KEY,wire"* ]] && grep -q 'kept their old value.*TWO_KEY' "$T/vout" && ! grep -q 'after two' "$T/vout" && grep -q 'after three' "$T/vout" \
    || fail_ "one put back: the rest go on, the run fails naming it, its after-words not said (rc=$rc calls=$(calls))"; pass
verb ROTATE RC_TWO=2
[[ $rc == 1 && "$(calls)" == "backup rotate,rotate ONE_KEY,rotate TWO_KEY" && -e "$T/local/rotate/journal" ]] \
    && grep -q 'TWO_KEY is neither' "$T/vout" && grep -q 'restore --all --from 20261203-120000' "$T/vout" \
    || fail_ "one stuck: the run stops there, nothing after it, the journal kept, the way back named (rc=$rc calls=$(calls))"; pass
verb ROTATE NONE=1
[[ $rc == 0 && "$(calls)" == "" ]] && grep -q 'nothing to rotate' "$T/vout" || fail_ "nothing enabled to rotate: said, nothing asked or done (rc=$rc calls=$(calls))"; pass
verb ROTATE NO_POINT=1
[[ $rc == 1 && "$(calls)" == "backup rotate" ]] && grep -q 'no restore point was made' "$T/vout" || fail_ "no restore point: nothing rotated (rc=$rc calls=$(calls))"; pass
verb ROTATE WIRE_FAILS=1
[[ $rc == 1 ]] && grep -q 'wire reported failures' "$T/vout" && grep -q 'FAIL x: broken' "$T/vout" || fail_ "wire fails after the rotation: the run fails, wire's failure shown (rc=$rc)"; pass
verb ROTATE VERIFY_RC=1
[[ $rc == 1 ]] && grep -q 'wire --verify finds drift' "$T/vout" || fail_ "drift after the rotation: the run fails, said (rc=$rc)"; pass

# ---- the rotators no test ran (scripts/coverage.sh, Dec 2026) ----
cu() { # cu REGEN(ok|no|empty) PROVEN(yes|no) -> "rc=N env=K inflight=X"
    ( echo "CLEANUPARR_API_KEY=COLD" > "$T/env"; rotate_journal_start p
      http_ready() { :; }; cup_url() { echo http://c; }; cup_code() { echo 403; }
      cup_api() { case "$RG" in ok) echo '{"apiKey":"CNEW"}' ;; empty) echo '{}' ;; *) return 1 ;; esac; }
      rotate_proven() { [[ "$PV" == yes ]]; }
      RG=$1 PV=$2; rc=0; cleanuparr_secret_rotate >/dev/null 2>&1 || rc=$?; echo "rc=$rc env=$(env_get CLEANUPARR_API_KEY) inflight=$(rotate_inflight)" )
}
[[ "$(cu no yes)" == "rc=1 env=COLD inflight=" ]] || fail_ "cleanuparr: the regenerate refused: unchanged, nothing in flight: $(cu no yes)"; pass
[[ "$(cu ok yes)" == "rc=0 env=CNEW inflight=" ]] || fail_ "cleanuparr: a new key, proven: .env takes it: $(cu ok yes)"; pass
[[ "$(cu ok no)" == "rc=2 env=CNEW inflight=CLEANUPARR_API_KEY" ]] || fail_ "cleanuparr: a new key not proven: stuck, held: $(cu ok no)"; pass
[[ "$(cu empty yes)" == "rc=2 env=COLD inflight=CLEANUPARR_API_KEY" ]] || fail_ "cleanuparr: regenerated with no key in its answer: stuck, held: $(cu empty yes)"; pass
r=$( ( http_ready() { return 1; }; cup_url() { echo http://c; }; cup_api() { echo called; }; rc=0; cleanuparr_secret_rotate 2>&1 || rc=$?; echo "rc=$rc" ) )
[[ "$r" != *called* && "$r" == *rc=1 ]] || fail_ "cleanuparr never up: nothing asked, unchanged: $r"; pass

# compose's secrets: each rotator hands rotate_env its key, a fresh value of its length, a proof that exists
for c in "meilisearch MEILI_MASTER_KEY 44 meili_key_proven" "gluetun GLUETUN_CONTROL_APIKEY 32 gluetun_control_key_proven"; do
    read -r svc key len prove <<<"$c"
    r=$(rotate_env() { echo "$1 ${#2} $3"; }; "${svc}_secret_rotate")
    [[ "$r" == "$key $len $prove" ]] && declare -F "$prove" >/dev/null || fail_ "$svc: rotate_env $key, a new $len-character value, proven by $prove: $r"; pass
done
[[ "$(gen_secret 32)" != "$(gen_secret 32)" ]] || fail_ "a new value each time"; pass
gk() { ( gluetun_control_code() { case "$1" in NEW) echo "$A" ;; OLD) echo "$B" ;; esac; }; sleep() { :; }; A=$1 B=$2; gluetun_control_key_proven NEW OLD >/dev/null 2>&1; echo $? ) }
[[ "$(gk 200 401)" == 0 && "$(gk 200 200)" == 1 && "$(gk 401 401)" == 1 && "$(gk "" 401)" == 1 ]] || fail_ "gluetun: proven only when the new key opens and the old gets 401"; pass

# the portal: its dispatcher, akadmin, its settings' proof, the three helpers
ad() { # ad NAME [READY(yes|no)] -> what ran, and its rc
    ( RD=${2:-yes}; http_ready() { [[ "$RD" == yes ]]; }; authentik_url() { echo http://a; }
      authentik_rotate_api_token() { echo token; }; authentik_rotate_admin() { echo admin; }
      authentik_rotate_ldap_token() { echo ldap; }; authentik_rotate_settings() { echo settings; }
      rc=0; authentik_secret_rotate "$1" 2>&1 || rc=$?; echo "rc=$rc" ) | paste -sd' ' -
}
[[ "$(ad AUTHENTIK_API_TOKEN)" == "token rc=0" && "$(ad AUTHENTIK_ADMIN_PASSWORD)" == "admin rc=0" && "$(ad AUTHENTIK_LDAP_TOKEN)" == "ldap rc=0" && "$(ad "authentik's settings")" == "settings rc=0" ]] \
    || fail_ "authentik: each secret to its rotator: $(ad AUTHENTIK_API_TOKEN) / $(ad "authentik's settings")"; pass
[[ "$(ad AUTHENTIK_API_TOKEN no)" == "rc=1" ]] || fail_ "authentik never up: nothing rotated, kept: $(ad AUTHENTIK_API_TOKEN no)"; pass
[[ "$(ad NOPE)" == *"no rotation for 'NOPE'"*"rc=1" ]] || fail_ "authentik: a name it has no rotation for: refused, kept: $(ad NOPE)"; pass
aa() { # aa TAKES(yes|no) -> "rc=N inflight=X changed=yes|no" (LEAK first when a value was printed)
    ( echo "AUTHENTIK_ADMIN_PASSWORD=AOLD" > "$T/env"; rotate_journal_start p
      authentik_admin_rotate() { [[ "$TK" == yes ]] || return 1; env_set AUTHENTIK_ADMIN_PASSWORD "$1"; }
      TK=$1; rc=0; out=$(authentik_rotate_admin 2>&1) || rc=$?
      now=$(env_get AUTHENTIK_ADMIN_PASSWORD)
      [[ "$out" != *AOLD* && "$out" != *"$now"* ]] || echo LEAK
      echo "rc=$rc inflight=$(rotate_inflight) changed=$([[ "$now" == AOLD ]] && echo no || echo yes)" ) | paste -sd' ' -
}
[[ "$(aa yes)" == "rc=0 inflight= changed=yes" ]] || fail_ "akadmin: authentik took it: settled, .env follows, nothing printed: $(aa yes)"; pass
[[ "$(aa no)" == "rc=1 inflight= changed=no" ]] || fail_ "akadmin: refused: unchanged, nothing in flight: $(aa no)"; pass
mkdir -p "$T/fk"; printf '#!/bin/sh\n[ "$F" != wire ]\n' > "$T/fk/mediastack.sh"; chmod +x "$T/fk/mediastack.sh"
sp() { # sp FAILING-STEP -> rc of authentik_settings_proven with every step holding but that one
    ( export F=$1; sleep() { :; }; authentik_url() { echo http://a; }; rotate_http_code() { echo 200; }; SCRIPT_DIR=$T/fk
      ak_db_password_opens() { if [[ "$1" == NEWDB ]]; then [[ "$F" != newdb ]]; else [[ "$F" == olddb ]]; fi; }
      ak_env_holds() { [[ "$F" != "env-$1" ]]; }
      authentik_applied_by_this_worker() { [[ "$F" != applied ]]; }
      authentik_settings_proven NEWDB OLDDB SK >/dev/null 2>&1; echo $? )
}
[[ "$(sp none)" == 0 ]] || fail_ "authentik's settings: every step holds: proven"; pass
for f in newdb olddb env-authentik env-authentik-worker wire applied; do
    [[ "$(sp "$f")" == 1 ]] || fail_ "authentik's settings: proven although '$f' fails"
done; pass
r=$( ( svc_cname() { echo "c-$1"; }; sudo() { printf 'X=1\nAUTHENTIK_SECRET_KEY=abc\nY=2\n'; }
       ak_env_holds authentik AUTHENTIK_SECRET_KEY abc && echo held; ak_env_holds authentik AUTHENTIK_SECRET_KEY ab && echo prefix
       ak_env_holds authentik AUTHENTIK_SECRET_KEY 'a.c' && echo pattern ) )
[[ "$r" == held ]] || fail_ "ak_env_holds: the exact KEY=VALUE line only, no prefix, no pattern: $r"; pass
( svc_cname() { echo c-authentik-db; }; sudo() { echo "$*" > "$T/args"; cat > "$T/sql"; }; ak_db_password_set NEWPW )
r="$(cat "$T/args") | $(cat "$T/sql")"
[[ "$(cat "$T/args")" == "docker exec -i c-authentik-db psql"* && "$(cat "$T/args")" != *NEWPW* && "$(cat "$T/sql")" == "ALTER ROLE authentik WITH PASSWORD 'NEWPW';" ]] \
    || fail_ "the database password: SQL on stdin, never the command line: $r"; pass
r=$( ( ak_api() { echo "$1 $2 $3" > "$T/ak"; }; ak_token_set_key ak-tok 'k"1'; cat "$T/ak" ) )
[[ "$r" == 'POST /core/tokens/ak-tok/set_key/ {"key":"k\"1"}' ]] || fail_ "a token's new key: POST set_key, the key as JSON (quoted): $r"; pass

# the run's helpers
r=$( ( cmd_up() { echo "step one"; echo "up broke"; return 3; }; rc=0; rotate_up 2>&1 || rc=$?; echo "rc=$rc" ) )
[[ "$r" == *"up failed (exit 3)"*"up broke"*"rc=1" ]] || fail_ "rotate_up: a failed up says its exit and its last lines: $r"; pass
r=$( ( cmd_up() { echo noise; }; rotate_up 2>&1; echo "rc=$?" ) )
[[ "$r" != *noise* && "$r" == *rc=0 ]] || fail_ "rotate_up: a good up is quiet: $r"; pass
[[ "$(scurl() { return 7; }; rotate_http_code http://x "H: 1")" == 000 && "$(scurl() { echo 204; }; rotate_http_code http://x "H: 1")" == 204 ]] \
    || fail_ "rotate_http_code: the code, 000 for no answer"; pass
[[ "$(rotate_tags $'a\tx\tone,two\nb\ty\ttwo\nc\tz\t\nd\tw\tthree')" == $'one\ntwo\nthree' ]] || fail_ "rotate_tags: each tag once, first seen first"; pass

# ---- coverage: every secret the scripts write has a rotator, is a login, or is on ROTATE_NOT ----
covered=$( ( svc_enabled() { :; }; signin_is() { :; }; env_get() { echo set; }; arr_instances() { echo radarr; }
             bazarr_key() { echo k; }; ll_key() { echo k; }
             for st in "${ROTATE_ORDER[@]}"; do "${st}_secrets"; done | awk -F'\t' '{ if ($1 ~ /^[A-Z0-9_]+$/) print $1; n = split($3, a, ","); for (i = 1; i <= n; i++) print a[i] }'
             for f in $(grep -ho '^[a-z0-9_]*_logins()' services/*/*.sh | tr -d '()'); do "$f" | cut -f3; done   # the declarations only (never configure's step)
             for e in "${ROTATE_NOT[@]}"; do echo "${e%%|*}"; done ) | sort -u )
missing=""
for f in lib/env.schema.tsv services/*/env.tsv services/*/providers/*/env.tsv; do
    for k in $(awk -F'\t' '$2 == "secret" && $4 == "script" { print $1 }' "$f"); do
        grep -qx "$k" <<<"$covered" || missing+=" $k ($f)"
    done
done
[[ -z "$missing" ]] || fail_ "secrets the scripts write that nothing rotates — give each a rotator, a login, or a ROTATE_NOT line with why:$missing"; pass
for e in "${ROTATE_NOT[@]}"; do [[ "$e" == *"|"?* ]] || fail_ "ROTATE_NOT says why and what to do: $e"; done; pass
r=$(echo "WIZARR_API_KEY=x" > "$T/env"; logins_list() { :; }; rotate_box_lines search)
[[ "$r" == *"Not rotated:"*"Wizarr's API key"* ]] || fail_ "a stored secret nothing rotates: the end says so, and what to do: $r"; pass

echo "OK rotate: $checks checks"
