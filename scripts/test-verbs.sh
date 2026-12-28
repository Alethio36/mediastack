#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-verbs.sh — the commands that only check their arguments and the
# stack's state, then hand over to a helper with its own test: each run whole
# (scripts/coverage.sh found none of them run by a test, Dec 2026). For each:
# a wrong argument is refused before anything runs, a missing or unhealthy
# app stops it naming the app, and the right one reaches the right helper
# with its arguments.
#   apply-timer, traefik-setup (and its --hosts, --certs), manifest,
#   set-email, audit, signout, reset-password, brand, menu (generated from
#   the registry: every command but Internal, its arguments asked), access, logs,
#   leak-test (its exit is the verdict), doctor (every section runs; the
#   timer's run ends 0), frontdoor-refresh (the panel's lists, whole),
#   frontdoor-install (its sudo targets locked before sudo is granted),
#   audit-extract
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
ok_ "apply_timer mediastack-update Mediastack update pipeline update --auto UPDATE_SCHEDULE Automatic updates|apply_timer mediastack-backup Mediastack scheduled backup backup --auto BACKUP_SCHEDULE Automatic backups|apply_timer mediastack-manifest Mediastack media manifest manifest --scheduled MANIFEST_SCHEDULE Media manifest|apply_timer mediastack-checksums Mediastack media checksums manifest checksums CHECKSUM_SCHEDULE Media checksums|apply_timer mediastack-doctor Mediastack scheduled doctor doctor --scheduled DOCTOR_SCHEDULE Scheduled doctor" \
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
API_WAIT=0 UNHEALTHY=authentik v cmd_set_email ann a@b.c; no_ "authentik is not healthy (waited 0s)" "set-email, the portal not healthy: refused, named"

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
API_WAIT=0 UNHEALTHY=authentik v cmd_reset_password ann; no_ "authentik is not healthy (waited 0s)" "reset-password, the portal not healthy: refused"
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
API_WAIT=0 UNHEALTHY=authentik v cmd_access; no_ "authentik is not healthy (waited 0s)" "access, the portal not healthy: refused"
# a portal restarting (a backup stops and starts it) is waited for, saying so, not refused at once (Dec 2026)
( : > "$T/hc"; c_health() { echo . >> "$T/hc"; (( $(wc -l < "$T/hc") > 7 )) && echo healthy || echo starting; }   # a file: it is called in $( )
  sleep() { command sleep 1; }; info() { echo "INFO $*"; }
  out=$(portal_ready 2>&1) && [[ "$out" == *"waiting for authentik to be healthy"* ]] ) \
    || fail_ "portal_ready waits for a restarting portal, says so, and returns 0 once it is healthy"; pass

# ---- logs ----
v cmd_logs jellyfin; ok_ "DC logs -f --tail=100 jellyfin" "logs SVC: followed, the last 100 lines"
v cmd_logs jellyfin --no-follow; ok_ "DC logs --tail=100 jellyfin" "logs --no-follow: a snapshot (the panel's)"
v cmd_logs; no_ "usage: logs" "logs with no service: refused"
v cmd_logs a b; no_ "logs takes one service" "logs with two services: refused"
v cmd_logs jellyfin -n; no_ "unknown option '-n'" "logs with an unknown option: refused"

# ---- menu: generated from the registry; each pick through the dispatcher, its arguments asked ----
mkdir -p "$T/fake"; printf '#!/usr/bin/env bash\necho "ran $*" >> "$T/calls"\n[[ "$1" != doctor ]]\n' > "$T/fake/mediastack.sh"; chmod +x "$T/fake/mediastack.sh"
export T
menu() { : > "$T/calls"; rc=0; printf "$1" | ( SCRIPT_DIR=$T/fake; cmd_menu ) > "$T/out" 2>&1 || rc=$?; }
menu 'q\n'
listed=$(sed -nE 's/^ +[0-9]+\) ([a-z-]+) .*/\1/p' "$T/out" | sort | paste -sd' ')
want=$(for e in "${VERBS[@]}"; do IFS='~' read -r vv _ _ gg _ <<<"$e"; [[ "$gg" == Internal || "$vv" == menu ]] || echo "$vv"; done | sort | paste -sd' ')
[[ $rc == 0 && -n "$listed" && "$listed" == "$want" ]] || fail_ "menu: every command of the registry but Internal and menu itself, once each (rc=$rc): got [$listed] want [$want]"; pass
num() { sed -nE "s/^ +([0-9]+)\) $1 .*/\1/p" "$T/out"; }
st=$(num status); en=$(num enable); dr=$(num doctor); n=$(grep -cE '^ +[0-9]+\) ' "$T/out")
menu "$st\n\n$en\n\n$en\nradarr\n999\nnope\n$dr\n\nq\n"
[[ $rc == 0 && "$(calls)" == "ran status|ran enable radarr|ran doctor" ]] && grep -q "'enable' needs arguments: enable <svc>" "$T/out" \
    && [[ "$(grep -c "Pick 1-$n, or q" "$T/out")" == 2 ]] && grep -q "'doctor' exited with an error" "$T/out" && grep -q 'usage: enable <svc>' "$T/out" \
    || fail_ "menu: optional arguments may be empty, required ones are asked again, a wrong pick asks again, a failed one said, q ends it (rc=$rc): $(calls) $(tail -n 30 "$T/out")"; pass
menu "$st\n\n"; [[ $rc == 0 && "$(calls)" == "ran status" ]] || fail_ "menu: the end of input ends it (rc=$rc)"; pass
for u in "enable <svc>" "restore --service <svc>|--all [--from TS]" "new-service <name> [--from <compose file>] [--answers <file>]"; do
    menu_needs_args "${u%% *}" "$u" || fail_ "menu: '$u' needs arguments"; pass
done
for u in "update [svc] [--to TAG] [--dry-run|--now]" "access [list [user]] | access tier <app> frontend|admin [--yes]" "backup [--note TEXT] | verify [TS] | list [svc]" "status [svc]"; do
    ! menu_needs_args "${u%% *}" "$u" || fail_ "menu: '$u' runs bare"; pass
done

# ---- leak-test: its exit says the verdict ----
lt() { ( leak_test_run() { echo "run $*" >> "$T/calls"; return "${LT_RC:-0}"; }; leak_verdict() { :; }; LT_FAIL=2 LT_UNPROVEN=1; v cmd_leak_test "$@"; echo "$rc" ) ; }
[[ "$(lt)" == 0 && "$(calls)" == "run 0 0" ]] || fail_ "leak-test: the full run, a pass ends 0: $(calls)"; pass
[[ "$(lt --killswitch)" == 0 && "$(calls)" == "run 1 0" ]] && [[ "$(lt --local)" == 0 && "$(calls)" == "run 0 1" ]] || fail_ "leak-test --killswitch / --local: passed through: $(calls)"; pass
[[ "$(LT_RC=1 lt)" == 1 ]] && grep -q 'FOUND PROBLEMS: 2 check' "$T/out" || fail_ "leak-test, a check failed: ends 1, counted: $(cat "$T/out")"; pass
[[ "$(LT_RC=2 lt)" == 2 ]] && grep -q '1 check(s) UNPROVEN' "$T/out" && grep -q 'Not a pass' "$T/out" || fail_ "leak-test, a check unproven: ends 2, never a pass: $(cat "$T/out")"; pass
[[ "$(lt --all)" == 1 && -z "$(calls)" ]] && grep -q 'usage: leak-test' "$T/out" || fail_ "leak-test with an unknown option: refused before anything runs"; pass

# ---- doctor: every section runs, one that fails included; the timer's run ends 0 ----
dr() { ( need_cmd() { :; }; c_inspect_all() { :; }; stack_down_since() { echo "${DOWN:-}"; }; leak_gate_closed() { [[ -n "${GATE:-}" ]]; }
         state_get() { echo "a DNS leak"; }; doctor_tell_ops() { echo tell >> "$T/calls"; }; DOCTOR_SECTIONS=(one two three)
         _doctor_one() { echo one >> "$T/calls"; }; _doctor_two() { echo two >> "$T/calls"; false; }
         _doctor_three() { echo three >> "$T/calls"; (( ${PROBLEMS:-0} )) && d_fail "x" "y" "z"; return 0; }
         D_FAILS=0; : > "$T/calls"; ( set -eE; trap on_err ERR; cmd_doctor "$@" ) > "$T/out" 2>&1; echo $? > "$T/dr.rc" )
       DR=$(cat "$T/dr.rc"); }   # set -e, as a run: a false section must not end it — so call dr plainly (a condition switches set -e off)
dr; [[ "$DR" == 0 && "$(calls)" == "one|two|three|tell" ]] && grep -q 'all checks passed' "$T/out" || fail_ "doctor: every section, one returning false too, then ops told: $(calls)"; pass
PROBLEMS=1 dr; [[ "$DR" == 1 ]] && grep -q 'doctor: 1 problem(s)' "$T/out" || fail_ "doctor by hand, a problem: ends 1: $(cat "$T/out")"; pass
PROBLEMS=1 dr --scheduled; [[ "$DR" == 0 ]] && grep -q 'doctor: 1 problem(s)' "$T/out" || fail_ "doctor --scheduled, a problem: a finding told, the run ends 0"; pass
GATE=1 dr; [[ "$DR" == 1 ]] && grep -q 'the leak gate stopped the VPN group (a DNS leak)' "$T/out" || fail_ "doctor, the leak gate closed: one finding with its reason: $(cat "$T/out")"; pass
DOWN='2026-12-03 10:00' dr; [[ "$DR" == 0 ]] && grep -q "stopped with 'down' (2026-12-03 10:00)" "$T/out" || fail_ "doctor while down: said, not a problem"; pass

# ---- frontdoor-refresh: the panel's lists, rewritten whole ----
fr() { ( sudo() { case "$1" in test) [[ -d "$3" ]] ;; tee) cat > "$2" ;; chown|chmod) echo "$1 $2" >> "$T/calls" ;; rm) shift; rm "$@" ;; esac; }
         env_get() { echo "$T/fd"; }; FRONTDOOR_USER=olivetin
         cmd_list() { echo "{\"name\":\"$1\"}"; }; frontdoor_status_json() { echo '{"tiles":[]}'; }
         v cmd_frontdoor_refresh; echo "$rc" ); }
rm -rf "$T/fd"; [[ "$(fr)" == 0 && -z "$(calls)" ]] && grep -q 'front door not installed' "$T/out" || fail_ "frontdoor-refresh with no panel: nothing to do, said"; pass
mkdir -p "$T/fd/olivetin/entities"; echo old > "$T/fd/olivetin/entities/pinned.json"; fr >/dev/null
e=$T/fd/olivetin/entities
[[ "$(cat "$e/enable.json")" == '{"name":"disabled"}' && "$(cat "$e/disable.json")" == '{"name":"enabled"}' && "$(cat "$e/vpn.json")" == '{"name":"vpntoggle"}' \
   && "$(cat "$e/wire.json")" == '{"name":"wire"}' && "$(cat "$e/held.json")" == '{"name":"held"}' && ! -e "$e/pinned.json" && "$(cat "$e/status.json")" == '{"tiles":[]}' ]] \
    || fail_ "frontdoor-refresh: enable offers what is disabled, disable what is enabled, and the rest: $(head -c 300 "$e"/*.json)"; pass
[[ "$(calls)" == "chown olivetin:olivetin|chmod 644" ]] || fail_ "frontdoor-refresh: the panel's user owns them, 0644: $(calls)"; pass

# ---- traefik-setup --hosts and --certs: a terminal each (script(1)) ----
# (the real ones: the traefik-setup checks above stubbed them in this shell)
for h in hosts certs; do
    r=$(LIB="$PWD/$lib" bash -c "source \"\$LIB\"; cmd_traefik_$h" < /dev/null 2>&1); [[ "$r" == *"traefik-setup --$h needs a terminal"* ]] || fail_ "traefik-setup --$h with no terminal: refused: $r"; pass
done
cat > "$T/hosts.sh" <<'HOSTS'
source "$LIB"
env_get() { case "$1" in STACK_DOMAIN) echo "${DOMAIN-example.com}" ;; *) sed -n "s/^$1=//p" "$T/env" ;; esac; }
env_set() { echo "$1=$2" >> "$T/env"; }
explain() { :; }; traefik_gen() { echo gen >> "$T/calls"; }
traefik_host_vars() { printf 'JELLYFIN_HOST jellyfin\nSEERR_HOST requests\nTRAEFIK_DASH_HOST dash\n'; }
cmd_traefik_hosts
HOSTS
th() { : > "$T/calls"; : > "$T/env"; printf "$1" | env "${@:2}" LIB="$PWD/$lib" T="$T" script -qec "bash $T/hosts.sh" /dev/null 2>&1 | tr -d '\r' > "$T/out"; rc=${PIPESTATUS[1]}; }
th 'tv\nBad_Name\ntv\nreq\n\n'
[[ $rc == 0 && "$(paste -sd' ' "$T/env")" == "JELLYFIN_HOST=tv SEERR_HOST=req TRAEFIK_DASH_HOST=dash" && "$(calls)" == gen ]] \
    && grep -q "'Bad_Name' is not a valid DNS label" "$T/out" && grep -q "'tv' is already taken by JELLYFIN" "$T/out" \
    || fail_ "traefik-setup --hosts: a bad label and a taken one asked again, Enter keeps the name, then the config (rc=$rc): $(paste -sd' ' "$T/env") $(cat "$T/out")"; pass
th '\n' DOMAIN=; [[ $rc != 0 && -z "$(calls)" ]] && grep -q 'no domain configured yet' "$T/out" || fail_ "traefik-setup --hosts with no domain: refused (rc=$rc)"; pass

# the names it offers: every enabled service with a web name (mediastack.subdomain, yours too), the
# portal's LDAP name with the portal, the dashboard — never another *_HOST setting (10 Dec 2026: it
# searched the compose files for ${X_HOST:-y}, missed every app routed from a file and offered SMTP_HOST)
hv() { LIB="$PWD/$lib" ENABLED="$1" bash -c 'source "$LIB"; render() { :; }
    svc_enabled() { [[ ",$ENABLED," == *",$1,"* ]]; }
    RENDERED_JSON='"'"'{"services": {"radarr": {"labels": {"mediastack.subdomain": "radarr"}}, "radarr-4k": {"labels": {"mediastack.subdomain": "radarr-4k"}},
        "myapp": {"labels": {"mediastack.subdomain": "my-app"}}, "myapp-db": {"labels": {}}, "gluetun": {}, "authentik": {"labels": {"mediastack.subdomain": "portal"}}}}'"'"'
    traefik_host_vars' 2>&1; }
r=$(hv radarr,authentik | paste -sd'|')
[[ "$r" == "AUTHENTIK_HOST portal|MYAPP_HOST my-app|RADARR_HOST radarr|RADARR_4K_HOST radarr-4k|AUTHENTIK_LDAP_HOST ldap|TRAEFIK_DASH_HOST dash" ]] \
    || fail_ "traefik-setup --hosts offers each web name from its label (an own app's too), LDAP with the portal, the dashboard: $r"; pass
r=$(hv radarr | paste -sd'|'); [[ "$r" != *LDAP* && "$r" != *SMTP* ]] || fail_ "no portal: no LDAP name; never the mail server: $r"; pass

cat > "$T/certs.sh" <<'CERTS'
source "$LIB"
env_get() { case "$1" in STACK_DOMAIN) echo example.com ;; CONFIG_ROOT) echo "$T/nocfg" ;; esac; }
sudo() { return 1; }; traefik_cert_words() { echo "Let's Encrypt"; }
traefik_cert_question() { echo question >> "$T/calls"; }
traefik_cert_specifics() { echo "specifics $1" >> "$T/calls"; return "${SPEC_RC:-0}"; }
certs_own() { [[ -n "${OWN:-}" ]]; }; own_cert_install() { echo install >> "$T/calls"; }
traefik_gen() { echo gen >> "$T/calls"; }
signin_is() { [[ "$1" == "${SIGNIN-authentik}" ]]; }; svc_enabled() { [[ "$1" == jellyfin ]]; }
cmd_wire() { echo "wire $*" >> "$T/calls"; }
cmd_traefik_certs
CERTS
tc() { : > "$T/calls"; printf '\n' | env "$@" LIB="$PWD/$lib" T="$T" script -qec "bash $T/certs.sh" /dev/null 2>&1 | tr -d '\r' > "$T/out"; rc=${PIPESTATUS[1]}; }
tc X=1; [[ $rc == 0 && "$(calls)" == "question|specifics example.com|gen|wire jellyfin" ]] && grep -q '(none issued yet)' "$T/out" \
    || fail_ "traefik-setup --certs: asked, applied, Jellyfin's LDAP follows the portal's certificate (rc=$rc): $(calls)"; pass
tc OWN=1; [[ "$(calls)" == "question|specifics example.com|install|gen|wire jellyfin" ]] || fail_ "traefik-setup --certs, your own files: installed before the config: $(calls)"; pass
tc SIGNIN=wizarr; [[ "$(calls)" == "question|specifics example.com|gen" ]] || fail_ "traefik-setup --certs without the portal: no Jellyfin wire: $(calls)"; pass
tc SPEC_RC=4; [[ $rc != 0 && "$(calls)" == "question|specifics example.com" ]] && grep -q 'nothing applied' "$T/out" || fail_ "traefik-setup --certs, a certificate that does not fit the domain: nothing applied (rc=$rc): $(calls)"; pass

# ---- frontdoor-install: the sudo targets locked before sudo is granted; a changed config restarts the panel ----
fi_() { ( need_cmd() { :; }; for f in fd_user_ensure fd_sudo_target_lock fd_sudoers_install fd_ssh_install fd_config_install fd_enable fd_verify fd_panel_restart; do eval "$f() { echo $f >> \"\$T/calls\"; }"; done
          fd_config_install() { echo fd_config_install >> "$T/calls"; FD_CFG_CHANGED=${CHANGED:-0}; }
          env_get() { case "$1" in CONFIG_ROOT) echo /srv/c ;; PANEL_ADMIN_USER) echo paneladmin ;; esac; }
          svc_url() { echo "${URL:-http://x}"; }; svc_subdomain() { echo panel; }
          FD_CFG_CHANGED=0; v cmd_frontdoor_install; echo "$rc" ) ; }
r=$(fi_); [[ "$r" == 0 && "$(calls)" == "fd_user_ensure|fd_sudo_target_lock|fd_sudoers_install|fd_ssh_install|fd_config_install|fd_enable|fd_verify" ]] \
    || fail_ "frontdoor-install: the user, its sudo targets locked before sudo is granted, the key, the config, enabled, verified: $(calls)"; pass
r=$(CHANGED=1 fi_); [[ "$(calls)" == *"fd_verify|fd_panel_restart" ]] || fail_ "frontdoor-install, its config changed: the panel restarted: $(calls)"; pass
r=$(URL=https://panel.example.com fi_); grep -q 'Reach it:      https://panel.example.com' "$T/out" && grep -q 'Sign in through the portal' "$T/out" || fail_ "frontdoor-install: its address, the portal's sign-in: $(cat "$T/out")"; pass
r=$(fi_); grep -q 'https://panel.<your domain> — once ./mediastack.sh up' "$T/out" || fail_ "frontdoor-install before Traefik has a domain: the address it will have"; pass
r=$(ENABLED=jellyfin SIGNIN=none fi_); grep -q 'none — the panel is served through Traefik' "$T/out" && grep -q 'Log in as paneladmin' "$T/out" || fail_ "frontdoor-install without Traefik or the portal: how to reach it and sign in said: $(cat "$T/out")"; pass
: ; ( load_env() { echo load >> "$T/calls"; }; audit_extract() { echo extract >> "$T/calls"; }; : > "$T/calls"; cmd_audit_extract ); [[ "$(calls)" == "load|extract" ]] || fail_ "audit-extract: .env, then the copy: $(calls)"; pass

echo "OK verbs: $checks checks"
