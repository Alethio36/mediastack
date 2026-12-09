# shellcheck shell=bash
# lib/inapp.sh — ops told of changes made in the apps themselves
# (docs/roadmap.md, step 12a.1). Informational: nothing here undoes anything.
#
# Two kinds of change:
#   * settings — what mediastack set in an app and the app no longer holds
#     (`wire --verify`'s drift: changed in its screens, or reset by a new
#     version). Checked nightly, after the scheduled backup; ops hears each
#     list once. The next `wire` puts them back — the message says so.
#   * rights — who is an admin, and what each account may do, in every app
#     with accounts of its own. Compared with what the stack saw last, in every
#     people-sync run and nightly. A right the portal decides (admin, following
#     its group — by `access`, by the group itself) that moved the portal's way
#     is not a change made in the app; one that moved against it is, and
#     people-sync sets it back: the message says that too. New and removed
#     accounts are people-sync's to report, not this.
#
# An app says how its accounts' rights read with <svc>_rights (in its folder),
# one line per account:   NAME <TAB> WANT <TAB> RIGHTS
#   WANT    "-" when the portal decides nothing for this account; else "=" and
#           the rights it should hold, of those <SVC>_RIGHTS_MANAGED names
#           (default: admin), as a comma list (maybe empty)
#   RIGHTS  its rights now: plain lowercase words, sorted, comma-joined
# and exits non-zero with the reason on stdout when they cannot be read.

INAPP_VERIFY_WAIT=900   # seconds the nightly `wire --verify` may take (it signs in to every app)

inapp_rights_file() { echo "$LOCAL_DIR/$1-rights"; }   # inapp_rights_file APP — what the stack saw last

inapp_rights_apps() { # -> the enabled, running services that say how their accounts' rights read
    local s
    for s in $(svc_all); do
        declare -F "${s//-/_}_rights" >/dev/null || continue
        svc_enabled "$s" || continue
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || continue
        echo "$s"
    done
}

inapp_rights_managed() { # inapp_rights_managed APP -> the rights the portal decides there, space-separated
    local v; v="$(uvar "$1")_RIGHTS_MANAGED"
    echo "${!v:-admin}"
}

inapp_rights_record() { # inapp_rights_record APP < LINES — what the stack sees now, kept for the next look
    local f tmp; f=$(inapp_rights_file "$1")
    install -d -m 700 "$LOCAL_DIR"; repo_owned "$LOCAL_DIR"
    tmp=$(mktemp "$f.XXXXXX"); chmod 600 "$tmp"
    cat > "$tmp"; mv -f "$tmp" "$f"; repo_owned "$f"   # the people-sync timer runs as root: the operator's own runs and doctor read it after
}

inapp_rights_diff() { # inapp_rights_diff APP MANAGED OLD-FILE < NEW-LINES -> one line per account whose rights changed in the app
    # Rights are compared as ",a,b," strings: membership is index(), no arrays
    # to clear between accounts (mawk). An account in only one of the two is
    # new or gone: not a change of rights, nothing said.
    awk -F'\t' -v app="$1" -v managed=" $2 " '
        NR == FNR { old[tolower($1)] = $3; next }
        {
            k = tolower($1)
            if (!(k in old) || old[k] == $3) next
            os = "," old[k] ","; ns = "," $3 ","
            portal = ($2 != "-"); ws = "," substr($2, 2) ","
            add = ""; del = ""; back = ""
            n = split($3, r, ",")
            for (i = 1; i <= n; i++) {
                if (r[i] == "" || index(os, "," r[i] ",")) continue
                m = portal && index(managed, " " r[i] " ")
                if (m && index(ws, "," r[i] ",")) continue          # the portal gave it
                add = add (add != "" ? ", " : "") r[i]
                if (m) back = back (back != "" ? ", " : "") r[i]
            }
            n = split(old[k], r, ",")
            for (i = 1; i <= n; i++) {
                if (r[i] == "" || index(ns, "," r[i] ",")) continue
                m = portal && index(managed, " " r[i] " ")
                if (m && !index(ws, "," r[i] ",")) continue         # the portal took it
                del = del (del != "" ? ", " : "") r[i]
                if (m) back = back (back != "" ? ", " : "") r[i]
            }
            if (add == "" && del == "") next
            line = app ": " $1 " —"
            if (add != "") line = line " now " add
            if (del != "") line = line (add != "" ? ";" : "") " no longer " del
            if (back != "") line = line " (" back ": the portal decides it — people-sync sets it back; `access` changes it)"
            print line
        }' "$3" -
}

inapp_rights_check() { # every app with accounts: rights changed in the app since the stack last looked — said, and told to ops
    local apps=() s cur f changes="" ch
    mapfile -t apps < <(inapp_rights_apps)
    (( ${#apps[@]} )) || return 0
    wait_verdict "${apps[@]}" || true   # one not up is said below, by name
    for s in "${apps[@]}"; do
        if [[ " $VERDICT_BAD " == *" $s "* ]]; then info "in-app rights: $s ${VERDICT_WHY[$s]} — not compared this time"; continue; fi
        if ! cur=$("${s//-/_}_rights"); then warn "in-app rights: $s's accounts are unreadable ($(oneline "$cur")) — not compared this time"; continue; fi
        f=$(inapp_rights_file "$s")
        if [[ -f "$f" ]]; then
            ch=$(inapp_rights_diff "$s" "$(inapp_rights_managed "$s")" "$f" <<<"$cur")
            [[ -z "$ch" ]] || changes+="$ch"$'\n'
        fi
        inapp_rights_record "$s" <<<"$cur"   # the first look only records: nothing to compare with
    done
    [[ -n "$changes" ]] || return 0
    changes=${changes%$'\n'}
    warn "rights changed in the apps since the stack last looked:"
    sed 's/^/    /' <<<"$changes"
    notify ops "Rights changed in the apps" "Changed in the apps' own screens since the stack last looked:"$'\n'"$changes" info
}

inapp_settings_check() { # what mediastack set and an app no longer holds — said, and told to ops once for each list
    local out rc=0 drift h n
    out=$(MAINT_LOCKED=1 timeout "$INAPP_VERIFY_WAIT" "$SCRIPT_DIR/mediastack.sh" wire --verify 2>&1) || rc=$?
    if (( rc == 0 )); then
        state_del INAPP_DRIFT_SAID
        ok "in-app settings: everything mediastack set still holds"
        return 0
    fi
    drift=$(grep -E '^[[:space:]]*would: ' <<<"$out" | sed -E 's/^[[:space:]]*would: //' || true)
    if [[ -z "$drift" ]]; then
        warn "in-app settings not compared: wire --verify could not run (exit $rc): $(oneline "$(tail -3 <<<"$out")") — ./mediastack.sh wire --verify says why"
        return 0
    fi
    n=$(wc -l <<<"$drift")
    h=$(sha256sum <<<"$drift" | cut -c1-16)
    if [[ "$(state_get INAPP_DRIFT_SAID)" == "$h" ]]; then
        info "in-app settings: $n still differ from what mediastack set (ops was told)"
        return 0
    fi
    warn "in-app settings: $n differ from what mediastack set (changed in the app, or by a new version):"
    sed 's/^/    /' <<<"$drift"
    echo "  The next wire puts them back (upgrade runs it too). See them: ./mediastack.sh wire --verify"
    notify ops "Settings changed in the apps" "These differ from what mediastack set — changed in the app, or by a new version. The next \`wire\` (\`upgrade\` runs it too) puts them back; what stays yours is on each app's page."$'\n'"$(sed -n 1,12p <<<"$drift" | sed 's/.*/`&`/')" info
    state_set INAPP_DRIFT_SAID "$h"
}

inapp_nightly() { # after the scheduled backup: settings, then rights
    inapp_settings_check
    inapp_rights_check
}

# What the portal decides, for the apps' <svc>_rights (one read each, per look):
inapp_portal_admins() { # -> JSON: the portal admin group's usernames, lowercase; null without the portal; rc 1 (the reason) when unreadable
    signin_is authentik || { echo null; return 0; }
    local out; out=$(signin_admins) || { echo "the portal's $PORTAL_ADMIN group is unreadable"; return 1; }
    jq -c '[.results[]?.username | ascii_downcase]' <<<"$out"
}
inapp_portal_people() { # -> JSON: each portal person's lowercase username -> whether they should be an admin (active, in the admin group); null without the portal; rc 1 when unreadable
    signin_is authentik || { echo null; return 0; }
    local out; out=$(signin_people) || { echo "the portal's people are unreadable"; return 1; }
    jq -c --arg g "$PORTAL_ADMIN" "[.results[]? | select($PORTAL_PERSON_JQ)"' | {key: (.username | ascii_downcase), value: (.is_active == true and ([.groups_obj[]?.name] | index($g) != null))}] | from_entries' <<<"$out"
}
