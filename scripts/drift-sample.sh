#!/usr/bin/env bash
# drift-sample.sh — one read-only snapshot of everything on a running stack
# that could grow, one line per series (TAB-separated):
#   EPOCH  SERIES  VALUE  LIMIT
# VALUE is a number, or NA when it could not be read (scripts/drift-report.sh
# counts every NA: a series that cannot be read is no proof). LIMIT is what
# VALUE may not pass (the filesystem's size, a retention setting, a
# container's own log cap), or - when there is none. Series:
#   mem/<svc> pids/<svc> fds/<svc>     each running stack container (fds: its main process)
#   log/<svc>                          its Docker log files, limit its own max-size x max-file
#   config/<dir>                       each top-level folder of CONFIG_ROOT (du)
#   disk-used/<root> inodes-used/<root>  each root's filesystem, Docker's data and this folder
#   host/mem-used host/journal         memory in use (of MemTotal), the journal's size
#   docker/images-bytes docker/images-dangling docker/build-cache-bytes docker/volumes-bytes
#   docker/daemon                      NA only: Docker did not answer (its series are NA too)
#   pile/restore-points pile/preupdate-points pile/manifests pile/audit-days
#                                      counts, limited by their retention settings
#   pile/backups-bytes pile/local-bytes pile/runs pile/runs-keys pile/state-files
# It changes nothing. Needs sudo without a prompt (sudo -v first) and jq.
#
#   scripts/drift-sample.sh [--at EPOCH]    the snapshot, stamped EPOCH (soak's simulated day) or now
#   scripts/drift-sample.sh --to-bytes SIZE  e.g. 1.5GiB, 10m -> bytes (the parser, for CI)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

to_bytes() { # to_bytes SIZE -> bytes: docker's 1.5GiB/12.3MB/0B, compose's 10m/1g/512k, a plain number
    awk -v s="$1" 'BEGIN {
        if (match(s, /^[0-9]+(\.[0-9]+)?/) == 0) { print "NA"; exit }
        n = substr(s, 1, RLENGTH); u = tolower(substr(s, RLENGTH + 1))
        # docker prints disk sizes in decimal (MB: 1000^2) and memory in binary (MiB);
        # a log cap (10m) is binary, as Docker reads it
        m["b"] = 1; m[""] = 1
        m["k"] = m["kib"] = 1024;      m["kb"] = 1000
        m["m"] = m["mib"] = 1024 ^ 2;  m["mb"] = 1000 ^ 2
        m["g"] = m["gib"] = 1024 ^ 3;  m["gb"] = 1000 ^ 3
        m["t"] = m["tib"] = 1024 ^ 4;  m["tb"] = 1000 ^ 4
        if (!(u in m)) { print "NA"; exit }
        printf "%.0f\n", n * m[u] }'
}
if [[ "${1:-}" == --to-bytes ]]; then [[ -n "${2:-}" ]] || { echo "ERROR --to-bytes SIZE" >&2; exit 2; }; to_bytes "$2"; exit 0; fi
at=$(date +%s)
if [[ "${1:-}" == --at ]]; then at=${2:?--at EPOCH}; [[ "$at" =~ ^[0-9]+$ ]] || { echo "ERROR --at takes an epoch" >&2; exit 2; }; fi
[[ -f .env ]] || { echo "ERROR no .env — this samples an installed stack" >&2; exit 2; }
sudo -n true 2>/dev/null || { echo "ERROR sudo needs its password: run sudo -v first" >&2; exit 2; }
command -v jq >/dev/null || { echo "ERROR jq is missing" >&2; exit 2; }

envget() { sed -n "s/^$1=//p" .env | tail -1 | sed -E 's/^"(.*)"$/\1/'; }
root() { local v; v=$(envget "$1"); v=${v:-$2}; [[ "$v" == /* ]] || v="$PWD/${v#./}"; echo "$v"; }
out() { printf '%s\t%s\t%s\t%s\n' "$at" "$1" "${2:-NA}" "${3:--}"; }   # out SERIES VALUE [LIMIT]
num() { [[ "${1:-}" =~ ^[0-9]+$ ]] && echo "$1" || echo NA; }        # a read that gave no number is NA
count() { # count DIR FIND-ARGS... -> how many find lists; a folder not made yet (no audit, no pre-update point) holds 0
    local n; sudo test -e "$1" || { echo 0; return; }
    n=$(sudo find "$@" 2>/dev/null | wc -l) || n=NA; num "$n"
}
du_b() { local v; v=$(sudo timeout 120 du -sb "$1" 2>/dev/null | cut -f1) || v=""; [[ -e "$1" ]] || v=0; num "$v"; }

# ---- the containers: this folder's compose project ----
# Docker unreachable: its series are NA, the rest is still read (a sample never stops part-way)
if ! ids=$(sudo docker ps -q --filter "label=com.docker.compose.project.working_dir=$PWD" 2>/dev/null); then
    out docker/daemon NA; ids=""
fi
if [[ -n "$ids" ]]; then
    # shellcheck disable=SC2086  # a word list of ids
    insp=$(sudo docker inspect $ids)
    # shellcheck disable=SC2086
    stats=$(sudo docker stats --no-stream --format '{{.ID}}\t{{.MemUsage}}\t{{.PIDs}}' $ids)
    while IFS=$'\t' read -r id svc pid logpath maxs maxf; do
        line=$(grep "^${id:0:12}" <<<"$stats" || true)
        mem=$(cut -f2 <<<"$line"); mem=${mem%% / *}; lim=$(cut -f2 <<<"$line"); lim=${lim##* / }
        out "mem/$svc" "$(to_bytes "$mem")" "$(to_bytes "$lim")"
        out "pids/$svc" "$(num "$(cut -f3 <<<"$line")")"
        out "fds/$svc" "$( [[ "$pid" =~ ^[1-9][0-9]*$ ]] && count "/proc/$pid/fd" -mindepth 1 -maxdepth 1 || echo NA)"
        loglim=-; [[ -n "$maxs" ]] && loglim=$(( $(to_bytes "$maxs") * ${maxf:-1} ))
        logb=$(sudo find "$(dirname "$logpath")" -maxdepth 1 -name "$(basename "$logpath")*" -printf '%s\n' 2>/dev/null | awk '{ s += $1 } END { print s + 0 }') || logb=NA
        out "log/$svc" "$(num "$logb")" "$loglim"
    done < <(jq -r '.[] | [.Id, .Config.Labels["com.docker.compose.service"], .State.Pid, .LogPath,
                          (.HostConfig.LogConfig.Config["max-size"] // ""), (.HostConfig.LogConfig.Config["max-file"] // "")] | @tsv' <<<"$insp")
fi

# ---- CONFIG_ROOT: each app's own folder ----
croot=$(root CONFIG_ROOT ./config)
while IFS= read -r d; do out "config/${d##*/}" "$(du_b "$d")"; done < <(sudo find "$croot" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)

# ---- the filesystems: every root, Docker's data, this folder ----
dockerroot=$(sudo docker info -f '{{.DockerRootDir}}' 2>/dev/null || echo /var/lib/docker)
for r in CONFIG_ROOT:./config DATA_ROOT:./data CACHE_ROOT:./cache TRANSCODE_ROOT:./transcodes BACKUP_ROOT:./backups docker:"$dockerroot" repo:"$PWD"; do
    name=${r%%:*}; path=${r#*:}
    [[ "$name" == docker || "$name" == repo ]] || path=$(root "$name" "$path")
    if read -r used size iused itotal < <(df -B1 --output=used,size,iused,itotal "$path" 2>/dev/null | sed -n 2p); then
        out "disk-used/$name" "$(num "$used")" "$(num "$size")"
        out "inodes-used/$name" "$(num "$iused")" "$(num "$itotal")"
    else out "disk-used/$name" NA; out "inodes-used/$name" NA; fi
done

# ---- the host ----
read -r memt mema < <(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { print t * 1024, a * 1024 }' /proc/meminfo)
out host/mem-used "$(num "$(( memt - mema ))")" "$(num "$memt")"
j=$(sudo journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMGT]?B?' | sed -n 1p || true)
out host/journal "$( [[ -n "$j" ]] && to_bytes "$j" || echo NA)"

# ---- Docker's own ----
sdf=$(sudo docker system df --format '{{.Type}}\t{{.Size}}' 2>/dev/null || true)
sdf_of() { local v; v=$(awk -F'\t' -v t="$1" '$1 == t { print $2 }' <<<"$sdf"); [[ -n "$v" ]] && to_bytes "$v" || echo NA; }
out docker/images-bytes "$(sdf_of Images)"
out docker/build-cache-bytes "$(sdf_of 'Build Cache')"
out docker/volumes-bytes "$(sdf_of 'Local Volumes')"
if [[ -n "$sdf" ]]; then out docker/images-dangling "$(num "$(sudo docker images -q -f dangling=true 2>/dev/null | wc -l)")"
else out docker/images-dangling NA; fi

# ---- the stack's own piles, against their retention ----
broot=$(root BACKUP_ROOT ./backups)
kd=$(envget BACKUP_KEEP_DAILY); kw=$(envget BACKUP_KEEP_WEEKLY); km=$(envget BACKUP_KEEP_MONTHLY)
out pile/restore-points "$(count "$broot" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}')" "$(( ${kd:-7} + ${kw:-4} + ${km:-6} ))"
kp=$(envget BACKUP_KEEP_PREUPDATE)
out pile/preupdate-points "$(count "$broot/pre-update" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}')" "${kp:-3}"
mk=$(envget MANIFEST_KEEP_DAYS)
out pile/manifests "$(count "$broot/manifest" -maxdepth 1 -type f -name '*.tsv.gz')" "$(( ${mk:-365} + 1 ))"
ak=$(envget AUDIT_KEEP_DAYS)
out pile/audit-days "$(count "$broot/audit" -maxdepth 1 -type f -name '*.tsv')" "$(( ${ak:-365} + 1 ))"
out pile/backups-bytes "$(du_b "$broot")"
out pile/local-bytes "$(du_b "$PWD/local")"
out pile/runs "$(count "$PWD/local/runs" -maxdepth 1 -type f -name '*.log')"
keys=$(sudo find "$PWD/local/runs" -maxdepth 1 -type f -name '*.log' -printf '%f\n' 2>/dev/null | awk '{ k = substr($0, 17); sub(/-[^-]*\.log$/, "", k); print k }' | sort -u | wc -l) || keys=NA
out pile/runs-keys "$(num "$keys")"
out pile/state-files "$(count "$PWD/local/state" -maxdepth 1 -type f)"
