#!/usr/bin/env bash
# services/jellyfin/plugins.sh — Jellyfin's plugins, every one watched, the
# ones mediastack needs guarded, none managed (step 12a.5, docs/roadmap.md):
#   watch     doctor: a plugin that does not run (Malfunctioned, NotSupported —
#             how Jellyfin 12 broke older plugins) is a problem, named
#   hold      before a Jellyfin update to a new major or minor version: every
#             installed plugin is looked up in the catalog for a build for it.
#             One mediastack needs without one holds Jellyfin's update (an LDAP
#             plugin that does not load locks everyone out); anyone else's is
#             told to ops, and the update goes on
#   updates   in the update run, every plugin with a newer build for the
#             server in the catalog — yours too — is installed, and Jellyfin
#             restarts once, through the interruption gate (lib/interrupt.sh).
#             One mediastack needs that does not load after it gets its
#             previous version back; anyone else's is told to ops
# Jellyfin's own "Update Plugins" task is switched off by wire, so the two never
# race and no restart happens behind the gate: JELLYFIN_PLUGIN_UPDATES in .env —
# mediastack (the update run, gated), jellyfin (its own task), off.
#
# A plugin built for a version loads on any later one of the same major
# (found live 8 Dec 2026: LDAP 24.0, built for 12.0.0.0, Active on 12.4.0); a
# new major does not load the old one's. Built into the image (CanUninstall
# false: TMDb, OMDb …): it comes with Jellyfin's own version, nothing to do.

JF_WEBHOOK_GUID=71552A5A-5C5C-4350-A2AE-EBE451A30173   # "Webhook" (jellyfin/jellyfin-plugin-webhook)
JF_PLUGIN_TASK=PluginUpdates                           # the key of Jellyfin's own "Update Plugins" task
# its default triggers (at start, and every 24 hours): put back when JELLYFIN_PLUGIN_UPDATES=jellyfin finds none
JF_PLUGIN_TASK_DEFAULT='[{"Type":"StartupTrigger"},{"Type":"IntervalTrigger","IntervalTicks":864000000000}]'

jf_plugins_needed() { # the plugins mediastack needs, "Name|GUID|why" — the guarded ones
    if signin_is authentik; then echo "LDAP Authentication|$JF_LDAP_GUID|portal accounts cannot sign in to Jellyfin"; fi
    if svc_enabled watchstate; then echo "Webhook|$JF_WEBHOOK_GUID|WatchState gets no play events from Jellyfin"; fi
    return 0
}
jf_plugin_needed() { # jf_plugin_needed GUID -> why mediastack needs it (rc 1: it does not)
    local g n why; g=$(jf_guid "$1")
    while IFS='|' read -r _ n why; do
        [[ -n "$n" && "$(jf_guid "$n")" == "$g" ]] && { echo "$why"; return 0; }
    done < <(jf_plugins_needed)
    return 1
}
jf_needed_ids() { jf_plugins_needed | cut -d'|' -f2 | while read -r g; do jf_guid "$g"; done | jq -R . | jq -sc .; }   # their ids, as a JSON list

# Jellyfin keeps an updated plugin's older build beside the new one until it
# cleans up: /Plugins lists both, the old one Superceded. One entry a plugin —
# the one that runs, else the one that does not (never a build left behind).
JF_CURRENT_JQ='[group_by(.Id | ascii_downcase | gsub("-"; ""))[]
    | (map(select(.Status == "Active")) | .[0]) // (map(select(.Status != "Superceded" and .Status != "Deleted")) | .[0]) // .[0]]'
jf_plugins_current() { jq -c "$JF_CURRENT_JQ" <<<"$1"; }   # PLUGINS-JSON -> one entry per plugin
jf_plugin_status() { # PLUGINS-JSON GUID [VERSION] -> its status (that build's, with a version)
    jq -r --arg g "$(jf_guid "$2")" --arg v "${3:-}" "$JF_CURRENT_JQ"' as $cur
        | if $v == "" then ($cur[] | select((.Id | ascii_downcase | gsub("-"; "")) == $g) | .Status)
          else (.[] | select((.Id | ascii_downcase | gsub("-"; "")) == $g and .Version == $v) | .Status) end' <<<"$1" | sed -n 1p
}

# The plan: for each installed plugin that is not built in, its catalog entry
# and the newest build there for SERVER. jq compares versions as number lists.
JF_PLAN_JQ='
def v: split(".") | map(tonumber? // 0) | (. + [0, 0, 0, 0])[0:4];   # 12.4 and 12.4.0.0 alike
.[1] as $pk | .[0]
| ($server | v) as $sv
| ([$pk[] | {key: (.guid | ascii_downcase | gsub("-"; "")), value: .}] | from_entries) as $cat
| .[] | select(.CanUninstall)
| (.Id | ascii_downcase | gsub("-"; "")) as $g
| $cat[$g] as $c
| (if $c == null then null else
     ([$c.versions[] | select((.targetAbi | v) as $t | $t[0] == $sv[0] and $t <= $sv)] | sort_by(.version | v) | last)
   end) as $b
| [.Name, $g, .Version, .Status,
   (if $c == null then "-" elif $b == null then "" else $b.version end),
   (if $b == null then "" else ($b.repositoryUrl // "") end),
   ($c.name // .Name)] | join("\u001f")'
jf_plugin_plan() { # jf_plugin_plan PLUGINS-JSON PACKAGES-JSON SERVER -> NAME GUID INSTALLED STATUS BEST REPO PACKAGE (unit-separated: a field may be empty, which tabs would swallow; BEST "-": not in the catalog, "": no build for SERVER)
    # both on stdin: the catalog is hundreds of KB, past what one argument may
    # hold (found live 8 Dec 2026: "Argument list too long" with Jellyfin's 36)
    { jf_plugins_current "$1"; printf '%s\n' "$2"; } | jq -r -s --arg server "$3" "$JF_PLAN_JQ"
}
jf_newer() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$1" ]]; }   # jf_newer A B -> 0 when version A is after B

jf_plugin_install() { # jf_plugin_install TOKEN PACKAGE GUID VERSION REPO — Jellyfin downloads that build; it loads at the next restart
    local q="assemblyGuid=$3&version=$4"
    [[ -z "$5" ]] || q+="&repositoryUrl=$(jq -rn --arg u "$5" '$u|@uri')"
    jf_api POST "/Packages/Installed/$(jq -rn --arg n "$2" '$n|@uri')?$q" "$1" >/dev/null
}

# ---- before a Jellyfin update: a build for the new version, for every plugin ----
jellyfin_update_ready() { # the update's hook, after the pull: rc 1 (why on stdout) holds Jellyfin at what it runs
    local tok new cur plugins pk plan name g inst st best repo pkg why miss=() others=()
    [[ "$(c_state "$(svc_cname jellyfin)")" == running ]] || return 0   # not running: nothing loaded to keep
    tok=$(env_get JELLYFIN_API_KEY); [[ -n "$tok" ]] || return 0
    new=$(sudo docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$(svc_image jellyfin)" 2>/dev/null || true)
    cur=$(jf_api GET /System/Info "$tok" | jq -r '.Version // empty' 2>/dev/null || true)
    if [[ -z "$new" || -z "$cur" ]]; then
        warn "jellyfin: plugins not checked against the new image (its version: '${new:-unread}', running: '${cur:-unread}') — after it starts, each is checked loaded"
        return 0
    fi
    # the same major and minor: the same builds load
    [[ "$(cut -d. -f1-2 <<<"$new")" != "$(cut -d. -f1-2 <<<"$cur")" ]] || return 0
    plugins=$(jf_api GET /Plugins "$tok") && pk=$(jf_api GET /Packages "$tok") \
        || { echo "Jellyfin's plugins or catalog are unreadable [HTTP $(jf_code)] — it is not moved from $cur to $new without knowing its plugins load there"; return 1; }
    plan=$(jf_plugin_plan "$plugins" "$pk" "$new")
    while IFS=$'\x1f' read -r name g inst st best repo pkg; do
        [[ -n "$name" && -z "$best" ]] || continue
        if why=$(jf_plugin_needed "$g"); then miss+=("$name ($why)"); else others+=("$name"); fi
    done <<<"$plan"
    if (( ${#others[@]} )); then
        notify ops "Jellyfin $new: plugins without a build for it" "Not built for $new yet, so they will not run after its update: **$(printf '%s, ' "${others[@]}" | sed 's/, $//')** (yours — the update goes on). Check them after it: Jellyfin's Dashboard → Plugins." warning
    fi
    (( ${#miss[@]} )) || return 0
    echo "no build for Jellyfin $new yet of $(printf '%s, ' "${miss[@]}" | sed 's/, $//') — it would not load there"
    return 1
}

# ---- the update run: every plugin's newer build, one restart through the gate ----
JF_UPDATED=()   # "NAME|GUID|FROM|TO|PACKAGE|REPO" installed this run
jellyfin_update_after() { # the update's hook, after the health gate -> changed bad (cmd_update's)
    local tok server plugins pk plan name g inst st best repo pkg line
    [[ "$(env_get JELLYFIN_PLUGIN_UPDATES)" == mediastack ]] || return 0
    [[ -z "$one" || "$one" == jellyfin ]] || return 0
    [[ "$(c_state "$(svc_cname jellyfin)")" == running ]] || return 0
    tok=$(env_get JELLYFIN_API_KEY); [[ -n "$tok" ]] || return 0
    hr "Jellyfin's plugins"
    jf_ready || { bad+=("jellyfin(not answering for its plugins)"); return 0; }
    server=$(jf_api GET /System/Info "$tok" | jq -r '.Version // empty') && plugins=$(jf_api GET /Plugins "$tok") && pk=$(jf_api GET /Packages "$tok") \
        || { warn "jellyfin: its plugins or catalog are unreadable [HTTP $(jf_code)] — none updated"; changed+=("jellyfin plugins: not checked (unreadable)"); return 0; }
    plan=$(jf_plugin_plan "$plugins" "$pk" "$server")
    JF_UPDATED=()
    while IFS=$'\x1f' read -r name g inst st best repo pkg; do
        [[ -n "$name" && -n "$best" && "$best" != - ]] && jf_newer "$best" "$inst" || continue
        if jf_plugin_install "$tok" "$pkg" "$g" "$best" "$repo"; then JF_UPDATED+=("$name|$g|$inst|$best|$pkg|$repo")
        else warn "jellyfin: $name $best was refused [HTTP $(jf_code)] — it stays at $inst"; fi
    done <<<"$plan"
    if (( ! ${#JF_UPDATED[@]} )); then ok "jellyfin: every plugin is at its newest build for $server"; jf_plugins_loaded_after "$tok"; return 0; fi
    info "jellyfin: $(printf '%s\n' "${JF_UPDATED[@]}" | cut -d'|' -f1,3,4 | sed -E 's/\|/ /; s/\|/ -> /' | paste -sd',' | sed 's/,/, /g') — they load at its restart"
    # whoever started watching since the run began is asked about (agreed ones are not)
    if ! interrupt_gate "Jellyfin's restart (plugin updates)" jellyfin; then
        warn "jellyfin: the new plugin builds load at its next restart"
        for line in "${JF_UPDATED[@]}"; do IFS='|' read -r name _ inst best _ _ <<<"$line"; changed+=("jellyfin plugin $name: $inst -> $best (loads at Jellyfin's next restart)"); done
        return 0
    fi
    DC restart jellyfin >/dev/null 2>&1 || { bad+=("jellyfin(restart for its plugins)"); return 0; }
    jf_ready || { bad+=("jellyfin(after its plugin updates)"); return 0; }
    jf_plugins_updated_check "$tok"
}

jf_plugins_updated_check() { # TOKEN — each build installed this run loaded; one mediastack needs that did not gets its previous one back
    local plugins line name g from to pkg repo st back=()
    plugins=$(jf_api GET /Plugins "$1") || { bad+=("jellyfin(its plugins unreadable after their update)"); return 0; }
    for line in "${JF_UPDATED[@]}"; do
        IFS='|' read -r name g from to pkg repo <<<"$line"
        st=$(jf_plugin_status "$plugins" "$g" "$to")
        if [[ "$st" == Active ]]; then changed+=("jellyfin plugin $name: $from -> $to"); continue; fi
        if jf_plugin_needed "$g" >/dev/null; then
            warn "jellyfin: $name $to is ${st:-gone} after the restart — its previous build ($from) goes back"
            # Jellyfin runs the newest build it has: the new one goes, the old one is there to run
            jf_api DELETE "/Plugins/$g/$to" "$1" >/dev/null || true   # soft: one already gone is what is wanted
            if jf_plugin_install "$1" "$pkg" "$g" "$from" "$repo"; then back+=("$name|$g|$from|$to"); else bad+=("jellyfin($name $to ${st:-gone}, $from refused back)"); fi
        else
            changed+=("jellyfin plugin $name: $from -> $to — ${st:-gone}, it does not run (yours: Dashboard → Plugins)")
            notify ops "Jellyfin plugin $name does not run" "Its update to $to left it **${st:-gone}**. It is yours: Jellyfin's Dashboard → Plugins (its previous build was $from)." warning
        fi
    done
    (( ${#back[@]} )) || { jf_plugins_loaded_after "$1"; return 0; }
    DC restart jellyfin >/dev/null 2>&1 && jf_ready || { bad+=("jellyfin(restart for its plugins put back)"); return 0; }   # gate-ok: putting back what the restart above broke — asked there
    plugins=$(jf_api GET /Plugins "$1") || { bad+=("jellyfin(its plugins unreadable after the put-back)"); return 0; }
    for line in "${back[@]}"; do
        IFS='|' read -r name g from to <<<"$line"
        st=$(jf_plugin_status "$plugins" "$g" "$from")
        if [[ "$st" == Active ]]; then
            changed+=("jellyfin plugin $name: $to did not load — back on $from")
            notify ops "Jellyfin plugin $name put back" "Its update to $to did not load, so $from went back (it runs). The next update tries the newest build again." warning
        else bad+=("jellyfin($name: $to did not load, nor $from)"); fi
    done
    jf_plugins_loaded_after "$1"
}

jf_plugins_loaded_after() { # TOKEN — after the update: one mediastack needs that does not run fails the run; anyone else's is told to ops (once per state)
    local plugins name guid why st bad_others
    plugins=$(jf_api GET /Plugins "$1") || return 0
    plugins=$(jf_plugins_current "$plugins")
    while IFS='|' read -r name guid why; do
        [[ -n "$name" ]] || continue
        st=$(jf_plugin_status "$plugins" "$guid")
        [[ "$st" == Active ]] || bad+=("jellyfin($name plugin ${st:-missing}: $why)")
    done < <(jf_plugins_needed)
    bad_others=$(jq -r --argjson need "$(jf_needed_ids)" \
        '.[] | select(.Status != "Active" and ((.Id | ascii_downcase | gsub("-"; "")) as $g | $need | index($g) | not)) | "\(.Name) (\(.Status))"' <<<"$plugins" | paste -sd',' | sed 's/,/, /g')
    if [[ -z "$bad_others" ]]; then state_del jellyfin-plugins-told; return 0; fi
    [[ "$(state_get jellyfin-plugins-told)" != "$bad_others" ]] || return 0
    notify ops "Jellyfin plugins that do not run" "After the update: **$bad_others** — yours: Jellyfin's Dashboard → Plugins (update, or remove it)." warning
    state_set jellyfin-plugins-told "$bad_others"
}

# ---- wire: Jellyfin's own updater, as JELLYFIN_PLUGIN_UPDATES says ----
jf_plugin_task() { # TOKEN — mediastack|off: its "Update Plugins" task runs never (it would restart nothing, but race the update run); jellyfin: its own triggers
    local tasks task id trig mode
    mode=$(env_get JELLYFIN_PLUGIN_UPDATES)
    tasks=$(jf_api GET /ScheduledTasks "$1") || { wfail "jellyfin's scheduled tasks are unreadable [HTTP $(jf_code)] — its own plugin updater not checked"; return 0; }
    task=$(jq -c --arg k "$JF_PLUGIN_TASK" '[.[] | select(.Key == $k)][0] // empty' <<<"$tasks")
    [[ -n "$task" ]] || { wfail "jellyfin has no '$JF_PLUGIN_TASK' task — its own plugin updater moved? (JELLYFIN_PLUGIN_UPDATES=$mode not applied)"; return 0; }
    id=$(jq -r .Id <<<"$task"); trig=$(jq -c '.Triggers // []' <<<"$task")
    case "$mode" in
        jellyfin)
            if [[ "$trig" != "[]" ]]; then ok "jellyfin: its own plugin updater runs (JELLYFIN_PLUGIN_UPDATES=jellyfin — on its schedule, not waiting for anyone)"; return 0; fi
            w_would "jellyfin: its own plugin updater back on its default schedule (at start, every 24 hours — JELLYFIN_PLUGIN_UPDATES=jellyfin)" || return 0
            jf_api POST "/ScheduledTasks/$id/Triggers" "$1" "$JF_PLUGIN_TASK_DEFAULT" >/dev/null \
                && ok "jellyfin: its own plugin updater on (at start, every 24 hours)" || wfail "jellyfin refused its plugin updater's schedule [HTTP $(jf_code)]" ;;
        *)
            if [[ "$trig" == "[]" ]]; then
                ok "jellyfin: its built-in plugin updater is off — $( [[ "$mode" == mediastack ]] && echo "the update run updates every plugin, when nobody is watching" || echo "no plugin is updated (JELLYFIN_PLUGIN_UPDATES=off)")"
                return 0
            fi
            w_would "jellyfin: switch off its built-in plugin updater — $( [[ "$mode" == mediastack ]] && echo "the stack's update run updates the plugins instead, while nobody is watching" || echo "no plugin is updated") (JELLYFIN_PLUGIN_UPDATES=$mode)" || return 0
            jf_api POST "/ScheduledTasks/$id/Triggers" "$1" '[]' >/dev/null \
                && ok "jellyfin: its built-in plugin updater is off" \
                || wfail "jellyfin refused switching its plugin updater off [HTTP $(jf_code)]" ;;
    esac
}

# ---- doctor: every plugin, not only the ones mediastack needs ----
jellyfin_doctor_plugins_others() { # PLUGINS-JSON — a plugin of yours that does not run is a problem, named with its state
    local line need name st plugins
    need=$(jf_needed_ids); plugins=$(jf_plugins_current "$1")
    # the search plugin is the stack's, judged by its own check (jellyfin_doctor_search) — neither yours nor counted twice
    ! jf_search_on || need=$(jq -c --arg g "$(jf_guid "$JF_MEILI_GUID")" '. + [$g]' <<<"$need")
    while IFS=$'\t' read -r name st; do
        [[ -n "$name" ]] || continue
        d_fail "jellyfin: the plugin $name is $st — it does not run" \
            "Malfunctioned: it failed to load; NotSupported: it was built for another Jellyfin (how Jellyfin 12 stopped older plugins)" \
            "yours: Jellyfin's Dashboard → Plugins — update it, or remove it"
    done < <(jq -r --argjson need "$need" '.[] | select(.Status != "Active" and .Status != "Restart" and ((.Id | ascii_downcase | gsub("-"; "")) as $g | $need | index($g) | not)) | [.Name, .Status] | @tsv' <<<"$plugins")
    line=$(jq -r --argjson need "$need" '[.[] | select(.CanUninstall and .Status == "Active" and ((.Id | ascii_downcase | gsub("-"; "")) as $g | $need | index($g) | not)) | .Name] | join(", ")' <<<"$plugins")
    [[ -z "$line" ]] || ok "jellyfin: your plugins run ($line)$( [[ "$(env_get JELLYFIN_PLUGIN_UPDATES)" == mediastack ]] && echo " — updated by the update run" )"
}
