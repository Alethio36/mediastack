# shellcheck shell=bash
# lib/logerrors.sh — the apps' error logs as kinds, not counts
# (docs/design-host-health.md, "Each app's errors"). Each error line is
# reduced to its shape — numbers, ids, addresses, paths and quoted text taken
# out — so a thousand timeouts to different addresses are one kind. Each kind
# gets a number within its app, kept for good. The scheduled doctor (06:00)
# reads each app's log since its last run and tells ops, one message:
#   * a new kind of error: on the night it first appears, and every night
#     after until someone acknowledges it (log-errors ack <svc> <n>)
#   * an acknowledged one judged against its own days since the
#     acknowledgement: a burst (far outside its usual range), a creep (a week
#     at twice the week before), a return (back after 14 days or more) —
#     each waiting for acknowledgement again
#   * fatal: every night it occurs, acknowledged or not
#   * warnings (where an app logs a level): never nightly, never acknowledged;
#     the weekly roll-up lists the kinds first seen since the one before (the
#     first, a week after the first read: everything since)
# Its state, local/state/log-errors/<svc>.tsv, rides in every restore point:
# a rollback brings back the acknowledgements as they were, so an error
# acknowledged since waits again. Read-only on the apps.

LOGERR_DIR="$STATE_DIR/log-errors"
LOGERR_KEEP_DAYS=28        # days of counts kept per kind
LOGERR_RETURN_DAYS=14      # gone this long and back: a return
LOGERR_BURST_MAD=4         # a burst: above its median by this many median absolute deviations...
LOGERR_BURST_MIN=20        # ...and by at least this many lines
LOGERR_MSG_LINES=10        # lines in one message; the rest counted
LOGERR_WEEK=604800
LOGERR_FATAL_DEFAULT='\b(fatal|panic)\b'
# an app with no errors pattern of its own is read by the words; a line that names a level other than an
# error's (gluetun's "INFO … without giving any error message", a WRN migration notice) is never one
# error's (gluetun's "INFO … without giving any error message", a WRN migration notice) is never one —
# in brackets, after a space, or as logfmt's level= (quoted or not, any case there: OliveTin's
# level="warning" … error="…" read as an error on the test box, Dec 2026)
LOGERR_NOT_ERROR_LEVEL='(^|[] ["=])(INFO|DEBUG|TRACE|NOTICE|WARN|WARNING|INF|DBG|VRB|WRN|TRC)([] :"]|$)|(^|[[:space:]])level="?([Ii][Nn][Ff][Oo]|[Dd][Ee][Bb][Uu][Gg]|[Tt][Rr][Aa][Cc][Ee]|[Nn][Oo][Tt][Ii][Cc][Ee]|[Ww][Aa][Rr][Nn]|[Ww][Aa][Rr][Nn][Ii][Nn][Gg])("|[[:space:]]|$)'

logerr_file() { echo "$LOGERR_DIR/$1.tsv"; }   # logerr_file SVC

logerr_current() { # logerr_current SVC FILE -> its state, less any kind its ignore pattern (mediastack.errors.except) matches now
    # a pattern can arrive after the kinds it covers were recorded (Kavita's migrations, the test box, Dec 2026):
    # they go, as if never read, rather than waiting to be acknowledged
    local ex; ex=$(svc_label "$1" mediastack.errors.except)
    if [[ -z "$ex" ]]; then cat "$2"; return 0; fi
    awk -F'\t' 'NF < 10' "$2"
    awk -F'\t' 'NF >= 10' "$2" | { grep -viE -- "$ex" || true; }
}

# state columns: NUM LEVEL(E|F|W) FIRST LAST ACKED(0|1) ACKDAY REASON COUNTS(day:n,...) SIGNATURE SAMPLE; one line "#next<TAB>N"
LOGERR_AWK_NORM='
# a JSON line (authentik, its worker and outpost): its message is the kind; its shape alone, every string
# a <q>, made one kind of most of its errors (the test box, 31 Dec 2026)
function jmsg(s,    v) {
    if (s !~ /^[ \t]*\{/) return s
    if (!match(s, /"(event|msg|message)"[ \t]*:[ \t]*"([^"\\]|\\.)*"/)) return s
    v = substr(s, RSTART, RLENGTH); sub(/^"[a-z]*"[ \t]*:[ \t]*"/, "", v); sub(/"$/, "", v)
    return v
}
function sq(s,    out, i, k, p, j, rest, n) {   # each single-quoted token set off as a quote -> <q>
    out = ""
    while ((i = index(s, "'"'"'")) > 0) {
        p = (i == 1) ? " " : substr(s, i - 1, 1)
        rest = substr(s, i + 1); j = 0; n = length(rest)
        if (p ~ /[ =:(\[,]/)
            for (k = 1; k <= n; k++)
                if (substr(rest, k, 1) == "'"'"'" && (k == n || substr(rest, k + 1, 1) ~ /[ ,;:.)\]]/)) { j = k; break }
        if (!j) { out = out substr(s, 1, i); s = rest; continue }
        out = out substr(s, 1, i - 1) "<q>"; s = substr(rest, j + 1)
    }
    return out s
}
function norm(s) {
    gsub(/\r/, "", s); gsub(/\033\[[0-9;]*[A-Za-z]/, "", s); gsub(/\t/, " ", s)
    gsub(/[A-Za-z][A-Za-z0-9+.-]*:\/\/[^ "'"'"'<>()\[\]]+/, "<url>", s)
    # double quotes, then single ones set off as quotes — an apostrophe inside a word (it'"'"'s, won'"'"'t) is
    # none: one in prose paired with a later one ate the line (found live, 22 Dec 2026). A single-quoted
    # value is text a person typed: Jellyfin'"'"'s search plugin logs the term searched for — one kind per
    # search, and what the household searches for in the nightly message (the test box, 31 Dec 2026)
    gsub(/"[^"]*"/, "<q>", s)
    s = sq(s)
    # a path runs on through spaces and brackets (media titles hold both): to a quote, a comma, a semicolon or the end
    gsub(/\/[^"<>,;\[\]]*\/[^"<>,;\[\]]*/, "<path>", s)
    gsub(/[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][-0-9A-Fa-f]*/, "<id>", s)
    gsub(/[0-9]+([.:][0-9]+)*/, "<n>", s)
    gsub(/  +/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s)
    return substr(s, 1, 160)
}'

logerr_lines() { # logerr_lines SVC < log -> LEVEL TAB TIME TAB LINE for each error (E), fatal (F) and warning (W) line, by its labels
    # TIME: when the line was logged, from Docker's own stamp (docker logs --timestamps), taken off before the
    # labels see the line (theirs anchor at ^); "-" for a line with none (it counts as read now). It is the time
    # log-errors show gives, not when the doctor read it (found 31 Dec 2026: every error "first seen" at 06:00).
    # grep's ERE throughout (the labels' \b): awk's differs between gawk and mawk; the sets are line numbers
    local er ex fr wr raw body ts e f w
    er=$(svc_label "$1" mediastack.errors); er=${er:-$LOG_ERRORS_DEFAULT}
    ex=$(svc_label "$1" mediastack.errors.except)
    fr=$(svc_label "$1" mediastack.errors.fatal); fr=${fr:-$LOGERR_FATAL_DEFAULT}
    wr=$(svc_label "$1" mediastack.warnings)
    raw=$(cat); [[ -n "$raw" ]] || return 0
    ts=$(TZ=UTC awk '{ if ($0 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9][.0-9]*Z /)
                           print mktime(substr($0, 1, 4) " " substr($0, 6, 2) " " substr($0, 9, 2) " " substr($0, 12, 2) " " substr($0, 15, 2) " " substr($0, 18, 2))
                       else print "-" }' <<<"$raw")
    body=$(sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[.0-9]*Z //' <<<"$raw")
    e=$(logerr_nums -i "$er" <<<"$body")
    # the default (no pattern of its own): words, so a line another level names is left out — case-sensitive, a level is written in capitals
    [[ -n "$(svc_label "$1" mediastack.errors)" ]] || e=$(logerr_minus "$e" "$(logerr_nums "" "$LOGERR_NOT_ERROR_LEVEL" <<<"$body")")
    [[ -z "$ex" ]] || e=$(logerr_minus "$e" "$(logerr_nums -i "$ex" <<<"$body")")
    f=$(logerr_minus "$e" "$(logerr_minus "$e" "$(logerr_nums -i "$fr" <<<"$body")")")   # e and fr's both
    e=$(logerr_minus "$e" "$f")
    w=""
    if [[ -n "$wr" ]]; then
        w=$(logerr_minus "$(logerr_nums -i "$wr" <<<"$body")" "$(logerr_nums -i "$er" <<<"$body")")
        [[ -z "$ex" ]] || w=$(logerr_minus "$w" "$(logerr_nums -i "$ex" <<<"$body")")
    fi
    awk -v F=" ${f//$'\n'/ } " -v E=" ${e//$'\n'/ } " -v W=" ${w//$'\n'/ } " 'FNR == NR { t[FNR] = $0; next }
        { k = " " FNR " "; l = index(F, k) ? "F" : index(E, k) ? "E" : index(W, k) ? "W" : ""
          if (l != "") print l "\t" t[FNR] "\t" $0 }' <(printf '%s\n' "$ts") <(printf '%s\n' "$body")
}
logerr_nums() { # logerr_nums [-i|""] ERE < lines -> the numbers of the lines it matches
    { grep -n${1:+i}E -- "$2" || true; } | cut -d: -f1
}
logerr_minus() { # logerr_minus A B -> the numbers in A and not in B (newline lists)
    [[ -n "$1" ]] || return 0
    [[ -n "$2" ]] || { printf '%s\n' "$1"; return 0; }
    awk 'FNR == NR { b[$0]; next } !($0 in b)' <(printf '%s\n' "$2") <(printf '%s\n' "$1")
}

logerr_merge() { # logerr_merge STATE NOW EVENTS [WARN-FROM] < LEVEL TAB LINE (WARN-FROM: a warning first seen after it is the roll-up's) -> the new state on stdout; what happened to EVENTS (TYPE NUM LEVEL TONIGHT SIG DETAIL)
    awk -F'\t' -v OFS='\t' -v now="$2" -v evf="$3" -v keep="$LOGERR_KEEP_DAYS" -v ret="$LOGERR_RETURN_DAYS" \
        -v kmad="$LOGERR_BURST_MAD" -v kmin="$LOGERR_BURST_MIN" -v wfrom="${4:-0}" "$LOGERR_AWK_NORM"'
function med(arr, n,    i, j, t, a) { for (i = 1; i <= n; i++) a[i] = arr[i]
    for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] > t; j--) a[j + 1] = a[j]; a[j + 1] = t }
    return n ? ((n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2) : 0 }
BEGIN { today = int(now / 86400); nx = 1 }
FNR == NR {
    if ($1 == "#next") { if ($2 + 0 > nx) nx = $2 + 0; next }
    if (NF < 10) next
    if ($1 + 0 >= nx) nx = $1 + 1   # a number is never given twice, a lost "#next" line or not
    k = $2 SUBSEP $9; K[++nk] = k; num[k] = $1; lvl[k] = $2; first[k] = $3; last[k] = $4; ack[k] = $5; ackd[k] = $6; why[k] = $7; cnts[k] = $8; sig[k] = $9; smp[k] = $10
    next
}
{   # LEVEL TAB TIME TAB LINE: TIME when it was logged ("-": none, read now) — its day, its first and last
    l = $1; t = ($2 == "-" || $2 == "") ? now : $2 + 0; line = substr($0, length($1) + length($2) + 3)
    s = norm(jmsg(line)); if (s == "") next
    k = l SUBSEP s
    if (!(k in num)) { K[++nk] = k; num[k] = nx++; lvl[k] = l; first[k] = t; last[k] = 0; ack[k] = 0; ackd[k] = today; why[k] = "new"; cnts[k] = ""; sig[k] = s
                       smp[k] = substr(line, 1, 300); gsub(/\t/, " ", smp[k]); isnew[k] = 1 }
    else if (isnew[k] && t < first[k] + 0) first[k] = t
    tonight[k]++
    d = int(t / 86400); if (!((k, d) in TD)) TDL[k] = TDL[k] " " d; TD[k, d]++
    if (!(k in tf) || t < tf[k]) tf[k] = t
    if (t > tl[k] + 0) tl[k] = t
}
END {
    print "#next", nx
    for (i = 1; i <= nk; i++) { k = K[i]; c = tonight[k] + 0
        # the days kept, tonight added
        delete D; n = split(cnts[k], parts, ",")
        for (j = 1; j <= n; j++) { split(parts[j], dc, ":"); if (dc[1] + 0 >= today - keep) D[dc[1] + 0] += dc[2] }
        if (c) { nd = split(TDL[k], dl, " "); for (j = 1; j <= nd; j++) D[dl[j] + 0] += TD[k, dl[j]] }   # each line on the day it was logged
        out = ""; for (d = today - keep; d <= today; d++) if (d in D) out = out (out == "" ? "" : ",") d ":" D[d]
        prevlast = last[k]; if (c && tl[k] > last[k] + 0) last[k] = tl[k]
        ev = ""; detail = ""
        if (lvl[k] == "F") { if (c) ev = "FATAL" }
        else if (lvl[k] == "E") {
            if (isnew[k]) ev = "NEW"
            else if (ack[k] == 1 && c) {
                # judged against its own days since it was acknowledged (that rate was called normal)
                from = (ackd[k] + 0 > int(first[k] / 86400)) ? ackd[k] + 0 : int(first[k] / 86400)
                nh = 0; for (d = (from > today - keep ? from : today - keep); d < today; d++) H[++nh] = D[d] + 0
                if (prevlast && tf[k] - prevlast >= ret * 86400) { ev = "RETURN"; detail = int((tf[k] - prevlast) / 86400) " days gone" }
                else if (nh >= 7) {
                    m = med(H, nh); for (j = 1; j <= nh; j++) dev[j] = (H[j] > m ? H[j] - m : m - H[j]); mad = med(dev, nh)
                    if (c > m + kmad * mad && c >= m + kmin) { ev = "SPIKE"; detail = "usually ~" int(m + 0.5) " a day" }
                    else if (nh >= 13) {
                        nw = 0; np = 0
                        for (d = today - 6; d <= today; d++) W1[++nw] = D[d] + 0
                        for (d = today - 13; d <= today - 7; d++) W0[++np] = D[d] + 0
                        a = med(W1, nw); b = med(W0, np)
                        if (a >= 2 * b && a - b >= 5) { ev = "CREEP"; detail = "~" int(a + 0.5) " a day this week, ~" int(b + 0.5) " the week before" }
                    }
                }
                if (ev != "") { ack[k] = 0; why[k] = tolower(ev) }
            }
            if (ev == "" && ack[k] == 0) ev = "WAIT"
        } else if (lvl[k] == "W" && first[k] + 0 > wfrom) ev = "WARNWEEK"
        if (ev != "") print ev, num[k], lvl[k], c, sig[k], detail > evf
        if (ack[k] == 1 && lvl[k] == "E" && c) print "ACKSEEN", num[k], lvl[k], c, sig[k], "" > evf
        print num[k], lvl[k], first[k], last[k], ack[k], ackd[k], why[k], out, sig[k], smp[k]
    }
}' "$1" -
}

logerr_lock() { # its state's lock — the repo owner's, made by whoever came first (the scheduled run is root's: found live, 22 Dec 2026)
    exec 8>>"$LOGERR_DIR/.lock"; repo_owned "$LOGERR_DIR/.lock"
    flock -w 30 8 || die "log-errors: another run holds its state — try again in a minute"
}

# The stack's own stops and starts (a backup, an update, an upgrade, up, wire...) make the apps that call the
# stopped ones log errors: Cleanuparr, Bazarr and the arrs' health checks, every night at the backup (the test
# box, 30 Dec 2026: nine bursts, each at one of the stack's runs). A line logged during such a run, or in the
# minutes after while the apps reconnect, is the run's — its own checks (up's health, wire, doctor, the leak
# gate) speak for what it left broken — and is not counted. Which runs: the run records (lib/runs.sh) of the
# verbs that start, stop or change the stack (the maintenance lock's, docs above VERBS), and the own-lock
# verbs that stop or start apps.
LOGERR_QUIET_BEFORE=30    # seconds before such a run starts
LOGERR_QUIET_AFTER=300    # seconds after it ends: the apps that called a stopped one reconnect
logerr_quiet_verb() { # logerr_quiet_verb VERB [ARG] -> 0 when a run of it starts, stops or changes apps
    case "$1 ${2:-}" in "backup verify"*|"backup list"*|"wire --dry-run"*|"wire --verify"*|"update --dry-run"*) return 1 ;; esac
    case "$1" in update|backup|vpn-guard) return 0 ;; esac
    [[ "$(verb_entry "$1" 2>/dev/null | awk -F'~' '{ print $6 }')" == lock ]]
}
logerr_quiet_windows() { # logerr_quiet_windows SINCE -> FROM TAB TO TAB VERB for each such run that ended after SINCE
    local f v a t0 t1
    for f in "$(run_records_dir)"/*.log; do
        [[ -e "$f" ]] || continue
        t1=$(stat -c %Y "$f") || continue; (( t1 + LOGERR_QUIET_AFTER >= $1 )) || continue
        read -r v a _ <<<"$(sed -n '/^verb: */{ s/^verb: *//p; q; }' "$f")"
        [[ -n "${v:-}" ]] && logerr_quiet_verb "$v" "${a:-}" || continue
        t0=$(date -d "$(sed -n '/^started: */{ s/^started: *//p; q; }' "$f")" +%s 2>/dev/null) || continue
        printf '%s\t%s\t%s\n' "$(( t0 - LOGERR_QUIET_BEFORE ))" "$(( t1 + LOGERR_QUIET_AFTER ))" "$v"
    done
}
logerr_unquiet() { # logerr_unquiet WINDOWS < LEVEL TAB TIME TAB LINE -> the lines logged outside every window (one without a time is kept)
    awk -F'\t' -v W="$1" 'BEGIN { n = split(W, wl, "\n"); for (i = 1; i <= n; i++) { split(wl[i], p, "\t"); if (p[1] != "") { a[++m] = p[1] + 0; b[m] = p[2] + 0 } } }
        { if ($2 != "-") for (i = 1; i <= m; i++) if ($2 + 0 >= a[i] && $2 + 0 <= b[i]) next; print }'
}

logerr_collect() { # the scheduled doctor: every running app's log since the last run, merged; -> the events, "SVC TAB event" a line
    local s cn since now=$EPOCHSECONDS f ev tmp wfrom quiet
    wfrom=$(state_get logerr-week-from); [[ "$wfrom" =~ ^[0-9]+$ ]] || wfrom=0
    install -d -m 700 "$LOGERR_DIR"; repo_owned "$LOGERR_DIR"
    logerr_lock
    quiet=$(logerr_quiet_windows "$(( now - 8 * 86400 ))")
    ev=$(mktemp); tmp=$(mktemp "$LOGERR_DIR/.tmp.XXXXXX")
    # shellcheck disable=SC2046  # a word list of services
    for s in $(svc_shard $(svc_enabled_managed)); do
        cn=$(svc_cname "$s")
        [[ "$(c_state "$cn")" == running ]] || continue
        f=$(logerr_file "$s"); [[ -f "$f" ]] || printf '#next\t1\n' > "$f"
        logerr_current "$s" "$f" > "$tmp" && mv -f "$tmp" "$f" && repo_owned "$f"; tmp=$(mktemp "$LOGERR_DIR/.tmp.XXXXXX")
        since=$(state_get "logerr-at-$s"); [[ "$since" =~ ^[0-9]+$ ]] || since=$(( now - 86400 ))
        : > "$ev"
        sudo docker logs --timestamps --since "$since" "$cn" 2>&1 | logerr_lines "$s" | logerr_unquiet "$quiet" | logerr_merge "$f" "$now" "$ev" "$wfrom" > "$tmp" || continue
        mv -f "$tmp" "$f"; repo_owned "$f"; tmp=$(mktemp "$LOGERR_DIR/.tmp.XXXXXX")
        state_set "logerr-at-$s" "$now"
        sed "s/^/$s\t/" "$ev"
    done
    rm -f "$ev" "$tmp"
}

logerr_baseline() { # the end of an install (configure's chain, enable's): each app never read starts reading from now
    # Its first starts, migrations and the install's own stops and restarts are the install's to report — its
    # FAIL lines, its closing doctor and leak test — not the night's (found 28 Dec 2026: a first night of six
    # "fatal" and 17 "new", every one the install's). What is still wrong after it happens again, and is read.
    # An app read before keeps its place: a configure again over a live stack hides nothing.
    local s now=$EPOCHSECONDS n=0
    # shellcheck disable=SC2046  # a word list of services
    for s in $(svc_shard $(svc_enabled_managed)); do
        [[ -z "$(state_get "logerr-at-$s")" ]] || continue
        state_set "logerr-at-$s" "$now"; n=$((n + 1))
    done
    (( n == 0 )) || info "log errors: $n app(s) read from here on — what they logged while being installed is the install's (above)"
}

logerr_message() { # stdin: SVC TAB event... -> the nightly message (title line, then the body); nothing when there is nothing to say
    awk -F'\t' -v max="$LOGERR_MSG_LINES" '
        $2 == "FATAL"  { f++; L[1, ++n1] = sprintf("%s #%s FATAL ×%s — %s", $1, $3, $5, $6) }
        $2 == "SPIKE" || $2 == "CREEP" || $2 == "RETURN" { r++; L[2, ++n2] = sprintf("%s #%s %s ×%s (%s) — %s", $1, $3, $2, $5, $7, $6) }
        $2 == "NEW"    { nw++; L[3, ++n3] = sprintf("%s #%s NEW ×%s — %s", $1, $3, $5, $6) }
        $2 == "WAIT"   { w++; L[4, ++n4] = sprintf("%s #%s waiting%s — %s", $1, $3, ($5 > 0 ? " ×" $5 : ""), $6); app[$1] = app[$1] " " $3 }
        END {
            if (f + r + nw + w == 0) exit
            t = "Log errors:"; if (f) t = t " " f " fatal,"; if (r) t = t " " r " back again,"; if (nw) t = t " " nw " new,"; if (w) t = t " " w " waiting,"
            sub(/,$/, "", t); print t
            shown = 0
            for (g = 1; g <= 4; g++) { cnt = (g == 1 ? n1 : g == 2 ? n2 : g == 3 ? n3 : n4)
                for (i = 1; i <= cnt; i++) if (shown < max) { print L[g, i]; shown++ } }
            if (f + r + nw + w > shown) print "…and " (f + r + nw + w - shown) " more: ./mediastack.sh log-errors"
            print "Acknowledge one: ./mediastack.sh log-errors ack <app> <number>"
            if (f) print "Fatal is told every night it happens, acknowledged or not."
        }'
}

logerr_weekly() { # stdin: SVC TAB event... -> the weekly roll-up (title, body); nothing when there is nothing
    awk -F'\t' -v max="$LOGERR_MSG_LINES" '
        $2 == "WARNWEEK" { w++; if (w <= max) L[w] = sprintf("%s #%s ×%s this run — %s", $1, $3, $5, $6) }
        $2 == "ACKSEEN"  { a[$1]++ }
        END {
            for (s in a) acks = acks (acks == "" ? "" : ", ") s " " a[s]
            if (w + length(a) == 0) exit
            print "Log warnings this week: " w " new kind(s)"
            for (i = 1; i <= (w < max ? w : max); i++) print L[i]
            if (w > max) print "…and " (w - max) " more: ./mediastack.sh log-errors"
            if (acks != "") print "Acknowledged errors still recurring (quiet unless they burst, creep or return): " acks
        }'
}

logerr_run() { # the scheduled doctor's step: collect, then tell ops what is new, back or waiting; weekly, the roll-up
    local events msg title wk
    events=$(logerr_collect) || { warn "log errors: the apps' logs could not be read tonight"; return 0; }
    msg=$(logerr_message <<<"$events")
    if [[ -n "$msg" ]]; then
        title=$(sed -n 1p <<<"$msg")
        # the gate's stop: the apps that call the VPN group log errors until it reopens — said, never hidden
        if leak_gate_closed; then msg+=$'\n'"The leak gate holds the VPN group stopped: errors of the apps that call it are expected until it reopens."; fi
        notify ops "$title" "$(tail -n +2 <<<"$msg")" "$(awk -F'\t' '$2 == "FATAL" { f = 1 } END { print (f ? "failure" : "warning") }' <<<"$events")"
    fi
    # the first run starts the week (a fresh install's start-up warnings are not a roll-up of their own); the first
    # roll-up, a week on, lists every kind seen since — each later one, the kinds first seen since the one before
    wk=$(state_get logerr-week-at)
    if [[ ! "$wk" =~ ^[0-9]+$ ]]; then state_set logerr-week-at "$EPOCHSECONDS"
    elif (( EPOCHSECONDS - wk >= LOGERR_WEEK )); then
        msg=$(logerr_weekly <<<"$events")
        [[ -z "$msg" ]] || notify ops "$(sed -n 1p <<<"$msg")" "$(tail -n +2 <<<"$msg")" info
        state_set logerr-week-at "$EPOCHSECONDS"; state_set logerr-week-from "$EPOCHSECONDS"
    fi
}

logerr_apps() { # -> the apps with a state file that are still enabled (one turned off, or retired, keeps its file: its acknowledgements come back with it)
    local on f s
    # shellcheck disable=SC2046  # a word list of services
    on=" $(svc_shard $(svc_enabled_managed) | paste -sd' ') "
    for f in "$LOGERR_DIR"/*.tsv; do
        [[ -e "$f" ]] || continue
        s=$(basename "$f" .tsv); [[ "$on" == *" $s "* ]] && echo "$s"
    done
    return 0
}

logerr_summary() { # -> SVC TAB WAITING TAB ACKNOWLEDGED TAB FATAL-24H TAB NEW-24H TAB BACK-AGAIN, one line per enabled app with state
    local f s now=$EPOCHSECONDS
    for s in $(logerr_apps); do
        f=$(logerr_file "$s")
        awk -F'\t' -v s="$(basename "$f" .tsv)" -v now="$now" '
            NF >= 10 { if ($2 == "E" && $5 == 0) { w++; if ($7 ~ /^(spike|creep|return)$/) b++ } else if ($2 == "E") a++
                       if ($2 == "F" && $4 >= now - 86400) f++
                       if ($2 != "W" && $3 >= now - 86400) n++ }
            END { printf "%s\t%d\t%d\t%d\t%d\t%d\n", s, w, a, f, n, b }' <(logerr_current "$(basename "$f" .tsv)" "$f")
    done
}

_doctor_log_errors() {
    hr "doctor: the apps' errors"
    if [[ ! -d "$LOGERR_DIR" ]] || ! compgen -G "$LOGERR_DIR/*.tsv" >/dev/null; then
        info "no app's errors read yet — the scheduled doctor (06:00) reads each app's log every night"; return 0
    fi
    local s w a f n b tw=0 tf=0
    while IFS=$'\t' read -r s w a f n b; do
        tw=$((tw + w)); tf=$((tf + f))
        (( f == 0 )) || warn "$s: $f kind(s) of fatal error in the last 24 hours — ./mediastack.sh log-errors"
        (( w == 0 )) || info "$s: $w kind(s) of error waiting for acknowledgement$( (( b )) && echo " ($b back again)")"
    done < <(logerr_summary)
    (( tw + tf )) || ok "app errors: nothing waiting, no fatal in 24 hours"
    if leak_gate_closed; then info "the leak gate holds the VPN group stopped: the apps that call it log errors until it reopens"; fi
}

report_sec_log_errors() { # per app, the counts — never the lines (they can hold paths and names)
    local rows="" s w a f n b
    [[ -d "$LOGERR_DIR" ]] || { report_unavailable logs "none read yet: the scheduled doctor reads them every night"; return 0; }
    while IFS=$'\t' read -r s w a f n b; do
        rows+=$(jq -cn --arg s "$s" --arg w "$w" --arg a "$a" --arg f "$f" --arg n "$n" --arg b "$b" \
            '{name: $s, waiting: ($w | tonumber), acknowledged: ($a | tonumber), back_again: ($b | tonumber), fatal_24h: ($f | tonumber), new_24h: ($n | tonumber)}')$'\n'
    done < <(logerr_summary)
    jq -cs --arg at "$(report_now)" '{observed_at: $at, source: "logs",
        status: (if any(.[]; .fatal_24h > 0) then "fail" elif any(.[]; .waiting > 0) then "warn" else "ok" end), items: .}' <<<"$rows"
}

# ---- in every restore point: a rollback brings back the acknowledgements as they were ----
logerr_point_save() { # logerr_point_save DEST — every app's state, one archive (nothing when none yet)
    compgen -G "$LOGERR_DIR/*.tsv" >/dev/null || return 0
    sudo tar -C "$LOGERR_DIR" --exclude='./.*' -czf "$1/log-errors.tar.gz" .
}
logerr_point_restore() { # logerr_point_restore POINT SVC — its state as the point had it; a point from before (or none for it): left as it is
    local a="$1/log-errors.tar.gz"
    [[ -f "$a" ]] && sudo tar -tzf "$a" 2>/dev/null | grep -xF "./$2.tsv" >/dev/null || return 0
    install -d -m 700 "$LOGERR_DIR"; repo_owned "$LOGERR_DIR"
    sudo tar -C "$LOGERR_DIR" -xzf "$a" "./$2.tsv" && repo_owned "$LOGERR_DIR/$2.tsv" \
        && info "$2: its acknowledged log errors as they were at the point — one acknowledged since waits again"
}

# ---- the verb ----
cmd_log_errors() { # log-errors [list | show <app> <n> | ack <app> <n>... | unack <app> <n>...]
    load_env
    local sub=${1:-list}; (( $# )) && shift
    case "$sub" in
        list)  (( $# == 0 )) || die "usage: log-errors [list]"; logerr_list ;;
        show)  (( $# == 2 )) || die "usage: log-errors show <app> <number>"; logerr_show "$1" "$2" ;;
        ack|unack)
            (( $# >= 2 )) || die "usage: log-errors $sub <app> <number>..."
            logerr_set "$sub" "$@" ;;
        *) die "log-errors: unknown '$sub' (list, show, ack, unack)" ;;
    esac
}

logerr_app_file() { # logerr_app_file APP -> its state file; dies naming the apps that have one
    local f; f=$(logerr_file "$1")
    [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ && -f "$f" ]] && { echo "$f"; return 0; }
    die "log-errors: no errors recorded for '$1' — apps with some: $(cd "$LOGERR_DIR" 2>/dev/null && ls -1 -- *.tsv 2>/dev/null | sed 's/\.tsv$//' | paste -sd' ' || echo none)"
}

logerr_list() {
    [[ -d "$LOGERR_DIR" ]] || { info "no app's errors read yet — the scheduled doctor (06:00) reads them every night"; return 0; }
    local f s any=0 apps off
    apps=$(logerr_apps)
    for s in $apps; do
        f=$(logerr_file "$s")
        awk -F'\t' -v s="$s" -v now="$EPOCHSECONDS" '
            function ago(t) { return t ? int((now - t) / 86400) "d ago" : "never" }
            NF >= 10 && ($2 == "F" || $2 == "E") {
                st = ($2 == "F" ? "fatal" : ($5 == 1 ? "acknowledged" : "WAITING (" $7 ")"))
                printf "%-14s #%-4s %-24s last %-9s %s\n", s, $1, st, ago($4), $9 }' <(logerr_current "$s" "$f")
        any=1
    done
    (( any )) || info "no errors recorded"
    off=$(( $(compgen -G "$LOGERR_DIR/*.tsv" | wc -l) - $(wc -w <<<"$apps") ))
    (( off <= 0 )) || info "not listed: $off app(s) no longer enabled — what they recorded is kept, for if they come back"
    echo "Acknowledge: ./mediastack.sh log-errors ack <app> <number>...   the line itself: log-errors show <app> <number>"
}

logerr_show() {
    local f num lv first last ack _ad why counts sig smp st d c days=""
    f=$(logerr_app_file "$1") || exit 1   # said: an app with nothing recorded
    [[ "$2" =~ ^[0-9]+$ ]] || die "log-errors: '$2' is not a number"
    IFS=$'\t' read -r num lv first last ack _ad why counts sig smp < <(awk -F'\t' -v n="$2" 'NF >= 10 && $1 == n' "$f") || true
    [[ -n "${num:-}" ]] || die "log-errors: $1 has no #$2 (./mediastack.sh log-errors lists them)"
    case "$lv" in F) st="fatal — told every night it occurs" ;; W) st="warning — the weekly roll-up" ;;
                  *) [[ "$ack" == 1 ]] && st="error — acknowledged" || st="error — waiting ($why)" ;; esac
    for d in ${counts//,/ }; do c=${d#*:}; days+="$(date -u -d "@$(( ${d%%:*} * 86400 ))" +%m-%d) ×$c, "; done
    printf '%s #%s, %s\n  kind:   %s\n  a line: %s\n  first:  %s\n  last:   %s\n  days:   %s\n' "$1" "$num" "$st" "$sig" "$smp" \
        "$(date -d "@$first" '+%Y-%m-%d %H:%M')" "$( (( last )) && date -d "@$last" '+%Y-%m-%d %H:%M' || echo -)" "${days%, }"
}

logerr_set() { # logerr_set ack|unack APP N... — each one marked; one not there refuses the whole change
    local how=$1 s=$2 f tmp n; shift 2
    f=$(logerr_app_file "$s") || exit 1   # said: an app with nothing recorded
    for n in "$@"; do
        [[ "$n" =~ ^[0-9]+$ ]] || die "log-errors: '$n' is not a number — nothing changed"
        awk -F'\t' -v n="$n" 'NF >= 10 && $1 == n { ok = 1 } END { exit !ok }' "$f" || die "log-errors: $s has no #$n — nothing changed (./mediastack.sh log-errors)"
    done
    logerr_lock
    tmp=$(mktemp "$LOGERR_DIR/.tmp.XXXXXX")
    awk -F'\t' -v OFS='\t' -v nums=" $* " -v how="$how" -v today=$(( ${LOGERR_NOW:-$EPOCHSECONDS} / 86400 )) -v s="$s" '
        NF >= 10 && index(nums, " " $1 " ") {
            if ($2 == "W") { print "#" $1 " is a warning: never waits, nothing to acknowledge" > "/dev/stderr" }
            else if (how == "ack") { $5 = 1; $6 = today; $7 = "-"; if ($2 == "F") print s " #" $1 ": fatal is still told every night it occurs" > "/dev/stderr" }
            else { $5 = 0; $7 = "unacknowledged" }
        }
        { print }' "$f" > "$tmp"
    mv -f "$tmp" "$f"; repo_owned "$f"
    ok "$s: $* $( [[ "$how" == ack ]] && echo "acknowledged — quiet unless it bursts, creeps or returns" || echo "waiting again — in the next nightly message")"
}
