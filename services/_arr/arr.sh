#!/usr/bin/env bash
# services/_arr/arr.sh — the arr family (radarr, radarr-4k, sonarr,
# sonarr-anime, lidarr): one implementation for every instance — API client,
# per-type facts (ARR_META), login, readiness and the `wire arr` role. The
# instances themselves are compose-only: services/<instance>/compose.yml.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

arr_logins() { printf 'the arrs (one login for every one of them)\tARR_USER\tARR_PASSWORD\task_user\n'; }   # lib/logins.sh: every arr-family fragment names it (mediastack.logins)

arr_key() { # arr_key <svc> -> api key from its config.xml ("" while initialising)
    sudo grep -oP '<ApiKey>\K[^<]+' "$(env_get CONFIG_ROOT)/$1/config.xml" 2>/dev/null | sed -n 1p || true
}

arr_url() { svc_local_url "$1"; }

arr_repoint() { # arr_repoint [--force] <api base> <key> <resource> <list JSON> <entry name> field=value...
    # PUT the entry back with just those fields changed. Secrets the API masked
    # on GET ("********") go back as-is and the app keeps its stored value — the
    # same round trip its own UI does (Servarr SchemaBuilder.ReadFromSchema).
    # --force saves without the app's own connection test (forceSave): for an
    # entry whose test reaches past the stack (a notification), so a slow
    # outside service cannot block a change of where mediastack points it.
    local q=""; [[ "${1:-}" == --force ]] && { q="?forceSave=true"; shift; }
    local base="$1" key="$2" res="$3" list="$4" name="$5" kv entry; shift 5
    entry=$(jq -c --arg n "$name" '[.[]? | select(.name == $n)][0] // empty' <<<"$list")
    [[ -n "$entry" ]] || { echo "entry '$name' is gone"; return 1; }
    # the values reach jq on its stdin, never its command line: a key or a password among them (printf is a builtin)
    entry=$(for kv in "$@"; do printf '%s\t%s\n' "${kv%%=*}" "${kv#*=}"; done \
        | jq -Rnc --slurpfile e <(printf '%s' "$entry") '
            [inputs | split("\t") | {k: .[0], v: (.[1:] | join("\t"))}] as $kv
            | $e[0] | .fields |= map(.name as $f | (first($kv[] | select(.k == $f)) // null) as $m
                | if $m == null then . else .value = (if (.value | type) == "number" then ($m.v | tonumber) else $m.v end) end)')
    api PUT "$base/$res/$(jq -r '.id' <<<"$entry")$q" "$key" "$entry"
}
arr_entry_enable() { # arr_entry_enable <api base> <key> <resource> <list JSON> <entry name> true|false
    # PUT the entry back with only .enable changed; switching one off skips the
    # app's own connection test (forceSave) — the client may well be gone
    local entry q=""; [[ "$6" == false ]] && q="?forceSave=true"
    entry=$(jq -c --arg n "$5" --argjson on "$6" '[.[]? | select(.name == $n)][0] // empty | .enable = $on' <<<"$4")
    [[ -n "$entry" ]] || { echo "entry '$5' is gone"; return 1; }
    api PUT "$1/$3/$(jq -r '.id' <<<"$entry")$q" "$2" "$entry"
}
arr_entry_fields() { # arr_entry_fields <list JSON> <entry name> -> "field=value" lines
    jq -r --arg n "$2" '.[]? | select(.name == $n) | .fields[]? | "\(.name)=\(.value // "" | tostring)"' <<<"$1" 2>/dev/null || true
}
arr_entry_field() { # arr_entry_field <list JSON> <entry name> <field> -> value
    arr_entry_fields "$1" "$2" | sed -n "s/^$3=//p" | sed -n 1p
}
# ARR_META — every per-type fact wire needs, one row per arr type, so a new
# type (readarr, whisparr) is a row here instead of a hunt through recipes.
#   api       API version path            impl      Prowlarr implementation name
#   catfield  download-client category    major     app major (cleanuparr's "version")
#   jftype    Jellyfin collection type    jfname    default Jellyfin library name
#   titles    its titles' API (each with its folder, .path)
declare -A ARR_META=(
    [sonarr.api]=v3  [sonarr.impl]=Sonarr [sonarr.catfield]=tvCategory    [sonarr.major]=4 [sonarr.jftype]=tvshows [sonarr.jfname]="TV Shows" [sonarr.titles]=series
    [radarr.api]=v3  [radarr.impl]=Radarr [radarr.catfield]=movieCategory [radarr.major]=6 [radarr.jftype]=movies  [radarr.jfname]=Movies     [radarr.titles]=movie
    [lidarr.api]=v1  [lidarr.impl]=Lidarr [lidarr.catfield]=musicCategory [lidarr.major]=3 [lidarr.jftype]=music   [lidarr.jfname]=Music      [lidarr.titles]=artist
)
arr_known() { [[ -n "${ARR_META[${1:-?}.api]:-}" ]]; }   # arr_known TYPE — a type wire supports
arr_meta() { # arr_meta TYPE FIELD — dies loud on a gap: a wrong default here is a silent misconfig
    local v="${ARR_META[${1:-?}.$2]:-}"
    [[ -n "$v" ]] || die "arr type '${1:-<none>}' has no '$2' in ARR_META (services/_arr/arr.sh)"
    echo "$v"
}
arr_apiver() { # prowlarr speaks v1; every arr instance its type's version
    [[ "$1" == prowlarr ]] && { echo v1; return; }
    arr_meta "$(svc_label "$1" mediastack.arrtype)" api
}

arr_pretty_name() { # sonarr-anime -> "Sonarr (Anime)", radarr-4k -> "Radarr (4K)"
    local s="$1" ty suffix
    ty=$(svc_label "$s" mediastack.arrtype)
    suffix=${s#"$ty"}; suffix=${suffix#-}
    case "$suffix" in
        "")    echo "${ty^}" ;;
        4k)    echo "${ty^} (4K)" ;;
        anime) echo "${ty^} (Anime)" ;;
        *)     echo "${ty^} (${suffix^})" ;;
    esac
}

arr_instance_name() { # brand the instance so notifications are tellable apart;
                      # only replaces the stock default — a custom name is yours
    local s="$1" key ep cur have want
    key=$(arr_key "$s"); [[ -n "$key" ]] || return 0
    ep="$(arr_url "$s")/api/$(arr_apiver "$s")/config/host"
    # an unread setting is a failure of its own: a write built from it would carry the error, not the settings
    cur=$(api GET "$ep" "$key") || { wfail "$s: could not read its settings to check its instance name — $(oneline "$cur")"; return 0; }
    have=$(jq -r '.instanceName // empty' <<<"$cur")
    want=$(arr_pretty_name "$s")
    # one-off (stays inline, not an ensure_field concern): a custom name — non-empty,
    # different from what we'd set, and not the stock lowercase default — is the
    # operator's, so never touch it. Must check "!= want" first so a correctly
    # branded instance (e.g. "Radarr (4K)") reads as already-set, not custom.
    if [[ -n "$have" && "$have" != "$want" && "${have,,}" != "$(svc_label "$s" mediastack.arrtype)" ]]; then
        ok "$s: instance name '$have' (custom) — untouched"; return 0
    fi
    ensure_field "$s" "$ep" "$key" "$cur" instanceName "$want" "instance name"
}

arr_login() { # the arr's own login: "external" (trust the gate) when gate_trusted, the shared forms login otherwise
    local s="$1" key url cur
    gate_trusted "$s" || { arr_forms_login "$s"; return; }
    key=$(arr_key "$s"); [[ -n "$key" ]] || return 0
    url=$(arr_url "$s")
    cur=$(api GET "$url/api/$(arr_apiver "$s")/config/host" "$key") \
        || { wfail "$s: could not read its settings to check how it signs in — $(oneline "$cur")"; return 0; }
    local match=no
    jq -e '.authenticationMethod == "external"' <<<"$cur" >/dev/null 2>&1 && match=yes
    # external: the arr trusts what is in front of it — the portal; its API
    # still demands the API key (companion apps reach /api past the gate)
    ensure_resource "$match" "$s: trust the portal (one login) — reachable only through it" \
        "$s: trusts the portal" "$s: could not switch to trusting the portal — check: logs $s" \
        -- api PUT "$url/api/$(arr_apiver "$s")/config/host" "$key" "$(jq -c '.authenticationMethod="external"' <<<"$cur")"
}

arr_forms_login() { # shared operator login on an arr-family UI; idempotent
    local s="$1" auser apass key url cur body verb=enable match=no
    [[ "${2:-}" == force ]] && verb=rotate
    auser=$(env_get ARR_USER); apass=$(env_get ARR_PASSWORD)
    [[ -n "$auser" && -n "$apass" ]] || { info "$s: shared arr login not set yet — 'wire arr' creates it"; return 0; }
    key=$(arr_key "$s"); [[ -n "$key" ]] || return 0
    url=$(arr_url "$s")
    cur=$(api GET "$url/api/$(arr_apiver "$s")/config/host" "$key") \
        || { wfail "$s: could not read its settings to check its login — $(oneline "$cur")"; return 0; }
    # match on the readable subset (the password is write-only); a forced
    # rotate never matches — one-off, stays inline
    [[ "${2:-}" != force ]] && jq -e --arg u "$auser" '.authenticationMethod=="forms" and .username==$u' <<<"$cur" >/dev/null 2>&1 && match=yes
    body=$(jq -c --arg u "$auser" --arg p "$apass" \
        '.authenticationMethod="forms" | .authenticationRequired="enabled"
         | .username=$u | .password=$p | .passwordConfirmation=$p' <<<"$cur")
    ensure_resource "$match" "$s: $verb forms login for '$auser'" \
        "$s: forms login for '$auser'" "$s: auth setup rejected by the API — set it once in its UI; check: logs $s" \
        -- api PUT "$url/api/$(arr_apiver "$s")/config/host" "$key" "$body"
}

# container "running" is not API "ready" — after a cold restart the arrs
# answer errors for a few seconds. Poll each instance before touching it.
arr_api_ready() { # arr_api_ready <svc> <shared-deadline-epoch> -> 0 ready
    local key; key=$(arr_key "$1")
    [[ -n "$key" ]] || { wfail "$1: no API key readable from its config — is it initialised? (./mediastack.sh wire arr)"; return 1; }
    http_ready --until "$2" "$1" "$(arr_url "$1")/api/$(arr_apiver "$1")/system/status" '^200$' -H "X-Api-Key: $key"
}
wire_arrs_ready() { # every arr-family API answering before a role reads or writes it
    # `up` runs roles right after recreating the VPN group, when the containers
    # run (wire_gate passes) but their APIs still refuse — and a refused read
    # must never look like "nothing configured". One shared budget; remembered
    # for the rest of this run.
    (( WIRE_ARRS_OK )) && return 0
    local s deadline=$(( $(date +%s) + API_WAIT )) rc=0
    for s in $(arr_instances) $(svc_enabled prowlarr && echo prowlarr); do
        arr_api_ready "$s" "$deadline" || rc=1
    done
    (( rc )) || WIRE_ARRS_OK=1
    return $rc
}

# shellcheck disable=SC2120  # type argument is optional by design
arr_instances() { # arr_instances [type] -> enabled arr services (optionally by type)
    local s t
    render   # in this scope: each $(svc_label) below would otherwise render again (render's CACHING SEMANTICS)
    for s in $(svc_enabled_managed); do
        t=$(svc_label "$s" mediastack.arrtype)
        [[ -n "$t" ]] || continue
        [[ -z "${1:-}" || "$t" == "$1" ]] || continue
        echo "$s"
    done
}

ARR_HEALTH_WAIT=30   # seconds the arrs may take to re-check their health before doctor reads their lists
# An app checks its health on its own schedule: after a restart its list can
# hold only some findings, or old ones (found live Nov 2026), so doctor has
# each re-check first. All are asked at once, then waited for together: one
# after another, each ~2.5 s of polling, they were ~9 s of doctor (the test box, Dec 2026)
arr_health_start() { # arr_health_start SVC KEY -> the re-check's command id; rc 1 when it could not be asked
    local out id
    out=$(api POST "$(arr_url "$1")/api/$(arr_apiver "$1")/command" "$2" '{"name":"CheckHealth"}') || return 1
    id=$(jq -r '.id // empty' <<<"$out" 2>/dev/null || true); [[ -n "$id" ]] || return 1
    echo "$id"
}
arr_health_state() { # arr_health_state SVC KEY ID -> completed | failed | running (a command it cannot read: failed)
    local out st
    out=$(api GET "$(arr_url "$1")/api/$(arr_apiver "$1")/command/$3" "$2") || { echo failed; return 0; }
    st=$(jq -r '.status // empty' <<<"$out" 2>/dev/null || true)
    case "$st" in completed) echo completed ;; failed|aborted|cancelled) echo failed ;; *) echo running ;; esac
}

ARR_NO_INDEXER_CHECKS='IndexerRssCheck IndexerSearchCheck IndexerCheck'   # each app's "no indexers" check: Sonarr/Radarr/Lidarr's two, Prowlarr's one
ARR_INDEXER_DOWN_CHECKS='IndexerRssCheck IndexerSearchCheck IndexerStatusCheck IndexerLongTermStatusCheck'   # each app's "indexers failing" checks, Prowlarr's among them

arr_doctor() { # doctor: apps — each arr's and Prowlarr's own health list (indexers, download client, root folders, its notification connection to the hub)
    local s key out n id st i none=0 down=0 pidx names drop
    local -a apps=() pend=()
    local -A keys=() ids=() fresh=()
    for s in $(arr_instances) $(svc_enabled prowlarr && echo prowlarr); do
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || continue
        key=$(arr_key "$s")
        [[ -n "$key" ]] || { warn "$s: no API key yet — still initialising?"; continue; }
        apps+=("$s"); keys[$s]=$key
        if id=$(arr_health_start "$s" "$key"); then ids[$s]=$id; pend+=("$s"); fi
    done
    # every re-check at once, then waited for together (up to ARR_HEALTH_WAIT)
    for (( i = 0; i < ARR_HEALTH_WAIT && ${#pend[@]}; i++ )); do
        local -a still=()
        for s in "${pend[@]}"; do
            st=$(arr_health_state "$s" "${keys[$s]}" "${ids[$s]}")
            case "$st" in completed) fresh[$s]=1 ;; running) still+=("$s") ;; esac
        done
        pend=("${still[@]}")
        (( ${#pend[@]} )) && sleep 1
    done
    # Prowlarr has no indexers at all (a fresh install): one line, not two for each arr and one for it
    # (the checklist on the test box, Dec 2026: 6 FAILs and 5 WARNs, a doctor that failed on a fresh install)
    # Every indexer in Prowlarr failing: one line too, naming them — each arr searches through it and
    # says the same three ways (the unplug test on the test box, 30 Dec 2026: 16 lines for one indexer down)
    pidx=""
    [[ -n "${keys[prowlarr]:-}" ]] && { pidx=$(api GET "$(arr_url prowlarr)/api/$(arr_apiver prowlarr)/indexer" "${keys[prowlarr]}") || pidx=""; }
    if [[ "$(jq 'if type == "array" then length else -1 end' <<<"${pidx:-null}" 2>/dev/null)" == 0 ]]; then
        none=1
        warn "no indexers yet: nothing can be searched or grabbed — add them in Prowlarr (it gives them to every arr)"
    elif [[ -n "$pidx" ]] && out=$(api GET "$(arr_url prowlarr)/api/$(arr_apiver prowlarr)/health" "${keys[prowlarr]}") \
        && jq -e 'type == "array" and any(.[]; (.source == "IndexerStatusCheck" or .source == "IndexerLongTermStatusCheck") and ((.message // "") | test("^All indexers are unavailable")))' <<<"$out" >/dev/null 2>&1; then
        down=1
        names=$(jq -r '[.[]? | select(.enable != false) | .name] | join(", ")' <<<"$pidx" 2>/dev/null || true)
        if (( ${DOCTOR_OFFLINE:-0} )); then UNTRUSTED=$names warn "every indexer in Prowlarr is failing (${names:-its indexers})$(doctor_offline_note)"
        else UNTRUSTED=$names d_fail "every indexer in Prowlarr is failing (${names:-its indexers}): nothing can be searched or grabbed" \
            "Prowlarr's own health check: each indexer failed its recent requests (the site down or blocking, or no internet here); the arrs search through it, so their own indexer warnings are the same news — said once" \
            "open Prowlarr -> Indexers and test each; add one that answers (another public indexer, or your tracker's)"
        fi
    fi
    drop=""; (( none )) && drop=$ARR_NO_INDEXER_CHECKS; (( down )) && drop=$ARR_INDEXER_DOWN_CHECKS
    for s in "${apps[@]}"; do
        key=${keys[$s]}
        [[ -n "${fresh[$s]:-}" ]] || info "$s: could not have it re-check its health — its list may be from before its last restart"
        if ! out=$(api GET "$(arr_url "$s")/api/$(arr_apiver "$s")/health" "$key"); then
            warn "$s: its health list is unreadable: $(oneline "$out")"; continue
        fi
        jq -e 'type == "array"' <<<"$out" >/dev/null 2>&1 \
            || { warn "$s: its health list is not a list: $(oneline "$out")"; continue; }
        # its own "update available" (UpdateCheck) is left out: the stack updates the
        # image (update), never the app in place — it was a WARN on every fresh install
        out=$(jq -c '[.[] | select(.source != "UpdateCheck")]' <<<"$out")
        [[ -z "$drop" ]] || out=$(jq -c --arg c " $drop " '[.[] | select((.source // "") as $s | $c | contains(" " + $s + " ") | not)]' <<<"$out")
        n=0
        while IFS=$'\t' read -r type msg wiki; do
            n=$((n+1))
            case "$type" in
                error)   UNTRUSTED=$msg d_fail "$s: $msg" "$s's own health check reports it (System -> Status)" "${wiki:-open $s -> System -> Status}" ;;
                warning) UNTRUSTED=$msg warn "$s: $msg" ;;
                *)       UNTRUSTED=$msg info "$s: $msg" ;;
            esac
        done < <(jq -r '.[] | [.type, .message, (.wikiUrl // "" | tostring)] | @tsv' <<<"$out")
        (( n )) || ok "$s: its health list is clear"
    done
}

support_arr() { # support: one arr's own view — version, health list, root folders, download clients, indexers (Prowlarr: its apps too)
    local s=$1 key base out
    sp_running "$s" || return 0
    key=$(arr_key "$s"); [[ -n "$key" ]] || { echo "no API key yet — still initialising?"; return 0; }
    base="$(arr_url "$s")/api/$(arr_apiver "$s")"
    out=$(api GET "$base/system/status" "$key") && jq -r '"version \(.version), on \(.osName // "?") \(.osVersion // "")"' <<<"$out" || echo "status unreadable: $(oneline "$out")"
    if out=$(api GET "$base/health" "$key"); then jq -r 'if length == 0 then "health: clear" else .[] | "health \(.type): \(.message)" end' <<<"$out"
    else echo "health unreadable: $(oneline "$out")"; fi
    if [[ "$s" != prowlarr ]]; then
        out=$(api GET "$base/rootfolder" "$key") && jq -r '.[] | "root folder \(.path): \(if .accessible then "reachable" else "NOT reachable" end), \((.freeSpace // 0) / 1073741824 | floor) GiB free"' <<<"$out" || echo "root folders unreadable: $(oneline "$out")"
    fi
    # its category fields (movieCategory, tvCategory, movieImportedCategory...) by name, the ones set only
    out=$(api GET "$base/downloadclient" "$key") && jq -r '.[] | "download client \(.name) (\(.implementation)): \(if .enable then "on" else "off" end)\([.fields[]? | select((.name | test("category$"; "i")) and ((.value // "") | tostring) != "") | ", \(.name) \(.value)"] | join(""))"' <<<"$out" || echo "download clients unreadable: $(oneline "$out")"
    out=$(api GET "$base/indexer" "$key") && jq -r '"indexers: \(length), \([.[] | select(.enable)] | length) on"' <<<"$out" || echo "indexers unreadable: $(oneline "$out")"
    if [[ "$s" == prowlarr ]]; then
        out=$(api GET "$base/applications" "$key") && jq -r '.[] | "app \(.name) (\(.implementation)), sync \(.syncLevel)"' <<<"$out" || echo "apps unreadable: $(oneline "$out")"
    fi
    return 0
}

arr_kind() { # arr_kind SVC -> the kind of media it files into: the one its mediastack.kinds names through /data (none: none)
    kinds_label_rows "$(svc_label "$1" mediastack.kinds)" | awk -F'\t' '$2 == "-" && !f { print $1; f = 1 }'
}

arr_library_folders() { # arr_library_folders SVC API-BASE KEY TYPE ROOTFOLDERS-JSON — a root folder each for its kind's extra folders; one let go, removed
    local s=$1 base=$2 key=$3 t=$4 cur=$5 k n kk p _j l path exists body note id out
    k=$(arr_kind "$s"); [[ -n "$k" ]] || return 0
    lib_wire_load || return 0
    while IFS=$'\t' read -r n kk p _j l; do
        [[ "$kk" == "$k" ]] || continue
        path=/data/media/$n
        exists=no; [[ -n "$(jq -r --arg p "$path" '.[]? | select((.path | rtrimstr("/")) == $p) | .id' <<<"$cur")" ]] && exists=yes
        if [[ "$t" == lidarr ]]; then
            body=$(jq -cn --arg n "$([[ "$l" != - ]] && echo "$l" || echo "Music ($n)")" --arg p "$path" \
                '{name: $n, path: $p, defaultMetadataProfileId: 1, defaultQualityProfileId: 1, defaultMonitorOption: "all", defaultTags: []}')
        else
            body=$(jq -cn --arg p "$path" '{path: $p}')
        fi
        note=""; [[ "$p" == - ]] || note=" — its own mount: imports and deletes there are copies"
        ensure_resource "$exists" "$s: register root folder $path ([$n])" \
            "$s: root folder $path registered ([$n]$note)" "$s: root folder $path rejected" \
            -- api POST "$base/rootfolder" "$key" "$body"
    done < <(lib_rows)
    for n in $(lib_retired "$s"); do
        id=$(jq -r --arg p "/data/media/$n" '.[]? | select((.path | rtrimstr("/")) == $p) | .id' <<<"$cur")
        if [[ -z "$id" ]]; then (( WIRE_DRY )) || lib_retired_done "$s" "$n"; continue; fi
        w_would "$s: remove root folder /data/media/$n ([$n] left custom/libraries.ini)" || continue
        if out=$(api DELETE "$base/rootfolder/$id" "$key"); then ok "$s: root folder /data/media/$n removed ([$n] let go)"; lib_retired_done "$s" "$n"
        else wfail "$s: removing root folder /data/media/$n was rejected — $(oneline "$out")"; fi
    done
}

# ---- arr root folders + download client ----
arr_wire() { # wire's setup (lib/wire.sh) for every arr instance: login, name, recycle bin, root and library folders; the download client is each one's connect
    hr "wire: arr instances (root folders + download client + recycle bin)"
    local insts; insts=$(arr_instances)
    [[ -n "$insts" ]] || { info "no arr instances enabled"; wire_halt; return 0; }
    wire_gate $insts || { wire_halt; return 0; }
    wire_arrs_ready || true
    local recycle_ok=1   # the bin's placement is checked once, before any arr
    if recycle_on; then recycle_prepare || recycle_ok=0; fi
    # --- arr login (the first-run "authentication required" gate): configure records it
    local auser apass
    auser=$(env_get ARR_USER); apass=$(env_get ARR_PASSWORD)
    if [[ -z "$auser" || -z "$apass" ]]; then
        wfail "the arrs' login is not in .env (ARR_USER / ARR_PASSWORD) — ./mediastack.sh up records one, then re-run wire"; wire_halt; return 0
    fi
    local s key url root t cur
    for s in $insts; do
        key=$(arr_key "$s")
        [[ -n "$key" ]] || { wfail "$s: no ApiKey in config.xml yet (still initialising?) — re-run wire in a minute"; continue; }
        url=$(arr_url "$s"); root=$(svc_label "$s" mediastack.rootfolder)
        # authentication — its own forms login, or trusting the portal (gate_trusted)
        arr_login "$s"
        arr_instance_name "$s"
        (( recycle_ok )) && arr_recycle "$s" "$url" "$key"
        arr_naming "$s" "$url/api/$(arr_apiver "$s")" "$key" "$(svc_label "$s" mediastack.arrtype)"
        # root folder
        t=$(svc_label "$s" mediastack.arrtype)
        cur=$(api GET "$url/api/$(arr_apiver "$s")/rootfolder" "$key") \
            || { wfail "$s: could not read its root folders — nothing created [$(oneline "$cur")]"; continue; }
        local rexists=no; grep -q "\"path\":\"$root\"" <<<"${cur//[[:space:]]/}" && rexists=yes
        local rbody
        if [[ "$t" == lidarr ]]; then
            # lidarr root folders carry library defaults (unlike sonarr/radarr);
            # profile IDs 1 = the built-in Standard profiles on a fresh install
            rbody="{\"name\":\"Music\",\"path\":\"$root\",\"defaultMetadataProfileId\":1,\"defaultQualityProfileId\":1,\"defaultMonitorOption\":\"all\",\"defaultTags\":[]}"
        else
            rbody="{\"path\":\"$root\"}"
        fi
        ensure_resource "$rexists" "$s: register root folder $root" \
            "$s: root folder $root registered" "$s: root folder rejected" \
            -- api POST "$url/api/$(arr_apiver "$s")/rootfolder" "$key" "$rbody"
        arr_library_folders "$s" "$url/api/$(arr_apiver "$s")" "$key" "$t" "$cur"   # the extra library folders of its kind (custom/libraries.ini)
    done
}

# ---- how each arr names what it imports (NAMING; services/_arr/README.md) ----
# TRaSH's naming scheme (their naming JSON, TRaSH-Guides/Guides docs/json/
# {radarr,sonarr}/naming, read Dec 2026), set while an arr still has the
# formats it ships with — once set, or changed by you, it is yours: wire
# never touches it again. Films: TRaSH's default folder (nothing after the
# year: an ID there trips Radarr's import of a library it did not make) and
# its standard file, the edition after " - " so Jellyfin groups two editions
# in one folder as versions of one film. Series: its Jellyfin folder, with
# the TVDB ID, so Jellyfin matches a show exactly; anime its own format (the
# absolute number). Lidarr has no TRaSH scheme: its own formats, renaming on.
# Files already there keep their names — renaming them is the arr's
# Organize, by hand (Jellyfin tracks items by path: watch history).
# shellcheck disable=SC2034  # read by name: arr_naming_set
ARR_NAMING_SHIPPED_RADARR='{"renameMovies":false,"standardMovieFormat":"{Movie Title} ({Release Year}) {Quality Full}","movieFolderFormat":"{Movie Title} ({Release Year})"}'
# shellcheck disable=SC2034  # read by name: arr_naming_set
ARR_NAMING_SHIPPED_SONARR='{"renameEpisodes":false,"standardEpisodeFormat":"{Series Title} - S{season:00}E{episode:00} - {Episode Title} {Quality Full}","dailyEpisodeFormat":"{Series Title} - {Air-Date} - {Episode Title} {Quality Full}","animeEpisodeFormat":"{Series Title} - S{season:00}E{episode:00} - {Episode Title} {Quality Full}","seriesFolderFormat":"{Series Title}","seasonFolderFormat":"Season {season}"}'
# shellcheck disable=SC2034  # read by name: arr_naming_set
ARR_NAMING_SHIPPED_LIDARR='{"renameTracks":false,"standardTrackFormat":"{Album Title} ({Release Year})/{Artist Name} - {Album Title} - {track:00} - {Track Title}","multiDiscTrackFormat":"{Album Title} ({Release Year})/{Medium Format} {medium:00}/{Artist Name} - {Album Title} - {track:00} - {Track Title}","artistFolderFormat":"{Artist Name}"}'
# shellcheck disable=SC2034  # read by name: arr_naming_set
ARR_NAMING_TRASH_RADARR='{"renameMovies":true,"replaceIllegalCharacters":true,"standardMovieFormat":"{Movie CleanTitle} {(Release Year)} - {{Edition Tags}} {[MediaInfo 3D]}{[Custom Formats]}{[Quality Full]}{[Mediainfo AudioCodec}{ Mediainfo AudioChannels]}{[MediaInfo VideoDynamicRangeType]}{[Mediainfo VideoCodec]}{-Release Group}","movieFolderFormat":"{Movie CleanTitle} ({Release Year})"}'
# shellcheck disable=SC2034  # read by name: arr_naming_set
ARR_NAMING_TRASH_SONARR='{"renameEpisodes":true,"replaceIllegalCharacters":true,"standardEpisodeFormat":"{Series CleanTitleWithoutYear} {(Series Year)} - S{season:00}E{episode:00} - {Episode CleanTitle:90} {[Custom Formats]}{[Quality Full]}{[Mediainfo AudioCodec}{ Mediainfo AudioChannels]}{[MediaInfo VideoDynamicRangeType]}{[Mediainfo VideoCodec]}{-Release Group}","dailyEpisodeFormat":"{Series CleanTitleWithoutYear} {(Series Year)} - {Air-Date} - {Episode CleanTitle:90} {[Custom Formats]}{[Quality Full]}{[Mediainfo AudioCodec}{ Mediainfo AudioChannels]}{[MediaInfo VideoDynamicRangeType]}{[Mediainfo VideoCodec]}{-Release Group}","animeEpisodeFormat":"{Series CleanTitleWithoutYear} {(Series Year)} - S{season:00}E{episode:00} - {absolute:000} - {Episode CleanTitle:90} {[Custom Formats]}{[Quality Full]}{[Mediainfo AudioCodec}{ Mediainfo AudioChannels]}{MediaInfo AudioLanguages}{[MediaInfo VideoDynamicRangeType]}[{Mediainfo VideoCodec }{MediaInfo VideoBitDepth}bit]{-Release Group}","seriesFolderFormat":"{Series CleanTitleWithoutYear} {(Series Year)} [tvdbid-{TvdbId}]","seasonFolderFormat":"Season {season:00}"}'
# shellcheck disable=SC2034  # read by name: arr_naming_set
ARR_NAMING_TRASH_LIDARR='{"renameTracks":true,"replaceIllegalCharacters":true}'

arr_naming_set() { # arr_naming_set TYPE KIND(SHIPPED|TRASH) -> its fields as JSON ("" for a type it has none for)
    local v="ARR_NAMING_${2}_${1^^}"
    printf '%s' "${!v:-}"
}
arr_naming_holds() { jq -e --argjson w "$2" '. as $c | $w | to_entries | all(.value == $c[.key])' <<<"$1" >/dev/null 2>&1; }   # CUR WANT -> rc 0: every field of WANT as CUR has it

arr_naming_question() { # NAMING: the questionnaire's (recyclarr_questions asks it: the TRaSH step) — the arrs name new files TRaSH's way, or as they ship
    [[ -n "$(arr_instances)" ]] || return 0
    local cur; cur=$(env_get NAMING)
    if answer NAMING; then
        env_set NAMING "$REPLY_VAL"; q_answered "File names (the arrs)" "$REPLY_VAL"
    elif q_quick; then
        env_set NAMING "$cur"; q_took "File names (the arrs)" "$cur"
    elif answers_checking; then
        q_unasked "File names (the arrs)" NAMING
    else
        explain "How the arrs name what they import" \
"  trash   TRaSH's scheme (recommended): films as \"Title (Year) - {Edition}
           [quality]...\" — an Extended or Director's Cut named as such, two
           editions in one folder shown by Jellyfin as one film — series in
           \"Title (Year) [tvdbid-...]\" so Jellyfin matches each exactly.
           Set once; after that it is yours to change in each arr.
  keep    as the arrs ship: Radarr and Sonarr keep the download's own name.
Files already in the library keep their names either way."
        if [[ "$cur" == keep ]]; then
            if confirm "Name files the TRaSH way?"; then cur=trash; else cur=keep; fi
        elif confirm_yes "Name files the TRaSH way?"; then cur=trash; else cur=keep; fi
        env_set NAMING "$cur"
    fi
}
arr_summary() { [[ -n "$(arr_instances)" ]] || return 0; printf 'file names	%s
' "$(env_get NAMING)"; }   # its line of configure's summary (recyclarr_summary prints it)

arr_naming() { # arr_naming SVC API-BASE KEY TYPE — TRaSH's naming once, while the arr has its own; then never again
    local s=$1 base=$2 key=$3 t=$4 cur trash shipped out way="the TRaSH way"
    trash=$(arr_naming_set "$t" TRASH); shipped=$(arr_naming_set "$t" SHIPPED)
    [[ -n "$trash" ]] || return 0
    [[ "$t" != lidarr ]] || way="with renaming on (its own formats: TRaSH has none for music)"
    if [[ "$(env_get NAMING)" == keep ]]; then info "$s: names files as it ships (NAMING=keep)"; return 0; fi
    cur=$(api GET "$base/config/naming" "$key") || { wfail "$s: could not read how it names files — $(oneline "$cur")"; return 0; }
    if arr_naming_holds "$cur" "$trash"; then ok "$s: names files $way (yours to change: wire leaves it)"; return 0; fi
    if ! arr_naming_holds "$cur" "$shipped"; then ok "$s: names files your way (changed from how it ships) — untouched"; return 0; fi
    w_would "$s: name new files $way (files already there keep their names)" || return 0
    out=$(api PUT "$base/config/naming" "$key" "$(jq -c --argjson w "$trash" '. + $w' <<<"$cur")") \
        || { wfail "$s: refused the naming — $(oneline "$out")"; return 0; }
    cur=$(api GET "$base/config/naming" "$key") && arr_naming_holds "$cur" "$trash" \
        || { wfail "$s: answered, but did not keep the naming: $(oneline "$cur")"; return 0; }
    ok "$s: names new files $way from now on (files already there keep their names; NAMING=keep leaves an arr as it ships)"
}

# A client the provider lets sign in with its API key (qBittorrent's template
# carries apiKey beside the login): an app whose client of that kind has the
# field takes the key alone, one without it (Lidarr) the login — the arrs
# refuse both at once.
arr_dl_keyed() { # arr_dl_keyed API-BASE KEY IMPLEMENTATION -> rc 0: its client of that kind signs in with an API key; 1: with a login; 2: unreadable
    local sch; sch=$(api GET "$1/downloadclient/schema" "$2") || return 2
    jq -e --arg i "$3" 'any(.[]? | select(.implementation == $i) | .fields[]?; .name == "apiKey")' <<<"$sch" >/dev/null 2>&1 || return 1
}
arr_dl_signin() { # arr_dl_signin ENTRY-JSON KEYED(1|0) -> the template signing in one way: its API key alone, or its login
    if (( $2 )); then jq -c '.fields |= del(.username, .password)' <<<"$1"; else jq -c '.fields |= del(.apiKey)' <<<"$1"; fi
}
arr_dl_key() { # arr_dl_key CLIENT API-BASE KEY LIST NAME ENTRY-JSON PROVIDER — an existing entry whose app signs in with the provider's API key holds the current one
    local who=$1 base=$2 key=$3 list=$4 name=$5 e=$6 p=$7 want impl out rc=0
    want=$(jq -r '.fields.apiKey // empty' <<<"$e"); [[ -n "$want" ]] || return 0   # the provider has no key: its login it is
    role_key_given "$p" "$who" && return 0
    impl=$(jq -r --arg n "$name" '[.[]? | select(.name == $n)][0].implementation // empty' <<<"$list")
    arr_dl_keyed "$base" "$key" "$impl" || rc=$?
    (( rc != 2 )) || { wfail "$who: its download client kinds are unreadable — '$name' keeps how it signs in"; return 0; }
    (( rc == 0 )) || return 0   # its app has no key field (Lidarr): the login stays
    if [[ -z "$(arr_entry_field "$list" "$name" apiKey)" ]]; then
        w_would "$who: '$name' signs in with $p's API key from now on, not its login" || return 0
    else
        w_would "$who: '$name' takes $p's current API key" || return 0
    fi
    # saved with the app's own test: a key it cannot use is refused, the entry as it was
    out=$(arr_repoint "$base" "$key" downloadclient "$list" "$name" "apiKey=$want" "username=" "password=") \
        || { wfail "$who: '$name' did not take $p's API key — $(oneline "$out")"; return 0; }
    role_key_mark "$p" "$who"
    ok "$who: '$name' signs in with $p's API key"
}

arr_download_client_connect() { # PROVIDER INSTANCE — the download client in one arr, with its category; the others' entries mediastack made switched off, never deleted
    local dl=$1 s=$2 key url t catfield cat cur base
    key=$(arr_key "$s"); url=$(arr_url "$s"); t=$(svc_label "$s" mediastack.arrtype)
    [[ -n "$key" ]] || { wfail "$s: no ApiKey in config.xml yet (still initialising?) — its download client not connected; re-run wire in a minute"; return 0; }
    base="$url/api/$(arr_apiver "$s")"
    local e name disp dexists dbody p other out fails_before
    e=$(role_entry "$dl" download-client arr); name=$(jq -r '.name' <<<"$e"); disp=$(jq -r '.implementationName' <<<"$e")
    # the arr's category, as this client names it: a client with stricter
    # rules maps it in its template ("categories"), e.g. Transmission's a-z and -
    cat=$(jq -r --arg c "$(svc_label "$s" mediastack.category)" '.categories[$c] // $c' <<<"$e")
    catfield=$(arr_meta "$t" catfield)
    cur=$(api GET "$base/downloadclient" "$key") \
        || { wfail "$s: could not read its download clients — nothing created [$(oneline "$cur")]"; return 0; }
    dexists=no; [[ -n "$(jq -r --arg n "$name" '.[]? | select(.name == $n) | .id' <<<"$cur")" ]] && dexists=yes
    local keyed=0 krc=0
    if [[ "$dexists" == no && -n "$(jq -r '.fields.apiKey // empty' <<<"$e")" ]]; then
        arr_dl_keyed "$base" "$key" "$(jq -r '.implementation' <<<"$e")" || krc=$?
        (( krc != 2 )) || { wfail "$s: its download client kinds are unreadable — $disp not registered"; return 0; }
        (( krc )) || keyed=1
    fi
    dbody=$(arr_dl_signin "$e" "$keyed" | jq -c --arg cf "$catfield" --arg cat "$cat" '{enable: true, protocol, priority,
        removeCompletedDownloads, removeFailedDownloads, name, implementation, implementationName, configContract,
        fields: ([.fields | to_entries[] | {name: .key, value}] + [{name: $cf, value: $cat}])}')
    if [[ "$dexists" == yes ]]; then
        local dst; dst="$(arr_entry_field "$cur" "$name" host):$(arr_entry_field "$cur" "$name" port)"
        if addr_stale "$s -> $dl" "$dl" "$dst"; then
            local -a login; mapfile -t login < <(role_login_fields "$cur" "$name" "$e")
            addr_repoint "$s -> $dl" "$dst" "$(svc_addr "$dl")" -- \
                arr_repoint "$base" "$key" downloadclient "$cur" "$name" \
                "host=$(svc_host "$dl")" "port=$(svc_cport "$dl")" "${login[@]}"
            # the re-point changed the entry: what follows works from what it is now
            if (( ! WIRE_DRY )); then
                cur=$(api GET "$base/downloadclient" "$key") \
                    || { wfail "$s: could not re-read its download clients [$(oneline "$cur")]"; return 0; }
            fi
        fi
        if [[ "$(jq -r --arg n "$name" '.[]? | select(.name == $n) | .enable' <<<"$cur")" == false ]] \
            && w_would "$s: switch $disp back on — it is the download client"; then
            out=$(arr_entry_enable "$base" "$key" downloadclient "$cur" "$name" true) \
                && ok "$s: $disp switched back on" || wfail "$s: switching $disp back on was rejected — $(oneline "$out")"
        fi
        arr_dl_key "$s" "$base" "$key" "$cur" "$name" "$e" "$dl"
    fi
    fails_before=$WIRE_FAILS
    ensure_resource "$dexists" "$s: register $disp (category $cat)" \
        "$s: download client $disp registered" "$s: download client $disp registration failed — check: logs $s" \
        -- api POST "$base/downloadclient" "$key" "$dbody"
    if [[ "$dexists" == no ]] && (( keyed && ! WIRE_DRY && WIRE_FAILS == fails_before )); then role_key_mark "$dl" "$s"; fi
    # the others go off only once the chosen one is there: never no client at all
    if (( WIRE_FAILS > fails_before )); then
        warn "$s: the other download clients stay on — $disp could not be registered"; return 0
    fi
    for p in $(role_all_providers download-client arr); do
        [[ "$p" == "$dl" ]] && continue
        other=$(role_entry_name "$p" download-client arr)
        [[ "$(jq -r --arg n "$other" '.[]? | select(.name == $n) | .enable' <<<"$cur")" == true ]] || continue
        w_would "$s: switch off '$other' — the download client is $dl" || continue
        out=$(arr_entry_enable "$base" "$key" downloadclient "$cur" "$other" false) \
            && ok "$s: '$other' switched off (kept, not deleted)" || wfail "$s: switching off '$other' was rejected — $(oneline "$out")"
    done
    return 0
}

sc_explain_arr() { echo "One login for Sonarr/Radarr/Lidarr/Prowlarr/Bazarr — and cleanuparr's
account password follows it, as does LazyLibrarian's page (unless the
portal guards it). Cleanuparr's USERNAME cannot be changed via
its API: if you change the username here, sign-in to cleanuparr keeps the
old one."; }   # set-credentials arr (lib/access.sh)
sc_rotate_arr() { # USER PASS — every arr-family app, then each app whose page takes the arr login
        local user="$1" pass="$2" olduser oldpass s
        olduser=$(env_get ARR_USER); oldpass=$(env_get ARR_PASSWORD)
        env_set ARR_USER "$user"; env_set ARR_PASSWORD "$pass"
        for s in $(arr_instances) prowlarr; do
            svc_enabled "$s" || continue
            arr_forms_login "$s" force   # the new password is stored either way (the login it falls back to)
            arr_login "$s"               # and, behind the portal, it goes back to trusting it
        done
        # the other apps whose page takes the same login follow, each running one's
        # own <svc>_arr_login_follow OLD-USER OLD-PASS (the new one is in .env), found by its name
        for s in $(svc_enabled_managed); do
            declare -F "${s//-/_}_arr_login_follow" >/dev/null || continue
            [[ "$(c_state "$(svc_cname "$s")")" == running ]] || { info "$s is not running — it takes the new login at: ./mediastack.sh wire $s"; continue; }
            "${s//-/_}_arr_login_follow" "$olduser" "$oldpass"
        done
        ok "arr login rotated — view: ./mediastack.sh credentials"
}

arr_dl_login_resync() { # arr_dl_login_resync PROVIDER — after its login changed: every arr's and Prowlarr's entry for it takes the new one
    local p="$1" s cons key url base cur name e
    local -a login
    for s in $(arr_instances) prowlarr; do
        svc_enabled "$s" || continue
        cons=arr; [[ "$s" == prowlarr ]] && cons=prowlarr
        name=$(role_entry_name "$p" download-client "$cons")
        key=$(arr_key "$s"); url=$(arr_url "$s"); base="$url/api/$(arr_apiver "$s")"
        cur=$(api GET "$base/downloadclient" "$key") \
            || { wfail "$s: could not read its download clients — its $p login was NOT updated; fix in its UI [$(oneline "$cur")]"; continue; }
        [[ -n "$(jq -r --arg n "$name" '.[]? | select(.name == $n) | .id' <<<"$cur")" ]] || { info "$s: no '$name' entry — nothing to update"; continue; }
        e=$(role_entry "$p" download-client "$cons")
        mapfile -t login < <(role_login_fields "$cur" "$name" "$e")
        (( ${#login[@]} )) || { info "$s: '$name' signs in with an API key — the login change does not apply"; continue; }
        arr_repoint "$base" "$key" downloadclient "$cur" "$name" "${login[@]}" >/dev/null \
            && ok "$s: '$name' entry updated" \
            || wfail "$s: could not update its '$name' entry — fix in its UI (Settings -> Download Clients)"
    done
}

indexer_test_report() { # indexer_test_report APP API-BASE KEY TESTALL-RESULTS — rc 1 when any indexer fails (named, with why) or the results are unreadable
    local app="$1" names bad
    jq -e 'type == "array"' <<<"$4" >/dev/null 2>&1 || { warn "$app: indexers not re-tested — $(oneline "$4")"; return 1; }
    [[ "$(jq 'length' <<<"$4")" != 0 ]] || { info "$app: no indexers yet — nothing to re-test"; return 0; }
    names=$(api GET "$2/indexer" "$3") || names='[]'   # soft read: the names only label the message
    bad=$(jq -r --argjson n "$names" '[.[] | select(.isValid == false) | . as $r
        | ((first($n[]? | select(.id == $r.id) | .name)) // "id \($r.id)")
          + " (" + (first($r.validationFailures[]?.errorMessage) // "failed") + ")"] | join("; ")' <<<"$4" 2>/dev/null)
    [[ -z "$bad" ]] || { warn "$app: indexers still failing after the start: $bad"; return 1; }
    ok "$app: every indexer answers after the start"
}

arr_indexers_retest() { # after Prowlarr's indexers pass: each arr re-tests its own, clearing the backoff a cold start left in it
    local s key base out none=()
    for s in $(arr_instances); do
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || continue
        # a new arr writes its key on its first start, before it answers: the
        # key read straight after `up` started it was not there yet (radarr-4k,
        # sonarr-anime, found live 29 Nov 2026)
        http_ready "$s" "$(arr_url "$s")/ping" '^200$' || continue
        key=$(arr_key "$s"); [[ -n "$key" ]] || { warn "$s: no API key readable — indexers not re-tested"; continue; }
        base="$(arr_url "$s")/api/$(arr_apiver "$s")"
        http_ready "$s" "$base/system/status" '^200$' -H "X-Api-Key: $key" || continue
        out=$(API_TIMEOUT=$PROWLARR_TEST_WAIT api POST "$base/indexer/testall" "$key" '{}') || true   # soft read: a failing indexer answers 400 with the results; the report reads them
        # none yet (a new install): said once for them all below, not a line each
        if [[ "$(jq 'if type == "array" then length else -1 end' <<<"$out" 2>/dev/null)" == 0 ]]; then none+=("$s"); continue; fi
        indexer_test_report "$s" "$base" "$key" "$out" || true   # named in the report; the next arr is still re-tested
    done
    (( ${#none[@]} == 0 )) || info "no indexers yet in $(printf '%s, ' "${none[@]}" | sed 's/, $//') — nothing to re-test (they come from Prowlarr)"
}

# ---- rotate-secrets (lib/rotate.sh) ----
arr_secrets() { # the arrs first, Prowlarr last: its reset pushes its new key into every arr's indexers, so it must reach them with their new keys
    local s
    for s in $(arr_instances); do printf '%s API key\tcompanion\n' "$s"; done
    if svc_enabled prowlarr; then printf 'prowlarr API key\tcompanion\n'; fi
    return 0
}
arr_secret_rotate() { # arr_secret_rotate "<svc> API key" — the app makes its own (ResetApiKey), read back from config.xml
    local name="$1" s=${1% API key} old new base _
    old=$(arr_key "$s"); [[ -n "$old" ]] || { fail "$s: no API key readable in its config.xml"; return 1; }
    base="$(arr_url "$s")/api/$(arr_apiver "$s")"
    http_ready "$s" "$base/system/status" '^200$' -H "X-Api-Key: $old" || return 1   # after the restore point's restart: up before it is asked
    if [[ "$s" == prowlarr ]]; then   # its application entries get the arrs' new keys first: its reset's sync must reach them
        MAINT_LOCKED=1 "$SCRIPT_DIR/mediastack.sh" wire prowlarr >/dev/null 2>&1 \
            || { fail "prowlarr: wire prowlarr failed — the arrs' new keys are not in it, so its key is left as it is (see: ./mediastack.sh wire prowlarr)"; return 1; }
    fi
    rotate_journal_hold "$name" "$old" ""
    if ! api POST "$base/command" "$old" '{"name":"ResetApiKey"}' >/dev/null; then
        fail "$s: refused the reset — its key is unchanged"; rotate_journal_release; return 1
    fi
    for _ in $(seq 1 30); do new=$(arr_key "$s"); [[ -n "$new" && "$new" != "$old" ]] && break; sleep 1; done
    if [[ -z "$new" || "$new" == "$old" ]]; then
        [[ "$(rotate_http_code "$base/system/status" "X-Api-Key: $old")" =~ ^2 ]] || { fail "$s: took the reset, but config.xml shows no new key and the old one is refused"; return 2; }
        fail "$s: took the reset, but kept its key"; rotate_journal_release; return 1
    fi
    rotate_journal_hold "$name" "$old" "$new"
    rotate_proven "$s" "$base/system/status" "X-Api-Key: $new" "X-Api-Key: $old" || return 2
    rotate_journal_release
}
