# shellcheck shell=bash
# lib/apphealth.sh — each app's own health over time (docs/design-host-health.md,
# "Each app"). One sample of every running app's CPU, memory and processes
# every 15 minutes, taken by the 5-minute check's timer (no timer of its own),
# kept 48 hours; each app's folders sized once a day by doctor, kept 30 days.
# doctor judges them: growth with no levelling off by scripts/drift-report.sh
# (the soak runs' judge — a sawtooth and a start-up pass, a leak fails), a CPU
# held near a full core for hours, and who holds the memory. The report carries
# the latest sample. Read-only on the apps; local/apphealth/ alone is written.
# Sourced by the entrypoint; relies on lib/common.sh, the c_* inspect helpers,
# svc_* and state_*.

APPHEALTH_DIR="$LOCAL_DIR/apphealth"
APPHEALTH_SAMPLES="$APPHEALTH_DIR/samples.tsv"   # EPOCH TAB SERIES TAB VALUE TAB LIMIT: cpu/<svc> (% of one core), mem/<svc> (bytes), pids/<svc>, run/<svc> (when its container started: growth is judged within one run)
APPHEALTH_DISK="$APPHEALTH_DIR/disk.tsv"         # EPOCH TAB disk/<svc>/<config|cache> TAB BYTES TAB -
APPHEALTH_EVERY=840            # seconds between samples: every third 5-minute run (a run a little late still takes one)
APPHEALTH_KEEP=172800          # 48 h of samples
APPHEALTH_DISK_EVERY=72000     # a folder sizing at most every 20 h: once a day with the 06:00 doctor, more often never
APPHEALTH_DISK_KEEP=2592000    # 30 days of sizes
APPHEALTH_CPU_PCT=90           # a CPU held at or above this share of one core...
APPHEALTH_CPU_HOURS=3          # ...for this long is a finding: longer than a film's transcode, shorter than a stuck night

apphealth_bytes() { # apphealth_bytes "512.3MiB" -> bytes ("" when unreadable)
    awk -v s="$1" 'BEGIN {
        if (match(s, /^[0-9.]+/) == 0) exit
        n = substr(s, 1, RLENGTH); u = substr(s, RLENGTH + 1)
        m["B"] = 1; m["kB"] = 1000; m["KB"] = 1000; m["MB"] = 1000000; m["GB"] = 1000000000; m["TB"] = 1000000000000
        m["KiB"] = 1024; m["MiB"] = 1048576; m["GiB"] = 1073741824; m["TiB"] = 1099511627776
        if (!(u in m)) exit
        printf "%.0f\n", n * m[u] }'
}

apphealth_append() { # apphealth_append FILE KEEP-SECONDS < rows — the rows added, anything older than KEEP dropped, written whole
    local f=$1 keep=$2 tmp
    install -d -m 755 "$APPHEALTH_DIR"; repo_owned "$APPHEALTH_DIR"
    tmp=$(mktemp "$APPHEALTH_DIR/.tmp.XXXXXX")
    { [[ ! -r "$f" ]] || cat "$f"; cat; } | awk -F'\t' -v cut=$(( EPOCHSECONDS - keep )) 'NF >= 3 && $1 ~ /^[0-9]+$/ && $1 >= cut' > "$tmp"
    mv -f "$tmp" "$f"; repo_owned "$f"
}

apphealth_stats() { # apphealth_stats CONTAINER... -> NAME TAB CPU% TAB MEMUSAGE TAB PIDS, one line each (Docker's one sample)
    sudo docker stats --no-stream --format '{{.Name}}	{{.CPUPerc}}	{{.MemUsage}}	{{.PIDs}}' "$@" 2>/dev/null
}

health_sample() { # the 5-minute check: a sample of every running app, at most every APPHEALTH_EVERY seconds
    local last s c line name cpu mem pids lim st rows="" now=$EPOCHSECONDS
    local -A svc_of=()
    last=$(state_get apphealth-at); [[ "$last" =~ ^[0-9]+$ ]] || last=0
    (( now - last >= APPHEALTH_EVERY )) || return 0
    c_inspect_all
    # shellcheck disable=SC2046  # a word list of services
    for s in $(svc_shard $(svc_enabled_managed)); do
        c=$(svc_cname "$s"); [[ "$(c_state "$c")" == running ]] && svc_of[$c]=$s
    done
    (( ${#svc_of[@]} )) || return 0
    while IFS=$'\t' read -r name cpu mem pids; do
        [[ -n "$name" ]] || continue
        s=${svc_of[$name]:-}; [[ -n "$s" ]] || continue
        cpu=${cpu%\%}; mem=$(apphealth_bytes "${mem%% /*}")
        lim=$(c_get "$name" '.HostConfig.Memory'); [[ "$lim" =~ ^[1-9][0-9]*$ ]] || lim=-
        st=$(date -d "$(c_get "$name" '.State.StartedAt')" +%s 2>/dev/null || true)
        [[ "$st" =~ ^[0-9]+$ ]] && rows+="$now"$'\t'"run/$s"$'\t'"$st"$'\t-\n'
        [[ "$cpu" =~ ^[0-9]+(\.[0-9]+)?$ ]] && rows+="$now"$'\t'"cpu/$s"$'\t'"$cpu"$'\t-\n'
        [[ "$mem" =~ ^[0-9]+$ ]] && rows+="$now"$'\t'"mem/$s"$'\t'"$mem"$'\t'"$lim"$'\n'
        [[ "$pids" =~ ^[0-9]+$ ]] && rows+="$now"$'\t'"pids/$s"$'\t'"$pids"$'\t-\n'
    done < <(apphealth_stats "${!svc_of[@]}")
    [[ -n "$rows" ]] || return 0   # Docker answered nothing: the next run tries again
    printf '%s' "$rows" | apphealth_append "$APPHEALTH_SAMPLES" "$APPHEALTH_KEEP"
    state_set apphealth-at "$now"
}

apphealth_disk_sample() { # doctor: each app's config and cache folders sized, at most every APPHEALTH_DISK_EVERY seconds
    local last s root kind sz rows="" now=$EPOCHSECONDS
    last=$(state_get apphealth-disk-at); [[ "$last" =~ ^[0-9]+$ ]] || last=0
    (( now - last >= APPHEALTH_DISK_EVERY )) || return 0
    for s in $(svc_enabled_managed); do
        for kind in config cache; do
            [[ "$(svc_label "$s" "mediastack.$kind")" == true ]] || continue
            root=$(env_get "${kind^^}_ROOT")/$s; sudo test -d "$root" || continue
            # transcodes are not the app's: a stream's segments come and go
            sz=$(sudo timeout 60 du -sb --exclude=data/transcodes "$root" 2>/dev/null | cut -f1) || sz=""
            [[ "$sz" =~ ^[0-9]+$ ]] && rows+="$now"$'\t'"disk/$s/$kind"$'\t'"$sz"$'\t-\n'
        done
    done
    [[ -n "$rows" ]] || return 0
    printf '%s' "$rows" | apphealth_append "$APPHEALTH_DISK" "$APPHEALTH_DISK_KEEP"
    state_set apphealth-disk-at "$now"
}

apphealth_human() { awk -v x="$1" 'BEGIN { if (x >= 1073741824) printf "%.1fG", x / 1073741824; else if (x >= 1048576) printf "%.0fM", x / 1048576; else printf "%.0fK", x / 1024 }'; }

apphealth_cpu_held() { # stdin: samples -> SVC TAB NOW% for each app at or above APPHEALTH_CPU_PCT in every sample of the last APPHEALTH_CPU_HOURS hours (the span covered)
    awk -F'\t' -v now="$EPOCHSECONDS" -v hrs="$APPHEALTH_CPU_HOURS" -v pct="$APPHEALTH_CPU_PCT" '
        index($2, "cpu/") == 1 && $1 >= now - hrs * 3600 {
            s = substr($2, 5); n[s]++; if ($3 + 0 < pct) low[s] = 1
            if (!(s in first) || $1 < first[s]) first[s] = $1
            if (!(s in last) || $1 >= last[s]) { last[s] = $1; cur[s] = $3 }
        }
        END { for (s in n) if (!(s in low) && last[s] - first[s] >= (hrs - 0.5) * 3600) printf "%s\t%.0f\n", s, cur[s] }' | sort
}

apphealth_latest() { # stdin: samples -> SVC TAB CPU TAB MEM TAB PIDS TAB LIMIT TAB EPOCH, each app's newest sample
    awk -F'\t' '{ split($2, k, "/"); s = k[2]; if ($1 >= t[s]) { if ($1 > t[s]) { c[s] = "-"; m[s] = "-"; p[s] = "-"; l[s] = "-" } t[s] = $1
                  if (k[1] == "cpu") c[s] = $3; else if (k[1] == "mem") { m[s] = $3; l[s] = $4 } else if (k[1] == "pids") p[s] = $3 } }
         END { for (s in t) printf "%s\t%s\t%s\t%s\t%s\t%s\n", s, c[s], m[s], p[s], l[s], t[s] }' | sort
}

apphealth_judge() { # apphealth_judge SAMPLES DISK — doctor's findings on them
    local samples=$1 disk=$2 line s what rest top
    if [[ ! -s "$samples" ]]; then
        info "no samples of the apps yet — the 5-minute check takes one every 15 minutes (its timer: ./mediastack.sh up)"; return 0
    fi
    # growth with no levelling off: memory and processes within one run of the container (judged from 12 h: the
    # nightly backup restarts every app, and a restart drops both — judged across runs, an app that stepped up
    # from idle to busy read as a leak: six on the test box, Dec 2026), the folders over 30 days (from 5 days)
    while IFS= read -r line; do
        [[ "$line" == "FAIL "* ]] || continue
        line=${line#FAIL }; what=${line%%:*}; rest=${line#*: }; s=${what#*/}; s=${s%%/*}
        case "$what" in
            mem/*)  d_fail "$s: its memory keeps growing — $rest" "a leak: it ends when the host runs out, or its own limit kills it mid-use" \
                        "sudo docker restart $(svc_cname "$s")   # frees it now; growing again: ./mediastack.sh logs $s, and tell its maintainers" ;;   # gate-ok: a command shown, not run. cache-ok: the same
            pids/*) d_fail "$s: its processes keep growing — $rest" "processes started and never reaped: past the host's limit, nothing new starts" \
                        "sudo docker restart $(svc_cname "$s")   # then ./mediastack.sh logs $s for what it keeps starting" ;;   # gate-ok: a command shown, not run. cache-ok: the same
        esac
    done < <({ "$SCRIPT_DIR/scripts/drift-report.sh" --min-span 12 --horizon 7 --rate 5 --runs --only mem/ "$samples"
               "$SCRIPT_DIR/scripts/drift-report.sh" --min-span 12 --horizon 7 --rate 5 --runs --only pids/ "$samples"; } 2>/dev/null || true)
    if [[ -s "$disk" ]]; then
        while IFS= read -r line; do
            [[ "$line" == "FAIL "* ]] || continue
            line=${line#FAIL }; what=${line%%:*}; rest=${line#*: }
            s=${what#disk/}; warn "${s%/*}: its ${s#*/} folder keeps growing — $rest (doctor's disk check names the filesystem when it runs low)"
        done < <("$SCRIPT_DIR/scripts/drift-report.sh" --min-span 120 --horizon 30 --rate 5 "$disk" 2>/dev/null || true)
    fi
    while IFS=$'\t' read -r s line; do
        [[ -n "$s" ]] || continue
        d_fail "$s: above ${APPHEALTH_CPU_PCT}% of a CPU core for the last ${APPHEALTH_CPU_HOURS} hours (now ${line}%)" \
            "longer than any film's transcode: a scan stuck in a loop, or a job that never ends — everything else on the host waits behind it" \
            "./mediastack.sh logs $s   # what it is doing; then: sudo docker restart $(svc_cname "$s")"   # gate-ok: a command shown, not run. cache-ok: the same
    done < <(apphealth_cpu_held < "$samples")
    # who holds the memory, newest sample: said always, so a "memory low" above has its names
    top=$(apphealth_latest < "$samples" | awk -F'\t' '$3 ~ /^[0-9]+$/' | sort -t$'\t' -k3,3nr | awk -F'\t' 'NR <= 3' | \
          while IFS=$'\t' read -r s _ line _; do printf '%s %s, ' "$s" "$(apphealth_human "$line")"; done)
    [[ -z "$top" ]] || info "most memory now: ${top%, }"
    ok "apps' CPU, memory and processes judged over the last 48 hours ($(awk -F'\t' '!seen[$1]++' "$samples" | wc -l) samples)"
}

_doctor_apphealth() {
    hr "doctor: each app's health"
    apphealth_disk_sample
    apphealth_judge "$APPHEALTH_SAMPLES" "$APPHEALTH_DISK"
}

report_sec_app_health() { # each app's newest sample — the numbers, never a judgement (doctor's section has those)
    local rows="" s cpu mem pids lim at newest=0
    [[ -s "$APPHEALTH_SAMPLES" ]] || { report_unavailable samples "none yet: the 5-minute check takes one every 15 minutes"; return 0; }
    while IFS=$'\t' read -r s cpu mem pids lim at; do
        (( at > newest )) && newest=$at
        rows+=$(jq -cn --arg n "$s" --arg c "$cpu" --arg m "$mem" --arg p "$pids" --arg l "$lim" '
            def num: if . == "-" then null else tonumber? // null end;
            {name: $n, cpu_pct: ($c | num), memory_bytes: ($m | num), pids: ($p | num), memory_limit_bytes: ($l | num)}')$'\n'
    done < <(apphealth_latest < "$APPHEALTH_SAMPLES")
    jq -cs --arg at "$(date -u -d "@$newest" +%Y-%m-%dT%H:%M:%SZ)" '{observed_at: $at, source: "samples", status: "ok", items: .}' <<<"$rows"
}
