#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-new-service.sh — `new-service`, run whole at a terminal (script(1)),
# the stack's own steps stubs (scripts/coverage.sh found it run by no test,
# Dec 2026):
#   * refused before a question: a name that is no service name, no
#     terminal, a service that already exists
#   * the questions: a placeholder image or a port out of range asked again;
#     the answers become custom/compose.d/<name>.yml on the toggle model —
#     its image, port, VPN side, folders, the identity the image takes, a
#     description that cannot break out of its YAML string
#   * a scaffold compose cannot render is removed (and the overlay with it):
#     nothing left to break the next render
#   * a host port already published: another asked; one that still collides
#     reverts the file and the setting
#   * then enabled and started, or the next steps said when declined
#
#   scripts/test-new-service.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

export T
cat > "$T/ns.sh" <<'NS'
source "$LIB"
CUSTOM_DIR=$T/custom; DROPIN_DIR=$CUSTOM_DIR/compose.d
rec() { echo "$*" >> "$T/calls"; }
load_env() { :; }; need_cmd() { :; }; repo_owned() { :; }; explain() { :; }
svc_exists() { [[ "$1" == jellyfin ]]; }
sudo() { [[ "$*" == "docker manifest inspect "* ]] && [[ "${*: -1}" != *private* ]]; }
env_get() { case "$1" in COMPOSE_PROFILES) echo gluetun ;; STACK_DOMAIN) echo example.com ;; *) sed -n "s/^$1=//p" "$T/env" ;; esac; }
env_or_note() { echo example.com; }
env_set() { echo "$1=$2" >> "$T/env"; rec "env_set $1=$2"; }
env_del() { sed -i "/^$1=/d" "$T/env"; rec "env_del $1"; }
compose_renders() { rec render; [[ -z "${RENDER_FAILS:-}" ]]; }
vpn_gen() { rec vpn_gen; }
port_collisions() { if [[ -n "${COLLIDE:-}" ]] && { [[ -z "$(env_get MYAPP_PORT)" ]] || [[ -n "${STILL:-}" ]]; }; then echo "8080 (qbittorrent)"; fi; }
_configure_selfheal() { rec selfheal; }
cmd_enable() { rec "enable $*"; }
wait_verdict() { rec "verdict $1"; }
svc_url() { echo "https://$1.example.com"; }
cmd_new_service "$@"
NS
ns() { # ns ANSWERS NAME [VAR=VALUE...] — answers one a line (\n); rc in $rc, the screen in $T/out, the file in $T/f
    rm -rf "${T:?}/custom"; : > "$T/calls"; : > "$T/env"
    typed "$1" | env "${@:3}" LIB="$PWD/$lib" script -qec "bash $T/ns.sh $2" /dev/null 2>&1 | tr -d '\r' > "$T/out"; rc=${PIPESTATUS[1]}
}
typed() { # typed ANSWERS — one line at a time, as a person types: readline (read -e) takes what is
    # waiting in the terminal when it starts, so a line queued ahead would never reach the plain read after it
    local l; while IFS= read -r l; do sleep 0.3; printf '%s\n' "$l"; done < <(printf "$1"); sleep 0.5
}
calls() { paste -sd'|' "$T/calls"; }
F=$T/custom/compose.d/myapp.yml

# ---- refused before any question ----
for n in My_App "-x"; do r=$(LIB="$PWD/$lib" bash "$T/ns.sh" "$n" < /dev/null 2>&1); [[ "$r" == *"lowercase letters, digits, dashes"* ]] || fail_ "new-service '$n': refused, the rule said: $r"; pass; done
r=$(LIB="$PWD/$lib" bash "$T/ns.sh" myapp < /dev/null 2>&1); [[ "$r" == *"run it at a terminal"* ]] || fail_ "new-service with no terminal: refused: $r"; pass
ns '' jellyfin; [[ $rc != 0 ]] && grep -q "A service 'jellyfin' already exists" "$T/out" && [[ ! -e "$T/custom" ]] || fail_ "new-service for a service that exists: refused, nothing written (rc=$rc)"; pass

# ---- the questions, the file, enabled and started ----
# image (a placeholder first), port (0 first), host, description, VPN, config folder, data, identity, start
ns 'CHANGEME/app\nghcr.io/me/app:1\n0\n8080\n\nMy "best" app\ny\n\n3\n2\n\n' myapp
[[ $rc == 0 && -f "$F" ]] && grep -q 'that is a placeholder' "$T/out" && grep -q 'a port is a number 1-65535' "$T/out" \
    || fail_ "new-service: a placeholder image and port 0 asked again, then the file (rc=$rc): $(tail -n 5 "$T/out")"; pass
grep -qx '    image: ghcr.io/me/app:1' "$F" && grep -qx '    profiles: \["myapp"\]' "$F" && grep -qx '      mediastack.port: "8080"' "$F" \
    && grep -qx '      mediastack.vpn: "true"' "$F" && grep -qx '      mediastack.subdomain: "myapp"' "$F" \
    || fail_ "new-service: image, profile, port, VPN side and hostname in its labels: $(cat "$F")"; pass
grep -qxF '    user: "${MYAPP_UID}:${MEDIA_GROUP_GID}"' "$F" && ! grep -q PUID "$F" && grep -qxF '      - ${CONFIG_ROOT}/myapp:/config' "$F" && grep -qxF '      - ${DATA_ROOT}:/data' "$F" \
    || fail_ "new-service: identity 2 runs as its own user, a config folder, the whole data tree for acquisition: $(cat "$F")"; pass
grep -qxF '      mediastack.desc: "My \"best\" app"' "$F" || fail_ "new-service: a quote in the description stays inside its YAML string: $(grep desc "$F")"; pass
[[ "$(calls)" == "render|vpn_gen|selfheal|enable myapp|verdict myapp" ]] && grep -q 'URL: https://myapp.example.com' "$T/out" \
    || fail_ "new-service: rendered, the overlay made, its UID allocated, enabled, waited for: $(calls)"; pass
ns 'img:1\n8080\n\n\nn\nn\n2\n1\nn\n' myapp
[[ $rc == 0 && "$(calls)" == "render|vpn_gen|selfheal" ]] && grep -q 'enable myapp      create its user' "$T/out" \
    && grep -qxF '      - PUID=${MYAPP_UID}' "$F" && grep -qxF '      - ${DATA_ROOT}/media:/data/media:ro' "$F" && ! grep -q '/config$' "$F" \
    || fail_ "new-service, start declined: the next steps, nothing enabled; PUID identity, the library read-only, no config folder (rc=$rc): $(calls)"; pass

# ---- reverted: a scaffold compose cannot render; a port that still collides ----
ns 'img:1\n8080\n\n\nn\nn\n1\n1\n' myapp RENDER_FAILS=1
[[ $rc != 0 && ! -e "$F" && "$(calls)" == render ]] && grep -q 'reverted' "$T/out" || fail_ "a scaffold compose cannot render: the file removed, no overlay made (rc=$rc): $(calls)"; pass
ns 'img:1\n8080\n\n\nn\nn\n1\n1\n9090\n\n' myapp COLLIDE=1
[[ $rc == 0 && -f "$F" ]] && grep -qx 'MYAPP_PORT=9090' "$T/env" && grep -q 'host port 8080 is already published: 8080 (qbittorrent)' "$T/out" \
    || fail_ "a host port already published: another asked, stored (rc=$rc): $(cat "$T/env") $(tail -n 3 "$T/out")"; pass
ns 'img:1\n8080\n\n\nn\nn\n1\n1\n9090\n' myapp COLLIDE=1 STILL=1
[[ $rc != 0 && ! -e "$F" ]] && ! grep -q MYAPP_PORT "$T/env" && [[ "$(calls)" == *"env_del MYAPP_PORT"*vpn_gen ]] && grep -q 'still colliding' "$T/out" \
    || fail_ "a port that still collides: the file and the setting reverted, the overlay regenerated (rc=$rc): $(calls)"; pass
mkdir -p "$T/custom/compose.d"; echo keep > "$F"; typed 'img:1\n8080\n\n\nn\nn\n1\n1\n' | LIB="$PWD/$lib" script -qec "bash $T/ns.sh myapp" /dev/null > "$T/out" 2>&1
[[ "$(cat "$F")" == keep ]] && grep -q 'already exists — pick another name' "$T/out" || fail_ "a file already at custom/compose.d/<name>.yml: never overwritten: $(cat "$F")"; pass

echo "OK new-service: $checks checks"
