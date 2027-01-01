#!/usr/bin/env bash
# services/apprise/hub.sh — the notification hub's interface, as Apprise
# provides it. lib/notify.sh (streams, routing, the `notify` verb, doctor) and
# the apps that check for the hub call only these; everything that speaks
# Apprise's HTTP API is here. A second provider defines the same names.
#
#   HUB_SVC                         the service that is the hub
#   hub_enabled / hub_running       enabled in .env / its container is running
#   hub_local_url                   the script's own address for it (127.0.0.1, its host port)
#   hub_configured                  rc 0 when a configuration is stored (quiet: never dies)
#   hub_send TAG TITLE BODY TYPE    -> "code<TAB>body" of its answer; rc 1 when unreachable
#   hub_outcome CODE BODY           -> "" when delivered, else why not (for people)
#   hub_cfg_get                     the stored configuration text (empty when none)
#   hub_cfg_put TEXT                store it (empty: remove the configuration), each keyed app's copy with it
#   hub_key [SVC]                   the configuration's key: mediastack's own, or SVC's (hub_keyed SVC)
#   hub_keys_sync TEXT [check]      each keyed app's copy made current -> the apps changed (check: named, nothing written)
#   hub_keyed SVC / hub_key_ready SVC  rc 0: SVC posts under a key of its own / its copy is stored
#   hub_notify_url                  where an app on the stack network posts a message (its address follows the VPN)
#   hub_apprise_url STREAM          the hub's own Apprise URL for a stream, for an app that speaks Apprise itself
#   hub_apprise_ours URL            rc 0 when URL is one hub_apprise_url wrote (any address)
#   hub_stateless_url               the hub's plain /notify, for an app that posts its own URL list
#   hub_failed_sends HOURS          the sends it could not deliver in that time, by anyone: "addr<TAB>tags<TAB>when" per send
#
#   hub_templates_sync              mediastack's Discord templates where the hub reads them (before storing a configuration that names them)
#
# The configuration is Apprise's YAML (lib/notify.sh writes it; a text-format
# one is read and converted). A Discord URL in it names a template of
# mediastack's (services/apprise/discord/), copied into the hub's own folder:
# the hub reads it there, at /config/$HUB_TEMPLATES_DIR. The apps' own hub entries (the arrs, Prowlarr, Seerr,
# Cleanuparr) stay with their wire code: a notification-hub role waits for a
# second provider (docs/roadmap.md).
# Sourced by the entrypoint; relies on lib/common.sh and the svc helpers at call time.

HUB_SVC=apprise
HUB_KEY=mediastack   # the configuration's key in Apprise (every URL mediastack stores is under it)
# An app whose messages say nothing of who sent them posts under a key of its
# own, mediastack-<svc>: a copy of the configuration with its name added to
# every card's footer ("media01 · ops · radarr"). The arrs and Prowlarr send a
# fixed title and the message alone (Servarr's Apprise.cs: title, body, type,
# tag) — five "Health Check Failure" cards after a reboot named no app (seen 1
# Jan 2027). The copies are mediastack's: written from the configuration on
# every change to it, never edited; an app no longer keyed loses its copy.
hub_key() { echo "$HUB_KEY${1:+-$1}"; }   # hub_key [SVC] -> the key SVC posts under (none: mediastack's own)
hub_keyed() { [[ "$1" == prowlarr ]] || arr_known "$(svc_label "$1" mediastack.arrtype)"; }   # hub_keyed SVC — rc 0 when it posts under a key of its own
HUB_TEMPLATES_DIR=mediastack-templates   # under its /config: mediastack's Discord templates

hub_enabled() { svc_enabled "$HUB_SVC"; }
hub_running() { [[ "$(c_state "$(svc_cname "$HUB_SVC")")" == running ]]; }
hub_local_url() { svc_local_url "$HUB_SVC"; }

hub_notify_url() { echo "http://$(svc_addr "$HUB_SVC")/notify/$HUB_KEY"; }
# An app that speaks Apprise itself (LazyLibrarian, Bazarr, Audiobookshelf) sends to an Apprise URL:
# the hub's own (apprise://, its key, the stream's tag). The message comes back through the hub once
# and goes out on that stream's URLs, so no stream's URL is ever copied into an app and `notify set`
# reaches them all. One hop: the hub's apprise:// client counts it (X-Apprise-Recursion-Count,
# apprise_api.py, read live 6 Dec 2026).
hub_apprise_url() { echo "apprise://$(svc_addr "$HUB_SVC")/$HUB_KEY?tags=$1"; }   # hub_apprise_url STREAM
hub_apprise_ours() { [[ "$1" =~ ^apprise://[^/]+/${HUB_KEY}\?tags=(ops|users)$ ]]; }   # an Apprise URL mediastack wrote (any address: the hub's moves with the VPN)
hub_stateless_url() { echo "http://$(svc_addr "$HUB_SVC")/notify"; }   # where an app posts its own URL list (Audiobookshelf)

# ---- its configuration: a file mediastack writes, never its API (Dec 2026) ----
# The hub runs locked (APPRISE_CONFIG_LOCK, compose.yml): its API stores, shows
# and deletes no configuration, for anyone (403), and sending works as before.
# Unlocked, any app that could reach it could read every stream's webhook URLs
# and change where ops alerts go. mediastack, which owns the files, keeps the
# configuration in the hub's folder, one file per key (APPRISE_STATEFUL_MODE=
# simple): <key>.yml (YAML) or <key>.cfg (Apprise's text format), read on every
# send — an edit counts at once (each proven on v2.2.0, 6 Dec 2026).
hub_cfg_dir() { echo "$(env_get CONFIG_ROOT)/$HUB_SVC"; }
hub_cfg_file() { # -> the file holding the configuration ("" when none)
    local e
    for e in yml cfg; do sudo test -s "$(hub_cfg_dir)/$HUB_KEY.$e" && { echo "$(hub_cfg_dir)/$HUB_KEY.$e"; return 0; }; done
    return 0
}
hub_configured() { hub_enabled && [[ -n "$(hub_cfg_file)" ]]; }
hub_key_ready() { local e; for e in yml cfg; do sudo test -s "$(hub_cfg_dir)/$(hub_key "$1").$e" && return 0; done; return 1; }   # hub_key_ready SVC — rc 0 when its copy is stored

hub_send() { # hub_send TAG TITLE BODY TYPE -> "code<TAB>body" of the hub's answer; rc 1 when unreachable
    local out
    out=$(scurl -sS -m 10 -X POST -H "Content-Type: application/json" \
          -d "$(jq -cn --arg t "$2" --arg b "$3" --arg g "$1" --arg y "$4" \
                '{title:$t,body:$b,tag:$g,type:$y,format:"markdown"}')" \
          -w $'\n%{http_code}' "$(hub_local_url)/notify/$HUB_KEY" 2>&1) || { printf '000\t%s\n' "$(oneline "$out")"; return 1; }
    printf '%s\t%s\n' "${out##*$'\n'}" "$(oneline "${out%$'\n'*}")"
}

hub_outcome() { # hub_outcome CODE BODY -> "" when delivered, else why not (for people)
    case "$1" in
        200) ;;
        204) echo "nothing is set up for this stream (no URL carries its tag): ./mediastack.sh notify set <stream>" ;;
        000) echo "the hub is unreachable: $2" ;;
        *)   echo "the hub answered HTTP $1${2:+: $2}" ;;
    esac
}

hub_cfg_get() { # the hub's stored configuration text (empty when none); rc 1, the reason in its place, when unreadable
    local f out
    f=$(hub_cfg_file); [[ -n "$f" ]] || return 0
    out=$(sudo cat "$f" 2>&1) || { echo "the hub's configuration $f is unreadable: $(oneline "$out")"; return 1; }
    printf '%s\n' "$out"
}

hub_templates_sync() { # the templates in the repo, copied into the hub's config folder when they differ (owned by its user, read-only to it)
    local src="$SCRIPT_DIR/services/apprise/discord" dst f
    dst="$(env_get CONFIG_ROOT)/$HUB_SVC/$HUB_TEMPLATES_DIR"
    dir_ensure "$dst" 755 "$(env_get APPRISE_UID)" "$(env_get MEDIA_GROUP_GID)"
    for f in "$src"/*.json; do
        sudo cmp -s "$f" "$dst/$(basename "$f")" 2>/dev/null && continue
        sudo install -m 644 -o "$(env_get APPRISE_UID)" -g "$(env_get MEDIA_GROUP_GID)" "$f" "$dst/$(basename "$f")"
    done
}
hub_cfg_text_ok() { # TEXT -> 0 when it is text (a control character other than tab or line ends: not a configuration)
    ! LC_ALL=C grep -q $'[\x01-\x08\x0b\x0c\x0e-\x1f\x7f]' <<<"$1"
}
hub_cfg_empty() { [[ -z "$(grep -v '^[[:space:]]*$' <<<"$1" || true)" ]]; }   # hub_cfg_empty TEXT — rc 0 when nothing is left to store
hub_cfg_ext() { if grep -qE '^(version|urls):' <<<"$1"; then echo yml; else echo cfg; fi; }   # hub_cfg_ext TEXT -> yml (YAML) or cfg (Apprise's text format)
hub_cfg_write() { # hub_cfg_write KEY TEXT — TEXT as KEY's file, the other format's removed; dies when it cannot be written
    local dir ext other tmp
    dir=$(hub_cfg_dir); ext=$(hub_cfg_ext "$2"); other=yml; [[ "$ext" == cfg ]] || other=cfg
    dir_ensure "$dir" 755 "$(env_get APPRISE_UID)" "$(env_get MEDIA_GROUP_GID)"
    # the hub's user alone reads it: every stream's webhook URLs are in it
    tmp=$(mktemp); chmod 600 "$tmp"; printf '%s\n' "$2" > "$tmp"
    sudo install -m 600 -o "$(env_get APPRISE_UID)" -g "$(env_get MEDIA_GROUP_GID)" "$tmp" "$dir/$1.$ext" \
        || { rm -f "$tmp"; die "the hub's configuration could not be written to $dir/$1.$ext"; }
    rm -f "$tmp"; sudo rm -f "$dir/$1.$other"
}
hub_cfg_put() { # hub_cfg_put TEXT — store it, YAML or Apprise's text format (empty: remove the configuration), and each keyed app's copy of it
    # what is not text is never stored, and never taken for "empty" either: an
    # unreadable configuration once became a removal (found live, 6 Dec 2026)
    hub_cfg_text_ok "$1" || die "the hub's configuration given is not text — nothing stored, nothing removed"
    if hub_cfg_empty "$1"; then   # nothing left to store
        sudo rm -f "$(hub_cfg_dir)/$HUB_KEY.yml" "$(hub_cfg_dir)/$HUB_KEY.cfg"
    else
        [[ "$(hub_cfg_ext "$1")" != yml ]] || hub_templates_sync   # what it names must be there first
        hub_cfg_write "$HUB_KEY" "$1"
    fi
    hub_keys_sync "$1" >/dev/null
}
hub_key_cfg() { # hub_key_cfg TEXT SVC -> SVC's copy: every card's footer (a Discord URL's :footer=, URL-encoded) with " · SVC" added
    local add; add=$(jq -rn --arg s " · $2" '$s | @uri')
    sed -E "s/(:footer=[A-Za-z0-9%._~-]*)/\1$add/g" <<<"$1"
}
hub_keys_sync() { # hub_keys_sync TEXT [check] — each enabled keyed app's copy of TEXT current, any other app's copy removed -> the apps changed, space-separated ("" when none); check: named, nothing written
    local dir s f want have keep=" " out=""
    dir=$(hub_cfg_dir)
    if ! hub_cfg_empty "$1"; then
        for s in $(svc_enabled_managed); do
            hub_keyed "$s" || continue
            keep+="$s "
            want=$(hub_key_cfg "$1" "$s"); f="$dir/$(hub_key "$s").$(hub_cfg_ext "$1")"
            have=$(sudo cat "$f" 2>/dev/null || true)
            [[ "$have" != "$want" ]] || continue
            out+="${out:+ }$s"
            [[ "${2:-}" == check ]] || hub_cfg_write "$(hub_key "$s")" "$want"
        done
    fi
    # the copies of apps no longer enabled or keyed (and every copy when nothing is stored)
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        s=${f##*/}; s=${s%.*}; s=${s#"$HUB_KEY"-}
        [[ "$keep" != *" $s "* ]] || continue
        [[ " $out " == *" $s "* ]] || out+="${out:+ }$s"
        [[ "${2:-}" == check ]] || sudo rm -f "$f"
    done < <(sudo find "$dir" -maxdepth 1 -type f \( -name "$HUB_KEY-*.yml" -o -name "$HUB_KEY-*.cfg" \) 2>/dev/null | sort || true)
    echo "$out"
}
hub_store_read() { # FILE -> the configuration a hash-store file holds, as text; rc 1, the reason in its place, when it holds none
    # The hash store compresses every configuration with gzip whatever its
    # name says, .yaml or .text (api/utils.py: gzip.open; read live, 6 Dec
    # 2026 — read as text, it was binary and became "nothing", then a removal)
    local tmp out
    tmp=$(mktemp); chmod 600 "$tmp"
    # shellcheck disable=SC2024  # sudo reads the hub's file; the copy is ours, written as us
    if sudo gzip -t "$1" 2>/dev/null; then sudo gzip -dc "$1" > "$tmp" 2>/dev/null || { rm -f "$tmp"; echo "$1 does not decompress"; return 1; }
    else sudo cat "$1" > "$tmp" || { rm -f "$tmp"; echo "$1 is unreadable"; return 1; }; fi
    # a NUL, or another control character: binary, not a configuration
    if [[ "$(tr -d '\000' < "$tmp" | wc -c)" != "$(wc -c < "$tmp")" ]]; then rm -f "$tmp"; echo "$1 is not text"; return 1; fi
    out=$(cat "$tmp"); rm -f "$tmp"
    hub_cfg_text_ok "$out" && [[ -n "${out//[[:space:]]/}" ]] || { echo "$1 is not text, or empty"; return 1; }
    printf '%s\n' "$out"
}
hub_cfg_adopt() { # an install from before the lock: the configuration the hub's API kept (its hash store) becomes the file, once
    # Its hash store: <2 hex>/<54 hex>.yaml or .text under the hub's folder,
    # gzip inside (seen live, 6 Dec 2026). Copied, not moved: a rollback to an
    # older version finds its store as it was. Ours is the one with
    # mediastack's markers, or the only one there is.
    local dir found f pick="" text
    dir=$(hub_cfg_dir)
    [[ -z "$(hub_cfg_file)" ]] || return 0
    found=$(sudo find "$dir" -mindepth 2 -maxdepth 2 -regextype posix-extended -regex "$dir/[0-9a-f]{2}/[0-9a-f]{54}\.(yaml|text)" 2>/dev/null || true)
    [[ -n "$found" ]] || return 0
    if [[ "$(wc -l <<<"$found")" == 1 ]]; then pick=$found
    else
        for f in $found; do grep -qxF -- "$NOTIFY_MARK_BEGIN" <<<"$(hub_store_read "$f" 2>/dev/null)" && pick+="${pick:+ }$f"; done
        [[ -n "$pick" && "$pick" != *" "* ]] || die "the notification hub keeps several configurations ($(tr '\n' ' ' <<<"$found")) and none, or more than one, is mediastack's — copy yours to $dir/$HUB_KEY.yml (YAML) or $dir/$HUB_KEY.cfg (text), owned by APPRISE_UID, mode 600, then: ./mediastack.sh up"
    fi
    text=$(hub_store_read "$pick") || die "the notification hub's configuration could not be read: $text — nothing changed. Its store stays as it was; a restore point holds it too"
    hub_cfg_put "$text"
    [[ -n "$(hub_cfg_file)" && "$(hub_cfg_get)" == "$text" ]] \
        || die "the notification hub's configuration did not read back from $(hub_cfg_dir)/$HUB_KEY.* — its store ($pick) stays as it was"
    ok "notifications: the hub's configuration is now the file $(hub_cfg_file) (its API is locked from now on)"
}

hub_failed_sends() { # hub_failed_sends HOURS -> "addr<TAB>tags<TAB>when" per send the hub could not deliver (its log: the apps' sends and the script's; when: Docker's UTC stamp); rc 1 + why when unreadable
    # Apprise logs the sender's address and the tags (apprise-api 2.1, checked
    # live Nov 2026): "NOTIFY - <addr> - One or more notifications not sent
    # (Tags: <t>) using KEY: <k>" (424: no URL carries the tag, or every URL
    # failed), "NOTIFY - <addr> - Notification delivery failed…" (an error).
    # When is Docker's stamp on the line, not Apprise's own (its clock is the
    # container's zone). The log is only as long as Docker keeps it
    # (LOG_MAX_SIZE x LOG_MAX_FILE).
    local out
    out=$(sudo docker logs -t --since "${1}h" "$(svc_cname "$HUB_SVC")" 2>&1) || { echo "its log is unreadable: $(oneline "$out")"; return 1; }
    sed -nE "s/^([0-9T:.-]+Z) .*NOTIFY - ([0-9a-fA-F.:]+) - One or more notifications not sent( \(Tags: ([^)]*)\))? using KEY: $HUB_KEY.*/\2\t\4\t\1/p
             s/^([0-9T:.-]+Z) .*NOTIFY - ([0-9a-fA-F.:]+) - Notification delivery failed using KEY: $HUB_KEY.*/\2\t(an error)\t\1/p" <<<"$out"
}
