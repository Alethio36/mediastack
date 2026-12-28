#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-interrupt.sh — interruptions wait for people (lib/interrupt.sh, step 12a.4):
#   * every raw restart, recreate or stop is in a function that calls the gate,
#     or says on its line (or the comment line above it) why it need not
#     (gate-ok: <why>) — as test-inspect-cache holds them to the cache
#   * the gate: nobody in use goes ahead unasked; --now goes ahead and says
#     whom it interrupts; a timer's run waits (UPDATE_DEFER_*), then proceeds
#     or skips — each skip told to ops, and past UPDATE_DEFER_SKIP_MAX in a
#     row it goes ahead (a run that goes ahead starts the count again) — and
#     goes ahead at once with deferral off; at a terminal it
#     asks — a terminal on stdin, whatever records stdout; anything else (the
#     panel, a script) is not now, naming --now; who
#     was agreed to is not asked about again in the run, a new app is
#   * what a restart reaches: Traefik everyone, gluetun its group, the portal
#     the apps behind its gate, anything else itself — enabled ones only
#   * Traefik's counters: the activity routes' answers below 400 summed,
#     others ignored; a sample records the first count, a rise (or counting
#     again after Traefik restarted) as now, no change as before; "in use"
#     within ACTIVITY_WINDOW only; who is named — Jellyfin's people, the
#     others by app; counters that cannot be read are said aside, never
#     taken for someone in use
#   * the household's notice only when a user-facing app is reached, its
#     pause only when someone was using it
#   * up's gate sees the running containers compose recreates: a definition
#     or an image not the running one's; stopped ones and unchanged ones not
#
#   scripts/test-interrupt.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# ---- the rule: every raw mutation is gated, or says why not ----
bad=""
for f in mediastack.sh lib/*.sh services/*/*.sh; do
    bad+=$(awk -v F="$f" '
        /^[a-zA-Z_][a-zA-Z0-9_]*\(\) *\{/ { fn = $1; sub(/\(\).*/, "", fn) }
        { line[NR] = $0; owner[NR] = fn }
        /interrupt_gate / && !/^[[:space:]]*#/ { gated[fn] = 1 }
        END {
            for (n = 1; n <= NR; n++) {
                l = line[n]
                if (l ~ /^[[:space:]]*#/) continue
                if (l !~ /sudo docker (restart|stop|kill|rm)([^a-z]|$)|(^|[^a-zA-Z_])DC (restart|stop|up|down|rm)([^a-z]|$)/) continue
                if (l ~ /gate-ok:/ || (n > 1 && line[n - 1] ~ /^[[:space:]]*# gate-ok:/)) continue
                if (gated[owner[n]]) continue
                printf " %s:%d(%s)", F, n, owner[n]
            }
        }' "$f")
done
[[ -z "$bad" ]] || { echo "FAIL: a restart, recreate or stop that asks nobody — call interrupt_gate in its function, or say why not (gate-ok: <why>):$bad" >&2; exit 1; }
rule_checked=1

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
checks=$rule_checked

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
: > "$ENV_FILE"; mkdir -p "$STATE_DIR"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }
sleep() { echo "slept $1" >> "$T/slept"; }

keep() { eval "$(declare -f "$1" | sed "1s/^$1 /real_$1 /")"; }       # keep NAME: the real one, before a stub replaces it
restore() { eval "$(declare -f "real_$1" | sed "1s/^real_$1 /$1 /")"; }   # restore NAME: the real one back
keep interrupt_expand; keep inuse_lines

# ---- at a terminal: stdin is what answers; the run's record takes stdout off it (lib/runs.sh) ----
{ declare -f interrupt_can_ask; echo 'interrupt_can_ask > "$1"; echo "rc=$?"'; } > "$T/ask.sh"
if command -v script >/dev/null; then
    out=$(script -qec "bash $T/ask.sh $T/stdout" /dev/null </dev/null | tr -d '\r')
    [[ "$out" == *"rc=0"* ]] || fail_ "stdin a terminal, stdout recorded: it asks [$out]"; pass
fi
[[ "$(bash "$T/ask.sh" /dev/null </dev/null)" == "rc=1" ]] || fail_ "no terminal on stdin (the panel): it does not ask"; pass

# ---- the gate ----
INUSE=""
inuse_lines() { [[ -z "$INUSE" ]] || printf '%b\n' "$INUSE"; }
interrupt_expand() { printf '%s\n' "$@"; }
SCHED=1; scheduled_run() { (( SCHED == 0 )); }
TTY=1; interrupt_can_ask() { (( TTY == 0 )); }
ANSWER=n; confirm() { echo "asked: $1" >> "$T/asked"; [[ "$ANSWER" == y ]]; }
reset() { INTERRUPT_NOW=0 INTERRUPT_AGREED="" INTERRUPT_WAITED=0 SCHED=1 TTY=1; rm -f "$T/asked" "$T/slept"; }
gate() { GRC=0; interrupt_gate "$@" > "$T/out" 2>&1 || GRC=$?; out=$(cat "$T/out"); }   # in this shell: what it agreed to stays

reset; gate "the update" jellyfin
[[ $GRC == 0 && ! -e "$T/asked" ]] || fail_ "nobody in use: it goes ahead, unasked"; pass

INUSE='jellyfin\talice playing in Jellyfin'
reset; INTERRUPT_NOW=1; gate "the update" jellyfin
[[ $GRC == 0 && "$INTERRUPT_AGREED" == jellyfin ]] || fail_ "--now: it goes ahead, and remembers whom it went over [rc $GRC, agreed '$INTERRUPT_AGREED']"; pass
[[ "$out" == *"goes ahead now (--now), interrupting: alice playing in Jellyfin"* ]] || fail_ "--now says whom it interrupts: $out"; pass

reset; printf 'UPDATE_DEFER_IF_ACTIVE=false\n' > "$ENV_FILE"; SCHED=0; gate "the scheduled update" everyone
[[ $GRC == 0 && ! -e "$T/slept" ]] || fail_ "a timer's run, deferral off: at once"; pass

notify() { echo "$1|$2|$4" >> "$T/ops"; }
reset; printf 'UPDATE_DEFER_IF_ACTIVE=true\nUPDATE_DEFER_RETRY_MIN=30\nUPDATE_DEFER_MAX_MIN=0\nUPDATE_DEFER_ACTION=skip\nUPDATE_DEFER_SKIP_MAX=2\n' > "$ENV_FILE"; SCHED=0; rm -f "$T/ops"
gate "the scheduled update" everyone
[[ $GRC == 1 && "$out" == *"SKIPPING this run"*"1 of at most 2 in a row"* ]] || fail_ "a timer's run past its longest wait, skip: not now, said [$out]"; pass
[[ "$(cat "$T/ops")" == "ops|The scheduled update skipped|warning" ]] || fail_ "a skip is told to ops, every time [$(cat "$T/ops")]"; pass
reset; SCHED=0; gate "the scheduled update" everyone
[[ $GRC == 1 && "$out" == *"2 of at most 2"* ]] || fail_ "a second skip in a row [$out]"; pass
reset; SCHED=0; rm -f "$T/ops"; gate "the scheduled update" everyone
[[ $GRC == 0 && "$out" == *"skipped 2 time(s) in a row already: going ahead"* && "$(cat "$T/ops")" == "ops|The scheduled update went ahead|warning" ]] \
    || fail_ "past UPDATE_DEFER_SKIP_MAX in a row: it goes ahead, ops told [$out]"; pass
[[ ! -e "$STATE_DIR/$(interrupt_skip_key "the scheduled update")" ]] || fail_ "gone ahead: the run of skips starts again"; pass
reset; SCHED=0; gate "the scheduled backup" everyone; reset; SCHED=0; INUSE=""; gate "the scheduled backup" everyone; INUSE='jellyfin\talice playing in Jellyfin'
[[ ! -e "$STATE_DIR/$(interrupt_skip_key "the scheduled backup")" ]] || fail_ "a run that finds nobody in use ends the run of skips"; pass
reset; sed -i 's/SKIP_MAX=2/SKIP_MAX=0/' "$ENV_FILE"; SCHED=0; gate "the scheduled backup" everyone
[[ $GRC == 0 ]] || fail_ "UPDATE_DEFER_SKIP_MAX=0: it never skips"; pass
sed -i 's/=skip/=proceed/' "$ENV_FILE"; reset; SCHED=0; gate "the scheduled update" everyone
[[ $GRC == 0 && "$out" == *"going ahead (UPDATE_DEFER_ACTION=proceed)"* ]] || fail_ "a timer's run past its longest wait, proceed: it goes ahead [$out]"; pass

# it waits, asking again each retry, and goes once nobody is in use
reset; printf 'UPDATE_DEFER_IF_ACTIVE=true\nUPDATE_DEFER_RETRY_MIN=30\nUPDATE_DEFER_MAX_MIN=180\nUPDATE_DEFER_ACTION=skip\n' > "$ENV_FILE"; SCHED=0
inuse_lines() { echo x >> "$T/asks"; (( $(wc -l < "$T/asks") > 2 )) || printf 'navidrome\tsomeone in Navidrome (2 min ago)\n'; }   # a file: the gate asks in a subshell
gate "the scheduled backup" everyone
[[ $GRC == 0 && "$(cat "$T/slept")" == $'slept 1800\nslept 1800' && $INTERRUPT_WAITED == 3600 ]] \
    || fail_ "a timer's run waits a retry at a time until nobody is in use [rc $GRC, $(paste -sd, "$T/slept"), waited $INTERRUPT_WAITED]"; pass
inuse_lines() { [[ -z "$INUSE" ]] || printf '%b\n' "$INUSE"; }

# at a terminal: asked
reset; TTY=0; ANSWER=n; gate "Kavita's restart" kavita
[[ $GRC == 1 && "$(cat "$T/asked")" == "asked: Go ahead now?" && "$out" == *"would interrupt: alice playing in Jellyfin"* && "$out" != *"not now"* ]] \
    || fail_ "at a terminal it names who and asks; no: not now, its caller says what it left undone [$out]"; pass
reset; TTY=0; ANSWER=y; gate "Kavita's restart" kavita
[[ $GRC == 0 && "$INTERRUPT_AGREED" == jellyfin ]] || fail_ "at a terminal, yes: it goes ahead, remembering whom it went over"; pass
rm -f "$T/asked"; gate "Traefik's restart" traefik
[[ $GRC == 0 && ! -e "$T/asked" ]] || fail_ "agreed once: not asked again in the run"; pass
INUSE='jellyfin\talice playing in Jellyfin\nkavita\tsomeone in Kavita (1 min ago)'; ANSWER=n; gate "Traefik's restart" traefik
[[ $GRC == 1 && -e "$T/asked" && "$out" == *"someone in Kavita"* && "$out" != *alice* ]] || fail_ "someone new: asked about them alone [$out]"; pass

# nobody to ask (the panel, a script): not now, naming --now
INUSE='jellyfin\talice playing in Jellyfin'
reset; CMD=up; gate "up (it recreates jellyfin)" jellyfin
[[ $GRC == 1 && "$out" == *"not now — it would interrupt: alice playing in Jellyfin"*"./mediastack.sh up … --now"* ]] \
    || fail_ "no terminal: not now, saying who and how to go ahead anyway [$out]"; pass
restore inuse_lines; restore interrupt_expand

# ---- what a restart reaches ----
printf 'COMPOSE_PROFILES=traefik,gluetun,qbittorrent,navidrome,jellyfin,authentik\n' > "$ENV_FILE"
svc_enabled_managed() { printf '%s\n' jellyfin navidrome qbittorrent traefik; }
vpn_group() { echo qbittorrent; }
svc_managed_where() { [[ "$1 $2" == "mediastack.auth gate" ]] && printf '%s\n' navidrome sonarr; }
eq() { [[ "$2" == "$3" ]] || fail_ "$1: got [$2], want [$3]"; }
eq "Traefik: everyone" "$(interrupt_expand traefik | paste -sd' ')" "jellyfin navidrome qbittorrent traefik"; pass
eq "gluetun: its group" "$(interrupt_expand gluetun | paste -sd' ')" "gluetun qbittorrent"; pass
eq "the portal: the apps behind its gate, enabled ones" "$(interrupt_expand authentik | paste -sd' ')" "authentik navidrome"; pass
eq "anything else: itself, if enabled" "$(interrupt_expand jellyfin kavita | paste -sd' ')" "jellyfin"; pass
unset -f svc_enabled_managed vpn_group svc_managed_where

# ---- Traefik's counters ----
METRICS='# HELP traefik_router_requests_total How many HTTP requests are processed on a router, partitioned by service, status code, protocol, and method.
traefik_router_requests_total{code="200",method="GET",protocol="http",router="activity-navidrome-api@file",service="navidrome@file"} 12
traefik_router_requests_total{code="206",method="GET",protocol="http",router="activity-navidrome-api@file",service="navidrome@file"} 3
traefik_router_requests_total{code="401",method="GET",protocol="http",router="activity-navidrome-api@file",service="navidrome@file"} 40
traefik_router_requests_total{code="200",method="POST",protocol="http",router="activity-audiobookshelf@file",service="audiobookshelf@file"} 1.5e+06
traefik_router_requests_total{code="200",method="GET",protocol="http",router="navidrome@file",service="navidrome@file"} 999'
svc_enabled() { [[ "$1" == traefik ]]; }; svc_cname() { echo "ms-$1"; }
sudo() { case "$1 $2" in "docker exec") printf '%s\n' "$METRICS" ;; "docker inspect") echo "${TRAEFIK_RUNNING:-true}" ;; esac; }
eq "the activity routes' answers below 400, summed; others ignored" "$(activity_read | sort | paste -sd'|')" "activity-audiobookshelf 1500000|activity-navidrome-api 15"; pass
# Traefik not running (an install's first start: not made yet) is its own answer, asked of Docker before any exec
rc=0; why=$(TRAEFIK_RUNNING=false activity_read) || rc=$?
[[ "$rc" == 2 && "$why" == "Traefik is not running" ]] || fail_ "Traefik not running: rc 2, said [$rc $why]"; pass

ROUTERS="activity-navidrome-api"
activity_routers() { printf '%s\n' $ROUTERS; }
COUNT=15; activity_read() { echo "activity-navidrome-api $COUNT"; }
now=$(date +%s)
activity_sample
read -r c chg first < "$STATE_DIR/activity-activity-navidrome-api"
[[ "$c" == 15 && "$chg" == 0 && $(( now - first )) -lt 5 ]] || fail_ "the first sample records the count, no use yet [$c $chg $first]"; pass
activity_recent navidrome >/dev/null && fail_ "a first count is no use"; pass
COUNT=15; activity_sample
read -r _ chg _ < "$STATE_DIR/activity-activity-navidrome-api"; [[ "$chg" == 0 ]] || fail_ "no change: no use"; pass
COUNT=20; activity_sample
read -r c chg _ < "$STATE_DIR/activity-activity-navidrome-api"
[[ "$c" == 20 && $(( now - chg )) -lt 5 ]] || fail_ "a rise is use, now [$c $chg]"; pass
[[ "$(activity_recent navidrome)" -lt 5 ]] || fail_ "used just now: in use"; pass
printf '20 %s %s\n' "$(( now - ACTIVITY_WINDOW - 1 ))" "$first" > "$STATE_DIR/activity-activity-navidrome-api"
activity_recent navidrome >/dev/null && fail_ "used longer ago than the window: not in use"; pass
COUNT=0; activity_sample
read -r c chg _ < "$STATE_DIR/activity-activity-navidrome-api"
[[ "$c" == 0 && "$chg" == "$(( now - ACTIVITY_WINDOW - 1 ))" ]] || fail_ "Traefik restarted, nothing since: the count starts again, no use [$c $chg]"; pass
COUNT=4; activity_sample
read -r c chg _ < "$STATE_DIR/activity-activity-navidrome-api"; [[ "$c" == 4 && $(( now - chg )) -lt 5 ]] || fail_ "counting again after the restart: use"; pass
activity_read() { echo "Traefik's counters are unreadable: no such container"; return 1; }
why=$(activity_sample) && fail_ "unreadable counters: said, not a sample"; [[ "$why" == *unreadable* ]] || fail_ "unreadable: why [$why]"; pass
# the timer's sample: Traefik restarted by a run changing the stack is not a failure; with nothing changing it, it is
( load_env() { :; }; MAINT_LOCK=$T/maint.lock; : > "$MAINT_LOCK"; MAINT_LOCKED=0
  ( exec 9<"$MAINT_LOCK"; flock 9; while sleep 0.2; do :; done ) & holder=$!
  for _ in $(seq 1 50); do flock -n "$MAINT_LOCK" true || break; sleep 0.1; done
  rc=0; out=$( (cmd_activity) 2>&1 ) || rc=$?
  kill "$holder"; wait "$holder" 2>/dev/null || true   # let go before any verdict: a failing check must not leave it running
  (( rc == 0 )) || fail_ "counters unreadable while another run holds the stack: no failure [$out]"
  [[ "$out" == *"another run is changing the stack"* ]] || fail_ "…and it says why it skipped [$out]"
  out=$( (cmd_activity) 2>&1 ) && fail_ "counters unreadable, nothing changing the stack: a failure [$out]"
  [[ "$out" == *"unreadable"* ]] || fail_ "…naming why [$out]" ); pass

# who is named
activity_read() { echo "activity-navidrome-api 30"; }
svc_label() { [[ "$1 $2" == "navidrome mediastack.activity" ]] && echo "/rest/stream"; return 0; }
jellyfin_playing() { echo "alice, bob"; }
eq "who is using what" "$(inuse_lines jellyfin navidrome kavita | paste -sd'|')" $'jellyfin\talice, bob playing in Jellyfin|navidrome\tsomeone in Navidrome (0 min ago)'; pass
# Traefik not running: nobody reaches an app through it — no one behind it, and no warning (found live 28 Dec
# 2026: an install's first start warned "No such container: mediastack-traefik")
activity_read() { echo "Traefik is not running"; return 2; }
out=$(inuse_lines jellyfin navidrome 2>&1)
[[ "$out" == $'jellyfin\talice, bob playing in Jellyfin' ]] || fail_ "Traefik not running: Jellyfin still asked, nobody behind Traefik, nothing warned [$out]"; pass
activity_read() { echo "Traefik's counters are unreadable: wget: bad address"; return 1; }
out=$(inuse_lines navidrome 2>&1)
[[ "$out" == *"cannot tell who uses the apps behind Traefik — Traefik's counters are unreadable"* ]] || fail_ "Traefik running and unreadable: still warned [$out]"; pass
# counters unreadable (Traefik before its new config loads, found live 8 Dec 2026: the
# warning was read as someone in use, and the upgrade refused): said on stderr, nobody counted
activity_read() { echo "Traefik's counters are unreadable: connection refused"; return 1; }
jellyfin_playing() { :; }; rm -f "$STATE_DIR"/activity-*
lines=$(inuse_lines navidrome 2>"$T/err")
[[ -z "$lines" && "$(cat "$T/err")" == *"cannot tell who uses the apps behind Traefik"* ]] || fail_ "unreadable counters: nobody in use, said aside [$lines]"; pass
INTERRUPT_NOW=0 INTERRUPT_AGREED="" interrupt_gate "the upgrade" navidrome >/dev/null 2>&1 || fail_ "unreadable counters and nobody in Jellyfin: the gate goes ahead"; pass
unset -f svc_enabled svc_cname sudo svc_label jellyfin_playing

# ---- the household's notice ----
notify_interruption() { echo "notice: $1" >> "$T/notice"; }
interrupt_expand() { printf '%s\n' "$@"; }
notifies_users() { [[ "$1" == jellyfin ]]; }
printf 'NOTIFY_GRACE=30\n' > "$ENV_FILE"; rm -f "$T/notice" "$T/slept"
INTERRUPT_AGREED="" interrupt_notice "T" "B" qbittorrent >/dev/null
[[ ! -e "$T/notice" ]] || fail_ "nothing user-facing reached: no notice"; pass
INTERRUPT_AGREED="" interrupt_notice "Jellyfin maintenance" "B" jellyfin >/dev/null
[[ "$(cat "$T/notice")" == "notice: Jellyfin maintenance" && ! -e "$T/slept" ]] || fail_ "user-facing: the notice; nobody in it: no pause"; pass
INTERRUPT_AGREED=jellyfin interrupt_notice "Jellyfin maintenance" "B" jellyfin >/dev/null
[[ "$(cat "$T/slept")" == "slept 30" ]] || fail_ "someone in it: the pause after the notice"; pass
restore interrupt_expand; unset -f notifies_users

# ---- what up recreates ----
render() { RENDERED_JSON='{"services": {"jellyfin": {"image": "jellyfin/jellyfin:10"}, "kavita": {"image": "kavita:1"},
    "navidrome": {"image": "navidrome:2"}, "seerr": {"image": "seerr:3"}}}'; }
c_inspect() { jq -n '[
    {State: {Status: "running"}, Image: "sha:jf", Config: {Labels: {"com.docker.compose.service": "jellyfin", "com.docker.compose.config-hash": "h-jf"}}},
    {State: {Status: "running"}, Image: "sha:kv-old", Config: {Labels: {"com.docker.compose.service": "kavita", "com.docker.compose.config-hash": "h-kv"}}},
    {State: {Status: "running"}, Image: "sha:nd", Config: {Labels: {"com.docker.compose.service": "navidrome", "com.docker.compose.config-hash": "h-nd-old"}}},
    {State: {Status: "exited"}, Image: "sha:old", Config: {Labels: {"com.docker.compose.service": "seerr", "com.docker.compose.config-hash": "old"}}}]'; }
DC() { [[ "$*" == "config --hash *" ]] && printf 'jellyfin h-jf\nkavita h-kv\nnavidrome h-nd\nseerr h-se\n'; }
sudo() { [[ "$1 $2 $3" == "docker image inspect" ]] && jq -n '[{Id: "sha:jf", RepoTags: ["jellyfin/jellyfin:10"]}, {Id: "sha:kv-new", RepoTags: ["kavita:1"]}, {Id: "sha:nd", RepoTags: ["navidrome:2"]}]'; }
eq "a new image, a changed definition: recreated; unchanged, stopped: not" "$(up_recreates | paste -sd' ')" "kavita navidrome"; pass

echo "OK test-interrupt: $checks checks"
