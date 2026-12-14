#!/usr/bin/env bash
# services/jellyfin/livetv.sh — Jellyfin's Live TV, from the stack's live-tv
# relation (lib/relations.tsv; its wire.tsv wants it; lib/roles.sh): its provider — Dispatcharr, ErsatzTV — ships
# provides/live-tv.jellyfin.json, an HDHomeRun tuner and an XMLTV guide at
# addresses inside the stack (VPN-aware: svc_addr). Written once against the
# role: a new provider is a new template, nothing here. Sourced by the
# entrypoint; relies on lib/roles.sh, lib/wire.sh and jellyfin.sh's jf_api.
#
# Which entries are ours, with nothing kept about Jellyfin: the tuner Jellyfin
# saved with the provider's own DeviceID (Jellyfin records it from the
# tuner's discover.json, whatever address it was reached at); the guide whose
# address ends in the provider's port and path (":9191/output/epg"). A VPN
# toggle changes only their host: re-pointed in place, nothing else touched —
# their other settings are yours. With several providers enabled, the first
# in priority order is wired; another's entries are left as they are.

JF_TOK=""   # wire jellyfin's admin session, for the connect below (MVP 12b stage 4: a connect signs in itself)
jf_livetv() { # TOKEN — the live-tv relation's provider as Jellyfin's tuner and guide (lib/roles.sh: relation_connect)
    JF_TOK=$1
    relation_connect jellyfin live-tv
}

jellyfin_live_tv_connect() { # PROVIDER CONSUMER — the provider as Jellyfin's tuner and guide: added, or re-pointed; read back
    local tok=$JF_TOK p=$1 e cfg
    [[ -n "$tok" ]] || { wfail "jellyfin: live TV from $p not wired — no admin session (wire jellyfin signs in first)"; return 0; }
    if [[ "$(c_state "$(svc_cname "$p")")" != running ]]; then
        wfail "jellyfin: live TV from $p not wired — $p is not running (./mediastack.sh up, then: ./mediastack.sh wire jellyfin)"
        return 0
    fi
    e=$(role_entry "$p" live-tv jellyfin)
    cfg=$(jf_api GET /System/Configuration/livetv "$tok") \
        || { wfail "jellyfin: its live TV settings are unreadable [HTTP $(jf_code)]: $(oneline "$cfg")"; return 0; }
    jf_livetv_tuner "$tok" "$p" "$e" "$cfg" || return 0
    jf_livetv_guide "$tok" "$p" "$e" "$cfg"
}

jf_livetv_path() { # URL -> its path ("" at the root): what follows the address
    local rest=${1#*://}
    if [[ "$rest" == */* ]]; then echo "/${rest#*/}"; fi
    return 0
}

jf_livetv_tuner() { # TOKEN PROVIDER ENTRY CONFIG — rc 1 when the tuner cannot be wired (said why)
    local tok=$1 p=$2 e=$3 cfg=$4 url dev disc cur out durl
    url=$(jq -r '.tuner.Url' <<<"$e")
    # its DeviceID, asked from this host through its published port (the stack's name for it does not resolve here)
    durl="http://127.0.0.1:$(svc_hostport "$p")$(jf_livetv_path "$url")/discover.json"
    # running is not answering: right after `up` moved it, Dispatcharr's nginx
    # answers 502 while the app behind it starts (found live 25 Nov 2026)
    http_ready "$p" "$durl" '^200$' || return 1
    disc=$(scurl -fsS -m 10 "$durl" 2>&1) \
        || { wfail "jellyfin: $p's tuner does not answer (its discover.json): $(oneline "$disc") — inspect: ./mediastack.sh logs $p"; return 1; }
    dev=$(jq -r '.DeviceID // empty' <<<"$disc" 2>/dev/null || true)   # soft read: no DeviceID is said on the next line
    [[ -n "$dev" ]] || { wfail "jellyfin: $p's tuner answered without a DeviceID: $(oneline "$disc")"; return 1; }
    cur=$(jq -c --arg d "$dev" --arg u "$url" '[.TunerHosts[]? | select(.Type == "hdhomerun" and (.DeviceId == $d or .Url == $u))][0] // empty' <<<"$cfg")
    if [[ -z "$cur" ]]; then
        w_would "jellyfin: $p as a live TV tuner ($url)" || return 0
        out=$(jf_api POST /LiveTv/TunerHosts "$tok" "$(jq -c '.tuner' <<<"$e")") \
            || { wfail "jellyfin refused $p as a tuner [HTTP $(jf_code)]: $(oneline "$out")"; return 1; }
    elif [[ "$(jq -r '.Url' <<<"$cur")" != "$url" ]]; then
        w_would "jellyfin: re-point its $p tuner to $url (was $(jq -r '.Url' <<<"$cur"))" || return 0
        out=$(jf_api POST /LiveTv/TunerHosts "$tok" "$(jq -c --arg u "$url" '.Url = $u' <<<"$cur")") \
            || { wfail "jellyfin refused the re-pointed $p tuner [HTTP $(jf_code)]: $(oneline "$out")"; return 1; }
    else
        ok "jellyfin: live TV tuner $p ($url)"; return 0
    fi
    # read back: the tuner at its address, with its device
    out=$(jf_api GET /System/Configuration/livetv "$tok") \
        || { wfail "jellyfin: its live TV settings are unreadable after the change [HTTP $(jf_code)]"; return 1; }
    jq -e --arg u "$url" --arg d "$dev" '[.TunerHosts[]? | select(.Url == $u and .DeviceId == $d)] | length == 1' <<<"$out" >/dev/null \
        || { wfail "jellyfin: its $p tuner did not hold at $url: $(oneline "$(jq -c '.TunerHosts' <<<"$out")")"; return 1; }
    ok "jellyfin: live TV tuner $p ($url)"
}

jf_livetv_guide() { # TOKEN PROVIDER ENTRY CONFIG
    local tok=$1 p=$2 e=$3 cfg=$4 path tail cur out
    path=$(jq -r '.guide.Path' <<<"$e")
    tail=":$(svc_cport "$p")$(jf_livetv_path "$path")"   # its port and path, whatever host the stack reaches it by
    cur=$(jq -c --arg t "$tail" '[.ListingProviders[]? | select(.Type == "xmltv" and ((.Path // "") | endswith($t)))][0] // empty' <<<"$cfg")
    if [[ -z "$cur" ]]; then
        w_would "jellyfin: $p's guide for live TV ($path)" || return 0
        out=$(jf_api POST "/LiveTv/ListingProviders?validateListings=false&validateLogin=false" "$tok" "$(jq -c '.guide' <<<"$e")") \
            || { wfail "jellyfin refused $p's guide [HTTP $(jf_code)]: $(oneline "$out")"; return 0; }
    elif [[ "$(jq -r '.Path' <<<"$cur")" != "$path" ]]; then
        w_would "jellyfin: re-point $p's guide to $path (was $(jq -r '.Path' <<<"$cur"))" || return 0
        out=$(jf_api POST "/LiveTv/ListingProviders?validateListings=false&validateLogin=false" "$tok" "$(jq -c --arg u "$path" '.Path = $u' <<<"$cur")") \
            || { wfail "jellyfin refused the re-pointed $p guide [HTTP $(jf_code)]: $(oneline "$out")"; return 0; }
    else
        ok "jellyfin: live TV guide from $p ($path)"; return 0
    fi
    out=$(jf_api GET /System/Configuration/livetv "$tok") \
        || { wfail "jellyfin: its live TV settings are unreadable after the change [HTTP $(jf_code)]"; return 0; }
    jq -e --arg u "$path" '[.ListingProviders[]? | select(.Type == "xmltv" and .Path == $u)] | length == 1' <<<"$out" >/dev/null \
        || { wfail "jellyfin: $p's guide did not hold at $path: $(oneline "$(jq -c '.ListingProviders' <<<"$out")")"; return 0; }
    ok "jellyfin: live TV guide from $p ($path) — Jellyfin refreshes its guide now"
}

# ---- what it holds for a live TV source, taken out at disable (lib/unwire.sh) ----
jellyfin_links() { # PROVIDER -> its tuner and guide from that source, known by its port and path (as jf_livetv finds them)
    local p="$1" f tok cfg ttail gtail
    f="services/$p/provides/live-tv.jellyfin.json"; [[ -f "$f" ]] || return 0
    tok=$(env_get JELLYFIN_API_KEY); [[ -n "$tok" ]] || { echo "no JELLYFIN_API_KEY in .env yet"; return 1; }
    cfg=$(jf_api GET /System/Configuration/livetv "$tok") || { echo "its live TV settings: HTTP $(jf_code)"; return 1; }
    ttail=":$(svc_cport "$p")$(jf_livetv_path "$(jq -r '.tuner.Url' "$f")")"
    gtail=":$(svc_cport "$p")$(jf_livetv_path "$(jq -r '.guide.Path' "$f")")"
    jq -c --arg t "$ttail" --arg g "$gtail" '
        (.TunerHosts[]? | select((.Url // "") | endswith($t)) | {kind: "tuner", entry: .}),
        (.ListingProviders[]? | select(.Type == "xmltv" and ((.Path // "") | endswith($g))) | {kind: "guide", entry: .})' <<<"$cfg"
}
jellyfin_link_drop() { # KIND ENTRY
    local tok; tok=$(env_get JELLYFIN_API_KEY)
    case "$1" in
        tuner) jf_api DELETE "/LiveTv/TunerHosts?id=$(jq -r '.Id | @uri' <<<"$2")" "$tok" >/dev/null ;;
        guide) jf_api DELETE "/LiveTv/ListingProviders?id=$(jq -r '.Id | @uri' <<<"$2")" "$tok" >/dev/null ;;
    esac
}
jellyfin_link_restore() { # PROVIDER KIND ENTRY — as saved (its channel mappings with it); rc 1 with Jellyfin's answer on stdout
    local tok id e out
    tok=$(env_get JELLYFIN_API_KEY)
    # one of that source made since (a put-back that failed, then a wire that
    # made it new — found by its port and path, as jf_livetv finds it): the
    # saved settings go onto it by its id, never a twin (as Prowlarr's, 11 Dec 2026).
    # Jellyfin replaces the entry whose Id a POST carries.
    id=$(jellyfin_links "$1" | jq -r --arg k "$2" 'select(.kind == $k) | .entry.Id' | sed -n 1p) || id=""
    if [[ -n "$id" ]]; then e=$(jq -c --arg i "$id" '.Id = $i' <<<"$3"); else e=$(jq -c 'del(.Id)' <<<"$3"); fi
    case "$2" in
        tuner) out=$(jf_api POST /LiveTv/TunerHosts "$tok" "$e") || { echo "its tuner [HTTP $(jf_code)]: $(oneline "$out")"; return 1; } ;;
        guide) out=$(jf_api POST "/LiveTv/ListingProviders?validateListings=false&validateLogin=false" "$tok" "$e") \
                   || { echo "its guide [HTTP $(jf_code)]: $(oneline "$out")"; return 1; } ;;
    esac
}
