# shellcheck shell=bash
# services/authentik/link.sh — `link-account`: a person's existing local accounts in Jellyfin,
# Kavita and Audiobookshelf become their portal account, history kept.
#
# Never by name or email matching on its own: the operator confirms which local
# account is whose, and each app is linked through its own mechanism —
#   Jellyfin        the account's login method becomes the LDAP plugin (which
#                   then adopts it by name): same user, watch history kept
#   Kavita          its email becomes the portal account's (Kavita links a
#                   portal sign-in by email): reading progress kept
#   Audiobookshelf  its API cannot set the link, so username matching opens
#                   for one sign-in, fenced: no other account could match,
#                   closed by a subshell's EXIT trap (the caller's traps untouched)
# The stack's own accounts are never offered. Each app's part is in its own
# folder, found by its name — an app with <svc>_link_do takes part:
#   <svc>_link_users        LINK_GOT_TOK, LINK_GOT_USERS; rc 1: it cannot be linked here
#   <svc>_link_candidates   USERS -> the accounts that may be someone's
#   <svc>_link_conflict     USERS CANDIDATE WHO -> why the link would collide ("" = none)
#   <svc>_link_plan         CANDIDATE WHO -> the plan's line
#   <svc>_link_do           TOKEN CANDIDATE WHO
# with the portal's LINK_EMAIL, LINK_PORTAL (its people) and LINK_NAMES set;
# then its <svc>_people_follow puts admin rights and access in step. This file
# keeps the verb, its order and its questions.

link_secret() { local s; s=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9'); printf '%s' "${s:0:24}"; }

link_pick() { # link_pick APP CANDIDATES-JSON PORTAL-USER -> LINK_PICK: the chosen candidate ("" = leave the app)
    local app="$1" cands="$2" who="$3" n i def
    LINK_PICK=""
    n=$(jq length <<<"$cands")
    (( n )) || { info "$app: no local accounts to link"; return 0; }
    def=$(jq -r --arg w "${who,,}" '(map(.name | ascii_downcase) | index($w)) as $i | if $i == null then 0 else $i + 1 end' <<<"$cands")
    echo "  $app — local accounts:"
    echo "    0) none — leave $app as it is"
    for ((i = 0; i < n; i++)); do printf '    %d) %s\n' $((i + 1)) "$(jq -r --argjson i "$i" '.[$i].name' <<<"$cands")"; done
    ask LINK_N "  Which is $who's?" "$def"
    [[ "$REPLY_VAL" =~ ^[0-9]+$ ]] && (( REPLY_VAL <= n )) || die "expected a number from 0 to $n"
    (( REPLY_VAL )) && LINK_PICK=$(jq -c --argjson i "$((REPLY_VAL - 1))" '.[$i]' <<<"$cands")
    return 0
}

link_admin_note() { # link_admin_note APP CANDIDATE PORTAL-USER — what the next admin sync does to them
    local was; was=$(jq -r '.admin' <<<"$2")
    if [[ "$was" == true && "$LINK_ADMINS" != *" $3 "* ]]; then
        warn "    '$(jq -r '.name' <<<"$2")' is a $1 admin and $3 is not in the portal's $PORTAL_ADMIN group — they lose admin (add $3 to it first to keep it)"
    elif [[ "$was" != true && "$LINK_ADMINS" == *" $3 "* ]]; then
        info "    $3 is in the portal's $PORTAL_ADMIN group — they become a $1 admin"
    fi
}

# ---- the verb ----
cmd_link_account() {
    load_env; render
    local who="${1:-}" enc out pu email portal names
    [[ -n "$who" ]] || die "usage: link-account <portal-user>"
    signin_is authentik || die "link-account ties local accounts to portal accounts — the portal (authentik) is not enabled"
    [[ -t 0 ]] || die "link-account is interactive — run it at a terminal."
    [[ "$(c_health "$(svc_cname authentik)")" == healthy ]] || die "authentik is not healthy yet — ./mediastack.sh status authentik"
    enc=$(jq -rn --arg u "$who" '$u|@uri')
    out=$(ak_api GET "/core/users/?username=$enc") || die "authentik refused the user lookup: $(oneline "$out")"
    pu=$(jq -c '.results[0] // empty' <<<"$out")
    [[ -n "$pu" && "$(jq -r '.type' <<<"$pu")" == internal ]] || die "no portal account named '$who' — they join first (./mediastack.sh invite), then link"
    email=$(jq -r '.email // ""' <<<"$pu")
    portal=$(ak_api GET "/core/users/?type=internal&page_size=500") || die "authentik refused the user list: $(oneline "$portal")"
    names=$(jq -c '[.results[].username]' <<<"$portal")
    out=$(signin_admins) || die "authentik refused the $PORTAL_ADMIN group lookup: $(oneline "$out")"
    LINK_ADMINS=" $(jq -r '[.results[].username] | join(" ")' <<<"$out") "

    hr "link-account: which accounts are $who's"
    # shellcheck disable=SC2034  # read by the apps' hooks (each service's folder)
    LINK_EMAIL=$email LINK_PORTAL=$portal LINK_NAMES=$names
    local -A LINK_TOK=() LINK_USERS=() LINK_SEL=()
    local s f apps=() LINK_GOT_TOK LINK_GOT_USERS
    for s in $(svc_enabled_managed); do
        f=${s//-/_}
        declare -F "${f}_link_do" >/dev/null || continue
        LINK_GOT_TOK="" LINK_GOT_USERS=""
        "${f}_link_users" || continue
        LINK_TOK[$s]=$LINK_GOT_TOK LINK_USERS[$s]=$LINK_GOT_USERS
        link_pick "$s" "$("${f}_link_candidates" "${LINK_USERS[$s]}")" "$who"
        [[ -n "$LINK_PICK" ]] || continue
        out=$("${f}_link_conflict" "${LINK_USERS[$s]}" "$LINK_PICK" "$who"); [[ -z "$out" ]] || die "$out"
        LINK_SEL[$s]=$LINK_PICK; apps+=("$s")
    done
    (( ${#apps[@]} )) || { info "nothing chosen — nothing changes"; return 0; }

    hr "The plan"
    for s in "${apps[@]}"; do
        echo "  $s: $("${s//-/_}_link_plan" "${LINK_SEL[$s]}" "$who")"; link_admin_note "$s" "${LINK_SEL[$s]}" "$who"
    done
    echo "  Their old passwords stop working in these apps; the portal password is the one."
    confirm "Go ahead?" || { info "nothing changed"; return 0; }

    local fails=0 WIRE_FAILS=0
    for s in "${apps[@]}"; do "${s//-/_}_link_do" "${LINK_TOK[$s]}" "${LINK_SEL[$s]}" "$who" || fails=$((fails + 1)); done
    # admin rights and access in step with the portal now, as the plan said
    for s in "${apps[@]}"; do
        if declare -F "${s//-/_}_people_follow" >/dev/null; then "${s//-/_}_people_follow"; fi
    done
    (( fails + WIRE_FAILS )) && die "link-account finished with failures — see the FAIL lines above"
    ok "$who's accounts are linked to the portal"
}
