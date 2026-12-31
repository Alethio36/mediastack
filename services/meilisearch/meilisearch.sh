#!/usr/bin/env bash
# services/meilisearch/meilisearch.sh — Meilisearch's master key (generated
# by configure, rotated by rotate-secrets), the scoped key Jellyfin's
# Meilisearch plugin uses (services/jellyfin/search.sh), and the check after
# an update. Sourced by the entrypoint; relies on lib/common.sh at call time.

meilisearch_questions() { # the questionnaire: its master key (a machine secret), generated once
    if [[ -z "$(env_get MEILI_MASTER_KEY)" ]]; then
        env_set MEILI_MASTER_KEY "$(openssl rand -base64 32 2>/dev/null || head -c32 /dev/urandom | base64)"
        ok "Generated Meilisearch master key (machine secret — you never need it)."
    fi
}

# ---- its API, from inside its own container ----
# The master key goes in on stdin, into curl as a header file: sudo logs a
# command line, ps shows one (printf is the shell's own). The body, when there
# is one, follows the key on stdin. Its HTTP code goes to a file named by
# this run's PID: meili_api runs inside $( ) and its caller reads the code
# after (a name made inside the $( ) never reached the caller — every code
# read 000, the first wire on the test box, 31 Dec 2026)
MEILI_CODE_F="${TMPDIR:-/tmp}/.mediastack-meili-code.$$"
meili_api() { # meili_api METHOD PATH [json] -> the body on stdout; rc 0 on 2xx (meili_code: its HTTP code; 000 when nothing answered)
    local m=$1 p=$2 b=${3:-} out
    out=$( { printf '%s\n' "$(env_get MEILI_MASTER_KEY)"; printf '%s' "$b"; } | sudo docker exec -i "$(svc_cname meilisearch)" sh -c '
        IFS= read -r k; body=$(cat)
        if [ -n "$body" ]; then
            printf "Authorization: Bearer %s\n" "$k" | curl -s -m 20 -X "$1" -H @- -H "Content-Type: application/json" --data-binary "$body" -w "\n%{http_code}" "http://127.0.0.1:7700$2"   # addr-ok: the loopback inside the Meilisearch container. curl-ok: in that container, the key from stdin
        else
            printf "Authorization: Bearer %s\n" "$k" | curl -s -m 20 -X "$1" -H @- -w "\n%{http_code}" "http://127.0.0.1:7700$2"   # addr-ok: the same loopback. curl-ok: the same
        fi' _ "$m" "$p" 2>/dev/null) || true
    local code=${out##*$'\n'}
    [[ "$code" =~ ^[0-9]{3}$ ]] || code=000   # no answer at all (docker exec refused, no curl): nothing answered
    printf '%s' "$code" > "$MEILI_CODE_F"
    [[ "$out" == *$'\n'* ]] && printf '%s' "${out%$'\n'*}"
    [[ "$(meili_code)" =~ ^2 ]]
}
meili_code() { cat "$MEILI_CODE_F" 2>/dev/null || echo 000; }

# The key Jellyfin's plugin uses: its own, never the master key, limited to its
# index and the rebuild index it swaps in (the plugin's README: search,
# documents, settings, tasks and indexes, a rebuild creating, swapping and
# deleting indexes; its connection check reads /stats). A fixed uid: its value
# is Meilisearch's (derived from the master key), so a rotated master key
# gives it a new value and the next wire hands that to the plugin.
MEILI_SEARCH_KEY_UID=6d65696c-6973-4561-a263-6d6564696173   # mediastack's key for Jellyfin's plugin
MEILI_SEARCH_INDEX=jellyfin                                  # the plugin's index (its default)
meili_search_key_want() {
    jq -cn --arg u "$MEILI_SEARCH_KEY_UID" --arg i "$MEILI_SEARCH_INDEX" \
        '{uid: $u, name: "mediastack: Jellyfin search", description: "Jellyfin'"'"'s Meilisearch plugin (mediastack wire)",
          actions: ["search", "documents.*", "indexes.*", "settings.*", "tasks.get", "stats.get"],
          indexes: [$i, ($i + "_rebuild")], expiresAt: null}'
}
meili_search_key() { # -> the plugin's key value; made once (rc 1 with why on stdout when Meilisearch refuses)
    local out want
    if out=$(meili_api GET "/keys/$MEILI_SEARCH_KEY_UID"); then
        want=$(meili_search_key_want)
        # its actions and indexes as mediastack wants them (a key's are fixed once made: one that differs is made again)
        if jq -e --argjson w "$want" '(.actions | sort) == ($w.actions | sort) and (.indexes | sort) == ($w.indexes | sort)' <<<"$out" >/dev/null 2>&1; then
            jq -r '.key' <<<"$out"; return 0
        fi
        meili_api DELETE "/keys/$MEILI_SEARCH_KEY_UID" >/dev/null || { echo "its old key could not be replaced [HTTP $(meili_code)]"; return 1; }
    elif [[ "$(meili_code)" != 404 ]]; then
        echo "Meilisearch did not answer for its keys [HTTP $(meili_code)]"; return 1
    fi
    out=$(meili_api POST /keys "$(meili_search_key_want)") || { echo "Meilisearch refused the key [HTTP $(meili_code)]: $(oneline "$out")"; return 1; }
    jq -r '.key // empty' <<<"$out" | grep . || { echo "Meilisearch made the key but gave no value back"; return 1; }
}
meili_index_docs() { # -> the plugin's index's document count (rc 1: no such index, or no answer)
    local out; out=$(meili_api GET "/indexes/$MEILI_SEARCH_INDEX/stats") || return 1
    jq -r '.numberOfDocuments // empty' <<<"$out" | grep .
}

# ---- support (lib/support.sh): its version, the plugin's index and key — never a key's value ----
support_meilisearch() {
    sp_running meilisearch || return 0
    local out
    if out=$(meili_api GET /version); then echo "version $(jq -r '.pkgVersion // "?"' <<<"$out")"; else echo "version: no answer [HTTP $(meili_code)]"; fi
    if out=$(meili_api GET "/indexes/$MEILI_SEARCH_INDEX/stats"); then
        jq -r --arg i "$MEILI_SEARCH_INDEX" '"index \($i): \(.numberOfDocuments // 0) documents\(if .isIndexing then ", indexing now" else "" end)"' <<<"$out"
    else echo "index $MEILI_SEARCH_INDEX: none [HTTP $(meili_code)] — Jellyfin's plugin builds it at wire"; fi
    meili_api GET "/keys/$MEILI_SEARCH_KEY_UID" >/dev/null
    case "$(meili_code)" in 200) echo "the plugin's key: present (its own, limited to its index)" ;; 404) echo "the plugin's key: missing — wire jellyfin makes it" ;; *) echo "the plugin's key: unknown [HTTP $(meili_code)]" ;; esac
}

# ---- rotate-secrets (lib/rotate.sh) ----
meilisearch_secrets() { svc_enabled meilisearch && printf 'MEILI_MASTER_KEY\tsearch\n'; return 0; }
meilisearch_secret_rotate() { rotate_env MEILI_MASTER_KEY "$(gen_secret 44)" meili_key_proven; }
meili_key_code() { # meili_key_code KEY -> the HTTP code Meilisearch answers KEY with (000 when it does not answer)
    local c
    # the key on stdin, into curl as a header file: sudo logs a command line, ps shows one (printf is the shell's own)
    c=$(printf '%s' "$1" | sudo docker exec -i "$(svc_cname meilisearch)" sh -c 'printf "Authorization: Bearer %s\n" "$(cat)" | curl -s -m 5 -o /dev/null -w "%{http_code}" -H @- http://127.0.0.1:7700/keys' 2>/dev/null) || true   # addr-ok: Meilisearch's own localhost, from inside its container (curl prints 000 when nothing answers)   # curl-ok: inside a container
    echo "${c:-000}"
}
meili_key_proven() { # meili_key_proven NEW OLD — Meilisearch takes NEW and refuses OLD (it may take a few seconds to start)
    local _ code
    for _ in $(seq 1 15); do
        code=$(meili_key_code "$1"); [[ "$code" == 200 ]] && break
        sleep 2
    done
    [[ "$code" == 200 ]] || { fail "meilisearch: the key it should take answers HTTP $code"; return 1; }
    code=$(meili_key_code "$2")
    [[ "$code" == 403 ]] || { fail "meilisearch: the key it should refuse answers HTTP $code"; return 1; }
    ok "meilisearch: takes the key it should, refuses the other"
}

# ---- after an update (lib/backup.sh, update_probes_failed) ----
meilisearch_update_probe() { # the search index survived the update (an index from another version is refused at start); rc 1 when it is gone
    local docs
    if docs=$(meili_index_docs); then
        if (( docs > 0 )); then ok "search index: $docs documents"
        else info "search index: empty (an empty library? Jellyfin's own search answers meanwhile)"; fi
        return 0
    fi
    if [[ "$(meili_code)" == 404 ]]; then
        warn "search index GONE after the update — Jellyfin's own search answers meanwhile; rebuild it: ./mediastack.sh wire jellyfin"
    else
        warn "search index unconfirmed after the update: Meilisearch did not answer (HTTP $(meili_code)) — Jellyfin's own search answers meanwhile"
    fi
    warn "if Meilisearch itself does not start: ./mediastack.sh rollback meilisearch"
    return 1
}
