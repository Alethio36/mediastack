#!/usr/bin/env bash
# test-registries.sh — scripts/check-registries.sh catches what it is there for.
# Each case breaks one thing in a scratch copy of the repo and expects the
# check to fail, naming it; the real tree must pass.
#
#   scripts/test-registries.sh     run (exit 1 on the first case it misses)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

checks=0
pass()  { checks=$((checks+1)); }
fail_() { echo "FAIL: $*" >&2; exit 1; }

scripts/check-registries.sh >/dev/null || fail_ "the real tree fails the check: $(scripts/check-registries.sh || true)"; pass

broken() { # broken "WHAT" "SHELL EDIT" "EXPECTED FAIL TEXT" — the check, run on a copy with one thing broken
    local d out
    d=$(mktemp -d)
    cp -r services scripts lib docs mediastack.sh docker-compose.yml .env.example "$d"/
    (cd "$d" && eval "$2")
    if out=$(cd "$d" && scripts/check-registries.sh 2>&1); then rm -rf "$d"; fail_ "$1: the check passed"; fi
    rm -rf "$d"
    grep -qF "$3" <<<"$out" || fail_ "$1: failed, but not saying '$3': $out"
    pass
}

# hooks found by their service's name: each one runs
broken "a doctor check doctor never runs" \
    "sed -i 's/^DOCTOR_APPS=(jellyfin seerr kavita wizarr olivetin pihole unbound clamav crowdsec)/DOCTOR_APPS=(jellyfin seerr wizarr olivetin pihole unbound clamav crowdsec)/' lib/doctor.sh" \
    "FAIL kavita_doctor() is kavita's doctor check, but DOCTOR_APPS (lib/doctor.sh) does not list it"
# the Getting started page: a household app says what it is for, and how to sign in
broken "a household app the Getting started page cannot describe" \
    "sed -i '/mediastack.guide.signin:/d' services/kavita/compose.yml" \
    "FAIL guide: kavita is user-facing, but the portal's Getting started page has nothing to say about it"
# health: update passes a container with no healthcheck as soon as it runs
broken "a long-running service with no proof of health" \
    "sed -i '/^    healthcheck:/,/^      start_period:/d' services/ersatztv/compose.yml" \
    "FAIL health: ersatztv has no healthcheck and no ersatztv_update_probe"
broken "its image's healthcheck said, and one of its own" \
    "sed -i 's/^      mediastack.managed: \"true\"$/&\n      mediastack.health: \"image\"/' services/ersatztv/compose.yml" \
    "FAIL health: ersatztv says its image ships its healthcheck, but has one of its own"
broken "a health label with no meaning" \
    "sed -i 's/mediastack.health: \"image\"/mediastack.health: \"trust me\"/' services/olivetin/compose.yml" \
    "FAIL health: olivetin says mediastack.health: \"trust me\""
broken "an after-update check's service losing it" \
    "sed -i 's/^jellysearch_update_probe()/jellysrch_probe_gone()/' services/jellysearch/jellysearch.sh" \
    "FAIL health: jellysearch has no healthcheck and no jellysearch_update_probe"
broken "a container without no-new-privileges" \
    "sed -i '/no-new-privileges:true/d' services/recyclarr/compose.yml" \
    "FAIL privileges: recyclarr runs without no-new-privileges"
broken "a second container with the Docker socket" \
    "sed -i 's|^      - \${CONFIG_ROOT}/jellyfin:/config$|&\\n      - /var/run/docker.sock:/var/run/docker.sock:ro|' services/jellyfin/compose.yml" \
    "FAIL privileges: jellyfin mounts the Docker socket"
broken "a container keeping NET_RAW unsaid" \
    "sed -i '/cap_drop: \\[NET_RAW\\]/d' services/seerr/compose.yml" \
    "FAIL privileges: seerr keeps NET_RAW"
broken "gluetun keeping it without saying why" \
    "sed -i '/# NET_RAW kept:/d' services/gluetun/compose.yml" \
    "FAIL privileges: gluetun keeps NET_RAW"
# the networks (lib/networks.tsv): by label, from the registry
broken "a frontend app with a networks line of its own" \
    "sed -i 's/^    restart: unless-stopped$/    networks: [mediastack-backend]\n&/' services/wizarr/compose.yml" \
    "FAIL networks: wizarr has a networks: line"
broken "a zone the registry does not have" \
    "sed -i 's/mediastack.zone: \"backend\"/mediastack.zone: \"admin\"/' services/ersatztv/compose.yml" \
    "FAIL networks: ersatztv's zone 'admin' is no zone in lib/networks.tsv"
broken "a bridge without why" \
    "sed -i 's/^\(      mediastack.bridges: \"backend\"\).*$/\1/' services/seerr/compose.yml" \
    "FAIL networks: seerr bridges zones without saying why"
broken "a link the registry does not have" \
    "sed -i 's/mediastack.links: \"livetv\"/mediastack.links: \"tv\"/' services/ersatztv/compose.yml" \
    "FAIL networks: ersatztv's link 'tv' is no link in lib/networks.tsv"
broken "a user-facing app off the frontend" \
    "sed -i 's/mediastack.zone: \"frontend\"/mediastack.zone: \"backend\"/' services/kavita/compose.yml" \
    "FAIL networks: kavita is user-facing but not on the frontend"
broken "a network the registry lists and docker-compose.yml does not define" \
    "printf 'extra\tlink\tyes\tauto\ta test\n' >> lib/networks.tsv" \
    "FAIL networks: docker-compose.yml defines"
broken "a service that says nowhere" \
    "sed -i '/mediastack.zone: \"frontend\"/d' services/navidrome/compose.yml" \
    "FAIL networks: navidrome says nowhere"
broken "an update probe for no service" \
    "printf 'jellysrch_update_probe() { :; }\\n' >> services/jellysearch/jellysearch.sh" \
    "FAIL jellysrch_update_probe() is a hook found by its service's name, but no service is named jellysrch"
broken "a kit hook outside its folder" \
    "printf 'seerr_notify_test() { :; }\\n' >> lib/notify.sh" \
    "FAIL seerr_notify_test() is seerr's hook, but lives in lib/notify.sh"

# set-credentials: every declared login has its rotation; nothing without a login
broken "a login without its rotation" \
    "sed -i 's/^sc_rotate_kavita() {/kav_rotate_gone() {/' services/kavita/kavita.sh" \
    "FAIL set-credentials (kavita_logins): 0 definitions of sc_rotate_kavita()"
broken "a target renamed on the login, not on its rotation" \
    "sed -i 's/target=qbit /target=qbt /' services/qbittorrent/qbittorrent.sh" \
    "FAIL set-credentials (qbittorrent_logins): 0 definitions of sc_rotate_qbt()"
broken "a rotation nobody's login names" \
    "printf 'sc_rotate_ghost() { :; }\\n' >> services/kavita/kavita.sh" \
    "sc_rotate_ghost() exists, but no login names the target ghost"
broken "an explanation for no target" \
    "printf 'sc_explain_ghost() { :; }\\n' >> services/kavita/kavita.sh" \
    "sc_explain_ghost() exists, but no login names the target ghost"
broken "a companion key for no service" \
    "printf 'ghost_api_key() { :; }\\n' >> services/kavita/kavita.sh" \
    "ghost_api_key() exists, but there is no service ghost"
broken "a credentials note for no service" \
    "printf 'ghost_credentials() { :; }\\n' >> services/kavita/kavita.sh" \
    "ghost_credentials() exists, but there is no service ghost"

# mediastack.people: every app people sign in to says what happens to their accounts
broken "an app under the rule loses its label" \
    "sed -i '/mediastack.people/d' services/kavita/compose.yml" \
    "people sign in to kavita, but it does not say what happens to their accounts"
broken "a new app with its own login, unlabelled" \
    "mkdir services/newapp && printf 'services:\n  newapp:\n    labels:\n      mediastack.auth: \"native\"\n' > services/newapp/compose.yml" \
    "people sign in to newapp, but it does not say what happens to their accounts"
broken "none without a reason" \
    "sed -i 's|mediastack.people: \"follow\".*|mediastack.people: \"none\"|' services/seerr/compose.yml" \
    "seerr says none without a comment saying why"
# the kinds of media (lib/kinds.tsv): a fragment names a kind's folder by its
# setting, and its mediastack.kinds label and its mounts agree both ways
broken "a fragment names a media folder by a fixed name (Navidrome, found Dec 2026)" \
    "sed -i 's|\${DATA_ROOT}/media/\${MEDIA_DIR_MUSIC:-music}:/music:ro|\${DATA_ROOT}/media/music:/music:ro|' services/navidrome/compose.yml" \
    "services/navidrome/compose.yml names the media folder 'music'"
broken "a kind's mount its label does not say" \
    "sed -i 's|^\(      - \${DATA_ROOT}/media/\${MEDIA_DIR_MUSIC:-music}:/music:ro\)|\1\n      - \${DATA_ROOT}/media/\${MEDIA_DIR_BOOKS:-books}:/books:ro|' services/navidrome/compose.yml" \
    "navidrome mounts books's folder at /books (ro), which its mediastack.kinds does not say"
broken "a mount read-write where the label says read-only" \
    "sed -i 's|\${MEDIA_DIR_MUSIC:-music}:/music:ro|\${MEDIA_DIR_MUSIC:-music}:/music|' services/navidrome/compose.yml" \
    "navidrome's mediastack.kinds says it mounts music's folder at /music (ro), which services/navidrome/compose.yml does not"
broken "the label names a mount its fragment lost" \
    "sed -i '/MEDIA_DIR_COMICS/d' services/kavita/compose.yml" \
    "kavita's mediastack.kinds says it mounts comics's folder at /comics (ro), which services/kavita/compose.yml does not"
broken "the label names no kind" \
    "sed -i 's|mediastack.kinds: \"movies\"|mediastack.kinds: \"films\"|' services/radarr/compose.yml" \
    "radarr's mediastack.kinds names 'films', which is no kind"
broken "through /data without mounting it whole" \
    "sed -i 's|^      - \${DATA_ROOT}:/data$|      - \${DATA_ROOT}/torrent:/data/torrent|' services/bazarr/compose.yml" \
    "bazarr files into movies through /data (mediastack.kinds), but does not mount \${DATA_ROOT}:/data whole"
broken "an arr's root folder in another kind's folder" \
    "sed -i 's|/data/media/\${MEDIA_DIR_TV:-tv}|/data/media/\${MEDIA_DIR_MOVIES:-movies}|' services/sonarr/compose.yml" \
    "sonarr files into movies"
broken "a download label that is no kind's it writes" \
    "sed -i 's|mediastack.category: \"tv\"|mediastack.category: \"movies\"|' services/sonarr/compose.yml" \
    "sonarr sends downloads as 'movies'"
broken "a kind's setting missing from the example" \
    "sed -i '/^MEDIA_DIR_MANGA=/d' .env.example" \
    ".env.example has no line MEDIA_DIR_MANGA=manga"
broken "a kind's setting missing from the schema" \
    "sed -i '/^MEDIA_DIR_RECORDINGS\t/d' lib/env.schema.tsv" \
    "recordings's setting MEDIA_DIR_RECORDINGS is not in lib/env.schema.tsv"
# the label catalogue (lib/labels.tsv): a label it lacks is a typo, a value of
# the wrong type is said, and the docs' table is generated from it (12a.9)
broken "a label the catalogue lacks (a typo)" \
    "sed -i 's|mediastack.subdomain: \"radarr\"|mediastack.subdomian: \"radarr\"|' services/radarr/compose.yml" \
    "services/radarr/compose.yml: mediastack.subdomian is no label of the stack"
broken "a label's value of the wrong type" \
    "sed -i 's|mediastack.vpn: \"true\"|mediastack.vpn: \"yes\"|' services/radarr/compose.yml" \
    "services/radarr/compose.yml: mediastack.vpn: \"yes\" — want bool"
broken "the docs' label table drifted from the catalogue" \
    "sed -i '/^| \`mediastack.tier\`/d' docs/adding-a-service.md" \
    "the label table in docs/adding-a-service.md is not lib/labels.tsv's"
broken "a catalogue label nothing sets or reads" \
    "printf 'mediastack.leftover\ttrue\t-\tnothing\n' >> lib/labels.tsv" \
    "mediastack.leftover is in lib/labels.tsv but no fragment sets it and no code reads it"

# the shared blocks and the include list (a code review, Dec 2026)
broken "a fragment's log limit drifts" \
    "sed -i 's/max-file: \\\${LOG_MAX_FILE:-3}/max-file: \\\${LOG_MAX_FILE:-5}/' services/kavita/compose.yml" \
    "services/kavita/compose.yml's x-logging is not the shared one"
broken "a managed service loses its armour" \
    "sed -i '/^x-armour:/,/^\$/d' services/navidrome/compose.yml" \
    "services/navidrome/compose.yml's x-armour is missing or not the shared one"
broken "the include list out of order" \
    "sed -i 's|  - services/apprise/compose.yml|  - services/zzz/compose.yml|' docker-compose.yml" \
    "docker-compose.yml's include list is not in name order"
broken "a value that is not one" \
    "sed -i 's|mediastack.people: \"follow\"|mediastack.people: \"follows\"|' services/navidrome/compose.yml" \
    "navidrome says 'follows' — follow, none or source"
broken "follow without its function" \
    "sed -i 's|mediastack.people: \"source\"|mediastack.people: \"follow\"|' services/wizarr/compose.yml" \
    "0 definitions of wizarr_people_follow() under services/"
broken "a follow function without the label" \
    "printf 'wizarr_people_follow() { :; }\n' >> services/wizarr/wizarr.sh" \
    "wizarr_people_follow() exists, but no service named wizarr is labelled follow"

# disable authentik: a tool that drops its login behind the gate brings <svc>_gate_login
broken "a tool drops its login behind the gate, with no way back" \
    "sed -i '/^bazarr_gate_login()/d' services/bazarr/bazarr.sh" \
    "gate_trusted/planned bazarr: 0 definitions of bazarr_gate_login() under services/"

# a route that adds a tool's login past the gate names a middleware its hook defines
broken "a route adds a login no hook defines" \
    "sed -i '/^transmission_login_middleware()/,/^}/d' services/transmission/transmission.sh" \
    "mediastack.auth.inject transmission: 0 definitions of transmission_login_middleware() under services/"
broken "a hook no route uses" \
    "sed -i '/mediastack.auth.inject/d' services/transmission/compose.yml" \
    "transmission_login_middleware() exists, but transmission has no mediastack.auth.inject"
broken "a card path that does not follow the address" \
    "sed -i 's|mediastack.card.path: \"/oidc/login\"|mediastack.card.path: \"oidc/login\"|' services/kavita/compose.yml" \
    "mediastack.card.path in services/kavita/compose.yml is \"oidc/login\": it follows the app's address, so it starts with /"

# a service's hooks live in its folder, and a hook found by name needs that name
broken "a hook in another service's folder" \
    "sed -i '/^dispatcharr_provision()/,/^}/d' services/dispatcharr/dispatcharr.sh && printf 'dispatcharr_provision() { :; }\\n' >> services/kavita/kavita.sh" \
    "dispatcharr_provision() is dispatcharr's hook, but lives in services/kavita/kavita.sh"
broken "a hook in lib/ instead of its folder" \
    "printf 'kavita_questions() { :; }\\n' >> lib/common.sh" \
    "kavita_questions() is kavita's hook, but lives in lib/common.sh"
broken "a hook named for no service (a typo)" \
    "sed -i 's/^dispatcharr_provision()/dispatchar_provision()/' services/dispatcharr/dispatcharr.sh" \
    "dispatchar_provision() is a hook found by its service's name, but no service is named dispatchar"
# an app behind the portal ships its icon, and its icon says where it is from
broken "an app behind the portal without its icon" \
    "rm services/dispatcharr/icon.png" \
    "dispatcharr is behind the portal but ships no icon.png"
broken "an icon without its licence" \
    "python3 -I -c 'import sys; p=sys.argv[1]; d=open(p,\"rb\").read(); open(p,\"wb\").write(d.replace(b\"tEXtLicense\", b\"tEXtLicensX\"))' services/kavita/icon.png" \
    "services/kavita/icon.png carries no License text field"
# pages: a service brings its README, with its known gaps
broken "a service folder without its page" \
    "rm services/dispatcharr/README.md" \
    "FAIL pages: services/dispatcharr has no README.md"
broken "a page without its known gaps" \
    "sed -i 's/^## Known gaps$/## Gaps/' services/jellyfin/README.md" \
    "FAIL pages: services/jellyfin/README.md has no '## Known gaps' heading"

# the label table under every awk the stack may meet: a -v value's escapes differ — CI's gawk dropped a cell's "\|"
# where mawk kept it, so the table written here failed there (found 10 Dec 2026)
awkdir=$(mktemp -d); trap 'rm -rf "$awkdir"' EXIT
for a in mawk gawk; do
    command -v "$a" >/dev/null || continue
    mkdir -p "$awkdir/$a"; ln -sf "$(command -v "$a")" "$awkdir/$a/awk"
    out=$(PATH="$awkdir/$a:$PATH" scripts/labels-doc.sh --check 2>&1) || fail_ "the label table under $a: $out"
    [[ -z "$out" ]] || fail_ "the label table under $a: it said $out"; pass
done

echo "OK registries: $checks checks"
