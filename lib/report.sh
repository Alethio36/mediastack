# shellcheck shell=bash
# lib/report.sh — the report: a machine-readable status of this install
# (docs/design-report.md), pushed to REPORT_URL as JSON — a report on
# REPORT_SCHEDULE, every ops alert as an event — and the same numbers in
# Prometheus's text format in local/metrics.prom. The heartbeat is its own
# script (lib/report-heartbeat.sh): it runs none of this.
#
# Read-only, and cheap by rule: it never takes the stack's lock, never wakes a
# sleeping disk (SMART from doctor's last reading, space from statfs), and
# carries its own assembly time. Built from an allowlist — every field written
# by name; nothing copies .env, compose files or the apps' settings — and it
# names no host, address, serial or disk path. One way: nothing a receiver
# answers changes what the stack does.

REPORT_SCHEMA_ID="mediastack.report/1-draft"   # frozen as mediastack.report/1 at promote
REPORT_MAX_BYTES=65536
REPORT_BUDGET_MS=20000      # what a report may take to assemble (scripts/test-report.sh holds it)
REPORT_FAILS_WARN=3         # sends failed in a row before doctor warns
REPORT_SEND_TIMEOUT=10      # seconds a POST may take
REPORT_UNIT=mediastack-report
REPORT_HB_UNIT=mediastack-heartbeat
REPORT_HWMON=/sys/class/hwmon   # the kernel's sensors (a test points it at its own)
REPORT_STALE_RUNS=3         # a report or heartbeat last tried more than this many of its intervals ago: stopped
REPORT_LABEL_MAX=64         # bytes: the one free text the minimal report keeps

report_bytes() { local LC_ALL=C; echo "${#1}"; }   # report_bytes TEXT -> its size in bytes (under a UTF-8 locale ${#} counts characters)
report_label_problem() { # -> why REPORT_LABEL cannot be sent ("" when fine)
    local n; n=$(report_bytes "$(env_get REPORT_LABEL)")
    (( n <= REPORT_LABEL_MAX )) || echo "REPORT_LABEL is $n bytes — $REPORT_LABEL_MAX at most (it rides in every payload)"
}

report_on()        { [[ -n "$(env_get REPORT_URL)" ]]; }
report_token_file() { echo "$LOCAL_DIR/report-token"; }
report_json_file()  { echo "$LOCAL_DIR/report.json"; }
report_prom_file()  { echo "$LOCAL_DIR/metrics.prom"; }

report_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# A time with its offset, in UTC: date reads the offset; jq's strptime parses
# one and then ignores it, every time hours off by the stack's (the matrix's
# box: 8 — found 16 Dec 2026). ps's start times have no offset: local, as read.
report_utc() { [[ -n "$1" ]] && date -u -d "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true; }   # report_utc TIME -> UTC, "" when empty or unreadable

report_id() { # this install's report identity: a random UUID made once (never the host's name or address)
    local f="$LOCAL_DIR/report-id"
    if [[ ! -s "$f" ]]; then
        mkdir -p "$LOCAL_DIR" && repo_owned "$LOCAL_DIR"
        ( umask 077; cat /proc/sys/kernel/random/uuid > "$f" ) || die "report: cannot write $f"
        repo_owned "$f" 2>/dev/null || true
    fi
    cat "$f"
}

report_epoch() { # this install's counting epoch: a random UUID made when its counters start — a counter back at 1
    # under a new epoch is a restart (a restored or re-identified install), never a replay. The heartbeat makes it the same way
    local f="$STATE_DIR/report-epoch" t
    if [[ ! -s "$f" ]]; then
        mkdir -p "$STATE_DIR" && repo_owned "$STATE_DIR"
        t=$(mktemp "$f.XXXXXX") || die "report: cannot write in $STATE_DIR"
        cat /proc/sys/kernel/random/uuid > "$t"
        ln "$t" "$f" 2>/dev/null || true   # the first writer wins: a heartbeat at the same moment makes the same choice
        rm -f "$t"; repo_owned "$f" 2>/dev/null || true
    fi
    cat "$f"
}
report_counters_reset() { rm -f "$STATE_DIR"/report-seq-* "$STATE_DIR/report-epoch"; }   # the counters start again, under a new epoch

report_seq_next() { # report_seq_next KIND -> the next number of that kind (kept across reboots; a gap is a missed payload)
    local f="$STATE_DIR/report-seq-$1" n
    mkdir -p "$STATE_DIR" && repo_owned "$STATE_DIR"
    {
        flock 7
        n=$(cat "$f" 2>/dev/null || true); [[ "$n" =~ ^[0-9]+$ ]] || n=0
        n=$((n + 1)); echo "$n" > "$f.tmp" && mv -f "$f.tmp" "$f"
        echo "$n"
    } 7>>"$f.lock"
    repo_owned "$f" "$f.lock" 2>/dev/null || true
}

report_url_problem() { # report_url_problem URL -> why it is refused ("" when fine): plain http only to a private or tunnel address
    local u="$1" host a b
    case "$u" in
        https://?*) return 0 ;;
        http://?*) ;;
        *) echo "REPORT_URL must start with https:// (or http:// to a private address): '$u'"; return 0 ;;
    esac
    host=${u#http://}; host=${host%%[/:]*}
    if [[ "$host" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        a=${BASH_REMATCH[1]} b=${BASH_REMATCH[2]}
        # RFC 1918, the CGNAT range tunnels use (100.64.0.0/10), loopback: the path is private or the tunnel encrypts it
        (( a == 10 || a == 127 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 100 && b >= 64 && b <= 127) )) && return 0
    fi
    echo "REPORT_URL is plain http:// to '$host' — over a public path anyone between could read and change it; use https://, or an address on your private network or tunnel"
}

# ---- the envelope ----
report_envelope() { # report_envelope KIND [unsent] -> the envelope every payload carries; unsent: no number taken (seq null)
    local seq=""; [[ "${2:-}" == unsent ]] || seq=$(report_seq_next "$1")
    jq -cn --arg schema "$REPORT_SCHEMA_ID" --arg kind "$1" --arg id "$(report_id)" --arg label "$(env_get REPORT_LABEL)" \
        --arg seq "$seq" --arg epoch "$(report_epoch)" --arg boot "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" --arg at "$(report_now)" \
        '{schema: $schema, kind: $kind, install_id: $id, label: (if $label == "" then null else $label end),
          seq: (if $seq == "" then null else ($seq | tonumber) end), seq_epoch: $epoch,
          boot_id: (if $boot == "" then null else $boot end), sent_at: $at}'
}

# ---- sections: each one JSON object with observed_at, source and status ----
report_unavailable() { # report_unavailable SOURCE REASON -> a section that could not be read
    jq -cn --arg src "$1" --arg why "$2" --arg at "$(report_now)" '{observed_at: $at, source: $src, status: "unavailable", reason: $why}'
}

report_sec_mediastack() {
    local commit branch upd=null
    commit=$(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null) || commit=""
    branch=$(git -C "$SCRIPT_DIR" branch --show-current 2>/dev/null) || branch=""
    # the update run's last answer (lib/lifecycle.sh): a tip ops was told of is an upgrade waiting — never a fetch here
    if [[ "$(env_get SCRIPT_UPDATES)" != off ]]; then
        if [[ -n "$(state_get script-check-failed)" ]]; then upd=null
        elif [[ -n "$(state_get script-behind-told)" ]]; then upd=true; else upd=false; fi
    fi
    jq -cn --arg at "$(report_now)" --arg c "$commit" --arg b "$branch" --arg s "$(env_get ENV_SCHEMA)" --argjson u "$upd" '
        {observed_at: $at, source: "live", status: "ok", channel: (if $b == "" then null else $b end),
         commit: (if $c == "" then null else $c end), env_schema: ($s | tonumber? // null), update_available: $u}'
}

report_cpu() { # -> "usage steal" in % since the last report (one boot), "null null" the first time
    local -a c; local total idle steal btime prev pt pi ps pb
    read -r -a c < <(awk '$1 == "cpu"' /proc/stat)
    total=0; for v in "${c[@]:1:8}"; do total=$(( total + v )); done
    idle=$(( c[4] + c[5] )); steal=${c[8]:-0}
    btime=$(hh_btime)
    prev=$(state_get report-cpu); read -r pb pt pi ps <<<"$prev"
    state_set report-cpu "$btime $total $idle $steal"
    if [[ -n "$pt" && "$pb" == "$btime" ]] && (( total > pt )); then
        awk -v t=$(( total - pt )) -v i=$(( idle - pi )) -v s=$(( steal - ps )) 'BEGIN { printf "%.1f %.1f\n", 100 * (t - i) / t, 100 * s / t }'
    else
        echo "null null"
    fi
}

report_hwmon_cpu() { # report_hwmon_cpu DIR NAME -> the millidegrees of the CPU reading this sensor chip gives, nothing when it has none
    local f v lab pkg="" tdie="" tctl="" first=""
    for f in "$1"/temp*_input; do
        v=$(cat "$f" 2>/dev/null) || continue
        [[ "$v" =~ ^-?[0-9]+$ ]] || continue
        [[ -n "$first" ]] || first=$v
        lab=$(cat "${f%_input}_label" 2>/dev/null) || lab=""
        case $lab in
            "Package id "*) if [[ -z "$pkg" ]] || (( v > pkg )); then pkg=$v; fi ;;   # the hottest socket
            Tdie) tdie=$v ;;
            Tctl) tctl=$v ;;
        esac
    done
    case $2 in
        coretemp) echo "$pkg" ;;
        # Tdie is the die's own; Tctl can carry an offset (early Ryzen); a chip with no labels has one reading
        k10temp|zenpower) echo "${tdie:-${tctl:-$first}}" ;;
        cpu_thermal) echo "$first" ;;
    esac
}
report_cpu_temp() { # -> "MILLIDEGREES SENSOR" from the CPU's own sensor (Intel's coretemp package, AMD's k10temp or
    # zenpower, a board's cpu_thermal), nothing when there is none (most VMs): never another chip's (a drive, the chipset)
    local d n v best="" src=""
    for d in "$REPORT_HWMON"/hwmon*; do
        n=$(cat "$d/name" 2>/dev/null) || continue
        case $n in coretemp|k10temp|zenpower|cpu_thermal) ;; *) continue ;; esac
        v=$(report_hwmon_cpu "$d" "$n")
        [[ -n "$v" ]] || continue
        if [[ -z "$best" ]] || (( v > best )); then best=$v; src=$n; fi
    done
    [[ -z "$best" ]] || echo "$best $src"
}

report_sec_host() {
    local usage steal load1 load5 load15 mt ma st sf psi temp ctemp="" csrc="" thr thr_ms units oom os
    read -r usage steal < <(report_cpu)
    read -r load1 load5 load15 _ < /proc/loadavg
    mt=$(awk '$1 == "MemTotal:" { print $2 * 1024 }' /proc/meminfo); ma=$(awk '$1 == "MemAvailable:" { print $2 * 1024 }' /proc/meminfo)
    st=$(awk '$1 == "SwapTotal:" { print $2 }' /proc/meminfo); sf=$(awk '$1 == "SwapFree:" { print $2 }' /proc/meminfo)
    psi=$(awk '$1 == "some" { sub("avg10=", "", $2); print $2 }' "$HH_PROC/pressure/memory" 2>/dev/null) || psi=""
    temp=$(cat "$REPORT_HWMON"/hwmon*/temp*_input 2>/dev/null | sort -n | tail -1) || temp=""
    read -r ctemp csrc < <(report_cpu_temp) || true
    thr=$(cat /sys/devices/system/cpu/cpu*/thermal_throttle/core_throttle_count 2>/dev/null | awk '{ s += $1 } END { if (NR) print s }') || thr=""
    # the time throttled: Intel's kernels only — elsewhere null, never 0
    thr_ms=$(cat /sys/devices/system/cpu/cpu*/thermal_throttle/core_throttle_total_time_ms 2>/dev/null | awk '{ s += $1 } END { if (NR) print s }') || thr_ms=""
    units=$(host_failed_units | grep -c . || true)
    oom=$(awk '$1 == "oom_kill" { print $2 }' /proc/vmstat 2>/dev/null) || oom=""
    os=$(. /etc/os-release 2>/dev/null && echo "${ID:-} ${VERSION_ID:-}") || os=""
    jq -cn --arg at "$(report_now)" --arg os "$os" --arg k "$(uname -r)" --arg up "$(cut -d' ' -f1 /proc/uptime)" \
        --arg cores "$(nproc)" --arg u "$usage" --arg st "$steal" --arg l1 "$load1" --arg l5 "$load5" --arg l15 "$load15" \
        --arg thr "$thr" --arg thrms "$thr_ms" --arg mt "$mt" --arg ma "$ma" --arg sw "$st" --arg swf "$sf" --arg psi "$psi" \
        --arg temp "$temp" --arg ctemp "$ctemp" --arg csrc "$csrc" --arg units "$units" --arg oom "$oom" '
        def num: if . == "" or . == "null" then null else tonumber end;
        {observed_at: $at, source: "live",
         status: (if ($units | num) > 0 then "warn" else "ok" end),
         os: (if $os == " " or $os == "" then null else $os end), kernel: $k, uptime_s: ($up | num | floor),
         cpu: {cores: ($cores | num), usage_pct: ($u | num), steal_pct: ($st | num),
               load_1m: ($l1 | num), load_5m: ($l5 | num), load_15m: ($l15 | num),
               throttle_events: ($thr | num), throttle_time_ms: ($thrms | num)},
         memory: {total_bytes: ($mt | num), available_bytes: ($ma | num), pressure_avg10: ($psi | num),
                  swap_used_pct: (if ($sw | num) == null or ($sw | num) == 0 then null
                                  else (((($sw | num) - ($swf | num)) * 1000 / ($sw | num)) | round / 10) end)},
         temperature_c: {max: (if $temp == "" then null else (($temp | tonumber) / 1000 | round) end),
                         cpu: (if $ctemp == "" then null else (($ctemp | tonumber) / 1000 | round) end),
                         cpu_sensor: (if $csrc == "" then null else $csrc end)},
         failed_units: ($units | num), oom_kills_boot: ($oom | num)}'
}

report_sec_storage() {
    local label path real mounted ro size used avail rows="" line
    while IFS=$'\t' read -r label path; do
        [[ "$label" == "this folder" || "$label" == "Docker's data" ]] && continue
        mounted=false ro=null size="" used="" avail=""
        # a share that does not answer is not mounted for the report: resolving it (realpath -m reads each folder) or a look at it would wait
        real=""; ! path_answers "$path" || real=$(realpath -m "$path")
        # timeout: a hung network share must not hang the report
        if [[ -n "$real" ]] && line=$(timeout 5 df -B1 --output=size,used,avail "$real" 2>/dev/null | tail -1) && [[ -d "$real" ]]; then
            mounted=true; read -r size used avail <<<"$line"
            if [[ ",$(host_mount_opts "$real")," == *,ro,* ]]; then ro=true; else ro=false; fi
        fi
        # a root with an expected share (<ROOT>_SOURCE) is mounted only from it (require_mounts' rule)
        if [[ "$mounted" == true && "$label" == *_ROOT && -n "$(env_get "${label}_SOURCE")" ]]; then
            [[ "$(timeout 5 findmnt -rn -o SOURCE --target "$real" 2>/dev/null)" == "$(env_get "${label}_SOURCE")" ]] || mounted=false
        fi
        rows+=$(jq -cn --arg r "$label" --arg m "$mounted" --argjson ro "$ro" --arg s "$size" --arg u "$used" --arg a "$avail" '
            def num: if . == "" then null else tonumber end;
            {root: ($r | ascii_downcase | sub("_root$"; "") | gsub("[^a-z0-9]+"; "-") | sub("^-|-$"; "")),
             expected: true, mounted: ($m == "true"), read_only: $ro, total_bytes: ($s | num), used_bytes: ($u | num),
             available_bytes: ($a | num),
             used_pct: (if ($s | num) > 0 then (($u | num) * 1000 / ($s | num) | round / 10) else null end)}')$'\n'
    done < <(disk_targets)
    jq -cs --arg at "$(report_now)" '{observed_at: $at, source: "live",
        status: (if any(.[]; .mounted == false or .read_only == true) then "fail" else "ok" end), roots: .}' <<<"$rows"
}

report_doctor_latest() { local f; f=$(doctor_latest); [[ -r "$f" ]] && cat "$f"; }   # doctor's last record, "" when none

report_sec_smart() { # from doctor's last reading — never a new one (that would wake a sleeping disk)
    local rec; rec=$(report_doctor_latest)
    if ! smart_on; then jq -cn --arg at "$(report_now)" '{observed_at: $at, source: "doctor", status: "ok", enabled: false, disks: []}'; return; fi
    [[ -n "$rec" ]] || { report_unavailable doctor "doctor has not run yet"; return; }
    local k cov keys rows="" n=0 pos total done_at
    keys=$(jq -r '.metrics // {} | keys[] | select(startswith("smart.")) | split(".")[1]' <<<"$rec" | sort -u)
    for k in $keys; do
        n=$((n + 1)); cov=""
        read -r _ pos total _ done_at <<<"$(state_get "smart-$k")"   # cycle start, position, total, pending, done
        [[ "$total" =~ ^[0-9]+$ ]] && (( total > 0 )) && cov=$(( pos * 100 / total > 100 ? 100 : pos * 100 / total ))
        [[ "$done_at" =~ ^[0-9]+$ ]] && cov=100
        rows+=$(jq -c --arg k "$k" --arg d "disk$n" --arg cov "$cov" --arg short "$(state_get "smart-$k-short")" '
            .metrics as $m | def v($c): ($m["smart.\($k).\($c)"] // null);
            def num($c): (v($c) | if . == null then null else tonumber end);
            {disk: $d, verdict: (if v("passed") == "true" then "passed" elif v("passed") == "false" then "failing" else null end),
             temperature_c: num("temp"), reallocated: num("realloc"), pending: num("pending"),
             offline_uncorrectable: num("offline"), crc_errors: num("crc"), media_errors: num("media"),
             grown_defects: num("grown"), wear_pct: num("wear"),
             last_short_test_at: (if $short == "" then null else ($short | tonumber | todate) end),
             long_test_coverage_pct: (if $cov == "" then null else ($cov | tonumber) end)}' <<<"$rec")$'\n'
    done
    jq -cs --arg at "$(report_utc "$(jq -r '.finished // empty' <<<"$rec")")" '
        {observed_at: (if $at == "" then null else $at end),
         source: "doctor", enabled: true,
         status: (if any(.[]; .verdict == "failing") then "fail"
                  elif any(.[]; (.reallocated // 0) + (.pending // 0) + (.offline_uncorrectable // 0) + (.media_errors // 0) > 0) then "warn"
                  else "ok" end),
         disks: .}' <<<"$rows"
}

report_sec_containers() { # every container the stack expects, found or not
    local s c rows="" st he rs mem lim stats
    stats=$(host_mem_stats 2>/dev/null || true)   # NAME<TAB>MEMPERC<TAB>USAGE
    for s in $(svc_all); do
        svc_enabled "$s" || continue
        c=$(svc_cname "$s"); st=$(c_state "$c"); he=$(c_health "$c"); rs=$(c_restarts "$c")
        lim=$(c_get "$c" '.HostConfig.Memory'); mem=$(awk -F '\t' -v n="$c" '$1 == n { print $3 }' <<<"$stats" | sed 's#/.*##; s/ //g')
        rows+=$(jq -cn --arg n "$c" --arg st "$st" --arg he "$he" --arg rs "$rs" --arg img "$(c_get "$c" '.Config.Image')" \
            --arg mem "$mem" --arg lim "$lim" '
            def bytes: if . == "" then null else
                (capture("^(?<n>[0-9.]+)(?<u>[A-Za-z]*)$") // null) as $p
                | if $p == null then null else ($p.n | tonumber) * ({"B": 1, "KiB": 1024, "MiB": 1048576, "GiB": 1073741824, "kB": 1000, "MB": 1000000, "GB": 1000000000}[$p.u] // 1) | floor end end;
            {name: $n, state: (if $st == "absent" then "missing" else $st end),
             health: (if $he == "-" or $he == "" then null else $he end), restarts: ($rs | tonumber? // null),
             image: (if $img == "" then null else $img end), memory_bytes: ($mem | bytes),
             memory_limit_bytes: (if $lim == "" or $lim == "0" then null else ($lim | tonumber) end)}')$'\n'
    done
    jq -cs --arg at "$(report_now)" '{observed_at: $at, source: "live",
        status: (if any(.[]; .state != "running") or any(.[]; .health == "unhealthy") then "fail"
                 elif any(.[]; .health == "starting") then "warn" else "ok" end),
        total: length, running: ([.[] | select(.state == "running")] | length),
        unhealthy: ([.[] | select(.health == "unhealthy")] | length), missing: ([.[] | select(.state == "missing")] | length),
        items: .}' <<<"$rows"
}

REPORT_EDGE_WAIT=5   # seconds a probe through the edge may take
report_edge_hosts() { # -> "SERVICE<TAB>HOST" of each enabled app with a route through Traefik (its generated routes), none without one
    local f; f=$(edge_routes_file)
    [[ -r "$f" ]] && svc_enabled traefik || return 0
    jq -r '.http.routers // {} | to_entries[] | select(.value.rule | test("^Host\\(`[^`]+`\\)")) | "\(.key)\t\(.value.rule | capture("^Host\\(`(?<h>[^`]+)`\\)").h)"' "$f" 2>/dev/null || true
}
report_edge_probe() { # report_edge_probe DIR SERVICE HOST — one probe through the edge, its outcome in DIR/SERVICE
    local r; r=$(curl -sS -o /dev/null -w '%{http_code} %{time_total}' --max-time "$REPORT_EDGE_WAIT" "https://$3/" 2>/dev/null) || r="000 0"   # curl-ok: a public URL, no secret
    echo "$r" > "$1/$2"
}
report_sec_applications() { # each app's own healthcheck — a running container is not an answering app — and the probe through the edge
    local s c he rows="" d edge r rname host
    # every app's probe at once: one slow name is REPORT_EDGE_WAIT, never that times each
    d=$(mktemp -d)
    while IFS=$'\t' read -r rname host; do
        [[ -n "$rname" ]] && report_edge_probe "$d" "$rname" "$host" &
    done < <(report_edge_hosts)
    wait
    for s in $(svc_all); do
        svc_enabled "$s" || continue
        c=$(svc_cname "$s"); he=$(c_health "$c")
        edge=null; rname=$(edge_router_name "$s")
        if [[ -r "$d/$rname" ]]; then
            read -r r host < "$d/$rname"
            # its name's first label only: the household's domain stays at home
            edge=$(jq -cn --arg sub "$(svc_subdomain "$s")" --arg c "$r" --arg t "$host" \
                '{host: $sub, http: ($c | tonumber), answered: ($c != "000" and ($c | tonumber) < 500), ms: (($t | tonumber) * 1000 | round)}')
        fi
        rows+=$(jq -cn --arg s "$s" --arg he "$he" --arg st "$(c_state "$c")" --argjson edge "$edge" '
            {name: $s, healthcheck: (if $he == "-" or $he == "" then null else $he end),
             answering: (if $st != "running" then false elif $he == "healthy" then true elif $he == "unhealthy" then false else null end),
             edge: $edge}')$'\n'
    done
    rm -rf "$d"
    jq -cs --arg at "$(report_now)" '{observed_at: $at, source: "live",
        status: (if any(.[]; .answering == false) then "fail" elif any(.[]; .edge != null and .edge.answered == false) then "warn" else "ok" end), items: .}' <<<"$rows"
}

report_redact_lines() { # stdin -> stdout through support's redaction (this host's names, addresses, serials)
    local in out counts; in=$(mktemp); out=$(mktemp); counts=$(mktemp)
    cat > "$in"
    if support_redact "$in" "$out" "$counts" 2>/dev/null; then cat "$out"; else rm -f "$in" "$out" "$counts"; return 1; fi
    rm -f "$in" "$out" "$counts"
}

report_sec_doctor() {
    local rec msgs; rec=$(report_doctor_latest)
    [[ -n "$rec" ]] || { report_unavailable doctor "doctor has not run yet"; return; }
    # messages are for people: redacted as support's are, one per line (a message's own newlines are kept as \n by jq)
    msgs=$(jq -c '[.checks[] | select(.status == "fail" or .status == "warn")] | .[:60][] | .message' <<<"$rec" | report_redact_lines) \
        || { report_unavailable doctor "doctor's messages could not be redacted"; return; }
    jq -c --slurpfile m <(jq -s . <<<"${msgs:-}") --arg at "$(report_utc "$(jq -r '.finished // empty' <<<"$rec")")" '
        {observed_at: $at, source: "doctor",
         status: (if .fails > 0 then "fail" elif .counts.warn > 0 then "warn" else "ok" end),
         complete: .complete, counts: .counts,
         findings: ([.checks[] | select(.status == "fail" or .status == "warn")] | .[:60]
                    | to_entries | map({status: .value.status, section: .value.section, message: $m[0][.key]}))}' <<<"$rec"
}

report_sec_updates() {
    local up sec reboot=false newest
    # what apt knows now (its lists as the last update left them): no download here
    up=$(apt list --upgradable 2>/dev/null | grep -c '/' || true)
    sec=$(apt list --upgradable 2>/dev/null | grep -c -- '-security' || true)
    [[ -e /run/reboot-required ]] && reboot=true
    newest=$(find /boot -maxdepth 1 -name 'vmlinuz-*' -printf '%f\n' 2>/dev/null | sed 's/^vmlinuz-//' | sort -V | tail -1)
    [[ -n "$newest" && "$newest" != "$(uname -r)" ]] && reboot=true
    jq -cn --arg at "$(report_now)" --arg mode "$(env_get SYSTEM_UPDATES)" --arg up "$up" --arg sec "$sec" --argjson rb "$reboot" '
        {observed_at: $at, source: "apt", status: (if $rb then "warn" else "ok" end),
         system: {mode: (if $mode == "" then null else $mode end), pending: ($up | tonumber), security: ($sec | tonumber)},
         reboot_required: $rb}'
}

report_last_run() { # report_last_run KEY [VERB] -> {at, status} of the newest run record of that verb (run_key; VERB: its whole verb line), null when none
    # "manifest checksums" shares manifest's key: told apart by the verb line
    local f g
    for g in $(ls -1 "$LOCAL_DIR/runs/"*"-$1-"*.log 2>/dev/null | sort -r); do
        [[ -z "${2:-}" || "$(sed -n 's/^verb: *//p' "$g" | sed -n 1p)" == "$2" ]] && { f=$g; break; }
    done
    [[ -n "${f:-}" ]] || { echo null; return; }
    jq -cn --arg at "$(report_utc "$(sed -n 's/^started:  //p' "$f" | sed -n 1p)")" --arg ex "$(tail -n 1 "$f")" '
        {at: $at,
         status: (if ($ex | startswith("exit:     0 ")) then "ok" elif ($ex | startswith("exit:")) then "failed" else "running" end)}'
}

report_sec_maintenance() {
    local held=false by=null since=null holder pid timers="" u next failed affected="[]"
    # what maintenance has stopped: the services a backup's stop marker names (it outlives a run cut short);
    # the lock held with no marker: null — unknown, never "none" (an update, a restore: the stack can't say)
    if [[ -s "$STOP_MARKER" ]]; then
        affected=$(sed -n 2p "$STOP_MARKER" | jq -cR 'split(" ") | map(select(. != ""))')
    elif maint_held; then
        affected=null
    fi
    if maint_held; then
        held=true
        holder=$(lock_holders "$MAINT_LOCK" | grep -E '^  pid [0-9]+ \(' | sed -n 1p) || holder=""
        if [[ "$holder" =~ ^\ \ pid\ ([0-9]+)\ \(.*\):\ (.*)\ — ]]; then
            pid=${BASH_REMATCH[1]}
            by=$(jq -cn --arg c "${BASH_REMATCH[2]}" '$c | capture("mediastack\\.sh (?<v>[a-z][a-z-]*)").v // null')
            since=$(jq -cn --arg s "$(report_utc "$(ps -o lstart= -p "$pid" 2>/dev/null)")" 'if $s == "" then null else $s end') || since=null
        fi
    fi
    for u in update backup manifest checksums doctor smart report; do
        next=$(systemctl show "mediastack-$u.timer" -p NextElapseUSecRealtime --value 2>/dev/null) || next=""
        [[ -n "$next" && "$next" != n/a ]] || continue
        timers+=$(jq -cn --arg u "$u" --arg n "$(date -u -d "$next" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" '{job: $u, next_at: (if $n == "" then null else $n end)}')$'\n'
    done
    failed=$(host_failed_units | grep -c '^mediastack-' || true)
    jq -cn --arg at "$(report_now)" --argjson held "$held" --argjson by "$by" --argjson since "$since" \
        --argjson windows "$(jq -cs . <<<"$timers")" --arg failed "$failed" --argjson affected "$affected" \
        --argjson backup "$(report_last_run backup--auto)" --argjson manifest "$(report_last_run manifest manifest)" \
        --argjson checksums "$(report_last_run manifest "manifest checksums")" \
        --argjson update "$(report_last_run update--auto)" --arg cmax "$(env_get CHECKSUM_MAX_HOURS)" --arg swin "$(env_get SMART_WINDOW_MIN)" '
        {observed_at: $at, source: "live",
         status: (if ($failed | tonumber) > 0 then "warn" else "ok" end),
         lock: {held: $held, by: $by, since: $since},
         affected: $affected,
         limits: {checksum_max_hours: ($cmax | tonumber? // null), smart_window_min: ($swin | tonumber? // null)},
         windows: $windows,
         last: {backup: $backup, manifest: $manifest, checksums: $checksums, update: $update},
         failed_timers: ($failed | tonumber)}'
}

REPORT_SECTIONS=(mediastack host storage smart containers applications app_health log_errors doctor updates maintenance)

report_build() { # -> the whole report on stdout
    local t0 s out env secs=""
    t0=$(date +%s%3N)
    # in this shell, before the sections' $( ): one render and one docker inspect for them all
    # (each section's subshell would otherwise fill and lose them — 20 s on a test box, not 1)
    render; c_inspect_all
    env=$(report_envelope report unsent)   # numbered when sent (report_send_now): a report only shown takes no number
    for s in "${REPORT_SECTIONS[@]}"; do
        out=$("report_sec_$s" 2>/dev/null) && jq -e 'type == "object"' >/dev/null 2>&1 <<<"$out" \
            || out=$(report_unavailable live "this section could not be read")
        secs+=$(jq -c --arg k "$s" '{($k): .}' <<<"$out")$'\n'
    done
    jq -c --argjson env "$env" --arg ms "$(( $(date +%s%3N) - t0 ))" -s '
        add as $s
        | $env + {status: ([$s[] | .status] | if any(. == "fail") then "fail" elif any(. == "warn" or . == "unavailable") then "warn" else "ok" end),
                  unavailable: [$s | to_entries[] | select(.value.status == "unavailable") | .key],
                  truncated: [], assembly_ms: ($ms | tonumber)} + $s' <<<"$secs"
}

# ---- the cap: a receiver always gets a whole report under REPORT_MAX_BYTES ----
# Detail goes first, the least telling first; never the envelope, the overall
# status, unavailable or a section's status. Each list emptied is named in
# truncated. Still over: the minimal report — each section's status alone.
REPORT_TRIM=(log_errors.items app_health.items doctor.findings smart.disks storage.roots applications.items containers.items)
report_fit() { # report_fit JSON -> the report as sent: itself when under the cap, trimmed when not
    local json=$1 p sec
    for p in "${REPORT_TRIM[@]}"; do
        (( $(report_bytes "$json") > REPORT_MAX_BYTES )) || break
        sec=${p%%.*}
        json=$(jq -c --arg s "$sec" --arg k "${p#*.}" 'if (.[$s] | type) == "object" and ((.[$s][$k] // []) | length) > 0 then .[$s][$k] = [] | .truncated += [$s] else . end' <<<"$json")
    done
    if (( $(report_bytes "$json") > REPORT_MAX_BYTES )); then
        json=$(jq -c --argjson secs "$(printf '%s\n' "${REPORT_SECTIONS[@]}" | jq -cR . | jq -cs .)" '
            . as $r | reduce $secs[] as $k ({schema, kind, install_id, label, seq, seq_epoch, boot_id, sent_at, status, unavailable, assembly_ms};
                .[$k] = ($r[$k] | {observed_at, source, status} + (if has("reason") then {reason} else {} end)))
            | .truncated = ["*"]' <<<"$json")
        # the minimal report holds no list: only an outsized value (the label is capped) could keep it over
        (( $(report_bytes "$json") <= REPORT_MAX_BYTES )) \
            || warn "report: $(report_bytes "$json") bytes even as the minimal report, over its $REPORT_MAX_BYTES-byte cap — sent as it is; a receiver may refuse it" >&2
    fi
    printf '%s' "$json"
}

# ---- metrics: every number of the report, in Prometheus's text format ----
report_metrics() { # stdin: a report -> Prometheus text
    jq -r '
        def g($n; $v; $l): if $v == null then empty else "mediastack_\($n)\($l) \($v)" end;
        def lab($k; $v): "{\($k)=\"\($v | tostring | gsub("[\\\\\"]"; "_"))\"}";
        g("report_assembly_milliseconds"; .assembly_ms; ""),
        g("cpu_usage_percent"; .host.cpu.usage_pct; ""), g("cpu_steal_percent"; .host.cpu.steal_pct; ""),
        g("load1"; .host.cpu.load_1m; ""), g("cpu_throttle_events"; .host.cpu.throttle_events; ""),
        g("memory_total_bytes"; .host.memory.total_bytes; ""), g("memory_available_bytes"; .host.memory.available_bytes; ""),
        g("memory_pressure_avg10"; .host.memory.pressure_avg10; ""), g("swap_used_percent"; .host.memory.swap_used_pct; ""),
        g("temperature_max_celsius"; .host.temperature_c.max; ""), g("temperature_cpu_celsius"; .host.temperature_c.cpu; ""),
        g("failed_units"; .host.failed_units; ""),
        g("oom_kills_boot"; .host.oom_kills_boot; ""), g("uptime_seconds"; .host.uptime_s; ""),
        ((.storage.roots // [])[] as $r | (
            g("disk_total_bytes"; $r.total_bytes; lab("root"; $r.root)), g("disk_available_bytes"; $r.available_bytes; lab("root"; $r.root)),
            g("disk_mounted"; (if $r.mounted then 1 else 0 end); lab("root"; $r.root)))),
        ((.smart.disks // [])[] as $d | (
            g("smart_passed"; (if $d.verdict == null then null elif $d.verdict == "passed" then 1 else 0 end); lab("disk"; $d.disk)),
            g("smart_temperature_celsius"; $d.temperature_c; lab("disk"; $d.disk)),
            g("smart_reallocated"; $d.reallocated; lab("disk"; $d.disk)), g("smart_pending"; $d.pending; lab("disk"; $d.disk)))),
        ((.containers.items // [])[] as $c | (
            g("container_up"; (if $c.state == "running" then 1 else 0 end); lab("name"; $c.name)),
            g("container_restarts"; $c.restarts; lab("name"; $c.name)))),
        ((.app_health.items // [])[] as $h | (
            g("app_cpu_percent"; $h.cpu_pct; lab("name"; $h.name)), g("app_memory_bytes"; $h.memory_bytes; lab("name"; $h.name)),
            g("app_pids"; $h.pids; lab("name"; $h.name)))),
        ((.log_errors.items // [])[] as $e | (
            g("log_errors_waiting"; $e.waiting; lab("name"; $e.name)), g("log_errors_fatal_24h"; $e.fatal_24h; lab("name"; $e.name)))),
        ((.applications.items // [])[] as $a |
            g("app_answering"; (if $a.answering == null then null elif $a.answering then 1 else 0 end); lab("name"; $a.name))),
        (.doctor.counts // {} | to_entries[] | g("doctor_findings"; .value; lab("status"; .key))),
        g("updates_pending"; .updates.system.pending; ""), g("updates_security"; .updates.system.security; ""),
        g("reboot_required"; (if .updates.reboot_required == null then null elif .updates.reboot_required then 1 else 0 end); ""),
        g("maintenance_lock_held"; (if .maintenance.lock.held then 1 else 0 end); "")'
}

# ---- sending ----
report_post() { # report_post FILE -> the HTTP status on stdout (000: no answer); the token through scurl's config, never a command line
    local code; local -a h=(-H "Content-Type: application/json")
    [[ -s "$(report_token_file)" ]] && h+=(-H "Authorization: Bearer $(cat "$(report_token_file)")")
    code=$(scurl -sS -o /dev/null -w '%{http_code}' --max-time "$REPORT_SEND_TIMEOUT" "${h[@]}" --data-binary "@$1" "$(env_get REPORT_URL)" 2>/dev/null) || true
    echo "${code:-000}"
}

report_record_send() { # report_record_send KIND CODE — the last outcome, and failures in a row, for doctor
    local n
    state_set "report-last-$1" "$EPOCHSECONDS $2"
    if [[ "$2" =~ ^2 ]]; then state_del "report-fails-$1"
    else n=$(state_get "report-fails-$1"); state_set "report-fails-$1" $(( ${n:-0} + 1 )); fi
}

report_write_local() { # report_write_local JSON — local/report.json and local/metrics.prom, each whole or not at all
    local f p
    f=$(report_json_file); p=$(report_prom_file)
    mkdir -p "$LOCAL_DIR" && repo_owned "$LOCAL_DIR"
    ( umask 077; printf '%s\n' "$1" > "$f.tmp" && mv -f "$f.tmp" "$f"
      report_metrics <<<"$1" > "$p.tmp" && mv -f "$p.tmp" "$p" ) || warn "report: local/report.json or metrics.prom not written"
    repo_owned "$f" "$p" 2>/dev/null || true
}

report_event_body() { # report_event_body TITLE BODY TYPE [unsent] -> the event payload (unsent: no number taken)
    jq -c --arg t "$1" --arg b "$2" --arg s "$3" --arg src "${CMD:-mediastack}" --arg at "$(report_now)" \
        '. + {event: {severity: $s, source: $src, title: $t, body: $b, at: $at}}' <<<"$(report_envelope event "${4:-}")"
}
report_event() { # report_event STREAM TITLE BODY TYPE — an ops alert as data (from notify); never blocks, never fails the caller
    report_on 2>/dev/null || return 0
    [[ "$1" == ops ]] || return 0
    local f code
    f=$(mktemp) || return 0
    report_event_body "$2" "$3" "$4" > "$f" 2>/dev/null || { rm -f "$f"; return 0; }
    code=$(report_post "$f"); rm -f "$f"
    report_record_send event "$code" 2>/dev/null || true
    return 0
}

# ---- the verb ----
REPORT_USAGE="report [show|send|test|set|new-id|off]"
cmd_report() {
    load_env
    case "${1:-show}" in
        show) report_build | jq . ;;
        send) report_send_scheduled ;;
        test)
            report_on || die "the report is off (REPORT_URL is empty) — set it up: ./mediastack.sh report set"
            report_send_now ;;
        set) report_set ;;
        new-id) report_new_id ;;
        off) report_off ;;
        *) die "usage: $REPORT_USAGE" ;;
    esac
}

report_send_now() { # build, keep locally, send; said
    local json f code why
    why=$(report_url_problem "$(env_get REPORT_URL)"); [[ -z "$why" ]] || die "$why"
    why=$(report_label_problem); [[ -z "$why" ]] || die "$why"
    json=$(report_build) || die "report: it could not be assembled"
    json=$(jq -c --arg n "$(report_seq_next report)" '.seq = ($n | tonumber)' <<<"$json")
    report_write_local "$json"   # whole: local/report.json is never trimmed
    json=$(report_fit "$json")
    [[ "$(jq -c .truncated <<<"$json")" == "[]" ]] \
        || warn "report: over its $REPORT_MAX_BYTES-byte cap — sent without $(jq -r '.truncated | join(", ")' <<<"$json") (the whole one: local/report.json)"
    (( $(jq -r '.assembly_ms' <<<"$json") <= REPORT_BUDGET_MS )) || warn "report: $(jq -r '.assembly_ms' <<<"$json") ms to assemble, over its ${REPORT_BUDGET_MS} ms budget — a slow disk or Docker?"
    f=$(mktemp); printf '%s' "$json" > "$f"
    code=$(report_post "$f"); rm -f "$f"
    report_record_send report "$code"
    if [[ "$code" =~ ^2 ]]; then ok "report sent ($code, $(jq -r '.assembly_ms' <<<"$json") ms to assemble, status $(jq -r '.status' <<<"$json"))"
    else warn "report not delivered: HTTP $code from $(env_get REPORT_URL) (kept in local/report.json; the next one replaces it)"; return 1; fi
}

report_send_scheduled() { # the timer's run: off is nothing to do; a failed send is said and counted, never retried here
    report_on || { report_write_local "$(report_build)"; return 0; }
    report_send_now || true
}

report_set() {
    [[ -t 0 ]] || die "report set asks for the address and its token at a terminal"
    local url tok why
    read -r -p "Send the report to (https://… — or http:// to an address on your private network or tunnel): " url
    why=$(report_url_problem "$url"); [[ -z "$why" ]] || die "$why"
    read -r -s -p "Its bearer token (Enter for none): " tok; echo
    if [[ -n "$tok" ]]; then
        secret_ok "$tok" || die "the token must be one line with no control characters"
        ( umask 077; printf '%s' "$tok" > "$(report_token_file)" ); repo_owned "$(report_token_file)" 2>/dev/null || true
    else rm -f "$(report_token_file)"; fi
    env_set REPORT_URL "$url"
    report_id >/dev/null
    report_apply
    report_send_now || warn "the first report did not arrive — check the receiver, then: ./mediastack.sh report test"
}

report_new_id() { # a clone's own identity: a new install ID, its counters started again under a new epoch
    local old; old=$(cat "$LOCAL_DIR/report-id" 2>/dev/null || true)
    rm -f "$LOCAL_DIR/report-id"; report_counters_reset
    ok "this install now reports as $(report_id)${old:+ (it was $old)} — its counters start again under a new epoch"
    [[ ! -s "$(report_token_file)" ]] \
        || warn "its token is the one it was copied with: give this install its own at the receiver, then: ./mediastack.sh report set"
}

report_identity_save() { # report_identity_save DEST — the install ID and its token into a restore point (a rebuilt host reports as the same install)
    local f
    for f in report-id report-token; do
        [[ -s "$LOCAL_DIR/$f" ]] || continue
        { sudo cp "$LOCAL_DIR/$f" "$1/$f" && sudo chmod 600 "$1/$f"; } || return 1
    done
}
report_identity_restore() { # report_identity_restore POINT — the point's ID and token back; another ID than this one's: the counters start again
    local f cur
    [[ -s "$1/report-id" ]] || return 0
    cur=$(cat "$LOCAL_DIR/report-id" 2>/dev/null || true)
    mkdir -p "$LOCAL_DIR" && repo_owned "$LOCAL_DIR"
    for f in report-id report-token; do
        [[ -s "$1/$f" ]] || continue
        # the token: the newest wins — this install's, when it has one (a point's may be one rotated out since);
        # the point's only where there is none (a rebuilt host). No database needs the old one, unlike the apps' keys
        if [[ "$f" == report-token && -s "$LOCAL_DIR/$f" ]]; then
            sudo cmp -s "$1/$f" "$LOCAL_DIR/$f" || info "the report: this install's token kept — the point's is older (rotated since?)"
            continue
        fi
        # shellcheck disable=SC2024  # sudo reads the point (root's alone); the copy is written as this user, the repo's owner
        ( umask 077; sudo cat "$1/$f" > "$LOCAL_DIR/$f" ) || return 1
        repo_owned "$LOCAL_DIR/$f" 2>/dev/null || true
    done
    if [[ "$cur" != "$(cat "$LOCAL_DIR/report-id")" ]]; then
        report_counters_reset
        info "the report's identity as the point had it: $(cat "$LOCAL_DIR/report-id") (its counters start again under a new epoch)"
    fi
}

report_off() {
    env_set REPORT_URL ""
    rm -f "$(report_token_file)"
    report_apply
    ok "the report is off — nothing is sent, and its timers are stopped (local/report.json keeps the last one)"
}

report_apply() { # the report's timer and the heartbeat's: on with REPORT_URL, off without (from apply-timer, set and off)
    local sched tz
    if report_on; then
        apply_timer "$REPORT_UNIT" "Mediastack report" "report send" REPORT_SCHEDULE "Report"
        sched=$(env_get REPORT_HEARTBEAT); tz=$(env_get TZ)
        if [[ -z "$sched" ]]; then
            sudo systemctl disable --now "$REPORT_HB_UNIT.timer" 2>/dev/null || true; ok "Heartbeat disabled (REPORT_HEARTBEAT is empty)."
        else
            [[ -z "$tz" ]] || sched="$sched $tz"
            systemd-analyze calendar "$sched" >/dev/null 2>&1 || die "REPORT_HEARTBEAT '$sched' is invalid (not a systemd OnCalendar expression)."
            report_hb_write "$sched"
            ok "Heartbeat timer installed: $sched"
        fi
    else
        sudo systemctl disable --now "$REPORT_UNIT.timer" "$REPORT_HB_UNIT.timer" 2>/dev/null || true
        ok "Report and heartbeat off (REPORT_URL is empty)."
    fi
}

report_hb_write() { # report_hb_write ONCALENDAR — the heartbeat: its own script, no failure hook (a receiver down is doctor's to say, not ops' every minute)
    printf '[Unit]\nDescription=Mediastack heartbeat\n[Service]\nType=oneshot\nWorkingDirectory=%s\nExecStart=%s/lib/report-heartbeat.sh\n' \
        "$SCRIPT_DIR" "$SCRIPT_DIR" | sudo tee "$SYSTEMD_DIR/$REPORT_HB_UNIT.service" >/dev/null
    { echo "[Unit]"; echo "Description=Mediastack heartbeat (scheduled)"; echo "[Timer]"; echo "OnCalendar=$1"; echo "AccuracySec=1s"
      echo "[Install]"; echo "WantedBy=timers.target"; } | sudo tee "$SYSTEMD_DIR/$REPORT_HB_UNIT.timer" >/dev/null
    sudo systemctl daemon-reload
    local out; out=$(sudo systemctl enable --now "$REPORT_HB_UNIT.timer" 2>&1) || die "could not enable $REPORT_HB_UNIT.timer: $(oneline "$out")"
}

# ---- doctor ----
_doctor_report() {
    hr "doctor: report"
    if ! report_on; then info "the report is off (REPORT_URL is empty): ./mediastack.sh report set"; return 0; fi
    local why k last code at n
    why=$(report_url_problem "$(env_get REPORT_URL)")
    [[ -z "$why" ]] || d_fail "$why" "the report would travel where it can be read or changed" "./mediastack.sh report set"
    why=$(report_label_problem)
    [[ -z "$why" ]] || d_fail "$why" "no report is sent until it is shorter" "shorten REPORT_LABEL in .env"
    for k in report heartbeat; do
        last=$(state_get "report-last-$k"); n=$(state_get "report-fails-$k")
        if [[ -z "$last" ]]; then info "report: no $k sent yet"; continue; fi
        read -r at code <<<"$last"
        if [[ "$code" == 401 || "$code" == 403 ]]; then
            # a refusal is the receiver's verdict on the token, at once — not a receiver down that the next send may pass
            d_fail "report: the receiver refuses this install's token (HTTP $code to the $k, $(date -d "@$at" '+%d %b %H:%M'))" \
                "nothing sent is accepted — a token rotated at the receiver, or an older one a restore brought back" \
                "get a current token from the receiver, then: ./mediastack.sh report set"
        elif (( ${n:-0} >= REPORT_FAILS_WARN )); then
            warn "report: the last $n ${k}s were not delivered (HTTP $code, last tried $(date -d "@$at" '+%d %b %H:%M')) — is the receiver up? ./mediastack.sh report test"
        elif [[ "$code" =~ ^2 ]]; then ok "report: $k delivered $(date -d "@$at" '+%d %b %H:%M') (HTTP $code)"
        else info "report: the last $k was not delivered (HTTP $code) — the next one may be"; fi
    done
    report_stale_check report "$REPORT_UNIT" REPORT_SCHEDULE
    report_stale_check heartbeat "$REPORT_HB_UNIT" REPORT_HEARTBEAT
}

report_interval() { # report_interval ONCALENDAR -> seconds between its next two runs (systemd's own reading), nothing when it cannot say
    local -a t
    mapfile -t t < <(systemd-analyze calendar --iterations=2 "$1" 2>/dev/null | sed -n 's/^ *(in UTC): *//p')
    (( ${#t[@]} == 2 )) || return 0
    echo $(( $(date -d "${t[1]}" +%s) - $(date -d "${t[0]}" +%s) ))
}

report_secs_human() { local n=$1; if (( n % 3600 == 0 )); then echo "$((n / 3600))h"; elif (( n % 60 == 0 )); then echo "$((n / 60))m"; else echo "${n}s"; fi; }

report_stale_check() { # report_stale_check KIND UNIT SCHEDULE-KEY — its timer running, and its last try within REPORT_STALE_RUNS of its runs
    # a timer that stopped sends nothing, so its failures are never counted: the silence itself is the finding
    local sched iv at since
    sched=$(env_get "$3")
    if [[ -z "$sched" ]]; then info "report: no ${1}s ($3 is empty)"; return 0; fi
    if ! systemctl is-active --quiet "$2.timer" 2>/dev/null; then
        d_fail "report: the $1's timer is not running ($2.timer)" "nothing is sent: a watchdog reads the silence as this host down" "./mediastack.sh apply-timer"
        return 0
    fi
    iv=$(report_interval "$sched")
    if [[ -z "$iv" ]] || (( iv <= 0 )); then warn "report: cannot tell how often the $1 runs from $3='$sched' — its silence is not checked"; return 0; fi
    read -r at _ <<<"$(state_get "report-last-$1")"
    if [[ -z "$at" ]]; then
        # never tried: fine while the timer is new, a finding once it has had its runs (it fires, but the run never sends)
        since=$(systemctl show "$2.timer" -p ActiveEnterTimestamp --value 2>/dev/null) || since=""
        if [[ -n "$since" && "$since" != n/a ]]; then since=$(date -d "$since" +%s 2>/dev/null) || since=""; else since=""; fi   # date -d "" is today's midnight
        if [[ -n "$since" ]] && (( EPOCHSECONDS - since > REPORT_STALE_RUNS * iv )); then
            d_fail "report: the $1's timer has run since $(date -d "@$since" '+%d %b %H:%M') (every $(report_secs_human "$iv")), and no $1 was ever tried" \
                "the timer fires but its run sends nothing: a watchdog never hears from this install" \
                "systemctl status $2.service — then: ./mediastack.sh report test"
        fi
        return 0
    fi
    if (( EPOCHSECONDS - at > REPORT_STALE_RUNS * iv )); then
        d_fail "report: the $1 has stopped — last tried $(date -d "@$at" '+%d %b %H:%M'), and it runs every $(report_secs_human "$iv")" \
            "its timer is active but has not run it: a watchdog reads the silence as this host down" \
            "sudo systemctl restart $2.timer && systemctl list-timers $2.timer"
    else
        ok "report: the $1 runs (last tried $(date -d "@$at" '+%d %b %H:%M'))"
    fi
}
