#!/usr/bin/env bash
# services/navidrome/navidrome.sh — Navidrome's API client, the stack's own
# admin there, and its `wire navidrome` role. Who keeps their account when
# their portal account goes is people.sh, beside this file.
# Sourced by the entrypoint; relies on lib/wire.sh and the entrypoint's
# helpers at call time.

navidrome_logins() { printf "Navidrome's admin\tNAVIDROME_ADMIN_USER\tNAVIDROME_ADMIN_PASSWORD\treserve\n"; }   # lib/logins.sh

# ---- the API (Navidrome's own, as its web UI uses it: checked against its source, Nov 2026) ----
#   POST /auth/createAdmin {username,password}   only while it has no account at all (403 after)
#   POST /auth/login {username,password}          -> {token,…}; the token goes in X-ND-Authorization
#   GET /api/user, GET|PUT /api/user/<id>         an admin's; a PUT writes the whole account
nd_url() { svc_local_url navidrome; }
nd_api() { # nd_api METHOD PATH TOKEN [json] -> body; rc from HTTP (2xx)
    local out code
    out=$(scurl -sS -m 30 -X "$1" -H "Content-Type: application/json" ${3:+-H "X-ND-Authorization: Bearer $3"} \
          ${4:+-d "$4"} -w '\n%{http_code}' "$(nd_url)$2" 2>&1) || { api_timed_out $? && api_unanswered "$1" 30 || echo "$out"; return 1; }
    code=${out##*$'\n'}; echo "${out%$'\n'*}"
    [[ "$code" =~ ^2 ]]
}
nd_ready() { http_ready navidrome "$(nd_url)/ping" '^200$'; }
nd_creds() { jq -cn --arg u "$(env_get NAVIDROME_ADMIN_USER)" --arg p "$(env_get NAVIDROME_ADMIN_PASSWORD)" '{username:$u, password:$p}'; }
nd_login() { # -> a token for the stack's admin; rc 1 + Navidrome's answer when refused
    local out tok
    out=$(nd_api POST /auth/login "" "$(nd_creds)") || { echo "$out"; return 1; }
    tok=$(jq -r '.token // empty' <<<"$out" 2>/dev/null || true)
    [[ -n "$tok" ]] || { echo "no token in its answer"; return 1; }
    echo "$tok"
}

ND_TOKEN=""   # nd_admin_ensure's token for the stack's admin (a global: it reports through wfail, which a $( ) would lose)
nd_admin_ensure() { # sign the stack's admin in, making it on a fresh install -> ND_TOKEN; rc 1 after saying why
    local user out
    ND_TOKEN=""; user=$(env_get NAVIDROME_ADMIN_USER)
    [[ -n "$user" && -n "$(env_get NAVIDROME_ADMIN_PASSWORD)" ]] \
        || { wfail "navidrome's admin login is not in .env (NAVIDROME_ADMIN_USER / NAVIDROME_ADMIN_PASSWORD) — ./mediastack.sh up records one, then re-run wire"; return 1; }
    if ND_TOKEN=$(nd_login); then return 0; fi
    ND_TOKEN=""
    # refused: either nobody exists yet (a fresh install) or the stack's admin is not one of them
    if (( WIRE_DRY )); then
        info "navidrome: the stack's admin does not sign in — the real run creates it if Navidrome has no account yet"
        return 1
    fi
    if out=$(nd_api POST /auth/createAdmin "" "$(nd_creds)"); then
        ND_TOKEN=$(jq -r '.token // empty' <<<"$out" 2>/dev/null || true)
        [[ -n "$ND_TOKEN" ]] || { wfail "navidrome made its admin but gave no token: $(oneline "$out")"; return 1; }
        ok "navidrome: admin '$user' created (the stack's own — people sign in with their own accounts)"
        return 0
    fi
    wfail "navidrome already has accounts and the stack's admin is not one of them (its first visitor became its admin). As that admin, add the user '$user' in Navidrome (Settings → Users) with the password from ./mediastack.sh credentials and admin on, then: ./mediastack.sh wire navidrome"
    return 1
}

# ---- the extra music folders (docs/design-libraries.md, section 4): Navidrome
# takes one folder per library (0.58+), so each is a library of its own, made
# here and given to every account that is not an admin (admins see every
# library already; Navidrome refuses to list theirs). Its API, read against
# its source (Dec 2026): GET|POST /api/library, DELETE /api/library/<id> (the
# library and what it scanned — never the files), PUT /api/user/<id>/library
# {libraryIds:[…]} (the whole list; an empty one refused).
nd_library_folders() { # nd_library_folders TOKEN — a library for each extra music folder; one let go, removed; then nd_library_grant
    local tok=$1 libs n k l path id out name
    lib_wire_load || return 0
    [[ -n "$(lib_rows | awk -F'\t' '$2 == "music"')$(lib_retired navidrome)" ]] || return 0   # no extra music folder, none let go: nothing to ask it
    libs=$(nd_api GET /api/library "$tok") || { wfail "navidrome: its libraries are unreadable — extra folders not checked: $(oneline "$libs")"; return 0; }
    while IFS=$'\t' read -r n k _ _ l; do
        [[ "$k" == music ]] || continue
        path=/$n; name=$l; [[ "$name" != - ]] || name=$n
        if [[ -n "$(jq -r --arg p "$path" '.[]? | select((.path | rtrimstr("/")) == $p) | .id' <<<"$libs")" ]]; then
            ok "navidrome: [$n] has its library"; continue
        fi
        w_would "navidrome: create the library '$name' -> $path ([$n])" || continue
        if out=$(nd_api POST /api/library "$tok" "$(jq -cn --arg n "$name" --arg p "$path" '{name: $n, path: $p}')"); then
            ok "navidrome: library '$name' created for [$n] — it scans it now"
        else wfail "navidrome: library '$name' rejected: $(oneline "$out")"; fi
    done < <(lib_rows)
    for n in $(lib_retired navidrome); do
        id=$(jq -r --arg p "/$n" '.[]? | select((.path | rtrimstr("/")) == $p) | .id' <<<"$libs")
        if [[ -z "$id" ]]; then (( WIRE_DRY )) || lib_retired_done navidrome "$n"; continue; fi
        w_would "navidrome: remove the library at /$n ([$n] let go — its tracks, play counts and stars there go from Navidrome; the files stay)" || continue
        if out=$(nd_api DELETE "/api/library/$id" "$tok"); then ok "navidrome: library /$n removed ([$n] let go)"; lib_retired_done navidrome "$n"
        else wfail "navidrome: removing the library /$n was rejected: $(oneline "$out")"; fi
    done
    nd_library_grant "$tok"
}

nd_library_grant() { # nd_library_grant TOKEN — every account that is not an admin may open the libraries made for the extra folders (people sync calls it too: someone new)
    local tok=$1 libs users made u id has want out
    lib_wire_load || return 0
    [[ -n "$(lib_rows | awk -F'\t' '$2 == "music"')" ]] || return 0   # no extra music folder: nothing to give
    libs=$(nd_api GET /api/library "$tok") || { wfail "navidrome: its libraries are unreadable — access not checked: $(oneline "$libs")"; return 0; }
    made=$(lib_rows | awk -F'\t' '$2 == "music" { print "/" $1 }' \
        | jq -R . | jq -s --argjson l "$libs" '[.[] as $p | $l[] | select((.path | rtrimstr("/")) == $p) | .id]')
    [[ "$made" != "[]" ]] || return 0
    users=$(nd_api GET /api/user "$tok") || { wfail "navidrome: its users are unreadable — access not checked: $(oneline "$users")"; return 0; }
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        id=$(jq -r '.id' <<<"$u")
        has=$(nd_api GET "/api/user/$id/library" "$tok") || { wfail "navidrome: '$(jq -r .userName <<<"$u")''s libraries are unreadable: $(oneline "$has")"; continue; }
        has=$(jq -c '[.[]? | select(.hasAccess // true) | .id] | sort' <<<"$has")
        want=$(jq -cn --argjson h "$has" --argjson m "$made" '$h + $m | unique')
        [[ "$want" != "$has" ]] || continue
        w_would "navidrome: '$(jq -r .userName <<<"$u")' may open the extra music folders' libraries" || continue
        if out=$(nd_api PUT "/api/user/$id/library" "$tok" "$(jq -cn --argjson i "$want" '{libraryIds: $i}')"); then
            ok "navidrome: '$(jq -r .userName <<<"$u")' may open the extra music folders"
        else wfail "navidrome: giving '$(jq -r .userName <<<"$u")' the extra music folders was rejected: $(oneline "$out")"; fi
    done < <(jq -c '.[]? | select(.isAdmin | not)' <<<"$users")
}

navidrome_wire() {
    hr "wire: navidrome"
    svc_enabled navidrome || { info "navidrome not enabled — skipped"; return 0; }
    wire_gate navidrome || return 0
    nd_ready || return 0
    nd_admin_ensure || return 0
    ok "navidrome: admin login works"
    nd_library_folders "$ND_TOKEN"   # the extra music folders: a library each, open to everyone (custom/libraries.ini)
    signin_is authentik || return 0
    # followed (and the timer started) only once the stack's admin signs in: started
    # by up, its first run beat this wire's createAdmin and told ops of a failure (found live)
    people_follow_on navidrome
    navidrome_people_sync "$ND_TOKEN"
}

sc_explain_navidrome() { echo "The admin is the stack's own account (people sign in with their own; with
the portal, the people sync signs in as it). Only this password and .env move."; }   # set-credentials navidrome (lib/access.sh)
navidrome_credentials() { # credentials (lib/access.sh)
    signin_is authentik && echo "with the portal, that admin is the stack's own (used on this host only) — people sign in through the portal; Navidrome admin rights follow the portal's $PORTAL_ADMIN group"
    return 0
}
sc_rotate_navidrome() { # PASS — the stack's admin, through Navidrome's API (its own password: the current one goes with the new)
    svc_enabled navidrome || die "navidrome is not enabled — there is no admin to rotate"
    nd_ready || die "navidrome is not answering — ./mediastack.sh status navidrome"
    local tok old user out acct
    user=$(env_get NAVIDROME_ADMIN_USER); old=$(env_get NAVIDROME_ADMIN_PASSWORD)
    tok=$(nd_login) || die "navidrome refuses the admin login in .env ($(oneline "$tok")) — make it sign in first: ./mediastack.sh wire navidrome"
    out=$(nd_api GET /api/user "$tok") || die "navidrome's accounts are unreadable: $(oneline "$out")"
    acct=$(jq -c --arg u "$user" '[.[]? | select(.userName == $u)][0] // empty' <<<"$out")
    [[ -n "$acct" ]] || die "navidrome has no account '$user'"
    out=$(nd_api PUT "/api/user/$(jq -r .id <<<"$acct")" "$tok" \
          "$(jq -c --arg p "$1" --arg c "$old" '. + {password: $p, currentPassword: $c}' <<<"$acct")") \
        || die "navidrome refused the new password: $(oneline "$out") — nothing changed"
    env_set NAVIDROME_ADMIN_PASSWORD "$1"
    nd_login >/dev/null || die "navidrome took the new password but does not sign in with it — .env holds the new one; check: ./mediastack.sh wire navidrome"
    out=$(nd_api POST /auth/login "" "$(jq -cn --arg u "$user" --arg p "$old" '{username:$u, password:$p}')") \
        && die "navidrome still signs in with the old password too — check its users (Settings → Users)"
    ok "navidrome admin password rotated (the new one signs in, the old one does not) — view: ./mediastack.sh credentials"
}
