#!/usr/bin/env bash
# services/clamav/clamav.sh — the import gate: ClamAV's folder, the gate
# mounted into the apps that import downloads (the overlay) and switched on
# in each (`wire clamav`), its doctor.
# Sourced by the entrypoint; relies on lib/wire.sh, services/_arr/arr.sh,
# services/lazylibrarian/lazylibrarian.sh and the entrypoint's helpers at
# call time.

CLAMAV_IMAGE_UID=100                            # the image's clamav user: clamd runs as it and makes its socket in run/
CLAMAV_GATE_SRC=services/clamav/gate            # the gate's folder in the repo (the overlay's paths are the repo's)
CLAMAV_GATE=/mediastack/gate/import-gate.sh     # the gate, inside each app that imports downloads
CLAMAV_SHARE=/mediastack/clamav                 # CONFIG_ROOT/clamav inside each of them: run/ (the socket), log/ (what the gate refused)
CLAMAV_LOG=log/refused.tsv                      # the gate's log, under CONFIG_ROOT/clamav: time, app, verdict, path, why
CLAMAV_SIGS_MAX_DAYS=3                          # signatures older than this: doctor says freshclam is not reaching its mirrors
CLAMAV_MEM_MIB=1024                             # about what clamd holds with its signatures loaded (958 MiB measured, Dec 2026; one engine: clamd.conf)

clamav_dir() { echo "$(env_get CONFIG_ROOT)/clamav"; }

# ---- before its first start (provision runs <service>_provision) ----
# run/ is where clamd makes its socket, as the image's user; the media group
# may enter it, no one else — the socket itself is open to whoever reaches it
# (clamd.conf). log/ the apps append to, as the media group: its file made
# here, group-writable — made by the first app to refuse something, it took
# that app's umask (644) and the others, other users, could not append (found
# live 2 Dec 2026). The folder itself is not the apps': they could not replace run/.
clamav_provision() {
    local d; d=$(clamav_dir)
    sudo install -d -o root -g mediacenter -m 0755 "$d"
    sudo install -d -o "$CLAMAV_IMAGE_UID" -g mediacenter -m 0750 "$d/run"
    sudo install -d -o root -g mediacenter -m 2770 "$d/log"
    sudo sh -c 'test -e "$1" || : > "$1"; chown root:mediacenter "$1" && chmod 0660 "$1"' _ "$d/$CLAMAV_LOG" </dev/null
}

# ---- configure / enable: what it costs ----
clamav_questions() { # nothing to ask; its memory said before it is on
    local avail
    avail=$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo 2>/dev/null)
    [[ "$avail" =~ ^[0-9]+$ ]] || return 0
    if (( avail < CLAMAV_MEM_MIB + 512 )); then
        warn "ClamAV keeps its signatures in memory: about $CLAMAV_MEM_MIB MiB, and this host has $avail MiB free — it may push other apps into swap"
    else
        info "ClamAV keeps its signatures in memory: about $CLAMAV_MEM_MIB MiB ($avail MiB free here)"
    fi
}

# ---- the apps that import downloads ----
clamav_gate_apps() { arr_instances; if svc_enabled lazylibrarian; then echo lazylibrarian; fi; }
clamav_gate_kind() { # SVC -> what it imports: video (Sonarr, Radarr), audio (Lidarr), books (LazyLibrarian); nothing for another app
    case "$(svc_label "$1" mediastack.arrtype)" in
        sonarr|radarr) echo video ;;
        lidarr)        echo audio ;;
        *)             if [[ "$1" == lazylibrarian ]]; then echo books; fi ;;
    esac
}
clamav_overlay_volumes() { # clamav_overlay_volumes SVC ARRTYPE ",PROFILES," -> its overlay lines: the gate and ClamAV's folder, while ClamAV is on and SVC imports downloads
    [[ "$3" == *",clamav,"* && "$3" == *",$1,"* ]] || return 0
    [[ -n "$2" || "$1" == lazylibrarian ]] || return 0
    # shellcheck disable=SC2016  # ${CONFIG_ROOT}: compose's to fill in, not ours
    printf '    volumes:\n      - ./%s:%s:ro\n      - ${CONFIG_ROOT}/clamav:%s\n' "$CLAMAV_GATE_SRC" "${CLAMAV_GATE%/*}" "$CLAMAV_SHARE"
}
clamav_gate_check() { # SVC -> the gate's own check, inside SVC as its user (wire's proof): its line; rc 1 when it cannot run there
    local uid out
    uid=$(env_get "$(uvar "$1")_UID")
    out=$(sudo docker exec -u "$uid:$(env_get MEDIA_GROUP_GID)" "$(svc_cname "$1")" "$CLAMAV_GATE" --check "$(clamav_gate_kind "$1")" 2>&1) \
        || { oneline "$out"; return 1; }
    oneline "$out"
}

# ---- an arr: Settings → Media Management → Import Using Script ----
clamav_arr_ep() { echo "$(arr_url "$1")/api/$(arr_apiver "$1")/config/mediamanagement"; }
clamav_arr_gate() { # clamav_arr_gate SVC on|off — its imports through the gate, or not; a script of yours is never replaced or cleared
    local s="$1" want="$2" ep key cur use path body out
    key=$(arr_key "$s"); ep=$(clamav_arr_ep "$s")
    cur=$(api GET "$ep" "$key") || { wfail "$s: its media management settings are unreadable — the import gate not checked [$(oneline "$cur")]"; return 0; }
    use=$(jq -r '.useScriptImport' <<<"$cur"); path=$(jq -r '.scriptImportPath // ""' <<<"$cur")
    if [[ "$want" == on ]]; then
        [[ "$use" == true && "$path" == "$CLAMAV_GATE" ]] && { ok "$s: each download checked before it is imported"; return 0; }
        if [[ "$use" == true ]]; then
            wfail "$s imports through a script of yours ($path) — the gate would replace it, so $s's downloads are NOT checked. To use the gate, clear it in $s (Settings → Media Management → Import Using Script), then: ./mediastack.sh wire clamav"
            return 0
        fi
        w_would "$s: check each download before it is imported (the import gate)" || return 0
        body=$(jq -c --arg p "$CLAMAV_GATE" '.useScriptImport = true | .scriptImportPath = $p' <<<"$cur")
    else
        [[ "$path" == "$CLAMAV_GATE" ]] || return 0   # never ours: nothing to take back
        w_would "$s: import without the gate (ClamAV is not enabled)" || return 0
        body=$(jq -c '.useScriptImport = false | .scriptImportPath = ""' <<<"$cur")
    fi
    out=$(api PUT "$ep" "$key" "$body") || { wfail "$s refused its import setting [$(oneline "$out")]"; return 0; }
    cur=$(api GET "$ep" "$key") || { wfail "$s: its media management settings are unreadable after the change [$(oneline "$cur")]"; return 0; }
    if [[ "$want" == on ]]; then
        jq -e --arg p "$CLAMAV_GATE" '.useScriptImport == true and .scriptImportPath == $p' <<<"$cur" >/dev/null \
            && ok "$s: each download checked before it is imported" \
            || wfail "$s answered, but does not import through the gate: $(jq -c '{useScriptImport, scriptImportPath}' <<<"$cur")"
    else
        jq -e '.useScriptImport == false' <<<"$cur" >/dev/null \
            && ok "$s: imports without the gate" \
            || wfail "$s answered, but still imports through the gate — its imports fail while ClamAV is off: clear it in $s (Settings → Media Management → Import Using Script)"
    fi
}
clamav_arr_holds() { # SVC -> rc 0 when its imports go through the gate (doctor)
    local cur
    cur=$(api GET "$(clamav_arr_ep "$1")" "$(arr_key "$1")") || return 1
    jq -e --arg p "$CLAMAV_GATE" '.useScriptImport == true and .scriptImportPath == $p' <<<"$cur" >/dev/null
}

# ---- LazyLibrarian: its external preprocessor (Settings → Processing) ----
# EXT_PREPROCESS in [General] (configdefs.py; IMP_PREPROCESS before its 2023
# config rewrite). It runs it as PROGRAM TYPE FOLDER AUTHOR TITLE after its
# own preprocessing, and a non-zero exit fails that import (postprocess.py,
# read on the test box 2 Dec 2026); its settings page's test button runs it as
# PROGRAM test "". config.ini, written while it is stopped and read back
# (ll_settings_write: its API cannot write a setting safely)
LL_GATE_SECTION=GENERAL
LL_GATE_KEY=ext_preprocess
clamav_ll_gate() { # clamav_ll_gate on|off — LazyLibrarian runs the gate before it imports, or not; a program of yours is never replaced or cleared
    local want="$1" cur spec rc
    cur=$(ll_ini_get "$LL_GATE_SECTION" "$LL_GATE_KEY")
    if [[ "$want" == on ]]; then
        [[ "$cur" == "$CLAMAV_GATE" ]] && { ok "lazylibrarian: each download checked before it is imported"; return 0; }
        if [[ -n "$cur" ]]; then
            wfail "lazylibrarian runs a preprocessor of yours ($cur) — the gate would replace it, so its downloads are NOT checked. To use the gate, clear it in LazyLibrarian (Settings → Processing), then: ./mediastack.sh wire clamav"
            return 0
        fi
        w_would "lazylibrarian: check each download before it is imported (the import gate; LazyLibrarian restarts)" || return 0
    else
        [[ "$cur" == "$CLAMAV_GATE" ]] || return 0   # never ours: nothing to take back
        w_would "lazylibrarian: import without the gate (ClamAV is not enabled; LazyLibrarian restarts)" || return 0
    fi
    spec=$(mktemp); chmod 600 "$spec"
    printf '%s\t%s\t%s\n' "$LL_GATE_SECTION" "$LL_GATE_KEY" "$([[ "$want" == on ]] && echo "$CLAMAV_GATE")" > "$spec"
    ll_settings_write "$spec"; rc=$?
    rm -f "$spec"
    (( rc == 0 )) || return 0   # said why (wfail)
    if [[ "$want" == on ]]; then ok "lazylibrarian: each download checked before it is imported"; else ok "lazylibrarian: imports without the gate"; fi
}
clamav_ll_holds() { [[ "$(ll_ini_get "$LL_GATE_SECTION" "$LL_GATE_KEY")" == "$CLAMAV_GATE" ]]; }

clamav_gate_set() { # clamav_gate_set SVC on|off
    if [[ "$1" == lazylibrarian ]]; then clamav_ll_gate "$2"; else clamav_arr_gate "$1" "$2"; fi
}

# ---- wire clamav ----
clamav_answers() { # clamd answers, waiting out its first signature load (up to 5 minutes)
    sudo docker exec "$(svc_cname clamav)" clamdscan --ping 60:5 >/dev/null 2>&1
}
wire_clamav() {
    hr "wire: the import gate (ClamAV)"
    local s n=0
    if ! svc_enabled clamav; then
        # off: what an earlier wire switched on is switched off — an app
        # pointed at a gate no longer mounted would fail every import
        for s in $(clamav_gate_apps); do relation_connect "$s" virus-scan; done   # none enabled: clamav_virus_scan_disconnect
        info "import gate: off (ClamAV not enabled)"
        return 0
    fi
    wire_gate clamav
    clamav_answers || { wfail "ClamAV does not answer on its socket (it loads its signatures for a minute or two after a start) — inspect: ./mediastack.sh logs clamav"; return 0; }
    for s in $(clamav_gate_apps); do
        n=$((n + 1))
        relation_connect "$s" virus-scan   # clamav_virus_scan_connect, through the relation (lib/roles.sh)
    done
    (( n )) || info "import gate: no app that imports downloads is enabled"
}

clamav_virus_scan_connect() { # PROVIDER CONSUMER — the import gate switched on in the consumer, once proven there: in it and reaching ClamAV, as its own user
    local s=$2 why
    [[ "$(c_state "$(svc_cname "$s")")" == running ]] \
        || { wfail "$s is not running — its downloads are not checked. Once it runs: ./mediastack.sh wire clamav"; return 0; }
    why=$(clamav_gate_check "$s") \
        || { wfail "$s: the gate cannot run in it — $why. ./mediastack.sh up recreates it with the gate mounted; then: ./mediastack.sh wire clamav"; return 0; }
    clamav_gate_set "$s" on
}

clamav_virus_scan_disconnect() { # PROVIDER CONSUMER — the import gate switched off in the consumer (ClamAV gone: a gate no longer mounted would fail every import)
    [[ "$(c_state "$(svc_cname "$2")")" == running ]] || return 0
    clamav_gate_set "$2" off
}

# ---- doctor ----
clamav_sigs_age() { # -> the age of its signatures in days; rc 1 when it does not say (clamd's VERSION: ClamAV 1.5.1/27840/Tue Dec  1 07:54:01 2026)
    local v d
    v=$(sudo docker exec "$(svc_cname clamav)" clamdscan --version 2>/dev/null) || return 1
    d=${v#*/*/}; [[ "$d" != "$v" ]] || return 1
    d=$(date -d "$d" +%s 2>/dev/null) || return 1
    echo $(( (EPOCHSECONDS - d) / 86400 ))
}
clamav_doctor() { # doctor: ClamAV answers with current signatures, each app imports through the gate, what it refused in the last day
    local age s why since lines n ex v
    if ! clamav_answers; then
        d_fail "clamav: does not answer on its socket" "every app's imports wait: the gate cannot check them" "./mediastack.sh logs clamav   # then: ./mediastack.sh up"
        return 0
    fi
    if age=$(clamav_sigs_age); then
        if (( age <= CLAMAV_SIGS_MAX_DAYS )); then ok "clamav: answers, signatures $age day(s) old"
        else d_fail "clamav: its signatures are $age days old" "freshclam is not reaching its mirrors (database.clamav.net): new malware goes unseen" "./mediastack.sh logs clamav   # freshclam's lines say why"; fi
    else
        d_fail "clamav: answers, but does not say how old its signatures are" "a scanner without signatures finds nothing" "./mediastack.sh logs clamav"
    fi
    for s in $(clamav_gate_apps); do
        [[ "$(c_state "$(svc_cname "$s")")" == running ]] || continue
        if [[ "$s" == lazylibrarian ]]; then clamav_ll_holds; else clamav_arr_holds "$s"; fi \
            || { d_fail "$s: imports without the gate" "its downloads enter the library unchecked" "./mediastack.sh wire clamav"; continue; }
        why=$(clamav_gate_check "$s") \
            || { d_fail "$s: the gate cannot run in it — $why" "its imports fail, every one: the gate answers 'not checked'" "./mediastack.sh up   # then: ./mediastack.sh wire clamav"; continue; }
        ok "$s: each download checked before it is imported"
    done
    since=$(date -u -d '24 hours ago' +%Y-%m-%dT%H:%M:%SZ)
    lines=$(sudo awk -F'\t' -v s="$since" '$1 >= s' "$(clamav_dir)/$CLAMAV_LOG" 2>/dev/null || true)   # no log yet: nothing refused
    for v in refused unchecked; do
        n=$(awk -F'\t' -v v="$v" '$3 == v' <<<"$lines" | grep -c . || true)
        (( n )) || continue
        ex=$(awk -F'\t' -v v="$v" '$3 == v { print $2 ": " $4 " (" $5 ")" }' <<<"$lines" | tail -3 | paste -sd'|' | sed 's/|/; /g')
        if [[ "$v" == refused ]]; then
            d_fail "import gate: refused $n download(s) in the last day — $ex" \
                "not what they claimed, or ClamAV found something: they stay in the download client, out of the library" \
                "remove them from the download client, and blocklist the release in its app (its queue). The log: $(clamav_dir)/$CLAMAV_LOG"
        else
            d_fail "import gate: could not check $n download(s) in the last day — $ex" \
                "ClamAV did not answer, or a check could not run: they wait, unimported" \
                "./mediastack.sh doctor once ClamAV answers, then import them again from the app's queue (Manual Import)"
        fi
    done
    return 0
}
