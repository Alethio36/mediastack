#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced entrypoint
# test-render-cache.sh — `docker compose config` runs once per command, not
# once per helper call (render's CACHING SEMANTICS, mediastack.sh):
#   * arr_instances renders in its own scope, so its $(svc_label) per service
#     reuses that render — called inside a $( ) itself, it still renders once
#   * trash_instances (both arr types) renders once
#   * a caller that rendered first passes its render down: no render at all
#   * credentials renders once for its whole listing (11 times, found live)
# Found live (Oct 2026): trash-sync rendered ~150 times, two silent minutes
# before its first line. Sources the real entrypoint (minus main "$@"); DC is
# a stub that counts renders.
#
#   scripts/test-render-cache.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

lib=$(mktemp .test-render-cache.XXXXXX)
T=$(mktemp -d)
trap 'rm -rf "$lib" "$T"' EXIT
sed '$d' mediastack.sh > "$lib"
# shellcheck disable=SC1090
source "$lib"
set +e +E; trap - ERR

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

user_compose_files() { USER_FILES=(); }
env_get() { [[ "$1" == COMPOSE_PROFILES ]] && echo "sonarr,sonarr-anime,radarr,jellyfin"; }
DC() { # the one render: counted
    [[ " $* " == *" config "* ]] || return 0
    echo x >> "$T/renders"
    cat <<'JSON'
{"services":{
 "sonarr":{"labels":{"mediastack.managed":"true","mediastack.arrtype":"sonarr"}},
 "sonarr-anime":{"labels":{"mediastack.managed":"true","mediastack.arrtype":"sonarr"}},
 "radarr":{"labels":{"mediastack.managed":"true","mediastack.arrtype":"radarr"}},
 "radarr-4k":{"labels":{"mediastack.managed":"true","mediastack.arrtype":"radarr"}},
 "jellyfin":{"labels":{"mediastack.managed":"true"}}}}
JSON
}
renders() { [[ -e "$T/renders" ]] && wc -l < "$T/renders" || echo 0; }
fresh() { RENDERED_JSON=""; rm -f "$T/renders"; }

fresh; out=$(arr_instances sonarr)
[[ "$out" == $'sonarr\nsonarr-anime' ]] || fail_ "arr_instances sonarr: wrong instances ($out)"; pass
(( $(renders) == 1 )) || fail_ "arr_instances inside a \$( ): $(renders) renders, expected 1"; pass

fresh; out=$(trash_instances)
[[ "$out" == $'sonarr\nsonarr-anime\nradarr' ]] || fail_ "trash_instances: only enabled arrs, sonarr first ($out)"; pass
(( $(renders) == 1 )) || fail_ "trash_instances: $(renders) renders, expected 1"; pass

fresh; render; out=$(trash_instances); out=$(trash_instances)
(( $(renders) == 1 )) || fail_ "a caller that rendered first: $(renders) renders, expected its own 1"; pass

# credentials: a $(svc_url) per row and $(arr_instances), each a subshell —
# found live (Nov 2026): 11 renders for one listing
load_env() { :; }
env_or_note() { echo x; }
signin_is() { [[ "$1" == authentik ]]; }
svc_enabled() { return 0; }
arr_key() { echo key; }; bazarr_key() { echo key; }
fresh; cmd_credentials > /dev/null 2>&1
(( $(renders) == 1 )) || fail_ "credentials: $(renders) renders, expected 1 (it renders in its own scope first)"; pass


# the Compose floor is the one test-render proved (29 Nov 2026): install said
# 2.24.0 and only warned, and 2.24.0-2.24.5 cannot render the stack at all
for v in 2.24.5 v2.24.5 2.29.0 2.9.0; do [[ -n "$(compose_unsupported "$v")" ]] || fail_ "compose $v is refused"; pass; done
for v in 2.24.6 v2.24.6 2.29.1 2.29.7 2.40.0 5.8.1; do [[ -z "$(compose_unsupported "$v")" ]] || fail_ "compose $v is accepted: $(compose_unsupported "$v")"; pass; done
# a render that fails on an unsupported compose names the compose, not .env
compose_unsupported() { echo "compose 2.24.5 is older than $COMPOSE_MIN, the oldest the stack renders on"; }
DC() { echo "services.x conflicts with imported resource" >&2; return 1; }
out=$( (RENDERED_JSON=""; render) 2>&1 ) && fail_ "a failed render dies"
[[ "$out" == *"could not render the config: compose 2.24.5 is older than 2.24.6"* && "$out" == *"--only-upgrade docker-compose-plugin"* ]] \
    || fail_ "a failed render on an old compose names it: $out"; pass
compose_unsupported() { :; }
out=$( (RENDERED_JSON=""; render) 2>&1 ) && fail_ "a failed render dies"
[[ "$out" == *"Check .env syntax"* && "$out" != *"older than"* ]] || fail_ "a failed render on a good compose points at the files: $out"; pass
# the jq floor: 1.6's -e passes an empty answer (Debian 12, Ubuntu 22.04)
for v in jq-1.6 jq-1.6-159-gcff5336 jq-1.5; do [[ -n "$(jq_unsupported "$v")" ]] || fail_ "$v is refused"; pass; done
for v in jq-1.7 jq-1.7.1 jq-1.8.1; do [[ -z "$(jq_unsupported "$v")" ]] || fail_ "$v is accepted: $(jq_unsupported "$v")"; pass; done
[[ "$(echo | jq -e . >/dev/null 2>&1; echo $?)" != 0 ]] || fail_ "this jq passes an empty answer: the floor is wrong"; pass
declare -f main | grep -F 'why=$(jq_unsupported)' >/dev/null && declare -f cmd_install | grep -F 'jqwhy=$(jq_unsupported)' >/dev/null \
    || fail_ "every verb and install check the jq floor"; pass
echo "test-render-cache: $checks checks passed"
