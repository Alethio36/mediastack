#!/usr/bin/env bash
# audit-live.sh — a LIVE install looked at from outside, read only (it changes
# nothing in the stack): the step-11 audit's last pass (docs/roadmap.md).
#   1. listeners   what answers on the host's network, against what should
#   2. the gate    every route behind the portal stays shut without a sign-in,
#                  and whatever identity header a client makes up changes no
#                  route's answer (the bug that hands out admin unasked)
#   3. census      who the containers talk to on the internet, and the names
#                  asked — what phone-home is left to explain (VPN'd apps show
#                  only as gluetun's own tunnel)
#   4. git         secrets anywhere in the repo's history (gitleaks, redacted)
#   5. files       who may read the files that hold secrets
# Every line of summary.txt is FINDING (fix or file it), REVIEW (a person
# decides: listed, not judged) or OK. Two checks need another machine or a
# person; summary.txt ends with them.
# Usage: scripts/audit-live.sh [--census MINUTES]   (default 15; 0 skips it)
# A long census (a day: --census 1440) keeps its SSH session open: sudo's
# ticket is that terminal's, and every sample asks it (nohup alone survives
# a logout, its sudo calls do not) — tmux keeps it. Work on the stack goes
# on meanwhile: restarts and the nightly jobs are part of the day it sees.
# Evidence in ~/audit-<time>/ — no secret: no page body or cookie is kept,
# and gitleaks reports redacted.
# shellcheck disable=SC2024  # every redirect here writes the audit's own folder, as you, on purpose: sudo reads, you keep
set -uo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
MINUTES=15
case "${1:-}" in
    --census) [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "usage: $0 [--census MINUTES]" >&2; exit 2; }; MINUTES=$2 ;;
    "") ;;
    *) echo "usage: $0 [--census MINUTES]" >&2; exit 2 ;;
esac
[[ -f "$REPO/.env" ]] || { echo "no .env in $REPO: run this on an installed stack" >&2; exit 2; }
for t in jq curl ss; do command -v "$t" >/dev/null || { echo "needs $t" >&2; exit 2; }; done

D=~/audit-$(date +%Y%m%d-%H%M%S); mkdir -p "$D"; chmod 700 "$D"
SUM=$D/summary.txt
say() { printf '%-8s %s\n' "$1" "$2" | tee -a "$SUM"; }
hr() { printf '\n── %s\n' "$1" | tee -a "$SUM"; }
envv() { sed -n "s/^$1=//p" "$REPO/.env" | tail -n 1 | sed "s/^[\"']//; s/[\"']\$//"; }   # a plain value; never a secret's
sudo -v || exit 2
# root's tools live in /usr/sbin, off a user's PATH: looked for as they are run, through sudo
for t in conntrack tcpdump; do sudo sh -c "command -v $t" >/dev/null || { echo "needs $t (leak-test installs it: ./mediastack.sh leak-test)" >&2; exit 2; }; done

DOMAIN=$(envv STACK_DOMAIN)
CROOT=$(envv CONFIG_ROOT); CROOT=${CROOT:-$REPO/config}
BROOT=$(envv BACKUP_ROOT); BROOT=${BROOT:-$REPO/backups}
echo "audit of $REPO ($(git -C "$REPO" rev-parse --short HEAD)), domain ${DOMAIN:-none} — $D" | tee "$SUM"

# ---- 1. listeners -------------------------------------------------------------
hr "1. what answers on the host's network (not loopback)"
sudo ss -H -lntup > "$D/listen.txt"
while read -r net _ _ _ local _ proc; do
    case "$local" in 127.*|\[::1\]*|*%lo:*|"[::ffff:127."*) continue ;; esac
    port=${local##*:}; who=$(grep -o '"[^"]*"' <<<"$proc" | tr -d '"' | sort -u | paste -sd,)
    case "$net:$port:$who" in
        tcp:22:*sshd*) say OK "$net $local — sshd" ;;
        udp:68:*|udp:546:*) say OK "$net $local — ${who:-?}: the host's own DHCP client (it answers no one)" ;;
        tcp:80:*|tcp:443:*) if [[ "$who" == *docker-proxy* || "$who" == *traefik* || -z "$who" ]]; then say OK "$net $local — the edge (${who:-docker})"; else say REVIEW "$net $local — $who (the edge's port, another program)"; fi ;;
        *) say REVIEW "$net $local — ${who:-?}: the host's own, or the stack's? (nothing but ssh and the edge is expected)" ;;
    esac
done < "$D/listen.txt"
# published ports — what Docker forwards whether a process listens or not
sudo docker ps --format '{{.Names}}\t{{.Ports}}' > "$D/published.txt"
while IFS=$'\t' read -r c ports; do
    for m in ${ports//, / }; do
        [[ "$m" == *"->"* ]] || continue
        case "$m" in 127.0.0.1:*|"[::1]:"*) continue ;; esac
        if [[ "$c" == mediastack-traefik && "$m" =~ :(80|443)- ]]; then say OK "$c publishes $m"
        elif [[ -n "$DOMAIN" ]]; then say FINDING "$c publishes $m to the network — with a domain, only the edge should (its address: the portal)"
        else say REVIEW "$c publishes $m — no domain: a household app's port is expected on the LAN"; fi
    done
done < "$D/published.txt"

# ---- 2. the gate ----------------------------------------------------------------
hr "2. every route without a sign-in, and with a made-up identity"
SPOOF=(-H 'X-Mediastack-User: akadmin' -H 'X-authentik-username: akadmin' -H 'X-authentik-groups: admin'
       -H 'Remote-User: akadmin' -H 'X-Remote-User: akadmin' -H 'X-Forwarded-User: akadmin' -H 'X-WEBAUTH-USER: akadmin')
probe() { # probe HOST PATH [curl args] -> "CODE REDIRECT-HOST SIZE"
    local h=$1 p=$2; shift 2
    curl -s -o /dev/null --max-time 20 --resolve "$h:443:127.0.0.1" "$@" \
        -w '%{http_code} %{redirect_url} %{size_download}' "https://$h$p" | awk '{ sub(/^https?:\/\//, "", $2); sub(/\/.*/, "", $2); print $1, ($2 == "" ? "-" : $2), $3 }'
}
sudo docker ps -q | xargs -r sudo docker inspect > "$D/inspect.json"
jq -r '.[] | (.Name | ltrimstr("/")) as $c | .Config.Labels as $l | $l | keys[]
       | select(test("^traefik\\.http\\.routers\\.[^.]+\\.rule$"))
       | capture("^traefik\\.http\\.routers\\.(?<r>[^.]+)\\.rule$").r as $r
       | [$c, $r, $l[.], ($l["traefik.http.routers." + $r + ".middlewares"] // "-")] | @tsv' "$D/inspect.json" > "$D/routes.tsv"
[[ -s "$D/routes.tsv" ]] || say REVIEW "no Traefik routes found on the running containers — no domain, or no Traefik: nothing to sweep"
while IFS=$'\t' read -r c r rule mw; do
    host=$(grep -o 'Host(`[^`]*`)' <<<"$rule" | sed 's/^Host(`//; s/`)$//' | sed -n 1p)
    path=$(grep -o 'PathPrefix(`[^`]*`)' <<<"$rule" | sed 's/^PathPrefix(`//; s/`)$//' | sed -n 1p)
    [[ -n "$host" ]] || { say REVIEW "$r ($c): no Host() in its rule — $rule"; continue; }
    path=${path:-/}
    a=$(probe "$host" "$path"); b=$(probe "$host" "$path"); s=$(probe "$host" "$path" "${SPOOF[@]}")
    printf '%s\t%s\t%s%s\tplain=%s\tagain=%s\tspoofed=%s\t%s\n' "$r" "$c" "$host" "$path" "$a" "$b" "$s" "$mw" >> "$D/gate.tsv"
    read -r ac ah as <<<"$a"; read -r bc bh _ <<<"$b"; read -r sc sh ss <<<"$s"
    where="$r ($host$path)"
    portal="portal.$DOMAIN"
    if [[ "$mw" == *mediastack-gate* || "$mw" == *mediastack-portal-only* ]]; then
        if [[ "$ac" =~ ^(30[1278]|401|403)$ ]]; then say OK "$where shut without a sign-in ($ac → $ah)"
        else say FINDING "$where is behind the gate, yet answered $ac without a sign-in"; fi
    elif [[ "$ac" =~ ^30[1278]$ && "$ah" == "$portal" && "$host" != "$portal" ]]; then
        say OK "$where sends a stranger to the portal ($ac → $ah)"
    else
        say REVIEW "$where skips the gate: $ac → $ah (fine for the portal, a household app, or a path whose clients sign in themselves)"
    fi
    if [[ "$ac $ah" != "$bc $bh" ]]; then say REVIEW "$where answers differently each time ($a / $b): the header test below is weaker there"
    elif [[ "$sc $sh" != "$ac $ah" ]] || (( as > 0 && (ss > as * 11 / 10 || ss < as * 9 / 10) )); then
        say FINDING "$where answered a made-up identity differently: $a without it, $s with it — someone's header may be trusted"
    fi
done < "$D/routes.tsv"
# the file provider's routers (the dashboard, LDAP's TCP route, proxy.d): listed for a person to check
sudo cat "$CROOT"/traefik/dynamic/*.yml 2>/dev/null | grep -E '^\s+rule:' | sed 's/^ *//' | sort -u > "$D/file-routes.txt"
while read -r line; do say REVIEW "a route from Traefik's own files: $line"; done < "$D/file-routes.txt"

# ---- 3. census ------------------------------------------------------------------
hr "3. who the containers talk to (${MINUTES} min)"
if (( MINUTES > 0 )); then
    # container addresses -> names, read again with every sample: a container
    # recreated meanwhile (an up, the nightly jobs) takes a new address, and a
    # flow from an address read once would be nobody's (an address that changed
    # hands lists both)
    ips() { sudo docker ps -q | xargs -r sudo docker inspect \
        | jq -r '.[] | (.Name | ltrimstr("/")) as $c | .NetworkSettings.Networks | to_entries[] | select(.value.IPAddress != "") | [.value.IPAddress, $c] | @tsv'; }
    ips > "$D/ips.tsv"
    sudo timeout "$((MINUTES * 60))" tcpdump -i any -nn -l -s 0 'port 53' > "$D/dns.txt" 2>/dev/null &
    dnspid=$!
    end=$(( $(date +%s) + MINUTES * 60 ))
    while (( $(date +%s) < end )); do
        sudo conntrack -L 2>/dev/null >> "$D/conntrack.raw"
        ips >> "$D/ips.tsv"; sort -u -o "$D/ips.tsv" "$D/ips.tsv"
        sleep 20
    done
    wait "$dnspid" 2>/dev/null
    # src -> dst:dport for every flow from a container to an address outside the private ranges
    awk '{ s=""; d=""; p=""; pr=$1
           for (i = 1; i <= NF; i++) { if ($i ~ /^src=/ && s == "") s = substr($i, 5); else if ($i ~ /^dst=/ && d == "") d = substr($i, 5); else if ($i ~ /^dport=/ && p == "") p = substr($i, 7) }
           if (d ~ /^(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|224\.|255\.)/ || d == "") next
           print s, d, p, pr }' "$D/conntrack.raw" | sort | uniq -c | sort -rn > "$D/flows.txt"
    # names the DNS answers gave each address
    grep -oE ' A\? [^ ]+| A [0-9.]+' "$D/dns.txt" | awk '/A\?/ { q = $2; next } { print $2, q }' | sort -u > "$D/names.txt"
    grep -oE ' A{1,4}\? [^ ]+' "$D/dns.txt" | awk '{ print $2 }' | sort | uniq -c | sort -rn > "$D/asked.txt"
    while read -r n src dst port proto; do
        who=$(awk -v ip="$src" '$1 == ip { print $2 }' "$D/ips.tsv" | paste -sd,)
        name=$(awk -v ip="$dst" '$1 == ip { print $2 }' "$D/names.txt" | paste -sd,)
        if [[ -z "$who" ]]; then
            # the host's own flows are not the stack's; one from the stack's networks that no container held is
            [[ "$src" =~ ^172\.(1[6-9]|2[0-9]|3[01])\. ]] && say REVIEW "$src (no container held it while sampled) → $dst:$port/$proto ${name:+($name) }— $n samples"
            continue
        fi
        if [[ "$who" == *mediastack-gluetun* ]]; then say OK "gluetun → $dst:$port/$proto (${name:-the VPN server}) — the tunnel itself ($n samples)"; continue; fi
        say REVIEW "$who → $dst:$port/$proto ${name:+($name) }— $n samples: explain it, or switch it off"
    done < "$D/flows.txt"
    say REVIEW "names asked through the host's resolver (every container outside the VPN, and the host): $D/asked.txt — $(wc -l < "$D/asked.txt") distinct"
    say TODO "a daily check is missed by $MINUTES minutes: --census 1440 once, left running (nohup), sees a whole day"
else
    say REVIEW "census skipped (--census 0)"
fi

# ---- 4. git history ---------------------------------------------------------------
hr "4. secrets in the repo's history (every branch)"
git -C "$REPO" fetch -q origin '+refs/heads/*:refs/remotes/origin/*' 2>/dev/null || say REVIEW "could not fetch every branch — only what this clone has is scanned"
sudo docker run --rm -v "$REPO:/repo:ro" -v "$D:/out" \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
    ghcr.io/gitleaks/gitleaks:latest git /repo --log-opts=--all --redact --no-banner \
    --config /repo/.gitleaks.toml --gitleaks-ignore-path /repo/.gitleaksignore \
    --report-format json --report-path /out/gitleaks.json > "$D/gitleaks.log" 2>&1
case $? in
    0) say OK "gitleaks: nothing found in $(git -C "$REPO" rev-list --all --count) commits" ;;
    1) if ! jq -e 'type == "array"' "$D/gitleaks.json" >/dev/null 2>&1; then say REVIEW "gitleaks stopped without a report — $D/gitleaks.log"
       else jq -r '.[] | "\(.RuleID)\t\(.File):\(.StartLine)\t\(.Commit[0:8])"' "$D/gitleaks.json" | sort -u > "$D/gitleaks.tsv"
           while IFS=$'\t' read -r rule at commit; do
               say FINDING "gitleaks: $rule at $at (commit $commit) — a real secret, or a fixture: judged, then its fingerprint in .gitleaksignore (gitleaks.json)"
           done < "$D/gitleaks.tsv"
       fi ;;
    *) say REVIEW "gitleaks did not run — $D/gitleaks.log" ;;
esac

# ---- 5. files that hold secrets ---------------------------------------------------
hr "5. who may read the files that hold secrets"
# judged as another account would meet it (nobody): a 755 folder under a 700
# home is shut all the same, the same folder on a share is not
mode() { sudo stat -c '%a %U:%G' "$1" 2>/dev/null; }
check_private() { # PATH WHAT — nobody but its owner (and its group, where noted) may read it
    local m; m=$(mode "$1") || { say REVIEW "$2: $1 is missing"; return; }
    if sudo -u nobody test -r "$1" 2>/dev/null; then say FINDING "$2: $1 is $m — another account on this host can read it"
    elif (( (8#${m%% *} & 8#007) != 0 )); then say REVIEW "$2: $1 is $m, but a folder above it shuts others out — fine while that folder stays closed"
    elif (( (8#${m%% *} & 8#070) != 0 )); then say REVIEW "$2: $1 is $m — its group may read it"
    else say OK "$2: $1 is $m"; fi
}
check_private "$REPO/.env" ".env (every secret)"
check_private "$CROOT" "the config root"
check_private "$BROOT" "the backup root (restore points hold .env and the databases)"
key=$(envv TLS_KEY_FILE); [[ -z "$key" ]] || check_private "$key" "your certificate's key"
[[ ! -e "$CROOT/traefik/acme/acme.json" ]] || check_private "$CROOT/traefik/acme/acme.json" "Let's Encrypt's store (its keys)"
n=$(sudo -u nobody find "$BROOT" "$REPO/local" -type f -readable 2>/dev/null | tee "$D/world-readable.txt" | wc -l)
if (( n > 0 )); then say FINDING "$n file(s) under the backups or local/ another account on this host can read — $D/world-readable.txt"
else say OK "no file under the backups or local/ can be read by another account on this host"; fi

# ---- what needs another machine or a person -----------------------------------------
hr "by hand"
say TODO "from another machine on the LAN (the workstation): nmap -Pn -p- -T4 <this host's LAN IP>, and nmap -Pn -sU --top-ports 200 <it> — open: 22, 80, 443 only"
[[ -z "$DOMAIN" ]] || say TODO "from the workstation: openssl s_client -connect ldap.$DOMAIN:443 -servername ldap.$DOMAIN </dev/null — LDAP answers the stack network only: the LAN must be refused"
say TODO "qBittorrent: add ipleak.net's \"Torrent Address detection\" magnet — the address it reports must be the VPN's; then ./mediastack.sh leak-test --killswitch while it runs"
printf '\n%s FINDING, %s REVIEW, %s OK — %s\n' "$(grep -c '^FINDING' "$SUM")" "$(grep -c '^REVIEW' "$SUM")" "$(grep -c '^OK' "$SUM")" "$SUM"
