#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables the sourced code reads (LOCAL_DIR, STATE_DIR)
# test-upstream.sh — upstream mode (lib/upstream.sh, docs/design-upstream.md),
# no docker, no network:
#   * UPSTREAM_PROXIES: single IPv4 addresses; Traefik required; never with
#     the Cloudflare tunnel; UPSTREAM_TLS terminate or passthrough
#   * Traefik's entrypoint trusts the upstream as its mode says — forwarded
#     headers (terminate) or the PROXY protocol (passthrough), never both, and
#     the tunnel's own address when that is the way in instead
#   * CrowdSec's bouncer believes X-Forwarded-For from the upstream alone
#   * the kits: every public name but LDAP's, home's address; the visitor's
#     address set, never appended (a forged X-Forwarded-For never passes);
#     the cache keyed without the token, a token required, Last-Modified's
#     revalidation; passthrough refuses a cache; the YAML parses
#
#   scripts/test-upstream.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env LOCAL_DIR=$T/local STATE_DIR=$T/local/state
mkdir -p "$STATE_DIR"
printf 'ENV_SCHEMA=%s\nSTACK_DOMAIN=media.example.test\nCOMPOSE_PROFILES=traefik,jellyfin\nACME_EMAIL=ops@example.test\n' "$SCRIPT_SCHEMA" > "$ENV_FILE"
load_env() { :; }
repo_owned() { :; }
traefik_host_vars() { printf 'JELLYFIN_HOST jellyfin\nSEERR_HOST requests\nAUTHENTIK_LDAP_HOST ldap\nTRAEFIK_DASH_HOST traefik\n'; }
setv() { env_set "$1" "$2" >/dev/null; }

# ---- the settings ----
[[ -z "$(upstream_problem)" ]] || fail_ "off: no problem"; pass
setv UPSTREAM_PROXIES 100.64.0.7
[[ -z "$(upstream_problem)" ]] || fail_ "one tunnel address: fine ($(upstream_problem))"; pass
for bad in 100.64.0.0/10 300.1.1.1 vps.example.test "100.64.0.7,10.0.0.x"; do
    setv UPSTREAM_PROXIES "$bad"
    [[ "$(upstream_problem)" == *"not one IPv4 address"* ]] || fail_ "'$bad' is refused"
done; pass
setv UPSTREAM_PROXIES "100.64.0.7,10.8.0.2"
setv COMPOSE_PROFILES traefik,jellyfin,cloudflared
[[ "$(upstream_problem)" == *"one way in at a time"* ]] || fail_ "never with the Cloudflare tunnel"; pass
setv COMPOSE_PROFILES npm,jellyfin
[[ "$(upstream_problem)" == *"needs Traefik"* ]] || fail_ "Traefik is required"; pass
setv COMPOSE_PROFILES traefik,jellyfin

# ---- Traefik's trust ----
y=$(edge_forwarded_yaml)
[[ "$y" == *'forwardedHeaders:'*'trustedIPs: ["100.64.0.7/32", "10.8.0.2/32"]'* && "$y" != *proxyProtocol* ]] || fail_ "terminate: forwarded headers from the upstream alone: $y"; pass
setv UPSTREAM_TLS passthrough
y=$(edge_forwarded_yaml)
[[ "$y" == *'proxyProtocol:'*'trustedIPs: ["100.64.0.7/32", "10.8.0.2/32"]'* && "$y" != *forwardedHeaders* ]] || fail_ "passthrough: the PROXY protocol from the upstream alone: $y"; pass
[[ -z "$(upstream_crowdsec_yaml)" ]] || fail_ "passthrough: the bouncer reads the connection, no header"; pass
setv UPSTREAM_TLS terminate
[[ "$(upstream_crowdsec_yaml)" == *'forwardedHeadersTrustedIps: ["100.64.0.7/32", "10.8.0.2/32"]'* ]] || fail_ "the bouncer believes X-Forwarded-For from the upstream alone"; pass
[[ "$(upstream_jellyfin_proxies | paste -sd, -)" == "100.64.0.7,10.8.0.2" ]] || fail_ "Jellyfin trusts the terminating upstream"; pass
setv UPSTREAM_PROXIES ""; setv COMPOSE_PROFILES traefik,jellyfin,cloudflared
[[ "$(edge_forwarded_yaml)" == *"$(env_get CLOUDFLARED_EDGE_ADDRESS)/32"* ]] || fail_ "the tunnel's own trust stays as it was"; pass
setv COMPOSE_PROFILES traefik,jellyfin; setv UPSTREAM_PROXIES 100.64.0.7

# ---- the kits ----
out=$T/k-nginx; upstream_kit nginx --home 10.8.0.1 --out "$out" >/dev/null
c=$(cat "$out/nginx.conf")
[[ "$c" == *"server_name dash.media.example.test jellyfin.media.example.test requests.media.example.test;"* && "$c" != *ldap* ]] \
    || fail_ "every public name but LDAP's: $(grep server_name <<<"$c")"; pass
[[ "$c" == *'proxy_set_header X-Forwarded-For $remote_addr;'* && "$c" != *proxy_add_x_forwarded_for* ]] || fail_ "the visitor's address set, never appended"; pass
[[ "$c" == *"proxy_pass https://10.8.0.1:443;"* && "$c" == *'proxy_ssl_verify on;'* && "$c" == *'proxy_ssl_name $host;'* ]] || fail_ "home over TLS, its certificate checked by name"; pass
[[ ! -e "$out/kit-cache.conf" && "$c" != *proxy_cache* ]] || fail_ "plain nginx caches nothing"; pass

out=$T/k-cache; upstream_kit nginx-cache --home 10.8.0.1 --out "$out" --fresh 7 >/dev/null
c=$(cat "$out/nginx.conf"); k=$(cat "$out/kit-cache.conf")
[[ "$(grep -c 'jellyfin.media.example.test' <<<"$(grep server_name <<<"$c")")" == 1 ]] || fail_ "Jellyfin's name in one server block only (nginx would keep the first and cache nothing): $(grep server_name <<<"$c")"; pass
[[ "$c" == *"server_name jellyfin.media.example.test;"* && "$c" == *'location ~* ^/videos/'*'/stream'* && "$c" == *'location ~* ^/items/'*'/download'* ]] \
    || fail_ "the cache on Jellyfin's name, its stream and download paths"; pass
[[ "$k" == *'proxy_cache_key "$uri|$arg_mediasourceid|$slice_range";'* && "$(grep cache_key <<<"$k")" != *tok* ]] || fail_ "the cache key never holds the token: $(grep cache_key <<<"$k")"; pass
[[ "$k" == *'auth_request /_jf_auth;'* && "$c" == *'if ($jf_token = "") { return 401; }'* && "$c" == *'/System/Info'* ]] || fail_ "a token required, checked at home"; pass
[[ "$c" == *'map $request_uri $jf_tok_1'* ]] || fail_ "the query's token read from the original request (the check is a subrequest)"; pass
[[ "$k" == *'proxy_cache_revalidate on;'* && "$k" == *'proxy_cache_valid 200 206 7s;'* && "$k" == *'proxy_cache_lock on;'* ]] || fail_ "revalidated after --fresh, one fetch for many"; pass
[[ "$k" == *'proxy_set_header Host $host;'* && "$k" == *'proxy_set_header X-Forwarded-For $remote_addr;'* ]] || fail_ "the cached locations set every header again (one set inherits none)"; pass
grep -q 'kit-cache.conf:/etc/nginx/kit-cache.conf' "$out/compose.yml" || fail_ "compose mounts the cache's rules"; pass

setv UPSTREAM_TLS passthrough
out=$( (upstream_kit nginx-cache --home 10.8.0.1 --out "$T/k-x") 2>&1 ) && fail_ "a passthrough cache is refused"
[[ "$out" == *"needs UPSTREAM_TLS=terminate"* ]] || fail_ "and says why: $out"; pass
out=$T/k-np; upstream_kit nginx --home 10.8.0.1 --out "$out" >/dev/null
c=$(cat "$out/nginx.conf")
[[ "$c" == *'ssl_preread on;'* && "$c" == *'proxy_protocol on;'* && "$c" == *'jellyfin.media.example.test 10.8.0.1:443;'* && ! -d "$out/certs" ]] \
    || fail_ "nginx passthrough: by name, the PROXY protocol, no certificate"; pass
out=$T/k-tp; upstream_kit traefik --home 10.8.0.1 --out "$out" >/dev/null
python3 - "$out/traefik.yml" "$out/dynamic.yml" <<'PY' || fail_ "traefik passthrough: its YAML"
import sys, yaml
s = yaml.safe_load(open(sys.argv[1])); d = yaml.safe_load(open(sys.argv[2]))
assert "forwardedHeaders" not in s["entryPoints"]["websecure"], "the kit's own entrypoint trusts no visitor's headers"
r = d["tcp"]["routers"]; assert len(r) == 3 and all(v["tls"]["passthrough"] for v in r.values()), r
assert d["tcp"]["serversTransports"]["home"]["proxyProtocol"]["version"] == 2
assert d["tcp"]["services"]["home"]["loadBalancer"]["servers"] == [{"address": "10.8.0.1:443"}]
PY
pass
setv UPSTREAM_TLS terminate
out=$T/k-tt; upstream_kit traefik --home 10.8.0.1 --out "$out" --host whoami.media.example.test >/dev/null
python3 - "$out/traefik.yml" "$out/dynamic.yml" <<'PY' || fail_ "traefik terminate: its YAML"
import sys, yaml
s = yaml.safe_load(open(sys.argv[1])); d = yaml.safe_load(open(sys.argv[2]))
assert s["certificatesResolvers"]["le"]["acme"]["dnsChallenge"]["provider"] == "cloudflare"
r = d["http"]["routers"]; assert len(r) == 4, r   # three names and the extra --host
assert {v["rule"] for v in r.values()} >= {"Host(`whoami.media.example.test`)", "Host(`jellyfin.media.example.test`)"}
lb = d["http"]["services"]["home"]["loadBalancer"]; assert lb["servers"] == [{"url": "https://10.8.0.1:443"}] and lb["passHostHeader"]
assert d["http"]["serversTransports"]["home"]["serverName"].endswith(".media.example.test")
PY
pass
[[ "$(stat -c %a "$out/.env")" == 600 ]] || fail_ "the kit's .env (a DNS token goes there) is its owner's alone"; pass
out=$( (upstream_kit nginx --out "$T/k-y") 2>&1 ) && fail_ "a kit without --home is refused"; [[ "$out" == *"--home ADDRESS"* ]] || fail_ "and says what to give: $out"; pass

# a refusal is one line of its own, never the error trap's "unhandled failure" (found live, 16 Dec 2026)
setv STACK_DOMAIN ""
out=$( (upstream_kit nginx --home 10.8.0.1 --out "$T/k-z") 2>&1 ) && fail_ "a kit without a domain is refused"
[[ "$out" == *"STACK_DOMAIN is empty"* && "$out" != *unhandled* ]] || fail_ "said plainly: $out"; pass
setv STACK_DOMAIN media.example.test; setv COMPOSE_PROFILES jellyfin
out=$( (upstream_kit nginx --home 10.8.0.1 --out "$T/k-z") 2>&1 ) && fail_ "a kit without Traefik is refused"
[[ "$out" == *"Traefik is off"* && "$out" != *unhandled* ]] || fail_ "said plainly: $out"; pass

# doctor says "through the upstream" only when the kit's header shows it: a
# public name still pointing home answers the same (the matrix, 16 Dec 2026)
ing() { # ing HEADERS -> what doctor's ingress section said
    ( upstream_on() { :; }; upstream_problem() { :; }; upstream_addrs() { :; }; hr() { :; }
      env_get() { [[ "$1" == UPSTREAM_URL ]] && echo https://jellyfin.media.example.test; }
      curl() { printf '%b' "$HDRS"; }; ok() { echo "OK $*"; }; info() { echo "INFO $*"; }; warn() { echo "WARN $*"; }; d_fail() { echo "FAIL $1"; }
      HDRS=$1; _doctor_ingress )
}
r=$(ing "HTTP/2 302\r\nlocation: /web/\r\n\r\n")
[[ "$r" == *"OK https://jellyfin.media.example.test answers (HTTP 302)"* && "$r" != *"through the upstream (HTTP"* && "$r" == *"INFO whether that was through the upstream is not shown"* ]] \
    || fail_ "no kit header: it answers, never claimed to be through the upstream: $r"; pass
r=$(ing "HTTP/2 302\r\nx-mediastack-kit: nginx-cache $UPSTREAM_KIT_VERSION\r\n\r\n")
[[ "$r" == *"answers through the upstream (HTTP 302)"* && "$r" == *"runs this version's kit"* ]] || fail_ "the kit's header: through the upstream, said: $r"; pass

# ---- configure's question: asked after the domain, recorded only (up applies it) ----
qs() { # qs MODE INPUT [KEY=VALUE...] -> what it said, then .env's three settings
    ( declare -gA ANSWER=(); local kv; for kv in "${@:3}"; do ANSWER[${kv%%=*}]=${kv#*=}; done
      Q_MODE=$1 ANSWERS_ON=${3:+1} ANSWERS_PASS="" Q_TERMINAL=1
      explain() { :; }; info() { :; }; fail() { echo "FAIL $*"; }; q_took() { echo "TOOK $1: $2"; }; q_answered() { echo "ANSWERED $1: $2"; }
      answer_refused() { echo "REFUSED $*"; }
      printf '%b' "$2" | upstream_questions 2>/dev/null
      echo "= $(env_get UPSTREAM_PROXIES)|$(env_get UPSTREAM_TLS)|$(env_get UPSTREAM_URL)" )
}
setv COMPOSE_PROFILES traefik,jellyfin; setv UPSTREAM_PROXIES ""; setv UPSTREAM_TLS terminate; setv UPSTREAM_URL ""
r=$(qs quick ""); [[ "$r" == *"TOOK From outside: straight to this host"*"= |terminate|" ]] || fail_ "quick keeps what is set, said: $r"; pass
r=$(qs full '2\n100.64.0.9\npassthrough\nhttps://jellyfin.media.example.test\n')
[[ "$r" == *"= 100.64.0.9|passthrough|https://jellyfin.media.example.test" ]] || fail_ "full: a proxy elsewhere, recorded: $r"; pass
r=$(qs full '2\n100.64.0.0/10\n100.64.0.9\n\n\n')
[[ "$r" == *"FAIL UPSTREAM_PROXIES: '100.64.0.0/10' is not one IPv4 address"* && "$r" == *"= 100.64.0.9|passthrough|https://jellyfin.media.example.test" ]] \
    || fail_ "full: a range refused and asked again; Enter keeps the rest: $r"; pass
r=$(qs full '1\n'); [[ "$r" == *"= |passthrough|https://jellyfin.media.example.test" ]] || fail_ "full: straight to this host turns it off: $r"; pass
r=$(qs full "" UPSTREAM_PROXIES=10.8.0.2 UPSTREAM_TLS=terminate)
[[ "$r" == *"ANSWERED From outside: through a proxy elsewhere: 10.8.0.2 (terminate)"* && "$r" == *"= 10.8.0.2|terminate|"* ]] || fail_ "from the answers file: recorded, said: $r"; pass
r=$(qs full "" UPSTREAM_PROXIES=vps.example.test); [[ "$r" == *"REFUSED UPSTREAM_PROXIES: 'vps.example.test' is not one IPv4 address"* ]] || fail_ "from the answers file: a name refused: $r"; pass
setv COMPOSE_PROFILES traefik,jellyfin,cloudflared
r=$(qs full "2\n"); [[ "$r" != *TOOK* && "$r" != *ANSWERED* && "$r" != *FAIL* ]] || fail_ "with the Cloudflare tunnel on: nothing asked (one way in): $r"; pass
setv COMPOSE_PROFILES traefik,jellyfin; setv UPSTREAM_PROXIES ""
[[ "$(traefik_summary)" == *$'From outside\tstraight to this host'* ]] || fail_ "configure's summary says it: $(traefik_summary)"; pass

echo "OK upstream: $checks checks"
