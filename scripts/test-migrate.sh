#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-migrate.sh — migrate's first steps (docs/design-migrate.md), read-only
# on the old side. SSH is a stub that runs the remote command here, with a
# fake sudo and docker first on its PATH: the real bootstrap and payload run.
#   discover:
#     * --from: HOST:/path or /path; an option or a relative path refused
#     * over SSH with a key only (BatchMode); sudo's password asked once when
#       it wants one, sent on stdin — never in any command line; refused: said
#     * kept: names, images, versions, IDs, folders, networks; left behind:
#       every other environment value, the labels, the commands (no API key,
#       password or sign-in hash reaches the file); written 600 in a 700 folder
#     * a folder with no compose project: the project folders there named, once
#     * an unknown host: never trusted here — said how to check it by hand
#     * at a real terminal, sudo's question is seen (found live 17 Dec 2026:
#       asked inside the capture of stderr, it was invisible and discover
#       looked hung)
#     * a stack on this host: sudo here, no SSH
#   plan:
#     * by name, then by elimination (radarr4k: the Radarr left); an image
#       renamed (jellyseerr: seerr; hotio's qbittorrent); postgres is not
#       authentik's database; an app not shipped: listed
#     * config folders are where the new service keeps its own (Seerr's
#       /app/config), never in the path table
#     * a folder in DATA_ROOT kept as it is; one outside named with a
#       suggested home; --path outside DATA_ROOT refused
#     * incomplete: nothing written, the choices kept; --fresh drops them
#     * two old containers as one service, a choice naming nothing: refused
#     * an app that ran as another user or group than here: said (its files
#       on the media are that ID's — the carry settles it)
#
#   scripts/test-migrate.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

FIX=$PWD/scripts/fixtures/migrate
LOCAL_DIR=$T/local; STATE_DIR=$LOCAL_DIR/state
mkdir -p "$T/bin" "$T/old/stack"
OLD=$(realpath "$T/old/stack")
export TLOG=$T FIX_DIR=$OLD FIX_INSPECT=$FIX/old-stack.inspect.json SUDO_NEEDS_PW=0 SUDO_PW_OK=correct-horse
printf 'mediastack-gluetun\tqmcgaw/gluetun:v3.39\t%s\nportainer\tportainer/portainer-ce:2.21\t/opt/portainer\nmediastack-sonarr\tlscr.io/linuxserver/sonarr:latest\t%s\n' "$OLD" "$OLD" > "$T/all.txt"
export FIX_ALL=$T/all.txt

# the old host's sudo: records how it was called; -S reads the password from stdin
cat > "$T/bin/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TLOG/sudo-argv"
if [ "$1" = -n ]; then shift; [ "$SUDO_NEEDS_PW" = 1 ] && exit 1; exec "$@"; fi
if [ "$1" = -S ]; then shift 3   # -S -p ""
    IFS= read -r pw
    [ "$pw" = "$SUDO_PW_OK" ] || { echo "Sorry, try again." >&2; echo "sudo: 1 incorrect password attempt" >&2; exit 1; }
    exec "$@"
fi
exec "$@"
EOF
# its docker: the fixture's containers for the fixture's folder
cat > "$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "ps -aq")         [ "${4#label=com.docker.compose.project.working_dir=}" = "$FIX_DIR" ] && echo "g1 s1 r1 r2 j1 e1 q1 w1 p1"; exit 0 ;;
    "ps -a")          cat "$FIX_ALL" ;;
    "version --format") echo 27.3.1 ;;
    inspect*)         cat "$FIX_INSPECT" ;;
    *)                echo "docker stub: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$T/bin/sudo" "$T/bin/docker"
# ssh: what it was asked (every word), then the remote command run here, stdin passed on
ssh() { printf '%s\n' "$*" >> "$T/ssh-argv"; env PATH="$T/bin:$PATH" bash -c "${!#}"; }
mig_ask_pw() { echo asked >> "$T/asked"; printf '%s' "${TYPED_PW-correct-horse}"; }
reset_() { rm -rf "$LOCAL_DIR" "$T/ssh-argv" "$T/sudo-argv" "$T/asked"; MIG_SUDO_ASKED=0; MIG_SUDO_PW=""; }
disc() { ( mig_discover "$@" ) > "$T/out" 2>&1; }
D=$LOCAL_DIR/migrate/discover.json

# ---- --from ----
for bad in "-oProxyCommand=x:/p" "relative/path" "oldbox:relative" "oldbox:/" "/"; do
    reset_; disc --from "$bad" && fail_ "--from $bad: refused"
    [[ ! -e "$T/ssh-argv" ]] || fail_ "--from $bad: nothing reached ssh"
done; pass
reset_; disc || true; grep -q 'usage: migrate discover --from' "$T/out" || fail_ "no --from: says how"; pass
( mig_source_parse "oldbox:/opt/stack/"; [[ "$MIG_HOST|$MIG_PATH" == "oldbox|/opt/stack" ]] ) || fail_ "HOST:/path/ — the trailing / dropped"; pass
( mig_source_parse "robin@oldbox:/opt/stack"; [[ "$MIG_HOST|$MIG_PATH" == "robin@oldbox|/opt/stack" ]] ) || fail_ "user@host:/path"; pass

# ---- over SSH, sudo with no password ----
reset_
disc --from "oldbox:$OLD/" || fail_ "discover over SSH: $(cat "$T/out")"; pass
grep -q 'BatchMode=yes' "$T/ssh-argv" && ! grep -q -- '-oProxy' "$T/ssh-argv" || fail_ "a key only (BatchMode): $(cat "$T/ssh-argv")"; pass
[[ ! -e "$T/asked" ]] || fail_ "no password asked when sudo needs none"; pass
[[ "$(stat -c %a "$D")" == 600 && "$(stat -c %a "$LOCAL_DIR/migrate")" == 700 ]] || fail_ "discover.json 600 in a 700 folder"; pass
! grep -q -E 'supersecret|topsecret|secrethash|dbsecret|discord://|example\.test|basicauth' "$D" || fail_ "no environment value, label or URL of theirs kept: $(grep -o -E 'supersecret|topsecret|secrethash|dbsecret|discord://|example\.test|basicauth' "$D" | sort -u)"; pass
jq -e '.containers | length == 9 and (map(.name) == (map(.name) | sort))' "$D" >/dev/null || fail_ "nine containers, sorted"; pass
jq -e '.containers[] | select(.name == "mediastack-sonarr")
       | .network == "container:mediastack-gluetun" and .ids == {PUID: "1001", PGID: "1000", TZ: "Etc/UTC"}
         and .env == ["PUID", "PGID", "TZ", "SONARR__AUTH__APIKEY"] and .version == "4.0.9.2244-ls262"
         and .mounts[1] == {type: "bind", source: "/srv/data", target: "/data", rw: true, volume: null}' "$D" >/dev/null \
    || fail_ "sonarr: its network by name, IDs and time zone, setting names only, version, folders: $(jq -c '.containers[] | select(.name == "mediastack-sonarr")' "$D")"; pass
jq -e '.others == [{name: "portainer", image: "portainer/portainer-ce:2.21", folder: "/opt/portainer"}] and .source.host == "oldbox" and .source.path == $p and .source.docker == "27.3.1"' --arg p "$OLD" "$D" >/dev/null \
    || fail_ "the other containers there, and where it was read: $(jq -c '{others, source}' "$D")"; pass
grep -q 'next: ./mediastack.sh migrate plan' "$T/out" || fail_ "says what is next"; pass

# ---- sudo wants a password: asked once, on stdin only; a wrong one refused ----
reset_; export SUDO_NEEDS_PW=1
disc --from "oldbox:$OLD" || fail_ "with a password: $(cat "$T/out")"; pass
[[ "$(wc -l < "$T/asked")" == 1 ]] || fail_ "asked once"; pass
! grep -q correct-horse "$T/ssh-argv" "$T/sudo-argv" || fail_ "the password in no command line"; pass
grep -q -- '^-S -p  bash -c' "$T/sudo-argv" || fail_ "sudo -S took it from stdin: $(cat "$T/sudo-argv")"; pass
reset_; TYPED_PW=wrong; export TYPED_PW
disc --from "oldbox:$OLD" && fail_ "a wrong password: discover fails"
grep -q 'refused the password' "$T/out" && [[ ! -e "$D" ]] || fail_ "a wrong password: said, nothing written: $(cat "$T/out")"; pass
unset TYPED_PW; export SUDO_NEEDS_PW=0

# ---- no compose project in that folder ----
reset_; mkdir -p "$T/old/elsewhere"
disc --from "oldbox:$T/old/elsewhere" && fail_ "no project there: discover fails"
grep -q 'the compose folders there' "$T/out" && [[ "$(grep -c '/opt/portainer' "$T/out")" == 1 && "$(grep -c "$OLD" "$T/out")" == 1 ]] \
    || fail_ "no project there: each project folder named once: $(cat "$T/out")"; pass
grep -q "no containers of a compose project in $T/old/elsewhere on oldbox$" "$T/out" || fail_ "the folder named once, then the host: $(cat "$T/out")"; pass

# ---- an unknown host: never trusted, said how ----
reset_
( ssh() { echo "Host key verification failed." >&2; return 255; }; mig_discover --from oldbox:/opt/stack ) > "$T/out" 2>&1 && fail_ "an unknown host: discover fails"
grep -q 'oldbox is not a known host here yet — connect once by hand and check its fingerprint: ssh oldbox$' "$T/out" && [[ ! -e "$T/asked" ]] \
    || fail_ "an unknown host: how to check it, no password asked: $(cat "$T/out")"; pass

# ---- at a real terminal: sudo's question is seen, the answer taken ----
reset_; export SUDO_NEEDS_PW=1 LIBCOPY=$PWD/$lib PTYLOCAL=$T/ptylocal
cat > "$T/pty.sh" <<'EOF'
set -euo pipefail
source "$LIBCOPY"
LOCAL_DIR=$PTYLOCAL
ssh() { env PATH="$TLOG/bin:$PATH" bash -c "${!#}"; }
mig_discover --from "oldbox:$FIX_DIR"
EOF
printf 'correct-horse\n' | timeout 60 script -qec "bash $T/pty.sh" /dev/null > "$T/pty.out" 2>&1 || fail_ "at a terminal: discover runs: $(cat "$T/pty.out")"
grep -q 'sudo password for oldbox (asked once, never stored): ' "$T/pty.out" && [[ -s "$T/ptylocal/migrate/discover.json" ]] \
    || fail_ "at a terminal: the question seen, the answer taken: $(cat "$T/pty.out")"; pass
export SUDO_NEEDS_PW=0

# ---- this host: sudo here, no SSH ----
reset_
( PATH="$T/bin:$PATH"; mig_discover --from "$OLD" ) > "$T/out" 2>&1 || fail_ "this host: $(cat "$T/out")"
[[ ! -e "$T/ssh-argv" ]] && grep -q '^bash -c' "$T/sudo-argv" && jq -e '.source.host == null' "$D" >/dev/null || fail_ "this host: sudo, no SSH"; pass

# ---- plan ----
ENV_FILE=$T/.env
printf 'DATA_ROOT=/srv/data\nCONFIG_ROOT=%s/new/config\nCACHE_ROOT=%s/new/cache\nTRANSCODE_ROOT=%s/new/transcodes\nSONARR_UID=13001\nRADARR_UID=1002\n' "$T" "$T" "$T" > "$ENV_FILE"
C=$T/new/config
svc() { # svc NAME IMAGE [SOURCE:TARGET ...] — a managed service of the rendered config
    local n=$1 i=$2 v; shift 2
    v=$(for m in "$@"; do printf '%s\n' "$m"; done | jq -R -s 'split("\n") | map(select(length > 0) | split(":") | {type: "bind", source: .[0], target: .[1]})')
    jq -n --arg n "$n" --arg i "$i" --argjson v "$v" '{($n): {image: $i, labels: {"mediastack.managed": "true"}, volumes: $v}}'
}
RENDERED_JSON=$(jq -s '{services: add}' <(
    svc sonarr lscr.io/linuxserver/sonarr:latest "$C/sonarr:/config" "/srv/data:/data"
    svc sonarr-anime lscr.io/linuxserver/sonarr:latest "$C/sonarr-anime:/config"
    svc radarr lscr.io/linuxserver/radarr:latest "$C/radarr:/config"
    svc radarr-4k lscr.io/linuxserver/radarr:latest "$C/radarr-4k:/config"
    svc jellyfin jellyfin/jellyfin:latest "$C/jellyfin:/config" "$T/new/cache/jellyfin:/cache"
    svc seerr ghcr.io/seerr-team/seerr:latest "$C/seerr:/app/config"
    svc qbittorrent lscr.io/linuxserver/qbittorrent:latest "$C/qbittorrent:/config"
    svc gluetun qmcgaw/gluetun:latest "$C/gluetun:/gluetun"
    svc authentik-db postgres:16
    svc bazarr lscr.io/linuxserver/bazarr:latest "$C/bazarr:/config"))
render() { :; }; svc_tab_ok() { return 1; }
svc_enabled() { [[ "$1" != radarr-4k ]]; }
reset_; disc --from "oldbox:$OLD" || fail_ "discover for the plan"
P=$LOCAL_DIR/migrate/plan.json
pl() { ( mig_plan "$@" ) > "$T/out" 2>&1; }
line() { grep -E "^  $1 " "$T/out" | sed -E 's/ +/ /g'; }

pl && fail_ "one folder undecided: plan fails"
[[ ! -e "$P" && -e "$LOCAL_DIR/migrate/choices.json" ]] || fail_ "incomplete: no plan written, the choices file kept"; pass
[[ "$(line mediastack-sonarr)" == *"-> sonarr" && "$(line mediastack-radarr)" == *"-> radarr" && "$(line qbittorrent)" == *"-> qbittorrent" \
   && "$(line mediastack-gluetun)" == *"-> gluetun" && "$(line mediastack-jellyfin)" == *"-> jellyfin" ]] \
    || fail_ "by name (compose's, the container's, mediastack-<svc>; hotio's image): $(cat "$T/out")"; pass
[[ "$(line radarr4k)" == *"-> radarr-4k (the one left its image fits — check it)" && "$(line mediastack-jellyseerr)" == *"-> seerr (the one left"* ]] \
    || fail_ "by elimination, said: $(line radarr4k) / $(line mediastack-jellyseerr)"; pass
[[ "$(line postgres)" == *"not shipped here"* && "$(line watchtower)" == *"not shipped here"*"new-service"* ]] \
    || fail_ "postgres is not authentik's database; not shipped: listed, how to add: $(line postgres) / $(line watchtower)"; pass
grep -q -- 'radarr4k sees /movies4k from /mnt/movies4k: where is that now? --path /mnt/movies4k=/srv/data/media/movies-4k' "$T/out" \
    || fail_ "a folder outside DATA_ROOT: named, its home suggested: $(cat "$T/out")"; pass
grep -q '^  /srv/data -> /srv/data  (already in DATA_ROOT: as it is)$' "$T/out" && ! grep -q -E '/opt/stack/config|/cache|docker.sock' <(sed -n '/^Folders/,$p' "$T/out") \
    || fail_ "DATA_ROOT's folder as it is; config, cache and the host's own never in the table: $(sed -n '/^Folders/,$p' "$T/out")"; pass
grep -q 'radarr-4k is not enabled here' "$T/out" || fail_ "a service not enabled: said"; pass
grep -q 'sonarr ran as user 1001 there and is 13001 here' "$T/out" && grep -q 'sonarr ran in group 1000 there; the media group here is 13000' "$T/out" \
    && ! grep -q -E 'seerr ran |radarr ran as' "$T/out" || fail_ "another user or group than here: said; the same (radarr) or none recorded (seerr): nothing: $(grep 'ran ' "$T/out")"; pass

for c in "/movies_4k:/srv/data/media/movies-4k" "/TV:/srv/data/media/tv" "/downloads:/srv/data/torrent" "/data:/srv/data" "/stuff:<a folder under /srv/data>"; do
    [[ "$(mig_suggest "${c%%:*}" /srv/data)" == "${c#*:}" ]] || fail_ "suggested home of ${c%%:*}: $(mig_suggest "${c%%:*}" /srv/data), not ${c#*:}"
done; pass
pl --path /mnt/movies4k=/elsewhere/movies && fail_ "--path outside DATA_ROOT refused"
grep -q 'must be in DATA_ROOT' "$T/out" || fail_ "--path outside DATA_ROOT: says why"; pass
pl --path /mnt/movies4k/=/srv/data/media/movies-4k --skip watchtower || fail_ "decided: the plan is complete: $(cat "$T/out")"; pass
[[ "$(stat -c %a "$P")" == 600 ]] || fail_ "plan.json 600"; pass
jq -e '.paths == [{old: "/mnt/movies4k", new: "/srv/data/media/movies-4k"}, {old: "/srv/data", new: "/srv/data"}]
       and ([.services[] | select(.how == "skipped") | .old] == ["watchtower"])
       and ([.services[] | select(.how == "unshipped") | .old] == ["postgres"])
       and (.services[] | select(.old == "mediastack-jellyseerr") | .new == "seerr" and .config == ["/opt/stack/config/jellyseerr"] and .image == "fallenbagel/jellyseerr:2.1.0")
       and (.services[] | select(.old == "qbittorrent") | .config == ["/opt/stack/config/qbittorrent"] and .volumes == ["qbit-cache"])
       and (.services[] | select(.old == "mediastack-jellyfin") | .config == ["/opt/stack/config/jellyfin"])
       and .source.host == "oldbox"' "$P" >/dev/null || fail_ "plan.json: the services, their config folders and volumes, the paths: $(cat "$P")"; pass
rm -f "$P"; pl || fail_ "the choices kept: complete again with none given: $(cat "$T/out")"; pass
pl --fresh && fail_ "--fresh: the choices dropped, undecided again"; pass

# two as one; a choice naming nothing
pl --fresh --path /mnt/movies4k=/srv/data/media/movies-4k --map radarr4k=radarr && fail_ "two as one service: refused"
grep -q -E 'mediastack-radarr radarr4k all became radarr|radarr4k mediastack-radarr all became radarr' "$T/out" || fail_ "two as one: both named: $(cat "$T/out")"; pass
pl --map nosuch=radarr --map radarr4k=nosuchservice && fail_ "a choice naming nothing: refused"
grep -q "no container 'nosuch' was discovered" "$T/out" && grep -q "'nosuchservice' is no service of this stack" "$T/out" || fail_ "a choice naming nothing: said: $(cat "$T/out")"; pass

# one Radarr, named neither way: which is it?
jq '.containers |= map(select(.name != "radarr4k") | if .name == "mediastack-radarr" then .name = "movies" | .service = "movies" else . end)' "$D" > "$D.new" && mv "$D.new" "$D"
pl --fresh && fail_ "a Radarr named neither way: undecided"
grep -q -- 'movies (lscr.io/linuxserver/radarr:latest): which service is it? --map movies=radarr, or --map movies=radarr-4k, or --skip movies' "$T/out" \
    || fail_ "undecided: every option to decide it: $(cat "$T/out")"; pass

echo "OK migrate: $checks checks"
