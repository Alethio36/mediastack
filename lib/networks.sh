#!/usr/bin/env bash
# lib/networks.sh — the stack's networks: lib/networks.tsv lists them, each
# service says where it sits with labels (mediastack.zone, .bridges, .links),
# vpn_gen writes the membership, and this file reads the registry, checks the
# fixed ranges and addresses, and moves an install onto them. Sourced by the
# entrypoint; relies on lib/common.sh's env_* and cidr_has (entrypoint).

NETWORKS_FILE="$SCRIPT_DIR/lib/networks.tsv"
NET_PREFIX="mediastack-"   # a network's Docker name: mediastack-<name>
# what older versions made, removed when found — an entry stays for good: an install from before it may upgrade any day (scripts/test-upgrade-path.sh)
NET_LEGACY=(mediastack)    # before the zones (29 Nov 2026, H2): one network, now mediastack-backend — removed at the next up
NET_RETIRED=(mediastack-docker)   # networks the stack no longer makes, nothing restarted for them: Traefik's Docker proxy's (step 12a.2, 7 Dec 2026)

net_rows() { grep -vE '^(#|[[:space:]]*$)' "$NETWORKS_FILE"; }   # name TAB kind TAB internal TAB addresses TAB purpose
net_names() { net_rows | cut -f1; }
net_field() { net_rows | awk -F'\t' -v n="$1" -v c="$2" '$1 == n { print $c }'; }   # net_field NAME COLUMN-NUMBER
net_fixed() { net_rows | awk -F'\t' '$4 != "auto" { print $1 }'; }                   # the networks with a fixed range
net_addresses() { net_field "$1" 4; }                                                # the settings holding its fixed addresses
net_key() { local n=${1^^}; echo "MEDIASTACK_${n//-/_}_$2"; }                        # net_key NAME SUBNET|IP_RANGE -> its setting

net_labels() { # net_labels SVC BASE-JSON -> zone|bridges|links, as its labels say (short names, space-separated)
    jq -r --arg s "$1" '.services[$s].labels as $l
        | "\($l["mediastack.zone"] // "")|\($l["mediastack.bridges"] // "")|\($l["mediastack.links"] // "")"' <<<"$2"
}
net_members() { # net_members SVC BASE-JSON [NAME...] -> the Docker names of its networks, comma-separated (its labels, then NAME...)
    local zone bridges links
    IFS='|' read -r zone bridges links <<<"$(net_labels "$1" "$2")"
    net_members_of "$1" "$zone" "$bridges" "$links" "${@:3}"
}
net_members_of() { # net_members_of SVC ZONE BRIDGES LINKS [NAME...] — net_members from labels already read (vpn_gen reads every service's in one jq)
    local zone=$2 n out="" seen=" "
    [[ -n "$zone$4" ]] || zone=backend   # one that says nothing (your own, from before the zones): the backend, never the frontend
    for n in $zone $3 $4 "${@:5}"; do
        # NET_KNOWN: the registry's names, when the caller read them once
        if [[ -n "${NET_KNOWN:-}" ]]; then [[ "$NET_KNOWN" == *" $n "* ]]; else [[ -n "$(net_field "$n" 2)" ]]; fi \
            || die "$1 names the network '$n', which lib/networks.tsv does not have"
        [[ "$seen" == *" $n "* ]] && continue
        seen+="$n "; out+="${out:+, }$NET_PREFIX$n"
    done
    echo "$out"
}

network_problems() { # the fixed networks' ranges and addresses, as .env sets them — one line per problem
    # bytewise: the pair test below takes each pair once only if no two names collate
    # equal — some locales tie distinct strings, and the overlap went unchecked (a code review, Dec 2026)
    local LC_ALL=C n o sub rng osub k a
    for n in $(net_fixed); do
        sub=$(env_get "$(net_key "$n" SUBNET)"); rng=$(env_get "$(net_key "$n" IP_RANGE)")
        cidr_has "$sub" "${rng%/*}" || echo "$(net_key "$n" IP_RANGE) ($rng) is not inside $(net_key "$n" SUBNET) ($sub)"
        for k in $(net_addresses "$n"); do   # the fixed addresses: in the network, never in the pool
            a=$(env_get "$k")
            cidr_has "$sub" "$a" || echo "$k ($a) is not inside $(net_key "$n" SUBNET) ($sub)"
            ! cidr_has "$rng" "$a" || echo "$k ($a) is inside $(net_key "$n" IP_RANGE) ($rng) — a container could take it first"
        done
        for o in $(net_fixed); do   # each zone a range of its own
            [[ "$o" > "$n" ]] || continue
            osub=$(env_get "$(net_key "$o" SUBNET)")
            if cidr_has "$sub" "${osub%/*}" || cidr_has "$osub" "${sub%/*}"; then
                echo "$(net_key "$n" SUBNET) ($sub) and $(net_key "$o" SUBNET) ($osub) overlap — each network needs a range of its own"
            fi
        done
    done
    # two fixed addresses on one network: never the same one
    for n in $(net_fixed); do for k in $(net_addresses "$n"); do printf '%s %s %s\n' "$n" "$(env_get "$k")" "$k"; done; done \
        | sort | awk '{ key = $1 " " $2 } key == prev { print pk " and " $3 " are the same address (" $2 ")" } { prev = key; pk = $3 }'
    return 0
}

net_retired_remove() { # after up: a network the stack no longer makes goes; one something outside the stack still uses is said and kept
    local n
    for n in "${NET_RETIRED[@]}"; do
        sudo docker network inspect "$n" >/dev/null 2>&1 || continue
        if sudo docker network rm "$n" >/dev/null 2>&1; then info "removed the network $n (the stack no longer makes it)"
        else warn "the network $n is no longer the stack's, but something still uses it — kept: sudo docker network inspect $n"; fi
    done
    return 0
}

network_ensure() { # before anything starts: a network moved to another range, or one renamed, goes once (every container restarts)
    local bad n want cur moved="" old legacy=""
    bad=$(network_problems); [[ -z "$bad" ]] || die "the stack's network settings in .env disagree:
$bad"
    for n in $(net_fixed); do
        want=$(env_get "$(net_key "$n" SUBNET)")
        cur=$(sudo docker network inspect "$NET_PREFIX$n" --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}' 2>/dev/null | awk '{print $1}' || true)   # soft read: no network yet — up creates it
        [[ -z "$cur" || "$cur" == "$want" ]] || moved+="${moved:+, }$NET_PREFIX$n ($cur -> $want)"
    done
    for old in "${NET_LEGACY[@]}"; do sudo docker network inspect "$old" >/dev/null 2>&1 && legacy+="${legacy:+ }$old"; done
    [[ -n "$moved$legacy" ]] || return 0
    [[ -z "$moved" ]] || warn "the stack's networks move to their ranges ($moved) so Traefik keeps its addresses — a one-time restart of every container"
    [[ -z "$legacy" ]] || warn "the stack's one network ($legacy) splits into zones — edge, frontend, backend (lib/networks.tsv) — a one-time restart of every container"
    # every container restarts: whoever is using an app is asked about first (lib/interrupt.sh)
    interrupt_gate "the networks' move" everyone \
        || die "the networks were not moved, nothing was restarted — run up again once they have finished (or: ./mediastack.sh up --now)"
    DC down --remove-orphans >/dev/null
    for old in $legacy; do
        sudo docker network rm "$old" >/dev/null || die "could not remove the old network $old — a container outside the stack is still on it: sudo docker network inspect $old"
    done
    ok "old networks removed; 'up' makes the new ones"
}
