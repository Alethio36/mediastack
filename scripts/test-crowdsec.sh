#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-crowdsec.sh — CrowdSec at the edge (services/crowdsec, step 12a.7):
#   * Traefik's static part only while it is on: refused requests (4xx) to the
#     file, headers dropped but the browser's, the plugin from its local folder
#     (its version in a comment: a new one restarts Traefik)
#   * the middleware: its key a file of its own (never in Traefik's config, and
#     gone while it is off), CrowdSec's address, open while CrowdSec is away,
#     your network and CROWDSEC_ALLOW trusted (a bare address as /32 or /128);
#     the tunnel's header believed from the tunnel's fixed address alone; a
#     captcha only with a provider, its keys quoted; a word in CROWDSEC_ALLOW
#     that is no address refused
#   * Traefik believes forwarded addresses from Cloudflared's fixed address
#     alone, only while the tunnel is on
#   * the routes get crowdsec@file first on every http router (past the gate
#     too) as they go to Traefik — only once Traefik has loaded the plugin: a
#     restart put off keeps it off the routes (crowdsec_live)
#   * what it reads and decides: a captcha for guessing with a key, a ban
#     without; ops told only with a hub; its ops message grouped (a threshold
#     too: CrowdSec sends one alert per message without one) and valid JSON
#     for the hub (the template itself executed on the test box, 8 Dec 2026); the allowlist parser only with CROWDSEC_ALLOW; changed files restart
#     a running CrowdSec, unchanged ones nothing
#   * Traefik's key registered on stdin (never an argument), again only when
#     it changed or CrowdSec lost it; a changed key restarts Traefik through
#     the interruption gate
#   * the answers file: CROWDSEC_LOCAL_ONLY is the terms' acceptance (none and
#     none accepted before: refused); a captcha without both keys refused
#   * doctor's "who it sees": local addresses told from outside ones
#   * unban takes an address only
#   * enable refuses CrowdSec beside NPM before anything changes: what it
#     brings (Traefik) conflicts with what runs
#
#   scripts/test-crowdsec.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state
: > "$ENV_FILE"; mkdir -p "$STATE_DIR" "$T/config/traefik"
repo_owned() { :; }; ok() { echo "OK $*"; }; info() { echo ":: $*"; }; warn() { echo "WARN $*"; }
env_set CONFIG_ROOT "$T/config"
env_set CROWDSEC_BOUNCER_KEY 'k3yWith"quote'
ON_SVCS=" traefik "
svc_enabled() { [[ "$ON_SVCS" == *" $1 "* ]]; }
svc_cname() { echo "mediastack-$1"; }
sudo() { "$@"; }

# ---- Traefik's static part ----
[[ -z "$(crowdsec_static_yaml)" ]] || fail_ "CrowdSec off: nothing in Traefik's static config"; pass
ON_SVCS=" traefik crowdsec "
s=$(crowdsec_static_yaml)
[[ "$s" == *'filePath: /access-log/access.log'* && "$s" == *'statusCodes: ["400-499"]'* && "$s" == *'defaultMode: drop'* \
   && "$s" == *'User-Agent: keep'* && "$s" == *"moduleName: $CROWDSEC_PLUGIN_MODULE"* && "$s" == *"commit $CROWDSEC_PLUGIN_COMMIT"* ]] \
    || fail_ "on: refused requests only to the file, headers dropped but the browser's, the plugin by its module, its commit named: $s"; pass

# ---- the middleware ----
env_set CLOUDFLARED_EDGE_ADDRESS 172.31.249.3
env_set CROWDSEC_ALLOW "203.0.113.7, 198.51.100.0/24,2001:db8::1"
m=$(crowdsec_middleware_yaml)
[[ "$m" == *'crowdsecLapiKeyFile: /secrets/bouncer-key'* && "$m" != *k3yWith* && "$m" == *'crowdsecLapiHost: "mediastack-crowdsec:8080"'* \
   && "$m" == *'updateMaxFailure: -1'* && "$m" == *'crowdsecMode: stream'* ]] \
    || fail_ "its key a file of its own (never in the config), CrowdSec's address, open while it is away, the stream: $m"; pass
[[ "$m" == *'clientTrustedIps: ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "::1/128", "fc00::/7", "203.0.113.7/32", "198.51.100.0/24", "2001:db8::1/128"]'* ]] \
    || fail_ "your network, the stack's and CROWDSEC_ALLOW trusted, a bare address as a /32 or /128: $m"; pass
[[ "$m" != *forwardedHeaders* && "$m" != *captcha* ]] || fail_ "no tunnel, no captcha: neither header trust nor a captcha"; pass
ON_SVCS=" traefik crowdsec cloudflared "
env_set CROWDSEC_CAPTCHA hcaptcha; env_set CROWDSEC_CAPTCHA_SITE_KEY site-1; env_set CROWDSEC_CAPTCHA_SECRET 'se\cret'
m=$(crowdsec_middleware_yaml)
[[ "$m" == *'forwardedHeadersCustomName: CF-Connecting-IP'* && "$m" == *'forwardedHeadersTrustedIps: ["172.31.249.3/32"]'* ]] \
    || fail_ "the tunnel on: Cloudflare's header, believed from its fixed address alone: $m"; pass
[[ "$m" == *'captchaProvider: hcaptcha'* && "$m" == *'captchaSiteKey: "site-1"'* && "$m" == *'captchaSecretKeyFile: /secrets/captcha-secret'* && "$m" != *cret\"* \
   && "$m" == *"captchaFilePath: $CROWDSEC_PLUGIN_IN/captcha.html"* ]] \
    || fail_ "a captcha: its provider, its site key quoted, its secret a file, the plugin's page: $m"; pass
crowdsec_secrets_write
sd=$T/config/$EDGE_SECRETS
[[ "$(cat "$sd/bouncer-key")" == 'k3yWith"quote' && "$(cat "$sd/captcha-secret")" == 'se\cret' && "$(stat -c %a "$sd/bouncer-key")" == 600 ]] \
    || fail_ "the keys written as files, exactly, 600"; pass
env_set CROWDSEC_CAPTCHA_SECRET ""; crowdsec_secrets_write
[[ -s "$sd/bouncer-key" && ! -e "$sd/captcha-secret" ]] || fail_ "no captcha secret: its file removed"; pass
ON_SVCS=" traefik "; crowdsec_secrets_write
[[ ! -e "$sd/bouncer-key" ]] || fail_ "CrowdSec off: no key left for Traefik"; pass
ON_SVCS=" traefik crowdsec cloudflared "; env_set CROWDSEC_CAPTCHA_SECRET 'se\cret'
env_set CROWDSEC_ALLOW "203.0.113.7,localhost"
out=$( (crowdsec_settings_check) 2>&1 ) && fail_ "a word in CROWDSEC_ALLOW that is no address: refused"
[[ "$out" == *"CROWDSEC_ALLOW: 'localhost' is no address"* ]] || fail_ "refused, naming the word: $out"; pass
env_set CROWDSEC_ALLOW ""

# ---- Traefik believes the tunnel alone ----
[[ "$(edge_forwarded_yaml)" == $'    forwardedHeaders:\n      trustedIPs: ["172.31.249.3/32"]' ]] || fail_ "the tunnel on: its fixed address alone: $(edge_forwarded_yaml)"; pass
ON_SVCS=" traefik crowdsec "
[[ -z "$(edge_forwarded_yaml)" ]] || fail_ "no tunnel: no forwarded address believed"; pass

# ---- the routes, as they go to Traefik ----
routes='{"http":{"routers":{"a":{"middlewares":["mediastack-errors@file","mediastack-gate@file"]},"a-api":{"middlewares":["mediastack-strip@file"]},"b":{}}},"tcp":{"routers":{"ldap":{"middlewares":["mediastack-ldap-allow@file"]}}}}'
out=$(printf '# one\n# two\n%s\n' "$routes" | edge_routes_crowdsec)
[[ "$(grep -c '^#' <<<"$out")" == 2 \
   && "$(grep -v '^#' <<<"$out" | jq -c '[.http.routers[].middlewares[0]] | unique')" == '["crowdsec@file"]' \
   && "$(grep -v '^#' <<<"$out" | jq -c '.http.routers.a.middlewares')" == '["crowdsec@file","mediastack-errors@file","mediastack-gate@file"]' \
   && "$(grep -v '^#' <<<"$out" | jq -c '.tcp.routers.ldap.middlewares')" == '["mediastack-ldap-allow@file"]' ]] \
    || fail_ "crowdsec@file first on every http router, past the gate too; the header kept; TCP untouched: $out"; pass

# crowdsec_live: the plugin named in the static config, and a Traefik started since it changed
tr=$T/config/traefik/traefik.yml
TR_STATE=running; TR_STARTED=2026-12-08T10:00:00Z
c_state() { [[ "$1" == mediastack-traefik ]] && echo "$TR_STATE" || echo absent; }
c_get() { echo "$TR_STARTED"; }
echo "providers: {}" > "$tr"
! crowdsec_live || fail_ "a static config without the plugin: not live"; pass
crowdsec_static_yaml > "$tr"
state_set "$TRAEFIK_STATIC_AT" "$(date -d 2026-12-08T11:00:00Z +%s%N)"
! crowdsec_live || fail_ "a Traefik started before its static config named the plugin (a restart put off): not live"; pass
TR_STARTED=2026-12-08T12:00:00Z
crowdsec_live || fail_ "a Traefik started since: live"; pass
state_set "$TRAEFIK_STATIC_AT" "$(date -d 2026-12-08T12:00:00.200Z +%s%N)"; TR_STARTED=2026-12-08T12:00:00.700Z
crowdsec_live || fail_ "restarted within the same second, after the change: live"; pass
TR_STARTED=2026-12-08T12:00:00.100Z
! crowdsec_live || fail_ "started within the same second, before the change: not live"; pass
state_set "$TRAEFIK_STATIC_AT" "$(date -d 2026-12-08T11:00:00Z +%s%N)"; TR_STARTED=2026-12-08T12:00:00Z
TR_STATE=exited; TR_STARTED=2026-12-08T09:00:00Z
crowdsec_live || fail_ "Traefik not running: it loads the plugin when it starts"; pass
ON_SVCS=" traefik "
! crowdsec_live || fail_ "CrowdSec off: not live"; pass
ON_SVCS=" traefik crowdsec "; TR_STATE=running; TR_STARTED=2026-12-08T12:00:00Z
f=$(edge_routes_file); mkdir -p "$LOCAL_DIR"; printf '# r\n%s\n' "$routes" > "$f"
edge_routes_apply >/dev/null
[[ "$(grep -v '^#' "$T/config/$EDGE_ROUTES_LIVE" | jq -r '.http.routers.b.middlewares[0]')" == crowdsec@file ]] || fail_ "live: Traefik's copy carries the middleware"; pass
[[ "$(grep -v '^#' "$f" | jq -r '.http.routers.b.middlewares // "none"')" == none ]] || fail_ "the file made from the labels never does"; pass
TR_STARTED=2026-12-08T10:30:00Z
edge_routes_apply >/dev/null
[[ "$(grep -v '^#' "$T/config/$EDGE_ROUTES_LIVE" | jq -r '.http.routers.b.middlewares // "none"')" == none ]] || fail_ "not loaded (a restart put off): Traefik's copy goes back without it"; pass

# ---- what it reads and decides ----
hub_on=""
hub_enabled() { [[ -n "$hub_on" ]]; }
hub_notify_url() { echo "http://ms-apprise:8000/notify/mediastack"; }
env_set CROWDSEC_CAPTCHA off
p=$(crowdsec_profiles)
[[ "$(awk '/^name: mediastack_guessing/,/^---/' <<<"$p" | grep -c 'type: ban')" == 1 && "$p" != *notifications* \
   && "$p" == *'"LePresidente/http-generic-401-bf"'* ]] \
    || fail_ "no captcha key: guessing gets a ban; no hub: nobody told: $p"; pass
env_set CROWDSEC_CAPTCHA turnstile; hub_on=1
p=$(crowdsec_profiles)
[[ "$(awk '/^name: mediastack_guessing/,/^---/' <<<"$p" | grep -c 'type: captcha')" == 1 \
   && "$(awk '/^name: mediastack_ban/,0' <<<"$p" | grep -c 'type: ban')" == 1 \
   && "$(grep -c '  - mediastack_ops' <<<"$p")" == 2 ]] \
    || fail_ "a captcha key: guessing gets a captcha, the rest a ban; a hub: both told to ops: $p"; pass
n=$(crowdsec_notification)
python3 -I -c '
import json, re, sys, yaml
d = yaml.safe_load(sys.argv[1])
assert d["group_wait"] == "30s" and d["group_threshold"] > 1, "grouped: a wait, and chunks above one (CrowdSec chunks by group_threshold, 1 when unset)"
line = [l for l in d["format"].splitlines() if l.startswith("{\"tag\"")][0]
m = json.loads(re.sub(r"\{\{[^}]*\}\}", "x", line))
assert m["tag"] == "ops" and m["type"] == "warning" and "\n" in m["body"], m
' "$n" || fail_ "its ops message: grouped (a wait and a threshold above one), the hub's JSON on the ops stream, a line per address: $n"; pass
[[ "$n" == *"url: http://ms-apprise:8000/notify/mediastack"* ]] || fail_ "sent to the hub's address"; pass
[[ -z "$(crowdsec_allow_parser)" ]] || fail_ "no CROWDSEC_ALLOW: no allowlist parser"; pass
env_set CROWDSEC_ALLOW "203.0.113.7"
[[ "$(crowdsec_allow_parser)" == *'- "203.0.113.7/32"'* ]] || fail_ "CROWDSEC_ALLOW: a whitelist parser of it"; pass

# provision: the files written; a running CrowdSec restarted only when one changed
CS_RUNNING=1; RESTARTS=0
crowdsec_running() { [[ -n "$CS_RUNNING" ]]; }
docker() { [[ "$1" == restart ]] && RESTARTS=$((RESTARTS + 1)); return 0; }
crowdsec_provision >/dev/null
d=$T/config/crowdsec/config
[[ -s "$d/acquis.yaml" && -s "$d/profiles.yaml" && -s "$d/notifications/mediastack.yaml" && -s "$d/parsers/s02-enrich/mediastack-allow.yaml" \
   && "$(stat -c %a "$d/profiles.yaml")" == 600 && -d "$T/config/$EDGE_ACCESS_LOG" && "$RESTARTS" == 1 ]] \
    || fail_ "provision: acquis, profiles, ops message, allowlist (600), the log's folder; CrowdSec restarted once: $RESTARTS"; pass
crowdsec_provision >/dev/null
[[ "$RESTARTS" == 1 ]] || fail_ "nothing changed: no restart"; pass
hub_on=""; env_set CROWDSEC_ALLOW ""
crowdsec_provision >/dev/null
[[ ! -e "$d/notifications/mediastack.yaml" && ! -e "$d/parsers/s02-enrich/mediastack-allow.yaml" && "$RESTARTS" == 2 ]] \
    || fail_ "no hub, no allowlist: their files removed, CrowdSec restarted"; pass

# ---- Traefik's key ----
BOUNCERS='[]'; CALLS=$T/calls; : > "$CALLS"
docker() { # docker exec [-i] CNAME cscli|sh ... — the calls kept, stdin with them
    local a="$*"; echo "ARGS $a" >> "$CALLS"
    [[ "$2" == -i ]] && echo "STDIN $(cat)" >> "$CALLS"
    case "$a" in *"bouncers list"*) echo "$BOUNCERS" ;; esac
    return 0
}
RELOADS=0; crowdsec_traefik_reload() { RELOADS=$((RELOADS + 1)); }
env_set CROWDSEC_BOUNCER_KEY keyone
crowdsec_bouncer_ensure >/dev/null
grep -q '^STDIN keyone$' "$CALLS" && ! grep '^ARGS' "$CALLS" | grep keyone >/dev/null && ! grep -q 'bouncers delete' "$CALLS" \
    || fail_ "registered with the key on stdin, never an argument; none to delete: $(cat "$CALLS")"; pass
[[ "$(state_get "$CROWDSEC_KEY_STATE")" == "$(crowdsec_key_hash)" && "$RELOADS" == 0 ]] || fail_ "the key's hash kept; a first key restarts nothing"; pass
BOUNCERS='[{"name":"traefik"}]'; : > "$CALLS"
crowdsec_bouncer_ensure >/dev/null
! grep -q 'bouncers add' "$CALLS" || fail_ "the same key, registered: nothing done"; pass
env_set CROWDSEC_BOUNCER_KEY keytwo; : > "$CALLS"
crowdsec_bouncer_ensure >/dev/null
grep -q 'bouncers delete traefik' "$CALLS" && grep -q '^STDIN keytwo$' "$CALLS" && [[ "$RELOADS" == 1 ]] \
    || fail_ "a changed key: the old one deleted, the new one registered, Traefik restarted (through the gate): $(cat "$CALLS")"; pass
BOUNCERS='[]'; : > "$CALLS"
crowdsec_bouncer_ensure >/dev/null
grep -q '^STDIN keytwo$' "$CALLS" && [[ "$RELOADS" == 1 ]] || fail_ "CrowdSec lost it (a restored database): registered again, no restart"; pass

# ---- the settings, checked before anything is written from them ----
for a in 203.0.113.7 198.51.100.0/24 2001:db8::1 2001:db8::/48 ::1 fe80:0:0:0:0:0:0:1; do crowdsec_ip_ok "$a" || fail_ "$a is an address or range"; done; pass
for a in 256.1.1.1 10.0.0.0/33 ":::1" 1::2::3 2001:db8::/129 12345::1 1:2:3:4:5:6:7:8:9 localhost; do ! crowdsec_ip_ok "$a" || fail_ "$a is neither"; done; pass
env_set CROWDSEC_CAPTCHA turnstile; env_set CROWDSEC_CAPTCHA_SITE_KEY s; env_set CROWDSEC_CAPTCHA_SECRET ""
out=$( (crowdsec_settings_check) 2>&1 ) && fail_ "a captcha without its secret: refused before Traefik is given it"
[[ "$out" == *"its keys are missing"* ]] || fail_ "refused, saying what is missing: $out"; pass
env_set CROWDSEC_CAPTCHA off

# ---- the answers file ----
declare -A ANSWER=(); ANSWERS_PASS=""; ANSWERS_ON=1
REFUSED=""; answer_refused() { REFUSED=$1; }
rm -f "$STATE_DIR/$CROWDSEC_TERMS"
crowdsec_from_answers >/dev/null
[[ "$REFUSED" == *"nobody accepted its terms"* ]] || fail_ "no CROWDSEC_LOCAL_ONLY, terms never accepted: refused: $REFUSED"; pass
ANSWER[CROWDSEC_LOCAL_ONLY]=no; REFUSED=""; env_set CROWDSEC_CAPTCHA off
crowdsec_from_answers >/dev/null
[[ -z "$REFUSED" && "$(env_get CROWDSEC_LOCAL_ONLY)" == false && -n "$(state_get "$CROWDSEC_TERMS")" ]] \
    || fail_ "CROWDSEC_LOCAL_ONLY=no: recorded false (shares), its terms accepted by the file: $REFUSED"; pass
ANSWER[CROWDSEC_CAPTCHA]=hcaptcha; env_set CROWDSEC_CAPTCHA_SITE_KEY ""; env_set CROWDSEC_CAPTCHA_SECRET ""
crowdsec_from_answers >/dev/null
[[ "$REFUSED" == *"its keys are missing"* ]] || fail_ "a captcha without its keys: refused: $REFUSED"; pass

# ---- who it sees ----
for a in 10.1.2.3 172.31.249.128 192.168.1.9 127.0.0.1 ::1 fd00::5; do crowdsec_local_addr "$a" || fail_ "$a is local"; done; pass
for a in 203.0.113.7 8.8.8.8 172.32.0.1 2001:db8::1; do ! crowdsec_local_addr "$a" || fail_ "$a is from outside"; done; pass

# ---- unban ----
load_env() { :; }; crowdsec_running() { return 0; }
out=$( (cmd_crowdsec unban 'x; rm') 2>&1 ) && fail_ "unban: a word that is no address"
[[ "$out" == *"is no address"* ]] || fail_ "unban refuses what is no address: $out"; pass

# ---- enable: what it brings may conflict (CrowdSec brings Traefik: never beside NPM) ----
out=$( svc_exists() { :; }; svc_enabled() { [[ "$1" == npm || "$1" == jellyfin ]]; }
       svc_label() { case "$2" in mediastack.desc) echo "the $1 job" ;; *) echo "" ;; esac; }
       svc_conflicts() { case "$1" in traefik) echo npm ;; npm) echo traefik ;; esac; }
       resolve_deps() { printf '%s\n' crowdsec traefik npm jellyfin; }
       vpn_gen() { echo VPN_GEN_RAN; }
       env_set COMPOSE_PROFILES npm,jellyfin; cmd_enable crowdsec 2>&1 ) && fail_ "enable crowdsec beside NPM: accepted"
[[ "$out" == *"'crowdsec' needs 'traefik', and 'traefik' and 'npm' do the same job two ways"* && "$out" != *VPN_GEN_RAN* ]] \
    || fail_ "enable crowdsec beside NPM: refused before anything changes, naming what it brings and what that conflicts with: $out"; pass

# ---- doctor: Traefik's last fetch, aged by CrowdSec's own clock (the soak moves the host's: the matrix, 22 Dec 2026) ----
out=$( docker() { case "$*" in *"bouncers list"*) echo '[{"name":"traefik","last_pull":"2020-01-01T00:00:00Z"}]' ;; *" date +%s") date -d 2020-01-01T00:00:30Z +%s ;; esac; return 0; }
       crowdsec_live() { :; }; d_fail() { echo "FAIL $1"; }; ok() { echo "OK $*"; }; warn() { :; }; info() { :; }; host_pkg_installed() { return 1; }
       crowdsec_doctor 2>&1 || true )
grep -q 'OK crowdsec: Traefik fetched its decisions 30s ago' <<<"$out" && ! grep -q 'last fetched its decisions' <<<"$out" \
    || fail_ "the age of Traefik's last fetch by CrowdSec's clock, not the host's: $out"; pass

# Traefik's newest fetch across "traefik" and "traefik@<address>": CrowdSec makes an entry of its own for the same key
# from Traefik's new address after a Docker restart, and the first one's last_pull stops (the matrix, 22 Dec 2026)
out=$( docker() { case "$*" in
           *"bouncers list"*) echo '[{"name":"traefik","last_pull":"2020-01-01T00:00:00Z"},{"name":"other","last_pull":"2020-01-01T00:15:00Z"},{"name":"traefik@172.20.0.9","last_pull":"2020-01-01T00:14:50Z"}]' ;;
           *" date +%s") date -d 2020-01-01T00:15:00Z +%s ;; esac; return 0; }
       crowdsec_live() { :; }; d_fail() { echo "FAIL $1"; }; ok() { echo "OK $*"; }; warn() { :; }; info() { :; }; host_pkg_installed() { return 1; }
       crowdsec_doctor 2>&1 || true )
grep -q 'OK crowdsec: Traefik fetched its decisions 10s ago' <<<"$out" || fail_ "the newest fetch of traefik and traefik@<address>, never another bouncer's: $out"; pass

# who it sees: the stack's own probes (doctor's stream-guard check, agent mediastack/) are no visitors (each run added three: the test box, 30 Dec 2026)
mkdir -p "$T/cr/traefik/access-log"
{ printf '{"ClientHost":"192.168.1.9","DownstreamStatus":401,"request_User-Agent":"curl/8.14.1"}\n'
  for i in 1 2 3; do printf '{"ClientHost":"127.0.0.1","DownstreamStatus":401,"request_User-Agent":"mediastack/doctor"}\n'; done
  printf '{"ClientHost":"203.0.113.7","DownstreamStatus":403}\n'; } > "$T/cr/traefik/access-log/access.log"
who_sees() { ( docker() { case "$*" in *"bouncers list"*) echo '[]' ;; esac; return 0; }
       crowdsec_live() { :; }; d_fail() { :; }; ok() { :; }; warn() { echo "WARN $*"; }; info() { echo "INFO $*"; }; host_pkg_installed() { return 0; }
       hub_enabled() { return 0; }; sudo() { case "$1" in test) return 0 ;; *) "$@" ;; esac; }
       env_get() { case "$1" in CONFIG_ROOT) echo "$T/cr" ;; esac; }
       crowdsec_doctor 2>&1 || true ) | grep -i 'refused' || true; }
out=$( ( docker() { case "$*" in *"bouncers list"*) echo '[]' ;; esac; return 0; }
       crowdsec_live() { :; }; d_fail() { echo "FAIL $1"; }; ok() { :; }; warn() { :; }; info() { :; }; host_pkg_installed() { return 0; }
       hub_enabled() { return 0; }; sudo() { case "$1" in test) return 0 ;; *) "$@" ;; esac; }
       env_get() { case "$1" in CONFIG_ROOT) echo "$T/cr" ;; esac; }
       crowdsec_doctor 2>&1 ) || echo "rc=$?" )
[[ "$out" == "FAIL crowdsec: Traefik is not registered with it" ]] || fail_ "no Traefik among its bouncers: said, the check goes on (it stopped on an unset variable): $out"; pass
out=$(who_sees)
[[ "$out" != *"all came from local"* ]] || fail_ "an outside visitor among them: not 'all local': $out"; pass
sed -i '$d' "$T/cr/traefik/access-log/access.log"
out=$(who_sees)
[[ "$out" == *"the last 1 refused requests all came from local addresses"* ]] || fail_ "the stack's own probes not counted as visitors: $out"; pass

echo "test-crowdsec: $checks checks passed"
