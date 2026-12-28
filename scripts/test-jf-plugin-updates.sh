#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-jf-plugin-updates.sh — Jellyfin's plugins watched, guarded, updated
# (services/jellyfin/plugins.sh, step 12a.5), with the shapes Jellyfin 12.4's
# API gave on the test box (8 Dec 2026):
#   * the plan: a catalog of any size (Jellyfin's is hundreds of KB: past one
#     argument's limit, found live); built-in plugins left out; the newest catalog build for the
#     server — the same major, not built for a later one; none for a new
#     major; "-" for one no repository knows
#   * before a Jellyfin update to a new minor or major: one mediastack needs
#     with no build for it holds the update, saying which; anyone else's is
#     told to ops and the update goes on; the same minor, or a version it
#     cannot read, holds nothing
#   * the update run: every newer build installed (yours too), one restart
#     through the gate; one that does not load: mediastack's gets its previous
#     build back, anyone else's is told to ops; not now: they load at the next
#     restart, nothing restarted; nothing newer: no restart
#   * after it, one mediastack needs that does not run fails the update
#   * wire: Jellyfin's own updater off (mediastack, off), its default schedule
#     back only when it has none (jellyfin); a dry run changes nothing
#   * doctor: a plugin of yours that does not run is a problem, named
#   * update_holds: a held app keeps its image (its tag pointed back; pinned by
#     digest in the code — no tag can point back — pinned here to what it runs), leaves
#     the targets with its shard, ops told; one asked for by --to is refused
#   * the guard: a portal account signing in with a password of its own is a
#     right of its own (own-password), so in-app changes report the switch
#
#   scripts/test-jf-plugin-updates.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
printf 'JELLYFIN_API_KEY=k\nJELLYFIN_PLUGIN_UPDATES=mediastack\n' > "$ENV_FILE"; mkdir -p "$STATE_DIR"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }; hr() { :; }
notify() { echo "$1|$2|$3" >> "$T/ops"; }
eq() { [[ "$2" == "$3" ]] || fail_ "$1: got [$2], want [$3]"; }
ENABLED="authentik jellyfin"
svc_enabled() { [[ " $ENABLED " == *" $1 "* ]]; }
signin_is() { [[ $1 == authentik ]]; }
svc_cname() { echo "ms-$1"; }; c_state() { echo running; }

LDAP=958aad6637844d2ab89aa7b6fab6e25c
plugins() { # plugins LDAP-VERSION LDAP-STATUS [THEIRS-VERSION THEIRS-STATUS] — as /Plugins answered on 12.4
    jq -cn --arg lv "$1" --arg ls "$2" --arg tv "${3:-}" --arg ts "${4:-}" '[
        {Name: "TMDb", Version: "12.4.0.0", Id: "b8715ed16c4745289ad3f72deb539cd4", Status: "Active", CanUninstall: false},
        {Name: "LDAP-Auth", Version: $lv, Id: "958aad6637844d2ab89aa7b6fab6e25c", Status: $ls, CanUninstall: true}]
        + (if $tv == "" then [] else [{Name: "Fanart", Version: $tv, Id: "170a157f-ac6c-437a-abdd-ca9c25cebd39", Status: $ts, CanUninstall: true}] end)'
}
CATALOG='[{"name":"LDAP Authentication","guid":"958aad6637844d2ab89aa7b6fab6e25c","versions":[
    {"version":"25.0.0.0","targetAbi":"12.6.0.0","repositoryUrl":"https://repo"},
    {"version":"24.1.0.0","targetAbi":"12.2.0.0","repositoryUrl":"https://repo"},
    {"version":"24.0.0.0","targetAbi":"12.0.0.0","repositoryUrl":"https://repo"},
    {"version":"23.0.0.0","targetAbi":"10.11.9.0","repositoryUrl":"https://repo"}]},
  {"name":"Fanart","guid":"170a157fac6c437aabddca9c25cebd39","versions":[{"version":"14.0.0.0","targetAbi":"12.0.0.0","repositoryUrl":"https://repo"}]}]'

# ---- the plan ----
plan=$(jf_plugin_plan "$(plugins 24.0.0.0 Active 13.0.0.0 Active)" "$CATALOG" 12.4.0)
eq "the newest build for 12.4: same major, not built for a later one; built-in ones left out" \
    "$(cut -d$'\x1f' -f1,3,5,7 --output-delimiter=' ' <<<"$plan" | sort | paste -sd'|')" "Fanart 13.0.0.0 14.0.0.0 Fanart|LDAP-Auth 24.0.0.0 24.1.0.0 LDAP Authentication"; pass
eq "a new major: no build for it" "$(jf_plugin_plan "$(plugins 24.0.0.0 Active)" "$CATALOG" 13.0.0 | cut -d$'\x1f' -f5)" ""; pass
eq "a repository nobody knows" "$(jf_plugin_plan "$(plugins 24.0.0.0 Active)" '[]' 12.4.0 | cut -d$'\x1f' -f5)" "-"; pass
# a catalog as large as Jellyfin's (hundreds of KB): past what one argument may hold (found live 8 Dec 2026)
big=$(jq -c --arg pad "$(head -c 2000 /dev/zero | tr '\0' x)" '. + [range(400) | {name: "p\(.)", guid: "g\(.)", overview: $pad, versions: [{version: "1.0.0.0", targetAbi: "12.0.0.0"}]}]' <<<"$CATALOG")
(( ${#big} > 600000 )) || fail_ "the large catalog is large (${#big})"
eq "a catalog of ${#big} bytes" "$(jf_plugin_plan "$(plugins 24.0.0.0 Active)" "$big" 12.4.0 | cut -d$'\x1f' -f5)" 24.1.0.0; pass
jf_newer 24.1.0.0 24.0.0.0 && ! jf_newer 24.0.0.0 24.0.0.0 && ! jf_newer 9.0.0.0 10.0.0.0 || fail_ "versions compared as versions"; pass

# ---- before a Jellyfin update ----
NEWV=12.5; PL=$(plugins 24.0.0.0 Active 13.0.0.0 Active); CAT=$CATALOG; CODE=200
jf_code() { echo "$CODE"; }
jf_api() { case "$1 $2" in
    "GET /System/Info") echo '{"Version":"12.4.0"}' ;;
    "GET /Plugins") echo "$PL" ;;
    "GET /Packages") echo "$CAT" ;;
    POST*|DELETE*) echo "$1 $2" >> "$T/posts"; [[ "$2" != *"$REFUSE"* ]] ;;
esac; }
REFUSE=never
sudo() { case "$1 $2" in
    "docker image") [[ "$*" == *"image.version"* ]] && echo "$NEWV" ;;
    *) "$@" ;;
esac; }
svc_image() { echo "jellyfin/jellyfin:latest"; }
rm -f "$T/ops"; jellyfin_update_ready >/dev/null || fail_ "the same minor: nothing held"; pass
[[ ! -e "$T/ops" ]] || fail_ "the same minor: nothing told"; pass
NEWV=13.0; rc=0; why=$(jellyfin_update_ready) || rc=$?
[[ $rc == 1 && "$why" == *"no build for Jellyfin 13.0 yet of LDAP-Auth (portal accounts cannot sign in to Jellyfin)"* ]] \
    || fail_ "a new major, LDAP without a build: held, saying which and why [$rc: $why]"; pass
[[ "$(cat "$T/ops")" == *"Jellyfin 13.0: plugins without a build for it|Not built for 13.0 yet"*"**Fanart**"* ]] || fail_ "yours without a build: told to ops [$(cat "$T/ops")]"; pass
CAT=$(jq '.[0].versions = [{"version":"30.0.0.0","targetAbi":"13.0.0.0","repositoryUrl":"r"}] + .[0].versions' <<<"$CATALOG"); rm -f "$T/ops"
jellyfin_update_ready >/dev/null || fail_ "LDAP has a build for 13.0: nothing held (yours told)"; pass
NEWV=""; CAT=$CATALOG; out=$(jellyfin_update_ready) || fail_ "no version on the image: not held"
[[ "$out" == *"plugins not checked against the new image"* ]] || fail_ "no version on the image: said [$out]"; pass

# ---- the update run ----
NEWV=12.4; one=""; changed=() bad=()
DC() { echo "DC $*" >> "$T/posts"; }; jf_ready() { :; }
GATE=0; interrupt_gate() { return "$GATE"; }
after() { changed=() bad=(); rm -f "$T/posts" "$T/ops"; jellyfin_update_after > "$T/out" 2>&1; }
# after the restart: what loads, by the version installed
loaded() { PL=$(plugins "$1" "$2" "${3:-}" "${4:-}"); }
PL=$(plugins 24.0.0.0 Active 13.0.0.0 Active)
DC() { echo "DC $*" >> "$T/posts"; [[ "$*" != "restart jellyfin" ]] || loaded 24.1.0.0 Active 14.0.0.0 Active; }
after
[[ "$(grep -c '^POST /Packages/Installed' "$T/posts")" == 2 && "$(grep -c '^DC restart jellyfin' "$T/posts")" == 1 ]] \
    || fail_ "two newer builds (yours too): both installed, one restart [$(paste -sd'|' "$T/posts")]"; pass
grep -q 'POST /Packages/Installed/LDAP%20Authentication?assemblyGuid=958aad6637844d2ab89aa7b6fab6e25c&version=24.1.0.0&repositoryUrl=https%3A%2F%2Frepo' "$T/posts" \
    || fail_ "installed by its catalog name, its id, the version and its repository [$(cat "$T/posts")]"; pass
eq "what changed, said" "$(printf '%s\n' "${changed[@]}" | sort | paste -sd'|')" "jellyfin plugin Fanart: 13.0.0.0 -> 14.0.0.0|jellyfin plugin LDAP-Auth: 24.0.0.0 -> 24.1.0.0"; pass
(( ${#bad[@]} == 0 )) || fail_ "all loaded: nothing bad [${bad[*]}]"; pass

# mediastack's new build does not load: its previous one back, a second restart; yours that fails: ops
PL=$(plugins 24.0.0.0 Active 13.0.0.0 Active); n=0
DC() { echo "DC $*" >> "$T/posts"; [[ "$*" == "restart jellyfin" ]] || return 0; n=$((n+1)); if (( n == 1 )); then loaded 24.1.0.0 Malfunctioned 14.0.0.0 NotSupported; else loaded 24.0.0.0 Active 14.0.0.0 NotSupported; fi; }
after
grep -q 'version=24.0.0.0' "$T/posts" && grep -q '^DELETE /Plugins/958aad6637844d2ab89aa7b6fab6e25c/24.1.0.0' "$T/posts" && [[ "$(grep -c '^DC restart jellyfin' "$T/posts")" == 2 ]] \
    || fail_ "LDAP's new build Malfunctioned: the new build removed, its previous one back, restarted again [$(paste -sd'|' "$T/posts")]"; pass
c=$(printf '%s|' "${changed[@]}")
[[ "$c" == *"LDAP-Auth: 24.1.0.0 did not load — back on 24.0.0.0"* && "$c" == *"Fanart: 13.0.0.0 -> 14.0.0.0 — NotSupported, it does not run"* ]] \
    || fail_ "both said in what changed [$(printf '%s|' "${changed[@]}")]"; pass
[[ "$(cat "$T/ops")" == *"Jellyfin plugin Fanart does not run"* && "$(cat "$T/ops")" == *"Jellyfin plugin LDAP-Auth put back"* ]] || fail_ "ops told of both [$(cat "$T/ops")]"; pass
(( ${#bad[@]} == 0 )) || fail_ "put back and running: the update does not fail [${bad[*]}]"; pass

# Jellyfin lists the old build beside the new one (Superceded): one entry a plugin, the one that runs
two=$(jq -c '. + [{Name: "LDAP-Auth", Version: "24.0.0.0", Id: "958aad6637844d2ab89aa7b6fab6e25c", Status: "Superceded", CanUninstall: true}]' <<<"$(plugins 24.1.0.0 Active)")
eq "the build that runs, not the one left behind" "$(jf_plugin_status "$two" 958aad66-3784-4d2a-b89a-a7b6fab6e25c)" Active; pass
eq "a build asked for by its version" "$(jf_plugin_status "$two" 958aad6637844d2ab89aa7b6fab6e25c 24.0.0.0)" Superceded; pass
eq "the plan sees it once, at the build that runs" "$(jf_plugin_plan "$two" "$CATALOG" 12.4.0 | cut -d$'\x1f' -f3)" 24.1.0.0; pass
D_FAILS=0; d_fail() { D_FAILS=$((D_FAILS+1)); }; jellyfin_doctor_plugins_others "$two" >/dev/null
(( D_FAILS == 0 )) || fail_ "a build left behind is no plugin that does not run"; pass

# its previous build does not load either: the update fails
n=0; DC() { echo "DC $*" >> "$T/posts"; [[ "$*" == "restart jellyfin" ]] && loaded 24.1.0.0 Malfunctioned; return 0; }
PL=$(plugins 24.0.0.0 Active)
after
[[ "${bad[*]}" == *"LDAP-Auth: 24.1.0.0 did not load, nor 24.0.0.0"* ]] || fail_ "neither build loads: the update fails, naming it [${bad[*]}]"; pass

# someone started watching: not now — nothing restarted, the builds load at its next restart
GATE=1; PL=$(plugins 24.0.0.0 Active); after
! grep -q '^DC restart' "$T/posts" && [[ "${changed[*]}" == *"24.0.0.0 -> 24.1.0.0 (loads at Jellyfin's next restart)"* ]] || fail_ "not now: no restart, said [$(cat "$T/out")]"; pass
GATE=0
# nothing newer: no install, no restart
PL=$(plugins 24.1.0.0 Active); after
[[ ! -e "$T/posts" && "$(cat "$T/out")" == *"every plugin is at its newest build for 12.4.0"* ]] || fail_ "nothing newer: no install, no restart"; pass
# another service's update, or JELLYFIN_PLUGIN_UPDATES other than mediastack: not this run's
one=radarr; PL=$(plugins 24.0.0.0 Active); after; [[ ! -e "$T/posts" ]] || fail_ "update radarr: Jellyfin's plugins left alone"; pass
one=""; sed -i 's/=mediastack/=jellyfin/' "$ENV_FILE"; after; [[ ! -e "$T/posts" ]] || fail_ "JELLYFIN_PLUGIN_UPDATES=jellyfin: the update run leaves them to it"; pass
sed -i 's/=jellyfin/=mediastack/' "$ENV_FILE"

# after the update, one mediastack needs that does not run: the run fails; yours: told once
bad=(); PL=$(plugins 24.0.0.0 NotSupported 13.0.0.0 Malfunctioned); rm -f "$T/ops"
jf_plugins_loaded_after k
[[ "${bad[*]}" == *"LDAP Authentication plugin NotSupported"* ]] || fail_ "LDAP not running after the update: the run fails [${bad[*]}]"; pass
[[ "$(cat "$T/ops")" == *"**Fanart (Malfunctioned)**"* ]] || fail_ "yours: told [$(cat "$T/ops")]"; pass
rm -f "$T/ops"; jf_plugins_loaded_after k; [[ ! -e "$T/ops" ]] || fail_ "the same state again: not told twice"; pass

# ---- wire: Jellyfin's own updater ----
TASKS='[{"Name":"Update Plugins","Key":"PluginUpdates","Id":"f9b057c0","Triggers":[{"Type":"StartupTrigger"},{"Type":"IntervalTrigger","IntervalTicks":864000000000}]}]'
jf_api() { case "$1 $2" in "GET /ScheduledTasks") echo "$TASKS" ;; POST*) echo "$1 $2 $4" >> "$T/posts" ;; esac; }
WIRE_DRY=0; w_would() { (( ! WIRE_DRY )); }; wfail() { echo "WFAIL $*"; }
rm -f "$T/posts"; jf_plugin_task k >/dev/null
eq "mediastack: its own updater off" "$(cat "$T/posts")" "POST /ScheduledTasks/f9b057c0/Triggers []"; pass
WIRE_DRY=1; rm -f "$T/posts"; jf_plugin_task k >/dev/null; [[ ! -e "$T/posts" ]] || fail_ "a dry run changes nothing"; WIRE_DRY=0; pass
TASKS=$(jq '.[0].Triggers = []' <<<"$TASKS"); rm -f "$T/posts"
[[ "$(jf_plugin_task k)" == *"its built-in plugin updater is off"* && ! -e "$T/posts" ]] || fail_ "already off: said, nothing written"; pass
sed -i 's/=mediastack/=jellyfin/' "$ENV_FILE"; jf_plugin_task k >/dev/null
eq "jellyfin, none left: its default schedule back" "$(cat "$T/posts")" "POST /ScheduledTasks/f9b057c0/Triggers $JF_PLUGIN_TASK_DEFAULT"; pass
TASKS=$(jq '.[0].Triggers = [{"Type":"DailyTrigger","TimeOfDayTicks":1}]' <<<"$TASKS"); rm -f "$T/posts"
jf_plugin_task k >/dev/null; [[ ! -e "$T/posts" ]] || fail_ "jellyfin, a schedule of yours: kept"; pass
sed -i 's/=jellyfin/=mediastack/' "$ENV_FILE"

# ---- doctor: yours too ----
D_FAILS=0; d_fail() { echo "DFAIL $1" >> "$T/d"; D_FAILS=$((D_FAILS+1)); }; rm -f "$T/d"
jellyfin_doctor_plugins_others "$(plugins 24.0.0.0 Malfunctioned 13.0.0.0 NotSupported)" > "$T/dok"
(( D_FAILS == 1 )) && grep -q "DFAIL jellyfin: the plugin Fanart is NotSupported — it does not run" "$T/d" \
    || fail_ "yours not running: a problem, named; mediastack's is its own check [$(cat "$T/d")]"; pass
D_FAILS=0; jellyfin_doctor_plugins_others "$(plugins 24.0.0.0 Active 13.0.0.0 Active)" > "$T/dok"
(( D_FAILS == 0 )) && grep -q "your plugins run (Fanart) — updated by the update run" "$T/dok" || fail_ "yours running: said [$(cat "$T/dok")]"; pass

# ---- update_holds ----
targets=(jellyfin radarr authentik); declare -A before=([jellyfin]=12.4.0) before_d=([jellyfin]=jellyfin/jellyfin@sha256:running); changed=(); to_tag=""
svc_members() { [[ "$1" == jellyfin ]] && echo jellyfin-helper; return 0; }
jellyfin_update_ready() { echo "no build of LDAP-Auth"; return 1; }
sudo() { case "$1 $2" in "docker inspect") echo sha256:running ;; "docker tag") echo "tag $3 $4" >> "$T/tag" ;; esac; }
pin_service() { echo "pin $1 $2" >> "$T/pin"; }
svc_image() { echo "$IMG"; }
IMG=jellyfin/jellyfin:latest; rm -f "$T/ops" "$T/tag" "$T/pin"; update_holds > "$T/out"
eq "held: out of the targets" "${targets[*]}" "radarr authentik"; pass
eq "its tag points back at what it runs" "$(cat "$T/tag")" "tag sha256:running jellyfin/jellyfin:latest"; pass
[[ ! -e "$T/pin" ]] || fail_ "a tag pointed back: no pin of its own"; pass
targets=(jellyfin radarr); IMG="jellyfin/jellyfin:12.4@sha256:$(printf 'cd%.0s' {1..32})"; rm -f "$T/tag" "$T/pin"; update_holds > "$T/out"
[[ ! -e "$T/tag" && "$(cat "$T/pin")" == "pin jellyfin jellyfin/jellyfin@sha256:running" ]] && grep -q 'Pinned here to the image it runs: ./mediastack.sh unpin jellyfin' "$T/out" \
    || fail_ "pinned by digest in the code: no tag pointed back; pinned here to what it runs, said: $(cat "$T/tag" "$T/pin" 2>/dev/null; cat "$T/out")"; pass
before_d=(); targets=(jellyfin); rm -f "$T/pin"
( update_holds ) >/dev/null 2>&1 && fail_ "pinned by digest, what it runs unknown: refused"
[[ ! -e "$T/pin" ]] || fail_ "what it runs unknown: nothing pinned"; pass
unset -f pin_service svc_image; IMG=""
targets=(jellyfin radarr authentik); before_d=()
[[ "$(cat "$T/ops")" == *"Update held|- jellyfin: no build of LDAP-Auth"* && "${changed[*]}" == *"jellyfin: held at 12.4.0 — no build of LDAP-Auth"* ]] || fail_ "ops told, and the summary says it"; pass
targets=(jellyfin); to_tag=12.6
( update_holds ) >/dev/null 2>&1 && fail_ "asked for by --to: refused, not quietly kept"; pass
unset -f jellyfin_update_ready svc_members

# ---- the guard: a portal account on a password of its own ----
inapp_portal_admins() { echo '["admin"]'; }
printf 'JELLYFIN_API_KEY=k\nJELLYFIN_ADMIN_USER=admin\n' > "$ENV_FILE"
jf_api() { case "$1 $2" in
    "GET /Users") jq -cn --arg p "$JF_LDAP_PROVIDER" '[
        {Name: "admin", Policy: {AuthenticationProviderId: "Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider", IsAdministrator: true}},
        {Name: "alice", Policy: {AuthenticationProviderId: $p}},
        {Name: "bob", Policy: {AuthenticationProviderId: "Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider"}}]' ;;
    "GET /Library/VirtualFolders") echo '[]' ;;
esac; }
eq "own-password: bob (the stack's admin and the portal's alice not)" "$(jellyfin_rights | cut -f1,3 | paste -sd'|')" $'admin\tadmin|alice\t|bob\town-password'; pass

echo "OK test-jf-plugin-updates: $checks checks"
