#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-new-service.sh — `new-service` run whole (docs/design-new-service.md),
# the stack's own steps stubs, compose itself real (the folder it writes must
# render):
#   * refused before a question: a name that is no service name, a reserved
#     one, no terminal and no answers file, a service or a folder that exists
#   * the questions at a terminal (script(1)): a placeholder image and port 0
#     asked again; the answers become custom/services/<name>/ — compose.yml
#     on the contract (its user, folders, kinds, extra ports, VPN side, the
#     gate), env.tsv (a variable the app needs, a secret generated), README;
#     a description that cannot break out of its YAML string
#   * --answers: an answers file others can read refused (it can hold secrets);
#     unattended; a key left out takes its default and says so, one
#     with none stops naming the key; nobody (no address), the header and
#     login sign-in levels, a typed user id held to the host, a host folder
#     (refused for a system folder, a missing one, one of the stack's), the
#     Docker socket only past its warning
#   * reverted: compose cannot render it, its labels break the catalogue, a
#     port still colliding — the folder and its settings gone
#   * --from: a compose example translated — an app and its database (the
#     member renamed, the address naming it rewritten, one secret for both),
#     a tag variable's default, an env_file, extra and UDP ports, a volume
#     by its kind, a named volume into the config folder, tmpfs kept, a field
#     outside the buckets asked; refused examples (host networking,
#     privileged), every reason at once, nothing written
#
#   scripts/test-new-service.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status
command -v docker >/dev/null && sudo -n docker compose version >/dev/null 2>&1 || { echo "SKIP new-service: needs docker compose (the written folder is rendered by it)"; exit 0; }

export T
cat > "$T/ns.sh" <<'NS'
source "$LIB"
CUSTOM_DIR=$T/custom; DROPIN_DIR=$CUSTOM_DIR/compose.d; USER_SERVICES_DIR=$CUSTOM_DIR/services
rec() { echo "$*" >> "$T/calls"; }
load_env() { :; }; need_cmd() { :; }; repo_owned() { :; }
svc_exists() { [[ "$1" == jellyfin ]]; }
getent() { [[ "${2:-}" == "${TAKEN:-none}" ]] && return 0; command getent "$@"; }
sudo() {
    case "$*" in
        "docker manifest inspect "*) [[ "${*: -1}" != *private* ]] ;;
        # LIST_FORM: a Compose that keeps environment and depends_on as lists, as the test box's did (9 Dec 2026)
        # ENVFILE_FIELD: GitHub's runner's Compose (10 Dec 2026) — env_file left a field, its keys out of environment,
        # and environment a list; the stub makes that shape from whichever form this machine's Compose gives
        "docker compose "*) if [[ -n "${ENVFILE_FIELD:-}" ]]; then command sudo -n "$@" | jq --arg f "$T/ex/app.env" '.services.app.env_file = [{path: $f, required: true}]
                                | .services[].environment |= ((if type == "object" then to_entries | map(if .value == null then .key else "\(.key)=\(.value)" end) else . end)
                                    | map(select(startswith("APP_MODE=") | not)))'
            elif [[ -n "${LIST_FORM:-}" ]]; then command sudo -n "$@" | jq '.services[] |= ((.environment |= (if type == "object" then to_entries | map(if .value == null then .key else "\(.key)=\(.value)" end) else . end))
                                | (.depends_on |= (if type == "object" then keys else . end)))'; else command sudo -n "$@"; fi ;;
        "test -d "*) command test -d "${*: -1}" ;;
        *) echo "unexpected sudo $*" >&2; return 1 ;;
    esac
}
env_get() { case "$1" in COMPOSE_PROFILES) echo gluetun ;; STACK_DOMAIN) echo example.com ;; CONFIG_ROOT) echo "$T/cfg" ;; DATA_ROOT) echo "$T/data" ;; CACHE_ROOT|TRANSCODE_ROOT|BACKUP_ROOT) echo "$T/${1,,}" ;; *) sed -n "s/^$1=//p" "$T/env" ;; esac; }
env_set() { echo "$1=$2" >> "$T/env"; rec "env_set $1"; }
env_del() { sed -i "/^$1=/d" "$T/env"; rec "env_del $1"; }
nsdc() { { printf 'CONFIG_ROOT=%s\nDATA_ROOT=%s\nCACHE_ROOT=%s\nTRANSCODE_ROOT=%s\nMEDIA_GROUP_GID=13000\nTZ=Etc/UTC\n' "$T/cfg" "$T/data" "$T/cache_root" "$T/transcode_root"; cat "$T/env"; } > "$T/dcenv"
    command sudo -n docker compose --env-file "$T/dcenv" --project-directory "$T" -f "$USER_SERVICES_DIR/$1/compose.yml" "${@:2}" 2>/dev/null; }
compose_renders() { rec render; [[ -z "${RENDER_FAILS:-}" ]] && nsdc "$NSNAME" config >/dev/null; }
# the render cache as the real one keeps it: rendered once until emptied — and the overlay vpn_gen writes
# is what publishes a service's host ports, so a port check reads a render made after it (found live on the test box)
OVERLAY_GEN=0; RENDER_GEN=-1
render() { (( ${#RENDERED_JSON} )) && return 0
    RENDERED_JSON=$(nsdc "$NSNAME" --profile '*' config --format json); RENDER_GEN=$OVERLAY_GEN
    [[ -z "${BAD_LABEL:-}" ]] || RENDERED_JSON=$(jq --arg s "$NSNAME" '.services[$s].labels["mediastack.subdomian"] = "x"' <<<"$RENDERED_JSON"); }
vpn_gen() { rec vpn_gen; OVERLAY_GEN=$((OVERLAY_GEN + 1))
    [[ -z "${VPN_DIES:-}" || -e "$T/vpn-died" ]] || { touch "$T/vpn-died"; die "vpn: myapp carries no mediastack.subdomain label"; }; }
port_collisions() { render; (( RENDER_GEN == OVERLAY_GEN )) || rec "STALE port check"
    if [[ -n "${EXTRA_COLLIDES:-}" ]]; then echo "7359/udp: myapp and jellyfin"
    elif [[ -n "${COLLIDE:-}" ]] && { [[ -z "$(env_get "${NSSTEM}_PORT")" ]] || [[ -n "${STILL:-}" ]]; }; then echo "8080/tcp: qbittorrent and myapp"; fi; }
_configure_selfheal() { rec selfheal; }
own_folder_mark() { rec "mark $1 $2"; }
findmnt() { [[ "${*: -1}" == "$T/host/drive"* ]] && echo "$T/host/drive" || echo /; }   # host/drive: a mount of its own; the rest: the system disk
cmd_enable() { rec "enable $*"; }
wait_verdict() { rec "verdict $1"; }
svc_url() { echo "https://$1.example.com"; }
env_defaults_load
NSNAME=$1; NSSTEM=$(uvar "$1")
cmd_new_service "$@"
NS
reset() { rm -rf "${T:?}/custom" "$T/host"; : > "$T/calls"; : > "$T/env"; mkdir -p "$T/host/scans" "$T/host/drive/photos"; }
ns() { # ns ANSWERS NAME [ARGS...] — at a terminal, one answer a line (\n); rc in $rc, the screen in $T/out
    reset
    typed "$1" | env ${NSENV:-} LIB="$PWD/$lib" script -qec "bash $T/ns.sh ${*:2}" /dev/null 2>&1 | tr -d '\r' > "$T/out"; rc=${PIPESTATUS[1]}
}
na() { # na ANSWERS-FILE-TEXT NAME [ARGS...] — unattended (--answers), no terminal
    reset; rm -f "$T/ans"; ( umask 077; printf '%b' "$1" > "$T/ans" )
    env ${NSENV:-} LIB="$PWD/$lib" bash "$T/ns.sh" "${@:2}" --answers "$T/ans" < /dev/null > "$T/out" 2>&1; rc=$?
}
typed() { # typed ANSWERS — one line at a time, as a person types: readline (read -e) takes what is
    # waiting in the terminal when it starts, so a line queued ahead would never reach the plain read after it
    local l; while IFS= read -r l; do sleep 0.3; printf '%s\n' "$l"; done < <(printf "$1"); sleep 0.5
}
calls() { paste -sd'|' "$T/calls"; }
stale() { ! grep -q 'STALE port check' "$T/calls" || fail_ "the port check read a render made before vpn_gen wrote the overlay — its host ports unseen: $(calls)"; }
D=$T/custom/services/myapp; F=$D/compose.yml
has() { grep -qxF -- "$1" "$F"; }
# the answers of an ordinary app: an admin tool, outside the VPN, its config only, PUID
BASE='image=ghcr.io/me/app:1\ndesc=my app\naudience=admins\nport=8080\nsignin=own\nvpn=no\nports=\nkinds=\nfolders=\ndownloads=\nidentity=puid\nextras=no\n'

# ---- refused before any question ----
for n in My_App a.b traefik; do r=$(LIB="$PWD/$lib" bash "$T/ns.sh" "$n" < /dev/null 2>&1); [[ "$r" == *"lowercase letters, digits, dashes"* || "$r" == *"reserved by the stack"* ]] || fail_ "new-service '$n': refused, the rule said: $r"; pass; done
r=$(LIB="$PWD/$lib" bash "$T/ns.sh" myapp < /dev/null 2>&1); [[ "$r" == *"run it at a terminal, or give it --answers"* ]] || fail_ "new-service with no terminal, no answers file: refused: $r"; pass
na "$BASE" jellyfin; [[ $rc != 0 ]] && grep -q "A service 'jellyfin' already exists" "$T/out" && [[ ! -e "$T/custom" ]] || fail_ "new-service for a service that exists: refused, nothing written (rc=$rc)"; pass
reset; mkdir -p "$T/custom/compose.d"; echo keep > "$T/custom/compose.d/myapp.yml"
LIB="$PWD/$lib" bash "$T/ns.sh" myapp --answers /dev/null < /dev/null > "$T/out" 2>&1
[[ "$(cat "$T/custom/compose.d/myapp.yml")" == keep ]] && grep -q 'already exists — pick another name' "$T/out" || fail_ "an old custom/compose.d/<name>.yml: never overwritten: $(cat "$T/out")"; pass

# an answers file can hold secrets: one others can read is refused before anything is written, as configure's is
reset; printf '%b' "$BASE" > "$T/ans"; chmod 644 "$T/ans"
LIB="$PWD/$lib" bash "$T/ns.sh" myapp --answers "$T/ans" < /dev/null > "$T/out" 2>&1; rc=$?
[[ $rc != 0 && ! -e "$T/custom/services/myapp" ]] && grep -q 'can be read by others (644)' "$T/out" || fail_ "--answers readable by others: refused, nothing written (rc=$rc): $(cat "$T/out")"; pass

# ---- the questions at a terminal ----
# image (a placeholder first), description, audience, port (0 first), sign-in, VPN, other ports,
# config + where, cache, transcode, kinds, media, data, downloads, folders, socket, identity, uid,
# a variable it needs (a secret: Enter = generated), another (a value), none more, extras, start
ns 'CHANGEME/app\nghcr.io/me/app:1\nMy "best" app\nhousehold\n0\n8080\nown\ny\n7359/udp 6881/tcp\ny\n/config\nn\nn\ncomics:/comics:ro\nn\nn\n\n\nn\nuser\n\nAPI_TOKEN\n\nBASE_URL\nhttps://x.example\n\nn\ny\n' myapp
[[ $rc == 0 && -f "$F" ]] && grep -q "is not an image name (no placeholder)" "$T/out" && grep -q "'0' is not a port" "$T/out" \
    || fail_ "new-service: a placeholder image and port 0 asked again, then the folder (rc=$rc): $(tail -n 8 "$T/out")"; pass
has '    image: ghcr.io/me/app:1' && has '    profiles: ["myapp"]' && has '      mediastack.port: "8080"' && has '      mediastack.vpn: "true"' \
    && has '      mediastack.subdomain: "myapp"' && has '      mediastack.zone: "frontend"' && has '      mediastack.tier: "frontend"' && has '      mediastack.user_facing: "true"' \
    && has '      mediastack.auth: "gate"   # the portal first' && has '      mediastack.ports.extra: "7359/udp 6881/tcp"' \
    || fail_ "new-service: image, profile, port, VPN side, address, the household's shelf, the gate, extra ports in its labels: $(cat "$F")"; pass
has '    user: "${MYAPP_UID}:${MEDIA_GROUP_GID}"' && ! grep -q PUID "$F" && has '      - "${CONFIG_ROOT}/myapp:/config"' \
    && has '      - "${DATA_ROOT}/media/${MEDIA_DIR_COMICS:-comics}:/comics:ro"' && has '      mediastack.kinds: "comics:/comics:ro"' \
    || fail_ "new-service: identity user runs as its own user, a config folder, the comics read-only by their setting: $(cat "$F")"; pass
has '      mediastack.desc: "My \"best\" app"' || fail_ "new-service: a quote in the description stays inside its YAML string: $(grep desc "$F")"; pass
has '      API_TOKEN: "${MYAPP_API_TOKEN}"' && has '      BASE_URL: "${MYAPP_BASE_URL}"' && grep -q '^MYAPP_API_TOKEN	secret	' "$D/env.tsv" && grep -q '^MYAPP_BASE_URL	text	' "$D/env.tsv" \
    && grep -qE '^MYAPP_API_TOKEN=[A-Za-z0-9]{32}$' "$T/env" && grep -qx 'MYAPP_BASE_URL=https://x.example' "$T/env" && ! grep -q "$(sed -n 's/^MYAPP_API_TOKEN=//p' "$T/env")" "$T/out" \
    || fail_ "new-service: a variable it needs is a setting of its own (env.tsv), a secret generated and never shown, a value kept as typed: $(cat "$D/env.tsv") $(cat "$T/env")"; pass
[[ "$(calls)" == "env_set MYAPP_API_TOKEN|env_set MYAPP_BASE_URL|render|vpn_gen|selfheal|enable myapp|verdict myapp" ]] && grep -q 'URL: https://myapp.example.com   who opens it: household, signed in: own' "$T/out" \
    && grep -q '^- who opens it: household, signed in: own' "$D/README.md" \
    || fail_ "new-service: its settings stored, rendered, the overlay made, its UID allocated, enabled, waited for, said: $(calls)"; pass
# its wire.tsv (12b stage 4c): a file the reader takes, joining nothing yet, what it can join shown
out=$( fresh_rel() { REL_LOADED=0; WF_SERVICES=(); }; fresh_rel; wf_read myapp "$D/wire.tsv" 1 && echo "read need=${WF_NEED[myapp]} want=${WF_WANT[myapp]} offer=${WF_OFFER[myapp]}" ) 2>&1
[[ "$out" == "read need= want= offer=" ]] && grep -qx '#want	sign-in' "$D/wire.tsv" && grep -qx '#offer	download-client' "$D/wire.tsv" \
    || fail_ "new-service: its wire.tsv reads, joins nothing yet, shows what it can join: $out"; pass

# ---- --answers ----
na "$BASE" myapp
[[ $rc == 0 ]] && grep -q 'config=yes (not in the answers file: its default)' "$T/out" && grep -q 'config_target=/config (not in the answers file: its default)' "$T/out" \
    && has '      PUID: ${MYAPP_UID}' && has '      mediastack.tier: "admin"' && has '      mediastack.zone: "backend"' && ! grep -q 'ports.extra\|kinds' "$F" \
    || fail_ "--answers: a key left out takes its default, said; puid identity, an admin tool on the backend (rc=$rc): $(cat "$T/out")"; pass
stale; pass
na "${BASE/port=8080\\n/}" myapp; [[ $rc != 0 && ! -e "$D" ]] && grep -q "no answer for 'port'.*add port=… to the answers file" "$T/out" || fail_ "--answers: a key with no default left out stops, naming it (rc=$rc): $(cat "$T/out")"; pass
na "${BASE}vpn=maybe\n" myapp; [[ $rc != 0 ]] && grep -q "the answers file's vpn=maybe — want yes or no" "$T/out" || fail_ "--answers: a wrong value stops, naming the key: $(cat "$T/out")"; pass
na "$(printf '%s' "$BASE" | sed 's/vpn=no/vpn=yes/; s|ports=|ports=7359/udp 6881/tcp|')" myapp
[[ $rc == 0 ]] && grep -q "behind the VPN, its UDP ports (7359/udp) are not published: .* (its TCP ones, 6881/tcp, are)" "$T/out" && grep -q "Behind the VPN its UDP ports (7359/udp) are not published" "$D/README.md" \
    || fail_ "--answers: UDP ports behind the VPN — said they are not published (a UDP reply leaves by the tunnel), TCP ones are, in its README too: $(cat "$T/out")"; pass
na "$(printf '%s' "$BASE" | sed 's/vpn=no/vpn=yes/; s|ports=|ports=6881/tcp|')" myapp
[[ $rc == 0 ]] && ! grep -q "are not published" "$T/out" "$D/README.md" || fail_ "--answers: only TCP ports behind the VPN — nothing to say: $(cat "$T/out")"; pass
na "${BASE/audience=admins/audience=nobody}" myapp
[[ $rc == 0 ]] && has '      mediastack.hostport: "false"   # nobody opens it: no address, no card, no host port' && has '      mediastack.port: "8080"' && ! grep -q 'subdomain\|mediastack.auth\|tier' "$F" \
    || fail_ "--answers: nobody opens it — no address, no gate, no host port; its port for the apps that use it: $(cat "$F")"; pass
na "${BASE/signin=own/signin=header}header=X-Webauth-User\n" myapp
[[ $rc == 0 ]] && has '      mediastack.auth.header: "X-Webauth-User"   # past the portal, your username in it: the app trusts it' && grep -q 'reading the header X-Webauth-User' "$D/README.md" \
    || fail_ "--answers: the header level — its label, what to switch on in the app: $(cat "$F")"; pass
na "${BASE/signin=own/signin=login}login_user=boss\nlogin_password=\n" myapp
[[ $rc == 0 ]] && has '      mediastack.auth.login: "MYAPP_LOGIN_USER MYAPP_LOGIN_PASSWORD"   # past the portal, Traefik signs in with it' \
    && grep -qx 'MYAPP_LOGIN_USER=boss' "$T/env" && grep -qE '^MYAPP_LOGIN_PASSWORD=[A-Za-z0-9]{32}$' "$T/env" && grep -q '^MYAPP_LOGIN_PASSWORD	secret	' "$D/env.tsv" \
    || fail_ "--answers: the stored-login level — its label, the login in .env, its password generated: $(cat "$T/env")"; pass
na "${BASE/signin=own/signin=portal}" myapp; [[ $rc == 0 ]] && has '      mediastack.auth.ownlogin: "false"   # no login of its own: the portal only' || fail_ "--answers: the portal-only level: $(grep auth "$F")"; pass
na "${BASE/identity=puid/identity=none}" myapp; [[ $rc == 0 ]] && ! grep -q 'PUID\|user:' "$F" || fail_ "--answers: identity none — neither PUID nor user:: $(cat "$F")"; pass
na "${BASE}uid=13555\n" myapp; [[ $rc == 0 ]] && grep -qx 'MYAPP_UID=13555' "$T/env" || fail_ "--answers: a typed user id stored: $(cat "$T/env")"; pass
NSENV=TAKEN=13555 na "${BASE}uid=13555\n" myapp; [[ $rc != 0 && ! -e "$D" ]] && grep -q "uid=13555 — want generated, or a free id" "$T/out" || fail_ "--answers: a user id a host user or group holds: refused: $(cat "$T/out")"; pass
for f in /etc/ssl "$T/host/missing" "$T/cfg/x"; do
    na "${BASE/folders=/folders=$f:/x}" myapp
    [[ $rc != 0 && ! -e "$D" ]] && grep -q "folders=$f:/x — want existing folders, not the system's or the stack's" "$T/out" || fail_ "--answers: a host folder $f refused: $(cat "$T/out")"; pass
done
na "${BASE/folders=/folders=$T/host/scans:/scans:rw}socket=yes\nsocket_sure=yes\n" myapp
[[ $rc == 0 ]] && has "      - \"$T/host/scans:/scans\"" && has '      - "/var/run/docker.sock:/var/run/docker.sock"' && grep -q "Docker's socket gives the app root on this host" "$T/out" \
    || fail_ "--answers: a host folder of yours written (rw), the socket past its warning: $(cat "$F")"; pass
na "${BASE/folders=/folders=$T/host/drive/photos:/photos $T/host/scans:/scans}" myapp
[[ $rc == 0 && "$(calls)" == *"mark myapp $T/host/drive/photos"* && "$(calls)" != *"mark myapp $T/host/scans"* ]] && grep -q "photos is on a drive or share of its own: marked" "$D/README.md" \
    || fail_ "--answers: a folder on a mount of its own marked (up and the 5-minute check hold it), one on the system disk not: $(calls)"; pass
na "${BASE}socket=yes\n" myapp; [[ $rc == 0 ]] && ! grep -q docker.sock "$F" || fail_ "--answers: the socket asked for without socket_sure: not mounted: $(cat "$F")"; pass

# ---- reverted: compose cannot render it; its labels break the catalogue; a port that still collides ----
NSENV=RENDER_FAILS=1 na "${BASE}SETTING.API_KEY=k\n" myapp
[[ $rc != 0 && ! -e "$D" && "$(calls)" == "env_set MYAPP_API_KEY|render|env_del MYAPP_API_KEY" ]] && grep -q 'reverted' "$T/out" \
    || fail_ "compose cannot render it: the folder and its settings removed, no overlay made (rc=$rc): $(calls)"; pass
rm -f "$T/vpn-died"; NSENV=VPN_DIES=1 na "${BASE}SETTING.API_KEY=k\n" myapp
[[ $rc != 0 && ! -e "$D" ]] && ! grep -q MYAPP_API_KEY "$T/env" && [[ "$(calls)" == *"env_del MYAPP_API_KEY"* ]] && grep -q "new-service: reverted" "$T/out" \
    || fail_ "a later step that dies (vpn_gen refusing it, found live): the folder and its settings taken back, said (rc=$rc): $(calls) $(tail -n 2 "$T/out")"; pass
NSENV=BAD_LABEL=1 na "$BASE" myapp
[[ $rc != 0 && ! -e "$D" ]] && grep -q 'mediastack.subdomian is no label of the stack' "$T/out" || fail_ "a label outside the catalogue: reverted (rc=$rc): $(cat "$T/out")"; pass
NSENV=COLLIDE=1 na "${BASE}host_port=9090\n" myapp
[[ $rc == 0 && -f "$F" ]] && grep -qx 'MYAPP_PORT=9090' "$T/env" && grep -q 'a host port is already published: 8080/tcp: qbittorrent and myapp' "$T/out" \
    || fail_ "a host port already published: another taken, stored (rc=$rc): $(cat "$T/env") $(tail -n 3 "$T/out")"; pass
stale; pass
NSENV="COLLIDE=1 STILL=1" na "${BASE}host_port=9090\n" myapp
[[ $rc != 0 && ! -e "$D" ]] && ! grep -q MYAPP_PORT "$T/env" && [[ "$(calls)" == *"env_del MYAPP_PORT"*vpn_gen ]] && grep -q 'still colliding' "$T/out" \
    || fail_ "a port that still collides: the folder and the setting reverted, the overlay regenerated (rc=$rc): $(calls)"; pass
NSENV="COLLIDE=1" na "$BASE" myapp
[[ $rc != 0 && ! -e "$D" ]] && grep -q "its web page's host port 8080 is taken — reverted; add host_port=" "$T/out" || fail_ "--answers, the web port taken and no host_port: reverted, the key named: $(cat "$T/out")"; pass
NSENV="COLLIDE=1 EXTRA_COLLIDES=1" na "$BASE" myapp
[[ $rc != 0 && ! -e "$D" ]] && grep -q "an extra port collides: 7359/udp: myapp and jellyfin — reverted" "$T/out" || fail_ "an extra port taken: reverted at once, its mapping said: $(cat "$T/out")"; pass
na "${BASE}start=no\n" myapp
[[ $rc == 0 && "$(calls)" == "render|vpn_gen|selfheal" ]] && grep -q 'enable myapp      create its user' "$T/out" || fail_ "start declined: the next steps, nothing enabled: $(calls)"; pass

# ---- --from: an app and its database, from its docs ----
mkdir -p "$T/ex"; cat > "$T/ex/compose.yml" <<'Y'
services:
  app:
    image: lscr.io/linuxserver/myapp:${APP_TAG:-1.2}
    container_name: myapp
    env_file: [app.env]
    environment:
      - PUID=1000
      - PGID=1000
      - TZ=Europe/London
      - DB_HOST=db
      - DATABASE_URL=postgres://myapp:changeme@db:5432/myapp
      - DB_PASSWORD=changeme
      - BASE_URL=http://localhost:8080
    volumes:
      - ./config:/config
      - /path/to/comics:/comics
      - thumbs:/thumbs
      - type: tmpfs
        target: /run/scratch
    ports: ["8080:80", "8081:81", "7359:7359/udp"]
    depends_on: [db]
    restart: always
    init: true
  db:
    image: postgres:16
    environment:
      POSTGRES_PASSWORD: changeme
      POSTGRES_USER: ${DB_USER:?the database user}
    volumes: [dbdata:/var/lib/postgresql/data]
    shm_size: 128mb
    healthcheck: {test: ["CMD", "pg_isready"], interval: 10s}
volumes: {thumbs: {}, dbdata: {}}
Y
printf 'APP_MODE=production\n' > "$T/ex/app.env"
FROM="audience=household\nsignin=own\nvpn=no\nweb_port=80\nVOLUME./comics=kind comics\nSETTING.DB_USER=myapp\nKEEP.app.init=no\nextras=no\n"
na "$FROM" myapp --from "$T/ex/compose.yml"
[[ $rc == 0 && -f "$F" ]] || fail_ "--from: an app and its database translated (rc=$rc): $(cat "$T/out")"; pass
has '    image: lscr.io/linuxserver/myapp:1.2' && has '      mediastack.port: "80"' && has '      mediastack.ports.extra: "7359/udp 8081:81/tcp"' && grep -qx 'MYAPP_PORT=8080' "$T/env" \
    || fail_ "--from: the tag variable's default taken, its web port chosen, the rest extra (TCP and UDP): $(cat "$F")"; pass
has '      PUID: ${MYAPP_UID}' && ! grep -q 'Europe/London\|PUID: "1000"' "$F" && has '      APP_MODE: "production"' \
    || fail_ "--from: PUID, PGID, TZ the stack's own; an env_file's keys read: $(cat "$F")"; pass
has '  myapp-db:' && has '      DB_HOST: "myapp-db"' && has '      DATABASE_URL: "postgres://myapp:${MYAPP_DB_PASSWORD}@myapp-db:5432/myapp"' && has '      myapp-db:' && has '        condition: service_healthy' \
    && has '      mediastack.shard: "myapp"   # a member of myapp'"'"'s shard: backed up, updated and stopped with it' \
    || fail_ "--from: its database a member of its shard, renamed, the addresses naming it rewritten (the password inside one its setting): $(cat "$F")"; pass
has '      DB_PASSWORD: "${MYAPP_DB_PASSWORD}"' && has '      POSTGRES_PASSWORD: "${MYAPP_DB_PASSWORD}"' && has '      POSTGRES_USER: "${MYAPP_DB_USER:?the database user}"' \
    && grep -qE '^MYAPP_DB_PASSWORD=[A-Za-z0-9]{32}$' "$T/env" && grep -qx 'MYAPP_DB_USER=myapp' "$T/env" && ! grep -q changeme "$T/env" \
    || fail_ "--from: one placeholder secret, one generated setting for both; a required variable a setting of its own: $(cat "$T/env")"; pass
has '      - "${CONFIG_ROOT}/myapp:/config"' && has '      - "${DATA_ROOT}/media/${MEDIA_DIR_COMICS:-comics}:/comics"' && has '      - "${CONFIG_ROOT}/myapp/thumbs:/thumbs"' \
    && has '      - "${CONFIG_ROOT}/myapp/db:/var/lib/postgresql/data"' && has '    tmpfs: ["/run/scratch"]' && grep -qxE '    shm_size: "(128mb|134217728)"' "$F" && ! grep -q 'init:' "$F" \
    || fail_ "--from: config, a kind, named volumes into the config folder, tmpfs and shm_size kept, init left out as answered: $(cat "$F")"; pass
# shm_size is kept as Compose gives it: an older one writes bytes, a newer one (GitHub's runner, 10 Dec 2026) the example's "128mb" — both valid compose
grep -q 'BASE_URL = http://localhost:8080 was kept as written' "$D/README.md" && grep -q "its restart was replaced by the stack's own" "$D/README.md" \
    || fail_ "--from: the README says what was kept and replaced: $(cat "$D/README.md")"; pass
NSENV=ENVFILE_FIELD=1 na "$FROM" myapp --from "$T/ex/compose.yml"
[[ $rc == 0 ]] && has '      APP_MODE: "production"' || fail_ "--from: a Compose that leaves env_file a field — its keys read all the same (rc=$rc): $(grep -n APP_MODE "$F" || tail -n 3 "$T/out")"; pass
NSENV=LIST_FORM=1 na "$FROM" myapp --from "$T/ex/compose.yml"
[[ $rc == 0 ]] && has '      DB_HOST: "myapp-db"' && has '      POSTGRES_PASSWORD: "${MYAPP_DB_PASSWORD}"' && has '      myapp-db:' && has '        condition: service_healthy' && has '      PUID: ${MYAPP_UID}' \
    || fail_ "--from: environment and depends_on as lists (a newer Compose) read as maps (rc=$rc): $(tail -n 3 "$T/out")"; pass
na "${FROM/web_port=80\\n/}" myapp --from "$T/ex/compose.yml"; [[ $rc == 0 ]] && has '      mediastack.port: "80"' && grep -q 'web_port=80 (not in the answers file: its default)' "$T/out" \
    || fail_ "--from: several TCP ports, the first its web page by default, said: $(cat "$T/out")"; pass
na "${FROM/SETTING.DB_USER=myapp\\n/}" myapp --from "$T/ex/compose.yml"; [[ $rc != 0 && ! -e "$D" ]] && grep -q "no answer for 'SETTING.DB_USER'" "$T/out" \
    || fail_ "--from: a required variable without an answer stops: $(cat "$T/out")"; pass

# ---- --from: refused examples ----
cat > "$T/ex/bad.yml" <<'Y'
services:
  a: {image: x/a:1, network_mode: host}
  b: {image: x/b:1, privileged: true}
Y
na "$FROM" myapp --from "$T/ex/bad.yml"
[[ $rc != 0 && ! -e "$T/custom/services" ]] && grep -q 'a: network_mode: host — host networking bypasses' "$T/out" && grep -q 'b: privileged — it gets the whole host' "$T/out" \
    || fail_ "--from: host networking and privileged refused, both said, nothing written (rc=$rc): $(cat "$T/out")"; pass
printf 'services:\n  a: {build: ., ports: ["80:80"]}\n' > "$T/ex/build.yml"
na "$FROM" myapp --from "$T/ex/build.yml"; [[ $rc != 0 ]] && grep -q 'a: build: — there is no image to pull' "$T/out" || fail_ "--from: a local build refused: $(cat "$T/out")"; pass
printf 'services:\n  a: {image: "x/a:${TAG}", ports: ["80:80"]}\n' > "$T/ex/tag.yml"
na "${FROM}IMAGE.a=x/a:2\n" myapp --from "$T/ex/tag.yml"; [[ $rc == 0 ]] && has '    image: x/a:2' || fail_ "--from: an image naming a variable with no default: asked: $(cat "$T/out")"; pass

echo "OK new-service: $checks checks"
