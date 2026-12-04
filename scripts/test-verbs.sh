#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-verbs.sh — the commands that only check their arguments and the
# stack's state, then hand over to a helper with its own test: each run whole
# (scripts/coverage.sh found none of them run by a test, Dec 2026). For each:
# a wrong argument is refused before anything runs, a missing or unhealthy
# app stops it naming the app, and the right one reaches the right helper
# with its arguments.
#   apply-timer, traefik-setup, manifest, set-email, audit, signout,
#   reset-password, brand, menu, access, logs
#
#   scripts/test-verbs.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

load_env() { :; }; render() { :; }
svc_cname() { echo "mediastack-$1"; }
c_health() { [[ ",${UNHEALTHY:-}," == *",${1#mediastack-},"* ]] && echo starting || echo healthy; }
svc_enabled() { [[ ",${ENABLED-jellyfin,traefik,authentik}," == *",$1,"* ]]; }
signin_is() { [[ "$1" == "${SIGNIN-authentik}" ]]; }
# every helper a verb hands over to: a stub that says it ran, with its arguments
for f in apply_timer traefik_ensure cmd_traefik_hosts cmd_traefik_certs manifest_take manifest_diff manifest_find \
         authentik_set_email jellyfin_signout wizarr_reset_link authentik_recover audit_status audit_on audit_off audit_report \
         brand_status brand_colour_set brand_accent_set brand_file_set brand_app_icon_set \
         access_list access_list_user access_tier access_grant access_revoke access_admin access_portal DC; do
    eval "$f() { echo \"$f \$*\" >> \"\$T/calls\"; }"
done
svc_shard() { echo "$1"; }
v() { # v VERB-FUNCTION ARG... — rc in $rc, the screen in $T/out, what it handed over to: calls
    : > "$T/calls"; rc=0; ( "$@" ) > "$T/out" 2>&1 || rc=$?
}
calls() { paste -sd'|' "$T/calls"; }
ok_() { # ok_ WANT CALLS-WANTED -- what the check says
    [[ $rc == 0 && "$(calls)" == "$1" ]] || fail_ "$2 (rc=$rc): $(calls) $(cat "$T/out")"; pass
}
no_() { # no_ TEXT -- a refusal: rc 1, nothing handed over, TEXT said
    [[ $rc != 0 && -z "$(calls)" ]] && grep -qF -- "$1" "$T/out" || fail_ "$2 (rc=$rc): $(calls) $(cat "$T/out")"; pass
}

# ---- apply-timer: the four timers, each from its schedule setting ----
v cmd_apply_timer
ok_ "apply_timer mediastack-update Mediastack update pipeline update --auto UPDATE_SCHEDULE Automatic updates|apply_timer mediastack-backup Mediastack scheduled backup backup --auto BACKUP_SCHEDULE Automatic backups|apply_timer mediastack-manifest Mediastack media manifest manifest MANIFEST_SCHEDULE Media manifest|apply_timer mediastack-doctor Mediastack scheduled doctor doctor --scheduled DOCTOR_SCHEDULE Scheduled doctor" \
    "apply-timer: update, backup, manifest and doctor, each from its schedule"

# ---- traefik-setup ----
v cmd_traefik_setup; ok_ "traefik_ensure --reconfigure" "traefik-setup: Traefik reconfigured"
v cmd_traefik_setup --hosts; ok_ "cmd_traefik_hosts " "traefik-setup --hosts: the addresses"
v cmd_traefik_setup --certs; ok_ "cmd_traefik_certs " "traefik-setup --certs: the certificates"
ENABLED=jellyfin v cmd_traefik_setup; no_ "traefik is not enabled" "traefik-setup with Traefik off: refused, how to enable it said"

# ---- manifest ----
v cmd_manifest; ok_ "manifest_take " "manifest: a new one"
v cmd_manifest --accept; ok_ "manifest_take --accept" "manifest --accept"
v cmd_manifest diff A B; ok_ "manifest_diff A B" "manifest diff A B"
v cmd_manifest find "a b"; ok_ "manifest_find a b" "manifest find TEXT (one argument)"
v cmd_manifest find a b; no_ "one argument" "manifest find with two words unquoted: refused"
v cmd_manifest bogus; no_ "Unknown manifest argument 'bogus'" "manifest with an unknown argument: refused"
v cmd_manifest diff A B C; [[ $rc != 0 && -z "$(calls)" ]] || fail_ "manifest diff with three: refused"; pass

# ---- set-email ----
v cmd_set_email ann a@b.c; ok_ "authentik_set_email ann a@b.c 0" "set-email USER ADDRESS"
v cmd_set_email ann a@b.c --yes; ok_ "authentik_set_email ann a@b.c 1" "set-email --yes: a shared address allowed"
v cmd_set_email ann; no_ "usage: set-email" "set-email with no address: refused"
v cmd_set_email ann a@b.c --force; no_ "Unknown set-email arg '--force'" "set-email with an unknown option: refused"
SIGNIN=wizarr v cmd_set_email ann a@b.c; no_ "set-email is for the portal" "set-email without the portal: refused"
UNHEALTHY=authentik v cmd_set_email ann a@b.c; no_ "authentik is not healthy yet" "set-email, the portal not healthy: refused, named"

# ---- signout ----
v cmd_signout ann; [[ $rc == 0 && "$(calls)" == "jellyfin_signout ann" ]] && grep -q 'portal password' "$T/out" || fail_ "signout: Jellyfin's sign-ins end; with the portal, what still signs in said: $(calls)"; pass
SIGNIN=wizarr v cmd_signout ann; grep -q 'reset-password ann' "$T/out" || fail_ "signout with Wizarr: names reset-password"; pass
SIGNIN=none v cmd_signout ann; grep -q "Jellyfin's dashboard" "$T/out" || fail_ "signout with no account model: Jellyfin's dashboard named"; pass
v cmd_signout; no_ "usage: signout" "signout with no user: refused"
ENABLED=traefik v cmd_signout ann; no_ "Jellyfin is not enabled" "signout with Jellyfin off: refused"
UNHEALTHY=jellyfin v cmd_signout ann; no_ "jellyfin is not healthy yet" "signout, Jellyfin not healthy: refused, named"

# ---- reset-password ----
v cmd_reset_password ann; ok_ "authentik_recover ann" "reset-password with the portal: its sign-in link"
SIGNIN=wizarr v cmd_reset_password ann; ok_ "wizarr_reset_link ann" "reset-password with Wizarr: Wizarr's link"
SIGNIN=none v cmd_reset_password ann; no_ "Neither account model is enabled" "reset-password with no account model: refused"
v cmd_reset_password; no_ "usage: reset-password" "reset-password with no user: refused"
UNHEALTHY=authentik v cmd_reset_password ann; no_ "authentik is not healthy yet" "reset-password, the portal not healthy: refused"
SIGNIN=wizarr UNHEALTHY=jellyfin v cmd_reset_password ann; no_ "jellyfin is not healthy yet" "reset-password with Wizarr, Jellyfin not healthy: refused"

# ---- audit ----
v cmd_audit; ok_ "audit_status " "audit: its status"
v cmd_audit on; ok_ "audit_on " "audit on"
v cmd_audit off; ok_ "audit_off " "audit off"
v cmd_audit report --since 2d; ok_ "audit_report --since 2d" "audit report: its arguments through"
v cmd_audit on now; no_ "takes no arguments" "audit on with an argument: refused"
v cmd_audit purge; no_ "unknown 'audit' action 'purge'" "audit with an unknown action: refused"

# ---- brand ----
v cmd_brand; ok_ "brand_status " "brand: its status"
v cmd_brand colour success '#2E8B57'; ok_ "brand_colour_set success #2E8B57" "brand colour TYPE C"
v cmd_brand color success default; ok_ "brand_colour_set success default" "brand color (the American spelling)"
v cmd_brand accent default; ok_ "brand_accent_set default" "brand accent C"
v cmd_brand logo /x.png; ok_ "brand_file_set logo /x.png" "brand logo FILE"
v cmd_brand app-icon jellyfin /x.png; ok_ "brand_app_icon_set jellyfin /x.png" "brand app-icon SVC FILE"
v cmd_brand colour success; no_ "usage: brand colour" "brand colour with no colour: refused"
v cmd_brand status x; no_ "takes no arguments" "brand status with an argument: refused"
v cmd_brand paint; no_ "unknown 'brand' action 'paint'" "brand with an unknown action: refused"

# ---- access ----
v cmd_access; ok_ "access_list " "access: the list"
v cmd_access list ann; ok_ "access_list_user ann" "access list USER"
for s in tier grant revoke admin portal; do v cmd_access "$s" a b; ok_ "access_$s a b" "access $s: its arguments through"; done
v cmd_access list a b; no_ "usage: access list" "access list with two users: refused"
v cmd_access frob; no_ "usage:" "access with an unknown action: the usage"
SIGNIN=wizarr v cmd_access; no_ "access is the portal's" "access without the portal: refused, why said"
UNHEALTHY=authentik v cmd_access; no_ "authentik is not healthy yet" "access, the portal not healthy: refused"

# ---- logs ----
v cmd_logs jellyfin; ok_ "DC logs -f --tail=100 jellyfin" "logs SVC: followed, the last 100 lines"
v cmd_logs jellyfin --no-follow; ok_ "DC logs --tail=100 jellyfin" "logs --no-follow: a snapshot (the panel's)"
v cmd_logs; no_ "usage: logs" "logs with no service: refused"
v cmd_logs a b; no_ "logs takes one service" "logs with two services: refused"
v cmd_logs jellyfin -n; no_ "unknown option '-n'" "logs with an unknown option: refused"

# ---- menu: each pick through the dispatcher, a process of its own; exit ends it ----
mkdir -p "$T/fake"; printf '#!/usr/bin/env bash\necho "ran $*" >> "$T/calls"\n[[ "$1" != doctor ]]\n' > "$T/fake/mediastack.sh"; chmod +x "$T/fake/mediastack.sh"
export T; : > "$T/calls"; rc=0; printf '3\n42\nnope\n4\n10\n' | ( SCRIPT_DIR=$T/fake; cmd_menu ) > "$T/out" 2>&1 || rc=$?
[[ $rc == 0 && "$(calls)" == "ran status|ran doctor" ]] && [[ "$(grep -c 'Pick 1-10' "$T/out")" == 2 ]] && grep -q "'doctor' exited with an error" "$T/out" \
    || fail_ "menu: picks run through the dispatcher, a wrong pick asks again, a failed one said, exit ends it (rc=$rc): $(calls) $(cat "$T/out")"; pass

echo "OK verbs: $checks checks"
