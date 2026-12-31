#!/usr/bin/env bash
# lib/backup.sh — restore points and the image pipeline: backup (+verify,
# prune), restore, rollback/hold/unhold, update (backup -> pull -> apply) and
# its systemd timer. Sourced by the entrypoint; relies on lib/common.sh and
# the entrypoint's service/render/inspect helpers at call time.

# ------------------------------------------------------------------ backup --
ts_now() { date +%Y%m%d-%H%M%S; }

# latest_restore_point -> the newest GFS restore point's name, "" if none.
# The ONE way to find it: BACKUP_ROOT also holds pre-update/ and manifest/,
# and "newest entry in the folder" picks those (status and backup verify did).
# Bash sorts the glob, so the last match is the newest timestamp.
latest_restore_point() {
    local d last=""
    for d in "$(env_get BACKUP_ROOT)"/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]; do
        [[ -d "$d" ]] && last=$(basename "$d")
    done
    echo "$last"
}

# shellcheck disable=SC2120  # arguments arrive via main()'s registry dispatch
cmd_backup() {
    case "${1:-}" in
        verify) shift; args_max 1 "$@"; cmd_backup_verify "$@"; return ;;
        list)   shift; args_max 1 "$@"; cmd_backup_list "$@"; return ;;
    esac
    local note="" auto=0
    while (( $# )); do case "$1" in
        --note) [[ -n "${2:-}" ]] || die "usage: backup --note \"why this point\""; note=$2; shift 2 ;;
        --auto) auto=1; shift ;;
        *) die "Unknown backup arg '$1' (usage: backup [--note TEXT] | backup verify [TS] | backup list [svc])" ;;
    esac; done
    if (( auto )); then
        [[ -z "$note" ]] || die "backup --auto is the timer's run — it takes no note"
        backup_scheduled
        inapp_nightly   # what changed in the apps themselves, told to ops (lib/inapp.sh)
    else
        # it stops everything: whoever is using an app is asked about first (lib/interrupt.sh)
        interrupt_gate "the backup" everyone \
            || die "backup: nothing was stopped — run it again once they have finished, or go ahead anyway: ./mediastack.sh backup --now"
        backup_take manual "$note"
    fi
}

# The backup timer's run (BACKUP_SCHEDULE). It waits for a running update or
# backup, then skips when a full restore point is under BACKUP_SKIP_HOURS old
# — an update's covers every service, so update nights get one, not two (a
# scoped update <svc> point never counts). It waits while someone is using an
# app, like the update timer (UPDATE_DEFER_*, lib/interrupt.sh).
BACKUP_SKIP_HOURS=6
backup_scheduled() {
    load_env
    maint_lock "the scheduled backup" "$MAINT_WAIT" || {
        notify ops "Scheduled backup skipped" "Another update or backup held the stack for $((MAINT_WAIT / 3600)) hours. Check: \`systemctl status mediastack-update mediastack-backup\`" failure
        die "Another update or backup held the stack for $((MAINT_WAIT / 3600)) hours — this scheduled backup is skipped."
    }
    local last age
    last=$(latest_restore_point)
    # a point dated ahead of this host's clock is not "recent": the clock moved
    # back (an NTP correction, a reverted VM, a bad RTC), and counting it would
    # skip every scheduled backup until the clock caught up (found Nov 2026)
    if [[ -n "$last" ]] && age=$(ts_age_hours "$last") && (( age < 0 )); then
        warn "Restore point $last is dated $(( -age ))h ahead of this host's clock — the clock moved back. This scheduled backup runs anyway; check: timedatectl"
        notify ops "This host's clock moved back" "The newest restore point, \`$last\`, is dated $(( -age ))h in the future. Scheduled backups still run. Check: \`timedatectl\`" warning
    elif [[ -n "$last" ]] && (( age < BACKUP_SKIP_HOURS )); then
        ok "Restore point $last is $( (( age == 0 )) && echo "under an hour" || echo "${age}h" ) old and covers every service — this scheduled backup is skipped."
        return 0
    fi
    interrupt_gate "the scheduled backup" everyone || return 0   # it stops everything: it waits for whoever is using it (lib/interrupt.sh)
    backup_take scheduled ""
}

# ------------------------------------------------------- maintenance lock --
# Updates and backups stop and start the stack, and every verb that changes
# it takes this lock too (the lock column of VERBS, mediastack.sh): two at once
# would fight over it. A run you start refuses while another holds it; a
# timer's run waits (MAINT_WAIT). Held until the process exits; re-entry
# (update's own restore point) is a no-op, and so is a child the holder starts
# (configure's up and wire, update's wire --verify): MAINT_LOCKED is exported
# with the hold, and the lock's descriptor is inherited with it.
MAINT_LOCK=/run/lock/mediastack-maintenance.lock
MAINT_WAIT=21600   # seconds a timer's run waits: an update postponed for streams (UPDATE_DEFER_MAX_MIN) plus its run
MAINT_SHORT_WAIT=120   # seconds a run you start waits: the 5-minute leak check is done well within it, a backup or update is not
MAINT_LOCKED=${MAINT_LOCKED:-0}
maint_lock() { # maint_lock WHAT WAIT-SECONDS — 0: refuse at once when held; rc 1 when the wait ran out
    (( MAINT_LOCKED )) && return 0
    [[ -e "$MAINT_LOCK" ]] || : > "$MAINT_LOCK"
    exec 8<"$MAINT_LOCK"
    if ! flock -n 8; then
        if (( $2 == 0 )); then   # yours: a short hold (the leak check) is waited out, a long one refused
            info "Another run holds the stack — $1 waits up to $(( MAINT_SHORT_WAIT / 60 )) min for it..."
            flock -w "$MAINT_SHORT_WAIT" 8 \
                || { exec 8<&-; die "Another run holds the stack (an update, a backup, the boot guard, or a change such as up, configure or set-credentials) — $1 refused. Try again once it has finished. Held by:
$(lock_holders_said "$MAINT_LOCK")"; }
        else
            info "Another run holds the stack (an update, a backup, or a change such as up or configure) — $1 waits for it (up to $(( $2 / 3600 )) hours)..."
            flock -w "$2" 8 || return 1
        fi
    fi
    export MAINT_LOCKED=1
}

maint_held() { # -> rc 0 when another run holds the stack now (never keeps it: a quick try, let go at once)
    (( MAINT_LOCKED )) && return 1
    [[ -e "$MAINT_LOCK" ]] || return 1
    flock -n "$MAINT_LOCK" true 2>/dev/null && return 1
    return 0
}

maint_try_lock() { # take the maintenance lock if it is free -> 1 when someone holds it (never waits)
    (( MAINT_LOCKED )) && return 0
    [[ -e "$MAINT_LOCK" ]] || : > "$MAINT_LOCK"
    exec 8<"$MAINT_LOCK"
    flock -n 8 || return 1
    export MAINT_LOCKED=1
}

# Would `up` recreate gluetun? Only then must its VPN group be recreated with
# it. Being in a full update's target list is not that: every full update
# lists it, and the group was force-recreated each time, whatever changed
# (found by the soak, Oct 2026). Compose recreates on a new image or a changed
# config; both are compared with the running container. Anything unreadable
# counts as "it will": the group then goes together, as before.
gluetun_recreates() {
    local cn have_img have_hash want_img want_hash
    cn=$(svc_cname gluetun)
    read -r have_img have_hash < <(sudo docker inspect -f '{{.Image}} {{index .Config.Labels "com.docker.compose.config-hash"}}' "$cn" 2>/dev/null) || return 0
    [[ -n "$have_img" && -n "$have_hash" ]] || return 0
    want_img=$(sudo docker image inspect -f '{{.Id}}' "$(svc_image gluetun)" 2>/dev/null) || return 0
    want_hash=$(DC config --hash gluetun 2>/dev/null | awk '$1 == "gluetun" {print $2}')
    [[ -n "$want_img" && -n "$want_hash" ]] || return 0
    [[ "$have_img" != "$want_img" || "$have_hash" != "$want_hash" ]]
}

# Every restore point says who made it and what ran: `meta` holds its kind —
# manual (backup by hand or the panel), scheduled (the backup timer), update
# (a full update's point), update-scoped (update <svc>), upgrade (before an
# upgrade's version is applied), migrate (an import), rotate (before rotate-secrets) — an optional note, and one "svc version digest" line per container.
# Information only: retention, restore and the skip rule never read it.
backup_take() { # backup_take KIND NOTE — a full cold restore point into the GFS pool
    load_env
    render   # once, here: point_record and backup_snapshot call service helpers in $( ) subshells
    maint_lock backup 0
    # a data folder gone (a NAS rebooting at backup time): held now, as the 5-minute check would — its services stopped,
    # ops told once — and the point taken all the same: a backup copies configs, never the media. Its cold stop takes only
    # what runs, so what is held stays held (found by the matrix, 23 Dec 2026: the backup refused whole on the missing
    # share, and held the lock the 5-minute check needed to stop the services writing to the empty folder)
    libraries_watch
    render
    require_mounts held-ok
    local broot croot dest need have
    broot=$(env_get BACKUP_ROOT); croot=$(env_get CONFIG_ROOT)
    need=$(disk_used -k "$croot")
    [[ -n "$need" ]] || die "Could not measure $croot (du gave no total) — check it is there and readable: sudo du -sk $croot"
    have=$(df -k --output=avail "$broot" | tail -1 | tr -d ' ')
    (( have > need + 524288 )) || die "Not enough space at $broot: need ~$((need/1024))MB (+512MB headroom), have $((have/1024))MB.
  Free space or point BACKUP_ROOT somewhere larger, then retry."
    # built under <ts>.partial and renamed once complete: an interrupted or
    # failed point never looks like one (restore, doctor and verify skip it)
    local final; final="$broot/$(ts_now)"; dest="$final.partial"; sudo mkdir -p "$dest"
    info "Restore point: $final"

    # shellcheck disable=SC2046  # a word list of services
    point_record "$dest" "$1" "$2" $(point_services)
    [[ -s "$dest/images.lock" ]] || warn "images.lock is empty (nothing was running) — this point restores configs, not exact images"

    local rc=0
    stopped_run backup "" backup_snapshot "$croot" "$dest" || rc=$?
    case $rc in
        0) sudo mv "$dest" "$final"; ok "Restore point complete: $final" ;;
        "$BACKUP_PARTIAL")
            notify ops "Backup failed" "Restore point \`$dest\` finished with errors — **do not trust it**. Inspect on the host; the next backup removes it." failure
            die "Backup finished WITH ERRORS — $dest is kept for inspection, never restored from, and removed by the next backup." ;;
        "$STOPPED_DOWN") die "Backup stopped early, and what it stopped is not all running (above) — nothing was kept as a restore point. Run: ./mediastack.sh up" ;;
        *) die "Backup stopped early (exit $rc) — the services were started again; nothing was kept as a restore point." ;;
    esac
    prune_backups
    points_private
    prowlarr_indexers_retest   # the stack was stopped: its first indexer requests raced a cold FlareSolverr
}

IMAGE_STORE=""   # containerd | classic — Docker's image store, read once (image_store_init)
image_store_init() {
    [[ -z "$IMAGE_STORE" ]] || return 0
    if sudo docker info -f '{{json .DriverStatus}}' 2>/dev/null | grep 'io.containerd.snapshotter' >/dev/null; then
        IMAGE_STORE=containerd
    else IMAGE_STORE=classic; fi
}

image_repo() { # image_repo REF -> its repository, without tag or digest (a registry port is kept)
    local r=${1%%@*}
    [[ "${r##*/}" == *:* ]] && r=${r%:*}
    echo "$r"
}

svc_digest() { # svc_digest SVC -> repo@digest of the image its container runs ("" when unknown); needs c_inspect_all
    local cn img ref; cn=$(svc_cname "$1")
    image_store_init
    if [[ "$IMAGE_STORE" == containerd ]]; then
        # compose's record: the platform manifest it created the container from
        # (pullable as repo@digest). The container's own image is the index,
        # and a re-pull that moves the tag to a republished index leaves the
        # old one without a repo digest — the container kept, correctly, but
        # unidentifiable that way (found live, 8 Oct 2026).
        ref=$(c_get "$cn" '.Config.Labels["com.docker.compose.image"]'); [[ -n "$ref" ]] || return 0
        echo "$(image_repo "$(svc_image "$1")")@$ref"; return 0
    fi
    # the classic store: the label holds an image ID, which no registry
    # serves — RepoDigests is an IMAGE field: container -> image -> digest
    img=$(c_get "$cn" '.Image'); [[ -n "$img" ]] || return 0
    sudo docker image inspect --format '{{index .RepoDigests 0}}' "$img" 2>/dev/null | tr -d '\n' || true
}

point_services() { # what a full point records: every managed service and its shard's members
    # a shard is restored and pinned as one, so its point names every container
    # shellcheck disable=SC2046  # a word list of services
    svc_shard $(svc_managed)
}

point_shard_check() { # point_shard_check POINT PRIMARY — a shard's images are in the point whole, or not at all; else die
    local m have=() miss=()
    for m in $(svc_shard "$2"); do
        if awk -v s="$m" '$1==s {f=1} END {exit !f}' "$1/images.lock" 2>/dev/null; then have+=("$m"); else miss+=("$m"); fi
    done
    (( ${#have[@]} == 0 || ${#miss[@]} == 0 )) && return 0
    die "Restore point $(basename "$1") records the image of ${have[*]} but not of ${miss[*]} (taken before a shard was recorded whole) — restoring it would run $2's containers on different versions. Nothing was changed.
  Pick a newer point: ./mediastack.sh backup list $2"
}

shard_member_refuse() { # shard_member_refuse SVC VERB — a shard member is never handled alone; else die
    local p; p=$(svc_label "$1" mediastack.shard)
    [[ -z "$p" ]] || die "$1 is part of $p — its containers go back together: ./mediastack.sh $2 $p"
}

point_record() { # point_record DEST KIND NOTE SVC... — images.lock and meta, BEFORE stopping (inspect needs the containers)
    local dest=$1 kind=$2 note=${3//$'\n'/ } s ref ver lock="" rows="" lost=(); shift 3
    c_inspect_all; image_store_init
    for s in "$@"; do
        ref=$(svc_digest "$s")
        # a container not running has no image to record; one running without
        # a known digest is a gap restore and rollback must not meet unwarned
        if [[ -z "$ref" ]]; then
            [[ "$(c_state "$(svc_cname "$s")")" == running ]] && lost+=("$s")
            continue
        fi
        ver=$(svc_version "$s" "$(svc_cname "$s")" || true)
        lock+="$s $ref"$'\n'; rows+="$s ${ver:--} $ref"$'\n'
    done
    printf '%s' "$lock" | sudo tee "$dest/images.lock" >/dev/null
    { printf 'kind=%s\nnote=%s\n' "$kind" "$note"; printf '%s' "$rows"; } | sudo tee "$dest/meta" >/dev/null
    (( ${#lost[@]} )) || return 0
    warn "No image digest for ${lost[*]} — this point cannot put them back on their exact images (a shard among them will not restore from it)"
    notify ops "Restore point incomplete" "Point \`$(basename "${dest%.partial}")\` has no image digest for: ${lost[*]}. Restore and rollback cannot return them to their exact images from it." warning
}

cmd_backup_list() { # backup list [svc] — every restore point, newest first; with a service, what it ran in each
    load_env
    local svc=${1:-} broot run="" tgt="" rel ts kind note ver mark
    broot=$(env_get BACKUP_ROOT)
    if [[ -n "$svc" ]]; then
        svc_exists "$svc" || die "No service '$svc'."
        c_inspect_all; run=$(svc_digest "$svc")
        [[ -z "$run" ]] || tgt=$(rollback_target "$broot" "$svc" "$run") || tgt=""
    fi
    local rows; rows=$(points_holding "$broot" "$svc")
    [[ -n "$rows" ]] || { info "No restore points${svc:+ holding $svc} under $broot yet — take one: ./mediastack.sh backup"; return 0; }
    if [[ -n "$svc" ]]; then printf '  %-15s  %-13s  %-26s  %-8s  %s\n' WHEN KIND "$(tr '[:lower:]' '[:upper:]' <<<"$svc")" "" NOTE
    else printf '  %-15s  %-13s  %s\n' WHEN KIND NOTE; fi
    while read -r rel; do
        ts=${rel#pre-update/}; kind=$(point_kind "$broot/$rel" "$rel"); note=$(point_meta "$broot/$rel" note)
        if [[ -n "$svc" ]]; then
            ver=$(point_version "$broot/$rel" "$svc")
            # current: the image running now; rollback: where `rollback <svc>` goes
            mark=""
            [[ -n "$run" && "$(awk -v s="$svc" '$1==s {print $2}' "$broot/$rel/images.lock" 2>/dev/null || true)" == "$run" ]] && mark=current
            [[ "$rel" == "$tgt" ]] && mark=rollback
            printf '  %-15s  %-13s  %-26s  %-8s  %s\n' "$ts" "$kind" "${ver:0:26}" "$mark" "$note"
        else
            printf '  %-15s  %-13s  %s\n' "$ts" "$kind" "$note"
        fi
    done <<<"$rows"
}

point_meta() { # point_meta POINT KEY -> the value ("" when the point has no meta)
    [[ -f "$1/meta" ]] || return 0
    sed -n "s/^$2=//p" "$1/meta" | sed -n 1p
}

point_private() { # point_private DEST — the archives hold every app's keys and databases: root reads them, nobody else
    # (meta, images.lock and SHA256SUMS stay readable: backup list and the skip rule read them without sudo)
    local f
    for f in "$1"/*.tar.gz; do
        [[ -e "$f" ]] || continue
        sudo chmod 600 "$f" || { fail "could not restrict $f"; return 1; }
    done
}

points_private() { # points_private — restore points made before point_private existed were 644: tighten them, once per backup
    local broot; broot=$(env_get BACKUP_ROOT)
    sudo find "$broot" -maxdepth 3 -name '*.tar.gz' ! -perm 600 -exec chmod 600 {} + 2>/dev/null || true
}

backup_snapshot() { # backup_snapshot CROOT DEST — runs with the stack stopped; -> 0, or BACKUP_PARTIAL if an archive failed
    # stopped_run's caller tests it with ||, and there bash ignores set -e:
    # every step here checks itself
    local croot=$1 dest=$2 s rc=0
    # the services' config folders, and the folders backed up without being
    # provisioned (mediastack.backup: Traefik's certificates, Nov 2026)
    for s in $( { svc_managed_where mediastack.config true; svc_managed_where mediastack.backup true; } | sort -u); do
        [[ -d "$croot/$s" ]] || continue
        # jellyfin's default transcode dir is inside /config; in-flight or
        # orphaned HLS segments are not config (wire moves them to /cache)
        # Traefik's access log is a record of who was refused, kept a week and
        # no further (services/crowdsec); its local plugins are fetched again by up
        sudo tar -C "$croot" --exclude="$s/data/transcodes" --exclude="$EDGE_ACCESS_LOG" --exclude="$EDGE_PLUGINS" -czf "$dest/$s.tar.gz" "$s" || { fail "tar failed for $s"; rc=$BACKUP_PARTIAL; }
    done
    { sudo cp "$ENV_FILE" "$dest/env" && sudo chmod 600 "$dest/env"; } || { fail "could not copy .env into the restore point"; return 1; }
    if [[ -s "$PINS_FILE" ]]; then sudo cp "$PINS_FILE" "$dest/pins.yml" || { fail "could not copy the pins into the restore point"; return 1; }; fi
    logerr_point_save "$dest" || { fail "could not copy the acknowledged log errors into the restore point"; rc=$BACKUP_PARTIAL; }
    report_identity_save "$dest" || { fail "could not copy the report's identity into the restore point"; rc=$BACKUP_PARTIAL; }
    if [[ -d "$CUSTOM_DIR" ]]; then
        sudo tar -C "$SCRIPT_DIR" -czf "$dest/custom.tar.gz" custom || { fail "tar failed for custom/"; rc=$BACKUP_PARTIAL; }
    fi
    point_private "$dest" || return 1
    ( cd "$dest" && sudo sh -c 'sha256sum * > SHA256SUMS' ) || { fail "could not write the restore point's checksums"; return 1; }
    return "$rc"
}

# ------------------------------------------------------ stopped services --
# A backup and a scoped pre-update point stop containers, then start them
# again. Docker never restarts them on its own: `compose stop` marks them as
# deliberately stopped, and that outlives a reboot. So STOP_MARKER names what
# is down while the work runs; stopped_run's EXIT trap starts it again on any
# exit (an error, Ctrl-C, a dropped SSH session, a shutdown's SIGTERM), and the
# boot guard does after what no trap survives (a power cut, kill -9);
# STOP_MARKER itself lives with the other path globals in mediastack.sh.
# `restore` stays out on purpose: restarting a service on a half-extracted
# config is worse than leaving it down for the restore to be run again.
BACKUP_PARTIAL=3   # the work finished, but an archive failed (not an interruption)
STOPPED_DOWN=5     # what it stopped did not all start again (the stack, or part of it, is down)

dc_running() { # -> the running services the stack still defines, one a line; rc 1 when compose cannot say
    # compose lists every running container of the project, a retired app's too, then refuses it by name
    # ("no such service": JellySearch at schema 73, the test box, 31 Dec 2026 — the upgrade's restore point
    # failed on it). Such a container is said and left alone: the next up removes it (--remove-orphans)
    local run defd s
    run=$(DC ps --services --status running) || return 1
    defd=$(DC config --services) || return 1
    for s in $run; do
        if grep -qxF "$s" <<<"$defd"; then echo "$s"
        else info "$s: running, but no longer part of the stack — left as it is; the next ./mediastack.sh up removes it" >&2; fi
    done
}

stopped_starting() { # stopped_starting SVC... -> those Docker still calls "starting": its healthcheck has not judged them yet
    local s
    INSPECT_JSON=""; c_inspect_all
    for s in "$@"; do
        if [[ "$(c_health "$(svc_cname "$s")")" == starting ]]; then echo "$s"; fi
    done
}

stopped_run() { # stopped_run WHAT "SVC..." CMD [ARG...] — stop SVC ("" = what is running), run CMD, start them whatever happens
    local what=$1 svcs=$2; shift 2
    # "" is named now, as what is running: the trap starts again only what this
    # run stopped (starting every enabled service would undo a `down`)
    if [[ -z "$svcs" ]]; then
        svcs=$(dc_running) || { fail "$what: could not list the running services"; return 1; }
        svcs=$(paste -sd' ' <<<"$svcs")
        [[ -n "$svcs" ]] || { info "$what: nothing is running — nothing to stop or start"; "$@"; return; }
    fi
    # a service still starting is never stopped part way: an app's first run cut short (its database half
    # made) can leave it broken for good — found by the matrix, 25 Dec 2026: the first wire's restore point
    # stopped Kavita 50 s into making its database, and it never started again. Docker's verdict first, bounded
    local starting=()
    # shellcheck disable=SC2086  # a word list
    mapfile -t starting < <(stopped_starting $svcs)
    if (( ${#starting[@]} )); then
        info "$what: ${starting[*]} still starting — waiting for Docker's verdict before stopping anything (up to ${START_WAIT}s)"
        wait_verdict "${starting[@]}" || warn "$what: ${VERDICT_BAD} did not come up (${VERDICT_WHY[${VERDICT_BAD%% *}]}) — stopped as it is"
    fi
    info "$what: stopping $(wc -w <<<"$svcs") service(s) for a consistent copy — they start again when it is done (~20-40s)"
    mkdir -p "$LOCAL_DIR"; repo_owned "$LOCAL_DIR"
    printf '%s\n%s\n' "$what" "$svcs" > "$STOP_MARKER"; repo_owned "$STOP_MARKER"
    # gluetun stopped on purpose: everything the host tracked from its address
    # is from before — forgotten, or the leak gate at the start waits it out
    local gip="" rc=0
    if [[ " $svcs " == *" gluetun "* ]]; then gip=$(gluetun_addr); fi
    shutdown_hold "mediastack $what (services stopped)"   # until they are up again (released below, whatever the work did)
    (
        trap stopped_restart EXIT
        trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
        # set -e is off in here (the caller tests us with ||): check each step
        # compose's progress captured, not drawn: on a terminal it redraws in
        # place, and the run's record took each redraw as a line (found live)
        local out
        # shellcheck disable=SC2086  # a word list
        out=$(DC stop $svcs 2>&1) || { fail "$what: could not stop ${svcs:-the stack}: $(oneline "$out")"; exit 1; }   # gate-ok: its callers asked (backup, update, upgrade)
        lt_flows_forget "$gip"
        "$@"
    ) || rc=$?
    # the stops and starts above ran in a subshell: their cache clears never
    # reached this one (found Nov 2026: the gate held Prowlarr stopped, the
    # parent still read it running)
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    shutdown_release
    return "$rc"
}

stopped_start() { # start what STOP_MARKER names; the marker goes only once they are up (or the leak gate holds them)
    local what svcs s group=() rest=() rc=0 vg defd
    { read -r what; read -r svcs || true; } < "$STOP_MARKER"
    # a marker cut short (power loss mid-write) names nothing: everything enabled
    [[ -n "$svcs" ]] || svcs=$(svc_enabled_managed | paste -sd' ')
    # a name the stack no longer defines (retired since the marker was written) is refused by compose,
    # and every start with it — this one, each boot's — would fail: dropped, said (31 Dec 2026)
    if defd=$(DC config --services 2>/dev/null) && [[ -n "$defd" ]]; then
        for s in $svcs; do grep -qxF "$s" <<<"$defd" || info "$what: $s is no longer part of the stack — not started" >&2; done
        svcs=$(for s in $svcs; do grep -xF "$s" <<<"$defd" || true; done | paste -sd' ')
    fi
    # the VPN group last, through the leak gate (services/gluetun/gate.sh)
    vg=" $(vpn_group | paste -sd' ') "
    for s in $svcs; do
        if [[ "$vg" == *" $s "* ]]; then group+=("$s"); else rest+=("$s"); fi
    done
    # each as it was: a change made meanwhile (a released pin, a new image
    # pulled) is update's to apply, with its restore point and its proofs
    # (found live Nov 2026: this restart moved gluetun to a new image, and the
    # update after it saw nothing to prove)
    local out
    if (( ${#rest[@]} )); then   # compose's own words kept: its reason is the failure's (found 31 Dec 2026: a bare "did not start again")
        out=$(DC up -d --no-recreate "${rest[@]}" 2>&1) || { STOPPED_WHY=$(oneline "$out"); return 1; }   # gate-ok: starts what it stopped, recreates nothing
    fi
    if (( ${#group[@]} )); then
        if ! wait_verdict --recover gluetun; then
            # the copy is done: what is left is the VPN group, and starting it is the 5-minute check's job — through
            # the leak gate, once gluetun is healthy. Kept, the marker read to that check as a copy still running, and
            # it never started them (found live, 22 Dec 2026: an update offline left them down until someone ran up)
            warn "$what: gluetun ${VERDICT_WHY[gluetun]} — the VPN'd services (${group[*]}) are left to the 5-minute check, which starts them once it is healthy"
            notify ops "VPN'd services wait for gluetun" "After the $what, gluetun ${VERDICT_WHY[gluetun]}: ${group[*]} start on their own once it is healthy (the 5-minute check, through the leak gate). Nothing to do unless it stays so — then: \`./mediastack.sh doctor\`" warning
            sudo rm -f "$STOP_MARKER"
            return 0
        fi
        vpn_start_group --no-recreate "${group[@]}" || rc=$?
        (( rc != 1 )) || return 1   # 3: held by the gate, which told ops and owns them now
    fi
    sudo rm -f "$STOP_MARKER"
}

stopped_restart() { # stopped_run's EXIT trap: the services come back first, messages after
    local rc=$? what
    what=$(head -1 "$STOP_MARKER")
    # an upgrade starts them itself, on its new version (up): restarted as
    # they were, they meet the new leak gate's rules with the old containers
    # (found live Dec 2026: gluetun held for IPv6 until up recreated it).
    # Only a finished copy leaves them down; anything else starts them here
    if (( rc == 0 )) && [[ -n "${STOPPED_LEAVE_DOWN:-}" ]]; then
        info "$what: done — what it stopped stays stopped: $STOPPED_LEAVE_DOWN starts it"
        exit 0
    fi
    info "$what: starting again what it stopped (up to ~1 min)"
    STOPPED_WHY=""
    if ! stopped_start; then
        fail "$what: the services it stopped did not start again${STOPPED_WHY:+ (compose: $STOPPED_WHY)} — run: ./mediastack.sh up"
        notify ops "The stack is down" "The $what stopped services that did not start again${STOPPED_WHY:+ (compose: $STOPPED_WHY)}. Run \`./mediastack.sh up\` on the host." failure
        exit "$STOPPED_DOWN"
    fi
    if (( rc != 0 && rc != BACKUP_PARTIAL )); then
        warn "$what stopped early (exit $rc) — the services it stopped were started again"
        notify ops "${what^} stopped early — services running again" "Exit $rc (an error, Ctrl-C, a dropped session or a shutdown): the services it stopped were started again. The restore point it was making is incomplete and is never used." failure
    fi
    exit "$rc"
}

stopped_recover() { # at boot: a marker left behind is a stop no trap could undo (a power cut, kill -9)
    [[ -f "$STOP_MARKER" ]] || return 0
    local what; what=$(head -1 "$STOP_MARKER")
    if stopped_start; then
        warn "$what was cut off (power loss or a killed run) — the services it stopped were started again"
        notify ops "${what^} cut off — services started again at boot" "Found at boot: the services it stopped were started again. The restore point it was making is incomplete and is never used." failure
    else
        fail "$what was cut off and the services it stopped did not start — run: ./mediastack.sh up"
        notify ops "The stack is down" "Found at boot: a cut-off $what left services stopped, and they did not start. Run \`./mediastack.sh up\` on the host." failure
    fi
}

prune_partial() { # prune_partial DIR — incomplete points left by a failed or interrupted run
    local d
    for d in "$1"/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].partial; do
        [[ -d "$d" ]] || continue
        info "Removing incomplete restore point $(basename "$d")"
        sudo rm -rf "$d"
    done
}

# Tiered (grandfather-father-son) retention, all knobs in .env:
#   BACKUP_KEEP_DAILY   (7)  newest N restore points, kept unconditionally
#   BACKUP_KEEP_WEEKLY  (4)  beyond those: newest point per ISO week, N weeks
#   BACKUP_KEEP_MONTHLY (6)  beyond those: newest point per month, N months
# 0 disables a tier; the newest point is never pruned; anything in
# BACKUP_ROOT not matching a restore-point name is never touched.
prune_backups() {
    local broot keepd keepw keepm
    broot=$(env_get BACKUP_ROOT)
    keepd=$(env_get BACKUP_KEEP_DAILY)
    keepw=$(env_get BACKUP_KEEP_WEEKLY)
    keepm=$(env_get BACKUP_KEEP_MONTHLY)
    prune_partial "$broot"
    local -a all
    local d
    all=()
    for d in "$broot"/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]; do
        [[ -d "$d" ]] && all+=("$(basename "$d")")
    done
    mapfile -t all < <(printf '%s\n' "${all[@]}" | sort -r)
    (( ${#all[@]} )) || return 0
    local -A keepset seenw seenm
    local p d wk mo i=0 pruned=0 nw=0 nm=0
    for p in "${all[@]}"; do
        d=${p:0:8}
        if (( i < keepd )) || (( i == 0 )); then keepset[$p]=1; i=$((i+1)); continue; fi
        i=$((i+1))
        wk=$(date -d "$d" +%G-%V 2>/dev/null) || { keepset[$p]=1; continue; }
        mo=${d:0:6}
        if [[ -z "${seenw[$wk]:-}" ]] && (( nw < keepw )); then
            seenw[$wk]=1; nw=$((nw+1)); keepset[$p]=1; continue
        fi
        seenw[$wk]=1
        if [[ -z "${seenm[$mo]:-}" ]] && (( nm < keepm )); then
            seenm[$mo]=1; nm=$((nm+1)); keepset[$p]=1; continue
        fi
        seenm[$mo]=1
    done
    for p in "${all[@]}"; do
        [[ -n "${keepset[$p]:-}" ]] && continue
        info "Pruning restore point $p (older than the retention policy keeps)"
        sudo rm -rf "${broot:?}/$p"; pruned=$((pruned+1))
    done
    ok "restore points: kept $(( ${#all[@]} - pruned )), pruned $pruned — policy: the last $keepd backups, plus one per week for $keepw weeks, plus one per month for $keepm months (BACKUP_KEEP_* in .env — the next backup uses them)"
}

# Scoped pre-update restore point: stops and snapshots ONLY the named
# service(s), leaving the rest of the stack running. Lands under
# $BACKUP_ROOT/pre-update/ — a pool the GFS prune_backups never scans (it
# globs top-level timestamp dirs only), so scheduled retention is untouched.
# Retained by its own count-based prune_preupdate. Used by targeted
# `update <svc>`. No whole-croot space precheck (a single service tar is
# small); a failed tar still fails loud below.
preupdate_backup() {
    local broot croot dest ts s rc=0
    broot=$(env_get BACKUP_ROOT); croot=$(env_get CONFIG_ROOT)
    ts=$(ts_now); dest="$broot/pre-update/$ts.partial"; sudo mkdir -p "$dest"   # renamed once complete (see cmd_backup)
    info "Pre-update restore point (scoped to: $*): ${dest%.partial}"

    # every container's image, members included (rollback pins them all)
    # shellcheck disable=SC2046  # a word list of services
    point_record "$dest" update-scoped "" $(svc_shard "$@")

    local src
    for s in "$@"; do
        info "snapshotting $s (only this service stops)..."
        # its shard stops with it: a consistent database
        src=0; stopped_run "pre-update restore point ($s)" "$(svc_shard "$s" | tr '\n' ' ')" preupdate_snapshot "$croot" "$dest" "$s" || src=$?
        case $src in
            0) ;;
            "$BACKUP_PARTIAL") rc=1 ;;
            "$STOPPED_DOWN") die "Pre-update restore point stopped early, and $s is not running (above) — nothing was kept, nothing updated. Run: ./mediastack.sh up" ;;
            *) die "Pre-update restore point stopped early (exit $src) — $s was started again; nothing was kept, nothing updated." ;;
        esac
    done
    sudo cp "$ENV_FILE" "$dest/env"; sudo chmod 600 "$dest/env"
    if [[ -s "$PINS_FILE" ]]; then sudo cp "$PINS_FILE" "$dest/pins.yml"; fi
    logerr_point_save "$dest" || rc=1
    point_private "$dest" || die "could not make the pre-update point private — nothing updated."
    ( cd "$dest" && sudo sh -c 'sha256sum * > SHA256SUMS' )
    if (( rc == 0 )); then sudo mv "$dest" "${dest%.partial}"; ok "Pre-update restore point complete: ${dest%.partial}"
    else
        notify ops "Pre-update backup failed" "Scoped restore point \`$dest\` finished with errors — **do not trust it**. Inspect on the host; the next one removes it." failure
        die "Pre-update backup finished WITH ERRORS — $dest is kept for inspection, never restored from, and removed by the next one."
    fi
    prune_preupdate
}

preupdate_snapshot() { # preupdate_snapshot CROOT DEST SVC — runs with SVC's shard stopped; -> 0, or BACKUP_PARTIAL
    local croot=$1 dest=$2 s=$3
    [[ -d "$croot/$s" ]] || return 0
    # same transcode exclude as the full backup (canonical: backup_snapshot)
    sudo tar -C "$croot" --exclude="$s/data/transcodes" -czf "$dest/$s.tar.gz" "$s" || { fail "tar failed for $s"; return "$BACKUP_PARTIAL"; }
}

# Pre-update pool retention: keep the newest BACKUP_KEEP_PREUPDATE scoped (never fewer than the newest)
# points, prune the rest. Independent of the GFS prune_backups; only ever
# touches $BACKUP_ROOT/pre-update/.
prune_preupdate() {
    local broot keep pud d n=0 pruned=0
    broot=$(env_get BACKUP_ROOT); keep=$(env_get BACKUP_KEEP_PREUPDATE)
    pud="$broot/pre-update"; [[ -d "$pud" ]] || return 0
    prune_partial "$pud"
    local -a all=()
    for d in "$pud"/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]; do
        [[ -d "$d" ]] && all+=("$(basename "$d")")
    done
    (( ${#all[@]} )) || return 0
    mapfile -t all < <(printf '%s\n' "${all[@]}" | sort -r)
    for d in "${all[@]}"; do
        # the newest stays whatever the count: it is the point the update just made, the one its rollback needs
        n=$((n+1)); (( n <= keep || n == 1 )) && continue
        sudo rm -rf "${pud:?}/$d"; pruned=$((pruned+1))
    done
    ok "pre-update points: kept $(( ${#all[@]} - pruned )), pruned $pruned (BACKUP_KEEP_PREUPDATE=$keep)"
}

point_check() { # point_check DIR — the point's checksums and archives, or die: nothing restores from a point that fails this
    [[ -f "$1/SHA256SUMS" ]] || die "No checksums in $1 — the point was never completed; not restoring from it."
    local bad
    bad=$( cd "$1" && sudo sha256sum -c --quiet SHA256SUMS 2>&1 ) \
        || die "Checksums FAILED for $1 — the point is damaged, not restoring from it:"$'\n'"$bad"
    ok "Checksums OK for $(basename "$1")"
    local f; for f in "$1"/*.tar.gz; do
        [[ -e "$f" ]] || continue
        sudo tar -tzf "$f" >/dev/null 2>&1 || die "Corrupt archive: $f — not restoring from it."
    done
}

cmd_backup_verify() {
    load_env
    local broot t="${1:-}"
    broot=$(env_get BACKUP_ROOT)
    [[ -n "$t" ]] || t=$(latest_restore_point)
    [[ -n "$t" && -d "$broot/$t" ]] || die "No restore point '${t:-(none yet)}' under $broot"
    point_check "$broot/$t"
    ok "Archives readable. (True proof is a restore drill: restore --service <svc>.)"
}

# ------------------------------------------------ restore / rollback / hold --
# A hold keeps a service at one image — what restore, rollback and update --to
# put it on — until its owner releases it (unhold). It lives in local/pins.yml,
# a compose override; the key line carries when it was held, so doctor can ask
# about one that has stayed long. Every image the stack ships is pinned to its
# exact build in services/*/compose.yml either way: held = kept back from that.
HOLD_DAYS_ASK=14     # doctor asks whether a hold this old is still meant
HELD_NOW=()          # held this run, by the name that releases them (held_warn)

pin_service() { # pin_service svc image_ref — hold svc at image_ref (the name stays: pins.yml is the file)
    local now p; now=$(date +%s)
    mkdir -p "$LOCAL_DIR"; repo_owned "$LOCAL_DIR"
    touch "$PINS_FILE"; repo_owned "$PINS_FILE"
    grep -q '^services:' "$PINS_FILE" || echo "services:" > "$PINS_FILE"
    if grep -q "^  $1:" "$PINS_FILE"; then
        # replace the image line following the service key; held again: from now
        sudo sed -i -e "/^  $1:/,/image:/ s|image:.*|image: $2|" -e "s|^  $1:.*|  $1: # held since $now|" "$PINS_FILE"
    else
        printf '  %s: # held since %s\n    image: %s\n' "$1" "$now" "$2" >> "$PINS_FILE"
    fi
    repo_owned "$PINS_FILE"
    # a member names its shard: unhold releases the shard whole (the restore drill, 7 Dec 2026)
    p=$(svc_label "$1" mediastack.shard); p=${p:-$1}
    [[ " ${HELD_NOW[*]} " == *" $p "* ]] || HELD_NOW+=("$p")
    ok "$1 held at $2"
}

held_warn() { # the last thing said after a run that held something: what is held, and how to release it
    local n=${#HELD_NOW[@]}
    (( n )) || return 0
    if (( n == 1 )); then
        warn "${HELD_NOW[0]} is now held at that version: updates skip it until released — ./mediastack.sh unhold ${HELD_NOW[0]}"
    else
        warn "$n services are now held at those versions (${HELD_NOW[*]}): updates skip them until released — ./mediastack.sh unhold all (or one: unhold <svc>)"
    fi
}

held_list() { # the held services, one per line (pins.yml's service keys: two spaces, a name, a colon)
    [[ -s "$PINS_FILE" ]] || return 0
    grep -oE '^  [a-z0-9][a-z0-9-]*:' "$PINS_FILE" | tr -d ' :' | sort || true
}

held_since() { # held_since svc -> epoch it was held; rc 1 when the file does not say (held before it was recorded)
    local v
    v=$(sed -n "s|^  $1: # held since \([0-9][0-9]*\)\$|\1|p" "$PINS_FILE" 2>/dev/null)
    [[ -n "$v" ]] || return 1
    echo "$v"
}

hold_release() { # hold_release svc — a shard is released whole (named by its primary or any member); rc 1 refused
    local p m saved removed=()
    p=$(svc_label "$1" mediastack.shard); p=${p:-$1}
    saved=$(cat "$PINS_FILE")
    for m in $(svc_shard "$p"); do
        grep -q "^  $m:" "$PINS_FILE" || continue
        sed -i "/^  $m:/,+1d" "$PINS_FILE"; removed+=("$m")
    done
    (( ${#removed[@]} )) || { ok "$p is not held."; return 0; }
    [[ $(grep -c ':' "$PINS_FILE") -le 1 ]] && rm -f "$PINS_FILE"
    RENDERED_JSON=""
    # released, authentik must still not go back or skip a release
    if [[ "$p" == authentik ]] && ! ( authentik_release_check ); then
        printf '%s\n' "$saved" > "$PINS_FILE"; repo_owned "$PINS_FILE"
        fail "authentik stays held — nothing changed for it."
        return 1
    fi
    # recorded only: the next update applies it — its restore point, the gate,
    # a changed gluetun's proofs (a compose up here skipped all of them)
    ok "Released ${removed[*]} — back to the version the stack ships. The next 'update' applies it."
}

_doctor_held() { # doctor: each held service named, with how long; one held HOLD_DAYS_ASK days or more asked about
    hr "doctor: held services"
    local s p since days now done_=" " n=0; now=$(date +%s)
    for s in $(held_list); do
        p=$(svc_label "$s" mediastack.shard); p=${p:-$s}
        [[ "$done_" == *" $p "* ]] && continue; done_+="$p "; n=$((n + 1))
        if ! since=$(held_since "$p"); then
            warn "$p is held, since when is not recorded (held before the date was kept) — updates skip it. Still meant? Release: ./mediastack.sh unhold $p"
            continue
        fi
        days=$(( (now - since) / 86400 ))
        if (( days >= HOLD_DAYS_ASK )); then
            warn "$p has been held for $days days — updates skip it. Still meant? Release: ./mediastack.sh unhold $p"
        else
            info "$p held for $days day(s) — updates skip it until: ./mediastack.sh unhold $p"
        fi
    done
    (( n )) || ok "nothing held: every service follows the version the stack ships"
}

cmd_unhold() { # unhold <svc|all>
    local s="${1:?usage: unhold <service>|all}" rc=0 done_=" "; load_env
    [[ -s "$PINS_FILE" ]] || { ok "Nothing is held."; return 0; }
    if [[ "$s" != all ]]; then
        svc_exists "$s" || die "No service '$s'. Held now: $(held_list | paste -sd' ' -)"
        hold_release "$s" || exit 1
        return 0
    fi
    # each shard's primary named first: a release re-renders, and a member is released with its primary
    local p ps=()
    for s in $(held_list); do
        p=$(svc_label "$s" mediastack.shard); p=${p:-$s}
        [[ "$done_" == *" $p "* ]] && continue; done_+="$p "; ps+=("$p")
    done
    for p in "${ps[@]}"; do hold_release "$p" || rc=1; done
    (( rc == 0 )) || die "not everything was released — the reason is above; what is still held: ./mediastack.sh list held"
}

restore_keys_back() { # restore_keys_back POINT-DIR SVC... — what the stack wrote in .env for each (its env.tsv rows, writer script) as the point had it
    # the restored apps hold the point's logins and secrets: with newer ones in .env
    # (set-credentials, rotate-secrets since) wire could not sign in, and the error
    # blamed a hand setup (the restore drill, 7 Dec 2026). Only the stack's own
    # values: what you chose stays as it is now. Named, never printed.
    local dir=$1 penv s f key writer praw craw back=(); shift
    penv=$(mktemp); chmod 600 "$penv"
    # shellcheck disable=SC2024  # root reads the point's copy; the redirect is to our own 600 temp file, as meant
    if ! sudo cat "$dir/env" > "$penv" 2>/dev/null; then
        rm -f "$penv"
        warn "this restore point holds no copy of .env — the stack's own logins stay as .env has them now (one the restored app refuses: ./mediastack.sh set-credentials <it>)"
        return 0
    fi
    for s in "$@"; do
        f="$(svc_dir "$s")/env.tsv"; [[ -f "$f" ]] || continue
        while IFS=$'\t' read -r key _ _ writer _; do
            [[ "$writer" == script && "$key" =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
            praw=$(grep "^$key=" "$penv" | tail -n 1) || true
            [[ -n "$praw" ]] || continue   # a key newer than the point: .env's stands
            craw=$(grep "^$key=" "$ENV_FILE" | tail -n 1) || true
            [[ "$praw" != "$craw" ]] || continue
            env_set "$key" "$(env_decode "${praw#*=}")"
            back+=("$key")
        done < <(grep -vE '^(#|[[:space:]]*$)' "$f")
    done
    rm -f "$penv"
    if (( ${#back[@]} )); then ok "back in .env as the point had them (the restored apps hold these): ${back[*]}"; fi
}

cmd_restore() {
    load_env; require_mounts
    local svc="" all_svcs=0 from=""
    while [[ $# -gt 0 ]]; do case "$1" in
        --service) svc="$2"; shift 2 ;;
        --all) all_svcs=1; shift ;;
        --from) from="$2"; shift 2 ;;
        *) die "Unknown restore arg '$1' (usage: restore --service SVC|--all [--from TS])" ;;
    esac; done
    (( all_svcs )) || [[ -n "$svc" ]] || die "usage: restore --service SVC | --all  [--from TIMESTAMP]"
    local broot; broot=$(env_get BACKUP_ROOT)
    local tsglob='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]'
    if [[ -z "$from" ]]; then
        if [[ -n "$svc" ]]; then
            # rollback: newest point covering this service across BOTH pools —
            # the scoped pre-update point is the exact pre-update state, so it
            # wins over an older nightly full when it's newer. $from carries the
            # $broot-relative path (may be "pre-update/<ts>").
            from=$( { for d in "$broot"/pre-update/$tsglob "$broot"/$tsglob; do
                        [[ -d "$d" && -f "$d/$svc.tar.gz" ]] && printf '%s\t%s\n' "$(basename "$d")" "${d#"$broot"/}"
                     done; } | sort -r | sed -n 1p | cut -f2 )
        else
            # full restore: newest GFS point only — never a partial pre-update one
            from=$(latest_restore_point)
        fi
    fi
    if [[ -z "$from" || ! -d "$broot/$from" ]]; then
        local avail="" d
        for d in "$broot"/$tsglob; do [[ -d "$d" ]] && avail+="$(basename "$d") "; done
        die "No restore point found. Available: $avail"
    fi
    # the whole point is proven before a single service stops: restore is not
    # under stopped_run (a half-extracted config must not restart), so the
    # only safe failure is one that happens before anything moves
    point_check "$broot/$from"
    [[ -z "$svc" ]] || shard_member_refuse "$svc" "restore --service"
    local targets; if (( all_svcs )); then targets=$(svc_managed); else targets="$svc"; fi
    local s; for s in $targets; do point_shard_check "$broot/$from" "$s"; done
    maint_lock restore 0   # never while a timer's update or backup has the stack
    # shellcheck disable=SC2086  # a word list
    interrupt_gate "the restore" $targets \
        || die "restore: nothing was stopped — run it again once they have finished, or go ahead anyway with --now"
    info "Restoring from $from"
    local croot ts s ref gip start=() idle=() rflag=() got
    croot=$(env_get CONFIG_ROOT); ts=$(ts_now)
    local m
    for s in $targets; do
        svc_exists "$s" || die "No service '$s'."
        # gluetun stopped on purpose: what the host tracked from its address is from before
        if [[ "$s" == gluetun ]]; then gip=$(gluetun_addr); rflag=(--restore); fi
        # shellcheck disable=SC2046  # the shard stops together (its data is one folder)
        DC stop $(svc_shard "$s") >/dev/null
        [[ "$s" != gluetun ]] || lt_flows_forget "$gip"
        got=0
        if [[ -f "$broot/$from/$s.tar.gz" ]]; then
            got=1
            [[ -d "$croot/$s" ]] && sudo mv "$croot/$s" "$croot/$s.pre-restore.$ts"
            sudo tar -C "$croot" -xzf "$broot/$from/$s.tar.gz"
            ok "$s config restored (previous kept at $s.pre-restore.$ts)"
            # its errors' acknowledgements as they were then: one acknowledged since waits again (lib/logerrors.sh)
            for m in $(svc_shard "$s"); do logerr_point_restore "$broot/$from" "$m"; done
        fi
        for m in $(svc_shard "$s"); do
            ref=$(awk -v s="$m" '$1==s{print $2}' "$broot/$from/images.lock" 2>/dev/null || true)
            [[ -n "$ref" ]] && pin_service "$m" "$ref"
        done
        if svc_enabled "$s"; then start+=("$s"); elif (( got )); then idle+=("$s"); fi
    done
    # before anything starts: a restored database starts with the password it was made with
    # shellcheck disable=SC2086  # $targets: service names, one word each
    restore_keys_back "$broot/$from" $targets
    # the whole install back: it reports as the same install (a rebuilt host is not a stranger to its watchdog)
    if (( all_svcs )); then report_identity_restore "$broot/$from" || fail "the report's identity could not be put back — it reports as a new install"; fi
    # the portal at an older point: anyone it gained since is missing, not deleted — their
    # removal from the apps waits for the operator (lib/people.sh, the restore drill)
    if [[ " $targets " == *" authentik "* ]] && signin_is authentik; then people_hold_set "$from"; fi
    RENDERED_JSON=""
    (( ${#idle[@]} == 0 )) || info "${idle[*]} not enabled — restored, not started (./mediastack.sh enable <service> starts one)"
    if (( all_svcs )); then
        # the whole stack starts as up starts it: its checks first (the panel,
        # your certificate, ports, folders), gluetun proven, then the VPN group
        # (found live Nov 2026: on a rebuilt host, restore started what up
        # would have refused — the panel's mounts were never written)
        ok "configs restored — starting the stack as up does"
        MS_CHAIN=1 cmd_up   # a step of restore: its own last lines say what next, not up's advice
    elif (( ${#start[@]} )); then
        # one service: as update applies an image — the VPN group through the
        # leak gate, a restored gluetun proven by the full run before its group re-joins
        update_apply "${rflag[@]}" "${start[@]}"
    fi
    # the apps set up again as this version sets them: the restored one's settings, and what
    # talks to it — keys it holds from the point, a client secret the portal holds now
    # One service: its own turn and every pair it is in (wire <svc>), the rest untouched
    # (the checklist, Dec 2026: restoring seerr re-wired every app). One with no turn of
    # its own (gluetun, unbound…) is wired around by the others: the whole wire.
    if (( ${#start[@]} )) || (( all_svcs )); then
        local wscope=()
        if [[ -n "$svc" ]]; then rel_load; [[ -z "${WF_FAMILY[$svc]:-}" ]] || wscope=("$svc"); fi
        info "setting the apps up again around what came back (wire${wscope[*]:+ ${wscope[*]} — its own setup and what it is connected to})"
        ( cmd_wire "${wscope[@]}" ) || { fail "restored and started, but wire reported failures (above) — fix them, then: ./mediastack.sh wire${wscope[*]:+ ${wscope[*]}}"; exit 1; }
    fi
    edge_pages_state ""   # applied: an app still down is down for another reason
    ok "Restore done. Verify with: ./mediastack.sh status"
    held_warn   # the last line: what came back held, and how to release it
}

# rollback returns a service to the image that ran before its current one —
# the newest restore point holding a different image (a second rollback
# undoes the first); --from picks any point instead. Its config goes back
# with the image (a newer version may have upgraded its data), so it shows
# what it will do and asks first; --yes is for the panel and scripts.
cmd_rollback() {
    local usage="usage: rollback <svc> [--from TS] [--yes]" svc="" from="" yes=0
    while (( $# )); do case "$1" in
        --from) [[ -n "${2:-}" ]] || die "$usage"; from=$2; shift 2 ;;
        --yes)  yes=1; shift ;;
        -*)     die "Unknown rollback arg '$1' ($usage)" ;;
        *)      [[ -z "$svc" ]] || die "$usage"; svc=$1; shift ;;
    esac; done
    [[ -n "$svc" ]] || die "$usage"
    load_env
    svc_exists "$svc" || die "No service '$svc'."
    shard_member_refuse "$svc" rollback
    local broot run rel ts
    broot=$(env_get BACKUP_ROOT)
    c_inspect_all; run=$(svc_digest "$svc")
    if [[ -n "$from" ]]; then
        rel=$(point_resolve "$broot" "$from") || die "No restore point '$from' under $broot — see: ./mediastack.sh backup list $svc"
        [[ -f "$broot/$rel/$svc.tar.gz" ]] || die "Restore point '$from' does not hold $svc — see: ./mediastack.sh backup list $svc"
    else
        [[ -n "$run" ]] || die "rollback: cannot tell which image $svc runs (is it up?) — pick a point: ./mediastack.sh backup list $svc, then: rollback $svc --from <ts>"
        rel=$(rollback_target "$broot" "$svc" "$run") || die "No restore point holds an earlier image of $svc than the one it runs.
  To run a specific version instead: ./mediastack.sh update $svc --to <tag>
  That changes only the image: an older version may not read data a newer one
  upgraded — if it fails, 'rollback $svc' returns to the point update takes first."
    fi
    ts=${rel#pre-update/}
    local age; age=$(ts_age_hours "$ts") || age=""
    hr "rollback $svc"
    echo "  back to:     $(point_version "$broot/$rel" "$svc") (restore point $ts, $(point_kind "$broot/$rel" "$rel")${age:+, $(age_words "$age") old})"
    echo "  running now: $(running_version "$svc" "$run")"
    echo "  $svc's data since then — its settings, database, history — is replaced;"
    echo "  the current folder is kept as $svc.pre-restore.<now>. It is held on that"
    echo "  image (updates skip it) until: ./mediastack.sh unhold $svc"
    if (( ! yes )); then
        [[ -t 0 ]] || die "rollback replaces $svc's data, so it asks first — run it in a terminal, or add --yes"
        confirm "Roll $svc back?" || { info "Nothing changed."; return 0; }
    fi
    cmd_restore --service "$svc" --from "$rel"
}

rollback_target() { # rollback_target BROOT SVC RUNNING-DIGEST -> the newest point (broot-relative) holding a different image; rc 1 if none
    local rel ref
    while read -r rel; do
        ref=$(awk -v s="$2" '$1==s {print $2}' "$1/$rel/images.lock" 2>/dev/null || true)
        [[ -n "$ref" && "$ref" != "$3" ]] && { echo "$rel"; return 0; }
    done < <(points_holding "$1" "$2")
    return 1
}

points_holding() { # points_holding BROOT [SVC] -> complete points (broot-relative), newest first, both pools; with SVC only those holding it
    local d tsglob='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]'
    for d in "$1"/$tsglob "$1"/pre-update/$tsglob; do
        [[ -d "$d" ]] || continue
        [[ -z "${2:-}" || -f "$d/$2.tar.gz" ]] || continue
        printf '%s\t%s\n' "$(basename "$d")" "${d#"$1"/}"
    done | sort -r | cut -f2
}

point_resolve() { # point_resolve BROOT TS|pre-update/TS -> the point, broot-relative; rc 1 if none
    local p
    for p in "$2" "pre-update/$2"; do
        [[ "$p" =~ ^(pre-update/)?[0-9]{8}-[0-9]{6}$ && -d "$1/$p" ]] && { echo "$p"; return 0; }
    done
    return 1
}

point_kind() { # point_kind POINT REL -> its kind; a point from before meta: update-scoped in the scoped pool, else unknown
    local k; k=$(point_meta "$1" kind)
    [[ -n "$k" ]] && { echo "$k"; return 0; }
    [[ "$2" == pre-update/* ]] && echo update-scoped || echo unknown
}

point_version() { # point_version POINT SVC -> the version it holds (its digest when no version was recorded)
    local ver ref
    ver=$(awk -v s="$2" '$1==s {print $2}' "$1/meta" 2>/dev/null || true)
    ref=$(awk -v s="$2" '$1==s {print $2}' "$1/images.lock" 2>/dev/null || true)
    [[ -n "$ver" && "$ver" != - ]] || ver=$(digest_short "$ref")
    echo "${ver:-?}"
}

digest_short() { # digest_short REF -> sha256: and its first 12 hex digits (as docker shows it)
    local d=${1#*@}; echo "${d:0:19}"
}

running_version() { # running_version SVC DIGEST -> its version label, else the digest
    local v; v=$(svc_version "$1" "$(svc_cname "$1")" || true)
    [[ -n "$v" ]] && echo "$v" || digest_short "$2"
}

age_words() { # age_words HOURS -> "5 hours" / "3 days"
    if (( $1 < 48 )); then echo "$1 hours"; else echo "$(( $1 / 24 )) days"; fi
}

# ------------------------------------------------------------------ update --
update_change() { # update_change SVC VER-BEFORE DIGEST-BEFORE VER-AFTER DIGEST-AFTER -> "svc: a -> b", or nothing when unchanged
    # an image without a version label (postgres) still changes:
    # the digest says so, and stands in for the version it does not carry
    local s=$1 vb=$2 db=$3 va=$4 da=$5
    [[ "$vb" != "$va" || "$db" != "$da" ]] || return 0
    [[ "$vb" != "$va" ]] || { vb=$(digest_short "$db"); va=$(digest_short "$da"); }
    echo "$s: ${vb:-?} -> ${va:-?}"
}

pin_shard_to() { # pin_shard_to <primary> <tag> — the primary, and every member released in lockstep with it
    # lockstep = the same tag today: authentik's worker, and its LDAP outpost (a
    # different image, but authentik requires the same release); its database
    # (postgres:16) keeps its own version
    local one="$1" to="$2" base tag m
    base=$(svc_image "$one" | cut -d: -f1); tag=$(svc_image "$one" | cut -s -d: -f2)
    for m in $(svc_members "$one"); do
        [[ -n "$tag" && "$(svc_image "$m" | cut -s -d: -f2)" == "$tag" ]] \
            && pin_service "$m" "$(svc_image "$m" | cut -d: -f1):$to"
    done
    pin_service "$one" "$base:$to"
}
# `DC up` during an update, with the health verdict delegated to the script's
# own health gate. Compose's depends_on: service_healthy gating fails `up`
# (non-zero, fatal under set -e) the moment a service is briefly unhealthy on
# recreate — e.g. a new image mid first-run migration — aborting the update
# before vpn_reattach_guard and the tolerant 300s health gate ever run. We
# therefore treat ONLY an unhealthy dependency as non-fatal and let the gate
# adjudicate; every other up failure (a daemon error, broken config, image
# pull) still dies loudly with compose's message. Never swallow one.
apply_up() {
    local rerr rc a svcs=()
    for a in "$@"; do [[ "$a" == -* ]] || svcs+=("$a"); done   # pull takes the services, not up's flags
    pull_missing "${svcs[@]}" || die "$APPLY_VERB: pulling the images failed $PULL_TRIES times — the registry's message is above. Nothing further was applied."
    rerr=$(mktemp)
    if DC up -d "$@" 2>"$rerr"; then   # gate-ok: its callers asked (update, restore)
        cat "$rerr" >&2; rm -f "$rerr"; return 0
    fi
    rc=$?
    cat "$rerr" >&2   # always surface compose's output
    # a health wait is the gate's to judge; a daemon error, or a container that
    # failed and interrupted the rest, is the failure even when the lines it
    # interrupted mention "service_healthy" (found live Nov 2026: a failed
    # mount read as a health race)
    if grep -E 'is unhealthy|service_healthy' "$rerr" >/dev/null \
       && ! grep -E 'Error response from daemon|interrupted by the failure of' "$rerr" >/dev/null; then
        warn "compose aborted the apply on a transient health check — deferring the verdict to the health gate below"
        rm -f "$rerr"; return 0
    fi
    rm -f "$rerr"
    die "$APPLY_VERB: 'up' failed for a non-health reason (rc=$rc) — see compose's message above. Nothing further was applied."
}

UPDATE_GCHG=0   # update_apply's verdict: 1 when gluetun was recreated (its kill-switch is proven after the health gate)
UPDATE_GUARDED=0   # 1 when update_apply started VPN'd services through the gate, whose guard verified their attachment
APPLY_VERB=update   # what update_apply's and apply_up's messages call the run: update, or restore
update_apply() { # update_apply [--restore] TARGET... — apply the pulled images; the VPN group through the leak gate
    # The leak gate (services/gluetun/gate.sh): the VPN group starts last,
    # after gluetun is proven. gluetun changed -> its group stops, then it
    # (gluetun_recreate_prepare, gate.sh), recreated with the rest, proven by
    # the full run, then the whole group re-joins it.
    # gluetun unchanged -> the local checks before the group's targets.
    # --restore: restore stopped gluetun and put its config back itself, so a
    # restored gluetun is a changed one whatever compose would recreate.
    local gchg=0 vgrp rest=() mine=() t gip vrc=0 restored=0 targets
    APPLY_VERB=update
    if [[ "${1:-}" == --restore ]]; then restored=1; APPLY_VERB=restore; shift; fi
    edge_pages_state "$APPLY_VERB"   # an app down meanwhile says why (services/traefik/pages.sh); cleared when the run ends, or by up
    targets=("$@"); UPDATE_GUARDED=0
    shutdown_hold "mediastack $APPLY_VERB (recreating containers)"   # released below; a die ends the run, and the lock with it
    vgrp=" $(vpn_group | paste -sd' ') "
    for t in "${targets[@]}"; do
        if [[ "$t" == gluetun ]] && { (( restored )) || gluetun_recreates; }; then gchg=1; fi
        if [[ "$vgrp" == *" $t "* ]]; then mine+=("$t"); else rest+=("$t"); fi
    done
    if (( gchg )); then
        info "gluetun changed — recreated first and proven by the full leak-test, then its VPN group"
        gluetun_recreate_prepare || die "$APPLY_VERB: could not stop gluetun and its VPN'd services for its recreate — nothing was applied"
    fi
    if (( ${#rest[@]} )); then apply_up --remove-orphans "${rest[@]}"; fi
    if (( gchg )); then
        wait_verdict --recover gluetun \
            || die "gluetun ${VERDICT_WHY[gluetun]} after its $APPLY_VERB — the VPN'd services stay off. $( (( restored )) && echo "Inspect: ./mediastack.sh logs gluetun" || echo "Roll back: ./mediastack.sh rollback gluetun")"
        read -ra mine <<<"$vgrp"   # every member: all of them sit in the old namespace
    fi
    if (( ${#mine[@]} )); then
        vpn_start_group "${mine[@]}" || vrc=$?
        case $vrc in
            0) UPDATE_GUARDED=1 ;;
            3) if (( restored )); then die "restore: the leak gate stopped the VPN group (FAIL above; ops was told) — the VPN'd services stay off. Fix what the FAIL names, then: ./mediastack.sh up"; fi
               die "update: the leak gate stopped the VPN group (FAIL above; ops was told) — the VPN'd services stay off. Roll back what changed (./mediastack.sh rollback gluetun), then: ./mediastack.sh up" ;;
            *) die "$APPLY_VERB: the VPN'd services did not start — see above" ;;
        esac
    fi
    UPDATE_GCHG=$gchg
    shutdown_release
}

# An app's own word on a pulled image, before it is applied: <svc>_update_ready
# (in its folder) — rc 1 holds it, its reason on stdout. A held app keeps what it
# runs: its tag points back at that image (the new one is pruned), so no later
# up applies it either; the next update pulls and asks again.
UPDATE_HELD=()   # "svc: why" held this run
update_holds() { # (targets changed) — the held ones leave targets, with their shard
    local s why img keep=() held=() m
    for s in "${targets[@]}"; do
        declare -F "${s//-/_}_update_ready" >/dev/null || continue
        why=$("${s//-/_}_update_ready") && continue
        # a version asked for by name (--to) is not quietly kept from you: refused, said
        [[ -z "$to_tag" ]] || die "update: $s $to_tag is refused — $why. Nothing applied; the hold at $to_tag stays until: ./mediastack.sh unhold $s"
        if [[ "$(svc_image "$s")" == *@* ]]; then
            # pinned by digest in the code: no tag can point back (Docker refuses a
            # tag with a digest, and compose follows the digest) — held by a pin of
            # its own to the image it runs, until its owner releases it
            [[ -n "${before_d[$s]:-}" ]] \
                || die "update: $s is held ($why), but the image it runs could not be named — nothing applied. Inspect: sudo docker images"
            pin_service "$s" "${before_d[$s]}"
            warn "$s: held at ${before[$s]:-what it runs} — $why. Held at the image it runs: ./mediastack.sh unhold $s once the stack's next version names one that is ready."
        else
            img=$(sudo docker inspect -f '{{.Image}}' "$(svc_cname "$s")" 2>/dev/null) \
                && sudo docker tag "$img" "$(svc_image "$s")" \
                || die "update: $s is held ($why), but its tag could not be pointed back at the image it runs — nothing applied. Inspect: sudo docker images"
            warn "$s: held at ${before[$s]:-what it runs} — $why. The next update asks again."
        fi
        UPDATE_HELD+=("$s: $why"); changed+=("$s: held at ${before[$s]:-what it runs} — $why")
        held+=("$s"); for m in $(svc_members "$s"); do held+=("$m"); done
    done
    (( ${#held[@]} )) || return 0
    for s in "${targets[@]}"; do [[ " ${held[*]} " == *" $s "* ]] || keep+=("$s"); done
    targets=("${keep[@]}")
    notify ops "Update held" "$(printf -- '- %s\n' "${UPDATE_HELD[@]}")"$'\n'"Each keeps what it runs; the next update checks again." warning
}

# An app's own step after the health gate: <svc>_update_after (in its folder),
# on a full update or its own — it adds to changed and bad (Jellyfin: its plugins)
update_after_hooks() { # (one changed bad)
    local s
    for s in $(svc_enabled_managed); do
        declare -F "${s//-/_}_update_after" >/dev/null || continue
        "${s//-/_}_update_after"
    done
}

update_probes_failed() { # -> each enabled app whose own check after an update failed, one per line: <svc>_update_probe, in its folder
    local s
    for s in $(svc_enabled_managed); do
        declare -F "${s//-/_}_update_probe" >/dev/null || continue
        "${s//-/_}_update_probe" >&2 || echo "$s(its after-update check)"
    done
}

# ---- update's steps: cmd_update (below) runs them in order. Each reads and
# sets cmd_update's own locals (bash's dynamic scope), named at each one ----
update_args() { # update_args ARG... -> one to_tag dry now auto (--now: main takes it, for every verb)
    now=$INTERRUPT_NOW
    while [[ $# -gt 0 ]]; do case "$1" in
        --dry-run) dry=1; shift ;;
        --auto) auto=1; shift ;;
        --to) [[ -n "${2:-}" ]] || die "--to needs a tag (usage: update <svc> --to <tag>)"
              # an image tag, as Docker defines one: it lands in the pins file and a compose image: line
              [[ "$2" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || die "--to '$2' is not an image tag (letters, digits, _ . - ; 128 max)"
              to_tag="$2"; shift 2 ;;
        -*) die "unknown option '$1' (usage: update [svc] [--dry-run] [--now] [--auto] [--to TAG])" ;;
        *) [[ -z "$one" ]] || die "update takes one service (got '$one' and '$1')"; one="$1"; shift ;;
    esac; done
    [[ -n "$to_tag" && -z "$one" ]] && die "--to requires a service: update <svc> --to <tag>"
    [[ -z "$one" ]] || svc_exists "$one" || die "No service '$one'."
}

update_targets() { # (one to_tag) -> targets: toggles and pins honoured, a shard as one; rc 1 when there is nothing to update
    local s
    [[ -n "$one" ]] && ! svc_enabled "$one" && die "'$one' is not enabled — enable it first or skip it."
    targets=()
    for s in $(svc_enabled_managed); do
        [[ -n "$one" && "$s" != "$one" ]] && continue
        # a service is updated unless its <SVC>_UPDATE says false
        [[ -z "$one" ]] && { [[ "$(env_get "$(uvar "$s")_UPDATE")" != false ]] || continue; }
        [[ -s "$PINS_FILE" ]] && grep -q "^  $s:" "$PINS_FILE" && [[ -z "$to_tag" ]] \
            && { info "$s is held — skipping (./mediastack.sh unhold $s to resume its updates)."; continue; }
        targets+=("$s")
    done
    (( ${#targets[@]} )) || { ok "Nothing to update."; return 1; }
    # a shard updates as one: server and worker on the same version, its
    # database pulled with it (pins and health are checked per container)
    mapfile -t targets < <(svc_shard "${targets[@]}")
}

svc_runs_shipped() { # svc_runs_shipped SVC — rc 0 when its container runs the build the stack names (its @sha256 digest); needs c_inspect_all
    local want img d
    want=$(svc_image "$1"); [[ "$want" == *@sha256:* ]] || return 1
    want=${want##*@}
    img=$(c_get "$(svc_cname "$1")" '.Image'); [[ -n "$img" ]] || return 1
    image_store_init
    # the containerd store: the container's image IS the index the stack names (svc_digest, above)
    if [[ "$IMAGE_STORE" == containerd ]]; then [[ "$img" == "$want" ]]; return; fi
    # the classic store: an image ID, whose repo digests name the index it was pulled by
    d=$(sudo docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$img" 2>/dev/null) || return 1
    [[ $'\n'"$d"$'\n' == *"@$want"$'\n'* ]]
}

update_dry_report() { # (targets to_tag) — what each would pull; one running what the stack ships already, counted, not listed
    local s cur same=0 n=0
    hr "update --dry-run"
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    c_inspect_all
    for s in "${targets[@]}"; do
        # every line said "would pull", the digest the one it ran (the checklist on the test box, Dec 2026)
        if [[ -z "$to_tag" ]] && svc_runs_shipped "$s"; then same=$((same + 1)); continue; fi
        n=$((n + 1))
        cur=$(svc_version "$s" "$(svc_cname "$s")")
        echo "$s: would pull $( [[ -n "$to_tag" ]] && echo "$(svc_image "$s" | cut -d: -f1):$to_tag" || svc_image "$s" ) (now ${cur:-a build with no version label})"
    done
    if (( n == 0 )); then ok "nothing to pull: every service runs the build the stack ships ($same)"
    elif (( same )); then info "the other $same run the build the stack ships already"; fi
}

update_gate() { # (one targets) — who is using what this run stops: a timer's run waits for them, yours asks (lib/interrupt.sh)
    # a full update, or gluetun's, takes the whole stack's restore point: it stops everything
    if [[ -z "$one" || "$one" == gluetun ]]; then interrupt_gate "the update" everyone
    else interrupt_gate "the update of $one" "${targets[@]}"; fi
}

update_household_start() { # (one) -> ntitle ndone notify_users; the household warned before a restart it would notice
    # Only when this run bounces a user-facing service (notifies_users: the
    # mediastack.user_facing label, with a per-install notify route
    # override). Full update / gluetun bounce the whole stack; a targeted update
    # bounces only $one. Wording matches the scope. The NOTIFY_GRACE pause
    # follows only when someone was using it (interrupt_notice).
    local nstart scope=everyone u
    if [[ -z "$one" || "$one" == gluetun ]]; then
        ntitle="Mediastack maintenance"
        nstart="Scheduled maintenance is starting — services will restart briefly and anything you're watching or listening to will drop for a moment."
        ndone="Everything's back up. It can take a few minutes to fully warm up, so if something isn't loading yet, give it a moment."
    else
        scope=$one
        ntitle="${one^} maintenance"
        nstart="${one^} is restarting briefly for maintenance — back in a moment."
        ndone="${one^} is back up. It can take a few minutes to fully warm up, so if something isn't loading yet, give it a moment."
    fi
    for u in $(interrupt_expand "$scope"); do notifies_users "$u" && { notify_users=1; break; }; done
    (( notify_users )) || return 0
    interrupt_notice "$ntitle" "$nstart" "$scope"
}

update_pull_apply() { # (one to_tag targets) -> before before_d; a --to pinned, pulled, applied, the VPN group re-joined
    local s
    if [[ -n "$to_tag" ]]; then
        pin_shard_to "$one" "$to_tag"
        RENDERED_JSON=""
    fi
    # authentik takes its releases in order and never goes back: check the
    # step to what this run would start (a --to pin included) before pulling
    if printf '%s\n' "${targets[@]}" | grep -x authentik >/dev/null; then
        # shellcheck disable=SC2034  # render's cache (mediastack.sh): the check renders this run's pins
        RENDERED_JSON=""; authentik_release_check
    fi
    hr "Pulling images"
    info "pulling from registries — the slowest step on a full update; a minute or two is normal"
    image_store_init   # here, not in svc_digest's $( ): once for every target
    for s in "${targets[@]}"; do before[$s]=$(svc_version "$s" "$(svc_cname "$s")"); before_d[$s]=$(svc_digest "$s"); done
    # retried as up's are: one throttled pull ("retry-after", lscr.io) ended a whole update unhandled (g20's soak, 24 Dec 2026)
    pull_retry "${targets[@]}" || die "update: pulling the images failed $PULL_TRIES times — the registry's message is above. Nothing was changed; the next run tries again."
    # a new gluetun that no longer knows the provider is refused before anything
    # is recreated: the running tunnel stays as it is (services/gluetun/provider.sh)
    if [[ " ${targets[*]} " == *" gluetun "* ]]; then vpn_provider_ready update; fi
    update_holds   # a new image an app says will not run its own parts (Jellyfin's plugins) is not applied
    (( ${#targets[@]} )) || { ok "Nothing applied — every update is held (above)."; return 0; }
    hr "Applying"
    # recreating gluetun builds a new namespace and compose does not recreate
    # its borrowers whose own config is unchanged: update_apply re-joins the
    # whole group after the gate (vpn_start_group's guard). vpn_reattach_guard
    # below stays the catch-all for drift from any other path.
    update_apply "${targets[@]}"
    sudo docker image prune -f >/dev/null
    # the catch-all for drift from any other path — once: a gated start just verified it
    (( UPDATE_GUARDED )) || vpn_reattach_guard
}

update_health() { # (targets before before_d) -> changed bad: each target's verdict, what changed, a new gluetun's kill-switch, each app's own check
    local s b line pr krc
    hr "Health gate"
    # Docker's verdict per updated service (wait_verdict: live re-inspect,
    # unhealthy / exited / boot-loop fail at once, capped by START_WAIT)
    wait_verdict "${targets[@]}" || for b in $VERDICT_BAD; do
        fail "$b ${VERDICT_WHY[$b]}"; bad+=("$b")
    done
    for s in "${targets[@]}"; do
        line=$(update_change "$s" "${before[$s]}" "${before_d[$s]}" "$(svc_version "$s" "$(svc_cname "$s")")" "$(svc_digest "$s")")
        [[ -z "$line" ]] || changed+=("$line")
    done
    # a new gluetun image: its kill-switch proven on the update night itself
    # (disruptive: the tunnel dropped, then gluetun stopped) — a FAIL stops the group
    if (( UPDATE_GCHG )) && [[ "${before_d[gluetun]}" != "$(svc_digest gluetun)" ]]; then
        hr "Update: gluetun's new image — proving its kill-switch"
        krc=0
        leak_test_run 1 0 || krc=$?
        leak_verdict "$krc"
        (( krc != 1 )) || bad+=("gluetun(kill-switch)")
    fi
    prowlarr_indexers_retest
    for pr in $(update_probes_failed); do bad+=("$pr"); done
}

update_failed() { # (changed bad) — ops told what to do, then the run fails
    local advice
    fail "Unhealthy after update: ${bad[*]}"
    if (( ${#changed[@]} )); then
        advice="Roll back: \`./mediastack.sh rollback <service>\`"
        echo "  Roll back any of them with: ./mediastack.sh rollback <service>"
    else
        # nothing was updated: a service did not come back from the restart the
        # restore point needs — a rollback would find nothing to go back to
        advice="No version changed — it did not come back from the restart. Look: \`./mediastack.sh logs <service> --no-follow\`"
        echo "  No version changed — it did not come back from the restart. Look: ./mediastack.sh logs <service> --no-follow"
    fi
    notify ops "Update failed" "Unhealthy after update: **${bad[*]}**"$'\n'"$advice" failure
    exit 1
}

cmd_update() {
    load_env; require_mounts
    render   # once, here: the target discovery below calls helpers in $( ) subshells, each of which would render again
    local one="" to_tag="" dry=0 now=0 auto=0
    local targets=() changed=() bad=() ntitle="" ndone="" notify_users=0
    local -A before=() before_d=()
    update_args "$@"

    # one update or backup at a time: a timer's run waits, yours refuses
    if (( ! dry )); then
        if (( auto )); then
            maint_lock "the scheduled update" "$MAINT_WAIT" || {
                notify ops "Scheduled update skipped" "Another update or backup held the stack for $((MAINT_WAIT / 3600)) hours." failure
                die "Another update or backup held the stack for $((MAINT_WAIT / 3600)) hours — this scheduled update is skipped."
            }
        else
            maint_lock update 0
        fi
    fi
    # the script is never pulled here, only asked about: ops hears of an upgrade
    # first, whatever the images do next (a refused or deferred run included)
    if (( auto && ! dry )); then script_behind_tell_ops; fi
    # a proven leak holds the VPN group: nothing is updated until up re-proves gluetun
    if (( ! dry )); then leak_gate_refuse "update"; fi
    update_targets || return 0
    if (( dry )); then update_dry_report; return 0; fi
    if ! update_gate; then
        scheduled_run || info "update: nothing was stopped — run it again once they have finished, or go ahead anyway: ./mediastack.sh update${one:+ $one} --now"
        return 0
    fi
    update_household_start

    # Targeted single-service update (not gluetun) → scoped pre-update point:
    # only that service stops, the rest of the stack stays up. Full updates and
    # gluetun keep the full stop-the-world restore point (gluetun cascades its
    # borrower recreate, so it can't be a single-service snapshot).
    if [[ -n "$one" && "$one" != gluetun ]]; then
        hr "Update: pre-update restore point (scoped to $one)"
        preupdate_backup "$one"
    else
        hr "Update: restore point first"
        backup_take update ""
    fi
    # the host's own updates (SYSTEM_UPDATES), inside this downtime and before
    # the pulls: a Docker engine upgrade restarts the daemon, and the recreate,
    # leak gate and rewire below follow it (lib/system.sh)
    if [[ -z "$one" ]]; then system_update_step; fi

    update_pull_apply
    update_health
    update_after_hooks   # an app's own step (Jellyfin: every plugin's newer build, one restart through the gate)
    edge_pages_state ""   # applied: an app still down is down for another reason

    echo; hr "Update summary"
    (( ${#changed[@]} )) && printf '  %s\n' "${changed[@]}" || echo "  no version changes"
    (( ${#bad[@]} == 0 )) || update_failed
    ok "All updated services healthy."
    printf '%s\n' "${targets[@]}" | grep -x authentik >/dev/null && authentik_release_record
    # the household hears now (its services are back); ops hears at the end,
    # once verify and trash-sync have run too — "updated" means the run is done
    (( notify_users )) && notify_interruption "$ntitle complete" "$ndone" success

    # a new version can reset what wire set (Jellyfin 12 put its transcode
    # path back to the default): after a version change on a wired
    # deployment, verify the wiring and report drift — the apps are healthy,
    # so this warns and names the fix rather than failing the update, and it
    # never applies anything unattended. A child process: wire exits on its own.
    UPDATE_WIRING="" UPDATE_SYNC=""
    if (( ${#changed[@]} )) && [[ -f "$WIRED_FILE" ]]; then
        hr "Wiring after the update"
        update_verify_wiring
    fi

    update_trash_sync

    # ops still hears what changed when trash-sync failed; the run fails after it
    if (( ${#changed[@]} )); then update_summary "${changed[@]}"; fi
    held_warn   # --to, or an app not ready for its new version: what is now held, and how to release it
    # the last step: a reboot the host asked for, when SYSTEM_REBOOT=on (lib/system.sh)
    if [[ -z "$one" ]]; then system_reboot_last; fi
    [[ "$UPDATE_SYNC" != FAILED ]] || exit 1
}

update_trash_sync() { # the update pipeline's TRaSH step -> UPDATE_SYNC: done | FAILED | never set up | "" (nothing to manage)
    # nightly TRaSH sync rides the update pipeline: same schedule the
    # operator already chose, guides drift-window stays at one cycle.
    if grep -q "^TRASH_PROFILE_" .env 2>/dev/null; then
        recyclarr_pin_notice
        echo
        if cmd_trash_sync; then UPDATE_SYNC="done"
        else
            fail "update pipeline: trash-sync step failed (updates themselves succeeded — see FAIL lines above)"
            notify ops "TRaSH sync failed" "Nightly TRaSH sync failed — updates themselves succeeded."$'\n'"Inspect: \`./mediastack.sh trash-sync\`" failure
            UPDATE_SYNC=FAILED
        fi
    elif [[ -n "$(trash_instances)" ]]; then   # arrs it could manage, never set up: said, not skipped silently
        info "trash-sync: never set up on this stack — skipped (once, at a terminal: ./mediastack.sh trash-sync)"
        UPDATE_SYNC="never set up — skipped (once, at a terminal: \`./mediastack.sh trash-sync\`)"
    fi
}

update_summary() { # update_summary CHANGED... — ops' one "updated" message, last: what changed, how verify and trash-sync went
    # (drift, a failed verify or a failed sync also sent their own message, with the fix)
    local summary; summary=$(printf '`%s`\n' "$@")
    if [[ -n "$UPDATE_WIRING" ]]; then summary+=$'\n'"Wiring: $UPDATE_WIRING"; fi
    if [[ -n "$UPDATE_SYNC" ]]; then summary+=$'\n'"TRaSH sync: $UPDATE_SYNC"; fi
    notify ops "Update done" "$summary" success
}

update_verify_wiring() { # wire --verify after a version change: drift warns, a verify that cannot run fails loud; the update goes on
    local vout vrc=0 drift
    # its own process (wire exits on its own), inside this update's hold: wire refuses anyone else's
    vout=$(MAINT_LOCKED=1 "$SCRIPT_DIR/mediastack.sh" wire --verify 2>&1) || vrc=$?
    if (( vrc == 0 )); then
        ok "wire --verify: the new versions kept their settings"
        UPDATE_WIRING="kept every setting"
        return 0
    fi
    drift=$(grep -E 'would:|FAIL' <<<"$vout" | sed -n 1,12p || true)   # none: wire stopped before comparing anything
    if [[ -z "$drift" ]]; then
        fail "wire --verify could not run after the update (exit $vrc): $(oneline "$(tail -3 <<<"$vout")")"
        echo "  The update itself succeeded. Check: ./mediastack.sh wire --verify"
        UPDATE_WIRING="not verified (see the message before this one)"
        notify ops "Update: wiring not verified" "wire --verify could not run after the update (exit $vrc): \`$(oneline "$(tail -3 <<<"$vout")")\`"$'\n'"Check: \`./mediastack.sh wire --verify\`" failure
        return 0
    fi
    warn "wire --verify found drift after the update — a new version changed settings wire owns:"
    printf '%s\n' "$drift" | sed 's/^/    /'
    echo "  Apply: ./mediastack.sh wire     (see it all first: ./mediastack.sh wire --verify)"
    UPDATE_WIRING="a new version changed settings (see the message before this one)"
    notify ops "Update changed settings" "A new version reset settings wire owns:"$'\n'"$(printf '`%s`\n' "$drift")"$'\n'"Apply: \`./mediastack.sh wire\`" warning
}

# The stack's scheduled jobs: UNIT|DESCRIPTION|VERB|SCHEDULE_VAR|LABEL. apply-timer
# writes them; upgrade rewrites the ones installed when this version writes them
# differently, and doctor says when one is out of date — a unit keeps the command
# of the version that wrote it (the manifest's ran a person's 2-minute wait, and a
# busy night became a failure: found by the matrix, 17 Dec 2026).
STACK_TIMERS=(
    "mediastack-update|Mediastack update pipeline|update --auto|UPDATE_SCHEDULE|Automatic updates"
    "mediastack-backup|Mediastack scheduled backup|backup --auto|BACKUP_SCHEDULE|Automatic backups"
    "mediastack-manifest|Mediastack media manifest|manifest --scheduled|MANIFEST_SCHEDULE|Media manifest"
    "mediastack-checksums|Mediastack media checksums|manifest checksums|CHECKSUM_SCHEDULE|Media checksums"
    "mediastack-doctor|Mediastack scheduled doctor|doctor --scheduled|DOCTOR_SCHEDULE|Scheduled doctor"
)

cmd_apply_timer() {
    load_env
    local t unit desc verb var label
    for t in "${STACK_TIMERS[@]}"; do
        IFS='|' read -r unit desc verb var label <<<"$t"
        apply_timer "$unit" "$desc" "$verb" "$var" "$label"
    done
    smart_apply   # smartmontools too, when SMART_DISKS is not off (lib/smart.sh)
    report_apply  # the report and its heartbeat, with REPORT_URL (lib/report.sh)
}

timer_sched() { # timer_sched SCHEDULE_VAR -> the OnCalendar its timer holds (.env's TZ added); rc 1 off, 2 names a zone, 3 not a calendar
    local sched tz
    sched=$(env_get "$1"); [[ -n "$sched" ]] || return 1
    [[ -f "/usr/share/zoneinfo/${sched##* }" ]] && return 2
    tz=$(env_get TZ); [[ -z "$tz" ]] || sched="$sched $tz"
    systemd-analyze calendar "$sched" >/dev/null 2>&1 || return 3
    echo "$sched"
}

timer_stale() { # timer_stale UNIT DESCRIPTION VERB ONCALENDAR -> rc 0 when the installed unit is not what this version writes
    ! cmp -s <(timer_service_render "$2" "$3") "$SYSTEMD_DIR/$1.service" \
        || ! cmp -s <(timer_timer_render "$2" "$4") "$SYSTEMD_DIR/$1.timer"
}

timers_refresh() { # upgrade: each stack timer installed, rewritten when this version writes it differently
    local t unit desc verb var label sched
    for t in "${STACK_TIMERS[@]}"; do
        IFS='|' read -r unit desc verb var label <<<"$t"
        [[ -f "$SYSTEMD_DIR/$unit.service" ]] || continue   # never installed: apply-timer's to do (doctor says so)
        sched=$(timer_sched "$var") || continue               # off, or not a calendar: apply-timer says which
        timer_stale "$unit" "$desc" "$verb" "$sched" || continue
        timer_write "$unit" "$desc" "$verb" "$sched"
        ok "$label timer rewritten: this version runs it differently."
    done
}

# apply_timer UNIT DESCRIPTION VERB SCHEDULE_VAR LABEL — install/refresh one
# oneshot service + timer from an OnCalendar value in .env; empty disables it.
# The time is in .env's TZ, not the host's: systemd reads a zone named in the
# expression (found live, 8 Oct 2026 — a host on one zone ran another zone's
# household's 04:00 update at 21:30 its time)
apply_timer() {
    local unit="$1" desc="$2" verb="$3" var="$4" label="$5" sched rc=0
    sched=$(timer_sched "$var") || rc=$?
    case $rc in
        1) sudo systemctl disable --now "$unit.timer" 2>/dev/null || true
           ok "$label disabled ($var is empty)."
           return ;;
        2) die "$var '$(env_get "$var")' names a time zone — schedules follow TZ in .env ($(env_get TZ)); remove it from $var." ;;
        3) die "$var '$(env_get "$var")' is invalid (not a systemd OnCalendar expression)." ;;
    esac
    timer_write "$unit" "$desc" "$verb" "$sched"
    ok "$label timer installed: $sched (next: $(systemctl show "$unit.timer" -p NextElapseUSecRealtime --value 2>/dev/null || echo '?'))"
}

# ---- a scheduled or boot run that dies tells ops ----
# Three nightly updates once died with nobody told. Every mediastack service
# unit carries FAILURE_HOOK: when it fails — however it ended, the ERR trap's
# line included — systemd starts mediastack-failure@<unit>, which runs
# `unit-failed <unit>`: the unit, its result and exit status, and the last
# lines of that run, to ops. One message per unit per FAILURE_COOLDOWN (the
# panel's refresh runs every 5 minutes).
FAILURE_UNIT=mediastack-failure@.service
FAILURE_HOOK='OnFailure=mediastack-failure@%n.service'
FAILURE_COOLDOWN=21600
failure_unit_render() {
    cat <<EOF
[Unit]
Description=Mediastack: tell ops that %i failed
[Service]
Type=oneshot
WorkingDirectory=$SCRIPT_DIR
ExecStart=$SCRIPT_DIR/mediastack.sh unit-failed %i
EOF
}
failure_unit_ensure() { failure_unit_render | sudo tee "$SYSTEMD_DIR/$FAILURE_UNIT" >/dev/null; }   # the caller daemon-reloads

cmd_unit_failed() { # unit-failed UNIT — the OnFailure hook's verb: tell ops, once per unit per cooldown
    local unit="${1:-}" key now last res code inv lines pid rec from inspect
    [[ "$unit" =~ ^mediastack-[a-z0-9-]+\.service$ ]] || die "usage: unit-failed mediastack-<name>.service (systemd's OnFailure hook runs it)"
    load_env
    key="unit-failed-${unit%.service}"; now=$(date +%s); last=$(state_get "$key")
    if [[ -n "$last" ]] && (( now - last < FAILURE_COOLDOWN )); then
        info "$unit failed again — ops was told $(( (now - last) / 60 )) min ago (once per unit per $(( FAILURE_COOLDOWN / 3600 )) hours)"
        return 0
    fi
    res=$(systemctl show -p Result --value "$unit" 2>/dev/null || true)
    code=$(systemctl show -p ExecMainStatus --value "$unit" 2>/dev/null || true)
    # the run's own record (lib/runs.sh) — its words, timestamped; without one
    # (it died before recording began) the journal, less sudo's audit lines,
    # which carry home paths and no news (found live 12 Nov 2026)
    pid=$(systemctl show -p ExecMainPID --value "$unit" 2>/dev/null || true)
    rec=$(run_record_of_pid "$pid")
    if [[ -n "$rec" ]]; then
        lines=$(run_record_tail "$rec" 12)
        from="its record"; inspect="local/runs/${rec##*/} (the whole run)"
    else
        inv=$(systemctl show -p InvocationID --value "$unit" 2>/dev/null || true)
        if [[ -n "$inv" ]]; then lines=$(journalctl "_SYSTEMD_INVOCATION_ID=$inv" -o cat --no-pager -n 40 2>/dev/null || true)
        else lines=$(journalctl -u "$unit" -o cat --no-pager -n 40 2>/dev/null || true); fi
        lines=$(grep -vE 'pam_unix\(sudo:session\)|^[[:space:]]*[a-z_][a-z0-9_-]* : .*COMMAND=' <<<"$lines" | tail -n 12 || true)
        from="the journal (no run record)"; inspect="journalctl -u $unit -n 50"
    fi
    lines=$(cut -c1-200 <<<"$lines")
    notify ops "$unit failed" "$(printf 'Result: %s, exit status %s, on %s. Its last lines, from %s:\n```\n%s\n```\nInspect: %s' \
        "${res:-unknown}" "${code:-?}" "$(hostname)" "$from" "${lines:-(none)}" "$inspect")" failure
    state_set "$key" "$now"
}

timer_service_render() { # timer_service_render DESCRIPTION VERB — one oneshot service, with the failure hook
    cat <<EOF
[Unit]
Description=$1
$FAILURE_HOOK
[Service]
Type=oneshot
WorkingDirectory=$SCRIPT_DIR
ExecStart=$SCRIPT_DIR/mediastack.sh $2
EOF
}
timer_timer_render() { # timer_timer_render DESCRIPTION ONCALENDAR [RANDOM-DELAY-SECONDS]
    echo "[Unit]"
    echo "Description=$1 (scheduled)"
    echo "[Timer]"
    echo "OnCalendar=$2"
    [[ -z "${3:-}" ]] || echo "RandomizedDelaySec=$3"   # a new random delay each time it elapses
    echo "Persistent=true"
    echo "[Install]"
    echo "WantedBy=timers.target"
}

timer_write() { # timer_write UNIT DESCRIPTION VERB ONCALENDAR — write, enable and start one oneshot service + timer
    local unit="$1" desc="$2" verb="$3" sched="$4"
    [[ "$unit" == mediastack-* ]] || die "timer_write: unit '$unit' must be named mediastack-* (the host-footprint registry owns that prefix)"
    failure_unit_ensure
    timer_service_render "$desc" "$verb" | sudo tee "$SYSTEMD_DIR/$unit.service" >/dev/null
    timer_timer_render "$desc" "$sched"   | sudo tee "$SYSTEMD_DIR/$unit.timer" >/dev/null
    sudo systemctl daemon-reload
    # quiet: its "Created symlink …" is no news; a failure is, with systemd's own words
    local out; out=$(sudo systemctl enable --now "$unit.timer" 2>&1) || die "could not enable $unit.timer: $(oneline "$out") — check: systemctl status $unit.timer"
}
