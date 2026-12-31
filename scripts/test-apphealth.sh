#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-apphealth.sh — each app's health over time (lib/apphealth.sh,
# docs/design-host-health.md "Each app"):
#   * a sample: each running app's CPU, memory (its limit beside it) and
#     processes, by service; at most every 15 minutes; 48 hours kept
#   * Docker's sizes read (kB, MiB, GiB …); an unreadable one left out
#   * doctor: a leak and a process leak FAIL, a flat noisy app and a start-up
#     pass; a core held 3 hours FAILs, 2 hours does not, a dip in between does
#     not; a growing folder warns; who holds the memory said; no samples said
#   * the report: each app's newest numbers, as the schema names them; the
#     metrics carry them
# Sources the real entrypoint (minus its last line, main "$@"); Docker and the
# state are stubs, the files live in the scratch directory.
#
#   scripts/test-apphealth.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

APPHEALTH_DIR="$T/ah"; APPHEALTH_SAMPLES="$APPHEALTH_DIR/samples.tsv"; APPHEALTH_DISK="$APPHEALTH_DIR/disk.tsv"
declare -A ST=()
state_get() { echo "${ST[$1]:-}"; }
state_set() { ST[$1]=$2; }
repo_owned() { :; }
sudo() { "$@"; }
svc_enabled_managed() { echo sonarr jellyfin radarr; }
svc_shard() { echo "$@"; }
svc_cname() { echo "mediastack-$1"; }
c_inspect_all() { :; }
c_state() { [[ "$1" == mediastack-radarr ]] && echo exited || echo running; }
c_get() { [[ "$2" == .State.StartedAt ]] && { echo 2026-12-29T12:06:25.741914115Z; return 0; }; [[ "$1" == mediastack-sonarr ]] && echo 1073741824 || echo 0; }
d_fail() { echo "DFAIL $1"; }
STATS=$'mediastack-sonarr\t12.50%\t512.3MiB / 1GiB\t41\nmediastack-jellyfin\t3.1%\t1.2GiB / 7.6GiB\t60\nmediastack-stranger\t1%\t1MiB / 1GiB\t2'
apphealth_stats() { echo "$*" > "$T/asked"; printf '%s\n' "$STATS"; }

# ---- sizes ----
[[ "$(apphealth_bytes 512.3MiB)|$(apphealth_bytes 1.5GiB)|$(apphealth_bytes 900kB)|$(apphealth_bytes 12B)" == "537185485|1610612736|900000|12" ]] || fail_ "Docker's sizes read"; pass
[[ -z "$(apphealth_bytes 12parsecs)" && -z "$(apphealth_bytes --)" ]] || fail_ "an unreadable size gives nothing"; pass

# ---- a sample ----
health_sample
[[ "$(cat "$T/asked")" == *mediastack-sonarr* && "$(cat "$T/asked")" == *mediastack-jellyfin* && "$(cat "$T/asked")" != *radarr* ]] || fail_ "only running apps asked: $(cat "$T/asked")"; pass
grep -qP "^\d+\tcpu/sonarr\t12.50\t-$" "$APPHEALTH_SAMPLES" && grep -qP "^\d+\tmem/sonarr\t537185485\t1073741824$" "$APPHEALTH_SAMPLES" \
    && grep -qP "^\d+\tpids/jellyfin\t60\t-$" "$APPHEALTH_SAMPLES" && grep -qP "^\d+\tmem/jellyfin\t1288490189\t-$" "$APPHEALTH_SAMPLES" \
    || fail_ "each app's CPU, memory (its limit beside it) and processes, by service: $(cat "$APPHEALTH_SAMPLES")"; pass
! grep -q stranger "$APPHEALTH_SAMPLES" || fail_ "a container not the stack's left out"; pass
grep -qP "^\d+\trun/sonarr\t1798545985\t-$" "$APPHEALTH_SAMPLES" || fail_ "when each container started, beside its sample (its runs): $(grep run/ "$APPHEALTH_SAMPLES")"; pass
n=$(wc -l < "$APPHEALTH_SAMPLES"); health_sample
[[ "$(wc -l < "$APPHEALTH_SAMPLES")" == "$n" ]] || fail_ "a second run within 15 minutes takes none"; pass
ST[apphealth-at]=$(( EPOCHSECONDS - 900 ))
printf '%s\tcpu/sonarr\t1\t-\n' "$(( EPOCHSECONDS - 200000 ))" >> "$APPHEALTH_SAMPLES"
health_sample
[[ "$(wc -l < "$APPHEALTH_SAMPLES")" == $(( n * 2 )) ]] || fail_ "the next one taken, anything past 48 hours dropped: $(wc -l < "$APPHEALTH_SAMPLES")"; pass
( STATS="" ST[apphealth-at]=0; health_sample; [[ "${ST[apphealth-at]}" == 0 ]] ) || fail_ "Docker answering nothing records no sample"; pass

# ---- doctor's judgement, on 48 hours of made-up samples (every 15 minutes) ----
mk() { # mk FILE — a leak (sonarr), a flat noisy app (jellyfin), a start-up that levels off (bazarr), a process leak (radarr), a core held (lidarr), a core held 2 h (prowlarr)
    awk -v now="$EPOCHSECONDS" -v seed=7 'function rnd() { seed = (seed * 16807) % 2147483647; return seed / 2147483647 }   # its own: mawk ignores the srand seed (Debian mawk 1.3.4: random on every run)
    BEGIN {
        for (i = 192; i >= 0; i--) { t = now - i * 900; h = (192 - i) / 4
            printf "%d\tmem/sonarr\t%d\t-\n", t, 400e6 + h * 8e6 + rnd() * 5e6
            printf "%d\tmem/jellyfin\t%d\t-\n", t, 900e6 + rnd() * 200e6
            printf "%d\tmem/bazarr\t%d\t-\n", t, (h < 6 ? 100e6 + h * 50e6 : 400e6) + rnd() * 2e6
            printf "%d\tpids/radarr\t%d\t-\n", t, 40 + int(h * 2)
            printf "%d\tpids/jellyfin\t%d\t-\n", t, 60 + int(rnd() * 4)
            printf "%d\tcpu/lidarr\t%.1f\t-\n", t, (h > 40 ? 97 : 4)
            printf "%d\tcpu/prowlarr\t%.1f\t-\n", t, (h > 46 ? 99 : 2)
            printf "%d\tcpu/jellyfin\t%.1f\t-\n", t, (i == 3 ? 20 : 95) } }' > "$1"
}
mk "$T/s.tsv"
awk -v now="$EPOCHSECONDS" 'BEGIN { for (d = 9; d >= 0; d--) { printf "%d\tdisk/sonarr/config\t%d\t-\n", now - d * 86400, 1e9 + (9 - d) * 2e8
    printf "%d\tdisk/jellyfin/cache\t%d\t-\n", now - d * 86400, 5e9 + (d % 2) * 1e8 } }' > "$T/d.tsv"
out=$(apphealth_judge "$T/s.tsv" "$T/d.tsv" 2>&1)
[[ "$out" == *"DFAIL sonarr: its memory keeps growing — grows ~"* ]] || fail_ "a leak FAILs: $out"; pass
[[ "$out" != *"jellyfin: its memory"* && "$out" != *"bazarr: its memory"* ]] || fail_ "a flat noisy app and a start-up pass: $out"; pass
[[ "$out" == *"DFAIL radarr: its processes keep growing"* && "$out" != *"jellyfin: its processes"* ]] || fail_ "a process leak FAILs, steady processes pass: $out"; pass
[[ "$out" == *"DFAIL lidarr: above 90% of a CPU core for the last 3 hours (now 97%)"* ]] || fail_ "a core held 3 hours FAILs: $out"; pass
[[ "$out" != *"prowlarr: above"* && "$out" != *"jellyfin: above"* ]] || fail_ "2 hours, or a dip within the 3, does not: $out"; pass
[[ "$out" == *"WARN sonarr: its config folder keeps growing"* && "$out" != *"jellyfin: its cache"* ]] || fail_ "a growing folder warns, a steady one does not: $out"; pass
[[ "$out" == *"most memory now: jellyfin "*", sonarr "*", bazarr "* ]] || fail_ "who holds the memory, the most first: $out"; pass
# ---- growth judged within one run (the test box, Dec 2026: six apps that stepped up from idle to busy across
#      restarts read as leaks) — qBittorrent's real pattern, every 15 minutes over 48 h ----
awk -v now="$EPOCHSECONDS" -v seed=3 'function rnd() { seed = (seed * 16807) % 2147483647; return seed / 2147483647 }   # its own: mawk ignores the srand seed (Debian mawk 1.3.4: random on every run)
BEGIN {
    for (i = 192; i >= 0; i--) { t = now - i * 900; h = (192 - i) / 4
        run = (h < 20 ? 1 : (h < 26 ? 2 : (h < 34 ? 3 : 4)))          # restarted at 20 h, 26 h, 34 h (the 14 h since: one run)
        base = (run == 1 ? 19e6 : 57e6); if (run == 4) base = 21e6 + (h > 40 ? 36e6 : 0)   # a step up when it got work, then level
        printf "%d\tmem/qbittorrent\t%d\t-\n", t, base + rnd() * 2e6
        printf "%d\trun/qbittorrent\t%d\t-\n", t, now - 200000 + run * 1000
        printf "%d\tmem/sonarr\t%d\t-\n", t, (h < 34 ? 300e6 : 300e6 + (h - 34) * 12e6) + rnd() * 3e6   # leaking within its run
        printf "%d\trun/sonarr\t%d\t-\n", t, now - 200000 + (h < 34 ? 1 : 2) * 1000 } }' > "$T/r.tsv"
out=$(apphealth_judge "$T/r.tsv" "$T/none-disk.tsv" 2>&1)
[[ "$out" != *"qbittorrent: its memory"* ]] || fail_ "steps up across restarts, level within each run: no leak: $out"; pass
[[ "$out" == *"DFAIL sonarr: its memory keeps growing"* ]] || fail_ "climbing within its 14-hour run: still a leak: $out"; pass
# a run under 12 hours is not judged at all; samples from before runs were recorded are left out once they are
awk -v now="$EPOCHSECONDS" 'BEGIN { for (i = 192; i >= 0; i--) { t = now - i * 900; h = (192 - i) / 4
        printf "%d\tmem/lidarr\t%d\t-\n", t, 100e6 + h * 10e6
        if (h >= 40) printf "%d\trun/lidarr\t%d\t-\n", t, now - 30000 } }' > "$T/r2.tsv"
out=$(apphealth_judge "$T/r2.tsv" "$T/none-disk.tsv" 2>&1)
[[ "$out" != *"lidarr: its memory"* ]] || fail_ "an 8-hour run: not judged, older samples (no run recorded) left out: $out"; pass
out=$(apphealth_judge "$T/none.tsv" "$T/none2.tsv" 2>&1)
[[ "$out" == *"no samples of the apps yet"* && "$out" != *DFAIL* ]] || fail_ "no samples: said, no failure: $out"; pass

# ---- the report ----
APPHEALTH_SAMPLES="$T/s.tsv"
rep=$(report_sec_app_health)
jq -e '.status == "ok" and .source == "samples" and (.observed_at | test("Z$"))
       and ([.items[] | select(.name == "sonarr")][0] | .memory_bytes > 700000000 and .cpu_pct == null and .memory_limit_bytes == null)
       and ([.items[] | select(.name == "jellyfin")][0] | .cpu_pct == 95 and (.pids | type) == "number")' <<<"$rep" >/dev/null \
    || fail_ "the report: each app's newest numbers, null for what was not sampled: $rep"; pass
jq -e '.properties.app_health' docs/report.schema.json >/dev/null || fail_ "the schema names the section"; pass
[[ " ${REPORT_SECTIONS[*]} " == *" app_health "* ]] || fail_ "the report builds the section"; pass
m=$(jq -cn --argjson h "$rep" '{app_health: $h}' | report_metrics)
grep -q 'mediastack_app_memory_bytes{name="sonarr"} ' <<<"$m" && grep -q 'mediastack_app_cpu_percent{name="jellyfin"} 95' <<<"$m" || fail_ "the metrics carry them: $m"; pass
( APPHEALTH_SAMPLES="$T/none.tsv"; report_sec_app_health | jq -e '.status == "unavailable"' >/dev/null ) || fail_ "no samples: the section unavailable, never left out"; pass

# ---- where it runs ----
grep -q 'health_sample ||' services/gluetun/gate.sh || fail_ "the 5-minute check takes the samples"; pass
[[ " ${DOCTOR_SECTIONS[*]} " == *" apphealth "* ]] || fail_ "doctor judges them"; pass

echo "test-apphealth: $checks checks passed"
