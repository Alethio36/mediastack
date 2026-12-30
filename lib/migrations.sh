#!/usr/bin/env bash
# lib/migrations.sh — the .env schema migrations: migrate_env (run by load_env
# on every command) and one migrate_env_<n>_to_<n+1> per schema step. Adding
# a step = bump SCRIPT_SCHEMA in the entrypoint + one function here + the
# matching change in .env.example (CI enforces the bump). Sourced by the
# entrypoint; relies on lib/common.sh's env_* primitives.

migrate_env() { # .env up to this script's schema, every step under .env's write lock: a run that waited reads the schema again and finds the work done
    local have; have=$(env_get ENV_SCHEMA)
    # up to date: no lock to take (every command loads .env — none waits on an interactive configure's hold)
    [[ "${have:-0}" != "$SCRIPT_SCHEMA" ]] || return 0
    env_locked _migrate_env
}
_migrate_env() {
    local have; have=$(env_get ENV_SCHEMA); have=${have:-0}   # no layout version: older than schema 1
    if (( have > SCRIPT_SCHEMA )); then
        die ".env schema ($have) is NEWER than this script ($SCRIPT_SCHEMA).
  You likely downgraded the repo. Run 'git pull' to return to the newer
  version, or restore .env from a backup matching this script."
    fi
    while (( have < SCRIPT_SCHEMA )); do
        # the schema is part of the name: several steps run within one second,
        # and a timestamp alone made each overwrite the last (only the newest
        # pre-migration state survived — never the file the user started with)
        local bak; bak="$ENV_BACKUP_DIR/.env.bak.$(date +%Y%m%d%H%M%S).schema$have"
        install -d -m 700 "$ENV_BACKUP_DIR"; repo_owned "$LOCAL_DIR" "$ENV_BACKUP_DIR"
        cp "$ENV_FILE" "$bak"; repo_owned "$bak"
        local next=$((have + 1))
        info "Migrating .env schema $have -> $next (backup written)"
        "migrate_env_${have}_to_${next}"
        env_set ENV_SCHEMA "$next"
        have=$next
    done
    env_backups_prune
}

env_backups_prune() { # keep the oldest .env backup (the file you started with) and the newest ENV_BACKUP_KEEP-1
    local -a all=() f
    for f in "$ENV_BACKUP_DIR"/.env.bak.*; do [[ -e "$f" ]] && all+=("$f"); done   # a glob sorts by name = by date
    (( ${#all[@]} > ENV_BACKUP_KEEP )) || return 0
    for f in "${all[@]:1:${#all[@]}-ENV_BACKUP_KEEP}"; do rm -f "$f"; done
}
migrate_env_0_to_1() { :; } # base schema: nothing to do
migrate_env_1_to_2() {
    # profiles were groups; now profile == service name. Translate.
    local cur out="" tok
    cur=$(env_get COMPOSE_PROFILES)
    for tok in ${cur//,/ }; do case "$tok" in
        core) out+="gluetun qbittorrent sonarr radarr prowlarr jellyfin npm " ;;
        search) out+="meilisearch jellysearch " ;;
        requests) out+="seerr " ;;
        music) out+="lidarr " ;;
        subs) out+="bazarr " ;;
        dns) out+="pihole " ;;
        tunnel) out+="cloudflared " ;;
        torrents-extra) out+="deluge transmission " ;;
        tv) out+="ersatztv " ;;
        *) out+="$tok " ;;   # already a service name
    esac; done
    env_set COMPOSE_PROFILES "$(echo "$out" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | paste -sd, -)"
    info "Profiles translated to per-service form: $(env_get COMPOSE_PROFILES)"
}
migrate_env_2_to_3() {
    # ersatztv's upstream image is rootful (no user mapping) — a UID entry
    # for it made doctor audit root-owned files against a fictional owner.
    env_del ERSATZTV_UID
    info "Removed ERSATZTV_UID (ersatztv runs as root by upstream design)."
}
migrate_env_3_to_4() { :; } # .env.example default change only; existing values stand
migrate_env_4_to_5() { :; } # additive only (arr instances, wire credentials)
migrate_env_5_to_6() { :; } # additive only (stack-wide arr login)
migrate_env_6_to_7() {
    # wave 4 adds wizarr: adopt its vars so enable/up on an existing .env
    # never renders unset variables (configure's self-heal only runs there).
    if ! grep -qE '^WIZARR_UID=' "$ENV_FILE"; then
        local max
        max=$(uid_max)
        env_set WIZARR_UID "$(( ${max:-$(env_get UID_BASE)} + 1 ))"
        info "New service variable WIZARR_UID -> $(env_get WIZARR_UID)"
    fi
    grep -qE '^WIZARR_UPDATE=' "$ENV_FILE" || env_set WIZARR_UPDATE true
}
migrate_env_7_to_8() {
    # wave 5 adds apprise (+ cleanuparr later in the wave)
    if ! grep -qE '^APPRISE_UID=' "$ENV_FILE"; then
        local max
        max=$(uid_max)
        env_set APPRISE_UID "$(( ${max:-$(env_get UID_BASE)} + 1 ))"
        info "New service variable APPRISE_UID -> $(env_get APPRISE_UID)"
    fi
    grep -qE '^APPRISE_UPDATE=' "$ENV_FILE" || env_set APPRISE_UPDATE true
    if ! grep -qE '^CLEANUPARR_UID=' "$ENV_FILE"; then
        local cmax
        cmax=$(uid_max)
        env_set CLEANUPARR_UID "$(( ${cmax:-$(env_get UID_BASE)} + 1 ))"
        info "New service variable CLEANUPARR_UID -> $(env_get CLEANUPARR_UID)"
    fi
    grep -qE '^CLEANUPARR_UPDATE=' "$ENV_FILE" || env_set CLEANUPARR_UPDATE true
}
migrate_env_8_to_9() {
    # watchstate joins as an official service
    if ! grep -qE '^WATCHSTATE_UID=' "$ENV_FILE"; then
        local wmax
        wmax=$(uid_max)
        env_set WATCHSTATE_UID "$(( ${wmax:-$(env_get UID_BASE)} + 1 ))"
        info "New service variable WATCHSTATE_UID -> $(env_get WATCHSTATE_UID)"
    fi
    grep -qE '^WATCHSTATE_UPDATE=' "$ENV_FILE" || env_set WATCHSTATE_UPDATE true
}
migrate_env_9_to_10() {
    if ! grep -qE '^NAVIDROME_UID=' "$ENV_FILE"; then
        local nmax
        nmax=$(uid_max)
        env_set NAVIDROME_UID "$(( ${nmax:-$(env_get UID_BASE)} + 1 ))"
        info "New service variable NAVIDROME_UID -> $(env_get NAVIDROME_UID)"
    fi
    grep -qE '^NAVIDROME_UPDATE=' "$ENV_FILE" || env_set NAVIDROME_UPDATE true
}
migrate_env_10_to_11() {
    # two reading/listening servers join; adopt their UID/UPDATE vars
    local svc var last
    for svc in AUDIOBOOKSHELF KAVITA; do
        var="${svc}_UID"
        if ! grep -qE "^${var}=" "$ENV_FILE"; then
            last=$(uid_max)
            env_set "$var" "$(( ${last:-$(env_get UID_BASE)} + 1 ))"
            info "New service variable $var -> $(env_get "$var")"
        fi
        grep -qE "^${svc}_UPDATE=" "$ENV_FILE" || env_set "${svc}_UPDATE" true
    done
}
migrate_env_11_to_12() {
    if ! grep -qE '^LAZYLIBRARIAN_UID=' "$ENV_FILE"; then
        local lmax
        lmax=$(uid_max)
        env_set LAZYLIBRARIAN_UID "$(( ${lmax:-$(env_get UID_BASE)} + 1 ))"
        info "New service variable LAZYLIBRARIAN_UID -> $(env_get LAZYLIBRARIAN_UID)"
    fi
    grep -qE '^LAZYLIBRARIAN_UPDATE=' "$ENV_FILE" || env_set LAZYLIBRARIAN_UPDATE true
}
migrate_env_12_to_13() {
    # NPM left the stack when Traefik replaced it (its fragment is gone), but
    # its profile name and variables lingered in .env.example and in every
    # .env written from it. A profile that selects nothing is noise in
    # COMPOSE_PROFILES; drop it and the two dead variables.
    local cur out="" tok
    cur=$(env_get COMPOSE_PROFILES)
    for tok in ${cur//,/ }; do [[ "$tok" == npm ]] || out+="$tok,"; done
    [[ "${out%,}" == "$cur" ]] || { env_set COMPOSE_PROFILES "${out%,}"; info "COMPOSE_PROFILES: dropped 'npm' (no such service since Traefik replaced it)"; }
    env_del NPM_UPDATE; env_del NPM_HTTP_PORT
    # the panel's host user is written by frontdoor-install; declared empty
    # here so a render never warns about an unset variable
    grep -qE '^OLIVETIN_UID=' "$ENV_FILE" || env_set OLIVETIN_UID ""
    grep -qE '^OLIVETIN_GID=' "$ENV_FILE" || env_set OLIVETIN_GID ""
    grep -qE '^CF_DNS_API_TOKEN=' "$ENV_FILE" || env_set CF_DNS_API_TOKEN ""
}
migrate_env_13_to_14() {
    # NPM returns as a shipped fragment (an alternative edge, not wired);
    # root-by-image, so only its update toggle is adopted
    grep -qE '^NPM_UPDATE=' "$ENV_FILE" || env_set NPM_UPDATE true
}
migrate_env_14_to_15() {
    # transcodes get their own root: a few GB per stream at source bitrate,
    # written and read back while someone watches — the one part of the cache
    # that must not sit on a network share. Existing installs keep it under
    # their cache (where wire jellyfin already pointed it); configure asks
    # where it should really live.
    if [[ -z "$(env_get TRANSCODE_ROOT)" ]]; then
        env_set TRANSCODE_ROOT "$(env_get CACHE_ROOT)/transcodes"
        info "New root TRANSCODE_ROOT -> $(env_get TRANSCODE_ROOT) (relocate with: ./mediastack.sh configure)"
    fi
}
migrate_env_15_to_16() { :; } # .env.example default change only (DATA_ROOT=./data); existing values stand
migrate_env_16_to_17() { :; } # .env.example comment only (relative roots are refused at runtime)
migrate_env_17_to_18() {
    # media subdirectory names become .env-driven (MEDIA_DIR_*); the values
    # written here are the names every existing install already uses
    local kv
    for kv in MEDIA_DIR_MOVIES=movies MEDIA_DIR_MOVIES_4K=movies-4k MEDIA_DIR_TV=tv \
              MEDIA_DIR_TV_ANIME=tv-anime MEDIA_DIR_MUSIC=music; do
        grep -qE "^${kv%%=*}=" "$ENV_FILE" || env_set "${kv%%=*}" "${kv#*=}"
    done
}
migrate_env_18_to_19() { :; } # NOTIFY_GRACE added to .env.example; env_get default (30) stands for existing installs
migrate_env_19_to_20() { :; } # .env.example default change only (UPDATE_DEFER_IF_ACTIVE=true); existing values stand
migrate_env_20_to_21() { :; } # BACKUP_KEEP_PREUPDATE added to .env.example; env_get default (3) stands
migrate_env_21_to_22() {
    # media manifest: read-only and cheap, so on by default for existing
    # installs too; the timer itself needs apply-timer (doctor says so)
    if ! grep -qE '^MANIFEST_SCHEDULE=' "$ENV_FILE"; then
        env_set MANIFEST_SCHEDULE "*-*-* 03:30"
        info "New: nightly media manifest (MANIFEST_SCHEDULE=*-*-* 03:30). Install its timer: ./mediastack.sh apply-timer"
    fi
}
migrate_env_22_to_23() {
    # audiobookshelf + kavita now run as their own UIDs via `user:` — their
    # images ignore PUID, so everything they wrote until now is root-owned.
    # The handover (stop, chown) must happen right before `up` recreates them,
    # not here: migrations also run from `upgrade` and the panel's 5-minute
    # refresh timer, and stopping them there would leave them down unattended.
    env_set UID_HANDOVER "audiobookshelf kavita"
    info "audiobookshelf + kavita will run as their own users from the next 'up' (their files are handed over then)."
}
migrate_env_23_to_24() { :; } # BACKUP_KEEP_MONTHLY added to .env.example (it was read, default 6, but never listed); existing values stand
migrate_env_24_to_25() { :; } # AUDIT_ENABLED added to .env.example; env_get default (false) stands
migrate_env_25_to_26() { :; } # AUDIT_KEEP_DAYS added to .env.example; env_get default (365) stands
migrate_env_26_to_27() {
    # the arrs' recycle bin, on by default — existing installs too, with the
    # warning: it keeps what an arr deletes, on the media drive
    local kv
    for kv in RECYCLE_ENABLED=true RECYCLE_ROOT= RECYCLE_DAYS=7; do
        grep -qE "^${kv%%=*}=" "$ENV_FILE" || env_set "${kv%%=*}" "${kv#*=}"
    done
    warn "New: the arr recycle bin is ON. Files an arr deletes or replaces on an upgrade are moved to DATA_ROOT/recycle and kept $(env_get RECYCLE_DAYS) days."
    warn "  It uses space on the media drive (a 4K remux can be 50+ GB); doctor and the nightly manifest warn when it grows."
    warn "  Applied at the next: ./mediastack.sh wire arr   —   turn it off first: ./mediastack.sh recycle off"
}
migrate_env_27_to_28() {
    # the repo root's layout: what you write moves to custom/, what the
    # script generates to local/ (README: "Where things live"). Idempotent —
    # an interrupted run finishes on the next; both copies present stops it.
    layout_move "$SCRIPT_DIR/docker-compose.override.yml" "$OVERRIDE_FILE"
    layout_move "$LOCAL_DIR/proxy.d" "$PROXY_DIR"
    layout_move "$LOCAL_DIR/trash-overrides.yml" "$TRASH_OVERRIDES"
    layout_move "$SCRIPT_DIR/.pins.yml" "$PINS_FILE"
    layout_move "$SCRIPT_DIR/.wired" "$WIRED_FILE"
    local b
    for b in "$SCRIPT_DIR"/.env.bak.*; do
        [[ -e "$b" ]] && layout_move "$b" "$ENV_BACKUP_DIR/${b##*/}"
    done
    env_del TRAEFIK_LOCAL_PROXY   # was written, never read: traefik-setup copies custom/proxy.d in
    info "Layout: your files are now in custom/ (override.yml, compose.d/, proxy.d/, trash-overrides.yml),"
    info "  the script's in local/ (pins, VPN overlay, .env backups). README: \"Where things live\"."
}
layout_move() { # layout_move OLD NEW — move once; both present is a conflict for you to settle
    [[ -e "$1" ]] || return 0
    [[ -e "$2" ]] && die "Both $1 and $2 exist — compare them, keep the one you want at
  $2, delete the other, then re-run. Nothing else was changed."
    mkdir -p "$(dirname "$2")"; repo_owned "$(dirname "$2")"   # mkdir, not install -d: never loosen an existing folder's mode
    mv "$1" "$2"; repo_owned "$2"
    info "moved ${1#"$SCRIPT_DIR"/} -> ${2#"$SCRIPT_DIR"/}"
}
migrate_env_28_to_29() {
    # .env holds settings only: the script's pending-work markers move to
    # local/state/ (state_get/state_set)
    local k v
    for k in WIRE_REPOINT UID_HANDOVER; do
        v=$(env_get "$k")
        [[ -n "$v" ]] && state_set "$k" "$v"
        env_del "$k"
    done
    # an inline comment was shipped in .env.example; the script read it as part
    # of the value (so 'skip' could never match) — keep just the value
    sed -i -E 's/^(UPDATE_DEFER_ACTION=[a-z]+)[[:space:]]+#.*$/\1/' "$ENV_FILE"
}
migrate_env_29_to_30() {
    # a backup timer of its own: daily, an hour after the update time (04:00
    # when updates are off) — restore points no longer depend on updates
    grep -qE '^BACKUP_SCHEDULE=' "$ENV_FILE" && return 0
    local t; t=$(sched_time_after "$(env_get UPDATE_SCHEDULE)")
    env_set BACKUP_SCHEDULE "*-*-* $t"
    info "New: daily automatic backups at $t (BACKUP_SCHEDULE) — skipped on nights an update already took a restore point."
    info "  Install its timer: ./mediastack.sh apply-timer   —   change it: ./mediastack.sh configure"
}
migrate_env_30_to_31() {
    # optional outgoing email for the portal (docs/email.md): the keys, empty
    local k
    for k in SMTP_HOST SMTP_PORT SMTP_STARTTLS SMTP_TLS SMTP_USER SMTP_PASSWORD SMTP_FROM; do
        grep -qE "^$k=" "$ENV_FILE" || env_set "$k" ""
    done
    info "New: the portal can send email — optional: ./mediastack.sh configure (docs/email.md)"
}
migrate_env_31_to_32() {
    # Apprise's default moved outside the VPN (docs/vpn-membership.md). An
    # install that follows the default moves with it at the next `up`, so the
    # apps holding its address are marked for re-pointing then — exactly what
    # `vpn apprise off` would do. An explicit APPRISE_VPN stays as set.
    [[ -n "$(env_get APPRISE_VPN)" ]] && return 0
    svc_enabled apprise || return 0   # not enabled: nothing to re-point now
    repoint_mark apprise
    info "Apprise now runs outside the VPN by default — the next 'up' moves it and re-points every app that notifies it (keep it inside: ./mediastack.sh vpn apprise on)"
}
migrate_env_32_to_33() {
    # the download client is a choice when several are enabled (lib/roles.sh);
    # empty keeps today's: the first enabled, qBittorrent before the others
    grep -qE '^DOWNLOAD_CLIENT=' "$ENV_FILE" || env_set DOWNLOAD_CLIENT ""
}
migrate_env_33_to_34() {
    # Deluge is a download client wire sets up: its web password, generated by wire
    grep -qE '^DELUGE_PASSWORD=' "$ENV_FILE" || env_set DELUGE_PASSWORD ""
}
migrate_env_58_to_59() {
    # gluetun's resolvers: a choice now (configure asks; up refuses a name
    # gluetun lacks, or a list it would read wrong), and a new default for new
    # installs — Quad9 and CIRA, unfiltered (docs/privacy.md). This install
    # keeps the one it had: empty meant Cloudflare, so it is written; a list
    # written by hand is tidied to the form up accepts
    local v t
    v=$(sed -n 's/^VPN_DNS_RESOLVERS=//p' "$ENV_FILE" | tail -n1); v=$(env_decode "$v")
    if [[ -z "$v" ]]; then env_set VPN_DNS_RESOLVERS cloudflare; return 0; fi
    t=$(vpn_dns_tidy "$v")
    if [[ "$t" != "$v" && -n "$t" ]]; then env_set VPN_DNS_RESOLVERS "$t"; info "VPN_DNS_RESOLVERS: '$v' written as gluetun reads it: '$t'"; fi
}
migrate_env_59_to_60() { :; } # UPDATE_DEFER_SKIP_MAX and JELLYFIN_PLUGIN_UPDATES added: their defaults (2; mediastack) stand for existing installs
migrate_env_60_to_61() { :; } # SYSTEM_UPDATES, SYSTEM_UPDATES_ORIGINS and SYSTEM_REBOOT added: off, security, off — nothing changes on an existing host
migrate_env_72_to_73() {
    # JellySearch retired: search is Jellyfin's own Meilisearch plugin
    # (services/jellyfin/search.sh). JellySearch read Jellyfin's database from
    # outside and missed index runs whenever SQLite's WAL files were gone; its
    # author archived it. Meilisearch stays (it is the plugin's engine); the
    # next up removes JellySearch's container (an orphan now), the next wire
    # installs the plugin and builds its index
    local p was=0
    p=$(env_get COMPOSE_PROFILES)
    if [[ ",$p," == *,jellysearch,* ]]; then
        was=1
        p=$(tr ',' '\n' <<<"$p" | grep -vx jellysearch | awk 'NF' | paste -sd, -)
        [[ ",$p," == *,meilisearch,* ]] || p="${p:+$p,}meilisearch"
        env_set COMPOSE_PROFILES "$p"
    fi
    env_del JELLYSEARCH_INDEX_CRON; env_del JELLYSEARCH_UPDATE
    # a hold on it would name a service compose no longer has: compose refuses the whole file
    if [[ -f "$PINS_FILE" ]] && grep -q '^  jellysearch:' "$PINS_FILE"; then
        sed -i '/^  jellysearch:/,+1d' "$PINS_FILE"
        [[ $(grep -c ':' "$PINS_FILE") -le 1 ]] && rm -f "$PINS_FILE"
    fi
    (( was )) || return 0
    info "New: instant search is Jellyfin's own Meilisearch plugin now — JellySearch is retired (archived by its author; it missed index runs). The next up removes its container; the next wire installs the plugin into Jellyfin and builds its index"
}
migrate_env_71_to_72() {
    # how the arrs name what they import (NAMING, services/_arr/README.md):
    # TRaSH's scheme, set by the next wire on an arr that still names files as
    # it ships — one whose naming you changed is left as it is
    grep -qE '^NAMING=' "$ENV_FILE" || env_set NAMING trash
    [[ ",$(env_get COMPOSE_PROFILES)," =~ ,(radarr|sonarr|lidarr)[^,]*, ]] || return 0   # read directly: migrations run before anything renders
    info "New: the arrs name new files the TRaSH way (films with their edition, series with their TVDB ID) — set once by the next wire where an arr still names files as it ships; files already there keep their names. NAMING=keep leaves the arrs as they ship"
}
migrate_env_70_to_71() { :; } # VPN added: on — an install that has a VPN keeps it; one without has its services refused at up until configure settles it (as before)
migrate_env_69_to_70() {
    # Jellyfin's art and trickplay moved to the data drive (DATA_ROOT/jellyfin/,
    # services/jellyfin/README.md): up moves them out of its config. The old
    # setting named a folder for a mount at /config/data/metadata — the
    # linuxserver image's path; this image never used it, its art stayed in its
    # config. Named, never carried over silently.
    local old f
    old=$(grep -E '^JELLYFIN_METADATA_DIR=' "$ENV_FILE" | tail -n1 | cut -d= -f2- || true)
    [[ -z "$old" ]] || warn "migration: JELLYFIN_METADATA_DIR=$old removed — Jellyfin's art is on the data drive now (DATA_ROOT/jellyfin/metadata; up moves it there). Jellyfin never used that folder: what is in it is older copies"
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        warn "migration: ${f#"$SCRIPT_DIR"/} still mounts \${JELLYFIN_METADATA_DIR} — remove that line (a setting gone: compose refuses an empty path)"
    done <<<"$(grep -rlF 'JELLYFIN_METADATA_DIR' "$CUSTOM_DIR" 2>/dev/null || true)"
    env_del JELLYFIN_METADATA_DIR
    info "New: Jellyfin's art and trickplay live on the data drive (DATA_ROOT/jellyfin/), out of restore points — the next up moves them out of its config (minutes, once)"
}
migrate_env_68_to_69() {
    # Jellyfin's stream guard (services/traefik/guard.sh): on — its media through the edge only for a signed-in app
    grep -qE '^JELLYFIN_STREAM_GUARD=' "$ENV_FILE" || env_set JELLYFIN_STREAM_GUARD yes
    info "New: Jellyfin's media through the edge only for a signed-in app (Jellyfin itself serves it to anyone with an item's ID). An app of yours that stops playing remotely: tell the maintainers, and JELLYFIN_STREAM_GUARD=no meanwhile"
}
migrate_env_67_to_68() {
    # upstream mode (lib/upstream.sh): off until UPSTREAM_PROXIES is set
    grep -qE '^UPSTREAM_PROXIES=' "$ENV_FILE" || env_set UPSTREAM_PROXIES ""
    grep -qE '^UPSTREAM_TLS=' "$ENV_FILE" || env_set UPSTREAM_TLS terminate
    grep -qE '^UPSTREAM_URL=' "$ENV_FILE" || env_set UPSTREAM_URL ""
    info "New: upstream mode — reached through a proxy elsewhere (a VPS) over WireGuard, NetBird or Tailscale, for a home behind CGNAT. Off until you set it: ./mediastack.sh upstream set"
}
migrate_env_66_to_67() {
    # the report (lib/report.sh): off until REPORT_URL is set — its schedules ready for then
    grep -qE '^REPORT_URL=' "$ENV_FILE" || env_set REPORT_URL ""
    grep -qE '^REPORT_SCHEDULE=' "$ENV_FILE" || env_set REPORT_SCHEDULE "*-*-* *:00:00"
    grep -qE '^REPORT_HEARTBEAT=' "$ENV_FILE" || env_set REPORT_HEARTBEAT "*-*-* *:*:00"
    info "New: the report — this install's status as JSON for a dashboard or a watchdog. Off until you give it an address: ./mediastack.sh report set"
}
migrate_env_65_to_66() {
    # SMART (lib/smart.sh): off on an existing install until the household
    # chooses its disks — nothing is installed by an upgrade unasked
    grep -qE '^SMART_DISKS=' "$ENV_FILE" || env_set SMART_DISKS off
    grep -qE '^SMART_SCHEDULE=' "$ENV_FILE" || env_set SMART_SCHEDULE "*-*-* 03:45"
    info "New: the disks' own health (SMART) — doctor reads each disk, and the long self-test reads every sector once a month, a slice a night. Off until you choose the disks: ./mediastack.sh configure (or SMART_DISKS=roots in .env, then ./mediastack.sh apply-timer)."
}
migrate_env_64_to_65() {
    # checksums (lib/checksum.sh): a slice of the library read back each night,
    # at 00:30 — before the 03:30 manifest; the first cycle reads it all in
    grep -qE '^CHECKSUM_SCHEDULE=' "$ENV_FILE" && return 0
    env_set CHECKSUM_SCHEDULE "*-*-* 00:30"
    info "New: each media file's checksum, a slice of the library read back nightly at 00:30 (CHECKSUM_SCHEDULE): doctor names a file whose contents changed on the disk."
    info "  Install its timer: ./mediastack.sh apply-timer   —   change or empty it in .env; leave a share out with CHECKSUM_SKIP"
}
migrate_env_63_to_64() {
    # set-user-facing's override (<STEM>_USER_FACING=true|false) only ever chose
    # which stream an app's update notices reach, while the label grew other
    # meanings (the portal's cards, Getting started): it became notify route,
    # <STEM>_NOTIFY=users|ops — each value carried over, each one named
    local line k v
    while IFS= read -r line; do
        [[ "$line" =~ ^([A-Z0-9_]+)_USER_FACING=(.*)$ ]] || continue
        k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}
        case "$v" in
            true)  env_set "${k}_NOTIFY" users; info "migration: ${k}_USER_FACING=true is now ${k}_NOTIFY=users (notify route)" ;;
            false) env_set "${k}_NOTIFY" ops;   info "migration: ${k}_USER_FACING=false is now ${k}_NOTIFY=ops (notify route)" ;;
            *)     warn "migration: ${k}_USER_FACING=$v was neither true nor false — removed; set it again: ./mediastack.sh notify route <service> users|ops" ;;
        esac
        env_del "${k}_USER_FACING"
    done < <(grep -E '^[A-Z0-9_]+_USER_FACING=' "$ENV_FILE" || true)
}
migrate_env_62_to_63() {
    # every kind of media names its folder by a setting (lib/kinds.tsv): the
    # values written are the names every existing install already uses
    local kv
    for kv in MEDIA_DIR_BOOKS=books MEDIA_DIR_AUDIOBOOKS=audiobooks MEDIA_DIR_PODCASTS=podcasts \
              MEDIA_DIR_COMICS=comics MEDIA_DIR_MANGA=manga MEDIA_DIR_RECORDINGS=recordings; do
        grep -qE "^${kv%%=*}=" "$ENV_FILE" || env_set "${kv%%=*}" "${kv#*=}"
    done
}
migrate_env_61_to_62() { :; } # the edge's fixed range (MEDIASTACK_EDGE_SUBNET, _IP_RANGE, CLOUDFLARED_EDGE_ADDRESS) and CrowdSec's settings added: their defaults stand; up moves the edge network once (network_ensure)
migrate_env_57_to_58() {
    # Jellyfin's plain-HTTP port follows the domain like the other apps people
    # sign in to: with the portal its password is everyone's one password, and
    # it crossed the LAN unencrypted (the live audit, 1 Dec 2026). A closed
    # setting stays closed; an open one (the old default) now follows
    local was=""
    if grep -qE '^JELLYFIN_ADDRESS=' "$ENV_FILE"; then was=$(env_get JELLYFIN_ADDRESS); env_del JELLYFIN_ADDRESS; fi
    grep -qE '^JELLYFIN_BIND=' "$ENV_FILE" || env_set JELLYFIN_BIND "${was:+$was:}"
    if [[ -n "$(env_get STACK_DOMAIN)" && -z "$was" ]]; then
        warn "Jellyfin's plain-HTTP port (http://<host>:8096) now answers this host only: the stack has a domain. A TV or phone app set up with that address: change its server to https://jellyfin.$(env_get STACK_DOMAIN). An old TV app without HTTPS: JELLYFIN_BIND=0.0.0.0: in .env, then up."
    else
        info "JELLYFIN_ADDRESS is now JELLYFIN_BIND (\"<address>:\"); yours is kept: '${was:+$was:}'."
    fi
}

migrate_env_56_to_57() {
    # the zones (lib/networks.tsv, docs/roadmap.md: H2): the one stack network
    # becomes the backend — its settings renamed, values kept — and the
    # frontend joins it with a range of its own
    local old new
    for old in MEDIASTACK_SUBNET:MEDIASTACK_BACKEND_SUBNET MEDIASTACK_IP_RANGE:MEDIASTACK_BACKEND_IP_RANGE TRAEFIK_ADDRESS:TRAEFIK_BACKEND_ADDRESS; do
        new=${old#*:}; old=${old%%:*}
        if grep -qE "^$old=" "$ENV_FILE"; then
            grep -qE "^$new=" "$ENV_FILE" || env_set "$new" "$(env_get "$old")"
            env_del "$old"
        fi
    done
    grep -qE '^MEDIASTACK_FRONTEND_SUBNET=' "$ENV_FILE" || env_set MEDIASTACK_FRONTEND_SUBNET 172.31.251.0/24
    grep -qE '^MEDIASTACK_FRONTEND_IP_RANGE=' "$ENV_FILE" || env_set MEDIASTACK_FRONTEND_IP_RANGE 172.31.251.128/25
    grep -qE '^TRAEFIK_FRONTEND_ADDRESS=' "$ENV_FILE" || env_set TRAEFIK_FRONTEND_ADDRESS 172.31.251.2
    # the generated overlay from before names the network 'mediastack', gone
    # now: every command would fail to render until up regenerated it (found
    # live 29 Nov 2026: status, right after the pull). Without it the stack
    # renders; up (vpn_gen) writes it again from the labels
    rm -f "$OVERLAY_FILE"
    info "New: the stack's network splits into zones (lib/networks.tsv) — edge (what faces the internet), frontend (what the household opens: Jellyfin, Seerr, Wizarr, Audiobookshelf, Kavita, Navidrome) and backend (the tools behind the portal) — so a hijacked app the household opens reaches no tool. up moves every container once. If 172.31.251.0/24 clashes with your LAN, change MEDIASTACK_FRONTEND_SUBNET first. Your own services in custom/ that name the network 'mediastack' must name 'mediastack-backend' (or carry mediastack.zone)."
}

migrate_env_55_to_56() {
    # Jellyfin's LAN port a setting (docs/roadmap.md, G2): empty, every address,
    # as it listens today — written so compose reads it declared
    grep -qE '^JELLYFIN_ADDRESS=' "$ENV_FILE" || env_set JELLYFIN_ADDRESS ""
    info "New: JELLYFIN_ADDRESS — Jellyfin's LAN port (http://<host>:8096) stays open as before; 127.0.0.1 closes it to this host, for one with a public address (README, Jellyfin)."
}

migrate_env_54_to_55() { :; } # Dispatcharr's lines added to .env.example: its UID comes from _configure_selfheal, its login from logins_fill, updates include it by default — nothing to write

migrate_env_53_to_54() {
    # port forwarding (docs/design-vpn.md, slice 4): off, as every install runs today
    grep -qE '^VPN_PORT_FORWARDING=' "$ENV_FILE" || env_set VPN_PORT_FORWARDING off
    grep -qE '^VPN_FORWARDED_PORT=' "$ENV_FILE" || env_set VPN_FORWARDED_PORT ""
    info "New: port forwarding to the download client, for a provider that forwards a port (ProtonVPN, PIA, PrivateVPN; AirVPN and Windscribe with a port you set) — configure asks; it stays off."
}

migrate_env_52_to_53() {
    # server choices (docs/design-vpn.md, slice 3): regions, ISPs, categories
    # and server flags join .env, empty — every provider keeps choosing as it did
    local k
    for k in VPN_SERVER_REGIONS VPN_SERVER_ISPS VPN_SERVER_CATEGORIES VPN_SERVER_FLAGS; do
        grep -qE "^$k=" "$ENV_FILE" || env_set "$k" ""
    done
    info "New: server choices — region, city, ISP, category (NordVPN's P2P servers, say) and server flags, where your provider has them; each checked against gluetun's own server list before gluetun starts (configure asks)."
}

migrate_env_51_to_52() {
    # OpenVPN (docs/design-vpn.md, slice 2): its login, protocol, client
    # certificate and keys join .env, empty — WireGuard stays what runs
    local k
    for k in OPENVPN_USER OPENVPN_PASSWORD OPENVPN_PROTOCOL OPENVPN_CERT OPENVPN_KEY OPENVPN_ENCRYPTED_KEY OPENVPN_KEY_PASSPHRASE; do
        grep -qE "^$k=" "$ENV_FILE" || env_set "$k" ""
    done
    info "New: OpenVPN — every provider gluetun runs it for, your own .ovpn too (configure's VPN step asks WireGuard or OpenVPN where a provider has both)."
}

migrate_env_50_to_51() {
    # The VPN provider is a folder (services/gluetun/providers/, docs/design-vpn.md):
    # VPN_PROVIDER names it (gluetun's name, spaces as hyphens), VPN_TYPE the
    # tunnel. WIREGUARD_ADDRESSES carried NordVPN's address for every provider
    # (the old compose default, and .env.example's): gluetun knows NordVPN's and
    # ProtonVPN's itself, and a provider that gives one per key now asks for it —
    # emptied where it is that address and the provider is not your own config.
    local prov addr
    prov=$(env_get VPN_PROVIDER); prov=${prov,,}
    [[ "$prov" != *' '* ]] || { env_set VPN_PROVIDER "${prov// /-}"; prov=${prov// /-}; }
    grep -qE '^VPN_TYPE=' "$ENV_FILE" || env_set VPN_TYPE ""
    grep -qE '^WIREGUARD_PRESHARED_KEY=' "$ENV_FILE" || env_set WIREGUARD_PRESHARED_KEY ""
    addr=$(grep -E '^WIREGUARD_ADDRESSES=' "$ENV_FILE" | tail -n1 | cut -d= -f2- || true)
    if [[ "$addr" == 10.5.0.2/32 && "$prov" != custom ]]; then
        env_set WIREGUARD_ADDRESSES ""
        [[ "$prov" == nordvpn ]] \
            || info "migration: WIREGUARD_ADDRESSES was NordVPN's 10.5.0.2/32 — emptied for $prov (gluetun's own, or configure asks for yours)"
    fi
}

migrate_env_49_to_50() {
    # new: SCRIPT_UPDATES (default notify) — nothing to write; its default applies
    info "New: doctor and the update run say when mediastack itself has new commits (a git fetch, never a pull) — SCRIPT_UPDATES=off turns it off."
}

migrate_env_48_to_49() {
    # new: AUTHENTIK_CLEANUPARR_CLIENT_SECRET, generated with the portal's other
    # secrets before the next up (authentik_prepare), so nothing to write here
    [[ ",$(env_get COMPOSE_PROFILES)," == *,authentik,* ]] || return 0   # read directly: migrations run before anything renders
    info "New: Cleanuparr signs in through the portal — a button on its login page, its own login kept — from the next up and wire."
    info "  WatchState asks no login of the portal's people; Kavita's card lands you inside it."
}

migrate_env_47_to_48() {
    # people-sync covers every app with accounts of its own (lib/people.sh,
    # docs/design-access.md part 3): an app is followed once its wire reaches
    # the portal step. Navidrome's record shows it was followed already —
    # kept, so the upgrade does not pause it until the next wire.
    [[ ",$(env_get COMPOSE_PROFILES)," == *,authentik,* ]] || return 0   # read directly: migrations run before anything renders
    if [[ -s "$LOCAL_DIR/navidrome-people" ]] && [[ " $(state_get people-followed) " != *" navidrome "* ]]; then
        state_set people-followed "$(echo "$(state_get people-followed) navidrome" | xargs)"
    fi
    info "New: Navidrome's music apps stop for anyone the portal no longer lets open Navidrome (its tier, a grant taken away), not only for a deactivated account."
    info "  Jellyfin, Kavita and Audiobookshelf admin rights now follow the portal's admin group every 15 minutes, once ./mediastack.sh wire has run."
}

migrate_env_46_to_47() {
    # the arrs', Prowlarr's and Bazarr's /api no longer skips the gate
    # (docs/design-access.md, decision 9): a phone app with the API key alone
    # is refused until it also sends a device password
    [[ ",$(env_get COMPOSE_PROFILES)," == *,authentik,* ]] || return 0   # read directly: migrations run before anything renders
    info "New: behind the portal, the arrs', Prowlarr's and Bazarr's API is behind the gate too — their API key alone no longer opens them."
    info "  A phone app (nzb360…) needs a device password sent as a header as well, from the next up: README, \"A phone app for the arrs\"."
}

migrate_env_45_to_46() {
    # new: the <svc>_TIER family (access tier) — written only when a tier
    # moves from its default, so nothing to change here
    :
}

migrate_env_44_to_45() {
    # the portal's groups are renamed, in place (docs/design-access.md): the
    # blueprint does it at its next apply (the next up or wire), wire then
    # rewrites what names them (Jellyfin's sign-in filter, the panel's list)
    [[ ",$(env_get COMPOSE_PROFILES)," == *,authentik,* ]] || return 0   # read directly: migrations run before anything renders
    info "New: the portal's groups are renamed — media-users is now 'frontend', admins is now 'admin' (the same groups: members and access kept)."
    info "  The next ./mediastack.sh up and wire apply it. Anything you set up yourself that names a group (an app of your own on the portal's LDAP or OIDC) needs the new name."
}

migrate_env_43_to_44() {
    # app passwords at the LDAP bind become a switch, off by default
    # (docs/design-access.md): until now the bind took them, unasked
    grep -qE '^LDAP_APP_PASSWORDS=' "$ENV_FILE" && return 0
    env_set LDAP_APP_PASSWORDS ""
    [[ ",$(env_get COMPOSE_PROFILES)," == *,authentik,* ]] || return 0   # read directly: migrations run before anything renders
    info "New: Jellyfin no longer takes portal app passwords unless LDAP_APP_PASSWORDS=yes (one per device, up to a year) — docs/design-access.md"
}

migrate_env_42_to_43() {
    # the web panel's admin is one of the stack's own logins: the next up or
    # frontdoor-install records it, frontdoor-install writes it into the panel
    # (doctor says when the panel's admin is not the one in .env)
    local k
    for k in PANEL_ADMIN_USER PANEL_ADMIN_PASSWORD; do grep -qE "^$k=" "$ENV_FILE" || env_set "$k" ""; done
}

migrate_env_41_to_42() {
    # doctor on a timer: daily at 06:00, after the 03:30 manifest and the backup
    grep -qE '^DOCTOR_SCHEDULE=' "$ENV_FILE" && return 0
    env_set DOCTOR_SCHEDULE "*-*-* 06:00"
    info "New: doctor runs daily at 06:00 (DOCTOR_SCHEDULE) and tells ops when its problems change."
    info "  Install its timer: ./mediastack.sh apply-timer   —   change or empty it in .env"
}

migrate_env_40_to_41() {
    # gluetun's control server is closed by a key the stack sets, not by the
    # image's default (which an older gluetun left open): made before any
    # command renders gluetun, an update included
    gluetun_control_key
}

migrate_env_39_to_40() {
    # the certificate can be your own: where it comes from, and its files (empty: Let's Encrypt, as before)
    local k; for k in TLS_SOURCE TLS_CERT_FILE TLS_KEY_FILE; do grep -qE "^$k=" "$ENV_FILE" || env_set "$k" ""; done
}

migrate_env_38_to_39() {
    # the stack's own logins: one username, one way to make the passwords.
    # Logins already made keep their names and passwords (empty: admin, generated)
    grep -qE '^STACK_USER=' "$ENV_FILE" || env_set STACK_USER ""
    grep -qE '^STACK_LOGINS=' "$ENV_FILE" || env_set STACK_LOGINS ""
}

migrate_env_37_to_38() {
    # Jellyfin's server name is configure's question now (wire asked it while
    # it ran); empty is the default, Jellyfin
    grep -qE '^JELLYFIN_SERVER_NAME=' "$ENV_FILE" || env_set JELLYFIN_SERVER_NAME ""
}

migrate_env_36_to_37() {
    # VPN_DNS_ADDRESS fed gluetun's DNS_ADDRESS, which gluetun no longer reads;
    # the setting that replaced it upstream (a plaintext DNS server) can send
    # every query outside the tunnel. Gone: gluetun's DNS is now chosen by name
    # from its encrypted resolvers (VPN_DNS_RESOLVERS). A value you had set is
    # named, never carried over silently.
    local old; old=$(grep -E '^VPN_DNS_ADDRESS=' "$ENV_FILE" | tail -n1 | cut -d= -f2- || true)
    [[ -z "$old" ]] || warn "migration: VPN_DNS_ADDRESS=$old removed — gluetun ignored it. Its DNS is encrypted now: pick resolvers by name in VPN_DNS_RESOLVERS (docs/privacy.md)"
    env_del VPN_DNS_ADDRESS
    grep -qE '^VPN_DNS_RESOLVERS=' "$ENV_FILE" || env_set VPN_DNS_RESOLVERS cloudflare
}

migrate_env_35_to_36() {
    # TRAEFIK_DOMAIN was the stack's domain under the edge's name — the portal,
    # Wizarr's links, Jellyfin's LDAP host and new services all read it.
    # Renamed STACK_DOMAIN in place (its line, its value). A file of yours in
    # custom/ that reads ${TRAEFIK_DOMAIN} is rewritten too, each one named:
    # left alone, its routes would point at unset.invalid.
    local f
    sed -i 's/\bTRAEFIK_DOMAIN\b/STACK_DOMAIN/g' "$ENV_FILE"
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        sed -i 's/\bTRAEFIK_DOMAIN\b/STACK_DOMAIN/g' "$f"
        warn "migration: ${f#"$SCRIPT_DIR"/} read TRAEFIK_DOMAIN — rewritten to STACK_DOMAIN"
    done <<<"$(grep -rlw TRAEFIK_DOMAIN "$CUSTOM_DIR" 2>/dev/null || true)"
}

migrate_env_34_to_35() {
    # Transmission is a download client wire sets up: its login, generated by
    # wire and carried by its container's environment
    local k
    for k in TRANSMISSION_USER TRANSMISSION_PASSWORD; do grep -qE "^$k=" "$ENV_FILE" || env_set "$k" ""; done
}
