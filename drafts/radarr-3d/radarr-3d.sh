# drafts/radarr-3d/radarr-3d.sh — Radarr (3D)'s own setup (DRAFT — README.md).
# Untested: written against Radarr v5 API (api/v3) and the stack at 9f37182.
#
# arr_wire does what every arr gets (login, name, recycle bin, root folder);
# this is what only this instance gets, through a hook shipping adds to
# arr_wire's loop: `declare -F "${s//-/_}_arr_setup" && "${s//-/_}_arr_setup" "$s" "$url" "$key"`.
#
# TRaSH has no 3D profile (its guides score 3D -10000), so this instance's
# profile is its own: 1080p only, half side-by-side or half top-and-bottom
# required, every other 3D layout refused. Each piece is created once and
# then left to the household to tune: wire never rewrites a profile someone
# has adjusted (as Seerr's entry, seerr_profile_mark).

R3D_PROFILE="3D (1080p, half SBS/TAB)"   # the compose label mediastack.qualityprofile names it too: Seerr asks for it
R3D_STATE=radarr-3d-setup                # local/state: the pieces made, one word each (formats profile naming)
# The layout tokens Jellyfin reads from a file's name (Emby.Naming Format3DRules:
# hsbs, htab — split on space . - _ ( ) [ ], any case). "Over-under" is htab to it.
R3D_NAMING='{Movie CleanTitle} ({Release Year}) {Custom Formats:3D HSBS,3D HTAB} {Quality Full}'
R3D_QUALITIES='["Bluray-1080p","WEBDL-1080p","WEBRip-1080p","WEB 1080p"]'   # "WEB 1080p": the group Radarr's schema holds WEBDL and WEBRip in
R3D_CUTOFF="Bluray-1080p"

r3d_formats() { # -> the custom formats, one JSON object per line
    local half='\b(H[ ._-]?SBS|Half[ ._-]?SBS)\b' tab='\b(H[ ._-]?(OU|TAB)|Half[ ._-]?(OU|TAB))\b'
    # disc images by their own words only: "BluRay.3D" is how many half-SBS encodes are named
    local other='\b(F[ ._-]?(SBS|OU|TAB)|Full[ ._-]?(SBS|OU|TAB)|MVC|BD3D|BD(25|50)|COMPLETE[ ._-]?BLURAY)\b'
    jq -nc --arg r "$half"  '{name:"3D HSBS", includeCustomFormatWhenRenaming:true,
        specifications:[{name:"Half side-by-side", implementation:"ReleaseTitleSpecification", negate:false, required:true, fields:[{name:"value", value:$r}]}]}'
    jq -nc --arg r "$tab"   '{name:"3D HTAB", includeCustomFormatWhenRenaming:true,
        specifications:[{name:"Half top-and-bottom (over-under)", implementation:"ReleaseTitleSpecification", negate:false, required:true, fields:[{name:"value", value:$r}]}]}'
    jq -nc --arg r "$other" '{name:"3D other layout", includeCustomFormatWhenRenaming:false,
        specifications:[{name:"Full-frame, MVC or a disc image", implementation:"ReleaseTitleSpecification", negate:false, required:true, fields:[{name:"value", value:$r}]}]}'
}

r3d_made() { [[ " $(state_get "$R3D_STATE") " == *" $1 "* ]]; }   # r3d_made PIECE — made once already
r3d_mark() { r3d_made "$1" || state_set "$R3D_STATE" "$(xargs <<<"$(state_get "$R3D_STATE") $1")"; }

radarr_3d_arr_setup() { # radarr_3d_arr_setup SVC URL KEY — arr_wire's hook, after its root folder
    local s=$1 base="$2/api/v3" key=$3
    r3d_formats_ensure "$s" "$base" "$key" || return 0   # the profile scores the formats: none without them
    r3d_profile_ensure "$s" "$base" "$key"
    r3d_naming_ensure "$s" "$base" "$key"
}

r3d_formats_ensure() { # SVC API KEY — the three formats, each made when absent (by name)
    local s=$1 base=$2 key=$3 cur f n out
    cur=$(api GET "$base/customformat" "$key") || { wfail "$s: could not read its custom formats [$(oneline "$cur")]"; return 1; }
    while IFS= read -r f; do
        n=$(jq -r .name <<<"$f")
        if jq -e --arg n "$n" 'any(.[]; .name == $n)' >/dev/null <<<"$cur"; then ok "$s: custom format '$n' in place"; continue; fi
        if r3d_made formats; then warn "$s: custom format '$n' is gone — someone removed it; wire leaves it so (its profile scores it)"; continue; fi
        w_would "$s: custom format '$n'" || continue
        out=$(api POST "$base/customformat" "$key" "$f") || { wfail "$s: custom format '$n' refused — API said: $(head -c180 <<<"$out")"; return 1; }
        ok "$s: custom format '$n' made"
    done < <(r3d_formats)
    (( WIRE_DRY )) || r3d_mark formats
}

r3d_profile_ensure() { # SVC API KEY — the 3D profile: made from Radarr's own schema when absent, never rewritten
    local s=$1 base=$2 key=$3 cur schema cfs body out
    cur=$(api GET "$base/qualityprofile" "$key") || { wfail "$s: could not read its quality profiles [$(oneline "$cur")]"; return 0; }
    if jq -e --arg n "$R3D_PROFILE" 'any(.[]; .name == $n)' >/dev/null <<<"$cur"; then ok "$s: profile '$R3D_PROFILE' in place"; return 0; fi
    r3d_made profile && { warn "$s: profile '$R3D_PROFILE' is gone — Seerr's requests for 3D have none to ask for; wire leaves it so"; return 0; }
    w_would "$s: quality profile '$R3D_PROFILE' (1080p; half SBS or TAB required)" || return 0
    schema=$(api GET "$base/qualityprofile/schema" "$key") || { wfail "$s: could not read its profile schema [$(oneline "$schema")]"; return 0; }
    cfs=$(api GET "$base/customformat" "$key") || { wfail "$s: could not read its custom formats [$(oneline "$cfs")]"; return 0; }
    body=$(r3d_profile_body "$schema" "$cfs") || { wfail "$s: the profile could not be built from its schema (no '$R3D_CUTOFF' quality?)"; return 0; }
    out=$(api POST "$base/qualityprofile" "$key" "$body") || { wfail "$s: profile '$R3D_PROFILE' refused — API said: $(head -c180 <<<"$out")"; return 0; }
    ok "$s: profile '$R3D_PROFILE' made"; r3d_mark profile
}
r3d_profile_body() { # SCHEMA-JSON CUSTOMFORMATS-JSON -> the profile to POST (rc 1: no cutoff quality in the schema)
    local scores
    scores=$(jq -c '[.[] | {key: (.id|tostring), value: .name}] | from_entries' <<<"$2")
    jq -ce --arg name "$R3D_PROFILE" --arg cutoff "$R3D_CUTOFF" --argjson want "$R3D_QUALITIES" --argjson ids "$scores" '
        def on: (.quality.name // .name) as $n | ($want | index($n)) != null;
        .name = $name | .upgradeAllowed = true
        | .items |= map(if on then .allowed = true | (.items |= map(.allowed = true)) else . end)
        | .cutoff = ([.items[] | select((.quality.name // .name) == $cutoff) | (.quality.id // .id)][0] // error("no cutoff"))
        | .formatItems |= map(.score = (
              if   $ids[(.format|tostring)] == "3D HSBS" or $ids[(.format|tostring)] == "3D HTAB" then 100
              elif $ids[(.format|tostring)] == "3D other layout" then -10000 else 0 end))
        | .minFormatScore = 100 | .cutoffFormatScore = 100 | .minUpgradeFormatScore = 1' <<<"$1"
}

r3d_naming_ensure() { # SVC API KEY — renaming on, the layout carried into the file's name; set once, then said when someone took it out
    local s=$1 base=$2 key=$3 cur body out
    cur=$(api GET "$base/config/naming" "$key") || { wfail "$s: could not read its naming [$(oneline "$cur")]"; return 0; }
    if jq -e '.renameMovies and (.standardMovieFormat | contains("{Custom Formats:3D HSBS,3D HTAB}"))' >/dev/null <<<"$cur"; then
        ok "$s: files are named with their 3D layout (Jellyfin reads it)"; return 0
    fi
    if r3d_made naming; then
        warn "$s: its file names no longer carry the 3D layout — Jellyfin then plays its films flat. The token: {Custom Formats:3D HSBS,3D HTAB}"
        return 0
    fi
    w_would "$s: name its files with their 3D layout: $R3D_NAMING" || return 0
    body=$(jq -c --arg f "$R3D_NAMING" '.renameMovies = true | .standardMovieFormat = $f' <<<"$cur")
    out=$(api PUT "$base/config/naming/$(jq -r .id <<<"$cur")" "$key" "$body") \
        || { wfail "$s: its naming refused — API said: $(head -c180 <<<"$out")"; return 0; }
    ok "$s: files named with their 3D layout"; r3d_mark naming
}
