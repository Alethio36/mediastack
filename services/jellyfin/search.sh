#!/usr/bin/env bash
# services/jellyfin/search.sh — Jellyfin's search through Meilisearch: its
# Meilisearch plugin (Shadowghost/jellyfin-plugin-meilisearch, the reference
# plugin for Jellyfin 12's external search providers — jellyfin/jellyfin#16121,
# by the same author), installed from its stable feed, pointed at the stack's
# Meilisearch with a key of its own, and its first index started. Jellyfin
# asks the plugin and its own SQL search side by side and takes the plugin's
# answer when it has one: with the plugin or Meilisearch down, search falls
# back to Jellyfin's own — slower and typo-strict, never nothing.
#
# Why not JellySearch, as before (Dec 2026): it read Jellyfin's database from
# outside, read-only, and SQLite cannot open a WAL database read-only while
# its -wal and -shm files are gone — they are, whenever Jellyfin's last
# connection closes (the test box: gone 40 s with Jellyfin running; an index
# run failed then, and after every start). Its author archived it, pointing
# to this plugin. docs/watchlist.md has the verdict.
#
# Sourced by the entrypoint; relies on jellyfin.sh (jf_api) and
# services/meilisearch/meilisearch.sh (meili_search_key) at call time.

JF_MEILI_GUID=a4b5c6d7-e8f9-4a5b-8c7d-9e0f1a2b3c4d   # "Meilisearch" (Shadowghost/jellyfin-plugin-meilisearch)
JF_MEILI_REPO_NAME="Meilisearch (search plugin)"
JF_MEILI_REPO_URL=https://raw.githubusercontent.com/Shadowghost/jellyfin-plugin-meilisearch/metadata/stable/manifest.json   # its stable feed alone, never unstable
JF_MEILI_URL=http://meilisearch:7700                 # Meilisearch as Jellyfin reaches it (the search link: lib/networks.tsv)

jf_search_on() { svc_enabled meilisearch; }   # the plugin is wanted while Meilisearch runs beside Jellyfin

jf_meili_repo() { # jf_meili_repo TOKEN — its stable feed among Jellyfin's repositories (Jellyfin's own kept); rc 1 when it cannot be added
    local tok=$1 repos out
    repos=$(jf_api GET /Repositories "$tok") || { wfail "jellyfin's plugin repositories are unreadable [HTTP $(jf_code)] — the search plugin not installed"; return 1; }
    if jq -e --arg u "$JF_MEILI_REPO_URL" 'any(.[]?; .Url == $u and .Enabled)' <<<"$repos" >/dev/null 2>&1; then
        ok "jellyfin: the search plugin's repository is listed (its stable feed)"; return 0
    fi
    w_would "jellyfin: list the search plugin's repository (its stable feed, beside Jellyfin's own)" || return 0
    out=$(jq -c --arg n "$JF_MEILI_REPO_NAME" --arg u "$JF_MEILI_REPO_URL" \
        '[.[]? | select(.Url != $u)] + [{Name: $n, Url: $u, Enabled: true}]' <<<"$repos")
    jf_api POST /Repositories "$tok" "$out" >/dev/null || { wfail "jellyfin refused the search plugin's repository [HTTP $(jf_code)]"; return 1; }
    repos=$(jf_api GET /Repositories "$tok") && jq -e --arg u "$JF_MEILI_REPO_URL" 'any(.[]?; .Url == $u and .Enabled)' <<<"$repos" >/dev/null 2>&1 \
        || { wfail "jellyfin answered, but did not list the search plugin's repository"; return 1; }
    ok "jellyfin: the search plugin's repository listed (its stable feed)"
}

jf_search_want() { # jf_search_want KEY -> the plugin's settings mediastack manages, as JSON (the rest stay yours)
    jq -cn --arg u "$JF_MEILI_URL" --arg k "$1" --arg i "$MEILI_SEARCH_INDEX" \
        '{MeilisearchUrl: $u, ApiKey: $k, IndexName: $i, EnableRealTimeSync: true, EnableHealthMonitor: true}'
}
jf_search_holds() { jq -e --argjson w "$2" '. as $c | $w | to_entries | all(.value == $c[.key])' <<<"$1" >/dev/null 2>&1; }   # CUR WANT

jf_search() { # jf_search TOKEN — wire: the loaded plugin pointed at Meilisearch with its own key; its first index started
    local tok=$1 plist st key cur want out docs
    jf_search_on || return 0
    plist=$(jf_api GET /Plugins "$tok") || { wfail "could not list jellyfin plugins [HTTP $(jf_code)] — search not set up"; return 0; }
    st=$(jf_plugin_status "$plist" "$JF_MEILI_GUID" 2>/dev/null)
    if [[ "$st" != Active ]]; then
        (( WIRE_DRY )) || wfail "jellyfin: its search plugin is ${st:-not installed}, not loaded — search is Jellyfin's own until it is (./mediastack.sh wire jellyfin again)"
        return 0
    fi
    key=$(meili_search_key) || { wfail "meilisearch: its key for Jellyfin's search: $key"; return 0; }
    cur=$(jf_api GET "/Plugins/$JF_MEILI_GUID/Configuration" "$tok") \
        || { wfail "jellyfin: its search plugin's settings are unreadable [HTTP $(jf_code)]"; return 0; }
    want=$(jf_search_want "$key")
    if jf_search_holds "$cur" "$want"; then
        ok "jellyfin: search through Meilisearch (its plugin, its own key)"
    elif w_would "jellyfin: point its search plugin at Meilisearch ($JF_MEILI_URL, a key of its own)"; then
        jf_api POST "/Plugins/$JF_MEILI_GUID/Configuration" "$tok" "$(jq -c --argjson w "$want" '. + $w' <<<"$cur")" >/dev/null \
            || { wfail "jellyfin refused its search plugin's settings [HTTP $(jf_code)]"; return 0; }
        cur=$(jf_api GET "/Plugins/$JF_MEILI_GUID/Configuration" "$tok") && jf_search_holds "$cur" "$want" \
            || { wfail "jellyfin answered, but did not keep its search plugin's settings"; return 0; }
        ok "jellyfin: search through Meilisearch set up (its plugin, its own key)"
    else
        return 0
    fi
    # the first index (the plugin's full rebuild has no schedule of its own): started while its index is missing or empty
    docs=$(meili_index_docs) || docs=0
    (( docs == 0 )) || { ok "jellyfin: its search index holds $docs items (new ones join it within seconds)"; return 0; }
    w_would "jellyfin: build its search index (the plugin's Rebuild Meilisearch Index task)" || return 0
    out=$(jf_api POST /Plugins/Meilisearch/Reindex "$tok") \
        || { wfail "jellyfin refused to start its search index [HTTP $(jf_code)] — Dashboard -> Scheduled Tasks -> Rebuild Meilisearch Index"; return 0; }
    ok "jellyfin: its search index is being built (minutes on a large library; Jellyfin's own search answers until it is done)"
}

jellyfin_doctor_search() { # jellyfin_doctor_search KEY — doctor: the plugin loaded and healthy, its index filled, Jellyfin using it
    local key=$1 plist st stats docs
    jf_search_on || return 0
    plist=$(jf_api GET /Plugins "$key" 2>/dev/null) || { warn "jellyfin: its plugins are unreadable [HTTP $(jf_code)] — search not checked"; return 0; }
    st=$(jf_plugin_status "$plist" "$JF_MEILI_GUID" 2>/dev/null)
    case "$st" in
        Active) ;;
        "") d_fail "jellyfin: its search plugin is not installed" "search is Jellyfin's own: slower, and no typo is forgiven" "./mediastack.sh wire jellyfin"; return 0 ;;
        *)  d_fail "jellyfin: its search plugin is $st, not loaded" "search is Jellyfin's own: slower, and no typo is forgiven (a Jellyfin release the plugin is not built for does this)" "sudo docker restart $(svc_cname jellyfin) — still not Active: its repository has no build for this Jellyfin yet (docs/watchlist.md)"; return 0 ;;   # cache-ok: a command shown, not run. gate-ok: the same
    esac
    stats=$(jf_api GET /Plugins/Meilisearch/Stats "$key" 2>/dev/null) || { warn "jellyfin: its search plugin's status is unreadable [HTTP $(jf_code)]"; return 0; }
    if [[ "$(jq -r '.IsHealthy' <<<"$stats")" != true ]]; then
        UNTRUSTED=$(jq -r '.Error // ""' <<<"$stats") d_fail "jellyfin: its search plugin does not reach Meilisearch ($(jq -r '.Error // "no reason given"' <<<"$stats"))" \
            "search is Jellyfin's own until it does; new items wait in the plugin's queue" "./mediastack.sh status meilisearch; ./mediastack.sh wire jellyfin"
    elif [[ "$(jq -r '.IsAuthenticated' <<<"$stats")" != true ]]; then
        d_fail "jellyfin: Meilisearch refuses its search plugin's key" "search is Jellyfin's own until it is let in (a rotated master key gives the plugin a new one at the next wire)" "./mediastack.sh wire jellyfin"
    else
        docs=$(jq -r '.DocumentCount // 0' <<<"$stats")
        if (( docs > 0 )); then ok "jellyfin: search through Meilisearch — $docs items indexed$( [[ "$(jq -r '.IsIndexing' <<<"$stats")" == true ]] && echo ", indexing now")"
        else warn "jellyfin: its search index is empty — Jellyfin's own search answers meanwhile (an empty library, or no index built yet: ./mediastack.sh wire jellyfin)"; fi
    fi
}
