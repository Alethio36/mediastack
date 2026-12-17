# shellcheck shell=bash
# lib/upstream.sh — upstream mode: the stack reached through a proxy elsewhere
# (a VPS, a LAN proxy) over any private path — WireGuard, NetBird, Tailscale
# (docs/design-upstream.md). mediastack never configures the tunnel. It trusts
# the upstream's addresses on that path (Traefik's entrypoint, CrowdSec's
# bouncer, Jellyfin's known proxies), writes the upstream's own configuration
# (`upstream kit`: Traefik, nginx, or nginx with a media cache), and checks the
# path (doctor's ingress section).
#
# One way in at a time: the Cloudflare tunnel and an upstream are never on
# together — CrowdSec's bouncer reads one forwarded header, and each names the
# visitor in its own (CF-Connecting-IP, X-Forwarded-For).

UPSTREAM_KIT_VERSION=1       # in every kit's X-Mediastack-Kit header: doctor says when a kit is older than the stack's
UPSTREAM_KITS="traefik nginx nginx-cache"

upstream_on() { [[ -n "$(env_get UPSTREAM_PROXIES)" ]]; }
upstream_tls() { env_get UPSTREAM_TLS; }
upstream_addrs() { local a; for a in $(env_get UPSTREAM_PROXIES | tr ',' ' '); do echo "$a"; done; }   # one per line
upstream_yaml_list() { upstream_addrs | sed 's#.*#"&/32"#' | paste -sd, - | sed 's/,/, /g'; }   # "a/32", "b/32"

upstream_addr_ok() { # upstream_addr_ok ADDRESS -> rc 0 for one IPv4 address (a range is refused: Jellyfin's known proxies take addresses)
    [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    local o; for o in "${BASH_REMATCH[@]:1}"; do (( 10#$o <= 255 )) || return 1; done
}

upstream_problem() { # -> why upstream mode cannot run as set ("" when it can, or is off)
    upstream_on || return 0
    local a
    for a in $(upstream_addrs); do
        upstream_addr_ok "$a" || { echo "UPSTREAM_PROXIES: '$a' is not one IPv4 address — give the upstream's address on the private path (a range is refused: Jellyfin trusts addresses)"; return 0; }
    done
    svc_enabled traefik || { echo "UPSTREAM_PROXIES is set, but Traefik is off — upstream mode needs Traefik as home's edge"; return 0; }
    svc_enabled cloudflared && { echo "UPSTREAM_PROXIES is set and the Cloudflare tunnel is on — one way in at a time: ./mediastack.sh upstream off, or disable cloudflared"; return 0; }
    case "$(upstream_tls)" in terminate|passthrough) ;; *) echo "UPSTREAM_TLS='$(upstream_tls)' is neither terminate nor passthrough"; return 0 ;; esac
    return 0
}

upstream_require() { local why; why=$(upstream_problem); [[ -z "$why" ]] || die "$why"; }   # rendering Traefik's config: refused, never half-applied

# ---- the trust, home's side (called from Traefik's, CrowdSec's and Jellyfin's renders) ----
upstream_traefik_yaml() { # under the websecure entrypoint: who may say who the visitor is
    upstream_on || return 0
    upstream_require
    if [[ "$(upstream_tls)" == passthrough ]]; then
        printf '    proxyProtocol:\n      trustedIPs: [%s]\n' "$(upstream_yaml_list)"
    else
        printf '    forwardedHeaders:\n      trustedIPs: [%s]\n' "$(upstream_yaml_list)"
    fi
}

upstream_crowdsec_yaml() { # the bouncer's: terminate names the visitor in X-Forwarded-For; passthrough's is the connection itself (PROXY protocol)
    upstream_on && [[ "$(upstream_tls)" == terminate ]] || return 0
    cat <<YML
          # through the upstream the visitor's address is X-Forwarded-For —
          # believed from the upstream's own addresses alone (UPSTREAM_PROXIES)
          forwardedHeadersTrustedIps: [$(upstream_yaml_list)]
YML
}

upstream_jellyfin_proxies() { # the addresses Jellyfin must trust besides Traefik: the upstream's, when it terminates (it names the visitor before Traefik does)
    upstream_on && [[ "$(upstream_tls)" == terminate ]] && svc_enabled traefik || return 0
    upstream_addrs
}

# ---- the verb ----
UPSTREAM_USAGE="upstream [show | set [--address A[,B]] [--tls terminate|passthrough] [--url URL] | off | kit traefik|nginx|nginx-cache --home ADDRESS [--out DIR] [--cache-size SIZE] [--fresh SECONDS] [--host NAME]...]"
cmd_upstream() {
    load_env
    local sub="${1:-show}"; shift || true
    case "$sub" in
        show) upstream_show ;;
        set)  upstream_set "$@" ;;
        off)  upstream_apply_change "" "" "" ;;
        kit)  upstream_kit "$@" ;;
        *) die "usage: $UPSTREAM_USAGE" ;;
    esac
}

upstream_show() {
    if ! upstream_on; then
        info "upstream mode is off — the stack is reached directly$(svc_enabled cloudflared && echo ', or through the Cloudflare tunnel'). Turn it on: ./mediastack.sh upstream set"
        return 0
    fi
    local why; why=$(upstream_problem)
    echo "upstream:      $(upstream_addrs | paste -sd' ' -) (on the private path)"
    echo "TLS ends:      $(upstream_tls) $([[ "$(upstream_tls)" == passthrough ]] && echo '(the visitor by the PROXY protocol)' || echo '(the visitor in X-Forwarded-For)')"
    echo "public URL:    $(env_get UPSTREAM_URL || true)"
    echo "trusted by:    Traefik$(svc_enabled crowdsec && echo ', CrowdSec')$([[ -n "$(upstream_jellyfin_proxies)" ]] && svc_enabled jellyfin && echo ', Jellyfin')"
    [[ -z "$why" ]] || fail "$why"
}

upstream_set() {
    local addr="" tls="" url="" a
    while (( $# )); do case "$1" in
        --address) addr=${2:?--address needs a value}; shift 2 ;;
        --tls) tls=${2:?--tls needs a value}; shift 2 ;;
        --url) url=${2:?--url needs a value}; shift 2 ;;
        *) die "usage: $UPSTREAM_USAGE" ;;
    esac; done
    if [[ -z "$addr" ]]; then
        [[ -t 0 ]] || die "upstream set: give --address (and --tls) when not at a terminal"
        read -r -p "The upstream's address on the private path (its tunnel address, never its public IP; several: comma-separated): " addr
        read -r -p "Does the upstream end TLS (terminate: a cache is possible) or pass it through (passthrough)? [terminate]: " tls
        read -r -p "A public URL doctor can check the whole path with (optional, e.g. https://jellyfin.example.com): " url
    fi
    tls=${tls:-terminate}
    addr=${addr//[[:space:]]/}
    for a in ${addr//,/ }; do upstream_addr_ok "$a" || die "'$a' is not one IPv4 address"; done
    [[ "$tls" == terminate || "$tls" == passthrough ]] || die "--tls is terminate or passthrough, not '$tls'"
    [[ -z "$url" || "$url" == https://?* ]] || die "--url must be https://… (the public name the upstream serves)"
    svc_enabled traefik || die "upstream mode needs Traefik as home's edge — enable it first: ./mediastack.sh enable traefik"
    svc_enabled cloudflared && die "the Cloudflare tunnel is on — one way in at a time: disable cloudflared first"
    upstream_apply_change "$addr" "$tls" "$url"
}

upstream_apply_change() { # upstream_apply_change ADDRESSES TLS URL — written, then applied: Traefik's config, CrowdSec's, Jellyfin's proxies
    env_set UPSTREAM_PROXIES "$1"
    [[ -z "$2" ]] || env_set UPSTREAM_TLS "$2"
    env_set UPSTREAM_URL "$3"
    if [[ -n "$1" ]]; then ok "upstream mode on: $1 ($(upstream_tls))"; else ok "upstream mode off"; fi
    cmd_up
    if svc_enabled jellyfin; then cmd_wire jellyfin; fi
}

# ---- configure's question (Traefik's hook asks it after the domain): ask and record only, up applies ----
UPSTREAM_ANSWERS=(UPSTREAM_PROXIES UPSTREAM_TLS UPSTREAM_URL)
upstream_words() { # the answer in the summary's words
    if upstream_on; then echo "through a proxy elsewhere: $(env_get UPSTREAM_PROXIES) ($(upstream_tls))$( [[ -z "$(env_get UPSTREAM_URL)" ]] || echo ", checked at $(env_get UPSTREAM_URL)")"
    else echo "straight to this host (or not at all)"; fi
}
upstream_answers_problem() { # upstream_answers_problem ADDRESSES TLS URL -> why they cannot be recorded ("" when they can)
    local a
    for a in ${1//,/ }; do upstream_addr_ok "$a" || { echo "UPSTREAM_PROXIES: '$a' is not one IPv4 address (the proxy's tunnel address, never a range)"; return; }; done
    [[ -z "$2" || "$2" == terminate || "$2" == passthrough ]] || { echo "UPSTREAM_TLS is terminate or passthrough, not '$2'"; return; }
    [[ -z "$3" || "$3" == https://?* ]] || { echo "UPSTREAM_URL must be https://… (the public name the proxy serves)"; return; }
    if [[ -n "$1" ]] && svc_enabled cloudflared; then echo "UPSTREAM_PROXIES with the Cloudflare tunnel on — one way in at a time"; fi
}
upstream_questions() { # how the stack is reached from outside: straight to this host, or through a proxy elsewhere (upstream mode)
    local addr tls url why def a
    svc_enabled cloudflared && return 0   # the tunnel is the way in (one at a time): nothing to ask
    if answers_any "${UPSTREAM_ANSWERS[@]}"; then
        for a in "${UPSTREAM_ANSWERS[@]}"; do answer "$a" && env_set "$a" "${REPLY_VAL//[[:space:]]/}"; done
        why=$(upstream_answers_problem "$(env_get UPSTREAM_PROXIES)" "$(env_get UPSTREAM_TLS)" "$(env_get UPSTREAM_URL)")
        [[ -z "$why" ]] || { answer_refused "$why"; return 0; }
        q_answered "From outside" "$(upstream_words)"; return 0
    fi
    if q_quick; then q_took "From outside" "$(upstream_words)"; return 0; fi
    if answers_on && ! q_terminal; then return 0; fi   # optional: with no one to ask, it stays as it is
    answers_checking && return 0   # asked in pass 2
    def=1; upstream_on && def=2
    explain "From outside your network" \
"How people reach the stack away from home. Either way the apps answer at
https://<app>.<domain>; this decides who Traefik believes the visitor is." \
"  1) straight to this host   your router forwards 443 here, or people connect
                             with a VPN of their own (WireGuard, NetBird,
                             Tailscale) to this host — or not at all (recommended)
  2) through a proxy of yours elsewhere   a VPS with a public address, reaching
                             this host over WireGuard, NetBird or Tailscale —
                             for a home behind CGNAT. The proxy's own
                             configuration is made for you: ./mediastack.sh upstream kit"
    while true; do
        ask UPSTREAM "Choice" "$def"
        case "$REPLY_VAL" in
            1) env_set UPSTREAM_PROXIES ""; return 0 ;;
            2) break ;;
            *) fail "Pick 1 or 2." ;;
        esac
    done
    addr=$(env_get UPSTREAM_PROXIES); tls=$(env_get UPSTREAM_TLS); url=$(env_get UPSTREAM_URL)
    while true; do
        ask UP_ADDR "The proxy's address on the tunnel (never its public IP; several: comma-separated)" "$addr"; addr=${REPLY_VAL//[[:space:]]/}
        [[ -n "$addr" ]] || { fail "An address, or choose 1."; continue; }
        why=$(upstream_answers_problem "$addr" "" ""); [[ -z "$why" ]] && break; fail "$why"
    done
    while true; do
        ask UP_TLS "Does the proxy end TLS (terminate: a media cache is possible) or pass it through (passthrough)" "${tls:-terminate}"
        [[ "$REPLY_VAL" == terminate || "$REPLY_VAL" == passthrough ]] && { tls=$REPLY_VAL; break; }; fail "terminate or passthrough."
    done
    while true; do
        ask UP_URL "A public address doctor checks the whole path with (optional, e.g. https://jellyfin.<domain>)" "$url"
        why=$(upstream_answers_problem "" "" "$REPLY_VAL"); [[ -z "$why" ]] && { url=$REPLY_VAL; break; }; fail "$why"
    done
    env_set UPSTREAM_PROXIES "$addr"; env_set UPSTREAM_TLS "$tls"; env_set UPSTREAM_URL "$url"
    info "The proxy's configuration, once the stack is up: ./mediastack.sh upstream kit traefik|nginx|nginx-cache --home <this host's tunnel address>"
}

# ---- the kits: the upstream's own configuration, filled with this install's values ----
upstream_hosts() { # every public name home's edge serves (the portal's LDAP name is TCP and internal: left out)
    local v def h dom; dom=$(env_get STACK_DOMAIN)
    while read -r v def; do
        [[ "$v" == AUTHENTIK_LDAP_HOST ]] && continue
        h=$(env_get "$v"); echo "${h:-$def}.$dom"
    done < <(traefik_host_vars)
}

upstream_kit() {
    local kind="${1:-}" home="" out="" size="200g" fresh=3600 hosts extra=() jf tls
    [[ " $UPSTREAM_KITS " == *" $kind "* ]] || die "upstream kit: which — traefik, nginx or nginx-cache (usage: $UPSTREAM_USAGE)"
    shift
    while (( $# )); do case "$1" in
        --home) home=${2:?--home needs an address}; shift 2 ;;
        --out) out=${2:?--out needs a folder}; shift 2 ;;
        --cache-size) size=${2:?--cache-size needs a size}; shift 2 ;;
        --fresh) fresh=${2:?--fresh needs seconds}; shift 2 ;;
        --host) extra+=("${2:?--host needs a name}"); shift 2 ;;
        *) die "usage: $UPSTREAM_USAGE" ;;
    esac; done
    [[ -n "$home" ]] || die "upstream kit: --home ADDRESS — this host's address on the private path, where the upstream sends what it receives"
    upstream_addr_ok "$home" || die "--home '$home' is not one IPv4 address"
    [[ "$size" =~ ^[0-9]+[kmg]$ ]] || die "--cache-size '$size' is a size like 200g, 500m"
    [[ "$fresh" =~ ^[1-9][0-9]*$ ]] || die "--fresh is whole seconds"
    # here, not in upstream_hosts' $( ): a refusal there is lost to the subshell
    svc_enabled traefik || die "upstream kit: Traefik is off — the kit sends home's public names to home's Traefik: ./mediastack.sh enable traefik"
    [[ -n "$(env_get STACK_DOMAIN)" ]] || die "upstream kit: STACK_DOMAIN is empty — the kit names the stack's public names: ./mediastack.sh configure"
    tls=$(upstream_tls)
    if [[ "$kind" == nginx-cache && "$tls" == passthrough ]]; then die "nginx-cache needs UPSTREAM_TLS=terminate: a passthrough upstream sees only encrypted bytes, nothing it could cache"; fi
    hosts=$( { upstream_hosts; printf '%s\n' "${extra[@]}"; } | grep . | sort -u)
    jf=$(grep -m1 '^jellyfin\.' <<<"$hosts" || true)
    out=${out:-$LOCAL_DIR/upstream-kit/$kind}
    mkdir -p "$out" && repo_owned "$out"
    case "$kind" in
        traefik)     kit_traefik "$out" "$home" "$tls" "$hosts" ;;
        nginx)       kit_nginx "$out" "$home" "$tls" "$hosts" "" "$size" "$fresh" ;;
        nginx-cache) kit_nginx "$out" "$home" "$tls" "$hosts" "$jf" "$size" "$fresh" ;;
    esac
    kit_readme "$kind" "$tls" "$home" "$hosts" > "$out/README.md"
    repo_owned "$out" "$out"/* 2>/dev/null || true
    ok "upstream kit ($kind, $tls) written to $out — copy the folder to the upstream; its README says what to fill in"
}

kit_nginx() { # OUT HOME TLS HOSTS JELLYFIN-HOST(empty: no cache) SIZE FRESH
    local out=$1 home=$2 tls=$3 hosts=$4 jf=$5 size=$6 fresh=$7 names
    # Jellyfin's name in its own server block when cached: listed in both, nginx keeps the first (warning only) and nothing is cached
    names=$(grep -vxF -- "${jf:-//none//}" <<<"$hosts" | paste -sd' ' -)
    {
        echo "# mediastack upstream kit — nginx${jf:+ with the media cache} (generated by ./mediastack.sh upstream kit)"
        echo "services:"
        echo "  nginx:"
        echo "    image: nginx:stable-alpine"
        echo "    restart: unless-stopped"
        echo "    ports: [\"80:80\", \"443:443\"]"
        echo "    volumes:"
        echo "      - ./nginx.conf:/etc/nginx/nginx.conf:ro"
        [[ "$tls" == terminate ]] && echo "      - ./certs:/etc/nginx/certs:ro      # fullchain.pem and privkey.pem for every name below (README)"
        [[ -n "$jf" ]] && echo "      - ./kit-cache.conf:/etc/nginx/kit-cache.conf:ro"
        [[ -n "$jf" ]] && echo "      - ./cache:/var/cache/nginx/media    # the media cache: its own disk, encrypted (README)"
    } > "$out/compose.yml"
    {
        echo "# mediastack upstream kit $UPSTREAM_KIT_VERSION — nginx${jf:+ with the media cache}, $tls; home: $home:443"
        echo "worker_processes auto;"
        echo "events { worker_connections 4096; }"
        if [[ "$tls" == passthrough ]]; then
            echo "stream {"
            echo "    map \$ssl_preread_server_name \$home {"
            while read -r h; do echo "        $h $home:443;"; done <<<"$hosts"
            echo "        default 127.0.0.1:1;   # a name not of this install: refused"
            echo "    }"
            echo "    server { listen 443; ssl_preread on; proxy_pass \$home; proxy_protocol on; proxy_timeout 1h; }"
            echo "}"
            echo "http { server_tokens off; server { listen 80 default_server; return 301 https://\$host\$request_uri; } }"
        else
            kit_nginx_http "$home" "$names" "$jf" "$size" "$fresh"
        fi
    } > "$out/nginx.conf"
    if [[ "$tls" == terminate ]]; then mkdir -p "$out/certs" && repo_owned "$out/certs"; fi
    if [[ -n "$jf" ]]; then mkdir -p "$out/cache" && repo_owned "$out/cache"; kit_cache_conf "$home" "$fresh" > "$out/kit-cache.conf"; fi
}

kit_nginx_http() { # HOME NAMES JELLYFIN-HOST SIZE FRESH — the terminate side's http block
    local home=$1 names=$2 jf=$3 size=$4 fresh=$5
    # shellcheck disable=SC2016  # nginx variables, not shell
    cat <<EOF
http {
    server_tokens off;
    map \$http_upgrade \$conn_upgrade { default upgrade; '' close; }
    # what goes home, for every name: the visitor's address set, never appended to
    # (appending, nginx's usual way, would pass a visitor's own forged header on)
    proxy_http_version 1.1;
    proxy_set_header Host \$host;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$conn_upgrade;
    proxy_ssl_server_name on;
    proxy_ssl_name \$host;
    proxy_ssl_verify on;
    proxy_ssl_verify_depth 3;
    proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
    proxy_read_timeout 1h;
    proxy_send_timeout 1h;
    client_max_body_size 0;
    proxy_request_buffering off;
    add_header X-Mediastack-Kit "nginx $UPSTREAM_KIT_VERSION" always;
EOF
    if [[ -n "$jf" ]]; then
        cat <<EOF
    # ---- the media cache: Jellyfin's direct-play and download bytes only ----
    proxy_cache_path /var/cache/nginx/media levels=1:2 keys_zone=media:64m max_size=$size inactive=30d use_temp_path=off;
    proxy_cache_path /var/cache/nginx/auth levels=1 keys_zone=jfauth:4m max_size=16m inactive=5m use_temp_path=off;
    # the visitor's token, wherever its app put it: api_key or ApiKey in the query, X-Emby-Token, or the MediaBrowser header
    map \$http_authorization \$jf_tok_h { "~*Token=\"(?<t>[^\"]+)\"" \$t; default ""; }
    # the query read from \$request_uri: the check is a subrequest, which has no arguments of its own
    map \$request_uri \$jf_tok_1 { "~*[?&]api_?key=(?<t>[^&]+)" \$t; default ""; }
    map \$jf_tok_1 \$jf_tok_2 { "" \$http_x_emby_token; default \$jf_tok_1; }
    map \$jf_tok_2 \$jf_token { "" \$jf_tok_h; default \$jf_tok_2; }
    # a stream that is not the file itself (a transcode, a remux) is never cached
    map \$arg_static \$jf_nocache { "~*^true\$" 0; default 1; }
EOF
    fi
    cat <<EOF
    server { listen 80 default_server; return 301 https://\$host\$request_uri; }
    server {
        listen 443 ssl default_server;
        http2 on;
        server_name $names;
        ssl_certificate /etc/nginx/certs/fullchain.pem;
        ssl_certificate_key /etc/nginx/certs/privkey.pem;
        location / { proxy_buffering off; proxy_pass https://$home:443; }
EOF
    if [[ -n "$jf" ]]; then
        cat <<EOF
    }
    server {
        listen 443 ssl;
        http2 on;
        server_name $jf;
        ssl_certificate /etc/nginx/certs/fullchain.pem;
        ssl_certificate_key /etc/nginx/certs/privkey.pem;
        location / { proxy_buffering off; proxy_pass https://$home:443; }
        location ~* ^/videos/[0-9a-f-]+/stream(\\.[a-z0-9]+)?\$ {
            set \$jf_skip \$jf_nocache;
            include /etc/nginx/kit-cache.conf;
        }
        location ~* ^/items/[0-9a-f-]+/download\$ {
            set \$jf_skip 0;
            include /etc/nginx/kit-cache.conf;
        }
        # Jellyfin serves its media bytes to anyone with an item's ID (a known issue of its own):
        # through here a token is required, checked at home — the answer kept per token for a minute
        location = /_jf_auth {
            internal;
            if (\$jf_token = "") { return 401; }
            proxy_pass https://$home:443/System/Info;
            proxy_pass_request_body off;
            proxy_set_header Content-Length "";
            proxy_set_header Host \$host;
            proxy_set_header X-Forwarded-For \$remote_addr;
            proxy_set_header X-Forwarded-Proto https;
            proxy_set_header X-Emby-Token "";
            proxy_set_header Authorization 'MediaBrowser Client="mediastack-edge", Device="edge", DeviceId="mediastack-edge", Version="1", Token="\$jf_token"';
            proxy_cache jfauth;
            proxy_cache_key \$jf_token;
            proxy_cache_valid 200 60s;
            proxy_cache_valid 401 403 10s;
        }
EOF
    fi
    echo "    }"
    echo "}"
}

kit_cache_conf() { # HOME FRESH — the cached locations' rules (kit-cache.conf), the same for the stream and the download
    cat <<EOF
# mediastack upstream kit $UPSTREAM_KIT_VERSION — one cached location (included twice)
auth_request /_jf_auth;
slice 8m;
proxy_cache media;
# the item, its version and the slice — never the visitor's token
proxy_cache_key "\$uri|\$arg_mediasourceid|\$slice_range";
# a location that sets one proxy_set_header inherits none: all of them again
proxy_set_header Range \$slice_range;
proxy_set_header Host \$host;
proxy_set_header X-Forwarded-For \$remote_addr;
proxy_set_header X-Real-IP \$remote_addr;
proxy_set_header X-Forwarded-Proto https;
proxy_cache_valid 200 206 $2s;
# then each slice is asked about at home: Jellyfin answers If-Modified-Since with 304 while the file
# is the same (it sends no ETag) — a file an upgrade replaced is fetched again, never served old
proxy_cache_revalidate on;
proxy_cache_lock on;
proxy_cache_lock_timeout 120s;
proxy_cache_lock_age 120s;
proxy_cache_bypass \$jf_skip;
proxy_no_cache \$jf_skip;
proxy_ignore_headers Cache-Control Expires Set-Cookie;
proxy_buffering on;
add_header X-Cache-Status \$upstream_cache_status always;
add_header X-Mediastack-Kit "nginx-cache $UPSTREAM_KIT_VERSION" always;
proxy_pass https://$1:443;
EOF
}

kit_readme() { # KIND TLS HOME HOSTS
    local kind=$1 tls=$2 home=$3 hosts=$4
    cat <<EOF
# mediastack upstream kit — $kind ($tls)

Generated by \`./mediastack.sh upstream kit $kind\` for this install: every
public name its edge serves, sent home to **$home:443** over your private path
(WireGuard, NetBird, Tailscale — yours to set up; docs/design-upstream.md).
Regenerate it after adding an app with a web name; doctor at home says when the
kit is older than the stack.

## On the upstream

1. The private path first: the upstream reaches $home on port 443, and
   nothing else of your home network (an access policy in your tunnel tool).
2. At home, the stack trusts this upstream's address on that path:
   \`./mediastack.sh upstream set --address <its tunnel address> --tls $tls\`
EOF
    case "$kind" in
        traefik)
            if [[ "$tls" == terminate ]]; then
                echo "3. Put a Cloudflare DNS token (Zone: DNS edit) in \`.env\` (CF_DNS_API_TOKEN): the"
                echo "   certificates for the names below come by DNS-01, as home's do."
            else
                echo "3. Passthrough: no certificate here — home's own answers each visitor."
            fi ;;
        nginx|nginx-cache)
            if [[ "$tls" == terminate ]]; then
                echo "3. A certificate for every name below in \`certs/fullchain.pem\` and"
                echo "   \`certs/privkey.pem\` (a wildcard for the domain covers them; certbot's"
                echo "   DNS-01 plugin, renewed on its own)."
            else
                echo "3. Passthrough: no certificate here — home's own answers each visitor."
            fi ;;
    esac
    cat <<EOF
4. \`docker compose up -d\` in this folder.
5. Public DNS: every name below points at the upstream's public address. If
   that address can change, run a DNS updater there (the same provider token).
6. At home: \`./mediastack.sh upstream set … --url https://<one of the names>\`,
   then \`./mediastack.sh doctor\` checks the whole path.

## The names

$(sed 's/^/- /' <<<"$hosts")
EOF
    if [[ "$kind" == nginx-cache ]]; then
        cat <<'EOF'

## The media cache

Jellyfin's direct-play and download bytes are kept in `cache/`, in 8 MB
slices: viewers of the same file share one fetch from home. Transcodes and
remuxes are not cached — the cache helps apps that play the file as it is.
A token is required on those paths, checked at home (Jellyfin itself serves
them to anyone with an item's ID). Size: `--cache-size` when the kit was made.

**Encrypt the cache's disk.** Put `cache/` on a LUKS volume of its own size,
bound with Clevis to a Tang server at home, reachable only through the tunnel:
the upstream unlocks it at boot without anyone, and a copy of its disk unlocks
nowhere else. If home or the tunnel is down at boot it stays locked, and nginx
with it. No software protects against a provider with root on the running
machine.
EOF
    fi
}

# ---- doctor ----
_doctor_ingress() {
    hr "doctor: ingress (upstream mode)"
    if ! upstream_on; then info "upstream mode is off: ./mediastack.sh upstream set (a proxy elsewhere, for a home behind CGNAT)"; return 0; fi
    local why a url head code kit
    why=$(upstream_problem)
    if [[ -n "$why" ]]; then d_fail "$why" "the edge's trust would be wrong or half-applied" "./mediastack.sh upstream show"; return 0; fi
    # the trust as Traefik loaded it: the addresses, and only under the mode set
    for a in $(upstream_addrs); do
        if traefik_static_trusts "$a"; then ok "Traefik trusts the upstream $a ($(upstream_tls))"
        else d_fail "Traefik's configuration does not trust the upstream $a" "visitors through it would all look like the upstream: CrowdSec would ban it, and with it everyone" "./mediastack.sh up"; fi
    done
    url=$(env_get UPSTREAM_URL)
    if [[ -z "$url" ]]; then info "no UPSTREAM_URL — the whole path is not checked: ./mediastack.sh upstream set … --url https://<a public name>"; return 0; fi
    head=$(curl -sS -o /dev/null -D - --max-time 15 "$url" 2>/dev/null | tr -d '\r') || head=""   # curl-ok: a public URL, no secret
    code=$(sed -n '1s/^HTTP[^ ]* \([0-9]*\).*/\1/p' <<<"$head")
    if [[ -z "$code" ]]; then d_fail "$url does not answer" "the upstream, its tunnel home, or its DNS is down" "check the upstream, then the tunnel: ./mediastack.sh upstream show"; return 0; fi
    kit=$(sed -n 's/^[Xx]-[Mm]ediastack-[Kk]it: //p' <<<"$head" | sed -n 1p)
    # "through the upstream" only with the kit's header to show it: a name
    # still pointing home answers just the same (the matrix, 16 Dec 2026)
    if (( code >= 500 )); then warn "$url answers HTTP $code — the upstream reaches nothing behind it?"
    elif [[ -n "$kit" ]]; then ok "$url answers through the upstream (HTTP $code)"
    else ok "$url answers (HTTP $code)"; fi
    if [[ -z "$kit" ]]; then info "whether that was through the upstream is not shown: it sends no kit header — TLS passed through (nothing can be added), a proxy of your own, or a kit from before kits had it"
    elif [[ "${kit##* }" != "$UPSTREAM_KIT_VERSION" ]]; then warn "the upstream runs kit ${kit##* }, this version makes kit $UPSTREAM_KIT_VERSION: ./mediastack.sh upstream kit ${kit%% *} … and copy it over"
    else ok "the upstream runs this version's kit ($kit)"; fi
}
