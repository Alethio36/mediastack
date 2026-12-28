#!/usr/bin/env bash
# lib/interrupt.sh — interruptions wait for people (step 12a.4): who is using
# what, and one gate every restart, recreate or stop goes through.
#
# The signal. Jellyfin says exactly who is playing (its sessions API). Every
# other app is seen through Traefik: an app names the paths that mean someone
# is consuming, not just connected (mediastack.activity: Navidrome's streams,
# Audiobookshelf's playback sync, Kavita's pages), each becomes a router of its
# own (activity-<svc>, edge_routes_json), and Traefik counts its requests.
# "In use" = its count rose within ACTIVITY_WINDOW: recently used, not "playing
# now" — a paused audiobook stops counting. Only counters: no access log, no
# record of who played what. The counters are on Traefik's own loopback
# (ACTIVITY_PORT), read through docker exec — never published, no app can ask.
# Sampled every 5 minutes (mediastack-activity.timer) and by every gate.
#
# Limits: it sees only what passes through Traefik — without a domain, with
# NPM, or through an app's own LAN port, only Jellyfin is asked.
#
# The gate: interrupt_gate WHAT SVC... — what those services' restart stops
# (interrupt_expand) checked against who is using it, then:
#   a timer's run    waits (UPDATE_DEFER_*), then proceeds or skips
#   --now            goes ahead, saying who it interrupts
#   at a terminal    names who is using what and asks
#   anything else    not now (the panel, a script): says who, and how to force it
# Who was agreed to stays agreed for the rest of the run, its children
# included (INTERRUPT_AGREED, exported): one question per run, not one per step.
# scripts/test-interrupt.sh holds every raw restart, recreate and stop to a
# function that calls the gate, or to a line saying why it need not
# (gate-ok: <why>).

ACTIVITY_WINDOW=600        # seconds: a count that rose this recently means someone is using it
ACTIVITY_NEVER_DAYS=7      # doctor: an activity route that has counted nothing this long after it appeared names a wrong path
ACTIVITY_PORT=8082         # Traefik's metrics entrypoint, bound to its own loopback (traefik_gen)
ACTIVITY_TIMER=mediastack-activity

# ---- the signal --------------------------------------------------------------
activity_routers() { # the activity routers in the generated routes, one per line
    local f; f=$(edge_routes_file)
    [[ -f "$f" ]] || return 0
    grep -v '^#' "$f" | jq -r '.http.routers // {} | keys[] | select(startswith("activity-"))'
}
activity_router_svc() { local r=${1#activity-}; echo "${r%-api}"; }   # activity-navidrome-api -> navidrome

activity_read() { # -> "ROUTER COUNT" per activity router Traefik has counted (answers below 400); rc 1 with the reason; rc 2: Traefik is not running
    local out c
    svc_enabled traefik || { echo "Traefik is not enabled"; return 1; }
    c=$(svc_cname traefik)
    # asked of Docker now, not the inspect cache: a run that is starting or recreating the stack changes it under us
    [[ "$(sudo docker inspect --type container -f '{{.State.Running}}' "$c" 2>/dev/null)" == true ]] || { echo "Traefik is not running"; return 2; }
    out=$(sudo docker exec "$c" wget -qO- "http://127.0.0.1:$ACTIVITY_PORT/metrics" 2>&1) \
        || { echo "Traefik's counters are unreadable: $(oneline "$out")"; return 1; }   # addr-ok: Traefik's own loopback, asked from inside its container
    awk '/^[a-z]+_router_requests_total\{/ {
            if (!match($0, /router="activity-[^"@]*/)) next
            r = substr($0, RSTART + 8, RLENGTH - 8)
            c = 0; if (match($0, /code="[0-9]+"/)) c = substr($0, RSTART + 6, 3) + 0
            if (c >= 400) next   # refused or failed: nobody consumed anything
            n[r] += $NF }
         END { for (r in n) printf "%s %d\n", r, n[r] }' <<<"$out"
}

activity_sample() { # read the counters into local/state (activity-<router>: COUNT CHANGED FIRST-SEEN); rc 1 with the reason; rc 2: Traefik is not running
    local routers counts r now cur pc pchg pfirst chg rc=0
    routers=$(activity_routers); [[ -n "$routers" ]] || return 0
    counts=$(activity_read) || rc=$?
    (( rc == 0 )) || { echo "$counts"; return "$rc"; }
    now=$(date +%s)
    for r in $routers; do
        cur=$(awk -v r="$r" '$1 == r { print $2 }' <<<"$counts"); cur=${cur:-0}
        read -r pc pchg pfirst <<<"$(state_get "activity-$r")"
        if [[ -z "$pc" ]]; then state_set "activity-$r" "$cur 0 $now"; continue; fi
        chg=$pchg
        # rose, or Traefik restarted (counts start again at 0) and counted since
        if (( cur > pc || (cur < pc && cur > 0) )); then chg=$now; fi
        [[ "$cur $chg" == "$pc $pchg" ]] || state_set "activity-$r" "$cur $chg $pfirst"
    done
}

activity_recent() { # activity_recent SVC -> seconds since its last counted use, when within ACTIVITY_WINDOW (rc 1 otherwise)
    local r chg now best=""
    now=$(date +%s)
    for r in $(activity_routers); do
        [[ "$(activity_router_svc "$r")" == "$1" ]] || continue
        read -r _ chg _ <<<"$(state_get "activity-$r")"
        [[ -n "$chg" ]] && (( chg > 0 && now - chg < ACTIVITY_WINDOW )) || continue
        [[ -n "$best" ]] && (( now - chg >= best )) || best=$(( now - chg ))
    done
    [[ -n "$best" ]] || return 1
    echo "$best"
}

cmd_activity() { # the 5-minute sample (mediastack-activity.timer)
    load_env
    svc_enabled traefik || return 0
    local why; why=$(activity_sample) && return 0
    # a run changing the stack (up, upgrade, an update, a backup) restarts Traefik under it:
    # not a failure, the next sample reads it (found live 15 Dec 2026: an upgrade's
    # recreate alerted ops). Traefik down with nothing changing it still fails, said.
    if maint_held; then info "activity: $why — another run is changing the stack; the next sample reads it"; return 0; fi
    die "activity: $why"
}

activity_timer_ensure() { # with Traefik and an activity route: sampled every 5 minutes; otherwise no timer
    local svc tim changed=0
    if ! svc_enabled traefik || [[ -z "$(activity_routers)" ]]; then
        [[ -e "$SYSTEMD_DIR/$ACTIVITY_TIMER.timer" ]] || return 0
        sudo systemctl disable --now "$ACTIVITY_TIMER.timer" >/dev/null 2>&1 || true
        sudo rm -f "$SYSTEMD_DIR/$ACTIVITY_TIMER.timer" "$SYSTEMD_DIR/$ACTIVITY_TIMER.service"
        sudo systemctl daemon-reload
        return 0
    fi
    svc=$(mktemp); tim=$(mktemp)
    timer_service_render "Mediastack: who is using what (Traefik's counters)" activity > "$svc"
    timer_timer_render "Mediastack: who is using what (Traefik's counters)" "*:0/5" > "$tim"
    sudo cmp -s "$svc" "$SYSTEMD_DIR/$ACTIVITY_TIMER.service" 2>/dev/null || { sudo install -m 644 "$svc" "$SYSTEMD_DIR/$ACTIVITY_TIMER.service"; changed=1; }
    sudo cmp -s "$tim" "$SYSTEMD_DIR/$ACTIVITY_TIMER.timer" 2>/dev/null || { sudo install -m 644 "$tim" "$SYSTEMD_DIR/$ACTIVITY_TIMER.timer"; changed=1; }
    rm -f "$svc" "$tim"
    (( changed )) || return 0
    failure_unit_ensure
    sudo systemctl daemon-reload
    sudo systemctl enable --now "$ACTIVITY_TIMER.timer" >/dev/null 2>&1 \
        || die "could not enable $ACTIVITY_TIMER.timer — check: systemctl status $ACTIVITY_TIMER.timer"
}

activity_doctor() { # doctor: each activity route has counted something since it appeared — a wrong path counts nothing, silently
    svc_enabled traefik || return 0
    local r pc chg first now age why
    [[ -n "$(activity_routers)" ]] || return 0
    why=$(activity_sample) || { warn "who is using what cannot be read — $why (the interruption gate asks Jellyfin only until it can)"; return 0; }
    now=$(date +%s)
    for r in $(activity_routers); do
        read -r pc chg first <<<"$(state_get "activity-$r")"
        age=$(( (now - ${first:-$now}) / 86400 ))
        if (( ${chg:-0} > 0 )); then ok "$r: counts use of $(activity_router_svc "$r") (last $(date -d "@$chg" '+%a %d %b %H:%M'))"
        elif (( age >= ACTIVITY_NEVER_DAYS )); then
            warn "$r has counted nothing in $age days — no one used $(activity_router_svc "$r"), or its mediastack.activity paths are wrong (then the interruption gate never sees anyone in it)"
        else info "$r: nothing counted yet ($age day(s) since it appeared)"; fi
    done
}

# ---- who is using what --------------------------------------------------------
interrupt_expand() { # interrupt_expand SVC...|everyone -> the enabled services whose users those restarts reach, one per line
    local s g out=()
    for s in "$@"; do
        case "$s" in
            # the edge: every app reached through it
            everyone|traefik) for g in $(svc_enabled_managed); do out+=("$g"); done ;;
            # the tunnel: recreating it recreates everything behind it
            gluetun) out+=(gluetun); for g in $(vpn_group); do out+=("$g"); done ;;
            # the portal: every app behind its gate (a member of its shard —
            # the LDAP outpost, the worker — reaches sign-ins, not anyone in an app)
            authentik) out+=(authentik); for g in $(svc_managed_where mediastack.auth gate); do out+=("$g"); done ;;
            *) out+=("$s") ;;
        esac
    done
    (( ${#out[@]} )) || return 0
    for s in $(printf '%s\n' "${out[@]}" | sort -u); do
        if svc_enabled "$s"; then echo "$s"; fi
    done
}

inuse_lines() { # inuse_lines SVC... -> "SVC<TAB>who" for each that someone is using (sampled now)
    local s who t why sampled=0 rc edge_down=0
    for s in "$@"; do
        if [[ "$s" == jellyfin ]]; then
            who=$(jellyfin_playing)
            [[ -z "$who" ]] || printf '%s\t%s\n' "$s" "$who playing in Jellyfin"
            continue
        fi
        [[ -n "$(svc_label "$s" mediastack.activity)" ]] && svc_enabled traefik || continue
        if (( ! sampled )); then
            sampled=1; rc=0
            why=$(activity_sample) || rc=$?
            # Traefik not running (not made yet at an install's first start, or being recreated): nobody reaches
            # an app through it, so there is no one behind it to wait for — no warning (found live 28 Dec 2026)
            if (( rc == 2 )); then edge_down=1
            # said on stderr: what this prints is read as who is using what
            elif (( rc )); then warn "cannot tell who uses the apps behind Traefik — $why (only Jellyfin is asked)" >&2; fi
        fi
        (( ! edge_down )) || continue
        t=$(activity_recent "$s") || continue
        printf '%s\t%s\n' "$s" "someone in ${s^} ($(( t / 60 )) min ago)"
    done
}

# ---- the gate ---------------------------------------------------------------
INTERRUPT_NOW=${INTERRUPT_NOW:-0}         # --now, any verb (main): go ahead whoever is using what
INTERRUPT_AGREED=${INTERRUPT_AGREED:-}    # this run already went ahead over these (space-separated)
INTERRUPT_WAITED=${INTERRUPT_WAITED:-0}   # a timer's run: seconds already waited, across its gates
export INTERRUPT_NOW INTERRUPT_AGREED INTERRUPT_WAITED

interrupt_gate() { # interrupt_gate WHAT SVC...|everyone — 0: go ahead; 1: not now (its caller says what it left undone)
    local rc=0
    _interrupt_gate "$@" || rc=$?
    # a timer's run that went ahead ends the run of skips (UPDATE_DEFER_SKIP_MAX)
    if (( rc == 0 )) && scheduled_run; then state_del "$(interrupt_skip_key "$1")"; fi
    return "$rc"
}
interrupt_skip_key() { local k=${1,,}; echo "skips-${k//[^a-z0-9]/-}"; }   # local/state: the runs of WHAT skipped in a row
_interrupt_gate() {
    local what=$1; shift
    local affected lines new s who retry max
    affected=$(interrupt_expand "$@")
    [[ -n "$affected" ]] || return 0
    # shellcheck disable=SC2086  # a word list
    lines=$(inuse_lines $affected)
    new=$(awk -F'\t' -v a=" $INTERRUPT_AGREED " 'index(a, " " $1 " ") == 0' <<<"$lines" | sed '/^$/d')
    [[ -n "$new" ]] || return 0
    who=$(cut -f2 <<<"$new" | paste -sd';' | sed 's/;/; /g')
    if (( INTERRUPT_NOW )); then
        warn "$what goes ahead now (--now), interrupting: $who"
        interrupt_agree "$new"; return 0
    fi
    if scheduled_run; then
        if [[ "$(env_get UPDATE_DEFER_IF_ACTIVE)" != true ]]; then
            info "$what goes ahead (UPDATE_DEFER_IF_ACTIVE=false), interrupting: $who"
            interrupt_agree "$new"; return 0
        fi
        retry=$(( $(env_get UPDATE_DEFER_RETRY_MIN) * 60 )); max=$(( $(env_get UPDATE_DEFER_MAX_MIN) * 60 ))
        while [[ -n "$new" ]]; do
            if (( INTERRUPT_WAITED >= max )); then
                if [[ "$(env_get UPDATE_DEFER_ACTION)" == skip ]]; then
                    interrupt_skip "$what" "$who" "$max" && return 1
                    interrupt_agree "$new"; return 0
                fi
                warn "$what: still in use after $(( max / 60 )) min ($who) — going ahead (UPDATE_DEFER_ACTION=proceed)"
                interrupt_agree "$new"; return 0
            fi
            info "$what waits: $who — asked again in $(( retry / 60 )) min"
            sleep "$retry"; INTERRUPT_WAITED=$(( INTERRUPT_WAITED + retry ))
            # shellcheck disable=SC2086  # a word list
            new=$(inuse_lines $affected | awk -F'\t' -v a=" $INTERRUPT_AGREED " 'index(a, " " $1 " ") == 0' | sed '/^$/d')
            who=$(cut -f2 <<<"$new" | paste -sd';' | sed 's/;/; /g')
        done
        return 0
    fi
    if interrupt_can_ask; then
        warn "$what would interrupt: $who"
        confirm "Go ahead now?" || return 1
        interrupt_agree "$new"; return 0
    fi
    warn "$what: not now — it would interrupt: $who. Run it again once they have finished, or go ahead anyway on the host: ./mediastack.sh ${CMD:-<command>} … --now"
    return 1
}
# someone at a terminal to answer: stdin alone — the run's record takes stdout off the
# terminal (lib/runs.sh), and a question there was never asked (found live 8 Dec 2026)
# A skipped run is told to ops, every time; and skip means "not tonight", never
# "not ever": past UPDATE_DEFER_SKIP_MAX skips in a row, the next one goes ahead.
interrupt_skip() { # interrupt_skip WHAT WHO WAITED-SECONDS — 0: skipped; 1: too many in a row, go ahead (both said, and told to ops)
    local what=$1 who=$2 mins=$(( $3 / 60 )) key n cap
    key=$(interrupt_skip_key "$what"); n=$(state_get "$key"); n=$(( ${n:-0} + 1 )); cap=$(env_get UPDATE_DEFER_SKIP_MAX)
    if (( n > cap )); then
        warn "$what: still in use after $mins min ($who) — skipped $(( n - 1 )) time(s) in a row already: going ahead (UPDATE_DEFER_SKIP_MAX=$cap)"
        notify ops "${what^} went ahead" "Still in use after $mins min ($who), but skipped $(( n - 1 )) time(s) in a row already — it went ahead (\`UPDATE_DEFER_SKIP_MAX=$cap\`)." warning
        return 1
    fi
    state_set "$key" "$n"
    warn "$what: still in use after $mins min ($who) — SKIPPING this run (UPDATE_DEFER_ACTION=skip; $n of at most $cap in a row)"
    notify ops "${what^} skipped" "Still in use after $mins min: $who. Skipped ($n of at most $cap in a row — the next one past that goes ahead: \`UPDATE_DEFER_SKIP_MAX\`)." warning
    return 0
}

interrupt_can_ask() { [[ -t 0 ]]; }
interrupt_agree() { # interrupt_agree LINES — this run goes ahead over these: not asked about them again
    local s
    for s in $(cut -f1 <<<"$1"); do
        [[ " $INTERRUPT_AGREED " == *" $s "* ]] || INTERRUPT_AGREED+="${INTERRUPT_AGREED:+ }$s"
    done
    export INTERRUPT_AGREED
}

interrupt_notice() { # interrupt_notice TITLE BODY SVC...|everyone — the household told before a restart it would notice; a pause when someone is in it
    local title=$1 body=$2 s fac=0 grace; shift 2
    for s in $(interrupt_expand "$@"); do notifies_users "$s" && { fac=1; break; }; done
    (( fac )) || return 0
    notify_interruption "$title" "$body"
    [[ -n "$INTERRUPT_AGREED" ]] || return 0
    grace=$(env_get NOTIFY_GRACE)
    (( ${grace:-0} > 0 )) || return 0
    info "someone is using it — the household was told; pausing ${grace}s first"
    sleep "$grace"
}

# ---- what an up stops ---------------------------------------------------------
# Compose recreates a running container whose definition (its config hash) or
# image is no longer the running one's. A stopped one is only started: nobody
# is in it. gluetun among them brings its group (interrupt_expand).
up_recreates() { # the running services the next up recreates, one per line
    render
    local names live want imgs ids
    names=$(jq -r '.services | to_entries[] | .value.container_name // .key' <<<"$RENDERED_JSON")
    # shellcheck disable=SC2086  # one name per word
    live=$(c_inspect $names | jq -c '[.[] | select(.State.Status == "running")
        | {s: .Config.Labels["com.docker.compose.service"], img: .Image, hash: .Config.Labels["com.docker.compose.config-hash"]}]')
    [[ "$live" != "[]" ]] || return 0
    want=$(DC config --hash '*' | awk 'NF == 2 { printf "{\"%s\":\"%s\"}\n", $1, $2 }' | jq -s 'add // {}') \
        || die "compose cannot read the stack's definition — its message is above"
    imgs=$(jq -r --argjson live "$live" '[$live[].s] as $ls | .services | to_entries[] | select(.key as $k | $ls | index($k)) | .value.image' <<<"$RENDERED_JSON" | sort -u)
    # an image not here yet is pulled by up: a new one, so its container is recreated
    # shellcheck disable=SC2086  # one image per word
    ids=$( { sudo docker image inspect $imgs 2>/dev/null || true; } | jq -c '[.[] | .Id as $i | ((.RepoTags // []) + (.RepoDigests // []))[] | {(.): $i}] | add // {}')
    jq -r --argjson live "$live" --argjson want "$want" --argjson ids "${ids:-"{}"}" '
        .services as $S | $live[] | select(.s != null and $want[.s] != null)
        | select($want[.s] != (.hash // "") or ($ids[$S[.s].image] // "") != .img) | .s' <<<"$RENDERED_JSON" | sort -u
}
