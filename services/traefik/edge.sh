#!/usr/bin/env bash
# services/traefik/edge.sh — the Traefik HTTPS edge: traefik_ensure (auto-run
# by up; its questions are in questions.sh), traefik_gen (generated static + dynamic config, the gate's
# middleware), each service's routes (edge_routes_gen: a file from the apps'
# labels, Traefik reading no Docker API), and hostname and certificate re-setup (the
# traefik-setup verb). Nothing in lib/ writes Traefik's config or labels. Sourced by the entrypoint; relies on
# lib/common.sh and the entrypoint's service/render/inspect helpers at call
# time.

# ================================================================= traefik --
# Wave 3: the edge. All config is generated (desired state from .env); the
# only imperative act is issuing certs, which Traefik does itself.

traefik_ensure() { # traefik_ensure [--reconfigure]; runs on up/enable; idempotent
    svc_enabled traefik || return 0
    local miss
    if [[ "${1:-}" == --reconfigure ]]; then
        [[ -t 0 ]] || die "traefik-setup needs a terminal."
        hr "Traefik setup"; info "Enter keeps the value shown in [brackets]."
        # shellcheck disable=SC2034  # read by traefik_questions: every question asked
        local Q_MODE=full
        traefik_questions
    else
        # configure (or enable traefik) asks them: up never does
        miss=$(traefik_missing)
        [[ -z "$miss" ]] || die "$miss is not set — ./mediastack.sh configure asks it (or: ./mediastack.sh traefik-setup)"
    fi
    if certs_own; then own_cert_install; fi
    traefik_gen
}

traefik_missing() { # the first of Traefik's answers not recorded yet ("" when none is missing)
    local k keys=(STACK_DOMAIN ACME_EMAIL CF_DNS_API_TOKEN)
    if certs_own; then keys=(STACK_DOMAIN TLS_CERT_FILE TLS_KEY_FILE); fi
    for k in "${keys[@]}"; do [[ -n "$(env_get "$k")" ]] || { echo "$k"; return 0; }; done
}

ACME_RESOLVERS_DEFAULT="1.1.1.1:53,8.8.8.8:53"
acme_resolvers_yaml() { # ACME_DNS_RESOLVERS as traefik.yml's list: the DNS servers Traefik asks whether the certificate's TXT record is out yet
    local list r out=""
    list=$(env_get ACME_DNS_RESOLVERS); list=${list:-$ACME_RESOLVERS_DEFAULT}
    for r in ${list//,/ }; do
        [[ "$r" =~ ^[A-Za-z0-9.-]+:[0-9]{1,5}$ || "$r" =~ ^\[[0-9A-Fa-f:]+\]:[0-9]{1,5}$ ]] \
            || die "ACME_DNS_RESOLVERS: '$r' is not a DNS server as host:port (e.g. 1.1.1.1:53, [2606:4700:4700::1111]:53) — fix it in .env"
        out+="          - \"$r\""$'\n'
    done
    [[ -n "$out" ]] || die "ACME_DNS_RESOLVERS names no DNS server — remove it from .env for the default ($ACME_RESOLVERS_DEFAULT)"
    printf '%s' "${out%$'\n'}"
}

traefik_gen() {
    local croot domain acmeenv caline hash duser dpass prehash posthash
    croot=$(env_get CONFIG_ROOT); domain=$(env_get STACK_DOMAIN)
    acmeenv=$(env_get ACME_ENV)
    # docker creates missing bind sources as root-owned DIRECTORIES; if the
    # container ever started before setup, our file paths are junk dirs now
    local f
    for f in "$croot/traefik/traefik.yml" "$croot/traefik/dynamic.yml" "$croot/traefik/dynamic/00-mediastack.yml" "$croot/traefik/pages/default.conf"; do
        sudo test -d "$f" && { warn "removing docker-created junk directory at $f"; sudo rm -rf "$f"; }
    done
    sudo test -d /run-traefik-setup-first && sudo rm -rf /run-traefik-setup-first
    # the access log (CrowdSec reads it), the local plugins and their keys: mounted whether
    # CrowdSec is on or not, so they exist before Traefik starts (Docker would make them)
    sudo install -d -m 700 "$croot/traefik" "$croot/traefik/acme" "$croot/traefik/certs" "$croot/$EDGE_ACCESS_LOG" "$croot/$EDGE_PLUGINS" "$croot/$EDGE_SECRETS"
    if svc_enabled crowdsec; then crowdsec_settings_check; crowdsec_plugin_ensure; fi   # before the static config names it
    crowdsec_secrets_write   # its plugin's keys, or none (CrowdSec off)
    install -d -m 755 "$CUSTOM_DIR" "$PROXY_DIR"; repo_owned "$CUSTOM_DIR" "$PROXY_DIR"
    # env switch detection: staging certs must not survive into production
    # (and vice versa) — traefik would keep serving the cached ones forever
    local acme="$croot/traefik/acme/acme.json" stored=""
    if ! certs_own && sudo test -s "$acme"; then
        sudo grep -q "acme-staging" "$acme" && stored=staging || stored=production
        if [[ "$stored" != "$acmeenv" ]]; then
            warn "ACME_ENV is '$acmeenv' but stored certificates are '$stored' — resetting the certificate store so the switch takes effect (reissue happens automatically)."
            sudo mv "$acme" "$acme.old-$stored.$(date +%s)"
        fi
    fi
    # a fresh install has neither file yet: hash what exists (cat's miss is no
    # failure here — under pipefail it ended every first run; found by the snapshot test)
    prehash=$( { sudo cat "$croot/traefik/traefik.yml" 2>/dev/null || true; } | sha256sum)
    caline=""
    [[ "$acmeenv" == staging ]] && caline='      caServer: "https://acme-staging-v02.api.letsencrypt.org/directory"'
    # Let's Encrypt: the resolver, and the dashboard router asks it for the
    # wildcard; your own: Traefik's default certificate, from your files
    local resolver="" dashtls ownstore=""
    if certs_own; then
        dashtls='      tls: {}'
        ownstore='# your own certificate (TLS_SOURCE=own): every router is served it — none asks for one
tls:
  stores:
    default:
      defaultCertificate:
        certFile: /certs/fullchain.pem
        keyFile: /certs/privkey.pem'
    else
        local resl; resl=$(acme_resolvers_yaml) || exit 1   # its error is said; never a traefik.yml without the list
        resolver="certificatesResolvers:
  le:
    acme:
      email: $(env_get ACME_EMAIL)
      storage: /letsencrypt/acme.json
$caline
      dnsChallenge:
        provider: cloudflare
        resolvers:
$resl"
        dashtls="      tls:
        certResolver: le
        domains:
          - main: \"$domain\"
            sans: [\"*.$domain\"]"
    fi
    # the optional parts, each on lines of its own after its anchor (none: no blank line)
    local fwd csy csm
    fwd=$(edge_forwarded_yaml); csy=$(crowdsec_static_yaml); csm=$(crowdsec_middleware_yaml)
    fwd=${fwd:+$'\n'$fwd}; csy=${csy:+$'\n'$csy}; csm=${csm:+$'\n'$csm}
    local tmp; tmp=$(mktemp)
    cat > "$tmp" <<STATIC
# GENERATED by mediastack traefik-setup — DO NOT EDIT. Knobs live in .env.
global:
  checkNewVersion: false     # no phone-home: the stack owns updates
  sendAnonymousUsage: false
ping: {}
api:
  dashboard: true
entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
  websecure:
    address: ":443"$fwd
  # the counters the interruption gate reads (lib/interrupt.sh): Traefik's own
  # loopback, never published — read through docker exec, no app can ask
  metrics:
    address: "127.0.0.1:$ACTIVITY_PORT"   # addr-ok: Traefik's own loopback, read from inside its container
metrics:
  prometheus:
    entryPoint: metrics
    addRoutersLabels: true      # per router: an app's activity-<svc> route is its count
    addEntryPointsLabels: false
    addServicesLabels: false
providers:
  # the file provider alone: its routes are files the stack writes
  # (edge_routes_gen) — Traefik reads no Docker API, so a hijacked Traefik
  # reaches no container's environment
  file:
    directory: /dynamic
    watch: true
$resolver$csy
STATIC
    sudo install -m 600 "$tmp" "$croot/traefik/traefik.yml"
    # when its static config last changed: a Traefik started before then has
    # not loaded it (crowdsec_live: no route names a plugin it lacks)
    posthash=$(sudo cat "$croot/traefik/traefik.yml" | sha256sum)
    [[ "$prehash" == "$posthash" ]] || state_set "$TRAEFIK_STATIC_AT" "$(date +%s%N)"
    duser=$(env_get TRAEFIK_DASH_USER); dpass=$(env_get TRAEFIK_DASH_PASSWORD)
    # deterministic salt: identical inputs must yield an identical file, or
    # the change-detection restart fires on every regeneration
    hash=$(openssl passwd -apr1 -salt "$(printf '%s' "$duser:$dpass" | sha256sum | cut -c1-8)" "$dpass")
    cat > "$tmp" <<DYNAMIC
# GENERATED by mediastack traefik-setup — DO NOT EDIT.
# The dashboard router is also the single wildcard-cert requester: every
# other router says tls=true and reuses the cert issued here.
http:
  routers:
    dashboard:
      rule: "Host(\`$(env_get TRAEFIK_DASH_HOST).$domain\`)"
      entryPoints: [websecure]
      service: api@internal
      middlewares: [$(crowdsec_live && printf 'crowdsec, ')$(signin_is authentik && echo mediastack-gate || echo dash-auth)]
$dashtls
  middlewares:
    dash-auth:
      basicAuth:
        users:
          - "$duser:$hash"
$(traefik_gate_middleware)
$(traefik_service_middlewares)$csm
tcp:
  middlewares:
    # the LDAP route answers the stack network only — never the LAN
    mediastack-ldap-allow:
      ipAllowList:
        # LDAP's one client is Jellyfin: on the frontend, and on the backend
        # too while Dispatcharr is behind the VPN (lib/networks.tsv). The
        # frontend alone was missing after the zones: Jellyfin's sign-ins were
        # refused at the edge as a wrong password (found live 29 Nov 2026)
        sourceRange: ["$(env_get MEDIASTACK_FRONTEND_SUBNET)", "$(env_get MEDIASTACK_BACKEND_SUBNET)"]
DYNAMIC
    [[ -z "$ownstore" ]] || printf '%s\n' "$ownstore" >> "$tmp"
    sudo install -d -m 700 "$croot/traefik/dynamic"
    sudo rm -f "$croot/traefik/dynamic.yml"   # pre-dir layout leftover
    sudo install -m 600 "$tmp" "$croot/traefik/dynamic/00-mediastack.yml"; rm -f "$tmp"
    # user proxy hosts: copied in (applied on every up / traefik-setup)
    sudo rm -f "$croot/traefik/dynamic/"user-*.yml
    local uf n=0
    for uf in "$PROXY_DIR"/*.yml; do
        [[ -e "$uf" ]] || break
        sudo install -m 600 "$uf" "$croot/traefik/dynamic/user-$(basename "$uf")"; n=$((n+1))
    done
    (( n )) && info "$n user proxy file(s) from custom/proxy.d applied"
    edge_pages_gen      # the pages for a down app or an unknown name, and their middleware: before the routes that name it
    edge_guard_gen      # Jellyfin's stream guard and its middleware (services/traefik/guard.sh): before the route that names it
    edge_routes_apply   # the apps' routes (made by vpn_gen)
    ok "traefik config generated ($(traefik_cert_words), domain $domain)"
    # Restarted only for what it reads at start: its static config, and your
    # own certificate's files (it watches no certificate file — found 25 Nov
    # 2026, own_cert_install). The dynamic folder it watches and loads by
    # itself (proven live 25 Nov 2026: a route added, served, removed, no
    # restart) — a restart there dropped every stream for nothing
    # (set-credentials all made two).
    local why="" due started
    [[ "$prehash" == "$posthash" ]] || why="its static config changed"
    [[ -z "${TRAEFIK_CERT_CHANGED:-}" ]] || why="${why:+$why and }your certificate changed"
    TRAEFIK_CERT_CHANGED=""
    # a restart put off while someone was using an app (below): still owed
    # unless Traefik has started since, which loaded it
    due=$(state_get "$TRAEFIK_RESTART_DUE")
    if [[ -n "$due" ]]; then
        started=$(date -d "$(sudo docker inspect -f '{{.State.StartedAt}}' "$(svc_cname traefik)" 2>/dev/null || echo 1970-01-01)" +%s 2>/dev/null || echo 0)
        if (( started > ${due%% *} )); then state_del "$TRAEFIK_RESTART_DUE"
        elif [[ -z "$why" ]]; then why="${due#* } (put off before)"; fi
    fi
    if [[ -n "$why" ]] \
        && sudo docker ps --format '{{.Names}}' 2>/dev/null | grep -x "$(svc_cname traefik)" >/dev/null; then
        # its own definition changed too (an update since its start): compose
        # recreates it at the next up, and that start loads both — a restart
        # now would stop it twice (found live 29 Nov 2026, H1's up)
        if traefik_recreate_due; then
            info "$why — not restarted now: its own definition changed too, so up recreates it, and that start loads both"
            return 0
        fi
        # every app is reached through it: whoever is using one is asked about first (lib/interrupt.sh)
        if ! interrupt_gate "Traefik's restart ($why)" traefik; then
            state_set "$TRAEFIK_RESTART_DUE" "$(date +%s) $why"
            warn "traefik: $why — loaded at its next restart: ./mediastack.sh up once they have finished"
            return 0
        fi
        state_del "$TRAEFIK_RESTART_DUE"
        info "$why — restarting traefik to load it"
        # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
        INSPECT_JSON=""
        if sudo docker restart "$(svc_cname traefik)" >/dev/null; then
            ok "traefik restarted"
            # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
            INSPECT_JSON=""
            edge_routes_apply   # what waited for it to load (crowdsec_live)
        else
            wfail "traefik restart failed — restart it manually: sudo docker restart $(svc_cname traefik)"   # gate-ok: a command shown, not run
        fi
    fi
}

edge_forwarded_yaml() { # the tunnel on: Traefik believes the visitor's address it forwards — from its one fixed address alone
    # Never the edge's pool: Docker gives the network's gateway the first
    # address of an ip-range, and loopback and IPv6 visitors arrive from the
    # gateway through its proxy — a forged header from the host was believed
    # (the test box, 8 Dec 2026). Its own address is outside the pool (lib/networks.tsv)
    # or an upstream elsewhere (lib/upstream.sh) — never both: one way in at a time
    if svc_enabled cloudflared; then
        upstream_require
        printf '    forwardedHeaders:\n      trustedIPs: ["%s/32"]\n' "$(env_get CLOUDFLARED_EDGE_ADDRESS)"
        return 0
    fi
    upstream_traefik_yaml
}

traefik_static_trusts() { # traefik_static_trusts ADDRESS -> rc 0 when Traefik's static config trusts it (an upstream's, lib/upstream.sh)
    sudo grep -qF "\"$1/32\"" "$(env_get CONFIG_ROOT)/traefik/traefik.yml" 2>/dev/null
}

TRAEFIK_STATIC_AT=traefik-static-at       # local/state: when traefik.yml last changed (epoch, nanoseconds: a restart in the same second still counts as after)
TRAEFIK_RESTART_DUE=traefik-restart-due   # local/state: "EPOCH WHY" — a restart put off while someone was using an app

traefik_recreate_due() { # 0 when compose's next up recreates Traefik: its definition's hash is not the running container's
    local want have
    want=$(DC config --hash traefik 2>/dev/null | awk '$1 == "traefik" { print $2 }')
    have=$(sudo docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$(svc_cname traefik)" 2>/dev/null)
    [[ -n "$want" && -n "$have" && "$want" != "$have" ]]
}

traefik_service_middlewares() { # each catalogue service's own middleware past the gate (mediastack.auth.inject: its <svc>_login_middleware; check-registries holds the two together)
    # every one, enabled or not: routes are made for the whole catalogue (on
    # gluetun for a VPN'd one), and a route naming a missing middleware fails
    local s f
    for s in $(svc_managed); do
        f="${s//-/_}_login_middleware"
        if declare -F "$f" >/dev/null; then "$f"; fi
    done
    edge_generic_middlewares
    return 0
}

edge_generic_middlewares() { # the sign-in levels a service declares by label alone (a service of yours): mediastack.auth.login, mediastack.auth.header
    local s r h l u p
    while IFS=$'\t' read -r s h l; do
        [[ -n "$s" ]] || continue
        r=$(edge_router_name "$s")
        if [[ -n "$l" ]]; then
            read -r u p <<<"$l"
            # its stored login while it runs and the portal guards it, a no-op otherwise (transmission_login_middleware's form)
            if svc_enabled "$s" && gate_planned "$s"; then
                printf '    %s-login:\n      headers:\n        customRequestHeaders:\n          Authorization: "Basic %s"\n' \
                    "$r" "$(printf '%s:%s' "$(env_get "$u")" "$(env_get "$p")" | base64 -w0)"
            else
                printf '    %s-login:\n      headers:\n        customResponseHeaders:\n          X-Mediastack-Login: "own"\n' "$r"
            fi
        fi
        [[ -n "$h" ]] || continue
        # a client's own copy of the header, gone: the app trusts it as a sign-in
        printf '    %s-strip:\n      headers:\n        customRequestHeaders:\n          %s: ""\n' "$r" "$h"
        if signin_is authentik; then
            # the gate, copying the header from authentik's answer too (the app's provider adds it: authentik_app_header)
            printf '    %s-gate:\n      forwardAuth:\n        address: "http://authentik:9000/outpost.goauthentik.io/auth/traefik"\n        trustForwardHeader: true\n        authResponseHeaders:\n' "$r"
            printf '          - %s\n' X-authentik-username X-authentik-groups X-authentik-email X-authentik-name X-authentik-uid
            [[ "$h" == X-authentik-username ]] || printf '          - %s\n' "$h"
        else
            # no portal: nobody is signed in — the header stays empty, the app asks for its own login
            printf '    %s-gate:\n      headers:\n        customResponseHeaders:\n          X-Mediastack-Gate: "off"\n' "$r"
        fi
    done < <(render; jq -r '.services | to_entries[] | .value.labels as $l | select(($l["mediastack.auth.header"] // "") != "" or ($l["mediastack.auth.login"] // "") != "")
        | [.key, ($l["mediastack.auth.header"] // ""), ($l["mediastack.auth.login"] // "")] | join("\t")' <<<"$RENDERED_JSON" | sort)
}

traefik_gate_middleware() { # mediastack-gate: what a router with mediastack.auth=gate passes through
    # mediastack-strip: on every route that skips the gate — a client may never
    # set the headers the portal speaks with (an app that trusts them, like
    # Navidrome, would take any username it was sent)
    cat <<'STRIP'
    mediastack-strip:
      headers:
        customRequestHeaders:
          X-authentik-username: ""
          X-authentik-groups: ""
          X-authentik-email: ""
          X-authentik-name: ""
          X-authentik-uid: ""
STRIP
    if signin_is authentik; then
        # a tool with no login of its own (mediastack.auth.ownlogin: false) is
        # served only through the portal: the same gate while it runs
        cat <<'ONLY'
    mediastack-portal-only:
      chain:
        middlewares: [mediastack-gate]
ONLY
        # the portal's authorize page, per client address (services/authentik/compose.yml,
        # router authentik-authorize): past the burst, a 429 from Traefik — authentik
        # never sees it. Clients are seen directly: no forwarded-header trust here
        cat <<'LIMIT'
    mediastack-authorize-limit:
      rateLimit:
        average: 2
        period: 1s
        burst: 20
LIMIT
        # authentik's built-in outpost decides (services/authentik/authentik.sh attaches the gate to it)
        cat <<'GATE'
    mediastack-gate:
      forwardAuth:
        address: "http://authentik:9000/outpost.goauthentik.io/auth/traefik"
        trustForwardHeader: true
        authResponseHeaders:
          - X-authentik-username
          - X-authentik-groups
          - X-authentik-email
          - X-authentik-name
          - X-authentik-uid
GATE
    else
        # no portal (Wizarr mode): a tool with its own login stays reachable
        # (its login guards it); one with none is refused to everyone — it is
        # reached on this host only (its port binds 127.0.0.1)
        cat <<'GATE'
    mediastack-gate:
      headers:
        customResponseHeaders:
          X-Mediastack-Gate: "off"
    mediastack-portal-only:
      ipAllowList:
        sourceRange: ["127.0.0.1/32"]   # addr-ok: nobody — Traefik never sees a request from its own loopback
GATE
    fi
}

# hostname map is discovered from the fragments' own router labels
# (${X_HOST:-default}), so it self-maintains as services are added
traefik_host_vars() { # "<STEM>_HOST default" for each name traefik-setup --hosts offers: every enabled
    # service with a web name (mediastack.subdomain — shipped and yours: the routes read <STEM>_HOST,
    # else the label), the portal's LDAP name, the dashboard. From the labels, not a search of the
    # compose files for ${X_HOST:-y}: since the routes moved to files (7 Dec 2026) most apps have no
    # such line, and the search offered the portal's mail server as a web name (10 Dec 2026)
    local s sub
    render
    while IFS=$'\t' read -r s sub; do
        printf '%s_HOST %s\n' "$(uvar "$s")" "$sub"
    done < <(jq -r '.services | to_entries[] | select((.value.labels["mediastack.subdomain"] // "") != "")
        | "\(.key)\t\(.value.labels["mediastack.subdomain"])"' <<<"$RENDERED_JSON" | sort)
    signin_is authentik && echo "AUTHENTIK_LDAP_HOST ${ENV_DEFAULT[AUTHENTIK_LDAP_HOST]:?the schema has no default for AUTHENTIK_LDAP_HOST}"
    echo "TRAEFIK_DASH_HOST ${ENV_DEFAULT[TRAEFIK_DASH_HOST]:?the schema has no default for TRAEFIK_DASH_HOST}"
}

cmd_traefik_hosts() {
    [[ -t 0 ]] || die "traefik-setup --hosts needs a terminal."
    local domain; domain=$(env_get STACK_DOMAIN)
    [[ -n "$domain" ]] || die "Run './mediastack.sh traefik-setup' first — no domain configured yet."
    hr "Service hostnames"
    explain "Pick each service's address" \
"Enter keeps the name shown in [brackets]. Names must be a single DNS
label: letters, numbers, hyphens (not first or last). The wildcard
certificate covers any choice — renames are free."
    local var def cur val
    local -A chosen
    # map on fd 3: ask() must keep stdin for the person's answers
    while read -r var def <&3; do
        cur=$(env_get "$var"); cur=${cur:-$def}
        while :; do
            ask HV "  ${var%_HOST} -> https://?.$domain" "$cur"; val="$REPLY_VAL"
            [[ "$val" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] \
                || { warn "'$val' is not a valid DNS label — lowercase letters, numbers, hyphens only"; continue; }
            if [[ -n "${chosen[$val]:-}" ]]; then
                warn "'$val' is already taken by ${chosen[$val]} — pick another"
                continue
            fi
            break
        done
        chosen[$val]="${var%_HOST}"
        env_set "$var" "$val"
    done 3< <(traefik_host_vars)
    traefik_gen   # the dashboard hostname lives in the generated config
    info "Apply with: ./mediastack.sh up"
    info "(services whose name changed are recreated; renaming a VPN'd service recreates gluetun — a brief tunnel bounce)"
}

cmd_traefik_certs() { # where the certificate comes from: Let's Encrypt, your own files, or staging — applied end to end
    [[ -t 0 ]] || die "traefik-setup --certs needs a terminal."
    local acmef stored="(none issued yet)" rc=0
    acmef="$(env_get CONFIG_ROOT)/traefik/acme/acme.json"
    if sudo test -s "$acmef" 2>/dev/null; then
        sudo grep -q "acme-staging" "$acmef" && stored=staging || stored=production
    fi
    hr "Certificates"
    info "Now: $(traefik_cert_words) — Let's Encrypt's store holds: $stored"
    info "Switching is safe: a Let's Encrypt switch resets its store and reissues by itself."
    # shellcheck disable=SC2034  # read by the question: every answer offered
    local Q_MODE=full
    traefik_cert_question
    traefik_cert_specifics "$(env_get STACK_DOMAIN)" || rc=$?
    (( rc != 4 )) || die "that does not fit $(env_get STACK_DOMAIN) — nothing applied. To change the domain itself: ./mediastack.sh traefik-setup"
    if certs_own; then own_cert_install; fi
    traefik_gen
    # Jellyfin's LDAP checks the certificate only when it is trusted: follow the switch
    if signin_is authentik && svc_enabled jellyfin; then cmd_wire jellyfin; fi
}

cmd_traefik_setup() {
    svc_enabled traefik || die "traefik is not enabled. Enable it first: ./mediastack.sh enable traefik"
    if [[ "${1:-}" == --hosts ]]; then cmd_traefik_hosts; return; fi
    if [[ "${1:-}" == --certs ]]; then cmd_traefik_certs; return; fi
    traefik_ensure --reconfigure
    info "Apply with: ./mediastack.sh up   (restarts traefik only if its static config or your certificate changed)"
    info "Rename service addresses any time: ./mediastack.sh traefik-setup --hosts"
}

# ---- each service's routes, as Traefik's file provider reads them --------
# Traefik reads no Docker API (step 12a.2, 7 Dec 2026): a hijacked Traefik
# would have held every container's environment — most of the stack's
# secrets — through the read-only proxy it used. Its routes are a file
# instead, made from the same labels: the routes the stack makes for each
# app with a mediastack.subdomain (edge_route_labels), and the traefik.*
# labels a fragment or a drop-in of yours carries. vpn_gen writes it to
# local/ whenever membership is rendered (edge_routes_gen); up, enable,
# disable and traefik-setup copy it into Traefik's watched folder
# (edge_routes_apply) — Traefik loads it there by itself, no restart. A
# route no longer rides on a container's labels, so a renamed host or the
# portal's gate never recreates gluetun (its tunnel bounced for it). A
# stopped app keeps its route: Traefik answers 502 for it, not 404.
edge_routes_file() { echo "$LOCAL_DIR/edge-routes.yml"; }   # the generated routes, before up copies them
EDGE_GENERATED=(10-routes.yml 05-pages.yml 06-guard.yml)   # what the stack writes into Traefik's watched folder besides 00-mediastack.yml (an undone upgrade removes them)
edge_generated_files() { local f croot; croot=$(env_get CONFIG_ROOT); for f in "${EDGE_GENERATED[@]}"; do printf '%s ' "$croot/traefik/dynamic/$f"; done; }
EDGE_ROUTES_LIVE=traefik/dynamic/${EDGE_GENERATED[0]}   # under CONFIG_ROOT
edge_router_name() { echo "$1" | tr -cd 'a-z0-9'; }   # compose svc name -> traefik router name
edge_route_labels() {   # <rname> <sub> <cport> <stem> <auth> <bypass> <ownlogin> <inject> <header> <login> -> its routes as label pairs, KEY<TAB>VALUE, the host resolved as compose would (<STEM>_HOST, else <sub>)
    local r="$1" sub="$2" cp="$3" stem="$4" auth="${5:-}" bypass="${6:-}" ownlogin="${7:-}" inject="${8:-}" header="${9:-}" login="${10:-}" host dom
    host=$(env_get "${stem}_HOST"); host=${host:-$sub}
    dom=$(env_get STACK_DOMAIN); dom=${dom:-unset.invalid}
    printf '%s\t%s\n' "traefik.http.routers.${r}.rule" "Host(\`$host.$dom\`)" \
        "traefik.http.routers.${r}.entrypoints" websecure \
        "traefik.http.routers.${r}.tls" true \
        "traefik.http.routers.${r}.service" "$r" \
        "traefik.http.services.${r}.loadbalancer.server.port" "$cp"
    # mediastack.auth: gate -> the portal decides who gets through (services/traefik/edge.sh
    # defines mediastack-gate: authentik's check when it runs, a no-op otherwise)
    # mediastack.auth.ownlogin: false -> no login of its own: the portal, or nobody
    if [[ "$auth" == gate && "$ownlogin" == false ]]; then printf '%s\t%s\n' "traefik.http.routers.${r}.middlewares" "mediastack-portal-only@file"
    # mediastack.auth.inject: true -> past the gate, Traefik adds the tool's own
    # login (<rname>-login, its <svc>_login_middleware; docs/design-logins.md)
    # (mediastack.auth.login: the same, from two .env settings — edge_generic_middlewares)
    elif [[ "$auth" == gate && ( "$inject" == true || -n "$login" ) ]]; then printf '%s\t%s\n' "traefik.http.routers.${r}.middlewares" "mediastack-gate@file,${r}-login@file"
    # mediastack.auth.header: a client's own copy of the header goes first, then
    # the gate sets the portal's username in it (its own forwardAuth, which
    # copies that header from authentik's answer)
    elif [[ "$auth" == gate && -n "$header" ]]; then printf '%s\t%s\n' "traefik.http.routers.${r}.middlewares" "${r}-strip@file,${r}-gate@file"
    elif [[ "$auth" == gate ]]; then printf '%s\t%s\n' "traefik.http.routers.${r}.middlewares" "mediastack-gate@file"; fi
    # mediastack.auth.bypass: a path that skips the gate — only where each
    # client signs in as its own person (Navidrome's music apps) or nobody
    # needs to (its public shares). Never an API guarded by one key: everyone
    # who ever opened the app could read that key (docs/design-access.md,
    # decision 9). The longer rule wins in Traefik, so this router takes that path.
    if [[ "$auth" == gate && -n "$bypass" ]]; then
        local p paths=""
        for p in $bypass; do paths+="${paths:+ || }PathPrefix(\`$p\`)"; done
        printf '%s\t%s\n' "traefik.http.routers.${r}-api.rule" "Host(\`$host.$dom\`) && ($paths)" \
            "traefik.http.routers.${r}-api.entrypoints" websecure \
            "traefik.http.routers.${r}-api.tls" true \
            "traefik.http.routers.${r}-api.service" "$r" \
            "traefik.http.routers.${r}-api.middlewares" "mediastack-strip@file"   # a route past the gate never carries a username header a client made up
    fi
}

# Traefik's labels as its file provider reads them: what the stack's own
# routes use, and nothing else — a label it cannot translate stops the run,
# naming it (a route quietly missing is worse). Input: SVC<TAB>HOST<TAB>KEY<TAB>VALUE.
# A router without .service takes its container's one service, as the Docker
# provider did; a server is the app's address on the stack's networks.
EDGE_ROUTES_JQ='
def fail($m): error($m);
[ split("\n")[] | select(length > 0) | split("\t") | {s: .[0], h: .[1], k: .[2], v: (.[3:] | join("\t"))} ] as $L
| ($L | map(select(.k | test("^traefik\\.(http|tcp)\\.(routers|services)\\.[^.]+\\.|^traefik\\.http\\.middlewares\\.[^.]+\\.") | not))) as $odd
| if ($odd | length) > 0 then fail("\($odd[0].s): \($odd[0].k) — a Traefik label the stack cannot turn into its routes file (routers, services and middlewares only)") else . end
| reduce ($L[] | select(.k | test("^traefik\\.(http|tcp)\\.services\\."))) as $e ({};
    ($e.k | split(".")) as $p
    | if ($p | length) == 7 and $p[4] == "loadbalancer" and $p[5] == "server" and $p[6] == "port" then
        if .[$p[1]].services[$p[3]] != null then fail("\($e.s): the \($p[1]) service \($p[3]) is defined twice") else
        .[$p[1]].services[$p[3]] = {loadBalancer: {servers: [ if $p[1] == "http" then {url: "http://\($e.h):\($e.v)"} else {address: "\($e.h):\($e.v)"} end ]}}
        | .owner[$p[1]][$e.s] += [$p[3]] end
      else fail("\($e.s): \($e.k) — a service setting the stack does not translate (its port only)") end)
| reduce ($L[] | select(.k | test("^traefik\\.(http|tcp)\\.routers\\."))) as $e (.;
    ($e.k | split(".")) as $p
    | if ($p | length) != 5 then fail("\($e.s): \($e.k) — a router setting the stack does not translate") else . end
    | $p[1] as $proto | $p[3] as $r | $p[4] as $f
    | if (.by[$proto][$r] // $e.s) != $e.s then fail("the \($proto) router \($r) is defined by both \(.by[$proto][$r]) and \($e.s)") else . end
    | .by[$proto][$r] = $e.s
    | if   $f == "rule" then .[$proto].routers[$r].rule = $e.v
      elif $f == "entrypoints" then .[$proto].routers[$r].entryPoints = ($e.v | split(","))
      elif $f == "middlewares" then .[$proto].routers[$r].middlewares = ($e.v | split(",") | map(sub("@docker$"; "")))
      elif $f == "tls" then (if $e.v == "true" then .[$proto].routers[$r].tls = {} else . end)
      elif $f == "service" then .[$proto].routers[$r].service = $e.v
      elif $f == "priority" then .[$proto].routers[$r].priority = ($e.v | tonumber)
      else fail("\($e.s): \($e.k) — a router setting the stack does not translate") end)
| reduce ($L[] | select(.k | test("^traefik\\.http\\.middlewares\\."))) as $e (.;
    ($e.k | split(".")) as $p
    | ({redirectregex: "redirectRegex"}[$p[4]] // fail("\($e.s): \($e.k) — a middleware type the stack does not translate")) as $t
    | if ($p | length) != 6 then fail("\($e.s): \($e.k) — a middleware setting the stack does not translate") else . end
    | .http.middlewares[$p[3]][$t][$p[5]] = $e.v)
| reduce (["http","tcp"][] as $proto | (.[$proto].routers // {}) | keys[] | [$proto, .]) as $x (.;
    if .[$x[0]].routers[$x[1]].service != null then . else
      (.owner[$x[0]][.by[$x[0]][$x[1]]] // []) as $own
      | if ($own | length) == 1 then .[$x[0]].routers[$x[1]].service = $own[0]
        else fail("\(.by[$x[0]][$x[1]]): its \($x[0]) router \($x[1]) names no service, and its container defines \($own | length) — say which (traefik.\($x[0]).routers.\($x[1]).service)") end end)
# an app that falls back to another while it is down (mediastack.route.fallback,
# .health): Traefik asks it at that address, and its routers go through a
# failover to the other app service (a service in front of another app, to that app)
| reduce ($fb | to_entries[]) as $x (.;
    (.owner.http[$x.key] // []) as $own
    | (.owner.http[$x.value.to] // []) as $to
    | if ($own | length) != 1 then fail("\($x.key): mediastack.route.fallback needs its one http service (it has \($own | length))")
      elif ($to | length) != 1 then fail("\($x.key): its fallback, \($x.value.to), has no route — is it enabled?")
      elif ($x.value.health // "") == "" then fail("\($x.key): mediastack.route.fallback needs mediastack.route.health, the address Traefik asks whether it is up")
      else . end
    | "\($own[0])-or-\($to[0])" as $fo
    | .http.services[$own[0]].loadBalancer.healthCheck = {path: $x.value.health, interval: "10s", timeout: "3s"}
    | .http.services[$fo] = {failover: {service: $own[0], fallback: $to[0]}}
    | .http.routers |= with_entries(if .value.service == $own[0] then .value.service = $fo else . end))
# an app whose use the interruption gate counts (mediastack.activity, lib/interrupt.sh):
# each of its paths, on the route of its that takes it now — the one with a
# PathPrefix the path starts with, else its one bare Host route — goes on a
# router of its own (activity-<svc>; activity-<svc>-api past the gate) with the
# same entrypoints, TLS, middlewares and service, one priority above: Traefik counts it
| reduce ($act | to_entries[]) as $x (.;
    . as $root
    | [($root.http.routers // {}) | to_entries[] | select($root.by.http[.key] == $x.key)] as $mine
    | if ($mine | length) == 0 then fail("\($x.key): mediastack.activity, but it has no route") else . end
    | reduce ($x.value | split(" ")[] | select(length > 0)) as $p (.;
        ([ $mine[] | . as $m
           | [ $m.value.rule | scan("PathPrefix\\(`([^`]*)`\\)") | .[0] | select(. as $q | $p | startswith($q)) | length ] as $hit
           | select(($hit | length) > 0) | {k: $m.key, n: ($hit | max)} ] | sort_by(-.n) | .[0].k) as $pre
        | ($pre // ([ $mine[] | select(.value.rule | test("^Host\\(`[^`]*`\\)$")) | .key ]
                    | if length == 1 then .[0] else fail("\($x.key): its mediastack.activity path \($p) is on no route of its (one with a PathPrefix it starts with, or its one bare Host route)") end)) as $b
        | ("activity-\($x.key)" + (if ($b | endswith("-api")) then "-api" else "" end)) as $an
        | if (.actb[$an] // $b) != $b then fail("\($x.key): its mediastack.activity paths fall on two routes, \(.actb[$an]) and \($b)") else . end
        | .actb[$an] = $b | .actp[$an] += [$p]))
| reduce ((.actb // {}) | to_entries[]) as $a (.;
    .http.routers[$a.value] as $base
    | (($base.rule | capture("^(?<h>Host\\(`[^`]*`\\))") | .h) // fail("\($a.key): its route \($a.value) does not start with a Host rule")) as $h
    | .actp[$a.key] as $ps
    | .http.routers[$a.key] = ($base
        | .rule = "\($h) && (\([$ps[] | "PathPrefix(`\(.)`)"] | join(" || ")))"
        | .priority = (($base.priority // ($base.rule | length)) + 1)))
# every route a browser opens gets the edge pages for a down app (services/traefik/pages.sh);
# a path past the gate (-api: an app API, the music apps of Navidrome) keeps the answer of the app
| if .http.routers then .http.routers |= with_entries(if (.key | endswith("-api")) then . else .value.middlewares = (["mediastack-errors@file"] + (.value.middlewares // [])) end) else . end
| del(.owner, .by, .actb, .actp)
'

edge_routes_json() { # edge_routes_json BASE-JSON ENABLED(,a,b,) -> Traefik's routes for the enabled services (JSON — its file provider reads it as YAML); rc 1 with the reason
    local bj=$1 on=$2 s cname gname port sub auth bypass ownlogin inject defv header login host lines="" out fb act
    gname=$(jq -r '.services.gluetun.container_name // "gluetun"' <<<"$bj")   # addr-ok: a container name, resolved on the stack's networks
    # the apps whose routes the stack makes: a mediastack.subdomain and a VPN switch (vpn_gen's toggles)
    while IFS=$'\x1f' read -r s cname port sub auth bypass ownlogin inject defv header login; do
        [[ -n "$s" ]] || continue
        host=$cname; [[ "$(vpn_effective "$s" "$defv")" == true ]] && host=$gname
        lines+=$(edge_route_labels "$(edge_router_name "$s")" "$sub" "$port" "$(uvar "$s")" "$auth" "$bypass" "$ownlogin" "$inject" "$header" "$login" | sed "s/^/$s"$'\t'"$host"$'\t'"/")$'\n'
    done < <(jq -r --arg on "$on" '.services | to_entries[] | .value.labels as $l
        | select($l["mediastack.vpntoggle"] == "true" and ($l["mediastack.subdomain"] // "") != "")
        | select((.value.profiles // []) as $pr | ($pr | length) == 0 or any($pr[]; . as $p | $on | contains("," + $p + ",")))
        | [.key, (.value.container_name // .key), $l["mediastack.port"], $l["mediastack.subdomain"], ($l["mediastack.auth"] // ""),
           ($l["mediastack.auth.bypass"] // ""), ($l["mediastack.auth.ownlogin"] // ""), ($l["mediastack.auth.inject"] // ""), ($l["mediastack.vpn"] // "false"),
           ($l["mediastack.auth.header"] // ""), ($l["mediastack.auth.login"] // "")]
        | join("\u001f")' <<<"$bj")
    # every other enabled container that asks for routes: its own traefik.* labels (a fragment's, a drop-in of yours)
    lines+=$(jq -r --arg on "$on" --arg g "$gname" '.services | to_entries[] | .value.labels as $l
        | select(($l["traefik.enable"] // "") == "true" and $l["mediastack.vpntoggle"] != "true")
        | select((.value.profiles // []) as $pr | ($pr | length) == 0 or any($pr[]; . as $p | $on | contains("," + $p + ",")))
        | (if (.value.network_mode // "") == "service:gluetun" then $g else (.value.container_name // .key) end) as $h
        | .key as $s | $l | to_entries[] | select(.key | startswith("traefik.")) | select(.key != "traefik.enable" and (.key | startswith("traefik.docker.") | not))
        | [$s, $h, .key, (.value | gsub("\\$\\$"; "$"))] | join("\t")' <<<"$bj")   # compose renders a literal $ as $$ (its own escape); the container got $
    fb=$(jq -c --arg on "$on" '[.services | to_entries[] | .value.labels as $l | select(($l["mediastack.route.fallback"] // "") != "")
        | select((.value.profiles // []) as $pr | ($pr | length) == 0 or any($pr[]; . as $p | $on | contains("," + $p + ",")))
        | {key: .key, value: {to: $l["mediastack.route.fallback"], health: ($l["mediastack.route.health"] // "")}}] | from_entries' <<<"$bj")
    act=$(jq -c --arg on "$on" '[.services | to_entries[] | .value.labels as $l | select(($l["mediastack.activity"] // "") != "")
        | select((.value.profiles // []) as $pr | ($pr | length) == 0 or any($pr[]; . as $p | $on | contains("," + $p + ",")))
        | {key: .key, value: $l["mediastack.activity"]}] | from_entries' <<<"$bj")
    out=$(jq -S -R -s --argjson fb "$fb" --argjson act "$act" "$EDGE_ROUTES_JQ" <<<"$lines" 2>&1) || { echo "${out#jq: error (at <stdin>:*): }"; return 1; }
    printf '%s\n' "$out"
}

edge_routes_gen() { # edge_routes_gen BASE-JSON ENABLED — local/edge-routes.yml, rewritten only when it changed (vpn_gen)
    local routes tmp f
    routes=$(edge_routes_json "$1" "$2") || die "Traefik's routes: $routes"
    tmp=$(mktemp)
    { echo "# GENERATED by mediastack (edge_routes_gen) — DO NOT EDIT. Traefik's routes, from the apps' labels;"
      echo "# up copies it into Traefik's watched folder. JSON, which Traefik reads as YAML."
      printf '%s\n' "$routes"; } > "$tmp"
    f=$(edge_routes_file)
    if cmp -s "$tmp" "$f" 2>/dev/null; then rm -f "$tmp"; return 0; fi
    install -d -m 755 "$LOCAL_DIR"; repo_owned "$LOCAL_DIR"
    chmod 644 "$tmp"; mv -f "$tmp" "$f"; repo_owned "$f"   # no secrets: names, addresses, rules
}

# CrowdSec on and loaded (services/crowdsec: crowdsec_live): its decisions first,
# on every route — an app API past the gate too: an address it stopped is
# stopped everywhere. Added as the routes go to Traefik, never in the file
# made from the labels: a route naming a plugin Traefik has not loaded yet (a
# restart put off) would be a route down
edge_routes_crowdsec() { # stdin: the routes file -> the same, crowdsec@file first on every http router
    local text; text=$(cat)
    grep '^#' <<<"$text" || true   # soft read: its header lines
    grep -v '^#' <<<"$text" | jq -S 'if .http.routers then .http.routers |= map_values(.middlewares = (["crowdsec@file"] + (.middlewares // []))) else . end'
}

edge_routes_apply() { # Traefik's watched folder gets local/edge-routes.yml when it differs (Traefik loads it by itself); Traefik off: none there
    local croot live f; croot=$(env_get CONFIG_ROOT); live="$croot/$EDGE_ROUTES_LIVE"; f=$(edge_routes_file)
    if ! svc_enabled traefik || [[ ! -f "$f" ]]; then
        sudo rm -f "$live"; return 0
    fi
    local tmp; tmp=$(mktemp)
    if crowdsec_live; then edge_routes_crowdsec < "$f" > "$tmp"; else cat "$f" > "$tmp"; fi
    if sudo cmp -s "$tmp" "$live" 2>/dev/null; then rm -f "$tmp"; return 0; fi
    sudo install -d -m 700 "$croot/traefik" "$croot/traefik/dynamic"
    sudo install -m 600 "$tmp" "$live"; rm -f "$tmp"
    ok "traefik: its routes updated ($(jq -r '[.http.routers // {}, .tcp.routers // {} | keys[]] | length' <<<"$(grep -v '^#' "$f")") routers; it loads them by itself)"
}
