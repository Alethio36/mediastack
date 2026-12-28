#!/usr/bin/env bash
# services/authentik/authentik.sh — the authentik shard: its upkeep (secrets,
# its first admin, its upgrade path, blueprints, doctor's account checks) and
# the `wire authentik` role (the gate, identity rules, the LDAP outpost's
# token, the dashboard cards). The portal's email is email.sh beside it.
# Sourced by the entrypoint; relies on lib/common.sh, lib/wire.sh and the
# render/svc/c_* helpers at call time.
#
# The upgrade path is strict (authentik's upgrade docs): releases are taken in
# order — never skip one — and never go back (a downgrade needs the database
# restored, which is what `rollback authentik` does). The release the database
# is at is written beside it (CONFIG_ROOT/authentik/.mediastack-release), so a
# restore point brings the right mark back with the data it describes.

# every release mediastack has shipped for authentik, oldest first — a new one
# is appended when the fragment's tag moves, so an install that fell behind
# walks them one at a time
AUTHENTIK_RELEASES=(2026.2 2026.5 2026.8)
AUTHENTIK_MARK=.mediastack-release


authentik_dir() { echo "$(env_get CONFIG_ROOT)/authentik"; }

authentik_has_db() { sudo test -e "$(authentik_dir)/db/pgdata/PG_VERSION"; }

portal_ready() { # portal_ready — authentik healthy, waited for (API_WAIT) when it is (re)starting; stops saying why
    # a command that waited for the lock finds the portal restarting (a backup stops and
    # starts it): it waits for it, as it waited for the lock, rather than stopping at once (Dec 2026)
    local t0 now said
    t0=$(date +%s); said=$t0
    until [[ "$(c_health "$(svc_cname authentik)")" == healthy ]]; do
        now=$(date +%s)
        (( now - t0 < API_WAIT )) || die "authentik is not healthy (waited ${API_WAIT}s) — ./mediastack.sh status authentik"
        sleep 2; now=$(date +%s)
        if (( now - said >= 5 )); then said=$now; info "waiting for authentik to be healthy ($(( now - t0 ))s)..."; fi
    done
    return 0   # healthy — whatever the loop's last test said (a false one returned 1: under set -e, an unhandled stop)
}

signin_people() { # -> every portal account (authentik's user-list JSON); rc != 0 when unreadable
    ak_api_all "/core/users/"
}

# jq: true for a person, false for the stack's own accounts (akadmin, authentik's
# superuser, sits in the admin group; the LDAP search account). Nothing is made
# ahead for those (found live, 6 Dec 2026: Navidrome made one for akadmin).
# shellcheck disable=SC2034  # read by lib/access.sh, Navidrome's and Seerr's people code
PORTAL_PERSON_JQ='(.type == "internal" and .username != "akadmin" and .username != "mediastack-ldap-search")'

# The portal's two groups (docs/design-access.md): the household, and its
# admins, who have everything the household has and the tools. Renamed from
# media-users / admins in Nov 2026, in place by the blueprint (which writes
# them out; a test holds the two equal). Every reader goes through these.
PORTAL_FRONTEND="frontend"
PORTAL_ADMIN="admin"

PORTAL_GROUPS_OLD=(media-users admins)   # their names before Nov 2026: none may exist once the blueprint applied
authentik_old_groups() { # -> the groups still under an old name (nothing when renamed); rc 1 when unreadable
    local g pk
    for g in "${PORTAL_GROUPS_OLD[@]}"; do pk=$(ak_group_pk "$g") || return 1; [[ -z "$pk" ]] || echo "$g"; done
}

# Tiers (docs/design-access.md): who may open an app behind the gate — the
# household (frontend: it and its admins) or admins only. .env's <SVC>_TIER,
# written by `access tier` only where it differs from the service's default
# (its mediastack.tier label; else frontend for the household gate's apps,
# admin for the tools).
svc_tier_default() { # svc_tier_default SVC -> frontend|admin
    local t; t=$(svc_label "$1" mediastack.tier)
    [[ -n "$t" ]] && { echo "$t"; return; }
    if [[ -n "$(svc_label "$1" mediastack.auth.group)" ]]; then echo frontend; else echo admin; fi
}
svc_tier() { # svc_tier SVC -> frontend|admin: .env's choice over the default
    local t; t=$(env_get "$(uvar "$1")_TIER"); echo "${t:-$(svc_tier_default "$1")}"
}
authentik_native_ruled() { # the enabled apps that sign people in themselves under the rule (auth native, a tier label) — access covers them
    local s
    for s in $(authentik_household); do
        [[ "$(svc_label "$s" mediastack.auth)" == native && -n "$(svc_label "$s" mediastack.tier)" ]] && echo "$s"
    done
    return 0
}
svc_access_of() { # svc_access_of SVC -> the app whose rule decides who sees SVC's card: itself (a tier label), the one it signs in through, else nothing
    local o
    [[ -n "$(svc_label "$1" mediastack.tier)" ]] && { echo "$1"; return 0; }
    o=$(svc_label "$1" mediastack.access.of)
    [[ -n "$o" ]] && svc_enabled "$o" && echo "$o"
    return 0
}
authentik_gate_apps() { # every enabled app behind the portal's gate: the tools, then the household gate's apps
    local a
    authentik_gated
    for a in $(authentik_household); do [[ -n "$(svc_label "$a" mediastack.auth.group)" ]] && echo "$a"; done
    return 0
}

signin_sessions_end() { # signin_sessions_end USER-PK... -> how many portal sessions ended; rc != 0 (authentik's answer) when refused
    # the same deletion as the admin's Directory → Users → Sessions (its signal
    # included); the gate decides when a session begins, so only this makes
    # a person's next visit ask again (proven live, 16 Nov 2026)
    local q="" p out
    for p in "$@"; do q+="${q:+&}user_pks=$p"; done
    out=$(ak_api DELETE "/core/authenticated_sessions/bulk_delete/?$q") || { echo "$out"; return 1; }
    jq -r '.deleted // 0' <<<"$out"
}

signin_group_change() { # signin_group_change add|remove USER-PK GROUP -> rc != 0 (what went wrong) when refused or not read back
    # then one save of the person: authentik keeps each person's list of apps
    # for a day, cleared when the user is saved and not when their groups
    # change (2026.8.5's source; proven live 16 Nov 2026) — so their
    # dashboard's card follows at once
    local op=$1 u=$2 g=$3 gpk out want=true
    [[ "$op" == remove ]] && want=false
    gpk=$(ak_group_pk "$g") || { echo "the groups are unreadable"; return 1; }
    [[ -n "$gpk" ]] || { echo "there is no group '$g'"; return 1; }
    out=$(ak_api POST "/core/groups/$gpk/${op}_user/" "$(jq -cn --argjson p "$u" '{pk:$p}')") || { echo "$out"; return 1; }
    out=$(ak_api GET "/core/users/$u/") || { echo "the person is unreadable: $out"; return 1; }
    [[ "$(jq -r --arg g "$g" 'any(.groups_obj[]?; .name == $g)' <<<"$out")" == "$want" ]] \
        || { echo "authentik answered, but their groups did not change"; return 1; }
    out=$(ak_api PATCH "/core/users/$u/" "$(jq -c '{name}' <<<"$out")") \
        || { echo "their groups changed, but the save that updates their dashboard was refused: $out"; return 1; }
}

signin_supergroup() { # -> the name of authentik's own superuser group ("authentik Admins" on a fresh install); rc 1, saying why, unless there is exactly one
    # found by its flag, not its name; each result's flag checked too, so a filter authentik ignored cannot pass a plain group
    local out n
    out=$(ak_api_all "/core/groups/?is_superuser=true") || { echo "authentik's groups are unreadable: $(oneline "$out")"; return 1; }
    out=$(jq -c '[.results[]? | select(.is_superuser == true) | .name]' <<<"$out")
    n=$(jq 'length' <<<"$out")
    case "$n" in
        1) jq -r '.[0]' <<<"$out" ;;
        0) echo "authentik has no superuser group (it makes 'authentik Admins' at its first start)"; return 1 ;;
        *) echo "authentik has $n superuser groups ($(jq -r 'join(", ")' <<<"$out")) — which one is meant is not guessed; keep one"; return 1 ;;
    esac
}

signin_app_group_ready() { # signin_app_group_ready SVC -> rc 0 when app-<svc> exists and the app's card admits it; else says what is missing
    local pk
    pk=$(ak_group_pk "app-$1") || { echo "authentik's groups are unreadable"; return 1; }
    [[ -n "$pk" ]] || { echo "the group app-$1 does not exist yet"; return 1; }
    ak_card_bound "mediastack-app-$1" "$pk" || { echo "$1's card does not admit app-$1 yet"; return 1; }
    [[ "$1" != jellyfin ]] || ak_card_bound "$AK_LDAP_APP" "$pk" || { echo "Jellyfin's sign-in (the LDAP application) does not admit app-jellyfin yet"; return 1; }
}

signin_admins() { # -> the portal's admin group's members (authentik's user-list JSON); rc != 0 when unreadable
    # an unknown group name is refused (400), never answered with nobody:
    # a sync reading this cannot take everyone's admin rights away
    ak_api_all "/core/users/?groups_by_name=$PORTAL_ADMIN"
}

authentik_secrets_make() { # generate what is missing — never over a database that already exists
    local k n made=0
    for k in AUTHENTIK_SECRET_KEY:60 AUTHENTIK_DB_PASSWORD:32 AUTHENTIK_ADMIN_PASSWORD:24 AUTHENTIK_API_TOKEN:64; do
        n=${k#*:}; k=${k%%:*}
        [[ -n "$(env_get "$k")" ]] && continue
        # the database was created with these: a new one would lock the shard
        # out of its own data (or, for the key, invalidate every session)
        authentik_has_db && die "authentik's database exists but $k is missing from .env.
  Put it back from a .env backup (local/env-backups/) or a restore point's env file;
  a new value cannot open the existing database."
        env_set "$k" "$(gen_secret "$n")"; made=1
    done
    # the LDAP search account's password: the blueprint sets it on every apply,
    # so a new one is simply adopted — no database guard needed
    local k2
    for k2 in AUTHENTIK_LDAP_BIND_PASSWORD AUTHENTIK_ABS_CLIENT_SECRET AUTHENTIK_KAVITA_CLIENT_SECRET AUTHENTIK_CLEANUPARR_CLIENT_SECRET; do
        [[ -n "$(env_get "$k2")" ]] || { env_set "$k2" "$(gen_secret 48)"; made=1; }
    done
    (( made )) && ok "authentik: secrets generated (the admin login: ./mediastack.sh credentials)"
    return 0
}

authentik_release_of() { # authentik_release_of IMAGE-OR-VERSION -> YYYY.N (its release, without the patch); a pin's digest is not its tag
    local v=${1%%@*}; v=${v##*:}
    [[ "$v" =~ ^([0-9]{4}\.[0-9]+) ]] || return 1
    echo "${BASH_REMATCH[1]}"
}

authentik_step() { # authentik_step FROM TO -> ok | <why not>, against AUTHENTIK_RELEASES
    local from="$1" to="$2" i f=-1 t=-1
    for i in "${!AUTHENTIK_RELEASES[@]}"; do
        [[ "${AUTHENTIK_RELEASES[$i]}" == "$from" ]] && f=$i
        [[ "${AUTHENTIK_RELEASES[$i]}" == "$to" ]] && t=$i
    done
    (( t >= 0 )) || { echo "$to is not an authentik release this version of mediastack knows (${AUTHENTIK_RELEASES[*]})"; return 0; }
    [[ -z "$from" ]] && { echo ok; return 0; }   # a new database: any known release
    (( f >= 0 )) || { echo "the database is at $from, which this version of mediastack does not know"; return 0; }
    if (( t < f )); then echo "authentik cannot go back from $from to $to — restore the database instead: ./mediastack.sh rollback authentik"
    elif (( t > f + 1 )); then echo "authentik must not skip releases: $from -> ${AUTHENTIK_RELEASES[$((f + 1))]} first: ./mediastack.sh update authentik --to ${AUTHENTIK_RELEASES[$((f + 1))]}"
    else echo ok; fi
}

authentik_image_release() { # authentik_image_release IMAGE -> its YYYY.N: from its tag, or (a digest pin) its own version label
    # restore and rollback pin by digest, which names no release; the image
    # says which it is — pulled first on a host that has not got it (a rebuild)
    local ref=$1 v
    if authentik_release_of "$ref"; then return 0; fi
    sudo docker image inspect "$ref" >/dev/null 2>&1 || sudo docker pull -q "$ref" >/dev/null || return 1
    v=$(sudo docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$ref" 2>/dev/null) || return 1
    authentik_release_of "$v"
}

authentik_release_check() { # before anything starts authentik: the step from its database's release to the target is allowed
    local target from why
    target=$(authentik_image_release "$(svc_image authentik)") \
        || die "authentik: cannot read a release from its image '$(svc_image authentik)' (no release tag, and the image's version label could not be read)"
    from=$(sudo cat "$(authentik_dir)/$AUTHENTIK_MARK" 2>/dev/null || true)   # no mark: a new database
    why=$(authentik_step "$from" "$target")
    [[ "$why" == ok ]] || die "authentik: $why
  Nothing was started."
}

authentik_release_record() { # once authentik is healthy on a release, its database is at that release
    local cn v r
    cn=$(svc_cname authentik)
    [[ "$(c_health "$cn")" == healthy ]] || return 0   # not (yet) healthy: the mark stays where it was
    v=$(c_version "$cn"); r=$(authentik_release_of "$v") || return 0
    [[ "$(sudo cat "$(authentik_dir)/$AUTHENTIK_MARK" 2>/dev/null || true)" == "$r" ]] && return 0   # unchanged
    printf '%s\n' "$r" | sudo tee "$(authentik_dir)/$AUTHENTIK_MARK" >/dev/null
    sudo chown "$(env_get AUTHENTIK_UID):mediacenter" "$(authentik_dir)/$AUTHENTIK_MARK"
}

AUTHENTIK_BLUEPRINT="Mediastack - Portal"   # metadata.name in services/authentik/blueprints/mediastack-portal.yaml
AUTHENTIK_JOIN_FLOW=mediastack-join          # its sign-up flow's slug (the invitation links)

authentik_portal() { echo "https://$(svc_subdomain authentik).$(env_get STACK_DOMAIN)"; }   # where people go
authentik_url()    { svc_local_url authentik; }   # where the script goes

AUTHENTIK_STAGE_WAIT=90   # seconds: saving a stage took 22s on a first start (Nov 2026), past ak_api's 20
# Every call the script makes to authentik's API says it is mediastack's: the
# alert on changes made in the portal's admin screens leaves these out (its
# events record the user agent — the spike, 7 Dec 2026: the script's calls and
# a person's both log in as an admin, the agent tells them apart)
AK_AGENT="mediastack/script"
# A web page is never its API's answer: authentik starting (its front answers
# before the API behind it) or failing a request (a deadlock between two of its
# own blueprint applies, as Postgres broke it — the matrix, 16 Dec 2026) answers
# with one. Such an answer, or a gateway's 502-504, is asked again a few times:
# a request a deadlock aborted changed nothing, one a gateway refused never
# arrived. Still a page after that: said in one line, never the page.
AK_API_RETRIES=3
AK_API_RETRY_WAIT=5
ak_api_page() { [[ "$1" =~ ^[[:space:]]*\<(\!DOCTYPE|\!doctype|html) ]]; }   # ak_api_page BODY -> 0 when it is a web page, not JSON
ak_api() { # ak_api METHOD PATH [json] -> body on stdout; rc from HTTP (authentik's API, as the script's token); API_TIMEOUT=N for one slow call
    local m="$1" p="$2" b="${3:-}" out code body try
    for (( try = 0; ; try++ )); do
        out=$(scurl -sS -m "${API_TIMEOUT:-20}" -A "$AK_AGENT" -X "$m" -H "Authorization: Bearer $(env_get AUTHENTIK_API_TOKEN)" \
              -H "Content-Type: application/json" ${b:+-d "$b"} -w '\n%{http_code}' "$(authentik_url)/api/v3$p" 2>&1) \
            || { local rc=$?; if api_timed_out "$rc"; then api_unanswered "$m" "${API_TIMEOUT:-20}"; else echo "$out"; fi; return 1; }
        code=${out##*$'\n'}; body=${out%$'\n'*}
        if ak_api_page "$body" || [[ "$code" =~ ^50[234]$ ]]; then
            (( try < AK_API_RETRIES )) && { sleep "$AK_API_RETRY_WAIT"; continue; }
            echo "authentik answered HTTP $code with $(ak_api_page "$body" && echo "a web page" || echo "no answer of its API's") $((AK_API_RETRIES + 1)) times ($m $p) — starting, or failing: ./mediastack.sh logs authentik --no-follow | tail -50"
            return 1
        fi
        echo "$body"
        [[ "$code" =~ ^2 ]]; return
    done
}

# -- sign-in: each app's client, gathered from its folder ------------------
# The sign-in relation is a gather (docs/design-wire.md, section 3): every
# enabled service whose wire.tsv wants it ships authentik's side of its
# sign-in — blueprint entries — in wire/sign-in.authentik.yaml, and the portal's
# setup is ours followed by theirs. Values are filled in here, not read from
# the worker's environment, so an app joins by its folder alone: {{self.url}} is
# its address, {{env.NAME}} a setting its own env.tsv or authentik's declares
# (its client secret: authentik makes and rotates them). Only the stack's own
# fragments are gathered into the portal's setup, so authentik's settings are
# in reach of reviewed code alone. A placeholder it cannot fill stops, named
# with its file and line; a value that would break the YAML string it sits
# in, too.
#
# A household's own service (custom/services/<name>/, MVP 12b stage 4c) gets
# a blueprint of its own, own-<name>.yaml, never a share of the portal's:
# authentik applies each file alone, so one that breaks fails by itself and
# the portal's sign-in stays up for everyone else. Checked before it is
# written (authentik_own_fragment_problem): none of !Env, !File (they read the
# worker's environment and files: its secrets), and every name it would make
# or take over carries the service's own name — never a core app's provider.
# Best effort: a refusal or a failed apply is said and left out, never the
# run's failure (docs/your-own-app.md).
AUTHENTIK_PORTAL_FILE=mediastack-portal.yaml
authentik_sign_in_consumers() { # the enabled services of the stack's own that want sign-in through the portal, in name order
    rel_load
    local s
    for s in "${WF_SERVICES[@]}"; do
        [[ " ${WF_NEED[$s]} ${WF_WANT[$s]} " == *" sign-in "* ]] || continue
        svc_enabled "$s" || continue
        (( ${WF_OWN[$s]:-0} )) && continue   # a household's own: a blueprint of its own (authentik_own_sign_in)
        echo "$s"
    done
}
AUTHENTIK_OWN_PREFIX=own-   # a household's own service's blueprint file: own-<name>.yaml
authentik_own_sign_in() { # the enabled services of a household's own that want sign-in through the portal, in name order
    rel_load
    local s
    for s in "${WF_SERVICES[@]}"; do
        (( ${WF_OWN[$s]:-0} )) || continue
        [[ " ${WF_NEED[$s]} ${WF_WANT[$s]} " == *" sign-in "* ]] || continue
        if svc_enabled "$s"; then echo "$s"; fi
    done
}
authentik_own_name() { echo "Mediastack - yours: $1"; }   # authentik_own_name SVC -> its blueprint's name (metadata.name)
authentik_own_fragment_problem() { # authentik_own_fragment_problem SVC FRAGMENT -> why it is refused (nothing when it may be applied)
    local svc=$1 f=$2 bad
    [[ -f "$f" ]] || { echo "it wants sign-in, but ships no ${f#"$SCRIPT_DIR/"} (authentik's side of it)"; return 0; }
    grep -qE '^[[:space:]]*-[[:space:]]+model:' "$f" || { echo "${f#"$SCRIPT_DIR/"} has no blueprint entry (a line '- model: …')"; return 0; }
    bad=$(grep -nE '![[:space:]]*(Env|File)\b' "$f" | cut -d: -f1 | paste -sd, -)
    [[ -z "$bad" ]] || { echo "${f#"$SCRIPT_DIR/"} line $bad: !Env and !File read authentik's own environment and files (its secrets) — {{env.NAME}} from your env.tsv instead"; return 0; }
    # what it makes or takes over is named by its identifiers, its client_id and
    # its slug: each must carry the service's name (one of a core app's never does)
    bad=$(awk -v s="$svc" '
        { ind = match($0, /[^ ]/) - 1 }
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        inid && ind <= idind { inid = 0 }
        /^[[:space:]]*identifiers:[[:space:]]*$/ { inid = 1; idind = ind; next }
        inid || /^[[:space:]]*(client_id|slug):/ {
            v = $0; sub(/^[^:]*:[[:space:]]*/, "", v); gsub(/["\047]/, "", v)
            if (v ~ /^!/ || v ~ /^[0-9]+$/) next   # a reference (!KeyOf, !Find) or an order: no name of its own
            if (index(v, s) == 0) printf "%s%d", (n++ ? "," : ""), NR }' "$f")
    [[ -z "$bad" ]] || { echo "${f#"$SCRIPT_DIR/"} line $bad: a name it makes or takes over (identifiers, client_id, slug) must carry '$svc' — so it can never be a core app's"; return 0; }
    return 0
}
authentik_own_blueprint() { # authentik_own_blueprint SVC -> its blueprint as authentik gets it: a header, then its fragment filled in; rc 1 (said) when it cannot be filled
    local svc=$1
    # the name quoted: its ": " unquoted is a mapping in YAML, and authentik could
    # not parse the file at all (found live, 15 Dec 2026: "mapping values are not allowed here")
    printf 'version: 1\nmetadata:\n  name: "%s"\n  labels:\n    blueprints.goauthentik.io/description: "a service of yours: its sign-in through the portal (custom/services/%s)"\nentries:\n' "$(authentik_own_name "$svc")" "$svc"
    authentik_fill "$svc" "$(wf_dir "$svc")/wire/sign-in.authentik.yaml"
}
authentik_fill() { # authentik_fill SVC FRAGMENT -> its lines, placeholders filled; rc 1 (said) on one it cannot fill
    local svc=$1 frag=$2 line out n=0 tok val name
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        if [[ "$line" =~ ^[[:space:]]*# || "$line" != *"{{"* ]]; then printf '%s\n' "$line"; continue; fi
        out=""
        while [[ "$line" =~ \{\{([^}]*)\}\} ]]; do
            tok=${BASH_REMATCH[1]}
            case "$tok" in
                self.url)
                    val=$(svc_url "$svc")
                    [[ "$val" == https://* ]] || { fail "$frag line $n: $svc has no https address ($val) — the portal needs STACK_DOMAIN"; return 1; } ;;
                env.*)
                    name=${tok#env.}
                    # a household's own: its own env.tsv alone — authentik's settings (its API token, the
                    # other apps' client secrets) stay in reach of the stack's own, reviewed fragments only
                    if (( ${WF_OWN[$svc]:-0} )); then
                        awk -F'\t' -v k="$name" '$1 == k {f=1} END {exit !f}' "${frag%/wire/*}/env.tsv" 2>/dev/null \
                            || { fail "$frag line $n: {{$tok}} — $name is not declared in $svc's env.tsv (a service of yours reads its own settings only)"; return 1; }
                    else
                        awk -F'\t' -v k="$name" '$1 == k {f=1} END {exit !f}' "${frag%/wire/*}/env.tsv" "$SCRIPT_DIR/services/authentik/env.tsv" 2>/dev/null \
                            || { fail "$frag line $n: {{$tok}} — $name is declared neither in $svc's env.tsv nor in authentik's"; return 1; }
                    fi
                    val=$(env_get "$name")
                    [[ -n "$val" ]] || { fail "$frag line $n: $name is empty in .env — ./mediastack.sh up makes the portal's secrets"; return 1; } ;;
                *) fail "$frag line $n: {{$tok}} — not a placeholder ({{self.url}} or {{env.NAME}}, as provides/ templates' {self.addr} and {env.NAME}: doubled, since YAML gives single braces a meaning)"; return 1 ;;
            esac
            # it lands inside a double-quoted YAML string: nothing that could end or escape it
            [[ "$val" != *'"'* && "$val" != *\\* && "$val" != *$'\n'* ]] || { fail "$frag line $n: the value of {{$tok}} has a quote, backslash or line break — refused"; return 1; }
            out+="${line%%"{{$tok}}"*}$val"; line=${line#*"{{$tok}}"}
        done
        printf '%s\n' "$out$line"
    done < "$frag"
}
authentik_portal_blueprint() { # -> the portal's setup as authentik gets it: ours, then each sign-in consumer's fragment, filled in; rc 1 (said) when one cannot be
    local s frag
    rel_load   # here, not only in the list below: that runs in a subshell, and WF_FILE is read here
    cat "$SCRIPT_DIR/services/authentik/blueprints/$AUTHENTIK_PORTAL_FILE" || return 1
    for s in $(authentik_sign_in_consumers); do
        frag="$(dirname "${WF_FILE[$s]}")/wire/sign-in.authentik.yaml"
        [[ -f "$frag" ]] || { fail "$s wants sign-in, but ships no $frag — authentik's side of its sign-in (docs/adding-a-service.md)"; return 1; }
        printf '\n'
        authentik_fill "$s" "$frag" || return 1
    done
}

authentik_blueprints_sync() { # the worker applies what is in CONFIG_ROOT/authentik/blueprints: keep it the repo's (the portal's: with each app's sign-in gathered)
    local dst uid f n tmp
    dst="$(authentik_dir)/blueprints"; uid=$(env_get AUTHENTIK_UID)
    dir_ensure "$dst" 755 "$uid" mediacenter
    for f in "$SCRIPT_DIR"/services/authentik/blueprints/*.yaml; do
        if [[ "${f##*/}" == "$AUTHENTIK_PORTAL_FILE" ]]; then
            # gathered, and holding the apps' client secrets: readable by authentik alone
            tmp=$(mktemp); chmod 600 "$tmp"
            authentik_portal_blueprint > "$tmp" || { rm -f "$tmp"; die "authentik: the portal's setup could not be gathered (above) — nothing written"; }
            sudo cmp -s "$tmp" "$dst/${f##*/}" && [[ "$(sudo stat -c %a "$dst/${f##*/}")" == 600 ]] \
                || { sudo install -o "$uid" -g mediacenter -m 600 "$tmp" "$dst/${f##*/}"; n=1; }
            rm -f "$tmp"
            continue
        fi
        sudo cmp -s "$f" "$dst/${f##*/}" || { sudo install -o "$uid" -g mediacenter -m 644 "$f" "$dst/${f##*/}"; n=1; }
    done
    # a household's own service: a blueprint of its own, checked first
    local s why keep=" "
    for s in $(authentik_own_sign_in); do
        why=$(authentik_own_fragment_problem "$s" "$(wf_dir "$s")/wire/sign-in.authentik.yaml")
        if [[ -n "$why" ]]; then
            warn "your own service '$s' wants sign-in through the portal, but $why — left out; everything else signs in as before (docs/your-own-app.md)"
            continue
        fi
        tmp=$(mktemp); chmod 600 "$tmp"
        if ! authentik_own_blueprint "$s" > "$tmp"; then
            rm -f "$tmp"
            warn "your own service '$s': its sign-in could not be filled in (above) — left out; everything else signs in as before (docs/your-own-app.md)"
            continue
        fi
        f="$AUTHENTIK_OWN_PREFIX$s.yaml"; keep+="$f "
        sudo cmp -s "$tmp" "$dst/$f" && [[ "$(sudo stat -c %a "$dst/$f")" == 600 ]] \
            || { sudo install -o "$uid" -g mediacenter -m 600 "$tmp" "$dst/$f"; n=1; }
        rm -f "$tmp"
    done
    # a blueprint mediastack no longer ships leaves with it (the folder is ours alone), and a service of yours no longer joining, its own
    for f in $(sudo find "$dst" -maxdepth 1 -name '*.yaml' -printf '%f\n'); do
        [[ -e "$SCRIPT_DIR/services/authentik/blueprints/$f" || "$keep" == *" $f "* ]] || { sudo rm -f "$dst/$f"; n=1; }
    done
    [[ -n "${n:-}" ]] && info "authentik: portal setup files updated — its worker applies them on change (check: ./mediastack.sh wire authentik)"
    return 0
}

authentik_template_render() { # authentik_template_render FILE TITLE -> the template with the portal's name in it (byte-stable)
    # the name is data, never template code: HTML-escaped in .html, and a
    # brace reaches Django only as a literal ({ and } as entities, or templatetag)
    local t=$2 body
    body=$(<"$1")
    if [[ "$1" == *.html ]]; then
        t=${t//&/"&amp;"}; t=${t//</"&lt;"}; t=${t//>/"&gt;"}; t=${t//\"/"&quot;"}; t=${t//\'/"&#39;"}
        t=${t//\{/"&#123;"}; t=${t//\}/"&#125;"}
    else
        t=${t//\{/$'\x01'}; t=${t//\}/$'\x02'}
        t=${t//$'\x01'/"{% templatetag openbrace %}"}; t=${t//$'\x02'/"{% templatetag closebrace %}"}
    fi
    body=${body//@@ACCENT@@/$(authentik_email_accent)}
    printf '%s\n' "${body//@@PORTAL_TITLE@@/"$t"}"
}
authentik_email_accent() { local a; a=$(env_get BRAND_ACCENT); echo "${a:-2563eb}"; }   # the emails' button: the kit's accent, else theirs as it always was (byte for byte, so an upgrade restarts nothing; six hex digits, checked by .env's schema)

authentik_templates_sync() { # authentik renders CONFIG_ROOT/authentik/templates: keep mediastack's there, with the portal's name in them
    local dst uid f out n=""
    dst="$(authentik_dir)/templates"; uid=$(env_get AUTHENTIK_UID)
    dir_ensure "$dst" 755 "$uid" mediacenter
    out=$(mktemp)
    for f in "$SCRIPT_DIR"/services/authentik/templates/*; do
        authentik_template_render "$f" "$(env_get PORTAL_TITLE)" > "$out"
        sudo cmp -s "$out" "$dst/${f##*/}" || { sudo install -o "$uid" -g mediacenter -m 644 "$out" "$dst/${f##*/}"; n=1; }
    done
    rm -f "$out"
    # one mediastack no longer ships leaves with it; a template of your own there stays
    for f in $(sudo find "$dst" -maxdepth 1 -name 'mediastack-*' -printf '%f\n'); do
        [[ -e "$SCRIPT_DIR/services/authentik/templates/$f" ]] || { sudo rm -f "$dst/$f"; n=1; }
    done
    [[ -n "$n" ]] || return 0
    # authentik keeps a template it has read in memory (the server renders the
    # email, the worker sends it): running ones restart to read the new file
    local c
    # the server restarts: every app behind its gate pauses — whoever is using one is asked about first (lib/interrupt.sh)
    if ! interrupt_gate "the portal's restart (its new email templates)" authentik; then
        warn "authentik: its new email templates load at its next restart — ./mediastack.sh wire authentik once they have finished"
        return 0
    fi
    for c in authentik authentik-worker; do
        [[ "$(c_state "$(svc_cname "$c")")" == running ]] || continue
        # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
        INSPECT_JSON=""
        sudo docker restart "$(svc_cname "$c")" >/dev/null
    done
    info "authentik: its email templates updated"
}

gate_bind_sync() { # MEDIASTACK_GATE_BIND: where a gated tool's host port listens — 127.0.0.1 while the portal guards it (addr-ok: host bind, not app-to-app)
    # MEDIASTACK_GATE_TRUST: who may name the user to an app that trusts a
    # header (Navidrome, on the frontend: lib/networks.tsv) — Traefik's fixed address
    # there while the portal runs, nobody otherwise
    local trust=""
    svc_enabled authentik && trust="$(env_get TRAEFIK_FRONTEND_ADDRESS)/32"
    [[ "$(env_get MEDIASTACK_GATE_TRUST)" == "$trust" ]] || env_set MEDIASTACK_GATE_TRUST "$trust"
    local want=""
    svc_enabled authentik && want="127.0.0.1:"   # addr-ok: host bind, not app-to-app
    if [[ "$(env_get MEDIASTACK_GATE_BIND)" != "$want" ]]; then
        env_set MEDIASTACK_GATE_BIND "$want"
        # on stderr: `up` runs provision silenced, and a port this closes is news
        if [[ -n "$want" ]]; then info "gated tools' host ports now listen on 127.0.0.1 only — reach them through the portal" >&2   # addr-ok: host bind, not app-to-app
        else info "gated tools' host ports reopen to the LAN (no portal to guard them)" >&2; fi
    fi
    # a tool that reads its login only at its start sets it here, before `up` (its <svc>_gate_sync)
    local s f
    for s in $(svc_enabled_managed); do
        f="${s//-/_}_gate_sync"
        if declare -F "$f" >/dev/null; then "$f"; fi
    done
}

gate_planned() { # gate_planned <svc> -> 0 when the portal guards <svc> as .env stands — for a login read only at a container's start, decided before `up` (gate_trusted reads the live container)
    [[ -z "${GATE_UNTRUSTED:-}" ]] || return 1
    svc_enabled authentik && [[ "$(svc_label "$1" mediastack.auth)" == gate && "$(env_get MEDIASTACK_GATE_BIND)" == "127.0.0.1:" ]]   # addr-ok: host bind, not app-to-app
}

svc_bound_local() { # svc_bound_local <svc> -> 0 when nothing publishes its port beyond 127.0.0.1 (checked on the live container) (addr-ok: host bind, not app-to-app)
    local pub cport lines
    pub=$(svc_host "$1"); cport=$(svc_cport "$1")
    [[ -n "$cport" ]] || return 0
    lines=$(sudo docker port "$(svc_cname "$pub")" "$cport/tcp" 2>/dev/null || true)   # soft read: nothing published is local
    [[ -z "$lines" ]] && return 0
    ! grep -qv '^127\.0\.0\.1:' <<<"$lines"
}

gate_trusted() { # gate_trusted <svc> -> 0 when <svc> may drop its own login: the portal runs, it is gated, and it is unreachable by IP
    # GATE_UNTRUSTED=1: answer no while the portal still runs — `disable authentik`
    # puts every login back before the ports reopen (each tool's <svc>_gate_login)
    [[ -z "${GATE_UNTRUSTED:-}" ]] || return 1
    svc_enabled authentik && [[ "$(svc_label "$1" mediastack.auth)" == gate ]] && svc_bound_local "$1"
}

authentik_prepare() { # before `up`/`enable` start it: the edge, secrets, the release step, its setup files
    # called by name from up and enable (not authentik_provision: see cmd_up)
    svc_enabled authentik || return 0
    # the API is published on 127.0.0.1 only: people reach the portal through Traefik
    svc_enabled traefik && [[ -n "$(env_get STACK_DOMAIN)" ]] \
        || die "authentik (the portal) is reached at https://portal.<your domain>, through Traefik — enable and set it up first:
  ./mediastack.sh enable traefik   (then: ./mediastack.sh traefik-setup)"
    authentik_secrets_make
    # nobody may join the portal under a name one of the stack's own logins uses (lib/logins.sh)
    env_set AUTHENTIK_RESERVED_USERNAMES "$(logins_reserved)"
    # the blueprint's switch for app passwords at the LDAP bind: "yes", or empty for no
    env_set AUTHENTIK_LDAP_APP_PASSWORDS "$( [[ "$(env_get LDAP_APP_PASSWORDS)" == yes ]] && echo yes || true )"
    authentik_release_check
    authentik_blueprints_sync
    authentik_templates_sync
}

authentik_blueprint_instance() { # -> the blueprint's instance JSON ("" when authentik has not discovered it yet); rc 1 + reason on stderr when unreadable
    local out
    out=$(ak_api_all "/managed/blueprints/") || { echo "unreadable ($(head -c120 <<<"$out"))" >&2; return 1; }
    jq -c --arg n "$AUTHENTIK_BLUEPRINT" '[.results[] | select(.name == $n)][0] // empty' <<<"$out"
}

authentik_blueprint_status() { # -> successful | warning | error | … | outdated | "" (not discovered) | "unreadable (…)"
    # "successful" describes the file authentik last applied — the current one
    # only when its hash (sha512 of the file) matches ours. Found live: right
    # after an update the status still spoke for the previous version.
    local inst mine
    inst=$(authentik_blueprint_instance 2>&1) || { echo "$inst"; return 0; }
    [[ -n "$inst" ]] || { echo ""; return 0; }
    # of the file as gathered (authentik_portal_blueprint), which is what the worker hashes
    mine=$(authentik_portal_blueprint 2>/dev/null | sha512sum | cut -d' ' -f1)
    if [[ "$(jq -r '.last_applied_hash // ""' <<<"$inst")" != "$mine" ]]; then
        # a failed apply keeps the previous version's hash: its status says it failed
        [[ "$(jq -r '.status' <<<"$inst")" == error ]] && { echo error; return 0; }
        echo outdated; return 0
    fi
    jq -r '.status' <<<"$inst"
}

# authentik applies a blueprint only when its file changes: the values it reads
# from the worker's environment (!Env: the portal's name, addresses, the LDAP
# bind password) reach it only on the next apply
# (found live Nov 2026: a new PORTAL_TITLE in the worker, the old one in
# authentik, and wire --verify clean). A container's values are fixed when it
# is created, so authentik itself answers whether it has them: its last
# successful apply finished after this worker was created. No copy of them is
# kept here — the digest record that was (Nov 2026) is where this step's bugs
# clustered (the audit, 26 Nov 2026). Its cost: one apply (~30-40 s) after a
# worker is recreated with the same values (an image update).
authentik_applied_by_this_worker() { # rc 0: authentik's last successful apply of the portal setup finished after this worker was created (it has this worker's values); 1: not; 2: unreadable
    # Created, not started: a container's values are fixed when it is created,
    # and the first wire's restore point restarts the worker after the apply —
    # measured from its start, every first portal install applied twice (found
    # live 15 Nov 2026: created 10:24:57, the apply, restarted 10:31:36)
    local inst at created
    inst=$(authentik_blueprint_instance 2>/dev/null) || return 2
    at=$(jq -r '.last_applied // empty' <<<"$inst" 2>/dev/null) || return 2
    [[ -n "$at" ]] || return 1   # never applied
    created=$(sudo docker inspect -f '{{.Created}}' "$(svc_cname authentik-worker)" 2>/dev/null) || return 2
    [[ -n "$created" ]] || return 2
    (( $(date -d "$at" +%s) > $(date -d "$created" +%s) ))
}

AUTHENTIK_DISCOVER_WAIT=300   # seconds: how long a first start may take to discover the blueprint
AUTHENTIK_APPLY_WAIT=600      # seconds: how long the applies of the portal setup in flight may take (7m20s seen live, two at once)
authentik_blueprint_discovered() { # wait for authentik to discover the blueprint; -> its status ("" if it never does)
    local st waited=0
    while :; do
        st=$(authentik_blueprint_status)
        [[ -n "$st" ]] && { echo "$st"; return 0; }
        (( waited >= AUTHENTIK_DISCOVER_WAIT )) && { echo ""; return 0; }
        sleep 5; waited=$((waited + 5))
    done
}

authentik_first_pass_wait() { # a first start: wait for authentik's own first pass to apply the blueprint; -> its status then
    # That pass applies every blueprint at once, in no set order: ours can run
    # before, or alongside, the defaults it builds on, and fail on them (found
    # live Nov 2026: ours at 04:55:08, its defaults at 04:55:46-04:56:09). An
    # error while those defaults are still pending is provisional: wait for
    # them, then the status is final (wire applies again on an error).
    local st waited=0 pending
    while :; do
        st=$(authentik_blueprint_status)
        case "$st" in
            outdated) ;;
            error) pending=$(authentik_blueprint_needs_pending) || pending="(unreadable)"
                   [[ -n "$pending" ]] || { echo error; return 0; } ;;
            *) echo "$st"; return 0 ;;
        esac
        (( waited >= AUTHENTIK_DISCOVER_WAIT )) && { echo "$st"; return 0; }
        sleep 5; waited=$((waited + 5))
    done
}

authentik_first_pass_settle() { # before the first wire's restore point: let a first start finish its own pass. Never fails: authentik_wire judges
    # The point stops the stack; authentik stopped mid-pass starts the whole
    # pass over (~3 min lost, found live Nov 2026 on an answers-file install)
    [[ "$(c_state "$(svc_cname authentik)")" == running ]] || return 0
    local st waited=0
    # its API, then its discovery of our blueprint: both come up during a start
    while st=$(authentik_blueprint_status); [[ -z "$st" || "$st" == unreadable* ]]; do
        if (( waited >= AUTHENTIK_DISCOVER_WAIT )); then
            warn "authentik: ${st:-its portal setup not discovered} after $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes — taking the restore point anyway"
            return 0
        fi
        (( waited )) || info "authentik: waiting for it to come up before the restore point stops the stack (up to $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes)"
        sleep 5; waited=$((waited + 5))
    done
    # applied before (it has a hash): not a first start
    [[ -z "$(authentik_blueprint_instance 2>/dev/null | jq -r '.last_applied_hash // ""' 2>/dev/null)" ]] || return 0
    info "authentik: a first start — letting its own first pass finish before the restore point (up to $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes)"
    st=$(authentik_first_pass_wait)
    case "$st" in
        successful) info "authentik: first pass of the portal setup done" ;;
        # its pass and its defaults' meet on a first start (logged without a
        # reason: the install of 1 Dec 2026); wire's own apply follows
        error) info "authentik: its own first pass of the portal setup failed — wire applies it next" ;;
        *) info "authentik: first pass ${st:-not finished} — wire applies the portal setup next" ;;
    esac
    # Ours done is not authentik done: its other defaults were still being
    # applied when the point stopped it, two of them deadlocked, and one never
    # came back (the matrix, 16 Dec 2026). No apply of any blueprint in flight.
    authentik_applies_quiet "the restore point" || true
    info "authentik: nothing of its own being applied — taking the restore point"
}

authentik_applies_inflight() { # -> how many blueprint applies authentik has queued or running, of every blueprint; rc 1 when unreadable
    local q s out
    q="actor_name=$AUTHENTIK_APPLY_TASK"
    for s in "${AUTHENTIK_TASK_INFLIGHT[@]}"; do q+="&aggregated_status=$s"; done
    out=$(ak_api_all "/tasks/tasks/?$q") || return 1
    jq -er '[.results[]?] | length' <<<"$out" 2>/dev/null || return 1
}
authentik_applies_quiet() { # authentik_applies_quiet BEFORE-WHAT — 0 once authentik applies no blueprint; said and rc 1 after AUTHENTIK_DISCOVER_WAIT
    local waited=0 n
    while :; do
        n=$(authentik_applies_inflight) || n=unread
        [[ "$n" == 0 ]] && return 0
        if (( waited >= AUTHENTIK_DISCOVER_WAIT )); then
            warn "authentik: still applying its blueprints ($n in flight) after $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes — going on to $1"
            return 1
        fi
        (( waited )) || info "authentik: applying its blueprints ($n in flight) — waiting before $1 (up to $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes)"
        sleep 5; waited=$((waited + 5))
    done
}

authentik_blueprints_failed() { # -> "PK<TAB>PATH" of each of authentik's own blueprints (not ours) whose last apply failed; rc 1 when unreadable
    local out
    out=$(ak_api_all "/managed/blueprints/") || return 1
    jq -r '.results[]? | select(.status == "error" and .enabled and (.path | startswith("mediastack/") | not)) | "\(.pk)\t\(.path)"' <<<"$out"
}
wire_authentik_blueprints_healthy() { # each of authentik's own blueprints whose apply failed applied again; one that fails again is the run's failure
    # Stopped mid-apply (a restart, a deadlock between two of its own), one of
    # its defaults stayed failed and authentik never applied it again on its
    # own: its brand was missing for the rest of the pass (the matrix, 16 Dec 2026)
    local bad pk path st
    bad=$(authentik_blueprints_failed) || { wfail "authentik: its blueprints are unreadable — a failed one of its own not checked"; return 0; }
    [[ -n "$bad" ]] || return 0
    while IFS=$'\t' read -r pk path; do
        w_would "authentik: apply its own $path again (its last apply failed)" || continue
        ak_api POST "/managed/blueprints/$pk/apply/" >/dev/null || { wfail "authentik: its own $path failed, and it refused to apply it again"; continue; }
        authentik_blueprint_settled "$pk" || true
        st=$(ak_api GET "/managed/blueprints/$pk/" | jq -r '.status // "unreadable"' 2>/dev/null) || st=unreadable
        if [[ "$st" == successful ]]; then ok "authentik: its own $path applied again (its last apply had failed)"
        else wfail "authentik: its own $path fails to apply ($st) — ./mediastack.sh logs authentik-worker --no-follow | grep -i -A5 '$path'"; fi
    done <<<"$bad"
}

authentik_blueprint_why() { # authentik's own reasons for rejecting mediastack's blueprint (its validator, dry run — nothing applied)
    # its logs and task records keep no reasons; this command states them. Never
    # fails: it is how a failure is reported (found live: an empty result ended wire).
    # A dry run is a whole apply, rolled back: called only after a failure
    local out why rc=0
    out=$(ak_exec apply_blueprint --dry-run mediastack/mediastack-portal.yaml) || rc=$?
    (( rc != 124 )) || { ak_cmd_why "$out"; return 0; }   # gave up waiting: that is the reason to show
    why=$(grep -E 'Entry invalid|Error|exception|Traceback|invalid' <<<"$out" | grep -v 'Imported related module' \
          | sed -E 's/^[[:space:]]+//; s/\{.entry.: .*//; s/[[:space:]]+$//' | cut -c1-400 | tail -5 || true)
    echo "${why:-its validator finds nothing wrong now — the apply may have met authentik mid-start: ./mediastack.sh wire authentik again}"
}

# the defaults mediastack's blueprint builds on (its references to them fail
# it as a whole until they exist). Found is not enough: until authentik has
# applied them, an apply of ours meets its own pass over the same objects and
# fails (found live Nov 2026)
AUTHENTIK_BLUEPRINT_NEEDS=(default/default-brand.yaml default/flow-default-provider-authorization-implicit-consent.yaml default/flow-default-provider-invalidation.yaml system/providers-oauth2.yaml)
authentik_blueprint_needs_pending() { # -> the prerequisites authentik has not applied successfully yet, space-separated ("" when none); rc 1 when unreadable
    local out p miss=""
    out=$(ak_api_all "/managed/blueprints/") || return 1
    for p in "${AUTHENTIK_BLUEPRINT_NEEDS[@]}"; do
        [[ "$(jq -r --arg p "$p" '[.results[]? | select(.path == $p) | .status][0] // "not found"' <<<"$out")" == successful ]] || miss+="$p "
    done
    echo "${miss% }"
}
authentik_blueprint_needs_applied() { # 0 once authentik has applied every blueprint ours builds on (waited for, up to AUTHENTIK_DISCOVER_WAIT); else -> the pending ones, rc 1
    local waited=0 miss
    while :; do
        miss=$(authentik_blueprint_needs_pending) || miss="(its blueprint list is unreadable)"
        [[ -n "$miss" ]] || return 0
        (( waited >= AUTHENTIK_DISCOVER_WAIT )) && { echo "$miss"; return 1; }
        sleep 5; waited=$((waited + 5))
    done
}

AUTHENTIK_APPLY_TASK=authentik.blueprints.v1.tasks.apply_blueprint   # authentik's task for one blueprint
AUTHENTIK_TASK_INFLIGHT=(waiting_for_dependencies queued consumed preprocess running postprocess)   # its states before done/rejected
authentik_blueprint_inflight() { # authentik_blueprint_inflight PK -> how many applies of that blueprint authentik has queued or running; rc 1 when unreadable
    local q s out
    q="actor_name=$AUTHENTIK_APPLY_TASK&rel_obj_id=$1"
    for s in "${AUTHENTIK_TASK_INFLIGHT[@]}"; do q+="&aggregated_status=$s"; done
    out=$(ak_api_all "/tasks/tasks/?$q") || return 1
    jq -er '[.results[]?] | length' <<<"$out" 2>/dev/null || return 1
}
authentik_blueprint_settled() { # authentik_blueprint_settled PK -> 0 once no apply of it is queued or running; rc 1 after AUTHENTIK_APPLY_WAIT
    local t n
    for (( t = 2; t <= AUTHENTIK_APPLY_WAIT; t += 2 )); do
        sleep 2
        # its API answers slowly mid-apply (20 s timeouts, found live): an unanswered look is looked at again
        n=$(authentik_blueprint_inflight "$1") || n=unread
        [[ "$n" == 0 ]] && return 0
        if (( t % 30 == 0 )); then info "authentik is still applying mediastack's portal setup (${t}s)..." >&2; fi
    done
    return 1
}

authentik_blueprint_apply() { # apply the current file now instead of waiting for the worker; -> its status
    local inst pk st n miss posted=0 round
    # an apply before authentik has applied its own defaults fails on them
    miss=$(authentik_blueprint_needs_applied) || { echo "unreadable (authentik has not applied its own $miss yet)"; return 0; }
    inst=$(authentik_blueprint_instance 2>&1) || { echo "$inst"; return 0; }
    pk=$(jq -r '.pk // empty' <<<"$inst"); [[ -n "$pk" ]] || { echo ""; return 0; }
    # One apply at a time. Each runs in one transaction holding the rows it
    # changes, so a second waits on the first's locks: two together took 7-10
    # minutes each, one past authentik's 10-minute task limit and run again
    # (found live 25 Nov 2026 — authentik's file watcher and its discovery
    # each queue one for a single change of the file). One already queued or
    # running is waited for, not joined. Done when none is left: its status
    # then is the answer (a failed apply keeps its old last_applied, so a
    # change there never told a failure from a wait).
    for round in 1 2; do
        n=$(authentik_blueprint_inflight "$pk") || { echo "unreadable (authentik's task list)"; return 0; }
        if (( n )); then
            info "authentik is already applying mediastack's portal setup — waiting for that apply, not starting another" >&2
        else
            ak_api POST "/managed/blueprints/$pk/apply/" >/dev/null || { echo "unreadable (apply refused)"; return 0; }
            posted=1
        fi
        authentik_blueprint_settled "$pk" || { echo outdated; return 0; }
        st=$(authentik_blueprint_status)
        # one that began before the file changed applied the old file: apply the current one
        if [[ "$st" != outdated ]] || (( posted || round == 2 )); then echo "$st"; return 0; fi
    done
}

authentik_gate_attached() { # -> 0 when the gate's provider sits on the built-in outpost
    local prov out
    prov=$(ak_api GET "/providers/proxy/?name__iexact=mediastack-gate") || return 1
    prov=$(jq -r '.results[0].pk // empty' <<<"$prov"); [[ -n "$prov" ]] || return 1
    out=$(ak_api GET "/outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") || return 1
    jq -e --argjson p "$prov" '.results[0].providers | index($p) != null' <<<"$out" >/dev/null
}

authentik_gated() { # the enabled admin tools behind the gate (mediastack.auth: gate, no household group)
    local s
    for s in $(svc_enabled_managed); do
        [[ "$(svc_label "$s" mediastack.auth)" == gate && -z "$(svc_label "$s" mediastack.auth.group)" ]] && echo "$s"
    done
    return 0
}

authentik_household() { # the enabled household apps (mediastack.user_facing) — each gets a card for the household
    local s
    for s in $(svc_enabled_managed); do
        [[ "$(svc_label "$s" mediastack.user_facing)" == true ]] && echo "$s"
    done
    return 0
}

authentik_oidc_issuer() { # authentik_oidc_issuer SVC -> the issuer of its household card's OIDC provider
    echo "$(authentik_portal)/application/o/mediastack-app-$1/"
}
authentik_signin_issuer() { # authentik_signin_issuer SVC -> the issuer of a gated tool's own sign-in (the blueprint's mediastack-signin-<svc>; its card is the gate's)
    echo "$(authentik_portal)/application/o/mediastack-signin-$1/"
}

authentik_invite() { # authentik_invite DAYS [ADDRESS] [LINK-ONLY] -> a single-use sign-up link, printed (and emailed to ADDRESS); LINK-ONLY: the link alone
    local days="$1" to="${2:-}" only="${3:-}" flow name exp out pk
    portal_ready
    out=$(ak_api GET "/flows/instances/?slug=$AUTHENTIK_JOIN_FLOW") \
        || die "authentik's API refused the sign-up flow lookup: $(head -c200 <<<"$out")"
    flow=$(jq -r '.results[0].pk // empty' <<<"$out")
    [[ -n "$flow" ]] || die "authentik has no sign-up flow yet ($AUTHENTIK_JOIN_FLOW) — it applies mediastack's setup shortly after starting; check: ./mediastack.sh wire authentik"
    name="invite-$(date +%Y%m%d-%H%M%S)"
    exp=$(date -u -d "+$days days" +%Y-%m-%dT%H:%M:%SZ)
    out=$(ak_api POST /stages/invitation/invitations/ \
          "$(jq -cn --arg n "$name" --arg e "$exp" --arg f "$flow" '{name:$n, expires:$e, single_use:true, flow:$f}')") \
        || die "authentik refused the invitation: $(head -c200 <<<"$out")"
    pk=$(jq -r '.pk // empty' <<<"$out"); [[ -n "$pk" ]] || die "authentik answered without an invitation id: $(head -c200 <<<"$out")"
    [[ -n "$only" ]] || ok "Invitation created — single use, expires in $days day(s) ($(date -d "$exp" '+%Y-%m-%d %H:%M'))"
    echo "$(authentik_portal)/if/flow/$AUTHENTIK_JOIN_FLOW/?itoken=$pk"
    [[ -z "$to" ]] || authentik_invite_email "$pk" "$to"
}

authentik_invite_email() { # authentik_invite_email INVITATION-PK ADDRESS — authentik emails the sign-up link, in mediastack's template
    # authentik builds the link from the request's own address: the script asks
    # as the portal (its real name, https) — otherwise the mail would carry the
    # script's http://127.0.0.1 address. Its subject is authentik's own.
    local pk="$1" to="$2" host out code
    host=$(authentik_portal); host=${host#https://}
    out=$(scurl -sS -m 20 -A "$AK_AGENT" -X POST -H "Authorization: Bearer $(env_get AUTHENTIK_API_TOKEN)" -H "Content-Type: application/json" \
          -H "Host: $host" -H "X-Forwarded-Proto: https" \
          -d "$(jq -cn --arg a "$to" '{email_addresses:[$a], template:"mediastack-invitation.html"}')" \
          -w $'\n%{http_code}' "$(authentik_url)/api/v3/stages/invitation/invitations/$pk/send_email/" 2>&1) \
        || die "authentik is unreachable — the invitation was not emailed (the link above works; send it yourself): $(oneline "$out")"
    code=${out##*$'\n'}
    [[ "$code" =~ ^2 ]] || die "authentik refused to email the invitation [HTTP $code]: $(oneline "${out%$'\n'*}") — the link above works; send it yourself"
    ok "Emailed to $to — authentik sends it in the background; not there in a few minutes? Its spam folder, then: ./mediastack.sh logs authentik-worker --no-follow"
}

authentik_admin_rotate() { # authentik_admin_rotate NEW-PASSWORD — akadmin's password, then .env; rc 1 after printing why
    # AUTHENTIK_ADMIN_PASSWORD is read by authentik only at its first start:
    # after that the password lives in its database, set here through its API.
    local new="$1" out pk
    out=$(ak_api GET "/core/users/?username=akadmin") || { fail "authentik refused the akadmin lookup: $(oneline "$out")"; return 1; }
    pk=$(jq -r '.results[0].pk // empty' <<<"$out")
    [[ -n "$pk" ]] || { fail "authentik has no akadmin account"; return 1; }
    out=$(ak_api POST "/core/users/$pk/set_password/" "$(jq -cn --arg p "$new" '{password:$p}')") \
        || { fail "authentik refused the new password: $(oneline "$out")"; return 1; }
    env_set AUTHENTIK_ADMIN_PASSWORD "$new"
}

# Every ak command waits for authentik's database without end: with the database hung (chaos-live's
# portal-db-hang, Dec 2026) doctor's blueprint check waited for good, and with it the run that called
# doctor. timeout ends our wait (the docker client); the command in the worker ends when the database
# answers — nothing of ours waits on it.
AK_WAIT=120   # seconds: a dry run of the portal's blueprint is a whole apply, rolled back
ak_exec() { # ak_exec ARG... — `ak ARG...` in the worker (as USER mediastack: its UID has no passwd entry), output on stdout; rc 124 when it gave up, its last line saying so
    local out rc=0
    out=$(sudo timeout -k 10 "$AK_WAIT" docker exec -e USER=mediastack "$(svc_cname authentik-worker)" ak "$@" 2>&1) || rc=$?
    printf '%s\n' "$out"
    if (( rc == 124 || rc == 137 )); then
        echo "authentik did not answer within ${AK_WAIT}s — its database or worker is not answering: ./mediastack.sh status authentik"
        return 124
    fi
    return "$rc"
}
ak_cmd_why() { # ak_cmd_why OUTPUT -> the last line of an `ak` command that isn't its own log (where the error is); never fails
    local why
    why=$(grep -v '^{"event"' <<<"$1" | grep -v '^[[:space:]]*$' | tail -1 || true)
    echo "${why:-it printed only its own log lines}"
}

authentik_recover() { # authentik_recover USER — clear their login throttle, print a single-use sign-in link
    local user="$1" enc out u pk n=0 path
    case "$user" in
        akadmin) die "akadmin's password is the stack's own — set a new one with: ./mediastack.sh set-credentials portal" ;;
        mediastack-ldap-search) die "mediastack-ldap-search is the stack's LDAP search account, not a person's — its password comes from .env through the blueprint" ;;
    esac
    enc=$(jq -rn --arg u "$user" '$u|@uri')
    out=$(ak_api GET "/core/users/?username=$enc") || die "authentik refused the user lookup: $(oneline "$out")"
    u=$(jq -c '.results[0] // empty' <<<"$out")
    [[ -n "$u" ]] || die "no portal account named '$user' (exact, case-sensitive) — the list: $(authentik_portal)/if/admin/#/identity/users"
    [[ "$(jq -r '.type' <<<"$u")" == internal ]] || die "'$user' is a $(jq -r '.type' <<<"$u") account, not a person's — nothing to reset"
    [[ "$(jq -r '.is_active' <<<"$u")" == true ]] || die "'$user' is deactivated — that is deliberate, not a lockout. To let them back in, activate it first: $(authentik_portal)/if/admin/#/identity/users"
    # failed sign-ins lower a reputation score that locks the LDAP path (Jellyfin) out
    out=$(ak_api_all "/policies/reputation/scores/?identifier=$enc") || die "authentik refused the login-throttle lookup: $(oneline "$out")"
    for pk in $(jq -r '.results[].pk' <<<"$out"); do
        ak_api DELETE "/policies/reputation/scores/$pk/" >/dev/null || die "authentik refused to clear a login-throttle entry for '$user'"
        n=$((n+1))
    done
    (( n )) && ok "cleared $n login-throttle entr$( ((n==1)) && echo y || echo ies) for '$user'" || info "'$user' had no login throttle to clear"
    # USER (ak_exec): the worker's UID has no passwd entry, and the command names
    # who made the link (getpass: "No username set", found live)
    out=$(ak_exec create_recovery_key 1440 "$user") \
        || die "authentik could not make a sign-in link: $(ak_cmd_why "$out")"
    path=$(grep -o '/recovery/use-token/[^[:space:]]*' <<<"$out" | tail -1 || true)
    [[ -n "$path" ]] || die "authentik answered without a sign-in link: $(ak_cmd_why "$out")"
    hr "Sign-in link for $user"
    echo "  $(authentik_portal)$path"
    echo "  Works once, for 24 hours — send it to $user only: whoever opens it is signed in as them."
    echo "  Then, in the portal: Settings → Change password. The new password works in every app."
}

authentik_email_dupes() { # -> one line per email two or more people's accounts share: "email: user user…"
    local out
    out=$(ak_api_all "/core/users/") || return 1
    jq -r '[.results[] | select(.type == "internal" and (.email // "") != "") | {e: (.email | ascii_downcase), u: .username}]
        | group_by(.e) | map(select(length > 1)) | .[] | "\(.[0].e): \(map(.u) | join(" "))"' <<<"$out"
}

authentik_set_email() { # authentik_set_email USER ADDRESS YES — an admin changes a person's email; apps that match by it follow
    local user=$1 email=$2 yes=$3 enc out u pk old others
    [[ "$email" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || die "'$email' is not an email address"
    enc=$(jq -rn --arg u "$user" '$u|@uri')
    out=$(ak_api GET "/core/users/?username=$enc") || die "authentik refused the user lookup: $(oneline "$out")"
    u=$(jq -c '.results[0] // empty' <<<"$out")
    [[ -n "$u" ]] || die "no portal account named '$user' (exact, case-sensitive) — the list: $(authentik_portal)/if/admin/#/identity/users"
    [[ "$(jq -r '.type' <<<"$u")" == internal ]] || die "'$user' is a $(jq -r '.type' <<<"$u") account, not a person's"
    pk=$(jq -r '.pk' <<<"$u"); old=$(jq -r '.email // ""' <<<"$u")
    [[ "${old,,}" == "${email,,}" ]] && { ok "$user already has $email"; return 0; }
    out=$(ak_api_all "/core/users/") || die "authentik refused the user list: $(oneline "$out")"
    others=$(jq -r --arg e "${email,,}" --argjson pk "$pk" '[.results[] | select(.pk != $pk and ((.email // "") | ascii_downcase) == $e) | .username] | join(" ")' <<<"$out")
    if [[ -n "$others" ]]; then
        warn "$email is already the email of: $others — each person's email should be their own."
        if (( ! yes )); then
            [[ -t 0 ]] || die "a shared email needs a decision — run it in a terminal, or add --yes"
            confirm "Use it anyway?" || { info "Nothing changed."; return 0; }
        fi
    fi
    out=$(ak_api PATCH "/core/users/$pk/" "$(jq -cn --arg e "$email" '{email:$e}')") || die "authentik rejected the new email: $(oneline "$out")"
    [[ "$(jq -r '.email' <<<"$out")" == "$email" ]] || die "authentik answered, but $user's email did not change"
    ok "portal: $user's email is now $email${old:+ (was $old)}"
    # the apps that find people by email must find the same account under the
    # new one: each enabled one's <svc>_email_follow OLD NEW USER, found by its name
    [[ -n "$old" ]] || return 0
    local s
    for s in $(svc_enabled_managed); do
        if declare -F "${s//-/_}_email_follow" >/dev/null; then "${s//-/_}_email_follow" "$old" "$email" "$user"; fi
    done
    return 0
}

# ------------------------------------------------------------------ doctor --
authentik_doctor_accounts() { # doctor: accounts — the portal's own checks: its release, its setup, people, email, the gates
    authentik_release_record
    local mark run
    mark=$(sudo cat "$(authentik_dir)/$AUTHENTIK_MARK" 2>/dev/null || true)
    run=$(authentik_release_of "$(c_version "$(svc_cname authentik)")" 2>/dev/null || true)
    if [[ -z "$mark" ]]; then
        warn "authentik has not been healthy yet, so its release is not recorded — updates check the next step against it (check again once it is healthy)"
    elif [[ -n "$run" && "$run" != "$mark" ]]; then
        warn "authentik runs $run but its database is recorded at $mark — it is not healthy on $run yet"
    else
        ok "authentik on release $mark (the next update may only step to the release after it)"
    fi
    if [[ "$(c_health "$(svc_cname authentik)")" == healthy ]]; then
        local st; st=$(authentik_blueprint_status)
        case "$st" in
            successful)
                local rc=0
                authentik_applied_by_this_worker || rc=$?
                case $rc in
                    0) ok "authentik: mediastack's portal setup applied (groups, sign-up by invitation)" ;;
                    1) warn "authentik: mediastack's portal setup was applied before its worker was made — its values may have changed since: ./mediastack.sh wire authentik" ;;
                    *) warn "authentik: the worker's values are unreadable, so whether the portal setup has them is unknown — is authentik-worker running? ./mediastack.sh status" ;;
                esac ;;
            "") warn "authentik has not applied mediastack's portal setup yet (it does within minutes of starting): ./mediastack.sh wire authentik" ;;
            outdated) warn "authentik runs an earlier version of mediastack's portal setup — apply the current one: ./mediastack.sh wire authentik" ;;
            *) d_fail "authentik rejected mediastack's portal setup ($st): $(authentik_blueprint_why | tr '\n' ' ')" \
                   "groups, sign-up and LDAP may be missing or incomplete" "fix the entry named above in services/authentik/blueprints/, then: ./mediastack.sh up && ./mediastack.sh wire authentik" ;;
        esac
        local dup
        if dup=$(authentik_email_dupes); then
            [[ -z "$dup" ]] && ok "authentik: every person's email is their own" \
                || d_fail "authentik: people share an email — $(tr '\n' ';' <<<"$dup" | sed 's/;$//')" \
                    "each person's email should be their own (apps that sign people in by email treat them as one)" \
                    "give each their own: ./mediastack.sh set-email <user> <address>"
        else warn "authentik: its users are unreadable — emails not checked"; fi
        if smtp_configured; then
            local sp; sp=$(smtp_problems)
            if [[ -n "$sp" ]]; then d_fail "email: $(tr '\n' ';' <<<"$sp" | sed 's/;$//')" "the portal cannot send email" "./mediastack.sh configure (docs/email.md)"
            elif [[ -n "$(smtp_live_stale)" ]]; then warn "email: authentik still runs older email settings — ./mediastack.sh up"
            elif [[ "$(state_get SMTP_TESTED)" != "$(smtp_fingerprint)" ]]; then warn "email: these settings have not passed a test — ./mediastack.sh email test <your address>"
            else ok "email: $(env_get SMTP_HOST) — these settings passed a test"; fi
        fi
        authentik_recovery_doctor
        local sset
        if sset=$(ak_api GET /admin/settings/); then
            jq -e '.default_user_change_email == false and .default_user_change_username == false' <<<"$sset" >/dev/null \
                || d_fail "authentik lets people change their own email or username" \
                    "anyone could take another person's email, and with it their account in Kavita (and ROMM)" \
                    "./mediastack.sh wire authentik"
        fi
        local web
        if web=$(authentik_web_backends) && [[ -n "$web" ]]; then
            if jq -e --arg t "$AUTHENTIK_TOKEN_BACKEND" 'index($t)' <<<"${web#*$'\t'}" >/dev/null; then
                d_fail "authentik: an app password signs into the portal's website" \
                    "a device's password (a TV's) opens its owner's whole account: their password, their other app passwords" \
                    "./mediastack.sh wire authentik"
            else ok "authentik: the portal's website refuses app passwords"; fi
        fi
        local sbp bad
        if bad=$(authentik_blueprints_failed) && [[ -n "$bad" ]]; then
            d_fail "authentik: its own blueprint(s) failed to apply: $(cut -f2 <<<"$bad" | paste -sd' ' -)" \
                "what they make (its brand, its default flows) may be missing or half made; authentik does not apply them again by itself" \
                "./mediastack.sh wire authentik"
        fi
        if sbp=$(authentik_signin_blueprint) && [[ "${sbp#*$'\t'}" == true ]]; then
            d_fail "authentik: its own sign-in blueprint is on" \
                "an apply of it (a late one at install, an authentik upgrade's) puts app passwords back on the portal's website (a TV's password opening its owner's whole account)" \
                "./mediastack.sh wire authentik"
        fi
        authentik_app_passwords_doctor
        if [[ -z "$(env_get AUTHENTIK_LDAP_TOKEN)" ]]; then
            warn "authentik's LDAP outpost has no token yet (it keeps restarting until it does): ./mediastack.sh wire authentik"
        fi
        local g open=""
        for g in $(authentik_gated); do svc_bound_local "$g" || open+="$g "; done
        [[ -z "$open" ]] || d_fail "gated tools reachable by IP, around the portal: $open" \
            "their host ports are not bound to 127.0.0.1 yet" "./mediastack.sh up"   # addr-ok: host bind, not app-to-app
        if [[ -n "$(authentik_gated)" ]]; then
            local hg=""; for g in $(authentik_household); do [[ -n "$(svc_label "$g" mediastack.auth.group)" ]] && hg+="$g "; done
            [[ -n "$hg" ]] && ok "authentik: household gate — ${hg}ask the portal first ($PORTAL_FRONTEND and $PORTAL_ADMIN)"
            authentik_rename_check d_fail
            authentik_app_gates_doctor
            if authentik_gate_attached; then ok "authentik: the gate is up — $(authentik_gated | tr '\n' ' ')ask the portal first ($PORTAL_ADMIN only)"
            else d_fail "authentik: the gate is not on its built-in outpost" "routes marked gate ($(authentik_gated | tr '\n' ' '| sed 's/ $//')) refuse everyone" "./mediastack.sh wire authentik"; fi
            local oh; oh=$(authentik_outpost_host_get || echo "(unreadable)")
            if [[ "$oh" == "$(authentik_portal)" ]]; then ok "authentik: the gates send sign-ins to $oh"
            else d_fail "authentik: the gates send sign-ins to ${oh:-localhost}, not the portal" "a browser not signed in yet is sent there — nobody gets through a gate" "./mediastack.sh wire authentik"; fi   # addr-ok: authentik's fallback, named in a message
        fi
    fi
    return 0
}

authentik_wire() { # wire's setup (lib/wire.sh): the portal's setup applied and checked, then its own settings; its alerts through the hub are its connect
    hr "wire: authentik"
    svc_enabled authentik || { info "authentik not enabled — skipped"; wire_halt; return 0; }
    wire_gate authentik || { wire_halt; return 0; }
    http_ready authentik "$(authentik_url)/-/health/ready/" '^2' || { wire_halt; return 0; }
    # its base URL: the address in links it generates (invitations included).
    # Set when unset, or when it is still the one mediastack last wrote (a
    # renamed host); a URL you set in authentik's UI is left alone.
    local want cur mine
    want=$(authentik_portal); mine=$(state_get AUTHENTIK_BASE_URL)
    cur=$(ak_api GET /admin/settings/ | jq -r '.base_url // ""') \
        || { wfail "authentik: its settings are unreadable — is AUTHENTIK_API_TOKEN the one it started with?"; wire_halt; return 0; }
    if [[ "$cur" == "$want" ]]; then
        ok "authentik: base URL $want"
    elif [[ -n "$cur" && "$cur" != "$mine" ]]; then
        ok "authentik: base URL $cur was set in its UI — untouched"
    elif w_would "authentik: set its base URL to $want (the address in the links it generates)"; then
        if ak_api PATCH /admin/settings/ "$(jq -cn --arg u "$want" '{base_url:$u}')" >/dev/null; then
            state_set AUTHENTIK_BASE_URL "$want"; ok "authentik: base URL set"
        else wfail "authentik rejected the base URL $want"; fi
    fi
    # the file as gathered now: an app enabled or disabled since `up` (disable
    # runs wire, not up) changes which sign-in clients it holds — what the
    # status below compares with what authentik applied. A dry run writes nothing:
    # a file behind is then said as an earlier version in place.
    (( WIRE_DRY )) || authentik_blueprints_sync
    local st; st=$(authentik_blueprint_status)
    # a first start: authentik discovers the blueprint on its own schedule, and
    # the gate, the cards and the LDAP token all need it — wait, don't skip
    if [[ -z "$st" ]] && ! (( WIRE_DRY )); then
        info "authentik: waiting for it to discover mediastack's portal setup (a first start; up to $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes)"
        st=$(authentik_blueprint_discovered)
    fi
    local applied=0
    # never applied: a first start — authentik's own first pass applies it, at
    # no set point among its defaults: wait for that pass (authentik_first_pass_wait)
    if [[ "$st" == outdated && -z "$(authentik_blueprint_instance 2>/dev/null | jq -r '.last_applied_hash // ""' 2>/dev/null)" ]]; then
        if (( WIRE_DRY )); then info "authentik: its own first pass applies mediastack's portal setup (a first start) — the real run waits for it"; wire_halt; return 0; fi
        info "authentik: waiting for its own first pass to apply mediastack's portal setup (a first start; up to $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes)"
        st=$(authentik_first_pass_wait)
        if [[ "$st" == outdated ]]; then
            wfail "authentik has not applied mediastack's portal setup within $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes of a first start — ./mediastack.sh logs authentik-worker --no-follow | grep -i blueprint"
            wire_halt; return 0
        fi
    fi
    # why it is not current: a failed apply, an older file, or a worker made since it was applied
    local why="" rc=0
    case "$st" in
        outdated) why="an earlier version is in place" ;;
        error)    why="its last apply failed" ;;
        successful)
            authentik_applied_by_this_worker || rc=$?
            case $rc in
                1) why="applied before its worker was made — the worker's values may have changed" ;;
                2) wfail "authentik: whether the portal setup has the worker's values is unreadable — is authentik-worker running? ./mediastack.sh status"; wire_halt; return 0 ;;
            esac ;;
    esac
    if [[ -n "$why" ]] && w_would "authentik: apply mediastack's current portal setup now ($why)"; then
        st=$(authentik_blueprint_apply); applied=1
    fi
    # the LDAP outpost caches bind results: a changed setup starts it afresh,
    # so an answer from before the change cannot outlive it (found live)
    if (( applied )) && [[ "$st" == successful && "$(c_state "$(svc_cname authentik-ldap)")" == running ]]; then
        # shellcheck disable=SC2034  # the inspect cache lives in the entrypoint (CACHE RULE at c_inspect)
        INSPECT_JSON=""
        sudo docker restart "$(svc_cname authentik-ldap)" >/dev/null && ok "authentik: LDAP outpost restarted on the new setup (its bind cache cleared)"   # gate-ok: the LDAP outpost — sign-ins pause for seconds, nobody's use
    fi
    case "$st" in
        successful) if (( applied )) || [[ -z "$why" ]]; then ok "authentik: mediastack's portal setup applied ($PORTAL_FRONTEND, $PORTAL_ADMIN, sign-up by invitation)"; fi
            authentik_rename_check wfail ;;
        "") if (( WIRE_DRY )); then info "authentik: mediastack's portal setup not discovered yet — the real run waits for it"
            else wfail "authentik: mediastack's portal setup was not discovered within $((AUTHENTIK_DISCOVER_WAIT / 60)) minutes — ./mediastack.sh logs authentik --no-follow | grep -i blueprint"; fi
            wire_halt; return 0 ;;
        outdated) wfail "authentik: an earlier version of mediastack's portal setup is still in place — ./mediastack.sh logs authentik --no-follow | grep -i blueprint"; wire_halt; return 0 ;;
        *) wfail "authentik rejected mediastack's portal setup ($st). Its validator says:"
           authentik_blueprint_why | sed 's/^/       /'
           wire_halt; return 0 ;;
    esac
    authentik_applies_quiet "its settings" || true   # a restart (the first wire's restore point) starts its own applies again
    wire_authentik_blueprints_healthy
    wire_authentik_identity
    wire_authentik_avatars
    wire_authentik_recovery
    wire_authentik_show_password
    wire_authentik_signin_blueprint   # first: off, authentik's own blueprint can no longer undo the step below
    wire_authentik_web_tokens
    wire_authentik_app_password_lifetime
    wire_authentik_gate   # the panel's config follows the portal's groups in olivetin_wire (after authentik: its wire.tsv)
    authentik_brand_apply   # the household's kit on the portal (services/authentik/kit.sh)
    authentik_own_signin_check
}
authentik_own_signin_check() { # each household's own service's sign-in: its blueprint applied now, and what authentik made of it — said, never the run's failure (best effort)
    # authentik finds a new file on its own schedule (its discovery: found live, 15
    # Dec 2026, not within two wires), so wire makes it known and applies it, as
    # the portal's (authentik_blueprint_apply): one apply at a time, waited for
    local s inst all want st pk path n
    [[ -n "$(authentik_own_sign_in)" ]] || return 0
    all=$(ak_api_all "/managed/blueprints/") || { warn "authentik: the blueprints of your own services are unreadable — their sign-in unchecked"; return 0; }
    for s in $(authentik_own_sign_in); do
        [[ -z "$(authentik_own_fragment_problem "$s" "$(wf_dir "$s")/wire/sign-in.authentik.yaml")" ]] || continue   # refused: said by the sync
        want=$(authentik_own_blueprint "$s" 2>/dev/null | sha512sum | cut -d' ' -f1)
        path="mediastack/$AUTHENTIK_OWN_PREFIX$s.yaml"   # as the worker sees the folder
        inst=$(jq -c --arg p "$path" '[.results[] | select(.path == $p)][0] // {}' <<<"$all")
        pk=$(jq -r '.pk // ""' <<<"$inst")
        if [[ "$(jq -r '.last_applied_hash // ""' <<<"$inst")" != "$want" ]]; then
            w_would "authentik: apply the sign-in of your own service '$s'" || continue
            if [[ -z "$pk" ]]; then
                inst=$(ak_api POST /managed/blueprints/ "$(jq -cn --arg n "$(authentik_own_name "$s")" --arg p "$path" '{name: $n, path: $p, enabled: true, context: {}}')") \
                    || { [[ "$inst" == *"<!DOCTYPE"* || "$inst" == *"<html"* ]] && inst="an error page, not an answer — why is in its log: ./mediastack.sh logs authentik --no-follow | grep -i blueprint"   # found live: a file it could not parse
                         warn "your own service '$s': authentik refused to take its sign-in ($(oneline "$inst")) — everything else signs in as before"; continue; }
                pk=$(jq -r '.pk // ""' <<<"$inst")
            fi
            n=$(authentik_blueprint_inflight "$pk") || n=0
            if (( ! n )); then
                ak_api POST "/managed/blueprints/$pk/apply/" >/dev/null \
                    || { warn "your own service '$s': authentik refused to apply its sign-in — everything else signs in as before"; continue; }
            fi
            authentik_blueprint_settled "$pk" || { info "your own service '$s': authentik is still applying its sign-in — check: ./mediastack.sh wire authentik"; continue; }
            inst=$(ak_api GET "/managed/blueprints/$pk/") || { warn "your own service '$s': its sign-in unreadable after the apply"; continue; }
        fi
        st=$(jq -r '.status // ""' <<<"$inst")
        if [[ "$(jq -r '.last_applied_hash // ""' <<<"$inst")" == "$want" && "$st" == successful ]]; then
            wire_own_said "$s" sign-in
            ok "your own service '$s' signs in through the portal"
        else
            warn "your own service '$s': authentik refused its sign-in (${st:-not applied}) — everything else signs in as before. Its validator: ./mediastack.sh logs authentik-worker --no-follow | grep -i '$(authentik_own_name "$s")'"
        fi
    done
}

wire_authentik_identity() { # people cannot change their own email or username: apps find their account by them
    local cur
    cur=$(ak_api GET /admin/settings/) || { wfail "authentik: its settings are unreadable"; return 0; }
    if jq -e '.default_user_change_email == false and .default_user_change_username == false' <<<"$cur" >/dev/null; then
        ok "authentik: people cannot change their own email or username (an admin can: ./mediastack.sh set-email)"
        return 0
    fi
    w_would "authentik: stop people changing their own email and username (the apps find their account by them)" || return 0
    ak_api PATCH /admin/settings/ '{"default_user_change_email":false,"default_user_change_username":false}' >/dev/null \
        && ok "authentik: people can no longer change their own email or username" \
        || wfail "authentik rejected the change to its self-service settings"
}

wire_authentik_avatars() { # people's avatars from their initials, not Gravatar — set once: Gravatar chosen in its settings later stays
    # authentik's default (gravatar,initials) asks Gravatar for every person:
    # their email, hashed, sent from this host (the live audit's census, 1 Dec 2026)
    local cur
    cur=$(ak_api GET /admin/settings/) || { wfail "authentik: its settings are unreadable"; return 0; }
    case "$(jq -r '.avatars // ""' <<<"$cur" 2>/dev/null)" in
        "")         wfail "authentik: its avatar setting is unreadable: $(oneline "$cur")"; return 0 ;;
        *gravatar*) [[ -z "$(state_get AK_AVATARS_SET)" ]] || { ok "authentik: avatars from Gravatar were chosen in its settings — untouched"; return 0; } ;;
        *)          [[ -n "$(state_get AK_AVATARS_SET)" ]] || state_set AK_AVATARS_SET 1; ok "authentik: avatars from people's initials (nothing asked of Gravatar)"; return 0 ;;
    esac
    w_would "authentik: draw people's avatars from their initials, not Gravatar (it is sent each person's email, hashed)" || return 0
    ak_api PATCH /admin/settings/ '{"avatars":"initials"}' >/dev/null || { wfail "authentik refused the avatar setting"; return 0; }
    state_set AK_AVATARS_SET 1; ok "authentik: avatars from people's initials now (nothing asked of Gravatar)"
}

AUTHENTIK_RECOVERY_FLOW=mediastack-recovery
AUTHENTIK_SIGNIN_STAGE=default-authentication-identification   # authentik's own sign-in page: where its "Forgot password?" link shows

AUTHENTIK_SIGNIN_PASSWORD=default-authentication-password   # authentik's own sign-in password step

wire_authentik_alerts() { # the portal's alerts reach ops through the hub: a Jellyfin lockout; a change made in its admin screens (lib/inapp.sh)
    authentik_hub_alert mediastack-jellyfin-lockout mediastack-hub-ops "a Jellyfin lockout tells ops"
    authentik_hub_alert mediastack-inapp-change mediastack-hub-ops-changes "a change made in the portal's admin screens tells ops"
}

authentik_hub_alert() { # authentik_hub_alert RULE MAPPING WHAT — the blueprint's RULE posts to the hub, shaped by MAPPING, through a transport of that name at the hub's address now
    local name=$1 mname=$2 what=$3 out rule mapping tr cur want body
    out=$(ak_api GET "/events/rules/?name=$name") || { wfail "authentik: its notification rules are unreadable: $(oneline "$out")"; return 0; }
    rule=$(jq -r '.results[0].pk // empty' <<<"$out")
    [[ -n "$rule" ]] || { wfail "authentik: the rule $name is missing — the portal setup did not apply (./mediastack.sh up, then wire authentik)"; return 0; }
    if ! hub_enabled; then
        [[ "$(jq -r '.results[0].transports | length' <<<"$out")" == 0 ]] && { info "authentik: off — $what, but there is no notification hub ($HUB_SVC)"; return 0; }
        w_would "authentik: stop the alert: $what (no notification hub)" || return 0
        ak_api PATCH "/events/rules/$rule/" '{"transports":[]}' >/dev/null && info "authentik: off — $what, but there is no notification hub ($HUB_SVC)" \
            || wfail "authentik rejected turning off its alert: $what"
        return 0
    fi
    want=$(hub_notify_url)
    out=$(ak_api GET "/propertymappings/notification/?name=$mname") || { wfail "authentik: its webhook mappings are unreadable: $(oneline "$out")"; return 0; }
    mapping=$(jq -r '.results[0].pk // empty' <<<"$out")
    [[ -n "$mapping" ]] || { wfail "authentik: the hub's message mapping $mname is missing — the portal setup did not apply"; return 0; }
    out=$(ak_api GET "/events/transports/?name=$mname") || { wfail "authentik: its notification transports are unreadable: $(oneline "$out")"; return 0; }
    tr=$(jq -r '.results[0].pk // empty' <<<"$out"); cur=$(jq -r '.results[0].webhook_url // empty' <<<"$out")
    body=$(jq -cn --arg n "$mname" --arg u "$want" --arg m "$mapping" '{name:$n, mode:"webhook", webhook_url:$u, webhook_mapping_body:$m, send_once:true}')
    if [[ -z "$tr" ]]; then
        w_would "authentik: $what (through the hub at $(addr_of "$want"))" || return 0
        out=$(ak_api POST /events/transports/ "$body") || { wfail "authentik rejected the hub transport $mname: $(oneline "$out")"; return 0; }
        tr=$(jq -r '.pk' <<<"$out")
    elif [[ "$cur" != "$want" ]]; then
        w_would "authentik: re-point its alert to the hub at $(addr_of "$want") (was $(addr_of "$cur")): $what" || return 0
        out=$(ak_api PATCH "/events/transports/$tr/" "$body") || { wfail "authentik rejected re-pointing the hub transport $mname: $(oneline "$out")"; return 0; }
    fi
    out=$(ak_api GET "/events/rules/$rule/") || { wfail "authentik: the rule $name is unreadable: $(oneline "$out")"; return 0; }
    if [[ "$(jq -c '.transports' <<<"$out")" != "[\"$tr\"]" ]]; then
        w_would "authentik: attach the hub to the rule $name" || return 0
        out=$(ak_api PATCH "/events/rules/$rule/" "$(jq -cn --arg t "$tr" '{transports:[$t]}')") || { wfail "authentik rejected attaching the hub to $name: $(oneline "$out")"; return 0; }
    fi
    ok "authentik: $what (through the hub at $(addr_of "$want"))"
}

wire_authentik_show_password() { # a show-password button at sign-in, set once: turned off in authentik's UI, it stays off
    # (the reset and sign-up forms cannot have one: authentik's prompt fields
    # render a bare masked input — their "again" field catches a typo there)
    local out pk cur
    out=$(ak_api GET "/stages/password/?name=$AUTHENTIK_SIGNIN_PASSWORD") || { wfail "authentik: its sign-in password step is unreadable: $(oneline "$out")"; return 0; }
    pk=$(jq -r --arg n "$AUTHENTIK_SIGNIN_PASSWORD" '[.results[] | select(.name == $n)][0].pk // empty' <<<"$out")
    if [[ -z "$pk" ]]; then
        info "authentik: no sign-in password step named $AUTHENTIK_SIGNIN_PASSWORD (a sign-in of your own) — no show-password button set"
        return 0
    fi
    cur=$(jq -r --arg n "$AUTHENTIK_SIGNIN_PASSWORD" '[.results[] | select(.name == $n)][0].allow_show_password' <<<"$out")
    if [[ "$cur" == true ]]; then
        [[ -n "$(state_get AUTHENTIK_SHOW_PASSWORD)" ]] || state_set AUTHENTIK_SHOW_PASSWORD 1
        ok "authentik: a show-password button at sign-in"; return 0
    fi
    if [[ -n "$(state_get AUTHENTIK_SHOW_PASSWORD)" ]]; then
        ok "authentik: the sign-in page's show-password button was turned off in its UI — untouched"; return 0
    fi
    w_would "authentik: add a show-password button at sign-in (see a mistyped password before sending it)" || return 0
    if out=$(API_TIMEOUT=$AUTHENTIK_STAGE_WAIT ak_api PATCH "/stages/password/$pk/" '{"allow_show_password":true}'); then
        state_set AUTHENTIK_SHOW_PASSWORD 1; ok "authentik: show-password button added at sign-in"
    # a write with no answer may still have been made (found live Nov 2026): read it back before calling it failed
    elif [[ "$(ak_api GET "/stages/password/?name=$AUTHENTIK_SIGNIN_PASSWORD" 2>/dev/null | jq -r --arg n "$AUTHENTIK_SIGNIN_PASSWORD" '[.results[] | select(.name == $n)][0].allow_show_password' 2>/dev/null || true)" == true ]]; then
        state_set AUTHENTIK_SHOW_PASSWORD 1; ok "authentik: show-password button added at sign-in (its answer came late — read back)"
    else wfail "authentik did not take the show-password button: $(oneline "$out")"; fi
}

AUTHENTIK_TOKEN_BACKEND=authentik.core.auth.TokenBackend   # the password check that also takes app passwords
authentik_web_backends() { # -> "PK<TAB>BACKENDS-JSON" of authentik's own sign-in password step (nothing when there is none); rc 1 unreadable
    local out
    out=$(ak_api GET "/stages/password/?name=$AUTHENTIK_SIGNIN_PASSWORD") || return 1
    jq -r --arg n "$AUTHENTIK_SIGNIN_PASSWORD" '[.results[] | select(.name == $n)][0] // empty | "\(.pk)\t\(.backends | tojson)"' <<<"$out" || return 1
}

AUTHENTIK_SIGNIN_BLUEPRINT=default/flow-default-authentication-flow.yaml   # authentik's own blueprint of its sign-in: off once it has made it
authentik_signin_blueprint() { # -> "PK<TAB>ENABLED" of authentik's own sign-in blueprint (nothing when there is none); rc 1 unreadable
    local all
    all=$(ak_api_all /managed/blueprints/) || return 1
    jq -r --arg p "$AUTHENTIK_SIGNIN_BLUEPRINT" '[.results[] | select(.path == $p)][0] // empty | "\(.pk)\t\(.enabled)"' <<<"$all"
}
wire_authentik_signin_blueprint() { # authentik's own sign-in blueprint switched off: each apply of it put app passwords back on the website
    # A first start queues its blueprints behind a slow worker, and an apply
    # of its own sign-in could land after wire had set the step (the matrix,
    # 13 Dec 2026); an authentik upgrade re-applies it too (a changed file).
    # Neither a restart nor an apply of ours applies it (proven live, 13 Dec).
    # Off, an apply of it still runs and is recorded, but changes nothing:
    # proven live by queueing one off (no TokenBackend) and on (TokenBackend
    # back). What it made stays, ours alone edits it; a later authentik's
    # changes to that flow are not taken (docs/design-access.md). Wire runs
    # after authentik's first pass made the flow, so it is never off unmade.
    local cur pk out
    cur=$(authentik_signin_blueprint) || { wfail "authentik: its blueprints are unreadable — its own sign-in blueprint not switched off"; return 0; }
    [[ -n "$cur" ]] || return 0   # none of that path: a sign-in of your own, nothing to switch off
    pk=${cur%%$'\t'*}
    if [[ "${cur#*$'\t'}" != true ]]; then ok "authentik: its own sign-in blueprint is off (it cannot put app passwords back on the website)"; return 0; fi
    w_would "authentik: switch off its own sign-in blueprint (each apply of it — a late one at install, an upgrade's — puts app passwords back on the website)" || return 0
    # its path sent back too: authentik validates "path or content" on a
    # partial update as well, and refuses enabled alone (the matrix, 13 Dec 2026)
    out=$(ak_api PATCH "/managed/blueprints/$pk/" "$(jq -cn --arg p "$AUTHENTIK_SIGNIN_BLUEPRINT" '{path: $p, enabled: false}')") || true
    cur=$(authentik_signin_blueprint 2>/dev/null) || cur=""   # read back either way
    if [[ -n "$cur" && "${cur#*$'\t'}" == false ]]; then ok "authentik: its own sign-in blueprint switched off — no apply of it can put app passwords back on the website"
    else wfail "authentik did not switch off its own sign-in blueprint ($AUTHENTIK_SIGNIN_BLUEPRINT): $(oneline "$out") — switch it off by hand: Customization -> Blueprints"; fi
}

wire_authentik_web_tokens() { # the portal's website refuses app passwords (docs/design-access.md, decision 1): only the LDAP bind may take them
    # authentik's default sign-in checks passwords with TokenBackend too, so a
    # device's app password signed into the website as its owner (found live,
    # 15 Nov 2026). Our blueprint takes it out on each of its applies, and
    # wire_authentik_signin_blueprint keeps authentik's own from putting it
    # back; this catches what it did before that, or by hand.
    local cur pk backends keep out
    cur=$(authentik_web_backends) || { wfail "authentik: its sign-in password step is unreadable — app passwords not checked"; return 0; }
    if [[ -z "$cur" ]]; then
        info "authentik: no sign-in password step named $AUTHENTIK_SIGNIN_PASSWORD (a sign-in of your own) — make sure it does not take app passwords ($AUTHENTIK_TOKEN_BACKEND)"
        return 0
    fi
    pk=${cur%%$'\t'*}; backends=${cur#*$'\t'}
    if ! jq -e --arg t "$AUTHENTIK_TOKEN_BACKEND" 'index($t)' <<<"$backends" >/dev/null; then
        ok "authentik: the portal's website refuses app passwords"; return 0
    fi
    w_would "authentik: make the portal's website refuse app passwords (only Jellyfin's sign-in may take them)" || return 0
    keep=$(jq -c --arg t "$AUTHENTIK_TOKEN_BACKEND" '{backends: map(select(. != $t))}' <<<"$backends")
    out=$(API_TIMEOUT=$AUTHENTIK_STAGE_WAIT ak_api PATCH "/stages/password/$pk/" "$keep") || true
    # read back either way: a write with no answer may still have been made (found live Nov 2026)
    cur=$(authentik_web_backends 2>/dev/null) || cur=""
    if [[ -n "$cur" ]] && ! jq -e --arg t "$AUTHENTIK_TOKEN_BACKEND" 'index($t)' <<<"${cur#*$'\t'}" >/dev/null; then
        ok "authentik: the portal's website now refuses app passwords"
    else
        wfail "authentik did not stop its website taking app passwords: $(oneline "$out")"
    fi
}

AUTHENTIK_TOKEN_LIFETIME_ATTR=goauthentik.io/user/token-maximum-lifetime   # a group's: the longest an app password its people make may last
AUTHENTIK_APP_PASSWORD_LIFETIME=days=365   # with LDAP_APP_PASSWORDS=yes; authentik's own limit is a day
AUTHENTIK_APP_PASSWORD_GROUPS=("$PORTAL_FRONTEND" "$PORTAL_ADMIN")
authentik_group_lifetimes() { # -> "NAME<TAB>PK<TAB>LIFETIME" per group in AUTHENTIK_APP_PASSWORD_GROUPS (LIFETIME "-" when unset); rc 1 unreadable or a group missing
    local g out line
    for g in "${AUTHENTIK_APP_PASSWORD_GROUPS[@]}"; do
        out=$(ak_api GET "/core/groups/?name=$g&include_users=false") || return 1
        line=$(jq -r --arg n "$g" --arg a "$AUTHENTIK_TOKEN_LIFETIME_ATTR" \
            '[.results[] | select(.name == $n)][0] // empty | "\(.name)\t\(.pk)\t\(.attributes[$a] // "-")"' <<<"$out") || return 1
        [[ -n "$line" ]] || return 1
        echo "$line"
    done
}

wire_authentik_app_password_lifetime() { # with LDAP_APP_PASSWORDS=yes, a person's app passwords may last a year; with no, authentik's own day
    # A group attribute, merged in through the API: the blueprint would set a
    # group's attributes whole, over any an admin added (docs/design-access.md).
    local want lines name pk have out attrs
    want=-; [[ "$(env_get LDAP_APP_PASSWORDS)" == yes ]] && want=$AUTHENTIK_APP_PASSWORD_LIFETIME
    lines=$(authentik_group_lifetimes) || { wfail "authentik: the groups $(IFS=,; echo "${AUTHENTIK_APP_PASSWORD_GROUPS[*]}") are unreadable — app passwords' lifetime not checked"; return 0; }
    while IFS=$'\t' read -r name pk have; do
        [[ "$have" == "$want" ]] && continue
        w_would "authentik: $name: app passwords may last $( [[ "$want" == - ]] && echo "a day (authentik's own limit)" || echo "a year")" || continue
        out=$(ak_api GET "/core/groups/$pk/?include_users=false") || { wfail "authentik: group $name unreadable: $(oneline "$out")"; continue; }
        attrs=$(jq -c --arg a "$AUTHENTIK_TOKEN_LIFETIME_ATTR" --arg v "$want" \
            '.attributes // {} | if $v == "-" then del(.[$a]) else .[$a] = $v end | {attributes: .}' <<<"$out")
        out=$(ak_api PATCH "/core/groups/$pk/" "$attrs") || true
    done <<<"$lines"
    # read back: what authentik holds is the answer, whatever the writes said
    lines=$(authentik_group_lifetimes) || { wfail "authentik: the groups are unreadable after the change: $(oneline "${out:-}")"; return 0; }
    if awk -F'\t' -v w="$want" '$3 != w { bad=1 } END { exit !bad }' <<<"$lines"; then
        (( WIRE_DRY )) || wfail "authentik did not take the app-password lifetime on $(awk -F'\t' -v w="$want" '$3 != w { print $1 }' <<<"$lines" | paste -sd, -): $(oneline "${out:-}")"
    else
        ok "authentik: app passwords $( [[ "$want" == - ]] && echo "refused by Jellyfin; any made last a day at most" || echo "taken by Jellyfin, for up to a year")"
    fi
}

authentik_ldap_backends() { # -> the BACKENDS-JSON of the LDAP bind's own password step ("" when missing); rc 1 unreadable
    local out
    out=$(ak_api GET "/stages/password/?name=mediastack-ldap-password") || return 1
    jq -c '[.results[] | select(.name == "mediastack-ldap-password")][0].backends // empty' <<<"$out" || return 1
}

authentik_app_passwords_doctor() { # doctor: Jellyfin's sign-in and the groups' lifetime follow LDAP_APP_PASSWORDS
    local lb lt want_b=false want_l=-
    [[ "$(env_get LDAP_APP_PASSWORDS)" == yes ]] && { want_b=true; want_l=$AUTHENTIK_APP_PASSWORD_LIFETIME; }
    if ! lb=$(authentik_ldap_backends) || ! lt=$(authentik_group_lifetimes); then
        warn "authentik: Jellyfin's sign-in step or the groups are unreadable — app passwords not checked"; return 0
    fi
    [[ -n "$lb" ]] || return 0   # no LDAP bind step yet: the portal's setup reports that
    if [[ "$(jq --arg t "$AUTHENTIK_TOKEN_BACKEND" 'index($t) != null' <<<"$lb")" != "$want_b" ]]; then
        d_fail "authentik: Jellyfin's sign-in $( [[ "$want_b" == true ]] && echo refuses || echo takes) app passwords, but LDAP_APP_PASSWORDS=$(env_get LDAP_APP_PASSWORDS)" \
            "the portal's setup has not been applied with the current setting" \
            "./mediastack.sh up, then ./mediastack.sh wire authentik"
    elif awk -F'\t' -v w="$want_l" '$3 != w { bad=1 } END { exit !bad }' <<<"$lt"; then
        d_fail "authentik: how long an app password may last does not match LDAP_APP_PASSWORDS=$(env_get LDAP_APP_PASSWORDS)" \
            "$( [[ "$want_b" == true ]] && echo "a person's app passwords last a day at most" || echo "a group allows more than authentik's own day, for passwords Jellyfin refuses")" \
            "./mediastack.sh wire authentik"
    else ok "authentik: app passwords $( [[ "$want_b" == true ]] && echo "taken by Jellyfin, for up to a year" || echo "refused by Jellyfin (LDAP_APP_PASSWORDS=no)")"; fi
}

authentik_email_ready() { smtp_configured && [[ "$(state_get SMTP_TESTED)" == "$(smtp_fingerprint)" ]]; }   # the current settings passed `email test`

authentik_recovery_targets() { # -> one line per place the reset flow is linked: "PATH FIELD CURRENT-FLOW-PK LABEL KEEP-JSON"
    # KEEP: what a write must send back unchanged — authentik refuses an
    # identification stage update without its user_fields or sources (its
    # check reads only the fields sent; found live, 2026.8)
    local out
    out=$(ak_api GET "/stages/identification/?name=$AUTHENTIK_SIGNIN_STAGE") || return 1
    jq -er --arg n "$AUTHENTIK_SIGNIN_STAGE" '[.results[] | select(.name == $n)][0]
        | "/stages/identification/\(.pk)/ recovery_flow \(.recovery_flow // "-") sign-in-page \({user_fields, sources} | tojson)"' <<<"$out" || return 1
    out=$(ak_api GET "/core/brands/?domain=authentik-default") || return 1
    jq -er '.results[0] | "/core/brands/\(.brand_uuid)/ flow_recovery \(.flow_recovery // "-") brand {}"' <<<"$out" || return 1
}

wire_authentik_recovery() { # "Forgot password?" on the sign-in page while email works; a recovery flow set in authentik's UI is left alone
    local out flow want targets path field cur label keep bad=0
    out=$(ak_api GET "/flows/instances/?slug=$AUTHENTIK_RECOVERY_FLOW") || { wfail "authentik: its flows are unreadable"; return 0; }
    flow=$(jq -r '.results[0].pk // empty' <<<"$out")
    [[ -n "$flow" ]] || { wfail "authentik: the password-reset flow ($AUTHENTIK_RECOVERY_FLOW) is missing — the blueprint creates it: ./mediastack.sh logs authentik --no-follow | grep -i blueprint"; return 0; }
    targets=$(authentik_recovery_targets) \
        || { wfail "authentik: its sign-in page ($AUTHENTIK_SIGNIN_STAGE) or brand is unreadable — the reset link cannot be set"; return 0; }
    want=-; authentik_email_ready && want=$flow
    while read -r path field cur label keep; do
        if [[ "$cur" == "$want" ]]; then continue
        elif [[ "$cur" != - && "$cur" != "$flow" ]]; then ok "authentik: a recovery flow set in its UI ($label) — untouched"; continue; fi
        if [[ "$want" == - ]]; then w_would "authentik: take the password-reset link off the $label (email is not set up, or its settings have not passed a test)" || continue
        else w_would "authentik: link the password-reset flow from the $label (email passed its test)" || continue; fi
        out=$(ak_api PATCH "$path" "$(jq -cn --arg f "$field" --arg v "$want" --argjson k "$keep" '$k + {($f): (if $v == "-" then null else $v end)}')") \
            || { wfail "authentik rejected the password-reset link on the $label: $(oneline "$out")"; bad=1; }
    done <<<"$targets"
    (( bad )) && return 0
    if [[ "$want" == - ]]; then
        if smtp_configured; then info "authentik: no \"Forgot password?\" link until these email settings pass a test: ./mediastack.sh email test <your address>"
        else info "authentik: no \"Forgot password?\" link without email — a locked-out person's way back: ./mediastack.sh reset-password <user>"; fi
    else ok "authentik: \"Forgot password?\" on the sign-in page — a reset link by email"; fi
}

authentik_recovery_doctor() { # doctor: "Forgot password?" shows exactly while email works
    local out flow targets shown=0 other=0 path field cur label
    out=$(ak_api GET "/flows/instances/?slug=$AUTHENTIK_RECOVERY_FLOW") && flow=$(jq -r '.results[0].pk // empty' <<<"$out") \
        && [[ -n "$flow" ]] && targets=$(authentik_recovery_targets) \
        || { warn "authentik: the password-reset link is unreadable — ./mediastack.sh wire authentik"; return 0; }
    while read -r path field cur label _; do
        [[ "$label" == sign-in-page ]] || continue
        [[ "$cur" == "$flow" ]] && shown=1
        [[ "$cur" != - && "$cur" != "$flow" ]] && other=1
    done <<<"$targets"
    if (( other )); then info "authentik: the sign-in page links a recovery flow set in its UI — not mediastack's"
    elif (( shown )) && ! authentik_email_ready; then
        d_fail "authentik: \"Forgot password?\" shows, but email is not set up or its settings have not passed a test" \
            "people asking for a reset get no email" "./mediastack.sh email test <your address> (or ./mediastack.sh wire authentik to take the link off)"
    elif (( ! shown )) && authentik_email_ready; then
        warn "authentik: email works but the sign-in page has no \"Forgot password?\" link — ./mediastack.sh wire authentik"
    elif (( shown )); then ok "authentik: \"Forgot password?\" on the sign-in page (email passed its test)"
    else info "authentik: no \"Forgot password?\" link (no tested email) — a locked-out person: ./mediastack.sh reset-password <user>"; fi
}

authentik_recovery_refresh() { # outside wire (email test, configure): the reset link follows the email settings now, when authentik is up
    svc_enabled authentik || return 0
    if [[ "$(c_health "$(svc_cname authentik)")" != healthy ]]; then
        info "authentik is not running — the sign-in page's reset link follows at the next: ./mediastack.sh wire authentik"
        return 0
    fi
    wire_authentik_recovery
}

wire_authentik_gate() { # the gate on the built-in outpost, the first admin in the admin group, the dashboard cards
    # 1. the gate's provider on the built-in outpost — added to what is there, never replacing it
    local out prov
    out=$(ak_api GET "/providers/proxy/?name__iexact=mediastack-gate") || { wfail "authentik: gate provider unreadable"; return 0; }
    prov=$(jq -r '.results[0].pk // empty' <<<"$out")
    [[ -n "$prov" ]] || { wfail "authentik: the gate provider (mediastack-gate) is missing — the blueprint creates it: ./mediastack.sh logs authentik --no-follow | grep -i blueprint"; return 0; }
    if authentik_gate_attached; then ok "authentik: the gate is on its built-in outpost"
    else authentik_outpost_add "the gate" "$prov" || true; fi   # a failure is counted (wfail); the step goes on
    # 1b. where that outpost sends browsers to sign in
    authentik_outpost_host
    # 2. the first admin joins the admin group once — after that, membership is yours to manage
    if [[ -z "$(state_get AUTHENTIK_ADMINS_SEEDED)" ]] && w_would "authentik: put akadmin in '$PORTAL_ADMIN' (the gate lets admins through)"; then
        local g u
        g=$(ak_group_pk "$PORTAL_ADMIN")
        u=$(ak_api GET "/core/users/?username=akadmin") && u=$(jq -r '.results[0].pk // empty' <<<"$u")
        if [[ -n "$g" && -n "$u" ]] && ak_api POST "/core/groups/$g/add_user/" "$(jq -cn --argjson u "$u" '{pk:$u}')" >/dev/null; then
            state_set AUTHENTIK_ADMINS_SEEDED 1; ok "authentik: akadmin is in '$PORTAL_ADMIN'"
        else wfail "authentik: could not add akadmin to '$PORTAL_ADMIN'"; fi
    fi
    # 3. dashboard cards: admin tools (the admin group), household apps (the household) — slugs mediastack-*: ours
    wire_authentik_cards
    # 4. the LDAP outpost's token: the outpost can only start with it
    wire_authentik_ldap_token
}

wire_authentik_ldap_token() { # fetch the mediastack-ldap outpost's token into .env; restart the outpost on a change
    local out pk key
    out=$(ak_api GET "/outposts/instances/?name__iexact=mediastack-ldap") || { wfail "authentik: outposts unreadable"; return 0; }
    pk=$(jq -r '.results[0].pk // empty' <<<"$out")
    [[ -n "$pk" ]] || { wfail "authentik: the LDAP outpost (mediastack-ldap) is missing — the blueprint creates it"; return 0; }
    out=$(ak_api GET "/core/tokens/ak-outpost-$pk-api/view_key/") || { wfail "authentik: the LDAP outpost's token is unreadable"; return 0; }
    key=$(jq -r '.key // empty' <<<"$out")
    [[ -n "$key" ]] || { wfail "authentik answered without the LDAP outpost's token"; return 0; }
    if [[ "$(env_get AUTHENTIK_LDAP_TOKEN)" == "$key" ]]; then ok "authentik: the LDAP outpost has its token"; return 0; fi
    w_would "authentik: give the LDAP outpost its token, then start it" || return 0
    env_set AUTHENTIK_LDAP_TOKEN "$key"
    # shellcheck disable=SC2034  # the render cache lives in the entrypoint (read by DC's callers)
    RENDERED_JSON=""
    # gate-ok: the LDAP outpost — sign-ins pause for seconds, nobody's use
    DC up -d --no-deps authentik-ldap >/dev/null && ok "authentik: LDAP outpost started with its token" \
        || wfail "the LDAP outpost did not start: ./mediastack.sh logs authentik"
}

ak_api_all() { # ak_api_all PATH -> {"results":[...]}: every page (authentik caps a page at its tenant's maximum, whatever page_size asks); rc 1 when a page is unreadable
    local p=1 out all="[]" sep='?'
    [[ "$1" != *'?'* ]] || sep='&'
    while :; do
        out=$(ak_api GET "$1${sep}page=$p&page_size=100") || { echo "$out"; return 1; }
        all=$(jq -c --argjson a "$all" '$a + (.results // [])' <<<"$out") || return 1
        p=$(jq -r '.pagination.next // 0' <<<"$out")
        (( p > 0 )) || break
    done
    jq -cn --argjson r "$all" '{results: $r}'
}

# wire's cards read each list once — the groups, the gates (proxy providers),
# the applications, every binding — not each app's own one call at a time:
# ~3 calls an app were ~80 s of an idle wire's 2 minutes on the test box (the audit,
# 26 Nov 2026). Taken at the start of wire_authentik_cards, dropped at its end.
# Whatever this run writes is read from authentik again, never from the
# snapshot: a card's rule is read back before its gate reaches the outpost.
AK_SNAP_GROUPS=""; AK_SNAP_PROXY=""; AK_SNAP_APPS=""; AK_SNAP_BINDINGS=""; AK_SNAP_DIRTY=" "; AK_SNAP_WHY=""
ak_snapshot_take() { # rc 1 with AK_SNAP_WHY when a list is unreadable (not printed: a $( ) would lose the snapshot)
    local g p a b
    AK_SNAP_WHY=""
    g=$(ak_api_all "/core/groups/?include_users=false") || { AK_SNAP_WHY="groups: $(oneline "$g")"; ak_snapshot_drop; return 1; }
    p=$(ak_api_all "/providers/proxy/") || { AK_SNAP_WHY="gates: $(oneline "$p")"; ak_snapshot_drop; return 1; }
    a=$(ak_api_all "/core/applications/?superuser_full_list=true") || { AK_SNAP_WHY="applications: $(oneline "$a")"; ak_snapshot_drop; return 1; }
    b=$(ak_api_all "/policies/bindings/") || { AK_SNAP_WHY="bindings: $(oneline "$b")"; ak_snapshot_drop; return 1; }
    AK_SNAP_GROUPS=$g; AK_SNAP_PROXY=$p; AK_SNAP_APPS=$a; AK_SNAP_BINDINGS=$b; AK_SNAP_DIRTY=" "
}
ak_snapshot_drop() { AK_SNAP_GROUPS=""; AK_SNAP_PROXY=""; AK_SNAP_APPS=""; AK_SNAP_BINDINGS=""; AK_SNAP_DIRTY=" "; }
ak_written() { AK_SNAP_DIRTY+="$* "; }   # ak_written KEY... — an application (slug or pk) this run changed: read from authentik from now on
ak_app_of() { # ak_app_of SLUG -> the application (rc 1: none, or unreadable)
    if [[ -n "$AK_SNAP_APPS" && "$AK_SNAP_DIRTY" != *" $1 "* ]]; then
        jq -ce --arg sl "$1" '[.results[] | select(.slug == $sl)][0] // empty' <<<"$AK_SNAP_APPS"; return
    fi
    ak_api GET "/core/applications/$1/"
}
ak_bindings_of() { # ak_bindings_of TARGET-PK -> {"results":[...]}: its bindings (rc 1: unreadable)
    if [[ -n "$AK_SNAP_BINDINGS" && "$AK_SNAP_DIRTY" != *" $1 "* ]]; then
        jq -c --arg t "$1" '{results: [.results[] | select(.target == $t)]}' <<<"$AK_SNAP_BINDINGS"; return
    fi
    ak_api GET "/policies/bindings/?target=$1"
}
ak_proxy_named() { # ak_proxy_named NAME -> {"results":[...]}: the proxy provider so named, any case (rc 1: unreadable)
    if [[ -n "$AK_SNAP_PROXY" ]]; then
        jq -c --arg n "$1" '{results: [.results[] | select((.name | ascii_downcase) == ($n | ascii_downcase))]}' <<<"$AK_SNAP_PROXY"; return
    fi
    ak_api GET "/providers/proxy/?name__iexact=$1"
}

ak_group_pk() { # ak_group_pk NAME -> its pk (exact name, not a lookalike)
    local g
    if [[ -n "$AK_SNAP_GROUPS" ]]; then g=$AK_SNAP_GROUPS
    else g=$(ak_api GET "/core/groups/?search=$(jq -rn --arg n "$1" '$n | @uri')") || return 1; fi   # a name may hold a space ("authentik Admins")
    jq -r --arg n "$1" '[.results[]? | select(.name == $n) | .pk][0] // empty' <<<"$g"
}

ak_group_name() { # ak_group_name PK -> its name (the pk itself when it cannot be read: a message's label, never a key)
    local g n=""
    if [[ -n "$AK_SNAP_GROUPS" ]]; then g=$AK_SNAP_GROUPS; n=$(jq -r --arg p "$1" '[.results[]? | select(.pk == $p) | .name][0] // empty' <<<"$g"); fi
    [[ -n "$n" ]] || n=$(ak_api GET "/core/groups/$1/" 2>/dev/null | jq -r '.name // empty' 2>/dev/null) || n=""
    echo "${n:-$1}"
}

ak_flow_pk() { # ak_flow_pk SLUG -> its pk
    local f; f=$(ak_api GET "/flows/instances/?slug=$1") || return 1
    jq -r '.results[0].pk // empty' <<<"$f"
}

authentik_outpost_host_get() { # -> the built-in outpost's authentik_host (empty: unset); rc 1 when unreadable
    local out; out=$(ak_api GET "/outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") || return 1
    jq -r '.results[0].config.authentik_host // ""' <<<"$out"
}

authentik_outpost_host() { # the built-in outpost sends browsers to the portal to sign in — its authentik_host, merged into the rest of its config
    # unset (a fresh install), it sends them to localhost: every gate and
    # household gate fails for anyone not already signed in (found live)
    local out outpost cfg want
    want=$(authentik_portal)
    out=$(ak_api GET "/outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") || { wfail "authentik: built-in outpost unreadable"; return 0; }
    outpost=$(jq -r '.results[0].pk // empty' <<<"$out"); cfg=$(jq -c '.results[0].config // {}' <<<"$out")
    [[ -n "$outpost" ]] || { wfail "authentik: its built-in outpost is missing"; return 0; }
    if [[ "$(jq -r '.authentik_host // ""' <<<"$cfg")" == "$want" ]]; then ok "authentik: its built-in outpost sends sign-ins to $want"; return 0; fi
    w_would "authentik: its built-in outpost sends sign-ins to $want (unset, it sends browsers to localhost)" || return 0   # addr-ok: authentik's fallback, named in a message
    ak_api PATCH "/outposts/instances/$outpost/" "$(jq -cn --argjson c "$cfg" --arg h "$want" '{config: ($c + {authentik_host: $h})}')" >/dev/null \
        && ok "authentik: its built-in outpost sends sign-ins to $want" \
        || wfail "authentik refused its built-in outpost's sign-in address"
    return 0
}

authentik_outpost_add() { # authentik_outpost_add LABEL PROVIDER-PK... — beside what is on the built-in outpost, never replacing it; one write
    # One write for them all: each write sends the whole list, so writes one
    # after another could each undo the last when an answer comes late (seen
    # live 16 Nov 2026: writes answered after 20s, and landed). A write with no
    # answer is read back before it counts as a failure.
    local label="$1" out outpost provs missing; shift
    out=$(ak_api GET "/outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") || { wfail "authentik: built-in outpost unreadable: $(oneline "$out")"; return 1; }
    outpost=$(jq -r '.results[0].pk // empty' <<<"$out"); provs=$(jq -c '.results[0].providers // []' <<<"$out")
    [[ -n "$outpost" ]] || { wfail "authentik: its built-in outpost is missing"; return 1; }
    missing=$(printf '%s\n' "$@" | jq -sc --argjson ps "$provs" 'map(tonumber) | unique | map(select(. as $p | $ps | index($p) | not))')
    [[ "$missing" == "[]" ]] && return 0
    w_would "authentik: put $label on its built-in outpost" || return 0
    if out=$(API_TIMEOUT=$AUTHENTIK_STAGE_WAIT ak_api PATCH "/outposts/instances/$outpost/" "$(jq -cn --argjson ps "$provs" --argjson m "$missing" '{providers: ($ps + $m)}')"); then
        ok "authentik: $label attached"; return 0
    fi
    if ak_api GET "/outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded" 2>/dev/null \
        | jq -e --argjson m "$missing" '.results[0].providers as $ps | all($m[]; . as $p | $ps | index($p) != null)' >/dev/null 2>&1; then
        ok "authentik: $label attached (its answer came late — read back)"; return 0
    fi
    wfail "authentik did not attach $label to its outpost: $(oneline "$out")"; return 1
}

authentik_rename_check() { # authentik_rename_check wfail|d_fail — a group still under its old name: the rename did not happen
    local old
    old=$(authentik_old_groups) || { warn "authentik: its groups are unreadable — the rename to $PORTAL_FRONTEND/$PORTAL_ADMIN unchecked"; return 0; }
    [[ -n "$old" ]] || return 0
    local what why
    what="authentik: the portal's groups are not renamed — still there: $(paste -sd' ' - <<<"$old")"
    why="people in it are not in $PORTAL_FRONTEND/$PORTAL_ADMIN: refused by Jellyfin, the gates and the panel"
    if [[ "$1" == d_fail ]]; then d_fail "$what" "$why" "./mediastack.sh logs authentik --no-follow | grep -i blueprint"
    else wfail "$what — $why (the blueprint's log: ./mediastack.sh logs authentik --no-follow | grep -i blueprint)"; fi
}

authentik_app_gates_doctor() { # doctor: each gated app on its own gate; none of our cards both gated and unbound (open to everyone signed in)
    local out apps provs s missing="" open="" a pk
    out=$(ak_api GET "/outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") || { warn "authentik: its built-in outpost is unreadable — the apps' gates unchecked"; return 0; }
    provs=$(jq -c '.results[0].providers // []' <<<"$out")
    apps=$(ak_api_all "/core/applications/?superuser_full_list=true") || { warn "authentik: applications unreadable — the apps' gates unchecked"; return 0; }
    for s in $(authentik_gated) $(for a in $(authentik_household); do [[ -n "$(svc_label "$a" mediastack.auth.group)" ]] && echo "$a"; done); do
        pk=$(jq -r --arg sl "mediastack-app-$s" '[.results[] | select(.slug == $sl)][0].provider // empty' <<<"$apps")
        [[ -n "$pk" ]] && jq -e --argjson p "$pk" 'index($p) != null' <<<"$provs" >/dev/null || missing+="$s "
    done
    # every rule in one listing, matched to the cards in jq: a call per card
    # was ~0.7 s each in authentik, the longest wait in doctor (8.8 s, the test box, Dec 2026)
    if out=$(ak_api_all "/policies/bindings/"); then
        open=$(jq -rs '.[1].results as $b | [$b[].target] as $t
            | .[0].results[] | select((.slug | startswith("mediastack-app-")) and .provider != null)
            | select(.pk as $p | $t | index($p) == null) | .slug' <<<"$apps"$'\n'"$out" | tr '\n' ' ')
    else warn "authentik: its rules are unreadable — whether each card has one is unchecked: $(oneline "$out")"; fi
    [[ -z "$open" ]] || d_fail "authentik: cards with no rule: ${open% }" \
        "an application with no binding lets everyone signed in to the portal through" "./mediastack.sh wire authentik"
    if [[ -n "$missing" ]]; then
        d_fail "authentik: not on a gate of their own: ${missing% }" \
            "the admin gate decides for them instead: $PORTAL_ADMIN only — the household is refused a household app" "./mediastack.sh wire authentik"
    else ok "authentik: every gated app has a gate of its own, its card saying who may open it"; fi
}

# how long a gate keeps someone signed in to its app before asking the portal
# again: authentik's own default is an hour, and a tab left open past it fails
# every call it makes until reloaded (its calls are redirected to the portal,
# which a page's background call cannot follow — found live, Nov 2026). A day,
# because nothing waits on it to lock anyone out: signing out of the portal,
# and losing an app (access, people-sync), end their sessions there and then
# (signin_sessions_end). The shared gate's, in the blueprint, says the same.
AUTHENTIK_TOKEN_VALIDITY="hours=24"

ak_app_provider_read() { # ak_app_provider_read NAME FIELD -> that field of the proxy provider so named (empty: none, or unreadable)
    ak_api GET "/providers/proxy/?name__iexact=$1" 2>/dev/null | jq -r --arg f "$2" '.results[0][$f] // empty | tostring' 2>/dev/null || true
}

authentik_app_header() { # authentik_app_header SVC PROVIDER-PK — its sign-in header (mediastack.auth.header), when not authentik's own: a scope mapping adding it to the gate's answer, on its provider
    # authentik's forward auth answers with X-authentik-username always; another
    # name comes from the provider's ak_proxy mapping (additionalHeaders), which
    # Traefik's <router>-gate then copies onto the request (edge_generic_middlewares)
    local s=$1 pk=$2 h name mp out have expr
    h=$(svc_label "$s" mediastack.auth.header)
    [[ -n "$h" && "$h" != X-authentik-username ]] || return 0
    [[ -n "$pk" ]] || return 0   # a dry run: no provider yet
    name="mediastack-header-${h,,}"
    out=$(ak_api GET "/propertymappings/provider/scope/?name=$name") || { wfail "authentik: its scope mappings are unreadable: $(oneline "$out")"; return 1; }
    mp=$(jq -r '.results[0].pk // empty' <<<"$out")
    if [[ -z "$mp" ]]; then
        w_would "authentik: a mapping that passes the portal's username in $h ($s's sign-in)" || return 1
        expr=$(printf 'return {"ak_proxy": {"user_attributes": {"additionalHeaders": {"%s": request.user.username}}}}' "$h")
        out=$(ak_api POST /propertymappings/provider/scope/ "$(jq -cn --arg n "$name" --arg e "$expr" '{name:$n, scope_name:"ak_proxy", expression:$e, description:"mediastack: the portal username in a header an app trusts"}')") \
            || { wfail "authentik refused the mapping for $h: $(oneline "$out")"; return 1; }
        mp=$(jq -r '.pk // empty' <<<"$out")
    fi
    have=$(ak_api GET "/providers/proxy/$pk/") || { wfail "authentik: $s's gate is unreadable: $(oneline "$have")"; return 1; }
    if jq -e --arg m "$mp" '(.property_mappings // []) | index($m)' <<<"$have" >/dev/null; then ok "authentik: $s's gate passes the username in $h"; return 0; fi
    w_would "authentik: $s's gate passes the username in $h" || return 1
    out=$(ak_api PATCH "/providers/proxy/$pk/" "$(jq -c --arg m "$mp" '{mode: "forward_single", property_mappings: ((.property_mappings // []) + [$m] | unique)}' <<<"$have")") \
        || { wfail "authentik did not add $h to $s's gate: $(oneline "$out")"; return 1; }
    ok "authentik: $s's gate passes the username in $h"
}

authentik_app_provider() { # authentik_app_provider SVC -> APP_PK: the app's own gate (forward auth for its one address) — not put on the outpost here
    # the pk comes back in APP_PK (not stdout: a $(…) subshell would lose wire's failure count)
    APP_PK=""
    # every update carries mode: authentik checks a partial update as if the
    # provider were a full proxy (mode defaults to it) and asks for an internal
    # host (its ProxyProviderSerializer.validate; refused live, 16 Nov 2026)
    local s="$1" name="mediastack-app-$1" url out pk host tv want=$AUTHENTIK_TOKEN_VALIDITY
    url=$(svc_url "$s")
    out=$(ak_proxy_named "$name") || { wfail "authentik: providers unreadable"; return 1; }
    pk=$(jq -r '.results[0].pk // empty' <<<"$out"); host=$(jq -r '.results[0].external_host // empty' <<<"$out")
    tv=$(jq -r '.results[0].access_token_validity // empty' <<<"$out")
    if [[ -z "$pk" ]]; then
        # Navidrome's household gate before Nov 2026: the same provider, renamed in place (its sessions kept)
        out=$(ak_proxy_named "mediastack-house-$s") || { wfail "authentik: providers unreadable"; return 1; }
        pk=$(jq -r '.results[0].pk // empty' <<<"$out")
        if [[ -n "$pk" ]]; then
            w_would "authentik: $s's household gate becomes its own gate ($name)" || return 1
            out=$(API_TIMEOUT=$AUTHENTIK_STAGE_WAIT ak_api PATCH "/providers/proxy/$pk/" "$(jq -cn --arg n "$name" --arg u "$url" --arg v "$want" '{name:$n, mode:"forward_single", external_host:$u, access_token_validity:$v}')") \
                || [[ "$(ak_app_provider_read "$name" pk)" == "$pk" ]] \
                || { wfail "authentik did not rename $s's household gate: $(oneline "$out")"; return 1; }
            host=$url; tv=$want
        fi
    fi
    if [[ -z "$pk" ]]; then
        local az inv
        w_would "authentik: a gate of its own for $s ($url)" || return 1
        az=$(ak_flow_pk default-provider-authorization-implicit-consent); inv=$(ak_flow_pk default-provider-invalidation-flow)
        [[ -n "$az" && -n "$inv" ]] || { wfail "authentik: its default provider flows are missing"; return 1; }
        if out=$(API_TIMEOUT=$AUTHENTIK_STAGE_WAIT ak_api POST /providers/proxy/ "$(jq -cn --arg n "$name" --arg u "$url" --arg a "$az" --arg i "$inv" --arg v "$want" \
            '{name:$n, mode:"forward_single", external_host:$u, authorization_flow:$a, invalidation_flow:$i, access_token_validity:$v}')"); then
            pk=$(jq -r '.pk // empty' <<<"$out")
        else
            pk=$(ak_app_provider_read "$name" pk)   # made after all, its answer late (read back, never made twice)
            [[ -n "$pk" ]] || { wfail "authentik did not make $s's gate: $(oneline "$out")"; return 1; }
        fi
    elif [[ "$host" != "$url" || "$tv" != "$want" ]]; then
        if [[ "$host" != "$url" ]]; then w_would "authentik: move $s's gate to $url (its address changed)" || return 1
        else w_would "authentik: $s's gate keeps a sign-in for $want (was ${tv:-unset})" || return 1; fi
        out=$(API_TIMEOUT=$AUTHENTIK_STAGE_WAIT ak_api PATCH "/providers/proxy/$pk/" "$(jq -cn --arg u "$url" --arg v "$want" '{mode:"forward_single", external_host:$u, access_token_validity:$v}')") \
            || [[ "$(ak_app_provider_read "$name" external_host)|$(ak_app_provider_read "$name" access_token_validity)" == "$url|$want" ]] \
            || { wfail "authentik did not update $s's gate: $(oneline "$out")"; return 1; }
    fi
    APP_PK=$pk
}

ak_app_group_delete() { # ak_app_group_delete SVC — app-<svc>, the people given that one app, gone (disable --purge); none is said
    local n="app-$1" pk
    pk=$(ak_group_pk "$n") || { wfail "authentik: its groups are unreadable — $n not deleted"; return 0; }
    [[ -n "$pk" ]] || { info "authentik: no group $n"; return 0; }
    if ak_api DELETE "/core/groups/$pk/" >/dev/null; then ok "authentik: group $n deleted"
    else wfail "authentik: group $n could not be deleted"; fi
}

ak_app_group() { # ak_app_group SVC -> APP_GROUP: the pk of app-<svc>, made when missing — the people given that one app
    APP_GROUP=""
    local n="app-$1" pk out
    pk=$(ak_group_pk "$n") || { wfail "authentik: groups unreadable"; return 1; }
    if [[ -z "$pk" ]]; then
        w_would "authentik: a group $n (for people given $1 on its own)" || return 1
        out=$(ak_api POST /core/groups/ "$(jq -cn --arg n "$n" '{name:$n, is_superuser:false}')") \
            || { wfail "authentik refused the group $n: $(head -c160 <<<"$out")"; return 1; }
        pk=$(jq -r '.pk // empty' <<<"$out")
        [[ -n "$pk" ]] || { wfail "authentik made the group $n but gave no pk back"; return 1; }
        if [[ -n "$AK_SNAP_GROUPS" ]]; then AK_SNAP_GROUPS=$(jq -c --arg n "$n" --arg p "$pk" '.results += [{name: $n, pk: $p}]' <<<"$AK_SNAP_GROUPS"); fi   # the list read at the start, with the one made
    fi
    APP_GROUP=$pk
}

ak_card_bound() { # ak_card_bound SLUG GROUP-PK... -> 0 when the card exists and each group is bound to it (read back, not assumed)
    local app pk bind g
    app=$(ak_app_of "$1") || return 1
    pk=$(jq -r '.pk // empty' <<<"$app"); [[ -n "$pk" ]] || return 1
    bind=$(ak_bindings_of "$pk") || return 1
    for g in "${@:2}"; do jq -e --arg g "$g" 'any(.results[]?; .group == $g)' <<<"$bind" >/dev/null || return 1; done
}

authentik_gates_attach() { # the gates collected in APP_GATES onto the built-in outpost, in one write — those not on it yet, named
    (( ${#APP_GATES[@]} )) || return 0
    local out provs g names="" pks=()
    out=$(ak_api GET "/outposts/instances/?managed__iexact=goauthentik.io/outposts/embedded") || { wfail "authentik: built-in outpost unreadable: $(oneline "$out")"; return 0; }
    provs=$(jq -c '.results[0].providers // []' <<<"$out")
    for g in "${APP_GATES[@]}"; do
        jq -e --argjson p "${g#*=}" 'index($p) != null' <<<"$provs" >/dev/null && continue
        names+="${names:+, }${g%%=*}"; pks+=("${g#*=}")
    done
    (( ${#pks[@]} )) || return 0
    authentik_outpost_add "the gates of $names" "${pks[@]}" || true
}

ak_app_gate() { # ak_app_gate ALL SVC SECTION GROUP-PK... — the app's own gate, its card carrying the rule, on the outpost last
    # an authentik application with no binding admits everyone signed in: the
    # provider reaches the outpost only once its card's bindings are read back
    local all="$1" s="$2" section="$3"; shift 3
    ak_app_group "$s" || return 0
    authentik_app_provider "$s" || return 0
    authentik_app_header "$s" "$APP_PK" || return 0
    ak_card "$all" "mediastack-app-$s" "$(svc_title "$s")" "$(svc_card_url "$s")" "$(svc_label "$s" mediastack.desc)" "$section" "$APP_PK" "$@" "$APP_GROUP"
    if (( ! WIRE_DRY )) && ! ak_card_bound "mediastack-app-$s" "$@" "$APP_GROUP"; then
        wfail "authentik: $s's card does not carry its rule — its gate stays off the outpost (the admin gate keeps deciding)"; return 0
    fi
    APP_GATES+=("$s=$APP_PK")   # put on the outpost together, once every card is done (wire_authentik_cards)
}

ak_card() { # ak_card ALL SLUG NAME URL DESC SECTION PROVIDER GROUP-PK... — a dashboard card only those groups see
    # AK_CARDS_QUIET=1: only a card that changed is reported (access tier)
    local all="$1" slug="$2" name="$3" url="$4" desc="$5" section="$6" prov="$7" have body app bind g changed=0
    shift 7
    body=$(jq -cn --arg n "$name" --arg sl "$slug" --arg u "$url" --arg d "$desc" --arg sec "$section" --arg p "$prov" \
        '{name:$n, slug:$sl, meta_launch_url:$u, meta_description:$d, meta_publisher:"mediastack", group:$sec,
          open_in_new_tab:true, policy_engine_mode:"any"} + (if $p != "" then {provider: ($p|tonumber)} else {} end)')
    have=$(jq -c --arg sl "$slug" '[.results[] | select(.slug == $sl)][0] // empty' <<<"$all")
    if [[ -z "$have" ]]; then
        w_would "authentik: add the $section card for $name" || return 0
        app=$(ak_api POST /core/applications/ "$body") || { wfail "authentik refused the card for $name: $(head -c160 <<<"$app")"; return 0; }
        changed=1; ak_written "$slug" "$(jq -r '.pk' <<<"$app")"
    elif [[ "$(jq -r '.meta_launch_url' <<<"$have")" != "$url" || "$(jq -r '.provider // "" | tostring' <<<"$have" | sed 's/^null$//')" != "$prov" \
            || "$(jq -r '.group // ""' <<<"$have")" != "$section" ]]; then
        w_would "authentik: update $name's card" || return 0
        app=$(ak_api PATCH "/core/applications/$slug/" "$body") || { wfail "authentik refused to update $name's card"; return 0; }
        changed=1; ak_written "$slug" "$(jq -r '.pk' <<<"$app")"
    else
        app=$have
    fi
    bind=$(ak_bindings_of "$(jq -r '.pk' <<<"$app")") || { wfail "authentik: bindings unreadable"; return 0; }
    for g in "$@"; do
        jq -e --arg g "$g" '.results[] | select(.group == $g)' <<<"$bind" >/dev/null && continue
        ak_api POST /policies/bindings/ "$(jq -cn --arg t "$(jq -r '.pk' <<<"$app")" --arg g "$g" '{target:$t, group:$g, order:0}')" >/dev/null \
            || { wfail "authentik: could not limit $name's card"; return 0; }
        changed=1; ak_written "$slug" "$(jq -r '.pk' <<<"$app")"
    done
    if (( changed || ! ${AK_CARDS_QUIET:-0} )); then ok "authentik: $name card ($section)"; fi
}

ak_card_unbind() { # ak_card_unbind SLUG GROUP-PK [NAME] — that group's binding off our application (its app's tier moved away from it)
    local app pk bind b n=${3:-${1#mediastack-app-}}
    app=$(ak_app_of "$1") || return 0   # no card yet: nothing bound
    pk=$(jq -r '.pk // empty' <<<"$app"); [[ -n "$pk" ]] || return 0
    bind=$(ak_bindings_of "$pk") || { wfail "authentik: $n's rule is unreadable: $(oneline "$bind")"; return 0; }
    for b in $(jq -r --arg g "$2" '.results[]? | select(.group == $g) | .pk' <<<"$bind"); do
        w_would "authentik: $n is for $PORTAL_ADMIN only — the household's binding goes" || return 0
        ak_api DELETE "/policies/bindings/$b/" >/dev/null || { wfail "authentik refused to take the household off $n"; return 0; }
        ak_written "$1" "$pk"
        ok "authentik: $n — the household's binding removed (its tier: $PORTAL_ADMIN)"
    done
}

AK_LDAP_APP=mediastack-ldap   # the LDAP application Jellyfin signs people in through (the blueprint's app-ldap)
ak_rule_bind() { # ak_rule_bind SLUG NAME GROUP-PK... — each group bound to an application that exists (read back), the rest left
    local app pk bind g gname
    app=$(ak_app_of "$1") || { wfail "authentik: $2 is unreadable (has the portal's setup applied? ./mediastack.sh doctor): $(oneline "$app")"; return 1; }
    pk=$(jq -r '.pk // empty' <<<"$app"); [[ -n "$pk" ]] || { wfail "authentik: $2 has no application yet"; return 1; }
    bind=$(ak_bindings_of "$pk") || { wfail "authentik: $2's rule is unreadable: $(oneline "$bind")"; return 1; }
    for g in "${@:3}"; do
        jq -e --arg g "$g" 'any(.results[]?; .group == $g)' <<<"$bind" >/dev/null && continue
        gname=$(ak_group_name "$g")
        w_would "authentik: $2 admits the group $gname (its rule)" || continue
        ak_api POST /policies/bindings/ "$(jq -cn --arg t "$pk" --arg g "$g" '{target:$t, group:$g, order:0}')" >/dev/null \
            || { wfail "authentik refused a group on $2"; return 1; }
        ak_written "$1" "$pk"
        ok "authentik: $2 admits the group $gname (its rule)"
    done
    (( WIRE_DRY )) || ak_card_bound "$1" "${@:3}" || { wfail "authentik answered, but $2 does not carry its rule"; return 1; }
}

ak_ldap_rule() { # ak_ldap_rule ADMIN-PK FRONTEND-PK — Jellyfin's sign-in (the LDAP application) admits who may open Jellyfin (decision 11)
    # the blueprint keeps the admin group's and the search account's
    # bindings; the household's is wire's, by Jellyfin's tier (a re-applied
    # blueprint would put back what a tier move took off)
    svc_enabled jellyfin || return 0
    ak_app_group jellyfin || return 0
    if [[ "$(svc_tier jellyfin)" == frontend ]]; then ak_rule_bind "$AK_LDAP_APP" "Jellyfin's sign-in" "$1" "$2" "$APP_GROUP"
    else ak_rule_bind "$AK_LDAP_APP" "Jellyfin's sign-in" "$1" "$APP_GROUP" && ak_card_unbind "$AK_LDAP_APP" "$2" "Jellyfin's sign-in"; fi
    return 0
}

ak_signin_rule() { # ak_signin_rule ALL SVC ADMIN-PK FRONTEND-PK — a gated tool's own sign-in (the blueprint's mediastack-signin-<svc>, when it has one) admits whoever its card does
    # the gate already decides who reaches the tool; its sign-in says the
    # same, so a tier or a grant moves both (the blueprint binds admin)
    local s="$2" slug="mediastack-signin-$2"
    jq -e --arg sl "$slug" 'any(.results[]?; .slug == $sl)' <<<"$1" >/dev/null || return 0
    ak_app_group "$s" || return 0
    if [[ "$(svc_tier "$s")" == frontend ]]; then ak_rule_bind "$slug" "$s's sign-in" "$3" "$4" "$APP_GROUP"
    else ak_rule_bind "$slug" "$s's sign-in" "$3" "$APP_GROUP" && ak_card_unbind "$slug" "$4" "$s's sign-in"; fi
    return 0
}

ak_card_prune() { # ak_card_prune ALL PREFIX WANTED... — cards mediastack made for services no longer wanted leave
    local all="$1" prefix="$2" slug; shift 2
    for slug in $(jq -r --arg p "$prefix" '.results[].slug | select(startswith($p))' <<<"$all"); do
        [[ " $* " == *" ${slug#"$prefix"} "* ]] && continue
        w_would "authentik: remove the card $slug (${slug#"$prefix"} is not served this way any more)" || continue
        ak_api DELETE "/core/applications/$slug/" >/dev/null && ok "authentik: card $slug removed" \
            || wfail "authentik refused to remove the card $slug"
    done
}

wire_authentik_cards() { # every gated app its own gate and card; household apps for the household (and admins); ours only, by slug prefix
    ak_snapshot_take || { wfail "authentik: its $AK_SNAP_WHY unreadable"; return 0; }
    wire_authentik_cards_ || true
    ak_snapshot_drop
    return 0
}
wire_authentik_cards_() {
    local all adm mu s prov
    APP_GATES=()   # name=provider-pk of every gate whose card's rule is in: ak_app_gate fills it
    all=$AK_SNAP_APPS
    adm=$(ak_group_pk "$PORTAL_ADMIN"); mu=$(ak_group_pk "$PORTAL_FRONTEND")
    [[ -n "$adm" && -n "$mu" ]] || { wfail "authentik: groups '$PORTAL_ADMIN'/'$PORTAL_FRONTEND' missing (the blueprint makes them — has it applied? ./mediastack.sh doctor)"; return 0; }
    # every app behind the gate by its tier: frontend — the household and its
    # admins, on the Media shelf; admin — admins only, with the tools
    for s in $(authentik_gate_apps); do
        if [[ "$(svc_tier "$s")" == frontend ]]; then ak_app_gate "$all" "$s" Media "$mu" "$adm"
        else ak_app_gate "$all" "$s" "Admin tools" "$adm"; ak_card_unbind "mediastack-app-$s" "$mu"; fi
    done
    for s in $(authentik_gate_apps); do ak_signin_rule "$all" "$s" "$adm" "$mu"; done
    local r
    for s in $(authentik_household); do
        # behind the gate (a household gate, or a gate with no group: a service of
        # yours for the household — new-service writes that): its card made above.
        # Made here too, it was POSTed again from the list read before the first:
        # "slug already exists" (found live, 15 Dec 2026, new-service whoami)
        [[ "$(svc_label "$s" mediastack.auth)" == gate ]] && continue
        # an app that logs in through OIDC: its card is the provider's application
        local op; op=$(ak_api GET "/providers/oauth2/?client_id=mediastack-$s") || { wfail "authentik: providers unreadable"; continue; }
        prov=$(jq -r '.results[0].pk // empty' <<<"$op")
        # an app under the rule (its own tier, or the app it signs in through):
        # by that tier, with that app's own group; the rest — the household
        r=$(svc_access_of "$s")
        if [[ -z "$r" ]]; then
            ak_card "$all" "mediastack-app-$s" "$(svc_title "$s")" "$(svc_card_url "$s")" "$(svc_label "$s" mediastack.desc)" "Media" "$prov" "$mu" "$adm"
            continue
        fi
        ak_app_group "$r" || continue
        if [[ "$(svc_tier "$r")" == frontend ]]; then
            ak_card "$all" "mediastack-app-$s" "$(svc_title "$s")" "$(svc_card_url "$s")" "$(svc_label "$s" mediastack.desc)" "Media" "$prov" "$mu" "$adm" "$APP_GROUP"
        else
            ak_card "$all" "mediastack-app-$s" "$(svc_title "$s")" "$(svc_card_url "$s")" "$(svc_label "$s" mediastack.desc)" "Admin tools" "$prov" "$adm" "$APP_GROUP"
            ak_card_unbind "mediastack-app-$s" "$mu"
        fi
    done
    ak_ldap_rule "$adm" "$mu"
    authentik_gates_attach
    # the admin tools' cards before Nov 2026 (links only; the gate decided): every one leaves
    ak_card_prune "$all" mediastack-tool-
    # shellcheck disable=SC2046  # service names, one word each
    ak_card_prune "$all" mediastack-app- $(authentik_gate_apps) $(authentik_household)
    authentik_kit_icons   # each card its app's icon (services/authentik/kit.sh)
    authentik_guide       # and the Getting started page lists what is on the Media shelf
    return 0
}

# -- the Getting started page: the household's manual ------------------------
# The blueprint makes the page (a flow, flow-guide); its apps field is written
# here from each household app's own labels — mediastack.guide (what it is
# for) and mediastack.guide.signin (how), {portal} standing for the portal's
# name — so a new app brings its own entry (check-registries asks for it)
AUTHENTIK_GUIDE_FIELD=mediastack-guide-apps
ak_html_esc() { local t=$1; t=${t//&/"&amp;"}; t=${t//</"&lt;"}; t=${t//>/"&gt;"}; t=${t//\"/"&quot;"}; t=${t//\'/"&#39;"}; printf '%s' "$t"; }
authentik_guide_apps() { # the household's apps on its Media shelf, by the cards' own rule (wire_authentik_cards_): what the page lists, by mediastack.guide.order (else 50), then name
    local s r
    for s in $(authentik_household); do
        if [[ -n "$(svc_label "$s" mediastack.auth.group)" ]]; then r=$s; else r=$(svc_access_of "$s"); fi
        if [[ -z "$r" || "$(svc_tier "$r")" == frontend ]]; then printf '%s %s\n' "$(svc_label "$s" mediastack.guide.order | grep -E '^[0-9]+$' || echo 50)" "$s"; fi
    done | sort -k1,1n -k2,2 | cut -d' ' -f2
    return 0
}
authentik_guide_html() { # the page's apps, as the HTML the static field shows: each app's link and address, what it is for, how to sign in
    # line breaks, a blank line between apps: the page's own styling takes
    # paragraphs' gaps away (seen live, 1 Dec 2026), and keeps a <br>
    local s t g si out=""
    t=$(ak_html_esc "$(env_get PORTAL_TITLE)")
    for s in $(authentik_guide_apps); do
        g=$(ak_html_esc "$(svc_label "$s" mediastack.guide)"); si=$(ak_html_esc "$(svc_label "$s" mediastack.guide.signin)")
        [[ -n "$g" ]] || continue   # every household app carries one (check-registries)
        out+="${out:+<br><br>}<strong><a href=\"$(ak_html_esc "$(svc_card_url "$s")")\" target=\"_blank\" rel=\"noopener\">${s^}</a></strong> · $(ak_html_esc "$(svc_url "$s")")<br>${g//\{portal\}/"$t"}<br><em>Sign in:</em> ${si//\{portal\}/"$t"}"   # quoted: an & in the name stays itself (bash 5.2's patsub_replacement)
    done
    printf '%s' "${out:-No apps for the household yet.}"
}
authentik_guide() { # the Getting started page lists the household's apps — rewritten when they change (AK_CARDS_QUIET=1: said only then)
    local out field pk want names
    want=$(authentik_guide_html)
    names=$(authentik_guide_apps | paste -sd' ' | sed 's/ /, /g')
    out=$(ak_api_all "/stages/prompt/prompts/?name=$AUTHENTIK_GUIDE_FIELD") || { wfail "authentik: the Getting started page is unreadable: $(oneline "$out")"; return 0; }
    field=$(jq -c --arg n "$AUTHENTIK_GUIDE_FIELD" '[.results[] | select(.name == $n)][0] // empty' <<<"$out")
    pk=$(jq -r '.pk // empty' <<<"${field:-null}")
    [[ -n "$pk" ]] || { wfail "authentik: the Getting started page has no apps field ($AUTHENTIK_GUIDE_FIELD) — the portal setup makes it: ./mediastack.sh wire authentik"; return 0; }
    if [[ "$(jq -r '.initial_value // ""' <<<"$field")" == "$want" ]]; then
        (( ${AK_CARDS_QUIET:-0} )) || ok "authentik: the Getting started page lists ${names:-no apps}"
        return 0
    fi
    w_would "authentik: the Getting started page lists ${names:-no apps}" || return 0
    out=$(ak_api PATCH "/stages/prompt/prompts/$pk/" "$(jq -cn --arg v "$want" '{initial_value: $v}')") \
        || { wfail "authentik refused the Getting started page: $(oneline "$out")"; return 0; }
    ok "authentik: the Getting started page lists ${names:-no apps}"
}

authentik_credentials() { # credentials (lib/access.sh): the portal's admin — not one of the stack's logins (set-credentials portal)
    printf "login\tthe portal's own admin\n"
    printf 'user\takadmin\n'
    printf 'password\t%s\n' "$(env_or_note AUTHENTIK_ADMIN_PASSWORD '(generated at the first up)')"
    echo "not one of the stack's logins: kept out of set-credentials all — change it: ./mediastack.sh set-credentials portal"
}
sc_rotate_portal() { # PASS — akadmin, through authentik's API
        svc_enabled authentik || die "authentik is not enabled — there is no portal admin"
        portal_ready
        authentik_admin_rotate "$1" || die "the portal's admin password was not rotated (see above)"
        ok "portal admin (akadmin) password rotated — view: ./mediastack.sh credentials"
        # the worker carries it as its first-start value (never applied again):
        # recreated now, so no pending change is left for the next `up`
        # gate-ok: the portal's worker — background tasks, nobody's use
        DC up -d --no-deps authentik-worker >/dev/null \
            && ok "authentik's worker recreated with it (nothing else changes)" \
            || die "authentik's worker was not recreated — apply with: ./mediastack.sh up"
}

support_authentik() { # support: its version, the blueprints that are not applied (and ours), its outposts
    local out pk name h
    sp_running authentik || return 0
    out=$(ak_api GET /admin/version/) && jq -r '"version \(.version_current)\(if .outdated then " (a newer one exists: \(.version_latest))" else "" end)"' <<<"$out" || echo "version unreadable: $(oneline "$out")"
    if out=$(ak_api_all "/managed/blueprints/"); then
        jq -r '"blueprints: \(.results | length), \([.results[] | select(.status == "successful")] | length) applied"' <<<"$out"
        jq -r '.results[] | select(.status != "successful" or (.path | startswith("mediastack/"))) | "blueprint \(.path): \(.status), last applied \(.last_applied[0:19])"' <<<"$out"
    else echo "blueprints unreadable: $(oneline "$out")"; fi
    out=$(ak_api_all "/outposts/instances/") || { echo "outposts unreadable: $(oneline "$out")"; return 0; }
    while IFS=$'\t' read -r pk name; do
        [[ -n "$pk" ]] || continue
        if h=$(ak_api GET "/outposts/instances/$pk/health/"); then
            jq -r --arg n "$name" 'if length == 0 then "outpost \($n): no instance has reported" else .[] | "outpost \($n): version \(.version), last seen \(.last_seen[0:19])\(if .version_outdated then ", OUTDATED" else "" end)" end' <<<"$h"
        else echo "outpost $name: health unreadable"; fi
    done < <(jq -r '.results[] | [.pk, .name] | @tsv' <<<"$out")
    return 0
}

authentik_notifications_connect() { wire_authentik_alerts; }      # PROVIDER CONSUMER — the portal's alerts reach ops through the hub
authentik_notifications_disconnect() { wire_authentik_alerts; }   # the hub gone: each alert's transport off (wire_authentik_alerts reads whether it runs)
