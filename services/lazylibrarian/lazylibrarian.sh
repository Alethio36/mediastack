#!/usr/bin/env bash
# services/lazylibrarian/lazylibrarian.sh — LazyLibrarian's API client and
# its `wire lazylibrarian` role.
# Sourced by the entrypoint; relies on lib/wire.sh, lib/addr.sh and the
# entrypoint's helpers at call time.

ll_url() { svc_local_url lazylibrarian; }
ll_key() { # LazyLibrarian mints its API key on first run into config.ini
    local f
    f="$(env_get CONFIG_ROOT)/lazylibrarian/config.ini"
    [[ -r "$f" ]] || { sudo cat "$f" 2>/dev/null | sed -n 's/^api_key = *//p' | sed -n 1p; return; }
    sed -n 's/^api_key = *//p' "$f" | sed -n 1p
}
ll_api() { # ll_api cmd [k=v ...] -> body; the &cmd= API, apikey-authenticated — each value URL-encoded
    local cmd="$1"; shift
    local q kv
    q="apikey=$(ll_key)&cmd=$cmd"
    # a password with & # + or a space reached LazyLibrarian cut or changed (whole-code audit, Nov 2026)
    for kv in "$@"; do q+="&${kv%%=*}=$(jq -rn --arg v "${kv#*=}" '$v | @uri')"; done
    scurl -sS -m 15 "$(ll_url)/api?$q" 2>/dev/null
}

# ---- its settings: config.ini, written while it is stopped, read back ----
# Wire wrote its download client and folders through the API's writeCFG
# under names it does not have (HOST, TOR_DOWNLOADER, …): each was refused,
# the reply thrown away, "OK" said — LazyLibrarian never had a download client
# (found live, 29 Nov 2026). The API is no way to write them either: writeCFG
# looks the VALUE up as a setting name too and logs it when none matches
# (a password would land in its log), and loadCFG no longer reloads anything.
# So config.ini, as its API key and login are: only on a change, stopped,
# then each setting read back through readCFG (it logs no value).
# ---- before its first start (provision runs <service>_provision) ----
# Every start runs its update check against GitLab before it opens its web
# port, unless versioncheck_interval is 0 (startup.py init_version_checks,
# read live 17 Dec 2026). Wire writes the 0 only once its API answers, so a
# fresh install's first starts ran the check: with GitLab unreachable each
# hung 5 minutes, past wire's wait, and wire never got to write it (found
# 17 Dec 2026; reproduced with gitlab.com pointed at a silent listener: never
# answered in 7 minutes; seeded: 10 seconds, the 0 kept). So a config.ini of
# just that, made when it has none; one that exists is never touched.
lazylibrarian_provision() {
    local uid
    uid=$(env_get LAZYLIBRARIAN_UID)
    [[ -n "$uid" ]] || return 0
    sudo sh -c 'test -e "$1" && exit 0; umask 077; printf "[SEARCHSCAN]\nversioncheck_interval = 0\n" > "$1" && chown "$2:mediacenter" "$1"' \
        _ "$(ll_ini)" "$uid" </dev/null
}

LL_SAVE=/data/torrent/books   # its downloads: the client saves there under the label 'books', LazyLibrarian picks them up there
LL_LABEL=books
# its drop folder: books and audiobooks you bring yourself, filed by its Import Books (its
# "Alternate Directory", ALTERNATE_DIR in its configdefs.py, read live 6 Dec 2026). Outside
# media/, so no library scans a half-copied file; on the media's disk, so the import's move is a
# rename. A move: its "keep original files" (DESTINATION_COPY) is not set — the same switch keeps
# every finished download's source too (postprocess.py), where a torrent's seeding is KEEP_SEEDING's
LL_INTAKE=/data/intake/books
ll_dir() { echo "/data/media/$(kind_dir "$1")"; }   # ll_dir KIND -> the folder it files that kind into, as it sees it
ll_intake_host() { echo "$(env_get DATA_ROOT)/intake/books"; }   # the drop folder, as the host sees it
ll_ini() { echo "$(env_get CONFIG_ROOT)/lazylibrarian/config.ini"; }
ll_ini_get() { # ll_ini_get SECTION KEY -> its value in config.ini ("" when unset); key and section as LazyLibrarian writes them (case aside)
    local ini
    ini=$(sudo cat "$(ll_ini)" 2>/dev/null) || ini=""   # no file yet: nothing set (its writer reads every value back)
    S="$1" K="$2" awk '
        /^\[.*\]$/ { sec = toupper(substr($0, 2, length($0) - 2)); next }
        sec == toupper(ENVIRON["S"]) && index($0, "=") {
            k = substr($0, 1, index($0, "=") - 1); gsub(/ /, "", k)
            if (tolower(k) == tolower(ENVIRON["K"])) { v = substr($0, index($0, "=") + 1); sub(/^ /, "", v); print v; exit }
        }' <<<"$ini"
}
ll_dl_settings() { # ll_dl_settings CLIENT -> "SECTION<TAB>key<TAB>value" lines: CLIENT as its torrent client, books under one label
    # what it needs of each client is the client's template
    # (services/<client>/provides/download-client.lazylibrarian.json): the name
    # LazyLibrarian knows it by, its address and login — Deluge's with no user,
    # its web UI, as the arrs (a user means its daemon)
    local c="$1" o d e
    for o in $(role_all_providers download-client lazylibrarian); do
        d=$(jq -r '.downloader' "$(role_file "$o" download-client lazylibrarian)")
        printf 'TORRENT\ttor_downloader_%s\t%s\n' "$d" "$([[ "$o" == "$c" ]] && echo 1 || echo 0)"
    done
    [[ -n "$c" ]] || return 0
    e=$(role_entry "$c" download-client lazylibrarian)
    # the entry on jq's stdin, never its command line: it holds the password
    jq -r --arg label "$LL_LABEL" --arg dir "$LL_SAVE" '
        .downloader as $d | ($d | ascii_upcase) as $s
        | [["host", .host], ["port", (.port | tostring)], ["user", .user], ["pass", .pass], ["label", $label], ["dir", $dir]][]
        | "\($s)\t\($d)_\(.[0])\t\(.[1])"' <<<"$e"
}
ll_settings() { # ll_settings CLIENT -> every setting wire owns in it, as ll_dl_settings
    ll_dl_settings "$1"
    printf 'GENERAL\tdownload_dir\t%s\nGENERAL\tebook_dir\t%s\nGENERAL\taudio_dir\t%s\nGENERAL\talternate_dir\t%s\n' "$LL_SAVE" "$(ll_dir books)" "$(ll_dir audiobooks)" "$LL_INTAKE"
    # an earlier wire set the per-book folder PATTERN to the library itself: its default again
    [[ "$(ll_ini_get POSTPROCESS ebook_dest_folder)" == /data/media/books ]] && printf 'POSTPROCESS\tebook_dest_folder\t$Author/$Title\n'
    # its telemetry (on by default, first send a day after its start: seen
    # live 29 Nov 2026) off once, as Bazarr's analytics and Kavita's stats;
    # its notice acknowledged so it does not ask. Turned back on in its UI: on
    [[ -n "$(state_get LL_TELEMETRY_OFF)" ]] || printf 'TELEMETRY\ttelemetry_enable\t0\nTELEMETRY\ttelemetry_notice_ack\t1\n'
    # its daily update check against GitLab off too, as authentik's, Traefik's
    # and gluetun's (the stack owns updates): 0 is its "disabled" (startup.py,
    # read live 29 Nov 2026), once, the same way
    [[ -n "$(state_get LL_VERSIONCHECK_OFF)" ]] || printf 'SEARCHSCAN\tversioncheck_interval\t0\n'
    # a book source: a fresh one has none on — OpenLibrary is named (BOOK_API) but
    # its switch (OL_API) is off, Hardcover's too, Google's key empty (configdefs.py,
    # read live 6 Dec 2026) — so every search and import finds nothing, silently.
    # OpenLibrary (no key) turned on once, when none is; remembered (ll_source_said)
    [[ -n "$(state_get LL_BOOKSOURCE_ON)" ]] || ll_has_source || printf 'API\tol_api\t1\n'
    ll_hub_settings
    return 0
}
ll_bool_default() { # ll_bool_default KEY -> a switch's default (what it is while config.ini leaves it out); nothing for a value
    case "$1" in tor_downloader_*|telemetry_notice_ack|snatch|download|ol_api|hc_api) echo 0 ;; telemetry_enable) echo 1 ;; esac
}

# ---- its notifications: two Apprise entries of mediastack's, to the hub ----
# LazyLibrarian keeps a list of Apprise entries, an [APPRISE_n] section each in
# config.ini, read at its start (config2.py _load_array_section; fields DISPNAME,
# SNATCH, DOWNLOAD, URL: configdefs.py, read live 6 Dec 2026). Two are mediastack's,
# found by their name: grabs and failures to ops (as the arrs' news), a book filed
# to the household. Yours stay as they are: a new one of ours takes an index no
# entry uses, or one left empty (no URL, never named).
LL_HUB_ENTRIES=("mediastack-ops ops 1 0" "mediastack-users users 0 1")   # NAME STREAM SNATCH DOWNLOAD
ll_apprise_slots() { # -> one index per LL_HUB_ENTRIES entry, in order: where it is, else a free one
    local ini names="" e
    ini=$(sudo cat "$(ll_ini)" 2>/dev/null) || ini=""
    for e in "${LL_HUB_ENTRIES[@]}"; do names+="${e%% *} "; done
    NAMES="$names" awk '
        /^\[.*\]$/ { s = toupper(substr($0, 2, length($0) - 2)); i = ""
                      if (s ~ /^APPRISE_[0-9]+$/) { i = substr(s, 9) + 0; have[i] = 1 }; next }
        i != "" && index($0, "=") { k = substr($0, 1, index($0, "=") - 1); gsub(/ /, "", k); k = tolower(k)
                      v = substr($0, index($0, "=") + 1); sub(/^ /, "", v)
                      if (k == "dispname") name[i] = v; else if (k == "url") url[i] = v }
        END { n = split(ENVIRON["NAMES"], want, " ")
              for (w = 1; w <= n; w++) { got[w] = ""; for (j in name) if (name[j] == want[w]) got[w] = j; if (got[w] != "") taken[got[w]] = 1 }
              for (w = 1; w <= n; w++) { if (got[w] == "") { for (j = 0; ; j++)
                      if (!(j in taken) && (!(j in have) || (url[j] == "" && (name[j] == "" || name[j] == "Apprise")))) break
                      got[w] = j; taken[j] = 1 }
                  print got[w] } }' <<<"$ini"
}
ll_hub_settings() { # -> mediastack's Apprise entries, as ll_settings' lines (nothing without the hub)
    hub_enabled || return 0
    local slots e n stream sn dl i=0
    mapfile -t slots < <(ll_apprise_slots)
    for e in "${LL_HUB_ENTRIES[@]}"; do
        read -r n stream sn dl <<<"$e"
        printf 'APPRISE_%s\tdispname\t%s\nAPPRISE_%s\turl\t%s\nAPPRISE_%s\tsnatch\t%s\nAPPRISE_%s\tdownload\t%s\n' \
            "${slots[i]}" "$n" "${slots[i]}" "$(hub_apprise_url "$stream")" "${slots[i]}" "$sn" "${slots[i]}" "$dl"
        i=$((i + 1))
    done
}
ll_settings_stale() { # stdin: settings -> the ones config.ini does not hold yet (same form)
    local sec key val cur d
    while IFS=$'\t' read -r sec key val; do
        cur=$(ll_ini_get "$sec" "$key")
        # a switch it saves as True/False, and leaves out while it is at its default
        d=$(ll_bool_default "$key")
        [[ -n "$d" ]] && case "$cur" in 1|True|true) cur=1 ;; 0|False|false) cur=0 ;; "") cur=$d ;; esac
        [[ "$cur" == "$val" ]] || printf '%s\t%s\t%s\n' "$sec" "$key" "$val"
    done
}
ll_settings_write() { # ll_settings_write FILE — FILE's settings into config.ini, LazyLibrarian stopped; each read back after its start
    local spec="$1" f own mode tmp sec key val got bad=""
    f=$(ll_ini)
    sudo test -f "$f" || { wfail "lazylibrarian: no $f yet — it writes one at its first start; re-run: ./mediastack.sh wire lazylibrarian"; return 1; }
    DC stop lazylibrarian >/dev/null 2>&1 || { wfail "lazylibrarian: could not stop it to write its settings"; return 1; }   # gate-ok: LazyLibrarian — nobody reads or listens in it
    own=$(sudo stat -c %u:%g "$f"); mode=$(sudo stat -c %a "$f"); tmp=$(mktemp)
    # each setting replaced where it is, else added at the end of its section
    # (the section made when missing); values from the spec file, not argv
    sudo cat "$f" | SPEC="$spec" awk '
        BEGIN { FS = "\t"; while ((getline l < ENVIRON["SPEC"]) > 0) { split(l, a, "\t"); s = toupper(a[1]); k = tolower(a[2])
                    v = substr(l, length(a[1]) + length(a[2]) + 3); want[s, k] = v; keys[s] = keys[s] " " k
                    if (!(s in seen)) { seen[s] = 1; order[++n] = s } } FS = " " }
        function flush(   i, m, ks) { if (sec == "" || !(sec in keys)) return
            m = split(keys[sec], ks, " "); for (i = 1; i <= m; i++) if (!((sec, ks[i]) in done)) { print ks[i] " = " want[sec, ks[i]]; done[sec, ks[i]] = 1 }
            wrote[sec] = 1 }
        /^\[.*\]$/ { flush(); while (blank-- > 0) print ""; blank = 0; sec = toupper(substr($0, 2, length($0) - 2)); print; next }
        /^[ \t]*$/ { blank++; next }
        { while (blank-- > 0) print ""; blank = 0 }
        sec != "" && index($0, "=") { k = substr($0, 1, index($0, "=") - 1); gsub(/ /, "", k); k = tolower(k)
            if ((sec, k) in want) { if (!((sec, k) in done)) print k " = " want[sec, k]; done[sec, k] = 1; next } }
        { print }
        END { flush(); for (i = 1; i <= n; i++) if (!(order[i] in wrote)) { print ""; print "[" order[i] "]"; sec = order[i]; flush() } }' > "$tmp"
    sudo install -o "${own%:*}" -g "${own#*:}" -m "$mode" "$tmp" "$f"; rm -f "$tmp"
    DC start lazylibrarian >/dev/null 2>&1 || { wfail "lazylibrarian did not start again — inspect: ./mediastack.sh logs lazylibrarian"; return 1; }
    http_ready lazylibrarian "$(ll_url)/" '^([23][0-9][0-9]|401|403)$' || return 1
    # read back through LazyLibrarian itself: what it took, not what the file
    # says. A switch reads '1' on and '' off (its ConfigBool.get_str; an off
    # one read as a refusal broke every change of client, found live 29 Nov 2026)
    while IFS=$'\t' read -r sec key val; do
        if [[ "${sec^^}" == APPRISE_* ]]; then
            # its API reads no list entry (readCFG: CONFIG.get_str(name), the group unread — api.py,
            # read live 6 Dec 2026): the file, after its start (it rewrites what it loaded when it saves)
            [[ -z "$(printf '%s\t%s\t%s\n' "$sec" "$key" "$val" | ll_settings_stale)" ]] || bad+="${sec^^}.${key^^} "
            continue
        fi
        got=$(ll_api readCFG "name=${key^^}" "group=$sec")
        if [[ -n "$(ll_bool_default "$key")" ]]; then
            if [[ "$val" == 1 ]]; then [[ "$got" == "[1]" ]]; else [[ "$got" == "[]" ]]; fi
        else [[ "$got" == "[$val]" ]]; fi \
            || bad+="${key^^} "
    done < "$spec"
    [[ -z "$bad" ]] || { wfail "lazylibrarian did not take ${bad% } from its config.ini — inspect: ./mediastack.sh logs lazylibrarian"; return 1; }
    return 0
}
# Its download client and its hub entries are settings in config.ini, read at
# its start: one write (and restart) carries both relations. Its setup makes it;
# its connects and disconnects (the download-client and notifications
# relations) make it where its setup did not run this time (`wire
# qbittorrent`, `wire apprise`), and find it made where it did.
LL_APPLIED=0
ll_settings_once() { # its settings written once a run, for the download client the relation picks; could not be: wire_halt (said)
    (( LL_APPLIED )) && return 0
    LL_APPLIED=1
    role_pick_set download-client   # in this shell: a setting it cannot honour stops wire, never an empty client
    ll_settings_apply "$ROLE_PICKED" || wire_halt
}
lazylibrarian_download_client_connect() { ll_settings_once; }      # PROVIDER CONSUMER — the client the relation picks, in its config.ini
lazylibrarian_download_client_disconnect() { ll_settings_once; }   # none enabled: its settings as with no client (ll_settings "")
lazylibrarian_notifications_connect() { ll_settings_once; }        # PROVIDER CONSUMER — its two hub entries (mediastack-ops, mediastack-users), in its config.ini
lazylibrarian_session() { # wire's session (lib/wire.sh): up, with its API key — what its settings are written and read back with; none: wire_halt (said)
    [[ -n "$(ll_key)" ]] || { wfail "lazylibrarian: its API is not on yet — ./mediastack.sh wire lazylibrarian"; wire_halt; return 0; }
    http_ready lazylibrarian "$(ll_url)/" '^([23][0-9][0-9]|401|403)$' || wire_halt
}
ll_settings_apply() { # ll_settings_apply CLIENT — wire's settings, written when any differs; rc 1 when they could not be
    local spec stale n
    spec=$(mktemp); chmod 600 "$spec"
    ll_settings "$1" > "$spec"
    stale=$(ll_settings_stale < "$spec")
    if [[ -z "$stale" ]]; then rm -f "$spec"; return 0; fi
    n=$(wc -l <<<"$stale")
    # section.key: a key alone repeats (each notifier's dispname and url) — names only, never a value
    w_would "lazylibrarian: $n setting(s) to write: $(awk -F'\t' '{ printf "%s%s.%s", (NR > 1 ? " " : ""), tolower($1), $2 }' <<<"$stale")" || { rm -f "$spec"; return 1; }   # dry: the drift said, nothing written
    printf '%s\n' "$stale" > "$spec"
    ll_settings_write "$spec"; local rc=$?
    rm -f "$spec"; return $rc
}

ll_off_said() { # ll_off_said STATE SETTING GROUP OFF-READ WHAT — after ll_settings_apply: SETTING read as OFF-READ is remembered (STATE); on again (its UI), said and left
    local got; got=$(ll_api readCFG "name=$2" "group=$3")
    if [[ "$got" == "$4" ]]; then
        [[ -n "$(state_get "$1")" ]] || (( WIRE_DRY )) || state_set "$1" 1
        ok "lazylibrarian: no $5"
    elif [[ -n "$(state_get "$1")" ]]; then
        ok "lazylibrarian: $5 turned back on in its UI — untouched"
    else
        wfail "lazylibrarian: $2 reads ${got:-nothing}, not off — inspect: ./mediastack.sh logs lazylibrarian"
    fi
}
ll_has_source() { # rc 0 when config.ini turns a book source on: OpenLibrary's or Hardcover's switch, or a Google Books key
    local v
    for v in "$(ll_ini_get API ol_api)" "$(ll_ini_get API hc_api)"; do case "$v" in 1|True|true) return 0 ;; esac; done
    [[ -n "$(ll_ini_get API gb_api)" ]]
}
ll_source_said() { # after ll_settings_apply: a book source on (remembered); none on again later (its UI): said, left
    if ll_has_source; then
        [[ -n "$(state_get LL_BOOKSOURCE_ON)" ]] || (( WIRE_DRY )) || state_set LL_BOOKSOURCE_ON 1
        ok "lazylibrarian: a book source is on (searches and imports can find books)"
    elif [[ -n "$(state_get LL_BOOKSOURCE_ON)" ]]; then
        warn "lazylibrarian: no book source is on — its searches and imports find nothing. Turn one on in its Config (OpenLibrary needs no key)"
    elif (( ! WIRE_DRY )); then
        wfail "lazylibrarian: its book source did not stay on (OL_API) — inspect: ./mediastack.sh logs lazylibrarian"
    fi
}
ll_telemetry_said() {   # its telemetry and its update check: off, remembered
    ll_off_said LL_TELEMETRY_OFF TELEMETRY_ENABLE TELEMETRY "[]" "telemetry"
    ll_off_said LL_VERSIONCHECK_OFF VERSIONCHECK_INTERVAL SEARCHSCAN "[0]" "update checks (the stack owns updates)"
}

lazylibrarian_arr_login_follow() { ll_login || true; }   # set-credentials arr: its page takes the same login (none behind the portal); ll_login reports a failure
lazylibrarian_dl_login_resync() { # lazylibrarian_dl_login_resync PROVIDER — after its login changed (set-credentials): LazyLibrarian's copy follows, when it is its client
    svc_enabled lazylibrarian && [[ -n "$(ll_key)" ]] || return 0
    [[ "$1" == "$(role_pick download-client)" ]] || return 0
    ll_settings_apply "$1" && ok "lazylibrarian: its $1 login follows" \
        || wfail "lazylibrarian: its $1 login was NOT updated — ./mediastack.sh wire lazylibrarian"
}

ll_api_enable() { # ll_api_enable [KEY] — api_enabled + KEY (a new one when none is given) into config.ini's [GENERAL], written while it is stopped
    local f own key
    f="$(env_get CONFIG_ROOT)/lazylibrarian/config.ini"
    sudo test -f "$f" || { wfail "lazylibrarian: no $f yet — it writes one at its first start; re-run: ./mediastack.sh wire lazylibrarian"; return 1; }
    key=${1:-$(rotate_hex)}   # 32 hex, as it mints its own
    DC stop lazylibrarian >/dev/null 2>&1 || { wfail "lazylibrarian: could not stop it to write its API key"; return 1; }   # gate-ok: LazyLibrarian — nobody reads or listens in it
    own=$(sudo stat -c %u:%g "$f")
    # the key in sed's script on stdin (-f -): sudo logs its command line
    printf '/^api_enabled *=/d\n/^api_key *=/d\n/^\\[GENERAL\\]$/a api_enabled = 1\\\napi_key = %s\n' "$key" | sudo sed -i -f - "$f"
    sudo chown "$own" "$f"
    DC start lazylibrarian >/dev/null 2>&1 || { wfail "lazylibrarian did not start again — inspect: ./mediastack.sh logs lazylibrarian"; return 1; }
    http_ready lazylibrarian "$(ll_url)/" '^([23][0-9][0-9]|401|403)$' || return 1
    ll_key_wait "$key" \
        || { wfail "lazylibrarian did not take the API key written to its config.ini in ${LL_KEY_WAIT}s — it answered: ${LL_KEY_SAID:-nothing}; inspect: ./mediastack.sh logs lazylibrarian"; return 1; }
    ok "lazylibrarian: API on, with a key of its own"
}

# Its page has no login of its own. Behind a trusted portal gate it needs none
# (the gate admits admins only, its port is closed to the LAN); anywhere else
# it takes the shared arr login, as HTTP basic auth on the page only — the API
# keeps taking just its key, so Prowlarr's sync is untouched (proven live, Oct
# 2026). Read at start only: written while it is stopped, and only on a change.
ll_login() {
    local f u p cur_u cur_p own mode tmp
    f="$(env_get CONFIG_ROOT)/lazylibrarian/config.ini"
    if gate_trusted lazylibrarian; then u=""; p=""
    else
        u=$(env_get ARR_USER); p=$(env_get ARR_PASSWORD)
        [[ -n "$u" && -n "$p" ]] || { info "lazylibrarian: the shared arr login is not set yet — 'wire arr' creates it"; return 0; }
    fi
    cur_u=$(sudo sed -n 's/^http_user *= *//p' "$f" | sed -n 1p)
    cur_p=$(sudo sed -n 's/^http_pass *= *//p' "$f" | sed -n 1p)
    if [[ "$cur_u" == "$u" && "$cur_p" == "$p" ]]; then
        if [[ -n "$u" ]]; then ok "lazylibrarian: its page asks for the arr login ('$u')"
        else ok "lazylibrarian: no login of its own — the portal guards it"; fi
        return 0
    fi
    if [[ -n "$u" ]]; then w_would "lazylibrarian: its page asks for the arr login ('$u')" || return 0
    else w_would "lazylibrarian: drop its own login — the portal guards it" || return 0; fi
    DC stop lazylibrarian >/dev/null 2>&1 || { wfail "lazylibrarian: could not stop it to write its login"; return 1; }   # gate-ok: LazyLibrarian — nobody reads or listens in it
    own=$(sudo stat -c %u:%g "$f"); mode=$(sudo stat -c %a "$f"); tmp=$(mktemp)
    # awk takes the login from its environment: no quoting of what the password holds
    sudo cat "$f" | U="$u" P="$p" awk '
        /^http_(user|pass) *=/ { next }
        { print }
        /^\[GENERAL\]$/ && ENVIRON["U"] != "" { print "http_user = " ENVIRON["U"]; print "http_pass = " ENVIRON["P"] }' > "$tmp"
    sudo install -o "${own%:*}" -g "${own#*:}" -m "$mode" "$tmp" "$f"; rm -f "$tmp"
    DC start lazylibrarian >/dev/null 2>&1 || { wfail "lazylibrarian did not start again — inspect: ./mediastack.sh logs lazylibrarian"; return 1; }
    http_ready lazylibrarian "$(ll_url)/" '^([23][0-9][0-9]|401)$' || return 1
    ll_login_proven "$u" "$p"
}

lazylibrarian_gate_login() { ll_login || true; }   # `disable authentik` (GATE_UNTRUSTED=1): its login back, proven — a failure counts in WIRE_FAILS

ll_login_proven() { # ll_login_proven USER PASS — the page refuses a stranger and admits the login ("" "": admits anyone)
    local anon with
    anon=$(scurl -s -m 10 -o /dev/null -w '%{http_code}' "$(ll_url)/" || true)
    if [[ -z "$1" ]]; then
        [[ "$anon" =~ ^[23] ]] && { ok "lazylibrarian: its own login is off — the portal guards it"; return 0; }
        wfail "lazylibrarian still asks for a login after it was removed (HTTP $anon) — inspect its config.ini"; return 1
    fi
    with=$(scurl -s -m 10 -o /dev/null -w '%{http_code}' -u "$1:$2" "$(ll_url)/" || true)
    [[ "$anon" == 401 && "$with" =~ ^[23] ]] && { ok "lazylibrarian: its page asks for the arr login ('$1')"; return 0; }
    wfail "lazylibrarian did not take the login written to its config.ini (no login: HTTP $anon, with it: HTTP $with) — inspect: ./mediastack.sh logs lazylibrarian"
    return 1
}

lazylibrarian_wire() { # wire's setup (lib/wire.sh): its API on, its login, its settings — the download client and the hub among them, one write (ll_settings_once)
    hr "wire: LazyLibrarian"
    svc_enabled lazylibrarian || { info "lazylibrarian not enabled — skipped"; wire_halt; return 0; }
    wire_gate lazylibrarian || { wire_halt; return 0; }
    http_ready lazylibrarian "$(ll_url)/" '^([23][0-9][0-9]|401|403)$' || { wire_halt; return 0; }
    local key; key=$(ll_key)
    if [[ -z "$key" ]]; then
        # a fresh LazyLibrarian has its API off and no key; config.ini holds only
        # what differs from its defaults, and is read at start
        w_would "lazylibrarian: switch its API on, with a key of its own" || { wire_halt; return 0; }
        ll_api_enable || { wire_halt; return 0; }
        key=$(ll_key)
    fi
    ok "API key found"
    ll_login || { wire_halt; return 0; }

    # download client: the one the stack uses (DOWNLOAD_CLIENT, as the arrs),
    # books under the label 'books' in /data/torrent/books, picked up there and
    # filed into the media tree's books and audiobooks
    local dl; dl=$(role_pick download-client)
    [[ -n "$dl" ]] || info "lazylibrarian: no download client runs — its folders set, it sends nothing"
    # its drop folder, the media group's (as the recycle bin): made on a real run, drift on a dry one
    if (( WIRE_DRY )); then sudo test -d "$(ll_intake_host)" || w_would "lazylibrarian: make its drop folder $(ll_intake_host)" || true
    else dir_ensure "$(ll_intake_host)" 2775 "" mediacenter; fi
    ll_settings_once
    (( ! WIRE_HALT )) || return 0
    ll_telemetry_said
    ll_source_said
    if [[ -n "$dl" ]]; then ok "lazylibrarian: sends to $dl (label '$LL_LABEL', $LL_SAVE), files into $(ll_dir books) and $(ll_dir audiobooks)"
    else ok "lazylibrarian: files into $(ll_dir books) and $(ll_dir audiobooks)"; fi
    if hub_enabled; then ok "lazylibrarian: tells the hub — grabs and failures to ops, a book filed to the household (its entries mediastack-ops, mediastack-users; Test: its Settings → Notifications)"
    else info "lazylibrarian: no notification hub (apprise) — it tells no one"; fi
    ok "lazylibrarian: its drop folder is $(ll_intake_host) — copy books in, then Import Books (Manage) files them; what it cannot match stays"
    info "indexers arrive automatically from Prowlarr (registered in the prowlarr pass)"
}

# ---- rotate-secrets (lib/rotate.sh) ----
lazylibrarian_secrets() { svc_enabled lazylibrarian && [[ -n "$(ll_key)" ]] && printf 'lazylibrarian API key\t\n'; return 0; }
ll_key_answer() { scurl -sS -m 15 "$(ll_url)/api?apikey=$1&cmd=getVersion" 2>&1; }   # ll_key_answer KEY -> what its API says to KEY (curl's error, when it says nothing)
ll_key_takes() { # ll_key_takes KEY — LazyLibrarian answers KEY as its own (a wrong key gets JSON too: {"Success": false, … 401}, found live)
    jq -e '.Success == true' >/dev/null 2>&1 <<<"$(ll_key_answer "$1" || true)"
}
LL_KEY_WAIT=${LL_KEY_WAIT:-60}
ll_key_wait() { # ll_key_wait KEY — after its restart: its page answering is not yet its API taking KEY (behind a gluetun
    # just started, the matrix, 23 Dec 2026); asked again up to LL_KEY_WAIT s. Its last answer, the key masked, in LL_KEY_SAID
    local t0=$SECONDS n=0 r
    LL_KEY_SAID=""
    while true; do
        n=$((n + 1)); r=$(ll_key_answer "$1" || true)
        if jq -e '.Success == true' >/dev/null 2>&1 <<<"$r"; then
            (( n == 1 )) || info "lazylibrarian took its key after $(( SECONDS - t0 ))s ($n asks)"
            return 0
        fi
        (( SECONDS - t0 < LL_KEY_WAIT )) || break
        sleep 5
    done
    r=${r//"$1"/<key>}; r=$(tr -s '\n\t ' '   ' <<<"$r"); LL_KEY_SAID=${r:0:200}
    return 1
}
lazylibrarian_secret_rotate() { # a new key into config.ini while it is stopped (ll_api_enable); Prowlarr's copy follows at the run's wire
    local old new
    old=$(ll_key); new=$(rotate_hex)
    http_ready lazylibrarian "$(ll_url)/" '^([23][0-9][0-9]|401|403)$' || return 1   # after the restore point's restart: up before it is asked
    rotate_journal_hold "lazylibrarian API key" "$old" "$new"
    if ll_api_enable "$new" >/dev/null && ll_key_takes "$new" && ! ll_key_takes "$old"; then
        ok "lazylibrarian: takes the new key, refuses the old one"; rotate_journal_release; return 0
    fi
    fail "lazylibrarian: the new key is not proven — putting the old one back"
    if ll_api_enable "$old" >/dev/null && ll_key_takes "$old"; then rotate_journal_release; return 1; fi
    fail "lazylibrarian: the old key is not proven either"; return 2
}

lazylibrarian_api_key() { ll_key; }   # credentials' keys for your apps (lib/access.sh)
