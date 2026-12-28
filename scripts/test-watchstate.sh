#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-watchstate.sh — WatchState's own login behind the portal
# (services/watchstate/watchstate.sh, docs/design-logins.md):
#   * watchstate_gate_sync: WATCHSTATE_TRUST_TRAEFIK true while guarded,
#     absent otherwise; nothing written when it already matches
#   * watchstate_gate_login: recreated without the trust, then proven from
#     Traefik's own address; still trusted, silent, or Traefik down: a failure
#   * the compose lines: the trust off unless .env says so, and only ever
#     Traefik's address
#   * its account (watchstate_wire): none (its sign-up open — the checklist,
#     Dec 2026): made as the stack's, its password generated and stored, sent on
#     stdin (never a command line), proven to sign in; one the stack did not make:
#     yours, untouched; the stored one refused: said; then what Traefik's callers
#     meet, proven; doctor: no account is a FAIL; credentials shows the stack's
# Sources the real entrypoint (minus its last line, main "$@"); compose and
# docker are stubs.
#
#   scripts/test-watchstate.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env
AK=yes AUTH=gate
svc_enabled() { case $1 in authentik) [[ $AK == yes ]] ;; watchstate) return 0 ;; *) return 1 ;; esac; }
svc_label()   { case $2 in mediastack.auth) echo "$AUTH" ;; mediastack.port) echo 8080 ;; esac; return 0; }
svc_cname()   { echo "mediastack-$1"; }
svc_url()     { echo "https://watch.example.com"; }
info() { echo ":: $*"; }; ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; wfail() { WIRE_FAILS=$((WIRE_FAILS + 1)); echo "FAIL $*"; }
sleep() { :; }

# ---- watchstate_gate_sync: true while guarded, absent otherwise ----
printf 'MEDIASTACK_GATE_BIND=127.0.0.1:\n' > "$ENV_FILE"
o=$(watchstate_gate_sync); grep -qx 'WATCHSTATE_TRUST_TRAEFIK=true' "$ENV_FILE" && grep -q 'no login of its own for the portal' <<<"$o" \
    || fail_ "guarded: set true, said so: $o $(cat "$ENV_FILE")"; pass
cp "$ENV_FILE" "$T/before"; o=$(watchstate_gate_sync); cmp -s "$ENV_FILE" "$T/before" && [[ -z "$o" ]] || fail_ "guarded, set already: nothing written, nothing said: $o"; pass
o=$(GATE_UNTRUSTED=1 watchstate_gate_sync); ! grep -q '^WATCHSTATE_TRUST_TRAEFIK=' "$ENV_FILE" && grep -q 'its own login again from its next start' <<<"$o" \
    || fail_ "disable authentik (GATE_UNTRUSTED): the key gone, said so: $o $(cat "$ENV_FILE")"; pass
cp "$ENV_FILE" "$T/before"; o=$(AK=no watchstate_gate_sync); cmp -s "$ENV_FILE" "$T/before" && [[ -z "$o" ]] || fail_ "not guarded, absent already: nothing written: $o"; pass
printf 'MEDIASTACK_GATE_BIND=127.0.0.1:\nWATCHSTATE_TRUST_TRAEFIK=false\n' > "$ENV_FILE"
watchstate_gate_sync >/dev/null; grep -qx 'WATCHSTATE_TRUST_TRAEFIK=true' "$ENV_FILE" || fail_ "guarded, a stale false: set true"; pass
AUTH=native; o=$(watchstate_gate_sync); ! grep -q '^WATCHSTATE_TRUST_TRAEFIK=' "$ENV_FILE" || fail_ "moved off the gate: the trust goes: $o"; pass; AUTH=gate

# ---- watchstate_gate_login: its login back, proven from Traefik's address ----
gl() { # gl ANSWER(trusted|asks|none|silent|junk) DCRC TRAEFIK(running|exited) -> "fails=N" ($T/gl: its output, $T/calls)
    ( WIRE_FAILS=0; ANS=$1 DCRC=$2 TS=$3; rm -f "$T/calls"
      printf 'MEDIASTACK_GATE_BIND=127.0.0.1:\nWATCHSTATE_TRUST_TRAEFIK=true\n' > "$ENV_FILE"
      c_state() { [[ $1 == mediastack-traefik ]] && echo "$TS"; }
      DC() { echo "DC $* trust=$(grep -c '^WATCHSTATE_TRUST_TRAEFIK=' "$ENV_FILE")" >> "$T/calls"; return "$DCRC"; }
      sudo() { echo "sudo $*" >> "$T/calls"
               [[ "$*" == "docker exec mediastack-traefik wget -qO- --timeout=5 http://watchstate:8080/v1/api/system/auth/has_user" ]] || return 9
               case $ANS in
                   trusted) echo '{"auto_login":true,"token":"t","oidc_available":false}' ;;
                   asks)    echo '{"oidc_available":false}' ;;
                   none)    : ;;
                   silent)  echo "wget: can't connect to remote host"; return 1 ;;
                   junk)    echo '<html>' ;;
               esac; }
      GATE_UNTRUSTED=1 watchstate_gate_login > "$T/gl" 2>&1; echo "fails=$WIRE_FAILS" )
}
[[ "$(gl asks 0 running)" == "fails=0" ]] && grep -q 'OK watchstate: asks for its own login again' "$T/gl" \
    && [[ "$(sed -n 1p "$T/calls")" == "DC up -d watchstate trust=0" ]] && grep -q 'docker exec mediastack-traefik' "$T/calls" \
    || fail_ "disable: the trust gone before its recreate, then proven from Traefik: $(cat "$T/gl") $(cat "$T/calls")"; pass
[[ "$(gl trusted 0 running)" == "fails=1" ]] && grep -q 'still signs in Traefik.s callers' "$T/gl" && grep -q 'WS_TRUST_LOCAL' "$T/gl" \
    || fail_ "still trusted after its recreate (its own .env): a failure naming the setting: $(cat "$T/gl")"; pass
[[ "$(gl none 0 running)" == "fails=0" ]] && grep -q 'WARN watchstate: it has no account yet' "$T/gl" && grep -q 'https://watch.example.com' "$T/gl" \
    || fail_ "no account yet: a warning with where to make it, not a failure: $(cat "$T/gl")"; pass
[[ "$(gl silent 0 running)" == "fails=1" ]] && grep -q 'did not answer Traefik within' "$T/gl" || fail_ "silent: bounded, then a failure: $(cat "$T/gl")"; pass
[[ "$(gl junk 0 running)" == "fails=1" ]] && grep -q 'unreadable' "$T/gl" || fail_ "an answer that is not its JSON: a failure: $(cat "$T/gl")"; pass
[[ "$(gl asks 1 running)" == "fails=1" ]] && grep -q 'could not recreate it' "$T/gl" || fail_ "its recreate refused: a failure: $(cat "$T/gl")"; pass
[[ "$(gl asks 0 exited)" == "fails=1" ]] && grep -q 'Traefik is not running' "$T/gl" && [[ ! -f "$T/calls" ]] \
    || fail_ "Traefik down: a failure before anything changes: $(cat "$T/gl")"; pass

# ---- the compose lines ----
grep -qF -- '- WS_TRUST_LOCAL=${WATCHSTATE_TRUST_TRAEFIK:-false}' services/watchstate/compose.yml \
    || fail_ "compose: the trust off unless .env says so"; pass
grep -qF -- '- WS_TRUST_LOCAL_NET=${TRAEFIK_BACKEND_ADDRESS:-172.31.250.2}/32' services/watchstate/compose.yml \
    || fail_ "compose: the trust names Traefik's address alone (its default: every private range)"; pass
! grep -q 'WS_TRUST_PROXY' services/watchstate/compose.yml || fail_ "compose: its forwarded-header trust never set (a header could name Traefik)"; pass

# ---- its account ----
wsw() { # wsw HAS(200|204|500) SIGNUP-CODE LOGIN-CODE TRAEFIK-ANSWER ENV-LINES -> "fails=N" ($T/w: output, $T/wc: calls, $T/wb: bodies)
    ( WIRE_FAILS=0; HAS=$1 SU=$2 LI=$3 TA=$4; rm -f "$T/wc" "$T/wb" "$T/made"
      printf 'STACK_USER=ops\n%s' "$5" > "$ENV_FILE"
      wire_gate() { :; }; http_ready() { echo "ready $2 $3" >> "$T/wc"; }; svc_local_url() { echo http://127.0.0.1:8080; }
      c_state() { echo running; }; gen_secret() { echo GENERATED-PW; }
      watchstate_from_traefik() { echo "$TA"; }
      scurl() { local a; for a in "$@"; do [[ "$a" != *GENERATED-PW* && "$a" != *stored-pw* ]] || echo LEAK >> "$T/wc"; done
                echo "scurl $*" >> "$T/wc"
                case "$*" in
                    *has_user*) if [[ -e "$T/made" ]]; then printf '{}\n200'; else printf '\n%s' "$HAS"; fi ;;
                    *signup*) cat >> "$T/wb"; echo >> "$T/wb"; [[ $SU == 201 ]] && : > "$T/made"; printf '\n%s' "$SU" ;;
                    *login*) cat >> "$T/wb"; echo >> "$T/wb"; printf '{"token":"t"}\n%s' "$LI" ;;
                esac; }
      watchstate_wire > "$T/w" 2>&1; echo "fails=$WIRE_FAILS" )
}
o=$(wsw 204 201 200 '{"auto_login":true}' $'WATCHSTATE_TRUST_TRAEFIK=true\n')
[[ "$o" == fails=0 ]] && grep -q "its sign-up was open — its account made, the stack's (ops" "$T/w" && grep -q 'the portal.s people get in without its own login' "$T/w" \
    || fail_ "none: made, proven, then the portal's trust proven: $o $(cat "$T/w")"; pass
[[ "$(sed -n 1p "$T/wb")" == '{"username":"ops","password":"GENERATED-PW"}' ]] && ! grep -q LEAK "$T/wc" && grep -q -- '--data-binary @-' "$T/wc" \
    || fail_ "the password on stdin, never an argument: $(cat "$T/wc") / $(cat "$T/wb")"; pass
o=$( (wsw 204 201 200 '{"auto_login":true}' $'WATCHSTATE_TRUST_TRAEFIK=true\n' >/dev/null; cat "$ENV_FILE") )
grep -qx 'WATCHSTATE_ADMIN_PASSWORD=GENERATED-PW' <<<"$o" && grep -qx 'WATCHSTATE_ADMIN_USER=ops' <<<"$o" || fail_ "stored: the stack's username, the generated password: $o"; pass
o=$(wsw 204 201 200 '{}' $'WATCHSTATE_ADMIN_PASSWORD=stored-pw\n'); [[ "$o" == fails=0 ]] && grep -q '"password":"stored-pw"' "$T/wb" && grep -q 'asks for its own login' "$T/w" \
    || fail_ "none, a password stored from a try before: that one is used; no portal: its own login proven: $(cat "$T/w") $(cat "$T/wb")"; pass
o=$(wsw 204 403 200 '{}' ""); [[ "$o" == fails=1 ]] && grep -q 'making its account was refused (HTTP 403)' "$T/w" || fail_ "its sign-up refused: a failure: $(cat "$T/w")"; pass
o=$(wsw 204 201 401 '{}' ""); [[ "$o" == fails=1 ]] && grep -q 'does not sign in with the password just set' "$T/w" || fail_ "made, but the login refuses it: a failure: $(cat "$T/w")"; pass
o=$(wsw 200 x x '{}' ""); [[ "$o" == fails=0 ]] && grep -q 'has an account the stack did not make — yours' "$T/w" && ! grep -q 'signup\|login' "$T/wc" \
    || fail_ "one of yours: left alone, never signed into: $(cat "$T/w") $(cat "$T/wc")"; pass
o=$(wsw 200 x 200 '{}' $'WATCHSTATE_ADMIN_USER=ops\nWATCHSTATE_ADMIN_PASSWORD=stored-pw\n'); [[ "$o" == fails=0 ]] && grep -q "its account (the stack's) signs in" "$T/w" \
    || fail_ "the stack's: proven to sign in: $(cat "$T/w")"; pass
o=$(wsw 200 x 401 '{}' $'WATCHSTATE_ADMIN_USER=ops\nWATCHSTATE_ADMIN_PASSWORD=stored-pw\n'); [[ "$o" == fails=0 ]] && grep -q 'WARN watchstate: its account no longer takes the stored password' "$T/w" \
    || fail_ "the stack's, its password changed in WatchState: said, not a failure: $(cat "$T/w")"; pass
o=$(wsw 500 x x '{}' ""); [[ "$o" == fails=1 ]] && grep -q 'cannot tell whether it has an account: HTTP 500' "$T/w" || fail_ "unreadable: a failure, nothing made: $(cat "$T/w")"; pass
o=$(wsw 204 201 200 '{}' $'WATCHSTATE_TRUST_TRAEFIK=true\n'); [[ "$o" == fails=1 ]] && grep -q 'still asks the portal.s people for its own login' "$T/w" \
    || fail_ "guarded, but Traefik's callers are asked to sign in: a failure naming up: $(cat "$T/w")"; pass
o=$(wsw 200 x x '{"auto_login":true}' ""); [[ "$o" == fails=1 ]] && grep -q 'no portal guards it' "$T/w" || fail_ "no portal, yet trusted: a failure: $(cat "$T/w")"; pass
# doctor and credentials
d() { ( D_FAILS=0; HAS=$1; svc_local_url() { echo http://x; }; scurl() { printf '\n%s' "$HAS"; }
        d_fail() { D_FAILS=$((D_FAILS + 1)); echo "DFAIL $*"; }; watchstate_doctor; echo "dfails=$D_FAILS" ) 2>&1; }
o=$(d 204); [[ "$o" == *"DFAIL watchstate has no account: its sign-up page is open to whoever reaches it first"*"wire watchstate"*"dfails=1" ]] || fail_ "doctor: no account: a FAIL with the fix: $o"; pass
o=$(d 200); [[ "$o" == *"OK watchstate: has its account"*"dfails=0" ]] || fail_ "doctor: an account: OK: $o"; pass
printf 'WATCHSTATE_ADMIN_USER=ops\nWATCHSTATE_ADMIN_PASSWORD=pw1\n' > "$ENV_FILE"
o=$(watchstate_credentials); [[ "$o" == *$'user\tops'*$'password\tpw1'* ]] || fail_ "credentials: the stack's account: $o"; pass
: > "$ENV_FILE"; o=$(watchstate_credentials); [[ "$o" == *"yours (the stack made none)"* && "$o" != *$'\t'* ]] || fail_ "credentials: none of the stack's: said, no rows: $o"; pass
[[ " $(rel_load; echo "${WF_SERVICES[*]}") " == *" watchstate "* ]] || fail_ "wire has a turn for it (its wire.tsv)"; pass

echo "OK watchstate: $checks checks"
