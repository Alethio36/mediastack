#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# answers-harness.sh — the questionnaire run in a sandbox, for test-answers.sh
# and check-forks.sh: what it may not run (sudo, docker, ...) logs its call
# and fails, Nord's and Cloudflare's APIs are stubs, the catalogue a fixture.
# Sourced after scripts/testhead.sh ($T): fresh gives a .env from
# .env.example, answers writes the file, filed and typed run the answers file
# and the questions (RC: the status; $T/out: what they said).
# what the questionnaire may not run: each logs its call and fails
mkdir -p "$T/bin"
for c in sudo docker useradd groupadd systemctl rsync mount; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\nexit 1\n' "$c" "$T" > "$T/bin/$c"; chmod +x "$T/bin/$c"
done
SHIMS=$T/bin:$PATH

render() { :; }
# NordVPN's and Cloudflare's APIs (through scurl): CFTOK is a live token for the zone example.com
scurl() {
    local in="$* "; printf '%s\n' "$*" >> "$T/curl.args"   # scurl's own arguments: it keeps the token off curl's (test-secrets)
    [[ -z "${CURL_DOWN:-}" ]] || return 7
    case "$*" in
        *nordvpn*)        echo '{"nordlynx_private_key":"KEY","username":"NORDUSER","password":"NORDPASS"}' ;;
        *tokens/verify*)  if [[ "$in" == *"Authorization: Bearer CFTOK "* ]]; then echo '{"success":true,"result":{"status":"active"}}'
                          else echo '{"success":false,"errors":[{"code":1000,"message":"Invalid API Token"}]}'; fi ;;
        *zones?name=example.com*) echo '{"success":true,"result":[{"id":"z1","name":"example.com","status":"active"}]}' ;;
        *zones?name=*)    echo '{"success":true,"result":[]}' ;;
    esac
}
# shellcheck disable=SC2034  # read by the sourced entrypoint's svc_* helpers
RENDERED_JSON='{"services":{
  "gluetun":     {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"VPN"}},
  "qbittorrent": {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"torrents"},"depends_on":{"gluetun":{}}},
  "deluge":      {"labels":{"mediastack.managed":"true","mediastack.desc":"torrents"},"depends_on":{"gluetun":{}}},
  "olivetin":    {"labels":{"mediastack.managed":"true","mediastack.desc":"web panel","mediastack.installer":"frontdoor-install"}},
  "sonarr":      {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"series","mediastack.logins":"arr"}},
  "radarr":      {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"films","mediastack.logins":"arr"}},
  "prowlarr":    {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"indexers","mediastack.logins":"arr"}},
  "kavita":      {"labels":{"mediastack.managed":"true","mediastack.desc":"books"}},
  "jellyfin":    {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"media"}},
  "meilisearch": {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"index"}},
  "jellysearch": {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"search"},"depends_on":{"meilisearch":{}}},
  "seerr":       {"labels":{"mediastack.managed":"true","mediastack.preset":"standard","mediastack.desc":"requests"}},
  "traefik":     {"labels":{"mediastack.managed":"true","mediastack.desc":"https","mediastack.conflicts":"npm"}},
  "npm":         {"labels":{"mediastack.managed":"true","mediastack.desc":"gui proxy","mediastack.conflicts":"traefik"}},
  "authentik":   {"labels":{"mediastack.managed":"true","mediastack.desc":"portal","mediastack.conflicts":"wizarr"}},
  "wizarr":      {"labels":{"mediastack.managed":"true","mediastack.desc":"invites","mediastack.conflicts":"authentik"}}}}'
svc_tab_build   # what a real render() does after rendering: the svc_* helpers read its table, not jq
STD=gluetun,jellyfin,jellysearch,meilisearch,prowlarr,qbittorrent,radarr,seerr,sonarr
: > "$T/fstab"

# a .env in its own directory, fresh from .env.example
fresh() { rm -rf "$T/w"; mkdir -p "$T/w/local/state"; cp .env.example "$T/w/.env"; }
# typed STDIN [ARGS] — the questionnaire asked; filed FILE STDIN [ARGS] — the answers file (no terminal unless Q_TERMINAL)
typed() { ( set -eE; trap on_err ERR; ENV_FILE=$T/w/.env STATE_DIR=$T/w/local/state LOCAL_DIR=$T/w/local FSTAB=$T/fstab PATH=$SHIMS
            printf '%b' "$1" | questionnaire_run "${@:2}" ) > "$T/out" 2>&1; RC=$?; return "$RC"; }
filed() { ( set -eE; trap on_err ERR; ENV_FILE=$T/w/.env STATE_DIR=$T/w/local/state LOCAL_DIR=$T/w/local FSTAB=$T/fstab PATH=$SHIMS
            printf '%b' "$2" | questionnaire_answers_run --answers "$1" -- "${@:3}" ) > "$T/out" 2>&1; RC=$?; return "$RC"; }
answers() { printf '%b' "$1" > "$T/a.env"; chmod 600 "$T/a.env"; }   # answers LINES — the file, 0600
masked() { sed -E 's/^([A-Z_]*(PASSWORD|MASTER_KEY))=.+/\1=<generated>/' "$1"; }
snapshot() { masked "$T/w/.env" > "$1.env"; cp -r "$T/w/local/state" "$1.state"; }
envv() { ENV_FILE=$T/w/.env env_get "$1"; }
problems() { grep -c '^  \* ' "$T/out" || true; }
has() { grep -qF -- "$1" "$T/out"; }
