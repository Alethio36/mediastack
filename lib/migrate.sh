#!/usr/bin/env bash
# lib/migrate.sh — `migrate`: a read-only check of an existing media stack
# before you copy its apps' folders into this install by hand
# (docs/design-migrate.md, docs/migration-existing.md). The stack recommends
# a clean build; this says, app by app, whether keeping one is a plain copy.
#   discover  reads the old stack's containers (docker inspect, as root on its
#             host: over SSH, or this host) into local/migrate/discover.json
#   check     maps each old container to a service of this stack, and says for
#             each whether its config folder can be copied as it is — or what
#             to do first or after (another image, other media paths, another
#             user) — and names what it cannot decide, with the option that does
# Sourced by the entrypoint; relies on lib/common.sh (env_get, die, info, ok,
# warn, repo_owned) and the entrypoint's render and svc_* helpers.

# ---- its folder: the household's, private ----
mig_dir() { echo "$LOCAL_DIR/migrate"; }
mig_dir_make() {
    local d; d=$(mig_dir)
    [[ -d "$d" ]] && return 0
    mkdir -p "$LOCAL_DIR"; ( umask 077; mkdir "$d" ); repo_owned "$d"
}
mig_write() { # mig_write NAME < CONTENT — local/migrate/NAME, mode 600, written whole or not at all
    local f tmp
    f="$(mig_dir)/$1"; tmp=$(mktemp "$f.XXXXXX")   # mktemp: 600
    cat > "$tmp"; mv "$tmp" "$f"; repo_owned "$f"
}

cmd_migrate() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        discover) mig_discover "$@" ;;
        check)    mig_check "$@" ;;
        *) die "usage: migrate discover --from HOST:PATH|PATH | check [--map OLD=NEW]... [--skip OLD]... [--path OLD=NEW]... [--fresh]" ;;
    esac
}

# ---- the old side: read as root, never changed ----
# Its host over SSH (a key: BatchMode, no password prompt from ssh itself),
# or this host. Root there comes from sudo: when it needs a password, it is
# asked once at this terminal and travels on SSH's stdin to `sudo -S` —
# never on a command line, never written down. Nothing is installed or
# changed there: the script that runs travels in the command, base64.
MIG_HOST=""          # user@host, or "" for this host
MIG_PATH=""          # the old stack's compose folder
MIG_SUDO_PW=""       # the old host's sudo password, when it needs one: this process only
MIG_SUDO_ASKED=0

mig_source_parse() { # mig_source_parse FROM — HOST:/path or /path into MIG_HOST and MIG_PATH
    local from="$1"
    [[ "$from" != *$'\n'* ]] || die "--from: one line, please"
    if [[ "$from" == /* ]]; then MIG_HOST=""; MIG_PATH=$from
    elif [[ "$from" =~ ^([A-Za-z0-9_][A-Za-z0-9._-]*@)?[A-Za-z0-9_][A-Za-z0-9._-]*:/ ]]; then
        MIG_HOST=${from%%:*}; MIG_PATH=${from#*:}   # never an option to ssh: the name starts with a letter or digit
    else
        die "--from: HOST:/path (the old stack's compose folder, over SSH) or /path (on this host) — got: $from"
    fi
    while [[ "$MIG_PATH" == */ && "$MIG_PATH" != / ]]; do MIG_PATH=${MIG_PATH%/}; done
    [[ "$MIG_PATH" != / ]] || die "--from: the old stack's compose folder, not / itself"
}
mig_where() { if [[ -n "$MIG_HOST" ]]; then echo "$MIG_HOST:$MIG_PATH"; else echo "$MIG_PATH (this host)"; fi; }

mig_ssh() { ssh -o BatchMode=yes -o ConnectTimeout=10 -T "$MIG_HOST" "$@"; }
mig_ask_pw() { # -> the old host's sudo password, asked at this terminal
    ( : </dev/tty ) 2>/dev/null \
        || die "sudo on $MIG_HOST needs a password and there is no terminal to ask it at — run migrate at a terminal"
    local pw
    printf 'sudo password for %s (asked once, never stored): ' "$MIG_HOST" >/dev/tty   # the terminal itself: stdout and stderr may be captured
    IFS= read -r -s pw </dev/tty || die "no password given"
    echo >/dev/tty
    printf '%s' "$pw"
}
mig_sudo_ready() { # the old host reached over SSH, and whether its sudo needs a password (asked once if so)
    (( MIG_SUDO_ASKED )) && return 0
    local out
    if ! out=$(mig_ssh 'sudo -n true 2>/dev/null; echo "sudo:$?"' </dev/null 2>&1); then
        # an unknown host is never trusted here: that is the check SSH exists to make
        [[ "$out" != *"Host key verification failed"* ]] \
            || die "$MIG_HOST is not a known host here yet — connect once by hand and check its fingerprint: ssh $MIG_HOST"
        die "cannot reach $MIG_HOST over SSH: $(oneline "$out")
  migrate signs in with a key, never a password: ssh-keygen -t ed25519 (if you have no key), then ssh-copy-id $MIG_HOST"
    fi
    case "$out" in
        *sudo:0*) MIG_SUDO_PW="" ;;
        *sudo:*)  MIG_SUDO_PW=$(mig_ask_pw) ;;
        *)        die "$MIG_HOST answered over SSH, but not as a shell does: $(oneline "$out")" ;;
    esac
    MIG_SUDO_ASKED=1
}
# Every shell body here is static and single-quoted (docs/frontdoor-safety.md):
# the payload, a constant, travels base64 as an argument and is sourced with
# its own argument after it. The bootstrap, on the old host: the password
# from its first line of stdin, then the payload as root (sudo -n when it
# needs none) — the password reaches nothing but sudo.
read -r -d '' MIG_BOOT <<'EOF' || true   # a builtin: no process at every start of the script
IFS= read -r pw
arg=$(printf %s "$2" | base64 -d)
if sudo -n true 2>/dev/null; then
    exec sudo -n bash -c 'source <(printf %s "$1" | base64 -d) "$2"' mig "$1" "$arg" </dev/null
fi
printf '%s\n' "$pw" | sudo -S -p '' bash -c 'source <(printf %s "$1" | base64 -d) "$2"' mig "$1" "$arg"
EOF
mig_root_read() { # mig_root_read PAYLOAD ARG -> the payload's stdout, run as root on the old side (its stderr: ours)
    local p; p=$(printf %s "$1" | base64 -w0)
    if [[ -z "$MIG_HOST" ]]; then sudo bash -c 'source <(printf %s "$1" | base64 -d) "$2"' mig "$p" "$2" </dev/null; return; fi
    mig_sudo_ready
    local b a
    b=$(printf %s "$MIG_BOOT" | base64 -w0); a=$(printf %s "$2" | base64 -w0)
    # base64's alphabet needs no quoting in any shell the old host signs in with
    printf '%s\n' "$MIG_SUDO_PW" | mig_ssh "bash -c 'source <(printf %s \"\$1\" | base64 -d) \"\$2\" \"\$3\"' mig $b $p $a"
}

# What discover runs there, as root: the containers of the compose project
# whose folder is ARG, every container's name, image and project folder, and
# the host's name and Docker version. Sections, so the old host needs no jq.
MIG_DISCOVER_PAYLOAD='exec </dev/null
command -v docker >/dev/null || { echo "no docker on this host" >&2; exit 91; }
[ -d "$1" ] || { echo "no folder $1 on this host" >&2; exit 92; }
rp=$(realpath "$1")
ids=$(docker ps -aq --filter "label=com.docker.compose.project.working_dir=$rp")
[ -n "$ids" ] || [ "$rp" = "$1" ] || ids=$(docker ps -aq --filter "label=com.docker.compose.project.working_dir=$1")
echo "=== mediastack-migrate 1"
echo "=== inspect"
if [ -n "$ids" ]; then docker inspect $ids; else echo "[]"; fi
echo "=== all"
docker ps -a --format "{{.Names}}	{{.Image}}	{{.Label \"com.docker.compose.project.working_dir\"}}"
echo "=== host"
hostname
docker version --format "{{.Server.Version}}"'
mig_section() { awk -v s="=== $1" '$0 == s { p = 1; next } /^=== / { p = 0 } p'; }   # mig_section NAME < output

mig_discover() {
    local from="" raw ef err inspect all host
    while (( $# )); do
        case "$1" in
            --from) [[ -n "${2:-}" ]] || die "--from needs HOST:PATH or PATH"; from=$2; shift 2 ;;
            *) die "unknown argument '$1' for 'migrate discover' (accepts: --from HOST:PATH|PATH)" ;;
        esac
    done
    [[ -n "$from" ]] || die "usage: migrate discover --from HOST:PATH|PATH — the old stack's compose folder"
    mig_source_parse "$from"
    info "reading the old stack at $(mig_where) — read only"
    ef=$(mktemp)
    raw=$(mig_root_read "$MIG_DISCOVER_PAYLOAD" "$MIG_PATH" 2>"$ef") || true
    err=$(cat "$ef"); rm -f "$ef"
    if [[ "$(sed -n 1p <<<"$raw")" != "=== mediastack-migrate 1" ]]; then
        [[ "$err" != *"incorrect password"* && "$err" != *"Sorry, try again"* ]] \
            || die "sudo on $MIG_HOST refused the password — run discover again"
        die "reading the old stack failed: $(oneline "${err:-no answer}")"
    fi
    inspect=$(mig_section inspect <<<"$raw"); all=$(mig_section all <<<"$raw"); host=$(mig_section host <<<"$raw")
    jq -e 'type == "array"' <<<"$inspect" >/dev/null 2>&1 || die "the old host's docker inspect was not JSON: $(oneline "${inspect:0:200}")"
    if [[ "$(jq length <<<"$inspect")" == 0 ]]; then
        local dirs; dirs=$(awk -F'\t' '$3 != "" { print "    " $3 }' <<<"$all" | sort -u)
        if [[ -n "$dirs" ]]; then dirs="the compose folders there:"$'\n'"$dirs"
        else dirs="none of its containers came from docker compose"; fi
        die "no containers of a compose project in $MIG_PATH on ${MIG_HOST:-this host}
  $dirs"
    fi
    # Kept: what the check needs. Left behind, never on disk here:
    # every environment value but the IDs and time zone (API keys, passwords),
    # labels but compose's and the version (a proxy's sign-in hashes live in
    # labels), and the command line (a tunnel's token).
    local alljson json
    alljson=$(jq -R -s 'split("\n") | map(select(length > 0) | split("\t") | {name: .[0], image: .[1], folder: (.[2] // "")})' <<<"$all")
    json=$(jq --arg host "$MIG_HOST" --arg path "$MIG_PATH" --arg taken "$(date -Is)" \
              --arg hostname "$(sed -n 1p <<<"$host")" --arg docker "$(sed -n 2p <<<"$host")" --argjson all "$alljson" '
        (map({key: .Id, value: (.Name | ltrimstr("/"))}) | from_entries) as $names
        | [ .[] | {
              name: (.Name | ltrimstr("/")),
              service: (.Config.Labels["com.docker.compose.service"] // null),
              image: .Config.Image,
              version: (.Config.Labels["org.opencontainers.image.version"] // null),
              state: .State.Status,
              network: (.HostConfig.NetworkMode as $m
                        | if ($m | startswith("container:")) then "container:" + ($names[$m | ltrimstr("container:")] // "?") else $m end),
              ids: ([.Config.Env[]? | capture("^(?<k>PUID|PGID|UMASK|TZ)=(?<v>.*)$") | {(.k): .v}] | add // {}),
              env: [.Config.Env[]? | sub("=.*$"; "")],
              mounts: [.Mounts[]? | {type: .Type, source: (.Source // ""), target: .Destination, rw: .RW, volume: (.Name // null)}],
              ports: [(.HostConfig.PortBindings // {}) | keys[]]
          } ] | sort_by(.name) as $c
        | {version: 1, taken: $taken,
           source: {host: (if $host == "" then null else $host end), path: $path, hostname: $hostname, docker: $docker},
           containers: $c,
           others: [$all[] | select(.name as $n | $c | map(.name) | index($n) | not)]}' <<<"$inspect")
    mig_dir_make
    mig_write discover.json <<<"$json"
    ok "$(jq '.containers | length' <<<"$json") container(s) of the old stack read: $(jq -r '[.containers[].name] | join(", ")' <<<"$json")"
    local n; n=$(jq '.others | length' <<<"$json")
    (( n == 0 )) || info "$n other container(s) on that host, not of this compose project: left out ($(jq -r '[.others[].name] | join(", ")' <<<"$json"))"
    info "next: ./mediastack.sh migrate check"
}

# ---- check: old containers to services, and whether each is a plain copy ----
# An image's base name: its last path part, without tag or digest
# (lscr.io/linuxserver/sonarr:4.0 -> sonarr; ghcr.io/hotio/qbittorrent@sha256:… -> qbittorrent)
mig_image_base() { local i=${1%%@*}; i=${i##*/}; echo "${i%%:*}"; }
# An image's repository, wherever it is pulled from: lscr.io/linuxserver/sonarr:4
# and linuxserver/sonarr are one; jellyfin/jellyfin and linuxserver/jellyfin are not
mig_image_repo() {
    local i=${1%%@*} first
    [[ "${i##*/}" == *:* ]] && i=${i%:*}
    first=${i%%/*}
    [[ "$i" == */* && ( "$first" == *.* || "$first" == *:* || "$first" == localhost ) ]] && i=${i#*/}   # a registry's host
    [[ "$i" == */* ]] || i="library/$i"
    echo "$i"
}
# Whether an old image's base name is a new service's: the same; or the
# service's with a prefix (jellyseerr, overseerr -> seerr; arch-sonarr -> sonarr)
# or a suffix (qbittorrent-nox, transmission-openvpn -> its client).
mig_base_fits() { [[ "$1" == "$2" || "$1" == *"$2" || "$1" == "$2"-* ]]; }

MIG_CHOICES_EMPTY='{"map": {}, "skip": [], "paths": {}}'
mig_choices() { local f; f="$(mig_dir)/choices.json"; if [[ -f "$f" ]]; then cat "$f"; else echo "$MIG_CHOICES_EMPTY"; fi; }

# A data folder's suggested new home, from the folder its container sees:
# a kind's name or folder (tv, movies…) -> DATA_ROOT/media/<its folder>; the
# downloads -> DATA_ROOT/torrent; /data -> DATA_ROOT; else somewhere under it
mig_suggest() { # mig_suggest CONTAINER-PATH DATA_ROOT
    local b k d; b=${1##*/}; b=${b,,}
    case "$b" in
        data) echo "$2"; return ;;
        downloads|download|torrent|torrents|completed) echo "$2/torrent"; return ;;
    esac
    b=${b//[-_]/}   # movies4k, movies_4k: movies-4k
    for k in $(kinds); do
        d=$(kind_dir "$k")
        if [[ "$b" == "${k//[-_]/}" || "$b" == "${d//[-_]/}" ]]; then echo "$2/media/$d"; return; fi
    done
    echo "<a folder under $2>"
}
# A mount's part in the check: config (its app's own state: the folder you
# copy), cache (rebuilt), host (the host's own), volume (a named volume), or
# data (the media: needs a row in the path table). Config is where the new
# service keeps its own: a target it mounts from CONFIG_ROOT (Seerr's
# /app/config, Navidrome's /data), else /config.
mig_targets() { # mig_targets SVC -> "config|cache|data TAB target" for each folder the new service mounts from the stack's roots
    local cr ca tr dr; cr=$(abspath "$(env_get CONFIG_ROOT)"); ca=$(abspath "$(env_get CACHE_ROOT)")
    tr=$(abspath "$(env_get TRANSCODE_ROOT)"); dr=$(abspath "$(env_get DATA_ROOT)")
    jq -r --arg s "$1" --arg cr "${cr%/}/" --arg ca "${ca%/}/" --arg tr "${tr%/}/" --arg dr "${dr%/}/" '
        .services[$s].volumes[]? | select(.type == "bind" and (.target | startswith("/.mediastack-marks/") | not))
        | if (.source + "/" | startswith($cr)) then "config\t" + .target
          elif (.source + "/" | startswith($ca)) or (.source + "/" | startswith($tr)) then "cache\t" + .target
          elif (.source + "/" | startswith($dr)) then "data\t" + .target
          else empty end' <<<"$RENDERED_JSON"
}
mig_mount_kind() { # mig_mount_kind TYPE SOURCE TARGET TARGETS(mig_targets' lines)
    [[ "$1" == volume ]] && { echo volume; return; }
    [[ "$1" == bind ]] || { echo host; return; }
    local k t
    while IFS=$'\t' read -r k t; do [[ -n "$t" && "$3" == "$t" ]] && { echo "$k"; return; }; done <<<"$4"
    case "$3" in /config|/config/*) echo config; return ;; /cache|/cache/*|/transcode|/transcodes|/transcode/*) echo cache; return ;; esac
    case "$2" in
        /etc|/etc/*|/dev|/dev/*|/proc|/proc/*|/sys|/sys/*|/run|/run/*|/var/run|/var/run/*|/usr|/usr/*|/lib|/lib/*|*/docker.sock) echo host ;;
        *) echo data ;;
    esac
}
# Whether a path lies in (or is) a folder: by whole parts, /srv/tv2 not in /srv/tv
mig_in() { [[ "$1" == "$2" || "$1" == "${2%/}"/* ]]; }

mig_check() {
    local fresh=0 a k v
    local -a maps=() skips=() paths=()
    while (( $# )); do
        case "$1" in
            --map|--path) [[ "${2:-}" == ?*=?* ]] || die "$1 needs OLD=NEW"
                          if [[ $1 == --map ]]; then maps+=("$2"); else paths+=("$2"); fi; shift 2 ;;
            --skip)  [[ -n "${2:-}" ]] || die "--skip needs an old container's name"; skips+=("$2"); shift 2 ;;
            --fresh) fresh=1; shift ;;
            *) die "unknown argument '$1' for 'migrate check' (accepts: --map OLD=NEW, --skip OLD, --path OLD=NEW, --fresh)" ;;
        esac
    done
    local df; df="$(mig_dir)/discover.json"
    [[ -f "$df" ]] || die "nothing discovered yet — first: ./mediastack.sh migrate discover --from HOST:PATH"
    local disc; disc=$(cat "$df")
    local droot; droot=$(env_get DATA_ROOT)
    [[ -n "$droot" ]] || die "this install has no DATA_ROOT yet — install and configure it first, then check"
    droot=$(abspath "$droot"); droot=${droot%/}

    # the choices so far (kept between runs; --fresh drops them), then this run's
    local ch; if (( fresh )); then ch=$MIG_CHOICES_EMPTY; else ch=$(mig_choices); fi
    for a in "${maps[@]}";  do ch=$(jq --arg k "${a%%=*}" --arg v "${a#*=}" '.map[$k] = $v | .skip -= [$k]' <<<"$ch"); done
    for a in "${skips[@]}"; do ch=$(jq --arg k "$a" '.skip = (.skip + [$k] | unique) | del(.map[$k])' <<<"$ch"); done
    for a in "${paths[@]}"; do
        k=${a%%=*}; v=${a#*=}; k=${k%/}; v=${v%/}
        [[ "$k" == /* && "$v" == /* ]] || die "--path $a: both folders from / (OLD=NEW)"
        mig_in "$v" "$droot" || die "--path $a: the new folder must be in DATA_ROOT ($droot) — the new stack's apps see only that"
        ch=$(jq --arg k "$k" --arg v "$v" '.paths[$k] = $v' <<<"$ch")
    done
    mig_dir_make
    mig_write choices.json <<<"$ch"   # kept: the next run adds to it

    render
    local -A base=() taken=() mapped=() how=() cmap=()
    local s problems=() warns=()
    for s in $(svc_managed); do base[$s]=$(mig_image_base "$(svc_image "$s")"); done
    while IFS=$'\t' read -r k v; do cmap[$k]=$v; done < <(jq -r '.map | to_entries[] | [.key, .value] | @tsv' <<<"$ch")
    local -A skip=(); while IFS= read -r k; do [[ -n "$k" ]] && skip[$k]=1; done < <(jq -r '.skip[]' <<<"$ch")

    # every old container: chosen, skipped, by its name, by elimination, or not shipped
    local -a olds=(); mapfile -t olds < <(jq -r '.containers[].name' <<<"$disc")
    local -A oimg=() osvc=()
    for k in "${olds[@]}"; do
        oimg[$k]=$(jq -r --arg n "$k" '.containers[] | select(.name == $n) | .image' <<<"$disc")
        osvc[$k]=$(jq -r --arg n "$k" '.containers[] | select(.name == $n) | .service // ""' <<<"$disc")
    done
    for k in "${!cmap[@]}"; do
        [[ -n "${oimg[$k]+x}" ]] || problems+=("--map $k=${cmap[$k]}: no container '$k' was discovered (check --fresh drops old choices)")
        [[ -n "${base[${cmap[$k]}]+x}" ]] || problems+=("--map $k=${cmap[$k]}: '${cmap[$k]}' is no service of this stack")
    done
    for k in "${!skip[@]}"; do [[ -n "${oimg[$k]+x}" ]] || problems+=("--skip $k: no container '$k' was discovered (check --fresh drops old choices)"); done
    local -a cands=() rest=()
    mig_cands() { # mig_cands OLD -> the services its image fits (a service's own image: its name, or its name with a suffix)
        local o s; o=$(mig_image_base "${oimg[$1]}"); cands=()
        for s in "${!base[@]}"; do
            [[ "$s" == "${base[$s]}" || "$s" == "${base[$s]}"-* ]] || continue   # postgres is not authentik-db
            mig_base_fits "$o" "${base[$s]}" && cands+=("$s")
        done
        return 0   # the last image tried not fitting is no failure
    }
    for k in "${olds[@]}"; do
        [[ -n "${skip[$k]:-}" ]] && continue
        if [[ -n "${cmap[$k]:-}" ]]; then mapped[$k]=${cmap[$k]}; how[$k]=chosen; continue; fi
        mig_cands "$k"
        for s in "${cands[@]}"; do
            if [[ "$s" == "${osvc[$k]}" || "$s" == "$k" || "mediastack-$s" == "$k" ]]; then mapped[$k]=$s; how[$k]=name; break; fi
        done
        [[ -n "${mapped[$k]:-}" ]] || rest+=("$k")
    done
    for k in "${mapped[@]}"; do taken[$k]=$(( ${taken[$k]:-0} + 1 )); done
    local -a left=(); local -A unshipped=()
    for k in "${rest[@]}"; do
        mig_cands "$k"
        (( ${#cands[@]} )) || { unshipped[$k]=1; continue; }
        left=(); for s in "${cands[@]}"; do [[ -n "${taken[$s]:-}" ]] || left+=("$s"); done
        if (( ${#left[@]} == 1 )); then
            mapped[$k]=${left[0]}; how[$k]=elimination; taken[${left[0]}]=1
        else
            local opts=(); for s in $(printf '%s\n' "${cands[@]}" | sort); do opts+=("--map $k=$s"); done
            problems+=("$k (${oimg[$k]}): which service is it? $(printf '%s, or ' "${opts[@]}")--skip $k")
        fi
    done
    for s in "${!taken[@]}"; do
        (( taken[$s] > 1 )) || continue
        local who=(); for k in "${!mapped[@]}"; do [[ "${mapped[$k]}" == "$s" ]] && who+=("$k"); done
        problems+=("${who[*]} all became $s — one old container per service: --map or --skip the others")
    done

    # the path table: the choices, then the folders already in DATA_ROOT as they are
    local -A prow=() pauto=()
    while IFS=$'\t' read -r k v; do prow[$k]=$v; done < <(jq -r '.paths | to_entries[] | [.key, .value] | @tsv' <<<"$ch")
    mig_cover() { # mig_cover OLD-HOST-PATH -> the row covering it (longest), rc 1 none
        local r best=""; for r in "${!prow[@]}"; do mig_in "$1" "$r" && (( ${#r} > ${#best} )) && best=$r; done
        [[ -n "$best" ]] && echo "$best"
    }
    # every data folder first, then the shortest first: /srv/data covers
    # /srv/data/media whichever container named it first
    local t src tgt tg
    local -A ckind=() dtg=()   # old container -> its config folders; its media folders as it saw them
    local -a dm=()      # "length TAB container TAB source TAB target"
    for k in $(printf '%s\n' "${!mapped[@]}" | sort); do
        tg=$(mig_targets "${mapped[$k]}")
        while IFS=$'\t' read -r t src tgt; do
            case "$(mig_mount_kind "$t" "$src" "$tgt" "$tg")" in
                config) ckind[$k]+="$src"$'\n' ;;
                data)   dm+=("${#src}"$'\t'"$k"$'\t'"$src"$'\t'"$tgt"); dtg[$k]+="$tgt"$'\n' ;;
            esac
        done < <(jq -r --arg n "$k" '.containers[] | select(.name == $n) | .mounts[] | [.type, .source, .target] | @tsv' <<<"$disc")
    done
    local -A seen=()
    while IFS=$'\t' read -r t k src tgt; do
        [[ -n "$src" && -z "${seen[$src]:-}" ]] || continue; seen[$src]=1
        mig_cover "$src" >/dev/null && continue
        if mig_in "$src" "$droot"; then prow[$src]=$src; pauto[$src]=1; continue; fi
        problems+=("$k sees $tgt from $src: where is that now? --path $src=$(mig_suggest "$tgt" "$droot")")
    done < <(printf '%s\n' "${dm[@]}" | sort -n -k1,1 -t$'\t')
    for k in "${!prow[@]}"; do [[ -d "${prow[$k]}" ]] || warns+=("${prow[$k]} does not exist on this host yet (for $k) — the media must be visible here before anything is copied"); done

    # each app's verdict: a plain copy, or what to do before or after it
    local -A todo=()   # old container -> its steps, one a line
    local st ou og nu ng ot or nr su c; ng=$(env_get MEDIA_GROUP_GID)
    for k in $(printf '%s\n' "${!mapped[@]}" | sort); do
        s=${mapped[$k]}; st=""
        svc_enabled "$s" || st+="enable it here first: ./mediastack.sh enable $s"$'\n'
        or=$(mig_image_repo "${oimg[$k]}"); nr=$(mig_image_repo "$(svc_image "$s")")
        [[ "$or" == "$nr" ]] \
            || st+="another image there ($or; here $nr): its folder may be laid out differently — see its notes in docs/migration-existing.md, or start it fresh"$'\n'
        local -A nt=(); while IFS=$'\t' read -r t ot; do [[ "$t" == data ]] && nt[$ot]=1; done < <(mig_targets "$s")
        while IFS= read -r ot; do
            [[ -z "$ot" || -n "${nt[$ot]:-}" ]] && continue
            if (( ${#nt[@]} )); then c="here at $(printf '%s\n' "${!nt[@]}" | sort | paste -sd, | sed 's/,/, /g')"; else c="here it sees no media"; fi
            st+="it saw media at $ot there; $c: after the copy, change the paths it stored in the app itself, or start it fresh"$'\n'
        done <<<"${dtg[$k]:-}"
        unset nt
        su=${s//-/_}; su=${su^^}
        ou=$(jq -r --arg n "$k" '.containers[] | select(.name == $n) | .ids.PUID // ""' <<<"$disc")
        og=$(jq -r --arg n "$k" '.containers[] | select(.name == $n) | .ids.PGID // ""' <<<"$disc")
        nu=$(env_get "${su}_UID")
        [[ -z "$ou" || -z "$nu" || "$ou" == "$nu" ]] \
            || st+="it ran as user $ou there, $nu here: give it $ou in configure's UID map (${su}_UID) before its first start, or ./mediastack.sh fix-perms $s after the copy"$'\n'
        [[ -z "$og" || -z "$ng" || "$og" == "$ng" ]] \
            || st+="it ran in group $og there; the media group here is $ng (MEDIA_GROUP_GID): the same in configure, or the media's group changed to $ng"$'\n'
        todo[$k]=$st
    done

    # what it is, said
    echo "The old stack: $(jq -r '.source | (.host // "this host") + ":" + .path + " (" + .hostname + ")"' <<<"$disc"), read $(jq -r .taken <<<"$disc")"
    echo
    echo "Apps:"
    local note ver n_copy=0 n_steps=0 n_not=0 n_skip=0
    for k in "${olds[@]}"; do
        if [[ -n "${skip[$k]:-}" ]]; then note="skipped (--skip)"; n_skip=$((n_skip + 1))
        elif [[ -n "${mapped[$k]:-}" ]]; then
            note="-> ${mapped[$k]}"
            case "${how[$k]}" in chosen) note+=" (--map)" ;; elimination) note+=" (the one left its image fits — check it)" ;; esac
            if [[ -z "${todo[$k]}" ]]; then note+=": copy its folder as it is"; n_copy=$((n_copy + 1))
            else note+=": copy its folder, with the steps below"; n_steps=$((n_steps + 1)); fi
        elif [[ -n "${unshipped[$k]:-}" ]]; then note="not one of ours: add it yourself (./mediastack.sh new-service), --map it if it is one, or --skip it"; n_not=$((n_not + 1))
        else note="undecided (below)"; fi
        printf '  %-22s %-44s %s\n' "$k" "${oimg[$k]}" "$note"
        [[ -n "${mapped[$k]:-}" ]] || continue
        while IFS= read -r c; do [[ -z "$c" ]] || printf '      its folder there: %s\n' "$c"; done <<<"${ckind[$k]:-}"
        ver=$(jq -r --arg n "$k" '.containers[] | select(.name == $n) | .version // ""' <<<"$disc")
        [[ -z "$ver" ]] || printf '      version there: %s — the image here must be that or newer\n' "$ver"
        while IFS= read -r c; do [[ -z "$c" ]] || printf '      - %s\n' "$c"; done <<<"${todo[$k]}"
    done
    echo
    echo "Media folders (old host -> this host):"
    if (( ${#prow[@]} )); then
        for k in $(printf '%s\n' "${!prow[@]}" | sort); do
            note=""; [[ -z "${pauto[$k]:-}" ]] || note="  (already in DATA_ROOT: as it is)"
            printf '  %s -> %s%s\n' "$k" "${prow[$k]}" "$note"
        done
    else echo "  (none)"; fi
    (( ${#warns[@]} == 0 )) || { echo; for a in "${warns[@]}"; do warn "$a"; done; }
    if (( ${#problems[@]} )); then
        echo
        for a in "${problems[@]}"; do fail "$a"; done
        die "${#problems[@]} thing(s) above to decide — run check again with them (what you chose is kept)"
    fi
    echo
    ok "checked: $n_copy to copy as they are, $n_steps with steps, $n_not not ours, $n_skip skipped — how to copy: docs/migration-existing.md"
}
