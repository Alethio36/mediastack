#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # NS, NS_VAL, NS_KEEP… are lib/newservice.sh's: declared there, filled here
# lib/composeimport.sh — `new-service <name> --from <file>`: the compose
# example from an app's docs, translated onto the stack's contract. The script
# never reads compose YAML itself: `docker compose config --no-interpolate`
# turns any valid file (short or long syntax, anchors, extends, list or map
# environment) into one JSON form with every ${VAR} kept as written. Each
# field lands in one of four buckets (docs/design-new-service.md section 5):
# translated into NS (lib/newservice.sh), kept as is, replaced (said), or
# refused (nothing written). A field outside the four is shown and asked.
# Sourced by the entrypoint.

NS_FIELDS_TRANSLATED=" image ports environment volumes user depends_on env_file "
NS_FIELDS_KEPT=" devices command entrypoint shm_size ulimits tmpfs working_dir cap_add sysctls stop_grace_period group_add healthcheck "
NS_FIELDS_REPLACED=" container_name restart networks logging labels hostname dns dns_search expose profiles security_opt cap_drop "
NS_STACK_ENV=" TZ PUID PGID UMASK UMASK_SET "   # the stack's own values
declare -A NS_VARMAP=()      # a variable of the example -> its setting (or the stack's own)
declare -A NS_LITSECRET=()   # a secret-looking literal -> the setting it became: one value, one setting
declare -A NS_RENAME=()      # a member's name in the example -> its name in the stack
NS_VOLS=()                   # other mounts of the primary, as compose reads them
NS_IENV=(); NS_IFIELDS=(); NS_PRIMARY=""; NS_IMPORT_NAME=""
NS_TMPFS=()                  # its in-memory folders

ns_import() { # ns_import NAME FILE — fills NS, NS_ENV, NS_KEEP, NS_MEMBERS, NS_SAID from the example
    local name=$1 file=$2 src err j primary s
    [[ -f "$file" ]] || die "new-service: --from $file — no such file"
    src=$(realpath "$file"); err=$(mktemp)
    j=$(sudo docker compose -f "$src" --project-directory "$(dirname "$src")" config --no-interpolate --format json 2>"$err") \
        || { sed 's/^/  /' "$err" >&2; rm -f "$err"; die "new-service: docker compose could not read $file (its message above) — an env_file it names must sit beside it"; }
    rm -f "$err"
    # one form whatever Compose's version: environment a map (KEY alone: null), depends_on a map (a newer
    # Compose keeps both as the lists the file wrote — the test box's did, 9 Dec 2026)
    j=$(jq '.services[] |= ((if (.environment | type) == "array" then .environment |= (map(capture("^(?<k>[^=]+)(?<e>=?)(?<v>.*)$"; "s") | {(.k): (if .e == "" then null else .v end)}) | add // {}) else . end)
        | (if (.depends_on | type) == "array" then .depends_on |= (map({(.): {condition: "service_started"}}) | add // {}) else . end))' <<<"$j")
    j=$(ns_import_env_files "$j")
    NS_VARMAP=([TZ]=TZ [PUID]="$(uvar "$name")_UID" [PGID]=MEDIA_GROUP_GID); NS_LITSECRET=(); NS_RENAME=(); NS_VOLS=(); NS_TMPFS=()
    ns_import_refuse "$j"
    NS_IMPORT_NAME=$name
    ns_import_primary "$name" "$j"; primary=$NS_PRIMARY
    for s in $(jq -r '.services | keys[]' <<<"$j"); do
        [[ "$s" == "$primary" ]] && continue
        if [[ "$s" == "$name"-* ]]; then NS_RENAME[$s]=$s; else NS_RENAME[$s]="$name-$s"; fi
        svc_exists "${NS_RENAME[$s]}" && die "new-service: its member '$s' would be '${NS_RENAME[$s]}', a service that already exists"
        NS_SAID+=("'$s' became ${NS_RENAME[$s]}, a member of $name's shard (backed up, updated and stopped with it); an address naming it was rewritten — check any the example builds another way.")
    done
    j=$(ns_import_rename "$j")
    j=$(ns_import_image_vars "$j")
    ns_import_vars "$name" "$j"
    ns_import_secrets "$(uvar "$name")" "$j"
    j=$(ns_import_rewrite "$j")
    ns_import_primary_fields "$name" "$primary" "$j"
    for s in $(jq -r '.services | keys[]' <<<"$j"); do
        [[ "$s" == "$primary" ]] || ns_import_member "$name" "$s" "$j"
    done
    ok "translated $(jq '.services | length' <<<"$j") container(s) from $file — what changed is in its README"
}

ns_import_env_files() { # JSON -> JSON: each env_file read into its service's environment, what environment sets winning
    # an older Compose merges them (interpolated: a ${VAR} in one is lost); a newer one leaves env_file a field
    # and its keys nowhere (GitHub's runner, 10 Dec 2026) — read here, as written, the same either way
    local j=$1 s f req l k v e
    for s in $(jq -r '.services | to_entries[] | select(.value.env_file != null) | .key' <<<"$j"); do
        e='{}'
        while IFS=$'\x1f' read -r f req; do
            [[ -n "$f" ]] || continue
            if [[ ! -f "$f" ]]; then
                [[ "$req" == false ]] && continue
                die "new-service: '$s' reads the env_file $f, which is not there — put it beside the example"
            fi
            while IFS= read -r l || [[ -n "$l" ]]; do
                l=${l%$'\r'}; l="${l#"${l%%[![:space:]]*}"}"; l=${l#export }
                [[ -z "$l" || "$l" == \#* || "$l" != *=* ]] && continue
                k=${l%%=*}; v=${l#*=}
                k="${k%"${k##*[![:space:]]}"}"
                [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]] && v=${BASH_REMATCH[1]}
                e=$(jq --arg k "$k" --arg v "$v" '. + {($k): $v}' <<<"$e")
            done < "$f"
        done < <(jq -r --arg s "$s" '.services[$s].env_file | if type == "array" then .[] else . end
            | if type == "object" then [.path, (.required // true | tostring)] else [., "true"] end | join("\u001f")' <<<"$j")
        j=$(jq --arg s "$s" --argjson e "$e" '.services[$s].environment = ($e + (.services[$s].environment // {})) | del(.services[$s].env_file)' <<<"$j")
    done
    printf '%s' "$j"
}

ns_import_refuse() { # stop on what the stack cannot carry, every reason at once
    local why
    why=$(jq -r '.services | to_entries[] | .key as $s | .value |
        (if .network_mode == "host" then "\($s): network_mode: host — host networking bypasses the stack'"'"'s networks, the VPN and the gate; publish its ports instead" else empty end),
        (if (.network_mode // "" | test("^(service|container):")) then "\($s): network_mode: \(.network_mode) — it shares another container'"'"'s network; the stack does that for the VPN with labels" else empty end),
        (if .privileged == true then "\($s): privileged — it gets the whole host; name the devices (devices:) or capabilities (cap_add:) it needs instead" else empty end),
        (if has("build") then "\($s): build: — there is no image to pull; build and push it, or use the image the app publishes" else empty end),
        (if (.image // "") == "" and (has("build") | not) then "\($s): no image" else empty end),
        (if .pid == "host" then "\($s): pid: host — it sees and signals every process on the host" else empty end),
        (if .ipc == "host" then "\($s): ipc: host — it shares the host'"'"'s shared memory" else empty end),
        (if .userns_mode == "host" then "\($s): userns_mode: host" else empty end),
        (if has("volumes_from") then "\($s): volumes_from — give it the folders itself" else empty end)' <<<"$1")
    [[ -z "$why" ]] || die "new-service: the example cannot be carried by the stack — nothing written:
$(sed 's/^/  /' <<<"$why")"
}

ns_import_primary() { # ns_import_primary NAME JSON -> NS_PRIMARY: the service that gets the address — named NAME, else the one with a TCP port, else asked
    local name=$1 j=$2 all cands
    all=$(jq -r '.services | keys[]' <<<"$j")
    if [[ $(wc -l <<<"$all") == 1 ]]; then NS_PRIMARY=$all; return; fi
    if grep -x "$name" <<<"$all" >/dev/null; then NS_PRIMARY=$name; return; fi
    cands=$(jq -r '.services | to_entries[] | select([.value.ports // [] | .[] | select(.protocol == "tcp")] | length > 0) | .key' <<<"$j")
    if [[ -n "$cands" && $(wc -l <<<"$cands") == 1 ]]; then NS_PRIMARY=$cands; return; fi
    ns_ask primary "ns_one_of $(paste -sd' ' <<<"$all")" "Which container is the app itself — the one you open ($(paste -sd/ <<<"$all"))" "$(head -1 <<<"${cands:-$all}")" "one of: $(paste -sd' ' <<<"$all")"
    NS_PRIMARY=$REPLY_VAL
}
ns_one_of() { local v=${*: -1} o; for o in "${@:1:$#-1}"; do [[ "$o" == "$v" ]] && return 0; done; return 1; }

ns_import_rename() { # the members' new names: their keys, depends_on, and any address naming them (a host-looking setting's whole value; //old: and @old: inside one)
    local m='{}' k
    for k in "${!NS_RENAME[@]}"; do m=$(jq --arg a "$k" --arg b "${NS_RENAME[$k]}" '. + {($a): $b}' <<<"$m"); done
    jq --argjson m "$m" '
        def host($s): reduce ($m | to_entries[]) as $e ($s;
            gsub("(?<p>//|@)" + $e.key + "(?=[:/]|$)"; .p + $e.value));
        .services |= with_entries(.key = ($m[.key] // .key)
            | .value.depends_on |= (if . == null then null else with_entries(.key = ($m[.key] // .key)) end)
            | .value.environment |= (if . == null then null else with_entries(
                  if (.value | type) == "string" then
                      (if (.key | test("HOST|SERVER|ADDR|URL|URI|DSN|CONN|ENDPOINT"; "i")) and ($m[.value] != null) then .value = $m[.value] else . end)
                      | .value = host(.value)
                  else . end) end))
        | del(.services[] | select(.depends_on == null) | .depends_on)' <<<"$1"
}

ns_import_image_vars() { # an image naming a variable (a tag): its default taken; one with none is asked
    local j=$1 s img
    j=$(jq '.services[].image |= gsub("\\$\\{[A-Za-z_][A-Za-z0-9_]*:?-(?<d>[^}]*)\\}"; .d)' <<<"$j")
    for s in $(jq -r '.services | keys[]' <<<"$j"); do
        img=$(jq -r --arg s "$s" '.services[$s].image' <<<"$j")
        [[ "$img" == *'$'* ]] || continue
        ns_ask "IMAGE.$s" ns_image "The image of '$s' names a variable ($img) — the image to use" "" "an image name"
        j=$(jq --arg s "$s" --arg i "$REPLY_VAL" '.services[$s].image = $i' <<<"$j")
    done
    printf '%s' "$j"
}

ns_import_vars() { # every variable the example reads (outside the stack's own keys and replaced fields) -> a setting of the service
    local name=$1 j=$2 stem vars v key def req
    stem=$(uvar "$name")
    # an environment entry with no value (KEY alone) or an empty one: read from a variable of its name
    vars=$(jq -r --arg stack "$NS_STACK_ENV" '
        def drop: del(.services[] | (.container_name, .restart, .networks, .logging, .labels, .hostname, .dns, .dns_search, .expose, .profiles, .user))
            | .services[].environment |= (if . == null then null else with_entries(select(.key as $k | $stack | contains(" " + $k + " ") | not)) end);
        drop | [ (.services[] | .environment // {} | to_entries[] | select(.value == null or .value == "") | .key),
                 (.services[] | .. | strings | scan("(?<!\\$)\\$\\{?([A-Za-z_][A-Za-z0-9_]*)") | .[0]) ]
             | unique | .[]' <<<"$j")
    for v in $vars; do
        [[ -n "${NS_VARMAP[$v]+x}" ]] && continue
        key=$(ns_key "$stem" "$v"); NS_VARMAP[$v]=$key
        def=$(jq -r --arg v "$v" '[.. | strings | capture("\\$\\{" + $v + ":?-(?<d>[^}]*)\\}") | .d] | first // "-"' <<<"$j")
        req=$(jq -r --arg v "$v" '[.. | strings | select(test("\\$\\{" + $v + ":?\\?"))] | length' <<<"$j")
        if ns_secretish "$v"; then
            ns_setting_secret "$key" "$v for the app" "SETTING.$v"
        else
            local chk=ns_any; (( req > 0 )) && [[ "$def" == - ]] && chk=ns_nonempty
            ns_ask "SETTING.$v" "$chk" "$v for the app ($( (( req > 0 )) && echo required || echo "Enter = ${def/#-/empty}"))" "$( [[ "$def" == - ]] || echo "$def")" "a value"
            ns_setting "$key" text "$v for the app" "$REPLY_VAL" "$def"
        fi
        unset "NSA[SETTING.$v]"
    done
}

ns_import_rewrite() { # every reference to a variable -> its setting; an entry with no value -> its setting's reference
    local m='{}' k
    for k in "${!NS_VARMAP[@]}"; do m=$(jq --arg a "$k" --arg b "${NS_VARMAP[$k]}" '. + {($a): $b}' <<<"$m"); done
    jq --argjson m "$m" '
        .services[].environment |= (if . == null then null else with_entries(if .value == null or .value == "" then .value = "${" + .key + "}" else . end) end)
        | walk(if type == "string" then gsub("(?<!\\$)\\$(?<b>\\{?)(?<v>[A-Za-z_][A-Za-z0-9_]*)"; "$" + .b + ($m[.v] // .v)) else . end)' <<<"$1"
}

ns_import_secrets() { # ns_import_secrets STEM JSON -> NS_LITSECRET: each secret-looking literal of the example (every container's), one setting per value — a value the app and its database share stays shared
    local stem=$1 j=$2 k v key
    while IFS=$'\x1f' read -r k v; do
        [[ -n "$k" && -n "$v" && "$v" != *'$'* ]] && ns_secretish "$k" || continue
        [[ -z "${NS_LITSECRET[$v]:-}" ]] || continue
        key=$(ns_key "$stem" "$k"); NS_LITSECRET[$v]=$key
        ns_setting_secret "$key" "$k for the app" "SETTING.$k"
        unset "NSA[SETTING.$k]"
        NS_SAID+=("$k: the example's value was not kept — a secret of its own in .env ($key; ./mediastack.sh credentials).")
    done < <(jq -r '.services[] | .environment // {} | to_entries[] | [.key, (.value | tostring)] | join("\u001f")' <<<"$j")
    return 0
}

ns_import_env() { # ns_import_env STEM SVC JSON -> NS_IENV: its environment, KEY<TAB>VALUE — the stack's own keys out, secret-looking literals moved to .env (inside an address too: user:SECRET@host)
    local stem=$1 s=$2 j=$3 k v key sv
    NS_IENV=()
    while IFS=$'\x1f' read -r k v; do
        [[ -n "$k" ]] || continue
        [[ "$NS_STACK_ENV" == *" $k "* ]] && continue
        if [[ "$v" != *'$'* ]] && ns_secretish "$k" && [[ -n "${NS_LITSECRET[$v]:-}" ]]; then
            v="\${${NS_LITSECRET[$v]}}"
            NS_IENV+=("$k"$'\t'"$v"); continue
        fi
        for sv in "${!NS_LITSECRET[@]}"; do
            [[ "$v" == *":$sv@"* ]] || continue
            key=":\${${NS_LITSECRET[$sv]}}@"; v=${v//":$sv@"/"$key"}
            NS_SAID+=("$k: the password inside its address is now ${NS_LITSECRET[$sv]} too.")
        done
        if [[ "$v" =~ ^https?:// ]]; then
            NS_SAID+=("$k = $v was kept as written — should it be the stack's own address for it?")
        fi
        NS_IENV+=("$k"$'\t'"$v")
    done < <(jq -r --arg s "$s" '.services[$s].environment // {} | to_entries[] | [.key, (.value | tostring)] | join("\u001f")' <<<"$j")
}

ns_import_fields() { # ns_import_fields SVC JSON -> NS_IFIELDS: the fields kept as they are, FIELD<TAB>JSON; one outside the four buckets asked
    local s=$1 j=$2 f
    NS_IFIELDS=()
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        if [[ "$NS_FIELDS_KEPT" == *" $f "* ]]; then
            NS_IFIELDS+=("$f"$'\t'"$(jq -c --arg s "$s" --arg f "$f" '.services[$s][$f]' <<<"$j")")
        elif [[ "$NS_FIELDS_REPLACED" == *" $f "* ]]; then
            [[ "$f" == networks ]] || NS_SAID+=("$s: its $f was replaced by the stack's own.")
        elif [[ "$NS_FIELDS_TRANSLATED" != *" $f "* ]]; then
            if ns_yes "KEEP.$s.$f" "'$s' sets $f: $(jq -c --arg s "$s" --arg f "$f" '.services[$s][$f]' <<<"$j" | cut -c1-80) — keep it as it is?" y; then
                NS_IFIELDS+=("$f"$'\t'"$(jq -c --arg s "$s" --arg f "$f" '.services[$s][$f]' <<<"$j")")
            else NS_SAID+=("$s: its $f was left out (asked)."); fi
        fi
    done < <(jq -r --arg s "$s" '.services[$s] | to_entries[] | select(.value != null) | .key' <<<"$j")
}

ns_import_primary_fields() { # the app itself: image, ports, environment, identity, folders, fields
    local name=$1 s=$2 j=$3 stem p web tcp e
    stem=$(uvar "$name")
    NS[image]=$(jq -r --arg s "$s" '.services[$s].image' <<<"$j")
    # ports: its web page's (TCP) and the rest, as the extra-ports label writes them
    tcp=$(jq -r --arg s "$s" '[.services[$s].ports // [] | .[] | select(.protocol == "tcp") | .target] | unique | .[]' <<<"$j")
    if [[ $(grep -c . <<<"$tcp") == 1 ]]; then web=$tcp
    elif [[ -n "$tcp" ]]; then
        ns_ask web_port "ns_one_of $(paste -sd' ' <<<"$tcp")" "It publishes TCP ports $(paste -sd' ' <<<"$tcp") — which is its web page" "$(head -1 <<<"$tcp")" "one of: $(paste -sd' ' <<<"$tcp")"; web=$REPLY_VAL
    fi
    if [[ -n "${web:-}" ]]; then
        NS[port]=$web
        p=$(jq -r --arg s "$s" --arg w "$web" '[.services[$s].ports[] | select(.protocol == "tcp" and (.target | tostring) == $w) | .published // ""] | first' <<<"$j")
        [[ -z "$p" || "$p" == "$web" ]] || { NS_VAL[${stem}_PORT]=$p; NS_SAID+=("its web page on host port $p, as the example had it (${stem}_PORT in .env)."); }
    fi
    NS[extra]=$(jq -r --arg s "$s" --arg w "${web:-0}" '[.services[$s].ports // [] | .[]
        | select((.protocol == "tcp" and (.target | tostring) == $w) | not)
        | (if (.published // "") != "" and (.published | tostring) != (.target | tostring) then "\(.published):" else "" end) + "\(.target)/\(.protocol)"] | unique | join(" ")' <<<"$j")
    # identity: PUID says it switches user itself; user: that it runs as whoever starts it
    if jq -e --arg s "$s" '.services[$s].environment // {} | has("PUID")' <<<"$j" >/dev/null; then NS[identity]=puid
    elif jq -e --arg s "$s" '.services[$s] | has("user")' <<<"$j" >/dev/null; then NS[identity]=user; fi
    jq -e --arg s "$s" '.services[$s] | has("user")' <<<"$j" >/dev/null && NS_SAID+=("its user: $(jq -r --arg s "$s" '.services[$s].user' <<<"$j") became its own user in the media group.")
    ns_import_env "$stem" "$s" "$j"
    for e in "${NS_IENV[@]}"; do ns_env_put "${e%%$'\t'*}" "${e#*$'\t'}"; done
    ns_import_volumes "$name" "$s" "$j"
    ns_import_fields "$s" "$j"; NS_KEEP=("${NS_IFIELDS[@]}")
}

ns_import_volumes() { # each mount of the app onto the folder vocabulary — by where it points, asked
    local name=$1 s=$2 j=$3 t src ty ro ros guess what rest base k
    NS[config]=false; NS[cache]=""; NS[transcode]=""; NS[kinds]=""; NS[media]=""; NS[data]=""; NS[downloads]=""; NS[folders]=""; NS[socket]=false
    while IFS=$'\x1f' read -r ty src t ro; do
        [[ -n "$t" ]] || continue
        if [[ "$ty" == tmpfs ]]; then NS_TMPFS+=("$t"); continue; fi
        if [[ "$src" == /var/run/docker.sock || "$t" == /var/run/docker.sock ]]; then NS[socket]=true; continue; fi
        if [[ "$src" == /etc/localtime || "$src" == /etc/timezone ]]; then NS_SAID+=("$src was not mounted: the stack sets TZ."); continue; fi
        guess=$(ns_volume_guess "$t")
        ns_ask "VOLUME.$t" ns_volume_answer "'$( [[ "$ty" == volume ]] && echo "volume $src" || echo "$src")' at $t — what is it (config, cache, transcode, kind <kind>, media, data, downloads <folder>, folder <host path>, sub = a folder of its config, skip)" "$guess" "one of the words, a kind or folder after kind/downloads/folder"
        read -r what rest <<<"$REPLY_VAL"
        ros=""; [[ "$ro" != true ]] || ros=:ro
        case "$what" in
            config)    NS[config]=true; NS[config_target]=$t ;;
            cache)     NS[cache]=$t ;;
            transcode) NS[transcode]=$t ;;
            kind)      NS[kinds]+="${NS[kinds]:+ }$rest:$t$ros" ;;
            media)     NS[media]=$t ;;
            data)      NS[data]=$t ;;
            downloads) NS[downloads]=$rest; NS[downloads_target]=$t ;;
            folder)    NS[folders]+="${NS[folders]:+ }$rest:$t:$( [[ "$ro" == true ]] && echo ro || echo rw)" ;;
            sub)       base=$( [[ "$ty" == volume ]] && echo "$src" || basename "$t"); NS[config]=true
                       NS_VOLS+=("\${CONFIG_ROOT}/$name/$base:$t$ros")
                       NS_SAID+=("$src at $t: in its config folder, $base/ (backed up with it).") ;;
            skip)      NS_SAID+=("$src at $t was left out (asked).") ;;
        esac
    done < <(jq -r --arg s "$s" '.services[$s].volumes // [] | .[] | [.type, (.source // ""), .target, (.read_only // false | tostring)] | join("\u001f")' <<<"$j")
    for k in ${NS[kinds]}; do NS_SAID+=("its media of kind ${k%%:*} at ${k#*:}."); done
}
ns_volume_guess() { # ns_volume_guess TARGET -> the likely answer for a mount at TARGET
    local t=$1 b k
    b=$(basename "$t")
    case "$t" in
        /config|*/config) echo config; return ;;
        /cache|*/cache) echo cache; return ;;
        /transcode*|*/transcodes) echo transcode; return ;;
        /data) echo data; return ;;
        /media) echo media; return ;;
        /downloads|*/downloads) echo "downloads $NS_IMPORT_NAME"; return ;;
    esac
    for k in $(kinds); do
        [[ "$b" == "$k" || "$b" == "$(kind_field "$k" 2 | tr 'A-Z_' 'a-z-')" ]] && { echo "kind $k"; return; }
    done
    echo sub
}
ns_volume_answer() {
    local w r; read -r w r <<<"$1"
    case "$w" in
        config|cache|transcode|media|data|sub|skip) [[ -z "$r" ]] ;;
        kind) [[ -n "$r" && -n "$(kind_field "$r" 1)" ]] ;;
        downloads) ns_category "$r" && [[ -n "$r" ]] ;;
        folder) [[ "$r" == /* ]] && ! ns_host_folder_problem "$r" >/dev/null ;;
        *) return 1 ;;
    esac
}

ns_import_member() { # ns_import_member NAME SVC JSON -> NS_MEMBERS+: one more container as JSON — its image, environment, mounts (in the app's config folder), kept fields
    local name=$1 s=$2 j=$3 stem env vols="[]" keep="[]" t ty src n f v short
    stem=$(uvar "$name"); short=${s#"$name"-}
    ns_import_env "$stem" "$s" "$j"
    env=$( (( ${#NS_IENV[@]} )) && printf '%s\n' "${NS_IENV[@]}" | jq -R 'split("\t") | {k: .[0], v: .[1]}' | jq -s . || echo '[]')
    n=$(jq -r --arg s "$s" '[.services[$s].volumes // [] | .[] | select(.type != "tmpfs")] | length' <<<"$j")
    while IFS=$'\x1f' read -r ty src t; do
        [[ -n "$t" ]] || continue
        if [[ "$ty" == tmpfs ]]; then keep=$(jq --arg t "$t" '. + [{k: "tmpfs", v: ([$t] | tojson)}]' <<<"$keep"); continue; fi
        NS[config]=true
        if (( n == 1 )); then v="\${CONFIG_ROOT}/$name/$short:$t"; else v="\${CONFIG_ROOT}/$name/$short-$(basename "$t"):$t"; fi
        vols=$(jq --arg v "$v" '. + [$v]' <<<"$vols")
        NS_SAID+=("${NS_RENAME[$s]:-$s}: $( [[ "$ty" == volume ]] && echo "volume $src" || echo "$src") at $t is now in $name's config folder (${v%%:*}).")
    done < <(jq -r --arg s "$s" '.services[$s].volumes // [] | .[] | [.type, (.source // ""), .target] | join("\u001f")' <<<"$j")
    [[ -z "$(jq -r --arg s "$s" '.services[$s].ports // [] | .[] | .target' <<<"$j")" ]] || NS_SAID+=("$s: its ports were not published — only $name reaches it.")
    ns_import_fields "$s" "$j"
    for f in "${NS_IFIELDS[@]}"; do keep=$(jq --arg k "${f%%$'\t'*}" --arg v "${f#*$'\t'}" '. + [{k: $k, v: $v}]' <<<"$keep"); done
    f=$(jq -c --arg s "$s" '.services[$s].depends_on // {} | keys' <<<"$j")
    [[ "$f" == "[]" ]] || keep=$(jq --arg v "$f" '. + [{k: "depends_on", v: $v}]' <<<"$keep")
    NS_MEMBERS+=("$(jq -n --arg n "$s" --arg i "$(jq -r --arg s "$s" '.services[$s].image' <<<"$j")" \
        --argjson p "$(jq --arg s "$s" '.services[$s].environment // {} | has("PUID")' <<<"$j")" \
        --argjson e "$env" --argjson v "$vols" --argjson k "$keep" \
        '{name: $n, image: $i, puid: $p, env: $e, volumes: $v, keep: $k}')")
}
