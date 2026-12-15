#!/usr/bin/env bash
# shellcheck disable=SC2034  # REL_CHOOSE, REL_SETTING and WF_OWN are read by lib/roles.sh; WF_BLIND by lib/wire.sh
# lib/wirefile.sh — what each service relates to (docs/design-wire.md): its
# wire.tsv, read against the relations defined in lib/relations.tsv.
#
#   services/<svc>/wire.tsv           the stack's own
#   custom/services/<svc>/wire.tsv    a household's own service — best effort:
#                                     a wrong file is said and left out, never
#                                     the run's stop
#
# A wire.tsv, tab-separated, one line each (# comments and blank lines allowed):
#   format  1                 first, always — a newer one is refused
#   need    RELATION          required: nothing enabled offers it -> wire stops
#   want    RELATION          optional: connected when something offers it
#   offer   RELATION          it provides it
#   after   SERVICE           its own setup waits for that one's
#   family  NAME              its relation code and templates are shared under NAME
#                             (the arr instances: family arr)
#   blind                     its setup writes without reading back
# Anything else stops wire on a file of the stack's own, named with its line.
#
# Read once per run, on first use (rel_load): a verb that never wires never
# reads them, so a broken own file cannot stop `doctor` or `uninstall`.
# Sourced by the entrypoint before lib/roles.sh.
WIREFILE_FORMAT=1
REL_LOADED=0
declare -A REL_SHAPE=() REL_CHOOSE=() REL_SETTING=()
REL_NAMES=()
declare -A WF_NEED=() WF_WANT=() WF_OFFER=() WF_AFTER=() WF_FAMILY=() WF_BLIND=() WF_FILE=() WF_OWN=() WF_RELS=()
WF_SERVICES=()

rel_registry_load() { # lib/relations.tsv into REL_*; dies on a malformed row
    local name shape choose setting meaning n=0
    REL_NAMES=(); REL_SHAPE=(); REL_CHOOSE=(); REL_SETTING=()
    while IFS=$'\t' read -r name shape choose setting meaning; do
        n=$((n + 1))
        [[ -z "$name" || "$name" == \#* ]] && continue
        [[ "$name" =~ ^[a-z][a-z0-9-]*$ ]] || die "lib/relations.tsv line $n: '$name' is no relation name (lowercase words joined by -)"
        [[ "$shape" == pair || "$shape" == gather ]] || die "lib/relations.tsv line $n: shape '$shape' (pair or gather)"
        [[ "$choose" == one || "$choose" == all ]] || die "lib/relations.tsv line $n: choose '$choose' (one or all)"
        [[ -n "$setting" && -n "$meaning" ]] || die "lib/relations.tsv line $n: a setting (- for none) and a meaning"
        [[ -z "${REL_SHAPE[$name]:-}" ]] || die "lib/relations.tsv line $n: '$name' defined twice"
        REL_SHAPE[$name]=$shape; REL_CHOOSE[$name]=$choose
        [[ "$setting" == - ]] || REL_SETTING[$name]=$setting
        REL_NAMES+=("$name")
    done < "$SCRIPT_DIR/lib/relations.tsv"
}

wf_refuse() { # OWN FILE LINE MESSAGE — a file of the stack's own stops wire; a household's own is said once and left out (rc 1)
    if [[ "$1" == 1 ]]; then
        warn "your own service's $2 line $3: $4 — it is left out of wire (best effort: docs/your-own-app.md)"
        return 1
    fi
    die "$2 line $3: $4"
}

wf_read() { # SVC FILE OWN — one wire.tsv into WF_*; rc 1: a household's own file refused (said)
    local svc=$1 f=$2 own=$3 n=0 word val extra seen_format=0 known
    local need="" want="" offer="" after="" family="" blind=0 rels=""
    while IFS=$'\t' read -r word val extra || [[ -n "$word" ]]; do
        n=$((n + 1))
        word=${word%$'\r'}; val=${val%$'\r'}
        [[ -z "$word" || "$word" == \#* ]] && continue
        [[ -z "$extra" ]] || { wf_refuse "$own" "$f" "$n" "more than two fields (tab-separated: a word and its value)"; return 1; }
        if (( ! seen_format )); then
            [[ "$word" == format ]] || { wf_refuse "$own" "$f" "$n" "the first line must be 'format<TAB>$WIREFILE_FORMAT'"; return 1; }
            [[ "$val" =~ ^[0-9]+$ ]] || { wf_refuse "$own" "$f" "$n" "format '$val' is no number"; return 1; }
            (( val <= WIREFILE_FORMAT )) || { wf_refuse "$own" "$f" "$n" "format $val is newer than this stack reads ($WIREFILE_FORMAT) — update mediastack"; return 1; }
            seen_format=1; continue
        fi
        case "$word" in
            need|want|offer)
                [[ -n "${REL_SHAPE[$val]:-}" ]] || { wf_refuse "$own" "$f" "$n" "'$val' is no relation (lib/relations.tsv: ${REL_NAMES[*]})"; return 1; }
                case "$word" in
                    need)  need+=" $val"; rels+=" $val" ;;   # rels: its needs and wants in file order, the order its connects run in
                    want)  want+=" $val"; rels+=" $val" ;;
                    offer) offer+=" $val" ;;
                esac ;;
            after)
                [[ -d "$SCRIPT_DIR/services/$val" || -d "$SCRIPT_DIR/custom/services/$val" ]] \
                    || { wf_refuse "$own" "$f" "$n" "after '$val': no such service"; return 1; }
                after+=" $val" ;;
            family)
                [[ "$val" =~ ^[a-z][a-z0-9-]*$ ]] || { wf_refuse "$own" "$f" "$n" "family '$val' (lowercase, - between words)"; return 1; }
                [[ -z "$family" ]] || { wf_refuse "$own" "$f" "$n" "a second family line"; return 1; }
                family=$val ;;
            blind)
                [[ -z "$val" ]] || { wf_refuse "$own" "$f" "$n" "blind takes no value"; return 1; }
                blind=1 ;;
            format) wf_refuse "$own" "$f" "$n" "a second format line"; return 1 ;;
            *) known="need want offer after family blind"
               wf_refuse "$own" "$f" "$n" "unknown word '$word' (the words: format $known)"; return 1 ;;
        esac
    done < "$f"
    (( seen_format )) || { wf_refuse "$own" "$f" 1 "no format line"; return 1; }
    WF_NEED[$svc]=${need# }; WF_WANT[$svc]=${want# }; WF_OFFER[$svc]=${offer# }
    WF_AFTER[$svc]=${after# }; WF_FAMILY[$svc]=${family:-$svc}; WF_BLIND[$svc]=$blind
    WF_RELS[$svc]=${rels# }
    WF_FILE[$svc]=$f; WF_OWN[$svc]=$own
    WF_SERVICES+=("$svc")
}

rel_load() { # the registry and every wire.tsv, once per run
    (( REL_LOADED )) && return 0
    local f svc
    rel_registry_load
    WF_SERVICES=()
    for f in "$SCRIPT_DIR"/services/*/wire.tsv; do
        [[ -e "$f" ]] || continue
        svc=${f%/wire.tsv}; svc=${svc##*/}
        wf_read "$svc" "$f" 0
    done
    for f in "$SCRIPT_DIR"/custom/services/*/wire.tsv; do
        [[ -e "$f" ]] || continue
        svc=${f%/wire.tsv}; svc=${svc##*/}
        [[ -z "${WF_FILE[$svc]:-}" ]] || { warn "custom/services/$svc/wire.tsv: a service of the stack's own has that name — yours is left out"; continue; }
        wf_read "$svc" "$f" 1 || true   # refused: said, left out
    done
    REL_LOADED=1
}

wf_family() { rel_load; echo "${WF_FAMILY[$1]:-$1}"; }
wf_dir() { rel_load; if [[ -n "${WF_FILE[$1]:-}" ]]; then dirname "${WF_FILE[$1]}"; else echo "$SCRIPT_DIR/services/$1"; fi; }   # wf_dir SVC -> its folder: the stack's own (services/) or a household's (custom/services/)   # wf_family SVC -> the name its relation code and templates go by

rel_consumers_of() { # rel_consumers_of REL -> the families that need or want it, once each, in name order
    rel_load
    local s
    for s in "${WF_SERVICES[@]}"; do
        [[ " ${WF_NEED[$s]} ${WF_WANT[$s]} " == *" $1 "* ]] && echo "${WF_FAMILY[$s]}"
    done | sort -u
}

rel_offered_by() { # rel_offered_by REL -> every service that offers it (enabled or not), in name order
    rel_load
    local s
    for s in "${WF_SERVICES[@]}"; do
        [[ " ${WF_OFFER[$s]} " == *" $1 "* ]] && echo "$s"
    done | sort
}

rel_wants() { # rel_wants SVC REL -> need|want, or rc 1 when it relates to REL in neither way
    rel_load
    if [[ " ${WF_NEED[$1]:-} " == *" $2 "* ]]; then echo need
    elif [[ " ${WF_WANT[$1]:-} " == *" $2 "* ]]; then echo want
    else return 1; fi
}

rel_fn() { # rel_fn APP REL VERB -> the function APP's family keeps for it (<family>_<relation>_<verb>, - as _), or rc 1
    local fn
    fn="$(wf_family "$1")_${2}_$3"; fn=${fn//-/_}
    declare -F "$fn" >/dev/null || return 1
    echo "$fn"
}

rel_edges() { # the order a pair needs, one "first then" per line: the app whose API is called connects once the other's own setup is done — the consumer's code after its provider, the provider's after its consumer; after lines too
    local s r p
    for s in "${WF_SERVICES[@]}"; do
        printf '%s %s\n' "$s" "$s"
        for r in ${WF_NEED[$s]} ${WF_WANT[$s]}; do
            for p in $(rel_offered_by "$r"); do
                if rel_fn "$s" "$r" connect >/dev/null; then printf '%s %s\n' "$p" "$s"
                elif rel_fn "$p" "$r" connect >/dev/null; then printf '%s %s\n' "$s" "$p"
                else printf '%s %s\n' "$p" "$s"; fi
            done
        done
        for p in ${WF_AFTER[$s]}; do printf '%s %s\n' "$p" "$s"; done
    done
}

rel_order() { # the families of the enabled services that relate to anything, in the order their pairs need (rel_edges, tsort): wire's turns; dies on a cycle, naming it
    # by family: an arr instance's turn is the family's (its setup sets up every
    # instance), and the instances share their lines, so their edges agree
    rel_load
    local out
    out=$(
        rel_edges | while read -r a b; do
            if svc_enabled "$a" && svc_enabled "$b"; then echo "${WF_FAMILY[$a]} ${WF_FAMILY[$b]}"; fi   # an if: a last line not enabled is no failed loop (pipefail)
        done | tsort 2>&1
    ) || die "wire: the services' wire.tsv files make a cycle — $(awk '/^tsort:/ && !/loop/ { sub(/^tsort: /, ""); printf "%s ", $0 }' <<<"$out")"
    [[ -z "$out" ]] || grep -v '^tsort:' <<<"$out"   # nothing enabled: no turns, not one empty one
}
