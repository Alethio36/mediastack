#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-navidrome.sh — Navidrome's stack admin and its people following the
# portal (services/navidrome/navidrome.sh, people.sh), against a fake Navidrome:
#   * the stack's admin: signs in when it exists; made with createAdmin on a
#     fresh install; when Navidrome already has accounts, wire fails saying
#     how to add it; a dry run never creates it
#   * a portal person seen in Navidrome is recorded; admin rights follow the
#     portal's admins group (either way)
#   * deactivated on the portal, or on it but no longer allowed Navidrome
#     (its tier admin and not an admin, no grant; no group at all): the
#     password is replaced with Navidrome's "nobody chose it" kind and admin
#     rights go — once; ops hears it, with why; allowed again (reactivated, a
#     grant), recorded again and nothing written
#   * a group the rule reads missing: nobody judged, a failure says why
#   * deleted from the portal: also renamed removed-<name>-<date>, the old
#     name forgotten, the new one never looked at again
#   * never touched: the stack's admin, an account the portal was never seen
#     behind; names match in any case
#   * a dry run writes nothing, records nothing; a write that does not hold
#     is a failure and records nothing
#   * wire navidrome follows it (and starts the timer) only with the portal
#     and once the stack's admin signs in (never up, never a dry run);
#     Navidrome is published on 127.0.0.1 only (the timer and the sync's
#     order: scripts/test-people.sh)
#   * set-credentials navidrome: the stack's admin gets its new password with
#     the current one (its own change needs both); nothing changes when
#     refused; the old one signing in still is a failure
#
#   scripts/test-navidrome.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state; NAVIDROME_PEOPLE=$T/local/navidrome-people   # people_file navidrome
printf 'NAVIDROME_ADMIN_USER=admin\nNAVIDROME_ADMIN_PASSWORD=pw-of-the-stack\n' > "$ENV_FILE"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }; fail() { echo "FAIL $*"; }
notify() { echo "$1|$3" >> "$T/notified"; }

# ---- a fake Navidrome: its users in $T/nd.json, its admin login, its createAdmin ----
nd_api() { # METHOD PATH TOKEN [json]
    echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "POST /auth/login")
            [[ "$(jq -r .password <<<"$4")" == "${ND_PW:-pw-of-the-stack}" && -n "${ND_HAS_ADMIN-1}" ]] && { echo '{"token":"tok-1"}'; return 0; }
            echo '{"error":"Invalid username or password"}'; return 1 ;;
        "POST /auth/createAdmin")
            [[ -n "${ND_EMPTY:-}" ]] && { echo '{"token":"tok-new"}'; return 0; }
            echo '{"error":"Cannot create another first admin"}'; return 1 ;;
        "GET /api/user") cat "$T/nd.json" ;;
        "POST /api/user")
            echo "$4" >> "$T/posts"
            [[ -n "${ND_REFUSE_POST:-}" ]] && { echo '{"error":"refused"}'; return 1; }
            jq -c --argjson b "$4" --arg i "n$(jq length "$T/nd.json")" '. + [($b | del(.password)) + {id: $i, updatedAt: "now"}]' "$T/nd.json" > "$T/nd.new"
            mv "$T/nd.new" "$T/nd.json"; echo '{}' ;;
        "GET /api/user/"*) jq -c --arg i "${2##*/}" '.[] | select(.id == $i)' "$T/nd.json" ;;
        "PUT /api/user/"*)
            echo "$4" >> "$T/puts"
            [[ -n "${ND_IGNORE:-}" ]] && return 0   # answers, changes nothing
            jq -c --arg i "${2##*/}" --argjson b "$4" --arg t "$(date +%s%N)" 'map(if .id == $i then ($b | del(.password)) + {updatedAt: $t} else . end)' "$T/nd.json" > "$T/nd.new"
            mv "$T/nd.new" "$T/nd.json" ;;
        *) echo "unexpected $1 $2" >&2; return 1 ;;
    esac
}
nd_user() { jq -cn --arg i "$1" --arg n "$2" --argjson a "${3:-false}" '{id:$i, userName:$n, name:$n, email:"", isAdmin:$a, updatedAt:"before"}'; }
portal_user() { jq -cn --arg n "$1" --argjson a "$2" --argjson g "${3:-[]}" '{username:$n, type:"internal", is_active:$a, groups_obj:($g | map({name:.}))}'; }
signin_people() { jq -cn --slurpfile p "$T/portal.ndjson" '{results:$p}'; }
ak_group_pk() { # both groups exist unless a check says not
    [[ "$1" == "$PORTAL_ADMIN" && -z "${NO_ADMIN_GROUP:-}" ]] && echo g-adm
    [[ "$1" == "$PORTAL_FRONTEND" && -z "${NO_FRONTEND_GROUP:-}" ]] && echo g-fe
    return 0
}
svc_tier() { echo "${ND_TIER:-frontend}"; }   # Navidrome's tier (access tier navidrome)
fresh() { # fresh — an empty record, nothing called yet
    rm -rf "$T/local" "$T/calls" "$T/puts" "$T/notified"; mkdir -p "$T/local"
    WIRE_FAILS=0; WIRE_DRY=0; WIRE_CHANGES=0
}
nd_set()     { printf '%s\n' "$@" | jq -sc . > "$T/nd.json"; }
portal_set() { printf '%s\n' "$@" > "$T/portal.ndjson"; }
user_field() { jq -r --arg n "$1" --arg f "$2" '.[] | select(.userName == $n) | .[$f]' "$T/nd.json"; }

# ---- the stack's admin ----
fresh; nd_admin_ensure >/dev/null && [[ "$ND_TOKEN" == tok-1 ]] && ! grep -q createAdmin "$T/calls" || fail_ "it exists: signs in, nothing made"; pass
fresh; out=$(ND_HAS_ADMIN='' ND_EMPTY=1 nd_admin_ensure; echo "rc=$? tok=$ND_TOKEN")
[[ "$out" == *"admin 'admin' created"* && "$out" == *"rc=0 tok=tok-new"* ]] || fail_ "a fresh install: made with createAdmin, its token used: $out"; pass
fresh; out=$(ND_HAS_ADMIN='' nd_admin_ensure; echo "rc=$? fails=$WIRE_FAILS")
[[ "$out" == *"its first visitor became its admin"*"add the user 'admin'"*"rc=1 fails=1" ]] || fail_ "accounts there already: a failure that says how to add it: $out"; pass
fresh; out=$(WIRE_DRY=1 ND_HAS_ADMIN='' ND_EMPTY=1 nd_admin_ensure; echo "rc=$?")
[[ "$out" == *"rc=1" ]] && ! grep -q createAdmin "$T/calls" || fail_ "a dry run never makes it: $out"; pass

# ---- the people ----
D=$(date +%Y%m%d)
fresh
nd_set "$(nd_user 1 admin true)" "$(nd_user 2 Alice)" "$(nd_user 3 bob true)" "$(nd_user 4 carol)" "$(nd_user 5 dave)"
portal_set "$(portal_user alice true '["frontend","admin"]')" "$(portal_user bob true '["frontend"]')" "$(portal_user carol true '["frontend"]')"
navidrome_people_sync tok-1 > "$T/out"
[[ "$(sort "$NAVIDROME_PEOPLE" | cut -f1,2 | tr '\t\n' ': ')" == "Alice:on bob:on carol:on " ]] || fail_ "the portal's people recorded, any case: $(cat "$NAVIDROME_PEOPLE")"; pass
[[ "$(user_field Alice isAdmin) $(user_field bob isAdmin)" == "true false" ]] || fail_ "admin rights follow the admin group, both ways"; pass
grep -qF "'dave' is not tied to a portal account" "$T/out" && [[ "$(user_field admin isAdmin)" == true ]] || fail_ "dave (never on the portal) and the stack's admin: left alone"; pass
! grep -qF "'admin'" "$T/out" || fail_ "the stack's admin is not even looked at: $(grep -F "'admin'" "$T/out")"; pass
[[ "$(wc -l < "$T/puts")" == 2 && "$WIRE_FAILS" == 0 ]] || fail_ "two writes, no failure: $(cat "$T/puts")"; pass

# bob deactivated, carol deleted
fresh_keep() { rm -f "$T/calls" "$T/puts" "$T/notified"; WIRE_FAILS=0; WIRE_DRY=0; }
fresh_keep
portal_set "$(portal_user alice true '["admin"]')" "$(portal_user bob false '["frontend"]')"
WIRE_DRY=1 navidrome_people_sync tok-1 > "$T/out"
[[ ! -e "$T/puts" && "$(people_get navidrome bob)" == on ]] && grep -qF "would: navidrome: 'bob' (portal account deactivated)" "$T/out" \
    || fail_ "a dry run says what it would do and writes nothing"; pass
fresh_keep; navidrome_people_sync tok-1 > "$T/out"
bp=$(grep -F '"userName":"bob"' "$T/puts")
[[ "$(jq -r .password <<<"$bp")" == __NAVIDROME_AUTOGEN__* && "$(jq -r .isAdmin <<<"$bp")" == false && "$(people_get navidrome bob)" == off ]] \
    || fail_ "deactivated: an unchosen password, no admin, recorded off: $bp"; pass
cp=$(grep -F '"userName":"removed-carol-' "$T/puts")
[[ "$(jq -r .password <<<"$cp")" == __NAVIDROME_AUTOGEN__* && "$(user_field "removed-carol-$D" id)" == 4 ]] \
    || fail_ "deleted: an unchosen password, renamed removed-carol-<date>: $cp"; pass
[[ -z "$(people_get navidrome carol)" && "$(people_get navidrome "removed-carol-$D")" == removed ]] || fail_ "the old name forgotten, the new one marked"; pass
[[ "$(grep -c '^ops|' "$T/notified")" == 2 ]] && grep -qF "bob's music apps are stopped" "$T/notified" || fail_ "ops hears each one"; pass
[[ "$(jq -r '.[] | select(.password? != null)' "$T/nd.json")" == "" && "$(grep -c . "$T/puts")" == 2 ]] || fail_ "two writes"; pass
fresh_keep; navidrome_people_sync tok-1 > "$T/out"
[[ ! -e "$T/puts" ]] && ! grep -q "removed-carol" "$T/out" || fail_ "the next run: nothing written again, the renamed account not looked at"; pass

# bob comes back
fresh_keep; portal_set "$(portal_user alice true '["admin"]')" "$(portal_user bob true '["frontend"]')"
navidrome_people_sync tok-1 > "$T/out"
[[ "$(people_get navidrome bob)" == on && ! -e "$T/puts" ]] && grep -qF "'bob' may open Navidrome again" "$T/out" || fail_ "reactivated: recorded again, nothing written"; pass

# a write that does not hold
fresh_keep; portal_set "$(portal_user alice true '["admin"]')" "$(portal_user bob false)"
ND_IGNORE=1 navidrome_people_sync tok-1 > "$T/out"
[[ "$WIRE_FAILS" == 1 && "$(people_get navidrome bob)" == on ]] && grep -qF "'bob' (portal account deactivated) still plays music — it answered, but the change did not hold" "$T/out" \
    || fail_ "a change that did not hold: a failure, nothing recorded: $(cat "$T/out")"; pass

# a portal admin's account made ahead of their first visit (Dec 2026): its header sign-in takes an
# existing account by name, as stored; one it makes itself is a plain user's (server/auth.go)
fresh; rm -f "$T/posts"
nd_set "$(nd_user 1 admin true)" "$(nd_user 2 Alice true)"
portal_set "$(portal_user alice true '["frontend","admin"]')" "$(portal_user erin true '["frontend","admin"]')" \
           "$(portal_user fay true '["frontend"]')" "$(portal_user gus false '["admin"]')" \
           "$(portal_user akadmin true '["admin"]')" "$(portal_user mediastack-ldap-search true '["admin"]')"
WIRE_DRY=1 navidrome_people_sync tok-1 > "$T/out"
[[ ! -e "$T/posts" ]] && grep -qF "would: navidrome: an account for 'erin' before their first visit" "$T/out" || fail_ "dry: said, nothing made"; pass
navidrome_people_sync tok-1 > "$T/out"
[[ "$(wc -l < "$T/posts")" == 1 && "$(jq -r '"\(.userName) \(.isAdmin)"' "$T/posts")" == "erin true" && "$(jq -r .password "$T/posts")" == __NAVIDROME_AUTOGEN__* ]] \
    && [[ "$(user_field erin isAdmin)" == true && "$(people_get navidrome erin)" == on ]] && grep -qF "'erin' has an admin account before their first visit" "$T/out" \
    || fail_ "an active admin without an account: one made, admin, a password nobody chose, recorded; not fay (no admin), gus (deactivated), alice (has one), akadmin or the LDAP account (the stack's own) — $(cat "$T/posts" "$T/out")"; pass
rm -f "$T/posts"; navidrome_people_sync tok-1 > "$T/out"
[[ ! -e "$T/posts" ]] || fail_ "the next run: nothing made twice"; pass
fresh; rm -f "$T/posts"; nd_set "$(nd_user 1 admin true)"; portal_set "$(portal_user erin true '["frontend","admin"]')"
ND_REFUSE_POST=1 navidrome_people_sync tok-1 > "$T/out"
[[ "$WIRE_FAILS" == 1 && -z "$(people_get navidrome erin)" ]] && grep -qF "no account made ahead for 'erin'" "$T/out" || fail_ "refused: a failure, nothing recorded — $(cat "$T/out")"; pass
fresh; rm -f "$T/posts"; nd_set "$(nd_user 1 admin true)"; portal_set "$(portal_user erin true '["frontend","admin"]')"
NO_ADMIN_GROUP=1 navidrome_people_sync tok-1 > "$T/out"
[[ ! -e "$T/posts" ]] || fail_ "the rule not ready (a group missing): nothing made"; pass

# the portal unreadable: nothing touched
fresh_keep; signin_people() { echo "HTTP 500"; return 1; }
navidrome_people_sync tok-1 > "$T/out"
[[ "$WIRE_FAILS" == 1 && ! -e "$T/puts" ]] || fail_ "the portal unreadable: a failure, nothing written"; pass

# ---- the timer, the verb, the port ----
! grep -q people_timer_ensure <(awk '/^cmd_up\(\)/,/^}/' mediastack.sh) || fail_ "up never installs it: its first run could beat wire's createAdmin (found live)"; pass
wired() { # wired [VAR=value...] — navidrome_wire against the fake; -> what ran, in order
    rm -f "$T/order"
    ( for a in "$@"; do export "${a?}"; done
      svc_enabled() { return 0; }; wire_gate() { :; }; nd_ready() { return 0; }
      signin_is() { [[ "${SIGNIN_X:-authentik}" == "$1" ]]; }
      people_timer_ensure() { echo timer >> "$T/order"; }   # people_follow_on's, after it records navidrome
      navidrome_people_sync() { echo sync >> "$T/order"; }
      navidrome_wire >/dev/null 2>&1 )
    [[ ! -e "$T/order" ]] || tr '\n' ' ' < "$T/order"
}
fresh; nd_set; portal_set
[[ "$(wired)" == "timer sync " ]] && people_followed navidrome || fail_ "the admin signs in: followed, the timer, then the sync: $(wired)"; pass
fresh; [[ "$(wired ND_HAS_ADMIN= ND_EMPTY=1)" == "timer sync " ]] || fail_ "a fresh install: the admin made first, then the timer"; pass
fresh; [[ -z "$(wired ND_HAS_ADMIN=)" ]] || fail_ "the admin does not sign in: no timer, no sync"; pass
fresh; [[ "$(wired WIRE_DRY=1)" == "sync " ]] && ! people_followed navidrome || fail_ "a dry run follows nothing, installs no timer"; pass
fresh; [[ -z "$(wired SIGNIN_X=wizarr)" ]] || fail_ "without the portal: no timer"; pass
grep -q '"${MEDIASTACK_GATE_BIND:-${MEDIASTACK_DOMAIN_BIND:-}}${NAVIDROME_PORT:-4533}:4533"' services/navidrome/compose.yml || fail_ "Navidrome's port: this host only behind the portal or with a domain, the LAN with neither"; pass
grep -qxP 'after\tauthentik' services/navidrome/wire.tsv || fail_ "navidrome is wired after authentik (its wire.tsv; test-relations holds the order)"; pass

# ---- set-credentials navidrome: its own password, the current one with the new ----
nr() { # nr PUT(ok|no) OLD-STILL(yes|no) -> "rc=N env=PASS" (the PUT's body in $T/put)
    ( printf 'NAVIDROME_ADMIN_USER=admin\nNAVIDROME_ADMIN_PASSWORD=OLDPW\n' > "$ENV_FILE"; rm -f "$T/put"
      svc_enabled() { :; }; nd_ready() { :; }; nd_login() { echo TOK; }
      nd_api() { case "$1 $2" in
          "GET /api/user") echo '[{"id":"u1","userName":"admin","isAdmin":true},{"id":"u2","userName":"viewer"}]' ;;
          "PUT /api/user/u1") echo "$4" > "$T/put"; [[ "$PUT" == ok ]] ;;
          "POST /auth/login") [[ "$4" == *OLDPW* && "$OLDS" == yes ]] ;;
      esac; }
      PUT=$1 OLDS=$2; rc=0; (sc_rotate_navidrome NEWPW) >/dev/null 2>&1 || rc=$?; echo "rc=$rc env=$(env_get NAVIDROME_ADMIN_PASSWORD)" )
}
[[ "$(nr ok no)" == "rc=0 env=NEWPW" ]] || fail_ "navidrome: the new password taken, the old refused: stored: $(nr ok no)"; pass
jq -e '.password == "NEWPW" and .currentPassword == "OLDPW" and .id == "u1" and .userName == "admin" and .isAdmin == true' "$T/put" >/dev/null \
    || fail_ "navidrome: the whole account goes back with the new password and the current one (its own change needs both): $(cat "$T/put")"; pass
[[ "$(nr no no)" == "rc=1 env=OLDPW" ]] || fail_ "navidrome: the new password refused: nothing changed: $(nr no no)"; pass
[[ "$(nr ok yes)" == "rc=1 env=NEWPW" ]] || fail_ "navidrome: the old password still signs in: a failure said: $(nr ok yes)"; pass

# the admin group missing (an upgrade whose rename is not applied yet): nobody demoted, said
signin_people() { jq -cn --slurpfile p "$T/portal.ndjson" '{results:$p}'; }   # readable again (a check above made it fail)
fresh
nd_set "$(nd_user 1 admin true)" "$(nd_user 2 Alice true)" "$(nd_user 3 bob)"
portal_set "$(portal_user alice true '["media-users","admins"]')" "$(portal_user bob true '["media-users"]')"
NO_ADMIN_GROUP=1 navidrome_people_sync tok-1 > "$T/out"
[[ "$(user_field Alice isAdmin)" == true && ! -s "$T/puts" && "$WIRE_FAILS" == 1 ]] && grep -qF "authentik has no '$PORTAL_ADMIN' group" "$T/out" \
    || fail_ "no admin group: admin rights left as they are, a failure says why: fails=$WIRE_FAILS puts=$(cat "$T/puts" 2>/dev/null) $(cat "$T/out")"; pass

# ---- the rule: on the portal, but no longer allowed Navidrome (proven live: /rest answered, 16 Nov 2026) ----
signin_people() { jq -cn --slurpfile p "$T/portal.ndjson" '{results:$p}'; }
fresh
nd_set "$(nd_user 1 admin true)" "$(nd_user 2 alice true)" "$(nd_user 3 bob)" "$(nd_user 4 erin)" "$(nd_user 5 gus)"
portal_set "$(portal_user alice true '["frontend","admin"]')" "$(portal_user bob true '["frontend"]')" "$(portal_user erin true '["frontend","app-navidrome"]')" "$(portal_user gus true)"
ND_TIER="admin" navidrome_people_sync tok-1 > "$T/out"
bp=$(grep -F '"userName":"bob"' "$T/puts")
[[ "$(jq -r .password <<<"$bp")" == __NAVIDROME_AUTOGEN__* && "$(people_get navidrome bob)" == off ]] && grep -qF "'bob' can no longer play music (may no longer open Navidrome)" "$T/out" \
    || fail_ "tier admin, bob only in frontend: his music apps stop, recorded off: $(cat "$T/out")"; pass
grep -qF "bob's music apps are stopped: they may no longer open Navidrome" "$T/notified" || fail_ "ops hears why"; pass
[[ "$(people_get navidrome alice) $(people_get navidrome erin)" == "on on" ]] && ! grep -qF '"userName":"alice"' "$T/puts" && ! grep -qF '"userName":"erin"' "$T/puts" \
    || fail_ "an admin, and one granted it (app-navidrome): kept, nothing written"; pass
[[ "$(people_get navidrome gus)" == off ]] || fail_ "on the portal in no group at all: may open nothing — off"; pass
fresh_keep; ND_TIER="admin" navidrome_people_sync tok-1 > "$T/out"
[[ ! -e "$T/puts" ]] || fail_ "the next run: nothing written again"; pass
fresh_keep; portal_set "$(portal_user alice true '["frontend","admin"]')" "$(portal_user bob true '["frontend","app-navidrome"]')" "$(portal_user erin true '["frontend","app-navidrome"]')" "$(portal_user gus true)"
ND_TIER="admin" navidrome_people_sync tok-1 > "$T/out"
[[ "$(people_get navidrome bob)" == on && ! -e "$T/puts" ]] && grep -qF "'bob' may open Navidrome again" "$T/out" \
    || fail_ "granted it: on again, nothing written (he sets a new password himself)"; pass
fresh_keep; ND_TIER="frontend" navidrome_people_sync tok-1 > "$T/out"
[[ "$(people_get navidrome gus)" == off && ! -e "$T/puts" ]] || fail_ "tier frontend, gus still in no group: stays off"; pass
fresh
nd_set "$(nd_user 1 admin true)" "$(nd_user 3 bob)"
portal_set "$(portal_user bob true '["frontend"]')"
NO_FRONTEND_GROUP=1 ND_TIER="admin" navidrome_people_sync tok-1 > "$T/out"
[[ ! -e "$T/puts" && "$WIRE_FAILS" == 1 && "$(people_get navidrome bob)" == on ]] && grep -qF "authentik has no '$PORTAL_FRONTEND' group" "$T/out" \
    || fail_ "the frontend group missing: nobody judged, recorded as tied, a failure says why: $(cat "$T/out")"; pass
echo "OK navidrome: $checks checks"
