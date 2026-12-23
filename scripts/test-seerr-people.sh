#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-seerr-people.sh — Seerr's admins follow the portal (Dec 2026,
# services/seerr/seerr.sh seerr_people_follow):
#   * a portal admin's account gets Seerr's ADMIN bit (2), anyone else's loses
#     it, their other permissions kept; a deactivated admin loses it
#   * a portal admin Jellyfin knows, with no Seerr account, gets one ahead
#     (its import from Jellyfin), already admin; one Jellyfin does not know is
#     left to their first visit
#   * its owner (user 1) and accounts no portal person has are never touched
#   * a refused change (it answers, changes nothing) is a failure; a dry run
#     writes nothing; nothing moves while the portal's groups are missing
# Sources the real entrypoint (minus its last line, main "$@"); Seerr's API and
# the portal are stubs over JSON files.
#
#   scripts/test-seerr-people.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; printf 'SEERR_API_KEY=K\n' > "$ENV_FILE"
STATE_DIR=$T/state; mkdir -p "$STATE_DIR"
seerr_url() { echo http://seerr; }
JF_STATE=running; svc_cname() { echo "mediastack-$1"; }; c_state() { echo "$JF_STATE"; }
NO_GROUPS=0
ak_group_pk() { (( NO_GROUPS )) || echo pk; }
signin_people() { jq -cn --slurpfile p "$T/portal.ndjson" '{results: $p}'; }
person() { jq -cn --arg n "$1" --argjson a "$2" --argjson g "$3" '{username: $n, type: "internal", is_active: $a, groups_obj: ($g | map({name: .}))}'; }
portal_set() { printf '%s\n' "$@" > "$T/portal.ndjson"; }
suser() { jq -cn --argjson i "$1" --arg n "$2" --argjson p "$3" '{id: $i, username: null, jellyfinUsername: (if $n == "" then null else $n end), jellyfinUserId: ("jf-" + $n), permissions: $p}'; }
seerr_set() { printf '%s\n' "$@" | jq -sc '{results: .}' > "$T/su.json"; }
REFUSE=0
api() { # METHOD URL KEY [BODY] — Seerr's API as it behaves
    local p=${2#http://seerr/api/v1}
    echo "$1 $p ${4:-}" >> "$T/calls"
    case "$1 $p" in
        "GET /user?take=1000") cat "$T/su.json" ;;
        "GET /settings/jellyfin/users") cat "$T/jf.json" ;;
        "POST /user/import-from-jellyfin")   # new users from Jellyfin, its default permissions (REQUEST)
            jq -c --argjson b "$4" --slurpfile j "$T/jf.json" '.results += [ $b.jellyfinUserIds[] as $i
                | ($j[0][] | select(.id == $i)) as $u
                | {id: (100 + ($u.username | length)), username: null, jellyfinUsername: $u.username, jellyfinUserId: $i, permissions: 32}]' \
                "$T/su.json" > "$T/su.new" && mv "$T/su.new" "$T/su.json"; echo '[]' ;;
        "PUT /user/"*)   # its schema wants a string username; a Jellyfin account's is null (found live)
            jq -e '.username | type == "string"' <<<"$4" >/dev/null \
                || { echo '{"message":"request/body/username must be string"}'; return 1; }
            echo "PUT is not what the sync should use" >&2; return 1 ;;
        "POST /user/"*"/settings/permissions")   # its permissions route: {permissions} only
            local i=${p#/user/}; i=${i%%/*}
            (( REFUSE )) && { echo '{"message":"You do not have permission to grant this level of access"}'; return 1; }
            jq -c --argjson i "$i" --argjson b "$4" '(.results[] | select(.id == $i)) |= (.permissions = $b.permissions)' \
                "$T/su.json" > "$T/su.new" && mv "$T/su.new" "$T/su.json"; jq -c '{permissions}' <<<"$4" ;;
        "GET /user/"*) jq -c --argjson i "${p##*/}" '.results[] | select(.id == $i)' "$T/su.json" ;;
        *) echo "unexpected $1 $p" >&2; return 1 ;;
    esac
}
perm() { jq -r --arg n "$1" '.results[] | select(.jellyfinUsername == $n) | .permissions' "$T/su.json"; }
run() { : > "$T/calls"; WIRE_FAILS=0; seerr_people_follow > "$T/out" 2>&1; }
writes() { grep -cE '^(PUT|POST) ' "$T/calls" || true; }

# a household: alice (admin, an account), bob (household, admin in Seerr by hand), carol (admin, Jellyfin
# knows her, no Seerr account), dave (admin, Jellyfin does not know him), gus (admin, deactivated),
# the owner (user 1) and a local account no portal person has; akadmin (the portal's own superuser, in the
# admin group) and the LDAP search account, both known to Jellyfin: the stack's own, never made ahead
portal_set "$(person alice true '["frontend","admin"]')" "$(person bob true '["frontend"]')" "$(person carol true '["admin"]')" \
           "$(person dave true '["admin"]')" "$(person gus false '["admin"]')" "$(person akadmin true '["admin"]')" \
           "$(person mediastack-ldap-search true '["admin"]')"
seerr_set "$(suser 1 jfadmin 2)" "$(suser 2 Alice 32)" "$(suser 3 bob 34)" "$(suser 4 gus 2082)" "$(suser 5 tv-room 2)"
echo '[{"id":"jc","username":"carol"},{"id":"ja","username":"alice"},{"id":"jk","username":"akadmin"},{"id":"jl","username":"mediastack-ldap-search"}]' > "$T/jf.json"

WIRE_DRY=1 run
[[ "$(writes)" == 0 ]] && grep -q "would: seerr: an account for 1 portal admin(s) before their first visit" "$T/out" \
    && grep -q "would: seerr: 'Alice' becomes admin" "$T/out" || fail_ "dry: said, nothing written — $(cat "$T/out")"; pass
WIRE_DRY=0; run
[[ "$(perm Alice) $(perm bob) $(perm gus) $(perm carol)" == "34 32 2080 34" ]] \
    || fail_ "alice admin, bob and gus (deactivated) not, other bits kept; carol imported ahead and admin — $(cat "$T/su.json")"; pass
[[ "$(perm jfadmin) $(perm tv-room)" == "2 2" ]] && ! grep -qE '^POST /user/(1|5)/' "$T/calls" \
    || fail_ "its owner and an account no portal person has: never touched"; pass
grep -qxF 'POST /user/import-from-jellyfin {"jellyfinUserIds":["jc"]}' "$T/calls" && [[ -z "$(perm dave)" && "$WIRE_FAILS" == 0 ]] \
    || fail_ "only carol imported (Jellyfin knows her); dave left to his first visit; not akadmin nor the LDAP account — $(cat "$T/calls")"; pass
run; [[ "$(writes)" == 0 ]] || fail_ "the next run: nothing written — $(cat "$T/calls")"; pass

# its owner is never touched, even if a portal person shared its Jellyfin name (the portal refuses the
# stack's own names at sign-up; this guard holds without that)
seerr_set "$(suser 1 jfadmin 2)"; portal_set "$(person jfadmin true '["frontend"]')"; echo '[]' > "$T/jf.json"
run; [[ "$(perm jfadmin)" == 2 && "$(writes)" == 0 ]] || fail_ "its owner (user 1): never touched — $(cat "$T/calls")"; pass
# a change it refuses (only its owner may change an admin): it answers, nothing changes — a failure
seerr_set "$(suser 1 jfadmin 2)" "$(suser 2 Alice 32)"; portal_set "$(person alice true '["admin"]')"; echo '[]' > "$T/jf.json"
REFUSE=1 run
[[ "$WIRE_FAILS" == 1 && "$(perm Alice)" == 32 ]] && grep -qF "Seerr answered: {\"message\":\"You do not have permission to grant this level of access\"}" "$T/out" || fail_ "refused: a failure with Seerr's own answer — $(cat "$T/out")"; pass
REFUSE=0
# the portal's groups missing (an upgrade mid-rename): nothing moves
NO_GROUPS=1 run
[[ "$(writes)" == 0 && "$WIRE_FAILS" == 1 ]] || fail_ "the rule not ready: a failure, nothing written"; pass
NO_GROUPS=0
# no key yet: said, nothing asked
printf 'X=1\n' > "$ENV_FILE"; run
[[ ! -s "$T/calls" ]] && grep -q 'no API key stored yet' "$T/out" || fail_ "no key: said, nothing asked"; pass
printf 'SEERR_API_KEY=K\n' > "$ENV_FILE"

# joined to people-sync: its label, and wire starts following it (with the portal)
grep -q 'mediastack.people: "follow"' services/seerr/compose.yml || fail_ "Seerr follows the portal (its label)"; pass
# Jellyfin down (a share gone holds it): accounts made ahead wait, no failure — doctor says why it is down (the matrix, 22 Dec 2026)
JF_STATE=exited; run
(( WIRE_FAILS == 0 )) && grep -q 'Jellyfin is not running — accounts made ahead wait' "$T/out" && ! grep -q 'settings/jellyfin/users' "$T/calls" \
    || fail_ "Jellyfin down: nothing asked of it, no failure: $WIRE_FAILS $(cat "$T/out")"; pass
JF_STATE=running
awk '/^seerr_wire_done\(\)/,/^}/' services/seerr/seerr.sh | grep -xF '    if signin_is authentik; then people_follow_on seerr; seerr_people_follow; ok "seerr: admin rights follow the portal'"'"'s $PORTAL_ADMIN group — any change is above"; fi' >/dev/null \
    || fail_ "wire seerr starts following and syncs (with the portal), and says so"; pass

echo "test-seerr-people: $checks checks passed"
