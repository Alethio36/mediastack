#!/usr/bin/env bash
# lib/roles.sh — wiring by role. A provider ships, per consumer type, how that
# consumer reaches it: services/<provider>/provides/<role>.<consumer>.json.
# A template is data and {placeholders} only — anything that needs a decision
# is code in the provider's or the consumer's folder. The consumer's code is
# written once against the role, so a new provider is a new folder.
# Sourced by the entrypoint; relies on lib/common.sh, lib/addr.sh and the
# svc_* helpers at call time.
#
# Placeholders (the whole vocabulary — anything else fails loud):
#   {self.host} {self.port} {self.addr}   how the consumer reaches the provider
#                                         (VPN-aware: svc_host / svc_cport / svc_addr);
#                                         a value that is exactly "{self.port}" becomes a number
#   {env.NAME}                            a setting from .env
#
# The roles are the relations of lib/relations.tsv, and who consumes one is
# what each service's wire.tsv says (lib/wirefile.sh) — no list here. A
# relation's setting (lib/relations.tsv) names the provider the stack uses
# when several are enabled (empty: the first in priority order); the others'
# entries are switched off.

role_consumers() { rel_consumers_of "$1" | paste -sd' ' -; }                    # role_consumers ROLE -> its consumers' families, space-separated
role_setting() { rel_load; echo "${REL_SETTING[$1]:-}"; }                       # role_setting ROLE -> the .env setting that picks its provider ("" when none)

role_file() { echo "$(wf_dir "$1")/provides/$2.$3.json"; }   # role_file PROVIDER ROLE CONSUMER — in its folder: the stack's own, or a household's (custom/services/)

role_providers() { # role_providers ROLE -> its enabled providers (the services whose wire.tsv offers it), by priority (a provides/ROLE.*.json's .priority, 50 without one), then name
    # every offerer, template or not: media-server and captcha-solver have none,
    # and a pick from templates alone found no Jellyfin (13 Dec 2026)
    local p f pr
    for p in $(rel_offered_by "$1"); do
        svc_enabled "$p" || continue
        pr=50
        for f in "$(wf_dir "$p")/provides/$1".*.json; do
            if [[ -e "$f" ]]; then pr=$(jq -r '.priority // 50' "$f"); break; fi
        done
        printf '%s\t%s\n' "$pr" "$p"
    done | sort -n -k1,1 -k2,2 | cut -f2
}

role_all_providers() { # role_all_providers ROLE CONSUMER -> every provider shipping a template for it, enabled or not, in name order
    local p
    for p in $(rel_offered_by "$1"); do
        if [[ -e "$(role_file "$p" "$1" "$2")" ]]; then echo "$p"; fi
    done
}

role_pick() { role_pick_set "$1"; echo "$ROLE_PICKED"; }   # role_pick ROLE -> the one provider the stack uses ("" when none is enabled); dies on a setting it cannot honour
ROLE_PICKED=""
role_pick_set() { # role_pick_set ROLE — ROLE_PICKED: role_pick's answer, in this shell: its die ends the run, not a $( ) around it
    local var want="" enabled
    var=$(role_setting "$1")
    if [[ -n "$var" ]]; then want=$(env_get "$var"); fi
    enabled=$(role_providers "$1")
    if [[ -n "$want" ]]; then
        grep -qx "$want" <<<"$enabled" \
            || die "$var=$want, but $want is not an enabled $1 (enabled: ${enabled//$'\n'/ }) — enable it, or change it: ./mediastack.sh configure"
        ROLE_PICKED=$want
    else
        ROLE_PICKED=$(head -1 <<<"$enabled")
    fi
}

# disable takes a provider out of the setting that names it (a setting naming
# a provider that no longer runs stops wire: found by the install matrix, 30 Nov
# 2026 — `disable deluge` with DOWNLOAD_CLIENT=deluge), and enable puts it back:
# disabling loses nothing. Saved in local/state, one per setting.
ROLE_CHOICE_STATE=role-choice
role_choice_release() { # role_choice_release SVC save|purge — with SVC no longer enabled: a setting naming it cleared (the next in priority order is used), saved for enable unless purged
    local r var next
    rel_load
    for r in "${!REL_SETTING[@]}"; do
        var=${REL_SETTING[$r]}
        # purged: nothing of it is kept, a choice saved by an earlier disable included
        if [[ "$2" == purge && "$(state_get "$ROLE_CHOICE_STATE.$var")" == "$1" ]]; then state_del "$ROLE_CHOICE_STATE.$var"; fi
        [[ "$(env_get "$var")" == "$1" ]] || continue
        env_set "$var" ""
        next=$(role_pick "$r")
        if [[ "$2" == save ]]; then
            state_set "$ROLE_CHOICE_STATE.$var" "$1"
            info "$var was $1: cleared — the $r now is ${next:-none} (first in priority order); enabling $1 makes it $1 again"
        else
            info "$var was $1: cleared — the $r now is ${next:-none} (first in priority order)"
        fi
    done
    return 0
}
role_choice_restore() { # role_choice_restore SVC — enable: a setting disable cleared for SVC names it again, unless another was chosen since
    local r var saved cur
    rel_load
    for r in "${!REL_SETTING[@]}"; do
        var=${REL_SETTING[$r]}; saved=$(state_get "$ROLE_CHOICE_STATE.$var")
        [[ "$saved" == "$1" ]] || continue
        state_del "$ROLE_CHOICE_STATE.$var"
        cur=$(env_get "$var")
        if [[ -z "$cur" ]]; then env_set "$var" "$1"; info "$var is $1 again, as before it was disabled"
        else info "$var stays $cur (chosen since $1 was disabled)"; fi
    done
    return 0
}

role_pick_note() { # role_pick_note ROLE -> one line naming the choice, when there is one to make
    local chosen others
    chosen=$(role_pick "$1")
    others=$(role_providers "$1" | { grep -vx "$chosen" || true; } | paste -sd' ' -)   # none left is no error
    [[ -n "$others" ]] || return 0
    if [[ -n "$(role_setting "$1")" ]]; then info "$1: $chosen (also enabled: $others) — change: ./mediastack.sh configure, then: ./mediastack.sh wire"
    else info "$1: $chosen (also enabled: $others — the first in priority order is the one wired)"; fi
}

role_entry_name() { # role_entry_name PROVIDER ROLE CONSUMER -> the name its entry carries in the consumer (no resolving needed)
    jq -r '.name' "$(role_file "$@")"
}

role_env_names() { # role_env_names PROVIDER ROLE CONSUMER -> the .env settings its template reads
    { grep -oE '\{env\.[A-Z0-9_]+\}' "$(role_file "$@")" || true; } | sed -E 's/\{env\.([A-Z0-9_]+)\}/\1/' | sort -u   # none is no error
}

role_env_missing() { # role_env_missing PROVIDER ROLE CONSUMER -> the settings it needs that .env leaves empty
    local v; for v in $(role_env_names "$@"); do [[ -n "$(env_get "$v")" ]] || echo "$v"; done
}

role_template_problem() { # role_template_problem PROVIDER ROLE CONSUMER -> why its template cannot be used (nothing when it can)
    local f bad
    f=$(role_file "$@")
    [[ -r "$f" ]] || { echo "$1 ships no $2 template for $3 ($f)"; return 0; }
    jq -e . "$f" >/dev/null 2>&1 || { echo "$f is not valid JSON"; return 0; }
    # the template's own placeholders, checked before anything is filled in (a
    # value from .env is never read as one)
    bad=$({ grep -oE '\{[^{}" ]+\}' "$f" || true; } | { grep -vxE '\{self\.(host|port|addr)\}|\{env\.[A-Z0-9_]+\}' || true; } | sort -u | paste -sd' ' -)   # none is no error
    [[ -z "$bad" ]] || echo "$f uses placeholders that do not exist: $bad"
}
role_entry() { # role_entry PROVIDER ROLE CONSUMER -> the template, resolved (JSON); dies on an unknown placeholder
    local p="$1" f v bad
    rel_load
    [[ -n "${REL_SHAPE[$2]:-}" ]] || die "role: unknown role '$2' (lib/relations.tsv: ${REL_NAMES[*]})"
    [[ " $(role_consumers "$2") " == *" $3 "* ]] || die "role: $3 is no consumer of $2 (its consumers: $(role_consumers "$2"))"
    f=$(role_file "$@")
    bad=$(role_template_problem "$@")
    [[ -z "$bad" ]] || die "role: $bad"
    # the settings reach jq on its stdin, one "NAME<TAB>value" a line, never on
    # its command line: they hold passwords (printf is a builtin)
    for v in $(role_env_names "$@"); do printf '%s\t%s\n' "$v" "$(env_get "$v")"; done \
    | jq -Rnc --slurpfile tmpl "$f" --arg host "$(svc_host "$p")" --arg addr "$(svc_addr "$p")" --argjson port "$(svc_cport "$p")" '
        ([inputs | split("\t") | {(.[0]): (.[1:] | join("\t"))}] | add // {}) as $env
        | ({host: $host, addr: $addr, port: ($port | tostring)}) as $self
        | $tmpl[0]
        | walk(if type == "string" then
                   if . == "{self.port}" then $port
                   else gsub("\\{self\\.(?<k>host|addr|port)\\}"; $self[.k]) | gsub("\\{env\\.(?<k>[A-Z0-9_]+)\\}"; $env[.k])
                   end
               else . end)'
}

role_login_fields() { # role_login_fields LIST-JSON ENTRY-NAME ENTRY-JSON -> field=value lines to re-send on a re-point
    # an entry that authenticates by API key takes no username/password (the
    # arrs and Prowlarr reject both at once); otherwise the template's own login
    [[ -n "$(arr_entry_field "$1" "$2" apiKey)" ]] && return 0
    jq -r '.fields | to_entries[] | select(.key == "username" or .key == "password") | "\(.key)=\(.value)"' <<<"$3"
}

# A provider's API key its clients sign in with (qBittorrent's): the clients
# that hold its current one are listed in state (role-key-given-<provider>).
# The provider's code empties the list when its key changes; a consumer's
# connect gives the key to an entry not on it, once — never every run (a
# second wire writes nothing). An entry's key is never read back: the apps
# mask it. A client is named as wire names it (sonarr-4k, prowlarr, cleanuparr).
role_key_given() { [[ " $(state_get "role-key-given-$1") " == *" $2 "* ]]; }   # role_key_given PROVIDER CLIENT -> rc 0: it holds the current key
role_key_mark() { # role_key_mark PROVIDER CLIENT — CLIENT holds the current key now
    role_key_given "$1" "$2" && return 0
    local had; had=$(state_get "role-key-given-$1")
    state_set "role-key-given-$1" "${had:+$had }$2"
}
role_key_reset() { state_del "role-key-given-$1"; }   # role_key_reset PROVIDER — its key changed: no client holds it

dl_login_follow() { # dl_login_follow PROVIDER — after a download client's login changed (set-credentials): every copy of it follows —
    # the arr family's entries (by mediastack's own entry name), then each enabled
    # service's <svc>_dl_login_resync PROVIDER, found by its name (Cleanuparr, LazyLibrarian)
    local s
    arr_dl_login_resync "$1"
    for s in $(svc_enabled_managed); do
        if declare -F "${s//-/_}_dl_login_resync" >/dev/null; then "${s//-/_}_dl_login_resync" "$1"; fi
    done
    return 0
}

# ---- connecting (docs/design-wire.md) ----
# relation_connect is the one way a consumer gets its provider: the relation
# picks it, a provider still without its credentials is said once and left
# for the full run that makes them, and the connect of whichever app's API is
# called does the rest — <family>_<relation>_connect PROVIDER CONSUMER, the
# consumer's family first. Called by wire's loop (lib/wire.sh: wire_turn) at
# the turn of the app whose code connects; a connect that must stop what
# follows it says so with wire_halt.
REL_NOTED=" "
relation_connect() { # relation_connect CONSUMER REL — each provider it gets connected (a connect that stops what follows: wire_halt)
    local c=$1 r=$2 how p fn fam
    local -a ps=()
    rel_load
    how=$(rel_wants "$c" "$r") || die "relation_connect: $c's wire.tsv neither needs nor wants $r"
    if [[ "${REL_CHOOSE[$r]}" == one ]]; then
        p=$(role_pick "$r"); [[ -z "$p" ]] || ps=("$p")
        if [[ -n "$p" && "$REL_NOTED" != *" $r "* ]]; then REL_NOTED+="$r "; role_pick_note "$r"; fi
    else
        for p in $(rel_offered_by "$r"); do svc_enabled "$p" && ps+=("$p"); done
    fi
    if (( ${#ps[@]} == 0 )); then
        # none picked while one that offers it is enabled: the pick is wrong, and
        # a want would pass quietly with nothing connected — said, never quiet
        # (13 Dec 2026: the pick read only templated providers, and Prowlarr's
        # FlareSolverr proxy went unconnected from 3a on, unnoticed)
        local on=""
        for p in $(rel_offered_by "$r"); do svc_enabled "$p" && on+="$p "; done
        if [[ -n "$on" ]]; then
            wfail "$c $how""s a $r and ${on% } offers it, enabled — yet none was picked: nothing connected (a bug in the pick: ./mediastack.sh support, and report it)"
            return 0
        fi
        if [[ "$how" == want ]]; then
            # wanted, none enabled: what an earlier wire connected is undone where
            # code for it exists (an app pointed at a provider that is gone would
            # fail), else left as it is, quietly (every wire would say it)
            for p in $(rel_offered_by "$r"); do
                fn=$(rel_code "$c" "$r" "$p" disconnect) || continue
                fam=$(rel_code_family "$fn" "$c" "$p"); wire_session "$fam"
                [[ "${WIRE_SESSION[$fam]}" == ok ]] || continue   # its app has no session this run (said)
                "$fn" "$p" "$c"
            done
            return 0
        fi
        wfail "$c needs a $r, and none is enabled — enable one of: $(rel_offered_by "$r" | paste -sd' ' -)"
        return 0
    fi
    for p in "${ps[@]}"; do rel_connect_one "$c" "$r" "$p"; done
}

rel_connect_one() { # CONSUMER REL PROVIDER — one pair: a provider still without its credentials said once, else the connect of the app whose API is called
    local c=$1 r=$2 p=$3 fam miss fn why
    fam=$(wf_family "$c")
    # a household's own provider (docs/your-own-app.md): its template checked
    # before it is used — one the stack's providers ship for this consumer, it
    # must ship too, and usable; else said once, left out, the run goes on
    if [[ "${WF_OWN[$p]:-0}" == 1 ]] && { [[ -e "$(role_file "$p" "$r" "$fam")" ]] || rel_core_templates "$r" "$fam"; }; then
        why=$(role_template_problem "$p" "$r" "$fam")
        if [[ -n "$why" ]]; then
            if [[ "$REL_NOTED" != *" $r:$p:$fam:refused "* ]]; then
                REL_NOTED+="$r:$p:$fam:refused "
                warn "your own service $p offers $r, but $why — $c is left without it (best effort: docs/your-own-app.md)"
            fi
            return 0
        fi
    fi
    if [[ -e "$(role_file "$p" "$r" "$fam")" ]]; then
        miss=$(role_env_missing "$p" "$r" "$fam" | paste -sd' ' -)
        if [[ -n "$miss" ]]; then
            if [[ "$REL_NOTED" != *" $r:$p:pending "* ]]; then
                REL_NOTED+="$r:$p:pending "
                if (( WIRE_DRY )); then w_pends "$p: $r previews pend on its credentials ($miss) — they're created earlier in the same real run"
                else warn "$p credentials not set ($miss; scoped run?) — $r wiring skipped; a full 'wire' sets them"; fi
            fi
            return 0
        fi
    fi
    if ! fn=$(rel_code "$c" "$r" "$p" connect); then
        # a household's own: joining here would mean calling its API, which the stack has no code for
        if [[ "${WF_OWN[$c]:-0}" == 1 ]]; then
            warn "your own service $c wants $r, which connects by calling its own API — the stack has no code for it; left out (best effort: docs/your-own-app.md)"
            return 0
        fi
        die "wire: nothing connects $c to $p for $r — neither ${fam}_${r//-/_}_connect nor $(wf_family "$p")_${r//-/_}_connect exists"
    fi
    fam=$(rel_code_family "$fn" "$c" "$p"); wire_session "$fam"
    [[ "${WIRE_SESSION[$fam]}" == ok ]] || return 0   # its app has no session this run (said)
    if [[ "${WF_OWN[$p]:-0}" == 1 ]]; then wire_own_said "$p" "$r"; fi
    "$fn" "$p" "$c"
}
rel_core_templates() { # rel_core_templates REL CONSUMER-FAMILY -> rc 0 when a provider of the stack's own ships a template of REL for it
    local p
    for p in $(rel_offered_by "$1"); do
        [[ "${WF_OWN[$p]:-0}" == 1 ]] && continue
        [[ -e "$(role_file "$p" "$1" "$2")" ]] && return 0
    done
    return 1
}
WIRE_OWN_STATE=wire-own-joined   # local/state: "SVC:REL" each a household's own service was said to join
wire_own_said() { # wire_own_said SVC REL — a household's own service joins REL: said once ever (a real run remembers it), never every run
    local have; have=" $(state_get "$WIRE_OWN_STATE") "
    [[ "$have" == *" $1:$2 "* ]] && return 0
    info "your own service '$1' joins $2 — best effort: checked before it is applied; when it breaks, the stack's own services are kept working (docs/your-own-app.md)"
    (( WIRE_DRY )) || state_set "$WIRE_OWN_STATE" "$(xargs <<<"$have $1:$2")"
}
rel_code_family() { # rel_code_family FUNCTION CONSUMER PROVIDER -> the family whose code it is (rel_code's pick)
    local f; f=$(wf_family "$2")
    if [[ "$1" == "${f//-/_}_"* ]]; then echo "$f"; else wf_family "$3"; fi
}


rel_code() { # rel_code CONSUMER REL PROVIDER VERB -> the function that does VERB for the pair: the consumer family's, else the provider's (the app whose API is called); rc 1: neither
    rel_fn "$1" "$2" "$4" || rel_fn "$3" "$2" "$4"
}
