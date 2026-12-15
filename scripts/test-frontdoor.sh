#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced entrypoint
# test-frontdoor.sh — the web panel's security boundary, tested by BEHAVIOUR.
# Renders the real SSH forced-command wrapper from the PANEL table (exactly as
# frontdoor-install does), swaps mediastack.sh for a stub that prints its argv
# and sudo for a pass-through, then feeds it commands as the panel's key would.
# Pins three things:
#   1. every button's command gets through, argv intact
#   2. the CLI-only verbs (docs/frontdoor-safety.md: secrets + blast radius)
#      are refused — adding one to PANEL fails here, not silently in prod
#   3. shell metacharacters, extra arguments and a verb's other forms are
#      refused: the wrapper pins each button's whole command, not its verb
# plus the table's own integrity (verbs exist, entities exist, groups named),
# and what a rebuild leaves behind: provision makes nothing of the panel, and
# frontdoor-install refuses a wrong-shaped user or a file mount made a directory.
# The panel's admin is one of the stack's own logins: its hash (argon2id, the
# installed one kept while it is the password's), its config, what records it,
# set-credentials panel and doctor's check (needs argon2 and openssl).
#
#   scripts/test-frontdoor.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

mkdir -p "$T/bin"
printf '#!/usr/bin/env bash\necho "RAN $*"\n' > "$T/mediastack.sh"
printf '#!/usr/bin/env bash\n[[ "$1" == -n ]] && shift\nexec "$@"\n' > "$T/bin/sudo"
chmod +x "$T/mediastack.sh" "$T/bin/sudo"
_fd_wrapper_render "$T/mediastack.sh" > "$T/wrapper"

# ssh_as CMD — run the wrapper as the panel's key would; sets RC and OUT
ssh_as() { set +e; OUT=$(SSH_ORIGINAL_COMMAND="$1" PATH="$T/bin:$PATH" bash "$T/wrapper" 2>&1); RC=$?; set -e; }


# 1. every button gets through, placeholders filled the way OliveTin would
for row in "${PANEL[@]}"; do
    IFS='~' read -r _ title _ _ cmd _ _ <<<"$row"
    sample=$(sed -E 's/\{[a-z]+:entity=[^}]*\}/radarr/g; s/\{[a-z]+:choices=([^,}:]+)[^}]*\}/\1/g' <<<"$cmd")
    ssh_as "$sample"
    [[ $RC == 0 && "$OUT" == "RAN $sample" ]] || fail_ "button '$title' ($sample) must pass: rc=$RC $OUT"
done; pass

# 2. never through the panel: secrets, blast radius, host changes, and the
#    two verbs the old hand-kept whitelist allowed with no button (vpn, list)
for cmd in credentials "set-credentials all" "restore --all" "uninstall --nuke" configure install \
           frontdoor-install "new-service x" "add-mount" upgrade "vpn radarr off" "list --json" \
           "manifest --accept" down; do
    ssh_as "$cmd"
    [[ $RC == 4 && "$OUT" == *"not permitted"* ]] || fail_ "'$cmd' must be refused as not permitted: rc=$RC $OUT"
done; pass
# a button's verb in a form no button runs (Dec 2026: the whitelist held verbs,
# so the Accounts button's `access` would have let `access grant` through):
# changes to who may open what, notification streams changed or cleared, a
# never-expiring or emailed invitation, a flag where a name goes
for cmd in "access grant sam jellyfin" "access admin sam on" "access tier jellyfin frontend" "access list sam" \
           "notify clear ops" "notify set users" "notify test" "notify send ops hi there" \
           "invite" "invite --expires 7" "invite --expires 90 --link-only" "invite --link-only" \
           "users --json" "backup --note x" "backup verify 20261130" "wire radarr --dry-run" "wire --dry-run" \
           "trash-sync --dry-run --dry-run" "logs --yes --no-follow" "rollback radarr" "enable -x" \
           "logs radarr --no-follow extra" "logs  radarr --no-follow" "status doctor"; do
    ssh_as "$cmd"
    [[ $RC == 4 && "$OUT" == *"not permitted"* ]] || fail_ "'$cmd' is no button's command and must be refused: rc=$RC $OUT"
done; pass

# 3. injection: charset (3), empty (2)
for cmd in 'doctor; id' 'status $(id)' 'status `id`' 'status | cat' 'logs radarr && id' \
           'DOCTOR' 'doctor ' ' doctor' $'doctor\nid' 'logs ../../etc/passwd' 'logs radarr>x'; do
    ssh_as "$cmd"
    [[ $RC == 3 ]] || fail_ "illegal characters must be refused (rc 3): '$cmd' -> rc=$RC $OUT"
done; pass
ssh_as ""
[[ $RC == 2 ]] || fail_ "an empty command must be refused (rc 2): rc=$RC"; pass
# the shapes the wrapper holds are exactly PANEL's, and the render refuses what it cannot pin
n_sh=$(grep -c "^    '\^" "$T/wrapper"); n_cmd=$(for r in "${PANEL[@]}"; do IFS='~' read -r _ _ _ _ c _ _ <<<"$r"; echo "$c"; done | sort -u | wc -l)
(( n_sh == n_cmd )) || fail_ "the wrapper holds $n_sh shapes for $n_cmd distinct button commands"; pass
for bad in "status \$(id)" "logs {svc:choices=a b,c:Svc}" "logs {svc:choices=--yes:Svc}" "Doctor"; do
    out=$( PANEL=("Diagnostics~Bad~x~60~$bad~~"); _fd_wrapper_render /x 2>&1 ) \
        && fail_ "a command the wrapper cannot pin must stop the render: '$bad'"
    [[ "$out" == *"cannot pin"* || "$out" == *"not a plain word"* ]] || fail_ "the render names why: $out"
done; pass

# table integrity
ents=$(_fd_otcfg_tail | sed -n 's/^  - name: //p')
for row in "${PANEL[@]}"; do
    IFS='~' read -r group title _ _ cmd confirm flags <<<"$row"
    verb_entry "${cmd%% *}" >/dev/null || fail_ "button '$title' runs '${cmd%% *}', which is not a registry verb"
    [[ -n "${PANEL_GROUP_NOTE[$group]:-}" ]] || fail_ "button '$title': group '$group' has no PANEL_GROUP_NOTE"
    [[ -z "$flags" || "$flags" == single ]] || fail_ "button '$title': unknown flag '$flags'"
    # the dialog's label column is as wide as its longest label: explanations
    # belong in the help part (Label|help), not the label
    label=${confirm%%|*}
    (( ${#label} <= 16 )) \
        || fail_ "button '$title': confirm label '$label' is too long — put the explanation after '|' (help text)"
    rest=$cmd
    while [[ "$rest" =~ $FD_PLACEHOLDER ]]; do
        [[ "${BASH_REMATCH[2]}" == choices ]] || grep -qx "${BASH_REMATCH[3]}" <<<"$ents" \
            || fail_ "button '$title' reads entity '${BASH_REMATCH[3]}', which the config never defines"
        rest=${rest#*"${BASH_REMATCH[0]}"}
    done
done; pass

# ---- the boundary and the provider stay apart ----
# lib/frontdoor.sh holds what decides root access; services/olivetin/ only
# renders the app's config/theme/passwd behind panel_* (docs/frontdoor-safety.md)
for f in _fd_wrapper_render _fd_wrapper_src _fd_sudoers_render _fd_authkeys_render _fd_known_hosts_render cmd_frontdoor_install; do
    grep -qE "^$f\(\)" lib/frontdoor.sh || fail_ "the boundary's $f must live in lib/frontdoor.sh"; pass
done
grep -qE '^PANEL=\(' lib/frontdoor.sh || fail_ "the PANEL table must live in lib/frontdoor.sh"; pass
for f in panel_config_render panel_theme_render panel_passwd_render; do
    grep -qE "^$f\(\)" services/olivetin/olivetin.sh || fail_ "the panel provider lacks $f"; pass
done
! grep -nE "^(FD_SSH=|_fd_otcfg_(head|tail)\(\))|<<'(OTCFG_|THEME_CSS)" lib/frontdoor.sh || fail_ "OliveTin's rendering is back in lib/frontdoor.sh — it belongs to the provider"; pass
! grep -nE '^(PANEL=|_fd_wrapper|_fd_sudoers|_fd_authkeys)' services/olivetin/olivetin.sh || fail_ "the security boundary leaked into the provider"; pass

# ---- what a rebuild left behind (found live Nov 2026, restoring onto a new host) ----
set +eE; trap - ERR
# provision leaves a service with its own installer to it: no user, no file mounts made directories
PR=$T/prov; mkdir -p "$PR/cfg"; : > "$PR/log"
( load_env() { :; }; _configure_selfheal() { :; }; gate_bind_sync() { :; }; domain_bind_sync() { :; }; logins_fill() { :; }; render() { RENDERED_JSON=$PJ; }
  svc_enabled_managed() { printf '%s\n' olivetin sonarr; }
  env_get() { case $1 in CONFIG_ROOT) echo "$PR/cfg" ;; OLIVETIN_UID) echo 999 ;; SONARR_UID) echo 13001 ;; MEDIA_GROUP_GID) echo 13000 ;; *) echo "$PR/x" ;; esac; }
  getent() { [[ "$1" == group ]]; }
  sudo() { echo "$*" >> "$PR/log"; }
  PJ=$(jq -n --arg c "$PR/cfg" '{services:{
    olivetin:{labels:{"mediastack.managed":"true","mediastack.config":"true","mediastack.installer":"frontdoor-install"},
              volumes:[{type:"bind",source:($c+"/olivetin"),target:"/config"},{type:"bind",source:($c+"/olivetin/config.yaml"),target:"/config/config.yaml"}]},
    sonarr:{labels:{"mediastack.managed":"true","mediastack.config":"true"},volumes:[{type:"bind",source:($c+"/sonarr"),target:"/config"}]}}}')
  provision ) > /dev/null 2>&1
grep -q 'useradd .* sonarr' "$PR/log" || fail_ "provision still makes an ordinary service's user ($(paste -sd'|' "$PR/log"))"; pass
! grep -q 'olivetin' "$PR/log" || fail_ "provision makes nothing of a service with its own installer ($(grep olivetin "$PR/log" | paste -sd'|'))"; pass
# frontdoor-install names a leftover with its fix, before it changes anything
fi_run() { ( load_env() { :; }; need_cmd() { :; }; env_get() { echo "$PR/cfg"; }; hr() { :; }
             sudo() { if [[ "$1 $2" == "test -d" ]]; then [[ "$3" == "$DIRPATH" ]]; else echo "SUDO $*"; fi; }
             id() { [[ -n "$HAS_USER" ]]; }; getent() { [[ -n "$HAS_GROUP" ]]; }
             cmd_frontdoor_install ) 2>&1; }
DIRPATH=$PR/cfg/olivetin/ssh/id_ed25519 HAS_USER="" HAS_GROUP=""; out=$(fi_run)
[[ "$out" == *"$DIRPATH is a directory, where the panel needs a file"*"sudo rmdir"* && "$out" != *SUDO* ]] \
    || fail_ "a file mount made a directory: refused with the fix, nothing done — $out"; pass
DIRPATH="" HAS_USER=1 HAS_GROUP=""; out=$(fi_run)
[[ "$out" == *"was not made by frontdoor-install (no group of its own)"*"sudo userdel olivetin"* && "$out" != *SUDO* ]] \
    || fail_ "a user of the wrong shape: refused with the fix — $out"; pass
grep -q "ssh-keygen .*>/dev/null </dev/null" lib/frontdoor.sh || fail_ "ssh-keygen can never wait on a prompt its hidden output would hide"; pass

# ---- the panel's admin: one of the stack's own logins (14 Nov 2026) ----
command -v argon2 >/dev/null || fail_ "argon2 is needed for the panel's hash checks (apt-get install argon2)"
h1=$(panel_hash 'first-Pass-123'); [[ "$h1" == '$argon2id$v=19$m=65536,t=4,p=6$'* ]] || fail_ "a new hash is argon2id at the panel's cost: $h1"; pass
[[ "$(panel_hash 'first-Pass-123' "$h1")" == "$h1" ]] || fail_ "the installed hash is kept while it is the password's (no config change, no restart)"; pass
h2=$(panel_hash 'other-Pass-456' "$h1"); [[ "$h2" != "$h1" && "$h2" == '$argon2id$'* ]] || fail_ "another password: a new hash"; pass
[[ "$(panel_hash 'other-Pass-456' "$h2")" == "$h2" ]] || fail_ "a hash this makes is recognised next time"; pass
[[ "$(panel_hash 'first-Pass-123')" != "$h1" ]] || fail_ "each new hash has its own salt"; pass
h0=$(printf '%s' 'old-Pass-789' | argon2 "$(openssl rand -base64 16)" -id -t 4 -m 16 -p 6 -l 32 -e)   # what frontdoor-install wrote before
[[ "$(panel_hash 'old-Pass-789' "$h0")" == "$h0" ]] || fail_ "an install's hash from before is kept while it is the password's"; pass
[[ "$(panel_hash 'old-Pass-789' 'not-a-hash')" == '$argon2id$'* ]] || fail_ "something that is not a hash: a new one, never kept"; pass
! grep -nE 'argon2 [^|]*\$\{?(1|pass|pw)\b' services/olivetin/olivetin.sh lib/frontdoor.sh || fail_ "the password reaches argon2 on stdin, never in its argv"; pass
! grep -nE -- 'read -rs|--set-password' lib/frontdoor.sh services/olivetin/olivetin.sh mediastack.sh || fail_ "frontdoor-install asks nothing itself, and --set-password is gone (set-credentials panel)"; pass

# the config: the stack's username, quoted; read back as the install wrote it
CF=$T/cfg/olivetin; mkdir -p "$CF"
panel_config_render 'ops.admin' "$h1" > "$CF/config.yaml"
grep -qxF "    - username: 'ops.admin'" "$CF/config.yaml" || fail_ "the admin's name is the login's, quoted: $(grep -n username "$CF/config.yaml")"; pass
got=$( env_get() { echo "$T/cfg"; }; sudo() { "$@"; }; panel_installed_login )
[[ "$got" == "ops.admin"$'\t'"$h1" ]] || fail_ "the installed admin read back (name, hash): $got"; pass

# wire: the installed config follows the stack's — the groups' rename (Nov 2026)
# left the installed list naming 'admins': every admin shut out of the panel
pcf() { # pcf DRY [ENV-USER ENV-PASS] -> "fails=N restarts=N user=… group=…" (the config in $CF; .env's admin: none unless given)
    ( WIRE_DRY=$1 WIRE_FAILS=0 EU=${2:-} EP=${3:-}; rm -f "$T/restarts"
      env_get() { case "$1" in CONFIG_ROOT) echo "$T/cfg" ;; PANEL_ADMIN_USER) echo "$EU" ;; PANEL_ADMIN_PASSWORD) echo "$EP" ;; esac; }
      sudo() { if [[ "$1" == install ]]; then cp "${@: -2:1}" "${@: -1}"; else "$@"; fi; }
      svc_enabled() { [[ "$1" == olivetin ]]; }; ok() { :; }; info() { :; }
      fd_panel_restart() { echo r >> "$T/restarts"; }
      panel_config_follow >/dev/null 2>&1
      echo "fails=$WIRE_FAILS restarts=$( [[ -f "$T/restarts" ]] && wc -l < "$T/restarts" || echo 0) user=$(panel_installed_login | cut -f1) group=$(grep -oP 'matchUsergroups: \[\K[^]]+' "$CF/config.yaml")" )
}
sed -i "s/matchUsergroups: \[$PORTAL_ADMIN\]/matchUsergroups: [admins]/; s/usergroup: $PORTAL_ADMIN\$/usergroup: admins/" "$CF/config.yaml"   # as installed before the rename
[[ "$(pcf 1)" == "fails=0 restarts=0 user=ops.admin group=admins" ]] || fail_ "a dry run changes nothing: $(pcf 1)"; pass
[[ "$(pcf 0)" == "fails=0 restarts=1 user=ops.admin group=$PORTAL_ADMIN" ]] \
    || fail_ "the panel's list follows the portal's admin group, its installed admin kept (not .env's), one restart: $(pcf 0)"; pass
grep -qF "$h1" "$CF/config.yaml" || fail_ "the installed password hash kept"; pass
[[ "$(pcf 0)" == "fails=0 restarts=0 user=ops.admin group=$PORTAL_ADMIN" ]] || fail_ "as the stack writes it already: nothing, no restart: $(pcf 0)"; pass
# its admin follows .env when .env holds one: an install from before the panel's admin was a stack
# login kept its own while up recorded a new one in .env (found live, upgrading an 8 Nov install, Dec 2026)
[[ "$(pcf 0 ops.admin 'first-Pass-123')" == "fails=0 restarts=0 user=ops.admin group=$PORTAL_ADMIN" ]] || fail_ ".env's admin is the installed one: nothing, no restart: $(pcf 0 ops.admin 'first-Pass-123')"; pass
[[ "$(pcf 1 ops 'env-Pass-4567')" == "fails=0 restarts=0 user=ops.admin group=$PORTAL_ADMIN" ]] || fail_ "a dry run with .env's admin another: nothing changed: $(pcf 1 ops 'env-Pass-4567')"; pass
[[ "$(pcf 0 ops 'env-Pass-4567')" == "fails=0 restarts=1 user=ops group=$PORTAL_ADMIN" ]] || fail_ ".env's admin another: the panel follows it, one restart: $(pcf 0 ops 'env-Pass-4567')"; pass
h2=$(awk -F"'" '/^      password: /{print $2; exit}' "$CF/config.yaml")
[[ "$(panel_hash 'env-Pass-4567' "$h2")" == "$h2" && "$h2" != "$h1" ]] || fail_ "its hash is .env's password's now"; pass
[[ "$(pcf 0 ops 'env-Pass-4567')" == "fails=0 restarts=0 user=ops group=$PORTAL_ADMIN" ]] || fail_ "followed once: nothing more, no restart: $(pcf 0 ops 'env-Pass-4567')"; pass
grep -qxP 'after\tauthentik' services/olivetin/wire.tsv && declare -F olivetin_wire >/dev/null || fail_ "the panel is wired after authentik (olivetin_wire; its wire.tsv: after authentik — test-relations holds the order)"; pass
panel_config_render 'ops.admin' "$h1" > "$CF/config.yaml"   # as installed, for the checks below

# what records it: missing → recorded the stack's way; there → untouched; each, no terminal → stop
le() { # le MODE USER PASS STACK_USER -> "rc=N user pass" (le's .env in $T/le)
    ( printf 'STACK_LOGINS=%s\nPANEL_ADMIN_USER=%s\nPANEL_ADMIN_PASSWORD=%s\nSTACK_USER=%s\n' "$@" > "$T/le"
      env_get() { sed -n "s/^$1=//p" "$T/le"; }; env_set() { sed -i "s/^$1=.*/$1=$2/" "$T/le"; }; info() { :; }
      login_unified_password() { echo 'shared-Pass-1234'; }
      rc=0; ( login_ensure "$(olivetin_logins)" ) </dev/null >/dev/null 2>&1 || rc=$?
      echo "rc=$rc $(env_get PANEL_ADMIN_USER) $(env_get PANEL_ADMIN_PASSWORD)" )
}
[[ "$(le generated '' '' ops)" =~ ^rc=0\ ops\ [A-Za-z0-9]{16}$ ]] || fail_ "generated: the stack's username and a new password: $(le generated '' '' ops)"; pass
[[ "$(le unified '' '' ops)" == "rc=0 ops shared-Pass-1234" ]] || fail_ "unified: the shared password: $(le unified '' '' ops)"; pass
[[ "$(le generated keep keep-Pass-1234 ops)" == "rc=0 keep keep-Pass-1234" ]] || fail_ "a login there already is never changed"; pass
[[ "$(le each keep keep-Pass-1234 ops)" == "rc=0 keep keep-Pass-1234" ]] || fail_ "each, a login there already: a re-run goes on, never stopped for it"; pass
[[ "$(le each '' '' ops)" == "rc=1  " ]] || fail_ "each, without a terminal: stopped (configure types it), nothing recorded: $(le each '' '' ops)"; pass
[[ "$(le generated '' '' '')" == "rc=1  " ]] || fail_ "no stack username yet: stopped (configure), nothing recorded"; pass
# configure asks the panel first, so its login is among the ones it makes
[[ "$( svc_enabled_managed() { echo sonarr; }; svc_pending() { echo olivetin; }; svc_label() { :; }; logins_list | grep -c "PANEL_ADMIN_PASSWORD" )" == 1 ]] \
    || fail_ "a panel asked for now has its login listed (configure records it)"; pass
awk '/^questionnaire_run\(\)/,/^}/' lib/questionnaire.sh | grep -A1 '_configure_panel_offer' | grep '_configure_logins' >/dev/null \
    || fail_ "configure offers the panel right before the logins"; pass

# set-credentials panel: not enabled → skipped; not installed → a failure; installed → .env, the config, a restart; no hash → nothing changed
sp() { # sp ENABLED(0|1) INSTALLED(0|1) ARGON2-WORKS(0|1) -> "calls" ($T/sp: .env)
    ( : > "$T/spc"; echo "PANEL_ADMIN_PASSWORD=old" > "$T/sp"; EN=$1 INST=$2 AW=$3
      svc_enabled() { (( EN )); }; frontdoor_installed() { (( INST )); }; need_cmd() { :; }; info() { :; }; ok() { :; }; wfail() { echo wfail >> "$T/spc"; }
      env_get() { sed -n "s/^$1=//p" "$T/sp"; }; env_set() { sed -i "s/^$1=.*/$1=$2/" "$T/sp"; echo "env $1" >> "$T/spc"; }
      panel_hash() { (( AW )) && echo '$argon2id$x'; }
      fd_config_write() { echo "write $1" >> "$T/spc"; }; fd_panel_restart() { echo restart >> "$T/spc"; }
      sc_rotate_panel 'new-Pass-1234' >/dev/null 2>&1; echo "$(paste -sd'|' "$T/spc") $(env_get PANEL_ADMIN_PASSWORD)" )
}
[[ "$(sp 0 0 1)" == " old" ]] || fail_ "not enabled: skipped, nothing changed: $(sp 0 0 1)"; pass
[[ "$(sp 1 0 1)" == "wfail old" ]] || fail_ "enabled, not installed: a failure, nothing changed: $(sp 1 0 1)"; pass
[[ "$(sp 1 1 1)" == 'env PANEL_ADMIN_PASSWORD|write $argon2id$x|restart new-Pass-1234' ]] || fail_ "installed: .env, its hash written, the panel restarted: $(sp 1 1 1)"; pass
[[ "$(sp 1 1 0)" == "wfail old" ]] || fail_ "no hash: a failure, the old password kept everywhere: $(sp 1 1 0)"; pass

# doctor: the installed admin is .env's login
dp() { # dp USER PASS -> doctor's word
    ( env_get() { case $1 in CONFIG_ROOT) echo "$T/cfg" ;; PANEL_ADMIN_USER) echo "$DU" ;; PANEL_ADMIN_PASSWORD) echo "$DPW" ;; esac; }
      sudo() { "$@"; }; ok() { echo "OK $*"; }; d_fail() { echo "FAIL $1"; }; DU=$1 DPW=$2; olivetin_doctor )
}
[[ "$(dp ops.admin first-Pass-123)" == "OK the web panel's admin is the login in .env (ops.admin)" ]] || fail_ "doctor: the installed admin is .env's: $(dp ops.admin first-Pass-123)"; pass
[[ "$(dp ops.admin wrong-Pass-123)" == "FAIL the web panel's admin is not the login in .env" ]] || fail_ "doctor: another password: said"; pass
[[ "$(dp admin first-Pass-123)" == "FAIL the web panel's admin is not the login in .env" ]] || fail_ "doctor: another name: said"; pass
[[ "$(dp '' '')" == "FAIL the web panel's admin is not one of the stack's logins yet" ]] || fail_ "doctor: none in .env: said"; pass

echo "OK frontdoor: $checks checks (${#PANEL[@]} buttons)"
