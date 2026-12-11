#!/usr/bin/env bash
# lib/unwire.sh — what other apps hold for a service, taken out when it is
# disabled and put back when it is enabled again.
#
# `wire` connects a service to the apps that use it: Prowlarr's app for an arr,
# Seerr's server for a Radarr, Cleanuparr's connection, Jellyfin's tuner for a
# live TV source, Prowlarr's proxy for FlareSolverr. `disable` used to remove
# the container only: those entries stayed, pointing at nothing — Seerr's dead
# 4K server broke 4K requests, Prowlarr's dead proxy failed every indexer
# behind it (the reverse drill, 29 Nov 2026).
#
# Nothing a user changed is lost: each entry is saved whole before it is taken
# out (local/state/unwired/<service>/, folders 700, files 600), and `wire` — run by `enable`
# — puts it back as it was, its address and key then kept current as ever.
# `disable <svc> --purge` deletes instead, saves nothing, and deletes the
# service's config folder too.
#
# A consumer takes part by defining, in its own service file:
#   <consumer>_links PROVIDER        -> one JSON per line, {"kind":K,"entry":E}:
#                                       what mediastack made in it for PROVIDER
#                                       (rc 1: unreadable, the reason on stdout)
#   <consumer>_link_drop KIND ENTRY  -> takes it out
#   <consumer>_link_restore PROVIDER KIND ENTRY -> puts a saved one back
#                                       (rc 1: refused, the app's answer on stdout)
# and calling `unwire_restore <consumer>` in its wire step, once it answers,
# before it creates what is missing. Sourced by the entrypoint; relies on
# lib/common.sh and lib/wire.sh.

UNWIRE_DIR_NAME=unwired
unwire_dir() { echo "$STATE_DIR/$UNWIRE_DIR_NAME"; }

unwire_consumers() { # every service that holds entries for others (it defines <svc>_links)
    local s
    for s in $(svc_managed); do declare -F "${s//-/_}_links" >/dev/null && echo "$s"; done
    return 0
}

unwire_name() { # ENTRY -> how to call it in a message
    jq -r '.name // .FriendlyName // .Url // .Path // "an entry"' <<<"$1"
}

# shellcheck disable=SC2034  # read by disable (mediastack.sh) and the consumers' _links (--purge)
UNWIRE_COUNT=0 UNWIRE_MODE=save
unwire_service() { # unwire_service PROVIDER save|purge — each running consumer's entries for PROVIDER taken out (saved first, unless purge); UNWIRE_COUNT: how many
    local p="$1" mode="$2" c fn links line kind entry name dir n=0 f=""
    # shellcheck disable=SC2034  # read by the consumers' _links (--purge)
    UNWIRE_MODE=$mode
    dir="$(unwire_dir)/$p"
    for c in $(unwire_consumers); do
        [[ "$c" != "$p" ]] || continue
        svc_enabled "$c" || continue
        if [[ "$(c_state "$(svc_cname "$c")")" != running ]]; then
            warn "$c is not running: what it holds for $p stays (doctor names it) — once it runs: ./mediastack.sh disable $p"
            continue
        fi
        fn=${c//-/_}
        links=$("${fn}_links" "$p") || { wfail "$c: what it holds for $p is unreadable — nothing taken out: $(oneline "$links")"; continue; }
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            kind=$(jq -r '.kind' <<<"$line"); entry=$(jq -c '.entry' <<<"$line"); name=$(unwire_name "$entry")
            if [[ "$mode" == save ]]; then
                mkdir -p "$dir"; chmod 700 "$(unwire_dir)" "$dir"; repo_owned "$STATE_DIR" "$(unwire_dir)" "$dir"
                f="$dir/$c.$kind.$(date +%s%N).json"
                ( umask 077; printf '%s\n' "$line" > "$f" ); repo_owned "$f"
            fi
            if "${fn}_link_drop" "$kind" "$entry"; then
                n=$((n + 1))
                if [[ "$mode" == save ]]; then ok "$c: '$name' taken out (saved — enable $p puts it back as it was)"
                else ok "$c: '$name' deleted"; fi
            else
                [[ "$mode" != save ]] || rm -f "$f"
                wfail "$c: '$name' for $p could not be taken out"
            fi
        done <<<"$links"
    done
    if [[ "$mode" == purge && -d "$dir" ]]; then rm -rf "$dir"; info "$p: the entries saved for it before are deleted too"; fi
    # shellcheck disable=SC2034  # read by disable (mediastack.sh)
    UNWIRE_COUNT=$n
}

unwire_restore() { # unwire_restore CONSUMER — the entries saved from it for providers enabled again, put back (wire calls it); a dry run says it
    local c="$1" fn d p f kind entry name out
    fn=${c//-/_}
    [[ -d "$(unwire_dir)" ]] || return 0
    for d in "$(unwire_dir)"/*/; do
        [[ -d "$d" ]] || continue
        p=$(basename "$d")
        svc_enabled "$p" || continue
        for f in "$d$c".*.json; do
            [[ -f "$f" ]] || continue
            kind=$(jq -r '.kind' "$f"); entry=$(jq -c '.entry' "$f"); name=$(unwire_name "$entry")
            w_would "$c: put back '$name' for $p, as it was when $p was disabled" || continue
            if out=$("${fn}_link_restore" "$p" "$kind" "$entry"); then
                rm -f "$f"; ok "$c: '$name' put back for $p, as it was"
            else
                wfail "$c: '$name' for $p could not be put back${out:+ ($(oneline "$out"))} — it stays saved ($f); the next wire tries again"
            fi
        done
        rmdir "$d" 2>/dev/null || true
    done
    return 0
}

unwire_doctor() { # doctor: no running app still holds entries for a service that is not enabled
    local c fn p links n bad=0 croot
    croot=$(env_get CONFIG_ROOT)
    for c in $(unwire_consumers); do
        svc_enabled "$c" && [[ "$(c_state "$(svc_cname "$c")")" == running ]] || continue
        fn=${c//-/_}
        for p in $(svc_disabled_managed); do
            sudo test -d "$croot/$p" || continue   # never run here: nothing made for it
            links=$("${fn}_links" "$p" 2>/dev/null) || continue   # unreadable: the app's own checks say so
            n=$(grep -c . <<<"$links" || true)
            (( n )) || continue
            bad=1
            d_fail "$c still holds $n entr$( (( n == 1 )) && echo y || echo ies) for $p, which is not enabled" \
                "$p was disabled before disable took its entries out, or by hand" \
                "./mediastack.sh disable $p   # takes them out, saved for when it is enabled again"
        done
    done
    (( bad )) || ok "no app holds entries for a service that is not enabled"
}
