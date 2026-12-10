#!/usr/bin/env bash
# lib/newservice.sh — `new-service`: a service of yours, made from questions,
# from the compose example in an app's docs (--from), or unattended
# (--answers) — written as a folder, custom/services/<name>/ (compose.yml,
# env.tsv, README.md, icon.png), on the stack's contract, then enabled and
# started. The design: docs/design-new-service.md. The translation of a
# compose example: lib/composeimport.sh. Sourced by the entrypoint.
#
# Every answer goes through ns_ask: the answers file first (--answers, its
# keys: docs/your-own-app.md), else a question at the terminal, else — no
# terminal, no answer — a stop naming the key. One answer, one check.

declare -A NS=()          # the answers: image port audience signin header vpn extra config config_target cache transcode kinds media data data_kinds downloads downloads_target folders socket identity uid desc icon guide guide_signin errors
declare -A NSA=()         # the answers file's keys (--answers)
NS_ENV=()                 # its environment, in order: KEY<TAB>VALUE (VALUE as compose reads it)
NS_SET=()                 # its settings (env.tsv rows): KEY, type, default, what it is — joined by \x1f (a default may be empty)
declare -A NS_VAL=()      # a setting's value for .env
NS_KEEP=()                # compose fields kept as they are, from --from: FIELD<TAB>JSON
NS_MEMBERS=()             # the other containers of an example, as JSON (lib/composeimport.sh)
NS_ANSWERS=0              # 1: unattended (--answers): a key left out takes its question's default, one with none stops
NS_SAID=()                # what the README records: replaced, refused, mapped, to set in the app by hand
NS_RESERVED=" custom local services lib scripts docs all none stack mediastack gluetun traefik authentik "

ns_answers_load() { # ns_answers_load FILE — KEY=value lines, # comments; quotes around a value taken off
    local l k v n=0
    [[ -f "$1" ]] || die "new-service: the answers file '$1' is not there"
    while IFS= read -r l || [[ -n "$l" ]]; do
        n=$((n + 1)); l=${l%$'\r'}
        [[ -z "${l//[[:space:]]/}" || "$l" =~ ^[[:space:]]*# ]] && continue
        [[ "$l" =~ ^[[:space:]]*([A-Za-z0-9_./-]+)[[:space:]]*=(.*)$ ]] || die "new-service: $1:$n is no KEY=value line: $l"
        k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}
        v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
        [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]] && v=${BASH_REMATCH[1]}
        NSA[$k]=$v
    done < "$1"
}

ns_ask() { # ns_ask KEY CHECK "prompt" "default" "what it must be" -> REPLY_VAL: the answers file's, else asked until CHECK passes
    # CHECK is a function, with arguments of its own ahead of the answer ("ns_one_of 80 81"): split on purpose
    # shellcheck disable=SC2086
    local key=$1 check=$2 q=$3 def=$4 want=$5
    if [[ -n "${NSA[$key]+x}" ]]; then
        REPLY_VAL=${NSA[$key]}
        [[ -z "$REPLY_VAL" && -n "$def" ]] && REPLY_VAL=$def
        $check "$REPLY_VAL" || die "new-service: the answers file's $key=$REPLY_VAL — want $want"
        return 0
    fi
    if (( NS_ANSWERS )) && [[ -n "$def" ]]; then   # an answers file leaves out what it takes as the default: said, never silent
        REPLY_VAL=$def
        $check "$REPLY_VAL" || die "new-service: $key's default '$def' is not $want — add $key=… to the answers file"
        info "$key=$def (not in the answers file: its default)"
        return 0
    fi
    [[ -t 0 ]] && (( ! NS_ANSWERS )) || die "new-service: no answer for '$key' ($q) — add $key=… to the answers file, or run it at a terminal"
    while true; do
        ask REPLY_VAL "$q" "$def"
        $check "$REPLY_VAL" && return 0
        fail "'$REPLY_VAL' is not $want."
    done
}
ns_yes() { # ns_yes KEY "question" y|n -> rc 0 for yes: the answers file's (yes/no/y/n/true/false), else asked
    local key=$1 q=$2 def=$3 v
    if [[ -n "${NSA[$key]+x}" ]]; then
        v=${NSA[$key],,}; [[ -n "$v" ]] || v=$def
        case "$v" in y|yes|true) return 0 ;; n|no|false) return 1 ;; *) die "new-service: the answers file's $key=${NSA[$key]} — want yes or no" ;; esac
    fi
    if (( NS_ANSWERS )); then info "$key=$( [[ "$def" == y ]] && echo yes || echo no) (not in the answers file: its default)"; [[ "$def" == y ]]; return; fi
    [[ -t 0 ]] || die "new-service: no answer for '$key' ($q) — add $key=yes|no to the answers file, or run it at a terminal"
    if [[ "$def" == y ]]; then confirm_yes "$q"; else confirm "$q"; fi
}

# the checks an answer passes
ns_any() { [[ "$1" != *$'\n'* ]]; }
ns_nonempty() { [[ -n "$1" && "$1" != *$'\n'* ]]; }
ns_image() { [[ "$1" =~ ^[a-z0-9][a-z0-9._/:@-]*$ && "$1" != *CHANGEME* ]]; }
ns_port() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= 65535 )); }
ns_port_or_none() { [[ -z "$1" ]] || ns_port "$1"; }
ns_audience() { [[ "$1" =~ ^(household|admins|nobody)$ ]]; }
ns_signin() { [[ "$1" =~ ^(own|portal|header|login)$ ]]; }
ns_header() { label_value_ok header "$1"; }
ns_ports() { [[ -z "$1" ]] || label_value_ok ports "$1"; }
ns_identity() { [[ "$1" =~ ^(puid|user|none)$ ]]; }
ns_uid() { [[ "$1" == generated ]] || { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1000 && $1 <= 60000 )) && uid_free "$1"; }; }
ns_kinds() { [[ -z "$1" ]] && return 0; local e; for e in $1; do [[ -n "$(kind_field "${e%%:*}" 1)" ]] || return 1; done; label_value_ok kinds "$1"; }
ns_category() { [[ -z "$1" || "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]]; }
ns_folders() { # "HOST:/target[:ro|:rw] …" — each host folder existing, not a system folder, not the stack's
    [[ -z "$1" ]] && return 0
    local e h t r
    for e in $1; do
        IFS=: read -r h t r <<<"$e"
        [[ "$h" == /* && "$t" == /* && ( -z "$r" || "$r" == ro || "$r" == rw ) ]] || return 1
        ns_host_folder_problem "$h" >/dev/null && return 1
    done
    return 0
}
ns_host_folder_problem() { # ns_host_folder_problem PATH -> why it cannot be a folder of yours (rc 0), nothing when it can (rc 1)
    local p r
    [[ -n "$1" ]] || { echo "no folder named"; return 0; }
    p=$(realpath -m "$1")
    case "$p" in
        /|/etc|/etc/*|/boot|/boot/*|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/root|/root/*|/var/lib/docker|/var/lib/docker/*|/usr|/usr/*|/bin|/sbin|/lib|/lib/*)
            echo "$p is a system folder — never an app's"; return 0 ;;
    esac
    for r in "${ROOTS[@]}"; do
        r=$(env_get "$r"); [[ -n "$r" ]] || continue; r=$(realpath -m "$r")
        if [[ "$p" == "$r" || "$p" == "$r"/* || "$r" == "$p"/* ]]; then echo "$p overlaps one of the stack's folders ($r) — use the question for that root instead"; return 0; fi
    done
    sudo test -d "$p" || { echo "$p is not there — make it (or mount its drive) first: a folder that is missing is never made, it would be on the system disk"; return 0; }
    return 1
}

cmd_new_service() {
    local name="" from="" answers=""
    while (( $# )); do
        case "$1" in
            --from) from=${2:?usage: new-service <name> [--from <compose file>] [--answers <file>]}; shift 2 ;;
            --answers) answers=${2:?usage: new-service <name> [--from <compose file>] [--answers <file>]}; shift 2 ;;
            -*) die "new-service: unknown option $1 — usage: new-service <name> [--from <compose file>] [--answers <file>]" ;;
            *) [[ -z "$name" ]] || die "new-service: one name"; name=$1; shift ;;
        esac
    done
    [[ -n "$name" ]] || die "usage: new-service <name> [--from <compose file>] [--answers <file>]"
    [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || die "Service names: lowercase letters, digits, dashes (up to 31)."
    [[ "$NS_RESERVED" != *" $name "* ]] || die "'$name' is reserved by the stack — pick another name."
    [[ -n "$answers" || -t 0 ]] || die "new-service asks questions — run it at a terminal, or give it --answers <file>."
    load_env; need_cmd jq; need_cmd docker
    svc_exists "$name" && die "A service '$name' already exists in the rendered stack."
    local dir="$USER_SERVICES_DIR/$name"
    [[ ! -e "$dir" && ! -e "$DROPIN_DIR/$name.yml" ]] || die "$( [[ -e "$dir" ]] && echo "$dir" || echo "$DROPIN_DIR/$name.yml") already exists — pick another name, or remove it first."
    NS=(); NSA=(); NS_ENV=(); NS_SET=(); NS_VAL=(); NS_KEEP=(); NS_MEMBERS=(); NS_SAID=(); NS_VOLS=(); NS_TMPFS=()
    NS_ANSWERS=0; [[ -z "$answers" ]] || { ns_answers_load "$answers"; NS_ANSWERS=1; }
    local stem; stem=$(uvar "$name")

    ns_explain "New service: $name" \
"Before the questions, have at hand (docs/your-own-app.md has the whole list):
  the app's docs — the port it listens on, whether it takes PUID/PGID, and
  whether its settings mention reverse-proxy or header authentication;
  any folder of yours it needs, made (and its drive mounted) — never made here;
  the kinds of media it reads or writes; who will use it.
It becomes custom/services/$name/ — plain compose, yours to edit."

    if [[ -n "$from" ]]; then ns_import "$name" "$from"; fi   # lib/composeimport.sh: fills what the example says
    ns_questions "$name" "$stem"
    ns_write "$name" "$stem" "$dir"
    ns_apply "$name" "$stem" "$dir"
}

ns_questions() { # what the example did not say, asked (or answered from the file)
    local name=$1 stem=$2
    # --- the image and its web port
    if [[ -z "${NS[image]:-}" ]]; then
        while true; do
            ns_ask image ns_image "Docker image (repository:tag)" "" "an image name (no placeholder)"; NS[image]=$REPLY_VAL
            sudo docker manifest inspect "${NS[image]}" >/dev/null 2>&1 && { ok "image found in its registry"; break; }
            warn "could not verify '${NS[image]}' in its registry (typo? private image? offline?)"
            ns_yes image_unverified "Use it anyway?" n && break
            (( ! NS_ANSWERS )) || die "new-service: the image '${NS[image]}' could not be verified — fix image=, or add image_unverified=yes for a private one"
            unset 'NSA[image]'
        done
    fi
    ns_ask desc ns_nonempty "One-line description (status, configure)" "${NS[desc]:-$name}" "one line"; NS[desc]=$REPLY_VAL
    # --- who opens it
    ns_explain "Who opens it" \
"  household  the people you share the stack with: a card on the portal's Media shelf
  admins     you and the other admins: a card with the Admin tools
  nobody     nothing opens it directly (a helper of another app): no address, no card"
    ns_ask audience ns_audience "Who opens it (household/admins/nobody)" "${NS[audience]:-admins}" "household, admins or nobody"; NS[audience]=$REPLY_VAL
    if [[ -z "${NS[port]:-}" ]]; then
        ns_ask port ns_port "The port its web page (or, for a helper, the port other apps use) listens on INSIDE the container" "" "a port, 1-65535"; NS[port]=$REPLY_VAL
    fi
    if [[ "${NS[audience]}" != nobody ]]; then
        ns_explain "How sign-in works" \
"  own     the portal first, then its own login (an app with a login: the default)
  portal  the portal only — it has no login of its own; its LAN port closes
  header  the portal, then your username passed in a header the app trusts —
          for apps whose settings offer reverse-proxy or header authentication;
          its LAN port closes, and a client's own copy of the header is removed
  login   the portal, then Traefik signs in with one stored account (an app
          with a single fixed login); the login is kept in .env"
        ns_ask signin ns_signin "How sign-in works (own/portal/header/login)" "${NS[signin]:-own}" "own, portal, header or login"; NS[signin]=$REPLY_VAL
        if [[ "${NS[signin]}" == header ]]; then
            ns_ask header ns_header "The header it reads the username from (its settings say)" "${NS[header]:-Remote-User}" "a header name"; NS[header]=$REPLY_VAL
            NS_SAID+=("To set in the app: its reverse-proxy / header authentication on, reading the header ${NS[header]}.")
        fi
        if [[ "${NS[signin]}" == login ]]; then
            ns_ask login_user ns_nonempty "Its login's username" "${NS[login_user]:-admin}" "a username"
            ns_setting "${stem}_LOGIN_USER" text "its username, which Traefik signs in with past the portal" "$REPLY_VAL"
            ns_setting_secret "${stem}_LOGIN_PASSWORD" "its password, which Traefik signs in with past the portal" login_password
            NS_SAID+=("To set in the app: its login is ${stem}_LOGIN_USER / ${stem}_LOGIN_PASSWORD (./mediastack.sh credentials $name).")
        fi
    fi
    # --- the VPN
    ns_explain "VPN" \
"Apps that FETCH content (downloaders, indexers) run behind the VPN; apps that
SERVE your media to you run outside it — the tunnel adds latency and gains them
nothing. Flip it any time: ./mediastack.sh vpn $name on|off"
    if ns_yes vpn "Route $name through the VPN?" "$( [[ "${NS[vpn]:-}" == true ]] && echo y || echo n )"; then NS[vpn]=true; else NS[vpn]=false; fi
    # --- other ports
    if [[ -z "${NS[extra]+x}" ]]; then
        ns_ask ports ns_ports "Other ports it needs, with their protocol (e.g. 7359/udp 6881/tcp; Enter = none)" "" "ports like 7359/udp, space-separated"; NS[extra]=$REPLY_VAL
    fi
    if [[ -n "${NS[extra]}" && "${NS[vpn]}" == true ]]; then   # proven on the test box: behind the VPN a UDP reply leaves by the tunnel; a TCP one comes back
        vpn_extra_split "${NS[extra]}"
        if [[ -n "$EXTRA_UDP" ]]; then
            warn "behind the VPN, its UDP ports ($EXTRA_UDP) are not published: a UDP reply leaves by the tunnel, so nothing on your LAN would get an answer${EXTRA_TCP:+ (its TCP ones, $EXTRA_TCP, are)}. They open when it is off the VPN: ./mediastack.sh vpn $name off"
            NS_SAID+=("Behind the VPN its UDP ports ($EXTRA_UDP) are not published — a UDP reply leaves by the tunnel. Off the VPN they open on the LAN.")
        fi
    fi
    # --- folders
    ns_folders_ask "$name"
    # --- its identity
    if [[ -z "${NS[identity]:-}" ]]; then
        ns_explain "Its own user" \
"Every service runs as its own user (a number in the 13000s) in the media group.
How the image takes it — its docs (or Dockerfile) say:
  puid  it switches user itself when PUID/PGID are set (linuxserver.io, hotio, most arrs)
  user  it runs as whoever starts it (most official images): its files must land in its folders
  none  it must run as root or as a fixed user of its own (nginx-style images)
A wrong answer is silent — the app just runs as root; doctor catches it."
        ns_ask identity ns_identity "How the image takes its user (puid/user/none)" puid "puid, user or none"; NS[identity]=$REPLY_VAL
    fi
    if [[ "${NS[identity]}" != none ]]; then
        ns_ask uid ns_uid "Its user's id (generated = the next free one in the stack's range)" generated "generated, or a free id from 1000 up"; NS[uid]=$REPLY_VAL
    fi
    # --- settings it needs beyond the example's
    ns_settings_ask "$stem"
    # --- extras
    if ns_yes extras "Add the extras (an icon, its Getting started entry, its log levels)?" n; then ns_extras_ask "$name"; fi
}

ns_folders_ask() {
    local name=$1
    [[ -n "${NS[kinds]+x}" ]] || ns_explain "Folders" \
"config      its settings and database: CONFIG_ROOT/$name, backed up
cache       what it can rebuild: CACHE_ROOT/$name, never backed up
kinds       the kinds of media it reads or writes, each where it looks (comics:/comics:ro)
media       all of the media, read-only, at /media (a player of everything)
data        the whole data root at /data, one mount (an importer: hardlinks, instant moves)
downloads   a download folder, torrent/<category>
folders     folders of yours on this host (/srv/scans:/scans:rw) — made by you first"
    if [[ -z "${NS[config]+x}" ]]; then
        if ns_yes config "Does it keep settings in a config folder?" y; then
            NS[config]=true
            ns_ask config_target ns_folder_target "Where it keeps them inside the container" /config "a path from /"; NS[config_target]=$REPLY_VAL
        else NS[config]=false; fi
    fi
    if [[ "${NS[config]}" == true ]] && [[ "$(fstype_of "$(env_get CONFIG_ROOT)")" =~ ^(nfs|nfs4|cifs|smb3)$ ]]; then
        warn "CONFIG_ROOT is on a network share: apps keep databases there (SQLite), which corrupt over NFS/SMB — their locking is unreliable. Keep CONFIG_ROOT on a local disk (./mediastack.sh configure)."
    fi
    if [[ -z "${NS[cache]+x}" ]]; then
        if ns_yes cache "Does it need a cache folder (rebuilt, never backed up)?" n; then
            ns_ask cache_target ns_folder_target "Where inside the container" /cache "a path from /"; NS[cache]=$REPLY_VAL
        else NS[cache]=""; fi
    fi
    if [[ -z "${NS[transcode]+x}" ]]; then
        if ns_yes transcode "Does it need a transcode folder (scratch for converting video, never backed up)?" n; then
            ns_ask transcode_target ns_folder_target "Where inside the container" /transcode "a path from /"; NS[transcode]=$REPLY_VAL
        else NS[transcode]=""; fi
    fi
    if [[ -z "${NS[kinds]+x}" ]]; then
        ns_ask kinds ns_kinds "Kinds of media it reads or writes, kind:/path[:ro] (kinds: $(kinds | paste -sd' '); Enter = none)" "" "kind:/path or kind:/path:ro, space-separated"; NS[kinds]=$REPLY_VAL
    fi
    if [[ -z "${NS[media]+x}" ]]; then
        if ns_yes media "Does it read all of the media (read-only, at /media)?" n; then NS[media]=/media; else NS[media]=""; fi
    fi
    if [[ -z "${NS[data]+x}" ]]; then
        if ns_yes data "Does it import or move files across the data root (the whole of it at /data)?" n; then NS[data]=/data; else NS[data]=""; fi
    fi
    if [[ -n "${NS[data]}" && -z "${NS[data_kinds]+x}" ]]; then
        ns_ask data_kinds ns_kind_names "The kinds it files media into, through /data (Enter = none)" "" "kinds: $(kinds | paste -sd' ')"; NS[data_kinds]=$REPLY_VAL
    fi
    if [[ -z "${NS[downloads]+x}" ]]; then
        ns_ask downloads ns_category "A download folder under torrent/ (a category: books, other…; Enter = none)" "" "a folder name"; NS[downloads]=$REPLY_VAL
        if [[ -n "${NS[downloads]}" ]]; then
            ns_ask downloads_target ns_folder_target "Where inside the container" /downloads "a path from /"; NS[downloads_target]=$REPLY_VAL
        fi
    fi
    if [[ -z "${NS[folders]+x}" ]]; then
        ns_ask folders ns_folders "Folders of yours, HOST:/target[:ro|:rw] (read-only unless :rw; Enter = none)" "" "existing folders, not the system's or the stack's"; NS[folders]=$REPLY_VAL
    fi
    local e h; for e in ${NS[folders]}; do h=${e%%:*}; ! ns_own_mount "$h" || NS_SAID+=("$h is on a drive or share of its own: marked ('$DATA_MARK'), so up refuses to start $name without it and the 5-minute check stops $name if it goes."); done
    if [[ "${NS[socket]:-}" == true ]] || { [[ -z "${NS[socket]+x}" ]] && ns_yes socket "Does it need Docker's socket (/var/run/docker.sock)?" n; }; then
        warn "Docker's socket gives the app root on this host: anything that takes over the app takes over the machine. Give it only to an app you trust with that."
        if ns_yes socket_sure "Mount Docker's socket into $name anyway?" n; then NS[socket]=true
        else NS[socket]=false; fi
    else NS[socket]=false; fi
}
ns_dq() { local v=${1//\\/\\\\}; v=${v//\"/\\\"}; printf '"%s"' "$v"; }   # ns_dq TEXT -> a YAML double-quoted scalar, compose syntax kept (${VAR} read, $$ a literal $)
ns_explain() { (( NS_ANSWERS )) || explain "$@"; }   # at a terminal only: an answers file's run is its transcript
ns_own_mount() { # ns_own_mount PATH — rc 0 when PATH lives on a mount of its own (a drive, a share), not the system disk's:
    # gone, Docker would make it again on the system disk and the app would fill that (a USB drive the same as a share)
    local m; m=$(findmnt -n -o TARGET -T "$1" 2>/dev/null) || return 1
    [[ -n "$m" && "$m" != / ]]
}
ns_folder_target() { [[ "$1" =~ ^/[^[:space:]:]*$ ]]; }
ns_kind_names() { local k; for k in $1; do [[ -n "$(kind_field "$k" 1)" ]] || return 1; done; }

ns_setting() { # ns_setting KEY TYPE "what it is" VALUE [DEFAULT] — a setting of its own: its env.tsv row, its value for .env
    local k=$1 t=$2 d=$3 v=$4 def=${5:--}
    local r; for r in "${NS_SET[@]}"; do [[ "$r" == "$k"$'\x1f'* ]] && { NS_VAL[$k]=$v; return 0; }; done
    NS_SET+=("$k"$'\x1f'"$t"$'\x1f'"$def"$'\x1f'"$d")
    [[ "$def" != - && "$v" == "$def" ]] || NS_VAL[$k]=$v   # its default needs no line in .env
}
ns_setting_secret() { # ns_setting_secret KEY "what it is" [ANSWER-KEY] — a secret: the answers file's, else typed hidden, Enter = a generated one
    local k=$1 d=$2 ak=${3:-$1} v
    if [[ -n "${NSA[$ak]+x}" ]]; then v=${NSA[$ak]}; [[ -n "$v" ]] || v=$(gen_secret 32)
    elif [[ -t 0 ]] && (( ! NS_ANSWERS )); then ask_secret "$k ($d)" "$(gen_secret 32)"; v=$REPLY_VAL
    else v=$(gen_secret 32); info "$k: a generated secret (./mediastack.sh credentials)"; fi
    secret_ok "$v" || die "new-service: $k — a secret must be $SECRET_RULE"
    ns_setting "$k" secret "$d" "$v"
}
ns_settings_ask() { # a setting the example did not give (its docs only say it in prose): name, value, its variable in the container
    local stem=$1 k var v
    # the answers file: SETTING.<VAR>=value — its variable inside the container
    for k in "${!NSA[@]}"; do
        [[ "$k" == SETTING.* ]] || continue
        var=${k#SETTING.}; v=${NSA[$k]}
        [[ "$var" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "new-service: the answers file's $k — its variable's name: letters, digits, _"
        ns_env_setting "$stem" "$var" "$v"
    done
    [[ -t 0 ]] && (( ! NS_ANSWERS )) || return 0
    while true; do
        ask REPLY_VAL "Another variable it needs, by its name in the app's docs (Enter = none)" ""
        var=$REPLY_VAL; [[ -n "$var" ]] || return 0
        [[ "$var" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { fail "'$var' is not a variable's name"; continue; }
        if ns_secretish "$var"; then ns_setting_secret "$(ns_key "$stem" "$var")" "$var for the app"; ns_env_put "$var" "\${$(ns_key "$stem" "$var")}"
        else ask REPLY_VAL "  $var =" ""; ns_env_setting "$stem" "$var" "$REPLY_VAL"; fi
    done
}
ns_key() { local u=${2^^}; u=${u//[^A-Z0-9_]/_}; [[ "$u" == "${1}_"* ]] && echo "$u" || echo "${1}_$u"; }   # ns_key STEM VAR -> its setting's name, with the service's prefix
ns_secretish() { [[ "${1^^}" =~ (PASSWORD|PASSWD|PASS|SECRET|TOKEN|API_?KEY|PRIVATE_?KEY|SALT)($|_) ]] || [[ "${1^^}" =~ _KEY$ ]]; }
ns_env_put() { # ns_env_put VAR VALUE — its environment, a variable replaced where it was
    local i; for i in "${!NS_ENV[@]}"; do [[ "${NS_ENV[$i]}" == "$1"$'\t'* ]] && { NS_ENV[$i]="$1"$'\t'"$2"; return 0; }; done
    NS_ENV+=("$1"$'\t'"$2")
}
ns_env_setting() { # ns_env_setting STEM VAR VALUE — VAR set from a setting of its own (secret-looking: secret)
    local k; k=$(ns_key "$1" "$2")
    if ns_secretish "$2"; then
        local v=$3; [[ -n "$v" ]] || { v=$(gen_secret 32); info "$k: a generated secret (./mediastack.sh credentials)"; }
        secret_ok "$v" || die "new-service: $k — a secret must be $SECRET_RULE"
        ns_setting "$k" secret "$2 for the app" "$v"
    else ns_setting "$k" text "$2 for the app" "$3"; fi
    ns_env_put "$2" "\${$k}"
}

ns_extras_ask() {
    local name=$1
    ns_ask icon ns_icon "A PNG for its portal card (a path; Enter = its letter)" "" "a PNG file"; NS[icon]=$REPLY_VAL
    if [[ "${NS[audience]}" == household ]]; then
        ns_ask guide ns_nonempty "Its line on the portal's Getting started page: what it is for, in the household's words" "${NS[desc]}" "one line"; NS[guide]=$REPLY_VAL
        ns_ask guide_signin ns_nonempty "How they sign in to it ({portal} is the portal's name)" "your {portal} username and password" "one line"; NS[guide_signin]=$REPLY_VAL
    fi
    ns_ask errors ns_regex_or_none "What an error line looks like in its log, a regular expression (Enter = the word error or fatal)" "" "a regular expression"; NS[errors]=$REPLY_VAL
}
ns_icon() { [[ -z "$1" ]] || { [[ -f "$1" ]] && file -b "$1" 2>/dev/null | grep '^PNG' >/dev/null; }; }
ns_regex_or_none() { [[ -z "$1" ]] || label_value_ok regex "$1"; }

# ---- the folder ----
ns_write() { # the folder: compose.yml, env.tsv, README.md, icon.png
    local name=$1 stem=$2 dir=$3 tmp
    tmp=$(mktemp -d)
    ns_compose "$name" "$stem" > "$tmp/compose.yml"
    { printf '# custom/services/%s/env.tsv — its settings, rows of the .env schema (columns: lib/env.schema.tsv);\n# their values are in .env. Yours to add to: a setting starts with %s_.\n' "$name" "$stem"
      local r k t d w
      for r in "${NS_SET[@]}"; do
          IFS=$'\x1f' read -r k t d w <<<"$r"
          printf '%s\t%s\tok\t%s\t%s\t-\t%s\n' "$k" "$t" "$( [[ "$d" == - ]] && echo script || echo advanced )" "$d" "$w"
      done
    } > "$tmp/env.tsv"
    ns_readme "$name" > "$tmp/README.md"
    [[ -z "${NS[icon]:-}" ]] || cp "${NS[icon]}" "$tmp/icon.png"
    mkdir -p "$USER_SERVICES_DIR"; repo_owned "$CUSTOM_DIR" "$USER_SERVICES_DIR"
    mv "$tmp" "$dir"; chmod 755 "$dir"; repo_owned "$dir" "$dir"/*
}

ns_compose() { # the service on the stack's contract -> compose YAML
    local name=$1 stem=$2 zone tier e k p ro
    zone=backend; [[ "${NS[audience]}" == household ]] && zone=frontend
    printf '# custom/services/%s/compose.yml — %s, a service of yours (./mediastack.sh new-service %s).\n' "$name" "$name" "$name"
    printf '# Plain compose, yours to edit; then ./mediastack.sh up. What each label means:\n# docs/adding-a-service.md (the label contract). Remove it: ./mediastack.sh disable %s,\n# then delete this folder.\nservices:\n  %s:\n' "$name" "$name"
    printf '    image: %s\n    container_name: ${%s_NAME:-mediastack-%s}\n    profiles: ["%s"]\n' "${NS[image]}" "$stem" "$name" "$name"
    [[ "${NS[identity]}" == user ]] && printf '    user: "${%s_UID}:${MEDIA_GROUP_GID}"\n' "$stem"
    printf '    environment:\n      TZ: ${TZ}\n'
    [[ "${NS[identity]}" == puid ]] && printf '      PUID: ${%s_UID}\n      PGID: ${MEDIA_GROUP_GID}\n      UMASK: "002"\n' "$stem"
    for e in "${NS_ENV[@]}"; do printf '      %s: %s\n' "${e%%$'\t'*}" "$(ns_dq "${e#*$'\t'}")"; done
    local vols=()
    [[ "${NS[config]}" == true && -n "${NS[config_target]:-}" ]] && vols+=("\${CONFIG_ROOT}/$name:${NS[config_target]}")
    vols+=("${NS_VOLS[@]}")
    [[ -n "${NS[cache]:-}" ]] && vols+=("\${CACHE_ROOT}/$name:${NS[cache]}")
    [[ -n "${NS[transcode]:-}" ]] && vols+=("\${TRANSCODE_ROOT}/$name:${NS[transcode]}")
    for e in ${NS[kinds]:-}; do
        k=${e%%:*}; p=${e#*:}; ro=""; [[ "$p" == *:ro ]] && { ro=:ro; p=${p%:ro}; }
        local ks; ks=$(kind_field "$k" 2)
        vols+=("\${DATA_ROOT}/media/\${$ks:-${ENV_DEFAULT[$ks]:-$k}}:$p$ro")
    done
    [[ -n "${NS[media]:-}" ]] && vols+=("\${DATA_ROOT}/media:${NS[media]}:ro")
    [[ -n "${NS[data]:-}" ]] && vols+=("\${DATA_ROOT}:${NS[data]}")
    [[ -n "${NS[downloads]:-}" ]] && vols+=("\${DATA_ROOT}/torrent/${NS[downloads]}:${NS[downloads_target]}")
    for e in ${NS[folders]:-}; do
        IFS=: read -r p k ro <<<"$e"
        vols+=("$p:$k$( [[ "$ro" == rw ]] || echo :ro)")
    done
    [[ "${NS[socket]:-false}" == true ]] && vols+=("/var/run/docker.sock:/var/run/docker.sock")
    if (( ${#vols[@]} )); then printf '    volumes:\n'; for e in "${vols[@]}"; do printf '      - %s\n' "$(ns_dq "$e")"; done; fi
    (( ${#NS_TMPFS[@]} == 0 )) || printf '    tmpfs: %s\n' "$(printf '%s\n' "${NS_TMPFS[@]}" | jq -R . | jq -sc .)"
    for e in "${NS_KEEP[@]}"; do printf '    %s: %s\n' "${e%%$'\t'*}" "${e#*$'\t'}"; done
    if (( ${#NS_MEMBERS[@]} )); then   # a member with a healthcheck (its database) healthy first: the app's first start finds it ready
        printf '    depends_on:\n'
        for e in "${NS_MEMBERS[@]}"; do
            printf '      %s:\n        condition: %s\n' "$(jq -r '.name' <<<"$e")" "$(jq -r 'if any(.keep[]; .k == "healthcheck") then "service_healthy" else "service_started" end' <<<"$e")"
        done
    fi
    printf '    labels:\n      com.centurylinklabs.watchtower.enable: "false"\n      mediastack.managed: "true"\n'
    printf '      mediastack.desc: %s\n' "$(yaml_dq "${NS[desc]}")"
    printf '      mediastack.vpn: "%s"\n      mediastack.vpntoggle: "true"\n      mediastack.config: "%s"\n' "${NS[vpn]}" "${NS[config]}"
    [[ -n "${NS[cache]:-}" ]] && printf '      mediastack.cache: "true"\n'
    [[ -n "${NS[transcode]:-}" ]] && printf '      mediastack.transcode: "true"\n'
    printf '      mediastack.zone: "%s"\n' "$zone"
    if [[ "${NS[audience]}" == nobody ]]; then
        printf '      mediastack.hostport: "false"   # nobody opens it: no address, no card, no host port\n'
        [[ -n "${NS[port]:-}" ]] && printf '      mediastack.port: "%s"\n' "${NS[port]}"
    else
        tier="admin"; [[ "${NS[audience]}" == household ]] && tier="frontend"
        printf '      mediastack.port: "%s"\n      mediastack.subdomain: "%s"\n      mediastack.auth: "gate"   # the portal first\n      mediastack.tier: "%s"\n' "${NS[port]}" "$name" "$tier"
        case "${NS[signin]}" in
            portal) printf '      mediastack.auth.ownlogin: "false"   # no login of its own: the portal only\n' ;;
            header) printf '      mediastack.auth.header: "%s"   # past the portal, your username in it: the app trusts it\n' "${NS[header]}" ;;
            login)  printf '      mediastack.auth.login: "%s_LOGIN_USER %s_LOGIN_PASSWORD"   # past the portal, Traefik signs in with it\n' "$stem" "$stem" ;;
        esac
        [[ "${NS[audience]}" == household ]] && printf '      mediastack.user_facing: "true"\n'
    fi
    [[ -n "${NS[extra]:-}" ]] && printf '      mediastack.ports.extra: "%s"\n' "${NS[extra]}"
    local kl=""
    for e in ${NS[kinds]:-}; do kl+="${kl:+ }$e"; done
    if [[ -n "${NS[data]:-}" && -n "${NS[data_kinds]:-}" ]]; then kl+="${kl:+ }${NS[data_kinds]}"; fi
    [[ -z "$kl" ]] || printf '      mediastack.kinds: "%s"\n' "$kl"
    [[ -n "${NS[guide]:-}" ]] && printf '      mediastack.guide: %s\n      mediastack.guide.signin: %s\n' "$(yaml_dq "${NS[guide]}")" "$(yaml_dq "${NS[guide_signin]}")"
    [[ -n "${NS[errors]:-}" ]] && printf "      mediastack.errors: '%s'\n" "${NS[errors]//\'/\'\'}"
    ns_compose_tail
    for e in "${NS_MEMBERS[@]}"; do ns_member "$name" "$stem" "$zone" "$e"; done
}
ns_compose_tail() {
    printf '    logging:\n      driver: json-file\n      options:\n        max-size: ${LOG_MAX_SIZE:-10m}\n        max-file: ${LOG_MAX_FILE:-3}\n'
    printf '    restart: unless-stopped\n    security_opt: ["no-new-privileges:true"]   # a setuid binary inside gains nothing\n    cap_drop: [NET_RAW]   # no raw sockets: it cannot fake another container'"'"'s address\n'
}
ns_member() { # ns_member NAME STEM ZONE JSON — one more container of the example (its database): a member of its shard
    local name=$1 stem=$2 zone=$3 j=$4 m e
    m=$(jq -r '.name' <<<"$j")
    printf '  %s:\n    image: %s\n    container_name: ${%s_NAME:-mediastack-%s}\n    profiles: ["%s"]\n' "$m" "$(jq -r '.image' <<<"$j")" "$(uvar "$m")" "$m" "$name"
    [[ "$(jq -r '.puid' <<<"$j")" == true ]] || printf '    user: "${%s_UID}:${MEDIA_GROUP_GID}"   # the shard runs as its primary'"'"'s user\n' "$stem"
    printf '    environment:\n      TZ: ${TZ}\n'
    [[ "$(jq -r '.puid' <<<"$j")" == true ]] && printf '      PUID: ${%s_UID}\n      PGID: ${MEDIA_GROUP_GID}\n' "$stem"
    while IFS=$'\x1f' read -r e v; do [[ -n "$e" ]] && printf '      %s: %s\n' "$e" "$(ns_dq "$v")"; done < <(jq -r '.env[] | [.k, .v] | join("\u001f")' <<<"$j")
    if [[ "$(jq '.volumes | length' <<<"$j")" != 0 ]]; then
        printf '    volumes:\n'
        jq -r '.volumes[]' <<<"$j" | while IFS= read -r e; do printf '      - %s\n' "$(ns_dq "$e")"; done
    fi
    jq -r '.keep[] | "    \(.k): \(.v)"' <<<"$j"
    printf '    labels:\n      com.centurylinklabs.watchtower.enable: "false"\n      mediastack.zone: "%s"\n      mediastack.shard: "%s"   # a member of %s'"'"'s shard: backed up, updated and stopped with it\n' "$zone" "$name" "$name"
    ns_compose_tail
}
ns_readme() {
    local name=$1 s
    printf '# %s — a service of yours\n\n%s\n\nMade by `./mediastack.sh new-service %s` on %s. Its compose file is plain\ncompose: edit it, then `./mediastack.sh up`. Its settings: `env.tsv` (their\nvalues in `.env`; `./mediastack.sh credentials %s` shows its secrets).\n' \
        "$name" "${NS[desc]}" "$name" "$(date +%Y-%m-%d)" "$name"
    printf '\n## What was decided\n\n- who opens it: %s%s\n- VPN: %s (`./mediastack.sh vpn %s on|off`)\n' "${NS[audience]}" "$( [[ "${NS[audience]}" == nobody ]] || echo ", signed in: ${NS[signin]}" )" "$(vpn_onoff "${NS[vpn]}")" "$name"
    [[ -z "${NS[extra]:-}" ]] || printf -- '- other ports: %s (on the LAN only)\n' "${NS[extra]}"
    printf -- '- its user: %s\n' "${NS[identity]}"
    if (( ${#NS_SAID[@]} )); then printf '\n## Notes\n\n'; for s in "${NS_SAID[@]}"; do printf -- '- %s\n' "$s"; done; fi
}

# ---- checked, started ----
# Until it starts, a run that ends in failure — a check of its own, or any
# step that dies (vpn_gen refusing a label, found live) — takes back the
# folder, its settings and its user id, and rewrites the overlay without it.
NS_RB_ARMED=0; NS_RB_DIR=""; NS_RB_STEM=""; NS_RB_OVERLAY=0; NS_RB_UID_NEW=0
ns_rollback() {
    (( NS_RB_ARMED )) || return 0
    NS_RB_ARMED=0
    local k
    rm -rf "$NS_RB_DIR"
    for k in "${!NS_VAL[@]}"; do env_del "$k"; done
    (( ! NS_RB_UID_NEW )) || [[ -z "$(env_get "${NS_RB_STEM}_UID")" ]] || env_del "${NS_RB_STEM}_UID"
    if (( NS_RB_OVERLAY )); then ( vpn_gen >/dev/null ) || warn "the overlay could not be rewritten without it — ./mediastack.sh up rewrites it"; fi
    warn "new-service: reverted — custom/services/${NS_RB_DIR##*/}/ and its settings removed"
}
ns_rollback_hook() { (( $1 == 0 )) || ns_rollback; }

ns_apply() {
    local name=$1 stem=$2 dir=$3 k prof found p
    NS_RB_DIR=$dir; NS_RB_STEM=$stem; NS_RB_OVERLAY=0; NS_RB_UID_NEW=0
    [[ -n "$(env_get "${stem}_UID")" ]] || NS_RB_UID_NEW=1
    NS_RB_ARMED=1; on_exit ns_rollback_hook
    for k in "${!NS_VAL[@]}"; do env_set "$k" "${NS_VAL[$k]}"; done
    [[ "${NS[uid]:-generated}" == generated ]] || env_set "${stem}_UID" "${NS[uid]}"
    # shellcheck disable=SC2034  # env_schema_load's cache: emptied, it reads this folder's env.tsv too
    ENV_SCHEMA_TEXT=""; env_defaults_load   # its env.tsv: its settings known
    RENDERED_JSON=""
    # its user id is allocated after this check (it needs the service rendered): compose's warning that it is unset is no news
    if ! compose_renders 2> >(grep -v "\"${stem}_UID\" variable is not set" >&2); then die "The service broke compose rendering — reverted. See compose's message above."; fi
    render
    p=$(jq -r --arg s "$name" '.services[$s].labels // {} | to_entries[] | "\(.key)\t\(.value)"' <<<"$RENDERED_JSON" | label_problems "custom/services/$name/compose.yml")
    [[ -z "$p" ]] || { die "its labels break the contract — reverted:
$(sed 's/^/  /' <<<"$p")"; }
    NS_RB_OVERLAY=1; vpn_gen; RENDERED_JSON=""   # the overlay publishes its host ports: the port check reads a render made after it
    ok "made '$name' in custom/services/$name/"
    prof="$(env_get COMPOSE_PROFILES),$name"
    found=$(port_collisions "$prof") || { die "the port check could not read the rendered config — reverted"; }
    if [[ -n "$found" ]]; then
        warn "a host port is already published: $found"
        local webhost; webhost=$(env_get "${stem}_PORT"); webhost=${webhost:-${NS[port]}}
        # only its web page's host port is asked again: an extra port of its own is mapped in its label
        grep -E "^([0-9.]+:)?$webhost/tcp:" <<<"$found" >/dev/null \
            || { die "an extra port collides: $found — reverted. Map its host side in the answer (1901:1900/udp), then retry."; }
        (( ! NS_ANSWERS )) || [[ -n "${NSA[host_port]+x}" ]] || { die "its web page's host port $webhost is taken — reverted; add host_port=… to the answers file"; }
        ns_ask host_port ns_port "Host port to publish $name's web page on instead" "" "a port"
        env_set "${stem}_PORT" "$REPLY_VAL"; NS_VAL[${stem}_PORT]=$REPLY_VAL
        vpn_gen; RENDERED_JSON=""
        found=$(port_collisions "$prof") || { die "the port check could not read the rendered config — reverted"; }
        [[ -z "$found" ]] || { die "still colliding: $found — reverted (an extra port collides? map its host side: 1901:1900/udp)"; }
        ok "host port $REPLY_VAL (${stem}_PORT in .env)"
    fi
    local e h
    for e in ${NS[folders]:-}; do   # a folder of yours on a drive or share of its own: marked, so up and the 5-minute check know it is there
        h=${e%%:*}
        if ns_own_mount "$h"; then own_folder_mark "$name" "$h"; fi
    done
    _configure_selfheal   # its user's id, allocated free (or the one you gave)
    if ! ns_yes start "Start it now?" y; then
        NS_RB_ARMED=0
        hr "Next steps"
        echo "  ./mediastack.sh enable $name      create its user and folders, and start it"
        echo "  ./mediastack.sh vpn $name on|off  change its VPN side (now: $(vpn_onoff "${NS[vpn]}"))"
        ns_footer "$name"
        return 0
    fi
    NS_RB_ARMED=0   # past here it is the stack's: a failed start leaves it for logs and doctor
    cmd_enable "$name"
    info "Waiting for Docker's verdict on $name (up to ${START_WAIT}s; without a healthcheck it passes once running)..."
    wait_verdict "$name" || die "$name ${VERDICT_WHY[$name]} — inspect: ./mediastack.sh logs $name"
    hr "$name"
    if [[ "${NS[audience]}" != nobody ]]; then
        echo "  URL: $(svc_url "$name")   who opens it: ${NS[audience]}, signed in: ${NS[signin]}"
        [[ -n "$(env_get STACK_DOMAIN)" ]] || echo "  (its HTTPS name appears once Traefik is set up: ./mediastack.sh traefik-setup)"
    fi
    echo "  VPN: $(vpn_onoff "${NS[vpn]}")   change: ./mediastack.sh vpn $name on|off"
    [[ -z "${NS[extra]:-}" ]] || echo "  other ports: ${NS[extra]} (LAN)"
    ns_footer "$name"
}
ns_footer() {
    local s
    (( ${#NS_SAID[@]} == 0 )) || { echo; echo "To do, or to know (also in custom/services/$1/README.md):"; for s in "${NS_SAID[@]}"; do echo "  - $s"; done; }
    cat <<EOT

Its folder is custom/services/$1/ — plain compose, yours to edit (more
variables, devices like /dev/dri, a healthcheck); then: ./mediastack.sh up
Its settings: custom/services/$1/env.tsv, their values in .env.
The guide: docs/your-own-app.md.
EOT
}
