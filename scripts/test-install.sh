#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-install.sh — `install` and `configure`, each run whole with every step
# a stub (scripts/coverage.sh found neither run by a test, Dec 2026; their
# questions have their own tests):
#   * install: an OS other than Debian or Ubuntu stops it before anything is
#     installed; the base packages; a jq too old stops it; Docker from its own
#     repository only when missing; a compose too old stops it; then
#     configure — with the answers given, at once, with them; with neither
#     answers nor a terminal, nothing more
#   * configure: an unknown argument refused before anything; no .env: one
#     made from .env.example, 0600, and the questions asked as a first run
#     (--fresh) — a .env already there keeps its choices; the questions, the
#     folders, the VPN files, the port check, provisioning and the timers, in
#     that order; then the start, unless it is declined
#
#   scripts/test-install.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

export T
rec() { echo "$*" >> "$T/calls"; }
calls() { paste -sd'|' "$T/calls"; }
sudo() { rec "sudo $*"; case "$*" in "docker compose version --short") echo "${CV:-2.29.1}" ;; esac; return 0; }
leak_tools_install() { rec leak-tools; }
jq_unsupported() { [[ -z "${JQ_OLD:-}" ]] || echo "jq 1.5 is older than 1.6"; }
mkdir -p "$T/fake"; printf '#!/usr/bin/env bash\necho "exec $*" >> "$T/calls"\n' > "$T/fake/mediastack.sh"; chmod +x "$T/fake/mediastack.sh"
os() { printf 'ID=%s\nVERSION_CODENAME=noble\nPRETTY_NAME="%s"\n' "$1" "$2" > "$T/os-release"; }
inst() { # inst [ARG...] — install, rc in $rc
    : > "$T/calls"; rc=0
    ( OS_RELEASE=$T/os-release; SCRIPT_DIR=$T/fake; command() { [[ "$2" == docker && -n "${NO_DOCKER:-}" ]] && return 1; builtin command "$@"; }
      docker() { echo "Docker version 27"; }; cmd_install "$@" ) < /dev/null > "$T/out" 2>&1 || rc=$?
}

# ---- install ----
os fedora "Fedora 41"; inst
[[ $rc != 0 && -z "$(calls)" ]] && grep -q 'supports Debian/Ubuntu' "$T/out" || fail_ "install on Fedora: refused before anything (rc=$rc): $(calls)"; pass
os ubuntu "Ubuntu 24.04"; inst
[[ $rc == 0 && "$(calls)" == "sudo apt-get -o DPkg::Lock::Timeout=600 update -qq|sudo apt-get -o DPkg::Lock::Timeout=600 install -y -qq curl git jq ca-certificates argon2 rsync|leak-tools|sudo docker compose version --short" ]] \
    || fail_ "install, Docker there: the base packages, leak-test's tools, the compose check, no Docker repository (rc=$rc): $(calls)"; pass
grep -q 'Next: ./mediastack.sh configure' "$T/out" && ! grep -q '^exec' "$T/calls" || fail_ "install with no answers and no terminal: says what is next, starts nothing more"; pass
NO_DOCKER=1 inst
[[ $rc == 0 && "$(calls)" == *"sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc"*"sudo tee /etc/apt/sources.list.d/docker.list"*"sudo apt-get -o DPkg::Lock::Timeout=600 install -y -qq docker-ce docker-ce-cli containerd.io docker-compose-plugin"* ]] \
    || fail_ "install, no Docker: Docker's own repository (for this OS), then Docker and compose (rc=$rc): $(calls)"; pass
JQ_OLD=1 inst; [[ $rc != 0 && "$(calls)" != *leak-tools* ]] && grep -q 'jq 1.5 is older' "$T/out" || fail_ "install, jq too old: stops there, said (rc=$rc)"; pass
CV=2.17.0 inst; [[ $rc != 0 ]] && grep -q 'upgrade the compose plugin' "$T/out" || fail_ "install, compose too old: stops, how to upgrade said (rc=$rc): $(cat "$T/out")"; pass
CALLER_DIR=$T; echo 'ENABLE_SONARR=y' > "$T/a.env"; inst --answers "$T/a.env" --domain example.com
[[ $rc == 0 && "$(tail -n 1 "$T/calls")" == "exec configure --answers $T/a.env --domain example.com" ]] || fail_ "install with answers: configure at once, with them (rc=$rc): $(calls)"; pass
inst --bogus; [[ $rc != 0 && -z "$(calls)" ]] && grep -q "unknown argument '--bogus' for 'install'" "$T/out" || fail_ "install with an unknown argument: refused before anything"; pass

# ---- configure ----
need_cmd() { :; }; sudo_unattended_check() { :; }
for f in roots_apply data_root_mark vpn_gen require_free_ports provision libraries_mark cmd_apply_timer questionnaire_summary closing_todo; do eval "$f() { rec $f; }"; done
questionnaire_ask() { rec "questions $*"; }
hostid_age() { echo 1h; }; chain_steps() { printf 'up\nwire\n'; }
chain_wanted() { [[ -z "${DECLINE:-}" ]]; }; chain_run() { rec "start $*"; }; chain_left() { rec "left $*"; }
conf() { : > "$T/calls"; rc=0; ( cd "$T/w"; ENV_FILE=$T/w/.env; STATE_DIR=$T/w/state; cmd_configure "$@" ) < /dev/null > "$T/out" 2>&1 || rc=$?; }
rm -rf "$T/w"; mkdir -p "$T/w/state"; cp .env.example "$T/w/.env.example"; conf
[[ $rc == 0 && -f "$T/w/.env" && "$(stat -c %a "$T/w/.env")" == 600 ]] && cmp -s "$T/w/.env" .env.example || fail_ "configure, no .env: one from .env.example, 0600 (rc=$rc): $(cat "$T/out")"; pass
[[ "$(calls)" == "questions --fresh|roots_apply|data_root_mark|vpn_gen|require_free_ports|provision|libraries_mark|cmd_apply_timer|questionnaire_summary|start up wire|closing_todo" ]] \
    || fail_ "configure, a first run: the questions as one (--fresh), then the folders and the data drive's marker, the VPN files, the ports, provisioning and the library folders, the timers, the start: $(calls)"; pass
[[ ! -e "$T/w/state/configure-first" ]] || fail_ "configure: once answered, no longer a first run"; pass
[[ "$(cat "$T/w/state/applied")" == "$(git rev-parse HEAD)" ]] || fail_ "configure: this version recorded as applied (its provisioning ran): $(cat "$T/w/state/applied" 2>&1)"; pass
echo 'KEEP=me' >> "$T/w/.env"; conf --domain example.com
[[ $rc == 0 && "$(sed -n 1p "$T/calls")" == "questions --domain example.com" ]] && grep -qx 'KEEP=me' "$T/w/.env" || fail_ "configure, a .env there: kept, not a first run, the flags passed on: $(calls)"; pass
DECLINE=1 conf; [[ "$(calls)" == *"left up wire" && "$(calls)" != *"start "* ]] || fail_ "configure, the start declined: what is left said, nothing started: $(calls)"; pass
chmod 644 "$T/w/.env"; conf; m=$(stat -c %a "$T/w/.env"); chmod 600 "$T/w/.env"; [[ $rc == 0 && "$m" == 600 ]] || fail_ "configure: a .env others can read made private (0$m)"; pass
conf --services; [[ $rc != 0 && -z "$(calls)" ]] && grep -q -- '--services: give it a value' "$T/out" || fail_ "configure --services with no value: refused before anything"; pass
conf extra; [[ $rc != 0 && -z "$(calls)" ]] && grep -q "unknown argument 'extra' for 'configure'" "$T/out" || fail_ "configure with an unknown argument: refused before anything"; pass

echo "OK install: $checks checks"
