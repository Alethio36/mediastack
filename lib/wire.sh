#!/usr/bin/env bash
# lib/wire.sh — the `wire` engine: idempotent app-to-app configuration.
# The shared plumbing (api, ensure_*, readiness and gates, the loop and
# cmd_wire); each service's code lives in its folder, services/<name>/.
# Sourced by the entrypoint; relies on lib/common.sh primitives and the
# entrypoint's service/render helpers.

# ================================================================= wire ====
# Idempotent app-to-app configuration: read live state, compare intent
# (labels + .env), apply only the delta. Safe to re-run forever.
WIRE_DRY=0
WIRE_CHANGES=0
WIRE_PENDING_YOU=0   # steps only a person can take (a key pasted after an app's own first-run page): said by --verify, never drift
WIRE_FAILS=0
# The order is the services' own: each folder's wire.tsv says what it needs,
# wants and offers (lib/wirefile.sh), and wire takes a turn per family in the
# order those make (rel_order) — the loop below. A service's setup is its
# <family>_wire, found by its name; CI checks each names a family with a
# wire.tsv (scripts/check-registries.sh).
# setups that write without observing (one big settings blob): their dry-run
# always says "would", so --verify cannot read drift from them. Each says so
# itself: a `blind` line in its wire.tsv (Bazarr, Seerr).
# LazyLibrarian is not (29 Nov 2026): its settings are read from config.ini, compared
WIRE_VERIFY=0
# shellcheck disable=SC2034  # read by wire_arrs_ready (services/_arr/arr.sh)
WIRE_ARRS_OK=0   # wire_arrs_ready passed this run
wire_is_blind() { rel_load; local f; for f in $(wire_members "$1"); do (( ${WF_BLIND[$f]:-0} )) && return 0; done; return 1; }   # wire_is_blind FAMILY — its wire.tsv says blind
WIRE_FAIL_LIST=()   # one line per failure, named by its step, for the summary
export WIRE_STEP=""   # the turn running (wire_turn sets it); exported: scripts/dryrun-live.sh tags a write with the turn that made it
wfail() {
    fail "$@"; WIRE_FAILS=$((WIRE_FAILS+1))
    # "<step>: <first line>", always: the read-back finds a failure's step by
    # that prefix (wire_unanswered_roles). The summary drops it where the
    # message already starts with its step — dropped here, the read-back took
    # "authentik refused the sign-in title" for four steps (found live, Nov 2026)
    local M; _mask "${1%%$'\n'*}"   # the summary is printed and notified too: no secret an app put in the message (lib/common.sh)
    WIRE_FAIL_LIST+=("${WIRE_STEP:+$WIRE_STEP: }$M")
    wire_unanswered_take && WIRE_FAIL_UNANSWERED+=("$(( ${#WIRE_FAIL_LIST[@]} - 1 ))")   # this failure followed a call that got no answer
    return 0
}

# ---- a call that got no answer (MVP step 3) ----
# The app may still have made the change, after the timeout. Every API helper
# marks such a call (api_timed_out, from inside its $( ): a file, not a
# variable); the failure that follows it is noted as unanswered; when the run
# ends, each turn that had one is read back with its own `wire <family> --verify`
# in a separate process: nothing missing, and those failures are taken back.
# A family that writes blind (its wire.tsv) cannot be read back: its stand.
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
wire_unanswered_roles() { # the turns (families) with an unanswered failure, once each
    local i; for i in "${WIRE_FAIL_UNANSWERED[@]}"; do echo "${WIRE_FAIL_LIST[i]%%: *}"; done | sort -u
}
wire_unanswered_cleanup() { [[ -n "$WIRE_UNANSWERED_F" ]] && rm -f "$WIRE_UNANSWERED_F"; return 0; }
wire_recheck() { # when the run ends: read back each turn that had a call go unanswered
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
            # take this turn's unanswered failures off; the others keep their place (re-indexed)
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
# A wire step (a setup, <family>_wire, or a connect) reports a failure with
# wfail and returns 0: the failure is counted, the run goes on, and the
# summary at the end exits 1. A step returning 1 would end the whole run at the
# error trap (scripts/test-wire.sh holds this) — one that must stop what
# follows it says so with wire_halt. A helper may return 1 to its caller.

WIRE_PENDS=0   # a preview waited on something the real run creates first (w_pends)
w_pends() { info "$1"; WIRE_PENDS=1; }   # w_pends "what waits on what" — said, and the dry run's closing note follows
w_would() { # w_would "description" -> 0 if execution should proceed
    WIRE_CHANGES=$((WIRE_CHANGES+1))
    if (( WIRE_DRY )); then echo "  would: $1"; return 1; fi
    info "$1"
}

w_pending_you() { # w_pending_you "description" — a step only you can take, not yet taken: --verify and --dry-run say it, never as drift
    # (wire cannot do it, so it is no difference wire would put right: every check after an install failed on
    # Wizarr's key, the person's one-time step — found by the matrix, 22 Dec 2026)
    WIRE_PENDING_YOU=$((WIRE_PENDING_YOU+1))
    echo "  pending you: $1"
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

# wire_gate SVC... — what isn't up: its own wiring skipped with a per-item FAIL (rc 1: the caller's section
# returns), the rest of wire goes on — one app down stopped every wire before, so disable radarr left radarr in
# Prowlarr while Kavita boot-looped (the matrix, g02 g09, 25 Dec 2026). A member of the VPN group held by the
# leak gate still stops wire: up alone would not start it, and the gate is the news
wire_gate() {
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
    wfail "Cannot wire: not running: ${missing% } — its part skipped. Start it: ./mediastack.sh up (then wait for healthy: status), then run this again"
    return 1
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

wire_services() { # the enabled services a wire setup touches — from the wire.tsv files, so a new one can't be missed
    local s
    rel_load
    for s in "${WF_SERVICES[@]}"; do
        declare -F "${WF_FAMILY[$s]//-/_}_wire" >/dev/null || continue
        if svc_enabled "$s"; then echo "$s"; fi
    done
}

wire_members() { rel_load; local s; for s in "${WF_SERVICES[@]}"; do [[ "${WF_FAMILY[$s]}" == "$1" ]] && echo "$s"; done; return 0; }   # wire_members FAMILY -> its services
wire_sections() { rel_load; local s; for s in "${WF_SERVICES[@]}"; do echo "${WF_FAMILY[$s]}"; done | sort -u; }   # the names `wire` takes: every family
wire_section_set() { # wire_section_set NAME — WIRE_SECTION: the family `wire NAME` runs (an arr instance: its family); dies on a name it does not take
    rel_load
    case "$1" in   # renamed with MVP 12b stage 4b (Dec 2026): sections are named for their service
        qbit)  die "wire: 'qbit' is now 'qbittorrent' — ./mediastack.sh wire qbittorrent" ;;
        panel) die "wire: 'panel' is now 'olivetin' — ./mediastack.sh wire olivetin" ;;
    esac
    if [[ -n "${WF_FAMILY[$1]:-}" ]]; then WIRE_SECTION=${WF_FAMILY[$1]}; return 0; fi
    if [[ " $(wire_sections | paste -sd' ' -) " == *" $1 "* ]]; then WIRE_SECTION=$1; return 0; fi
    wire_usage
}

# ---- the loop (docs/design-wire.md, MVP 12b stage 4b) ----
# A turn per family, in the order the wire.tsv files make (rel_order): its
# setup (<family>_wire), then its pairs. A pair is one consumer's need or want,
# run at the turn of whichever of the consumer and its picked providers comes
# last — the edges put there the app whose API is called. At a turn: the
# family's own pairs, in its wire.tsv's order; then <family>_wire_done, where
# a setup has steps that must follow its connects; then the pairs its code
# connects for others. A gather is collected by its provider's own setup.
#
# Stopping without the error trap (a step returning 1 would end the run):
# wire_halt. In a setup or a session: it has no session this run — said by
# it — and the pairs its code connects wait for a run where it has one. In a
# connect: that consumer's remaining pairs and its family's _wire_done wait.
#
# Sessions (wire_session): before a family's code connects a pair, its setup
# must have run without halting — or, where it did not run (`wire <family>`
# of another), its <family>_session signs in, once a run (found by its name;
# none: it needs no sign-in). `wire <family>`: its setup and every pair it is
# in, either side.
WIRE_SECTION=all   # what `wire` was given: all, or one family
WIRE_TURN_TAG=""   # the running turn's place, "3 of 17" (wire_run): its header carries it (hr)
WIRE_HALT=0
wire_halt() { WIRE_HALT=1; }
declare -A WIRE_OWN=() WIRE_FOR=()
WIRE_TURNS=()
WIRE_SKIPPED=""
wire_picked() { # wire_picked REL — WIRE_PICKED: the providers its pairs connect, the one picked or every enabled one (in this shell: a setting the pick cannot honour stops wire here, once)
    local p
    WIRE_PICKED=()
    if [[ "${REL_CHOOSE[$1]}" == one ]]; then
        role_pick_set "$1"; [[ -z "$ROLE_PICKED" ]] || WIRE_PICKED=("$ROLE_PICKED")
    else
        for p in $(rel_offered_by "$1"); do if svc_enabled "$p"; then WIRE_PICKED+=("$p"); fi; done
    fi
}
WIRE_PICKED=()
wire_offers() { local s; for s in $(wire_members "$1"); do [[ " ${WF_OFFER[$s]} " == *" $2 "* ]] && return 0; done; return 1; }   # wire_offers FAMILY REL
wire_plan() { # wire_plan SECTION — the turns (WIRE_TURNS) and each one's pairs, "CONSUMER REL" per line (WIRE_OWN, WIRE_FOR)
    local sec=$1 c r p f fam turn i
    local -A idx=()
    rel_load
    WIRE_OWN=(); WIRE_FOR=()
    mapfile -t WIRE_TURNS < <(rel_order)
    for i in "${!WIRE_TURNS[@]}"; do idx[${WIRE_TURNS[i]}]=$i; done
    for c in "${WF_SERVICES[@]}"; do
        svc_enabled "$c" || continue
        fam=${WF_FAMILY[$c]}
        for r in ${WF_RELS[$c]}; do
            [[ "${REL_SHAPE[$r]}" == pair ]] || continue
            if [[ "$sec" != all && "$fam" != "$sec" ]] && ! wire_offers "$sec" "$r"; then continue; fi
            turn=$fam
            wire_picked "$r"
            for p in "${WIRE_PICKED[@]}"; do
                f=${WF_FAMILY[$p]}
                if (( ${idx[$f]:-0} > ${idx[$turn]:-0} )); then turn=$f; fi
            done
            if [[ "$turn" == "$fam" ]]; then WIRE_OWN[$turn]+="$c $r"$'\n'; else WIRE_FOR[$turn]+="$c $r"$'\n'; fi
        done
    done
}
wire_run() { # wire_run SECTION — `all`, or a family: every turn it is in, in order
    local sec=$1 fam n=0 i=0
    WIRE_SECTION=$sec
    wire_plan "$sec"
    # a section not enabled has no turn: its setup says so, and its pairs (undone where code for it exists) run at theirs
    if [[ "$sec" != all && " ${WIRE_TURNS[*]} " != *" $sec "* ]]; then wire_turn "$sec" 1; fi
    # the turns that will show, counted first: each one's header says where the run is ("3 of 17")
    for fam in "${WIRE_TURNS[@]}"; do wire_turn_shows "$sec" "$fam" && n=$((n + 1)); done
    for fam in "${WIRE_TURNS[@]}"; do
        WIRE_TURN_TAG=""; if wire_turn_shows "$sec" "$fam"; then i=$((i + 1)); WIRE_TURN_TAG="$i of $n"; fi
        if [[ "$sec" == all || "$fam" == "$sec" ]]; then wire_turn "$fam" 1
        elif [[ -n "${WIRE_OWN[$fam]:-}${WIRE_FOR[$fam]:-}" ]]; then wire_turn "$fam" 0; fi
    done
    # shellcheck disable=SC2034  # read by hr (lib/common.sh): a turn's header carries its place
    WIRE_TURN_TAG=""; WIRE_STEP=""
}
wire_turn_shows() { # wire_turn_shows SECTION FAMILY — rc 0 when its turn runs and says something (its setup, or pairs of its own)
    if [[ "$1" == all || "$2" == "$1" ]]; then
        declare -F "${2//-/_}_wire" >/dev/null || [[ -n "${WIRE_OWN[$2]:-}${WIRE_FOR[$2]:-}" ]]
    else
        [[ -n "${WIRE_OWN[$2]:-}${WIRE_FOR[$2]:-}" ]]
    fi
}
wire_turn() { # wire_turn FAMILY SETUP — its setup (SETUP 1), then its pairs
    local fam=$1 fn c r stop=" " line
    local -a own=() others=()
    if (( WIRE_VERIFY )) && wire_is_blind "$fam"; then WIRE_SKIPPED+="$fam "; return 0; fi
    [[ -z "$WIRE_UNANSWERED_F" ]] || : > "$WIRE_UNANSWERED_F"   # a timeout belongs to the turn it happened in
    WIRE_STEP=$fam
    mapfile -t own < <(printf '%s' "${WIRE_OWN[$fam]:-}")
    mapfile -t others < <(printf '%s' "${WIRE_FOR[$fam]:-}")
    fn="${fam//-/_}_wire"
    if (( $2 )) && declare -F "$fn" >/dev/null; then
        WIRE_HALT=0; "$fn"
        # its word on its session: halted, none this run (said) — its own code's
        # pairs wait. Not enabled (a section of its own, no turn): no word — its
        # undo code (a disconnect) needs no session of an app that is not there
        if [[ " ${WIRE_TURNS[*]} " == *" $fam "* ]]; then
            if (( WIRE_HALT )); then WIRE_SESSION[$fam]=no; else WIRE_SESSION[$fam]=ok; fi
        fi
    elif (( ${#own[@]} + ${#others[@]} )); then
        if (( $2 )); then hr "wire: $fam"; else hr "wire: $fam — for what ${WIRE_SECTION} is in"; fi
    fi
    for line in "${own[@]}"; do
        read -r c r <<<"$line"
        [[ "$stop" == *" $c "* ]] && continue
        WIRE_HALT=0; relation_connect "$c" "$r"
        if (( WIRE_HALT )); then stop+="$c "; fi
    done
    fn="${fam//-/_}_wire_done"
    if (( $2 )) && [[ "$stop" == " " && "${WIRE_SESSION[$fam]:-}" == ok ]] && declare -F "$fn" >/dev/null; then "$fn"; fi
    for line in "${others[@]}"; do
        read -r c r <<<"$line"
        relation_connect "$c" "$r"
    done
}
declare -A WIRE_SESSION=()   # family -> ok | no, this run: its setup's word, else its session's
wire_session() { # wire_session FAMILY — WIRE_SESSION[FAMILY]: ok when its code may call its API (its setup ran and did not halt, else its <family>_session, once a run; none: no sign-in needed), no when not (said)
    # called bare, never in a condition: a condition would switch errexit off inside the session
    local fn="${1//-/_}_session" asked=$WIRE_HALT
    [[ -z "${WIRE_SESSION[$1]:-}" ]] || return 0
    WIRE_SESSION[$1]=ok
    if declare -F "$fn" >/dev/null; then
        WIRE_HALT=0; "$fn"
        if (( WIRE_HALT )); then WIRE_SESSION[$1]=no; fi
    fi
    WIRE_HALT=$asked   # its halt is its own, not the connect's that asked
}

oneline() { # an app's (multi-line JSON) reply, for a message: one line, no stray space at either end (it showed as "refused )"), 200 characters
    # cut by bash, not by `| head -c`: on a reply over ~16 KB, head stopped
    # reading while sed still wrote, and under pipefail the 141 killed the run
    # that was about to explain an error (found Nov 2026)
    local s; s=$(tr -s '[:space:]' ' ' <<<"$1" | sed 's/^ //; s/ $//')
    printf '%s' "${s:0:200}"
}

wire_usage() { die "usage: wire [$(wire_sections | paste -sd'|' -)] [--dry-run|--verify]"; }

cmd_wire() {
    load_env; render
    # never while an update or backup has the stack (it stops and recreates the
    # apps wire talks to); inside one — up's re-point during an update — it is
    # already held, and maint_lock lets it through
    maint_lock wire 0
    local section given=""
    WIRE_SECTION=all
    while [[ $# -gt 0 ]]; do case "$1" in
        --dry-run) WIRE_DRY=1; shift ;;
        --verify)  WIRE_DRY=1; WIRE_VERIFY=1; shift ;;
        *)  # one section: a second one used to replace the first, unsaid (found live, 17 Nov 2026)
            [[ -z "$given" ]] || die "wire takes one app at a time — '$given' and '$1' were both given. Run it once per app, or ./mediastack.sh wire for all of them"
            given=$1
            if [[ "$1" != all ]]; then wire_section_set "$1"; fi
            shift ;;
    esac; done
    section=$WIRE_SECTION
    if (( WIRE_VERIFY )); then
        hr "wire --verify: checking for drift, touching nothing"
        [[ "$section" != all ]] && wire_is_blind "$section" \
            && die "wire --verify: '$section' writes without observing, so drift cannot be read from it (its wire.tsv says blind)"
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
    local pending_before=""
    (( WIRE_DRY || WIRE_VERIFY )) || pending_before=$(compose_pending)
    WIRE_UNANSWERED_F=$(mktemp); on_exit wire_unanswered_cleanup
    wire_run "$section"
    WIRE_STEP=""
    echo
    if (( WIRE_VERIFY )); then
        [[ -n "$WIRE_SKIPPED" ]] && info "not verifiable (write blind, skipped): ${WIRE_SKIPPED% }"
        if (( WIRE_FAILS )); then
            fail "wire --verify: $WIRE_FAILS check(s) could not run:"; wire_fail_summary; exit 1
        elif (( WIRE_CHANGES )); then
            fail "wire --verify: $WIRE_CHANGES drift item(s) — see the would: lines above. Apply: ./mediastack.sh wire"; exit 1
        fi
        if (( WIRE_PENDING_YOU )); then ok "wire --verify: no drift — $WIRE_PENDING_YOU step(s) only you can take, pending (above)"
        else ok "wire --verify: no drift"; fi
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
