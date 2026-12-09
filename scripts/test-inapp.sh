#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-inapp.sh — ops told of changes made in the apps themselves (lib/inapp.sh):
#   * rights: the first look only records; a right changed in an app is said,
#     once, to ops; a right the portal decides that moved its way (access, the
#     group) is not; one that moved against it is, with "set back"; new and
#     gone accounts are not changes; names in any case
#   * an app whose accounts cannot be read is said and skipped, the others
#     still compared; the record is 600
#   * settings: wire --verify's drift told to ops once for each list, again
#     when the list changes, cleared when nothing differs; a verify that could
#     not run is said, never told as drift
#   * each app's <svc>_rights reads what it should: Jellyfin's policy,
#     Seerr's permission bits by name, Kavita's roles but Login, Audiobookshelf's
#     type and permissions, Navidrome's admin — and who the portal decides for
#
#   scripts/test-inapp.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
: > "$ENV_FILE"; mkdir -p "$STATE_DIR"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }
notify() { printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$T/notified"; }
told() { [[ -f "$T/notified" ]] && cat "$T/notified"; return 0; }
wait_verdict() { VERDICT_BAD=""; VERDICT_WHY=(); return 0; }
inapp_rights_apps() { printf '%s\n' "${APPS[@]}"; }

# ---- the comparison ----
diffof() { # diffof MANAGED OLD-LINES NEW-LINES
    printf '%s\n' "$2" > "$T/old"
    printf '%s\n' "$3" | inapp_rights_diff app "$1" "$T/old"
}
TAB=$'\t'
out=$(diffof admin "alice${TAB}-${TAB}downloads" "alice${TAB}-${TAB}delete-media,downloads")
[[ "$out" == "app: alice — now delete-media" ]] || fail_ "a right added in the app: said [$out]"; pass
out=$(diffof admin "alice${TAB}-${TAB}admin,downloads" "ALICE${TAB}-${TAB}downloads")
[[ "$out" == "app: ALICE — no longer admin" ]] || fail_ "a right taken, the name in another case: said, no set-back without the portal [$out]"; pass
out=$(diffof admin "bob${TAB}=${TAB}downloads" "bob${TAB}=admin${TAB}admin,downloads")
[[ -z "$out" ]] || fail_ "admin given the portal's way (access, the group): not a change made in the app [$out]"; pass
out=$(diffof admin "bob${TAB}=${TAB}downloads" "bob${TAB}=${TAB}admin,downloads")
[[ "$out" == *"bob — now admin ("*"people-sync sets it back"* ]] || fail_ "admin given against the portal: said, with the set-back [$out]"; pass
out=$(diffof admin "bob${TAB}=admin${TAB}admin" "bob${TAB}=admin${TAB}")
[[ "$out" == "app: bob — no longer admin ("*"sets it back"* ]] || fail_ "admin taken against the portal: said, with the set-back [$out]"; pass
out=$(diffof admin "bob${TAB}=${TAB}downloads" "bob${TAB}=admin${TAB}admin,downloads,subtitles")
[[ "$out" == "app: bob — now subtitles" ]] || fail_ "the portal's admin and a hand right together: only the hand right [$out]"; pass
out=$(diffof "admin guest" "carol${TAB}=${TAB}download" "carol${TAB}=${TAB}download,guest")
[[ "$out" == *"carol — now guest ("*"sets it back"* ]] || fail_ "every right the app's portal rule decides, not only admin (Audiobookshelf's guest) [$out]"; pass
out=$(diffof admin "alice${TAB}-${TAB}x" "dave${TAB}-${TAB}admin")
[[ -z "$out" ]] || fail_ "a new account, a gone one: people-sync's to say, not a change of rights [$out]"; pass
out=$(diffof admin "alice${TAB}-${TAB}a,b" "alice${TAB}-${TAB}a,b")
[[ -z "$out" ]] || fail_ "nothing changed: nothing said [$out]"; pass

# ---- the check: first look records, a change told once, an unreadable app skipped ----
APPS=(appone apptwo)   # stand-ins: the real readers are tested below
JF_NOW="alice${TAB}-${TAB}downloads"
appone_rights() { printf '%s\n' "$JF_NOW"; }
apptwo_rights() { echo "the stack's admin does not sign in"; return 1; }
inapp_rights_check > "$T/out" 2>&1
[[ ! -f "$T/notified" ]] || fail_ "the first look records only: $(told)"; pass
[[ "$(cat "$LOCAL_DIR/appone-rights")" == "$JF_NOW" && "$(stat -c %a "$LOCAL_DIR/appone-rights")" == 600 ]] || fail_ "recorded, 600"; pass
grep -q "WARN in-app rights: apptwo's accounts are unreadable (the stack's admin does not sign in)" "$T/out" \
    && [[ ! -f "$LOCAL_DIR/apptwo-rights" ]] || fail_ "an unreadable app said, nothing recorded for it: $(cat "$T/out")"; pass
JF_NOW="alice${TAB}-${TAB}delete-media,downloads"
inapp_rights_check > "$T/out" 2>&1
[[ "$(told)" == "ops|Rights changed in the apps|"* && "$(told)" == *"appone: alice — now delete-media"* ]] || fail_ "the change told to ops: $(told)"; pass
grep -q "appone: alice — now delete-media" "$T/out" || fail_ "and said in the run"; pass
rm -f "$T/notified"; inapp_rights_check > "$T/out" 2>&1
[[ ! -f "$T/notified" ]] || fail_ "told once: the record moved with it: $(told)"; pass

# ---- settings: wire --verify's drift ----
SCRIPT_DIR=$T/fake; mkdir -p "$SCRIPT_DIR"
verify() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$SCRIPT_DIR/mediastack.sh"; chmod +x "$SCRIPT_DIR/mediastack.sh"; }
rm -f "$T/notified"
verify 'echo "  would: sonarr: rename episodes on"; echo "  would: jellyfin: its transcode folder"; exit 1'
inapp_settings_check > "$T/out" 2>&1
[[ "$(grep -c . "$T/notified")" -ge 1 && "$(told)" == "ops|Settings changed in the apps|"*'`sonarr: rename episodes on`'*'`jellyfin: its transcode folder`'* ]] \
    || fail_ "drift told to ops, each item: $(told)"; pass
grep -q "the next \`wire\`\|The next \`wire\`" "$T/notified" || fail_ "the message says the next wire puts them back"; pass
rm -f "$T/notified"; inapp_settings_check > "$T/out" 2>&1
[[ ! -f "$T/notified" ]] && grep -q "still differ" "$T/out" || fail_ "the same list: told once, said every night: $(told)"; pass
verify 'echo "  would: sonarr: rename episodes on"; exit 1'
inapp_settings_check > "$T/out" 2>&1
[[ -f "$T/notified" ]] || fail_ "a different list: told again"; pass
verify 'echo "wire --verify: no drift"; exit 0'
inapp_settings_check > "$T/out" 2>&1
[[ -z "$(state_get INAPP_DRIFT_SAID)" ]] || fail_ "nothing differs: the told list forgotten (the same drift again is news)"; pass
rm -f "$T/notified"
verify 'echo "FAIL could not sign in to sonarr"; exit 1'
inapp_settings_check > "$T/out" 2>&1
[[ ! -f "$T/notified" ]] && grep -q "WARN in-app settings not compared" "$T/out" || fail_ "a verify that could not run: said, never told as drift: $(cat "$T/out")"; pass

# ---- each app's reader ----
signin_is() { [[ "$1" == authentik ]]; }
signin_admins() { echo '{"results":[{"username":"Bob"}]}'; }
signin_people() { echo '{"results":[{"type":"internal","username":"bob","is_active":true,"groups_obj":[{"name":"admin"}]},{"type":"internal","username":"cat","is_active":false,"groups_obj":[{"name":"admin"}]},{"type":"internal","username":"dan","is_active":true,"groups_obj":[]},{"type":"internal","username":"akadmin","is_active":true,"groups_obj":[{"name":"admin"}]}]}'; }
PORTAL_ADMIN="admin"
env_set JELLYFIN_API_KEY k; env_set SEERR_API_KEY k; env_set NAVIDROME_ADMIN_USER admin; env_set JELLYFIN_ADMIN_USER admin

jf_api() { [[ "$2" == /Library/VirtualFolders ]] && { echo '[{"Name":"Kids Movies","ItemId":"f1"},{"Name":"TV","ItemId":"f2"}]'; return 0; }
    jq -cn --arg p "$JF_LDAP_PROVIDER" '[
  {Name:"bob", Policy:{AuthenticationProviderId:$p, IsAdministrator:true, EnableContentDeletion:false, EnableContentDownloading:true, EnableAllFolders:true, IsDisabled:true}},
  {Name:"dan", Policy:{AuthenticationProviderId:$p, IsAdministrator:false, EnableAllFolders:false, EnableContentDeletion:false, EnableContentDeletionFromFolders:["f1","gone"]}},
  {Name:"admin", Policy:{AuthenticationProviderId:"Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider", IsAdministrator:true, EnableContentDeletion:true}}]'; }
out=$(jellyfin_rights)
[[ "$out" == "bob${TAB}=admin${TAB}admin,all-libraries,downloads"$'\n'"dan${TAB}=${TAB}delete-media-in-gone,delete-media-in-kids-movies"$'\n'"admin${TAB}-${TAB}admin,delete-media" ]] \
    || fail_ "jellyfin: its policy's rights, not IsDisabled — deletion in some libraries by their names (an id it cannot name, as it is); a directory user's admin is the portal's, a local one's theirs: [$out]"; pass

seerr_url() { echo http://seerr; }
api() { echo '{"results":[
  {"id":1,"jellyfinUsername":"admin","permissions":2},
  {"id":2,"jellyfinUsername":"bob","permissions":34},
  {"id":3,"jellyfinUsername":"cat","permissions":2},
  {"id":4,"jellyfinUsername":"dan","permissions":1048624},
  {"id":5,"jellyfinUsername":"eve","permissions":32}]}'; }
out=$(seerr_rights)
[[ "$out" == "admin${TAB}-${TAB}admin"$'\n'"bob${TAB}=admin${TAB}admin,request"$'\n'"cat${TAB}=${TAB}admin"$'\n'"dan${TAB}=${TAB}manage-issues,manage-requests,request"$'\n'"eve${TAB}-${TAB}request" ]] \
    || fail_ "seerr: each permission bit by name; its owner and people outside the portal theirs; an inactive admin should not be one: [$out]"; pass

kav_login() { echo tok; }
kav_api() { echo '[{"username":"bob","identityProvider":1,"roles":["Login","Admin","Change Password"]},{"username":"admin","identityProvider":0,"roles":["Admin","Login"]}]'; }
out=$(kavita_rights)
[[ "$out" == "bob${TAB}=admin${TAB}admin,change-password"$'\n'"admin${TAB}-${TAB}admin" ]] || fail_ "kavita: its roles but Login, by name; a portal account's admin the portal's: [$out]"; pass

abs_login() { echo tok; }
abs_api() { echo '{"users":[
  {"username":"root","type":"root","hasOpenIDLink":false,"permissions":{"download":true}},
  {"username":"bob","type":"admin","hasOpenIDLink":true,"isActive":false,"permissions":{"download":true,"accessAllLibraries":true,"upload":false}},
  {"username":"dan","type":"guest","hasOpenIDLink":true,"permissions":{}}]}'; }
out=$(audiobookshelf_rights)
[[ "$out" == "root${TAB}-${TAB}download,owner"$'\n'"bob${TAB}=admin${TAB}access-all-libraries,admin,download"$'\n'"dan${TAB}=${TAB}guest" ]] \
    || fail_ "audiobookshelf: its type and permissions, not isActive; a linked account's type the portal's: [$out]"; pass
[[ "$(inapp_rights_managed audiobookshelf)" == "admin guest" && "$(inapp_rights_managed jellyfin)" == admin ]] || fail_ "an app names the rights the portal decides there"; pass

nd_login() { echo tok; }
nd_api() { echo '[{"userName":"admin","isAdmin":true},{"userName":"Bob","isAdmin":true},{"userName":"cat","isAdmin":false},{"userName":"zed","isAdmin":false}]'; }
out=$(navidrome_rights)
[[ "$out" == "admin${TAB}-${TAB}admin"$'\n'"Bob${TAB}=admin${TAB}admin"$'\n'"cat${TAB}=${TAB}"$'\n'"zed${TAB}-${TAB}" ]] \
    || fail_ "navidrome: its admin right; the stack's own and accounts outside the portal theirs; a deactivated admin should not be one: [$out]"; pass

signin_is() { return 1; }
out=$(jellyfin_rights)
[[ "$out" != *"${TAB}="* ]] || fail_ "without the portal, nothing is the portal's to decide: [$out]"; pass

# a root run (the people-sync timer) hands the record to the repo's owner: doctor found them root's (the test box, 8 Dec 2026)
out=$( repo_owned() { echo "owned $*"; }; printf 'a\tadmin\n' | inapp_rights_record seerr )
[[ "$out" == *"owned $LOCAL_DIR/seerr-rights"* ]] || fail_ "the rights record is handed to the repo's owner: $out"; pass

echo "OK test-inapp: $checks checks"
