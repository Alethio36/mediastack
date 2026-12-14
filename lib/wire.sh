#!/usr/bin/env bash
# lib/wire.sh — the `wire` engine: idempotent app-to-app configuration.
# The shared plumbing (api, ensure_*, readiness and gates, the role registry
# and cmd_wire); each role's code lives with its service in services/<name>/.
# Sourced by the entrypoint; relies on lib/common.sh primitives and the
# entrypoint's service/render helpers.

# ================================================================= wire ====
# Idempotent app-to-app configuration: read live state, compare intent
# (labels + .env), apply only the delta. Safe to re-run forever.
WIRE_DRY=0
WIRE_CHANGES=0
WIRE_FAILS=0
# The roles `wire` drives, in the order `wire all` runs them. This is the single
# source of truth for the role list: arg validation, the usage string, and
# dispatch all derive from it. Order is load-bearing — seerr signs in via
# jellyfin's admin and wizarr's first-run UI wants jellyfin claimed first, so
# jellyfin precedes both; authentik precedes jellyfin, whose portal sign-in
# needs the LDAP token `wire authentik` fetches (one `wire` finishes a fresh
# install). To add an integration: append its role here and define a matching
# wire_<role> function in its service's folder (services/<name>/<name>.sh);
# CI checks every role has exactly one.
# lazylibrarian before prowlarr: prowlarr registers it with the key wire switches on
# clamav after the arrs and lazylibrarian: it switches the import gate on in each, with their keys
# apprise before bazarr, authentik, cleanuparr, seerr, audiobookshelf: each points its own notifications at the hub (wire.tsv: want notifications)
# authentik before cleanuparr: its sign-in through the portal is proven against the portal's applied setup
WIRE_ROLES=(qbit deluge transmission arr lazylibrarian clamav prowlarr apprise bazarr authentik cleanuparr dispatcharr jellyfin seerr wizarr audiobookshelf kavita navidrome panel)
# roles that write without observing (one big settings blob): their dry-run
# always says "would", so --verify cannot read drift from them. Each says so
# itself: a `blind` line in its wire.tsv (MVP 12b stage 4 — Bazarr, Seerr).
# LazyLibrarian is not (29 Nov 2026): its settings are read from config.ini, compared
WIRE_VERIFY=0
# shellcheck disable=SC2034  # read by wire_arrs_ready (services/_arr/arr.sh)
WIRE_ARRS_OK=0   # wire_arrs_ready passed this run
wire_is_blind() { rel_load; (( ${WF_BLIND[$1]:-0} )); }   # wire_is_blind ROLE — its wire.tsv says blind
WIRE_FAIL_LIST=()   # one line per failure, named by its step, for the summary
WIRE_STEP=""        # the step running (cmd_wire sets it)
wfail() {
    fail "$@"; WIRE_FAILS=$((WIRE_FAILS+1))
    # "<step>: <first line>", always: the read-back finds a failure's step by
    # that prefix (wire_unanswered_roles). The summary drops it where the
    # message already starts with its step — dropped here, the read-back took
    # "authentik refused the sign-in title" for four steps (found live, Nov 2026)
    WIRE_FAIL_LIST+=("${WIRE_STEP:+$WIRE_STEP: }${1%%$'\n'*}")
    wire_unanswered_take && WIRE_FAIL_UNANSWERED+=("$(( ${#WIRE_FAIL_LIST[@]} - 1 ))")   # this failure followed a call that got no answer
    return 0
}

# ---- a call that got no answer (MVP step 3) ----
# The app may still have made the change, after the timeout. Every API helper
# marks such a call (api_timed_out, from inside its $( ): a file, not a
# variable); the failure that follows it is noted as unanswered; when the run
# ends, each role that had one is read back with its own `wire <role> --verify`
# in a separate process: nothing missing, and those failures are taken back.
# A role that writes blind (WIRE_BLIND) cannot be read back: its stand.
WIRE_UNANSWERED_F=""     # made by cmd_wire; one line per call that got no answer since the last failure
WIRE_FAIL_UNANSWERED=()  # indexes into WIRE_FAIL_LIST of failures that followed one
WIRE_LATE_WAIT=20        # seconds an app gets to finish late before it is read back
api_timed_out() { # api_timed_out CURL-RC -> rc 0 when it was a timeout (marked for wire's read-back)
    (( $1 == 28 )) || return 1
    [[ -n "$WIRE_UNANSWERED_F" ]] && echo x >> "$WIRE_UNANSWERED_F"
    return 0
}
wire_unanswered_take() { # a call got no answer since the last failure: say so once, and forget it
    [[ -n "$WIRE_UNANSWERED_F" && -s "$WIRE_UNANSWERED_F" ]] || return 1
    : > "$WIRE_UNANSWERED_F"
}
wire_unanswered_roles() { # the roles with an unanswered failure, once each
    local i; for i in "${WIRE_FAIL_UNANSWERED[@]}"; do echo "${WIRE_FAIL_LIST[i]%%: *}"; done | sort -u
}
wire_unanswered_cleanup() { [[ -n "$WIRE_UNANSWERED_F" ]] && rm -f "$WIRE_UNANSWERED_F"; return 0; }
wire_recheck() { # when the run ends: read back each role that had a call go unanswered
    local role out rc i n
    local -a keep=() still=()
    (( ${#WIRE_FAIL_UNANSWERED[@]} )) || return 0
    hr "wire: reading back what got no answer"
    info "an app did not answer in time — it may have made the change late: waiting ${WIRE_LATE_WAIT}s, then reading back"
    sleep "$WIRE_LATE_WAIT"
    for role in $(wire_unanswered_roles); do
        if wire_is_blind "$role"; then
            warn "$role: it writes blind, so it cannot be read back — check it in its own page, or run: ./mediastack.sh wire $role"
            continue
        fi
        # its own process, with the usual timeouts (not an API_TIMEOUT this run was given)
        rc=0; out=$(env -u API_TIMEOUT MAINT_LOCKED=1 "$SCRIPT_DIR/mediastack.sh" wire "$role" --verify 2>&1) || rc=$?
        if (( rc == 0 )); then
            # take this role's unanswered failures off; the others keep their place (re-indexed)
            n=0; keep=(); still=()
            for i in "${!WIRE_FAIL_LIST[@]}"; do
                if [[ " ${WIRE_FAIL_UNANSWERED[*]} " == *" $i "* ]]; then
                    if [[ "${WIRE_FAIL_LIST[i]%%: *}" == "$role" ]]; then n=$((n + 1)); continue; fi
                    still+=("${#keep[@]}")
                fi
                keep+=("${WIRE_FAIL_LIST[i]}")
            done
            WIRE_FAIL_LIST=("${keep[@]}"); WIRE_FAIL_UNANSWERED=("${still[@]}"); WIRE_FAILS=$((WIRE_FAILS - n))
            ok "$role: read back — everything is in place, so the $n failure(s) from calls that got no answer are taken back"
        else
            warn "$role: read back — not everything is in place; its failure(s) stand:"
            grep -E 'would:|FAIL' <<<"$out" | sed -n 1,8p | sed 's/^/    /' || true
        fi
    done
}
wire_apply_settings() { # wire_apply_settings "PENDING-BEFORE" — recreate what wire's own .env writes changed
    # (the stack's admin names, say: authentik's worker reserves them at start).
    # Only what became pending during this run: anything pending before is up's to apply.
    local after s new=()
    after=$(compose_pending)
    # compose_pending's lines are for reading: "x (stopped)", "x (new)" are not
    # settings wire changed — only a bare name is (its definition changed).
    # Found live: "authentik-ldap (stopped)" was handed to compose as a name.
    while read -r s; do
        [[ "$s" =~ ^[A-Za-z0-9_.-]+$ ]] || continue
        if ! grep -qx "$s" <<<"$1"; then new+=("$s"); fi
    done <<<"$after"
    (( ${#new[@]} )) || return 0
    # whoever is using one is asked about first (lib/interrupt.sh); not now: up applies them later
    if ! interrupt_gate "recreating ${new[*]} (wire changed settings they read only at start)" "${new[@]}"; then
        warn "wire changed settings ${new[*]} read only at start — applied by: ./mediastack.sh up, once they have finished"
        return 0
    fi
    info "wire changed settings these read only at start — recreating: ${new[*]}"
    local out
    out=$(DC up -d "${new[@]}" 2>&1) || wfail "recreating ${new[*]} failed — compose: $(oneline "$out") — apply with: ./mediastack.sh up"
}
wire_fail_summary() { # the failures again, together, after everything else scrolled past
    # each named by its step once: "jellyfin: jellyfin rejected …" reads "jellyfin rejected …"
    local f step rest first
    for f in "${WIRE_FAIL_LIST[@]}"; do
        step=${f%%: *}; rest=${f#*: }
        first=${rest%%[ :]*}; first=${first%"'s"}
        if [[ "$f" == *": "* && "$first" == "$step" ]]; then echo "  - $rest"; else echo "  - $f"; fi
    done
}
# A wire step (wire_<role>) reports a failure with wfail and returns 0: the
# failure is counted, the run goes on to the next app, and the summary at the
# end exits 1. A step returning 1 would end the whole run at the error trap
# (scripts/test-wire.sh holds this). A helper may return 1 to its caller.

WIRE_PENDS=0   # a preview waited on something the real run creates first (w_pends)
w_pends() { info "$1"; WIRE_PENDS=1; }   # w_pends "what waits on what" — said, and the dry run's closing note follows
w_would() { # w_would "description" -> 0 if execution should proceed
    WIRE_CHANGES=$((WIRE_CHANGES+1))
    if (( WIRE_DRY )); then echo "  would: $1"; return 1; fi
    info "$1"
}

api_unanswered() { # api_unanswered METHOD SECONDS -> why a call that timed out failed: unanswered, which a write may survive
    if [[ "$1" == GET ]]; then echo "no answer within ${2}s"
    else echo "no answer within ${2}s — the change may still have been made: wire reads it back at the end"; fi
}

api() { # api METHOD URL APIKEY [json-body] -> body on stdout, rc from http
    # API_TIMEOUT (seconds, default 20): a call the app answers only after
    # slow work of its own sets it for that one call (API_TIMEOUT=180 api ...)
    local m="$1" u="$2" k="$3" b="${4:-}" out code
    out=$(scurl -sS -m "${API_TIMEOUT:-20}" -X "$m" -H "X-Api-Key: $k" -H "Content-Type: application/json" \
          ${b:+-d "$b"} -w '\n%{http_code}' "$u" 2>&1) \
        || { local rc=$?; if api_timed_out "$rc"; then api_unanswered "$m" "${API_TIMEOUT:-20}"; else echo "$out"; fi; return 1; }
    code=${out##*$'\n'}; echo "${out%$'\n'*}"
    [[ "$code" =~ ^2 ]]
}

# The two reconcile primitives every wire recipe is built on. Rule that keeps
# them small: a nuance that recurs across services earns a primitive; a
# one-off stays inline in its recipe — never a per-case flag on the primitive.
#
# ensure_field <svc> <endpoint> <key> <cur_json> <field> <want> <noun>
#   Idempotent single-field set for a JSON config API that round-trips its whole
#   object. <cur_json> is what the caller already GET from <endpoint>; <field> is
#   a top-level scalar key. If it already equals <want>, report and skip; else,
#   w_would-gated, PUT the object with .<field>=<want> and report. <noun> labels
#   the evidence line; a rejected PUT fails loud via wfail.
ensure_field() {
    local svc="$1" endpoint="$2" key="$3" cur="$4" field="$5" want="$6" noun="$7" have
    have=$(jq -r --arg f "$field" '.[$f] // empty' <<<"$cur" 2>/dev/null)
    [[ "$have" == "$want" ]] && { ok "$svc: $noun '$have'"; return 0; }
    w_would "$svc: set $noun to '$want'" || return 0
    api PUT "$endpoint" "$key" "$(jq -c --arg f "$field" --arg v "$want" '.[$f]=$v' <<<"$cur")" >/dev/null \
        && ok "$svc: $noun set to '$want'" \
        || wfail "$svc: $noun update rejected — set it in its UI"
}

# ensure_resource <exists> <would_desc> <ok_msg> <fail_msg> -- <create-cmd...>
#   Create-if-missing skeleton. <exists> is "yes" when the caller has already
#   found the resource present in the live list — the caller owns the observe
#   and the match (patterns and whitespace handling differ per API). When
#   missing: w_would-gated, run <create-cmd>, capturing its output so a failure
#   carries the API's own words. <ok_msg> covers both already-present and
#   just-created; <fail_msg> gets the API response appended.
ensure_resource() {
    local exists="$1" would="$2" okmsg="$3" failmsg="$4"; shift 4
    [[ "${1:-}" == -- ]] && shift
    [[ "$exists" == yes ]] && { ok "$okmsg"; return 0; }
    w_would "$would" || return 0
    local out
    if out=$("$@"); then ok "$okmsg"
    else wfail "$failmsg — API said: $(head -c180 <<<"$out")"; fi
}

wire_gate() { # refuse to wire what isn't up
    local s missing=""
    for s in "$@"; do
        svc_enabled "$s" || continue
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || missing+="$s "
    done
    [[ -n "$missing" ]] || return 0
    if leak_gate_closed; then   # held stopped by a proven leak: up alone would not start them
        local group; group=" $(vpn_group | paste -sd' ') "   # read whole: grep -q in a pipe dies of SIGPIPE under pipefail
        for s in $missing; do
            if [[ "$group" == *" $s "* ]]; then leak_gate_refuse "Cannot wire: $s is in the VPN group"; fi
        done
    fi
    die "Cannot wire: not running: $missing
  Start the stack first: ./mediastack.sh up   (then wait for healthy: status)"
}

# http_ready [--until EPOCH] SVC URL OK_RE [curl-args...] — poll URL until it
# answers with an HTTP status matching OK_RE, or API_WAIT (or EPOCH, a shared
# deadline across several calls) runs out. The ONE API-readiness wait: a
# container being "running", even "healthy", doesn't prove the app answers
# from the host through its published port (gluetun's namespace, warm-up).
# 000 = no socket. On timeout: wfail with the last status, return 1.
# Asked every second for its first HTTP_READY_FAST seconds (most apps answer
# within seconds of starting: a 5-second step lost ~2.5 s a wait, on a first
# wire's ~15 waits), every 5 after; "waiting" is said about every 5 seconds.
API_WAIT=90
HTTP_READY_FAST=30
http_ready() {
    local until=0 svc url re code t0 deadline now said
    [[ "${1:-}" == --until ]] && { until="$2"; shift 2; }
    svc="$1" url="$2" re="$3"; shift 3
    t0=$(date +%s)
    if (( until )); then deadline=$until; else deadline=$(( t0 + API_WAIT )); fi
    said=$t0
    while :; do
        # curl already prints 000 when there is no socket — no "|| echo 000"
        code=$(scurl -s -m 5 -o /dev/null -w '%{http_code}' "$@" "$url" 2>/dev/null) || true
        [[ "${code:=000}" =~ $re ]] && return 0
        if (( $(date +%s) >= deadline )); then
            wfail "$svc's API never became ready within $(( deadline - t0 ))s (last: HTTP $code) — inspect: ./mediastack.sh logs $svc"
            return 1
        fi
        now=$(date +%s)
        if (( now - t0 < HTTP_READY_FAST )); then sleep 1; else sleep 5; fi
        now=$(date +%s)
        (( now - said >= 5 )) && { said=$now; info "waiting for $svc's API ($(( now - t0 ))s)..."; }
    done
}

wire_services() { # the enabled services the wire roles touch — derived, so a new role can't be missed
    local r s
    for r in "${WIRE_ROLES[@]}"; do
        case "$r" in
            qbit) s=qbittorrent ;;
            arr)  arr_instances; continue ;;
            *)    s=$r ;;       # every other role is named for its service
        esac
        if svc_enabled "$s"; then echo "$s"; fi
    done
}

oneline() { # an app's (multi-line JSON) reply, for a message: one line, no stray space at either end (it showed as "refused )"), 200 characters
    # cut by bash, not by `| head -c`: on a reply over ~16 KB, head stopped
    # reading while sed still wrote, and under pipefail the 141 killed the run
    # that was about to explain an error (found Nov 2026)
    local s; s=$(tr -s '[:space:]' ' ' <<<"$1" | sed 's/^ //; s/ $//')
    printf '%s' "${s:0:200}"
}

wire_usage() { local IFS='|'; die "usage: wire [${WIRE_ROLES[*]}] [--dry-run|--verify]"; }

cmd_wire() {
    load_env; render
    # never while an update or backup has the stack (it stops and recreates the
    # apps wire talks to); inside one — up's re-point during an update — it is
    # already held, and maint_lock lets it through
    maint_lock wire 0
    local section="all" given=""
    while [[ $# -gt 0 ]]; do case "$1" in
        --dry-run) WIRE_DRY=1; shift ;;
        --verify)  WIRE_DRY=1; WIRE_VERIFY=1; shift ;;
        *)  local r matched=""
            [[ "$1" == all ]] && matched=1
            for r in "${WIRE_ROLES[@]}"; do [[ "$1" == "$r" ]] && { matched=1; break; }; done
            [[ -n "$matched" ]] || wire_usage
            # one section: a second one used to replace the first, unsaid (found live, 17 Nov 2026)
            [[ -z "$given" ]] || die "wire takes one app at a time — '$given' and '$1' were both given. Run it once per app, or ./mediastack.sh wire for all of them"
            given=$1; section="$1"; shift ;;
    esac; done
    if (( WIRE_VERIFY )); then
        hr "wire --verify: checking for drift, touching nothing"
        [[ "$section" != all ]] && wire_is_blind "$section" \
            && die "wire --verify: '$section' writes without observing, so drift cannot be read from it (see WIRE_BLIND)"
    elif (( WIRE_DRY )); then
        hr "wire --dry-run: showing changes, touching nothing"
    fi
    # the first wire on a deployment takes a restore point first, always (it
    # was a question whose answer was Yes; docs/design-install.md)
    if (( ! WIRE_DRY )) && [[ ! -f "$WIRED_FILE" && -z "$(state_get wire-restore-taken)" ]]; then
        info "First wire on this deployment — a restore point first"
        if signin_is authentik; then authentik_first_pass_settle; fi   # the point's stop would start its first pass over
        backup_take manual "before the first wire"
        state_set wire-restore-taken yes   # once, however the run ends
        # the backup bounced every container — let the apps come back before
        # wiring their APIs; the VPN group only if the gate let it start again
        local settle=() group=" "
        mapfile -t settle < <(wire_services)
        if leak_gate_closed; then
            group=" $(vpn_group | paste -sd' ') "
            info "the leak gate holds the VPN group stopped ($(leak_gate_reason)) — not waiting for it"
            local s keep=(); for s in "${settle[@]}"; do [[ "$group" == *" $s "* ]] || keep+=("$s"); done
            settle=("${keep[@]}")
        fi
        info "waiting for Docker's verdict on the wired apps after the restore point (up to ${START_WAIT}s)..."
        (( ${#settle[@]} == 0 )) || wait_verdict "${settle[@]}" \
            || warn "not settled: $VERDICT_BAD — wiring anyway; anything that refuses gets a per-item FAIL and a re-run picks it up"
    fi
    # dispatch by the WIRE_ROLES registry: `all` runs every role in order,
    # a section runs its one wire_<role>. Both resolve the function by name,
    # so there is no second list to keep in sync with the one above.
    local role skipped="" pending_before=""
    (( WIRE_DRY || WIRE_VERIFY )) || pending_before=$(compose_pending)
    WIRE_UNANSWERED_F=$(mktemp); on_exit wire_unanswered_cleanup
    if [[ "$section" == all ]]; then
        for role in "${WIRE_ROLES[@]}"; do
            if (( WIRE_VERIFY )) && wire_is_blind "$role"; then skipped+="$role "; continue; fi
            : > "$WIRE_UNANSWERED_F"   # a timeout belongs to the role it happened in
            WIRE_STEP=$role; "wire_$role"
        done
    else
        WIRE_STEP=$section; "wire_$section"
    fi
    WIRE_STEP=""
    echo
    if (( WIRE_VERIFY )); then
        [[ -n "$skipped" ]] && info "not verifiable (write blind, skipped): ${skipped% }"
        if (( WIRE_FAILS )); then
            fail "wire --verify: $WIRE_FAILS check(s) could not run:"; wire_fail_summary; exit 1
        elif (( WIRE_CHANGES )); then
            fail "wire --verify: $WIRE_CHANGES drift item(s) — see the would: lines above. Apply: ./mediastack.sh wire"; exit 1
        fi
        ok "wire --verify: no drift"
    elif (( WIRE_DRY )); then
        info "dry-run complete: $WIRE_CHANGES change(s) would be applied. Run without --dry-run to apply."
        if (( WIRE_PENDS )); then info "note: the previews marked as pending above resolve mid-run — the real run creates what they wait on first."; fi
    else
        mkdir -p "$LOCAL_DIR"; touch "$WIRED_FILE"; repo_owned "$LOCAL_DIR" "$WIRED_FILE"
        WIRE_STEP=apply; wire_apply_settings "$pending_before"; WIRE_STEP=""
        wire_recheck
        if [[ "$section" == all ]] && svc_enabled gluetun && ! leak_gate_closed; then vpn_pf_sync; fi   # the forwarded port (services/gluetun/portfwd.sh)
        if (( WIRE_FAILS )); then
            fail "wire finished with $WIRE_FAILS failure(s):"
            wire_fail_summary
            info "Fix them, then re-run ./mediastack.sh wire — completed items just skip."
            exit 1
        fi
        ok "wire complete. Verify: ./mediastack.sh doctor   Credentials: ./mediastack.sh credentials"
    fi
}
