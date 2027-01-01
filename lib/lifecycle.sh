#!/usr/bin/env bash
# lib/lifecycle.sh — the host side of the stack's life: `install` (host
# dependencies), `add-mount` (guided NFS/SMB mount), `upgrade` (mediastack
# itself), `uninstall` and `nuke`. Sourced by the entrypoint; relies on
# lib/common.sh and the entrypoint's compose/service helpers at call time.

# --------------------------------------------------------------- install --
leak_tools_install() { # leak-test reads the host's traffic: conntrack (flows), tcpdump (a probe's packets)
    local p need=()
    for p in $LEAK_TOOLS; do
        if host_pkg_installed "$p"; then
            host_pkg_ours "$p" || info "$p already on this host — yours: uninstall keeps it"
        else need+=("$p"); fi
    done
    (( ${#need[@]} )) || return 0
    info "Installing leak-test's tools (${need[*]})..."
    host_apt install -y -qq "${need[@]}" >/dev/null || die "apt could not install ${need[*]} (its error is above)."
    for p in "${need[@]}"; do host_pkg_mark "$p"; done
    ok "${need[*]} installed — uninstall removes them again"
}

# The Compose versions the stack renders on, found by running test-render on
# each (29 Nov 2026): below 2.24.6 a service from an included file cannot be
# overridden ("conflicts with imported resource"), and 2.29.0 drops
# ${VAR:-default}s (2.29.1 fixed it). Install said 2.24.0 and only warned. CI
# runs test-render on COMPOSE_MIN itself, so the floor stays true.
COMPOSE_MIN=2.24.6
COMPOSE_BROKEN=" 2.29.0 "
compose_unsupported() { # [VERSION] -> why this compose cannot run the stack; nothing when it can
    local cv=${1:-}
    [[ -n "$cv" ]] || cv=$(sudo docker compose version --short 2>/dev/null) || { echo "docker compose is not installed"; return 0; }
    cv=${cv#v}
    if [[ "$(printf '%s\n%s\n' "$cv" "$COMPOSE_MIN" | sort -V | sed -n 1p)" != "$COMPOSE_MIN" ]]; then
        echo "compose $cv is older than $COMPOSE_MIN, the oldest the stack renders on"
    elif [[ "$COMPOSE_BROKEN" == *" $cv "* ]]; then
        echo "compose $cv is a release the stack cannot render on (it drops \${VAR:-default}s; the next release fixed it)"
    fi
}

OS_RELEASE=/etc/os-release   # which OS install is on (a test points it at a fixture)
cmd_install() { # install [--answers FILE] [--domain D] [--services a,b] [--signin X] — the host's dependencies, then configure (with the answers, it asks nothing)
    answers_opts "$@"
    (( ${#ANSWERS_REST[@]} == 0 )) || die "unknown argument '${ANSWERS_REST[0]}' for 'install' (accepts: --answers FILE, --domain D, --services a,b, --signin none|wizarr|authentik)"
    sudo_unattended_check
    hr "Host dependencies"
    [[ -r "$OS_RELEASE" ]] || die "Cannot read $OS_RELEASE — unsupported OS."
    # shellcheck disable=SC1090  # the host's own: ID, VERSION_CODENAME, PRETTY_NAME
    source "$OS_RELEASE"
    case "${ID:-}" in
        debian|ubuntu) ok "Detected ${PRETTY_NAME}" ;;
        *) die "This installer supports Debian/Ubuntu (apt). Detected: ${PRETTY_NAME:-unknown}.
  Docker + compose $COMPOSE_MIN+, jq $JQ_MIN+, curl and git installed manually will also work." ;;
    esac
    local base_pkgs="curl git jq ca-certificates argon2 rsync"   # rsync: cross-filesystem root moves (configure)
    info "Installing base packages (${base_pkgs// /, })..."
    host_apt update -qq
    # shellcheck disable=SC2086  # one package per word
    host_apt install -y -qq $base_pkgs >/dev/null
    local jqwhy; jqwhy=$(jq_unsupported)
    [[ -z "$jqwhy" ]] || die "$jqwhy. $JQ_FLOOR_HINT; this is ${PRETTY_NAME:-unknown}."
    leak_tools_install
    if ! command -v docker >/dev/null 2>&1; then
        info "Installing Docker from Docker's official repository..."
        sudo install -m 0755 -d /etc/apt/keyrings
        sudo curl -fsSL "https://download.docker.com/linux/${ID}/gpg" -o /etc/apt/keyrings/docker.asc   # curl-ok: a public file, written as root
        sudo chmod a+r /etc/apt/keyrings/docker.asc
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/${ID} ${VERSION_CODENAME} stable" \
            | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
        host_apt update -qq
        host_apt install -y -qq docker-ce docker-ce-cli containerd.io docker-compose-plugin >/dev/null
        ok "Docker installed"
    else
        ok "Docker already present: $(docker --version)"
    fi
    local cv why
    cv=$(sudo docker compose version --short 2>/dev/null || echo "0"); cv=${cv#v}
    why=$(compose_unsupported "$cv")
    [[ -z "$why" ]] || die "$why — upgrade the compose plugin: sudo apt-get install --only-upgrade docker-compose-plugin"
    ok "docker compose $cv"
    echo; hr "Dependencies ready"
    cat <<'EOT'
Next: ./mediastack.sh configure — the guided setup. Quick (the default) asks
only what has no sensible default: which services, how people sign in, and
your VPN — HAVE THIS READY: a NordVPN access token (nordvpn.com -> Services
-> NordVPN -> "Set up NordVPN manually"), or your provider's WireGuard key
or OpenVPN login (some also give a certificate file), or your own config file.
With HTTPS: your domain and its Cloudflare token. Then it starts everything,
connects the apps and checks the result, step by step.
EOT
    # install carries on into configure (docs/design-install.md, "The flow"); answers given: without asking
    if (( ${#ANSWERS_OPTS[@]} )); then
        echo; exec bash "$SCRIPT_DIR/mediastack.sh" configure "${ANSWERS_OPTS[@]}"
    fi
    if [[ -t 0 ]] && confirm_yes "Configure now?"; then
        echo; exec bash "$SCRIPT_DIR/mediastack.sh" configure
    fi
}

# ----------------------------------------------------- upgrade/uninstall --
cmd_upgrade() {
    need_cmd git
    # second half, run by the freshly pulled script (see the hand-over below)
    if [[ -n "${MS_UPGRADE_FROM:-}" ]]; then upgrade_finish "$MS_UPGRADE_FROM"; return; fi
    # -uno: untracked files (.env, custom/, local/) are deployment state,
    # not a pull hazard — only tracked modifications block an upgrade.
    [[ -z "$(git status --porcelain -uno 2>/dev/null)" ]] || die "Working tree has local changes to tracked files.
  Mediastack keeps your state in .env and custom/, so tracked files
  should be clean. Review 'git status', stash or move changes into
  custom/ (docs/adding-a-service.md), then retry."
    # never mid-update, -backup or -wire: a pull landing inside a running update
    # once mixed old and new code in one run. Held across the hand-over (fd 8
    # survives exec), so the pulled script finishes inside the same hold.
    maint_lock upgrade 0
    local before; before=$(git rev-parse HEAD)
    git pull --ff-only || die "git pull failed (diverged history?). Resolve manually."
    if [[ "$before" == "$(git rev-parse HEAD)" ]]; then
        local gap from; gap=$(applied_gap)
        [[ -n "$gap" ]] || { ok "Already up to date."; return; }
        # the steps from the version applied, when git still knows it; else this version whole
        from=$(state_get "$APPLIED_STATE"); git cat-file -e "${from:-none}^{commit}" 2>/dev/null || from=$before
        info "Already up to date, but $gap — finishing it now"
        MS_UPGRADE_FROM="$from" MAINT_LOCKED=1 exec "$SCRIPT_DIR/mediastack.sh" upgrade
    fi
    hr "Changes pulled"; git log --oneline "$before..HEAD" | sed 's/^/  /'
    # Hand over: this process is still the code from before the pull, so it
    # knows neither the new migrations nor what the new definitions mean.
    # The pulled script finishes the job.
    MS_UPGRADE_FROM="$before" MAINT_LOCKED=1 exec "$SCRIPT_DIR/mediastack.sh" upgrade
}

# ---- is mediastack itself behind its branch? (SCRIPT_UPDATES; roadmap, MVP step 7) ----
# The update run pulls images, never the script, so an install nobody
# upgrades runs new app versions with old wiring (Jellyfin 12 broke wire that
# way) and nothing said an upgrade existed. A fetch, never a pull: doctor
# says how far behind, and the update run tells ops once per new tip.
SCRIPT_FETCH_TIMEOUT=60   # seconds: a fetch that hangs must not hold the update run
# Git refuses a repo owned by someone else (its safe.directory rule): a timer
# runs as root, with no SUDO_UID for git to recognise the owner by, so every
# read failed there — the scheduled doctor never saw a version applied without
# its steps, the 06:00 report carried no commit (found live, 1 Jan 2027). Every
# git call on this repo names it safe; only upgrade's own, run by its owner,
# call git bare (scripts/test-script-updates.sh holds the rule).
repo_git() { git -c safe.directory="$SCRIPT_DIR" -C "$SCRIPT_DIR" "$@"; }   # repo_git ARGS... — a read of this repo, whoever runs
script_git() { # script_git ARGS... — git in this repo, as the repo's owner, never asking
    # A root run (a timer, the panel) fetching as root would leave .git files
    # the owner's own pull cannot write. No prompt either: an unattended run
    # has nobody to type a passphrase, so a remote that wants one fails loud.
    local own; own=$(stat -c %u "$SCRIPT_DIR")
    local -a run=(env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" timeout "$SCRIPT_FETCH_TIMEOUT" git -c safe.directory="$SCRIPT_DIR" -C "$SCRIPT_DIR")
    if (( $(id -u) == 0 && own != 0 )); then
        run=(setpriv --reuid="$own" --regid="$(stat -c %g "$SCRIPT_DIR")" --clear-groups
             env HOME="$(getent passwd "$own" | cut -d: -f6)" "${run[@]:1}")
    fi
    "${run[@]}" "$@"
}

# shellcheck disable=SC2034  # SB_AHEAD is read by doctor (lib/doctor.sh)
script_behind() { # -> SB_STATE current|behind|off|unknown, SB_UP (origin/stable), SB_N behind, SB_AHEAD, SB_TIP, SB_LOG (newest five), SB_WHY (unknown: why)
    local remote branch out
    SB_STATE=unknown SB_UP="" SB_N=0 SB_AHEAD=0 SB_TIP="" SB_LOG="" SB_WHY=""
    [[ "$(env_get SCRIPT_UPDATES)" != off ]] || { SB_STATE=off; return 0; }
    SB_UP=$(script_git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) \
        || { SB_WHY="this checkout follows no branch — set one: git -C $SCRIPT_DIR branch -u origin/stable"; return 0; }
    remote=${SB_UP%%/*} branch=${SB_UP#*/}
    out=$(script_git fetch --quiet "$remote" "$branch" 2>&1) \
        || { SB_WHY="git fetch $remote $branch failed: $(oneline "$out") — an unattended run cannot type a key's passphrase; a public https remote needs none (git -C $SCRIPT_DIR remote -v)"; return 0; }
    SB_N=$(script_git rev-list --count "HEAD..$SB_UP") && SB_AHEAD=$(script_git rev-list --count "$SB_UP..HEAD") \
        && SB_TIP=$(script_git rev-parse --short "$SB_UP") \
        || { SB_WHY="git could not compare this checkout with $SB_UP"; return 0; }
    if (( SB_N == 0 )); then SB_STATE=current; return 0; fi
    SB_STATE=behind
    SB_LOG=$(script_git log --oneline --no-decorate -5 "HEAD..$SB_UP")
}

script_behind_tell_ops() { # the update run: ops hears of new mediastack commits once per new tip, and once of a check that cannot run
    script_behind
    case $SB_STATE in
        behind)
            if [[ "$(state_get script-behind-told)" == "$SB_TIP" ]]; then
                info "mediastack is $SB_N commit(s) behind $SB_UP — ops was told of $SB_TIP already"
            else
                local more=""; (( SB_N > 5 )) && more=$'\n'"…and $(( SB_N - 5 )) more"
                notify ops "An upgrade is available" "$SB_N new commit(s) on \`$SB_UP\`:"$'\n'"$(sed 's/^/`/; s/$/`/' <<<"$SB_LOG")$more"$'\n'"Upgrade on the host: \`./mediastack.sh upgrade\`" info
                state_set script-behind-told "$SB_TIP"
                info "mediastack is $SB_N commit(s) behind $SB_UP — ops told (upgrade: ./mediastack.sh upgrade)"
            fi
            state_del script-check-failed ;;
        current) ok "mediastack is current with $SB_UP"; state_del script-behind-told; state_del script-check-failed ;;
        unknown)
            warn "mediastack could not check its branch: $SB_WHY"
            [[ -n "$(state_get script-check-failed)" ]] \
                || notify ops "Cannot check for upgrades" "$SB_WHY" warning
            state_set script-check-failed 1 ;;
        off) ;;
    esac
}

upgrade_finish() { # upgrade_finish <commit before the pull> — run by the pulled script
    local before="$1" changed pending
    upgrade_keep_env         # .env as the old code left it — before load_env migrates it
    # an upgrade that did not finish kept the .env of the version applied before
    # it: the way back is to that version, not to the one that stopped (found
    # live 8 Dec 2026: it named the half-applied commit)
    if (( UPGRADE_KEPT_EARLIER )); then
        local applied; applied=$(state_get "$APPLIED_STATE")
        if git cat-file -e "${applied:-none}^{commit}" 2>/dev/null; then before=$applied; fi
    fi
    load_env                 # schema migrations: this code knows the new ones
    # the overlay from the pulled fragments FIRST: a stale one breaks every render,
    # provision's included (see cmd_up) — the old overlay named traefik-socket,
    # which this version removed, and the upgrade stopped there (found live, 7 Dec 2026)
    vpn_gen >/dev/null
    provision >/dev/null || true
    timers_refresh           # a timer keeps the command of the version that wrote it (lib/backup.sh)
    changed=$(git diff --name-only "$before..HEAD") || die "upgrade: cannot compare $before with HEAD"
    # what the pull changes in the running stack — images are never part of
    # an upgrade, so they are never mentioned here (that's: update, nightly)
    pending=$(compose_pending)
    # the portal's setup files reach authentik at `up` (authentik_prepare), its flows at `wire authentik`
    local portal=0 tooling=0
    svc_enabled authentik && grep -qE '^services/authentik/(blueprints|templates)/' <<<"$changed" && portal=1
    grep -qE '^(mediastack\.sh|lib/|services/[^/]+/[^/]+\.sh$)' <<<"$changed" && tooling=1
    # the restore point stops everything: whoever is using an app is asked about
    # first (lib/interrupt.sh). Not now: the kept .env stays the way back's, and
    # upgrade finishes this version when run again
    interrupt_gate "the upgrade" everyone \
        || die "upgrade: this version's code is pulled, nothing of it is applied — run ./mediastack.sh upgrade again once they have finished (it finishes this one), or go ahead anyway: ./mediastack.sh upgrade --now"
    upgrade_restore_point "$before"
    if upgrade_apply "$before"; then
        ok "Upgrade applied: a restore point, then up ($( [[ -n "$pending" ]] && echo "it changed: $(paste -sd' ' <<<"$pending")" || echo "nothing to recreate" ))."
        # wire, always: what every version since the last one changed in the apps, whichever were skipped
        # (it changes only what differs; a person skipping three upgrades never has to remember it)
        local wrc=0
        hr "wire: what this version changed in the apps"
        MAINT_LOCKED=1 bash "$SCRIPT_DIR/mediastack.sh" wire || wrc=$?
        applied_record
        upgrade_undo_say "$before"
        (( wrc == 0 )) || die "upgrade: this version is applied and running, but wire reported failures (above) — fix them, then: ./mediastack.sh wire"
        return 0
    elif [[ -n "$pending" ]]; then
        ok "Upgrade complete. Apply with ./mediastack.sh up — it changes: $(paste -sd' ' <<<"$pending")"
        if (( portal )); then info "The portal's setup changed too: after up, ./mediastack.sh wire authentik"; fi
    elif (( portal )); then
        ok "Upgrade complete. The portal's setup changed — apply: ./mediastack.sh up && ./mediastack.sh wire authentik"
    elif (( tooling )); then
        ok "Upgrade complete. New tooling is live — nothing to apply."
    else
        ok "Upgrade complete. Docs/templates only — nothing to apply."
    fi
    applied_record   # nothing was running: up, when it runs, applies this version
    upgrade_undo_say "$before"
}

# ---- the way back from an upgrade ----
# The pull's first half is the OLD code, so the restore point is the new
# code's first act, before anything of it is applied: .env exactly as the old
# code left it (copied before load_env migrates it — the old code refuses a
# .env migrated past it, and restore never writes .env), then a full point
# with the app configs as they were (up and wire have not run). The copy
# travels in the point as env.pre-upgrade; the undo puts both back by hand.
# What the point stopped is started by up, on this version (upgrade_apply).
UPGRADE_KEEP="$LOCAL_DIR/env.pre-upgrade"   # the old .env until the point holds it
# ---- the version applied: what upgrade (or configure) last finished, against the code on disk ----
# A version's code can arrive without its upgrade steps: a git pull by hand, an
# install older than the hand-over (25 Sep 2026), an upgrade that died halfway.
# .env still migrates on the next command (load_env); the rest — provisioning,
# the generated compose files, a restore point, up, wire — waits for this record
# to say what was applied, and `upgrade` with nothing to pull finishes it.
APPLIED_STATE=applied   # local/state/applied: the commit whose steps last ran whole
applied_record() { # the code on disk is the version applied; one git cannot read is said, never recorded empty
    local h
    h=$(repo_git rev-parse HEAD 2>&1) || { warn "the version applied could not be recorded: $(oneline "$h") — doctor will call this version one whose steps did not run"; return 0; }
    state_set "$APPLIED_STATE" "$h"
}
applied_gap() { # -> "" when the code on disk is the version applied; else why not (one line)
    local have head; have=$(state_get "$APPLIED_STATE")
    # an unreadable version is said, never taken for "applied"
    head=$(repo_git rev-parse HEAD 2>&1) || { echo "the version of the code on disk is unreadable: $(oneline "$head")"; return 0; }
    [[ -f "$ENV_FILE" && "$have" != "$head" ]] || return 0   # no .env: nothing was ever applied, nothing is owed
    if [[ -z "$have" ]]; then echo "this version (${head:0:7}) has no record of its upgrade steps having run"
    else echo "this version (${head:0:7}) arrived without its upgrade steps — the version applied is ${have:0:7}"; fi
}
applied_warn() { # at a terminal, before a command: say the gap, and the one command that closes it
    local gap; gap=$(applied_gap); [[ -n "$gap" ]] || return 0
    warn "$gap: ./mediastack.sh upgrade finishes it (a restore point, up, wire)"
}

UPGRADE_POINT=""                            # the point's folder, once taken
UPGRADE_OLD_ENV=""                          # where the old .env is kept: in the point, or still in local/
UPGRADE_KEPT_EARLIER=0                      # 1: the kept .env is from before an upgrade that did not finish
upgrade_keep_env() {
    [[ -f "$ENV_FILE" ]] || return 0
    # one kept already: an upgrade that did not finish (put off while someone was
    # using an app, or stopped) — the .env from before it is still the way back's
    if [[ -f "$UPGRADE_KEEP" ]]; then info "the .env kept before an upgrade that did not finish stays the way back's"; UPGRADE_KEPT_EARLIER=1; return 0; fi
    mkdir -p "$LOCAL_DIR"; repo_owned "$LOCAL_DIR"
    { ( umask 077; cp "$ENV_FILE" "$UPGRADE_KEEP" ) && repo_owned "$UPGRADE_KEEP"; } \
        || die "upgrade: could not keep a copy of .env at $UPGRADE_KEEP — nothing migrated yet"
}

upgrade_restore_point() { # upgrade_restore_point <commit before the pull> -> UPGRADE_POINT; dies with the way back when no point could be taken
    local before=$1 dest
    [[ -f "$UPGRADE_KEEP" ]] || { info "No .env yet — nothing to keep before this upgrade."; return 0; }
    info "A restore point before this version is applied (the way back is printed at the end)"
    # its own process: backup_take dies on a full disk, and this run must say
    # the way back; what it stops stays stopped for upgrade_apply's up
    ( export STOPPED_LEAVE_DOWN="the upgrade's up"; backup_take upgrade "before the upgrade from ${before:0:7}" ) || die "upgrade: no restore point — this version's code is in place, nothing of it is applied yet.
  Back to ${before:0:7}: git -C $SCRIPT_DIR reset --hard $before && cp $UPGRADE_KEEP $ENV_FILE
  Or keep this version: fix what stopped the restore point (above), then ./mediastack.sh upgrade — it finishes this version's steps"
    dest="$(env_get BACKUP_ROOT)/$(latest_restore_point)"
    UPGRADE_POINT=$dest
    # the stack may be stopped now (for the up below): a failure here warns, never stops the upgrade
    if sudo install -m 600 "$UPGRADE_KEEP" "$dest/env.pre-upgrade" \
        && sudo sh -c 'cd "$1" && sha256sum env.pre-upgrade >> SHA256SUMS' sh "$dest"; then
        rm -f "$UPGRADE_KEEP"; UPGRADE_OLD_ENV="$dest/env.pre-upgrade"
    else
        warn "upgrade: the old .env could not join the restore point — it stays at $UPGRADE_KEEP: keep it, the way back needs it"
        UPGRADE_OLD_ENV=$UPGRADE_KEEP
    fi
}

upgrade_apply() { # upgrade_apply <commit before the pull> -> 0: up ran on this version; 1: the point stopped nothing (nothing running, or down) — nothing to apply
    [[ -n "$UPGRADE_POINT" && -f "$STOP_MARKER" ]] || return 1
    info "Starting the stack on this version (up): what changed is recreated, gluetun proven by the leak gate before the VPN group"
    # a step of upgrade: its own lines say what next, not up's advice (the checklist, Dec 2026: said mid-upgrade)
    MS_CHAIN=1 bash "$SCRIPT_DIR/mediastack.sh" up && return 0
    upgrade_undo_say "$1"
    die "upgrade: up failed on this version (above) — the restore point is kept. Fix it and run ./mediastack.sh up, or take the way back above"
}

upgrade_undo_say() { # upgrade_undo_say <commit before the pull> — the way back, as the commands to run
    [[ -n "$UPGRADE_POINT" ]] || return 0
    local pins="rm -f $PINS_FILE"
    sudo test -f "$UPGRADE_POINT/pins.yml" && pins="sudo cat $UPGRADE_POINT/pins.yml > $PINS_FILE"
    # found live (2 Dec 2026): the old code renders with the compose files this
    # version generated (a stanza for a service it never knew) before its own
    # up would write them again; and the panel's config, which no point holds,
    # with the portal's setup on a worker the restore recreated, wait for wire.
    # restore starts every container on its held digest: with the holds gone,
    # the next up recreates them all on their tags (the same images) — found
    # live, the next upgrade restarted every service; up here does it now
    local code="  git -C $SCRIPT_DIR reset --hard $1"$'\n'
    [[ "$1" != "$(repo_git rev-parse HEAD)" ]] || code=""   # this version's own steps finished: the code stays, the data goes back
    info "The way back to ${1:0:7}, should this version misbehave:
${code}  sudo cat $UPGRADE_OLD_ENV > $ENV_FILE
  rm -f $OVERLAY_FILE $PROVIDER_FILE     # this version's generated compose files: the old one writes its own
  sudo rm -f $(edge_generated_files)     # this version's files in Traefik's watched folder: an older one reads its routes another way
  ./mediastack.sh restore --all --from $(basename "$UPGRADE_POINT")
  $pins     # restore holds every service at the point's image: released as they were (by file — an older version has no 'unhold all')
  ./mediastack.sh up       # the containers on their tags again (same images): now, not at the next up
  ./mediastack.sh wire     # the old version's setup in the apps again"
}

compose_pending() { # the services `up` would change — Compose's own dry run of it
    # `--dry-run up` runs up's real convergence logic and touches nothing. Each
    # container prints one progress line per step; an unchanged one only says
    # Running (or Waiting/Healthy while its dependencies are checked). What
    # counts: Recreate (definition changed), Create (new), Remov… (disabled or
    # gone), Start (stopped). Comparing config-hash labels instead was tried and
    # failed live: services in gluetun's namespace never match a fresh render.
    local out s act
    local -A seen=()
    out=$(DC --dry-run up -d --remove-orphans 2>&1) || die "compose dry run failed — $(oneline "$out")"
    while read -r s act; do
        case "${seen[$s]:-}:$act" in              # one verdict per service, strongest first
            *:Recreate)            seen[$s]=Recreate ;;
            Recreate:*)            ;;
            *:Create)              seen[$s]=Create ;;
            Create:*)              ;;
            *:Remove)              seen[$s]=Remove ;;
            Remove:*)              ;;
            *:Start)               seen[$s]=Start ;;
        esac
    # Compose pads some progress lines (seen live: trailing characters after
    # the state), so nothing is anchored to the line's end; CRs are dropped
    # and anything before "Container" is tolerated. Stems catch every tense.
    done < <(tr -d '\r' <<<"$out" \
             | sed -nE 's/.*Container mediastack-([^ ]+) +(Recreat|Creat|Remov|Start).*/\1 \2/p' \
             | sed -E 's/ Recreat$/ Recreate/; s/ Creat$/ Create/; s/ Remov$/ Remove/')
    for s in "${!seen[@]}"; do
        case "${seen[$s]}" in
            Recreate) echo "$s" ;;
            Create)   echo "$s (new)" ;;
            Remove)   echo "$s (removed)" ;;
            Start)    echo "$s (stopped)" ;;
        esac
    done | sort
}

_nuke_root() { # _nuke_root VAR NAME -> VAR's folder: its .env value, or the one configure suggests inside this folder
    local v; v=$(env_get "$1"); realpath -m -- "$(abspath "${v:-$SCRIPT_DIR/$2}")"
}

root_keep_why() { # root_keep_why PATH -> why a whole-root delete must leave PATH in place ("" to delete it)
    local why o k; why=$(root_unsafe "$1"); [[ -z "$why" ]] || { echo "$why"; return 0; }
    for k in DATA_ROOT:data BACKUP_ROOT:backups; do   # the roots nuke and uninstall keep
        o=$(_nuke_root "${k%%:*}" "${k#*:}")
        [[ "$o/" == "$1/"* ]] && { echo "it holds ${k%%:*} ($o), which is kept"; return 0; }
    done
    return 0
}

roots_remove() { # roots_remove PATH... — each one deleted whole, unless root_keep_why keeps it (said, never silent)
    local r why
    for r in "$@"; do
        why=$(root_keep_why "$r")
        if [[ -n "$why" ]]; then warn "$r left in place: $why — delete what you no longer want in it by hand"; continue; fi
        sudo rm -rf -- "$r"; ok "removed $r"
    done
}

cmd_nuke() {
    # Deliberately does NOT need a working compose render or .env — it must
    # succeed on a half-deleted deployment. Containers are found by compose
    # project label; users by the mediacenter group in /etc/passwd.
    hr "NUKE: remove everything the installer created"
    local croot cache tcode r why
    croot=$(_nuke_root CONFIG_ROOT config); cache=$(_nuke_root CACHE_ROOT cache); tcode=$(_nuke_root TRANSCODE_ROOT transcodes)
    echo "Removes: containers, docker network, systemd units,"
    echo "         service users + group, and these folders, whole:"
    for r in "$croot" "$cache" "$tcode"; do
        why=$(root_keep_why "$r")
        if [[ -z "$why" ]]; then echo "           $r"; else echo "           (kept: $r — $why)"; fi
    done
    echo "         the deletion-attribution watch (and auditd, if mediastack installed it),"
    echo "         leak-test's tools (conntrack, tcpdump) if mediastack installed them,"
    echo "         Docker's wait for this host's DNS at boot."
    echo "Keeps  : DATA_ROOT (your media), BACKUP_ROOT (restore points),"
    echo "         .env, this repo folder, and pulled docker images (shared"
    echo "         cache — 'docker image prune -a' reclaims them)."
    echo "Running containers are stopped and removed by this command — no"
    echo "need to stop anything first. (Just never skip this and rm -rf the"
    echo "folder instead: running containers resurrect their mount dirs.)"
    local really; read -r -p "Type 'nuke mediastack' to proceed: " really
    [[ "$really" == "nuke mediastack" ]] || { info "Aborted — nothing touched."; return 1; }

    # Each step on its own: one that fails is said, and the rest still runs —
    # a host's own apt run holding its lock once stopped nuke after the units,
    # leaving every container, network, user and folder (the matrix, 16 Dec 2026).
    # The timers go first (nothing scheduled starts mid-teardown), then what
    # matters most: the containers and networks.
    NUKE_FAILED=()
    nuke_step "the systemd units" systemd_units_teardown
    nuke_step "the containers" nuke_containers
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    nuke_step "the networks" nuke_networks
    nuke_step "the panel's units and user" frontdoor_teardown
    nuke_step "the deletion-attribution watch" audit_teardown yes
    nuke_step "leak-test's tools" footprint_remove leakcheck
    nuke_step "smartmontools" footprint_remove smart    # when this install put it there
    nuke_step "system-updates' glue" footprint_remove system   # its glue only — nothing upgraded is rolled back, the OS keeps its own security updates
    nuke_step "CrowdSec's log trimming" footprint_remove edgelog
    nuke_step "Docker's wait for the host's resolver" footprint_remove dockerwait
    footprint_mounts_list
    nuke_step "the share clients" footprint_remove mountpkgs   # nuke keeps every mount: a client one needs stays
    rm -f "$PINS_FILE"
    nuke_step "the service users" stack_users_remove
    nuke_step "the folders" roots_remove "$croot" "$cache" "$tcode"
    if (( ${#NUKE_FAILED[@]} )); then
        footprint_leftovers
        die "nuke did not finish: $(printf '%s, ' "${NUKE_FAILED[@]}" | sed 's/, $//') — each said why above. Run it again once that is fixed: what is gone stays gone, the rest is tried again."
    fi

    local inside=""
    local d repo; repo=$(realpath -m -- "$SCRIPT_DIR")
    d=$(_nuke_root DATA_ROOT data); [[ "$d" == "$repo/"* ]] && inside+="media ($d) "
    d=$(_nuke_root BACKUP_ROOT backups); [[ "$d" == "$repo/"* ]] && inside+="backups ($d) "
    if [[ -n "$inside" ]]; then
        ok "Nuked. Media and backups untouched."
        warn "Still INSIDE this folder: ${inside}— move them out before deleting it."
    else
        ok "Nuked. Media and backups untouched. Safe to delete this folder now."
    fi
    footprint_leftovers
}

systemd_units_teardown() { # every mediastack timer/unit but the panel's and audit's: none left running, failed or stamped
    # The timers first, so no run starts while the rest goes; the failure
    # hook next, so a run this teardown stops (one waiting for the lock it
    # holds) tells ops nothing; then the units. A stopped run stays recorded
    # failed until reset, and a Persistent= timer's stamp outlives its unit:
    # a reinstall inherited both — a failed unit in every doctor, a timer that
    # fired at once (the matrix, 16 Dec 2026).
    local t
    for t in $(systemctl list-units --all --plain --no-legend 'mediastack-*.timer' 2>/dev/null | awk '{ print $1 }'); do
        sudo systemctl stop "$t" >/dev/null 2>&1 || true   # gone already: nothing to stop
    done
    if [[ -e "$SYSTEMD_DIR/$FAILURE_UNIT" ]]; then sudo rm -f "$SYSTEMD_DIR/$FAILURE_UNIT"; sudo systemctl daemon-reload; fi
    footprint_remove timers
    sudo systemctl reset-failed 'mediastack-*' >/dev/null 2>&1 || true   # none failed: nothing to reset
    ok "systemd units removed (none left running, failed or with a timer's stamp)"
}

nuke_step() { # nuke_step WHAT CMD... — one step of a teardown in its own shell: a failure is said, and the caller goes on
    local what=$1 rc; shift
    set +e; ( set -e; "$@" ); rc=$?; set -e   # errexit holds inside; the step's exit is ours to read
    (( rc == 0 )) && return 0
    warn "nuke: $what did not finish (exit $rc, its error is above) — going on with the rest"
    NUKE_FAILED+=("$what")
}

nuke_containers() {
    sudo docker ps -aq --filter "label=com.docker.compose.project=mediastack" \
        | xargs -r sudo docker rm -f -v >/dev/null   # gate-ok: nuke, the end you typed out
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""   # here for this step's own shell; nuke clears its own too (each step runs apart)
    ok "containers removed (with their anonymous volumes)"
}

nuke_networks() { # every network the stack makes (lib/networks.tsv), and the one before the zones
    local net
    for net in "${NET_LEGACY[@]}" $(net_names | sed "s/^/$NET_PREFIX/"); do
        sudo docker network rm "$net" >/dev/null 2>&1 && ok "network $net removed" || true
    done
}

stack_users_remove() { # the users mediastack made (those whose own group is mediacenter), then the group — each said, a refusal too
    # Never by service name: up makes a service's user only when no user of that
    # name exists, so a host's own "jellyfin" (a native install) is not ours —
    # uninstall removed users by name and claimed them all removed whatever happened
    # (the audit, 26 Nov 2026)
    local gid u left=""
    gid=$(getent group mediacenter | cut -d: -f3 || true)
    [[ -n "$gid" ]] || { info "no group mediacenter — no users of mediastack's to remove"; return 0; }
    for u in $(getent passwd | awk -F: -v g="$gid" '$4 == g { print $1 }'); do
        if sudo userdel "$u" 2>/dev/null; then ok "user $u removed"; else warn "user $u was not removed (sudo userdel $u says why)"; left+=" $u"; fi
    done
    if [[ -n "$left" ]]; then warn "group mediacenter kept: users of its are left (${left# })"
    elif sudo groupdel mediacenter 2>/dev/null; then ok "group mediacenter removed"
    else warn "group mediacenter was not removed (sudo groupdel mediacenter says why)"; fi
}

cmd_uninstall() {
    if [[ "${1:-}" == --nuke ]]; then cmd_nuke; return; fi
    load_env
    hr "Uninstall (tiered)"
    echo "Tier 1: remove containers + docker network + the deletion-attribution watch"
    echo "        + leak-test's tools if mediastack installed them (configs, data, users kept)"
    echo "        + system-updates' own setting (nothing upgraded is rolled back; the OS keeps its own security updates)"
    echo "        + Docker's wait for this host's DNS at boot (Docker starts as it did before)"
    confirm "Proceed with tier 1?" || return 0
    DC down --remove-orphans --volumes; ok "containers removed (anonymous volumes included)"   # gate-ok: uninstall, by request
    systemd_units_teardown
    frontdoor_teardown
    audit_off
    footprint_remove leakcheck
    footprint_remove smart    # smartmontools, when this install put it there
    footprint_remove system   # system-updates: its glue only — nothing upgraded is rolled back, the OS keeps its own security updates
    footprint_remove edgelog  # CrowdSec's trimming of Traefik's access log
    footprint_remove dockerwait   # Docker's start held for the host's resolver: Docker starts as it did before
    echo; echo "Mounts added by add-mount (each kept unless you say otherwise):"
    footprint_mounts_offer
    footprint_remove mountpkgs   # the share clients add-mount installed, unless a mount kept above needs one
    echo; echo "Tier 2: remove the service system users + group"
    if confirm "Also remove users/group?"; then
        stack_users_remove
    fi
    local croot why; croot=$(_nuke_root CONFIG_ROOT config); why=$(root_keep_why "$croot")
    if [[ -n "$why" ]]; then
        echo; info "Tier 3 skipped: $croot is left in place — $why. Delete the service configs in it by hand."
    else
        echo; echo "Tier 3: DELETE ALL SERVICE CONFIGS at $croot — irreversible."
        local really; read -r -p "Type 'delete my configs' to proceed (anything else skips): " really
        if [[ "$really" == "delete my configs" ]]; then roots_remove "$croot"
        else info "Configs kept."; fi
    fi
    footprint_leftovers
    ok "Uninstall finished. Media in DATA_ROOT and backups in BACKUP_ROOT were never touched."
}

cmd_add_mount() { # add-mount [--answers FILE] — a network share on this host, the safe way: tried before
    # fstab is written, and every step undone when one fails (the share itself is never touched)
    local answers=""
    while (( $# )); do
        case "$1" in
            --answers) answers=${2:?--answers needs a file}; shift 2 ;;
            *) die "usage: add-mount [--answers FILE]" ;;
        esac
    done
    [[ -n "$answers" || -t 0 ]] || die "add-mount asks questions — run it at a terminal, or give it --answers <file>."
    # shellcheck disable=SC2034  # read by va_load, va_ask and va_yes (lib/common.sh)
    VA_VERB=add-mount; VA_ON=0; VA=()
    [[ -z "$answers" ]] || va_load "$answers"
    (( VA_ON )) || explain "Add a host mount (NFS / SMB)" \
"Sets up a network share on THIS host the safe way:
  * /etc/fstab entry with systemd automount — boot never hangs on the NAS,
    the share attaches on first access and survives NAS reboots.
  * 'hard' mount — apps wait out a NAS blip instead of corrupting writes.
  * poison layer — the empty mountpoint is made immutable, so if the share
    is ever down, writes FAIL LOUDLY instead of silently filling your
    system disk behind the mount.
  * tried first — the share is mounted once on its own before fstab is
    written; if that fails, nothing is left behind.
The share itself (NFS export / SMB share on the NAS) must already exist —
server-side setup is out of scope here."
    local mtype remote mpoint
    va_ask type mount_type_ok "Share type (nfs/cifs)" nfs "nfs or cifs (cifs = SMB/Samba/Windows share)"; mtype=$REPLY_VAL
    if (( ! VA_ON )); then
        if [[ "$mtype" == nfs ]]; then explain "Remote path" "NFS form:  server:/export/path   e.g. 192.168.1.50:/volume1/media"
        else explain "Remote path" "SMB form:  //server/share        e.g. //192.168.1.50/media"; fi
    fi
    va_ask remote "mount_remote_ok $mtype" "Remote" "" "$( [[ "$mtype" == nfs ]] && echo "server:/export/path" || echo "//server/share")"; remote=$REPLY_VAL
    va_ask mountpoint mount_point_ok "Local mountpoint (e.g. /mnt/media)" "" "an absolute path, not / and not a system folder"
    mpoint=$(realpath -ms -- "$REPLY_VAL")   # one spelling: /mnt/media/ is /mnt/media
    # an entry's own mountpoint field, as fstab spells it (a trailing / aside); a commented-out line is none
    awk -v m="$mpoint" '$1 !~ /^#/ { p = $2; if (p != "/") sub(/\/+$/, "", p); if (p == m) f = 1 } END { exit !f }' "$FSTAB" 2>/dev/null \
        && die "$mpoint already has an fstab entry. Edit $FSTAB manually or pick another path."
    findmnt -rn "$mpoint" >/dev/null 2>&1 && die "$mpoint is already a mountpoint."
    if sudo test -d "$mpoint" && [[ -n "$(sudo ls -A "$mpoint")" ]]; then die "$mpoint is not empty — mounting would hide its contents. Move them first."; fi
    local credfile="" smbuser="" smbpass="" opts fsline fstype gid
    if [[ "$mtype" == cifs ]]; then
        # named for the whole mountpoint (/mnt/a/media -> mnt-a-media): two shares at .../media never share one
        credfile=${mpoint#/}; credfile="$CIFS_CRED_PREFIX${credfile//\//-}"
        [[ ! -e "$credfile" ]] || die "$credfile already exists — another mount's login, or one left behind: remove it, or pick another mountpoint."
        va_ask smb_user mount_nonempty "SMB username" "" "a username"; smbuser=$REPLY_VAL
        if [[ -n "${VA[smb_password]+x}" ]]; then smbpass=${VA[smb_password]}
        elif (( VA_ON )); then die "add-mount: no answer for 'smb_password' — add smb_password=… to the answers file (it is yours alone: chmod 600)"
        else IFS= read -r -s -p "SMB password: " smbpass; echo; fi   # IFS=: the NAS's password as typed, a space at either end included
        gid=$(env_get MEDIA_GROUP_GID)   # no .env yet: the schema's default
        # SMB has no POSIX ownership: map files to the shared media group.
        fstype=cifs; opts="_netdev,x-systemd.automount,hard,nofail,credentials=$credfile,uid=0,gid=$gid,file_mode=0664,dir_mode=2775,iocharset=utf8"
    else
        fstype=nfs4; opts="_netdev,x-systemd.automount,hard,nfsvers=4.2,nofail"
    fi
    fsline="$remote $mpoint $fstype $opts 0 0"
    mount_pkg_install "$mtype"

    # from here every step is undone if one fails: the run's exit hook (lib/common.sh on_exit)
    AM_RB=1; AM_RB_CRED=$credfile; AM_RB_POINT=""; AM_RB_FSTAB=""; on_exit add_mount_rollback_hook
    if [[ -n "$credfile" ]]; then
        # made 600: tee made it under root's umask (644, the password readable) until the chmod after it (a code review, Dec 2026)
        printf 'username=%s\npassword=%s\n' "$smbuser" "$smbpass" | sudo sh -c 'umask 077; cat > "$1"' sh "$credfile"
    fi
    mount_trial "$fstype" "$opts" "$remote" || die "the share did not mount — nothing was written to $FSTAB.
  Check: server reachable? export/share name right? credentials right? (the error is above)"
    if ! sudo test -d "$mpoint"; then sudo mkdir -p "$mpoint"; AM_RB_POINT=$mpoint; fi
    sudo chattr +i "$mpoint" 2>/dev/null \
        && ok "poison layer set (mountpoint immutable while unmounted)" \
        || warn "filesystem does not support chattr +i — poison layer skipped"
    # the marker line lets uninstall and doctor tell this entry from your own
    printf '%s %s\n%s\n' "$FSTAB_MARK" "$mpoint" "$fsline" | sudo tee -a "$FSTAB" >/dev/null; AM_RB_FSTAB=$fsline
    sudo systemctl daemon-reload
    sudo mount "$mpoint" 2>/dev/null && findmnt -rn "$mpoint" >/dev/null || die "$mpoint did not mount from its fstab entry, though the share mounted on its own a moment ago — undone."
    AM_RB=0
    [[ -z "$credfile" ]] || ok "credentials stored at $credfile (root-only)"
    ok "fstab entry written (marked as mediastack's)"
    ok "$mpoint mounted from $remote"
    info "Use this path in './mediastack.sh configure' — the wizard will record and guard it."
}

# the answers add-mount checks
mount_type_ok()   { [[ "$1" == nfs || "$1" == cifs ]]; }
mount_nonempty()  { [[ -n "$1" && "$1" != *$'\n'* ]]; }
mount_remote_ok() { # mount_remote_ok TYPE REMOTE — server:/path for NFS, //server/share for SMB
    case "$1" in
        nfs)  [[ "$2" =~ ^[^[:space:]/:]+:/[^[:space:]]*$ ]] ;;
        cifs) [[ "$2" =~ ^//[^[:space:]/]+/[^[:space:]]+$ ]] ;;
        *) return 1 ;;
    esac
}
mount_point_ok() { # an absolute path below a folder of its own: never / nor a system folder
    local p; [[ "$1" == /* && "$1" != *$'\n'* ]] || return 1
    p=$(realpath -ms -- "$1")
    case "$p" in /|/bin|/boot|/dev|/etc|/home|/lib|/lib64|/proc|/root|/run|/sbin|/sys|/tmp|/usr|/var) return 1 ;; esac
}

mount_pkg_install() { # mount_pkg_install nfs|cifs — the client a share needs; one this install put on the host is recorded (uninstall removes it once no marked mount needs it)
    local p; p=$( [[ "$1" == nfs ]] && echo nfs-common || echo cifs-utils )
    if host_pkg_installed "$p"; then return 0; fi
    info "Installing $p..."
    host_apt install -y -qq "$p" >/dev/null || die "apt could not install $p (its error is above)."
    host_pkg_mark "$p"
}

mount_trial() { # mount_trial FSTYPE OPTS REMOTE — the share mounted once on its own, in a scratch folder, then let go: rc 0 when it mounts
    local dir rc=0 o="" x
    for x in ${2//,/ }; do case "$x" in _netdev|x-systemd.*|nofail) ;; *) o+=${o:+,}$x ;; esac; done   # fstab's own options: not mount's
    dir=$(sudo mktemp -d "${MOUNT_TRIAL_BASE:-/run}/mediastack-mount.XXXXXX")
    info "Trying the share on its own first ($3)..."
    sudo timeout 90 mount -t "$1" -o "$o" "$3" "$dir" || rc=$?
    if (( rc == 0 )); then sudo umount "$dir" || warn "the trial mount at $dir could not be let go: sudo umount $dir"; fi
    sudo rmdir "$dir" 2>/dev/null || true
    (( rc == 0 )) || { (( rc != 124 )) || fail "the share did not answer within 90 seconds"; return 1; }
}

AM_RB=0; AM_RB_CRED=""; AM_RB_POINT=""; AM_RB_FSTAB=""
add_mount_rollback_hook() { # the run ended with a failure while add-mount was writing: each step it took undone
    (( $1 != 0 && AM_RB )) || return 0
    AM_RB=0
    local m=""
    if [[ -n "$AM_RB_FSTAB" ]]; then
        m=$(awk '{ print $2 }' <<<"$AM_RB_FSTAB")
        sudo umount "$m" 2>/dev/null || true
        fstab_drop "$m" "$AM_RB_FSTAB"; sudo systemctl daemon-reload
    fi
    [[ -z "$AM_RB_CRED" ]] || sudo rm -f "$AM_RB_CRED"
    if [[ -n "$AM_RB_POINT" ]]; then sudo chattr -i "$AM_RB_POINT" 2>/dev/null || true; sudo rmdir "$AM_RB_POINT" 2>/dev/null || true; fi
    warn "add-mount: undone — no fstab entry${AM_RB_CRED:+, no stored login}${AM_RB_POINT:+, the mountpoint folder it made removed}"
}
