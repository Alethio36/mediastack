#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-authentik.sh — the authentik shard's rules.
#   * upgrades walk authentik's releases one at a time and never go back; a
#     new database may start on any known release; the release is read from an
#     image tag or a version
#   * secrets: generated once, letters and digits only, never replaced — and
#     refused outright when the database already exists without them
#   * account models: authentik and Wizarr conflict (declared on either side),
#     and a conflict pair in a selection is found; configure asks which one
#     (none, Wizarr, authentik) every time, whatever the preset — a re-run
#     keeping both services and model leaves .env untouched
#   * a shard member is never a dependency to enable (it comes with its
#     primary's profile)
#   * a service an upgrade adds gets its UID before it first starts
#   * the portal's blueprint: sign-up needs an invitation, makes internal users
#     in frontend, requires an email; the worker gets its values and mount
#   * invitations: single use, bound to the sign-up flow, 7 days by default
#   * Jellyfin through LDAP: LDAPS to ldap.<domain> through Traefik, checking
#     on with production certificates, frontend or admin, every library;
#     only mediastack's plugin settings change; admin rights follow the admin group
#     for directory users and never touch local accounts
#   * the base URL is set when unset or still mediastack's, never over one
#     set in authentik's UI
#   * values the blueprint reads from the worker (!Env) reach authentik: wire
#     records them (as digests) at each apply and applies again when the
#     worker's differ — --verify and doctor report it; an apply waits for the
#     apply it asked for, even when the file was already applied
#   * a first start: authentik is wired before jellyfin, and wire waits
#     (bounded) for the blueprint to be discovered — a timeout is a failure,
#     a dry run never waits
#   * the first wire's restore point waits (bounded) for a first start's own
#     pass to finish, so its stop does not start authentik over
#   * a tool with no login of its own (Apprise): through the portal, or — with
#     no portal — refused at Traefik and reached on this host only
#   * the gate: Traefik's middleware asks authentik only when it runs; wire
#     adds the gate beside the outpost's providers, puts akadmin in admin
#     once, keeps one admin-only card per gated tool and never touches
#     applications it did not make
#   * gated ports listen on 127.0.0.1 while the portal runs; an arr trusts the
#     portal only when it is gated AND unreachable by IP, its own login otherwise
#   * the stack network keeps Traefik on a fixed address outside the pool;
#     only that address may name a user (Navidrome), and every route past a
#     gate strips the portal's headers
#   * household apps get Media cards for the household; Navidrome's carries its
#     own household gate (forward auth for its one address)
#   * Audiobookshelf through OIDC: never matched to an existing account, the
#     settings read back after a write, a root linked to the portal unlinked
#     and its password rotated (ends its sessions); its role from the portal
#     at every sign-in (its group claim) and between sign-ins (the sync):
#     admin for the admin group, user for the rest
#   * sign-up refuses a username the apps would confuse: the stack's own app
#     accounts (any case) and an existing person's name in another case
#   * Kavita: published on 127.0.0.1; its OIDC provider; the stack's admin with
#     an unclaimable email (a hand-made one never taken over, a claimable email
#     warned); sign-in merged into its settings, read back, one restart only
#     when its start-up part changes (the secret by digest); every current
#     library for new people; admin sync on portal accounts only, the whole
#     record back with only the roles changed; doctor reports library gaps
#   * link-account: only local accounts offered (never the stack's own); the
#     same name is the default choice; Jellyfin renamed and moved to the LDAP
#     plugin's login, the rest of the account as it was; Kavita renamed, given
#     the portal email and portal flag, everything else exact, its own password
#     replaced; Audiobookshelf's window refused while another unlinked account
#     (root included) could be claimed, and closed once linked or timed out
#   * credentials: Audiobookshelf's root and akadmin rotate through their APIs
#     into .env; reset-password clears a person's login throttle and mints a
#     single-use link, never for akadmin, the search account, a service
#     account or a deactivated one
#   * password reset by email: the flow never reveals an account, never
#     creates one, leaves a deactivated one deactivated and clears the login
#     throttle; its email is mediastack's own (no inline logo, the portal's
#     name as data, byte-stable), synced and read by a restart on change; the
#     sign-in page links it only while email has passed a test, never over a
#     flow set in authentik's UI; doctor fails a link without working email
#
#   scripts/test-authentik.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
# shellcheck source=scripts/testlib.sh
source scripts/testlib.sh   # as_run: the code under test as a run runs it

ok() { :; }
people_timer_ensure() { :; }   # a wire reaching the portal step starts it (systemd): scripts/test-people.sh
authentik_kit_icons() { :; }; authentik_brand_apply() { :; }   # the kit on the portal: scripts/test-brand.sh
# authentik's applies in flight and its own failed blueprints: their own checks below
AKAPI_FN=$(declare -f ak_api)   # the real one, for its own checks below
QUIET_FN=$(declare -f authentik_applies_inflight); authentik_applies_inflight() { echo 0; }
HEAL_FN=$(declare -f wire_authentik_blueprints_healthy); wire_authentik_blueprints_healthy() { :; }
GUIDE_FN=$(declare -f authentik_guide); authentik_guide() { :; }   # the Getting started page: its own section below

# ---- the upgrade path ----
AUTHENTIK_RELEASES=(2026.2 2026.5 2026.8)
[[ "$(authentik_step "" 2026.8)" == ok ]] || fail_ "a new database may start on any known release"; pass
[[ "$(authentik_step 2026.8 2026.8)" == ok ]] || fail_ "the same release (a patch update) is fine"; pass
[[ "$(authentik_step 2026.5 2026.8)" == ok ]] || fail_ "the next release is fine"; pass
got=$(authentik_step 2026.2 2026.8)
[[ "$got" == *"must not skip"*"2026.2 -> 2026.5 first"*"update authentik --to 2026.5"* ]] || fail_ "skipping: $got"; pass
got=$(authentik_step 2026.8 2026.5)
[[ "$got" == *"cannot go back"*"rollback authentik"* ]] || fail_ "going back: $got"; pass
[[ "$(authentik_step 2026.5 2027.1)" == *"not an authentik release this version of mediastack knows"* ]] || fail_ "an unknown target"; pass
[[ "$(authentik_step 2025.10 2026.2)" == *"which this version of mediastack does not know"* ]] || fail_ "an unknown starting release"; pass
[[ "$(authentik_release_of ghcr.io/goauthentik/server:2026.8)" == 2026.8 ]] || fail_ "release from an image tag"; pass
[[ "$(authentik_release_of 2026.8.3)" == 2026.8 ]] || fail_ "release from a version"; pass
if authentik_release_of ghcr.io/goauthentik/server:latest >/dev/null; then fail_ "'latest' names no release"; fi; pass
[[ "$(authentik_release_of "ghcr.io/goauthentik/server:2026.8.7@sha256:$(printf 'ab%.0s' {1..32})")" == 2026.8 ]] || fail_ "release from a pinned image: the tag, not the digest"; pass
# a digest pin (restore, rollback) names no release: the image's own version label does
# (found live Nov 2026: up after restore --all died on 'server@sha256:…')
dig=ghcr.io/goauthentik/server@sha256:6b924afb97053a27ca3f42f006c920464fb77763558c72219019365db191827b
ri() { ( sudo() { case "$*" in "docker image inspect -f"*) echo "$LABEL" ;; "docker image inspect "*) [[ -n "$HAVE" ]] ;; "docker pull"*) echo pulled >> "$T/pull"; HAVE=1; [[ -z "$PULLFAIL" ]] ;; esac; }
       authentik_image_release "$1" ) 2>/dev/null; }
LABEL=2026.8.2 HAVE=1 PULLFAIL=""; : > "$T/pull"
[[ "$(ri "$dig")" == 2026.8 && ! -s "$T/pull" ]] || fail_ "a digest pin: the release from the image's label ($(ri "$dig"))"; pass
HAVE="" ; [[ "$(ri "$dig")" == 2026.8 && -s "$T/pull" ]] || fail_ "a digest pin not on this host yet (a rebuild): pulled, then read"; pass
HAVE="" PULLFAIL=1; ri "$dig" >/dev/null && fail_ "a pull that fails: no release, never a guess"; pass
PULLFAIL=""; HAVE=1; [[ "$(ri ghcr.io/goauthentik/server:2026.5)" == 2026.5 ]] || fail_ "a tag still reads as before"; pass
# the fragment's tag is a release the list knows (so a fresh install can start)
# (pinned: repository:tag@sha256:digest — the tag read before the digest)
tag=$(awk '/image: ghcr.io\/goauthentik\/server:/ && !seen++ { sub(/@.*/, ""); sub(/.*:/, ""); print }' services/authentik/compose.yml)
[[ " ${AUTHENTIK_RELEASES[*]} " == *" $(authentik_release_of "$tag") "* ]] || fail_ "the fragment's tag $tag is not in AUTHENTIK_RELEASES"; pass
[[ "$(grep -c -E "image: ghcr.io/goauthentik/server:${tag//./\\.}(@sha256:[0-9a-f]{64})?$" services/authentik/compose.yml)" == 2 \
   && "$(grep -E 'image: ghcr.io/goauthentik/server:' services/authentik/compose.yml | sort -u | wc -l)" == 1 ]] || fail_ "server and worker must run the same image"; pass
grep -q -E "image: ghcr.io/goauthentik/ldap:${tag//./\\.}(@sha256:[0-9a-f]{64})?$" services/authentik/compose.yml || fail_ "the LDAP outpost must run the server's release (authentik requires it)"; pass
# the outpost starts once the server is ready: its startup backoff is uncapped,
# so a late first fetch outlives its start period (6 Oct 2026)
sed -n '/^  authentik-ldap:/,/^  authentik-db:/p' services/authentik/compose.yml > "$T/ldap"
grep -q '/-/health/ready/' "$T/ldap" && grep -q 'exec /ldap$' "$T/ldap" \
    || fail_ "the LDAP outpost must wait for the server's readiness, then exec /ldap"; pass
# doctor's log-noise count: a boot's info/warn lines are not errors, a level is
# (one start matched the word "error" ~26 times and tripped the 25/24h warning)
re=$(sed -n "s/^ *mediastack\.errors: '\(.*\)'\$/\1/p" services/authentik/compose.yml)
[[ -n "$re" ]] || fail_ "the authentik server declares no mediastack.errors pattern"; pass
saved=$RENDERED_JSON
RENDERED_JSON=$(jq -n --arg re "$re" '{services:{authentik:{labels:{"mediastack.errors":$re}},plain:{labels:{}}}}')
boot='{"level":"warn","target":"authentik::server","event":"failed to send health live request to server","error":"connection refused"}
{"event": "Starting gunicorn 26.0.0", "level": "info", "logger": "gunicorn.error"}
{"event":"installing error formatting","level":"info"}'
real='{"event": "Task failed", "level": "error", "logger": "authentik.tasks"}'
[[ "$(log_errors authentik <<<"$boot")" == 0 ]] || fail_ "authentik's boot lines counted as errors"; pass
[[ "$(log_errors authentik <<<"$boot"$'\n'"$real")" == 1 ]] || fail_ "an error-level line must count"; pass
[[ "$(log_errors plain <<<"$boot")" == 3 ]] || fail_ "a service with no pattern keeps the default (any line naming an error)"; pass
# every container in the shard counts by its own pattern; doctor reads the members too
for m in authentik-worker authentik-ldap authentik-db; do
    grep -q 'mediastack.errors:' <<<"$(sed -n "/^  $m:/,/^  [a-z-]*:\$/p" services/authentik/compose.yml)" || fail_ "$m declares no mediastack.errors"; pass
done
grep -q 'for s in $(svc_shard $(svc_enabled_managed)); do' <(awk '/^logerr_collect\(\)/,/^}/' lib/logerrors.sh) \
    || fail_ "the night's read of the apps' errors covers shard members"; pass
re=$(sed -n "/^  authentik-db:/,/^  [a-z-]*:\$/p" services/authentik/compose.yml | sed -n "s/^ *mediastack\.errors: '\(.*\)'\$/\1/p")
RENDERED_JSON=$(jq -n --arg re "$re" '{services:{"authentik-db":{labels:{"mediastack.errors":$re}}}}')
pg='2026-10-08 03:09:53.702 PDT [1] LOG:  database system is ready to accept connections
2026-10-08 03:10:01.000 PDT [9] ERROR:  relation "x" does not exist
2026-10-08 03:10:02.000 PDT [9] FATAL:  terminating connection due to administrator command'
[[ "$(log_errors authentik-db <<<"$pg")" == 1 ]] || fail_ "postgres: FATAL counts; a handled ERROR and LOG lines do not"; pass
# kavita: its migrations logged at [Fatal] are routine; a real Error/Fatal counts
k_re=$(sed -n "s/^ *mediastack\.errors: '\(.*\)'\$/\1/p" services/kavita/compose.yml)
k_ex=$(sed -n "s/^ *mediastack\.errors\.except: '\(.*\)'\$/\1/p" services/kavita/compose.yml)
RENDERED_JSON=$(jq -n --arg re "$k_re" --arg ex "$k_ex" '{services:{kavita:{labels:{"mediastack.errors":$re,"mediastack.errors.except":$ex}}}}')
kv='[Kavita] [2026-10-14 07:12:00 -07:00  7] [Fatal] Kavita.Server.Program Running ManualMigrateX migration - Please be patient, this may take some time.
[Kavita] [2026-10-14 07:12:01 -07:00  7] [Fatal] Kavita.Server.Program Running ManualMigrateX migration - Completed. This is not an error
[Kavita] [2026-10-14 07:12:02 -07:00  7] [Information] Kavita.Server Starting
[Kavita] [2026-10-14 07:13:00 -07:00  9] [Error] Kavita.Services.ScannerService Library scan failed'
[[ "$(log_errors kavita <<<"$kv")" == 1 ]] || fail_ "kavita: its migration lines are routine, a real error counts: $(log_errors kavita <<<"$kv")"; pass
RENDERED_JSON=$saved

# ---- secrets ----
s=$(gen_secret 60)
[[ ${#s} == 60 && "$s" =~ ^[A-Za-z0-9]+$ ]] || fail_ "a secret: 60 letters and digits, got '$s'"; pass
ENV_FILE=$T/env; printf 'AUTHENTIK_DB_PASSWORD=keepme\n' > "$ENV_FILE"
authentik_has_db() { return 1; }
authentik_secrets_make
[[ "$(env_get AUTHENTIK_DB_PASSWORD)" == keepme ]] || fail_ "an existing secret must never be replaced"; pass
[[ "$(env_get AUTHENTIK_SECRET_KEY | wc -c)" == 61 && "$(env_get AUTHENTIK_API_TOKEN | wc -c)" == 65 ]] \
    || fail_ "missing secrets must be generated at their lengths"; pass
printf 'AUTHENTIK_SECRET_KEY=x\n' > "$ENV_FILE"
authentik_has_db() { return 0; }
out=$( (authentik_secrets_make) 2>&1 ) && fail_ "a database without its password must stop, not get a new one"
[[ "$out" == *"AUTHENTIK_DB_PASSWORD is missing"* ]] || fail_ "the refusal must name the missing secret: $out"; pass
[[ "$(env_get AUTHENTIK_DB_PASSWORD)" == "" ]] || fail_ "nothing may be written when refusing"; pass

# ---- conflicts and dependencies ----
render() { :; }
RENDERED_JSON='{"services":{
  "authentik":        {"depends_on":{"authentik-db":{},"authentik-worker":{}},"labels":{"mediastack.managed":"true","mediastack.conflicts":"wizarr"}},
  "authentik-worker": {"labels":{"mediastack.shard":"authentik"}},
  "authentik-db":     {"labels":{"mediastack.shard":"authentik"}},
  "wizarr":           {"depends_on":{"jellyfin":{}},"labels":{"mediastack.managed":"true"}},
  "jellyfin":         {"labels":{"mediastack.managed":"true"}}}}'
[[ "$(svc_conflicts wizarr)" == authentik ]] || fail_ "a conflict declared on one side counts for both"; pass
[[ "$(conflicts_in jellyfin wizarr authentik)" == "authentik wizarr" ]] || fail_ "the conflicting pair: $(conflicts_in jellyfin wizarr authentik)"; pass
[[ -z "$(conflicts_in jellyfin authentik)" ]] || fail_ "no pair, no conflict"; pass
[[ -z "$(svc_deps authentik)" ]] || fail_ "a shard member is not a dependency to enable: $(svc_deps authentik)"; pass
[[ "$(svc_deps wizarr)" == jellyfin ]] || fail_ "ordinary dependencies are unchanged"; pass

# ---- a service an upgrade adds gets its UID before it first starts ----
# (found live: an install upgraded to authentik ran it as the images' default
# users — the UID was only allocated by `configure`)
info() { echo "INFO $*" >> "$T/info"; }
CUSTOM_DIR=$T/custom
printf 'UID_BASE=13000\nSONARR_UID=13001\nRADARR_UID=13028\n' > "$ENV_FILE"
_configure_selfheal
u=$(env_get AUTHENTIK_UID)
[[ "$u" =~ ^[0-9]+$ ]] && (( u > 13028 )) \
    || fail_ "a new service gets a UID above every existing one: '$u'"; pass
[[ -z "$(grep -E '_UID=[0-9]+$' "$ENV_FILE" | cut -d= -f2 | sort | uniq -d)" ]] || fail_ "allocated UIDs must be unique"; pass
before=$(cat "$ENV_FILE"); rm -f "$T/info"; _configure_selfheal
[[ "$(cat "$ENV_FILE")" == "$before" && ! -e "$T/info" ]] || fail_ "a second run changes nothing and says nothing"; pass
# an .env with no numeric UID yet: UID_BASE + 1, not a run stopped by grep's
# "no match" before its fallback (it was a pipe under pipefail, Nov 2026)
printf 'UID_BASE=13000\n' > "$ENV_FILE"
as_run _configure_selfheal; (( RC == 0 )) && [[ "$(env_get AUTHENTIK_UID)" =~ ^130[0-9][0-9]$ ]] \
    || fail_ "no UID yet: the base + 1, the run carrying on (rc $RC): $OUT"; pass
# a number a host user or group already holds is skipped: two identities never share one (12a.9)
printf 'UID_BASE=13000\nRADARR_UID=13028\n' > "$ENV_FILE"
( getent() { [[ "$2" == 13029 || ( "$1" == group && "$2" == 13030 ) ]]; }; _configure_selfheal >/dev/null )
[[ "$(grep -E '_UID=[0-9]+$' "$ENV_FILE" | grep -v RADARR | cut -d= -f2 | sort -n | sed -n 1p)" == 13031 ]] \
    || fail_ "the ids a host user (13029) and a host group (13030) hold are skipped: $(grep _UID= "$ENV_FILE" | paste -sd' ')"; pass
ENV_FILE=$T/no-such.env as_run uid_max
(( RC != 0 )) || fail_ "an unreadable .env is a failure, not 'no UID'"; pass
grep -q '^    _configure_selfheal' <(sed -n '/^provision() {/,/^}/p' mediastack.sh) \
    || fail_ "provision (up, enable) must allocate new services' UIDs"; pass

# ---- the portal's setup (services/authentik/blueprints/) ----
bp=services/authentik/blueprints/mediastack-portal.yaml
grep -q "^  name: $AUTHENTIK_BLUEPRINT\$" "$bp" || fail_ "the blueprint's name must be AUTHENTIK_BLUEPRINT ($AUTHENTIK_BLUEPRINT)"; pass
grep -q "^      slug: $AUTHENTIK_JOIN_FLOW\$" "$bp" || fail_ "the sign-up flow's slug must be AUTHENTIK_JOIN_FLOW"; pass
# household members are internal (external users never see the app dashboard), in frontend
grep -q 'name: mediastack-join-write' <<<"$(grep -A4 'model: authentik_stages_user_write.userwritestage' "$bp")" \
    && grep -q 'user_type: internal' <<<"$(sed -n '/name: mediastack-join-write/,/^  - /p' "$bp")" \
    && grep -q 'create_users_group: !KeyOf group-frontend' <<<"$(sed -n '/name: mediastack-join-write/,/^  - /p' "$bp")" \
    || fail_ "sign-up must create internal users in frontend"; pass
# the groups' names: the blueprint writes them out, the code reads PORTAL_* — held equal
[[ "$(awk '/id: group-frontend$/{f=1} f && /name:/{print $2; exit}' "$bp") $(awk '/id: group-admin$/{f=1} f && /name:/{print $2; exit}' "$bp")" == "$PORTAL_FRONTEND $PORTAL_ADMIN" ]] \
    || fail_ "the blueprint's group names are PORTAL_FRONTEND and PORTAL_ADMIN"; pass
[[ "$(grep -oP 'mediastack.auth.group: "\K[^"]+' services/navidrome/compose.yml)" == "$PORTAL_FRONTEND" ]] \
    || fail_ "Navidrome's household gate names PORTAL_FRONTEND"; pass
# the rename, in place and only while the old group exists — before the entries that find the new names
r=$(awk '/^  - model:/{m=$0} /id: group-rename-media-users$|id: group-rename-admins$|id: group-frontend$|id: group-admin$/{print $2}' "$bp" | paste -sd' ' -)
[[ "$r" == "group-rename-media-users group-rename-admins group-frontend group-admin" ]] || fail_ "the rename entries come first: $r"; pass
for pair in "media-users frontend" "admins admin"; do
    set -- $pair
    blk=$(sed -n "/id: group-rename-$1\$/,/^  - model:/p" "$bp")
    # authentik's importer merges an entry's identifiers OVER its attrs: found by
    # its name, the group would get the old name back (found live, 16 Nov 2026)
    grep -qF -- "- !Find [authentik_core.group, [name, $1]]" <<<"$blk" \
        && grep -qF -- "pk: !Find [authentik_core.group, [name, $1]]" <<<"$blk" \
        && ! grep -qE '^      name:' <<<"$(sed -n '/identifiers:/,/attrs:/p' <<<"$blk")" \
        && [[ "$(sed -n '/attrs:/,$p' <<<"$blk" | grep -cE "^      name: $2\$")" == 1 ]] \
        || fail_ "the rename of $1: only while it exists, found by its pk (never its name), given the new name: $blk"; pass
done
# wire and doctor: a group still under its old name fails, named
rc() { ( OLD=$1; ak_group_pk() { [[ " $OLD " == *" $1 "* ]] && echo "pk-$1"; return 0; }
         wfail() { echo "WFAIL $*"; }; d_fail() { echo "DFAIL $1"; }; warn() { echo "WARN $*"; }
         authentik_rename_check "$2" ) }
[[ -z "$(rc '' wfail)" ]] || fail_ "renamed: nothing said"; pass
[[ "$(rc 'media-users admins' d_fail)" == "DFAIL authentik: the portal's groups are not renamed — still there: media-users admins" ]] \
    || fail_ "doctor: both old groups still there, named: $(rc 'media-users admins' d_fail)"; pass
[[ "$(rc 'admins' wfail)" == "WFAIL authentik: the portal's groups are not renamed — still there: admins"* ]] || fail_ "wire: one left, a failure naming it: $(rc admins wfail)"; pass
grep -q 'authentik_rename_check d_fail' <(awk '/^authentik_doctor_accounts\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "doctor runs the rename check"; pass
! grep -qE 'KeyOf group-(media-users|admins)\b' "$bp" || fail_ "nothing in the blueprint points at the old groups' entries"; pass
grep -q 'continue_flow_without_invitation: false' <<<"$(sed -n '/name: mediastack-join-invitation/,/^  - /p' "$bp")" \
    || fail_ "sign-up must need an invitation"; pass
grep -q 'required: true' <<<"$(sed -n '/name: mediastack-join-email/,/^  - /p' "$bp")" || fail_ "email is required at sign-up"; pass
# one page: every field on the credentials stage, and only one prompt stage bound
[[ $(grep -c '!KeyOf field-' <<<"$(sed -n '/name: mediastack-join-credentials/,/^  - /p' "$bp")") == 6 ]] \
    || fail_ "sign-up is one page: all six fields on one stage"; pass
[[ "$(grep -A1 'target: !KeyOf flow-join' "$bp" | grep -c 'stage: !KeyOf stage-')" == 4 ]] || fail_ "four stages bound to sign-up: invitation, the page, write, login"; pass
sed -n '/^  authentik-worker:/,/^  authentik-db:/p' services/authentik/compose.yml > "$T/worker"
grep -q 'MEDIASTACK_PORTAL_TITLE: ${PORTAL_TITLE:-Mediastack}' "$T/worker" && grep -q 'MEDIASTACK_PORTAL_URL:' "$T/worker" \
    || fail_ "the worker passes the portal's name and address to the blueprint"; pass
grep -q -- '- ${CONFIG_ROOT}/authentik/blueprints:/blueprints/mediastack:ro' "$T/worker" \
    || fail_ "the worker mounts mediastack's blueprints read-only"; pass

# ---- invitations ----
TRAEFIK_ENV="AUTHENTIK_HOST=portal
STACK_DOMAIN=media.example.com"
printf '%s\n' "$TRAEFIK_ENV" > "$ENV_FILE"
svc_cname() { echo "c-$1"; }; c_health() { echo healthy; }
ak_api() {
    echo "$1 $2 ${3:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /flows/instances/?slug=mediastack-join") echo '{"results":[{"pk":"flow-uuid"}]}' ;;
        "POST /stages/invitation/invitations/")       echo '{"pk":"inv-uuid"}' ;;
        *) return 1 ;;
    esac
}
rm -f "$T/calls"
link=$(authentik_invite 7 | tail -1)
[[ "$link" == "https://portal.media.example.com/if/flow/mediastack-join/?itoken=inv-uuid" ]] || fail_ "invitation link: $link"; pass
body=$(grep '^POST' "$T/calls" | cut -d' ' -f3-)
[[ "$(jq -r '.single_use' <<<"$body")" == true && "$(jq -r '.flow' <<<"$body")" == flow-uuid ]] || fail_ "single use, bound to the sign-up flow: $body"; pass
exp=$(jq -r '.expires' <<<"$body"); want=$(date -u -d '+7 days' +%s); got=$(date -u -d "$exp" +%s)
(( got - want < 120 && want - got < 120 )) || fail_ "expires in 7 days: $exp"; pass
# the panel's Invite button: the link and nothing else, so its copy button copies just that
[[ "$(authentik_invite 7 "" 1)" == "https://portal.media.example.com/if/flow/mediastack-join/?itoken=inv-uuid" ]] \
    || fail_ "link only: one line, the link: $(authentik_invite 7 "" 1)"; pass

# ---- the base URL: set when unset or still ours, never over one set in the UI ----
# (the worker's values: as applied, unless a section below says otherwise)
authentik_applied_by_this_worker() { return 0; }
state_get() { cat "$T/state" 2>/dev/null || true; }
state_set() { echo "$2" > "$T/state"; }
wire_gate() { :; }; http_ready() { :; }; hr() { :; }; info() { :; }; svc_enabled() { [[ "$1" == authentik ]]; }
authentik_url() { echo http://127.0.0.1:9000; }
WIRE_DRY=0; WIRE_CHANGES=0; WIRE_FAILS=0
SYNCED=0; authentik_blueprints_sync() { SYNCED=$((SYNCED + 1)); }   # writes the gathered file with sudo: counted here, tested on its own
base() { # base CURRENT OURS -> the PATCH body sent, or "none"
    CUR=$1; rm -f "$T/calls"; if [[ -n "$2" ]]; then echo "$2" > "$T/state"; else rm -f "$T/state"; fi
    ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
        case "$1 $2" in
            "GET /admin/settings/") jq -cn --arg u "$CUR" '{base_url:$u, default_user_change_email:false, default_user_change_username:false}' ;;
            "PATCH /admin/settings/") : ;;
            "GET /managed/blueprints/?page=1&page_size=100") jq -cn --arg h "$BP_CUR" '{results:[{name:"Mediastack - Portal", status:"successful", last_applied_hash:$h, pk:"bp-1"}]}' ;;
        esac; }
    authentik_wire >/dev/null
    if grep -q '^PATCH' "$T/calls"; then grep '^PATCH' "$T/calls" | cut -d' ' -f3-; else echo none; fi
}
BP_CUR=$(authentik_portal_blueprint 2>/dev/null | sha512sum | cut -d' ' -f1)   # the setup as gathered (each enabled app's sign-in)
[[ "$(base "" "")" == '{"base_url":"https://portal.media.example.com"}' ]] || fail_ "unset: set it"; pass
[[ "$(base "https://old.media.example.com" "https://old.media.example.com")" == *portal.media.example.com* ]] || fail_ "still ours (a renamed host): re-point it"; pass
[[ "$(base "https://sso.mine.net" "")" == none ]] || fail_ "set in authentik's UI: never touched"; pass
[[ "$(base "https://portal.media.example.com" "")" == none ]] || fail_ "already right: no write"; pass
SYNCED=0; base "https://portal.media.example.com" "" >/dev/null; (( SYNCED == 1 )) || fail_ "wire authentik gathers the file before it reads its status (a disable runs wire, not up): $SYNCED"; pass
SYNCED=0; ( WIRE_DRY=1; authentik_wire >/dev/null 2>&1; echo "$SYNCED" > "$T/synced" ); [[ "$(cat "$T/synced")" == 0 ]] || fail_ "a dry run writes no file"; pass

# ---- the gate ----
svc_enabled() { [[ "$1" == authentik && -n "${AK_ON:-}" ]]; }
AK_ON=1; mw=$(traefik_gate_middleware)
[[ "$mw" == *"mediastack-gate:"*"forwardAuth:"*"http://authentik:9000/outpost.goauthentik.io/auth/traefik"* ]] \
    || fail_ "with authentik: the gate asks its outpost"; pass
AK_ON=; mw=$(traefik_gate_middleware)
[[ "$mw" == *"mediastack-gate:"* && "$mw" != *forwardAuth* ]] || fail_ "without authentik: the gate is a no-op (Wizarr mode keeps today's access)"; pass
# the portal's authorize page, rate-limited per address: one stale Dispatcharr
# tab retried its token refresh ~8 a second through the gate (found live 25 Nov 2026)
AK_ON=1; mw=$(traefik_gate_middleware)
[[ "$mw" == *$'mediastack-authorize-limit:\n      rateLimit:\n        average: 2\n        period: 1s\n        burst: 20'* ]] \
    || fail_ "with authentik: the authorize page's limit is defined: $mw"; pass
grep -qF 'traefik.http.routers.authentik-authorize.middlewares: "mediastack-authorize-limit@file"' services/authentik/compose.yml \
    && grep -qF 'traefik.http.routers.authentik-authorize.service: "authentik"' services/authentik/compose.yml \
    || fail_ "the authorize router carries the limit, onto authentik"; pass
# a tool with no login of its own: through the portal, or nobody
AK_ON=1; mw=$(traefik_gate_middleware)
[[ "$mw" == *$'mediastack-portal-only:\n      chain:\n        middlewares: [mediastack-gate]'* ]] || fail_ "with authentik: portal-only is the gate"; pass
AK_ON=; mw=$(traefik_gate_middleware)
[[ "$mw" == *$'mediastack-portal-only:\n      ipAllowList:\n        sourceRange: ["127.0.0.1/32"]'* ]] || fail_ "without authentik: portal-only refuses everyone through Traefik"; pass
r=$(edge_route_labels apprise notify 8000 APPRISE gate "" false)
[[ "$r" == *"routers.apprise.middlewares"$'\t'"mediastack-portal-only@file"* && "$r" != *mediastack-gate@file* ]] || fail_ "no login of its own: the route takes portal-only: $r"; pass
r=$(edge_route_labels sonarr sonarr 8989 SONARR gate "" "")
[[ "$r" == *"routers.sonarr.middlewares"$'\t'"mediastack-gate@file"* ]] || fail_ "its own login: the gate, as before: $r"; pass

# the provider is ADDED to the built-in outpost, never replacing what is there;
# akadmin joins admins once (the cards: the next block)
svc_enabled() { [[ "$1" == authentik ]]; }
authentik_gated() { printf '%s\n' apprise olivetin; }
authentik_household() { :; }
svc_url() { echo "https://$1.media.example.com"; }
svc_label() { echo "desc of $1"; }
rm -f "$T/state" "$T/calls"
ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /providers/proxy/?name__iexact=mediastack-gate") echo '{"results":[{"pk":7}]}' ;;
        "GET /outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") echo '{"results":[{"pk":"op-1","providers":[3],"config":{"log_level":"info","authentik_host":""}}]}' ;;
        "GET /core/groups/?search=admin") echo '{"results":[{"pk":"g-adm","name":"admin"},{"pk":"g-x","name":"superadmin"}]}' ;;
        "GET /core/groups/?search=frontend") echo '{"results":[{"pk":"g-mu","name":"frontend"}]}' ;;
        "GET /core/users/?username=akadmin") echo '{"results":[{"pk":1}]}' ;;
        "GET /core/applications/?superuser_full_list=true&page=1&page_size=100")
            echo '{"results":[{"slug":"mediastack-tool-apprise","pk":"a-1","meta_launch_url":"https://apprise.media.example.com"},{"slug":"mediastack-tool-oldsvc","pk":"a-9"},{"slug":"my-own-app","pk":"a-5"}]}' ;;
        "POST /core/applications/") echo '{"pk":"a-new"}' ;;
        "GET /policies/bindings/?target=a-1") echo '{"results":[{"group":"g-adm"}]}' ;;
        "GET /policies/bindings/?target=a-new") echo '{"results":[]}' ;;
        *) echo '{}' ;;
    esac; }
wire_authentik_gate >/dev/null
grep -qF 'PATCH /outposts/instances/op-1/ {"providers":[3,7]}' "$T/calls" || fail_ "the gate is added beside the outpost's providers: $(grep PATCH "$T/calls")"; pass
grep -qF 'POST /core/groups/g-adm/add_user/ {"pk":1}' "$T/calls" || fail_ "akadmin joins '$PORTAL_ADMIN' (not a lookalike group)"; pass
grep -qF "PATCH /outposts/instances/op-1/ {\"config\":{\"log_level\":\"info\",\"authentik_host\":\"$(authentik_portal)\"}}" "$T/calls" \
    || fail_ "the outpost sends sign-ins to the portal, the rest of its config kept: $(grep 'PATCH.*config' "$T/calls")"; pass
rm -f "$T/calls"; wire_authentik_gate >/dev/null
! grep -q 'add_user' "$T/calls" || fail_ "akadmin is added once — after that, 'admins' is yours"; pass

# ---- "successful" counts only for the current file (found live: right after
#      an update, the status still described the previous version) ----
BP_APPLIED=old; rm -f "$T/calls"
ak_api() { echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /managed/blueprints/?page=1&page_size=100")
            h=$BP_CUR; [[ "$BP_APPLIED" == old ]] && h=deadbeef
            jq -cn --arg h "$h" --arg st "${BP_STATUS:-successful}" --arg at "$BP_APPLIED" '{results:([{name:"Mediastack - Portal", status:$st, last_applied_hash:$h, last_applied:$at, pk:"bp-1"}]
                + ($ARGS.positional | map({path: ., status: "successful"})))}' --args "${AUTHENTIK_BLUEPRINT_NEEDS[@]}" ;;   # authentik's own defaults, listed beside ours
        "POST /managed/blueprints/bp-1/apply/") BP_APPLIED=new; echo '{}' ;;
        *) echo '{}' ;;
    esac; }
[[ "$(authentik_blueprint_status)" == outdated ]] || fail_ "an earlier file's success is 'outdated', not 'successful'"; pass
BP_STATUS=error; [[ "$(authentik_blueprint_status)" == error ]] || fail_ "a failed apply of a newer file says 'error', not 'outdated'"; pass
BP_STATUS=successful
BP_APPLIED=old; sleep() { :; }
[[ "$(authentik_blueprint_apply)" == successful ]] || fail_ "applying on demand brings the current file in"; pass
grep -q '^POST /managed/blueprints/bp-1/apply/' "$T/calls" || fail_ "the apply goes through authentik's API"; pass
# ---- one apply at a time (found live 25 Nov 2026: two at once took 7-10
#      minutes each, locking each other's rows; one ran past authentik's
#      10-minute limit) — one already queued or running is waited for ----
applies() { # -> "STATUS posts=N looks=M". BUSY: an apply in flight before ours, bringing in the cur(rent) or old file; RUN: looks an apply stays in flight; ST: what a requested apply leaves; UNREAD: task-list looks unanswered
    echo 0 > "$T/looks"; echo 0 > "$T/posts"; echo old > "$T/hash"; echo successful > "$T/st"
    echo "${BUSY:+$RUN}" > "$T/left"; echo "${BUSY:-}" > "$T/brings"
    sleep() { :; }; info() { :; }
    ak_api() { local l left b; case "$1 $2" in
        "GET /managed/blueprints/?page=1&page_size=100")
            h=deadbeef; if [[ "$(cat "$T/hash")" == cur ]]; then h=$BP_CUR; fi
            jq -cn --arg h "$h" --arg st "$(cat "$T/st")" '{results:([{name:"Mediastack - Portal", status:$st, last_applied_hash:$h, last_applied:"t1", pk:"bp-1"}]
                + ($ARGS.positional | map({path: ., status: "successful"})))}' --args "${AUTHENTIK_BLUEPRINT_NEEDS[@]}" ;;
        "GET /tasks/tasks/"*)
            echo "$2" > "$T/q"; l=$(( $(cat "$T/looks") + 1 )); echo "$l" > "$T/looks"
            if [[ " ${UNREAD:-} " == *" $l "* ]]; then return 1; fi
            left=$(cat "$T/left"); left=${left:-0}
            if (( left == 0 )); then echo '{"results":[]}'; return 0; fi
            echo $(( left - 1 )) > "$T/left"
            if (( left == 1 )); then b=$(cat "$T/brings")   # this apply ends: what it leaves
                if [[ "$b" == cur || ( "$b" == posted && "${ST:-successful}" == successful ) ]]; then echo cur > "$T/hash"; fi
                if [[ "$b" == posted ]]; then echo "${ST:-successful}" > "$T/st"; fi
            fi
            echo '{"results":[{"state":"running"}]}' ;;
        "POST /managed/blueprints/bp-1/apply/")
            echo $(( $(cat "$T/posts") + 1 )) > "$T/posts"; echo "$RUN" > "$T/left"; echo posted > "$T/brings"; echo '{}' ;;
        *) echo '{}' ;; esac; }
    st=$(authentik_blueprint_apply); echo "$st posts=$(cat "$T/posts") looks=$(cat "$T/looks")"
}
RUN=3 as_run applies
[[ "$OUT" == "successful posts=1 looks=5" ]] || fail_ "nothing in flight: one apply asked for, waited for until none is left: $OUT"; pass
BUSY=cur RUN=3 as_run applies
[[ "$OUT" == "successful posts=0 looks=4" ]] || fail_ "authentik's own apply already in flight: waited for, no second one started: $OUT"; pass
BUSY=old RUN=3 as_run applies
[[ "$OUT" == "successful posts=1 looks=9" ]] || fail_ "the one in flight applied the file as it was: then the current one, once: $OUT"; pass
ST=error RUN=3 as_run applies
[[ "$OUT" == "error posts=1 looks=5" ]] || fail_ "a failed apply is said as soon as it ends, not after the whole wait: $OUT"; pass
RUN=999999 as_run applies
[[ "$OUT" == "outdated posts=1 looks=$(( AUTHENTIK_APPLY_WAIT / 2 + 1 ))" ]] || fail_ "an apply that never ends: bounded, and not a success: $OUT"; pass
RUN=3 UNREAD=1 as_run applies
[[ "$OUT" == "unreadable (authentik's task list) posts=0 looks=1" ]] || fail_ "its task list unreadable: nothing asked for, said: $OUT"; pass
RUN=5 UNREAD="3 4" as_run applies
[[ "$OUT" == "successful posts=1 looks=9" ]] || fail_ "a look unanswered mid-apply (its API slows then) is looked at again: $OUT"; pass
q=$(cat "$T/q")
[[ "$q" == *"actor_name=authentik.blueprints.v1.tasks.apply_blueprint&"* && "$q" == *"rel_obj_id=bp-1&"* ]] \
    || fail_ "the task list asked for applies of this blueprint only: $q"; pass
for s in "${AUTHENTIK_TASK_INFLIGHT[@]}"; do [[ "$q" == *"aggregated_status=$s"* ]] || fail_ "in flight includes $s: $q"; done
[[ "$q" != *"=done"* && "$q" != *"=rejected"* ]] || fail_ "a finished task is not in flight: $q"; pass

# ---- the worker's values (the blueprint's !Env): authentik answers whether it
#      has them — its last apply after this worker was made — no copy kept here
#      (the audit, 26 Nov 2026: the digest record was where this step's bugs clustered) ----
by_wire() { # by_wire DRY BY-RC -> "applied|none fails=N ok-lines why"
    ( ak_api() { [[ "$1 $2" == "GET /admin/settings/" ]] && echo '{"base_url":"https://portal.media.example.com"}' || echo '{}'; }
      authentik_blueprint_status() { echo successful; }
      authentik_applied_by_this_worker() { return "$BYRC"; }
      authentik_blueprint_apply() { echo applied > "$T/app"; echo successful; }
      c_state() { echo exited; }; ok() { echo "OK $*"; }
      wire_authentik_identity() { :; }; wire_authentik_avatars() { :; }; wire_authentik_recovery() { :; }; wire_authentik_show_password() { :; }; wire_authentik_web_tokens() { :; }; wire_authentik_app_password_lifetime() { :; }; wire_authentik_alerts() { :; }
      wire_authentik_gate() { :; }
      rm -f "$T/app"; WIRE_DRY=$1 BYRC=$2 WIRE_FAILS=0
      authentik_wire > "$T/wout" 2>&1   # not in $( ): WIRE_FAILS is counted in this shell
      echo "$(cat "$T/app" 2>/dev/null || echo none) fails=$WIRE_FAILS $(grep -c 'portal setup applied' "$T/wout")$(grep -o 'before its worker was made' "$T/wout" | sed -n '1s/^/ /p')" )
}
[[ "$(by_wire 0 0)" == "none fails=0 1" ]] || fail_ "applied since this worker was made: current, no apply: $(by_wire 0 0)"; pass
[[ "$(by_wire 0 1)" == "applied fails=0 1" ]] || fail_ "applied before this worker was made: applied again: $(by_wire 0 1)"; pass
[[ "$(by_wire 1 1)" == "none fails=0 0 before its worker was made" ]] || fail_ "--verify: named, nothing applied, not called applied: $(by_wire 1 1)"; pass
[[ "$(by_wire 0 2)" == "none fails=1 0" ]] || fail_ "unreadable: a failure, never 'current': $(by_wire 0 2)"; pass
! grep -qE 'AUTHENTIK_BLUEPRINT_INPUTS|authentik_blueprint_inputs' services/authentik/*.sh || fail_ "no copy of the worker's values is kept"; pass
abw() { # abw LAST-APPLIED CREATED [STARTED] -> yes|no|unreadable ("-" for CREATED: the worker unreadable; LAST-APPLIED "x": authentik unreadable)
    ( authentik_blueprint_instance() { [[ "$A" != x ]] || return 1; jq -cn --arg a "$A" '{last_applied: $a}'; }
      sudo() { case "$*" in *'{{.Created}}'*) [[ "$S" != - ]] || return 1; echo "$S" ;; *'{{.State.StartedAt}}'*) echo "$R" ;; esac; }
      svc_cname() { echo w; }; A=$1 S=$2 R=${3:-$2}
      rc=0; authentik_applied_by_this_worker || rc=$?
      case $rc in 0) echo yes ;; 1) echo no ;; *) echo unreadable ;; esac )
}
unset -f authentik_applied_by_this_worker
# shellcheck disable=SC1090  # the real one, back from its stub
source <(sed -n '/^authentik_applied_by_this_worker() {/,/^}/p' services/authentik/authentik.sh)
[[ "$(abw 2026-11-14T07:12:13.904Z 2026-11-14T07:05:46.123456789Z)" == yes ]] || fail_ "applied after the worker was created: its values"; pass
[[ "$(abw 2026-11-14T07:00:00Z 2026-11-14T07:05:46Z)" == no ]] || fail_ "applied before the worker was created: maybe another's values"; pass
[[ "$(abw 2026-11-15T10:28:40Z 2026-11-15T10:24:57.30760565Z 2026-11-15T10:31:36.037480597Z)" == yes ]] \
    || fail_ "restarted after the apply (the first wire's restore point): still its values, never applied twice (found live 15 Nov 2026)"; pass
[[ "$(abw '' 2026-11-14T07:05:46Z)" == no ]] || fail_ "never applied: not current"; pass
[[ "$(abw 2026-11-14T07:12:13Z -)" == unreadable && "$(abw x 2026-11-14T07:05:46Z)" == unreadable ]] || fail_ "the worker or authentik unreadable: unreadable, never 'not current'"; pass
authentik_applied_by_this_worker() { return 0; }

# ---- a first start: one `wire` finishes it — authentik before jellyfin, and
#      wire waits (bounded) for the blueprint to be discovered ----
grep -qxP 'want\tuser-directory' services/jellyfin/wire.tsv && grep -qxP 'offer\tuser-directory' services/authentik/wire.tsv \
    || fail_ "authentik is wired before jellyfin (the user-directory relation: Jellyfin's portal sign-in needs the LDAP token; test-relations holds the order)"; pass
ak_api() { case "$1 $2" in
    "GET /managed/blueprints/?page=1&page_size=100")
        n=$(( $(cat "$T/seen") + 1 )); echo "$n" > "$T/seen"
        if (( n < BP_FOUND_AT )); then echo '{"results":[]}'
        else jq -cn --arg h "$BP_CUR" '{results:[{name:"Mediastack - Portal", status:"successful", last_applied_hash:$h, pk:"bp-1"}]}'; fi ;;
    *) echo '{}' ;;
esac; }
echo 0 > "$T/seen"; BP_FOUND_AT=3
[[ "$(authentik_blueprint_discovered)" == successful ]] || fail_ "discovered on a later look: its status"; pass
echo 0 > "$T/seen"; BP_FOUND_AT=999
[[ -z "$(authentik_blueprint_discovered)" ]] || fail_ "never discovered: empty"; pass
[[ "$(cat "$T/seen")" == $(( AUTHENTIK_DISCOVER_WAIT / 5 + 1 )) ]] || fail_ "the wait is bounded: $(cat "$T/seen") looks"; pass
first_start() { # first_start DRY DISCOVERED -> what authentik_wire did: "gate|nogate fails=N waited|nowait"
    ( ak_api() { [[ "$1 $2" == "GET /admin/settings/" ]] && echo '{"base_url":"https://portal.media.example.com"}' || echo '{}'; }
      authentik_blueprint_status() { echo ""; }
      authentik_blueprint_discovered() { echo waited > "$T/waited"; echo "$DISC"; }
      wire_authentik_gate() { echo gate > "$T/gated"; }; wire_authentik_avatars() { :; }; wire_authentik_recovery() { :; }; wire_authentik_show_password() { :; }; wire_authentik_web_tokens() { :; }; wire_authentik_app_password_lifetime() { :; }; wire_authentik_alerts() { :; }   # their own sections below
      rm -f "$T/waited" "$T/gated"; WIRE_DRY=$1 DISC=$2 WIRE_FAILS=0
      authentik_wire >/dev/null 2>&1
      echo "$(cat "$T/gated" 2>/dev/null || echo nogate) fails=$WIRE_FAILS $(cat "$T/waited" 2>/dev/null || echo nowait)" )
}
[[ "$(first_start 0 successful)" == "gate fails=0 waited" ]] || fail_ "discovered while waiting: the gate and cards follow in the same run: $(first_start 0 successful)"; pass
[[ "$(first_start 0 "")" == "nogate fails=1 waited" ]] || fail_ "never discovered: a failure, not a quiet success: $(first_start 0 "")"; pass
[[ "$(first_start 1 "")" == "nogate fails=0 nowait" ]] || fail_ "a dry run reports without waiting: $(first_start 1 "")"; pass
why_said() { # why_said STATUS APPLIED-HASH -> the reason wire gives for applying (dry run)
    ( ak_api() { [[ "$1 $2" == "GET /admin/settings/" ]] && echo '{"base_url":"https://portal.media.example.com"}' || echo '{}'; }
      authentik_blueprint_status() { echo "$ST"; }
      authentik_blueprint_instance() { jq -cn --arg h "$HASH" '{last_applied_hash:$h}'; }
      wire_authentik_gate() { :; }
      WIRE_DRY=1 ST=$1 HASH=$2; authentik_wire 2>&1 | sed -n 's/.*portal setup now (\(.*\))$/\1/p' )
}
[[ -z "$(why_said outdated "")" ]] || fail_ "a first start is never forced: $(why_said outdated "")"; pass
# a first start, for real: authentik's own first pass applies it (after its default
# flows, which the blueprint references — forced sooner it failed, found live Nov 2026)
first_pass() { # first_pass STATUS-AFTER-THE-WAIT -> "forced|waited-only fails=N gate|nogate"
    ( ak_api() { [[ "$1 $2" == "GET /admin/settings/" ]] && echo '{"base_url":"https://portal.media.example.com"}' || echo '{}'; }
      authentik_blueprint_status() { echo outdated; }
      authentik_blueprint_instance() { echo '{"last_applied_hash":""}'; }
      authentik_first_pass_wait() { echo "$AFTER"; }
      authentik_blueprint_apply() { echo forced > "$T/forced"; echo successful; }
      wire_authentik_identity() { :; }; wire_authentik_avatars() { :; }; wire_authentik_recovery() { :; }; wire_authentik_show_password() { :; }; wire_authentik_web_tokens() { :; }; wire_authentik_app_password_lifetime() { :; }; wire_authentik_alerts() { :; }
      wire_authentik_gate() { echo gate > "$T/gated"; }
      rm -f "$T/forced" "$T/gated"; WIRE_DRY=0 AFTER=$1 WIRE_FAILS=0
      authentik_wire >/dev/null 2>&1
      echo "$(cat "$T/forced" 2>/dev/null || echo waited-only) fails=$WIRE_FAILS $(cat "$T/gated" 2>/dev/null || echo nogate)" )
}
[[ "$(first_pass successful)" == "waited-only fails=0 gate" ]] || fail_ "applied by its own first pass: nothing forced, the gate follows: $(first_pass successful)"; pass
[[ "$(first_pass outdated)" == "waited-only fails=1 nogate" ]] || fail_ "not applied within the wait: a failure, still nothing forced: $(first_pass outdated)"; pass
[[ "$(first_pass error)" == "forced fails=0 gate" ]] || fail_ "its first pass failed (with its defaults applied): applied once more, the gate follows: $(first_pass error)"; pass
# the first pass applies everything at once, ours before its defaults (found
# live Nov 2026: ours 04:55:08, the defaults 04:55:46-04:56:09): an error while
# they are pending is provisional — wait for them; a clock ticks with each sleep
bp_clock() { # bp_clock NEEDS-APPLIED-AT -> "STATUS-RETURNED at TICK"
    ( echo 0 > "$T/tick"; sleep() { echo $(( $(cat "$T/tick") + 1 )) > "$T/tick"; }
      ak_api() { [[ "$1 $2" == "GET /managed/blueprints/?page=1&page_size=100" ]] || { echo '{}'; return 0; }
          local st=outdated; (( $(cat "$T/tick") >= NEEDS_AT )) && st=successful
          jq -cn --arg st "$st" '{results:([{name:"Mediastack - Portal", status:"error", last_applied_hash:"", pk:"bp-1"}]
              + ($ARGS.positional | map({path: ., status: $st})))}' --args "${AUTHENTIK_BLUEPRINT_NEEDS[@]}"; }
      NEEDS_AT=$1; st=$(authentik_first_pass_wait); echo "$st at $(cat "$T/tick")" )
}
[[ "$(bp_clock 4)" == "error at 4" ]] || fail_ "an error while its defaults are pending waits for them, then stands: $(bp_clock 4)"; pass
[[ "$(bp_clock 0)" == "error at 0" ]] || fail_ "an error with its defaults applied is final at once: $(bp_clock 0)"; pass
[[ "$(bp_clock 9999)" == "error at $(( AUTHENTIK_DISCOVER_WAIT / 5 ))" ]] || fail_ "the wait for them is bounded: $(bp_clock 9999)"; pass
# the first wire's restore point stops the stack: a first start of authentik
# stopped mid-pass starts its whole pass over (~3 min lost, found live Nov
# 2026) — wire lets that pass finish before the point, and only then
fw=$(awk '/^cmd_wire\(\)/,/^}/' lib/wire.sh)
settle=$(grep -n 'signin_is authentik.*authentik_first_pass_settle' <<<"$fw" | cut -d: -f1 || true)
take=$(grep -n 'backup_take manual "before the first wire"' <<<"$fw" | cut -d: -f1 || true)
[[ -n "$settle" && -n "$take" ]] && (( settle < take )) || fail_ "the first wire lets authentik's first pass finish before its restore point"; pass
settled() { # settled STATE READABLE-AT HASH -> "looks=N waited|nowait" (a clock ticks with each sleep)
    ( echo 0 > "$T/tick"; echo 0 > "$T/looks"; rm -f "$T/fpw"
      sleep() { echo $(( $(cat "$T/tick") + 1 )) > "$T/tick"; }
      c_state() { echo "$CST"; }
      authentik_blueprint_status() { echo $(( $(cat "$T/looks") + 1 )) > "$T/looks"
          if (( $(cat "$T/tick") < AT )); then echo "unreadable (HTTP 000)"; else echo outdated; fi; }
      authentik_blueprint_instance() { jq -cn --arg h "$HASH" '{last_applied_hash:$h}'; }
      authentik_first_pass_wait() { echo waited > "$T/fpw"; echo successful; }
      CST=$1 AT=$2 HASH=$3; authentik_first_pass_settle >/dev/null
      echo "looks=$(cat "$T/looks") $(cat "$T/fpw" 2>/dev/null || echo nowait)" )
}
[[ "$(settled exited 0 "")" == "looks=0 nowait" ]] || fail_ "authentik not running: nothing to wait for: $(settled exited 0 "")"; pass
[[ "$(settled running 0 abc)" == "looks=1 nowait" ]] || fail_ "applied before (a hash): not a first start, no wait: $(settled running 0 abc)"; pass
[[ "$(settled running 3 "")" == "looks=4 waited" ]] || fail_ "a first start: its API first, then its own first pass: $(settled running 3 "")"; pass
[[ "$(settled running 9999 "")" == "looks=$(( AUTHENTIK_DISCOVER_WAIT / 5 + 1 )) nowait" ]] || fail_ "never readable: bounded, and the restore point goes ahead: $(settled running 9999 "")"; pass
# the restore point waits for every apply of authentik's own, not ours alone:
# its defaults were still applying when the point stopped it, two deadlocked,
# its brand never came back (the matrix, 16 Dec 2026)
quiet_at() { # quiet_at QUIET-AT-TICK -> rc and the tick it returned at
    ( echo 0 > "$T/tick"; sleep() { echo $(( $(cat "$T/tick") + 1 )) > "$T/tick"; }; info() { :; }; warn() { echo "WARN $*" >&2; }
      authentik_applies_inflight() { (( $(cat "$T/tick") >= Q )) && echo 0 || echo 2; }
      Q=$1; rc=0; authentik_applies_quiet "the restore point" 2>/dev/null || rc=$?; echo "rc=$rc at $(cat "$T/tick")" )
}
[[ "$(quiet_at 3)" == "rc=0 at 3" ]] || fail_ "applies in flight: waited for until none: $(quiet_at 3)"; pass
[[ "$(quiet_at 9999)" == "rc=1 at $(( AUTHENTIK_DISCOVER_WAIT / 5 ))" ]] || fail_ "applies that never end: bounded, said: $(quiet_at 9999)"; pass
grep -A40 '^authentik_first_pass_settle()' services/authentik/authentik.sh | grep 'authentik_applies_quiet "the restore point"' >/dev/null \
    || fail_ "the first wire's restore point waits for authentik's own applies too"; pass
( eval "$QUIET_FN"; ak_api_all() { [[ "$1" == "/tasks/tasks/?actor_name=$AUTHENTIK_APPLY_TASK&aggregated_status=waiting_for_dependencies"* ]] && echo '{"results":[{},{}]}'; }
  [[ "$(authentik_applies_inflight)" == 2 ]] ) || fail_ "applies in flight: every blueprint's, from its task list"; pass
# one of authentik's own that failed is applied again; a disabled one, or ours, is not; failing again is the run's failure
heal() { # heal STATUS-AFTER -> what happened
    ( eval "$HEAL_FN"; authentik_blueprint_settled() { :; }; WIRE_DRY=0 WIRE_FAILS=0
      ok() { echo "OK $*"; }; wfail() { echo "FAIL $*"; }
      ak_api_all() { echo '{"results":[{"pk":"a","path":"default/default-brand.yaml","status":"error","enabled":true},
          {"pk":"b","path":"default/flow-default-authentication-flow.yaml","status":"error","enabled":false},
          {"pk":"c","path":"mediastack/mediastack-portal.yaml","status":"error","enabled":true},
          {"pk":"d","path":"default/flow-password-change.yaml","status":"successful","enabled":true}]}'; }
      ak_api() { case "$1 $2" in "POST /managed/blueprints/a/apply/") echo "applied a" >&2; echo '{}' ;; "GET /managed/blueprints/a/") echo "{\"status\":\"$AFTER\"}" ;; *) echo "unexpected $*" >&2; return 1 ;; esac; }
      AFTER=$1; wire_authentik_blueprints_healthy 2>&1 )
}
r=$(heal successful); [[ "$r" == *"applied a"*"OK authentik: its own default/default-brand.yaml applied again"* && "$r" != *unexpected* ]] || fail_ "a failed default of its own: applied again, said; disabled and ours left alone: $r"; pass
r=$(heal error); [[ "$r" == *"FAIL authentik: its own default/default-brand.yaml fails to apply (error)"* ]] || fail_ "failing again: the run's failure, named: $r"; pass
# a web page is never its API's answer: asked again, then said in one line (never the page)
page() { # page CODE BODY... -> the calls made and what ak_api said
    ( eval "$AKAPI_FN"; echo 0 > "$T/n"; sleep() { :; }; env_get() { echo tok; }; authentik_url() { echo http://ak; }
      scurl() { local n; n=$(( $(cat "$T/n") + 1 )); echo "$n" > "$T/n"; local b=${BODIES[$((n - 1))]:-${BODIES[-1]}}; printf '%s\n%s' "$b" "$CODE"; }
      CODE=$1; shift; BODIES=("$@"); out=$(ak_api PATCH /managed/blueprints/x/ '{}'); rc=$?; echo "calls=$(cat "$T/n") rc=$rc $out" )
}
r=$(page 500 '<!DOCTYPE html> <html lang="en">'); [[ "$r" == "calls=$((AK_API_RETRIES + 1)) rc=1 authentik answered HTTP 500 with a web page $((AK_API_RETRIES + 1)) times (PATCH /managed/blueprints/x/)"* ]] \
    || fail_ "a web page every time: asked again, then said in one line: $r"; pass
r=$(page 200 '<html>starting' '{"ok":true}'); [[ "$r" == 'calls=2 rc=0 {"ok":true}' ]] || fail_ "a web page, then its API: the answer: $r"; pass
r=$(page 400 '{"detail":"bad"}'); [[ "$r" == 'calls=1 rc=1 {"detail":"bad"}' ]] || fail_ "its API's refusal: once, as it said it: $r"; pass

# what our blueprint builds on is never applied from inside it: that
# re-applied authentik's defaults on every apply of ours, holding their rows
# locked (330 of 432 s, found live 25 Nov 2026)
! grep -q 'model: authentik_blueprints.metaapplyblueprint' services/authentik/blueprints/mediastack-portal.yaml \
    || fail_ "the blueprint applies another blueprint from inside its own apply"; pass
# the default brand by its pk: never by its domain, which would make a brand
# of our own before authentik's, and its own would then fail on the domain
grep -qF 'pk: !Find [authentik_brands.brand, [default, true]]' services/authentik/blueprints/mediastack-portal.yaml \
    && ! grep -qE '^ +domain: authentik-default' services/authentik/blueprints/mediastack-portal.yaml \
    || fail_ "the portal's name is set on authentik's default brand, found by its pk"; pass
# ---- sign-in: each app's client gathered from its folder (MVP 12b stage 3c) ----
gath() { # gath ENABLED... -> the portal's setup as gathered (stderr too), rc last
    ( printf 'STACK_DOMAIN=media.example.com\nAUTHENTIK_KAVITA_CLIENT_SECRET=KSEC\nAUTHENTIK_ABS_CLIENT_SECRET=ASEC\nAUTHENTIK_CLEANUPARR_CLIENT_SECRET=CSEC\n' > "$T/g.env"
      ENV_FILE=$T/g.env; ON=" $* "
      svc_enabled() { [[ "$ON" == *" $1 "* ]]; }; svc_url() { echo "https://$1.media.example.com"; }
      authentik_portal_blueprint 2>&1 ) }
out=$(gath kavita audiobookshelf cleanuparr)
[[ "$out" == "$(cat services/authentik/blueprints/mediastack-portal.yaml)"* ]] || fail_ "the gathered setup starts with ours, as it is"; pass
grep -qF 'client_secret: "KSEC"' <<<"$out" && grep -qF 'url: "https://kavita.media.example.com/signin-oidc"' <<<"$out" \
    && grep -qF 'client_secret: "ASEC"' <<<"$out" && grep -qF 'client_secret: "CSEC"' <<<"$out" \
    && grep -qF 'logout_uri: "https://kavita.media.example.com/signout-oidc"' <<<"$out" \
    || fail_ "each enabled app's client, its address and secret filled in"; pass
! grep -v '^[[:space:]]*#' <<<"$out" | grep -F '{{' >/dev/null || fail_ "no placeholder left outside a comment"; pass
grep -qF '# Filled in when gathered: {{self.url}}' <<<"$out" || fail_ "comments are copied as they are, never filled"; pass
out=$(gath kavita)
grep -q 'name: mediastack-oidc-kavita' <<<"$out" && ! grep -q 'name: mediastack-oidc-audiobookshelf\|name: mediastack-oidc-cleanuparr' <<<"$out" \
    || fail_ "only the enabled apps' clients"; pass
out=$( (printf 'STACK_DOMAIN=media.example.com\n' > "$T/g2.env"; ENV_FILE=$T/g2.env; svc_enabled() { [[ $1 == kavita ]]; }; svc_url() { echo "https://$1.media.example.com"; }
        authentik_portal_blueprint) 2>&1 ) && fail_ "a secret not made yet: refused"
[[ "$out" == *"sign-in.authentik.yaml line "*"AUTHENTIK_KAVITA_CLIENT_SECRET is empty in .env"* ]] || fail_ "an empty secret: named with its file and line: $out"; pass
mkdir -p "$T/myapp/wire"; printf 'MYAPP_KEY\tsecret\tok\tscript\t-\t-\tx\n' > "$T/myapp/env.tsv"
fill() { printf '%s\n' "$1" > "$T/myapp/wire/sign-in.authentik.yaml"
         ( printf 'MYAPP_KEY=%s\nAUTHENTIK_API_TOKEN=TOP\n' "${2:-k1}" > "$T/g3.env"; ENV_FILE=$T/g3.env; svc_url() { echo "https://$1.media.example.com"; }
           authentik_fill myapp "$T/myapp/wire/sign-in.authentik.yaml" 2>&1 ) }
[[ "$(fill '      client_secret: "{{env.MYAPP_KEY}}" # {{self.url}}')" == '      client_secret: "k1" # https://myapp.media.example.com' ]] || fail_ "two placeholders on a line, its own setting: filled"; pass
# the stack's own fragments may name authentik's settings (their client secrets live there); a household's
# own is held to its own env.tsv (12b stage 4c)
[[ "$(fill '      x: "{{env.AUTHENTIK_API_TOKEN}}"')" == '      x: "TOP"' ]] || fail_ "a setting authentik declares: filled, for the stack's own fragments"; pass
[[ "$( WF_OWN["myapp"]=1; fill '      x: "{{env.AUTHENTIK_API_TOKEN}}"')" == *"AUTHENTIK_API_TOKEN is not declared in myapp's env.tsv (a service of yours reads its own settings only)"* ]] \
    && [[ "$( WF_OWN["myapp"]=1; fill '      client_secret: "{{env.MYAPP_KEY}}"')" == '      client_secret: "k1"' ]] \
    || fail_ "a service of yours: its own settings filled, authentik's refused"; pass
[[ "$(fill '      x: "{{env.NOPE_KEY}}"')" == *"line 1: {{env.NOPE_KEY}} — NOPE_KEY is declared neither"* ]] || fail_ "an undeclared setting: refused, named"; pass
[[ "$(fill '      x: "{{secret}}"')" == *"line 1: {{secret}} — not a placeholder"* ]] || fail_ "an unknown placeholder: refused, named"; pass
[[ "$(fill '      x: "{{env.MYAPP_KEY}}"' 'a"b')" == *"has a quote, backslash or line break — refused"* ]] || fail_ "a value that would end its YAML string: refused"; pass
# ---- a household's own service's sign-in: a blueprint of its own, checked first (12b stage 4c) ----
own() { ( rel_load; WF_SERVICES+=(myapp); WF_NEED["myapp"]=""; WF_WANT["myapp"]="sign-in"; WF_OWN["myapp"]=1; WF_FILE["myapp"]="$T/myapp/wire.tsv"
          svc_enabled() { [[ $1 == myapp || $1 == kavita ]]; }; "$@" ) 2>&1; }
[[ "$(own authentik_sign_in_consumers)" == kavita && "$(own authentik_own_sign_in)" == myapp ]] || fail_ "a service of yours: never gathered into the portal's setup, a blueprint of its own"; pass
prob() { printf '%s\n' "$@" > "$T/myapp/wire/sign-in.authentik.yaml"; authentik_own_fragment_problem myapp "$T/myapp/wire/sign-in.authentik.yaml"; }
[[ -z "$(prob '  - model: authentik_providers_oauth2.oauth2provider' '    id: p' '    identifiers:' '      name: myapp-oidc' '    attrs:' '      client_id: myapp' '      name: Anything at all' \
         '  - model: authentik_policies.policybinding' '    identifiers:' '      target: !KeyOf app-myapp' '      group: !Find [authentik_core.group, [name, frontend]]' '      order: 0' '    attrs: {}')" ]] \
    || fail_ "a fragment whose names carry its service's, references and orders aside: taken"; pass
[[ "$(prob '  - model: x' '    identifiers:' '      name: mediastack-oidc-kavita' '    attrs:' '      client_id: myapp')" == *"line 3: a name it makes or takes over"*"must carry 'myapp'"* ]] || fail_ "an identifier of a core app's: refused, its line named"; pass
[[ "$(prob '  - model: x' '    identifiers:' '      name: myapp-x' '    attrs:' '      client_id: mediastack-kavita')" == *"line 5:"* ]] || fail_ "a client_id of a core app's: refused"; pass
[[ "$(prob '  - model: x' '    identifiers:' '      name: myapp-x' '    attrs:' '      secret: !Env [AUTHENTIK_SECRET_KEY, ""]')" == *"line 5: !Env and !File read authentik's own environment"* ]] || fail_ "!Env: refused"; pass
[[ "$(prob '  - model: x' '    attrs:' '      icon: !File /etc/passwd')" == *"!Env and !File"* ]] || fail_ "!File: refused"; pass
[[ "$(prob '# nothing here')" == *"has no blueprint entry"* ]] || fail_ "no entry: refused"; pass
rm -f "$T/myapp/wire/sign-in.authentik.yaml"
[[ "$(authentik_own_fragment_problem myapp "$T/myapp/wire/sign-in.authentik.yaml")" == *"ships no"* ]] || fail_ "no file: refused, said"; pass
printf '%s\n' '  - model: x' '    identifiers:' '      name: myapp-x' '    attrs:' '      client_secret: "{{env.MYAPP_KEY}}"' '      url: "{{self.url}}/cb"' > "$T/myapp/wire/sign-in.authentik.yaml"
out=$( printf 'MYAPP_KEY=k2\n' > "$T/g4.env"; ENV_FILE=$T/g4.env; svc_url() { echo "https://$1.media.example.com"; }; WF_OWN["myapp"]=1; WF_FILE["myapp"]="$T/myapp/wire.tsv"; authentik_own_blueprint myapp 2>&1 )
[[ "$out" == $'version: 1\nmetadata:\n  name: "Mediastack - yours: myapp"\n'*$'entries:\n  - model: x'*'client_secret: "k2"'*'url: "https://myapp.media.example.com/cb"' ]] \
    || fail_ "its blueprint: a header naming it, then its entries filled in: $out"; pass
# and it is YAML authentik can read (its tags aside): unquoted, the name's ": " made it a file authentik
# could not parse (found live, 15 Dec 2026) — parsed here, with a whoami-like fragment's tags
printf '%s\n' '  - model: authentik_core.application' '    id: app-myapp' '    identifiers:' '      slug: myapp-signin' '    attrs:' \
    '      provider: !KeyOf provider-myapp' '      flow: !Find [authentik_flows.flow, [slug, x]]' > "$T/myapp/wire/sign-in.authentik.yaml"
parsed=$( ENV_FILE=$T/g4.env; svc_url() { echo "https://$1.media.example.com"; }; WF_OWN["myapp"]=1; WF_FILE["myapp"]="$T/myapp/wire.tsv"
          authentik_own_blueprint myapp | python3 -I -c '
import sys, yaml
class L(yaml.SafeLoader): pass
L.add_multi_constructor("!", lambda l, suffix, node: None)
d = yaml.load(sys.stdin, Loader=L)
print(d["metadata"]["name"], len(d["entries"]), d["entries"][0]["identifiers"]["slug"])' 2>&1 )
[[ "$parsed" == "Mediastack - yours: myapp 1 myapp-signin" ]] || fail_ "its blueprint parses as YAML, its name whole: $parsed"; pass
# its apply: made known to authentik and applied by wire, not left to authentik's discovery (found live, 15 Dec 2026)
chk() { # chk INSTANCE-JSON APPLIED-STATUS -> what the check said, then the calls
    ( rm -f "$T/akc"; INST=$1 AST=$2
      WF_OWN["myapp"]=1; WF_FILE["myapp"]="$T/myapp/wire.tsv"; ENV_FILE=$T/g4.env
      authentik_own_sign_in() { echo myapp; }; svc_url() { echo "https://$1.media.example.com"; }
      authentik_blueprint_inflight() { echo 0; }; authentik_blueprint_settled() { :; }; state_get() { :; }; state_set() { :; }
      ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; info() { echo "INFO $*"; }
      H=$(authentik_own_blueprint myapp 2>/dev/null | sha512sum | cut -d' ' -f1)
      ak_api_all() { if [[ -n "$INST" ]]; then jq -cn --argjson i "$INST" --arg h "$H" '{results: [$i | if .last_applied_hash == "CUR" then .last_applied_hash = $h else . end]}'; else echo '{"results":[]}'; fi; }
      ak_api() { echo "$1 $2" >> "$T/akc"
          case "$1 $2" in
              "POST /managed/blueprints/") echo '{"pk":"bp-own"}' ;;
              "GET /managed/blueprints/"*) jq -cn --arg h "$H" --arg s "$AST" '{pk:"bp-own", status:$s, last_applied_hash:$h}' ;;
              *) echo '{}' ;;
          esac; }
      authentik_own_signin_check 2>&1; echo "--"; cat "$T/akc" 2>/dev/null || true ) }   # no call: no file
out=$(chk "" successful)
[[ "$out" == *"OK your own service 'myapp' signs in through the portal"* && "$out" == *$'POST /managed/blueprints/\nPOST /managed/blueprints/bp-own/apply/'* ]] \
    || fail_ "a new one: made known to authentik, applied, read back: $out"; pass
out=$(chk '{"pk":"bp-own","path":"mediastack/own-myapp.yaml","status":"successful","last_applied_hash":"CUR"}' successful)
[[ "$out" == *"signs in through the portal"* && "$out" != *POST* ]] || fail_ "applied already, the same file: nothing posted: $out"; pass
out=$(chk '{"pk":"bp-own","path":"mediastack/own-myapp.yaml","status":"successful","last_applied_hash":"OLD"}' error)
[[ "$out" == *"authentik refused its sign-in (error) — everything else signs in as before"* && "$out" == *"POST /managed/blueprints/bp-own/apply/"* && "$out" != *"POST /managed/blueprints/"$'\n'* ]] \
    || fail_ "a changed one refused: its existing blueprint applied again, a warning, never a failure: $out"; pass
sync_src=$(awk '/^authentik_blueprints_sync\(\)/,/^}/' services/authentik/authentik.sh)   # the source: a stub stands in for it above
grep -q 'AUTHENTIK_OWN_PREFIX' <<<"$sync_src" && grep -qF '"$keep" == *" $f "*' <<<"$sync_src" \
    || fail_ "the sync writes each one's own file, and keeps it from the clean-up"; pass
# the status compares with the file as gathered, which is what the worker hashes
grep -q 'mine=$(authentik_portal_blueprint 2> /dev/null | sha512sum' <(declare -f authentik_blueprint_status) || fail_ "the status hashes the gathered setup"; pass
grep -q 'install -o "$uid" -g mediacenter -m 600 "$tmp"' <(awk '/^authentik_blueprints_sync\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "the gathered setup holds client secrets: written readable by authentik alone"; pass
! grep -q 'MEDIASTACK_\(ABS\|KAVITA\|CLEANUPARR\)' services/authentik/compose.yml services/authentik/blueprints/mediastack-portal.yaml \
    || fail_ "authentik's compose and blueprint name no app's sign-in any more"; pass

# every object the blueprint looks up (!Find) comes from a prerequisite, or is
# made by authentik before any blueprint runs: the scope mappings were missed
# once (found live 12 Nov 2026: ours failed, providers-oauth2 applied after it)
finds=$(cat services/authentik/blueprints/mediastack-portal.yaml services/*/wire/sign-in.authentik.yaml | grep -oE '!Find \[[a-z0-9_.]+, \[[a-z_]+, [^]]+\]\]' | sort -u)   # the apps' sign-in fragments are gathered into it
[[ -n "$finds" ]] || fail_ "no !Find found in the blueprint: the pattern no longer matches it"
while IFS= read -r f; do
    case "$f" in
        '!Find [authentik_flows.flow, [slug, default-provider-authorization-implicit-consent]]')
            want=default/flow-default-provider-authorization-implicit-consent.yaml ;;
        '!Find [authentik_flows.flow, [slug, default-provider-invalidation-flow]]')
            want=default/flow-default-provider-invalidation.yaml ;;
        '!Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-'*)
            want=system/providers-oauth2.yaml ;;
        '!Find [authentik_brands.brand, [default, true]]')
            want=default/default-brand.yaml ;;
        '!Find [authentik_crypto.certificatekeypair, [name, authentik Self-signed Certificate]]')
            continue ;;   # made at start (authentik/crypto/apps.py, self_signed), before any blueprint
        '!Find [authentik_core.group, [name, media-users]]'|'!Find [authentik_core.group, [name, admins]]')
            # the groups' rename (Nov 2026): a condition, where finding nothing is the answer (a fresh install)
            grep -qF -- "- $f" services/authentik/blueprints/mediastack-portal.yaml || fail_ "$f outside a rename's conditions"
            continue ;;
        *) fail_ "the blueprint looks up $f: add the blueprint that makes it to the prerequisites" ;;
    esac
    [[ " ${AUTHENTIK_BLUEPRINT_NEEDS[*]} " == *" $want "* ]] || fail_ "$f comes from $want, which is not a prerequisite"
done <<<"$finds"; pass
# a forced apply waits for authentik to have APPLIED them — found is not enough
# (found live Nov 2026); never applied: no apply, the pending ones named
r=$( ( ak_api() { if [[ "$1 $2" == "POST /managed/blueprints/"* ]]; then echo APPLIED >> "$T/applied"; fi
                  echo '{"results":[{"path":"default/default-brand.yaml","status":"successful"},{"path":"default/flow-default-provider-authorization-implicit-consent.yaml","status":"outdated"}]}'; }
       sleep() { :; }; rm -f "$T/applied"; authentik_blueprint_apply ) )
[[ "$r" == "unreadable (authentik has not applied its own default/flow-default-provider-authorization-implicit-consent.yaml default/flow-default-provider-invalidation.yaml system/providers-oauth2.yaml yet)" && ! -e "$T/applied" ]] \
    || fail_ "its defaults found but not applied (or not found): nothing forced, the pending ones named: $r"; pass

# the reason printer is how a failure is reported: it never fails itself
r=$( ( set -Ee; trap 'echo TRAPPED; exit 9' ERR   # as wire runs it
       sudo() { echo '{"event": "Imported related module"}'; return 1; }; svc_cname() { echo w; }; authentik_blueprint_why ); echo "rc=$?" )
[[ "$r" == *"its validator finds nothing wrong now"*"rc=0" ]] || fail_ "the validator says nothing: said, and wire carries on: $r"; pass
r=$( ( sudo() { printf 'x\n  Entry invalid: flow not found {"entry": 1}\n'; }; svc_cname() { echo w; }; authentik_blueprint_why ) )
[[ "$r" == "Entry invalid: flow not found" ]] || fail_ "the validator's own words, trimmed: $r"; pass
[[ "$(why_said outdated abc123)" == "an earlier version is in place" ]] || fail_ "an older file applied: $(why_said outdated abc123)"; pass
[[ "$(why_said error abc123)" == "its last apply failed" ]] || fail_ "a failed apply: $(why_said error abc123)"; pass

# ---- ports close with the portal; logins trust it only once they have ----
printf 'COMPOSE_PROFILES=x\n' > "$ENV_FILE"
AK_ON=1; svc_enabled() { [[ "$1" == authentik && -n "${AK_ON:-}" ]]; }
gate_bind_sync >/dev/null; [[ "$(env_get MEDIASTACK_GATE_BIND)" == "127.0.0.1:" ]] || fail_ "with the portal: gated ports listen on 127.0.0.1"; pass
AK_ON=;  gate_bind_sync >/dev/null; [[ "$(env_get MEDIASTACK_GATE_BIND)" == "" ]] || fail_ "without it: gated ports reopen"; pass
svc_host() { echo "$1"; }; svc_cport() { echo 8989; }; svc_cname() { echo "c-$1"; }
sudo() { [[ "$1 $2" == "docker port" ]] && printf '%s' "$PORTS"; }
PORTS=$'127.0.0.1:8989\n';                svc_bound_local sonarr || fail_ "127.0.0.1 only: local"; pass
PORTS=$'0.0.0.0:8989\n[::]:8989\n';       ! svc_bound_local sonarr || fail_ "every address: not local"; pass
PORTS=$'127.0.0.1:8989\n0.0.0.0:8989\n';  ! svc_bound_local sonarr || fail_ "one open binding is enough to be reachable"; pass
PORTS="";                                 svc_bound_local sonarr || fail_ "nothing published: local"; pass
svc_label() { case "$2" in mediastack.auth) echo "${AUTH:-gate}" ;; mediastack.subdomain) [[ "$1" == authentik ]] && echo portal ;; esac; return 0; }
AK_ON=1 AUTH=gate PORTS=$'127.0.0.1:8989\n'; gate_trusted sonarr || fail_ "portal + gated + closed: trust it"; pass
AK_ON=1 AUTH=gate PORTS=$'0.0.0.0:8989\n';   ! gate_trusted sonarr || fail_ "still reachable by IP: keep its own login"; pass
AK_ON='' AUTH=gate PORTS=$'127.0.0.1:8989\n'; ! gate_trusted sonarr || fail_ "no portal: keep its own login"; pass
AK_ON=1 AUTH=native PORTS=$'127.0.0.1:8989\n'; ! gate_trusted sonarr || fail_ "not gated: keep its own login"; pass
AK_ON=1 AUTH=gate PORTS=$'127.0.0.1:8989\n'; ! GATE_UNTRUSTED=1 gate_trusted sonarr || fail_ "GATE_UNTRUSTED (disable authentik): no, though the portal still runs"; pass
unset -f sudo
# the arr's own login follows gate_trusted
arr_key() { echo k; }; arr_url() { echo http://x; }; arr_apiver() { echo v3; }
arr_forms_login() { echo "FORMS $1"; }
ensure_resource() { local m=$1; shift 4; shift; echo "ENSURE match=$m $*"; }
api() { echo '{"authenticationMethod":"forms","username":"u"}'; }
gate_trusted() { [[ -n "${TRUSTED:-}" ]]; }
TRUSTED=1; out=$(arr_login sonarr)
[[ "$out" == *'match=no'*'"authenticationMethod":"external"'* ]] || fail_ "trusted: switch to external: $out"; pass
TRUSTED=;  [[ "$(arr_login sonarr)" == "FORMS sonarr" ]] || fail_ "not trusted: its own forms login"; pass
# Traefik's dashboard: behind the gate with the portal, its own password without
AK_ON=1; grep -q 'middlewares: \[$(crowdsec_live && printf '"'"'crowdsec, '"'"')$(signin_is authentik && echo mediastack-gate || echo dash-auth)\]' services/traefik/edge.sh \
    || fail_ "the dashboard router chooses the gate or its password by account model"; pass

# disabling the portal: every arr's own login is verified BEFORE the profile
# changes and the ports reopen (never open to the LAN without a login)
body=$(sed -n '/^cmd_disable() {/,/^}/p' mediastack.sh)
v=$(grep -n 'still trusts the portal' <<<"$body" | sed -n 1p | cut -d: -f1)
e=$(grep -n 'env_set COMPOSE_PROFILES' <<<"$body" | sed -n 1p | cut -d: -f1)
g=$(grep -n 'gate_bind_sync' <<<"$body" | sed -n 1p | cut -d: -f1)
[[ -n "$v" && -n "$e" && -n "$g" ]] && (( v < e && e < g )) || fail_ "disable authentik: logins verified, then the profile, then the ports"; pass

# ... and so is every other tool's: its <svc>_gate_login, untrusted, before the
# profile changes; one failure, or one not running, stops it there (found 18
# Nov 2026: Bazarr, qBittorrent and LazyLibrarian were left open)
dis() { # dis -> "rc=N" then the calls; FAILS / NOTRUN: the service that fails / is stopped
    ( rm -f "$T/dcalls"
      load_env() { :; }; svc_deps() { :; }; arr_instances() { :; }; ok() { :; }; info() { :; }
      svc_enabled() { [[ " authentik bazarr qbittorrent lazylibrarian sonarr " == *" $1 "* ]]; }
      env_get() { [[ "$1" == COMPOSE_PROFILES ]] && echo "authentik,bazarr,qbittorrent,lazylibrarian,sonarr"; return 0; }
      svc_enabled_managed() { printf '%s\n' authentik bazarr lazylibrarian qbittorrent sonarr; }
      svc_cname() { echo "c-$1"; }; c_state() { [[ "$1" == "c-${NOTRUN:-none}" ]] && echo exited || echo running; }
      for g in bazarr qbittorrent lazylibrarian; do
          eval "${g}_gate_login() { echo \"gate-login $g untrusted=\${GATE_UNTRUSTED:-}\" >> \"\$T/dcalls\"; [[ \"\${FAILS:-}\" == $g ]] && WIRE_FAILS=\$((WIRE_FAILS + 1)); return 0; }"
      done
      env_set() { echo "env_set $1" >> "$T/dcalls"; }; reconcile_disabled() { echo reconcile >> "$T/dcalls"; }
      gate_bind_sync() { echo gate_bind_sync >> "$T/dcalls"; }; vpn_gen() { :; }; DC() { echo "DC $*" >> "$T/dcalls"; }
      traefik_ensure() { echo traefik_ensure >> "$T/dcalls"; }
      svc_exists() { :; }; unwire_service() { echo "unwire $*" >> "$T/dcalls"; UNWIRE_COUNT=0; }
      disable_rewire() { echo rewire >> "$T/dcalls"; }
      rc=0; ( cmd_disable authentik ) > "$T/dout" 2>&1 || rc=$?
      echo "rc=$rc"; cat "$T/dcalls" 2>/dev/null )
}
o=$(dis)
[[ "$(paste -sd'|' <<<"$o")" == "rc=0|gate-login bazarr untrusted=1|gate-login lazylibrarian untrusted=1|gate-login qbittorrent untrusted=1|env_set COMPOSE_PROFILES|reconcile|gate_bind_sync|traefik_ensure|DC up -d --remove-orphans|unwire authentik save|rewire" ]] \
    || fail_ "disable authentik: every tool's login back, untrusted, before the profile and the ports; Traefik's gate regenerated before the tools restart; then what others hold for it out, the rest rewired: $(paste -sd'|' <<<"$o")"; pass
o=$(FAILS=qbittorrent dis)
[[ "$o" == rc=1* ]] && ! grep -q 'env_set COMPOSE_PROFILES' <<<"$o" && grep -q 'could not get their own login back (above) — authentik stays enabled, ports stay closed' "$T/dout" \
    || fail_ "one tool's login not back: stop, the portal and the closed ports kept: $o $(cat "$T/dout")"; pass
o=$(NOTRUN=lazylibrarian dis)
[[ "$o" == rc=1* ]] && ! grep -q 'env_set COMPOSE_PROFILES' <<<"$o" && grep -q 'lazylibrarian is not running, so its own login cannot be put back' "$T/dout" \
    || fail_ "a tool stopped: its login cannot be put back — stop before the ports reopen: $o $(cat "$T/dout")"; pass

# every arr-family login goes through arr_login — Prowlarr and a credential
# rotation included (found live: Prowlarr kept asking twice)
grep -q '^    arr_login prowlarr' services/prowlarr/prowlarr.sh || fail_ "wire prowlarr: its login follows the trust rule"; pass
grep -q 'arr_login "\$s"' <<<"$(sed -n '/^sc_rotate_arr() {/,/^}/p' services/_arr/arr.sh)" || fail_ "set-credentials arr: back to trusting the portal after the rotation"; pass
grep -q 'for a in $(arr_instances) $(svc_enabled prowlarr && echo prowlarr)' <<<"$(sed -n '/^cmd_disable() {/,/^}/p' mediastack.sh)" \
    || fail_ "disable authentik restores Prowlarr's login too"; pass

# ---- credentials: the API keys companion apps need, with their addresses ----
svc_label() { [[ "$1 $2" == "sonarr mediastack.arrtype" ]] && echo sonarr; return 0; }
arr_key() { [[ "$1" == sonarr ]] && echo SONKEY; [[ "$1" == prowlarr ]] && echo; return 0; }
bazarr_key() { echo BAZKEY; }
svc_url() { echo "https://$1.media.example.com"; }
[[ "$(credentials_key_rows sonarr)" == $'API key\tSONKEY\naddress\thttps://sonarr.media.example.com' ]] || fail_ "an arr: its key and address: $(credentials_key_rows sonarr)"; pass
[[ "$(credentials_key_rows bazarr)" == $'API key\tBAZKEY\naddress\thttps://bazarr.media.example.com' ]] || fail_ "bazarr's key"; pass
[[ "$(credentials_key_rows prowlarr)" == *'not created yet'* ]] || fail_ "a key not minted yet says so"; pass
! credentials_key_rows kavita >/dev/null || fail_ "a service with no key for your apps: no rows"; pass
grep -q 'also sends a device password as a header' lib/access.sh || fail_ "behind the portal: how the app gets through"; pass

# ---- the stack network: Traefik's fixed address outside the pool ----
cidr_has 172.31.250.0/24 172.31.250.2 && ! cidr_has 172.31.250.128/25 172.31.250.2 && cidr_has 10.0.0.0/8 10.200.3.4 \
    || fail_ "cidr_has"; pass
printf '' > "$ENV_FILE"; [[ -z "$(network_problems)" ]] || fail_ "the defaults agree: $(network_problems)"; pass
# its pair test compares names bytewise: a locale that collates two names equal skipped their overlap (a code review, Dec 2026)
awk '/^network_problems\(\)/,/^}/' lib/networks.sh | grep -E '^    local LC_ALL=C ' >/dev/null || fail_ "network_problems compares in the C locale"; pass
printf 'TRAEFIK_BACKEND_ADDRESS=172.31.250.200\n' > "$ENV_FILE"
[[ "$(network_problems)" == *"inside MEDIASTACK_BACKEND_IP_RANGE"* ]] || fail_ "Traefik inside the pool is a problem"; pass
printf 'TRAEFIK_BACKEND_ADDRESS=10.9.9.9\n' > "$ENV_FILE"
[[ "$(network_problems)" == *"not inside MEDIASTACK_BACKEND_SUBNET"* ]] || fail_ "Traefik outside the network is a problem"; pass
# gluetun's too: in the pool, another container's tracked connections are taken for its own
printf 'GLUETUN_ADDRESS=172.31.250.131\n' > "$ENV_FILE"
[[ "$(network_problems)" == *"GLUETUN_ADDRESS (172.31.250.131) is inside MEDIASTACK_BACKEND_IP_RANGE"* ]] || fail_ "gluetun inside the pool is a problem"; pass
printf 'GLUETUN_ADDRESS=172.31.250.2\n' > "$ENV_FILE"
[[ "$(network_problems)" == *"the same address"* ]] || fail_ "gluetun on Traefik's address is a problem"; pass
# the frontend (lib/networks.tsv): its own range, Traefik's address in it outside the pool, apart from the backend's
printf 'TRAEFIK_FRONTEND_ADDRESS=172.31.251.200\n' > "$ENV_FILE"
[[ "$(network_problems)" == *"TRAEFIK_FRONTEND_ADDRESS (172.31.251.200) is inside MEDIASTACK_FRONTEND_IP_RANGE"* ]] || fail_ "Traefik inside the frontend's pool is a problem"; pass
printf 'TRAEFIK_FRONTEND_ADDRESS=172.31.250.2\n' > "$ENV_FILE"
[[ "$(network_problems)" == *"TRAEFIK_FRONTEND_ADDRESS (172.31.250.2) is not inside MEDIASTACK_FRONTEND_SUBNET"* ]] || fail_ "Traefik's frontend address outside the frontend is a problem"; pass
printf 'MEDIASTACK_FRONTEND_SUBNET=172.31.250.0/24\nMEDIASTACK_FRONTEND_IP_RANGE=172.31.250.128/25\nTRAEFIK_FRONTEND_ADDRESS=172.31.250.5\n' > "$ENV_FILE"
[[ "$(network_problems)" == *"overlap"* ]] || fail_ "two zones sharing a range is a problem: $(network_problems)"; pass
# the one network from before the zones goes at the next up: the stack down once, then the network removed
ne() { # ne LEGACY(yes|no) -> what was done
    ( printf '' > "$ENV_FILE"; : > "$T/ne"
      DC() { echo "DC $*" >> "$T/ne"; }; warn() { echo "WARN" >> "$T/ne"; }; ok() { :; }
      sudo() { case "$*" in
          "docker network inspect mediastack") [[ "$LEG" == yes ]] ;;
          "docker network inspect mediastack-"*) n=${4#mediastack-}; env_get "MEDIASTACK_${n^^}_SUBNET" ;;   # each where it should be
          "docker network rm mediastack") echo "RM mediastack" >> "$T/ne" ;;
      esac; }
      LEG=$1 network_ensure >/dev/null 2>&1; paste -sd'|' "$T/ne" )
}
# schema 57: the old settings renamed, values kept; the overlay from before (naming 'mediastack') gone
mig=$( ( printf 'MEDIASTACK_SUBNET=10.20.0.0/24\nTRAEFIK_ADDRESS=10.20.0.2\n' > "$ENV_FILE"; OVERLAY_FILE=$T/old-overlay.yml; echo 'networks: [mediastack]' > "$OVERLAY_FILE"
         info() { :; }; migrate_env_56_to_57; echo "$(grep -E '^(MEDIASTACK_|TRAEFIK_)' "$ENV_FILE" | sort | paste -sd' ' -) overlay=$([[ -e "$OVERLAY_FILE" ]] && echo kept || echo gone)" ) )
[[ "$mig" == "MEDIASTACK_BACKEND_SUBNET=10.20.0.0/24 MEDIASTACK_FRONTEND_IP_RANGE=172.31.251.128/25 MEDIASTACK_FRONTEND_SUBNET=172.31.251.0/24 TRAEFIK_BACKEND_ADDRESS=10.20.0.2 TRAEFIK_FRONTEND_ADDRESS=172.31.251.2 overlay=gone" ]] \
    || fail_ "schema 57: renamed with their values, the frontend added, the stale overlay gone: $mig"; pass
[[ "$(ne no)" == "" ]] || fail_ "no old network: nothing done: $(ne no)"; pass
# schema 58: Jellyfin's port follows the domain — an open one (the old default) follows, a closed one stays closed
m58() { ( printf '%b' "$1" > "$ENV_FILE"; info() { echo "INFO"; }; warn() { echo "WARN"; }; o=$(migrate_env_57_to_58); echo "$(grep -E '^JELLYFIN_' "$ENV_FILE" | paste -sd' ' -)|$o" ) }
[[ "$(m58 'STACK_DOMAIN=media.example.com\nJELLYFIN_ADDRESS=\n')" == "JELLYFIN_BIND=|WARN" ]] || fail_ "schema 58, a domain, open before: follows it, said loudly (TV apps to repoint): $(m58 'STACK_DOMAIN=media.example.com\nJELLYFIN_ADDRESS=\n')"; pass
[[ "$(m58 'JELLYFIN_ADDRESS=127.0.0.1\n')" == "JELLYFIN_BIND=127.0.0.1:|INFO" ]] || fail_ "schema 58, closed before: stays closed: $(m58 'JELLYFIN_ADDRESS=127.0.0.1\n')"; pass
[[ "$(m58 'STACK_DOMAIN=\n')" == "JELLYFIN_BIND=|INFO" ]] || fail_ "schema 58, no setting and no domain: follows (the LAN, as before): $(m58 'STACK_DOMAIN=\n')"; pass

[[ "$(ne yes)" == "WARN|DC down --remove-orphans|RM mediastack" ]] || fail_ "the old network: said, the stack down once, then it goes: $(ne yes)"; pass

# ---- who may name the user: Traefik's frontend address while the portal runs (Navidrome is on the frontend), nobody otherwise ----
printf 'TRAEFIK_BACKEND_ADDRESS=172.31.250.2\nTRAEFIK_FRONTEND_ADDRESS=172.31.251.2\n' > "$ENV_FILE"
svc_enabled() { [[ "$1" == authentik && -n "${AK_ON:-}" ]]; }
AK_ON=1; gate_bind_sync >/dev/null; [[ "$(env_get MEDIASTACK_GATE_TRUST)" == 172.31.251.2/32 ]] || fail_ "trust: Traefik's frontend address only"; pass
AK_ON='';  gate_bind_sync >/dev/null; [[ "$(env_get MEDIASTACK_GATE_TRUST)" == "" ]] || fail_ "no portal: trust nobody"; pass
grep -q 'ND_EXTAUTH_TRUSTEDSOURCES=${MEDIASTACK_GATE_TRUST:-}' services/navidrome/compose.yml || fail_ "Navidrome trusts exactly MEDIASTACK_GATE_TRUST"; pass
for AK_ON in 1 ''; do
    mw=$(traefik_gate_middleware)
    [[ "$mw" == *"mediastack-strip:"*'X-authentik-username: ""'* ]] || fail_ "the strip middleware exists in both account models"; pass
done

# ---- household apps: their own cards; Navidrome's carries its household gate ----
svc_enabled_managed() { printf '%s\n' sonarr navidrome jellyfin seerr kavita; }
svc_label() { case "$1:$2" in
    sonarr:mediastack.auth) echo gate ;; navidrome:mediastack.auth) echo gate ;;
    navidrome:mediastack.auth.group) echo frontend ;;
    navidrome:mediastack.user_facing|jellyfin:mediastack.user_facing|seerr:mediastack.user_facing|kavita:mediastack.user_facing) echo true ;;
    jellyfin:mediastack.auth|seerr:mediastack.auth|kavita:mediastack.auth) echo native ;;
    jellyfin:mediastack.tier|kavita:mediastack.tier) echo frontend ;; seerr:mediastack.access.of) echo jellyfin ;;
    authentik:mediastack.subdomain) echo portal ;;
    *:mediastack.desc) echo "desc of ${1%%:*}" ;; esac; }
unset -f authentik_gated authentik_household
# shellcheck disable=SC1090  # the two real functions, back from their stubs
source <(sed -n '/^authentik_gated() {/,/^}/p; /^authentik_household() {/,/^}/p' services/authentik/authentik.sh)
[[ "$(authentik_gated | tr '\n' ' ')" == "sonarr " ]] || fail_ "the household-gated app is not an admin tool: $(authentik_gated)"; pass
[[ "$(authentik_household | tr '\n' ' ')" == "navidrome jellyfin seerr kavita " ]] || fail_ "household apps by mediastack.user_facing"; pass
[[ "$(svc_enabled() { :; }; authentik_native_ruled | tr '\n' ' ')" == "jellyfin kavita " ]] || fail_ "under the rule, signing people in themselves: Jellyfin and Kavita (a tier label) — not Seerr, not the gated"; pass
[[ "$(svc_enabled() { :; }; svc_access_of seerr) $(svc_enabled() { :; }; svc_access_of jellyfin) $(svc_enabled() { :; }; svc_access_of navidrome)" == "jellyfin jellyfin " ]] \
    || fail_ "whose rule a card follows: Seerr Jellyfin's, Jellyfin its own, others none here"; pass
[[ -z "$(svc_enabled() { [[ "$1" != jellyfin ]]; }; svc_access_of seerr)" ]] || fail_ "Seerr with Jellyfin off: no rule to follow"; pass
# ---- every gated app its own gate (decision 7, docs/design-access.md): its
#      group, its provider, its card carrying the rule — on the outpost only
#      once the card's bindings read back (an unbound application admits
#      everyone signed in) ----
AK_APPS='{"results":[
  {"slug":"mediastack-tool-sonarr","pk":"a-ts","meta_launch_url":"https://sonarr.media.example.com"},
  {"slug":"mediastack-tool-oldsvc","pk":"a-to"},
  {"slug":"my-own-app","pk":"a-mine"},
  {"slug":"mediastack-app-audiobookshelf","pk":"a-k"},
  {"slug":"mediastack-app-navidrome","pk":"a-nav","provider":42,"group":"Media","meta_launch_url":"https://navidrome.media.example.com"}]}'
gates_run() { # gates_run [DRY] [REFUSE-BINDINGS] — wire_authentik_cards against a stateful authentik; calls in $T/calls
    ( WIRE_DRY=${1:-0} WIRE_FAILS=0 NOBIND=${2:-0}
      rm -f "$T/calls" "$T/made" "$T/patched" "$T/written"; touch "$T/written"; eval "$(declare -f ak_written | sed 's/^ak_written ()/ak_written_ ()/')"
      ak_written() { echo "$*" >> "$T/written"; ak_written_ "$@"; }   # what this run wrote, for the read-back check below
      printf 'a-nav g-mu\na-nav g-adm\n' > "$T/bind"   # Navidrome's card as wired before: the household and its admins
      printf 'a-ldap g-mu\na-ldap g-adm\n' >> "$T/bind"   # the LDAP application, as the blueprint bound it before slice B
      printf 'admin g-adm\nfrontend g-mu\n' > "$T/groups"; echo '[6]' > "$T/op"; echo 'mediastack-ldap a-ldap' > "$T/apps"
      svc_enabled() { [[ " sonarr navidrome jellyfin seerr kavita " == *" $1 "* ]]; }
      ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
        case "$1 $2" in
          # the lists wire's cards read once (ak_snapshot_take), from the same state the one-item reads answer from
          "GET /core/applications/?superuser_full_list=true&page=1&page_size=100")
              awk '{printf "%s{\"slug\":\"%s\",\"pk\":\"%s\"}", (n++?",":""), $1, $2} BEGIN{printf "["} END{print "]"}' "$T/apps" \
                  | jq -c --argjson a "$AK_APPS" '{results: ($a.results + [.[] | select(.slug as $s | $a.results | map(.slug) | index($s) | not)]), pagination: {next: 0}}' ;;
          "GET /core/groups/?include_users=false&page=1&page_size=100")
              awk '{printf "%s{\"name\":\"%s\",\"pk\":\"%s\"}", (n++?",":""), $1, $2} BEGIN{printf "{\"results\":["} END{print "],\"pagination\":{\"next\":0}}"}' "$T/groups" ;;
          "GET /providers/proxy/?page=1&page_size=100")
              son='[]'
              if [[ -n "${MOVED:-}" ]]; then son='[{"name":"mediastack-app-sonarr","pk":50,"external_host":"https://old.example.com","access_token_validity":"hours=24"}]'
              elif [[ -n "${SHORT:-}" ]]; then son='[{"name":"mediastack-app-sonarr","pk":50,"external_host":"https://sonarr.media.example.com","access_token_validity":"hours=1"}]'
              elif [[ -f "$T/made" ]]; then son='[{"name":"mediastack-app-sonarr","pk":50,"external_host":"https://sonarr.media.example.com","access_token_validity":"hours=24"}]'; fi
              jq -cn --argjson s "$son" '{results: ([{"name":"mediastack-house-navidrome","pk":42,"external_host":"https://navidrome.media.example.com"}] + $s), pagination: {next: 0}}' ;;
          "GET /policies/bindings/?page=1&page_size=100")
              awk '{printf "%s{\"target\":\"%s\",\"group\":\"%s\",\"pk\":\"%s~%s\"}", (n++?",":""), $1, $2, $1, $2} BEGIN{printf "{\"results\":["} END{print "],\"pagination\":{\"next\":0}}"}' "$T/bind" ;;
          "GET /core/groups/?search="*) awk -v q="${2#*=}" 'index($1,q){printf "%s{\"name\":\"%s\",\"pk\":\"%s\"}", (n++?",":""), $1, $2} BEGIN{printf "{\"results\":["} END{print "]}"}' "$T/groups" ;;
          "POST /core/groups/") n=$(jq -r .name <<<"$3"); echo "$n g-$n" >> "$T/groups"; echo "{\"pk\":\"g-$n\"}" ;;
          "GET /providers/proxy/?name__iexact=mediastack-house-navidrome") echo '{"results":[{"pk":42,"external_host":"https://navidrome.media.example.com"}]}' ;;
          "GET /providers/proxy/?name__iexact=mediastack-app-sonarr") if [[ -n "${MOVED:-}" ]]; then echo '{"results":[{"pk":50,"external_host":"https://old.example.com","access_token_validity":"hours=24"}]}'
              elif [[ -n "${SHORT:-}" ]]; then echo '{"results":[{"pk":50,"external_host":"https://sonarr.media.example.com","access_token_validity":"hours=1"}]}'
              elif [[ -f "$T/made" ]]; then echo '{"results":[{"pk":50,"external_host":"https://sonarr.media.example.com","access_token_validity":"hours=24"}]}'; else echo '{"results":[]}'; fi ;;
          "GET /providers/proxy/?name__iexact="*) echo '{"results":[]}' ;;
          "POST /providers/proxy/") echo made > "$T/made"; [[ -n "${LATE:-}" ]] && { echo 'no answer within 90s'; return 1; }; echo '{"pk":50}' ;;
          "PATCH /providers/proxy/"*)   # authentik checks a partial update as a full proxy unless mode says otherwise
              jq -e '.mode == "forward_single"' <<<"$3" >/dev/null || { echo '{"internal_host":["Internal host cannot be empty when forward auth is disabled."]}'; return 1; }
              echo '{}' ;;
          "GET /flows/instances/?slug="*) echo '{"results":[{"pk":"flow-x"}]}' ;;
          "GET /providers/oauth2/?client_id=mediastack-kavita") echo '{"results":[{"pk":77}]}' ;;   # Kavita signs in through OIDC: its card is that application
          "GET /providers/oauth2/?client_id="*) echo '{"results":[]}' ;;
          "POST /core/applications/") sl=$(jq -r .slug <<<"$3"); echo "$sl a-$sl" >> "$T/apps"; echo "{\"pk\":\"a-$sl\"}" ;;
          "PATCH /core/applications/"*/) sl=${2#/core/applications/}; sl=${sl%/}; echo "$sl" >> "$T/patched"   # authentik answers with the application
              pk=$(awk -v s="$sl" '$1==s{print $2}' "$T/apps"); [[ "$sl" == mediastack-app-navidrome ]] && pk="a-nav"; echo "{\"pk\":\"$pk\"}" ;;
          "GET /core/applications/"*/) sl=${2#/core/applications/}; sl=${sl%/}
              pk=$(awk -v s="$sl" '$1==s{print $2}' "$T/apps"); [[ "$sl" == mediastack-app-navidrome ]] && pk="a-nav"
              [[ -n "$pk" ]] && echo "{\"pk\":\"$pk\"}" || { echo '{"detail":"Not found."}'; return 1; } ;;
          "GET /policies/bindings/?target="*) t=${2#*=}
              awk -v t="$t" '$1==t{printf "%s{\"group\":\"%s\",\"pk\":\"%s~%s\"}", (n++?",":""), $2, $1, $2} BEGIN{printf "{\"results\":["} END{print "]}"}' "$T/bind" 2>/dev/null || echo '{"results":[]}' ;;
          "DELETE /policies/bindings/"*/) b=${2#/policies/bindings/}; b=${b%/}; awk -v t="${b%%~*}" -v g="${b#*~}" '!($1==t && $2==g)' "$T/bind" > "$T/bind.n"; mv "$T/bind.n" "$T/bind"; echo '' ;;
          "POST /policies/bindings/") (( NOBIND )) && return 1; echo "$(jq -r .target <<<"$3") $(jq -r .group <<<"$3")" >> "$T/bind"; echo '{}' ;;
          "GET /outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") echo "{\"results\":[{\"pk\":\"op-1\",\"providers\":$(cat "$T/op")}]}" ;;
          "PATCH /outposts/instances/op-1/") [[ -n "${LOST:-}" ]] && { echo 'no answer within 90s'; return 1; }
              jq -c .providers <<<"$3" > "$T/op"; [[ -n "${LATE:-}" ]] && { echo 'no answer within 90s'; return 1; }; echo '{}' ;;
          *) echo '{}' ;;
        esac; }
      svc_tier() { case "$1" in sonarr) echo "${ST:-admin}" ;; navidrome) echo "${NT:-frontend}" ;; jellyfin) echo "${JT:-frontend}" ;; kavita) echo "${KT:-frontend}" ;; *) echo admin ;; esac; }
      wire_authentik_cards >/dev/null 2>&1; echo "fails=$WIRE_FAILS" )
}
binds() { awk -v t="$1" '$1==t{print $2}' "$T/bind" | sort | paste -sd, -; }
# a service of yours for the household (new-service: gate, user_facing, no household group):
# one card, the gate's — never a second from the household loop (found live, 15 Dec 2026)
own_cards=$( ( svc_enabled_managed() { echo myown; }
               svc_label() { case "$1:$2" in myown:mediastack.auth) echo gate ;; myown:mediastack.user_facing) echo true ;; esac; }
               ak_group_pk() { echo g; }; svc_tier() { echo frontend; }; svc_access_of() { :; }
               ak_app_gate() { echo "CARD $2 (gate)"; }; ak_card() { echo "CARD $3"; }; ak_card_unbind() { :; }; ak_signin_rule() { :; }
               ak_ldap_rule() { :; }; authentik_gates_attach() { :; }; ak_card_prune() { :; }; authentik_kit_icons() { :; }; authentik_guide() { :; }
               ak_api() { echo '{"results":[]}'; }
               wire_authentik_cards_ ) 2>&1 )
[[ "$own_cards" == "CARD myown (gate)" ]] || fail_ "a household service of yours behind the gate: one card, the gate's: $own_cards"; pass
[[ "$(gates_run)" == fails=0 ]] || fail_ "every gated app wired without a failure: $(gates_run)"; pass
# each list read once, not each app's own one at a time (the audit, 26 Nov 2026: ~80 s of an idle 2-minute wire);
# what this run wrote is read from authentik again — a card's rule is read back before its gate reaches the outpost
! grep -qE '^GET /core/groups/\?search=|^GET /providers/proxy/\?name__iexact=' "$T/calls" || fail_ "groups and gates from the lists read once: $(grep -E 'search=|name__iexact=' "$T/calls" | sed -n 1,3p)"; pass
[[ "$(grep -c '^GET /policies/bindings/?page=' "$T/calls")" == 1 && "$(grep -c '^GET /core/applications/?superuser_full_list' "$T/calls")" == 1 ]] || fail_ "the bindings and the applications read once each"; pass
for t in $(grep -oE '^GET /policies/bindings/\?target=[^ ]+' "$T/calls" | sed 's/.*target=//' | sort -u); do
    grep -qw -- "$t" "$T/written" || fail_ "a rule read one at a time though this run did not write it: $t"
done; pass
api_pages() { ( ak_api() { echo "$2" >> "$T/pg"; case "$2" in *page=1\&*) echo '{"results":[{"pk":1}],"pagination":{"next":2}}' ;; *page=2\&*) echo '{"results":[{"pk":2}],"pagination":{"next":0}}' ;; esac; }
                rm -f "$T/pg"; ak_api_all "/core/groups/?include_users=false" ) }
[[ "$(api_pages)" == '{"results":[{"pk":1},{"pk":2}]}' && "$(wc -l < "$T/pg")" == 2 ]] || fail_ "every page, whatever page_size asks (authentik caps a page): $(api_pages)"; pass
# a list read as one page is a list cut at 100 (found live 28 Nov 2026: 100 of 882) — a person
# past it reads as deleted from the portal, a session past it outlives rotate-secrets
pp=$( ( ak_api() { case "$2" in
          "/core/users/?page=1&page_size=100") echo '{"results":[{"username":"ana"}],"pagination":{"next":2}}' ;;
          "/core/users/?page=2&page_size=100") echo '{"results":[{"username":"tom"}]}' ;;
          *) return 1 ;; esac; }
        signin_people | jq -r '[.results[].username] | join(",")' ) )
[[ "$pp" == "ana,tom" ]] || fail_ "the portal's people: every page: $pp"; pass
one=$(grep -rnE 'ak_api GET [^|]*page_size=' mediastack.sh lib services --include=*.sh | grep -vF 'page=$p&page_size=100' || true)   # ak_api_all's own
[[ -z "$one" ]] || fail_ "a list read as one page (read it with ak_api_all): $one"; pass
[[ "$( ( gates_run >/dev/null; echo "${AK_SNAP_APPS:-}${AK_SNAP_BINDINGS:-}" ) )" == "" ]] || fail_ "the snapshot is dropped after the cards"; pass
grep -q '^POST /core/groups/ .*"name":"app-sonarr"' "$T/calls" && grep -q '^POST /core/groups/ .*"name":"app-navidrome"' "$T/calls" \
    || fail_ "each gated app gets its own app-<svc> group"; pass
grep -q '^POST /providers/proxy/ .*"name":"mediastack-app-sonarr".*"mode":"forward_single".*"external_host":"https://sonarr.media.example.com".*"access_token_validity":"hours=24"' "$T/calls" \
    || fail_ "an admin tool gets a gate of its own: forward auth for its one address"; pass
grep -qF 'PATCH /providers/proxy/42/ {"name":"mediastack-app-navidrome","mode":"forward_single","external_host":"https://navidrome.media.example.com","access_token_validity":"hours=24"}' "$T/calls" \
    && ! grep -q '^POST /providers/proxy/ .*mediastack-app-navidrome' "$T/calls" || fail_ "Navidrome's household gate is renamed in place, not made anew"; pass
grep -q '^POST /core/applications/ .*"slug":"mediastack-app-sonarr".*"group":"Admin tools".*"provider":50' "$T/calls" \
    || fail_ "the tool's card carries its gate: $(grep 'POST /core/applications/' "$T/calls")"; pass
[[ "$(awk '$1=="a-mediastack-app-sonarr"{print $2}' "$T/bind" | sort | paste -sd, -)" == "g-adm,g-app-sonarr" ]] \
    || fail_ "a tool: admins and its own group, nobody else: $(cat "$T/bind")"; pass
[[ "$(awk '$1=="a-nav"{print $2}' "$T/bind" | sort | paste -sd, -)" == "g-adm,g-app-navidrome,g-mu" ]] \
    && [[ "$(grep -c 'POST /policies/bindings/ .*"target":"a-nav"' "$T/calls")" == 1 ]] \
    || fail_ "Navidrome keeps the household and admin groups and gains its own group, one binding added: $(awk '$1=="a-nav"' "$T/bind" | paste -sd' ' -)"; pass
[[ "$(cat "$T/op")" == "[6,42,50]" ]] || fail_ "both gates join the outpost beside what is there: $(cat "$T/op")"; pass
[[ "$(grep -c '^PATCH /outposts/instances/op-1/' "$T/calls")" == 1 ]] \
    || fail_ "one outpost write for every gate (writes one after another can undo each other): $(grep -c '^PATCH /outposts' "$T/calls")"; pass
b=$(grep -n 'POST /policies/bindings/ .*a-mediastack-app-sonarr' "$T/calls" | tail -1 | cut -d: -f1)
o=$(grep -n 'PATCH /outposts/instances/op-1/ .*50' "$T/calls" | sed -n 1p | cut -d: -f1)
[[ -n "$b" && -n "$o" ]] && (( b < o )) || fail_ "the gate reaches the outpost only after its card's rule is in (bindings line $b, outpost line $o)"; pass
grep -q '^POST /core/applications/ .*"slug":"mediastack-app-jellyfin".*"group":"Media"' "$T/calls" \
    && ! grep -q '"slug":"mediastack-app-jellyfin".*"provider"' "$T/calls" || fail_ "Jellyfin: a plain Media card (its own login)"; pass
grep -q '^DELETE /core/applications/mediastack-tool-sonarr/' "$T/calls" && grep -q '^DELETE /core/applications/mediastack-tool-oldsvc/' "$T/calls" \
    || fail_ "the tools' old link cards leave"; pass
grep -q '^DELETE /core/applications/mediastack-app-audiobookshelf/' "$T/calls" || fail_ "a card for an app no longer enabled leaves"; pass
! grep -q 'my-own-app' <(grep -E '^(DELETE|PATCH)' "$T/calls") || fail_ "an application you made is never touched"; pass
[[ "$(gates_run 0 1)" != fails=0 ]] && [[ "$(cat "$T/op")" == "[6]" ]] \
    || fail_ "bindings refused: no gate reaches the outpost (an unbound card would admit everyone): $(cat "$T/op")"; pass
gates_run 1 >/dev/null; ! grep -qE '^(POST|PATCH|DELETE) ' "$T/calls" || fail_ "a dry run writes nothing: $(grep -E '^(POST|PATCH|DELETE) ' "$T/calls")"; pass
[[ "$(LATE=1 gates_run)" == fails=0 && "$(cat "$T/op")" == "[6,42,50]" ]] && [[ "$(grep -c '^POST /providers/proxy/' "$T/calls")" == 1 ]] \
    || fail_ "authentik slow to answer: the gate made once, read back; the outpost write read back — no failure: $(LATE=1 gates_run) $(cat "$T/op")"; pass
[[ "$(LOST=1 gates_run)" == fails=1 && "$(cat "$T/op")" == "[6]" ]] \
    || fail_ "an outpost write that never landed: one failure, nothing assumed: $(LOST=1 gates_run) $(cat "$T/op")"; pass
# tiers: frontend — the household and its admins, on the Media shelf; admin —
# admins only, with the tools, the household's binding taken off
[[ "$(ST=frontend gates_run)" == fails=0 ]] && grep -q '^POST /core/applications/ .*"slug":"mediastack-app-sonarr".*"group":"Media"' "$T/calls" \
    && [[ "$(awk '$1=="a-mediastack-app-sonarr"{print $2}' "$T/bind" | sort | paste -sd, -)" == "g-adm,g-app-sonarr,g-mu" ]] \
    || fail_ "sonarr in frontend: on the Media shelf, for the household, admins and its own group: $(awk '$1=="a-mediastack-app-sonarr"' "$T/bind" | paste -sd' ' -)"; pass
[[ "$(NT="admin" gates_run)" == fails=0 ]] && grep -q '^PATCH /core/applications/mediastack-app-navidrome/ .*"group":"Admin tools"' "$T/calls" \
    && grep -qx 'DELETE /policies/bindings/a-nav~g-mu/ ' "$T/calls" \
    && [[ "$(awk '$1=="a-nav"{print $2}' "$T/bind" | sort | paste -sd, -)" == "g-adm,g-app-navidrome" ]] \
    || fail_ "navidrome in admin: moved to the tools, the household's binding removed, admins and its own group kept: $(awk '$1=="a-nav"' "$T/bind" | paste -sd' ' -) $(grep -c DELETE "$T/calls")"; pass
[[ "$(NT="admin" gates_run 1)" == fails=0 ]] && ! grep -qE '^(POST|PATCH|DELETE) ' "$T/calls" || fail_ "a dry run of a tier move writes nothing"; pass
# Jellyfin under the rule (slice B): its card, Seerr's (it signs in through
# Jellyfin) and Jellyfin's sign-in — the LDAP application — say who may open it
[[ "$(gates_run)" == fails=0 ]] || fail_ "with Jellyfin and Seerr: no failure"; pass
grep -q '^POST /core/groups/ .*"name":"app-jellyfin"' "$T/calls" && ! grep -q '"name":"app-seerr"' "$T/calls" || fail_ "Jellyfin gets app-jellyfin; Seerr no group of its own"; pass
[[ "$(binds a-mediastack-app-jellyfin)" == "g-adm,g-app-jellyfin,g-mu" && "$(binds a-mediastack-app-seerr)" == "g-adm,g-app-jellyfin,g-mu" ]] \
    || fail_ "tier frontend: Jellyfin's and Seerr's cards — the household, admins, app-jellyfin: $(binds a-mediastack-app-jellyfin) / $(binds a-mediastack-app-seerr)"; pass
[[ "$(binds a-ldap)" == "g-adm,g-app-jellyfin,g-mu" ]] && [[ "$(grep -c 'POST /policies/bindings/ .*"target":"a-ldap"' "$T/calls")" == 1 ]] \
    || fail_ "tier frontend: the LDAP application keeps the household and admins, gains app-jellyfin (one binding): $(binds a-ldap)"; pass
[[ "$(JT="admin" gates_run)" == fails=0 ]] || fail_ "Jellyfin to admin: no failure"; pass
[[ "$(binds a-ldap)" == "g-adm,g-app-jellyfin" ]] && grep -qx 'DELETE /policies/bindings/a-ldap~g-mu/ ' "$T/calls" \
    || fail_ "tier admin: the household off Jellyfin's sign-in, admins and app-jellyfin kept: $(binds a-ldap)"; pass
[[ "$(binds a-mediastack-app-jellyfin)" == "g-adm,g-app-jellyfin" && "$(binds a-mediastack-app-seerr)" == "g-adm,g-app-jellyfin" ]] \
    && grep -q '^POST /core/applications/ .*"slug":"mediastack-app-seerr".*"group":"Admin tools"' "$T/calls" \
    || fail_ "tier admin: Jellyfin's and Seerr's cards with the tools, for admins and app-jellyfin: $(binds a-mediastack-app-jellyfin) / $(binds a-mediastack-app-seerr)"; pass
[[ "$(JT="admin" gates_run 1)" == fails=0 ]] && ! grep -qE '^(POST|PATCH|DELETE) ' "$T/calls" || fail_ "a dry run of Jellyfin's tier move writes nothing"; pass
# Kavita (slice C): its card is its OIDC application — bound by the rule, the portal refuses at sign-in, before Kavita
[[ "$(gates_run)" == fails=0 ]] && grep -q '^POST /core/applications/ .*"slug":"mediastack-app-kavita".*"provider":77' "$T/calls" \
    && [[ "$(binds a-mediastack-app-kavita)" == "g-adm,g-app-kavita,g-mu" ]] \
    || fail_ "tier frontend: Kavita's sign-in application admits the household, admins, app-kavita: $(binds a-mediastack-app-kavita)"; pass
[[ "$(KT="admin" gates_run)" == fails=0 && "$(binds a-mediastack-app-kavita)" == "g-adm,g-app-kavita" ]] && [[ "$(binds a-ldap)" == "g-adm,g-app-jellyfin,g-mu" ]] \
    || fail_ "Kavita to admin: the household off its sign-in; Jellyfin's left as it was: $(binds a-mediastack-app-kavita) / $(binds a-ldap)"; pass
[[ "$(MOVED=1 gates_run)" == fails=0 ]] && grep -qF 'PATCH /providers/proxy/50/ {"mode":"forward_single","external_host":"https://sonarr.media.example.com","access_token_validity":"hours=24"}' "$T/calls" \
    || fail_ "an app's address changed: its gate follows, the update saying its mode (authentik refuses one without): $(grep 'PATCH /providers/proxy/50' "$T/calls")"; pass
# a gate keeps a sign-in for a day: authentik's own hour broke an open tab's
# calls each hour until it was reloaded (found live, Nov 2026)
rm -f "$T/calls"; [[ "$(SHORT=1 gates_run)" == fails=0 ]] && grep -qF 'PATCH /providers/proxy/50/ {"mode":"forward_single","external_host":"https://sonarr.media.example.com","access_token_validity":"hours=24"}' "$T/calls" \
    || fail_ "a gate made with authentik's hour: set to a day: $(grep 'PATCH /providers/proxy/50' "$T/calls")"; pass
rm -f "$T/calls"; touch "$T/made"; [[ "$(gates_run)" == fails=0 ]] && ! grep -q 'PATCH /providers/proxy/50' "$T/calls" \
    || fail_ "a gate already right: left alone"; pass
grep -qE "^      access_token_validity: ${AUTHENTIK_TOKEN_VALIDITY}\$" services/authentik/blueprints/mediastack-portal.yaml \
    || fail_ "the shared gate in the blueprint keeps a sign-in as long as every app's own ($AUTHENTIK_TOKEN_VALIDITY)"; pass

# ---- LDAP: the outpost gets its token from authentik; the route answers the stack only ----
rm -f "$T/calls"; printf '' > "$ENV_FILE"
DC() { echo "DC $*" >> "$T/calls"; }
ak_api() { echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /outposts/instances/?name__iexact=mediastack-ldap") echo '{"results":[{"pk":"op-ldap"}]}' ;;
        "GET /core/tokens/ak-outpost-op-ldap-api/view_key/") echo '{"key":"LDAPTOKEN"}' ;;
        *) echo '{}' ;;
    esac; }
wire_authentik_ldap_token >/dev/null
[[ "$(env_get AUTHENTIK_LDAP_TOKEN)" == LDAPTOKEN ]] && grep -q '^DC up -d --no-deps authentik-ldap' "$T/calls" || fail_ "the outpost's token is fetched, then the outpost starts"; pass
rm -f "$T/calls"; wire_authentik_ldap_token >/dev/null
! grep -q '^DC ' "$T/calls" || fail_ "the same token: nothing restarts"; pass
AK_ON=1; svc_enabled() { [[ "$1" == authentik && -n "${AK_ON:-}" ]]; }
grep -q 'mediastack-ldap-allow:' services/traefik/edge.sh && grep -q 'sourceRange: \["$(env_get MEDIASTACK_FRONTEND_SUBNET)", "$(env_get MEDIASTACK_BACKEND_SUBNET)"\]' services/traefik/edge.sh \
    || fail_ "the LDAP route answers Jellyfin's zones only: the frontend, and the backend it bridges to"; pass
grep -q 'traefik.tcp.routers.authentik-ldap.middlewares: "mediastack-ldap-allow@file"' services/authentik/compose.yml || fail_ "the LDAP route carries the allow-list"; pass
bp=services/authentik/blueprints/mediastack-portal.yaml
grep -q 'mfa_support: false' <<<"$(sed -n '/name: mediastack-ldap$/,/^  - /p' "$bp")" || fail_ "LDAP binds: no MFA prompt (TV apps cannot answer one)"; pass
grep -q 'search_mode: direct' <<<"$(sed -n '/name: mediastack-ldap$/,/^  - /p' "$bp")" \
    || fail_ "LDAP searches ask authentik live (cached: a new sign-up waited up to 5 minutes for Jellyfin, found live)"; pass
grep -q 'bind_mode: direct' <<<"$(sed -n '/name: mediastack-ldap$/,/^  - /p' "$bp")" \
    || fail_ "LDAP binds run authentik's sign-in every time (cached: a correct guess got past the throttle, found live)"; pass
grep -q 'authorization_flow: !KeyOf flow-ldap' <<<"$(sed -n '/name: mediastack-ldap$/,/^  - /p' "$bp")" \
    || fail_ "the outpost binds through authorization_flow — it must be the LDAP bind flow (found live)"; pass
grep -q '^      config:' <<<"$(sed -n '/model: authentik_outposts.outpost/,/^  - /p' "$bp")" || fail_ "an outpost needs its config block (authentik requires it; found live)"; pass
grep -q 'permission: authentik_providers_ldap.search_full_directory' <<<"$(grep -A3 'permissions:' "$bp")" \
    || fail_ "only the search account may list the directory — by the full permission name (the dry run rejects the short form)"; pass
# the throttle: at the login step (the user is known there), counting only the
# person's score at Traefik's address — the Jellyfin path (found live: authentik's
# reputation policy summed every address, and web sign-ins hid the guessing)
grep -q 'policy: !KeyOf policy-ldap-throttle' <<<"$(sed -n '/target: !KeyOf binding-ldap-login/,/^  - /p' "$bp")" \
    && ! grep -q 'negate: true' <<<"$(sed -n '/target: !KeyOf binding-ldap-login/,/^  - /p' "$bp")" || fail_ "throttle: at the login step, not negated (True = let in)"; pass
grep -q 'state: absent' <<<"$(sed -n '/name: mediastack-ldap-reputation$/,/^  - /p' "$bp")" || grep -q 'state: absent' <<<"$(grep -B2 'name: mediastack-ldap-reputation$' "$bp")" \
    || fail_ "the summing reputation policy is removed (its bindings with it)"; pass
grep -q 'MEDIASTACK_TRAEFIK_ADDRESS: ${TRAEFIK_BACKEND_ADDRESS:-172.31.250.2}' "$T/worker" || fail_ "the worker passes Traefik's address to the throttle"; pass
# run the expression itself against scores: per person, only the Jellyfin path, floor -5
expr=$(awk '/name: mediastack-ldap-throttle$/{f=1} f && /^        - \|$/{g=1; next} g && /^        - !Env/{exit} g{sub(/^          /, ""); print}' "$bp")
[[ "$expr" == *'ip="%s"'* ]] || fail_ "throttle expression not found in the blueprint"; pass
throttle_says() { # throttle_says USER 'ROWS' [RECENT] -> allow|refuse   (ROWS: identifier,ip,score;...; RECENT=1: an alert in the last 6 h)
    python3 - "$1" "$2" "${expr//%s/172.31.250.2}" "${3:-0}" <<'PY'
import sys, types
user, rows, expr, recent = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
rows = [tuple(r.split(",")) for r in rows.split(";") if r]
class Q:
    def __init__(s, kw): s.kw = kw
    def aggregate(s, **_):
        m = [int(sc) for i, ip, sc in rows if i == s.kw["identifier"] and ip == s.kw["ip"]]
        return {"total": sum(m) if m else None}
class Mgr:
    def filter(s, **kw): return Q(kw)
mods = {"django": types.ModuleType("django"), "django.db": types.ModuleType("django.db"), "django.db.models": types.ModuleType("django.db.models"),
        "authentik": types.ModuleType("authentik"), "authentik.policies": types.ModuleType("authentik.policies"),
        "authentik.policies.reputation": types.ModuleType("authentik.policies.reputation"),
        "authentik.policies.reputation.models": types.ModuleType("authentik.policies.reputation.models"),
        "django.utils": types.ModuleType("django.utils"), "django.utils.timezone": types.ModuleType("django.utils.timezone"),
        "authentik.events": types.ModuleType("authentik.events"), "authentik.events.models": types.ModuleType("authentik.events.models")}
import datetime
mods["django.utils.timezone"].now = datetime.datetime.now
asked = []
class EvQ:
    def __init__(s, kw): s.kw = kw
    def exists(s): asked.append(s.kw); return recent
mods["authentik.events.models"].Event = type("E", (), {"objects": types.SimpleNamespace(filter=lambda **kw: EvQ(kw))})
mods["django.db.models"].Sum = lambda f: f
mods["authentik.policies.reputation.models"].Reputation = type("R", (), {"objects": Mgr()})
sys.modules.update(mods)
req = types.SimpleNamespace(user=types.SimpleNamespace(username=user))
logged = []
log = types.SimpleNamespace(warning=lambda m, **kw: logged.append((m, kw)))
events = []
env = {"request": req, "ak_logger": log, "ak_create_event": lambda a, **kw: events.append((a, kw))}
exec("def _f():\n" + "\n".join("    " + l for l in expr.splitlines()), env)
ok = env["_f"]()
# a refusal names the person in the server log; a let-in logs nothing
assert (not ok) == bool(logged), logged
assert all("throttled" in m and kw.get("user") == user for m, kw in logged), logged
# a refusal raises the lockout alert for that person, unless one went out in the
# last 6 hours (it asks about this person and this action only); a let-in raises none
if ok:
    assert not events and not asked, (events, asked)
else:
    assert asked and asked[0].get("context__username") == user and asked[0].get("action__endswith") == "mediastack_jellyfin_lockout", asked
    assert events == ([] if recent else [("mediastack_jellyfin_lockout", {"username": user})]), events
print("allow" if ok else "refuse")
PY
}
[[ "$(throttle_says milo 'milo,172.31.250.2,-5' 1)" == refuse ]] || fail_ "an alert in the last 6 hours: still refused, no second alert"; pass
[[ "$(throttle_says milo 'milo,172.31.250.2,-5;milo,192.168.10.18,1;milo,192.168.10.103,1')" == refuse ]] \
    || fail_ "at the floor on the Jellyfin path: refused, whatever the web sign-ins (the live -5 + 1 + 1 case)"; pass
[[ "$(throttle_says milo 'milo,172.31.250.2,-4;milo,192.168.10.18,-5')" == allow ]] || fail_ "above the floor on the Jellyfin path: let in (web failures do not count)"; pass
[[ "$(throttle_says milo 'jo,172.31.250.2,-5')" == allow ]] || fail_ "another person's failures never lock this one out"; pass
[[ "$(throttle_says milo '')" == allow ]] || fail_ "no score at all: let in"; pass
! grep -q 'ak_message' <<<"$expr" || fail_ "throttle: no ak_message — on a stage binding it is shown nowhere (found live); the server log tells the admin"; pass
grep -q 're_evaluate_policies: true' <<<"$(sed -n '/stage: !KeyOf stage-ldap-login/,/^  - /p' "$bp")" || fail_ "the login step re-checks once the user is known"; pass
lb=$(grep -A2 'target: !KeyOf app-ldap' "$bp")
[[ "$(grep -c 'target: !KeyOf app-ldap' "$bp")" == 2 ]] && [[ "$lb" == *'group: !KeyOf group-admin'* && "$lb" != *group-frontend* ]] \
    || fail_ "binds here: admin and the search account only — the household's is wire's (a re-applied blueprint would undo a tier move)"; pass

# ---- update --to: the outpost and worker move with the server, the database stays ----
svc_members() { printf '%s\n' authentik-db authentik-ldap authentik-worker; }
svc_image() { case "$1" in authentik|authentik-worker) echo ghcr.io/goauthentik/server:2026.8 ;;
    authentik-ldap) echo ghcr.io/goauthentik/ldap:2026.8 ;; authentik-db) echo postgres:16 ;; esac; }
pin_service() { echo "PIN $1 $2"; }
got=$(pin_shard_to authentik 2026.11 | sort | tr '\n' ';')
[[ "$got" == "PIN authentik ghcr.io/goauthentik/server:2026.11;PIN authentik-ldap ghcr.io/goauthentik/ldap:2026.11;PIN authentik-worker ghcr.io/goauthentik/server:2026.11;" ]] \
    || fail_ "lockstep pinning: $got"; pass

# ---- a rejected blueprint explains itself: authentik's validator, run dry ----
svc_cname() { echo "c-$1"; }
sudo() { [[ "$1" == timeout ]] && shift 4   # ak_exec: timeout -k 10 AK_WAIT docker exec …
    [[ "$1 $2" == "docker exec" ]] && printf '%s\n' '{"event": "Imported related module"}' 'Blueprint invalid' \
    "	authentik.blueprints.v1.importer: Entry invalid: Serializer errors {'config': [ErrorDetail(string='This field is required.', code='required')]}: {'entry': {'model': 'x'}}" \
    '	authentik.blueprints.v1.importer: Blueprint validation failed: {}'; }
why=$(authentik_blueprint_why)
[[ "$why" == *"Entry invalid: Serializer errors {'config'"*"This field is required"* && "$why" != *"'entry':"* && "$why" != *Imported* ]] \
    || fail_ "the validator's reason, without the entry dump or import noise: $why"; pass
unset -f sudo

# ---- Jellyfin through LDAP ----
# a plugin is found by its ID, whatever name it loads under (found live: the
# catalog's "LDAP Authentication" loads as "LDAP-Auth")
ids=$(jf_plugin_ids '[{"Name":"LDAP-Auth","Id":"958aad6637844d2ab89aa7b6fab6e25c"},{"Name":"Webhook","Id":"71552A5A-5C5C-4350-A2AE-EBE451A30173"}]')
[[ "$ids" == *"|$(jf_guid "$JF_LDAP_GUID")|"* && "$ids" == *"|$(jf_guid 71552A5A-5C5C-4350-A2AE-EBE451A30173)|"* ]] \
    || fail_ "plugins matched by ID, with or without dashes, any case: $ids"; pass
printf 'STACK_DOMAIN=media.example.com\nAUTHENTIK_LDAP_BIND_PASSWORD=BINDPW\nACME_ENV=staging\n' > "$ENV_FILE"
svc_tier() { echo frontend; }   # Jellyfin's tier as its label sets it (no render here)
w=$(jf_ldap_want)
[[ "$(jq -r '.LdapServer + ":" + (.LdapPort|tostring) + " ssl=" + (.UseSsl|tostring)' <<<"$w")" == "ldap.media.example.com:443 ssl=true" ]] \
    || fail_ "LDAPS to ldap.<domain>:443 through Traefik: $w"; pass
[[ "$(jq -r '.SkipSslVerify' <<<"$w")" == true ]] || fail_ "staging certificates: checking off"; pass
printf 'STACK_DOMAIN=media.example.com\nACME_ENV=production\n' > "$ENV_FILE"
[[ "$(jf_ldap_want | jq -r '.SkipSslVerify')" == false ]] || fail_ "production certificates: checking on"; pass
[[ "$(jq -r '.LdapSearchFilter' <<<"$w")" == "(|(memberOf=cn=frontend,ou=groups,dc=ldap,dc=mediastack)(memberOf=cn=admin,ou=groups,dc=ldap,dc=mediastack)(memberOf=cn=app-jellyfin,ou=groups,dc=ldap,dc=mediastack))" ]] \
    || fail_ "tier frontend: the household, admins and those granted Jellyfin may sign in: $(jq -r '.LdapSearchFilter' <<<"$w")"; pass
[[ "$(svc_tier() { echo admin; }; jf_ldap_want | jq -r '.LdapSearchFilter')" == "(|(memberOf=cn=admin,ou=groups,dc=ldap,dc=mediastack)(memberOf=cn=app-jellyfin,ou=groups,dc=ldap,dc=mediastack))" ]] \
    || fail_ "tier admin: admins and those granted Jellyfin only"; pass
# shellcheck disable=SC1090  # the real one, back from its stub
source <(sed -n '/^svc_tier() {/,/^}/p' services/authentik/authentik.sh)
[[ "$(jq -r '.CreateUsersFromLdap and .EnableAllFolders' <<<"$w")" == true ]] || fail_ "created on first sign-in, every library"; pass
# configure: managed settings merged over the rest; unchanged: no write
rm -f "$T/calls"
JF_CFG='{"LdapServer":"old","Other":"keep"}'
jf_api() { echo "$1 $2 ${4:-}" >> "$T/calls"; case "$1 $2" in "GET /Plugins/$JF_LDAP_GUID/Configuration") echo "$JF_CFG" ;; *) echo '{}' ;; esac; }
jf_code() { echo 200; }
jf_ldap_configure tok >/dev/null
body=$(grep "^POST /Plugins/$JF_LDAP_GUID/Configuration" "$T/calls" | cut -d' ' -f3-)
[[ "$(jq -r '.Other + " " + .LdapServer' <<<"$body")" == "keep ldap.media.example.com" ]] || fail_ "only mediastack's settings change: $body"; pass
JF_CFG=$(jq -c --argjson w "$(jf_ldap_want)" '. + $w' <<<'{"Other":"keep"}'); rm -f "$T/calls"
jf_ldap_configure tok >/dev/null; ! grep -q '^POST' "$T/calls" || fail_ "already right: no write"; pass
# admin sync: directory users follow `admins`; local accounts are never touched
rm -f "$T/calls"
ak_api() { echo '{"results":[{"username":"akadmin"},{"username":"alice"}]}'; }
jf_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /Users") jq -cn --arg p "$JF_LDAP_PROVIDER" '[
            {Name:"akadmin", Id:"1", Policy:{IsAdministrator:false, AuthenticationProviderId:$p}},
            {Name:"test-thio", Id:"2", Policy:{IsAdministrator:true, AuthenticationProviderId:$p}},
            {Name:"alice", Id:"3", Policy:{IsAdministrator:true, AuthenticationProviderId:$p}},
            {Name:"mediastack", Id:"4", Policy:{IsAdministrator:true, AuthenticationProviderId:"Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider"}}]' ;;
        *) echo '{}' ;;
    esac; }
jf_admin_sync tok >/dev/null
grep -q '^POST /Users/1/Policy .*"IsAdministrator":true' "$T/calls" || fail_ "an admin in the directory becomes a Jellyfin administrator"; pass
grep -q '^POST /Users/2/Policy .*"IsAdministrator":false' "$T/calls" || fail_ "a directory user not in admins loses administrator"; pass
! grep -q '^POST /Users/3/' "$T/calls" || fail_ "already right: no write"; pass
! grep -q '^POST /Users/4/' "$T/calls" || fail_ "the stack's own local admin is never touched"; pass

# ---- Audiobookshelf: the stack's root, sign-in through the portal, admin sync ----
printf 'STACK_DOMAIN=media.example.com\nAUTHENTIK_ABS_CLIENT_SECRET=ABSSEC\nPORTAL_TITLE=Home\n' > "$ENV_FILE"
w=$(abs_oidc_want)
[[ "$(jq -r '.authOpenIDIssuerURL' <<<"$w")" == "https://portal.media.example.com/application/o/mediastack-app-audiobookshelf/" \
   && "$(jq -r '.authOpenIDTokenURL' <<<"$w")" == "https://portal.media.example.com/application/o/token/" \
   && "$(jq -r '.authOpenIDJwksURL' <<<"$w")" == "https://portal.media.example.com/application/o/mediastack-app-audiobookshelf/jwks/" ]] \
    || fail_ "Audiobookshelf's portal addresses: $w"; pass
[[ "$(jq -r '[.authOpenIDClientSecret, .authOpenIDTokenSigningAlgorithm, (.authOpenIDAutoRegister|tostring), .authOpenIDButtonText] | join(",")' <<<"$w")" == "ABSSEC,RS256,true,Log in with Home" ]] \
    || fail_ "secret, RS256, created on first sign-in, the portal's name on the button"; pass
[[ "$(jq -c 'has("authOpenIDMatchExistingBy") and .authOpenIDMatchExistingBy == null' <<<"$w")" == true ]] \
    || fail_ "never matched to an existing account (by username the stack's root was claimable), set explicitly to null"; pass
[[ "$(jq -c '.authActiveAuthMethods' <<<"$w")" == '["local","openid"]' ]] || fail_ "its own login stays (the stack's root account)"; pass
[[ "$(jq -r '.authOpenIDAutoLaunch' <<<"$w")" == true ]] || fail_ "its login page goes straight to the portal (the form stays behind ?autoLaunch=0)"; pass
[[ "$(jq -r '.authOpenIDSubfolderForRedirectURLs | type + ":" + .' <<<"$w")" == "string:" ]] \
    || fail_ "no subfolder, set explicitly — unset, its callback reads undefined/auth/openid/callback (found live)"; pass
# first run: a fresh Audiobookshelf gets the stack's root; a hand-made one is not taken over
rm -f "$T/calls"; printf 'STACK_DOMAIN=media.example.com\nABS_ADMIN_USER=admin\nABS_ADMIN_PASSWORD=Pw0123456789ab\n' > "$ENV_FILE"
svc_enabled() { [[ "$1" == audiobookshelf ]]; }; wire_gate() { :; }; http_ready() { :; }; abs_url() { echo http://abs; }
ABS_INIT=false
abs_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /status") echo "{\"isInit\":$ABS_INIT}" ;;
        "POST /init") echo 'OK' ;;
        "POST /login") echo '{"user":{"accessToken":"ABSTOK"}}' ;;
        *) echo '{}' ;;
    esac; }
audiobookshelf_wire >/dev/null
grep -q '^POST /init {"newRoot":{"username":"admin","password":"Pw0123456789ab"}}' "$T/calls" \
    || fail_ "a fresh Audiobookshelf: the stack's root account, as configure recorded it"; pass
grep -q '^POST /login' "$T/calls" || fail_ "then it logs in with it"; pass
rm -f "$T/calls"; printf 'STACK_DOMAIN=media.example.com\n' > "$ENV_FILE"; WIRE_FAILS=0
as_run audiobookshelf_wire; out=$OUT
! grep -q '^POST /init' "$T/calls" && [[ "$out" == *"root login is not in .env"* ]] || fail_ "no recorded login: wire makes none — it says so"; pass
rm -f "$T/calls"; printf '' > "$ENV_FILE"; ABS_INIT=true; WIRE_FAILS=0
as_run audiobookshelf_wire; out=$OUT
! grep -q '^POST /init' "$T/calls" && [[ "$out" == *"set up by hand"*"ABS_ADMIN_USER"* ]] || fail_ "one set up by hand is never taken over — it says what to do"; pass
# admin sync: portal-linked accounts follow admins; root and local ones are untouched
rm -f "$T/calls"
ak_api() { echo '{"results":[{"username":"akadmin"}]}'; }
abs_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /api/users") echo '{"users":[
            {"id":"r","username":"mediastack","type":"root","hasOpenIDLink":false},
            {"id":"a","username":"akadmin","type":"user","hasOpenIDLink":true},
            {"id":"t","username":"test-thio","type":"admin","hasOpenIDLink":true},
            {"id":"l","username":"local-bob","type":"admin","hasOpenIDLink":false},
            {"id":"g","username":"kid","type":"guest","hasOpenIDLink":true}]}' ;;
        *) echo '{}' ;;
    esac; }
abs_admin_sync tok >/dev/null
grep -q '^PATCH /api/users/a {"type":"admin"}' "$T/calls" && grep -q '^PATCH /api/users/t {"type":"user"}' "$T/calls" \
    && grep -q '^PATCH /api/users/g {"type":"user"}' "$T/calls" \
    || fail_ "portal accounts: admins are admin, the rest user — a hand-set guest too, as its sign-in sets it (Dec 2026)"; pass
! grep -qE '^PATCH /api/users/(r|l) ' "$T/calls" || fail_ "the root account and local accounts are never touched"; pass
# its role at sign-in (Dec 2026): its group claim names the claim the portal's blueprint sends, the
# blueprint gives every allowed person admin or user (a claim asked for and not sent refuses the sign-in)
[[ "$(abs_oidc_want | jq -r .authOpenIDGroupClaim)" == mediastack_abs_role ]] \
    && grep -q '^      scope_name: mediastack_abs_role$' services/audiobookshelf/wire/sign-in.authentik.yaml \
    && grep -q 'return {"mediastack_abs_role": \["admin" if ak_is_group_member(request.user, name="admin") else "user"\]}' services/audiobookshelf/wire/sign-in.authentik.yaml \
    && awk '/id: provider-oidc-abs/,0' services/audiobookshelf/wire/sign-in.authentik.yaml | grep >/dev/null '!KeyOf scope-abs-role' \
    && [[ "$PORTAL_ADMIN" == admin ]] \
    || fail_ "Audiobookshelf takes its role from the portal's claim at sign-in: admin for the admin group, user for the rest"; pass
# sign-in settings: read back after the write — a value it skips is a failure, not success
printf 'STACK_DOMAIN=media.example.com\nAUTHENTIK_ABS_CLIENT_SECRET=ABSSEC\n' > "$ENV_FILE"
ABS_KEPT='{"authOpenIDMatchExistingBy":"username"}'
abs_api() { echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /api/auth-settings") abs_oidc_want | jq -c --argjson k "$ABS_KEPT" '. + $k' ;;
        *) echo '{}' ;;
    esac; }
rm -f "$T/calls"; WIRE_FAILS=0
out=$(abs_oidc tok 2>&1) && rc=0 || rc=$?
(( rc != 0 )) && [[ "$out" == *"did not keep"*"authOpenIDMatchExistingBy"* ]] && grep -q '^PATCH /api/auth-settings' "$T/calls" \
    || fail_ "a setting it answered 200 to but did not keep fails, naming the setting"; pass
ABS_KEPT='{}'; rm -f "$T/calls"; WIRE_FAILS=0
abs_oidc tok >/dev/null && ! grep -q '^PATCH' "$T/calls" || fail_ "already right: no write"; pass
# root's password: changed through its own account, stored, then proven by a sign-in
# (a password change is what ends Audiobookshelf sessions — an unlink does not)
printf 'ABS_ADMIN_USER=mediastack\nABS_ADMIN_PASSWORD=OLDPW\n' > "$ENV_FILE"
echo OLDPW > "$T/abs-pw"; ABS_PW_REFUSE=false; ABS_ROOT_LINK=true
abs_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "POST /login") [[ "$(jq -r .password <<<"$4")" == "$(cat "$T/abs-pw")" ]] || return 1
                       echo '{"user":{"accessToken":"ABSTOK"}}' ;;
        "PATCH /api/me/password") $ABS_PW_REFUSE && { echo 'Invalid password'; return 1; }
                       [[ "$(jq -r .password <<<"$4")" == "$(cat "$T/abs-pw")" ]] || return 1
                       jq -r .newPassword <<<"$4" > "$T/abs-pw"; echo '{"success":true}' ;;
        "GET /api/users") echo "{\"users\":[{\"id\":\"r\",\"username\":\"mediastack\",\"type\":\"root\",\"hasOpenIDLink\":$ABS_ROOT_LINK},
                          {\"id\":\"t\",\"username\":\"test-thio\",\"type\":\"user\",\"hasOpenIDLink\":true}]}" ;;
        *) echo '{}' ;;
    esac; }
rm -f "$T/calls"
abs_root_rotate NEWPW >/dev/null && [[ "$(env_get ABS_ADMIN_PASSWORD)" == NEWPW && "$(cat "$T/abs-pw")" == NEWPW ]] \
    && grep -q '^PATCH /api/me/password {"password":"OLDPW","newPassword":"NEWPW"}' "$T/calls" \
    && [[ "$(grep -c '^POST /login' "$T/calls")" == 2 ]] \
    || fail_ "root's password: changed with the old one, stored, verified by signing in with the new one"; pass
ABS_PW_REFUSE=true; rm -f "$T/calls"
if abs_root_rotate OTHER >/dev/null; then fail_ "a refused change must fail"; fi
[[ "$(env_get ABS_ADMIN_PASSWORD)" == NEWPW ]] || fail_ "a refused change leaves .env as it was"; pass
ABS_PW_REFUSE=false
# the root account linked to a portal identity (the old username match) is unlinked
# AND its password rotated — that is what signs the intruder out — loudly
rm -f "$T/calls"; WIRE_FAILS=0
out=$(abs_root_unlink tok 2>&1) || true
grep -q '^PATCH /api/users/r/openid-unlink' "$T/calls" && ! grep -q '/api/users/t/' "$T/calls" && [[ "$out" == *"root account had been linked"*"password rotated"* ]] \
    || fail_ "a linked root is unlinked and reported as a failure; portal accounts keep their link"; pass
[[ "$(env_get ABS_ADMIN_PASSWORD)" != NEWPW && "$(env_get ABS_ADMIN_PASSWORD)" == "$(cat "$T/abs-pw")" ]] \
    || fail_ "the unlink rotates root's password (ends its sessions) and stores the new one"; pass
ABS_PW_REFUSE=true; rm -f "$T/calls"
out=$(abs_root_unlink tok 2>&1) || true
[[ "$out" == *"NOT rotated"*"set-credentials audiobookshelf"* ]] || fail_ "an unlink whose rotation fails says sessions stay open, and the fix"; pass
ABS_PW_REFUSE=false; ABS_ROOT_LINK=false; rm -f "$T/calls"
abs_root_unlink tok >/dev/null && ! grep -q '^PATCH' "$T/calls" || fail_ "an unlinked root: nothing to do"; pass

# ---- sign-up: a username the apps would confuse is refused ----
grep -q 'MEDIASTACK_RESERVED_USERNAMES: ${AUTHENTIK_RESERVED_USERNAMES:-} ' services/authentik/compose.yml \
    && grep -q 'env_set AUTHENTIK_RESERVED_USERNAMES "$(logins_reserved)"' <<<"$(awk '/^authentik_prepare\(\)/,/^}/' services/authentik/authentik.sh)" \
    || fail_ "the worker gets the stack's own logins marked reserve (lib/logins.sh), written by up"; pass
grep -q '!KeyOf policy-join-username' <<<"$(sed -n '/name: mediastack-join-credentials/,/fields:/p' services/authentik/blueprints/mediastack-portal.yaml)" \
    || fail_ "the sign-up page validates the username with the policy"; pass
# the policy's own expression, run with authentik's context stubbed: reserved names
# (any case, padded), and another person's name in another case
awk '/name: mediastack-join-username-free/{f=1} f&&/^        - \|/{e=1; next} e&&/^        - !Env/{exit} e{sub(/^          /,""); print}' \
    services/authentik/blueprints/mediastack-portal.yaml > "$T/expr.py"
[[ -s "$T/expr.py" ]] || fail_ "the policy's expression was not found"
python3 - "$T/expr.py" <<'PY' || fail_ "the sign-up username policy's verdicts"
import sys, types
src = open(sys.argv[1]).read() % "mediastack, jfadmin,"
existing = ["test-thio"]
class Q:
    def __init__(s, n): s.n = n
    def exists(s): return any(e.lower() == s.n.lower() for e in existing)
class Objects:
    @staticmethod
    def filter(username__iexact): return Q(username__iexact)
models = types.ModuleType("authentik.core.models"); models.User = type("User", (), {"objects": Objects})
for m in ("authentik", "authentik.core"): sys.modules[m] = types.ModuleType(m)
sys.modules["authentik.core.models"] = models
def verdict(name):
    msgs = []
    ns = {"request": types.SimpleNamespace(context={"prompt_data": {"username": name}}), "ak_message": msgs.append}
    exec("def policy():\n" + "".join("    " + l + "\n" for l in src.splitlines()), ns)
    ok = ns["policy"]()
    assert ok or msgs == ["That username is taken. Please choose another."], msgs
    return ok
for name, want in [("mediastack", False), ("MediaStack", False), (" jfadmin ", False), ("Test-Thio", False),
                   ("alice", True), ("mediastack2", True)]:
    assert verdict(name) is want, (name, want)
PY
pass

# ---- Kavita: the stack's admin, sign-in through the portal, admin sync ----
grep -q '"${MEDIASTACK_DOMAIN_BIND:-}${KAVITA_PORT:-5000}:5000"' services/kavita/compose.yml || fail_ "Kavita's port: this host only with a domain (the portal needs one), the LAN without (MEDIASTACK_DOMAIN_BIND)"; pass
grep -qF 'client_secret: "{{env.AUTHENTIK_KAVITA_CLIENT_SECRET}}"' services/kavita/wire/sign-in.authentik.yaml \
    && grep -q 'AUTHENTIK_KAVITA_CLIENT_SECRET AUTHENTIK_CLEANUPARR_CLIENT_SECRET; do' services/authentik/authentik.sh \
    || fail_ "Kavita's client secret: generated, and filled into its sign-in fragment"; pass
sed -n '/name: mediastack-oidc-kavita/,$p' services/kavita/wire/sign-in.authentik.yaml > "$T/kav"
grep -q 'client_id: mediastack-kavita' "$T/kav" && grep -q 'signing_key: !Find' "$T/kav" \
   && grep -qF '"{{self.url}}/signin-oidc"' "$T/kav" && grep -qF '"{{self.url}}/signout-callback-oidc"' "$T/kav" \
   && grep -q 'grant_types: \[authorization_code, refresh_token\]' "$T/kav" \
   && grep -q 'scope-offline_access' "$T/kav" \
   && grep -qF 'logout_uri: "{{self.url}}/signout-oidc"' "$T/kav" && grep -qx '      logout_method: frontchannel' "$T/kav" \
    || fail_ "Kavita's OIDC provider: client ID, RS256 key, its callbacks, the code grant, offline_access, the portal's sign-out reaching it (front-channel)"; pass
printf 'STACK_DOMAIN=media.example.com\nPORTAL_TITLE=Home\nAUTHENTIK_KAVITA_CLIENT_SECRET=KSEC\n' > "$ENV_FILE"
w=$(kav_oidc_want '[3,1]')
[[ "$(jq -r '.authority' <<<"$w")" == "https://portal.media.example.com/application/o/mediastack-app-kavita/" ]] || fail_ "Kavita's authority is its card's issuer: $w"; pass
[[ "$(jq -c '[.clientId, .provisionAccounts, .requireVerifiedEmail, .syncUserSettings, .autoLogin, .disablePasswordAuthentication, .providerName]' <<<"$w")" \
   == '["mediastack-kavita",true,false,false,true,false,"Home"]' ]] \
    || fail_ "created on first sign-in, no verified-email demand (authentik sends false), rights Kavita-side, straight to the portal, password form kept"; pass
[[ "$(jq -c '[.defaultLibraries, .defaultRoles, .defaultAgeRestriction, .defaultIncludeUnknowns]' <<<"$w")" == '[[1,3],["Login","Download","Bookmark"],-1,true]' ]] \
    || fail_ "new people: every current library, login/download/bookmark, no age limit"; pass
# first run: a fresh Kavita gets the stack's admin with an email nobody can sign up with
state_get() { cat "$T/state-$1" 2>/dev/null || true; }; state_set() { printf '%s\n' "$2" > "$T/state-$1"; }
svc_enabled() { [[ " kavita authentik " == *" $1 "* ]]; }; wire_gate() { :; }; http_ready() { :; }; kav_url() { echo http://kav; }
KAV_EXISTS=false
kav_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /api/admin/exists") echo "$KAV_EXISTS" ;;
        "POST /api/account/register") echo '{}' ;;
        "POST /api/account/login") echo '{"token":"KTOK"}' ;;
        *) echo '{}' ;;
    esac; }
kav_stubbed() { ( kav_admin_email_check() { :; }; kav_oidc() { echo "KAV_OIDC" >> "$T/calls"; }; kav_admin_sync() { :; }; kavita_wire ); }
rm -f "$T/calls"; printf 'STACK_DOMAIN=media.example.com\nKAVITA_ADMIN_USER=admin\nKAVITA_ADMIN_PASSWORD=Pw0123456789ab\n' > "$ENV_FILE"
kav_stubbed >/dev/null
grep -q '^POST /api/account/register {"username":"admin","password":"Pw0123456789ab","email":"admin@[a-z0-9]*\.invalid"}' "$T/calls" \
    && [[ "$(env_get KAVITA_ADMIN_EMAIL)" == admin@*.invalid ]] \
    || fail_ "a fresh Kavita: the stack's admin as configure recorded it, with an unclaimable email (Kavita's default is the username)"; pass
grep -q '^KAV_OIDC' "$T/calls" || fail_ "then sign-in through the portal"; pass
rm -f "$T/calls"; printf '' > "$ENV_FILE"; KAV_EXISTS=true; WIRE_FAILS=0
out=$(kav_stubbed 2>&1) || true
! grep -q '^POST /api/account/register' "$T/calls" && [[ "$out" == *"set up by hand"*"KAVITA_ADMIN_USER"* ]] || fail_ "one set up by hand is never taken over — it says what to do"; pass
# its sign-in settings: merged into its settings with the secret, read back, one restart when its start-up part changes
printf 'STACK_DOMAIN=media.example.com\nAUTHENTIK_KAVITA_CLIENT_SECRET=KSEC\n' > "$ENV_FILE"; rm -f "$T"/state-*
echo '{"oidcConfig":{"authority":"","clientId":"","secret":"","defaultLibraries":[]},"other":1}' > "$T/kav-settings"
KAV_KEEP=true; KAV_LIVE=false
kav_api() { echo "$1 $2" >> "$T/calls"
    case "$1 $2" in
        "GET /api/settings") cat "$T/kav-settings" ;;
        "POST /api/settings") echo "$4" > "$T/kav-posted"; $KAV_KEEP && jq -c '.oidcConfig.secret = ("*" * (.oidcConfig.secret|length))' <<<"$4" > "$T/kav-settings"; echo '{}' ;;
        "GET /api/library/libraries") echo '[{"id":2,"name":"Comics"},{"id":1,"name":"Books"}]' ;;
        "GET /api/settings/oidc") echo "{\"enabled\":$KAV_LIVE}" ;;
        *) echo '{}' ;;
    esac; }
notify_interruption() { echo "NOTIFY $1" >> "$T/calls"; }
DC() { echo "DC $*" >> "$T/calls"; KAV_LIVE=true; }
rm -f "$T/calls"; WIRE_FAILS=0
kav_oidc tok >/dev/null || fail_ "kav_oidc failed"
[[ "$(jq -c '[.other, .oidcConfig.secret, .oidcConfig.clientId, .oidcConfig.defaultLibraries]' "$T/kav-posted")" == '[1,"KSEC","mediastack-kavita",[1,2]]' ]] \
    || fail_ "the whole settings go back with the sign-in merged in, the secret included, every library"; pass
grep -q '^NOTIFY ' "$T/calls" && grep -q '^DC restart kavita$' "$T/calls" \
    && [[ "$(grep -n '^NOTIFY' "$T/calls" | cut -d: -f1)" -lt "$(grep -n '^DC restart' "$T/calls" | cut -d: -f1)" ]] \
    || fail_ "a new authority: the household warned, then one restart (its OIDC is set up at start-up)"; pass
rm -f "$T/calls"
kav_oidc tok >/dev/null && ! grep -qE '^(POST /api/settings|DC )' "$T/calls" || fail_ "already right and live: no write, no restart"; pass
printf 'STACK_DOMAIN=media.example.com\nAUTHENTIK_KAVITA_CLIENT_SECRET=ROTATED\n' > "$ENV_FILE"; rm -f "$T/calls"
kav_oidc tok >/dev/null && grep -q '^POST /api/settings' "$T/calls" && grep -q '^DC restart kavita$' "$T/calls" \
    || fail_ "a new client secret (read back masked) is noticed by its digest: written, and one restart"; pass
KAV_LIVE=false; rm -f "$T/calls"
kav_oidc tok >/dev/null && ! grep -q '^POST /api/settings' "$T/calls" && grep -q '^DC restart kavita$' "$T/calls" \
    || fail_ "settings right but not live: a restart only"; pass
echo '{"oidcConfig":{"authority":"","clientId":"","secret":"","defaultLibraries":[]}}' > "$T/kav-settings"; KAV_KEEP=false; rm -f "$T/calls"; WIRE_FAILS=0
out=$(kav_oidc tok 2>&1) && fail_ "a setting it answered 200 to but did not keep must fail"
[[ "$out" == *"did not keep"*"authority"*".well-known/openid-configuration"* ]] && ! grep -q '^DC ' "$T/calls" \
    || fail_ "it names the setting and why the authority can be refused, and does not restart: $out"; pass
KAV_KEEP=true
# admin sync: portal accounts only, the whole record back with only the roles changed; includePending
ak_api() { echo '{"results":[{"username":"akadmin"}]}'; }
KAV_USERS='[
 {"id":1,"username":"mediastack","email":"mediastack@x.invalid","identityProvider":0,"roles":["Admin","Login"],"libraries":[],"ageRestriction":{"ageRating":-1,"includeUnknowns":true}},
 {"id":2,"username":"akadmin","email":"a@b.c","identityProvider":1,"roles":["Login"],"libraries":[{"id":1},{"id":2}],"ageRestriction":{"ageRating":5,"includeUnknowns":false}},
 {"id":3,"username":"test-thio","email":"t@b.c","identityProvider":1,"roles":["Admin","Login","Download"],"libraries":[{"id":1}],"ageRestriction":{"ageRating":-1,"includeUnknowns":true}},
 {"id":4,"username":"local-bob","email":"l@b.c","identityProvider":0,"roles":["Login"],"libraries":[],"ageRestriction":null}]'
echo "$KAV_USERS" > "$T/kav-users"
kav_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /api/users?includePending=true") cat "$T/kav-users" ;;
        "POST /api/account/update") jq -c --argjson b "$4" 'map(if .id == $b.userId then .roles = $b.roles else . end)' "$T/kav-users" > "$T/kav-users.n" && mv "$T/kav-users.n" "$T/kav-users"; echo '{}' ;;
        *) echo '[]' ;;
    esac; }
rm -f "$T/calls"; WIRE_FAILS=0
kav_admin_sync tok >/dev/null
grep -q '^POST /api/account/update {"userId":2,"username":"akadmin","email":"a@b.c","identityProvider":1,"roles":\["Admin","Login"\],"libraries":\[1,2\],"ageRestriction":{"ageRating":5,"includeUnknowns":false}}$' "$T/calls" \
    || fail_ "an admin in the portal becomes Kavita admin; everything else goes back as it was: $(grep update "$T/calls")"; pass
grep -q '^POST /api/account/update {"userId":3,.*"roles":\["Login","Download"\]' "$T/calls" || fail_ "a portal account not in admins loses Admin"; pass
! grep -qE '"userId":(1|4),' "$T/calls" || fail_ "the stack's admin and local accounts are never touched"; pass
! grep -q '^GET /api/users ' "$T/calls" && grep -q '^GET /api/users?includePending=true' "$T/calls" \
    || fail_ "people made through the portal are unconfirmed: listed only with includePending"; pass
# the stack's admin with a claimable email: a warning that says why and how
printf 'KAVITA_ADMIN_USER=mediastack\n' > "$ENV_FILE"
jq -c '.[0].email = "me@home.lan"' <<<"$KAV_USERS" > "$T/kav-users"
[[ "$(kav_admin_email_check tok 2>&1)" == *"me@home.lan"*"anyone who signs up with it becomes this admin"*".invalid"* ]] || fail_ "a claimable admin email is warned about"; pass
echo "$KAV_USERS" > "$T/kav-users"
[[ -z "$(kav_admin_email_check tok 2>&1)" ]] || fail_ "an .invalid admin email: nothing to say"; pass
# doctor: who among the portal's people lacks a library — reported, never changed
kav_api() { case "$1 $2" in
        "GET /api/admin/exists") echo true ;;
        "POST /api/account/login") echo '{"token":"K"}' ;;
        "GET /api/library/libraries") echo '[{"id":1,"name":"Books"},{"id":2,"name":"Comics"}]' ;;
        "GET /api/users?includePending=true") echo "$KAV_USERS" ;;
    esac; }
printf 'KAVITA_ADMIN_USER=mediastack\nKAVITA_ADMIN_PASSWORD=p\n' > "$ENV_FILE"
out=$(kavita_doctor 2>&1)
[[ "$out" != *WARN* && "$out" != *FAIL* ]] \
    || fail_ "doctor: akadmin has every library and test-thio is an admin (sees all) — no gap: $out"; pass
KAV_USERS=$(jq -c '.[2].roles = ["Login"]' <<<"$KAV_USERS")
[[ "$(kavita_doctor 2>&1)" == *"test-thio: Comics — not granted (fine if on purpose"* ]] || fail_ "doctor names the person and the missing library, and how to grant it"; pass
# set-credentials kavita: changed with the old password, stored, proven
printf 'KAVITA_ADMIN_USER=mediastack\nKAVITA_ADMIN_PASSWORD=OLDK\n' > "$ENV_FILE"; echo OLDK > "$T/kav-pw"
kav_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "POST /api/account/login") [[ "$(jq -r .password <<<"$4")" == "$(cat "$T/kav-pw")" ]] || return 1; echo '{"token":"K"}' ;;
        "POST /api/account/reset-password") jq -r .password <<<"$4" > "$T/kav-pw"; echo '{}' ;;
    esac; }
rm -f "$T/calls"
as_run sc_rotate_kavita NEWK; (( RC == 0 )) || fail_ "set-credentials kavita failed: $OUT"
grep -q '^POST /api/account/reset-password {"userName":"mediastack","oldPassword":"OLDK","password":"NEWK"}' "$T/calls" \
    && [[ "$(env_get KAVITA_ADMIN_PASSWORD)" == NEWK && "$(grep -c '^POST /api/account/login' "$T/calls")" == 2 ]] \
    || fail_ "Kavita's admin password: changed with the old one, stored, verified by signing in"; pass

# ---- link-account: existing local accounts become portal accounts ----
printf 'JELLYFIN_ADMIN_USER=mediastack\nKAVITA_ADMIN_USER=mediastack\n' > "$ENV_FILE"
JU='[{"Name":"mediastack","Id":"s","Policy":{"AuthenticationProviderId":"Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider","IsAdministrator":true}},
     {"Name":"Bob","Id":"b","Policy":{"AuthenticationProviderId":"Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider","IsAdministrator":true}},
     {"Name":"test-thio","Id":"t","Policy":{"AuthenticationProviderId":"'"$JF_LDAP_PROVIDER"'","IsAdministrator":false}}]'
[[ "$(jellyfin_link_candidates "$JU" | jq -c '[.[].name]')" == '["Bob"]' ]] || fail_ "jellyfin: only local accounts are offered, never the stack's admin or a portal account"; pass
[[ "$(jellyfin_link_conflict "$JU" '{"id":"b"}' TEST-THIO)" == "jellyfin already has an account named 'test-thio'"* && -z "$(jellyfin_link_conflict "$JU" '{"id":"b"}' bob)" ]] \
    || fail_ "jellyfin: another account already named like the portal user is a conflict (names are case-insensitive); the chosen one is not"; pass
# the picker: the account named like the person is the default, 0 leaves the app alone
link_pick jellyfin "$(jellyfin_link_candidates "$JU")" bob <<<"" >/dev/null; [[ "$(jq -r .id <<<"$LINK_PICK")" == b ]] || fail_ "the same name (any case) is the default choice"; pass
link_pick jellyfin "$(jellyfin_link_candidates "$JU")" robert <<<"" >/dev/null; [[ -z "$LINK_PICK" ]] || fail_ "no same-named account: the default is none"; pass
# jellyfin: renamed, then its login method becomes the plugin's — the same user
echo '{"Name":"Bob","Id":"b","Configuration":{"x":1},"Policy":{"AuthenticationProviderId":"D","PasswordResetProviderId":"DR","IsAdministrator":true}}' > "$T/jf-b"
jf_code() { echo 204; }
jf_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /Users/b") cat "$T/jf-b" ;;
        "POST /Users?userId=b") jq -c --argjson b "$4" '.Name = $b.Name' "$T/jf-b" > "$T/jf-b.n" && mv "$T/jf-b.n" "$T/jf-b" ;;
        "POST /Users/b/Policy") jq -c --argjson p "$4" '.Policy = $p' "$T/jf-b" > "$T/jf-b.n" && mv "$T/jf-b.n" "$T/jf-b" ;;
    esac; }
rm -f "$T/calls"
jellyfin_link_do tok '{"id":"b","name":"Bob"}' robert >/dev/null || fail_ "jellyfin link failed"
grep -q '^POST /Users?userId=b {"Name":"robert","Id":"b","Configuration":{"x":1}' "$T/calls" || fail_ "jellyfin: renamed, the rest of the account sent back as it was"; pass
[[ "$(jq -c '.Policy | [.AuthenticationProviderId, .PasswordResetProviderId, .IsAdministrator]' "$T/jf-b")" == "[\"$JF_LDAP_PROVIDER\",\"$JF_LDAP_PROVIDER\",true]" ]] \
    || fail_ "jellyfin: its login method and password reset become the LDAP plugin's (then the plugin adopts it by name); nothing else in the policy changes"; pass
# kavita: local accounts only; a name or email collision is refused
KU='[{"id":1,"username":"mediastack","email":"m@x.invalid","identityProvider":0,"roles":["Admin"],"libraries":[],"ageRestriction":null},
     {"id":5,"username":"bob","email":"bob@home.lan","identityProvider":0,"roles":["Login","Bookmark"],"libraries":[{"id":1},{"id":3}],"ageRestriction":{"ageRating":4,"includeUnknowns":false}},
     {"id":6,"username":"test-thio","email":"t@b.c","identityProvider":1,"roles":["Login"],"libraries":[],"ageRestriction":null}]'
[[ "$(kavita_link_candidates "$KU" | jq -c '[.[].name]')" == '["bob"]' ]] || fail_ "kavita: only local accounts, never the stack's admin"; pass
LINK_PORTAL='{"results":[{"username":"robert","email":"t@b.c"},{"username":"r2","email":"r@b.c"}]}'
[[ "$(LINK_EMAIL=T@B.C kavita_link_conflict "$KU" '{"id":5}' robert)" == *"test-thio already has t@b.c — resolve it in Kavita first."* && -z "$(LINK_EMAIL=r@b.c kavita_link_conflict "$KU" '{"id":5}' robert)" ]] \
    || fail_ "kavita: the portal email on another account is refused (it would link that one)"; pass
[[ "$(LINK_EMAIL="" kavita_link_conflict "$KU" '{"id":5}' robert)" == "robert's portal account has no email"* ]] \
    || fail_ "kavita: a portal account with no email cannot be linked (Kavita links by email)"; pass
[[ "$(LINK_EMAIL=dup@b.c LINK_PORTAL='{"results":[{"email":"dup@b.c"},{"email":"DUP@b.c"}]}' kavita_link_conflict "$KU" '{"id":5}' robert)" == "more than one portal account has the email dup@b.c"* ]] \
    || fail_ "kavita: an email two portal accounts share is refused (whichever signs in first would get it)"; pass
echo "$KU" > "$T/kav-users"
kav_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /api/users?includePending=true") cat "$T/kav-users" ;;
        "POST /api/account/update") jq -c --argjson b "$4" 'map(if .id == $b.userId then .username = $b.username | .email = $b.email | .identityProvider = $b.identityProvider else . end)' "$T/kav-users" > "$T/kav-users.n" && mv "$T/kav-users.n" "$T/kav-users" ;;
        *) echo '{}' ;;
    esac; }
rm -f "$T/calls"
LINK_EMAIL=Robert@Home.lan kavita_link_do tok '{"id":5,"name":"bob"}' robert >/dev/null || fail_ "kavita link failed"
grep -q '^POST /api/account/update {"userId":5,"username":"robert","email":"Robert@Home.lan","identityProvider":1,"roles":\["Login","Bookmark"\],"libraries":\[1,3\],"ageRestriction":{"ageRating":4,"includeUnknowns":false}}$' "$T/calls" \
    || fail_ "kavita: renamed, the portal email, marked a portal account — roles, libraries and age rating exactly as they were"; pass
grep -q '^POST /api/account/reset-password {"userName":"robert","password":"[A-Za-z0-9]\{24\}"}$' "$T/calls" || fail_ "kavita: its own password replaced with a random one"; pass
# audiobookshelf: the window is refused while any other unlinked account could be claimed
AU='{"users":[{"id":"r","username":"mediastack","type":"root","hasOpenIDLink":false},
             {"id":"b","username":"bob","type":"user","hasOpenIDLink":false},
             {"id":"c","username":"Carol","type":"user","hasOpenIDLink":false},
             {"id":"t","username":"test-thio","type":"user","hasOpenIDLink":true}]}'
[[ "$(audiobookshelf_link_candidates "$AU" | jq -c '[.[].name]')" == '["bob","Carol"]' ]] || fail_ "audiobookshelf: unlinked accounts, never root"; pass
[[ -z "$(LINK_NAMES='["robert","test-thio","akadmin"]' audiobookshelf_link_conflict "$AU" '{"id":"b"}' robert)" ]] || fail_ "no other account claimable: the window may open"; pass
[[ "$(LINK_NAMES='["robert","carol"]' audiobookshelf_link_conflict "$AU" '{"id":"b"}' robert)" == *"Carol is unlinked and a portal account has that name"* ]] \
    || fail_ "another unlinked account a portal name matches (any case) refuses the window"; pass
[[ "$(LINK_NAMES='["robert","MediaStack"]' audiobookshelf_link_conflict "$AU" '{"id":"b"}' robert)" == *"mediastack is unlinked"* ]] || fail_ "root is covered too"; pass
# audiobookshelf: renamed, own password replaced, matching on, linked at their sign-in, matching off
echo "$AU" > "$T/abs-users"; echo '{"authOpenIDMatchExistingBy":null}' > "$T/abs-auth"; echo 0 > "$T/abs-polls"
abs_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /api/users") echo $(( $(cat "$T/abs-polls") + 1 )) > "$T/abs-polls"   # a file: each call runs in a subshell
                          [[ "$(cat "$T/abs-polls")" -ge 2 && "$(jq -r .authOpenIDMatchExistingBy "$T/abs-auth")" == username ]] \
                             && jq -c '.users |= map(if .id == "b" then .hasOpenIDLink = true else . end)' "$T/abs-users" > "$T/abs-users.n" && mv "$T/abs-users.n" "$T/abs-users"
                          cat "$T/abs-users" ;;
        "PATCH /api/auth-settings") jq -c --argjson b "$4" '. + $b' "$T/abs-auth" > "$T/abs-auth.n" && mv "$T/abs-auth.n" "$T/abs-auth" ;;
        "GET /api/auth-settings") cat "$T/abs-auth" ;;
        *) echo '{}' ;;
    esac; }
sleep() { :; }
rm -f "$T/calls"
audiobookshelf_link_do tok '{"id":"b","name":"bob"}' robert >/dev/null || fail_ "audiobookshelf link failed"
grep -q '^PATCH /api/users/b {"username":"robert"}' "$T/calls" && grep -q '^PATCH /api/users/b {"password":"[A-Za-z0-9]\{24\}"}' "$T/calls" \
    || fail_ "audiobookshelf: renamed, its own password replaced"; pass
[[ "$(grep '^PATCH /api/auth-settings' "$T/calls" | sed 's/.* //' | tr '\n' ' ')" == '{"authOpenIDMatchExistingBy":"username"} {"authOpenIDMatchExistingBy":null} ' \
   && "$(jq -r .authOpenIDMatchExistingBy "$T/abs-auth")" == null ]] \
    || fail_ "audiobookshelf: matching opens for the sign-in and is off again once linked"; pass
# nobody signs in: the window still closes, and it says what to do
echo "$AU" > "$T/abs-users"; echo -1000 > "$T/abs-polls"; LINK_ABS_WAIT=10; rm -f "$T/calls"
out=$(audiobookshelf_link_do tok '{"id":"b","name":"bob"}' robert 2>&1) && fail_ "no sign-in must fail"
[[ "$out" == *"did not sign in within"*"run link-account again"* && "$(jq -r .authOpenIDMatchExistingBy "$T/abs-auth")" == null ]] \
    || fail_ "audiobookshelf: on a timeout the window closes too: $out"; pass
LINK_ABS_WAIT=600; unset -f sleep
[[ "$(trap -p EXIT)" == *'rm -rf'* ]] || fail_ "the window's safety net never touches the caller's traps (here: this test's clean-up)"; pass

# ---- the portal's admin, and a locked-out person's way back ----
printf 'AUTHENTIK_ADMIN_PASSWORD=OLDAK\nSTACK_DOMAIN=media.example.com\n' > "$ENV_FILE"
AK_TYPE=internal; AK_ACTIVE=true
ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /core/users/?username=akadmin") echo '{"results":[{"pk":7,"username":"akadmin"}]}' ;;
        "GET /core/users/?username=jo%20ann") echo "{\"results\":[{\"pk\":9,\"username\":\"jo ann\",\"type\":\"$AK_TYPE\",\"is_active\":$AK_ACTIVE}]}" ;;
        "GET /core/users/?username=nobody") echo '{"results":[]}' ;;
        "GET /policies/reputation/scores/?identifier=jo%20ann&page=1&page_size=100") echo '{"results":[{"pk":"a1"},{"pk":"b2"}]}' ;;
        *) echo '{}' ;;
    esac; }
sudo() { echo "SUDO $*" >> "$T/calls"
    echo "Store this link safely, as it will allow anyone to access authentik as jo ann."
    echo "This recovery token is valid for 1 day."
    echo "/recovery/use-token/KEY123/"; }
svc_cname() { echo "ms-$1"; }
rm -f "$T/calls"
authentik_admin_rotate NEWAK >/dev/null && grep -q '^POST /core/users/7/set_password/ {"password":"NEWAK"}' "$T/calls" \
    && [[ "$(env_get AUTHENTIK_ADMIN_PASSWORD)" == NEWAK ]] \
    || fail_ "akadmin's password is set through authentik's API, then stored (the bootstrap value is read only once)"; pass
# set-credentials portal leaves no pending change: the worker (which carries the value) is recreated
rm -f "$T/calls"
as_run eval 'svc_enabled() { [[ "$1" == authentik ]]; }; c_health() { echo healthy; }; DC() { echo "DC $*" >> "$T/calls"; }
  sc_rotate_portal NEWER'; (( RC == 0 )) || fail_ "set-credentials portal failed: $OUT"
grep -q '^DC up -d --no-deps authentik-worker$' "$T/calls" || fail_ "set-credentials portal recreates the worker (found live: 'up' reported it pending)"; pass
rm -f "$T/calls"
out=$(authentik_recover "jo ann" 2>&1)
grep -q '^DELETE /policies/reputation/scores/a1/' "$T/calls" && grep -q '^DELETE /policies/reputation/scores/b2/' "$T/calls" \
    || fail_ "every login-throttle entry for the user is cleared"; pass
grep -q '^SUDO timeout -k 10 120 docker exec -e USER=mediastack ms-authentik-worker ak create_recovery_key 1440 jo ann$' "$T/calls" \
    && [[ "$out" == *"https://portal.media.example.com/recovery/use-token/KEY123/"*"Works once, for 24 hours"*"Change password"* ]] \
    || fail_ "a single-use, 24-hour sign-in link on the portal's address, with what to do next: $out"; pass
# a hung database holds an ak command without end (chaos-live's portal-db-hang, Dec 2026: doctor's
# blueprint check waited for good): given up after AK_WAIT, saying so — the blueprint's reasons too
( mkdir -p "$T/hang"; printf '#!/bin/sh\nsleep 30\n' > "$T/hang/docker"; chmod +x "$T/hang/docker"
  sudo() { "$@"; }; svc_cname() { echo "ms-$1"; }; AK_WAIT=1; PATH="$T/hang:$PATH"; t0=$SECONDS
  rc=0; out=$(ak_exec apply_blueprint --dry-run x.yaml) || rc=$?
  (( rc == 124 && SECONDS - t0 < 15 )) && [[ "$(tail -1 <<<"$out")" == "authentik did not answer within 1s"* ]] \
      || { echo "rc=$rc in $((SECONDS - t0))s: $out"; exit 1; }
  why=$(authentik_blueprint_why); [[ "$why" == "authentik did not answer within 1s"* ]] && (( SECONDS - t0 < 30 )) || { echo "why: $why"; exit 1; } ) > "$T/hangout" 2>&1 \
    || fail_ "a hung database: ak given up after AK_WAIT, and said so — $(cat "$T/hangout")"; pass
grep -q 'sudo timeout -k 10 "$AK_WAIT" docker exec' <(declare -f ak_exec) && ! grep -rqE 'docker exec[^|]* ak ' services/authentik/email.sh \
    && [[ "$(grep -cE 'docker exec[^|]* ak ' services/authentik/authentik.sh)" == 1 ]] || fail_ "every ak command goes through ak_exec (its wait bounded)"; pass

# a failed command: the error line, not authentik's config logging ahead of it
sudo() { echo '{"event": "Loaded config", "level": "debug", "logger": "authentik.lib.config"}'
    echo '  File "/usr/local/lib/python3.14/getpass.py", line 239, in getuser'
    echo "OSError: No username set in the environment"; return 1; }
out=$( (authentik_recover "jo ann") 2>&1) && fail_ "a failed command must fail"
[[ "$out" == *"could not make a sign-in link: OSError: No username set in the environment"* && "$out" != *"Loaded config"* ]] \
    || fail_ "a failed command reports its error line, not its logging: $out"; pass
for who in akadmin mediastack-ldap-search nobody; do
    rm -f "$T/calls"
    out=$( (authentik_recover "$who") 2>&1) && fail_ "$who: must be refused"
    ! grep -q 'create_recovery_key' "$T/calls" 2>/dev/null || fail_ "$who: no link minted"
done
[[ "$( (authentik_recover akadmin) 2>&1)" == *"set-credentials portal"* ]] || fail_ "akadmin is pointed at set-credentials portal"; pass
AK_TYPE=service_account; out=$( (authentik_recover "jo ann") 2>&1) && fail_ "a service account is refused"
[[ "$out" == *"not a person's"* ]] || fail_ "a service account: says why"; pass
AK_TYPE=internal; AK_ACTIVE=false; rm -f "$T/calls"; out=$( (authentik_recover "jo ann") 2>&1) && fail_ "a deactivated account is refused"
[[ "$out" == *"deactivated"* ]] && ! grep -q '^DELETE' "$T/calls" || fail_ "a deactivated account: deliberate, not a lockout — nothing cleared, no link"; pass

# the blueprint's OIDC provider for it
sed -n '/name: mediastack-oidc-audiobookshelf/,$p' services/audiobookshelf/wire/sign-in.authentik.yaml > "$T/abs"
grep -q 'client_id: mediastack-audiobookshelf' "$T/abs" && grep -q 'signing_key: !Find' "$T/abs" \
   && grep -q '/auth/openid/callback' "$T/abs" && grep -q '/auth/openid/mobile-redirect' "$T/abs" \
    || fail_ "the OIDC provider: its client ID, a signing key (RS256), web and app redirects"; pass
grep -q 'grant_types: \[authorization_code, refresh_token\]' "$T/abs" || fail_ "the provider allows the code grant (empty by default: every login refused, found live)"; pass

# ---- configure: the account model is a question of its own ----
acc() { # acc PROFILES ANSWERS -> the wizard's output, then "P=<COMPOSE_PROFILES>" and "SAME" when .env is byte-identical
    ( ENV_FILE=$T/acc.env; printf 'COMPOSE_PROFILES=%s\nPORTAL_TITLE=Mediastack\n' "$1" > "$ENV_FILE"; cp "$ENV_FILE" "$T/acc.before"
      render() { :; }; svc_managed() { printf '%s\n' gluetun jellyfin sonarr wizarr authentik; }
      svc_managed_where() { [[ "$1 $2" == "mediastack.preset standard" ]] && printf '%s\n' gluetun jellyfin sonarr; return 0; }
      svc_label() { [[ "$2" == mediastack.desc ]] && echo "desc"; return 0; }; conflicts_in() { [[ " $* " == *" authentik "* && " $* " == *" wizarr "* ]] && echo "authentik wizarr" || true; }
      resolve_deps() { local x; for x in "$@"; do echo "$x"; [[ "$x" == wizarr ]] && echo jellyfin; done | awk '!seen[$0]++'; }
      hr() { echo "== $*"; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }; fail() { echo "FAIL $*"; }
      printf '%b' "$2" | _configure_services 2>&1
      echo "P=$(env_get COMPOSE_PROFILES)"; cmp -s "$ENV_FILE" "$T/acc.before" && echo SAME || true )
}
has() { [[ ",$(sed -n 's/^P=//p' <<<"$1")," == *",$2,"* ]]; }
out=$(acc "" '1\n\n'); has "$out" wizarr || has "$out" authentik && fail_ "first run, standard, Enter: none — neither runs: $out"
[[ "$out" == *"== Accounts"*"1) none"*"2) Wizarr"*"3) authentik"*"OK Accounts: none"* && "$out" != *"0) keep current"* ]] || fail_ "the question, with none as the first run's default: $out"; pass
[[ "$out" == *"2) everything  every service (sign-in is picked next)"* ]] || fail_ "'everything' states no count (it would count both account models): $out"; pass
out=$(acc "" '2\n3\n'); has "$out" authentik && ! has "$out" wizarr && [[ "$out" != *"Choose one"* && "$out" != *"portal's name"* ]] \
    || fail_ "everything + authentik: no either/or prompt; its name is the portal's own question (authentik_questions): $out"; pass
out=$(acc "" '2\n2\n'); has "$out" wizarr && ! has "$out" authentik && has "$out" jellyfin || fail_ "everything + Wizarr (Jellyfin with it): $out"; pass
out=$(acc "" '2\n1\n'); ! has "$out" wizarr && ! has "$out" authentik || fail_ "everything + none: neither: $out"; pass
out=$(acc "" '3\ny\ny\ny\n3\n\n'); [[ "$out" != *"wizarr — "* && "$out" != *"authentik — "* ]] && has "$out" authentik && has "$out" sonarr \
    || fail_ "custom: no yes/no for the two models — the Accounts question decides: $out"; pass
out=$(acc "sonarr,authentik,jellyfin" '\n\n'); [[ "$out" == *"0) keep current: authentik"*"Keeping the current 3 service(s)"*SAME ]] \
    || fail_ "a re-run keeping services and model: .env byte-identical: $out"; pass
out=$(acc "sonarr,authentik,jellyfin" '0\n1\n'); ! has "$out" authentik && [[ "$out" == *"WARN Leaving the portal"* ]] || fail_ "authentik -> none: out, with the warning: $out"; pass
out=$(acc "sonarr,jellyfin" '0\n3\n\n'); has "$out" authentik && [[ "$out" == *"0) keep current: none"*"link-account"* ]] || fail_ "none -> authentik: in, pointed at link-account: $out"; pass
out=$(acc "sonarr,wizarr,jellyfin" '0\n3\n\n'); has "$out" authentik && ! has "$out" wizarr || fail_ "Wizarr -> authentik: one model, never both: $out"; pass
out=$(acc "" '1\n7\n0\n1\n'); [[ "$out" == *"FAIL Pick 1-3."*"FAIL Nothing to keep."*"OK Accounts: none"* ]] || fail_ "a bad choice, and 0 with nothing to keep, are asked again: $out"; pass

# ---- a person's email is theirs: Kavita (and ROMM) sign people in by it (8 Oct 2026) ----
grep -q 'User.objects.filter(email__iexact=email).exists()' services/authentik/blueprints/mediastack-portal.yaml \
    || fail_ "sign-up refuses an email another account has"; pass
# self-service: email and username stay admin-only
idw() { SET=$1; rm -f "$T/calls"; ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"; [[ "$1" == GET ]] && echo "$SET"; return 0; }
        WIRE_DRY=0; wire_authentik_identity >/dev/null; grep '^PATCH' "$T/calls" | cut -d' ' -f3- || echo none; }
[[ "$(idw '{"default_user_change_email":true,"default_user_change_username":false}')" == '{"default_user_change_email":false,"default_user_change_username":false}' ]] \
    || fail_ "self-service email change on: wire turns both off"; pass
[[ "$(idw '{"default_user_change_email":false,"default_user_change_username":false}')" == none ]] || fail_ "already off: no write"; pass
# avatars: initials, not Gravatar (each person's email, hashed, went to it) — once: Gravatar chosen later stays
avw() { SET=$1; rm -f "$T/calls"; ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"; [[ "$1" == GET ]] && echo "$SET"; return 0; }
        state_get() { [[ "$1" == AK_AVATARS_SET ]] && echo "${DONE:-}"; return 0; }; state_set() { echo "STATE $1" >> "$T/calls"; }
        WIRE_DRY=0; wire_authentik_avatars >/dev/null; o=$(grep -E '^(PATCH|STATE)' "$T/calls" | paste -sd'|'); echo "${o:-none}"; }
[[ "$(avw '{"avatars":"gravatar,initials"}')" == 'PATCH /admin/settings/ {"avatars":"initials"}|STATE AK_AVATARS_SET' ]] || fail_ "authentik's default asks Gravatar: initials, remembered: $(avw '{"avatars":"gravatar,initials"}')"; pass
[[ "$(DONE=1 avw '{"avatars":"gravatar"}')" == none ]] || fail_ "Gravatar chosen after ours: untouched"; pass
[[ "$(DONE=1 avw '{"avatars":"initials"}')" == none ]] || fail_ "initials already: no write"; pass
# duplicates among people (service accounts and empty emails are not people's)
ak_api() { echo '{"results":[{"username":"ana","type":"internal","email":"Ana@Home.lan"},{"username":"tom","type":"internal","email":"ana@home.lan"},
  {"username":"bo","type":"internal","email":"bo@home.lan"},{"username":"x","type":"internal","email":""},{"username":"y","type":"internal","email":""},
  {"username":"ak-outpost","type":"internal_service_account","email":"bo@home.lan"}]}'; }
[[ "$(authentik_email_dupes)" == "ana@home.lan: ana tom" ]] || fail_ "dupes: case-insensitive, people only, empty ignored: $(authentik_email_dupes)"; pass
# set-email: a shared address warns and needs a decision; --yes overrides; Kavita follows
USERS='{"results":[{"pk":1,"username":"ana","type":"internal","email":"ana@home.lan"},{"pk":2,"username":"tom","type":"internal","email":"tom@home.lan"},
  {"pk":3,"username":"svc","type":"service_account","email":""}]}'
ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
    case "$1 $2" in
        "GET /core/users/?username=ana") jq -c '{results:[.results[0]]}' <<<"$USERS" ;;
        "GET /core/users/?username=svc") jq -c '{results:[.results[2]]}' <<<"$USERS" ;;
        "GET /core/users/?username=nobody") echo '{"results":[]}' ;;
        "GET /core/users/?page=1&page_size=100") echo "$USERS" ;;
        "PATCH /core/users/1/") jq -c '{email}' <<<"$3" ;;
    esac; }
authentik_portal() { echo https://portal.example; }; svc_enabled() { [[ "$1" == authentik ]]; }; svc_enabled_managed() { echo authentik; }
se() { rm -f "$T/calls"; ( ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; info() { echo ":: $*"; }; authentik_set_email "$@" ) 2>&1 </dev/null; }
out=$(se ana not-an-email 0) && fail_ "a malformed address must refuse"; [[ "$out" == *"not an email address"* ]] || fail_ "malformed: $out"; pass
out=$(se nobody a@b.c 0) && fail_ "an unknown user must refuse"; pass
out=$(se svc a@b.c 0) && fail_ "a service account is not a person's"; pass
out=$(se ana ANA@home.lan 0); [[ "$out" == *"already has"* ]] && ! grep -q '^PATCH' "$T/calls" || fail_ "the same address (any case): no write: $out"; pass
out=$(se ana new@home.lan 0); [[ "$out" == *"now new@home.lan (was ana@home.lan)"* && "$out" != *WARN* ]] && grep -q '^PATCH /core/users/1/ {"email":"new@home.lan"}' "$T/calls" \
    || fail_ "a free address: changed, no warning: $out"; pass
out=$(se ana Tom@home.lan 0) && fail_ "a shared address without a terminal or --yes must stop"
[[ "$out" == *"already the email of: tom"*"should be their own"*"add --yes"* ]] && ! grep -q '^PATCH' "$T/calls" \
    || fail_ "shared: warned, says why, nothing written: $out"; pass
out=$(se ana Tom@home.lan 1); [[ "$out" == *WARN*"tom"* && "$out" == *"now Tom@home.lan"* ]] && grep -q '^PATCH' "$T/calls" \
    || fail_ "shared with --yes: warned, then the admin's decision stands: $out"; pass
# each enabled app that finds people by email follows: <svc>_email_follow OLD NEW USER, found by its name
out=$( ( svc_enabled_managed() { printf '%s\n' authentik kavita jellyfin; }
         kavita_email_follow() { echo "FOLLOW $*"; }; se ana new@home.lan 0 ) )
[[ "$out" == *"FOLLOW ana@home.lan new@home.lan ana"* ]] || fail_ "set-email: Kavita's own hook follows, from its folder: $out"; pass
! grep -nE 'kav_|kavita' <(awk '/^authentik_set_email\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "set-email names no app"; pass
# Kavita follows: the account holding the old email answers to the new one, nothing else changes
echo "$KAV_USERS" > "$T/kav-users"
kav_api() { echo "$1 $2 ${4:-}" >> "$T/calls"
    case "$1 $2" in
        "POST /api/account/login") echo '{"token":"K"}' ;;
        "GET /api/users?includePending=true") cat "$T/kav-users" ;;
        "POST /api/account/update") jq -c --argjson b "$4" 'map(if .id == $b.userId then .email = $b.email else . end)' "$T/kav-users" > "$T/kav-users.n" && mv "$T/kav-users.n" "$T/kav-users"; echo '{}' ;;
    esac; }
printf 'KAVITA_ADMIN_USER=mediastack\nKAVITA_ADMIN_PASSWORD=p\n' > "$ENV_FILE"; rm -f "$T/calls"
ok() { echo "OK $*"; }; info() { echo ":: $*"; }
want=$(kav_account_body "$(jq -c '.[] | select(.id == 3)' "$T/kav-users")" | jq -c '.email = "new@b.c"')
out=$(kav_email_move T@B.C new@b.c 2>&1)
grep -qxF "POST /api/account/update $want" "$T/calls" && [[ "$out" == *"test-thio now answers to new@b.c"* ]] \
    || fail_ "kavita: the matched account (email any case), only its email changed: $out / $(grep update "$T/calls")"; pass
rm -f "$T/calls"; out=$(kav_email_move gone@b.c x@b.c 2>&1)
[[ "$out" == *"nothing to move"* ]] && ! grep -q update "$T/calls" || fail_ "no account with the old email: nothing written: $out"; pass

# ---- password reset by email: the flow, its email, and a link only while email works ----
bp=services/authentik/blueprints/mediastack-portal.yaml
grep -q "^      slug: $AUTHENTIK_RECOVERY_FLOW\$" "$bp" && grep -q 'designation: recovery' <<<"$(sed -n '/slug: mediastack-recovery$/,/^  - /p' "$bp")" \
    || fail_ "the blueprint's recovery flow is AUTHENTIK_RECOVERY_FLOW, designated recovery"; pass
sed -n '/name: mediastack-recovery-identification$/,/^  - /p' "$bp" > "$T/rid"
grep -q 'pretend_user_exists: true' "$T/rid" && grep -q 'show_matched_user: false' "$T/rid" \
    || fail_ "an unknown name gets the same answer: no account revealed"; pass
grep -q 'user_creation_mode: never_create' <<<"$(sed -n '/name: mediastack-recovery-write$/,/^  - /p' "$bp")" || fail_ "a reset never creates an account"; pass
grep -q 'denied_action: continue' <<<"$(sed -n '/slug: mediastack-recovery$/,/^  - /p' "$bp")" \
    || fail_ "someone signed in who opens a reset link lands on the dashboard, not an error (found live)"; pass
sed -n '/name: mediastack-recovery-email$/,/^  - /p' "$bp" > "$T/rem"
grep -q 'activate_user_on_success: false' "$T/rem" || fail_ "a deactivated account stays deactivated"; pass
tpl=$(sed -n 's/^ *template: //p' "$T/rem")
[[ -f "services/authentik/templates/$tpl" && -f "services/authentik/templates/${tpl%.html}.txt" ]] \
    || fail_ "the email stage's template ($tpl) and its text part ship in services/authentik/templates/"; pass
grep -q 'evaluate_on_plan: false' <<<"$(sed -n '/id: binding-recovery-login$/,/^  - /p' "$bp")" \
    && grep -q 'policy: !KeyOf policy-recovery-clear-throttle' <<<"$(grep -B1 -A2 'target: !KeyOf binding-recovery-login' "$bp")" \
    && grep -q 'Reputation.objects.filter(identifier=user.username).delete()' <<<"$(sed -n '/name: mediastack-recovery-clear-throttle$/,/^  - /p' "$bp")" \
    || fail_ "the login throttle is cleared at the sign-in, after the new password (as reset-password does)"; pass
# the email: no inline logo (Gmail: a broken image and a file), the name as data
! grep -rq 'cid:' services/authentik/templates/ || fail_ "a template must not use an inline (cid:) image"; pass
! grep -q 'extends' services/authentik/templates/*.html || fail_ "the template is self-contained (authentik's base.html carries the inline logo)"; pass
h=$(authentik_template_render services/authentik/templates/mediastack-password-reset.html 'Tom & Jerry "<b>" {{ x }}')
[[ "$h" == *'Tom &amp; Jerry &quot;&lt;b&gt;&quot; &#123;&#123; x &#125;&#125;'* && "$h" != *@@PORTAL_TITLE@@* ]] \
    || fail_ "html: the name escaped, braces never template code"; pass
[[ "$(authentik_template_render services/authentik/templates/mediastack-password-reset.html X | sha256sum)" == \
   "$(authentik_template_render services/authentik/templates/mediastack-password-reset.html X | sha256sum)" ]] || fail_ "rendering is byte-stable"; pass
t=$(authentik_template_render services/authentik/templates/mediastack-password-reset.txt 'A {% b %}')
[[ "$t" == *'A {% templatetag openbrace %}% b %{% templatetag closebrace %}'* ]] || fail_ "txt: braces reach Django as literals: $t"; pass
grep -q '{% autoescape off %}' services/authentik/templates/mediastack-password-reset.txt || fail_ "txt: no HTML escaping in plain text (a link's & stays &)"; pass
grep -q -- '- ${CONFIG_ROOT}/authentik/templates:/templates' "$T/worker" || fail_ "the worker mounts the templates"; pass
# the sync: rendered in, unchanged files untouched, ours that left removed, yours kept, a change restarts
( ENV_FILE=$T/tenv; printf 'CONFIG_ROOT=%s/cfg\nAUTHENTIK_UID=1000\nPORTAL_TITLE=Our Place\n' "$T" > "$ENV_FILE"
  sudo() { if [[ "$1 $2" == "docker restart" ]]; then echo "RESTART $3" >> "$T/tcalls"; return 0; fi
           if [[ "$1" == install ]]; then local a=() x; for x in "$@"; do [[ "$x" == -o || "$x" == -g || "$x" == 1000 || "$x" == mediacenter || "$x" == "$(id -g)" ]] || a+=("$x"); done; "${a[@]}"; return; fi
           "$@"; }
  getent() { [[ "$1 $2" == "group mediacenter" ]] && echo "mediacenter:x:$(id -g):"; }   # the stack's group: this user's here
  c_state() { echo running; }; svc_cname() { echo "c-$1"; }; info() { echo ":: $*"; }
  rm -f "$T/tcalls"; authentik_templates_sync > "$T/tout"
  grep -q 'Our Place' "$T/cfg/authentik/templates/mediastack-password-reset.html" && grep -q 'Our Place' "$T/cfg/authentik/templates/mediastack-password-reset.txt" \
      || fail_ "sync: both parts rendered with the portal's name"
  grep -qx 'RESTART c-authentik' "$T/tcalls" && grep -qx 'RESTART c-authentik-worker' "$T/tcalls" || fail_ "sync: a change restarts the server (renders) and the worker (sends)"
  touch "$T/cfg/authentik/templates/my-own.html" "$T/cfg/authentik/templates/mediastack-gone.html"; rm -f "$T/tcalls"
  authentik_templates_sync > "$T/tout"
  [[ ! -e "$T/cfg/authentik/templates/mediastack-gone.html" && -e "$T/cfg/authentik/templates/my-own.html" ]] || fail_ "sync: ours that left removed, yours kept"
  rm -f "$T/tcalls"; authentik_templates_sync > "$T/tout"
  [[ ! -s "$T/tout" && ! -e "$T/tcalls" ]] || fail_ "sync: nothing changed, nothing touched: $(cat "$T/tout")" ) || exit 1; pass
grep -q 'authentik_templates_sync' <(awk '/^authentik_prepare\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "the templates sync before authentik starts"; pass
# the link: only while email works, never over a flow set in authentik's UI
rec() { # rec READY SIGNIN BRAND [DRY] -> the PATCH calls made
    ( printf 'SMTP_HOST=smtp.example.com\nSMTP_PORT=587\nSMTP_FROM=a@example.com\n' > "$T/renv"; ENV_FILE=$T/renv
      if [[ "$1" == yes ]]; then echo "$(smtp_fingerprint)" > "$T/st-SMTP_TESTED"; else rm -f "$T/st-SMTP_TESTED"; fi
      state_get() { cat "$T/st-$1" 2>/dev/null || true; }
      SIGNIN=$2; BRAND=$3; WIRE_DRY=${4:-0}; rm -f "$T/calls"
      ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
          case "$1 $2" in
              "GET /flows/instances/?slug=mediastack-recovery") echo '{"results":[{"pk":"F-OURS"}]}' ;;
              "GET /stages/identification/?name=default-authentication-identification")
                  jq -cn --arg c "$SIGNIN" '{results:[{pk:"S1", name:"default-authentication-identification", user_fields:["username","email"], sources:[], recovery_flow:(if $c == "" then null else $c end)}]}' ;;
              "GET /core/brands/?domain=authentik-default") jq -cn --arg c "$BRAND" '{results:[{brand_uuid:"B1", flow_recovery:(if $c == "" then null else $c end)}]}' ;;
              "PATCH /stages/identification/S1/")
                  # authentik 2026.8: an update without user_fields or sources is refused (found live)
                  if [[ -n "${REFUSE:-}" ]] || ! jq -e '(.user_fields | length) > 0 or (.sources | length) > 0' <<<"$3" >/dev/null 2>&1; then
                      echo '{"non_field_errors":["When no user fields are selected, at least one source must be selected"]}'; return 1; fi
                  echo '{}' ;;
              PATCH*) echo '{}' ;;
          esac; }
      wire_authentik_recovery > "$T/rout"; grep '^PATCH' "$T/calls" || true )
}
[[ "$(rec yes "" "")" == $'PATCH /stages/identification/S1/ {"user_fields":["username","email"],"sources":[],"recovery_flow":"F-OURS"}\nPATCH /core/brands/B1/ {"flow_recovery":"F-OURS"}' ]] \
    || fail_ "email tested: the sign-in page (its user_fields and sources sent back as they are) and the brand link the reset flow: $(rec yes "" "")"; pass
grep -q 'Forgot password' "$T/rout" && ! grep -q '^FAIL' "$T/rout" || fail_ "linked: says so, no failure"; pass
REFUSE=1 rec yes "" "" >/dev/null
grep -q 'FAIL authentik rejected the password-reset link on the sign-in-page: {"non_field_errors":\["When no user fields' "$T/rout" \
    && ! grep -q 'Forgot password?\" on the sign-in page' "$T/rout" \
    || fail_ "a refused write names authentik's answer and never reports the link as set: $(cat "$T/rout")"; pass
[[ -z "$(rec yes F-OURS F-OURS)" ]] || fail_ "already linked: no write"; pass
[[ "$(rec no F-OURS F-OURS)" == $'PATCH /stages/identification/S1/ {"user_fields":["username","email"],"sources":[],"recovery_flow":null}\nPATCH /core/brands/B1/ {"flow_recovery":null}' ]] \
    || fail_ "email untested (or gone): the link comes off — never a dead link"; pass
[[ -z "$(rec no "" "")" ]] || fail_ "no email, no link: nothing to do"; pass
[[ -z "$(rec yes F-THEIRS F-THEIRS)" && -z "$(rec no F-THEIRS F-THEIRS)" ]] || fail_ "a recovery flow set in authentik's UI is never touched"; pass
[[ -z "$(rec yes "" "" 1)" ]] || fail_ "a dry run writes nothing"; pass
grep -q 'wire_authentik_recovery' <(awk '/^authentik_wire\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "wire authentik sets the link"; pass
grep -q 'authentik_recovery_refresh' <(awk '/^cmd_email\(\)/,/^}/' services/authentik/email.sh) \
    && [[ "$(awk '/^authentik_configure_email\(\)/,/^}/' services/authentik/email.sh | grep -cw 'email_changed')" == 2 ]] \
    && grep -q '^email_changed() { state_set "$EMAIL_STATE" yes; }' services/authentik/email.sh \
    && ! grep -q authentik_recovery_refresh <<<"$(awk '/^authentik_configure_email\(\)/,/^}/' services/authentik/email.sh)" \
    && grep -q 'state_get "$EMAIL_STATE".*authentik_recovery_refresh' <<<"$(awk '/^cmd_configure\(\)/,/^}/' lib/configure.sh)" \
    || fail_ "a passed test shows the link at once; removing or changing email takes it off at once"; pass
# ---- invite --email: the portal sends the link, in mediastack's template ----
grep -q '{% autoescape off %}' services/authentik/templates/mediastack-invitation.txt || fail_ "invitation txt: no HTML escaping in plain text"; pass
( printf 'AUTHENTIK_HOST=portal\nSTACK_DOMAIN=media.example.com\nAUTHENTIK_API_TOKEN=TOK\n' > "$T/ienv"; ENV_FILE=$T/ienv
  authentik_url() { echo http://127.0.0.1:9000; }; authentik_portal() { echo https://portal.media.example.com; }
  scurl() { printf '%s\n' "$@" > "$T/curl"; printf '\n%s' "${CURL_CODE:-204}"; }
  CURL_CODE=204 out=$(authentik_invite_email inv-1 milo@example.com 2>&1) || fail_ "a 204 is a send: $out"
  grep -qx 'Host: portal.media.example.com' "$T/curl" && grep -qx 'X-Forwarded-Proto: https' "$T/curl" \
      || fail_ "asked as the portal over https (authentik builds the link from the request's address)"
  grep -qx 'http://127.0.0.1:9000/api/v3/stages/invitation/invitations/inv-1/send_email/' "$T/curl" \
      && grep -qxF '{"email_addresses":["milo@example.com"],"template":"mediastack-invitation.html"}' "$T/curl" \
      || fail_ "authentik's send endpoint, one address, mediastack's template: $(cat "$T/curl")"
  [[ "$out" == *"Emailed to milo@example.com"* ]] || fail_ "says it was handed over: $out"
  out=$( (CURL_CODE=500; authentik_invite_email inv-1 milo@example.com) 2>&1) && fail_ "a refusal must stop"
  [[ "$out" == *"refused to email the invitation [HTTP 500]"*"the link above works"* ]] || fail_ "a refusal says so, and that the printed link still works: $out" ) || exit 1; pass
[[ -f services/authentik/templates/mediastack-invitation.html && -f services/authentik/templates/mediastack-invitation.txt ]] || fail_ "the invitation template and its text part ship"; pass
# the verb: --email needs tested email, checked before anything is minted; Wizarr cannot send
inv() { ( load_env() { :; }; render() { :; }; svc_enabled() { [[ " $SVCS " == *" $1 "* ]]; }
          authentik_email_ready() { [[ "$READY" == yes ]]; }; authentik_invite() { echo "MINT $*"; }
          cmd_invite "$@" ) 2>&1; }
SVCS=authentik READY=no; out=$(inv --email milo@example.com) && fail_ "--email without tested email must stop"
[[ "$out" == *"needs the portal's email working"* && "$out" != *MINT* ]] || fail_ "--email without tested email: refused before minting: $out"; pass
READY=yes; [[ "$(inv --expires 30 --email milo@example.com)" == "MINT 30 milo@example.com " ]] || fail_ "--email with tested email: minted and sent"; pass
[[ "$(inv)" == "MINT 7  " ]] || fail_ "no --email: the link only, as before"; pass
[[ "$(inv --expires 1 --link-only)" == "MINT 1  1" ]] || fail_ "--link-only reaches the mint"; pass
out=$(inv --email not-an-address) && fail_ "a bad address must stop"; [[ "$out" == *"is not an email address"* ]] || fail_ "a bad address says so: $out"; pass
SVCS=wizarr; out=$(inv --email milo@example.com) && fail_ "Wizarr cannot send"; [[ "$out" == *"needs the portal (authentik)"* ]] || fail_ "Wizarr + --email says why: $out"; pass

# the sign-in page's show-password button: set once, never over "off" in authentik's UI
showpw() { # showpw CURRENT SEEDED -> the PATCH calls made, then the state
    ( state_get() { cat "$T/st-$1" 2>/dev/null || true; }; state_set() { echo "$2" > "$T/st-$1"; }
      if [[ -n "$2" ]]; then echo 1 > "$T/st-AUTHENTIK_SHOW_PASSWORD"; else rm -f "$T/st-AUTHENTIK_SHOW_PASSWORD"; fi
      CUR=$1; WIRE_DRY=0; rm -f "$T/calls" "$T/late"
      ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"; [[ "$1" != PATCH ]] || echo "${API_TIMEOUT:-20}" > "$T/patch-wait"
          case "$1 $2" in
              "GET /stages/password/?name=default-authentication-password") [[ -e "$T/late" ]] && CUR=$(cat "$T/late")
                  jq -cn --argjson c "$CUR" '{results:[{pk:"P1", name:"default-authentication-password", allow_show_password:$c}]}' ;;
              PATCH*) if [[ -n "${PATCH_LATE:-}" ]]; then echo "$PATCH_LATE" > "$T/late"; echo "no answer within 90s"; return 1; fi; echo '{}' ;;
          esac; }
      wfail() { echo "WFAIL $*" >> "$T/calls"; }
      wire_authentik_show_password >/dev/null; grep -E '^(PATCH|WFAIL)' "$T/calls" || true; echo "seeded=$(state_get AUTHENTIK_SHOW_PASSWORD)" )
}
[[ "$(showpw false "")" == $'PATCH /stages/password/P1/ {"allow_show_password":true}\nseeded=1' ]] || fail_ "show password: set once, remembered: $(showpw false "")"; pass
[[ "$(showpw false 1)" == "seeded=1" ]] || fail_ "show password: turned off in authentik's UI after we set it — never set again"; pass
[[ "$(showpw true "")" == "seeded=1" ]] || fail_ "show password: already on — no write, remembered (so a later 'off' stays off)"; pass
# the write timed out: unknown, so read back (found live Nov 2026: made, but reported "rejected")
[[ "$(PATCH_LATE=true showpw false "")" == $'PATCH /stages/password/P1/ {"allow_show_password":true}\nseeded=1' ]] \
    || fail_ "show password: no answer, read back as made — no failure, remembered: $(PATCH_LATE=true showpw false "")"; pass
[[ "$(PATCH_LATE=false showpw false "")" == *"WFAIL authentik did not take the show-password button: no answer within 90s"*"seeded=" ]] \
    || fail_ "show password: no answer, read back as not made — a failure, not called rejected: $(PATCH_LATE=false showpw false "")"; pass
grep -q 'wire_authentik_show_password' <(awk '/^authentik_wire\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "wire authentik sets the show-password button"; pass
# the portal's website refuses app passwords (docs/design-access.md, decision 1; found live 15 Nov 2026: a TV's app password signed into the website)
webtok() { # webtok BACKENDS-JSON|none|unreadable [DRY] -> the PATCH bodies sent, WFAIL lines, then the step's backends after
    ( echo "$1" > "$T/wt-cur"; rm -f "$T/calls"; WIRE_DRY=${2:-0}
      ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
          case "$1 $2" in
              "GET /stages/password/?name=default-authentication-password")
                  case "$(cat "$T/wt-cur")" in
                      none) echo '{"results":[{"pk":"OTHER","name":"someone-elses","backends":[]}]}' ;;
                      unreadable) echo "connection refused"; return 1 ;;
                      *) jq -cn --argjson b "$(cat "$T/wt-cur")" '{results:[{pk:"P1", name:"default-authentication-password", backends:$b}]}' ;;
                  esac ;;
              "PATCH /stages/password/P1/")
                  [[ -n "${PATCH_DROP:-}" ]] && { echo "no answer within 90s"; return 1; }
                  jq -c '.backends' <<<"$3" > "$T/wt-cur"
                  [[ -n "${PATCH_LATE:-}" ]] && { echo "no answer within 90s"; return 1; }
                  echo '{}' ;;
          esac; }
      wfail() { echo "WFAIL $*" >> "$T/calls"; }
      wire_authentik_web_tokens >/dev/null 2>&1
      { grep -E '^(PATCH|WFAIL)' "$T/calls" || true; } | sed 's#^PATCH /stages/password/P1/ #PATCH #'
      echo "after=$(cat "$T/wt-cur")" )
}
WT='["authentik.core.auth.InbuiltBackend","authentik.sources.kerberos.auth.KerberosBackend","authentik.sources.ldap.auth.LDAPBackend","authentik.core.auth.TokenBackend"]'
WN='["authentik.core.auth.InbuiltBackend","authentik.sources.kerberos.auth.KerberosBackend","authentik.sources.ldap.auth.LDAPBackend"]'
[[ "$(webtok "$WT")" == "PATCH {\"backends\":$WN}"$'\n'"after=$WN" ]] || fail_ "web sign-in with TokenBackend: only it removed, the rest kept in order: $(webtok "$WT")"; pass
[[ "$(webtok "$WN")" == "after=$WN" ]] || fail_ "web sign-in already refusing app passwords: nothing written"; pass
[[ "$(webtok none)" == "after=none" ]] || fail_ "no sign-in password step of authentik's own: said, nothing written, no failure"; pass
[[ "$(webtok unreadable)" == "WFAIL "*"unreadable"*"after=unreadable" ]] || fail_ "the step unreadable: a failure, never assumed fine: $(webtok unreadable)"; pass
[[ "$(webtok "$WT" 1)" == "after=$WT" ]] || fail_ "a dry run writes nothing"; pass
[[ "$(PATCH_LATE=1 webtok "$WT")" == "PATCH {\"backends\":$WN}"$'\n'"after=$WN" ]] || fail_ "no answer, read back as made: no failure: $(PATCH_LATE=1 webtok "$WT")"; pass
[[ "$(PATCH_DROP=1 webtok "$WT")" == *"WFAIL authentik did not stop its website taking app passwords: no answer within 90s"*"after=$WT" ]] \
    || fail_ "no answer, read back as not made: a failure: $(PATCH_DROP=1 webtok "$WT")"; pass
grep -q 'wire_authentik_web_tokens' <(awk '/^authentik_wire\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "wire authentik makes the website refuse app passwords"; pass
grep -q 'an app password signs into the portal.s website' <(awk '/^authentik_doctor_accounts\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "doctor fails while the website takes app passwords"; pass
# authentik's own sign-in blueprint off, so a start cannot put TokenBackend back (the matrix, 13 Dec 2026: its own landed after ours)
sbp() { # sbp true|false|none|unreadable [DRY] -> the PATCH bodies sent, WFAIL lines, then the blueprint's enabled after
    ( echo "$1" > "$T/sb-cur"; rm -f "$T/calls"; WIRE_DRY=${2:-0}
      ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
          case "$1 $2" in
              "GET /managed/blueprints/?page=1&page_size=100")
                  case "$(cat "$T/sb-cur")" in
                      none) echo '{"results":[{"pk":"B0","path":"default/default-brand.yaml","enabled":true}],"pagination":{"next":0}}' ;;
                      unreadable) echo "connection refused"; return 1 ;;
                      *) jq -cn --argjson e "$(cat "$T/sb-cur")" '{results:[{pk:"B0",path:"default/default-brand.yaml",enabled:true},{pk:"B1",path:"default/flow-default-authentication-flow.yaml",enabled:$e}],pagination:{next:0}}' ;;
                  esac ;;
              "PATCH /managed/blueprints/B1/")
                  [[ -n "${PATCH_DROP:-}" ]] && { echo "no answer"; return 1; }
                  # authentik refuses an update with neither path nor content (found live 13 Dec 2026)
                  jq -e '.path // .content' <<<"$3" >/dev/null || { echo '{"non_field_errors":["Either path or content must be set."]}'; return 1; }
                  jq -c '.enabled' <<<"$3" > "$T/sb-cur"; echo '{}' ;;
          esac; }
      wfail() { echo "WFAIL $*" >> "$T/calls"; }
      wire_authentik_signin_blueprint >/dev/null 2>&1
      { grep -E '^(PATCH|WFAIL)' "$T/calls" || true; }
      echo "after=$(cat "$T/sb-cur")" )
}
[[ "$(sbp true)" == $'PATCH /managed/blueprints/B1/ {"path":"default/flow-default-authentication-flow.yaml","enabled":false}\nafter=false' ]] \
    || fail_ "authentik's own sign-in blueprint on: switched off by its pk, its path sent back (authentik wants path or content): $(sbp true)"; pass
[[ "$(sbp false)" == "after=false" ]] || fail_ "already off: nothing written"; pass
[[ "$(sbp none)" == "after=none" ]] || fail_ "no such blueprint (a sign-in of your own): nothing written, no failure"; pass
[[ "$(sbp unreadable)" == "WFAIL "*"unreadable"*"after=unreadable" ]] || fail_ "blueprints unreadable: a failure, never assumed off: $(sbp unreadable)"; pass
[[ "$(sbp true 1)" == "after=true" ]] || fail_ "a dry run writes nothing"; pass
[[ "$(PATCH_DROP=1 sbp true)" == *"WFAIL authentik did not switch off its own sign-in blueprint"*"after=true" ]] || fail_ "not switched off: a failure: $(PATCH_DROP=1 sbp true)"; pass
awk '/^authentik_wire\(\)/,/^}/' services/authentik/authentik.sh | grep -A1 'wire_authentik_signin_blueprint' | grep 'wire_authentik_web_tokens' >/dev/null \
    || fail_ "wire authentik switches the blueprint off just before it sets the website's step"; pass
grep -q "its own sign-in blueprint is on" <(awk '/^authentik_doctor_accounts\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "doctor fails while authentik's own sign-in blueprint is on"; pass
# authentik's default sign-in flow puts TokenBackend on the website each time it is applied
# (found live 15 Nov 2026): our blueprint takes it out too, beside wire_authentik_web_tokens
bpf=services/authentik/blueprints/mediastack-portal.yaml
wpw=$(awk '/name: default-authentication-password/{f=1} f && /^  - model:/{exit} f' "$bpf")
[[ -n "$wpw" ]] && ! grep -q 'TokenBackend' <<<"$wpw" && grep -q 'authentik.core.auth.InbuiltBackend' <<<"$wpw" \
    || fail_ "our blueprint sets the website's password step without TokenBackend: $wpw"; pass

# ---- LDAP_APP_PASSWORDS (docs/design-access.md, slice 2) ----
# the blueprint: the LDAP bind's step takes app passwords only with the switch, read through !If on the value up writes
bp=$(awk '/id: stage-ldap-password/,/model: authentik_stages_identification/' services/authentik/blueprints/mediastack-portal.yaml)
grep -q 'backends: !If' <<<"$bp" && grep -q '!Env \[MEDIASTACK_LDAP_APP_PASSWORDS, ""\]' <<<"$bp" \
    && grep -qF '[authentik.core.auth.InbuiltBackend, authentik.core.auth.TokenBackend]' <<<"$bp" \
    && grep -qxF '        - [authentik.core.auth.InbuiltBackend]' <<<"$bp" \
    || fail_ "the LDAP bind's backends follow MEDIASTACK_LDAP_APP_PASSWORDS (token backend only when set): $bp"; pass
grep -q 'MEDIASTACK_LDAP_APP_PASSWORDS: ${AUTHENTIK_LDAP_APP_PASSWORDS:-}' services/authentik/compose.yml \
    || fail_ "the worker gets the switch as a blueprint input"; pass
# up writes the blueprint's input: "yes", or empty — !If reads any text as true, "no" included
ap() { ( E=$1; env_get() { [[ "$1" == LDAP_APP_PASSWORDS ]] && echo "$E"; }; env_set() { [[ "$1" == AUTHENTIK_LDAP_APP_PASSWORDS ]] && echo "[$2]"; }
         eval "$(awk '/^authentik_prepare\(\)/,/^}/' services/authentik/authentik.sh | grep 'AUTHENTIK_LDAP_APP_PASSWORDS')" ) }
[[ "$(ap yes)" == "[yes]" && "$(ap no)" == "[]" && "$(ap "")" == "[]" ]] || fail_ "the input: yes, else empty: $(ap yes) $(ap no) $(ap '')"; pass
# wire: the groups' app-password lifetime, merged into what an admin set, read back
alt() { # alt SWITCH ATTRS-frontend ATTRS-admin [DRY] -> PATCH bodies, WFAIL, then both groups' attributes after
    ( echo "$2" > "$T/g-frontend"; echo "$3" > "$T/g-admin"; rm -f "$T/calls"; WIRE_DRY=${4:-0}; SW=$1
      env_get() { [[ "$1" == LDAP_APP_PASSWORDS ]] && echo "$SW"; }
      ak_api() { echo "$1 $2 ${3:-}" >> "$T/calls"
          local g
          case "$1 $2" in
              "GET /core/groups/?name="*) g=${2#*name=}; g=${g%%&*}
                  jq -cn --arg n "$g" --argjson a "$(cat "$T/g-$g")" '{results:[{name:$n, pk:("pk-"+$n), attributes:$a}]}' ;;
              "GET /core/groups/pk-"*) g=${2#/core/groups/pk-}; g=${g%%/*}
                  jq -cn --arg n "$g" --argjson a "$(cat "$T/g-$g")" '{name:$n, pk:("pk-"+$n), attributes:$a}' ;;
              "PATCH /core/groups/pk-"*) g=${2#/core/groups/pk-}; g=${g%/}
                  [[ -n "${PATCH_DROP:-}" ]] && { echo "no answer"; return 1; }
                  jq -c '.attributes' <<<"$3" > "$T/g-$g"; echo '{}' ;;
          esac; }
      wfail() { echo "WFAIL $*" >> "$T/calls"; }; ok() { :; }
      wire_authentik_app_password_lifetime >/dev/null 2>&1
      { grep -E '^(PATCH|WFAIL)' "$T/calls" || true; } | sed 's# /core/groups/pk-# #'
      echo "after=$(cat "$T/g-frontend") $(cat "$T/g-admin")" )
}
L='goauthentik.io/user/token-maximum-lifetime'
r=$(alt yes '{"theme":"dark"}' '{}')
[[ "$r" == *"after={\"theme\":\"dark\",\"$L\":\"days=365\"} {\"$L\":\"days=365\"}" && "$r" != *WFAIL* ]] \
    || fail_ "yes: a year on both groups, an admin's own attribute kept: $r"; pass
r=$(alt no "{\"theme\":\"dark\",\"$L\":\"days=365\"}" "{\"$L\":\"days=365\"}")
[[ "$r" == *"after={\"theme\":\"dark\"} {}" && "$r" != *WFAIL* ]] || fail_ "no: the lifetime removed, nothing else: $r"; pass
r=$(alt yes "{\"$L\":\"days=365\"}" "{\"$L\":\"days=365\"}")
[[ "$r" != *PATCH* && "$r" != *WFAIL* ]] || fail_ "already as wanted: nothing written: $r"; pass
r=$(alt no '{}' '{}'); [[ "$r" != *PATCH* ]] || fail_ "no and nothing set: nothing written: $r"; pass
r=$(alt yes '{}' '{}' 1); [[ "$r" != *PATCH* && "$r" != *WFAIL* && "$r" == *"after={} {}" ]] || fail_ "a dry run writes nothing, fails nothing: $r"; pass
r=$(PATCH_DROP=1 alt yes '{}' '{}'); [[ "$r" == *"WFAIL authentik did not take the app-password lifetime on frontend,admin"* ]] \
    || fail_ "a write not made: a failure naming the groups: $r"; pass
grep -q 'wire_authentik_app_password_lifetime' <(awk '/^authentik_wire\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "wire authentik sets the lifetime"; pass
grep -q 'authentik_app_passwords_doctor' <(awk '/^authentik_doctor_accounts\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "doctor checks the switch against authentik"; pass
# doctor: the live step and groups against the switch
apd() { # apd SWITCH LDAP-BACKENDS-JSON LIFETIME(-|days=365) -> doctor's word
    ( SW=$1 LB=$2 LT=$3; env_get() { [[ "$1" == LDAP_APP_PASSWORDS ]] && echo "$SW"; }
      authentik_ldap_backends() { echo "$LB"; }; authentik_group_lifetimes() { printf 'frontend\tp1\t%s\nadmin\tp2\t%s\n' "$LT" "$LT"; }
      ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; d_fail() { echo "FAIL $1"; }; authentik_app_passwords_doctor )
}
TB='["authentik.core.auth.InbuiltBackend","authentik.core.auth.TokenBackend"]'; IB='["authentik.core.auth.InbuiltBackend"]'
[[ "$(apd no "$IB" -)" == "OK authentik: app passwords refused by Jellyfin (LDAP_APP_PASSWORDS=no)" ]] || fail_ "doctor: no, as applied: OK"; pass
[[ "$(apd yes "$TB" days=365)" == "OK authentik: app passwords taken by Jellyfin, for up to a year" ]] || fail_ "doctor: yes, as applied: OK"; pass
[[ "$(apd no "$TB" -)" == "FAIL authentik: Jellyfin's sign-in takes app passwords, but LDAP_APP_PASSWORDS=no" ]] || fail_ "doctor: no, but the bind takes them: $(apd no "$TB" -)"; pass
[[ "$(apd yes "$IB" days=365)" == "FAIL authentik: Jellyfin's sign-in refuses app passwords, but LDAP_APP_PASSWORDS=yes" ]] || fail_ "doctor: yes, not applied yet"; pass
[[ "$(apd yes "$TB" -)" == "FAIL authentik: how long an app password may last does not match LDAP_APP_PASSWORDS=yes" ]] || fail_ "doctor: yes, a day only"; pass

# authentik took 22s to save the stage on a first start (found live Nov 2026): the write waits longer than a read
showpw false "" >/dev/null; [[ "$(cat "$T/patch-wait")" == "$AUTHENTIK_STAGE_WAIT" ]] && (( AUTHENTIK_STAGE_WAIT >= 60 )) \
    || fail_ "show password: its write waits AUTHENTIK_STAGE_WAIT ($(cat "$T/patch-wait"))"; pass
: > "$T/mt"
( scurl() { local a prev=""; for a in "$@"; do [[ "$prev" == -m ]] && echo "$a" >> "$T/mt"; prev=$a; done; printf '{}\n200'; }
  eval "$(awk '/^ak_api\(\)/,/^}/' services/authentik/authentik.sh)"   # the real one: earlier checks stub it
  env_get() { :; }; authentik_url() { echo http://x; }; API_TIMEOUT=77 ak_api GET /x >/dev/null; ak_api GET /y >/dev/null )
mt=$(paste -sd' ' "$T/mt")
[[ "$mt" == "77 20" ]] || fail_ "ak_api waits API_TIMEOUT for one call, 20s otherwise ($mt)"; pass

# doctor: a link without working email is a failure (people get no email)
( printf 'SMTP_HOST=\n' > "$T/denv"; ENV_FILE=$T/denv; D_FAILS=0; fail() { echo "FAIL $*"; }
  ak_api() { case "$1 $2" in
      "GET /flows/instances/?slug=mediastack-recovery") echo '{"results":[{"pk":"F-OURS"}]}' ;;
      "GET /stages/identification/?name=default-authentication-identification") echo '{"results":[{"pk":"S1","name":"default-authentication-identification","recovery_flow":"F-OURS"}]}' ;;
      "GET /core/brands/?domain=authentik-default") echo '{"results":[{"brand_uuid":"B1","flow_recovery":"F-OURS"}]}' ;;
  esac; }
  out=$(authentik_recovery_doctor); [[ "$out" == *'FAIL authentik: "Forgot password?" shows, but email'* ]] || fail_ "doctor: a link without working email: $out" ) || exit 1; pass
grep -q 'authentik_recovery_doctor' services/authentik/authentik.sh || fail_ "doctor checks the reset link"; pass

# ---- the account model is asked once (signin_model), the admins list read once (signin_admins) ----
# Outside the providers' folders nothing asks "is authentik/wizarr enabled?"
# but signin_model itself, and authentik's own upkeep (its release record, the
# blueprint-change notice) — those are about the service, not who signs in.
leak=$(grep -rnE 'svc_enabled (authentik|wizarr)' mediastack.sh lib services --include=*.sh \
        | grep -vE '^services/(authentik|wizarr)/' \
        | grep -vE '^lib/access\.sh:[0-9]+:\s+(el)?if svc_enabled (authentik|wizarr); then echo (authentik|wizarr)$' \
        | grep -vE '^mediastack\.sh:[0-9]+:.*authentik_release_record|^lib/lifecycle\.sh:[0-9]+:.*services/authentik/\(blueprints' || true)
[[ -z "$leak" ]] || fail_ "the account model asked by a service's name (use signin_is): $leak"; pass
copies=$(grep -rn 'groups_by_name=' mediastack.sh lib services --include=*.sh | grep -vc '^services/authentik/' || true)
[[ "$copies" == 0 ]] || fail_ "the admin group lookup is copied outside signin_admins ($copies)"; pass
olds=$(grep -rnE "[\"'(\[ ]media-users[\"') ,]|[\"'(\[ ]admins[\"') ,\]]|cn=admins|cn=media-users" mediastack.sh lib services --include=*.sh --include=*.yml \
       | grep -vE 'lib/migrations\.sh|# |blueprints/' || true)
[[ -z "$olds" ]] || fail_ "the old group names read in code (use PORTAL_FRONTEND / PORTAL_ADMIN): $olds"; pass
api=$(grep -rnE '\bak_api\b|wizarr_url|/api/invitations' mediastack.sh lib --include=*.sh || true)
[[ -z "$api" ]] || fail_ "a sign-in provider's API spoken from lib/ (it belongs in services/authentik or services/wizarr): $api"; pass
for m in authentik wizarr none; do
    got=$(svc_enabled() { case "$1" in authentik) [[ $m == authentik ]] ;; wizarr) [[ $m != none ]] ;; *) return 1 ;; esac; }; signin_model)
    [[ "$got" == "$m" ]] || fail_ "signin_model: $m expected, got $got"; pass
done

# ---- a Jellyfin lockout tells ops: the rule's transport is the hub, at its address now ----
lk() { # lk HUB(1|0) TRANSPORT_URL('' = none) DRY -> the authentik API writes, one per line
    ( ak_api() { echo "$1 $2 ${3:-}" >> "$T/lk-calls"
        case "$1 $2" in
          "GET /events/rules/?name=mediastack-jellyfin-lockout") echo '{"results":[{"pk":"R1","transports":["T9"]}]}' ;;
          "GET /propertymappings/notification/?name=mediastack-hub-ops") echo '{"results":[{"pk":"M1"}]}' ;;
          "GET /events/transports/?name=mediastack-hub-ops") [[ -n "$LK_URL" ]] && echo "{\"results\":[{\"pk\":\"T1\",\"webhook_url\":\"$LK_URL\"}]}" || echo '{"results":[]}' ;;
          "POST /events/transports/") echo '{"pk":"T1"}' ;;
          "GET /events/rules/R1/") echo '{"transports":["T9"]}' ;;
          *) echo '{}' ;;
        esac; }
      hub_enabled() { (( LK_HUB )); }; svc_addr() { echo "apprise:8000"; }
      LK_HUB=$1 LK_URL=$2 WIRE_DRY=$3; : > "$T/lk-calls"
      authentik_hub_alert mediastack-jellyfin-lockout mediastack-hub-ops "a Jellyfin lockout tells ops" >/dev/null 2>&1 )
    grep -vE '^GET ' "$T/lk-calls" || true
}
w=$(lk 1 "" 0)
grep -q '^POST /events/transports/ .*"webhook_url":"http://apprise:8000/notify/mediastack".*"webhook_mapping_body":"M1".*"send_once":true' <<<"$w" \
    || fail_ "no transport yet: one is made, posting to the hub's address with the hub's message shape: $w"; pass
grep -q '^PATCH /events/rules/R1/ {"transports":\["T1"\]}' <<<"$w" || fail_ "the rule gets the hub's transport: $w"; pass
w=$(lk 1 "http://gluetun:8000/notify/mediastack" 0)
grep -q '^PATCH /events/transports/T1/ .*"webhook_url":"http://apprise:8000/notify/mediastack"' <<<"$w" || fail_ "the hub moved (VPN): the transport is re-pointed: $w"; pass
[[ -z "$(lk 1 "" 1)" ]] || fail_ "--verify writes nothing"; pass
grep -q '^PATCH /events/rules/R1/ {"transports":\[\]}' <<<"$(lk 0 "" 0)" || fail_ "no hub: the rule's transports are emptied (no send to nowhere)"; pass
grep -q 'hub_notify_url' services/authentik/authentik.sh && ! grep -q '/notify/mediastack' services/authentik/authentik.sh \
    || fail_ "authentik posts to the hub through the hub interface (hub_notify_url), not a written-out address"; pass

# ---- a change made in the portal's admin screens tells ops (lib/inapp.sh) ----
bp=services/authentik/blueprints/mediastack-portal.yaml
out=$( authentik_hub_alert() { echo "$1 $2"; }; wire_authentik_alerts )
[[ "$out" == "mediastack-jellyfin-lockout mediastack-hub-ops"$'\n'"mediastack-inapp-change mediastack-hub-ops-changes" ]] \
    || fail_ "wire attaches the hub to both rules, each with its own message: $out"; pass
grep -q 'target: !KeyOf rule-inapp-change' <<<"$(grep -A1 'policy: !KeyOf policy-inapp-change' "$bp")" \
    || fail_ "the change rule is bound to its policy"; pass
grep -q -- '-A "$AK_AGENT"' <<<"$(sed -n '/^ak_api() {/,/^}/p' services/authentik/authentik.sh)" && [[ "$AK_AGENT" == mediastack/* ]] \
    || fail_ "the script's authentik calls say they are mediastack's (the rule leaves them out)"; pass
# the policy, run against events as authentik records them (the spike, 7 Dec 2026)
pexpr=$(awk '/name: mediastack-inapp-change$/{f=1} f && /^      expression: \|$/{g=1; next} g && /^  - /{exit} g{sub(/^        /, ""); print}' "$bp")
mexpr=$(awk '/name: mediastack-hub-ops-changes$/{f=1} f && /^      expression: \|$/{g=1; next} g && /^  - /{exit} g{sub(/^        /, ""); print}' "$bp")
[[ "$pexpr" == *'agent.startswith("mediastack/")'* && "$mexpr" == *'changed in the portal'* ]] || fail_ "the change rule's policy and message are in the blueprint"; pass
change_says() { # change_says ACTION USER-JSON MODEL-JSON HTTP-JSON [RECENT] -> notify|quiet, then the message when notified
    python3 - "$1" "$2" "$3" "$4" "${5:-0}" "$pexpr" "$mexpr" <<'PY'
import sys, json, types, datetime
action, user, model, http, recent, pexpr, mexpr = sys.argv[1], json.loads(sys.argv[2]), json.loads(sys.argv[3]), json.loads(sys.argv[4]), sys.argv[5] == "1", sys.argv[6], sys.argv[7]
ctx = {"model": model}
if http: ctx["http_request"] = http
ev = types.SimpleNamespace(action=action, user=user, context=ctx, client_ip="192.168.10.103", created=datetime.datetime(2026, 12, 8, 3, 34))
asked = []
class EvQ:
    def __init__(s, kw): s.kw = kw
    def exists(s): asked.append(s.kw); return recent
mods = {"authentik": types.ModuleType("authentik"), "authentik.events": types.ModuleType("authentik.events"), "authentik.events.models": types.ModuleType("authentik.events.models")}
mods["authentik.events.models"].Event = type("E", (), {"objects": types.SimpleNamespace(filter=lambda **kw: EvQ(kw))})
sys.modules.update(mods)
env = {"request": types.SimpleNamespace(context={"event": ev})}
exec("def _f():\n" + "\n".join("    " + l for l in pexpr.splitlines()), env)
if not env["_f"]():
    print("quiet"); sys.exit(0)
assert asked and asked[0]["user__pk"] == user.get("pk") and asked[0]["context__model__pk"] == model.get("pk"), asked
menv = {"notification": types.SimpleNamespace(event=ev)}
exec("def _m():\n" + "\n".join("    " + l for l in mexpr.splitlines()), menv)
msg = menv["_m"]()
assert msg["tag"] == "ops" and msg["type"] == "info", msg
print("notify"); print(msg["body"])
PY
}
RULE='{"pk":"9","app":"authentik_events","name":"mediastack-jellyfin-lockout","model_name":"notificationrule"}'
GROUP='{"pk":"6","app":"authentik_core","name":"admin","model_name":"group"}'
BROWSER='{"path":"/api/v3/events/rules/9/","method":"PUT","user_agent":"Mozilla/5.0 (Windows NT 10.0) Firefox/161.0"}'
out=$(change_says model_updated '{"pk":11,"username":"robin"}' "$RULE" "$BROWSER")
[[ "$out" == notify$'\n'"robin changed notificationrule 'mediastack-jellyfin-lockout' in the portal's admin screens (from 192.168.10.103)."* ]] \
    || fail_ "a person's edit in the screens: told, who, what, from where (the spike's browser save): $out"; pass
[[ "$(change_says model_updated '{"pk":1,"username":"akadmin"}' "$RULE" '{"path":"/api/v3/events/rules/9/","method":"PATCH","user_agent":"mediastack/script"}')" == quiet ]] \
    || fail_ "mediastack's own calls (its agent): quiet"; pass
[[ "$(change_says model_updated '{"pk":1,"username":"akadmin"}' "$RULE" "$BROWSER")" == notify* ]] \
    || fail_ "akadmin in a browser is a person, not the script: told"; pass
[[ "$(change_says model_updated '{"pk":1,"username":"akadmin"}' "$RULE" '{}')" == quiet ]] || fail_ "authentik's own work (a blueprint applied, a task: no request): quiet"; pass
[[ "$(change_says model_created '{"pk":20,"username":"newbie"}' '{"pk":20,"app":"authentik_core","name":"newbie","model_name":"user"}' '{"path":"/api/v3/flows/executor/mediastack-enrollment/","user_agent":"Mozilla/5.0"}')" == quiet ]] \
    || fail_ "someone signing up (the flow executor): quiet"; pass
[[ "$(change_says model_updated '{"pk":11,"username":"robin"}' '{"pk":11,"app":"authentik_core","name":"robin","model_name":"user"}' "$BROWSER")" == quiet ]] \
    || fail_ "a person's own account: quiet"; pass
[[ "$(change_says model_created '{"pk":11,"username":"robin"}' '{"pk":"t","app":"authentik_core","name":"phone","model_name":"token"}' "$BROWSER")" == quiet ]] \
    || fail_ "an app password (a token): quiet"; pass
[[ "$(change_says model_created '{"pk":10,"username":"tester"}' '{"pk":"r","app":"authentik_rbac","name":"ak-managed-role--user-10","model_name":"role"}' '{"path":"/api/v3/core/tokens/","method":"POST","user_agent":"Mozilla/5.0"}')" == quiet ]] \
    || fail_ "the role authentik makes for a person's first app password (ak-managed-role--): quiet"; pass
[[ "$(change_says model_created '{"pk":11,"username":"robin"}' '{"pk":"r2","app":"authentik_rbac","name":"editors","model_name":"role"}' "$BROWSER")" == notify* ]] \
    || fail_ "a role a person adds in the screens: still told"; pass
[[ "$(change_says model_updated '{"pk":3,"username":"ak-outpost-abc"}' '{"pk":"o","app":"authentik_outposts","name":"ldap","model_name":"outpost"}' '{"path":"/api/v3/outposts/instances/o/","user_agent":"goauthentik.io/outpost/2026.8"}')" == quiet ]] \
    || fail_ "authentik's outposts: quiet"; pass
[[ "$(change_says model_updated '{"pk":11,"username":"robin"}' "$RULE" "$BROWSER" 1)" == quiet ]] \
    || fail_ "the same person and object in the last 10 minutes: one message, not one per save"; pass
out=$(change_says model_updated '{"pk":11,"username":"robin"}' "$GROUP" '{"path":"/api/v3/core/groups/6/add_user/","method":"POST","user_agent":"Mozilla/5.0"}')
[[ "$out" == *"A group changed by hand ends nobody's portal session"* ]] || fail_ "a group changed by hand: says it ended no session (access does): $out"; pass
[[ "$(change_says login '{"pk":11,"username":"robin"}' '{}' "$BROWSER")" == quiet ]] || fail_ "anything but a change (a sign-in): quiet"; pass

# ---- tiers: .env's <SVC>_TIER over the service's mediastack.tier label over its kind ----
tr_() { ( E=$2 L=$3 G=$4; env_get() { [[ "$1" == "$(uvar "$S")_TIER" ]] && echo "$E"; return 0; }
          svc_label() { case "$2" in mediastack.tier) echo "$L" ;; mediastack.auth.group) echo "$G" ;; esac; return 0; }
          S=$1; svc_tier "$1" ) }
[[ "$(tr_ sonarr '' '' '')" == admin && "$(tr_ navidrome '' '' frontend)" == frontend ]] || fail_ "a tool is admin, a household gate's app frontend, by default"; pass
[[ "$(tr_ sonarr '' frontend '')" == frontend ]] || fail_ "a service's label sets its default tier"; pass
[[ "$(tr_ sonarr-anime frontend '' '')" == frontend && "$(tr_ navidrome admin '' frontend)" == admin ]] || fail_ ".env's <SVC>_TIER wins (a hyphenated name too)"; pass

# ---- access: list, one person, tier moves (docs/design-access.md decision 8) ----
AP='{"results":[
 {"pk":1,"username":"alice","type":"internal","is_active":true,"groups_obj":[{"name":"admin"}]},
 {"pk":2,"username":"bob","type":"internal","is_active":true,"groups_obj":[{"name":"frontend"}]},
 {"pk":3,"username":"carol","type":"internal","is_active":true,"groups_obj":[{"name":"frontend"},{"name":"app-sonarr"}]},
 {"pk":4,"username":"dave","type":"internal","is_active":false,"groups_obj":[]},
 {"pk":5,"username":"erin","type":"internal","is_active":true,"groups_obj":[{"name":"frontend"},{"name":"admin"}]},
 {"pk":6,"username":"fay","type":"internal","is_active":true,"groups_obj":[{"name":"frontend"},{"name":"app-navidrome"}]},
 {"pk":7,"username":"bot","type":"service_account","is_active":true,"groups_obj":[]},
 {"pk":8,"username":"gina","type":"internal","is_active":true,"groups_obj":[{"name":"frontend"},{"name":"admin"},{"name":"authentik Admins"}]}]}'
acc() { # acc FUNCTION ARGS... -> its output and rc; .env in $T/aenv, calls in $T/acalls
    ( signin_people() { echo "$AP"; }
      authentik_gate_apps() { printf '%s\n' sonarr navidrome; }
      authentik_native_ruled() { echo jellyfin; }   # signs people in itself, under the rule (its tier label)
      people_follow_now() { echo "follow $1" >> "$T/acalls"; }
      people_apps() { printf '%s\n' audiobookshelf jellyfin kavita navidrome; }
      svc_url() { echo "https://$1.x"; }
      svc_label() { case "$1:$2" in navidrome:mediastack.auth.group|jellyfin:mediastack.tier) echo frontend ;; esac; return 0; }
      env_get() { awk -F= -v k="$1" '$1==k{print substr($0, index($0,"=")+1)}' "$T/aenv"; }
      env_set() { env_del "$1"; echo "$1=$2" >> "$T/aenv"; echo "env_set $1=$2" >> "$T/acalls"; }
      env_del() { awk -F= -v k="$1" '$1!=k' "$T/aenv" > "$T/aenv.n"; mv "$T/aenv.n" "$T/aenv"; echo "env_del $1" >> "$T/acalls"; }
      wire_authentik_cards() { echo "wire cards (sonarr $(svc_tier sonarr), navidrome $(svc_tier navidrome))" >> "$T/acalls"; (( ${WFAIL:-0} )) && WIRE_FAILS=1; return 0; }
      ak_api() { echo "$1 $2" >> "$T/acalls"; echo "{\"deleted\":${DEL:-3}}"; }
      signin_app_group_ready() { [[ -z "${NOTREADY:-}" ]] || { echo "the group app-$1 does not exist yet"; return 1; }; }
      signin_group_change() { echo "group $1 $2 $3" >> "$T/acalls"; [[ -z "${GCFAIL:-}" ]] || { echo "refused"; return 1; }; }
      signin_supergroup() { [[ -z "${SGFAIL:-}" ]] || { echo "authentik has 2 superuser groups (a, b) — which one is meant is not guessed; keep one"; return 1; }; echo "authentik Admins"; }
      confirm() { echo "asked: $1" >> "$T/acalls"; [[ "${ANS:-n}" == y ]]; }
      warn() { echo "WARN $*"; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }
      rc=0; ( "$@" ) 2>&1 || rc=$?; echo "rc=$rc" )
}
: > "$T/aenv"; rm -f "$T/acalls"
o=$(acc access_list)
grep -qE '^sonarr +admin +carol +https://sonarr.x$' <<<"$o" && grep -qE '^navidrome +frontend +fay +https://navidrome.x$' <<<"$o" \
    || fail_ "access list: each app's tier, who has it on its own, its address: $o"; pass
[[ "$(acc access_list_user alice | grep -cE '^(sonarr|navidrome) +admin ')" == 2 ]] || fail_ "an admin may open every app: $(acc access_list_user alice)"; pass
o=$(acc access_list_user CAROL)
grep -qE '^sonarr +given on its own \(app-sonarr\)' <<<"$o" && grep -qE '^navidrome +frontend \(its tier\)' <<<"$o" \
    || fail_ "carol (any case): sonarr given on its own, navidrome by her tier: $o"; pass
o=$(acc access_list_user bob); grep -qE '^navidrome ' <<<"$o" && ! grep -qE '^sonarr ' <<<"$o" && ! grep -q 'may open none' <<<"$o" \
    || fail_ "bob: navidrome only — and not also told he may open none (seen live): $o"; pass
o=$(acc access_list_user dave); grep -q 'may open none' <<<"$o" && grep -q "account is off" <<<"$o" && ! grep -q '^APP' <<<"$o" \
    || fail_ "dave: nothing (no empty table), and his account is off: $o"; pass
o=$(acc access_list_user nobody); grep -q "the portal has no user 'nobody'" <<<"$o" && grep -q 'rc=1' <<<"$o" || fail_ "an unknown name stops: $o"; pass
# Seerr follows Jellyfin's rule: whoever may open Jellyfin is shown it (missing from the list on the test box, Dec 2026)
o=$(svc_enabled() { [[ "$1" == seerr ]]; }; acc access_list_user alice)
grep -qE '^jellyfin ' <<<"$o" && grep -qE "^seerr +through Jellyfin \(it follows Jellyfin's rule\) +https://seerr.x$" <<<"$o" || fail_ "seerr beside Jellyfin, why: $o"; pass
o=$(svc_enabled() { [[ "$1" == seerr ]]; }; acc access_list_user dave); ! grep -q '^seerr' <<<"$o" || fail_ "no Jellyfin, no seerr: $o"; pass
o=$(acc access_list_user alice); ! grep -q '^seerr' <<<"$o" || fail_ "seerr off: not listed: $o"; pass
# tier: the checks before anything changes
o=$(acc access_tier sonarr everyone); grep -q "frontend (the household and its admins) or admin" <<<"$o" && grep -q rc=1 <<<"$o" || fail_ "an unknown tier stops: $o"; pass
o=$(acc access_tier kavita admin); grep -q "not an app access covers — those are: sonarr navidrome jellyfin" <<<"$o" || fail_ "an app access does not cover stops, those it covers named: $o"; pass
o=$(acc access_tier sonarr admin); grep -q "sonarr is admin already" <<<"$o" && [[ ! -f "$T/acalls" ]] || fail_ "already there: nothing done: $o"; pass
# to frontend: warned and asked; no means nothing changes
o=$(acc access_tier sonarr frontend); grep -q "nothing changed: sonarr stays admin" <<<"$o" && ! grep -q 'env_set\|wire' "$T/acalls" \
    || fail_ "opening a tool to the household asks first; no changes nothing: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(ANS=y acc access_tier sonarr frontend)
grep -qx 'env_set SONARR_TIER=frontend' "$T/acalls" && grep -qx 'wire cards (sonarr frontend, navidrome frontend)' "$T/acalls" \
    && ! grep -q bulk_delete "$T/acalls" && grep -q 'OK access: sonarr is frontend now' <<<"$o" \
    || fail_ "yes: kept in .env (it differs from the default), the rule applied, nobody signed out: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(acc access_tier sonarr admin --yes)
grep -qx 'env_del SONARR_TIER' "$T/acalls" || fail_ "back to its default: the .env line goes: $(cat "$T/acalls")"; pass
# to admin: who loses it (the household, not admins, not those given it) signed out
rm -f "$T/acalls"; : > "$T/aenv"; o=$(acc access_tier navidrome admin)
grep -qx 'env_set NAVIDROME_TIER=admin' "$T/acalls" && grep -qx 'DELETE /core/authenticated_sessions/bulk_delete/?user_pks=2&user_pks=3' "$T/acalls" \
    && grep -q '2 of the household lost it (bob,carol); their portal sessions ended (3)' <<<"$o" && ! grep -q asked "$T/acalls" \
    || fail_ "navidrome to admin: no question, bob and carol signed out of the portal, alice and erin (an admin, in both groups) and fay (granted) kept: $o $(cat "$T/acalls")"; pass
b=$(grep -n '^wire cards' "$T/acalls" | cut -d: -f1); d=$(grep -n bulk_delete "$T/acalls" | cut -d: -f1)
(( b < d )) || fail_ "the rule first, then the sessions (a new sign-in must already hear no)"; pass
rm -f "$T/acalls"; : > "$T/aenv"; o=$(WFAIL=1 acc access_tier navidrome admin)
grep -q "navidrome's rule did not take" <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q bulk_delete "$T/acalls" \
    || fail_ "the rule refused: stop, say so, nobody signed out: $o"; pass
rm -f "$T/acalls"; : > "$T/aenv"; o=$(DEL=0 acc access_tier navidrome admin)
grep -q '2 of the household lost it (bob,carol); no portal session of theirs was open' <<<"$o" \
    || fail_ "nobody's session was open: said so, not 'ended (0)': $o"; pass
: > "$T/aenv"
# grant: into app-<svc>, the person saved (their dashboard follows) — no session to end
rm -f "$T/acalls"; o=$(acc access_grant BOB sonarr)
grep -qx 'group add 2 app-sonarr' "$T/acalls" && grep -q 'OK access: bob can now open sonarr (granted)' <<<"$o" && ! grep -q bulk_delete "$T/acalls" \
    || fail_ "grant: bob (any case) into app-sonarr, said so, nobody signed out: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(acc access_grant carol sonarr); grep -q 'carol has sonarr granted already' <<<"$o" && [[ ! -f "$T/acalls" ]] \
    || fail_ "granted already: nothing done: $o"; pass
o=$(acc access_grant bob navidrome); grep -q 'they could already open it through frontend (its tier); the grant keeps it if that changes' <<<"$o" \
    || fail_ "a grant beside the tier: made, and said what it adds: $o"; pass
o=$(acc access_grant dave sonarr); grep -q "dave's portal account is off" <<<"$o" && grep -q rc=0 <<<"$o" || fail_ "a grant to an account that is off: made, and warned: $o"; pass
for a in "bot sonarr:is not a person's account" "bob kavita:not an app access covers" "nobody sonarr:the portal has no user 'nobody'" "bob:usage: access grant"; do
    rm -f "$T/acalls"; read -ra w <<<"${a%%:*}"; o=$(acc access_grant "${w[@]}")
    grep -q "${a#*:}" <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q '^group' "$T/acalls" 2>/dev/null || fail_ "grant ${a%%:*}: stops (${a#*:}), nothing changed: $o"; pass
done
rm -f "$T/acalls"; o=$(NOTREADY=1 acc access_grant bob sonarr)
grep -q 'the group app-sonarr does not exist yet — ./mediastack.sh wire authentik makes it' <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q '^group' "$T/acalls" 2>/dev/null \
    || fail_ "the app's group or its card's rule missing: stop before changing anyone: $o"; pass
o=$(GCFAIL=1 acc access_grant bob sonarr); grep -q 'authentik did not grant bob sonarr: refused' <<<"$o" && grep -q rc=1 <<<"$o" || fail_ "a refused grant stops, authentik's answer shown: $o"; pass
# revoke: out of app-<svc>; when that takes the app away, their portal sessions end — after the change
rm -f "$T/acalls"; o=$(acc access_revoke carol sonarr)
grep -qx 'group remove 3 app-sonarr' "$T/acalls" && grep -qx 'DELETE /core/authenticated_sessions/bulk_delete/?user_pks=3' "$T/acalls" \
    && grep -q 'carol can no longer open sonarr — their portal sessions ended (3)' <<<"$o" \
    || fail_ "revoke: carol out of app-sonarr, her portal sessions ended: $o $(cat "$T/acalls")"; pass
[[ "$(grep -n '^group remove' "$T/acalls" | cut -d: -f1)" -lt "$(grep -n bulk_delete "$T/acalls" | cut -d: -f1)" ]] \
    || fail_ "the group first, then the sessions (a new sign-in must already hear no)"; pass
o=$(DEL=0 acc access_revoke carol sonarr); grep -q 'no portal session of theirs was open' <<<"$o" || fail_ "revoke, no session open: said so: $o"; pass
rm -f "$T/acalls"; o=$(acc access_revoke fay navidrome)
grep -qx 'group remove 6 app-navidrome' "$T/acalls" && ! grep -q bulk_delete "$T/acalls" && grep -q 'still open it through frontend (its tier)' <<<"$o" \
    || fail_ "a grant beside the tier: removed, nobody signed out, told they keep it: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(acc access_revoke bob sonarr); grep -q 'bob has no grant of sonarr — nothing to take away' <<<"$o" && grep -q rc=0 <<<"$o" && [[ ! -f "$T/acalls" ]] \
    || fail_ "no grant: nothing done: $o"; pass
o=$(acc access_revoke alice sonarr); grep -q "alice opens sonarr as one of 'admin', not by a grant — ./mediastack.sh access admin alice off" <<<"$o" && grep -q rc=1 <<<"$o" \
    || fail_ "an admin: refused, and said how: $o"; pass
o=$(acc access_revoke bob navidrome); grep -q 'through its tier (frontend), not by a grant — for admins only: ./mediastack.sh access tier navidrome admin' <<<"$o" && grep -q rc=1 <<<"$o" \
    || fail_ "the household's tier: refused, and said how: $o"; pass
rm -f "$T/acalls"; o=$(GCFAIL=1 acc access_revoke carol sonarr); grep -q 'authentik did not take sonarr from carol' <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q bulk_delete "$T/acalls" \
    || fail_ "a refused revoke stops before ending anyone's session: $o"; pass

# admin: into or out of the portal's admin group; the apps with accounts of their own follow, losing it ends portal sessions
rm -f "$T/acalls"; o=$(acc access_admin BOB on)
grep -qx 'group add 2 admin' "$T/acalls" && ! grep -q bulk_delete "$T/acalls" && grep -q 'OK access: bob is an admin — every app behind the gate' <<<"$o" \
    && [[ "$(grep '^follow' "$T/acalls" | paste -sd' ' -)" == "follow audiobookshelf follow jellyfin follow kavita follow navidrome" ]] \
    || fail_ "admin on: bob (any case) into admin, nobody signed out, every app with accounts of its own follows: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(acc access_admin alice on); grep -q 'alice is an admin already' <<<"$o" && grep -q rc=0 <<<"$o" && [[ ! -f "$T/acalls" ]] \
    || fail_ "admin on, an admin already: nothing done: $o"; pass
o=$(acc access_admin dave on); grep -q "dave's portal account is off" <<<"$o" && grep -q rc=0 <<<"$o" || fail_ "admin on, an account that is off: made, and warned: $o"; pass
rm -f "$T/acalls"; o=$(acc access_admin erin off)
grep -qx 'group remove 5 admin' "$T/acalls" && grep -qx 'DELETE /core/authenticated_sessions/bulk_delete/?user_pks=5' "$T/acalls" \
    && grep -q 'erin is no longer an admin — their portal sessions ended (3), so their next visit asks again; what they keep: ./mediastack.sh access list erin' <<<"$o" \
    && [[ "$(grep -c '^follow' "$T/acalls")" == 4 ]] \
    || fail_ "admin off: erin out of admin, her portal sessions ended, the apps follow: $o $(cat "$T/acalls")"; pass
g=$(grep -n '^group remove' "$T/acalls" | cut -d: -f1); d=$(grep -n bulk_delete "$T/acalls" | cut -d: -f1); f=$(grep -n '^follow' "$T/acalls" | sed -n 1p | cut -d: -f1)
(( g < d && d < f )) || fail_ "admin off: the group first, then the sessions, then the apps"; pass
o=$(DEL=0 acc access_admin erin off); grep -q 'no portal session of theirs was open' <<<"$o" || fail_ "admin off, no session open: said so: $o"; pass
rm -f "$T/acalls"; o=$(acc access_admin bob off); grep -q 'bob is not an admin — nothing to take away' <<<"$o" && grep -q rc=0 <<<"$o" && [[ ! -f "$T/acalls" ]] \
    || fail_ "admin off, not an admin: nothing done: $o"; pass
rm -f "$T/acalls"; o=$(GCFAIL=1 acc access_admin erin off); grep -q "authentik did not take erin out of 'admin': refused" <<<"$o" && grep -q rc=1 <<<"$o" \
    && ! grep -q bulk_delete "$T/acalls" && ! grep -q '^follow' "$T/acalls" \
    || fail_ "admin off refused: stop before ending sessions or following: $o"; pass
AKP='{"results":[{"pk":9,"username":"akadmin","type":"internal","is_active":true,"groups_obj":[{"name":"admin"}]}]}'
rm -f "$T/acalls"; o=$(AP=$AKP acc access_admin akadmin off); grep -q "akadmin is authentik's own superuser and stays an admin" <<<"$o" && grep -q rc=1 <<<"$o" && [[ ! -f "$T/acalls" ]] \
    || fail_ "akadmin: refused, kept as it is: $o"; pass
for a in "bot on:is not a person's account" "bob yes:access admin: 'yes' — on or off" "nobody on:the portal has no user 'nobody'" "bob:usage: access admin"; do
    rm -f "$T/acalls"; read -ra w <<<"${a%%:*}"; o=$(acc access_admin "${w[@]}")
    grep -q "${a#*:}" <<<"$o" && grep -q rc=1 <<<"$o" && [[ ! -f "$T/acalls" ]] || fail_ "admin ${a%%:*}: stops (${a#*:}), nothing changed: $o"; pass
done

# admin off also takes authentik's superuser group: nobody keeps it after losing admin
rm -f "$T/acalls"; o=$(acc access_admin gina off)
[[ "$(grep -E '^(group|DELETE)' "$T/acalls" | paste -sd'|' -)" == "group remove 8 authentik Admins|group remove 8 admin|DELETE /core/authenticated_sessions/bulk_delete/?user_pks=8" ]] \
    && grep -q "gina no longer manages the portal ('authentik Admins')" <<<"$o" \
    || fail_ "admin off, a portal manager: out of the superuser group, then admin, then signed out: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(SGFAIL=1 acc access_admin erin off); grep -q "nothing changed: whether erin manages the portal is unknown" <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q '^group' "$T/acalls" 2>/dev/null \
    || fail_ "admin off, the superuser group not found: stop before changing anything: $o"; pass
o=$(acc access_list_user gina); grep -q "gina also manages the portal itself ('authentik Admins'" <<<"$o" || fail_ "access list <user>: says who manages the portal: $o"; pass
o=$(acc access_list_user erin); ! grep -q 'manages the portal' <<<"$o" || fail_ "access list <user>: an admin who does not manage the portal is not said to: $o"; pass
# portal: authentik's own superuser group, a separate choice, for an admin only
rm -f "$T/acalls"; o=$(acc access_portal erin on)
grep -q 'asked: Let erin manage the portal?' "$T/acalls" && ! grep -q '^group' "$T/acalls" && grep -q 'nothing changed: erin does not manage the portal' <<<"$o" \
    && grep -q 'WARN access: erin gets authentik.s admin screens' <<<"$o" \
    || fail_ "portal on: warned and asked; no changes nothing: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(ANS=y acc access_portal ERIN on)
grep -qx 'group add 5 authentik Admins' "$T/acalls" && ! grep -q bulk_delete "$T/acalls" && grep -q 'OK access: erin manages the portal' <<<"$o" \
    || fail_ "portal on, yes: erin (any case) into the superuser group, nobody signed out: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(acc access_portal erin on --yes); ! grep -q asked "$T/acalls" && grep -qx 'group add 5 authentik Admins' "$T/acalls" || fail_ "portal on --yes: no question: $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(acc access_portal gina on); grep -q "gina manages the portal already ('authentik Admins')" <<<"$o" && [[ ! -f "$T/acalls" ]] || fail_ "portal on, already: nothing done: $o"; pass
rm -f "$T/acalls"; o=$(ANS=y acc access_portal bob on); grep -q "bob is not an admin — the portal's management goes only to an admin: ./mediastack.sh access admin bob on" <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q '^group\|asked' "$T/acalls" 2>/dev/null \
    || fail_ "portal on, not an admin: refused before asking, said how: $o"; pass
rm -f "$T/acalls"; o=$(acc access_portal gina off)
grep -qx 'group remove 8 authentik Admins' "$T/acalls" && grep -qx 'DELETE /core/authenticated_sessions/bulk_delete/?user_pks=8' "$T/acalls" && ! grep -q 'group remove 8 admin' "$T/acalls" \
    && grep -q 'gina no longer manages the portal — their portal sessions ended (3), so their next visit asks again; they stay an admin' <<<"$o" \
    || fail_ "portal off: out of the superuser group, signed out, still an admin: $o $(cat "$T/acalls")"; pass
rm -f "$T/acalls"; o=$(acc access_portal erin off); grep -q 'erin does not manage the portal — nothing to take away' <<<"$o" && grep -q rc=0 <<<"$o" && [[ ! -f "$T/acalls" ]] \
    || fail_ "portal off, not a manager: nothing done: $o"; pass
rm -f "$T/acalls"; o=$(GCFAIL=1 acc access_portal gina off); grep -q "authentik did not take gina out of 'authentik Admins': refused" <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q bulk_delete "$T/acalls" \
    || fail_ "portal off refused: stop before ending sessions: $o"; pass
rm -f "$T/acalls"; o=$(SGFAIL=1 ANS=y acc access_portal erin on); grep -q 'authentik has 2 superuser groups (a, b)' <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q '^group' "$T/acalls" 2>/dev/null \
    || fail_ "portal, the superuser group not found: stop, say why: $o"; pass
o=$(AP=$AKP acc access_portal akadmin off); grep -q "akadmin is authentik's own superuser and stays one" <<<"$o" && grep -q rc=1 <<<"$o" || fail_ "portal, akadmin: refused: $o"; pass
for a in "bot on:is not a person's account" "erin maybe:access portal: 'maybe' — on or off" "nobody on:the portal has no user 'nobody'" "erin:usage: access portal" "erin on --force:Unknown access portal arg '--force'"; do
    rm -f "$T/acalls"; read -ra w <<<"${a%%:*}"; o=$(ANS=y acc access_portal "${w[@]}")
    grep -q "${a#*:}" <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q '^group' "$T/acalls" 2>/dev/null || fail_ "portal ${a%%:*}: stops (${a#*:}), nothing changed: $o"; pass
done

# Jellyfin signs people in itself (slice B): no portal session decides it —
# its own switch does, through its accounts' follow, after the rule changed
: > "$T/aenv"; o=$(acc access_list)
grep -qE '^jellyfin +frontend +- +https://jellyfin.x$' <<<"$o" && grep -q 'Seerr signs people in through Jellyfin and follows its rule (./mediastack.sh users)' <<<"$o" \
    || fail_ "access list: Jellyfin with its tier; Seerr said to follow it: $o"; pass
rm -f "$T/acalls"; o=$(acc access_tier jellyfin admin)
grep -qx 'env_set JELLYFIN_TIER=admin' "$T/acalls" && ! grep -q bulk_delete "$T/acalls" && grep -qx 'follow jellyfin' "$T/acalls" \
    && grep -q 'OK access: jellyfin is admin-only — 3 of the household lost it (bob,carol,fay)$' <<<"$o" \
    || fail_ "jellyfin to admin: no portal session ended, its accounts follow (they turn its own switch): $o $(cat "$T/acalls")"; pass
b=$(grep -n '^wire cards' "$T/acalls" | cut -d: -f1); d=$(grep -n '^follow jellyfin' "$T/acalls" | cut -d: -f1)
(( b < d )) || fail_ "the rule first, then the accounts"; pass
: > "$T/aenv"; rm -f "$T/acalls"; o=$(acc access_grant bob jellyfin)
grep -qx 'group add 2 app-jellyfin' "$T/acalls" && grep -qx 'follow jellyfin' "$T/acalls" || fail_ "grant jellyfin: into app-jellyfin, then its accounts follow (back on, if the stack turned them off): $o"; pass
rm -f "$T/acalls"; o=$(acc access_revoke carol jellyfin); grep -q "carol opens jellyfin through its tier (frontend), not by a grant" <<<"$o" && ! grep -q '^follow' "$T/acalls" 2>/dev/null \
    || fail_ "revoke where the tier gives it: refused, said how, nothing followed: $o"; pass
AP=${AP/'{"name":"app-sonarr"}'/'{"name":"app-sonarr"},{"name":"app-jellyfin"}'}; echo 'JELLYFIN_TIER=admin' > "$T/aenv"
rm -f "$T/acalls"; o=$(acc access_revoke carol jellyfin)
grep -qx 'group remove 3 app-jellyfin' "$T/acalls" && ! grep -q bulk_delete "$T/acalls" && grep -qx 'follow jellyfin' "$T/acalls" \
    && grep -q 'OK access: carol can no longer open jellyfin$' <<<"$o" \
    || fail_ "revoke jellyfin: out of app-jellyfin, no portal session ended, its accounts follow: $o $(cat "$T/acalls")"; pass
: > "$T/aenv"

# ---- signin_group_change: the membership changed, read back, then the person saved ----
gc() { # gc add|remove USER GROUP -> rc and the calls; HAS: what the read-back shows
    ( ak_api() { echo "$1 $2 ${3:-}" >> "$T/gcalls"
        case "$1 $2" in
          "GET /core/groups/?search=app-sonarr") echo '{"results":[{"name":"app-sonarr","pk":"g-s"},{"name":"app-sonarr-anime","pk":"g-sa"}]}' ;;
          "GET /core/groups/?search="*) echo '{"results":[]}' ;;
          "POST /core/groups/"*) [[ -z "${REF:-}" ]] || { echo '{"detail":"no"}'; return 1; }; echo '' ;;
          "GET /core/users/2/") echo "{\"pk\":2,\"name\":\"Bob B\",\"groups_obj\":[${HAS:-}]}" ;;
          "PATCH /core/users/2/") echo '{}' ;;
        esac; }
      rm -f "$T/gcalls"; rc=0; signin_group_change "$@" || rc=$?; echo "rc=$rc" )
}
o=$(HAS='{"name":"app-sonarr"}' gc add 2 app-sonarr)
[[ "$o" == rc=0 ]] && grep -qx 'POST /core/groups/g-s/add_user/ {"pk":2}' "$T/gcalls" && grep -qx 'PATCH /core/users/2/ {"name":"Bob B"}' "$T/gcalls" \
    || fail_ "add: the exact group (not a lookalike), read back, then the person saved as they are: $o $(cat "$T/gcalls")"; pass
o=$(HAS='' gc remove 2 app-sonarr); [[ "$o" == rc=0 ]] && grep -q '^POST /core/groups/g-s/remove_user/' "$T/gcalls" || fail_ "remove: read back gone: $o"; pass
o=$(HAS='' gc add 2 app-sonarr); grep -q 'their groups did not change' <<<"$o" && grep -q rc=1 <<<"$o" && ! grep -q '^PATCH' "$T/gcalls" \
    || fail_ "authentik said yes but nothing changed: a failure, not assumed: $o"; pass
o=$(REF=1 gc add 2 app-sonarr); grep -q '"detail":"no"' <<<"$o" && grep -q rc=1 <<<"$o" || fail_ "refused: authentik's answer shown: $o"; pass
o=$(gc add 2 app-nothing); grep -q "there is no group 'app-nothing'" <<<"$o" && ! grep -q '^POST' "$T/gcalls" || fail_ "no such group: stop before writing: $o"; pass
o=$( ( ak_api() { echo "$1 $2" >> "$T/gcalls"; echo '{"results":[{"name":"authentik Admins","pk":"g-ak"}]}'; }; rm -f "$T/gcalls"; ak_group_pk "authentik Admins" ) )
[[ "$o" == g-ak ]] && grep -qx 'GET /core/groups/?search=authentik%20Admins' "$T/gcalls" || fail_ "a group name with a space is sent encoded: $o $(cat "$T/gcalls")"; pass

# ---- signin_supergroup: authentik's own superuser group, by its flag, exactly one ----
sgq() { ( ak_api() { echo "$1 $2" >> "$T/sgcalls"; [[ -z "${SGREF:-}" ]] || { echo '{"detail":"no"}'; return 1; }; echo "$SGR"; }
          rm -f "$T/sgcalls"; rc=0; signin_supergroup || rc=$?; echo "rc=$rc" ); }
o=$(SGR='{"results":[{"name":"authentik Admins","is_superuser":true}]}' sgq)
[[ "$o" == $'authentik Admins\nrc=0' ]] && grep -qx 'GET /core/groups/?is_superuser=true&page=1&page_size=100' "$T/sgcalls" || fail_ "one superuser group: its name, asked by its flag: $o"; pass
o=$(SGR='{"results":[{"name":"admin","is_superuser":false},{"name":"frontend","is_superuser":false},{"name":"authentik Admins","is_superuser":true}]}' sgq)
[[ "$o" == $'authentik Admins\nrc=0' ]] || fail_ "the filter ignored: a plain group never passes for the superuser one: $o"; pass
o=$(SGR='{"results":[{"name":"admin","is_superuser":false}]}' sgq); grep -q 'authentik has no superuser group' <<<"$o" && grep -q rc=1 <<<"$o" || fail_ "none: said so: $o"; pass
o=$(SGR='{"results":[{"name":"authentik Admins","is_superuser":true},{"name":"ops","is_superuser":true}]}' sgq)
grep -q 'authentik has 2 superuser groups (authentik Admins, ops) — which one is meant is not guessed' <<<"$o" && grep -q rc=1 <<<"$o" || fail_ "two: not guessed: $o"; pass
o=$(SGREF=1 SGR='' sgq); grep -q "authentik's groups are unreadable" <<<"$o" && grep -q rc=1 <<<"$o" || fail_ "unreadable: said so: $o"; pass

# ---- ak_card: AK_CARDS_QUIET=1 reports only a card that changed (access tier) ----
kc() { # kc QUIET URL -> ak_card's output for a card whose stored address is https://s.x, its group bound
    ( AK_CARDS_QUIET=$1 WIRE_DRY=0
      ak_api() { case "$1 $2" in "GET /policies/bindings/"*) echo '{"results":[{"group":"g1"}]}' ;; *) echo '{"pk":"a1"}' ;; esac; }
      ok() { echo "OK $*"; }; info() { :; }
      ak_card '{"results":[{"slug":"mediastack-app-s","pk":"a1","meta_launch_url":"https://s.x","provider":5,"group":"Media"}]}' \
          mediastack-app-s s "$2" d Media 5 g1 )
}
[[ -z "$(kc 1 https://s.x)" ]] || fail_ "quiet: an unchanged card says nothing: $(kc 1 https://s.x)"; pass
[[ "$(kc 1 https://new.x)" == "OK authentik: s card (Media)" ]] || fail_ "quiet: a changed card is reported: $(kc 1 https://new.x)"; pass
[[ "$(kc 0 https://s.x)" == "OK authentik: s card (Media)" ]] || fail_ "wire: every card reported, as before: $(kc 0 https://s.x)"; pass
: > "$T/aenv"

# ---- doctor: each gated app on a gate of its own; a card with a gate and no rule fails ----
gd() { # gd OUTPOST-PROVIDERS-JSON APPS-JSON UNBOUND-PK -> doctor's lines
    ( OP=$1 APPS=$2 UNB=$3
      authentik_gated() { echo sonarr; }; authentik_household() { echo navidrome; echo jellyfin; }
      svc_label() { [[ "$1:$2" == navidrome:mediastack.auth.group ]] && echo frontend; return 0; }
      ok() { echo "OK $*"; }; warn() { echo "WARN $*"; }; d_fail() { echo "FAIL $1"; }
      ak_api() { case "$1 $2" in
          "GET /outposts/instances/"*) echo "{\"results\":[{\"providers\":$OP}]}" ;;
          "GET /core/applications/"*) echo "$APPS" ;;
          # every rule in one listing (one page): a rule for each card but UNB's
          "GET /policies/bindings/?page=1&page_size=100") jq -cn --arg u "$UNB" '{results: [("a-s","a-n","a-j") | select(. != $u) | {target: ., group: "g"}]}' ;;
          "GET /policies/bindings/?target="*) echo "a call per card: $2" >&2; return 1 ;;
        esac; }
      authentik_app_gates_doctor )
}
GA='{"results":[{"slug":"mediastack-app-sonarr","pk":"a-s","provider":50},{"slug":"mediastack-app-navidrome","pk":"a-n","provider":42},{"slug":"mediastack-app-jellyfin","pk":"a-j"}]}'
[[ "$(gd '[6,50,42]' "$GA" none)" == "OK authentik: every gated app has a gate of its own, its card saying who may open it" ]] \
    || fail_ "doctor: every gated app on its own gate: $(gd '[6,50,42]' "$GA" none)"; pass
[[ "$(gd '[6,50]' "$GA" none)" == "FAIL authentik: not on a gate of their own: navidrome" ]] \
    || fail_ "doctor: a gate missing from the outpost fails, named: $(gd '[6,50]' "$GA" none)"; pass
[[ "$(gd '[6,50,42]' "$GA" a-s | sed -n 1p)" == "FAIL authentik: cards with no rule: mediastack-app-sonarr" ]] \
    || fail_ "doctor: our card with a gate and no binding (open to everyone signed in) fails: $(gd '[6,50,42]' "$GA" a-s)"; pass
grep -q 'authentik_app_gates_doctor' <(awk '/^authentik_doctor_accounts\(\)/,/^}/' services/authentik/authentik.sh) || fail_ "doctor runs the per-app gate check"; pass

# ---- a card opens at its address, then its mediastack.card.path ----
( svc_url() { echo "https://books.x"; }; svc_label() { [[ $2 == mediastack.card.path ]] && echo /oidc/login; return 0; }
  [[ "$(svc_card_url kavita)" == "https://books.x/oidc/login" ]] ) || fail_ "card path: after the address"; pass
( svc_url() { echo "https://books.x"; }; svc_label() { return 0; }
  [[ "$(svc_card_url kavita)" == "https://books.x" ]] ) || fail_ "no card path: the bare address"; pass
[[ "$(grep -c 'ak_card "$all" "mediastack-app-$s" "$(svc_title "$s")" "$(svc_card_url "$s")"' services/authentik/authentik.sh)" == 4 ]] \
    && ! grep -q 'ak_card "$all" "mediastack-app-$s" "[^"]*" "$(svc_url' services/authentik/authentik.sh \
    || fail_ "every card (gate, household, under another app's rule) opens at svc_card_url, under its proper name (the checklist, Dec 2026: slugs)"; pass
# the proper name: its README's first heading; one of the stack's without one stops; one of yours: its name
[[ "$(svc_title radarr-4k)" == "Radarr (4K)" && "$(svc_title qbittorrent)" == qBittorrent && "$(svc_title npm)" == "Nginx Proxy Manager" ]] || fail_ "svc_title: $(svc_title radarr-4k)"; pass
for d in services/*/; do n=$(basename "$d"); [[ "$n" == _* ]] && continue; t=$(svc_title "$n") && [[ -n "$t" && "$t" != *"—"* ]] || fail_ "services/$n/README.md: its first line names it: '# <Name> — …' ($t)"; done; pass
( USER_SERVICES_DIR=$T/us; mkdir -p "$T/us/whoami"; [[ "$(svc_title whoami)" == whoami ]] ) || fail_ "svc_title: yours without a README: its folder's name"; pass
grep -qx '      mediastack.card.path: "/oidc/login"' services/kavita/compose.yml \
    || fail_ "Kavita's card starts its sign-in (its page would show unauthorized and its login page first)"; pass

# authentik_url: no host port is its error, never a URL without a port (http://127.0.0.1:/…)
eval "$(grep '^authentik_url()' services/authentik/authentik.sh | sed 's/^authentik_url()/real_authentik_url()/')"   # the real one: stubbed above
( svc_port() { echo ""; }; out=$(real_authentik_url 2>/dev/null) && exit 1; [[ -z "$out" ]] ) || fail_ "authentik with no host port: authentik_url fails and prints no URL"; pass
( svc_port() { echo 9000; }; [[ "$(real_authentik_url)" == http://127.0.0.1:9000 ]] ) || fail_ "authentik_url: its host port"; pass

# link-account takes every app with the hooks, found by name — a new one needs no change to the verb
cat > "$T/link-run.sh" <<EOF
source "$PWD/$lib"; ENV_FILE=$T/link.env; : > "\$ENV_FILE"
signin_is() { true; }; c_health() { echo healthy; }; svc_cname() { echo "c-\$1"; }; load_env() { :; }; render() { :; }
ak_api() { case "\$2" in "/core/users/?username=robert") echo '{"results":[{"username":"robert","type":"internal","email":"r@b.c"}]}' ;;
                         *) echo '{"results":[{"username":"robert","email":"r@b.c"}]}' ;; esac; }
signin_admins() { echo '{"results":[]}'; }
svc_enabled_managed() { printf '%s\n' authentik ghost-app; }
ghost_app_link_users() { LINK_GOT_TOK=GT; LINK_GOT_USERS='[{"name":"rob","id":"g1","admin":false}]'; }
ghost_app_link_candidates() { echo "\$1"; }
ghost_app_link_conflict() { :; }
ghost_app_link_plan() { echo "'rob' → \$2 — the ghost's way"; }
ghost_app_link_do() { echo "DO \$1 \$(jq -r .id <<<"\$2") \$3"; }
ghost_app_people_follow() { echo FOLLOW; }
confirm() { true; }
cmd_link_account robert
EOF
out=$(printf '1\n' | script -qec "bash $T/link-run.sh" /dev/null 2>&1 | tr -d '\r')
[[ "$out" == *"ghost-app — local accounts"*"ghost-app: 'rob' → robert — the ghost's way"*"DO GT g1 robert"*FOLLOW*"robert's accounts are linked to the portal"* ]] \
    || fail_ "link-account: an app with the hooks is offered, planned, linked, then follows the portal: $out"; pass
! grep -nE 'jellyfin|kavita|audiobookshelf|jf_|kav_|abs_' <(sed -n '/^cmd_link_account()/,/^}/p' services/authentik/link.sh) \
    || fail_ "link-account names no app: each app's part is its own folder's"; pass

! grep -nE 'authentik|wizarr' <(sed -n '/^_doctor_accounts()/,/^}/p' lib/doctor.sh) || fail_ "doctor's accounts section names no sign-in model: each one's checks are its own folder's"; pass
! grep -rnE 'echo "http://127\.0\.0\.1:\$p' services || fail_ "a service's URL comes from svc_local_url, not a copy of it"; pass

# ---- the Getting started page: the household's apps, from their own labels ----
gs() { # gs — authentik_guide's run against a stubbed household; the page's write in $T/guide
    ( authentik_household() { printf '%s\n' jellyfin seerr navidrome kavita; }
      svc_label() { case "$1:$2" in
          jellyfin:mediastack.guide) echo 'Watch <films> & shows on {portal}' ;; jellyfin:mediastack.guide.signin) echo 'your {portal} login' ;;
          jellyfin:mediastack.guide.order) echo 10 ;; seerr:mediastack.guide.order) echo 20 ;; navidrome:mediastack.guide.order) echo x ;;
          seerr:mediastack.guide) echo 'Ask for one' ;; seerr:mediastack.guide.signin) echo 'with Jellyfin' ;;
          navidrome:mediastack.auth.group) echo frontend ;; navidrome:mediastack.guide) echo 'Music' ;; navidrome:mediastack.guide.signin) echo 'straight in' ;;
          kavita:mediastack.guide) echo 'Read' ;; kavita:mediastack.guide.signin) echo 'the link' ;; esac; }
      svc_access_of() { case "$1" in jellyfin|kavita) echo "$1" ;; seerr) echo jellyfin ;; esac; }
      svc_tier() { if [[ "$1" == kavita ]]; then echo admin; else echo frontend; fi; }
      env_get() { [[ "$1" == PORTAL_TITLE ]] && echo 'Smith & Co <home>'; }
      svc_url() { echo "https://$1.example.com"; }; svc_card_url() { echo "https://$1.example.com/in?a=1&b=2"; }
      ak_api_all() { if [[ -n "$HAVE" ]]; then jq -cn --arg v "$HAVE" '{results:[{pk:7, name:"mediastack-guide-apps", initial_value:$v}]}'; else echo '{"results":[]}'; fi; }
      ak_api() { echo "$1 $2" > "$T/guide"; jq -r '.initial_value' <<<"$3" >> "$T/guide"; echo '{}'; }
      wfail() { echo "WFAIL $*"; }; ok() { echo "OK $*"; }; WIRE_DRY=0; eval "$GUIDE_FN"
      "$@" ) 2>&1
}
[[ "$(gs authentik_guide_apps | paste -sd' ')" == "jellyfin seerr navidrome" ]] \
    || fail_ "the page lists the Media shelf by mediastack.guide.order (not a number: 50), an admins-only app (kavita) left out: $(gs authentik_guide_apps)"; pass
html=$(gs authentik_guide_html)
[[ "$html" == *'Smith &amp; Co &lt;home&gt;'* && "$html" != *'<home>'* && "$html" != *'{portal}'* ]] \
    || fail_ "the portal's name stands for {portal}, HTML-escaped (an & stays itself): $html"; pass
[[ "$html" == *'Watch &lt;films&gt; &amp; shows'* && "$html" == *'href="https://jellyfin.example.com/in?a=1&amp;b=2"'* && "$html" == *'· https://seerr.example.com<br>'* ]] \
    || fail_ "an app's words and link are escaped; its address shown: $html"; pass
[[ "$html" != *Read* && "$html" == *'<strong><a href="https://navidrome.example.com/in?a=1&amp;b=2" target="_blank" rel="noopener">Navidrome</a></strong>'* ]] \
    || fail_ "each listed app is its link, by name: $html"; pass
[[ "$html" == '<strong>'*'</em> your Smith &amp; Co &lt;home&gt; login<br><br><strong><a href="https://seerr.'* && "$html" != *'<p>'* && "$html" != *'<br><br>' ]] \
    || fail_ "apps apart by a blank line, no paragraphs (the page's styling takes their gaps away): $html"; pass
rm -f "$T/guide"; out=$(HAVE=old gs authentik_guide)
[[ "$(head -1 "$T/guide")" == "PATCH /stages/prompt/prompts/7/" && "$(tail -n +2 "$T/guide")" == "$html" && "$out" == *"lists jellyfin, seerr, navidrome"* ]] \
    || fail_ "a page that differs is rewritten, and said: $out $(cat "$T/guide" 2>/dev/null)"; pass
rm -f "$T/guide"; out=$(HAVE=$html gs authentik_guide)
[[ ! -e "$T/guide" && "$out" == *"lists jellyfin"* ]] || fail_ "a current page is left alone: $out"; pass
rm -f "$T/guide"; out=$(HAVE='' gs authentik_guide)
[[ ! -e "$T/guide" && "$out" == *"WFAIL"*"mediastack-guide-apps"* ]] || fail_ "no page to write: said, nothing written: $out"; pass
grep -q 'slug: mediastack-getting-started' services/authentik/blueprints/mediastack-portal.yaml \
    && grep -q 'if/flow/mediastack-getting-started/' services/authentik/blueprints/mediastack-portal.yaml \
    && ! awk '/name: mediastack-guide-apps/,/order:/' services/authentik/blueprints/mediastack-portal.yaml | grep 'initial_value' >/dev/null \
    || fail_ "the card opens the page; the blueprint leaves its apps field's text to wire (not in attrs)"; pass

# a rule that admits a group names it (found live 28 Dec 2026: "admits one more group" twice, the same words)
out=$( AK_SNAP_GROUPS='{"results":[{"pk":"g-1","name":"frontend"},{"pk":"g-2","name":"app-jellyfin"}]}'
       ak_app_of() { echo '{"pk":"app-1"}'; }; ak_bindings_of() { echo '{"results":[]}'; }
       ak_api() { :; }; ak_written() { :; }; ak_card_bound() { :; }; WIRE_DRY=0
       ok() { echo "OK $*"; }; info() { echo "INFO $*"; }
       ak_rule_bind mediastack-ldap "Jellyfin's sign-in" g-1 g-2 2>&1 )
[[ "$out" == *"OK authentik: Jellyfin's sign-in admits the group frontend (its rule)"*"OK authentik: Jellyfin's sign-in admits the group app-jellyfin (its rule)"* ]] \
    || fail_ "each group a rule admits, named: $out"; pass

echo "OK authentik: $checks checks"
