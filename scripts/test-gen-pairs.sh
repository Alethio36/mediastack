#!/usr/bin/env bash
# test-gen-pairs.sh — the generated passes' builder (scripts/gen-pairs.sh),
# against a forbidden-pairs table of the test's own:
#   * every pair of values configure allows is in a pass; none it refuses is
#   * the same table gives the same passes, every run (deterministic)
#   * a pass's answers: each service named once, the client chosen, the edge
#     and the tunnel said ("# needs:"), an upstream pass's stand-in VPS, one
#     service to churn; the portal and Traefik need the edge's domain
#   * a table that leaves a choice no value is refused, saying which
#
#   scripts/test-gen-pairs.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

printf '# the test'"'"'s own\nsignin=portal|edge=none\tthe portal needs an edge\nsignin=wizarr|media=none\tWizarr needs Jellyfin\nmedia=none|livetv=both\tlive TV needs Jellyfin\n' > "$T/forbidden"
export GEN_PAIRS_FORBIDDEN=$T/forbidden
rows=$(scripts/gen-pairs.sh --rows)
[[ "$rows" == "$(scripts/gen-pairs.sh --rows)" ]] || fail_ "the same table, the same passes"; pass
! grep -E 'signin=portal edge=none|signin=wizarr .*media=none|media=none .*livetv=both' <<<"$rows" >/dev/null \
    || fail_ "a forbidden pair in a pass: $(grep -E 'signin=portal edge=none|signin=wizarr .*media=none|media=none .*livetv=both' <<<"$rows" | sed -n 1p)"; pass
# every allowed pair: each value of each choice beside each value of every other, in some pass
missing=0
for a in "signin=none" "signin=portal" "signin=wizarr"; do
    for b in "edge=traefik" "edge=npm" "edge=tunnel" "edge=upstream" "media=jellyfin" "livetv=dispatcharr" "dns=pihole" "client=none"; do
        grep -E "(^| )$a( .*)? $b( |$)" <<<"$rows" >/dev/null || { echo "  missing: $a with $b" >&2; missing=1; }
    done
done
for b in "livetv=none" "livetv=dispatcharr" "livetv=ersatztv" "arrs=books" "readers=on"; do
    grep -E "media=none .*$b( |$)" <<<"$rows" >/dev/null || { echo "  missing: media=none with $b" >&2; missing=1; }
done
(( ! missing )) || fail_ "allowed pairs in no pass (above)"; pass
(( $(wc -l <<<"$rows") >= 25 && $(wc -l <<<"$rows") <= 40 )) || fail_ "a pass count past the bound: edge (5) x arrs (5) is the floor — got $(wc -l <<<"$rows")"; pass

# a pass's answers
src=$(sed -n '/^answers_of() {/,/^}/p; /^val() {/p; /^ENABLES=/,/WATCHSTATE)$/p; /^UPSTREAM_KITS=/p' scripts/gen-pairs.sh)
eval "$src"
a=$(answers_of "signin=portal edge=upstream vpn=gluetun client=deluge media=jellyfin arrs=extras livetv=both readers=on dns=pihole" 1 g99)
[[ "$(sed -n 1p <<<"$a")" == "# matrix pass g99 — generated"* ]] && grep -qx '# needs: edge' <<<"$a" && grep -qx '# upstream: traefik passthrough' <<<"$a" \
    && grep -qx 'SIGNIN=authentik' <<<"$a" && grep -qx 'DOWNLOAD_CLIENT=deluge' <<<"$a" && grep -qx 'ENABLE_DELUGE=yes' <<<"$a" && grep -qx 'ENABLE_QBITTORRENT=no' <<<"$a" \
    && grep -qx 'ENABLE_TRAEFIK=yes' <<<"$a" && grep -qx 'ENABLE_RADARR_4K=yes' <<<"$a" && grep -qx 'ENABLE_DISPATCHARR=yes' <<<"$a" && grep -qx 'ENABLE_ERSATZTV=yes' <<<"$a" \
    && grep -qx '# churn: radarr' <<<"$a" && ! grep -q '# needs: tunnel' <<<"$a" \
    || fail_ "an upstream portal pass's answers: $(paste -sd'|' <<<"$a")"; pass
[[ "$(grep -c '^ENABLE_' <<<"$a")" == "$(grep -c '^ENABLE_' <<<"$(sort -u <<<"$(grep '^ENABLE_' <<<"$a" | cut -d= -f1)")")" ]] || fail_ "each service named once"; pass
a=$(answers_of "signin=none edge=tunnel vpn=none client=none media=none arrs=none livetv=none readers=off dns=none" 0 g98)
grep -qx '# needs: tunnel' <<<"$a" && ! grep -q '# needs: edge' <<<"$a" && grep -qx 'ENABLE_CLOUDFLARED=yes' <<<"$a" && grep -qx 'ENABLE_GLUETUN=no' <<<"$a" \
    && grep -qx 'DOWNLOAD_CLIENT=' <<<"$a" && ! grep -q '^# churn' <<<"$a" \
    || fail_ "a tunnel pass with nothing else: $(paste -sd'|' <<<"$a")"; pass
grep -qx 'VPN=off' <<<"$a" || fail_ "no VPN in a pass is VPN=off, never gluetun left out alone (configure refuses that): $(paste -sd'|' <<<"$a")"; pass
! grep -q "^VPN=" <<<"$(answers_of "signin=none edge=traefik vpn=gluetun client=qbittorrent media=jellyfin arrs=base livetv=none readers=off dns=none" 0 g97)" || fail_ "a pass with the VPN says nothing of VPN= (on is the default)"; pass

# a table that leaves a choice no value: refused, naming it
printf 'signin=none|dns=none\tx\nsignin=none|dns=pihole\ty\n' > "$T/forbidden"
out=$(scripts/gen-pairs.sh --rows 2>&1) && fail_ "a choice left no value: refused"
[[ "$out" == *"no value of dns fits"* ]] || fail_ "the refusal names the choice: $out"; pass

echo "OK gen-pairs: $checks checks"
