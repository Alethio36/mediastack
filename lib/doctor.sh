#!/usr/bin/env bash
# lib/doctor.sh — the audit: one _doctor_<section> per DOCTOR_SECTIONS entry,
# each reporting through ok/warn/info/d_fail into D_FAILS; cmd_doctor runs
# them, cmd_fix-perms repairs what the permissions section finds. Sourced by
# the entrypoint; relies on lib/common.sh and the entrypoint's
# service/render/inspect helpers at call time.

# ------------------------------------------------------------------ doctor --
D_FAILS=0
D_FAIL_LINES=()
# This box reaches no internet (the internet section, early): the checks after it that only fail
# because of that say so and are no problem of their own — one cause, one failure (the unplug test
# on the test box, 30 Dec 2026: the tunnel, the indexers, Jellyfin's plugins and the branch check each failed too)
DOCTOR_OFFLINE=0
doctor_offline_note() { (( ${DOCTOR_OFFLINE:-0} )) && echo " — this box reaches no internet (above), which explains it"; return 0; }
d_fail() { D_WHY=$2 D_FIX=$3 fail "$1"; printf '     why : %s\n     fix : %s\n' "$2" "$3"; D_FAILS=$((D_FAILS+1)); D_FAIL_LINES+=("$1"); }

# ---- doctor's record (docs/design-host-health.md, section 6) ----
# Every run, by hand or scheduled, also keeps what it found as data: one JSON
# file beside its run record (local/runs/<record>.json, pruned with it), and
# local/doctor-latest.json, a copy of the newest. One entry per line doctor
# printed — section, status, message; a failure's why and fix; `untrusted`,
# text that came from outside the stack (an app's own words, a file name),
# so a reader tells the stack's words from a stranger's; `evidence` — and the
# run's metrics (doctor_metric), the numbers the next run compares against
# (doctor_prev). ok/warn/info/fail write the lines (lib/common.sh), so no
# check reaches the screen without reaching the record; the screen is as it
# was. A line from outside: UNTRUSTED=TEXT warn "…TEXT…". A record that
# cannot be written is said once; doctor's verdict never depends on it.
DOCTOR_REC=""              # while doctor runs: the file its lines are collected in
DOCTOR_SECTION=doctor      # the section a line belongs to (hr "doctor: …" sets it)
DOCTOR_REC_SCHEMA=1
DOCTOR_REC_T0=""
DOCTOR_REC_VERB=""
declare -A DOCTOR_PREV=()  # the previous run's metrics
doctor_latest() { echo "$LOCAL_DIR/doctor-latest.json"; }
doctor_esc() { # doctor_esc VAR TEXT — TEXT on one line: backslash, tab and newline escaped
    local -n _dv=$1; local _de_v=$2   # its own names start with _d: a caller's VAR is never shadowed
    _de_v=${_de_v//\\/\\\\}; _de_v=${_de_v//$'\t'/\\t}; _dv=${_de_v//$'\n'/\\n}
}
doctor_rec_lost() { # once: the record stops, the run goes on (warn would write into it again)
    [[ -n "$DOCTOR_REC" ]] || return 0
    rm -f "$DOCTOR_REC"; DOCTOR_REC=""
    echo "WARN doctor's record stopped: its lines cannot be kept — the checks go on, their verdict stands" >&2
}
doctor_rec() { # doctor_rec STATUS MESSAGE — one line into the record (ok/warn/info/fail, while doctor runs)
    local sec m w f u e
    doctor_esc sec "$DOCTOR_SECTION"; doctor_esc m "$2"; doctor_esc w "${D_WHY:-}"; doctor_esc f "${D_FIX:-}"
    doctor_esc u "${UNTRUSTED:-}"; doctor_esc e "${EVIDENCE:-}"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$sec" "$m" "$w" "$f" "$u" "$e" >> "$DOCTOR_REC" 2>/dev/null || doctor_rec_lost
}
doctor_metric() { # doctor_metric KEY VALUE — a value the next run compares against (doctor_prev)
    [[ -n "$DOCTOR_REC" ]] || return 0
    local k v; doctor_esc k "$1"; doctor_esc v "$2"
    printf 'M\t%s\t%s\n' "$k" "$v" >> "$DOCTOR_REC" 2>/dev/null || doctor_rec_lost
}
doctor_prev() { echo "${DOCTOR_PREV[$1]:-}"; }   # doctor_prev KEY -> the previous run's value ("" when it had none)
doctor_record_begin() { # doctor_record_begin VERB... — collect this run's lines; the previous run's metrics read
    local k v latest; latest=$(doctor_latest)
    DOCTOR_PREV=()
    if [[ -r "$latest" ]]; then
        while IFS=$'\t' read -r k v; do [[ -n "$k" ]] && DOCTOR_PREV[$k]=$v; done \
            < <(jq -r '.metrics // {} | to_entries[] | "\(.key)\t\(.value)"' "$latest" 2>/dev/null || true)
    fi
    DOCTOR_REC_T0=$(date --iso-8601=seconds); DOCTOR_REC_VERB=$*; DOCTOR_SECTION=doctor
    DOCTOR_REC=$(mktemp) || { DOCTOR_REC=""; echo "WARN doctor's record cannot be kept this run (no temporary file) — the checks go on" >&2; return 0; }
    on_exit doctor_record_abandoned
}
doctor_record_abandoned() { [[ -z "$DOCTOR_REC" ]] || doctor_record_write false; }   # on exit: a run that ended early keeps what it had, marked incomplete
# shellcheck disable=SC2016  # jq, not shell
DOCTOR_REC_JQ='def un: gsub("\\\\(?<c>[nt\\\\])"; if .c == "n" then "\n" elif .c == "t" then "\t" else "\\" end)
               | gsub("\u001b\\[[0-9;?]*[A-Za-z]"; "");
    def opt($k; $v): if ($v // "") == "" then {} else {($k): ($v | un)} end;
    [inputs | select(length > 0) | split("\t")] as $rows
    | [$rows[] | select(.[0] != "M")] as $c
    | {schema: ($schema | tonumber), verb: $verb, scheduled: ($sched == "1"), commit: $commit,
       started: $t0, finished: $t1, complete: ($complete == "true"), run_record: $rec,
       fails: ($fails | tonumber),
       counts: (reduce ($c[] | .[0]) as $s ({ok: 0, warn: 0, fail: 0, info: 0}; .[$s] += 1)),
       checks: [$c[] | {section: (.[1] | un), status: .[0], message: (.[2] | un)}
                + opt("why"; .[3]) + opt("fix"; .[4]) + opt("untrusted"; .[5]) + opt("evidence"; .[6])],
       metrics: (reduce ($rows[] | select(.[0] == "M")) as $m ({}; .[$m[1] | un] = ($m[2] | un | (tonumber? // .))))}'
doctor_record_write() { # doctor_record_write COMPLETE(true|false) — the record beside the run's, and doctor-latest.json
    local src=$DOCTOR_REC out tmp latest sched=0
    DOCTOR_REC=""   # what is printed from here on is not a check
    [[ -n "$src" && -e "$src" ]] || return 0
    latest=$(doctor_latest)
    [[ " $DOCTOR_REC_VERB " == *" --scheduled "* ]] && sched=1
    if [[ -n "${MS_RUN_RECORD:-}" ]]; then out=${MS_RUN_RECORD%.log}.json
    else out="$LOCAL_DIR/runs/$(date +%Y%m%d-%H%M%S)-doctor-$BASHPID.json"; fi
    if mkdir -p "${out%/*}" 2>/dev/null && tmp=$(mktemp "$out.XXXXXX" 2>/dev/null) \
        && jq -Rn --arg schema "$DOCTOR_REC_SCHEMA" --arg verb "$DOCTOR_REC_VERB" --arg sched "$sched" \
              --arg commit "$(run_commit)" --arg t0 "$DOCTOR_REC_T0" --arg t1 "$(date --iso-8601=seconds)" \
              --arg complete "$1" --arg rec "$(basename "${MS_RUN_RECORD:-none}")" --arg fails "$D_FAILS" \
              "$DOCTOR_REC_JQ" < "$src" > "$tmp" \
        && chmod 600 "$tmp" && mv -f "$tmp" "$out" \
        && cp -f "$out" "$latest.tmp" && mv -f "$latest.tmp" "$latest"; then
        repo_owned "$out" "$latest" 2>/dev/null || true
    else
        rm -f "${tmp:-}" "$latest.tmp"
        echo "WARN doctor's record was not written ($out) — its verdict stands" >&2
    fi
    rm -f "$src"
}

# ops hears doctor when its problems change — a new one, one gone, all clear —
# and once a week while they stand: a fresh install's "no indexers" would
# otherwise arrive every morning. Numbers are left out of the comparison, so a
# disk with a little less free space is the same problem, not a new one.
DOCTOR_REMIND_EVERY=$(( 7 * 86400 ))
doctor_fingerprint() { (( D_FAILS )) || return 0; printf '%s\n' "${D_FAIL_LINES[@]}" | tr -d '0-9' | sort | cksum | cut -d' ' -f1; }
doctor_hung_probe() { # -> HUNG_PATHS: each of the stack's folders that does not answer within PATH_WAIT seconds
    local _n p
    HUNG_PATHS=()
    while IFS=$'\t' read -r _n p; do
        [[ -n "$p" ]] || continue
        p=$(realpath -ms -- "$p")   # as spelled, tidied: path_in_hung compares so, and resolving it would wait on it
        path_in_hung "$p" || path_answers "$p" || HUNG_PATHS+=("$p")
    done < <(printf 'data\t%s\n' "$(abspath "$(env_get DATA_ROOT)")"; data_marks_roots)
    (( ${#HUNG_PATHS[@]} == 0 )) || warn "does not answer: ${HUNG_PATHS[*]} — a hung share; every check below that would look at it skips it (the disk check names it)"
}

doctor_tell_ops() {
    local fp told at now=$EPOCHSECONDS list
    fp=$(doctor_fingerprint); told=$(state_get doctor-told); at=$(state_get doctor-told-at)
    # what ops was told is remembered only once the hub delivered it: a report
    # that never left (the internet down, the hub stopped) is sent again by the
    # next run, not taken as told for a week (the unplug test, 30 Dec 2026)
    if [[ -z "$fp" ]]; then
        if [[ -n "$told" ]]; then
            notify ops "Doctor: all clear" "Every check passed — the problems reported before are gone." info
            if (( ${NOTIFY_UNDELIVERED:-0} )); then info "ops not told all clear: the hub did not deliver it — the next doctor run tries again"; return 0; fi
        fi
        rm -f "$STATE_DIR/doctor-told" "$STATE_DIR/doctor-told-at"
        return 0
    fi
    if [[ "$fp" == "$told" && -n "$at" ]] && (( now - at < DOCTOR_REMIND_EVERY )); then
        info "ops already has these problems ($(date -d "@$at" '+%a %d %b %H:%M')) — told again when they change, or in a week"
        return 0
    fi
    list=$(printf -- '- %s\n' "${D_FAIL_LINES[@]:0:10}")
    (( D_FAILS > 10 )) && list+=$'\n'"…and $(( D_FAILS - 10 )) more"
    notify ops "Doctor: $D_FAILS problem(s)" "$list"$'\n'"Fixes: \`./mediastack.sh doctor\` on the host." failure
    if (( ${NOTIFY_UNDELIVERED:-0} )); then info "ops not told: the hub did not deliver the report — the next doctor run sends it again"; return 0; fi
    state_set doctor-told "$fp"; state_set doctor-told-at "$now"
}

# --- doctor section checks (one helper per `hr "doctor: …"` block; each self-contained,
#     reporting via ok/warn/info/d_fail into the file-scope D_FAILS accumulator). ---
_doctor_environment() {
    hr "doctor: environment"
    local np; np=$(network_problems)
    [[ -z "$np" ]] || d_fail "the stack network's addressing: $np" "a fixed address (Traefik's, gluetun's) would clash or fall outside the network" "fix MEDIASTACK_BACKEND_SUBNET / MEDIASTACK_BACKEND_IP_RANGE / TRAEFIK_BACKEND_ADDRESS in .env, then: ./mediastack.sh up"
    local root
    for root in "${ROOTS[@]}"; do
        if [[ -z "$(env_get "$root")" ]]; then
            d_fail "$root unset" "the stack cannot locate its files" "run: ./mediastack.sh configure"
        elif [[ "$(env_get "$root")" != /* ]]; then
            d_fail "$root is relative: $(env_get "$root")" "compose resolves it against each services/<name>/ folder, not this one — the wrong directories get created" "run: ./mediastack.sh configure (stores absolute paths)"
        else
            ok "$root=$(env_get "$root")"
        fi
    done
    # a root that moved with "leave" keeps pointing at what it left behind
    local prev pn
    for root in "${ROOTS[@]}"; do
        prev=$(env_get "${root}_PREVIOUS"); [[ -n "$prev" ]] || continue
        pn=$(sudo find "$prev" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)
        if (( pn > 0 )); then
            warn "$root moved away from $prev, which still holds $pn entries ($(sudo du -sh "$prev" 2>/dev/null | cut -f1)) — merge or delete them, then remove ${root}_PREVIOUS from .env"
        else
            info "$root: previous path $prev is empty/gone — remove ${root}_PREVIOUS from .env"
        fi
    done
    local fs; fs=$(fstype_of "$(env_get CONFIG_ROOT)")
    if fs_unsafe_for_db "$fs"; then
        d_fail "CONFIG_ROOT is on $(fs_kind_words "$fs") ($fs)" "the apps' databases (SQLite) corrupt where file locks are not the kernel's own — a network share, a pool, any FUSE filesystem" \
            "move it to a plain local disk: ./mediastack.sh configure (it asks, and moves the folders)"
    else ok "CONFIG_ROOT filesystem: $fs"; fi
    local croot mode; croot=$(env_get CONFIG_ROOT); mode=$(sudo stat -c '%a' "$croot" 2>/dev/null || echo unreadable)
    if [[ "$mode" =~ ^[0-7]*00$ ]]; then ok "CONFIG_ROOT closed to this host's other accounts (mode $mode)"
    else d_fail "CONFIG_ROOT is open to this host's other accounts (mode $mode)" "every app's API keys and databases are inside it — an arr's config.xml is readable to anyone who can reach it" "./mediastack.sh up  # closes it (its owner yours, mode 700)"; fi
    local broot; broot=$(env_get BACKUP_ROOT); mode=$(sudo stat -c '%a' "$broot" 2>/dev/null || echo missing)
    if [[ "$mode" == missing || "$mode" =~ ^[0-7]*00$ ]]; then ok "BACKUP_ROOT closed to this host's other accounts (mode $mode)"
    else warn "BACKUP_ROOT is open to this host's other accounts (mode $mode) — restore points' listings and the media manifest are readable; ./mediastack.sh up closes it (its owner yours, mode 700; on a share, its mount options decide)"; fi
    _doctor_mounts
    _doctor_data_marks   # which service needs which folder, and that Docker holds it to the marker
    # state the script keeps in the repo must belong to the repo's owner — a
    # root-owned one (left by the panel or a timer before repo_owned existed)
    # refuses the operator's CLI; any root run of the owning verb repairs it
    local stray; stray=$(repo_state_strays | tr '\n' ' ')
    [[ -z "$stray" ]] && ok "repo state files belong to the repo owner" \
        || d_fail "not owned by the repo owner: $stray" "the CLI (running as you) cannot update them" \
                  "sudo chown -R $(stat -c '%U:%G' "$SCRIPT_DIR") ${stray% }"
    system_doctor   # who updates this host, what waits (lib/system.sh)
}

_doctor_mounts() { # every root on the drive it was set up on: a FAIL naming the one that is not, never doctor's end (up dies there; doctor reports and goes on)
    local why
    if why=$(require_mounts 2>&1 >/dev/null); then ok "mount identity checks pass"
    else
        why=$(sed -E 's/^(\x1b\[[0-9;]*m)?ERROR(\x1b\[[0-9;]*m)? //' <<<"$why")
        d_fail "$(head -n1 <<<"$why")" "nothing may start or write there until it is back: every service mounting it is held stopped" "bring the drive or share back (a NAS: up, its pool imported) — the 5-minute check starts what it held on its own"
    fi
}

_doctor_data_marks() { # each folder held to a marker: what it is on, its marker, the services that need it — each one mounting its marker
    local name p fs st svcs s miss
    render
    while IFS=$'\t' read -r name p; do
        [[ -n "$name" ]] || continue
        fs=$(fstype_of "$p"); st="marker ok"
        sudo timeout 5 test -f "$p/$DATA_MARK" 2>/dev/null || st="NO MARKER"
        svcs=$(lib_mount_services "$p" all | grep -v '^$' | paste -sd' ' || true)
        miss=""
        for s in $svcs; do   # the overlay holds each to the marker: one without it would start on an empty folder
            jq -e --arg s "$s" --arg t "$DATA_MARKS_DIR/$name" '[.services[$s].volumes[]? | select(.target == $t)] | length > 0' <<<"$RENDERED_JSON" >/dev/null || miss+="${miss:+ }$s"
        done
        if [[ -n "$miss" ]]; then
            d_fail "$name $p: $miss mount it without its marker" "Docker would start them on an empty folder — an unmounted drive, a NAS serving nothing — and a library scan there drops every title it cannot see" "./mediastack.sh up  # writes the marker mounts (local/vpn-overlay.yml)"
        else ok "$name $p (${fs:-?}, $st): ${svcs:-no enabled service mounts it}"; fi
    done < <(data_marks_roots)
}

# A run's own working files while it runs (lib/runs.sh) — its .end, its lock
# and count, the scrub's temp copy — are root's during a timer's run and gone
# when it ends. Found live (2 Dec 2026): doctor ran inside the 5-minute leak
# check and failed on them. Older than RUNS_WORKING_MIN, they are leftovers.
RUNS_WORKING_MIN=10
repo_state_strays() { # -> up to five paths under local/ and custom/ the repo's owner does not own (repo-relative), a running run's working files aside
    local owner; owner=$(stat -c '%u' "$SCRIPT_DIR")
    # (find exits non-zero for paths that do not exist yet — expected, absorbed)
    { find "$LOCAL_DIR" "$CUSTOM_DIR" ! -uid "$owner" \
          ! \( -path "$LOCAL_DIR/runs/*" \( -name '*.end' -o -name '*.done' -o -name '*.lock' -o -name '*.log.??????' \) -mmin "-$RUNS_WORKING_MIN" \) \
          2>/dev/null || true; } | sed "s|^$SCRIPT_DIR/||" | sed -n 1,5p
}

_doctor_containers() {
    hr "doctor: containers"
    local s cn st h held="" booting=""
    local pending=()
    local p
    if leak_gate_closed; then held=" $(vpn_group | paste -sd' ') "; fi
    # just after a boot the guard is still proving gluetun before it starts the VPN group: not down, not yet
    # started (the checklist on the test box, Dec 2026: a FAIL for each, a minute after the reboot)
    if vpnguard_running; then
        booting=" $(vpn_group | paste -sd' ') "
        info "the boot guard is still running: the VPN'd services start once the leak gate has proven gluetun (systemctl status mediastack-vpnguard)"
    fi
    for p in $(svc_managed); do
      for s in $(svc_shard "$p"); do   # a shard's members are checked with it
        cn=$(svc_cname "$s"); st=$(c_state "$cn"); h=$(c_health "$cn")
        if [[ "$held" == *" $s "* && "$st" != running ]]; then
            info "$s held stopped by the leak gate (counted once, at the top)"; continue
        fi
        if [[ "$booting" == *" $s "* && "$st" != running ]]; then
            info "$s waits for the boot guard (said once, at the top)"; continue
        fi
        case "$st:$h" in
            running:healthy) ok "$s ($st, $h)" ;;
            running:-) if [[ "$(svc_label "$s" mediastack.health)" == image ]]; then
                           d_fail "$s has no healthcheck, though its label says its image ships one" "its image dropped it: update passes it as soon as it runs" "give it its own in services/$p/compose.yml (healthcheck:, then drop mediastack.health), then: ./mediastack.sh up"
                       else ok "$s ($st, -)"; fi ;;
            running:starting) pending+=("$s") ;;   # verdict deferred
            absent:*) if svc_enabled "$p"; then
                          d_fail "$s enabled but not running" "container was never created or was removed" "./mediastack.sh up"
                      elif [[ "$s" == "$p" ]]; then info "$s not enabled — skipped"; fi ;;
            *) d_fail "$s is $st/$h (restarts: $(c_restarts "$cn"))" "service is not serving" "./mediastack.sh logs $p   (then: rollback $p if a recent update broke it)" ;;
        esac
      done
    done
    if (( ${#pending[@]} )); then
        # Docker's own verdict, never pre-empted: "starting" means undecided
        # (wait_verdict: the shared definition, capped by START_WAIT)
        info "${#pending[@]} service(s) in their startup window — waiting for Docker's verdict (up to ${START_WAIT}s, shared)..."
        local b
        wait_verdict "${pending[@]}" || for b in $VERDICT_BAD; do
            d_fail "$b ${VERDICT_WHY[$b]}" "the service did not come up after its start" "./mediastack.sh logs $b"
        done
    fi
    _doctor_strangers
}

# a container on the stack's networks that the stack did not start reaches
# every app the way a hijacked one would — past the edge and the portal (found
# live 28 Nov 2026: a test's Dispatcharr, three days on the stack network)
_doctor_strangers() {
    local nets n c known strangers=""
    nets=$(sudo docker network ls --filter name=mediastack --format '{{.Name}}' 2>&1) \
        || { d_fail "the stack's networks are unreadable — strangers on them not checked" "$(oneline "$nets")" "sudo docker network ls"; return 0; }
    render
    known=" $(jq -r '.services | to_entries[] | .value.container_name // .key' <<<"$RENDERED_JSON" | tr '\n' ' ') "
    for n in $nets; do
        [[ "$n" =~ ^mediastack(-[a-z0-9-]+)?$ ]] || continue
        for c in $(sudo docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' "$n" 2>/dev/null); do
            [[ "$known" == *" $c "* ]] && continue
            [[ -n "$(sudo docker inspect -f '{{index .Config.Labels "mediastack.probe"}}' "$c" 2>/dev/null)" ]] && continue   # the leak test's own, for a few seconds
            strangers+="$c ($n) "
        done
    done
    if [[ -z "$strangers" ]]; then ok "no container on the stack's networks that the stack did not start"
    else d_fail "on the stack's networks, not the stack's: ${strangers% }" "it reaches every app directly, past the edge and the portal, as a hijacked one would" "remove it (sudo docker container rm -f NAME), or take it off the network (sudo docker network disconnect NETWORK NAME) — your own service belongs in custom/ (docs/adding-a-service.md)"; fi
}

_doctor_ports() {
    hr "doctor: host ports"
    local found line
    # an evaluation error is UNCONFIRMED, never "no collisions"
    found=$(port_collisions) || { d_fail "host port audit could not run" "the rendered config could not be evaluated (jq's message above)" "run: ./mediastack.sh up — compose reports the config error"; return; }
    if [[ -z "$found" ]]; then ok "no host port published twice among enabled services"; return; fi
    while IFS= read -r line; do
        d_fail "host port collision: $line" "docker fails the second bind, so one of them cannot start" "set <SVC>_PORT=<free port> in .env for one of them (see docs/adding-a-service.md), then: ./mediastack.sh up"
    done <<<"$found"
}

_doctor_permissions() {
    hr "doctor: permissions"
    # Two independent questions, deliberately not conflated:
    #   1. Can the app write its own config? (the true invariant — probed live)
    #   2. Is anything mis-owned, and does it matter? (reported, tiered)
    # Ownership drift confined to regenerable paths (cache/logs/backups) is
    # expected for images that ignore PUID and run as root — their background
    # tasks (update checks, log rotation) write those files as root. That is a
    # WARN, not a FAIL. Drift in actual config files is a FAIL. The writable
    # probe decides real health regardless, and resolves the container's true
    # mount path (which is not always /config — e.g. kavita uses /kavita/config).
    local croot gid v uid s
    croot=$(env_get CONFIG_ROOT); gid=$(env_get MEDIA_GROUP_GID)
    # path segments whose ownership is cosmetic (regenerable, non-config)
    local ephemeral_re='/(cache|cache-long|logs?|te?mp|[Bb]ackups?)(/|$)'
    for s in $(svc_managed_where mediastack.config true); do
        v="$(uvar "$s")_UID"; uid=$(env_get "$v"); [[ -n "$uid" && -d "$croot/$s" ]] || continue

        # Ownership audit, tiered: split drift into config vs ephemeral.
        local misowned cfgbad="" ephbad="" f
        misowned=$(sudo find "$croot/$s" \( -not -user "$uid" -o -not -group "$gid" \) 2>/dev/null || true)
        if [[ -n "$misowned" ]]; then
            while IFS= read -r f; do
                [[ -z "$f" ]] && continue
                if [[ "${f#"$croot/$s"}" =~ $ephemeral_re ]]; then ephbad+="$f"$'\n'; else cfgbad+="$f"$'\n'; fi
            done <<<"$misowned"
        fi
        if [[ -n "$cfgbad" ]]; then
            d_fail "$s: config files not owned $uid:$gid" "the app cannot write its own config" "./mediastack.sh fix-perms $s"
        elif [[ -n "$ephbad" ]]; then
            warn "$s: $(grep -c . <<<"$ephbad") mis-owned file(s) in cache/logs/backups — regenerable, but something wrote them as the wrong user (runtime audit below says whether the app itself does); clear with: ./mediastack.sh fix-perms $s"
        fi

        # True invariant: can the app write its config? Probe live, from inside
        # the container, at its REAL mount path, AS the app's own uid:gid. This
        # decides pass/fail; runs regardless of ownership tier above (a config
        # FAIL already fired if warranted, but writability is the definitive
        # check). Never as root: root's answer is not the app's, and the Rust
        # coreutils in Ubuntu 26.04-based images answers `test -w` for root from
        # the mode bits alone — a folder its app owns read as unwritable
        # (LazyLibrarian, found by the soak Nov 2026).
        # every writable mount inside the service's config folder, in each of
        # its shard's containers (authentik mounts subfolders: data/, db/, ...)
        local cn dest out rc m probed=0
        for m in $(svc_shard "$s"); do
            cn=$(svc_cname "$m")
            [[ $(c_state "$cn") == running ]] || continue
            while IFS= read -r dest; do
                [[ -n "$dest" ]] || continue
                probed=1
                out=$(sudo docker exec -u "$uid:$gid" "$cn" test -w "$dest" 2>&1) && rc=0 || rc=$?
                if (( rc == 0 )); then ok "$m config writable from inside the container ($dest)"
                elif grep -q "executable file not found" <<<"$out"; then
                    info "$m: image has no probe tooling — writability unverified"
                else
                    d_fail "$m cannot write $dest from inside its container" "the app cannot persist settings" "./mediastack.sh fix-perms $s && ./mediastack.sh logs $s"
                fi
            done < <(c_get "$cn" "(.Mounts[]? | select(.RW != false and (.Source == \"$croot/$s\" or (.Source | startswith(\"$croot/$s/\")))) | .Destination)")
        done
        if (( ! probed )); then
            if [[ $(c_state "$(svc_cname "$s")") == running ]]; then info "$s: config not bind-mounted in a running container — skipped"
            elif [[ -z "$cfgbad" ]]; then ok "$s config ownership OK (write probe skipped: not running)"; fi
        fi
    done
    # artifact sweep
    ! path_in_hung "$(env_get DATA_ROOT)" && [[ $(sudo find "$(env_get DATA_ROOT)" -maxdepth 2 -name '*{*}*' 2>/dev/null | wc -l) -gt 0 ]] \
        && warn "literal '{...}' directories under DATA_ROOT — junk from an old installer; safe to remove"
    [[ $(sudo find "$croot" -maxdepth 1 -name '*.pre-restore.*' 2>/dev/null | wc -l) -gt 0 ]] \
        && warn "old *.pre-restore.* trees under CONFIG_ROOT — remove once you trust the restore"
    _doctor_data_nfs
}

# A data root on NFS (agreed 17 Dec 2026): which side fixes ownership there,
# and the folders a `sudo mv` left root's and closed to the media group — the
# arrs can neither import into nor rename them. With no root squash this
# host's root writes as root, so it can fix them; with root squash it becomes
# another user (or cannot write at all), and the fix belongs on the NAS.
# Folders only, four levels down (data/media/<kind>/<title>): what a move
# leaves, found in seconds even on a large share.
_doctor_data_nfs() {
    local droot gid fs own squash dirs n
    droot=$(env_get DATA_ROOT); gid=$(env_get MEDIA_GROUP_GID)
    [[ -n "$droot" ]] && ! path_in_hung "$droot" && [[ -d "$droot" ]] || return 0
    fs=$(fstype_of "$droot")
    [[ "$fs" == nfs || "$fs" == nfs4 ]] || return 0
    # whose a file made through sudo becomes: made and removed at once
    own=$(sudo timeout 10 sh -c ': > "$1" 2>/dev/null && stat -c %u "$1"; rm -f "$1"' _ "$droot/.mediastack-squash-probe.$$" 2>/dev/null) || own=""   # a share that does not answer: no verdict, never a wait
    if [[ "$own" == 0 ]]; then
        squash=0
        info "DATA_ROOT is on NFS ($fs) with no root squash: root here writes there as root — a sudo mv leaves root's folders, and this host can fix them"
    else
        squash=1
        info "DATA_ROOT is on NFS ($fs) with root squash: root here ${own:+becomes user $own there}${own:-cannot write there} — ownership on the share is fixed on the NAS"
    fi
    dirs=$(sudo timeout 120 find "$droot" -mindepth 1 -maxdepth 4 -type d -user 0 \( ! -group "$gid" -o ! -perm -g=w \) 2>/dev/null) || true
    n=$(grep -c . <<<"$dirs" || true)
    if (( n == 0 )); then
        ok "no folder under DATA_ROOT is root's and closed to the media group ($gid)"
        return 0
    fi
    local fix="sudo chgrp -R $gid <folder> && sudo chmod -R g+rwX <folder>" more=""
    (( ! squash )) || fix="on the NAS, as its admin: chgrp -R $gid <folder> && chmod -R g+rwX <folder>"
    (( n <= 5 )) || more=$'\n'"    … and $((n - 5)) more"
    warn "$n folder(s) under DATA_ROOT are root's and closed to the media group — the arrs cannot import into or rename them (a sudo mv leaves this):
$(head -5 <<<"$dirs" | sed 's/^/    /')$more
  fix: $fix"
}

_doctor_resources() {
    hr "doctor: host resources"
    local croot; croot=$(env_get CONFIG_ROOT)
    _doctor_disk   # every root, Docker's data and this folder (lib/disk.sh)
    local tfs
    tfs=$(fstype_of "$(env_get TRANSCODE_ROOT)" 2>/dev/null || true)
    [[ "$tfs" =~ ^(nfs|nfs4|cifs|smb3)$ ]] \
        && warn "TRANSCODE_ROOT is on a network share ($tfs) — transcodes cross the wire twice per segment; playback will stutter. Move it to local disk or a tmpfs: ./mediastack.sh configure"
    jellyfin_doctor_transcodes "$croot"
    jellyfin_doctor_inotify   # its real-time monitor against the host's watch limit (services/jellyfin)
    local memfree l1 l5 l15 cores
    memfree=$(awk '/MemAvailable/{printf "%.1f", $2/1048576}' /proc/meminfo)
    read -r l1 l5 l15 _ < /proc/loadavg; cores=$(nproc)
    awk -v m="$memfree" 'BEGIN{exit !(m<1)}' && warn "available RAM low: ${memfree}G" || ok "available RAM: ${memfree}G"
    # Judge on the 5-min average: the 1-min figure spikes on every cold start
    # (container init is IO-heavy and Linux load counts IO-wait) and would
    # cry wolf exactly when people run doctor. Sustained 5-min > cores is
    # the real "this host is too small" signal.
    if awk -v l="$l5" -v c="$cores" 'BEGIN{exit !(l>c)}'; then
        warn "sustained load high: $l1 / $l5 / $l15 (1/5/15min) on $cores cores"
    else
        ok "load $l1 / $l5 / $l15 (1/5/15min) on $cores cores"
    fi

}

_doctor_storage() {
    hr "doctor: docker storage"
    local dtype dtot dact dsize drecl dpct
    while IFS='|' read -r dtype dtot dact dsize drecl; do
        case "$dtype" in
            Images)
                ok "images: $dtot on disk ($dsize), $dact in use by this host's containers"
                dpct=$(grep -oP '\(\K[0-9]+(?=%\))' <<<"$drecl" || echo 0)
                if (( dpct >= 30 )); then
                    info "  $drecl of image data is unused — reclaim with: sudo docker image prune -a  (keeps anything in use)"
                fi ;;
            Containers)
                if (( dtot > dact )); then
                    warn "stopped containers lingering: $(( dtot - dact )) — list with: sudo docker ps -a --filter status=exited"
                else
                    ok "containers: $dact running, none stopped/exited"
                fi ;;
            "Build Cache")
                [[ "$dsize" != "0B" ]] && info "build cache: $dsize — this stack builds nothing; reclaim with: sudo docker builder prune" ;;
        esac
    done < <(sudo docker system df --format '{{.Type}}|{{.TotalCount}}|{{.Active}}|{{.Size}}|{{.Reclaimable}}' 2>/dev/null)
    local dang
    dang=$(sudo docker volume ls -qf dangling=true 2>/dev/null | wc -l)
    if (( dang > 0 )); then
        info "orphaned anonymous volumes: $dang — empty leftovers from container recreates (all real state is bind-mounted). Clean: sudo docker volume prune -f"
    else
        ok "no orphaned volumes"
    fi

}

_doctor_neighbours() {
    hr "doctor: host neighbours"
    sudo docker ps --format '{{.Names}} {{.Image}}' | grep -Ei 'watchtower|ouroboros|autoheal' | grep -v mediastack \
        && warn "foreign auto-updater found on this host — it may update mediastack containers behind the backup system's back (our labels tell watchtower no; verify it honours them)" \
        || ok "no foreign auto-updaters"
    # docker subnet vs host routes overlap
    local net
    while read -r net; do
        [[ -z "$net" ]] && continue
        ip route | grep -vE 'dev (docker0|br-)' | grep -v "^default" | grep "^${net%.*}" >/dev/null \
            && warn "docker subnet $net overlaps a host route — containers may fail to reach the LAN/NAS. Fix: 'default-address-pools' in /etc/docker/daemon.json (restarts ALL containers on this host — do it in a window)."
    done < <(sudo docker network ls -q | xargs -r sudo docker network inspect \
             --format '{{range .IPAM.Config}}{{.Subnet}}{{println}}{{end}}' 2>/dev/null \
             | grep -oE '^[0-9.]+' || true)

}

# ---- the internet: three checks, so a failure says where the break is (the matrix, 25 Dec 2026) ----
# The box (the host itself), the stack (from inside a running stack container outside the VPN: Docker's own way
# out) and the tunnel (gluetun's own, in the vpn section). Before, the tunnel's was the only one: an install
# without the VPN heard nothing while every container was cut off (internet-down, g07 g08 g11 g16). Each is
# tried VPN_TRIES times, VPN_TRY_GAP s apart: a path drops for minutes at a time (services/gluetun/vpn.sh).
NET_PROBE_LIMIT=20   # seconds, one try from inside a container: a lookup with no answer must not hang doctor
net_box_probe() { curl -fsS -o /dev/null --max-time 8 "$1"; }   # net_box_probe URL — from the host; curl-ok: no secret
net_in() { # net_in CONTAINER URL — one try from inside it, with what it has (curl, else wget); rc 127: it has neither
    local rc=0 out
    out=$(timeout -k 2 "$NET_PROBE_LIMIT" sudo docker exec "$1" curl -fsS -o /dev/null --max-time 8 "$2" 2>&1) || rc=$?   # curl-ok: no secret
    # no curl in it: Docker's "executable file not found" is no news about the internet — left out of what is said
    if (( rc != 126 && rc != 127 )); then [[ -z "$out" ]] || printf '%s\n' "$out"; return "$rc"; fi
    rc=0; timeout -k 2 "$NET_PROBE_LIMIT" sudo docker exec "$1" wget -q -O /dev/null --timeout=8 "$2" 2>&1 || rc=$?
    (( rc != 126 )) || rc=127
    return "$rc"
}
net_prober() { # -> "SVC CONTAINER" of the first running stack container outside the VPN that has curl or wget; nothing: none
    local s cn vg rc
    vg=" $(vpn_group | paste -sd' ') "
    for s in $(svc_enabled_managed | sort); do
        # gluetun's own way out is the tunnel: the vpn section's
        [[ "$vg" != *" $s "* && "$s" != gluetun ]] || continue
        cn=$(svc_cname "$s"); [[ "$(c_state "$cn")" == running ]] || continue
        rc=0; net_in "$cn" http://127.0.0.1:9 >/dev/null 2>&1 || rc=$?   # addr-ok: nothing listens there — only "has it a tool?" is asked
        (( rc == 127 )) || { echo "$s $cn"; return 0; }
    done
}
_doctor_internet() {
    hr "doctor: the internet"
    local out box=1 dns=0 conn=0 what s cn host
    host=${VPN_EGRESS_URL#*://}; host=${host%%/*}
    # 1. the box
    if vpn_try out net_box_probe "$VPN_EGRESS_URL"; then
        ok "this box reaches the internet ($VPN_EGRESS_URL)"
        (( VPN_TRIED == 1 )) || warn "this box's way out is intermittent: $((VPN_TRIED - 1)) of $VPN_TRIED tries failed — the line or the router dropping for a while"
    else
        box=0; DOCTOR_OFFLINE=1
        getent hosts "$host" >/dev/null 2>&1 && dns=1
        net_box_probe "$VPN_EGRESS_IP_URL" >/dev/null 2>&1 && conn=1
        case "$dns$conn" in
            01) what="a name does not resolve, a connection by address works" ;;
            10) what="a name resolves, a connection by address fails too" ;;
            11) what="a name and a connection by address both work now" ;;
            *)  what="a name does not resolve, a connection by address fails too" ;;
        esac
        d_fail "this box does not reach the internet in $VPN_TRIES tries ($VPN_EGRESS_URL: $(oneline "${out:-no reply within 8 s}"); $what)" \
            "the line, the router or this box's own network is down — nothing in the stack fixes it, and every check of the internet below fails with it" \
            "check the router and this box: ip route; resolvectl status — then doctor again"
    fi
    # 2. the stack: Docker's resolver for each container, then its way out, asked from inside
    local defaulted; defaulted=$(dns_defaulted | paste -sd' ' -)
    if [[ -n "$defaulted" ]] && host_resolver_usable; then
        d_fail "Docker gave $defaulted its default resolvers: it started them before this host had its own (at boot, the network came after Docker) — they cannot resolve names" \
            "Docker hands a container the host's resolver as it was when it started it, and never changes it after; the boot guard restarts them once the host has one" \
            "./mediastack.sh up   (restarts them on the host's resolver)"
    fi
    dockerwait_doctor    # the cause: Docker held for the host's resolver at boot, or why not
    read -r s cn <<<"$(net_prober)"
    if [[ -z "${cn:-}" ]]; then
        info "the stack's way out: not checked — no running stack container outside the VPN has curl or wget to ask from"
    elif vpn_try out net_in "$cn" "$VPN_EGRESS_URL"; then
        ok "the stack reaches the internet (asked from $s)"
        (( VPN_TRIED == 1 )) || warn "the stack's way out is intermittent: $((VPN_TRIED - 1)) of $VPN_TRIED tries from $s failed"
    elif (( ! box )); then
        warn "the stack does not reach the internet either (asked from $s) — this box's own failure above explains it"
    else
        d_fail "the stack does not reach the internet, though this box does (asked from $s in $VPN_TRIES tries: $(oneline "${out:-no reply within 8 s}"))" \
            "Docker's way out is broken: its firewall rules (a firewall that reset them), its networking, or the containers' DNS (above, when Docker gave them its defaults) — every app outside the VPN is cut off" \
            "sudo systemctl restart docker (it writes its rules again), then ./mediastack.sh up and doctor again"
    fi
    if vpn_off; then info "the tunnel: none (VPN=off)"; else info "the tunnel: checked in the vpn section, from inside gluetun"; fi
}

_doctor_vpn_backups() {
    hr "doctor: vpn + backups"
    if vpn_off; then info "no VPN (VPN=off, chosen in configure): every service is outside it — trackers, indexers and peers see this home's address"; fi
    doctor_own gluetun
    [[ -f "$STOP_MARKER" ]] && d_fail "services stopped by a cut-off $(head -1 "$STOP_MARKER") are still down" \
        "a backup stops them and was cut off before starting them again (the next boot starts them)" "./mediastack.sh up"
    if [[ -z "$(env_get BACKUP_SCHEDULE)" ]]; then
        info "automatic backups off (BACKUP_SCHEDULE empty) — restore points come from updates and 'backup'"
    else
        systemctl is-enabled --quiet mediastack-backup.timer 2>/dev/null \
            && ok "backup timer enabled ($(sched_words "$(env_get BACKUP_SCHEDULE)"))" \
            || warn "BACKUP_SCHEDULE is set but its timer is not installed — run: ./mediastack.sh apply-timer"
    fi
    local last age broot; broot=$(env_get BACKUP_ROOT)
    last=$(latest_restore_point)
    if [[ -z "$last" ]]; then
        warn "no restore points yet — run: ./mediastack.sh backup"
    elif ! age=$(ts_age_hours "$last"); then
        d_fail "restore point name '$last' is not a real date" "backup freshness cannot be judged" "inspect $broot/$last — rename or remove it"
    elif (( age < 0 )); then
        warn "latest restore point $last is dated $(( -age ))h ahead of this host's clock — the clock moved back (check: timedatectl); scheduled backups still run"
    else
        (( age > 48 )) && warn "latest restore point is ${age}h old — run: ./mediastack.sh backup" || ok "latest restore point ${age}h old"
    fi
    _doctor_backup_disk
    _doctor_manifest
    sums_doctor   # what the nightly read-back found (lib/checksum.sh)
    _doctor_schedule
    [[ -z "$(state_get WIRE_REPOINT)" ]] \
        || warn "re-pointing pending for $(state_get WIRE_REPOINT) (a VPN toggle moved it) — apply: ./mediastack.sh up"
    if grep -q "^TRASH_PROFILE_" .env 2>/dev/null; then
        if [[ -s "$TRASH_STAMP" ]]; then
            local tv tsum=""
            [[ -s "$TRASH_SUMMARY" ]] && tsum=" — last run: $(cat "$TRASH_SUMMARY")"
            tv=$(trash_age_verdict "$(date +%s)" "$(cat "$TRASH_STAMP")" "$(trash_update_last_run)" "$(env_get UPDATE_SCHEDULE)")
            if [[ "${tv%%$'\t'*}" == ok ]]; then ok "${tv#*$'\t'}$tsum"; else warn "${tv#*$'\t'}"; fi
        else
            warn "TRaSH configured but never synced — run: ./mediastack.sh trash-sync"
        fi
    fi
    doctor_own traefik

}

_doctor_schedule() { # called from the vpn + backups section: doctor's own timer
    if [[ -z "$(env_get DOCTOR_SCHEDULE)" ]]; then
        info "scheduled doctor off (DOCTOR_SCHEDULE empty) — problems reach ops only when doctor is run by hand"
        return 0
    fi
    systemctl is-enabled --quiet mediastack-doctor.timer 2>/dev/null \
        && ok "scheduled doctor enabled ($(sched_words "$(env_get DOCTOR_SCHEDULE)"))" \
        || warn "DOCTOR_SCHEDULE is set but its timer is not installed — run: ./mediastack.sh apply-timer"
    _doctor_timers_current
}

_doctor_timers_current() { # a stack timer an older version wrote runs that version's command (lib/backup.sh)
    local t unit desc verb var label sched old=()
    for t in "${STACK_TIMERS[@]}"; do
        IFS='|' read -r unit desc verb var label <<<"$t"
        [[ -f "$SYSTEMD_DIR/$unit.service" ]] || continue
        sched=$(timer_sched "$var") || continue
        timer_stale "$unit" "$desc" "$verb" "$sched" && old+=("$label")
    done
    (( ${#old[@]} == 0 )) && return 0
    warn "timer(s) written by an older version, still running its commands: $(printf '%s, ' "${old[@]}" | sed 's/, $//') — rewrite them: ./mediastack.sh apply-timer"
}

_doctor_manifest() { # called from the vpn + backups section
    if [[ -z "$(env_get MANIFEST_SCHEDULE)" ]]; then
        info "media manifest disabled (MANIFEST_SCHEDULE empty)"
        return 0
    fi
    systemctl is-enabled --quiet mediastack-manifest.timer 2>/dev/null \
        && ok "media manifest timer enabled ($(env_get MANIFEST_SCHEDULE))" \
        || warn "MANIFEST_SCHEDULE is set but its timer is not installed — run: ./mediastack.sh apply-timer"
    local last mage
    last=$(manifest_list | tail -1)
    if [[ -z "$last" ]]; then
        warn "no media manifest yet — run: ./mediastack.sh manifest"
    elif ! mage=$(ts_age_hours "$last"); then
        d_fail "media manifest name '$last' is not a real date" "manifest freshness cannot be judged" "inspect $(manifest_dir)/$last — rename or remove it"
    else
        (( mage > 48 )) && warn "latest media manifest is ${mage}h old — check: systemctl status mediastack-manifest.service" \
                        || ok "latest media manifest ${mage}h old"
    fi
    local src
    src=$(fs_shared "$(manifest_root)" "$(env_get BACKUP_ROOT)") \
        && warn "BACKUP_ROOT shares a filesystem with the media ($src) — if that disk dies, the manifest listing what was on it dies too. Relocate with: ./mediastack.sh configure"
    return 0
}

_doctor_backup_disk() { # restore points on the configs' own filesystem die with it
    local src
    src=$(fs_shared "$(env_get CONFIG_ROOT)" "$(env_get BACKUP_ROOT)") \
        && warn "BACKUP_ROOT shares a filesystem with the configs ($src) — one dead disk takes the stack and every restore point with it. Point it at another disk or a NAS: ./mediastack.sh configure"
    return 0
}

# a service's own check is <svc>_doctor in its folder, found by its name (no
# list in the core — MVP 12b stage 4): run once per doctor run, when the
# service is enabled and up. A section that runs one at its own place, in
# any state (gluetun's in vpn + backups, Traefik's certificates), says so
# with doctor_own; the apps section runs the rest, in name order.
DOCTOR_RAN=" "
doctor_own() { DOCTOR_RAN+="$1 "; "${1}_doctor"; }   # doctor_own SVC — its check, here, whatever its state: the apps section skips it
doctor_run() { # doctor_run SVC — its <svc>_doctor, once per run, when it is enabled and up
    [[ "$DOCTOR_RAN" == *" $1 "* ]] && return 0
    DOCTOR_RAN+="$1 "
    svc_enabled "$1" && [[ "$(c_state "$(svc_cname "$1")")" == running ]] || return 0
    "${1}_doctor"
}
_doctor_apps() {
    hr "doctor: apps"
    local s
    for s in $(svc_all); do
        declare -F "${s}_doctor" >/dev/null || continue
        doctor_run "$s"
    done
    arr_doctor
    unwire_doctor   # nothing left pointing at a service that is off (lib/unwire.sh)
}

# services of yours (custom/): held to the label catalogue and to the
# combinations the edge relies on; an old single file named, with the move
_doctor_own() {
    hr "doctor: services of yours"
    local files p f b n=0
    files=$(dropin_files)
    [[ -n "$files" ]] || { info "no services of yours (custom/services/: ./mediastack.sh new-service)"; return 0; }
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        d_fail "$p" "the stack reads its labels to route, gate, back up and watch it: a wrong one is silently ignored, or opens it wider than meant" "edit the file (docs/adding-a-service.md lists every label), then: ./mediastack.sh up"
    done < <(own_service_problems)
    for f in "$DROPIN_DIR"/*.yml; do
        [[ -e "$f" ]] || continue
        n=$((n + 1))
        b=${f##*/}; b=${b%.yml}
        info "custom/compose.d/$b.yml still works; a folder of its own keeps its settings and README beside it — mkdir custom/services/$b && mv custom/compose.d/$b.yml custom/services/$b/compose.yml, then ./mediastack.sh up"
    done
    (( n )) || ok "services of yours: $(wc -l <<<"$files") file(s) on the label contract"
    own_joins_doctor
}
own_joins_doctor() { # what each service of yours joins (its wire.tsv), as info: best effort, said so
    local s j
    rel_load
    for s in "${WF_SERVICES[@]}"; do
        (( ${WF_OWN[$s]:-0} )) && svc_enabled "$s" || continue
        j=$(xargs <<<"${WF_NEED[$s]} ${WF_WANT[$s]} ${WF_OFFER[$s]}")
        [[ -n "$j" ]] || continue
        info "$s joins: ${j// /, } — best effort: checked before it is applied; when it breaks, the stack's own services are kept working (docs/your-own-app.md)"
    done
}
own_service_problems() { # what breaks the label contract in your services, one line each: an unknown or ill-valued label, a combination the edge cannot honour
    render
    local f s
    for f in $(dropin_files); do
        for s in $(yaml_services "$f"); do
            jq -e --arg s "$s" '.services | has($s)' <<<"$RENDERED_JSON" >/dev/null || continue
            jq -r --arg s "$s" '.services[$s].labels // {} | to_entries[] | "\(.key)\t\(.value)"' <<<"$RENDERED_JSON" | label_problems "${f#"$SCRIPT_DIR"/}: $s"
            jq -r --arg s "$s" --arg w "${f#"$SCRIPT_DIR"/}: $s" '(.services[$s].labels // {}) as $l
                | ($l["mediastack.auth"] // "") as $a
                | (if ($l["mediastack.auth.header"] // $l["mediastack.auth.login"]) != null and $a != "gate"
                       then "\($w): mediastack.auth.header and .login need mediastack.auth: \"gate\" — past the portal is where they apply" else empty end),
                  (if $l["mediastack.subdomain"] != null and ($a == "gate" or $a == "native" | not)
                       then "\($w): an address (mediastack.subdomain) with neither the portal (auth: \"gate\") nor a login of its own declared (auth: \"native\") — anyone reaching it gets in" else empty end),
                  (if $l["mediastack.managed"] == "true" and $l["mediastack.shard"] != null
                       then "\($w): mediastack.managed and mediastack.shard together — a member of a shard is not a service of its own" else empty end)' <<<"$RENDERED_JSON"
        done
    done
}

# an app that declares nothing: any line naming an error. One whose logs carry
# a level declares its own pattern (mediastack.errors), so the word in a
# logger name or a field key is not counted as a failure; one that logs
# routine lines at an error level also names those (mediastack.errors.except).
LOG_ERRORS_DEFAULT='\b(error|fatal)\b'
log_errors() { # log_errors <svc> < log -> lines matching its error pattern and not its exceptions (case-insensitive)
    local re ex; re=$(svc_label "$1" mediastack.errors); ex=$(svc_label "$1" mediastack.errors.except)
    if [[ -n "$ex" ]]; then
        { grep -iE -- "${re:-$LOG_ERRORS_DEFAULT}" || true; } | { grep -ciEv -- "$ex" || true; }
    else
        grep -ciE -- "${re:-$LOG_ERRORS_DEFAULT}" || true
    fi
}

_doctor_runtime_audit() {
    hr "doctor: runtime audit"
    # the apps' error lines: by kind, not count — the next section (lib/logerrors.sh)
    # effective UID: the process must actually run as the UID .env assigns —
    # PUID images silently ignore bad values, this catches that
    local expect uids drift=0
    for s in $(svc_enabled_managed); do
        cn=$(svc_cname "$s")
        [[ "$(c_state "$cn")" == running ]] || continue
        expect=$(env_get "$(uvar "$s")_UID")
        [[ -n "$expect" ]] || continue
        if [[ " $(state_get UID_HANDOVER) " == *" $s "* ]]; then
            warn "$s: switching to its own user (UID $expect) is pending — apply it: ./mediastack.sh up"
            drift=$((drift+1)); continue
        fi
        # docker's daemon locates the PID column via the ps TITLE row, so the
        # format must keep its headers; awk drops the title line
        uids=$(sudo docker top "$cn" -o uid,pid 2>/dev/null | awk 'NR>1{print $1}' | sort -u | tr '\n' ' ' || true)
        if [[ " $uids" == *" $expect "* ]]; then :; else
            d_fail "$s: no process runs as UID $expect (saw: ${uids:-none})" \
                "the image ignores PUID/PGID, so the app runs as another user and writes files it will later be locked out of" \
                "set user: \"\${$(uvar "$s")_UID}:\${MEDIA_GROUP_GID}\" on the service instead of PUID/PGID (docs/adding-a-service.md), then: ./mediastack.sh fix-perms $s && ./mediastack.sh up"
            drift=$((drift+1))
        fi
    done
    (( drift == 0 )) && ok "effective UIDs match the .env map"
    qbittorrent_doctor_tun0
    deluge_doctor_tun0
    transmission_doctor_bind

}

# doctor runs these in order; adding a section = append here + define
# _doctor_<name>: one registry, no second list to sync.
_doctor_upstream() { # mediastack itself against its branch (SCRIPT_UPDATES): behind is a warning — the stack runs; ops hears it from the update run
    hr "doctor: mediastack itself"
    script_behind
    case $SB_STATE in
        off)     info "not checked against its branch (SCRIPT_UPDATES=off)" ;;
        current) ok "mediastack is current with $SB_UP ($SB_TIP)" ;;
        behind)  warn "mediastack is $SB_N commit(s) behind $SB_UP — upgrade: ./mediastack.sh upgrade"
                 sed 's/^/      /' <<<"$SB_LOG"; (( SB_N <= 5 )) || echo "      …and $(( SB_N - 5 )) more" ;;
        unknown) if (( DOCTOR_OFFLINE )); then info "mediastack could not check its branch$(doctor_offline_note)"
                 else warn "mediastack could not check its branch: $SB_WHY"; fi ;;
    esac
    (( SB_AHEAD == 0 )) || warn "this checkout has $SB_AHEAD commit(s) that $SB_UP does not — upgrade cannot fast-forward past them (git -C $SCRIPT_DIR log $SB_UP..HEAD)"
}

_doctor_accounts() { # the account model: no two services that do the same job, then the sign-in model's own checks (<svc>_doctor_accounts, its folder)
    hr "doctor: accounts"
    local s c seen=""
    for s in $(svc_enabled_managed); do
        for c in $(svc_conflicts "$s"); do
            [[ " $seen " == *" $c "* ]] && continue
            svc_enabled "$c" && d_fail "'$s' and '$c' are both enabled" "they do the same job two ways; users end up in two places" \
                "keep one: ./mediastack.sh disable $c   (or disable $s)"
        done
        seen+=" $s"
    done
    for s in $(svc_enabled_managed); do
        if declare -F "${s//-/_}_doctor_accounts" >/dev/null; then "${s//-/_}_doctor_accounts"; fi
    done
    return 0
}

DOCTOR_SECTIONS=(applied env environment containers held ports exposure permissions resources host temperature apphealth smart storage neighbours internet vpn_backups apps own runtime_audit log_errors accounts notify report ingress guard brand audit recycle libraries runs footprint upstream)

_doctor_applied() { # the code on disk is the version whose upgrade steps ran (lib/lifecycle.sh, applied_gap)
    hr "doctor: the version applied"
    local gap; gap=$(applied_gap)
    if [[ -n "$gap" ]]; then
        d_fail "$gap" "its .env is migrated, but its provisioning, generated files, up and wire have not run" "./mediastack.sh upgrade   (finishes it: a restore point, up, wire)"
    else ok "version applied: this code's upgrade steps ran"; fi
}

# What listens on every interface, on a host with an address the internet routes
# to. Without a domain the apps people sign in to listen on the LAN, and without
# the portal so do the gated tools — on purpose: the port is the way in. On a
# host with a public address it is the internet's way in, and Docker's published
# ports pass before ufw's rules see them (a code review, Dec 2026). The edge's
# 80 and 443 are meant for the internet; nothing else is.
host_public_addrs() { # this host's addresses the internet routes to, one a line (none: behind a router or a cloud's NAT)
    local fam addr a b
    while read -r _ _ fam addr _; do
        addr=${addr%/*}
        if [[ "$fam" == inet ]]; then
            IFS=. read -r a b _ _ <<<"$addr"
            (( a == 10 || a == 127 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 100 && b >= 64 && b <= 127) || (a == 169 && b == 254) )) && continue
        else
            [[ "${addr,,}" =~ ^[23][0-9a-f]{0,3}: ]] || continue   # global unicast (2000::/3); ULA, link-local out
        fi
        echo "$addr"
    done < <(ip -o addr show scope global 2>/dev/null)
}
exposed_ports() { # what the render publishes on every interface (but the edge's 80 and 443): "SVC PORT/PROTO" a line
    jq -r '.services | to_entries[] | .key as $s | (.value.labels["mediastack.zone"] // "") as $zone
        | (.value.ports // [])[] | select((.host_ip // "") | . == "" or . == "0.0.0.0" or . == "::")
        | select(($zone == "edge" and (.target == 80 or .target == 443)) | not)
        | "\($s) \(.published)/\(.protocol // "tcp")"' <<<"$RENDERED_JSON"
}
_doctor_exposure() {
    hr "doctor: exposure"
    local pub s port open=() dns=()
    render
    pub=$(host_public_addrs | paste -sd' ')
    if [[ -z "$pub" ]]; then ok "this host has no public address: what listens on every interface stays behind your router (or your cloud's NAT: its firewall decides)"; return 0; fi
    while read -r s port; do
        [[ -n "$s" ]] && svc_enabled "$s" || continue
        if [[ "$port" == 53/* ]]; then dns+=("$s $port"); else open+=("$s $port"); fi
    done < <(exposed_ports)
    if (( ${#open[@]} )); then
        d_fail "on a public address ($pub), these listen on every interface: ${open[*]}" \
            "anyone on the internet reaches them — Docker's published ports pass before ufw's rules" \
            "give the stack a domain (./mediastack.sh configure): the apps then listen on 127.0.0.1 behind the edge; the gated tools do once the portal runs. Or block the ports at your provider's firewall"
    fi
    if (( ${#dns[@]} )); then
        d_fail "on a public address ($pub), DNS answers on every interface: ${dns[*]}" \
            "an open resolver on the internet is used to flood others (DNS amplification), and answers your network's names to anyone" \
            "block port 53 from outside at your provider's firewall, or disable Pi-hole on this host"
    fi
    (( ${#open[@]} + ${#dns[@]} )) || ok "public address $pub: nothing but the edge's 80 and 443 listens on every interface"
}

_doctor_runs() { # runs that never finished (lib/runs.sh): a dropped SSH session, a reboot, a kill — what they did may be half done
    hr "doctor: runs"
    local f verb by started n=0
    # every verb's records pruned here, nightly by doctor's timer: a run prunes only its own
    ( RUNS_DIR=$(run_records_dir); [[ ! -d "$RUNS_DIR" ]] || run_prune )
    while IFS=$'\t' read -r f verb by started; do
        [[ -n "$f" ]] || continue
        warn "a run never finished: $verb (started $started, by $by) — what it did last: local/runs/${f##*/}"
        n=$((n + 1))
    done < <(run_unfinished 7)
    local rc step why
    while IFS=$'\t' read -r f verb by started rc step; do
        [[ -n "$f" ]] || continue
        case $rc in 129) why="its terminal hung up" ;; 130) why="Ctrl-C" ;; *) why="a reboot, a shutdown or a kill" ;; esac
        warn "a run was stopped part way: $verb (started $started, by $by) — exit $rc, $why${step:+, in \"$step\"}: what came after did not run — its record: local/runs/${f##*/}"
        n=$((n + 1))
    done < <(run_stopped 7)
    (( n )) || ok "every run of the last 7 days finished (local/runs/)"
    if [[ -n "$(rotate_inflight)" ]]; then
        d_fail "a rotation never finished: $(rotate_inflight) was in flight (local/rotate/journal)" \
            "that secret may be new in one place and old in another" \
            "./mediastack.sh restore --all --from $(rotate_journal_point), then: ./mediastack.sh rotate-secrets"
    fi
}

cmd_doctor() { # doctor [--scheduled] — the timer's run tells ops and succeeds: its problems are findings, not a failed run
    local scheduled=0; [[ "${1:-}" == --scheduled ]] && scheduled=1
    load_env; need_cmd jq; render
    # Sections are report-only: real problems are counted in D_FAILS, never
    # signalled by exit code. Under `set -e` a section whose last command is a
    # false `[[ ]] && warn` returns non-zero and would abort the whole audit at
    # a bare call, so the loop invokes every section non-fatally — in one
    # place, so a new section cannot forget it.
    local sec
    doctor_record_begin doctor "$@"
    c_inspect_all   # in the parent scope: a daemon failure dies here, not inside a section's $( )
    doctor_hung_probe   # a folder of the stack's that does not answer: every check after skips it, never waits on it
    if [[ -n "$(stack_down_since)" ]]; then
        warn "the stack was stopped with 'down' ($(stack_down_since)): its containers are absent on purpose and scheduled jobs are paused — ./mediastack.sh up resumes both"
    fi
    if leak_gate_closed; then   # one finding for the whole consequence: the members and their callers are attributed below
        d_fail "the leak gate stopped the VPN group ($(state_get "$LEAK_GATE")) — downloads are off" \
            "a leak-test proved a problem; gluetun stays up for inspection, and the services that call the group log errors until it reopens" \
            "./mediastack.sh leak-test   (find it), fix it, then: ./mediastack.sh up"
    fi
    # the night's run reads each app's log first: ops hears what is new or back (lib/logerrors.sh), the section below shows it
    if (( scheduled )); then logerr_run || warn "log errors: tonight's read failed — tried again tomorrow"; fi
    for sec in "${DOCTOR_SECTIONS[@]}"; do "_doctor_$sec" || true; done
    echo
    DOCTOR_SECTION=ops
    doctor_tell_ops
    doctor_record_write true
    if (( D_FAILS )); then
        fail "doctor: $D_FAILS problem(s) — fixes listed above."
        (( scheduled )) || exit 1
    else ok "doctor: all checks passed."; fi
}

cmd_fix_perms() {
    load_env
    local targets s uid label root
    [[ -z "${1:-}" ]] || svc_exists "$1" || die "fix-perms: no such service '$1' (./mediastack.sh list names them)"
    targets="${1:-$(svc_managed)}"
    for s in $targets; do
        uid=$(env_get "$(uvar "$s")_UID")
        if [[ -z "$uid" ]]; then [[ -z "${1:-}" ]] || info "$s: no UID in .env — it runs as no user of its own, nothing to repair"; continue; fi
        # every per-service folder provision creates: config, cache, transcode
        for label in config:CONFIG_ROOT cache:CACHE_ROOT transcode:TRANSCODE_ROOT; do
            [[ $(svc_label "$s" "mediastack.${label%%:*}") == "true" ]] || continue
            root=$(env_get "${label#*:}"); [[ -d "$root/$s" ]] || continue
            sudo chown -R "$uid:mediacenter" "$root/$s"
            ok "$s: $root/$s -> $uid:mediacenter"
        done
    done
}
