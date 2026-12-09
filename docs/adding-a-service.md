# Adding a service

Your services live in `custom/compose.d/`, one file each — untracked, passed
to compose on every stack operation, and upgrade-safe. Never add services to
`services/` or edit `docker-compose.yml`: those are the repo's territory,
and local changes there block `upgrade` by design. (What you change about a
*shipped* service goes in `custom/override.yml` — see below.)

`./mediastack.sh new-service myapp` does the whole thing at a terminal:

1. asks for the image (verified against its registry — an unverifiable
   image is a question, not a silent accept), the port the app listens on
   inside its container, the HTTPS hostname (default: the name), a
   description, VPN membership (default off — acquisition apps in, serving
   apps out), whether it has a config folder, its data access (none /
   media read-only for serving / torrent+media read-write as one mount for
   acquisition, so imports hardlink), and how the image takes its user
   (PUID/PGID, `user:`, or neither for root-by-design images — see
   *Identity* below; `doctor` fails a service whose processes don't run as
   its UID);
2. writes a complete service into `custom/compose.d/<name>.yml` on the
   toggle model (metadata labels only — `vpn_gen` generates its network,
   host port and Traefik route), verifies it renders and rolls back if not;
3. refuses a host port that something enabled already publishes and asks
   for another (`MYAPP_PORT` in `.env`), allocates `MYAPP_UID`/`MYAPP_UPDATE`
   like any new fragment, then — on "Start it now?" — enables it (system
   user, folders, start), waits for it to report healthy and prints its URL.
   "n" prints the `enable` command for later.

The result is an ordinary compose file: edit it any time — add environment
variables, devices, volumes, or the other containers an app needs (a
database, a cache: one file can hold several services) — and `upgrade` never
touches it. You can also write a file there by hand or drop in one someone
shared; the label contract below is what makes the stack manage it.

Rules for a file in `custom/compose.d/`:

* it has a top-level `services:` block (block YAML, as `new-service` writes);
* it adds services — a name already used by a shipped service or another of
  your files is refused, naming both. To change a shipped service, use
  `custom/override.yml`;
* relative paths resolve from the repo folder (the shipped fragments are different: `docker-compose.yml` includes them, so theirs resolve from their own folder — a repo file is `../../<path>` there);
* a container without `mediastack.managed: "true"` runs, but gets no status
  row, backups, doctor checks or updates.
* a container that is not a VPN toggle (a database, a cache — anything
  `vpn_gen` does not network for you) should declare `dns_search: ["."]`.
  Without it the container inherits the host's search domain, and a sibling
  name looked up while that sibling restarts can resolve to a public address
  through a wildcard record. Toggle services get it from `vpn_gen`.

The script discovers services from compose labels — it contains no
service lists, so your services get status rows, doctor checks,
backups and the update pipeline like any shipped service.

## The label contract

| Label | Meaning |
|---|---|
| `mediastack.managed: "true"` | required on every service |
| `mediastack.vpn: "true"` | default VPN membership. On a **toggle-enabled** service this is only the default (override per deployment via `<SVC>_VPN` in `.env` / the `vpn` command); on a **static** service the fragment itself must set `network_mode: "service:gluetun"` with no own `ports:`. `leak-test` audits the live result either way |
| `mediastack.tunnel: "true"` | (in gluetun's namespace only) part of the tunnel itself, not behind it: starts with gluetun, before the leak gate, and is never held by it — for what the gate's own checks need (Unbound, the tunnel's resolver). Removed when gluetun is recreated, so it must keep nothing |
| `mediastack.torrent: "true"` | a torrent client: out of the VPN its traffic leaks on the host IP, so `vpn_gen` warns and `vpn <svc> off` refuses without `--i-know` |
| `mediastack.vpntoggle: "true"` | opt into operator-selectable VPN membership: `vpn_gen` generates this service's network, host port and Traefik route from its metadata, so the fragment carries none of those directly. See docs/vpn-membership.md |
| `mediastack.hostport: "false"` | (toggle services only) Traefik-only — publish no host port in either VPN state, for serving apps whose container port would collide on the host (e.g. `:80`). Default `"true"` |
| `mediastack.hostport: "local"` | (toggle services only) its host port on 127.0.0.1 only: the script's way in, never people's |
| `mediastack.hostport: "people"` | (toggle services only) an app people sign in to themselves: its host port on 127.0.0.1 while the stack has a domain (people use it), on the LAN without one (`MEDIASTACK_DOMAIN_BIND`). A fixed service writes `"${MEDIASTACK_DOMAIN_BIND:-}${<SVC>_PORT:-<port>}:<port>"` instead |
| `mediastack.config: "true"` | owns `${CONFIG_ROOT}/<service>` (provisioned, audited, backed up) |
| `mediastack.backup: "true"` | its `${CONFIG_ROOT}/<service>` is in every restore point, but neither provisioned nor audited — for a folder whose files the stack writes itself (Traefik) |
| `mediastack.cache: "true"` | owns `${CACHE_ROOT}/<service>` (provisioned, never backed up) |
| `mediastack.transcode: "true"` | owns `${TRANSCODE_ROOT}/<service>` (provisioned, never backed up) — for apps that write video segments while streaming; the root is local disk by design (tmpfs: docs/roadmap.md, look at later) |
| `mediastack.internal: "true"` | reachable on the LAN only — status marks it instead of printing a URL |
| `mediastack.user_facing: "true"` | household-facing: an update to this service notifies the `users` Apprise stream (not just `ops`). Per-deployment override via `set-user-facing` (writes `<SVC>_USER_FACING` in `.env`) |
| `mediastack.guide: "…"`, `mediastack.guide.signin: "…"` | (required with `user_facing`) its entry on the portal's Getting started page, in the household's words: what it is for, and how they sign in — `{portal}` stands for the portal's name. Plain text: `wire` escapes it. CI: `check-registries`. `mediastack.guide.order: "N"` places it (lowest first, else 50; Jellyfin 10, Seerr 20) |
| `mediastack.subdomain: "x"` | default hostname for the status URL column (`<X>_HOST` in `.env` overrides) |
| `mediastack.port: "1234"` | the port the app listens on INSIDE its container — `vpn_gen`'s published port, the Traefik backend port, and what other containers dial. The host-side port is derived from the rendered `ports:` (`svc_port`), so a `${MYAPP_PORT:-1234}:1234` mapping keeps the status table, `wire`'s API calls and the readiness gates on the overridden port |
| `mediastack.desc: "…"` | one-line description shown in the `configure` service picker |
| `mediastack.card.path: "/path"` | (an app that signs in through the portal) where its portal card opens past its address: its own sign-in start, when its page would otherwise detour through an "unauthorized" notice and its login page first (Kavita: `/oidc/login`). Its other links (`status`, the panel) keep the bare address. CI: it starts with `/` |
| `mediastack.preset: "standard"` | in configure's **standard** preset (and so on in custom's picker and, blank, in the answers file); `.env.example`'s `COMPOSE_PROFILES` must list exactly these (`scripts/test-env.sh`) |
| `mediastack.conflicts: "other"` | does the same job as `other` and never runs beside it (either side may declare it): `configure` asks which to keep, `enable` refuses the second |
| `mediastack.installer: "verb"` | set up by its own command, not `enable`/`configure`: `everything` and `custom` leave it out with a pointer to the verb, `enable` refuses — the verb enables it once its setup is in place |
| `mediastack.errors: '<regex>'` | what counts as an error line for `doctor`'s log-noise check (extended regex, case-insensitive) — on a service or a shard member (doctor counts every container of a shard). Default: any line containing the word `error` or `fatal`. Set it for an app whose logs carry a level, so a logger name or field key holding the word is not counted — authentik's is `"level": ?"(error\|critical\|fatal\|panic)"` |
| `mediastack.errors.except: '<regex>'` | lines the errors pattern matches that are routine for this app (extended regex, case-insensitive) — for one that logs normal events at an error level. Kavita logs its startup migrations at `[Fatal]` with "This is not an error" |
| `mediastack.tier: "frontend\|admin"` | who may open it by default, under the portal (`access tier` moves it; `.env`'s `<SVC>_TIER` keeps the move). On a gated app the default without it is `frontend` for a household gate, `admin` for a tool; on an app with its own login (`mediastack.auth: native`) the label puts it under the rule — `access` covers it, and its own sign-in must follow (Jellyfin: the LDAP application and filter, its accounts through `<svc>_people_follow`) |
| `mediastack.people: "follow\|none\|source"` | **required on every app people sign in to** (`mediastack.auth: native`, or a household gate's `mediastack.auth.group`): what happens to their accounts there. `follow` — they follow the portal (who may sign in, admin rights, a deleted person renamed): bring `<svc>_people_follow` in your folder, and `people-sync` and `access` pick it up (Jellyfin, Kavita, Audiobookshelf, Navidrome). `none` — nothing to follow, with a comment on the same line saying why (Seerr: its people are Jellyfin's). `source` — it is where people come from (authentik, Wizarr). CI fails an app without it, a `follow` without its function and a function without `follow` (scripts/check-registries.sh) |
| `mediastack.access.of: "app"` | (an app with its own login that signs people in through another app) its dashboard card follows that app's rule — Seerr's follows Jellyfin's |
| `mediastack.auth.ownlogin: "false"` | (with `mediastack.auth: gate`) the app has no login of its own: served only through the portal — without one, its route is refused to everyone and its host port listens on 127.0.0.1 only (Apprise). Leave it off an app with a login (it keeps LAN access, guarded by that login, when there is no portal) |
| `mediastack.activity: "<path> <path>…"` | the paths that mean someone is *consuming* (streaming, a player's playback sync, a reader's pages) — not just connected: an open tab polls all day. Each goes on a router of its own (`activity-<svc>`) that Traefik counts; anything that would restart the app first asks whoever used it in the last 10 minutes (lib/interrupt.sh). Prove each path live: `doctor` warns when one has counted nothing for a week |
| `mediastack.route.fallback: "<svc>"` + `mediastack.route.health: "<path>"` | while this app is down, its routes go to another app's service (JellySearch's searches to Jellyfin's own): Traefik asks it at the path every 10 s — one it answers 200 without a sign-in |
| `mediastack.shard.readonly: "true"` | (a shard member) it writes nothing of the shard's — every mount read-only — so it may run as its own user rather than the primary's (Traefik's pages). CI holds the read-only half |
| `traefik.http.routers.*` labels | HTTPS hostname — native Traefik labels, which the stack turns into Traefik's routes file (Traefik reads no Docker API: docs/edge.md). What it turns: a router's rule, entry points, TLS, middlewares, service and priority; a service's port; a `redirectregex` middleware. Anything else stops the command, naming the label |

Labels the arr family carries (only meaningful with `wire arr` / `trash-sync`):

| Label | Meaning |
|---|---|
| `mediastack.arrtype: "sonarr\|radarr\|lidarr"` | which arr this instance is — every per-type fact (API version, download-client category field, Prowlarr and cleanuparr registration, Jellyfin library type) comes from its row in `ARR_META` (services/_arr/arr.sh); a new type is one row there, and CI fails if a fragment names a type without one |
| `mediastack.jflibrary: "Movies (4K)"` | the Jellyfin library name `wire jellyfin` offers for this instance's folder (default: its type's name, e.g. "Movies") |
| `mediastack.trashprofile: "uhd"` | the TRaSH profile this instance exists for (`uhd`, `anime`, …) — `trash-sync` pre-answers it instead of asking. Any `sonarr`/`radarr`-type instance is managed by `trash-sync`; this only skips the question |
| `mediastack.category: "movies-4k"` | its qBittorrent category (`wire qbit` creates it; `wire arr` sets it on the download client) |
| `mediastack.rootfolder: "/data/media/${MEDIA_DIR_MOVIES_4K:-movies-4k}"` | its root folder inside the container (`wire arr` registers it; seerr and jellyfin libraries derive from it; `configure` creates the directory). The subdir name comes from `.env` so an existing tree's names can be adopted |
| `mediastack.datadirs: "torrent/home-video"` | extra `${DATA_ROOT}` subtrees `configure` provisions for this instance — for a folder of yours outside the kinds of media; every kind's folder and download folder is made already ([lib/kinds.tsv](../lib/kinds.tsv)) |
| `mediastack.appport: "7879"` | in-app listening port seeded into `config.xml` before first boot — extra instances share gluetun's namespace, so the image default would collide |

Conventions: config dir name == service name; env var stem == service name
uppercased (`myapp` → `MYAPP_UID`, `MYAPP_UPDATE`, `MYAPP_NAME`, `MYAPP_PORT`).

Host ports must be unique across everything enabled. `up` and `enable` refuse
to proceed when two services would publish the same host port (a VPN'd
service's port counts against gluetun, which publishes it), naming both;
`doctor` reports the same finding. Fix by setting `<SVC>_PORT=<free port>` in
`.env` for one of them.

## Removing your service

```
./mediastack.sh disable myapp --purge  # its container, what other apps hold for it, its config folder (asks first)
rm custom/compose.d/myapp.yml          # its definition
sed -i '/^MYAPP_/d' .env               # its UID/UPDATE/PORT/VPN/HOST variables
./mediastack.sh up                     # regenerates local/vpn-overlay.yml without it
```

`up` must be the step that follows the deletion: the generated overlay still
carries the service's network/port stanza until then, and `status`/`doctor`
cannot render with it (they say so and point here).

## Changing a shipped service

Put the keys you want to change in `custom/override.yml` — compose merges
them over the shipped fragment's (and over your own services' files: it is
applied after them). See docs/vpn-membership.md for a worked example.

## For contributors: shipped fragments

Adding one? Follow [contributing-a-service.md](contributing-a-service.md) —
the order to do it in, from evaluating the app to proving it live; this
section and those below are the reference it points into.

One service per folder: service `x` lives in `services/x/compose.yml` — no bucket
files, no judgment calls. Every fragment carries its own `x-logging` and
`x-armour` anchors (YAML anchors do not cross `include:` boundaries), copied
as they are: `check-registries` holds every copy to the same text (x-armour
in each fragment with a managed service).
Every service applies `logging: *logging`: Docker's default log is never
trimmed, so one service without it can fill the disk (`test-render` fails it).
`x-armour` disables a FOREIGN watchtower on the same host, which would
otherwise auto-update our containers behind the backup/rollback system's
back; our own update pipeline does not use those labels.

Every service with its own network namespace declares `dns_search: ["."]`
(no host search domain — see the rule above); one sharing gluetun's
(`network_mode: service:gluetun`) must not, Docker refuses it, and gets
gluetun's instead. test-render fails a fragment that breaks either.

Every network the stack makes is a row in `lib/networks.tsv` (and its
definition in `docker-compose.yml`; `check-registries` holds the two
together). Zones are its sides — `edge` (the DMZ: Traefik, NPM, Cloudflared),
`frontend` (what the household opens), `backend` (the tools behind the
portal, gluetun, the portal) — and links are private networks between a few
named services. A service says where it sits with labels, never a `networks:`
line (`vpn_gen` writes the membership into the overlay):

* `mediastack.zone` — its one zone. Every `mediastack.user_facing` app is on
  the frontend; a tool behind the portal on the backend. A hijacked frontend
  app then reaches no tool (proven otherwise before: Sonarr's page handed
  Jellyfin its key).
* `mediastack.bridges` — a further zone it must reach, with why as a comment
  on the line (Seerr's requests go to the arrs; WatchState reads Jellyfin).
* `mediastack.links` — the private links it is on (`livetv`, `search`,
  `notify` for a household-side app that sends to the hub …).
* `mediastack.reached_by` (a VPN toggle) — who joins the backend to reach it
  while it is behind the VPN (gluetun's namespace is on the backend).

Zone is placement, tier is access: `mediastack.tier` and `access tier` decide
who may open an app, and change at any time; the zone does not. A service
whose networks are its own — a fixed address on each, Traefik's and
gluetun's — says so (`mediastack.networks.fixed: "true"`). A new network is
a row in the registry and its definition; a zone with a fixed range brings
its settings (`MEDIASTACK_<NAME>_SUBNET`, `_IP_RANGE`, and its addresses).
`check-registries` fails a label naming a network the registry lacks, a
service in two zones or none, a bridge without why, a `networks:` line, and
a user-facing app off the frontend.

A data store with one consumer (a database, a search engine) is in no zone:
it gets a link of its own, `internal` (no route out), joined by it and its
consumer alone — see `authentik-db` and `search` in the registry — and
carries `mediastack.links` only. Nothing else can reach it, or even resolve
its name. Uninstall removes every network in the registry; add the pair to
test-render's rule 9.

What the stack generates is pinned too: `scripts/test-snapshot.sh` runs the
`up` order for one fixture per branch (`scripts/fixtures/snapshot/`: the
plain install, the portal, Wizarr, an open edge, NPM, VPN membership moved,
your own files) and byte-compares the VPN overlay, Traefik's config, the
portal's email templates, the panel's files and the compose render (cut to
the fields mediastack writes). A new service changes those on purpose: read
the diff, then `scripts/test-snapshot.sh --bless` and commit `expected/` with
the code. A change you did not mean is what it is there to catch.

### Its code

A service's code lives in its folder beside its fragment:
`services/x/x.sh` holds the app's API client and its `wire` role
(`wire_x`), sourced by the entrypoint. The client calls `scurl`
(`lib/common.sh`), never `curl`: it takes curl's options and sends the
headers, login, body, cookie and URL through a pipe, off the command line
`ps` shows; `test-secrets` fails a bare host `curl`. A secret for a command
inside a container goes in on stdin, never as an argument (sudo logs them). A new role is also appended to
`WIRE_ROLES` in `lib/wire.sh` — that list sets the order `wire` runs in, and
CI fails a role without exactly one `wire_<role>` under `services/`. The arr
family shares one implementation in `services/_arr/arr.sh`; an arr instance
is a fragment only. A service with nothing to wire (Navidrome, say) has no
`.sh` at all; one with more to say can hold several, named by topic
(authentik: `authentik.sh` and `email.sh`).

A verb that covers several services keeps its own short list of them, in the
order it runs or prints them; a service's part lives in its folder. So far:
`wire` (`WIRE_ROLES` in `lib/wire.sh` -> `wire_<role>`), `rotate-secrets`
(`ROTATE_ORDER` in `lib/rotate.sh` -> `<stem>_secrets` and
`<stem>_secret_rotate`) and doctor's app checks (`DOCTOR_APPS` in
`lib/doctor.sh` -> `<name>_doctor`; `check-registries` fails a
`<name>_doctor` that list leaves out and nothing calls). A verb where order
does not matter keeps no list: it runs each enabled service's hook, found by
its name — `notify test` (`<name>_notify_test`: the app asked to send its own
test through the hub), `update` (`<name>_update_probe`: its check after an
update, rc 1 when it fails), `brand` (`<name>_brand_apply`: the kit onto
the running app; the hub's colours aside) and a download client's
`set-credentials` (`<name>_dl_login_resync PROVIDER`: the app's own copy of
that client's login follows; the arrs' entries follow by name first). So do
`set-credentials arr` (`<name>_arr_login_follow OLD-USER OLD-PASS`: an app
whose page takes the arr login), `set-email` (`<name>_email_follow OLD NEW
USER`: an app that signs people in by email), doctor's accounts section
(`<name>_doctor_accounts`: a sign-in model's own checks) and `link-account`
(an app with `<name>_link_users`, `_link_candidates`, `_link_conflict`,
`_link_plan` and `_link_do` takes part; services/authentik/link.sh says
what each one gets and gives). Every `<name>_<hook>` lives in its
service's folder (the arr family's in `services/_arr/`), and a hook found by
its service's name needs a service of that name — `check-registries` fails
one outside its folder, and one named for no service (a typo never runs).

**An app behind the portal brings its icon**: `services/x/icon.png`, square,
its PNG text fields carrying its Source, Copyright, License, Modified and
Trademark note, and its source and licence in `services/NOTICE-icons.md`.
`check-registries` fails an app with `mediastack.auth` and no icon, and an
icon without those fields; without one its card shows a letter.

**Every secret follows one rule, and `.env` carries any value.** A
`secret` row's value — typed, pasted, answered or generated — is one line
with no control characters (`secret_ok`, `lib/common.sh`); spaces, quotes,
`$` and `\` are carried. Write `.env` through `env_set` and read it through
`env_get`: they keep it in the form compose reads alike (`env_encode` —
double quotes with `\\ \" \$` escaped where the bare form would be
misread). Ask with `ask_secret` (a password) or `ask_secret_token` (a pasted
key). A limit an app has of its own goes in its `<stem>_logins` options
(`pw_max=N`), never a list of characters (`scripts/test-secrets.sh` fails
one).

**A secret the scripts generate needs a way to rotate.** Every `secret` row
of a service's `env.tsv` whose writer is `script` is either a login's password
(its `<stem>_logins` line: `set-credentials`' job), rotated by
`rotate-secrets` (a `<stem>_secrets` line naming it, and
`<stem>_secret_rotate` proving the new value taken and the old refused —
[design-rotate.md](design-rotate.md)), or named in `ROTATE_NOT` with why and
what to do. `scripts/test-rotate.sh` fails CI on one that is none of these. A verb that
needs one service's code at one spot calls it by name — `<name>_<what>`
(`jellyfin_playing` in the interruption gate, `link_<app>_*` in link-account).

**What its image would make root's, it makes first — a hook found by
name.** An image whose start script runs as root and creates files or
folders in its config before switching user (Dispatcharr: its
`uploads/` folder and its token key) leaves them root's, and doctor calls
them mis-owned config. Define `<name>_provision` in its folder: `provision`
(run by `up`, `enable` and `configure`, before anything starts) calls it
for each enabled service, after making its folders. It creates only what
is missing, owned by `<SVC>_UID` and the `mediacenter` group, through one
`sudo sh -c` with a single-quoted body (paths as arguments), and never
replaces what exists.

**Questions are a hook, found by name.** A service that needs an answer
from the operator — a token, a name, a secret it generates once — defines
`<name>_questions` in its folder (`-` in the name becomes `_`). configure's
questionnaire calls it when the service is enabled; nothing else lists it.
It asks and records, and does nothing else: it writes `.env` (and
`local/state` for a one-shot answer) and never runs sudo, Docker, or an
app's API — `scripts/test-questions.sh` runs whole questionnaires with
failing shims for them. Quick mode is honoured with `q_quick`: an answer
with a recommended value takes it and says so (`q_took "Title" "value"`);
one without (a token) is asked in quick too. A recorded answer is read
where it is used (`wire`, `up`) with `env_get`, never asked again there.
`<name>_summary` prints its lines of configure's closing summary
(`label<TAB>value`). A service the catalogue always carries — no
`mediastack.managed` label, nothing switches it (Recyclarr) — has its hooks
run every time; they decide what applies (Recyclarr asks per enabled arr).
An answer meant for one hand-over, not for `.env`, is held in
`local/state` (0600) and deleted once handed over (Apprise's URLs).

**A login the stack makes for itself is declared, not asked.** A service
with an account the stack owns (the operator's, a root, a web UI's)
defines `<name>_logins`, printing one line per login:
`title<TAB>USER_KEY<TAB>PASS_KEY[<TAB>options]` (`-` for a login with no
name). Options: `reserve` (nobody may join the portal under its name),
`pw_max=N`, `user_min=N`, `user_re=ERE` — the app's own limits, from its
source; `target=NAME` (its `set-credentials` target, when not the stem —
qBittorrent's is `qbit`) and `ask_user` (`set-credentials` asks its
username too). That line is all `credentials` and `set-credentials` need:
the login is listed and rotated by it, through `sc_rotate_<target>` in the
folder (the new password; with `ask_user`, the username first) — no list to
add it to. Optional, found by name: `sc_explain_<target>` (what a rotation
moves, shown before the question), `<name>_credentials` (its own lines in
its block of `credentials`, printed as it gives them: `label<TAB>value` is
a row — an address — and any other line a note — who signs in with it; it
formats nothing itself) and
`<name>_api_key` (its key, when an app of the user's — nzb360, LunaSea,
Home Assistant — asks for one: shown in its block with its address;
an arr instance's comes from the arr family by its type label). A secret
only the stack uses, and one the user gave (a VPN key, a token), is left
out of the plain view but shown by `credentials <name>` / `--all` with
its schema meaning and whose it is — straight from its `env.tsv` rows, so
a new service's secrets appear there with nothing more to write. `scripts/check-registries.sh` fails a login without its rotation
and a rotation, explanation, note or key with nothing behind it. Several services sharing one login name it with the
`mediastack.logins` label (the arrs: `arr`, so `arr_logins`). configure
records it under the one stack username, its password generated, unified
or typed (`lib/logins.sh`); `up` and `enable` fill one enabled later the
same way. Its `wire` reads the keys and refuses loud when they are empty —
it never asks, never invents one. CI fails a `*_PASSWORD` setting no
service declares.
`scripts/check-registries.sh` fails a listed name without exactly one
function under `services/`, and a `<service>_*` call that nothing defines.

Two rules keep one service's trouble from ending a whole run, both enforced
by `scripts/test-wire.sh`:

* **A wire step and a credential rotation first check their service is
  enabled** (`svc_enabled x || { info "x not enabled — skipped"; return 0; }`).
  Without it, a stack that never chose the service waits out its API and dies
  (`wire_qbit` on a Deluge-only stack did, until Oct 2026).
* **A failure is reported with `wfail` and the function returns 0** — the step
  itself and any helper it calls unguarded. Under `set -e` a `return 1` ends
  the entire `wire`, not just this app.

**Its own test runs in CI by itself.** `scripts/test-<name>.sh` (sourcing
the entrypoint minus its last line, its app's API as stubs — see
`scripts/test-dispatcharr.sh`) is run by CI's last step when no step names
it (`scripts/ci-unlisted.sh`); give it a step of its own only to name it in
the run's list.

A service that cannot work without another declares it with `depends_on`
(`condition: service_started` when it only needs the other one present):
`configure` and `enable` read that and bring the other along — Seerr and
Wizarr bring Jellyfin. `scripts/test-matrix.sh` renders every service on its
own with what it pulls in, so a missing declaration shows as a render
failure rather than on someone's install.

### Providing a role (wiring by role)

Some connections are a *role* one service plays for others: a download client
for the arrs, Prowlarr and Cleanuparr; a live TV source (tuner and guide) for
Jellyfin. The consumers' code is written once
against the role (`lib/roles.sh`); a provider ships, per consumer type, how
that consumer reaches it — `services/x/provides/<role>.<consumer>.json`:

* **Data and placeholders only.** `{self.host}`, `{self.port}` (a number when
  it is the whole value), `{self.addr}` and `{env.NAME}` (a `.env` setting) —
  nothing else resolves, and anything that needs a decision is code.
* **One file per consumer of the role** (`ROLE_CONSUMERS` in `lib/roles.sh`:
  `download-client.arr.json`, `.prowlarr.json`, `.cleanuparr.json`;
  `live-tv.jellyfin.json`); `"priority"` orders the providers.
* **The stack uses one provider per role:** the role's setting, if it has one
  (`DOWNLOAD_CLIENT`), else the first enabled in priority order; the others'
  entries are switched off, never deleted. A new provider joins that
  setting's `enum:` in `lib/env.schema.tsv`.
* **No `WIRE_CALLERS` line:** the templates a provider ships name who calls
  it, so a VPN toggle on it re-points them (`wire_callers`, `lib/addr.sh`).
* `scripts/test-roles.sh` fails an unknown role, consumer or placeholder, and
  a provider missing a consumer's file. qBittorrent's are the worked example.
* **A role only where providers are interchangeable.** A relationship becomes
  a role when a second provider of it actually exists (download clients:
  qBittorrent, Deluge, Transmission — a usenet client would be one more). One
  provider wrapped in a role is indirection with nothing to gain: the arrs as
  servers (already one family), Jellyfin as the media server and Apprise as
  the hub stay plain code until a second one arrives.

### Its settings

A service's own `.env` settings are described beside it, in
`services/x/env.tsv` (the columns of `lib/env.schema.tsv`, which keeps the
shared ones); `lib/env.sh` reads them all as one schema. The settings
themselves still go in `.env.example` — the one file people read to
understand theirs — and `scripts/test-env.sh` holds the two together.
A new service's own lines there (its `<SVC>_UID`, `<SVC>_UPDATE` and its
`env.tsv` keys) need no `ENV_SCHEMA` bump and no migration: an install gets
its UID when it first starts it, its logins when it is enabled, and every
other key reads its default. Any other change to a setting's line does
(`scripts/check-schema-bump.sh`, run by CI).

**A default is written once: in the schema's `default` column.** `env_get
KEY` returns it when the value is empty or absent, and takes no default of
its own (it refuses one). Every `${KEY}` in your fragment says the same
default — `${KEY:-x}`, never bare — and `.env.example` shows it or nothing;
CI holds all three together. `-` means none: empty is a value of its own
(not set up yet, never, any, generated on first use), and a derived value
(one setting standing in for another) is plain code, not a default. A
family key (`<svc>_PORT`, `<svc>_HOST`) differs per service, so its default
lives in the fragment — a `_HOST` fallback must equal the service's
`mediastack.subdomain`. A service's `<svc>_UID` is allocated, not defaulted:
it ships with its own line in `.env.example` (the next free number) and the
fragment reads a bare `${X_UID}` — `scripts/test-env.sh` fails a UID missing
from `.env.example` or carrying a compose fallback.

**A question's recommended answer is the `recommended` column** — what
`configure`'s quick mode takes, full mode offers, and a blank in the answers
file takes ([design-answers.md](design-answers.md)). `-` for anything not
asked; `ask` when there is no good guess; `default` when it is the default
column's value; `skip` for an optional one best left unset; `=text` when
your code works it out (the text says how); otherwise the value itself,
checked against the key's type. An answer that is not a `.env` value at
all (a token turned into a key, say) gets a row with writer `answers`.

### Wiring it to other apps (`wire`)

If a `wire` role writes this service's address into another app's settings:

* **Build the address with `svc_addr <svc>`** (or `svc_host` + `svc_cport`),
  never a literal: it follows the service's VPN side (`gluetun:<port>` inside,
  `<svc>:<port>` outside). CI (`scripts/test-addr.sh`) rejects a hard-coded
  loopback or gluetun address.
* **List who calls it in `WIRE_CALLERS`** (`lib/addr.sh`), so a VPN
  toggle re-points those roles — unless it reaches them through a role
  template (above), which says so itself. CI (`scripts/test-repoint.sh`) fails if `wire`
  writes an address for a service the table doesn't list.
* **A read that decides whether to create something must fail loud.** A refused
  API read must never look like "nothing configured" — that creates duplicates.
  CI rejects a swallowed read (`|| true`) that doesn't carry a
  `# soft read: <why>` reason.

### Identity: PUID/PGID or `user:` — verify, never assume

Every service runs as its own UID (`<SVC>_UID`) in the `mediacenter` group.
How that is applied depends on the image, and getting it wrong is silent:
an image that ignores `PUID`/`PGID` just runs as root, writes root-owned
files, and later locks itself out when anything corrects the ownership.

* **The image switches user itself** (linuxserver.io, hotio, most *arr
  images): set `PUID=${X_UID}` and `PGID=${MEDIA_GROUP_GID}`.
* **The image runs as whoever starts it** (most official images — jellyfin,
  seerr, navidrome, kavita, audiobookshelf): set
  `user: "${X_UID}:${MEDIA_GROUP_GID}"` and no PUID/PGID. Before shipping,
  confirm from the image's Dockerfile/entrypoint and source that every
  runtime write lands on a bind mount (the image's own tree is root-owned),
  and that it does not bind a port below 1024 (move it with the app's own
  port setting rather than relying on the host's
  `ip_unprivileged_port_start`).

A `PUID` the image never reads is the failure mode this guards against:
audiobookshelf dropped its UID variables in 2.4.0 and kavita commented its
entrypoint user-switch out, and both ran as root here since they shipped, behind
fragments that set `PUID`. `doctor`'s runtime audit now FAILs any service
whose processes don't run as its `<SVC>_UID` — check it on first start.

### Hardening: what CI holds every service to

`scripts/test-safety.sh` holds every service of the stack's own (its compose
source, and each fixture's render) to three rules: `no-new-privileges:true`,
never `privileged` and never the host's network (`privilege`); it drops
`NET_RAW` — or every capability — and adds none and is passed no device
(`caps`); and who it runs as is decided — a non-root `user:`, or `PUID`
(`root`). `./mediastack.sh new-service` writes all of this. An image that
truly needs more (gluetun's `NET_ADMIN` and tunnel device, Traefik and
Pi-hole starting as root) is listed in `test-safety.sh` — `CAP_ADD_OK`,
`RAW_KEEP_OK`, `DEVICE_OK`, `ROOT_OK` — with its reason, in the same review
as the service. Removing a line there is how a service gets stricter.
