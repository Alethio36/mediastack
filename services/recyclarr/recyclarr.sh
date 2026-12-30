#!/usr/bin/env bash
# services/recyclarr/recyclarr.sh — `trash-sync`: TRaSH Guides quality
# profiles via Recyclarr — the profile question (recyclarr_questions, asked
# by configure), config generation, ownership banners and the sync run.
# Sourced by the entrypoint; relies on lib/common.sh, services/_arr/arr.sh (arr
# API helpers), lib/wire.sh (http_ready, wfail) and the entrypoint's helpers.

# =================================================================== trash --
# Wave 2: TRaSH Guides sync via Recyclarr (guide-backed profiles, v8 schema).
# Managed instances: every enabled arr of type sonarr or radarr (the
# mediastack.arrtype label); lidarr is out of scope (recyclarr supports
# sonarr/radarr only).

trash_instances() { # enabled arrs recyclarr can manage (types sonarr, radarr), in that order
    arr_instances sonarr; arr_instances radarr
}

trash_envkey() { echo "TRASH_PROFILE_$(tr 'a-z-' 'A-Z_' <<<"$1")"; }

# The profile trash-sync makes in an arr, by its name in the arr: what the
# generated config names and what Seerr's entry asks for. Seerr matched the
# choice itself ("1080p") to no profile and took the arr's first, "Any", for
# every request (found live, 29 Nov 2026).
trash_profile_name() { # trash_profile_name APP CHOICE -> the profile's name; nothing for skip or no choice
    case "$1/$2" in
        sonarr/1080p) echo "[synced] WEB-1080p" ;;
        sonarr/4k)    echo "[synced] WEB-2160p" ;;
        sonarr/anime) echo "[synced] Anime Remux-1080p" ;;
        radarr/1080p) echo "[synced] HD Bluray + WEB" ;;
        radarr/uhd|radarr/4k) echo "[synced] UHD Bluray + WEB" ;;
        */720p)       echo "[synced] 720p Space Saver" ;;
        */skip|*/)    ;;
        *) die "unmapped profile choice '$2' for a $1 (TRASH_PROFILE_*)" ;;
    esac
}
trash_profile_of() { # trash_profile_of ARR -> the profile trash-sync makes in that instance; nothing when it makes none
    trash_profile_name "$(svc_label "$1" mediastack.arrtype)" "$(env_get "$(trash_envkey "$1")")"
}

trash_preset_words() { # trash_preset_words PROFILE -> what an instance's preset profile is, for the menu
    case "$1" in
        anime) echo "TRaSH's anime profile ([Anime] Remux-1080p) — anime releases are scored by their own rules (release groups, dual audio), so the 1080p/720p/4k choice does not apply" ;;
        uhd)   echo "TRaSH's UHD profile (4K) — this instance exists for 4K" ;;
        *)     echo "profile '$1', set by what this instance is for (mediastack.trashprofile)" ;;
    esac
}

trash_profile_problem() { case "$1" in 1080p|720p|4k|skip) ;; *) echo "Type 1080p, 720p, 4k or skip." ;; esac; }   # an arr's profile, asked

recyclarr_questions() { # the questionnaire's hook: how the arrs name files (TRaSH's scheme or theirs), then the TRaSH profile of each instance trash-sync manages
    local s key cur pre rec p
    arr_naming_question
    for s in $(trash_instances); do
        key=$(trash_envkey "$s"); cur=$(env_get "$key")
        rec=$(env_recommended "$key") || die "$key has no recommended profile in the schema (services/recyclarr/env.tsv)"
        # an instance with one obvious job carries it: mediastack.trashprofile
        pre=$(svc_label "$s" mediastack.trashprofile)
        if [[ -n "$pre" ]]; then
            answers_any "$key" && answer_refused "$key: $s's profile is set by what it is for ($pre) — leave it blank"
            [[ "$cur" == "$pre" ]] || { env_set "$key" "$pre"; info "$s: $(trash_preset_words "$pre")"; }
            continue
        fi
        if answer "$key"; then
            p=$(trash_profile_problem "$REPLY_VAL"); [[ -z "$p" ]] || answer_refused "$key: $p"
            env_set "$key" "$REPLY_VAL"; q_answered "TRaSH profile: $s" "$REPLY_VAL"; continue
        fi
        if q_quick; then
            # enabling something else, an arr's kept profile is not news: said only when recorded
            if [[ -n "$cur" && -n "${Q_FOR:-}" ]]; then continue; fi
            [[ -n "$cur" ]] || env_set "$key" "$rec"
            q_took "TRaSH profile: $s" "$(env_get "$key")"
            continue
        fi
        if answers_checking; then q_unasked "TRaSH profile: $s" "$key"; continue; fi
        explain "TRaSH profile: $s" \
"The quality profile trash-sync manages on this instance:
  1080p   TRaSH guide default (recommended)
  720p    space saver (ours: smaller grabs, WEB-preferred)
  4k      TRaSH UHD guide profile
  skip    leave this instance unmanaged"
        while true; do
            ask TP "Profile for $s (1080p/720p/4k/skip)" "${cur:-$rec}"
            p=$(trash_profile_problem "$REPLY_VAL"); [[ -z "$p" ]] && { env_set "$key" "$REPLY_VAL"; break; }
            fail "$p"
        done
    done
}

recyclarr_summary() { arr_summary; }   # its line of configure's summary: the arrs' file names

trash_profiles_ready() { # every managed instance has its profile: a preset from its label, or configure's answer — never asked here
    local s key pre miss=""
    for s in $(trash_instances); do
        key=$(trash_envkey "$s")
        [[ -z "$(env_get "$key")" ]] || continue
        pre=$(svc_label "$s" mediastack.trashprofile)
        if [[ -n "$pre" ]]; then env_set "$key" "$pre"; info "$s: $(trash_preset_words "$pre")"; continue; fi
        miss+="$s "
    done
    [[ -z "$miss" ]] || die "no TRaSH profile chosen for: ${miss% } — ./mediastack.sh configure asks it (or set $(trash_envkey "${miss%% *}")=1080p|720p|4k|skip in .env)"
}

# our 720p space-saver profile (full custom profile; recyclarr replaces
# qualities wholesale, so the list must be complete)
trash_720p_profile() { # $1 = sonarr|radarr
    printf '      - name: "%s"\n' "$(trash_profile_name "$1" 720p)"
    cat <<'Y720'
        reset_unmatched_scores:
          enabled: true
        upgrade:
          allowed: true
          until_quality: WEB 720p
          until_score: 10000
        min_format_score: 0
        quality_sort: top
        qualities:
          - name: WEB 720p
            qualities: [WEBDL-720p, WEBRip-720p]
          - name: Bluray-720p
          - name: HDTV-720p
Y720
}

# verbatim splice of the user's score overrides for one instance.
# custom/trash-overrides.yml sections are native recyclarr custom_formats
# lists under a top-level "<service>:" key — see docs/trash-sync.md.
trash_overrides_for() { # $1 = svc; emits indented custom_formats block
    local f=$TRASH_OVERRIDES
    [[ -s "$f" ]] || return 0
    awk -v svc="$1" '
        /^[a-z0-9-]+:[[:space:]]*$/ { insec = ($0 == svc":") ; next }
        insec && /^[[:space:]]/ { print }
        insec && /^[^[:space:]#]/ { insec = 0 }
    ' "$f"
}

recyclarr_uid() { # its UID from .env (configure allocates it, like every service's), or a stop naming the fix
    local uid; uid=$(env_get RECYCLARR_UID)
    [[ -n "$uid" ]] || die "RECYCLARR_UID is not set in .env — run: ./mediastack.sh configure"
    echo "$uid"
}

# dedicated system user for the recyclarr container: same pattern as every
# service (uid from .env, primary group mediacenter — which is also how nuke
# finds and removes it). trash-sync makes the user and its folder itself.
trash_provision() {
    local uid gid
    uid=$(recyclarr_uid)
    gid=$(env_get MEDIA_GROUP_GID)
    if ! getent group mediacenter >/dev/null; then
        sudo groupadd -g "$gid" mediacenter && ok "group mediacenter ($gid)" \
            || { wfail "could not create group mediacenter"; return 1; }
    fi
    if ! getent passwd recyclarr >/dev/null; then
        sudo useradd -M -s /usr/sbin/nologin -u "$uid" -g mediacenter recyclarr \
            && ok "user recyclarr ($uid)" \
            || { wfail "could not create user recyclarr (uid $uid taken?)"; return 1; }
    fi
    # one-time cleanup: an earlier fragment used an include-relative mount
    # path, which docker auto-created root-owned under compose.d/
    [[ -d compose.d/local ]] && sudo rm -rf compose.d/local
    sudo install -d -o "$uid" -g mediacenter -m 750 "$(env_get CONFIG_ROOT)/recyclarr"
    ok "recyclarr user ($uid) + config dir ready"
}

trash_gen_config() { # trash_gen_config [out-path] — default: the live recyclarr.yml
    local uid out tmp
    uid=$(recyclarr_uid)
    out="${1:-$(env_get CONFIG_ROOT)/recyclarr/recyclarr.yml}"
    tmp=$(mktemp)
    {
        echo "# GENERATED by mediastack trash-sync — DO NOT EDIT."
        echo "# Choices live in .env (TRASH_PROFILE_*); score overrides in"
        echo "# custom/trash-overrides.yml. Regenerated on every trash-sync run."
        echo "# yaml-language-server: \$schema=https://schemas.recyclarr.dev/v8/config-schema.json"
    } > "$tmp"
    local s key choice app apikey ov n
    local wrote_sonarr=0 wrote_radarr=0
    for s in $(trash_instances); do
        key=$(trash_envkey "$s"); choice=$(env_get "$key")
        [[ -z "$choice" || "$choice" == skip ]] && continue
        app=$(svc_label "$s" mediastack.arrtype)   # sonarr | radarr
        apikey=$(arr_key "$s")
        [[ -n "$apikey" ]] || { wfail "$s: no ApiKey yet — start it, then re-run trash-sync"; continue; }
        if [[ "$app" == sonarr && $wrote_sonarr == 0 ]]; then echo "sonarr:" >> "$tmp"; wrote_sonarr=1; fi
        if [[ "$app" == radarr && $wrote_radarr == 0 ]]; then echo "radarr:" >> "$tmp"; wrote_radarr=1; fi
        {
            echo "  $s:"
            echo "    base_url: http://$(svc_addr "$s")"
            echo "    api_key: $apikey"
            case "$app/$choice" in
                sonarr/anime) echo "    quality_definition: {type: anime}" ;;
                sonarr/*)     echo "    quality_definition: {type: series}" ;;
                radarr/*)     echo "    quality_definition: {type: movie}" ;;
            esac
            echo "    quality_profiles:"
            case "$app/$choice" in
                sonarr/1080p) echo '      - trash_id: 72dae194fc92bf828f32cde7744e51a1  # WEB-1080p' ;;
                sonarr/4k)    echo '      - trash_id: d1498e7d189fbe6c7110ceaabb7473e6  # WEB-2160p' ;;
                sonarr/anime) echo '      - trash_id: 20e0fc959f1f1704bed501f23bdae76f  # [Anime] Remux-1080p' ;;
                radarr/1080p) echo '      - trash_id: d1d67249d3890e49bc12e275d989a7e9  # HD Bluray + WEB' ;;
                radarr/uhd|radarr/4k)
                              echo '      - trash_id: 64fb5f9858489bdac2af690e27c8f42f  # UHD Bluray + WEB' ;;
                */720p)       trash_720p_profile "$app" ;;
                *) die "unmapped profile choice '$choice' for $s (env $key)" ;;
            esac
            # the name: the one Seerr asks the arr for (trash_profile_name)
            [[ "$choice" == 720p ]] || printf '        name: "%s"\n        reset_unmatched_scores:\n          enabled: true\n' "$(trash_profile_name "$app" "$choice")"
        } >> "$tmp"
        ov=$(trash_overrides_for "$s")
        if [[ -n "$ov" ]]; then
            n=$(grep -c 'trash_ids:' <<<"$ov" || true)
            printf '%s\n' "$ov" >> "$tmp"
            ok "$s: profile '$choice' ($n overridden)"
        else
            ok "$s: profile '$choice'"
        fi
    done
    sudo install -o "$uid" -g mediacenter -m 600 "$tmp" "$out" && rm -f "$tmp" \
        || { rm -f "$tmp"; wfail "could not install $out"; return 1; }
}

# the ownership banner: a never-matching CF that sorts first in the GUI so
# nobody hand-tunes what nightly sync will revert. Recyclarr cannot create
# non-TRaSH CFs, so we push it ourselves (idempotent by name).

TRASH_SENTINEL='[!] Synced by mediastack — tune via custom/trash-overrides.yml'
TRASH_SENTINEL_BEFORE='[!] Synced by mediastack — tune via local/trash-overrides.yml'   # its name before schema 28
trash_sentinel() { # $1 = svc
    local s="$1" key url cur old
    key=$(arr_key "$s") || true; [[ -n "$key" ]] || return 0
    url=$(arr_url "$s")
    cur=$(api GET "$url/api/$(arr_apiver "$s")/customformat" "$key") \
        || { wfail "$s: could not read its custom formats — managed-by notice not checked [$(oneline "$cur")]"; return 1; }
    old=$(jq -c --arg n "$TRASH_SENTINEL_BEFORE" 'first(.[] | select(.name == $n)) // empty' <<<"$cur")
    if jq -e --arg n "$TRASH_SENTINEL" 'any(.[]; .name == $n)' <<<"$cur" >/dev/null 2>&1; then
        ok "$s: managed-by notice present"
    elif [[ -n "$old" ]]; then   # renamed in place: the same custom format, so profiles keep it
        if w_would "$s: rename its managed-by notice to point at custom/trash-overrides.yml"; then
            local rresp
            if rresp=$(api PUT "$url/api/$(arr_apiver "$s")/customformat/$(jq -r .id <<<"$old")" "$key" \
                "$(jq -c --arg n "$TRASH_SENTINEL" '.name = $n' <<<"$old")"); then
                ok "$s: managed-by notice renamed"
            else
                wfail "$s: managed-by notice rename rejected — API said: $(head -c160 <<<"$rresp")"
            fi
        fi
    elif w_would "$s: add the managed-by notice (a custom format that never matches, listed first: what nightly sync owns, edit custom/trash-overrides.yml instead)"; then
        local sresp
        if sresp=$(api POST "$url/api/$(arr_apiver "$s")/customformat" "$key" "$(jq -nc --arg n "$TRASH_SENTINEL" \
            '{name:$n, includeCustomFormatWhenRenaming:false, specifications:[{name:"Never matches", implementation:"ReleaseTitleSpecification", negate:false, required:true, fields:[{name:"value", value:"\\b\\B"}]}]}')"); then
            ok "$s: managed-by notice added"
        else
            wfail "$s: managed-by notice rejected — API said: $(head -c160 <<<"$sresp")"
        fi
    fi
}

# condense recyclarr's sync log into one line for doctor + the verdict.
# recyclarr only renders its results table on a TTY; captured output is
# plain [INF] logging, so that is what we parse: "Created/Updated/Deleted
# N <thing>" lines per instance mean drift was repaired or guides moved.
# Best-effort: unrecognized output degrades to a note, never the verdict.
trash_summarize() { # $1 = captured sync log
    awk '
        /^\[INF\] [a-z0-9-]+: (Created|Updated|Deleted) [0-9]+ / {
            name=$2; sub(/:$/, "", name)
            detail=""; for (i=3; i<=NF; i++) detail = detail (detail?" ":"") $i
            sub(/:.*/, "", detail)
            per[name] = per[name] (per[name] ? ", " : "") detail
        }
        /^\[INF\] [a-z0-9-]+: Processing / { rows++ }
        END {
            if (rows == 0) { print "summary unavailable (unrecognized output)"; exit }
            out=""
            for (n in per) out = out (out ? " " : "") n "(" per[n] ")"
            if (out == "") print "all in sync, no drift"
            else           print "changes applied: " out
        }
    ' "$1"
}

trash_preview_summarize() { # $1 = captured `sync --preview` log -> "<count>|<summary>"
    # preview renders one "── <pipeline> (Preview) [<instance>] ──" block per
    # pipeline per instance, each followed by "No changes" or a change table.
    # Counts the pipelines that would change; the caller adds that to
    # WIRE_CHANGES (this runs inside $(...), so it cannot do so itself).
    # a pty emits ANSI colour and CRLF line endings: strip both before matching
    sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' -e 's/\r$//' "$1" | awk '
        /^── .* \(Preview\) \[[a-z0-9-]+\] ──/ { blocks++; open=1; name=$0; sub(/.*\[/, "", name); sub(/\].*/, "", name); next }
        open && /^No changes/ { open=0; next }
        open && NF { drift++; open=0; per[name]++ }
        END {
            out=""; for (i in per) out = out (out ? " " : "") i "(" per[i] ")"
            if (blocks == 0)     print "0|FAIL"   # nothing rendered: drift is UNKNOWN, not zero
            else if (drift == 0) print "0|all in sync, no drift (" blocks " pipeline blocks checked)"
            else                 print drift "|would change: " out " (pipelines per instance)"
        }'
}

# shellcheck disable=SC2120  # arguments arrive via main()'s registry dispatch
# trash-sync's run records: the script's own state, so local/ — they lived in a
# repo-relative cache/, which exists only while CACHE_ROOT is the default
# ./cache (found live: any other cache root ended every run in an error)
TRASH_LOG="$LOCAL_DIR/trash-sync.log"
TRASH_STAMP="$LOCAL_DIR/trash-last-sync"
TRASH_SUMMARY="$LOCAL_DIR/trash-last-summary"

# how fresh the sync should be: it rides the update pipeline, so it is as
# fresh as updates are frequent — weekly updates sync weekly. Judged against
# the update timer's last run, not a fixed 26h (which warned six days a week
# on a weekly schedule, found Oct 2026)
TRASH_RUN_GRACE=21600   # 6h for an update run to finish its restore point, pulls, a wait for a stream, and the sync

trash_update_last_run() { # epoch of the update timer's last trigger; empty when it never fired or there is no timer
    local t
    t=$(systemctl show mediastack-update.timer -p LastTriggerUSec --value 2>/dev/null || true)
    [[ -n "$t" && "$t" != n/a && "$t" != 0 ]] || return 0
    date -d "$t" +%s 2>/dev/null || true
}

trash_age_verdict() { # trash_age_verdict NOW STAMP LASTRUN SCHEDULE -> "ok|warn<TAB>message"
    local now=$1 stamp=$2 last=$3 sched=$4 age
    age=$(( (now - stamp) / 3600 ))
    if [[ -z "$sched" ]]; then
        printf 'ok\tTRaSH sync %sh old (no update schedule: it syncs when you run trash-sync)' "$age"
    elif [[ -n "$last" ]] && (( stamp < last && now - last > TRASH_RUN_GRACE )); then
        printf 'warn\tTRaSH sync %sh old — the scheduled update of %s ran without syncing (its log: %s) — run: ./mediastack.sh trash-sync' \
            "$age" "$(date -d "@$last" '+%a %F %R')" "${TRASH_LOG#"$SCRIPT_DIR/"}"
    else
        printf 'ok\tTRaSH sync %sh old' "$age"
    fi
}

trash_stop() { # end a failed trash-sync: exit when it is the command run, return when the update runs it
    # Returned to main, a failure trips the ERR trap after the FAIL lines
    # ("unhandled failure ... return 1"); exit, as wire does — but the update
    # calls this in its own process, under an if, and goes on to report it
    [[ "${CMD:-}" == trash-sync ]] && exit 1
    return 1
}

# Radarr answers 500 on a custom format it did save: reading the new one back
# misses its cache (KeyNotFoundException in CustomFormatService.GetById;
# Radarr v7.0.3, once in 22 installs of the matrix, 11 Dec 2026). Its cache
# then still lacks the format, so a second sync straight after creates it
# again and the database refuses (HTTP 409 "constraint failed": 02-library,
# 13 Dec 2026): the instance is restarted first, its cache read afresh from
# the database, and the second sync adopts the saved format by name. Only
# that error is given a second run: any other, alongside it or alone, fails
# as it always did.
TRASH_CF_RACE="HTTP 500: The given key '[0-9]+' was not present in the dictionary"
trash_cf_race() { # LOG -> rc 0 when its only errors are Radarr's cache race (and recyclarr's echo of the request)
    local others
    grep -qE "$TRASH_CF_RACE" "$1" || return 1
    others=$(grep -E '^\[ERR\]' "$1" | grep -vE "$TRASH_CF_RACE|^\[ERR\] [a-z0-9-]+: Request body:" || true)
    [[ -z "$others" ]]
}
TRASH_RACE_TRIES=3   # restarts and syncs again after Radarr's cache race, each one past different formats
trash_race_cfs() { # LOG -> the custom formats the race hit, by name, comma-separated (recyclarr echoes each request's body after its error)
    grep -A1 -E "$TRASH_CF_RACE" "$1" | grep -oE 'Request body: \{"id":[0-9]+,"name":"[^"]*"' | sed 's/.*"name":"//; s/"$//' | sort -u | paste -sd, - || true
}
trash_race_arrs() { # LOG -> the instances (services) the cache race hit, once each
    grep -oE "^\[ERR\] [a-z0-9-]+: $TRASH_CF_RACE" "$1" | awk '{sub(/:$/, "", $2); print $2}' | sort -u
}
trash_race_restart() { # LOG — each instance the race hit restarted and answering again; rc 1 (said) when one is not
    local a
    for a in $(trash_race_arrs "$1"); do
        # gate-ok: inside trash-sync's own run (its gate is the caller's); an arr's restart drops no stream
        DC restart "$a" >/dev/null 2>&1 || { fail "recyclarr: $a did not restart (its cache must be read afresh before the second sync) — ./mediastack.sh logs $a"; return 1; }
        arr_api_ready "$a" $(( $(date +%s) + API_WAIT )) || { fail "recyclarr: $a did not answer after its restart — ./mediastack.sh logs $a"; return 1; }
        info "recyclarr: $a restarted — its cache now holds what it saved"
    done
}

trash_recyclarr() { # trash_recyclarr LOG [-t] ARGS... — one recyclarr run, shown and kept in LOG; returns recyclarr's exit code
    # The status is read inside the || : a bare "cmd | tee" that fails ends
    # the run under set -e before PIPESTATUS can be read — recyclarr's own
    # error then reached the operator as "unhandled failure" with no FAIL line
    # and no cache/trash-sync.log (found live, Oct 2026; the nightly path ran
    # it under an if, where set -e is off, and handled it)
    local log=$1 tty=() rc=0; shift
    [[ "${1:-}" == -t ]] && { tty=(-t); shift; }
    DC run --rm "${tty[@]}" --no-deps recyclarr "$@" 2>&1 | tee "$log" || rc=${PIPESTATUS[0]}
    return "$rc"
}

cmd_trash_sync() { # trash-sync [--dry-run]
    WIRE_FAILS=0; WIRE_CHANGES=0; WIRE_DRY=0
    [[ "${1:-}" == --dry-run ]] && WIRE_DRY=1
    local insts s rdir live preview
    if (( WIRE_DRY )); then
        hr "trash-sync --dry-run: previewing drift, touching nothing"
    else
        hr "trash-sync: TRaSH Guides via Recyclarr"
    fi
    # render here, in the command's own shell: every helper below runs in a
    # $( ) and would render the stack again (~1s each) — trash-sync spent two
    # silent minutes on that before saying anything (found live, Oct 2026)
    render
    insts=$(trash_instances)
    [[ -n "$insts" ]] || { info "no managed arr instances enabled — nothing to sync"; return 0; }
    wire_gate $insts || die "trash-sync: what it syncs is not running (above) — nothing synced"
    rdir="$(env_get CONFIG_ROOT)/recyclarr"; live="$rdir/recyclarr.yml"; preview="$rdir/recyclarr.preview.yml"
    if (( WIRE_DRY )); then
        # a preview needs a provisioned recyclarr and answered profile choices:
        # both are decisions the real run makes, and a dry run makes none
        sudo test -d "$rdir" || die "recyclarr is not provisioned yet — run './mediastack.sh trash-sync' once, then preview"
        # recyclarr renders its preview with Spectre.Console and discards ALL of
        # that when its stdout is not a TTY (its "log mode"); the run below
        # forces a pty, which needs a terminal on our stdin to attach
        [[ -t 0 ]] || die "trash-sync --dry-run needs a terminal (recyclarr only renders a preview on a TTY)"
        for s in $insts; do
            [[ -n "$(env_get "$(trash_envkey "$s")")" ]] \
                || die "$s: no TRaSH profile chosen yet — ./mediastack.sh configure asks it, then preview"
        done
        hr "trash-sync: generate config (preview copy)"
        # the generated config goes to a scratch file beside the live one; the
        # preview syncs from it so the diff being previewed is the real one
        trash_gen_config "$preview"
        if sudo cmp -s "$live" "$preview" 2>/dev/null; then
            ok "recyclarr.yml unchanged"
        else
            w_would "install the regenerated recyclarr.yml (differs from the live one)" || true
        fi
    else
        trash_profiles_ready
        hr "trash-sync: provision"
        trash_provision || { fail "trash-sync aborted: provisioning failed."; trash_stop; return 1; }
        hr "trash-sync: generate config"
        trash_gen_config
    fi
    hr "trash-sync: ownership banners"
    local deadline=$(( $(date +%s) + API_WAIT ))   # one budget shared by every instance
    for s in $insts; do
        [[ "$(env_get "$(trash_envkey "$s")")" == skip ]] && continue
        arr_api_ready "$s" "$deadline" || continue
        trash_sentinel "$s"
    done
    hr "trash-sync: recyclarr"
    # a failed fetch makes recyclarr delete its guide copy: never start it
    # while the tunnel it rides cannot reach GitHub
    vpn_egress_ready recyclarr || { (( WIRE_DRY )) && sudo rm -f "$preview"; trash_stop; return 1; }
    local slog rc summary
    slog=$(mktemp)
    if (( WIRE_DRY )); then
        # -t: force a pseudo-TTY even though our stdout is a pipe — without it
        # recyclarr enters log mode and prints no preview at all
        rc=0; trash_recyclarr "$slog" -t sync --preview --config /config/recyclarr.preview.yml || rc=$?
        sudo rm -f "$preview"
        summary=$(trash_preview_summarize "$slog"); rm -f "$slog"
        WIRE_CHANGES=$((WIRE_CHANGES + ${summary%%|*})); summary=${summary#*|}
        if (( rc != 0 )); then
            wfail "recyclarr preview failed — output above is the evidence"
        elif [[ "$summary" == FAIL ]]; then
            wfail "recyclarr rendered no '(Preview)' blocks — drift UNCONFIRMED (a clean preview prints one block per pipeline per instance; check the output above and: docs/trash-sync.md)"
        else
            ok "preview complete — $summary"
        fi
        echo
        if (( WIRE_FAILS )); then fail "dry-run finished with $WIRE_FAILS failure(s)."; trash_stop; return 1; fi
        info "dry-run complete: $WIRE_CHANGES change(s) would be applied. Run without --dry-run to apply."
        return 0
    fi
    # keep the pinned :8 tag current (patch releases only — a major bump is
    # a schema migration and stays a deliberate, manual tag change)
    DC pull -q recyclarr 2>/dev/null \
        && info "recyclarr image: pinned tag up to date" \
        || warn "recyclarr image pull failed (registry unreachable?) — syncing with the local image"
    rc=0; trash_recyclarr "$slog" sync || rc=$?
    # Radarr's cache race can hit more than one custom format in one sync: the
    # second sync once met it on another (the matrix, 16 Dec 2026). Each retry
    # must move on — a format that fails again is no race that passes.
    local cur=$slog nlog tries=0 last="" now
    while (( rc != 0 )) && trash_cf_race "$cur" && (( tries < TRASH_RACE_TRIES )); do
        now=$(trash_race_cfs "$cur")
        if [[ "$now" == "$last" ]]; then
            warn "recyclarr: $(trash_race_arrs "$cur" | paste -sd, | sed 's/,/, /g') answered 500 again on the same custom format(s) ($now) after a restart — not the cache race passing; the sync fails"
            break
        fi
        last=$now; tries=$((tries + 1))
        warn "recyclarr: $(trash_race_arrs "$cur" | paste -sd, | sed 's/,/, /g') answered 500 on custom format(s) it had just saved ($now: the arrs' cache race — docs/trash-sync.md) — restarting it, then syncing again ($tries of $TRASH_RACE_TRIES)"
        nlog=$(mktemp)
        if trash_race_restart "$cur"; then rc=0; trash_recyclarr "$nlog" sync || rc=$?; fi
        { echo "── sync $((tries + 1)) (Radarr's cache race above) ──"; cat "$nlog"; } >> "$slog"
        [[ "$cur" == "$slog" ]] || rm -f "$cur"
        cur=$nlog
    done
    # every run's changes, not the last one's: a retry finds the first run's work already done (found live
    # 28 Dec 2026: a fresh install's summary named only the retried instance)
    summary=$(trash_summarize "$slog")
    # the retry adopts what the first run made before the 500: Recyclarr's "already existed … replaced" is that
    (( tries == 0 )) || ! grep -q 'already existed in the service and were replaced' "$cur" \
        || info "recyclarr: the formats it says \"already existed … replaced\" are the ones its first run made before the 500 — expected after a retry"
    [[ "$cur" == "$slog" ]] || rm -f "$cur"
    mkdir -p "$LOCAL_DIR"
    install -m 644 "$slog" "$TRASH_LOG"; rm -f "$slog"
    if (( rc == 0 )); then
        date +%s > "$TRASH_STAMP"
        printf '%s' "$summary" > "$TRASH_SUMMARY"
        ok "sync complete — $summary (full log: ${TRASH_LOG#"$SCRIPT_DIR/"})"
    else
        wfail "recyclarr sync failed — output above is the evidence (also: ${TRASH_LOG#"$SCRIPT_DIR/"})"
    fi
    local f owned=("$LOCAL_DIR")   # a root run (the update timer) hands what it wrote to the repo's owner
    for f in "$TRASH_LOG" "$TRASH_STAMP" "$TRASH_SUMMARY"; do [[ -e "$f" ]] && owned+=("$f"); done
    repo_owned "${owned[@]}"
    # Seerr's entries that waited for these profiles (seerr_media_manager_connect): added now
    if (( rc == 0 )) && [[ -n "$(state_get "$SEERR_WAITS_STATE")" ]] && svc_enabled seerr; then wire_run seerr; fi
    if (( WIRE_FAILS )); then
        fail "trash-sync finished with $WIRE_FAILS failure(s)."; trash_stop; return 1
    fi
    ok "trash-sync complete."
}

recyclarr_pin_notice() { # the pin on recyclarr's major (":8") is deliberate, a newer major a visible decision (update)
    local rc_pin rc_latest
    # a notice never fails its caller: GitHub unreachable means no notice tonight
    rc_pin=$(grep -oE 'recyclarr/recyclarr:[0-9]+' services/recyclarr/compose.yml 2>/dev/null | cut -d: -f2 || true)
    rc_latest=$(scurl -sf -m 10 https://github.com/recyclarr/recyclarr/releases.atom 2>/dev/null \
                | grep -oE '<title>v[0-9]+' | sed -n 1p | grep -oE '[0-9]+' || true)
    if [[ -n "$rc_pin" && -n "$rc_latest" ]] && (( rc_latest > rc_pin )); then
        warn "recyclarr v$rc_latest is out; the stack pins major v$rc_pin — review the breaking changes, then bump the tag in services/recyclarr/compose.yml when ready"
        notify ops "Recyclarr v$rc_latest available" "Stack pins major **v$rc_pin**. Review upstream breaking changes, then bump \`services/recyclarr/compose.yml\`." warning
    fi
}
