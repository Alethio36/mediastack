#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-logerrors.sh — the apps' errors by kind (lib/logerrors.sh,
# docs/design-host-health.md "Each app's errors"):
#   * a line's shape: numbers, ids, addresses, paths, quoted text and colour
#     codes out — a thousand timeouts are one kind
#   * the labels decide: an arr's [Error] and [Fatal] and [Warn], an
#     exception left out, a logger name holding "error" not counted, an app
#     with no warning pattern counts none
#   * numbers within an app, never given twice (a lost "#next" line too)
#   * a new kind told, and waiting every night until acknowledged; fatal every
#     night, acknowledged or not; warnings never nightly, in the weekly roll-up
#   * acknowledged: a burst, a creep and a return each wait again; normal
#     days and a rate within its swing stay quiet; judged from the
#     acknowledgement on
#   * ack and unack: one kind of one app; a number not there changes nothing
#   * the message: by weight (fatal, back, new, waiting), 10 lines, the rest
#     counted; nothing on a quiet night
#   * restore points carry the state; a rollback brings an app's back
#   * the report and doctor: counts, never lines
#   * a line's time is Docker's stamp (first, last, its day), the stamp off
#     before the labels; a JSON line's kind is its message; a line logged in
#     one of the stack's own runs (its record) or 5 minutes after is the run's;
#     an app no longer enabled is not listed or counted, its record kept
# Sources the real entrypoint (minus its last line, main "$@"); Docker,
# notify and the state are stubs, the files live in the scratch directory.
#
#   scripts/test-logerrors.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

LOGERR_DIR="$T/le"; mkdir -p "$LOGERR_DIR"
declare -A ST=()
state_get() { echo "${ST[$1]:-}"; }
state_set() { ST[$1]=$2; }
repo_owned() { :; }
sudo() { "$@"; }
leak_gate_closed() { return 1; }
svc_enabled_managed() { printf '%s\n' sonarr radarr; }   # what is enabled: the apps listed, the report's and doctor's
svc_shard() { printf '%s\n' "$@"; }
svc_label() { # the arrs' labels as their compose files say; "plain": none
    case "$1:$2" in
        sonarr:mediastack.errors) echo '\[(Error|Fatal)\]' ;;
        sonarr:mediastack.errors.fatal) echo '\[Fatal\]' ;;
        sonarr:mediastack.warnings) echo '\[Warn\]' ;;
        sonarr:mediastack.errors.except) echo 'Indexer is disabled' ;;
    esac
}
norm() { awk "$LOGERR_AWK_NORM"' { print norm($0) }' <<<"$1"; }
DAY=86400

# ---- a line's shape ----
[[ "$(norm $'\e[31m[Error] Couldn\'t connect to http://10.0.0.5:9696/api after 30.5s (id 7f3a9c21e4b8d6f0)')" \
    == "[Error] Couldn't connect to <url> after <n>s (id <id>)" ]] || fail_ "a shape: $(norm $'\e[31m[Error] Couldn\'t connect to http://10.0.0.5:9696/api after 30.5s (id 7f3a9c21e4b8d6f0)')"; pass
# an apostrophe in prose is no quote (found live, 22 Dec 2026: it ate the start of ErsatzTV's lines); a token
# single-quoted as a quote is
[[ "$(norm "[22:31:00 WRN] The migration '20250101_Fix_Names' won't run in a transaction. If it's stopped")" == "[<n> WRN] The migration <q> won't run in a transaction. If it's stopped" ]] \
    || fail_ "apostrophes kept, a quoted name out: $(norm "[22:31:00 WRN] The migration '20250101_Fix_Names' won't run in a transaction. If it's stopped")"; pass
[[ "$(norm "[Error] Couldn't reach the users' share, it's 'down' (code=5)")" == "[Error] Couldn't reach the users' share, it's <q> (code=<n>)" ]] || fail_ "apostrophes in and after words kept"; pass
# a search term is what a person typed: one kind for every search, and never what was searched for (the test box,
# 31 Dec 2026: Jellyfin's search plugin, Meilisearch stopped — a kind per term, the terms in the nightly message)
a=$(norm "[10:31:00] [ERR] [33] Jellyfin.Plugin.Meilisearch.MeilisearchClientWrapper: Error searching Meilisearch for term 'a mispelt titel'")
[[ "$a" == "$(norm "[10:31:02] [ERR] [33] Jellyfin.Plugin.Meilisearch.MeilisearchClientWrapper: Error searching Meilisearch for term 'another'")" \
   && "$a" == *"for term <q>" ]] || fail_ "two searches, one kind, no term: $a"; pass
[[ "$(norm "[Error] Timeout to 10.0.0.5:9696 after 30s")" == "$(norm "[Error] Timeout to 192.168.1.9:443 after 5s")" ]] || fail_ "two timeouts are one kind"; pass
[[ "$(norm "[Error] Import failed, path does not exist: /data/media/tv/Show (2019)/S01E02.mkv")" == "[Error] Import failed, path does not exist: <path>" ]] \
    || fail_ "a path out: $(norm "[Error] Import failed, path does not exist: /data/media/tv/Show (2019)/S01E02.mkv")"; pass
[[ "$(norm "[Error] Series \"Some Title\" not found (8a1b2c3d-1111-2222-3333-444455556666)")" == "[Error] Series <q> not found (<id>)" ]] || fail_ "quoted text and a GUID out"; pass

# ---- which lines, by the labels ----
LOG=$'[Info] Bootstrap: Starting\n[Error] DownloadClient: Timeout to 10.0.0.1:8080\n[Error] Indexer is disabled for 5 minutes\n[Fatal] Database is locked\n[Warn] Disk space low on 10 folders\n[Info] ErrorHandlerMiddleware: loaded'
out=$(logerr_lines sonarr <<<"$LOG")
[[ "$(grep -c $'^E\t' <<<"$out")" == 1 && "$(grep -c $'^F\t' <<<"$out")" == 1 && "$(grep -c $'^W\t' <<<"$out")" == 1 ]] || fail_ "an error, a fatal, a warning — the exception and a logger's name left out: $out"; pass
out=$(logerr_lines plain <<<"$LOG")
[[ "$(grep -c $'^W\t' <<<"$out")" == 0 && "$(grep -c $'^F\t' <<<"$out")" == 1 ]] || fail_ "no pattern: the words, no warnings counted: $out"; pass
# no pattern: a line another level names is no error, whatever words it holds (found live, 22 Dec 2026)
G=$'2026-12-22T08:31:00Z INFO [vpn] wireguard setup is complete. It may not work, without giving any error message.
[00:31:00 WRN] If an unrecoverable error occurs while this runs
2026-12-22T08:32:00Z ERROR [vpn] cannot connect: error 13
[00:32:00 ERR] Database error
plain words: an error happened'
out=$(logerr_lines plain <<<"$G")
[[ "$(grep -c $'^E\t' <<<"$out")" == 3 && "$out" != *"wireguard setup"* && "$out" != *"unrecoverable"* ]] || fail_ "INFO and WRN lines left out, ERROR, ERR and plain words kept: $out"; pass
# logfmt: level= names it, quoted or not, any case — OliveTin's warning with error="…" in it is no error (the test box, Dec 2026)
L=$'time="2026-12-28T00:06:00Z" level="warning" msg="Failed to read sessions.yaml file" error="open /config/sessions.yaml: no such file"
level=info msg="no error here"
level=WARN msg="error budget low"
level="error" msg="cannot exec" error="exit 1"
level=error msg="failed"'
out=$(logerr_lines plain <<<"$L")
[[ "$(grep -c $'^E\t' <<<"$out")" == 2 && "$out" != *sessions.yaml* && "$out" != *"no error here"* && "$out" != *budget* ]] \
    || fail_ "logfmt: a warning, info or WARN level is no error, level=error is: $out"; pass
out=$(logerr_lines sonarr <<<"[Info] Started, no error so far")
[[ -z "$out" ]] || fail_ "an app with its own pattern: its pattern alone decides: $out"; pass

# ---- one app's nights: merge ----
F="$LOGERR_DIR/sonarr.tsv"; printf '#next\t1\n' > "$F"; EV="$T/ev"
night() { # night DAY < lines — one night's read, DAY nights after T0
    : > "$EV"; logerr_lines sonarr | logerr_merge "$F" "$(( T0 + $1 * DAY ))" "$EV" > "$F.new"; mv "$F.new" "$F"
}
lines() { local i; for (( i = 1; i <= $1; i++ )); do printf '%s\n' "${2//@/$i}"; done; }   # lines N TEMPLATE — N lines, @ the line's number
ack() { ( LOGERR_NOW=$(( T0 + $1 * DAY + 3600 )); logerr_set ack sonarr "$2" ) >/dev/null 2>&1; }   # ack DAY NUM — acknowledged that night
T0=$(( (EPOCHSECONDS / DAY - 40) * DAY + 6 * 3600 ))
printf '%s\n' "[Error] Timeout to 10.0.0.1:8080" "[Error] Timeout to 10.0.0.2:8080" "[Fatal] Database is locked" "[Warn] Slow query 120ms" | night 0
[[ "$(awk -F'\t' '$1=="NEW"' "$EV" | wc -l)" == 1 && "$(awk -F'\t' '$1=="NEW" { print $4 }' "$EV")" == 2 ]] || fail_ "a new kind, its two lines counted: $(cat "$EV")"; pass
grep -qP '^FATAL\t\d+\tF\t1\t' "$EV" && grep -qP '^WARNWEEK\t' "$EV" || fail_ "fatal told, a warning for the week: $(cat "$EV")"; pass
num=$(awk -F'\t' '$1=="NEW" { print $2 }' "$EV")
night 1 </dev/null
grep -qP "^WAIT\t$num\tE\t0\t" "$EV" || fail_ "unacknowledged: waiting the next night, seen or not: $(cat "$EV")"; pass
echo "[Fatal] Database is locked" | night 2
grep -qP '^FATAL\t' "$EV" || fail_ "fatal every night it occurs"; pass
ack 2 "$num"
awk -F'\t' -v n="$num" '$1 == n { exit !($5 == 1) }' "$F" || fail_ "ack marked it"; pass
for d in 3 4 5 6 7 8 9 10 11; do lines $(( 8 + d % 4 )) "[Error] Timeout to 10.0.0.@:8080" | night "$d"
    ! grep -qP "^(WAIT|SPIKE|CREEP|RETURN)\t$num\t" "$EV" || fail_ "acknowledged: normal days are quiet (night $d): $(cat "$EV")"; done; pass
grep -qP "^ACKSEEN\t$num\t" "$EV" || fail_ "acknowledged and seen: counted for the weekly roll-up"; pass
lines 14 "[Error] Timeout to 10.0.0.@:8080" | night 12
! grep -qP "^SPIKE\t" "$EV" || fail_ "a day within its swing is no burst: $(cat "$EV")"; pass
lines 120 "[Error] Timeout to 10.0.0.@:8080" | night 13
grep -qP "^SPIKE\t$num\tE\t120\t.*\tusually ~" "$EV" || fail_ "a burst waits again, its usual rate said: $(cat "$EV")"; pass
awk -F'\t' -v n="$num" '$1 == n { exit !($5 == 0 && $7 == "spike") }' "$F" || fail_ "a burst: waiting, because of a spike"; pass
# a return: acknowledged, gone 16 days, back
ack 13 "$num"
echo "[Error] Timeout to 10.0.0.1:8080" | night 29
grep -qP "^RETURN\t$num\t.*\t16 days gone$" "$EV" || fail_ "back after 14 days: a return: $(cat "$EV")"; pass
# a creep: a fresh kind, acknowledged, two weeks at ~10 then a week at ~25
printf '#next\t1\n' > "$F"; T0=$(( (EPOCHSECONDS / DAY - 25) * DAY + 6 * 3600 ))
echo "[Error] Slow sync of library 1" | night 0; n2=$(awk -F'\t' '$1=="NEW" { print $2 }' "$EV")
ack 0 "$n2"
for d in $(seq 1 14); do lines 10 "[Error] Slow sync of library @" | night "$d"; done
! grep -qP "^CREEP\t" "$EV" || fail_ "steady: no creep"; pass
creep=0; for d in $(seq 15 21); do lines 25 "[Error] Slow sync of library @" | night "$d"; grep -qP "^CREEP\t$n2\t" "$EV" && creep=1; done
(( creep )) || fail_ "a week at more than twice the week before: a creep"; pass

# ---- numbers ----
printf '7\tE\t%s\t%s\t1\t0\t-\t\t[Error] Old one\tx\n' "$EPOCHSECONDS" "$EPOCHSECONDS" > "$F"   # its "#next" line lost
: > "$EV"; printf 'E\t-\t[Error] Brand new\n' | logerr_merge "$F" "$EPOCHSECONDS" "$EV" > "$F.new"; mv "$F.new" "$F"
grep -qP '^NEW\t8\t' "$EV" && grep -qxP '#next\t9' "$F" || fail_ "a number is never given twice: $(cat "$EV")"; pass

# ---- ack, unack ----
out=$( ( logerr_set ack sonarr 99 ) 2>&1 ) && fail_ "a number not there refuses"
[[ "$out" == *"has no #99 — nothing changed"* ]] || fail_ "a number not there: said: $out"; pass
out=$( ( logerr_set ack ghost 1 ) 2>&1 ) && fail_ "an app with nothing recorded refuses"
[[ "$out" == *"no errors recorded for 'ghost'"*"sonarr"* ]] || fail_ "an app not there: the ones with errors named: $out"; pass
( logerr_set unack sonarr 8 ) >/dev/null 2>&1; awk -F'\t' '$1 == 8 { exit !($5 == 0 && $7 == "unacknowledged") }' "$F" || fail_ "unack: waiting again"; pass

# ---- the message ----
msg=$(printf 'sonarr\tNEW\t3\tE\t41\tTimeout <n>\t\nradarr\tSPIKE\t1\tE\t210\tImport failed <path>\tusually ~12 a day\njellyfin\tFATAL\t2\tF\t1\tDatabase locked\t\nsonarr\tWAIT\t5\tE\t0\tOld\t\n' | logerr_message)
[[ "$(sed -n 1p <<<"$msg")" == "Log errors: 1 fatal, 1 back again, 1 new, 1 waiting" ]] || fail_ "the title counts: $msg"; pass
[[ "$(sed -n 2p <<<"$msg")" == "jellyfin #2 FATAL ×1 — Database locked" && "$(sed -n 3p <<<"$msg")" == *"radarr #1 SPIKE ×210 (usually ~12 a day)"* ]] || fail_ "fatal first, then what came back: $msg"; pass
[[ "$msg" == *"log-errors ack <app> <number>"* && "$msg" == *"Fatal is told every night"* ]] || fail_ "how to acknowledge, and that fatal is not silenced: $msg"; pass
big=$(for i in $(seq 14); do printf 'sonarr\tNEW\t%s\tE\t1\tK%s\t\n' "$i" "$i"; done | logerr_message)
[[ "$(grep -c '^sonarr #' <<<"$big")" == 10 && "$big" == *"…and 4 more: ./mediastack.sh log-errors"* ]] || fail_ "10 lines, the rest counted: $big"; pass
[[ -z "$(printf 'sonarr\tACKSEEN\t1\tE\t9\tX\t\nsonarr\tWARNWEEK\t2\tW\t3\tY\t\n' | logerr_message)" ]] || fail_ "nothing new or waiting: no message"; pass
wk=$(printf 'sonarr\tACKSEEN\t1\tE\t9\tX\t\nsonarr\tWARNWEEK\t2\tW\t3\tSlow <n>\t\n' | logerr_weekly)
[[ "$wk" == "Log warnings this week: 1 new kind(s)"*"sonarr #2"*"Slow <n>"*"still recurring"*"sonarr 1"* ]] || fail_ "the weekly roll-up: new warnings, acknowledged errors recurring: $wk"; pass

# ---- the night's run: one message to ops ----
notify() { printf '%s|%s|%s\n' "$1" "$2" "$4" >> "$T/sent"; }
logerr_collect() { printf 'sonarr\tNEW\t3\tE\t41\tTimeout <n>\t\n'; }
rm -f "$T/sent"; ST[logerr-week-at]=$EPOCHSECONDS; logerr_run
[[ "$(cat "$T/sent")" == "ops|Log errors: 1 new|warning" ]] || fail_ "one message to ops: $(cat "$T/sent")"; pass
logerr_collect() { :; }; rm -f "$T/sent"; logerr_run
[[ ! -e "$T/sent" ]] || fail_ "a quiet night sends nothing"; pass
# the weekly roll-up: the first run starts the week, the first roll-up a week on covers everything since
logerr_collect() { printf 'sonarr\tWARNWEEK\t2\tW\t3\tSlow <n>\t\n'; }
unset 'ST[logerr-week-at]' 'ST[logerr-week-from]'; rm -f "$T/sent"; logerr_run
[[ ! -e "$T/sent" && "${ST[logerr-week-at]}" =~ ^[0-9]+$ && -z "${ST[logerr-week-from]:-}" ]] || fail_ "the first run starts the week, sends nothing: $(cat "$T/sent" 2>/dev/null)"; pass
ST[logerr-week-at]=$(( EPOCHSECONDS - 8 * DAY )); rm -f "$T/sent"; logerr_run
[[ "$(cat "$T/sent")" == "ops|Log warnings this week: 1 new kind(s)|info" && "${ST[logerr-week-from]}" =~ ^[0-9]+$ ]] || fail_ "a week on: the roll-up, and the next one from here: $(cat "$T/sent" 2>/dev/null)"; pass
printf '#next\t2\n1\tW\t%s\t%s\t0\t0\tnew\t\t[Warn] Old\tx\n' "$(( EPOCHSECONDS - 3 * DAY ))" "$EPOCHSECONDS" > "$T/w.tsv"
: > "$EV"; printf 'W\t-\t[Warn] Old\n' | logerr_merge "$T/w.tsv" "$EPOCHSECONDS" "$EV" "$(( EPOCHSECONDS - DAY ))" >/dev/null
! grep -q WARNWEEK "$EV" || fail_ "a warning first seen before the last roll-up is not in the next"; pass
: > "$EV"; printf 'W\t-\t[Warn] Old\n' | logerr_merge "$T/w.tsv" "$EPOCHSECONDS" "$EV" "$(( EPOCHSECONDS - 5 * DAY ))" >/dev/null
grep -q WARNWEEK "$EV" || fail_ "one first seen after it is"; pass
# its lock is the repo owner's, whoever made it (found live: the scheduled run is root's)
repo_owned() { echo "$*" >> "$T/owned"; }; rm -f "$T/owned"; ( logerr_lock ); grep -qx "$LOGERR_DIR/.lock" "$T/owned" || fail_ "the lock handed to the repo owner"; pass
repo_owned() { :; }

# ---- restore points ----
mkdir -p "$T/point"; printf '#next\t2\n1\tE\t1\t1\t1\t0\t-\t\tX\tx\n' > "$LOGERR_DIR/radarr.tsv"; touch "$LOGERR_DIR/.lock"
logerr_point_save "$T/point"
[[ "$(tar -tzf "$T/point/log-errors.tar.gz" | sort | paste -sd' ')" == "./ ./radarr.tsv ./sonarr.tsv" ]] || fail_ "the point holds every app's state, no lock: $(tar -tzf "$T/point/log-errors.tar.gz" | paste -sd' ')"; pass
sed -i 's/^1\tE\t1\t1\t1/1\tE\t1\t1\t0/' "$LOGERR_DIR/radarr.tsv"
logerr_point_restore "$T/point" radarr >/dev/null
awk -F'\t' '$1 == 1 { exit !($5 == 1) }' "$LOGERR_DIR/radarr.tsv" || fail_ "a rollback brings the app's acknowledgements back as they were"; pass
logerr_point_restore "$T/point" ghost >/dev/null; [[ ! -e "$LOGERR_DIR/ghost.tsv" ]] || fail_ "an app the point has none for: nothing made"; pass
grep -q 'logerr_point_save "$dest"' lib/backup.sh && grep -q 'logerr_point_restore "$broot/$from" "$m"' lib/backup.sh || fail_ "the backups and restore carry it"; pass

# ---- when a line was logged: Docker's stamp, not the time it was read (the test box, 31 Dec 2026:
#      every error "first seen" at 06:00, the doctor's time) ----
out=$(printf '%s\n' '2026-12-30T11:24:17.220114815Z [Error] CommandExecutor: Http request timed out' '[Error] no stamp here' | logerr_lines sonarr)
[[ "$out" == $'E\t1798629857\t[Error] CommandExecutor: Http request timed out\nE\t-\t[Error] no stamp here' ]] \
    || fail_ "its time from the stamp (UTC), the stamp off the line; none: -: $out"; pass
# the labels see the line without the stamp: theirs anchor at ^ (ErsatzTV's)
( svc_label() { [[ "$2" != mediastack.errors ]] || echo '^\[[0-9:.]+ (ERR|FTL)\]'; }
  out=$(echo '2026-12-30T04:20:33.935161232Z [20:20:33 ERR] An error occurred using the connection to database' | logerr_lines ersatztv)
  [[ "$out" == $'E\t1798604433\t[20:20:33 ERR] An error occurred using the connection to database' ]] ) || fail_ "an anchored label (ErsatzTV's) matches a stamped line"; pass
G="$T/g.tsv"; printf '#next\t1\n' > "$G"; NOWT=$(( 1798629857 + 2 * DAY ))
: > "$EV"; printf '%s\n' '2026-12-30T11:24:17Z [Error] Timeout 1' '2026-12-31T09:00:00Z [Error] Timeout 2' '2026-12-30T11:20:00Z [Error] Timeout 3' \
    | logerr_lines sonarr | logerr_merge "$G" "$NOWT" "$EV" > "$G.new"; mv "$G.new" "$G"
awk -F'\t' 'NF >= 10 { exit !($3 == 1798629600 && $4 == 1798707600 && $8 == "20817:2,20818:1") }' "$G" \
    || fail_ "first and last as logged, each line on its own day: $(cat "$G")"; pass
[[ "$(cd "$T" && LOGERR_DIR=$T && TZ=UTC logerr_show g 1 | grep -E 'first|last' | paste -sd' ')" == *"first:  2026-12-30 11:20"*"last:   2026-12-31 09:00"* ]] \
    || fail_ "show says when it was logged: $(cd "$T" && LOGERR_DIR=$T && TZ=UTC logerr_show g 1)"; pass

# ---- a JSON line (authentik's): its message is the kind, not its shape ----
J1='{"event": "Internal Server Error: /api/v3/flows/executor/mediastack-ldap-bind/", "exception": [{"exc_type": "OperationalError"}], "level": "error", "timestamp": "2026-12-29T12:05:04"}'
J2='{"event": "Consumer encountered a connection error: connection failed", "level": "error", "logger": "dramatiq", "timestamp": "2026-12-29T12:05:05"}'
J3='{"event": "Internal Server Error: /api/v3/core/users/", "exception": [{"exc_type": "OperationalError"}], "level": "error", "timestamp": "2026-12-30T01:00:00"}'
printf '#next\t1\n' > "$G"; : > "$EV"
printf '%s\n' "$J1" "$J2" "$J3" | logerr_lines plain | logerr_merge "$G" "$EPOCHSECONDS" "$EV" > "$G.new"; mv "$G.new" "$G"
[[ "$(awk -F'\t' 'NF >= 10 { print $9 }' "$G" | paste -sd'|')" == "Internal Server Error: <path>|Consumer encountered a connection error: connection failed" ]] \
    || fail_ "two kinds, by what they say (the paths one kind); the line kept as the sample: $(cut -f9,10 "$G")"; pass
awk -F'\t' 'NF >= 10 && $1 == 1 { exit !(index($10, "{\"event\"") == 1) }' "$G" || fail_ "the sample is the line as logged"; pass

# ---- the stack's own runs: their lines are theirs (the test box, 30 Dec 2026: Cleanuparr's and Bazarr's bursts at
#      each backup and upgrade) ----
logerr_quiet_verb backup && logerr_quiet_verb update && logerr_quiet_verb upgrade && logerr_quiet_verb wire && logerr_quiet_verb up \
    && logerr_quiet_verb restore && logerr_quiet_verb vpn-guard --boot || fail_ "backup, update, upgrade, wire, up, restore, the boot guard: the stack's own stops and starts"; pass
! logerr_quiet_verb doctor && ! logerr_quiet_verb vpn-watch && ! logerr_quiet_verb people-sync && ! logerr_quiet_verb backup verify && ! logerr_quiet_verb wire --verify \
    && ! logerr_quiet_verb log-errors || fail_ "a read (doctor, verify, the 5-minute leak check, people-sync) is none"; pass
R="$T/runs"; mkdir -p "$R"
printf '# mediastack run\nverb:     backup --auto\nstarted:  2026-12-30T05:00:00-08:00\n---\n' > "$R/20261230-050000-backup--auto-1.log"; touch -d @1798635660 "$R/20261230-050000-backup--auto-1.log"   # ended 13:01 UTC
printf '# mediastack run\nverb:     doctor --scheduled\nstarted:  2026-12-30T06:00:00-08:00\n---\n' > "$R/20261230-060000-doctor--scheduled-2.log"; touch -d @1798639300 "$R/20261230-060000-doctor--scheduled-2.log"
printf '# mediastack run\nverb:     backup --auto\nstarted:  2026-12-20T05:00:00-08:00\n---\n' > "$R/20261220-050000-backup--auto-3.log"; touch -d @1797771700 "$R/20261220-050000-backup--auto-3.log"
w=$(RUNS_DIR=$R logerr_quiet_windows 1798500000)
[[ "$w" == $'1798635570\t1798635960\tbackup' ]] || fail_ "the backup's window: 30 s before it, 5 minutes after; the doctor and an old one not: $w"; pass
out=$(printf 'E\t1798635500\tbefore\nE\t1798635700\tduring\nE\t1798635950\tafter, reconnecting\nE\t1798636000\tlater\nE\t-\tno time\n' | logerr_unquiet "$w")
[[ "$out" == $'E\t1798635500\tbefore\nE\t1798636000\tlater\nE\t-\tno time' ]] || fail_ "the lines in it left out, the rest kept: $out"; pass
grep -q 'docker logs --timestamps --since "$since" "$cn" 2>&1 | logerr_lines "$s" | logerr_unquiet "$quiet" | logerr_merge' lib/logerrors.sh \
    || fail_ "the nightly read stamps each line and leaves the runs' out"; pass

# ---- an app no longer enabled (retired: JellySearch, schema 73): its record kept, not listed, not counted ----
printf '#next\t2\n1\tE\t1\t1\t0\t0\tnew\t\t[Error] gone app\tx\n' > "$LOGERR_DIR/jellysearch.tsv"
out=$(logerr_list 2>&1)
[[ "$out" == *"sonarr"* && "$out" != *"jellysearch"* && "$out" == *"not listed: 1 app(s) no longer enabled"* ]] || fail_ "a retired app: not listed, said, its file kept: $out"; pass
[[ "$(logerr_summary | cut -f1 | sort | paste -sd' ')" == "radarr sonarr" && -f "$LOGERR_DIR/jellysearch.tsv" ]] || fail_ "nor counted by doctor and the report: $(logerr_summary | cut -f1)"; pass

# ---- the report and doctor ----
rep=$(report_sec_log_errors)
jq -e '.status == "warn" and ([.items[] | select(.name == "sonarr")][0] | .waiting >= 1 and (has("sample") | not))' <<<"$rep" >/dev/null || fail_ "the report: counts per app, never a line: $rep"; pass
jq -e '.properties.log_errors' docs/report.schema.json >/dev/null && [[ " ${REPORT_SECTIONS[*]} " == *" log_errors "* ]] || fail_ "the schema and the report name the section"; pass
out=$(_doctor_log_errors 2>&1)
[[ "$out" == *"sonarr: "*"waiting for acknowledgement"* ]] || fail_ "doctor says what waits: $out"; pass
grep -q 'if (( scheduled )); then logerr_run' lib/doctor.sh || fail_ "only the scheduled doctor reads the logs"; pass
for s in sonarr sonarr-anime radarr radarr-4k lidarr prowlarr jellyfin ersatztv gluetun; do grep -q 'mediastack.warnings:' "services/$s/compose.yml" || fail_ "$s carries its level patterns"; done; pass
# their real lines (seen live, 22 Dec 2026): a message's later lines carry no level and never count
pat() { sed -n "s/^ *mediastack.$2: '\(.*\)'\$/\1/p" "services/$1/compose.yml"; }
E=$'[00:00:23 WRN] The migration operation \'PRAGMA foreign_keys = 0;\n\' from migration \'Fix_Names\' cannot be executed in a transaction. If an unrecoverable error occurs\n[00:01:00 ERR] Playout build failed\n[00:02:00 FTL] Host terminated'
[[ "$(grep -ciE -- "$(pat ersatztv errors)" <<<"$E")" == 2 && "$(grep -ciE -- "$(pat ersatztv errors.fatal)" <<<"$E")" == 1 && "$(grep -ciE -- "$(pat ersatztv warnings)" <<<"$E")" == 1 ]] \
    || fail_ "ErsatzTV: its ERR and FTL lines, its WRN, never a continuation"; pass
G=$'2026-12-22T08:31:00Z INFO [vpn] wireguard setup is complete, without giving any error message\n2026-12-22T08:32:00Z WARN [dns] slow\n2026-12-22T08:33:00Z ERROR [vpn] cannot connect'
[[ "$(grep -ciE -- "$(pat gluetun errors)" <<<"$G")" == 1 && "$(grep -ciE -- "$(pat gluetun warnings)" <<<"$G")" == 1 ]] || fail_ "gluetun: ERROR and WARN by its level word, never an INFO line's words"; pass
# Kavita: its migrations' progress is logged at Fatal, start or upgrade — never an error; a real Fatal still is (found 28 Dec 2026)
K=$'[Kavita] [2026-12-28 00:01:02.123 -08:00 1] [Fatal] Kavita.Server.ManualMigrations.MigrationService Migrating 12 progress events to new Volume structure for Specials - Please wait
[Kavita] [2026-12-28 00:01:03.000 -08:00 1] [Fatal] Kavita.Server.ManualMigrations.MigrationService Running MigrateChapterFields migration - Updating 40 volumes that only have one chapter
[Kavita] [2026-12-28 00:01:04.000 -08:00 1] [Fatal] Kavita.Server.ManualMigrations.MigrationService Running MigrateChapterFields migration - Please be patient, this may take some time. This is not an error
[Kavita] [2026-12-28 00:02:00.000 -08:00 1] [Fatal] Kavita.Server.Program Host terminated unexpectedly'
[[ "$(grep -iE -- "$(pat kavita errors)" <<<"$K" | grep -viE -- "$(pat kavita errors.except)" | grep -c .)" == 1 \
   && "$(grep -iE -- "$(pat kavita errors)" <<<"$K" | grep -viE -- "$(pat kavita errors.except)")" == *"Host terminated unexpectedly"* ]] \
    || fail_ "Kavita: its migration progress left out, a real Fatal kept"; pass

# a kind its ignore pattern matches now — the pattern arrived after it was recorded (Kavita's migrations, the test box,
# Dec 2026): gone from the list, doctor and the report, and from the file at the next read
printf '#next\t3\n1\tF\t%s\t%s\t1\t1\t-\t1\tIndexer is disabled for <n> minutes\t[Fatal] Indexer is disabled for 5 minutes\n2\tE\t%s\t%s\t0\t0\tnew\t1\tTimeout <n>\t[Error] Timeout 5\n' \
    "$EPOCHSECONDS" "$EPOCHSECONDS" "$EPOCHSECONDS" "$EPOCHSECONDS" > "$LOGERR_DIR/sonarr.tsv"
[[ "$(logerr_current sonarr "$LOGERR_DIR/sonarr.tsv" | cut -f1 | paste -sd' ' -)" == "#next 2" ]] || fail_ "logerr_current: the header kept, the matched kind out: $(logerr_current sonarr "$LOGERR_DIR/sonarr.tsv")"; pass
[[ "$(logerr_current plain "$LOGERR_DIR/sonarr.tsv" | grep -c .)" == 3 ]] || fail_ "logerr_current: no pattern, all of it"; pass
[[ "$(logerr_summary | awk -F'\t' '$1 == "sonarr" { print $4 }')" == 0 ]] && [[ "$(logerr_list)" != *'Indexer is disabled'* ]] || fail_ "the summary (doctor, report) and the list read it less the matched kind"; pass
grep -q 'logerr_current "$s" "$f" > "$tmp" && mv -f "$tmp" "$f"' lib/logerrors.sh || fail_ "the nightly read drops it from the file"; pass
# Jellyfin: doctor's own probe (an all-zero item) is no error of Jellyfin's
J=$'[00:06:29.030] [ERR] [28] Jellyfin.Api.Middleware.ExceptionMiddleware: Error processing request. URL GET /Videos/00000000000000000000000000000000/stream.
[00:07:00.000] [ERR] [28] Jellyfin.Api.Middleware.ExceptionMiddleware: Error processing request. URL GET /Videos/4f1c2a/stream.'
[[ "$(grep -iE -- "$(pat jellyfin errors)" <<<"$J" | grep -viE -- "$(pat jellyfin errors.except)" | grep -c .)" == 1 ]] || fail_ "Jellyfin: doctor's probe left out, a real one kept"; pass

# the end of an install: each app never read starts reading from now — the install's own lines are its own to report
( ST=([logerr-at-radarr]=111); svc_enabled_managed() { printf '%s\n' radarr kavita; }; svc_shard() { printf '%s\n' "$@"; }
  logerr_baseline > "$T/bl" 2>&1; out=$(cat "$T/bl")   # in this shell: state_set is an array here
  [[ "${ST[logerr-at-radarr]}" == 111 && "${ST[logerr-at-kavita]:-}" =~ ^[0-9]+$ && "${ST[logerr-at-kavita]}" -ge $((EPOCHSECONDS - 5)) && "$out" == *"1 app(s) read from here on"* ]] \
      || fail_ "baseline: a new app from now, one read before kept where it was: ${ST[*]} / $out"
  ST=([logerr-at-radarr]=111 [logerr-at-kavita]=222); [[ -z "$(logerr_baseline 2>&1)" ]] || fail_ "every app read before: nothing moved, nothing said" ) || exit 1; pass
awk '/^chain_run\(\)/,/^}/' lib/configure.sh | grep -B1 'All \$# steps done' | grep 'logerr_baseline' >/dev/null || fail_ "a chain that finished (configure's, enable's) sets the baseline; one that failed does not"; pass

# ---- authentik's labels, as its compose file has them (the test box's 06:00 report, Dec 2026) ----
# Postgres ends each connection with FATAL at a normal stop — every backup stops it — and authentik's
# processes quote that "FATAL:" when they lose it: both read as fatal, so every morning said "fatal".
ak_label() { # ak_label SERVICE LABEL -> its value in services/authentik/compose.yml
    awk -v s="  $1:" -v l="      $2: " '
        $0 == s { on = 1; next }
        on && /^  [a-z]/ { on = 0 }
        on && index($0, l) == 1 { v = substr($0, length(l) + 1); sub(/[[:space:]]+#.*/, "", v); print v; exit }' services/authentik/compose.yml \
        | sed "s/^'//; s/'\$//"
}
( svc_label() { ak_label "$1" "$2"; }
  out=$(printf '%s\n' \
      '2026-12-29 05:00:12.123 PST [77] FATAL:  terminating connection due to administrator command' \
      '2026-12-29 05:00:12.456 PST [80] FATAL:  the database system is shutting down' \
      '2026-12-29 05:00:13.001 PST [12] FATAL:  could not open file "base/16384/2601": No such file or directory' \
      | logerr_lines authentik-db)
  [[ "$out" == $'F\t-\t2026-12-29 05:00:13.001 PST [12] FATAL:  could not open file "base/16384/2601": No such file or directory' ]] \
      || { echo "authentik-db: a stop's two FATALs left out, a real one still fatal: $out"; exit 1; }
  for s in authentik authentik-worker authentik-ldap; do
      out=$(printf '%s\n' \
          '{"event": "Consumer encountered a connection error: connection failed: FATAL:  the database system is shutting down", "level": "critical", "logger": "dramatiq"}' \
          '{"event": "worker gone", "level": "fatal", "logger": "authentik"}' \
          | logerr_lines "$s")
      [[ "$out" == $'E\t-\t{"event": "Consumer encountered a connection error: connection failed: FATAL:  the database system is shutting down", "level": "critical", "logger": "dramatiq"}\nF\t-\t{"event": "worker gone", "level": "fatal", "logger": "authentik"}' ]] \
          || { echo "$s: fatal by its level, a quoted Postgres FATAL an error: $out"; exit 1; }
  done ) || fail_ "authentik's labels: a stop is not fatal, a fatal level is"; pass
# Dispatcharr's own empty "custom" M3U account: its nightly refresh's two lines are routine (the test box, Dec 2026)
( svc_label() { awk -v l="      $2: " 'index($0, l) == 1 { v = substr($0, length(l) + 1); sub(/[[:space:]]+#.*/, "", v); print v; exit }' services/dispatcharr/compose.yml | sed "s/^'//; s/'\$//"; }
  out=$(printf '%s\n' \
      '2026-12-30 23:32:00,101 -0800 ERROR apps.m3u.tasks No M3U source available (missing URL and file)' \
      "2026-12-30 23:32:00,202 -0800 ERROR apps.m3u.tasks Failed to refresh M3U groups for account 1: ('Refresh in progress...', None)" \
      '2026-12-30 23:33:00,303 -0800 ERROR apps.m3u.tasks Failed to refresh M3U groups for account 2: HTTP 401' \
      | logerr_lines dispatcharr)
  [[ "$out" == $'E\t-\t2026-12-30 23:33:00,303 -0800 ERROR apps.m3u.tasks Failed to refresh M3U groups for account 2: HTTP 401' ]] \
      || { echo "dispatcharr: the custom account's two lines left out, a real failure kept: $out"; exit 1; } ) || fail_ "Dispatcharr's routine M3U lines"; pass

echo "test-logerrors: $checks checks passed"
