#!/usr/bin/env bash
# services/crowdsec/crowdsec.sh — CrowdSec at the edge (step 12a.7): its terms
# and questions, the files it reads (written into its config: what it reads,
# what it decides, its ops message, your allowlist), Traefik's part (the
# access log, the plugin, the middleware on every route — services/traefik/edge.sh
# calls these), Traefik's key registered, the log trimmed, its doctor and verb.
# Sourced by the entrypoint; relies on lib/common.sh, lib/questionnaire.sh,
# services/apprise/hub.sh and services/traefik/edge.sh at call time.

# The bouncer plugin, shipped locally: fetched once per version from its
# repository and checked against the commit pinned here — never from
# plugins.traefik.io at each Traefik start (proven loading this way on
# Traefik 3.8.1, the test box 8 Dec 2026)
CROWDSEC_PLUGIN_REPO=https://github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin
CROWDSEC_PLUGIN_MODULE=github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin
CROWDSEC_PLUGIN_VERSION=v1.8.3
CROWDSEC_PLUGIN_COMMIT=10c5bc8b9e3592451af35ac17d716b29d447d91c
CROWDSEC_PLUGIN_IN=/plugins-local/src/$CROWDSEC_PLUGIN_MODULE   # inside Traefik (its working folder is /)

EDGE_ACCESS_LOG=traefik/access-log        # under CONFIG_ROOT: Traefik's refused requests (never in a restore point: lib/backup.sh)
EDGE_PLUGINS=traefik/plugins-local        # under CONFIG_ROOT: Traefik's local plugins (fetched again, never backed up)
EDGE_SECRETS=traefik/secrets              # under CONFIG_ROOT: the plugin's keys, files of their own (never in its config)
CROWDSEC_SECRETS_IN=/secrets              # the same, inside Traefik
CROWDSEC_LOG_KEEP=6                       # rotated files kept beside today's: a week
CROWDSEC_LOGROTATE=/etc/logrotate.d/mediastack-edge-log
CROWDSEC_DURATION=4h                      # how long an address stays stopped
CROWDSEC_PULL_MAX=300                     # seconds since Traefik last fetched its decisions before doctor fails it (it fetches every 60)
CROWDSEC_TERMS=crowdsec-terms             # local/state: its terms read and accepted (a one-shot answer)
CROWDSEC_KEY_STATE=crowdsec-bouncer       # local/state: the key registered for Traefik (its hash, first 16)
# password guessing: a captcha with a key, a ban without (exploit probes: always a ban)
CROWDSEC_GUESSING='"crowdsecurity/http-generic-bf", "LePresidente/http-generic-401-bf", "LePresidente/http-generic-403-bf"'
# your own network and the stack's: never judged, never reported (CrowdSec's
# own whitelist parser holds the same ranges for what it reads)
CROWDSEC_LOCAL_RANGES=(127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 ::1/128 fc00::/7)
CROWDSEC_ANSWERS=(CROWDSEC_LOCAL_ONLY CROWDSEC_CAPTCHA CROWDSEC_CAPTCHA_SITE_KEY CROWDSEC_CAPTCHA_SECRET)

crowdsec_dir() { echo "$(env_get CONFIG_ROOT)/crowdsec"; }

crowdsec_live() { # 0 when its middleware may go on the routes: it is on, and the Traefik serving them has loaded its plugin
    # one started since its static config last changed (TRAEFIK_STATIC_AT); a
    # restart put off (someone was watching) keeps it off the routes, never a
    # route naming a plugin Traefik lacks — that route would be down
    svc_enabled crowdsec || return 1
    local cn started at
    sudo grep -qF "moduleName: $CROWDSEC_PLUGIN_MODULE" "$(env_get CONFIG_ROOT)/traefik/traefik.yml" 2>/dev/null || return 1
    cn=$(svc_cname traefik)
    [[ "$(c_state "$cn")" == running ]] || return 0   # it loads the plugin when it starts
    started=$(date -d "$(c_get "$cn" '.State.StartedAt')" +%s%N 2>/dev/null || echo 0)
    at=$(state_get "$TRAEFIK_STATIC_AT")
    (( started > ${at:-0} ))
}
crowdsec_running() { [[ "$(c_state "$(svc_cname crowdsec)")" == running ]]; }

# ---------------------------------------------------------- questions --
crowdsec_questions() { # the questionnaire: its terms, read once and accepted; sharing; the captcha
    svc_enabled crowdsec || return 0
    [[ -n "$(env_get CROWDSEC_BOUNCER_KEY)" ]] || env_set CROWDSEC_BOUNCER_KEY "$(gen_secret 44)"
    if answers_any "${CROWDSEC_ANSWERS[@]}"; then crowdsec_from_answers; return 0; fi
    local accepted; accepted=$(state_get "$CROWDSEC_TERMS")
    if [[ -n "$accepted" ]] && q_quick; then q_took "CrowdSec" "$(crowdsec_words)"; return 0; fi
    if answers_checking; then
        [[ -n "$accepted" ]] || q_unasked "CrowdSec's terms" "CROWDSEC_LOCAL_ONLY"
        return 0
    fi
    if answers_on && ! q_terminal; then
        [[ -n "$accepted" ]] || answer_refused "CrowdSec is selected, but nobody accepted its terms — set CROWDSEC_LOCAL_ONLY (false: shares and gets the community list; true: nothing shared) after reading services/crowdsec/README.md"
        return 0
    fi
    if [[ -z "$accepted" ]]; then
        crowdsec_terms_explain
        if ! confirm "Turn CrowdSec on, on these terms?"; then crowdsec_off; return 0; fi
        state_set "$CROWDSEC_TERMS" "$(date '+%F %H:%M %Z')"
    fi
    # sharing is asked in every mode: it is what the terms are about
    if confirm_yes "Share with CrowdSec's community, and get its blocklist?"; then env_set CROWDSEC_LOCAL_ONLY false
    else env_set CROWDSEC_LOCAL_ONLY true; fi
    if q_quick; then
        q_took "CrowdSec's captcha" "$(env_get CROWDSEC_CAPTCHA)"
        [[ "$(env_get CROWDSEC_CAPTCHA)" != off ]] || info "A captcha instead of a ban for password guessing (a family member who mistypes gets through): ./mediastack.sh configure (full) asks for its keys"
        return 0
    fi
    crowdsec_captcha_ask
}

crowdsec_terms_explain() {
    explain "CrowdSec (optional): stop an address at the edge" \
"What it does: it reads the requests Traefik refuses. An address that probes
for weak spots, or guesses passwords, is stopped at Traefik for $CROWDSEC_DURATION — at
every app, not only the one it tried. Password guessing gets a captcha
instead when you give a captcha key (a family member who mistypes gets
through); without one, a ban. What it stops is told to ops." \
"What it shares (unless you choose local only): for each address it stops,
the scenario's name, the time, a random id for this install, the address
and its country; when it signs in, which scenarios run here (so which apps).
Never your logs, usernames or paths. In return, the community's blocklist:
addresses others caught, stopped here before they try. Local only: nothing
shared, no list." \
"What is kept here: Traefik writes each REFUSED request (address, time, name,
path, status, browser) to a file, kept 7 days, never in a restore point. A
request that worked is never written: its address carries tokens." \
"Locking out: addresses on your own network are never judged. A family member
away from home who trips it is stopped — ./mediastack.sh crowdsec unban <address>,
or allow theirs for good (CROWDSEC_ALLOW in .env). The community's list can
hold a shared mobile address too." \
"What it is worth: only what reaches the stack from the Internet is judged.
Through Cloudflare's tunnel Traefik takes the visitor's address from the
tunnel alone; reached only on your own network, it does little." \
"If CrowdSec is down, Traefik lets everyone through (the bans it knew stay),
and doctor says so. More: services/crowdsec/README.md, docs/privacy.md."
}

crowdsec_captcha_ask() { # full mode: who serves the captcha, and its two keys; off is a ban
    local p cur; cur=$(env_get CROWDSEC_CAPTCHA)
    while true; do
        ask CSC "Captcha for password guessing (off/hcaptcha/turnstile)" "$cur"
        env_type_ok "enum:off|hcaptcha|turnstile" "$REPLY_VAL" && { p=$REPLY_VAL; break; }
        fail "'$REPLY_VAL' is not one of: off, hcaptcha, turnstile."
    done
    if [[ "$p" == off ]]; then env_set CROWDSEC_CAPTCHA off; return 0; fi
    info "Make a site in $( [[ "$p" == hcaptcha ]] && echo "hCaptcha's dashboard (dashboard.hcaptcha.com)" || echo "Cloudflare's dashboard (Turnstile)" ), with your domain, then paste its two keys."
    ask_valid text CSK "Site key" "$(env_get CROWDSEC_CAPTCHA_SITE_KEY)" "a site key"
    env_set CROWDSEC_CAPTCHA_SITE_KEY "$REPLY_VAL"
    ask_secret_token "Secret key (input hidden)" "$(env_get CROWDSEC_CAPTCHA_SECRET)"
    env_set CROWDSEC_CAPTCHA_SECRET "$REPLY_VAL"
    env_set CROWDSEC_CAPTCHA "$p"
}

crowdsec_from_answers() { # the answers file: its sharing is its acceptance of the terms; a captcha needs both its keys
    local k v
    if answer CROWDSEC_LOCAL_ONLY; then
        v=$(answer_yesno bool "$REPLY_VAL") \
            || { answer_refused "CROWDSEC_LOCAL_ONLY is '$REPLY_VAL' — true or false"; return 0; }
        env_set CROWDSEC_LOCAL_ONLY "$v"; q_answered "CrowdSec local only" "$v"
        answers_checking || state_set "$CROWDSEC_TERMS" "$(date '+%F %H:%M %Z') (answers file)"
    elif [[ -z "$(state_get "$CROWDSEC_TERMS")" ]]; then
        answer_refused "CrowdSec is selected, but nobody accepted its terms — set CROWDSEC_LOCAL_ONLY (false: shares and gets the community list; true: nothing shared) after reading services/crowdsec/README.md"
        return 0
    fi
    for k in CROWDSEC_CAPTCHA CROWDSEC_CAPTCHA_SITE_KEY CROWDSEC_CAPTCHA_SECRET; do
        answer "$k" && [[ -n "$REPLY_VAL" ]] && env_set "$k" "$REPLY_VAL"
    done
    v=$(env_get CROWDSEC_CAPTCHA)
    env_type_ok "enum:off|hcaptcha|turnstile" "$v" || { answer_refused "CROWDSEC_CAPTCHA is '$v' — off, hcaptcha or turnstile"; return 0; }
    if [[ "$v" != off && ( -z "$(env_get CROWDSEC_CAPTCHA_SITE_KEY)" || -z "$(env_get CROWDSEC_CAPTCHA_SECRET)" ) ]]; then
        answer_refused "CROWDSEC_CAPTCHA is $v, but its keys are missing — set CROWDSEC_CAPTCHA_SITE_KEY and CROWDSEC_CAPTCHA_SECRET (or CROWDSEC_CAPTCHA=off: a ban)"
    fi
    return 0
}

crowdsec_off() { # its terms not accepted: it leaves the selection
    env_set COMPOSE_PROFILES "$(env_get COMPOSE_PROFILES | tr ',' '\n' | grep -vx crowdsec | paste -sd, -)"
    info "CrowdSec stays off. Turn it on later: ./mediastack.sh enable crowdsec (its terms are shown again)"
}

crowdsec_words() { # its answers, said in a few words
    local s c
    [[ "$(env_get CROWDSEC_LOCAL_ONLY)" == true ]] && s="local only" || s="sharing, with the community list"
    c=$(env_get CROWDSEC_CAPTCHA); [[ "$c" == off ]] && c="a ban for guessing" || c="a $c captcha for guessing"
    echo "$s; $c"
}

crowdsec_summary() { svc_enabled crowdsec || return 0; printf 'CrowdSec\t%s\n' "$(crowdsec_words)"; }

# ------------------------------------------------------ Traefik's part --
crowdsec_ip_ok() { # crowdsec_ip_ok ADDR[/BITS] -> 0 when it is an IPv4 or IPv6 address (a range with its bits): Traefik's plugin refuses its config — every route down — on one that is not
    local a=${1%/*} b="" g n=0 x
    [[ "$1" == */* ]] && b=${1#*/}
    if [[ "$a" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
        for x in "${BASH_REMATCH[@]:1}"; do (( 10#$x <= 255 )) || return 1; done
        [[ -z "$b" ]] || { [[ "$b" =~ ^[0-9]{1,2}$ ]] && (( 10#$b <= 32 )); }; return
    fi
    [[ "$a" =~ ^[0-9A-Fa-f:]+$ && "$a" == *:* ]] || return 1
    [[ "$(grep -o '::' <<<"$a" | wc -l)" -le 1 && "$a" != *:::* ]] || return 1
    for g in ${a//:/ }; do (( ${#g} <= 4 )) || return 1; n=$((n + 1)); done
    { [[ "$a" == *::* ]] && (( n <= 7 )); } || (( n == 8 )) || return 1
    [[ -z "$b" ]] || { [[ "$b" =~ ^[0-9]{1,3}$ ]] && (( 10#$b <= 128 )); }
}

crowdsec_allow_list() { # CROWDSEC_ALLOW, checked -> one address or range per line (a bare address as /32 or /128); dies on a word that is neither
    # its die ends only the $( ) it runs in: its callers' callers check first (crowdsec_settings_check)
    local a
    for a in $(env_get CROWDSEC_ALLOW | tr ',' ' '); do
        crowdsec_ip_ok "$a" || die "CROWDSEC_ALLOW: '$a' is no address or range (e.g. 203.0.113.7, 198.51.100.0/24, 2001:db8::/48) — fix it in .env"
        if [[ "$a" == */* ]]; then echo "$a"; elif [[ "$a" == *:* ]]; then echo "$a/128"; else echo "$a/32"; fi
    done
}

crowdsec_settings_check() { # its settings, where a die ends the run: before anything is written from them
    crowdsec_allow_list >/dev/null
    local c; c=$(env_get CROWDSEC_CAPTCHA)
    env_type_ok "enum:off|hcaptcha|turnstile" "$c" || die "CROWDSEC_CAPTCHA is '$c' — off, hcaptcha or turnstile: fix it in .env"
    [[ "$c" == off || ( -n "$(env_get CROWDSEC_CAPTCHA_SITE_KEY)" && -n "$(env_get CROWDSEC_CAPTCHA_SECRET)" ) ]] \
        || die "CROWDSEC_CAPTCHA is $c, but its keys are missing — set CROWDSEC_CAPTCHA_SITE_KEY and CROWDSEC_CAPTCHA_SECRET (./mediastack.sh configure asks them), or CROWDSEC_CAPTCHA=off (a ban)"
}

crowdsec_static_yaml() { # traefik.yml's part while CrowdSec is on: the refused requests to a file, the plugin from its local folder
    svc_enabled crowdsec || return 0
    cat <<YML
# CrowdSec (services/crowdsec): the REFUSED requests (4xx) to a file it reads.
# Only those: a request that worked can carry a token in its address
# (Navidrome's t and s, Jellyfin's api_key) — never written down. Kept $((CROWDSEC_LOG_KEEP + 1)) days
# (logrotate), never in a restore point.
accessLog:
  filePath: /access-log/access.log
  format: json
  filters:
    statusCodes: ["400-499"]
  fields:
    headers:
      defaultMode: drop
      names:
        User-Agent: keep
experimental:
  localPlugins:
    # $CROWDSEC_PLUGIN_VERSION, commit $CROWDSEC_PLUGIN_COMMIT: a new one restarts Traefik to load it
    crowdsec:
      moduleName: $CROWDSEC_PLUGIN_MODULE
YML
}

crowdsec_middleware_yaml() { # the dynamic file's middleware (indented under http.middlewares) while CrowdSec is on
    svc_enabled crowdsec || return 0
    local r trusted="" cap
    for r in "${CROWDSEC_LOCAL_RANGES[@]}" $(crowdsec_allow_list); do trusted+="${trusted:+, }\"$r\""; done
    cat <<YML
    # CrowdSec's decisions, on every route (services/crowdsec): fetched every
    # minute; while CrowdSec is away everyone gets through but the addresses it
    # had already stopped (proven, the test box 8 Dec 2026)
    crowdsec:
      plugin:
        crowdsec:
          enabled: true
          crowdsecMode: stream
          crowdsecLapiScheme: http
          crowdsecLapiHost: "$(svc_cname crowdsec):8080"
          crowdsecLapiKeyFile: $CROWDSEC_SECRETS_IN/bouncer-key
          updateIntervalSeconds: 60
          updateMaxFailure: -1
          remediationStatusCode: 403
          banFilePath: $CROWDSEC_PLUGIN_IN/ban.html
          # your own network, the stack's, and CROWDSEC_ALLOW: never asked about
          clientTrustedIps: [$trusted]
YML
    if svc_enabled cloudflared; then
        cat <<YML
          # through the tunnel the visitor's address is Cloudflare's header —
          # believed from the tunnel's own fixed address alone
          forwardedHeadersCustomName: CF-Connecting-IP
          forwardedHeadersTrustedIps: ["$(env_get CLOUDFLARED_EDGE_ADDRESS)/32"]
YML
    else
        upstream_crowdsec_yaml   # an upstream elsewhere: its addresses (lib/upstream.sh)
    fi
    cap=$(env_get CROWDSEC_CAPTCHA)
    [[ "$cap" == off ]] && return 0
    cat <<YML
          captchaProvider: $cap
          captchaSiteKey: $(notify_yaml_q "$(env_get CROWDSEC_CAPTCHA_SITE_KEY)")
          captchaSecretKeyFile: $CROWDSEC_SECRETS_IN/captcha-secret
          captchaFilePath: $CROWDSEC_PLUGIN_IN/captcha.html
YML
}

crowdsec_secrets_write() { # the plugin's keys as files Traefik reads (600, root's): never in its config; gone while CrowdSec is off
    local d k f v; d="$(env_get CONFIG_ROOT)/$EDGE_SECRETS"
    sudo install -d -m 700 "$d"
    for k in bouncer-key:CROWDSEC_BOUNCER_KEY captcha-secret:CROWDSEC_CAPTCHA_SECRET; do
        f="$d/${k%%:*}"; v=""
        if svc_enabled crowdsec; then v=$(env_get "${k#*:}"); fi
        if [[ -z "$v" ]]; then sudo rm -f "$f"; continue; fi
        # the value through a pipe, never on a command line (sudo logs them)
        printf '%s' "$v" | sudo sh -c 'umask 077; cat > "$1.new" && mv -f "$1.new" "$1"' _ "$f"
    done
}

crowdsec_plugin_ensure() { # the plugin's source where Traefik loads it, at the pinned commit; dies when it cannot be had
    local dest tmp got
    dest="$(env_get CONFIG_ROOT)/$EDGE_PLUGINS/src/$CROWDSEC_PLUGIN_MODULE"
    [[ "$(sudo cat "$dest/.mediastack-commit" 2>/dev/null)" == "$CROWDSEC_PLUGIN_COMMIT" ]] && return 0
    tmp=$(mktemp -d)
    if ! GIT_TERMINAL_PROMPT=0 git clone -q --depth 1 --branch "$CROWDSEC_PLUGIN_VERSION" "$CROWDSEC_PLUGIN_REPO" "$tmp/src" 2>"$tmp/err"; then
        local why; why=$(tail -1 "$tmp/err"); rm -rf "$tmp"
        die "CrowdSec's Traefik plugin could not be fetched ($CROWDSEC_PLUGIN_REPO, $CROWDSEC_PLUGIN_VERSION): $why — is GitHub reachable from this host? Then: ./mediastack.sh up"
    fi
    got=$(git -C "$tmp/src" rev-parse HEAD)
    if [[ "$got" != "$CROWDSEC_PLUGIN_COMMIT" ]]; then
        rm -rf "$tmp"
        die "CrowdSec's Traefik plugin: $CROWDSEC_PLUGIN_VERSION is commit $got upstream, not the pinned $CROWDSEC_PLUGIN_COMMIT — the tag moved; nothing was installed (the pin: services/crowdsec/crowdsec.sh)"
    fi
    rm -rf "$tmp/src/.git"; printf '%s\n' "$got" > "$tmp/src/.mediastack-commit"
    sudo rm -rf "$dest"; sudo install -d -m 700 "$(dirname "$dest")"
    sudo cp -a "$tmp/src" "$dest"; sudo chown -R root:root "$dest"; rm -rf "$tmp"
    ok "crowdsec: its Traefik plugin $CROWDSEC_PLUGIN_VERSION in place (commit ${got:0:12})"
}

# ------------------------------------------------- what CrowdSec reads --
crowdsec_acquis() {
    cat <<'YML'
# GENERATED by mediastack (services/crowdsec/crowdsec.sh) — DO NOT EDIT.
# What CrowdSec reads: Traefik's refused requests.
filenames:
  - /var/log/traefik/access.log
labels:
  type: traefik
YML
}

crowdsec_profiles() { # what it decides: a captcha (with a key) or a ban for guessing, a ban for the rest; each told to ops through the hub
    local guess=ban notif=""
    [[ "$(env_get CROWDSEC_CAPTCHA)" == off ]] || guess=captcha
    hub_enabled && notif=$'notifications:\n  - mediastack_ops\n'
    cat <<YML
# GENERATED by mediastack (services/crowdsec/crowdsec.sh) — DO NOT EDIT.
name: mediastack_guessing
filters:
  - Alert.Remediation == true && Alert.GetScope() == "Ip" && Alert.GetScenario() in [$CROWDSEC_GUESSING]
decisions:
  - type: $guess
    duration: $CROWDSEC_DURATION
${notif}on_success: break
---
name: mediastack_ban
filters:
  - Alert.Remediation == true && Alert.GetScope() == "Ip"
decisions:
  - type: ban
    duration: $CROWDSEC_DURATION
${notif}on_success: break
YML
}

# repoint-ok: the hub's address is written again by every up (crowdsec_provision), which a VPN toggle of the hub needs anyway
crowdsec_notification() { # its ops message: what it stopped, to the hub's ops stream — one line per address, whichever scenarios caught it
    cat <<YML
# GENERATED by mediastack (services/crowdsec/crowdsec.sh) — DO NOT EDIT.
# The hub's JSON: values are addresses, durations and scenario names (no quotes in them).
# group_threshold too: CrowdSec hands a plugin its alerts in chunks of it, 1
# when unset — one message per alert, whatever group_wait held (its broker;
# three messages for one address, the test box 8 Dec 2026)
type: http
name: mediastack_ops
log_level: info
group_wait: 30s
group_threshold: 50
format: |
  {{- \$ips := list -}}
  {{- range . -}}{{- if not (has .Source.IP \$ips) -}}{{- \$ips = append \$ips .Source.IP -}}{{- end -}}{{- end -}}
  {"tag": "ops", "type": "warning", "title": "CrowdSec stopped {{ len \$ips }} address(es)", "body": "{{ range \$ip := \$ips }}{{ \$ip }}{{ \$first := true }}{{ range \$ }}{{ if eq .Source.IP \$ip }}{{ if \$first }}{{ range .Decisions }}: {{ .Type }} for {{ .Duration }}, caught by{{ end }}{{ \$first = false }}{{ end }} {{ .Scenario }}{{ end }}{{ end }}\\n{{ end }}Undo one: ./mediastack.sh crowdsec unban <address>"}
url: $(hub_notify_url)
method: POST
headers:
  Content-Type: application/json
YML
}

crowdsec_allow_parser() { # CROWDSEC_ALLOW as a whitelist: never judged, never reported
    local a cidrs=""
    for a in $(crowdsec_allow_list); do cidrs+="    - \"$a\""$'\n'; done
    [[ -n "$cidrs" ]] || return 0
    cat <<YML
# GENERATED by mediastack (services/crowdsec/crowdsec.sh) — DO NOT EDIT: CROWDSEC_ALLOW in .env
name: mediastack/allow
description: "addresses the owner allows (CROWDSEC_ALLOW): never judged, never reported"
whitelist:
  reason: "CROWDSEC_ALLOW"
  cidr:
${cidrs%$'\n'}
YML
}

crowdsec_provision() { # before its start: its folders, and the files it reads written into its config — changed ones restart it (no one is interrupted)
    local d f tmp changed=0
    crowdsec_settings_check
    d=$(crowdsec_dir)
    sudo install -d -m 700 "$d" "$d/config" "$d/data" "$d/config/notifications" "$d/config/parsers" "$d/config/parsers/s02-enrich"
    sudo install -d -m 700 "$(env_get CONFIG_ROOT)/traefik" "$(env_get CONFIG_ROOT)/$EDGE_ACCESS_LOG"
    tmp=$(mktemp)
    for f in acquis.yaml profiles.yaml notifications/mediastack.yaml parsers/s02-enrich/mediastack-allow.yaml; do
        case "$f" in
            acquis.yaml) crowdsec_acquis ;;
            profiles.yaml) crowdsec_profiles ;;
            notifications/*) hub_enabled && crowdsec_notification ;;
            parsers/*) crowdsec_allow_parser ;;
        esac > "$tmp"
        if [[ ! -s "$tmp" ]]; then
            sudo test -e "$d/config/$f" || continue
            sudo rm -f "$d/config/$f"; changed=1; continue
        fi
        sudo cmp -s "$tmp" "$d/config/$f" 2>/dev/null && continue
        sudo install -m 600 "$tmp" "$d/config/$f"; changed=1
    done
    rm -f "$tmp"
    (( changed )) && crowdsec_running || return 0
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    # gate-ok: CrowdSec's restart interrupts no one — Traefik lets everyone through while it is away
    if sudo docker restart "$(svc_cname crowdsec)" >/dev/null; then ok "crowdsec restarted: what it reads or decides changed"
    else warn "crowdsec: its restart failed — ./mediastack.sh logs crowdsec"; fi
}

# -------------------------------------------------------- after up --
crowdsec_after_up() { # up's last steps: Traefik's key registered with it, the log trimmed
    svc_enabled crowdsec || return 0
    crowdsec_logrotate_ensure
    INSPECT_JSON=""; edge_routes_apply   # a Traefik up just recreated has loaded its plugin: its middleware goes on the routes now
    local c _; c=$(svc_cname crowdsec)
    for _ in $(seq 1 60); do sudo docker exec "$c" cscli lapi status >/dev/null 2>&1 && break; sleep 3; done   # soft read: its first start fetches its hub first
    if ! sudo docker exec "$c" cscli lapi status >/dev/null 2>&1; then
        warn "crowdsec: its local API is not answering after 3 minutes — Traefik's key is registered at the next up (./mediastack.sh logs crowdsec)"
        return 0
    fi
    crowdsec_bouncer_ensure
}

crowdsec_key_hash() { printf '%s' "$(env_get CROWDSEC_BOUNCER_KEY)" | sha256sum | cut -c1-16; }

crowdsec_bouncer_ensure() { # Traefik's key, registered under its name: again when it changed, or CrowdSec lost it (a restored database)
    local c want have list
    c=$(svc_cname crowdsec); want=$(crowdsec_key_hash); have=$(state_get "$CROWDSEC_KEY_STATE")
    list=$(sudo docker exec "$c" cscli bouncers list -o json 2>/dev/null) \
        || { warn "crowdsec: its bouncers could not be listed — Traefik's key is checked at the next up"; return 0; }
    if [[ "$have" == "$want" ]] && jq -e 'any(.[]?; .name == "traefik")' <<<"$list" >/dev/null; then return 0; fi
    if jq -e 'any(.[]?; .name == "traefik")' <<<"$list" >/dev/null; then
        sudo docker exec "$c" cscli bouncers delete traefik >/dev/null \
            || { warn "crowdsec: Traefik's old key could not be removed — ./mediastack.sh logs crowdsec"; return 0; }
    fi
    # the key on stdin: never on a host command line (sudo logs them); cscli's own is inside its container
    if ! printf '%s' "$(env_get CROWDSEC_BOUNCER_KEY)" | sudo docker exec -i "$c" sh -c 'cscli bouncers add traefik -k "$(cat)" >/dev/null'; then
        warn "crowdsec: Traefik's key could not be registered — nobody is stopped until it is: ./mediastack.sh up"
        return 0
    fi
    state_set "$CROWDSEC_KEY_STATE" "$want"
    ok "crowdsec: Traefik's key registered"
    # a key that changed: Traefik's plugin fetches with the key it started with (its one stream)
    [[ -z "$have" || "$have" == "$want" ]] || crowdsec_traefik_reload
}

crowdsec_traefik_reload() { # Traefik restarted for a new key — through the interruption gate: every app is reached through it
    if ! interrupt_gate "Traefik's restart (CrowdSec's key changed)" traefik; then
        state_set "$TRAEFIK_RESTART_DUE" "$(date +%s) CrowdSec's key changed"
        warn "traefik: CrowdSec's key changed — loaded at its next restart: ./mediastack.sh up once they have finished"
        return 0
    fi
    # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
    INSPECT_JSON=""
    if sudo docker restart "$(svc_cname traefik)" >/dev/null; then ok "traefik restarted: CrowdSec's new key loaded"
    else warn "traefik: its restart failed — ./mediastack.sh logs traefik"; fi
}

crowdsec_logrotate() { # the access log: a file a day, a week kept, trimmed in place (Traefik keeps writing the one it has open)
    cat <<ROT
# GENERATED by mediastack (services/crowdsec/crowdsec.sh) — DO NOT EDIT.
# Traefik's refused requests, for CrowdSec: a file a day, a week kept.
"$(env_get CONFIG_ROOT)/$EDGE_ACCESS_LOG/access.log" {
    daily
    rotate $CROWDSEC_LOG_KEEP
    maxsize 100M
    missingok
    notifempty
    copytruncate
    compress
    delaycompress
}
ROT
}

crowdsec_logrotate_ensure() {
    host_pkg_installed logrotate || { warn "crowdsec: logrotate is not installed — Traefik's access log is never trimmed: sudo apt-get install logrotate, then ./mediastack.sh up"; return 0; }
    local tmp; tmp=$(mktemp); crowdsec_logrotate > "$tmp"
    if ! sudo cmp -s "$tmp" "$CROWDSEC_LOGROTATE" 2>/dev/null; then
        sudo install -m 644 -o root -g root "$tmp" "$CROWDSEC_LOGROTATE"
        ok "crowdsec: Traefik's access log is trimmed daily, a week kept ($CROWDSEC_LOGROTATE)"
    fi
    rm -f "$tmp"
}

crowdsec_disabled() { # disable crowdsec: the log and its trimming go (a record only while it is on), Traefik stops writing it and drops the plugin
    sudo rm -f "$CROWDSEC_LOGROTATE"
    sudo find "$(env_get CONFIG_ROOT)/$EDGE_ACCESS_LOG" -mindepth 1 -delete 2>/dev/null || true   # soft: no log was ever written
    state_del "$CROWDSEC_KEY_STATE"   # its database may be purged: the key is registered again at the next enable
    ok "crowdsec: Traefik's access log deleted"
    traefik_ensure
}

# ------------------------------------------------------------ doctor --
crowdsec_local_addr() { # crowdsec_local_addr ADDR -> 0 when it is one of CROWDSEC_LOCAL_RANGES (an IPv6 one by its prefix)
    local a=$1 r
    if [[ "$a" == *:* ]]; then [[ "${a,,}" == ::1 || "${a,,}" =~ ^f[cd] ]]; return; fi
    for r in "${CROWDSEC_LOCAL_RANGES[@]}"; do [[ "$r" == *:* ]] && continue; cidr_has "$r" "$a" && return 0; done
    return 1
}

crowdsec_doctor() { # doctor (while it runs): its plugin loaded, Traefik fetching its decisions, sharing as set, the log trimmed, who it actually sees
    local c list lp="" age log hosts h pub=0 n=0
    c=$(svc_cname crowdsec)
    crowdsec_live || d_fail "crowdsec: Traefik has not loaded its plugin yet (its restart was put off)" "no route asks CrowdSec: nobody is stopped" "./mediastack.sh up   # it restarts Traefik, asking first if someone is watching"
    if ! list=$(sudo docker exec "$c" cscli bouncers list -o json 2>/dev/null); then
        d_fail "crowdsec: does not answer (cscli)" "its decisions reach Traefik no more" "./mediastack.sh logs crowdsec"; return 0
    fi
    # Traefik's newest fetch, under "traefik" or any "traefik@<address>": CrowdSec registers the same key from a new
    # address (Traefik's, after Docker restarts it) as an entry of its own, and the first one's last_pull stops there
    # (found by the matrix, 22 Dec 2026: doctor failed a Traefik fetching every minute; upstream crowdsec#3422)
    local p e best=0
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        e=$(date -d "$p" +%s 2>/dev/null) || continue
        (( e > best )) && { best=$e; lp=$p; }
    done < <(jq -r '.[]? | select(.name == "traefik" or (.name | startswith("traefik@"))) | .last_pull // empty' <<<"$list")
    if [[ -z "$lp" ]]; then
        d_fail "crowdsec: Traefik is not registered with it" "its decisions reach no one: nobody is stopped" "./mediastack.sh up"
    else
        # by CrowdSec's own clock, as its last_pull is: a host clock moved (the soak's), or wrong, is no age of Traefik's fetches
        local now; now=$(sudo docker exec "$c" date +%s 2>/dev/null) || now=$(date +%s)
        age=$(( now - $(date -d "$lp" +%s 2>/dev/null || echo 0) ))
        if (( age <= CROWDSEC_PULL_MAX )); then ok "crowdsec: Traefik fetched its decisions ${age}s ago"
        else d_fail "crowdsec: Traefik last fetched its decisions ${age}s ago" "Traefik is not reaching it (its key refused, or the link down): nobody new is stopped" "./mediastack.sh logs traefik   # its crowdsec lines; then: ./mediastack.sh up"; fi
    fi
    if [[ "$(env_get CROWDSEC_LOCAL_ONLY)" == true ]]; then ok "crowdsec: local only — nothing shared, no community list"
    else ok "crowdsec: sharing its signals, with the community's list (docs/privacy.md)"; fi
    { host_pkg_installed logrotate && sudo test -f "$CROWDSEC_LOGROTATE"; } \
        || d_fail "crowdsec: Traefik's access log is not trimmed" "it grows without end, and keeps more than a week of who was refused" "sudo apt-get install logrotate; ./mediastack.sh up"
    hub_enabled || warn "crowdsec: no notification hub — what it stops is not told to ops (./mediastack.sh enable apprise)"
    # who it sees: refused visitors, all from local addresses, means it judges nobody.
    # The stack's own probes (their agent says mediastack/: doctor's stream-guard
    # check) are no visitors — counted, each doctor run added three
    log="$(env_get CONFIG_ROOT)/$EDGE_ACCESS_LOG/access.log"
    hosts=$(sudo tail -n 500 "$log" 2>/dev/null \
        | jq -Rr 'fromjson? | select((."request_User-Agent" // "") | startswith("mediastack/") | not) | .ClientHost // empty' \
        | awk -F', *' '{ print $NF }')   # soft read: no refusal logged yet
    for h in $hosts; do n=$((n + 1)); crowdsec_local_addr "$h" || pub=$((pub + 1)); done
    if (( n == 0 )); then info "crowdsec: no refused request logged yet — nothing to say about who it sees"
    elif (( pub == 0 )); then
        warn "crowdsec: the last $n refused requests all came from local addresses — it judges nobody (the stack is reached on your network only, or something in front of Traefik that it does not trust; IPv6 visitors arrive through Docker's proxy as a local address)"
    else ok "crowdsec: sees visitors' own addresses ($pub of the last $n refused were from outside)"; fi
}

# -------------------------------------------------------------- verb --
cmd_crowdsec() { # crowdsec [decisions | unban ADDRESS]
    load_env
    svc_enabled crowdsec || die "CrowdSec is not enabled (./mediastack.sh enable crowdsec)"
    crowdsec_running || die "CrowdSec is not running — ./mediastack.sh up"
    local c; c=$(svc_cname crowdsec)
    case "${1:-decisions}" in
        decisions)
            (( $# <= 1 )) || die "usage: crowdsec decisions"
            # its own decisions; the community's list is not shown (thousands)
            sudo docker exec "$c" cscli decisions list ;;
        unban)
            (( $# == 2 )) || die "usage: crowdsec unban <address>"
            [[ "$2" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || "$2" =~ ^[0-9A-Fa-f:]*:[0-9A-Fa-f:]*$ ]] || die "'$2' is no address (e.g. 203.0.113.7)"
            sudo docker exec "$c" cscli decisions delete --ip "$2" \
                || die "CrowdSec refused (its words are above)"
            ok "$2: let through again within a minute (Traefik's next fetch). For good: add it to CROWDSEC_ALLOW in .env, then ./mediastack.sh up" ;;
        *) die "usage: crowdsec [decisions | unban <address>]" ;;
    esac
}
