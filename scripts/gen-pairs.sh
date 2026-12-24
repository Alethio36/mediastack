#!/usr/bin/env bash
# gen-pairs.sh — the long run's generated passes (docs/design-stress.md,
# section 1): answers files in scripts/fixtures/matrix/ that together put
# every pair of the choices below side by side at least once — where two parts
# of the stack meet is where a conflict or a hidden dependency shows. The
# install matrix (scripts/matrix.sh) runs them as it runs the hand-picked
# passes.
#
# The rules are configure's own, never copied here: --discover puts each pair
# of values through the real questionnaire (in a scratch copy, with stand-in
# secrets) and reads back what it enabled. Configure seldom refuses: it
# resolves — the portal brings Traefik, NPM is left out beside it, Wizarr
# brings Jellyfin. A pair it refuses, or does not keep as asked, can be in no
# pass, and is written to pairs-forbidden.tsv with configure's words. The
# passes are then built greedily and deterministically from that file alone:
# the same file, the same passes, every time. A value configure refuses even
# beside the most permissive choices stops the discovery: that is a broken
# stand-in or a broken configure, never a rule.
#
#   scripts/gen-pairs.sh               write the passes (g01…) from pairs-forbidden.tsv
#   scripts/gen-pairs.sh --discover    find the forbidden pairs (docker compose; ~25 minutes)
#   scripts/gen-pairs.sh --check       CI: the passes are what this writes, every allowed pair in one, none forbidden
#   scripts/gen-pairs.sh --configure   each pass through the questionnaire (docker compose): none refused
#   scripts/gen-pairs.sh --rows        the passes' choices, one a line (what --check compares)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO=$PWD
FIX=scripts/fixtures/matrix
FORBIDDEN=${GEN_PAIRS_FORBIDDEN:-$FIX/pairs-forbidden.tsv}   # (a test points it elsewhere)
die() { echo "gen-pairs: $*" >&2; exit 1; }

# ---- the choices (design-stress.md, section 1), in this order everywhere ----
FACTORS=(signin edge vpn client media arrs livetv readers dns)
declare -A VALUES=(
    [signin]="none portal wizarr"
    [edge]="none traefik npm tunnel upstream"
    [vpn]="gluetun none"
    [client]="qbittorrent deluge transmission none"
    [media]="jellyfin none"
    [arrs]="base extras extras-only books none"
    [livetv]="none dispatcharr ersatztv both"
    [readers]="off on"
    [dns]="none pihole"
)
# the most permissive choices: a pair is tried with every other choice at these
BASE="signin=none edge=traefik vpn=gluetun client=qbittorrent media=jellyfin arrs=base livetv=none readers=off dns=none"
UPSTREAM_KITS=("nginx terminate" "traefik passthrough" "nginx-cache terminate")   # an upstream pass's stand-in VPS, in turn
ENABLES=(APPRISE AUDIOBOOKSHELF BAZARR CLAMAV CLEANUPARR CLOUDFLARED CROWDSEC DELUGE DISPATCHARR ERSATZTV FLARESOLVERR GLUETUN
         JELLYFIN JELLYSEARCH KAVITA LAZYLIBRARIAN LIDARR MEILISEARCH NAVIDROME NPM PIHOLE PROWLARR QBITTORRENT RADARR RADARR_4K
         SEERR SONARR SONARR_ANIME TRAEFIK TRANSMISSION UNBOUND WATCHSTATE)

val() { local w; for w in $1; do [[ "${w%%=*}" == "$2" ]] && { echo "${w#*=}"; return; }; done; }   # val ROW FACTOR -> its value
with() { # with ROW FACTOR=VALUE... -> ROW with those set
    local row=$1 w f out=""; shift
    for f in "${FACTORS[@]}"; do
        local v; v=$(val "$row" "$f")
        for w in "$@"; do [[ "${w%%=*}" == "$f" ]] && v=${w#*=}; done
        out+="${out:+ }$f=$v"
    done
    echo "$out"
}

answers_of() { # answers_of ROW [N] -> the pass's answers file (N: which upstream kit)
    local row=$1 n=${2:-0} e s on=() churn=""
    case "$(val "$row" edge)" in
        traefik|upstream) on+=(TRAEFIK) ;; npm) on+=(NPM) ;; tunnel) on+=(CLOUDFLARED) ;;
    esac
    [[ "$(val "$row" vpn)" == gluetun ]] && on+=(GLUETUN)
    case "$(val "$row" client)" in
        qbittorrent) on+=(QBITTORRENT) ;; deluge) on+=(DELUGE) ;; transmission) on+=(TRANSMISSION) ;;
    esac
    [[ "$(val "$row" media)" == jellyfin ]] && on+=(JELLYFIN)
    case "$(val "$row" arrs)" in
        base) on+=(RADARR SONARR PROWLARR) ;; extras) on+=(RADARR SONARR RADARR_4K SONARR_ANIME PROWLARR) ;;
        extras-only) on+=(RADARR_4K SONARR_ANIME PROWLARR) ;; books) on+=(LIDARR LAZYLIBRARIAN PROWLARR) ;;
    esac
    case "$(val "$row" livetv)" in
        dispatcharr) on+=(DISPATCHARR) ;; ersatztv) on+=(ERSATZTV) ;; both) on+=(DISPATCHARR ERSATZTV) ;;
    esac
    [[ "$(val "$row" readers)" == on ]] && on+=(KAVITA AUDIOBOOKSHELF NAVIDROME)
    [[ "$(val "$row" dns)" == pihole ]] && on+=(PIHOLE)
    # churned: the first that is on of these — one service out and back in, as the hand-picked passes do
    for s in RADARR RADARR_4K LIDARR KAVITA DISPATCHARR ERSATZTV PIHOLE; do [[ " ${on[*]} " == *" $s "* ]] && { churn=$s; break; }; done
    churn=$(tr 'A-Z_' 'a-z-' <<<"$churn")
    echo "# matrix pass $3 — generated (scripts/gen-pairs.sh): $row"
    echo "# (scripts/matrix.sh adds the VPN lines from your secrets file; every other answer takes its recommendation)"
    case "$(val "$row" signin)$(val "$row" edge)" in *traefik*|*upstream*|portal*) echo "# needs: edge" ;; esac
    [[ "$(val "$row" edge)" != tunnel ]] || echo "# needs: tunnel"
    [[ "$(val "$row" edge)" != upstream ]] || echo "# upstream: ${UPSTREAM_KITS[$(( n % ${#UPSTREAM_KITS[@]} ))]}"
    [[ -z "$churn" ]] || echo "# churn: $churn"
    echo "CONFIGURE_MODE=quick"; echo "START=yes"
    case "$(val "$row" signin)" in portal) echo "SIGNIN=authentik" ;; *) echo "SIGNIN=$(val "$row" signin)" ;; esac
    case "$(val "$row" client)" in none) echo "DOWNLOAD_CLIENT=" ;; *) echo "DOWNLOAD_CLIENT=$(val "$row" client)" ;; esac
    # no VPN is a household's explicit choice: VPN=off, never gluetun left out alone (configure refuses that)
    [[ "$(val "$row" vpn)" == gluetun ]] || echo "VPN=off"
    for e in "${ENABLES[@]}"; do
        if [[ " ${on[*]} " == *" $e "* ]]; then echo "ENABLE_$e=yes"; else echo "ENABLE_$e=no"; fi
    done
}

# ---- the pairs ----
pair_key() { # pair_key F=V G=W -> the pair, its factors in FACTORS' order
    local i a b
    for i in "${!FACTORS[@]}"; do [[ "${FACTORS[$i]}" == "${1%%=*}" ]] && a=$i; [[ "${FACTORS[$i]}" == "${2%%=*}" ]] && b=$i; done
    if (( a < b )); then echo "$1|$2"; else echo "$2|$1"; fi
}
all_pairs() { # every pair of values of two different choices, in order
    local i j a b
    for (( i = 0; i < ${#FACTORS[@]}; i++ )); do
        for (( j = i + 1; j < ${#FACTORS[@]}; j++ )); do
            for a in ${VALUES[${FACTORS[$i]}]}; do for b in ${VALUES[${FACTORS[$j]}]}; do
                echo "${FACTORS[$i]}=$a|${FACTORS[$j]}=$b"
            done; done
        done
    done
}
row_pairs() { # row_pairs ROW -> its pairs
    local -a w; read -ra w <<<"$1"
    local i j
    for (( i = 0; i < ${#w[@]}; i++ )); do for (( j = i + 1; j < ${#w[@]}; j++ )); do echo "${w[$i]}|${w[$j]}"; done; done
}

rows() { # the passes' choices, built greedily from the allowed pairs: each pass seeded by the first pair not yet in one
    local -A forbidden=() open=()
    local -a order=()
    local k f v best bestn n g row a b
    [[ -r "$FORBIDDEN" ]] || die "no $FORBIDDEN: scripts/gen-pairs.sh --discover writes it"
    while IFS=$'\t' read -r k _; do [[ -z "$k" || "$k" == \#* ]] || forbidden[$k]=1; done < "$FORBIDDEN"
    while read -r k; do [[ -n "${forbidden[$k]:-}" ]] || { open[$k]=1; order+=("$k"); }; done < <(all_pairs)
    while (( ${#open[@]} )); do
        for k in "${order[@]}"; do [[ -n "${open[$k]:-}" ]] && break; done
        local -A pick=(); a=${k%%|*}; b=${k#*|}; pick[${a%%=*}]=$a; pick[${b%%=*}]=$b
        for f in "${FACTORS[@]}"; do
            [[ -z "${pick[$f]:-}" ]] || continue
            best="" bestn=-1
            for v in ${VALUES[$f]}; do
                n=0
                for g in "${!pick[@]}"; do
                    k=$(pair_key "${pick[$g]}" "$f=$v")
                    [[ -z "${forbidden[$k]:-}" ]] || { n=-1; break; }
                    [[ -z "${open[$k]:-}" ]] || n=$((n + 1))
                done
                (( n > bestn )) && { best=$v; bestn=$n; }
            done
            [[ -n "$best" ]] || die "no value of $f fits beside ${pick[*]} — the forbidden pairs leave none (a rule of three choices: look at configure)"
            pick[$f]=$f=$best
        done
        row=""; for f in "${FACTORS[@]}"; do row+="${row:+ }${pick[$f]}"; done
        unset pick
        while read -r k; do unset "open[$k]"; done < <(row_pairs "$row")
        echo "$row"
    done
}

write_passes() { # write_passes DIR — the g passes into DIR
    local n=0 row u=0
    while read -r row; do
        n=$((n + 1))
        answers_of "$row" "$u" "$(printf 'g%02d' "$n")" > "$1/$(printf 'g%02d' "$n").answers"
        [[ "$(val "$row" edge)" != upstream ]] || u=$((u + 1))
    done < <(rows)
}

# ---- configure's own judgement: an answers file through the real questionnaire, in a scratch copy ----
STANDIN=""
standin_make() { # stand-in secrets: a WireGuard server of your own, a domain with a certificate of its own, a tunnel token
    STANDIN=$(mktemp -d)
    # a CA of its own, which the scratch copy trusts in place of the public ones (configure_says): the
    # certificate's every other rule — names, key, expiry — is configure's, unchanged
    { openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=gen-pairs stand-in CA" -keyout "$STANDIN/ca.key" -out "$STANDIN/ca.pem" \
      && openssl req -newkey rsa:2048 -nodes -subj "/CN=media.example.test" -keyout "$STANDIN/key.pem" -out "$STANDIN/req.pem" \
      && openssl x509 -req -in "$STANDIN/req.pem" -CA "$STANDIN/ca.pem" -CAkey "$STANDIN/ca.key" -CAcreateserial -days 30 \
            -extfile <(printf 'subjectAltName=DNS:media.example.test,DNS:*.media.example.test\n') -out "$STANDIN/cert.pem"; } >/dev/null 2>&1 \
        || die "openssl could not make the stand-in certificate"
    chmod 600 "$STANDIN/key.pem" "$STANDIN/ca.key"
    printf 'VPN_PROVIDER=custom\nVPN_TYPE=wireguard\nWIREGUARD_PRIVATE_KEY=yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=\nWIREGUARD_PUBLIC_KEY=xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=\nWIREGUARD_ADDRESSES=10.64.222.21/32\nWIREGUARD_ENDPOINT_HOST=203.0.113.7\nWIREGUARD_ENDPOINT_PORT=51820\n' > "$STANDIN/secrets"
    printf 'STACK_DOMAIN=media.example.test\nTLS_SOURCE=own\nTLS_CERT_FILE=%s\nTLS_KEY_FILE=%s\n' "$STANDIN/cert.pem" "$STANDIN/key.pem" > "$STANDIN/edge"
    # a token's shape (base64 of {"a":account,"t":tunnel,"s":secret}); never a real one
    printf 'CLOUDFLARE_TUNNEL_TOKEN=%s\n' "$(printf '{"a":"0123456789abcdef0123456789abcdef","t":"01234567-89ab-cdef-0123-456789abcdef","s":"c3RhbmQtaW4tc2VjcmV0LXN0YW5kLWluLXNlY3JldA=="}' | base64 -w0)" > "$STANDIN/tunnel"
}
effective_row() { # effective_row COPY ROW -> the choices the questionnaire left in COPY/.env (ROW: the asked ones, for what .env cannot tell)
    local prof dl on e v c best=99 row=""
    prof=",$(sed -n 's/^COMPOSE_PROFILES=//p' "$1/.env" | tr -d "\"'"),"; dl=$(sed -n 's/^DOWNLOAD_CLIENT=//p' "$1/.env" | tr -d "\"'")
    on() { [[ "$prof" == *",$1,"* ]]; }
    if [[ -z "$dl" ]]; then   # unset: the first enabled in the clients' own priority (their download-client role)
        for c in qbittorrent deluge transmission; do
            on "$c" || continue
            v=$(jq -r '.priority // 50' "$1/services/$c/provides/download-client.arr.json")
            (( v < best )) && { best=$v; dl=$c; }
        done
    fi
    for e in "${FACTORS[@]}"; do
        case "$e" in
            signin) if on authentik; then v=portal; elif on wizarr; then v=wizarr; else v=none; fi ;;
            edge)   # the asked edge kept: its own service on (the tunnel may front Traefik); none: no edge at all
                    case "$(val "$2" edge)" in
                        none) if on traefik || on npm || on cloudflared; then v=$( { on traefik && echo traefik; on npm && echo npm; on cloudflared && echo tunnel; } | paste -sd+ -); else v=none; fi ;;
                        traefik|upstream) if on traefik && ! on npm; then v=$(val "$2" edge); else v=$( { on traefik && echo traefik; on npm && echo npm; } | paste -sd+ -); v=${v:-none}; fi ;;
                        npm) if on npm; then v=npm; else v=traefik; fi ;;
                        tunnel) if on cloudflared; then v=tunnel; else v=none; fi ;;
                    esac ;;
            vpn)     if on gluetun; then v=gluetun; else v=none; fi ;;
            client)  if [[ -n "$dl" ]] && on "$dl"; then v=$dl; else v=none; fi ;;
            media)   if on jellyfin; then v=jellyfin; else v=none; fi ;;
            arrs)    v=$( { on radarr && echo radarr; on sonarr && echo sonarr; on radarr-4k && echo radarr-4k; on sonarr-anime && echo sonarr-anime; on lidarr && echo lidarr; on lazylibrarian && echo lazylibrarian; } | paste -sd+ -)
                     case "$v" in radarr+sonarr) v=base ;; radarr+sonarr+radarr-4k+sonarr-anime) v=extras ;; radarr-4k+sonarr-anime) v=extras-only ;; lidarr+lazylibrarian) v=books ;; "") v=none ;; esac ;;
            livetv)  v=$( { on dispatcharr && echo dispatcharr; on ersatztv && echo ersatztv; } | paste -sd+ -); case "$v" in dispatcharr+ersatztv) v=both ;; "") v=none ;; esac ;;
            readers) if on kavita && on audiobookshelf && on navidrome; then v=on; elif on kavita || on audiobookshelf || on navidrome; then v=some; else v=off; fi ;;
            dns)     if on pihole; then v=pihole; else v=none; fi ;;
        esac
        row+="${row:+ }$e=$v"
    done
    echo "$row"
}
configure_says() { # configure_says ANSWERS-BODY ROW -> nothing when the questionnaire takes it and keeps ROW as asked; why not, when not
    local w rc=0 got
    w=$(mktemp -d)
    git -C "$REPO" ls-files -z | (cd "$REPO" && xargs -0 cp --parents -t "$w")
    sed -i "s|^TLS_CA_BUNDLE=.*|TLS_CA_BUNDLE=$STANDIN/ca.pem|" "$w/services/traefik/certs.sh"   # the stand-in CA, trusted here alone
    ( umask 077; { printf '%s\n' "$1"; cat "$STANDIN/secrets"
      grep -q '^# needs: edge' <<<"$1" && cat "$STANDIN/edge"
      grep -q '^# needs: tunnel' <<<"$1" && cat "$STANDIN/tunnel"; true; } > "$w/answers.env" )
    ( cd "$w" && cp .env.example .env && timeout 300 bash mediastack.sh questionnaire --fresh --answers "$w/answers.env" </dev/null > "$w/out" 2>&1 ) || rc=$?
    if (( rc )); then { grep -E '^\s+\*|FAIL' "$w/out" | sed -n '1,4p' | tr '\n' ' '; echo " (exit $rc)"; }
    else
        got=$(effective_row "$w" "$2")
        if [[ "$got" != "$2" ]]; then   # resolved otherwise: which choices moved, and configure's own words on it
            echo "kept as $(comm -13 <(tr ' ' '\n' <<<"$2" | sort) <(tr ' ' '\n' <<<"$got" | sort) | paste -sd' ' -) — $(grep -E '^(::|OK|WARN) .*(required by|left out|instead|brings|needs)' "$w/out" | sed -E 's/^[A-Z:]+ +//' | sed -n '1,3p' | paste -sd';' -)"
        fi
    fi
    rm -rf "$w"
}

discover() {
    command -v docker >/dev/null && docker compose version >/dev/null 2>&1 || die "--discover needs docker compose (the questionnaire reads the catalogue through it)"
    standin_make; trap 'rm -rf "$STANDIN"' EXIT
    local why f v k a b out
    why=$(configure_says "$(answers_of "$BASE" 0 probe)" "$BASE")
    [[ -z "$why" ]] || die "the most permissive choices are refused — a stand-in or configure is broken: $why"
    for f in "${FACTORS[@]}"; do for v in ${VALUES[$f]}; do   # each value alone beside them: refused here is never a rule
        why=$(configure_says "$(answers_of "$(with "$BASE" "$f=$v")" 0 probe)" "$(with "$BASE" "$f=$v")")
        [[ -z "$why" ]] || die "$f=$v is not kept even beside the most permissive choices — a stand-in, configure, or this script's choices are wrong: $why"
    done; done
    out=$(mktemp)
    printf '# pairs of choices configure refuses or does not keep as asked (scripts/gen-pairs.sh --discover, %s): PAIR TAB why\n' "$(date +%F)" > "$out"
    local -a pairs; mapfile -t pairs < <(all_pairs)
    local i=0
    for k in "${pairs[@]}"; do
        i=$((i + 1)); a=${k%%|*}; b=${k#*|}
        # a pair the base already holds, or of one value beside the base: already proven
        [[ " $BASE " == *" $a "* || " $BASE " == *" $b "* ]] && continue
        why=$(configure_says "$(answers_of "$(with "$BASE" "$a" "$b")" 0 probe)" "$(with "$BASE" "$a" "$b")")
        [[ -z "$why" ]] || printf '%s\t%s\n' "$k" "$why" >> "$out"
        (( i % 25 )) || echo "gen-pairs: $i of ${#pairs[@]} pairs tried" >&2
    done
    mv "$out" "$FORBIDDEN"
    echo "gen-pairs: $(grep -vc '^#' "$FORBIDDEN" || true) forbidden pair(s) — $FORBIDDEN; now: scripts/gen-pairs.sh"
}

check() { # the passes are this script's, every allowed pair in one, none forbidden
    local w rc=0 k missing
    w=$(mktemp -d); trap 'rm -rf "$w"' RETURN
    write_passes "$w"
    diff -r <(cd "$w" && grep -r . --include='g*.answers' . | sort) <(cd "$FIX" && grep -r . --include='g*.answers' . | sort) >/dev/null \
        || { echo "FAIL the generated passes are stale: scripts/gen-pairs.sh rewrites them" >&2; rc=1; }
    local -A covered=() forbidden=()
    while IFS=$'\t' read -r k _; do [[ -z "$k" || "$k" == \#* ]] || forbidden[$k]=1; done < "$FORBIDDEN"
    while read -r row; do while read -r k; do
        [[ -z "${forbidden[$k]:-}" ]] || { echo "FAIL a pass holds a forbidden pair: $k ($row)" >&2; rc=1; }
        covered[$k]=1
    done < <(row_pairs "$row"); done < <(rows)
    missing=$(while read -r k; do [[ -n "${forbidden[$k]:-}${covered[$k]:-}" ]] || echo "$k"; done < <(all_pairs))
    [[ -z "$missing" ]] || { echo "FAIL pairs in no pass: $(paste -sd' ' <<<"$missing")" >&2; rc=1; }
    (( rc )) || echo "OK gen-pairs: $(ls "$FIX"/g*.answers | wc -l) passes, every allowed pair in one ($(all_pairs | wc -l) pairs, ${#forbidden[@]} forbidden by configure)"
    return "$rc"
}

configure_all() {
    command -v docker >/dev/null && docker compose version >/dev/null 2>&1 || die "--configure needs docker compose"
    standin_make; trap 'rm -rf "$STANDIN"' EXIT
    local f why rc=0
    for f in "$FIX"/g*.answers; do
        why=$(configure_says "$(cat "$f")" "$(sed -n '1s/^# matrix pass [^ ]* — generated (scripts\/gen-pairs.sh): //p' "$f")")
        if [[ -n "$why" ]]; then echo "FAIL $(basename "$f" .answers): configure does not take it as asked — $why" >&2; rc=1; fi
    done
    (( rc )) || echo "OK gen-pairs: configure takes every generated pass as asked"
    return "$rc"
}

case "${1:-}" in
    "")          rm -f "$FIX"/g[0-9]*.answers; write_passes "$FIX"; echo "gen-pairs: $(ls "$FIX"/g*.answers | wc -l) passes written ($FIX/g*.answers)" ;;
    --discover)  discover ;;
    --check)     check ;;
    --configure) configure_all ;;
    --rows)      rows ;;
    *) die "usage: scripts/gen-pairs.sh [--discover | --check | --configure | --rows]" ;;
esac
