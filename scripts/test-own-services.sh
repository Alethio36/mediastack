#!/usr/bin/env bash
# test-own-services.sh — the contract a service of yours keeps (docs/design-new-service.md,
# 12a.9): the label catalogue, kinds of your own, service folders, extra
# ports and the sign-in levels a label declares. Each check guards a way a
# service of yours would fail quietly, or open a door:
#   * the catalogue: every value type read right — a port list with UDP and a
#     mapped host side, kinds, a header's name; an unknown label is a typo,
#     said by name, and a value of the wrong type said with what is wanted
#   * kinds of your own: added beside the stack's, never over one; a setting
#     declared nowhere, a download folder taken, a bad column — each refused
#   * a folder of yours: its compose file read with the old single files; its
#     settings in .env's schema; no code in it (root would run it); its
#     settings prefixed with its name; the folder named after its service
#   * extra ports: each published with its protocol, the host side mapped
#     when asked
#   * the sign-in levels: a stored login puts Traefik's copy past the gate; a
#     header strips the client's copy first and has the gate set it — the
#     portal's own header or one authentik is told to add; without a portal,
#     nobody is signed in by it
#
#   scripts/test-own-services.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

err() { local o; o=$( ("$@") </dev/null 2>&1 ) && { echo "PASSED $o"; return 0; }; printf '%s\n' "$o"; }

# ---- the catalogue ----
for c in "ports%7359/udp 8920/tcp" "ports%1901:1900/udp" "kinds%books:/books:ro comics movies:/films" "header%Remote-User" \
         "settings%MYAPP_USER MYAPP_PASSWORD" "enum:gate|native%gate" "bool%false" "regex%level=(error|fatal)" "names%notify crowdsec"; do
    label_value_ok "${c%%\%*}" "${c#*%}" || fail_ "a good value refused: ${c%%\%*} '${c#*%}'"
done; pass
for c in "ports%7359" "ports%70000/udp" "ports%1900/sctp" "ports%99999:1900/udp" "kinds%Books" "kinds%books:books" "header%Remote User" \
         "settings%myapp_user" "enum:gate|native%open" "bool%yes" "regex%(" "port%0" "true%false"; do
    label_value_ok "${c%%\%*}" "${c#*%}" && fail_ "a bad value taken: ${c%%\%*} '${c#*%}'"
done; pass
rc=0; label_value_ok nonesuch x || rc=$?
(( rc == 2 )) || fail_ "a type the catalogue names and the code does not know is a bug (rc 2), not a no"; pass
out=$(printf 'mediastack.subdomian\tmyapp\nmediastack.vpn\tyes\nmediastack.port\t8080\nother.label\tx\n' | label_problems custom/services/myapp/compose.yml)
[[ "$out" == *"mediastack.subdomian is no label of the stack (lib/labels.tsv) — a typo?"* && "$out" == *"mediastack.vpn: \"yes\" — want bool"* \
    && "$out" != *mediastack.port* && "$out" != *other.label* ]] || fail_ "a typo and a wrong value said, by name; a good one and another's label left alone: $out"; pass
scripts/labels-doc.sh --check || fail_ "the docs' label table is the catalogue's"; pass

# ---- kinds of your own ----
mkdir -p "$T/custom"; KINDS_USER_FILE=$T/custom/kinds.tsv
printf 'games\tMEDIA_DIR_GAMES\tgames\tno\n' > "$KINDS_USER_FILE"
# shellcheck disable=SC2034  # read by kind_dir and kinds_problems
ENV_DEFAULT[MEDIA_DIR_GAMES]=games
[[ -z "$(kinds_problems)" && "$(kinds | tail -1)" == games && "$(kind_field games 3)" == games && "$(kind_dir games)" == games ]] \
    || fail_ "a kind of yours: read after the stack's, its folder its setting's: $(kinds_problems)"; pass
printf 'books\tMEDIA_DIR_BOOKS\t-\tno\nroms\tMEDIA_DIR_ROMS\tgames\tmaybe\nPics\tmedia_dir\tmovies\tno\nx\ty\n' > "$KINDS_USER_FILE"
out=$(kinds_problems)
for want in "custom/kinds.tsv:1: books is the stack's kind already" "custom/kinds.tsv:2: its setting MEDIA_DIR_ROMS is declared nowhere" \
    "custom/kinds.tsv:2: its video column says 'maybe'" "custom/kinds.tsv:3: 'Pics' is not a kind's name" "custom/kinds.tsv:3: 'media_dir' is not a setting's name" \
    "custom/kinds.tsv:3: the download folder movies is movies's already" "custom/kinds.tsv:4: four TAB-separated columns"; do
    [[ "$out" == *"$want"* ]] || fail_ "refused, with its line: '$want' — got:"$'\n'"$out"
done; pass
out=$(err kinds_require); [[ "$out" == *"custom/kinds.tsv has 8 problem(s) — nothing was used from it"* ]] || fail_ "a kinds file with problems stops the run: $out"; pass
rm -f "$KINDS_USER_FILE"

# ---- a folder of yours ----
USER_SERVICES_DIR=$T/custom/services; DROPIN_DIR=$T/custom/compose.d
mkdir -p "$USER_SERVICES_DIR/myapp" "$DROPIN_DIR"
printf 'services:\n  myapp:\n    image: x\n  myapp-db:\n    image: y\n' > "$USER_SERVICES_DIR/myapp/compose.yml"
printf 'services:\n  oldapp:\n    image: z\n' > "$DROPIN_DIR/oldapp.yml"
printf 'MYAPP_DB_PASSWORD\tsecret\tok\tscript\t-\t-\tits database password\n' > "$USER_SERVICES_DIR/myapp/env.tsv"
[[ "$(dropin_files | sed "s|$T/||" | paste -sd' ')" == "custom/services/myapp/compose.yml custom/compose.d/oldapp.yml" ]] \
    || fail_ "your services' files: each folder's, then the old single files: $(dropin_files)"; pass
[[ "$(svc_dir myapp)" == "$USER_SERVICES_DIR/myapp" && "$(svc_dir radarr)" == "$SCRIPT_DIR/services/radarr" && -z "$(svc_dir nonesuch)" ]] \
    || fail_ "a service's folder: shipped, else yours, else none"; pass
[[ -z "$(user_service_problems)" ]] || fail_ "a folder that keeps the rules: no problem: $(user_service_problems)"; pass
ENV_SCHEMA_TEXT=""; env_schema_load
grep -q '^MYAPP_DB_PASSWORD	secret' <<<"$ENV_SCHEMA_TEXT" || fail_ "a folder's env.tsv is in .env's schema: its settings checked, its secrets known"; pass
mkdir -p "$USER_SERVICES_DIR/Bad App" "$USER_SERVICES_DIR/other"
touch "$USER_SERVICES_DIR/myapp/hook.sh"
printf 'DB_PASSWORD\tsecret\tok\tscript\t-\t-\tx\n' >> "$USER_SERVICES_DIR/myapp/env.tsv"
printf 'services:\n  something:\n    image: x\n' > "$USER_SERVICES_DIR/other/compose.yml"
out=$(user_service_problems)
for want in "custom/services/myapp: hook.sh — no code in a folder of yours" "custom/services/myapp/env.tsv: DB_PASSWORD — a setting of yours starts with MYAPP_" \
    "custom/services/Bad App: a folder's name is its service's" "custom/services/Bad App: no compose.yml" "custom/services/other: its compose.yml has no service 'other'"; do
    [[ "$out" == *"$want"* ]] || fail_ "a folder breaking a rule: '$want' — got:"$'\n'"$out"
done; pass
out=$(err dropins_check)
[[ "$out" == *"your services' folders break their rules — nothing was started"* ]] || fail_ "a folder breaking a rule stops the run: $out"; pass
rm -rf "$USER_SERVICES_DIR" "$DROPIN_DIR"; ENV_SCHEMA_TEXT=""

# ---- extra ports ----
[[ "$(vpn_extra_port_lines "7359/udp 1901:1900/udp 6881/tcp")" == '      - "7359:7359/udp"
      - "1901:1900/udp"
      - "6881:6881/tcp"' ]] || fail_ "extra ports published with their protocol, a mapped host side kept: $(vpn_extra_port_lines "7359/udp 1901:1900/udp 6881/tcp")"; pass

# ---- the sign-in levels ----
STACK_DOMAIN_T=example.com; env_get() { case "$1" in STACK_DOMAIN) echo "$STACK_DOMAIN_T" ;; MYAPP_USER) echo admin ;; MYAPP_PASSWORD) echo 's3cret' ;; *) echo "" ;; esac; }
mw() { edge_route_labels myapp myapp 8080 MYAPP gate "" "" "" "$1" "$2" | awk -F'\t' '$1 ~ /middlewares$/ { print $2 }'; }
[[ "$(mw "" MYAPP_USER\ MYAPP_PASSWORD)" == "mediastack-gate@file,myapp-login@file" ]] || fail_ "a stored login: the gate, then Traefik's copy of the login"; pass
[[ "$(mw Remote-User "")" == "myapp-strip@file,myapp-gate@file" ]] || fail_ "a header: the client's copy gone first, then the gate sets it"; pass
[[ "$(mw "" "")" == "mediastack-gate@file" ]] || fail_ "the gate alone, as before"; pass
# shellcheck disable=SC2034  # the render cache, read by edge_generic_middlewares
RENDERED_JSON=$(jq -n '{services: {myapp: {labels: {"mediastack.auth.header": "Remote-User", "mediastack.auth.login": "MYAPP_USER MYAPP_PASSWORD"}}, plain: {labels: {}}}}')
render() { :; }; svc_enabled() { :; }; gate_planned() { :; }
out=$( signin_is() { [[ "$1" == authentik ]]; }; edge_generic_middlewares )
[[ "$out" == *"myapp-login:"*"Authorization: \"Basic $(printf 'admin:s3cret' | base64 -w0)\""* ]] || fail_ "the stored login, from its two settings: $out"; pass
[[ "$out" == *$'myapp-strip:\n      headers:\n        customRequestHeaders:\n          Remote-User: ""'* ]] || fail_ "the client's copy of the header stripped: $out"; pass
[[ "$out" == *"myapp-gate:"*"forwardAuth:"*"- X-authentik-username"*"- Remote-User"* && "$out" != *plain* ]] || fail_ "its gate copies the header from authentik's answer; a service without the labels gets nothing: $out"; pass
RENDERED_JSON=$(jq -n '{services: {myapp: {labels: {"mediastack.auth.header": "X-authentik-username"}}}}')
out=$( signin_is() { [[ "$1" == authentik ]]; }; edge_generic_middlewares )
[[ "$(grep -c 'X-authentik-username' <<<"$out")" == 2 ]] || fail_ "the portal's own header: stripped once, copied once (never twice): $out"; pass
# shellcheck disable=SC2034  # the render cache, read by edge_generic_middlewares
out=$( signin_is() { return 1; }; gate_planned() { return 1; }; RENDERED_JSON=$(jq -n '{services: {myapp: {labels: {"mediastack.auth.header": "Remote-User", "mediastack.auth.login": "MYAPP_USER MYAPP_PASSWORD"}}}}'); edge_generic_middlewares )
[[ "$out" == *"myapp-gate:"*'X-Mediastack-Gate: "off"'* && "$out" == *'X-Mediastack-Login: "own"'* && "$out" != *forwardAuth* && "$out" != *Basic* ]] \
    || fail_ "no portal: nobody signed in by the header, no stored login sent: $out"; pass

# ---- the port audit: one port bound on 127.0.0.1 and on every address clashes (a header-signed app's local bind beside Traefik's) ----
# shellcheck disable=SC2034  # the render's cache, read by port_collisions
RENDERED_JSON=$(jq -n '{services: {
    traefik: {ports: [{published: "80", target: 80, protocol: "tcp"}]},
    whoami:  {ports: [{host_ip: "127.0.0.1", published: "80", target: 80, protocol: "tcp"}]},
    dns:     {ports: [{host_ip: "127.0.0.1", published: "53", target: 53, protocol: "udp"}]},
    dns2:    {ports: [{host_ip: "192.168.1.5", published: "53", target: 53, protocol: "udp"}, {published: "53", target: 53, protocol: "tcp"}]}}}')
out=$(port_collisions ",traefik,whoami,dns,dns2,")
[[ "$out" == "80/tcp: traefik and whoami" ]] || fail_ "the port audit: 127.0.0.1:80 beside :80 clashes; two addresses of their own, or two protocols, do not: $out"; pass

# ---- doctor: services of yours held to the catalogue and the edge's combinations ----
CUSTOM_DIR=$T/custom; USER_SERVICES_DIR=$CUSTOM_DIR/services; DROPIN_DIR=$CUSTOM_DIR/compose.d
mkdir -p "$USER_SERVICES_DIR/myapp" "$DROPIN_DIR"
printf 'services:\n  myapp:\n    image: x\n  myapp-db:   # its database\n    image: y\n' > "$USER_SERVICES_DIR/myapp/compose.yml"
printf 'services:\n  old:\n    image: z\n' > "$DROPIN_DIR/old.yml"
# shellcheck disable=SC2034  # the render's cache, read by the code under test
RENDERED_JSON=$(jq -n '{services: {
    myapp: {labels: {"mediastack.managed": "true", "mediastack.subdomian": "x", "mediastack.subdomain": "myapp", "mediastack.auth.header": "Remote-User", "mediastack.port": "0"}},
    "myapp-db": {labels: {"mediastack.managed": "true", "mediastack.shard": "myapp"}},
    old: {labels: {"mediastack.managed": "true", "mediastack.subdomain": "old", "mediastack.auth": "native"}},
    radarr: {labels: {"mediastack.subdomian": "shipped, not yours"}}}}')
out=$(own_service_problems)
[[ "$out" == *"myapp: mediastack.subdomian is no label of the stack"* && "$out" == *'myapp: mediastack.port: "0" — want port'* \
   && "$out" == *"myapp: mediastack.auth.header and .login need mediastack.auth: \"gate\""* && "$out" == *"myapp: an address (mediastack.subdomain) with neither the portal"* \
   && "$out" == *"myapp-db: mediastack.managed and mediastack.shard together"* && "$out" != *old* && "$out" != *radarr* && $(wc -l <<<"$out") == 5 ]] \
    || fail_ "doctor: a typo, a wrong value, a header without the gate, an address open to all, a member managed — each said; a sound one and a shipped one not: $out"; pass
out=$(D_FAILS=0; _doctor_own 2>&1; echo "fails=$D_FAILS")
[[ "$out" == *"fails=5"* && "$out" == *"custom/compose.d/old.yml still works"*"mkdir custom/services/old && mv custom/compose.d/old.yml custom/services/old/compose.yml"* ]] || fail_ "doctor: five problems failed, the old single file named with the move: $out"; pass

echo "test-own-services: $checks checks passed"
