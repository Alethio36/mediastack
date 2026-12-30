# Adding a service

*The plain-language guide is [your-own-app.md](your-own-app.md); this page
is the technical reference.*

Your services live in `custom/services/<name>/`, one folder each —
untracked, passed to compose on every stack operation, and upgrade-safe:

```
custom/services/<name>/
  compose.yml   the service on the label contract below — plain compose, yours to edit
  env.tsv       its settings, rows of the .env schema (lib/env.schema.tsv's columns), each starting <NAME>_
  README.md     what was decided, replaced or refused, what to set in the app by hand
  wire.tsv      the stack's connections it joins — none until you add a line (best effort:
                docs/your-own-app.md, "Joining the stack's connections")
  wire/sign-in.authentik.yaml        optional: its sign-in through the portal (OIDC)
  provides/download-client.<app>.json  optional: it is a download client the arrs use
  icon.png      optional: its portal card (else a letter)
```

No code in it: `wire` and the timers run as root, and a script there would
run as root too — a `.sh` file is refused. The older single files,
`custom/compose.d/<name>.yml`, still work; `doctor` names each with the
move. Never add services to `services/` or edit `docker-compose.yml`: those
are the repo's territory, and local changes there block `upgrade` by
design. (What you change about a *shipped* service goes in
`custom/override.yml` — see below.)

`./mediastack.sh new-service <name>` writes the folder three ways — from
questions at a terminal, from the compose example in the app's docs
(`--from <file>`), or unattended (`--answers <file>`); the design is
[design-new-service.md](design-new-service.md). It:

1. asks (or reads) who opens it (household, admins, nobody), how sign-in
   works (the portal then its own login; the portal only; the portal plus
   your username in a header; the portal plus a stored login), its VPN
   side, its web port and other ports (TCP or UDP), its folders (config,
   cache, transcode, kinds of media, all media, the data root, downloads,
   folders of yours, the Docker socket past a warning), how the image takes
   its user (PUID/PGID, `user:`, or neither) and its id (the next free one
   from 13000, checked against the host's users and groups), the variables
   it needs (a secret-looking one generated) and the extras;
2. with `--from`, translates the example through `docker compose config
   --no-interpolate`: each field translated, kept, replaced (said) or
   refused (`network_mode: host`, `privileged`, `build:`, host `pid`/`ipc`/
   `userns_mode`, `volumes_from` — nothing written); a field outside those
   lists asked; its other containers members of its shard
   (`mediastack.shard`), renamed `<name>-<x>` with the addresses naming them
   rewritten; its variables settings of the service; a placeholder secret
   never kept;
3. writes the folder, renders it (compose must accept it, its labels must
   be the catalogue's), refuses a host port already published and asks for
   another (`<NAME>_PORT`), marks a folder of yours on a drive or share of its own (up and the
   5-minute check hold it to its marker), allocates its UID, then enables
   it and waits for Docker's verdict. Anything failing before the stack is
   touched removes the folder and its settings.

The result is ordinary compose: edit it any time — environment variables,
devices, a healthcheck, another container — and `upgrade` never touches it.
You can also write a folder by hand or drop in one someone shared; the
label contract below is what makes the stack manage it.

**The header sign-in's limit.** With `mediastack.auth.header`, the app
trusts the header from whoever reaches it. The edge strips a client's copy
and the app gets no LAN port, but a container on the same zone network
could still reach it directly with a forged header. Use it for apps you
would trust on that side.

Rules for a service file of yours (a folder's `compose.yml`, or an old `custom/compose.d/` file):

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

Every `mediastack.*` label a service may carry. The table is generated from
the catalogue, [lib/labels.tsv](../lib/labels.tsv): check-registries holds
every shipped fragment to it, and `doctor` holds a service of yours to it — a
label it does not know is a typo, said by name. The *new-service* column is
the step of `new-service` that writes it (`-`: the stack's own services, or
by hand).

<!-- labels: generated from lib/labels.tsv by scripts/labels-doc.sh — edit the catalogue, not this table -->
| Label | Value | new-service | Meaning |
|---|---|---|---|
| `mediastack.managed` | `true` | - | required on every service: the stack manages it (status, update, doctor, backup) |
| `mediastack.desc` | `text` | - | one-line description shown in configure's service picker and `status` |
| `mediastack.vpn` | `bool` | vpn | default VPN membership. On a **toggle-enabled** service only the default (`<SVC>_VPN` in `.env` / the `vpn` command overrides); on a **static** service the fragment itself sets `network_mode: "service:gluetun"` with no `ports:` of its own. `leak-test` audits the live result either way |
| `mediastack.vpntoggle` | `true` | vpn | operator-selectable VPN membership: `vpn_gen` generates its network, host port and Traefik route from its labels, so the fragment carries none of those (docs/vpn-membership.md) |
| `mediastack.vpnfollow` | `true` | vpn | a helper of what runs behind the VPN (FlareSolverr, Recyclarr): no switch of its own — vpn_gen puts it in gluetun's namespace while the stack has a VPN, on its zone's networks without one (VPN=off). Its fragment names no network; it carries mediastack.zone for the second case |
| `mediastack.tunnel` | `true` | - | (in gluetun's namespace only) part of the tunnel itself, not behind it: starts with gluetun, before the leak gate, never held by it — for what the gate's own checks need (Unbound). Removed when gluetun is recreated, so it must keep nothing |
| `mediastack.torrent` | `true` | - | a torrent client: out of the VPN its traffic leaks on the host IP, so `vpn_gen` warns and `vpn <svc> off` refuses without `--i-know` |
| `mediastack.zone` | `enum:frontend\|backend\|edge` | access | its side of the stack (lib/networks.tsv): `frontend` for an app the household opens, `backend` for the tools and the acquisition side, `edge` for the proxy's own |
| `mediastack.links` | `names` | - | the link networks it joins besides its zone (lib/networks.tsv): each a narrow path to one other service, nothing else of that side |
| `mediastack.bridges` | `names` | - | the zones it also joins as a whole (Seerr reaches Jellyfin on the frontend; Prowlarr the arrs on the backend) |
| `mediastack.reached_by` | `names` | - | the services that join its network to reach it while it is behind the VPN (Dispatcharr: Jellyfin) |
| `mediastack.networks.fixed` | `true` | - | its networks are written in its fragment, not generated (a fixed address on the edge) |
| `mediastack.port` | `port` | ports | the port the app listens on INSIDE its container — `vpn_gen`'s published port, the Traefik backend port, and what other containers dial. The host-side port comes from the rendered `ports:` (`svc_port`), so `<SVC>_PORT` keeps the status table, `wire`'s calls and the readiness gates on the overridden port |
| `mediastack.ports.extra` | `ports` | ports | (toggle services) its other ports, each with its protocol (`"7359/udp 1900/udp 6881/tcp"`; `"1901:1900/udp"` publishes the container's 1900 on the host's 1901): on the LAN beside its web port, held to the port audit, UDP included. Behind the VPN its TCP ones are published on gluetun and its UDP ones nowhere: a UDP reply leaves by the tunnel (vpn_gen says so) |
| `mediastack.hostport` | `enum:true\|false\|local\|people` | access | (toggle services only) its host port: `true` on the LAN (default); `false` none, Traefik only (a container port that would collide on the host, e.g. :80); `local` 127.0.0.1 only, the script's way in; `people` 127.0.0.1 while the stack has a domain, the LAN without one (`MEDIASTACK_DOMAIN_BIND`) |
| `mediastack.appport` | `port` | - | (the arrs) the in-app listening port seeded into `config.xml` before first boot — instances share gluetun's namespace, so the image default would collide |
| `mediastack.subdomain` | `text` | access | its HTTPS name under the stack's domain, and the status URL column (`<SVC>_HOST` in `.env` overrides) |
| `mediastack.internal` | `true` | access | reachable on the LAN only: status marks it instead of printing a URL |
| `mediastack.auth` | `enum:gate\|native` | access | who guards its address: `gate`, the portal first (mediastack-gate); `native`, its own login only |
| `mediastack.auth.ownlogin` | `enum:false` | access | (with `auth: gate`) it has no login of its own: served only through the portal — without one, its route refuses everyone and its host port listens on 127.0.0.1 only (Apprise) |
| `mediastack.auth.group` | `text` | - | (with `auth: gate`) a household gate: the portal group let through besides the admins (`frontend`) |
| `mediastack.auth.bypass` | `paths` | - | (with `auth: gate`) the paths that skip the gate, each guarded by the app itself (Navidrome's `/rest/` for music apps; public shares) |
| `mediastack.auth.inject` | `true` | - | (with `auth: gate`) past the gate, Traefik adds the tool's own login — its `<svc>_login_middleware` writes the header (Transmission, Dispatcharr) |
| `mediastack.auth.header` | `header` | access | (with `auth: gate`) past the gate, Traefik passes the portal's username in this header, which the app trusts (reverse-proxy / header authentication); the stack strips it from every incoming request and publishes no LAN port, since anything reaching the app directly could fake it |
| `mediastack.auth.login` | `settings` | access | (with `auth: gate`) past the gate, Traefik adds HTTP Basic from these two `.env` settings (its user, its password): an app with one fixed account |
| `mediastack.tier` | `enum:frontend\|admin` | access | who may open it by default, under the portal (`access tier` moves it; `<SVC>_TIER` in `.env` keeps the move). On a gated app the default without it is `frontend` for a household gate, `admin` for a tool; on an app with its own login it puts it under the rule — `access` covers it, and its own sign-in must follow |
| `mediastack.people` | `enum:follow\|none\|source` | - | **required on every app people sign in to**: what happens to their accounts there. `follow` — they follow the portal (bring `<svc>_people_follow`); `none` — nothing to follow, with a comment saying why; `source` — it is where people come from (authentik, Wizarr). CI holds the function and the label together |
| `mediastack.access.of` | `name` | - | (an app with its own login that signs people in through another app) its portal card follows that app's rule — Seerr's follows Jellyfin's |
| `mediastack.card.path` | `path` | extras | where its portal card opens past its address: its own sign-in start, when its page would otherwise detour through an "unauthorized" notice (Kavita: `/oidc/login`) |
| `mediastack.user_facing` | `true` | access | household-facing: an update to it tells the `users` stream, not just `ops` (`notify route` overrides that per install); also the portal's household cards and its Getting started page |
| `mediastack.guide` | `text` | extras | (required with `user_facing`) its entry on the portal's Getting started page, in the household's words: what it is for — `{portal}` stands for the portal's name |
| `mediastack.guide.signin` | `text` | extras | (required with `user_facing`) how the household signs in to it, for the Getting started page |
| `mediastack.guide.order` | `number` | extras | where its Getting started entry sits (lowest first, else 50; Jellyfin 10, Seerr 20) |
| `mediastack.activity` | `paths` | extras | the paths that mean someone is *consuming* (streaming, a reader's pages), not just connected: Traefik counts them, and anything that would restart the app first asks whoever used it in the last 10 minutes. `doctor` warns when one has counted nothing for a week |
| `mediastack.route.fallback` | `name` | - | while it is down, its routes go to this other service (a service sitting in front of another's address answers that address while it is down); needs `route.health` |
| `mediastack.route.health` | `path` | - | (with `route.fallback`) the path Traefik asks every 10 s — one it answers 200 without a sign-in |
| `mediastack.config` | `bool` | folders | owns `${CONFIG_ROOT}/<service>`: made, its ownership checked, backed up |
| `mediastack.backup` | `true` | - | its `${CONFIG_ROOT}/<service>` is in every restore point but neither made nor audited — a folder whose files the stack writes itself (Traefik) |
| `mediastack.cache` | `true` | folders | owns `${CACHE_ROOT}/<service>`: made, never backed up |
| `mediastack.transcode` | `true` | folders | owns `${TRANSCODE_ROOT}/<service>`: made, never backed up — for apps writing video segments while streaming |
| `mediastack.kinds` | `kinds` | folders | the kinds of media it files into or shows: `kind` alone, through its whole-data-root `/data` mount (an importer); `kind:/path`, its own mount of the kind's folder there, `:ro` when it only shows it. Its kind's extra library folders follow (custom/libraries.ini); check-registries holds it to the mounts |
| `mediastack.datadirs` | `paths` | - | extra `${DATA_ROOT}` folders `configure` makes for it — for a folder of yours outside the kinds of media (every kind's folders are made already) |
| `mediastack.preset` | `enum:standard` | - | in configure's **standard** preset; `.env.example`'s `COMPOSE_PROFILES` lists exactly these |
| `mediastack.conflicts` | `names` | extras | does the same job as these and never runs beside them (either side may say it): `configure` asks which to keep, `enable` refuses the second |
| `mediastack.installer` | `text` | - | set up by its own command (this verb), not `enable`/`configure` |
| `mediastack.logins` | `name` | - | the stem of the one login several services share (the arrs: `arr`, so `arr_logins`) |
| `mediastack.shard` | `name` | - | a member of this service's shard: backed up, updated and stopped with it (authentik's database, worker, outposts) |
| `mediastack.shard.readonly` | `true` | - | (a shard member) it writes nothing of the shard's — every mount read-only — so it may run as its own user (Traefik's pages) |
| `mediastack.health` | `enum:image` | extras | its image ships its healthcheck: `doctor` fails it the day an image drops one |
| `mediastack.errors` | `regex` | extras | what counts as an error line for `doctor`'s log check and `log-errors` (case-insensitive); default: a line with the word `error` or `fatal`. Set it for an app whose logs carry a level, so a logger name holding the word is not counted |
| `mediastack.errors.except` | `regex` | extras | lines the errors pattern matches that are routine for this app (Kavita logs its startup migrations at `[Fatal]`) |
| `mediastack.errors.fatal` | `regex` | extras | the error lines that are fatal (`log-errors`: told every night they occur, acknowledged or not); default: a line with the word `fatal` or `panic` |
| `mediastack.warnings` | `regex` | extras | what counts as a warning line, for an app whose logs carry a level (`log-errors`: the weekly roll-up); default: none — warnings are not told apart by their words |
| `mediastack.arrtype` | `enum:sonarr\|radarr\|lidarr` | - | (the arrs) which arr this instance is: every per-type fact comes from its row in `ARR_META` (services/_arr/arr.sh) |
| `mediastack.rootfolder` | `path` | - | (the arrs) its root folder inside the container (`wire arr` registers it; Seerr and Jellyfin's libraries follow it); its folder named by the kind's setting |
| `mediastack.category` | `text` | - | (an importer) its download category and folder under `torrent/`: the category of a kind it writes |
| `mediastack.jflibrary` | `text` | - | (the arrs) the Jellyfin library name `wire jellyfin` gives its folder (default: its type's, e.g. "Movies") |
| `mediastack.trashprofile` | `text` | - | (the arrs) the TRaSH profile it exists for (`uhd`, `anime`): `trash-sync` takes it instead of asking |
| `mediastack.clamd-conf` | `hash` | - | (ClamAV) its clamd.conf's hash: a changed file recreates it |
| `mediastack.unbound-conf` | `hash` | - | (Unbound) its configuration's hash: a changed file recreates it |
<!-- labels: end -->

Traefik's own `traefik.http.routers.*` labels give an HTTPS name natively;
the stack turns them into Traefik's routes file (Traefik reads no Docker API:
docs/edge.md). What it turns: a router's rule, entry points, TLS,
middlewares, service and priority; a service's port; a `redirectregex`
middleware. Anything else stops the command, naming the label.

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
rm -r custom/services/myapp            # its definition (an old single file: custom/compose.d/myapp.yml)
sed -i '/^MYAPP_/d' .env               # its UID/UPDATE/PORT/VPN/HOST/NOTIFY variables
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
`services/x/x.sh` holds the app's API client and its `wire` setup
(`x_wire`), sourced by the entrypoint. The client calls `scurl`
(`lib/common.sh`), never `curl`: it takes curl's options and sends the
headers, login, body, cookie and URL through a pipe, off the command line
`ps` shows; `test-secrets` fails a bare host `curl`. `jq` needs nothing:
the stack's `jq` is a function (`lib/common.sh`) that sends every `--arg` and
`--argjson` value through a pipe too, so write jq as usual. A secret for a command
inside a container goes in on stdin, never as an argument (sudo logs them). Nothing is
appended anywhere: `wire` takes a turn per family in the order the
`wire.tsv` files make (MVP 12b stage 4b), and finds its hooks by name —
`x_wire` (its setup), `x_wire_done` (steps that must follow its connects:
Seerr's first-run initialise, Cleanuparr's cleaners), `x_session` (signing
in where its setup did not run: `wire` of another service whose pairs its
code connects). CI fails a hook named for no family with a `wire.tsv`, and a
setup defined twice or outside `services/`. The arr
family shares one implementation in `services/_arr/arr.sh`; an arr instance
is a fragment only. A service with nothing to wire (Navidrome, say) has no
`.sh` at all; one with more to say can hold several, named by topic
(authentik: `authentik.sh` and `email.sh`).

A verb that covers several services keeps its own short list of them, in the
order it runs or prints them; a service's part lives in its folder. So far:
`rotate-secrets` (`ROTATE_ORDER` in `lib/rotate.sh` -> `<stem>_secrets` and
`<stem>_secret_rotate`); `wire`'s order comes from the `wire.tsv` files
(above). A verb where order does not matter keeps no list:
it runs each enabled service's hook, found by its name — doctor's app checks
(`<name>_doctor`, run once, in name order, when the app is enabled and up;
`check-registries` fails a `<x>_doctor` named for no service that nothing
calls — MVP 12b stage 4 took `DOCTOR_APPS` out), `notify test` (`<name>_notify_test`: the app asked to send its own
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
  (`qbittorrent_wire` on a Deluge-only stack did, until Oct 2026).
* **A failure is reported with `wfail` and the function returns 0** — the step
  itself (a setup, a done hook, a session, a connect or disconnect) and any
  helper it calls unguarded. Under `set -e` a `return 1` ends the entire
  `wire`, not just this app. A step that must stop what follows it says so
  with `wire_halt`: in a setup or a session, the pairs its code connects wait
  for a run where it signs in; in a connect, that app's remaining pairs and
  its done hook wait.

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

### What it relates to (`wire.tsv`)

How a service joins others — a download client for the arrs, a live TV
source for Jellyfin — is declared in its own folder, never in a list in the
core (docs/design-wire.md; MVP 12b moves every connection here, one
relation at a time). `services/x/wire.tsv`, tab-separated:

```
format	1
want	download-client
offer	live-tv
```

| Line | Meaning |
|---|---|
| `format N` | first, always: the file's format (1) — a newer one is refused |
| `need RELATION` | it cannot work without one: none enabled stops its wiring, said |
| `want RELATION` | better with one: connected when one is enabled, left quietly when not |
| `offer RELATION` | it provides it |
| `after SERVICE` | its own setup waits for that one's, where no relation says so |
| `family NAME` | its relation code and templates go by NAME (the arr instances: `family arr`) |
| `blind` | its setup writes without reading back |

Anything else — an unknown word, a relation not defined, an `after` naming
no service — stops `wire` before it calls anything, naming the file and
line. The relations, defined once in `lib/relations.tsv`:

<!-- relations: generated from lib/relations.tsv by scripts/relations-doc.sh — edit the registry, not this table -->
| Relation | Shape | Providers used | Meaning |
|---|---|---|---|
| `download-client` | pair | one: `DOWNLOAD_CLIENT`, else the first in priority order | where the stack's downloads are sent: the torrent client the arrs, Prowlarr and Cleanuparr use |
| `live-tv` | pair | one: the first in priority order | a source of TV channels and their guide, as Jellyfin's tuner |
| `indexer` | pair | every enabled one | the search sites an app finds releases on, kept in one place |
| `captcha-solver` | pair | one: the first in priority order | solves the browser challenges some search sites put in front of their pages |
| `virus-scan` | pair | every enabled one | checks what is downloaded before it is imported into the library |
| `notifications` | pair | every enabled one | where an app sends its alerts, to reach the household and its admins |
| `media-manager` | pair | every enabled one | an app that finds, downloads and organises one kind of media (films, series, music) |
| `media-server` | pair | one: the first in priority order | the server that plays the library to the household |
| `sign-in` | gather | one: the first in priority order | signing in through the portal (OIDC): one account for every app that offers it |
| `user-directory` | pair | one: the first in priority order | the portal's list of people, read by an app that checks logins itself (LDAP) |
<!-- relations: end -->

**The code that connects two services lives with the app whose API is
called:** `<family>_<relation>_connect PROVIDER CONSUMER` (a `-` in the
relation becomes `_`) — `arr_download_client_connect` in the arrs' folder,
since an arr's API takes the download client. `relation_connect CONSUMER
RELATION` (`lib/roles.sh`) picks the provider, says once when its
credentials are not made yet, and calls it — the consumer's family first,
then the provider's. `scripts/test-relations.sh` fails a relation a
consumer declares that no function connects.

**Where providers are interchangeable, a template says how to reach one:**
`services/x/provides/<relation>.<consumer family>.json` —

* **Data and placeholders only.** `{self.host}`, `{self.port}` (a number when
  it is the whole value), `{self.addr}` and `{env.NAME}` (a `.env` setting) —
  nothing else resolves, and anything that needs a decision is code.
* **One file per consumer family** (each service whose `wire.tsv` wants or
  needs the relation: `download-client.arr.json`, `.prowlarr.json`,
  `.cleanuparr.json`; `live-tv.jellyfin.json`); `"priority"` orders the
  providers. A provider shipping one says `offer` it in its `wire.tsv`.
* **The stack uses one provider** where the relation chooses one: its
  setting, if it has one (`DOWNLOAD_CLIENT`), else the first enabled in
  priority order; the others' entries are switched off, never deleted. A new
  provider joins that setting's `enum:` in `lib/env.schema.tsv`.
* **Nothing to list for a VPN toggle:** `up` runs `wire <moved>` — its setup
  and every pair it is in, either side — so its consumers' entries are
  re-pointed by their connects.
* `scripts/test-roles.sh` fails an unknown relation, consumer or placeholder,
  and a provider missing a consumer's file. qBittorrent's are the worked
  example.

**Where one provider gathers from every consumer, the consumer ships its
part:** `services/x/wire/<relation>.<provider>.<ext>`. Today that is
`sign-in`: an app that signs in through the portal (OIDC) ships authentik's
side of it — its client, as blueprint entries — in
`wire/sign-in.authentik.yaml`, and says `want sign-in` in its `wire.tsv`.
Its own side (its OIDC settings, in its own `<x>_wire`) stays its own code.
Kavita's, Audiobookshelf's and Cleanuparr's are the worked examples.

* **Gathered when it is enabled,** after the portal's own setup, into the
  one blueprint authentik applies (`authentik_portal_blueprint`): its
  entries may refer to the portal's (`!KeyOf group-admin`), and authentik
  applies the whole again when any part changes.
* **Two placeholders, filled when gathered:** `{{self.url}}` — the app's own
  address (`https://<its name>.<domain>`) — and `{{env.NAME}}` — a setting
  its `env.tsv` or authentik's declares (its client secret: authentik makes
  and rotates those). Doubled, as YAML gives single braces a meaning; put
  each inside a double-quoted string. Anything else, a setting declared
  nowhere, an empty one, or a value with a quote or backslash stops `up`,
  naming the file and line. Comment lines are copied as they are.
* **Every `!Find`** in it must name something authentik makes before our
  setup runs (`scripts/test-authentik.sh` holds the list).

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

If `wire` writes this service's address into another app's settings:

* **Build the address with `svc_addr <svc>`** (or `svc_host` + `svc_cport`),
  never a literal: it follows the service's VPN side (`gluetun:<port>` inside,
  `<svc>:<port>` outside). CI (`scripts/test-addr.sh`) rejects a hard-coded
  loopback or gluetun address.
* **Write it in a relation's connect, and have the service `offer` that
  relation** — a VPN toggle runs `wire <moved>`, which runs every pair the
  service is in, so the connects re-point what they wrote. CI
  (`scripts/test-repoint.sh`) fails an address written for a service that
  offers nothing, and an app handed the hub's address that does not want
  `notifications`.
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
