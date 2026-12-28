#!/usr/bin/env bash
# lib/frontdoor.sh — the web front door's security boundary: constants,
# entity/status generation, the PANEL table, the forced-command wrapper, what
# the host is given (sudoers, key, host key, units) and the CLI-only
# frontdoor-install. How OliveTin shows the panel (its config, theme, passwd)
# is the provider's: services/olivetin/olivetin.sh (panel_*). Sourced by the entrypoint; relies on lib/common.sh
# primitives and the entrypoint's service/render helpers at call time.
# The wrapper heredoc lives here so the CI front-door audit covers it.

# =============================================================== frontdoor --
# OliveTin web front door: a browser panel of buttons/dropdowns over this
# script's SAFE verbs. Zero new capability — every button is one narrow SSH
# call that lands, on the host, as `sudo mediastack.sh <verb> <arg>` through a
# forced-command wrapper that whitelists verbs and rejects shell metacharacters.
# The container is unprivileged (no docker.sock, non-root, all host-provided
# files read-only). Path to root is guarded twice (forced-command key + narrow
# sudoers) and the mediastack.sh injection-safety the CI audit enforces.
#
# frontdoor-install is CLI-ONLY and never exposed through the panel — it writes
# host users, sudoers, keys and a password. It is idempotent: safe to re-run.
FRONTDOOR_USER=olivetin
FRONTDOOR_WRAPPER=/usr/local/bin/olivetin-frontdoor
FRONTDOOR_SUDOERS=/etc/sudoers.d/mediastack-frontdoor

frontdoor_installed() { [[ -f "$(env_get CONFIG_ROOT)/olivetin/passwd" ]]; }   # the file only frontdoor-install writes

frontdoor_require() { # up: the panel's container mounts files only frontdoor-install writes
    svc_enabled olivetin || return 0
    local pw; pw="$(env_get CONFIG_ROOT)/olivetin/passwd"
    frontdoor_installed && return 0
    [[ -d "$pw" ]] && die "the web panel (olivetin) is enabled but not installed, and $pw is a directory docker made at a failed start — remove it (sudo rm -r '$pw'), then: ./mediastack.sh frontdoor-install"
    die "the web panel (olivetin) is enabled but not installed — run: ./mediastack.sh frontdoor-install (or: ./mediastack.sh disable olivetin)"
}

frontdoor_teardown() { footprint_remove panel; }   # everything frontdoor-install placed (lib/footprint.sh: fp_panel)

# frontdoor_status_json: JSONL for the panel's live up/down tiles — one
# {name,state,health,glyph} record per enabled service. The glyph is computed
# HERE because the panel container has no docker access; the host owns it.
# ✅ = running (healthy or no healthcheck), ⚠️ = running but unhealthy/starting,
# ❌ = not running.
frontdoor_status_json() {
    render; c_inspect_all
    local s cn st h glyph cls
    for s in $(svc_enabled_managed); do
        cn=$(svc_cname "$s"); st=$(c_state "$cn"); h=$(c_health "$cn")
        case "$st" in
            running) case "$h" in healthy|-) glyph="✅"; cls="ms-up" ;; *) glyph="⚠️"; cls="ms-warn" ;; esac ;;
            *)       glyph="❌"; cls="ms-down" ;;
        esac
        jq -nc --arg name "$s" --arg state "$st" --arg health "$h" --arg glyph "$glyph" --arg cls "$cls" \
            '{name:$name,state:$state,health:$health,glyph:$glyph,cls:$cls}'
    done
}

# frontdoor-refresh: (re)write the entity lists that back the panel dropdowns
# and the live status tiles. Runs on the HOST via the mediastack-frontdoor-
# refresh timer, once at install, and on demand from the panel's Refresh button,
# so the panel container needs no docker access and no dependency on OliveTin's
# in-container scheduler. It is front-door-exposed (0-arg, whitelisted): all it
# does is regenerate these entity files.
cmd_frontdoor_refresh() {
    load_env
    local ent; ent="$(env_get CONFIG_ROOT)/olivetin/entities"
    sudo test -d "$ent" || { info "front door not installed — nothing to refresh"; return 0; }
    # enable dropdown offers what you CAN enable (currently disabled), and so on.
    cmd_list disabled  --json | sudo tee "$ent/enable.json"  >/dev/null
    cmd_list enabled   --json | sudo tee "$ent/disable.json" >/dev/null
    cmd_list vpntoggle --json | sudo tee "$ent/vpn.json"     >/dev/null
    cmd_list wire      --json | sudo tee "$ent/wire.json"    >/dev/null
    cmd_list held      --json | sudo tee "$ent/held.json"    >/dev/null
    sudo rm -f "$ent/pinned.json"   # its name before holds were called held (Dec 2026)
    frontdoor_status_json     | sudo tee "$ent/status.json"  >/dev/null
    sudo chown "$FRONTDOOR_USER:$FRONTDOOR_USER" \
        "$ent"/enable.json "$ent"/disable.json "$ent"/vpn.json "$ent"/wire.json "$ent"/held.json "$ent"/status.json
    sudo chmod 644 \
        "$ent"/enable.json "$ent"/disable.json "$ent"/vpn.json "$ent"/wire.json "$ent"/held.json "$ent"/status.json
    ok "refreshed OliveTin entity lists + status tiles"
}

# --- front-door static payloads (kept in this file so the CI audit covers the
#     wrapper; emitted verbatim, byte-for-byte identical to the former inline
#     heredocs). See cmd_frontdoor_install for how they are assembled. ---
_fd_wrapper_src() {
    cat <<'FRONTDOOR_WRAPPER'
#!/usr/bin/env bash
# olivetin-frontdoor — SSH forced-command wrapper (the path-to-root chokepoint).
# authorized_keys pins this as the ONLY command the olivetin key may run; the
# client's request arrives in $SSH_ORIGINAL_COMMAND. We whitelist the charset,
# then the whole command: it must be exactly one a panel button runs. argv
# (never a shell string) goes to mediastack.sh via a narrow sudo entry. No
# arbitrary evaluation, no interpolating shell: injection has nowhere to land.
set -euo pipefail
MEDIASTACK="__MEDIASTACK__"
cmd=${SSH_ORIGINAL_COMMAND:-}
[[ -n "$cmd" ]] || { echo "frontdoor: no command supplied" >&2; exit 2; }
[[ "$cmd" =~ ^[a-z0-9]([a-z0-9' '-]*[a-z0-9])?$ ]] \
    || { echo "frontdoor: rejected — illegal characters" >&2; exit 3; }
read -r -a argv <<<"$cmd"
# the buttons' commands, generated from the panel's PANEL table (lib/frontdoor.sh)
# at frontdoor-install: a verb's other forms never pass, only the ones a button runs
SHAPES=(
__SHAPES__
)
for shape in "${SHAPES[@]}"; do
    [[ "$cmd" =~ $shape ]] && exec sudo -n "$MEDIASTACK" "${argv[@]}"
done
echo "frontdoor: '${argv[0]}' in this form not permitted (no panel button runs it)" >&2; exit 4
FRONTDOOR_WRAPPER
}

_fd_wrapper_render() { # _fd_wrapper_render MEDIASTACK-PATH -> the wrapper, whitelist from PANEL
    local shapes sh safe='^\^[][a-z0-9 |()*-]+\$$'   # anchored, and nothing a single-quoted string could break on
    shapes=$(_fd_panel_shapes) || die "frontdoor: PANEL holds a command the wrapper cannot pin (see above)"
    while read -r sh; do
        [[ "$sh" =~ $safe ]] || die "frontdoor: PANEL yields an unsafe shape '$sh'"
    done <<<"$shapes"
    # literal substitution (no regex, no escapes): the path and shapes arrive as they are
    _fd_wrapper_src | MS="$1" SHAPES=$(sed "s/.*/    '&'/" <<<"$shapes") awk '
        $0 == "__SHAPES__" { print ENVIRON["SHAPES"]; next }
        (i = index($0, "__MEDIASTACK__")) { $0 = substr($0, 1, i - 1) ENVIRON["MS"] substr($0, i + 14) }
        { print }'
}

# ---- the panel: ONE table, everything else generated from it ----
# One line per button: group~title~icon~timeout~command~confirm~flags
#   command   the mediastack.sh argv the button runs. Arguments come ONLY from
#             placeholders — there is no free-text input type at all:
#               {NAME:entity=ENTITY:Title}   dropdown fed by a host-refreshed list
#               {NAME:choices=a,b:Title}     fixed choices
#   confirm   Label|help — the checkbox label (keep it short: the dialog's label
#             column is as wide as its longest label) and the line of help
#             shown beside it; empty = no confirmation step
#   flags     single = one run at a time (maxConcurrent: 1)
# The wrapper's whitelist is DERIVED from the command column at
# frontdoor-install (_fd_wrapper_render): one pinned shape per button, so a
# command passes the panel's key exactly when a button here runs it, in that
# form — a verb's other forms (access grant, notify clear) never do. Adding a
# line here is the security decision: review it as one (docs/frontdoor-safety.md).
PANEL=(
    "Diagnostics~Doctor~🩺~300~doctor~~"
    "Diagnostics~Status~📊~120~status~~"
    "Diagnostics~VPN leak test~🛡️~300~leak-test~~"
    "Diagnostics~View logs~📜~60~logs {svc:entity=svc_logs:Service} --no-follow~~"
    "Diagnostics~Verify wiring~✅~300~wire --verify~~"
    "Diagnostics~Test notifications~🔔~60~notify test {stream:choices=ops,users,all:Stream}~Confirm|Sends a test message to everyone on that stream (all: every stream) — users and all reach the household.~"
    "Services~Enable service~▶️~180~enable {svc:entity=svc_enable:Service to enable}~Confirm~"
    "Services~Disable service~⏹️~180~disable {svc:entity=svc_disable:Service to disable}~Confirm~"
    "Services~Toggle VPN~🔒~300~vpn-apply {svc:entity=svc_vpn:Service} {state:choices=on,off:VPN}~Confirm|Restarts the VPN and every service behind it — about 1 minute; downloads resume.~"
    "Services~Wire service~🔗~180~wire {svc:entity=svc_wire:Service to wire}~Confirm~"
    "Maintenance~Update stack~⬆️~300~update~Confirm|Takes a restore point, then pulls and applies new images for every service.~single"
    "Maintenance~Backup now~💾~300~backup~Confirm|Stops the stack briefly and writes a new restore point.~single"
    "Maintenance~Verify backup~🔍~120~backup verify~~"
    "Maintenance~Rollback service~⏮️~300~rollback {svc:entity=svc_rollback:Service to roll back} --yes~Confirm|Returns it to the image it ran before, with its config from then (its data since is replaced; the current folder is kept), then holds it there.~"
    "Maintenance~Release a held service~📌~180~unhold {svc:entity=svc_held:Service to release}~Confirm|Back to the version the stack ships: the next update includes it again.~"
    "Maintenance~Apply / reconcile~🔁~300~up~Confirm|Applies pending changes; services whose settings changed restart.~single"
    "Maintenance~Fix perms~🔧~120~fix-perms {svc:entity=svc_fixperms:Service}~Confirm~"
    "Maintenance~Restore points~🗂️~60~backup list~~"
    "Maintenance~TRaSH preview~🔎~300~trash-sync --dry-run~~"
    "Maintenance~TRaSH sync~🎯~300~trash-sync~Confirm|Applies the TRaSH Guides quality profiles to the arrs (the preview shows what changes).~single"
    "Maintenance~Refresh panel~♻️~60~frontdoor-refresh~~"
    "People~Invite someone~✉️~60~invite --expires {days:choices=7,1,30:Expires in (days)} --link-only~Confirm|Copy the link with the copy button and send it — don't open it yourself: it's theirs. Single use with the portal.~"
    "People~Who has access~🔑~60~access~~"
    "People~Accounts~👥~60~users~~"
)
# shellcheck disable=SC2034  # read by panel_config_render (services/olivetin/olivetin.sh)
declare -A PANEL_GROUP_NOTE=(
    [Diagnostics]="diagnostics (read-only)"
    [Services]="services (pick one from the dropdown; confirm to run)"
    [Maintenance]="maintenance"
    [People]="people (the portal's accounts; Wizarr: Invite only)"
)
FD_PLACEHOLDER='\{([a-z]+):(entity|choices)=([^:}]+):([^}]*)\}'

_fd_panel_argv() { # _fd_panel_argv COMMAND -> the argv with placeholders as {{ NAME }}
    local cmd="$1" out=""
    while [[ "$cmd" =~ $FD_PLACEHOLDER ]]; do
        out+="${cmd%%"${BASH_REMATCH[0]}"*}{{ ${BASH_REMATCH[1]} }}"
        cmd=${cmd#*"${BASH_REMATCH[0]}"}
    done
    echo "$out$cmd"
}
_fd_panel_shapes() { # one anchored regex per button command, sorted: what the wrapper lets through
    local row title cmd rest pre tok c ph kind src bad=0 shape; local -a out=() words
    for row in "${PANEL[@]}"; do
        IFS='~' read -r _ title _ _ cmd _ _ <<<"$row"
        shape="" rest=$cmd
        while :; do
            # the plain words before the next placeholder (or to the end), then the placeholder itself
            if [[ "$rest" =~ $FD_PLACEHOLDER ]]; then pre=${rest%%"${BASH_REMATCH[0]}"*}; else pre=$rest; fi
            read -r -a words <<<"$pre"
            for tok in "${words[@]}"; do
                [[ "$tok" =~ ^[a-z0-9-]+$ ]] || { echo "button '$title': '$tok' is not a plain word" >&2; bad=1; }
                shape+="${shape:+ }$tok"
            done
            [[ "$rest" =~ $FD_PLACEHOLDER ]] || break
            ph=${BASH_REMATCH[0]} kind=${BASH_REMATCH[2]} src=${BASH_REMATCH[3]}
            if [[ "$kind" == entity ]]; then
                tok='[a-z0-9][a-z0-9-]*'   # an entity's value: a name, never a flag
            else
                IFS=, read -r -a words <<<"$src"
                for c in "${words[@]}"; do
                    [[ "$c" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "button '$title': choice '$c' is not a plain word" >&2; bad=1; }
                done
                tok="(${src//,/|})"
            fi
            shape+="${shape:+ }$tok"
            rest=${rest#*"$ph"}
        done
        out+=("^$shape\$")
    done
    printf '%s\n' "${out[@]}" | sort -u
    return "$bad"
}

# ---- what frontdoor-install writes, as pure renderers (same inputs, same bytes;
# scripts/test-snapshot.sh pins each, scripts/test-safety.sh holds their rules) ----
_fd_sudoers_render() { # _fd_sudoers_render SCRIPT -> the sudoers file: the panel user may sudo only SCRIPT
    printf '# Managed by mediastack.sh frontdoor-install. Do not edit.\n%s ALL=(root) NOPASSWD: %s\n' \
        "$FRONTDOOR_USER" "$1"
}
_fd_authkeys_render() { # _fd_authkeys_render WRAPPER PUBKEY -> the one authorized_keys line: forced command, nothing else
    printf 'command="%s",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding %s\n' "$1" "$2"
}
_fd_known_hosts_render() { # stdin: the host's ed25519 .pub -> known_hosts, labelled for the name the container uses
    awk '{print "host.docker.internal", $1, $2}'
}
_fd_refresh_service_render() {
    cat <<EOF
[Unit]
Description=Mediastack OliveTin entity-list refresh
After=docker.service
$FAILURE_HOOK
[Service]
Type=oneshot
WorkingDirectory=$SCRIPT_DIR
ExecStart=$SCRIPT_DIR/mediastack.sh frontdoor-refresh
EOF
}
_fd_refresh_timer_render() {
    cat <<EOF
[Unit]
Description=Refresh OliveTin entity lists
[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
Persistent=true
[Install]
WantedBy=timers.target
EOF
}

fd_config_write() { # fd_config_write HASH [USER] — the panel's config.yaml from the PANEL table and its admin (.env's unless named), owned as the install leaves it; FD_CFG_CHANGED=1 when it differs
    local cfg ctmp; cfg="$(env_get CONFIG_ROOT)/olivetin/config.yaml"; ctmp=$(mktemp)
    panel_config_render "${2:-$(env_get PANEL_ADMIN_USER)}" "$1" > "$ctmp"
    FD_CFG_CHANGED=0; sudo cmp -s "$ctmp" "$cfg" 2>/dev/null || FD_CFG_CHANGED=1
    sudo install -m 0640 -o "$FRONTDOOR_USER" -g "$FRONTDOOR_USER" "$ctmp" "$cfg"; rm -f "$ctmp"
}

fd_panel_restart() { # the panel's sign-in settings load only at its start (OliveTin: "requires restart"); not running: nothing to do
    [[ "$(c_state "$(svc_cname olivetin)")" == running ]] || return 0
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    # gate-ok: the admin panel — nobody's use is counted in it
    sudo docker restart "$(svc_cname olivetin)" >/dev/null && ok "restarted the panel: its new settings load at start" \
        || warn "the panel's new settings need a restart: sudo docker restart $(svc_cname olivetin)"   # gate-ok: a command shown, not run
}

# ---- frontdoor-install's steps: cmd_frontdoor_install (below) runs them in
# order. Each reads and sets its locals (bash's dynamic scope): script
# sudo_targets otdir keydir ent, ot_uid ot_gid ot_home, akdir, hash ----
fd_user_ensure() { # 1 -> ot_uid ot_gid ot_home: the panel's own host user, no login of its own
    # 1. Unprivileged, no-login host user. --system + nologin: it can never open
    #    an interactive session; its ONLY reachable path is the forced-command
    #    key below. Distinct from the repo owner so mode-755 on the script is a
    #    real barrier (verified in step 3).
    # what an earlier, wrong start left behind is named with its fix, never
    # worked around: a user this verb did not make, a file mount made a directory
    local f
    for f in "$otdir/config.yaml" "$otdir/passwd" "$keydir/id_ed25519" "$keydir/known_hosts"; do
        sudo test -d "$f" && die "$f is a directory, where the panel needs a file (made by an older provisioning or a failed start) — remove it: sudo rmdir '$f', then run this again"
    done
    if id -u "$FRONTDOOR_USER" >/dev/null 2>&1 && ! getent group "$FRONTDOOR_USER" >/dev/null; then
        die "host user '$FRONTDOOR_USER' exists but was not made by frontdoor-install (no group of its own) — remove it: sudo userdel $FRONTDOOR_USER, then run this again"
    fi
    if id -u "$FRONTDOOR_USER" >/dev/null 2>&1; then
        ok "host user '$FRONTDOOR_USER' already present"
    else
        sudo useradd --system --create-home --shell /bin/sh "$FRONTDOOR_USER"
        ok "created host user '$FRONTDOOR_USER' (system, /bin/sh)"
    fi
    # sshd execs the forced command via this shell
    [[ "$(getent passwd "$FRONTDOOR_USER" | cut -d: -f7)" == /bin/sh ]] || sudo usermod -s /bin/sh "$FRONTDOOR_USER"
    ot_uid=$(id -u "$FRONTDOOR_USER"); ot_gid=$(id -g "$FRONTDOOR_USER")
    ot_home=$(getent passwd "$FRONTDOOR_USER" | cut -d: -f6)
    [[ -n "$ot_home" ]] || die "could not resolve $FRONTDOOR_USER home directory"
    # The container runs as this same numeric uid/gid so it can read its key and
    # write its own entity cache, without any file being world-readable.
    env_set OLIVETIN_UID "$ot_uid"; env_set OLIVETIN_GID "$ot_gid"
}

fd_sudo_target_lock() { # 2-3: the script and its libraries unwritable by that user — or nothing changes
    local t
    # 2. Harden the sudo target: owner keeps write (upgrade git-pulls as the repo
    #    owner), group/other read-only. With a distinct olivetin user this makes
    #    the script unwritable by the front door — asserted next.
    sudo chmod 755 "$script"
    # go-w, not 644: a mode git tracks (lib/report-heartbeat.sh is 755, its unit
    # runs it) changed here leaves the tree dirty, and upgrade refuses it
    sudo chmod go-w "$SCRIPT_DIR"/lib/*.sh         # sourced as root; must not be writable

    # 3. THE load-bearing check: prove olivetin cannot rewrite what it can run as
    #    root. If it can, the whole model is void — fail loud, change nothing.
    for t in "${sudo_targets[@]}"; do
        if sudo -u "$FRONTDOOR_USER" /usr/bin/test -w "$t"; then
            die "SECURITY: '$FRONTDOOR_USER' can WRITE $t — a compromise would run as root.
  Fix perms/ownership so $FRONTDOOR_USER cannot write it (it must share no write-group with the owner)."
        fi
    done
    ok "verified: '$FRONTDOOR_USER' cannot write the sudo target ($script) or its libraries"
}

fd_sudoers_install() { # 4: it may sudo this script only
    # 4. Narrow sudoers: olivetin may sudo ONLY this script (no password). The
    #    wrapper (step 5) is what bounds WHICH verbs; sudoers bounds WHICH binary.
    #    Validated with visudo -c before install so a typo can't wedge sudo.
    local stmp; stmp=$(mktemp)
    _fd_sudoers_render "$script" > "$stmp"
    sudo visudo -cf "$stmp" >/dev/null || { rm -f "$stmp"; die "sudoers validation failed — not installed."; }
    sudo install -m 0440 -o root -g root "$stmp" "$FRONTDOOR_SUDOERS"; rm -f "$stmp"
    ok "sudoers installed: $FRONTDOOR_USER may sudo only $script"
}

fd_ssh_install() { # 5-6 -> akdir: its key, the forced-command wrapper, the pinned authorized_keys and the host's key
    # 5. Dedicated key + forced-command wrapper + pinned authorized_keys.
    sudo mkdir -p "$keydir"
    if sudo test -f "$keydir/id_ed25519"; then
        ok "ssh keypair already present"
    else
        sudo ssh-keygen -t ed25519 -N '' -C 'olivetin-frontdoor' -f "$keydir/id_ed25519" >/dev/null </dev/null   # never a prompt nobody sees
        ok "generated ed25519 keypair"
    fi
    # Install the wrapper (embedded below as a literal heredoc — kept in this
    # file so the CI front-door audit covers it too), pinned to this script.
    local wtmp; wtmp=$(mktemp)
    _fd_wrapper_render "$script" > "$wtmp"
    sudo install -m 0755 -o root -g root "$wtmp" "$FRONTDOOR_WRAPPER"; rm -f "$wtmp"
    ok "forced-command wrapper installed at $FRONTDOOR_WRAPPER"

    local pub
    akdir="$ot_home/.ssh"
    pub=$(sudo cat "$keydir/id_ed25519.pub")
    sudo mkdir -p "$akdir"
    _fd_authkeys_render "$FRONTDOOR_WRAPPER" "$pub" | sudo tee "$akdir/authorized_keys" >/dev/null
    sudo chown -R "$FRONTDOOR_USER:$FRONTDOOR_USER" "$akdir"
    sudo chmod 700 "$akdir"; sudo chmod 600 "$akdir/authorized_keys"
    ok "authorized_keys pinned (forced command, no pty, no forwarding)"

    # 6. known_hosts for the container->host hop. The host key is IP-independent,
    #    so scan it via loopback and label it for the name the container uses
    #    (host.docker.internal). StrictHostKeyChecking stays ON in the panel.
    local hostpub=/etc/ssh/ssh_host_ed25519_key.pub
    sudo test -f "$hostpub" || die "host ed25519 key $hostpub not found — is openssh-server installed?"
    # authoritative source; ssh-keyscan can capture the banner line instead of the key
    sudo cat "$hostpub" | _fd_known_hosts_render | sudo tee "$keydir/known_hosts" >/dev/null
    ok "pinned host key for host.docker.internal (from $hostpub)"
}

fd_config_install() { # 7-9: the panel's admin, its config, theme and passwd, its folder's owner
    local old="" hash
    # 7. The panel's admin: one of the stack's own logins (lib/logins.sh) — its
    #    name and password in .env, recorded here when missing, as configure
    #    records the others. The config holds only the password's argon2id hash,
    #    kept while it is still that password's (no needless restart). The
    #    password reaches argon2 on stdin, never argv or the process list.
    login_ensure "$(logins_of olivetin)"
    old=$(panel_installed_login | cut -f2)
    hash=$(panel_hash "$(env_get PANEL_ADMIN_PASSWORD)" "$old") || die "argon2 did not produce an argon2id hash — aborting."
    if [[ -n "$old" && "$hash" == "$old" ]]; then ok "the panel's admin: unchanged ($(env_get PANEL_ADMIN_USER))"
    else ok "the panel's admin: $(env_get PANEL_ADMIN_USER), its password hashed (argon2id)"; fi

    # 8. Write the OliveTin config.
    sudo mkdir -p "$otdir" "$ent"
    fd_config_write "$hash"
    ok "wrote $otdir/config.yaml"

    # Theme: pack the per-service status rows into a coloured, wrapping grid.
    # :has() scopes the flex override to the dashboard that has status tiles, so
    # other views (Diagnostics/Entities/Logs) are untouched. Class names come
    # from the status fieldset (ms-status) and the host-computed cls field.
    local themedir="$otdir/custom-webui/themes/mediastack"
    sudo mkdir -p "$themedir"
    local ttmp; ttmp=$(mktemp)
    panel_theme_render > "$ttmp"
    sudo install -m 0644 -o "$FRONTDOOR_USER" -g "$FRONTDOOR_USER" "$ttmp" "$themedir/theme.css"; rm -f "$ttmp"
    ok "wrote $themedir/theme.css"

    # Minimal passwd so the container ssh client can resolve its own uid
    # (it runs as OLIVETIN_UID:GID, which is absent from the image passwd).
    panel_passwd_render "$ot_uid" "$ot_gid" | sudo tee "$otdir/passwd" >/dev/null
    sudo chmod 644 "$otdir/passwd"
    ok "wrote $otdir/passwd (uid $ot_uid resolvable in-container)"

    # 9. Ownership: the container runs as OLIVETIN_UID and owns its whole config
    #    tree, so OliveTin can persist sessions and themes under /config. The
    #    private key stays 600; config.yaml/known_hosts are read-only mounts.
    sudo chown -R "$FRONTDOOR_USER:$FRONTDOOR_USER" "$otdir"
    sudo chmod 755 "$otdir" "$ent"; sudo chmod 700 "$keydir"
    sudo chmod 600 "$keydir/id_ed25519"
    sudo chmod 644 "$keydir/id_ed25519.pub" "$keydir/known_hosts" "$otdir/passwd"
    sudo chmod 640 "$otdir/config.yaml"
}

fd_enable() { # 10: in the profiles, its refresh timer on, its lists filled now
    # 10. Enable the profile (container defined in services/olivetin/compose.yml).
    if svc_enabled olivetin; then
        ok "'olivetin' already in COMPOSE_PROFILES"
    else
        env_set COMPOSE_PROFILES "$(env_get COMPOSE_PROFILES | tr ',' '\n' | awk 'NF && !seen[$0]++; END{print "olivetin"}' | paste -sd, -)"
        ok "added 'olivetin' to COMPOSE_PROFILES"
    fi

    # Host-side entity-refresh timer: fills the dropdowns from the host, every
    # 5 min and on boot. No userless OliveTin action, no container write needed.
    failure_unit_ensure
    _fd_refresh_service_render | sudo tee "$SYSTEMD_DIR/mediastack-frontdoor-refresh.service" >/dev/null
    _fd_refresh_timer_render   | sudo tee "$SYSTEMD_DIR/mediastack-frontdoor-refresh.timer" >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable --now mediastack-frontdoor-refresh.timer >/dev/null 2>&1 \
        || die "the panel's refresh timer did not start — its lists would go stale: systemctl status mediastack-frontdoor-refresh.timer"
    ok "entity-refresh timer installed (every 5 min)"
    cmd_frontdoor_refresh   # populate now so dropdowns render on first start
}

fd_verify() { # 11: both narrowings hold, before it says it is ready
    local t
    # 11. Re-verify both narrowings before declaring success.
    for t in "${sudo_targets[@]}"; do
        sudo -u "$FRONTDOOR_USER" /usr/bin/test -w "$t" \
            && die "post-check FAILED: $FRONTDOOR_USER can write $t."
    done
    sudo visudo -cf "$FRONTDOOR_SUDOERS" >/dev/null \
        || die "post-check FAILED: installed sudoers is invalid."
    grep -q '^command=' "$akdir/authorized_keys" 2>/dev/null \
        || sudo grep -q '^command=' "$akdir/authorized_keys" \
        || die "post-check FAILED: authorized_keys is not forced-command pinned."
    ok "both narrowings verified (forced-command key + narrow sudoers)"
}

cmd_frontdoor_install() {
    load_env
    need_cmd argon2; need_cmd openssl; need_cmd ssh-keygen
    local script="$SCRIPT_DIR/mediastack.sh"
    # mediastack.sh sources lib/*.sh, and sudo runs the lot as root — so every lib
    # is part of the same root-executed surface and must be non-writable too.
    local sudo_targets=("$script" "$SCRIPT_DIR"/lib/*.sh)
    local otdir keydir ent
    otdir="$(env_get CONFIG_ROOT)/olivetin"; keydir="$otdir/ssh"; ent="$otdir/entities"

    hr "OliveTin front door — install"

    local ot_uid ot_gid ot_home akdir
    fd_user_ensure
    fd_sudo_target_lock
    fd_sudoers_install
    fd_ssh_install
    fd_config_install
    fd_enable
    fd_verify
    if (( FD_CFG_CHANGED )); then fd_panel_restart; fi

    echo
    hr "Front door ready"
    # the panel is served only through Traefik (no host port): no domain, no URL
    local url signin; url=$(svc_url olivetin)
    if [[ "$url" != https://* ]]; then
        if svc_enabled traefik; then url="https://$(svc_subdomain olivetin).<your domain> — once ./mediastack.sh up has set up Traefik"
        else url="none — the panel is served through Traefik: ./mediastack.sh enable traefik"; fi
    fi
    if signin_is authentik; then signin="Sign in through the portal ($PORTAL_ADMIN group); its own admin, $(env_get PANEL_ADMIN_USER), is the way in without it."
    else signin="Log in as $(env_get PANEL_ADMIN_USER) — its password: ./mediastack.sh credentials (change it: set-credentials panel)."; fi
    # a step of configure's chain: up is its next step
    [[ -n "${MS_CHAIN:-}" ]] || echo "Bring it up:   ./mediastack.sh up        (starts the 'olivetin' container)"
    cat <<EOT
Reach it:      $url  (LAN)
$signin

Worth confirming once, with the panel up:
  * sshd accepts the olivetin key from containers (host-gateway reachable, sshd up)
  * dropdowns are filled now and every 5 min by mediastack-frontdoor-refresh.timer
EOT
}
