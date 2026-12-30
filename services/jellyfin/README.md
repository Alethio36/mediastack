# Jellyfin — the media server

Jellyfin is where the household watches: films, shows, music and Live TV, in
the browser and in Jellyfin's TV and phone apps. The rest of the stack feeds
it — the arrs file media into its libraries, Seerr takes requests against
it, Wizarr and the portal make its accounts.

mediastack runs the official image (`jellyfin/jellyfin`, not linuxserver's).
Migrating from a linuxserver
install: [docs/migration-existing.md](../../docs/migration-existing.md).

## Turning it on

It is in the **standard** pick; otherwise:

```
./mediastack.sh enable jellyfin
```

Its addresses:

- `https://jellyfin.<your domain>` with Traefik (rename: `traefik-setup --hosts`).
- `http://<host>:8096`, plain HTTP, on the LAN only while the stack has no
  domain. With one it answers this host alone: TVs and phones use the `https`
  address, so the password typed — with the portal, everyone's one password —
  never crosses the LAN unencrypted (Jellyfin's auto-discovery is not
  published either way). An old TV app without HTTPS: `JELLYFIN_BIND=0.0.0.0:`
  in `.env`, then `up`; `127.0.0.1:` keeps it closed even without a domain
  (a host with a public address: Docker's ports skip ufw).

Its first start takes up to two minutes; `wire` waits for Jellyfin's own
"Startup complete" before it asks anything.

## Signing in

**The stack's admin** (`JELLYFIN_ADMIN_USER`, its password in `credentials`;
`set-credentials jellyfin` changes it) is a local Jellyfin account: what the
script signs in with, Seerr's owner, and your way in when nothing else works.
Keep it.

**With the portal (authentik)** people sign in to Jellyfin — the web, the TV
and phone apps — with their portal username and password, through Jellyfin's
LDAP plugin (`ldap.<domain>`, reachable from the stack only):

- Who may: the `admin` group, anyone granted Jellyfin (`access grant <user>
  jellyfin`), and the household (`frontend`) while Jellyfin's tier is
  `frontend`, as it starts. `access tier jellyfin admin` makes it admins-only.
- Their Jellyfin account is made on their first sign-in, with every library.
  Jellyfin admin rights follow the portal's `admin` group.
- Taking Jellyfin away — `access`, or their portal account turned off or
  deleted, even by hand in authentik — disables their account and signs them
  out of every device: at once from `access`, within 15 minutes otherwise
  (`people-sync`). Their history stays; allowed again, they sign in as before.
  A person deleted from the portal is also renamed `removed-<name>-<date>`, so
  someone who later signs up under that name starts fresh. Someone you
  disabled yourself in Jellyfin's dashboard stays disabled.
- A sign-in takes several seconds (about eight): the portal checks the
  password live every time, so a changed password or a deactivated person
  counts at once. Only signing in waits — the app keeps its session, so
  playback is not slowed. About five wrong passwords in Jellyfin (not on the
  portal's own page) lock that person out of Jellyfin's sign-in for a day; a reset clears it at once (**Forgot
  password?** on the portal, or `reset-password <user>`).
- A TV or phone can have a password of its own (`LDAP_APP_PASSWORDS=yes`):
  the root README, "A device's own password".
- Existing local accounts keep their history when tied to the portal's:
  `link-account <user>`.

**With Wizarr**, an invitation link makes the person's Jellyfin account, with
its own password. Wizarr reaches Jellyfin with the stack's API key
(`credentials`); after `rotate-secrets`, paste the new one into Wizarr's server
entry (Settings → Servers) — its API cannot set it.

**With neither**, make each person's account in Jellyfin's dashboard (Users).

## Commands

The ones that touch Jellyfin; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status jellyfin               # a deep view: state, health, version, address
./mediastack.sh logs jellyfin                 # its log, live (--no-follow: what is there now)
./mediastack.sh wire jellyfin                 # set it up again — only what drifted changes
./mediastack.sh wire jellyfin --verify        # what drifted, changing nothing
./mediastack.sh update jellyfin               # its newest image, after a restore point
./mediastack.sh rollback jellyfin             # an update broke it: the image and config it had before
./mediastack.sh restore --service jellyfin    # its config from the newest restore point
./mediastack.sh credentials jellyfin          # the stack's admin, its API key, what each is for
./mediastack.sh set-credentials jellyfin      # a new password for the stack's admin
./mediastack.sh disable jellyfin              # off — Seerr and Wizarr need it, so they go first
```

With the portal:

```
./mediastack.sh access tier jellyfin admin    # admins only (frontend: the household again)
./mediastack.sh access grant sam jellyfin     # one person, whatever its tier (revoke: taken back)
./mediastack.sh signout sam                   # end their sign-ins on every device
./mediastack.sh link-account sam              # tie their old Jellyfin account to their portal one
./mediastack.sh reset-password sam            # locked out: a single-use sign-in link to send them
```

Its look:

```
./mediastack.sh brand accent '#E6701E'        # buttons and links in its web client (quote the #)
./mediastack.sh brand background photo.jpg    # the picture behind its sign-in form
```

## What mediastack sets up

`wire jellyfin` (part of every `wire`) does, in order:

- **Its first run**, while Jellyfin is still unclaimed — an unclaimed Jellyfin
  lets any visitor create its admin: the stack's admin, metadata in English
  (US), remote access on, UPnP off.
- **Its name** (`JELLYFIN_SERVER_NAME`, asked by `configure`), set once while
  Jellyfin still shows its container's ID; a name you set in Jellyfin stays.
- **Transcodes** to `TRANSCODE_ROOT/jellyfin` instead of its config folder,
  which restore points archive. Segments are written at the source's bitrate
  for the whole session: give it a few GB per concurrent stream on local disk
  (a NAS share stutters, a tmpfs flies).
- **Its trusted proxy**: with Traefik or NPM in front, the edge's fixed address
  (`TRAEFIK_FRONTEND_ADDRESS`) in Known proxies, so sessions and logs show each
  client's own address, not the edge's; taken out again when neither runs.
  In upstream mode with an upstream that ends TLS, its addresses too (it
  names the visitor before Traefik does); taken out when it goes. Your other
  entries stay.
- **Plugins it installs**, only what the stack needs: LDAP Authentication with
  the portal, Webhook with WatchState.
- **Every plugin watched and updated, yours too** (`JELLYFIN_PLUGIN_UPDATES`,
  default `mediastack`): the update run installs each plugin's newest build
  for the server from Jellyfin's catalog and restarts it once — only when
  nobody is watching (it waits, as the update does). One mediastack needs that
  does not load afterwards gets its previous build back; one of yours is told
  to ops. Before Jellyfin itself moves to a new minor or major version, every
  plugin is looked up for a build for it: LDAP or Webhook without one holds
  Jellyfin where it is (the portal's sign-in would break — told to ops, asked
  again at the next update); yours without one is told to ops, and the update
  goes on. Jellyfin's own "Update Plugins" task is switched off so the two
  never race and nothing restarts behind the wait: `jellyfin` gives it back
  (its schedule, waiting for nobody), `off` updates none. A plugin from no
  repository Jellyfin knows is watched, never updated.
- **One restart** for everything above that Jellyfin reads only at start
  (plugins, proxies), each read back after it. A restart tells the household
  first (the `users` stream).
- **The portal's sign-in** (above), and its accounts kept in step.
- **Live TV**: Dispatcharr's or ErsatzTV's tuner and guide
  ([services/dispatcharr/README.md](../dispatcharr/README.md)). Disabling the
  source saves them and takes them out; enabling it puts them back as they were.
- **Libraries**: one per arr root folder, with its default name (Movies,
  Shows, Music…), made only when no library already covers that folder —
  matched by the folder on disk, never by name, so renaming or merging
  libraries in Jellyfin is safe. Jellyfin sees the media read-only. Each
  watches its folders (real-time monitoring), so an import shows without a
  scan; a library made before Dec 2026 had it off — `doctor` names it, and
  turning it on is yours (Dashboard → Libraries → the library).
- **The stack's API key** (app `mediastack`, `JELLYFIN_API_KEY`): what `doctor`,
  the interruption gate's "is anyone watching" check, `people-sync` and Wizarr use.
- **The household's look** (`brand`): the accent in its web client's custom
  CSS, between two marker lines; your background behind its sign-in form; with
  the portal, a line under the form saying the password is the portal's. Its
  logo stays Jellyfin's.

Around it: with Meilisearch on, its Meilisearch plugin makes search instant
and typo-tolerant in every app, falling back to Jellyfin's own while it cannot
answer ([services/meilisearch/README.md](../meilisearch/README.md); nothing to
set). Anything that would restart
it — an update, a backup, `wire`'s restart for its plugins — waits while
someone is watching (asked at a terminal, deferred by a timer), and one that
goes ahead anyway pauses `NOTIFY_GRACE` seconds for a viewer first. The
container runs as its own user with no new privileges and no raw sockets.

## What stays yours

- **Published server URL** — the address apps and casting are given:
  `JELLYFIN_PUBLISHED_URL` in `.env` (then `up`), or Dashboard → Networking.
- **Hardware transcoding** — pass the device in `custom/override.yml`
  (`devices: ["/dev/dri:/dev/dri"]` under `jellyfin:`), then turn it on in
  Dashboard → Playback → Transcoding.
- **Metadata language and country**, if not English (US).
- **Libraries** after they are made: names, settings, merges.
- **Plugins of your own**: which ones, and their settings. mediastack watches
  and updates them (above), never installs, configures or removes one. A
  plugin can only collide with the stack through what mediastack sets in
  Jellyfin — each one reported to ops when something else changes it (the
  nightly check of in-app changes), never fought: a portal account's sign-in
  (the LDAP plugin's; one switched to a password of its own is said), its
  admin right (the portal's admin group), its block of the custom CSS and the
  sign-in line, its trusted proxy, the transcode path, the LDAP plugin's
  address and filter, the Webhook destination WatchState gives it. Its media
  is mounted read-only.
- **CSS outside the marker lines**, a sign-in line you wrote, Live TV tuner
  and guide settings other than their addresses, the LDAP plugin's settings
  other than where it points and who may sign in.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database, users, settings, plugins | `config/jellyfin/` | yes (transcodes left out) |
| its metadata and art (posters, backdrops, logos, people) | `data/jellyfin/metadata/` | no — on the data drive, with the media |
| its trickplay (the seek-bar previews) | `data/jellyfin/trickplay/` | no — on the data drive, made again |
| its image cache | `cache/jellyfin/` | no — rebuilt |
| transcode segments | `transcodes/jellyfin/` | no |
| the media | `data/media/`, read-only to it | no — the data tree |
| who the stack turned off (so only they are turned on again) | `local/jellyfin-people` | no |

## Its art, metadata files and trickplay

**Jellyfin manages the art**: it fetches posters, backdrops, logos and the
rest, and you choose or upload your own in its dashboard, as anywhere. What
the stack decides is where they are kept: on the data drive, beside the media
and never in it.

- **`DATA_ROOT/jellyfin/metadata/` and `DATA_ROOT/jellyfin/trickplay/`** —
  Jellyfin's own folders, read-write to it alone. Both are large (a big
  library's art runs to around 10 GB, and trickplay grows with every video) and both can be made
  again, so no restore point carries them: each one is a whole copy of every
  config, kept up to 20 times, and the same art in each would multiply it.
  They live and die with the media instead — back up the data drive (a NAS's
  snapshots) and they are backed up with it. Its database stays in its config,
  on a local disk: SQLite on a share is not safe.
- **The media stays read-only to it** (`/media`). The arrs own the library;
  Jellyfin is the stack's most exposed app — the household's, from the
  internet — and its record has flaws that let a signed-in account run code on
  the server. Taken over, it reaches its own folders, never the library
  ([design-libraries, section 1](../../docs/design-libraries.md)).
- **So nothing is written beside the media.** Leave these off in each
  library: the **Nfo** metadata saver, **Save artwork into media folders**,
  **Save trickplay images next to media** — each write would fail, said only
  in its log (`doctor` names a library with one on). Metadata files (`.nfo`)
  are a portable copy of what its database already holds, and the database is
  in every restore point. Moving from a server that wrote them: Jellyfin reads
  them, see [migration-existing](../../docs/migration-existing.md).
- **An install from before** kept both in its config: the next `up` moves
  them to the data drive — copied, checked, then removed from the config;
  Jellyfin stops for it once (its gate asks first). A restore point from
  before brings them back into the config; the next `up` merges them, keeping
  the newer copies. `doctor` names what is still there.
- **Back to an older restore point**: art Jellyfin changed since shows the
  newer version or none until it refreshes the item — nothing else is lost.
- **Its metadata path** (Dashboard → General → Paths) stays empty: a path set
  there is a folder the stack does not keep, and `doctor` says so.
- **Real-time monitoring** keeps one watch per folder, under the host's
  per-user limit (`fs.inotify.max_user_watches`). Past it, its libraries stop
  seeing new files until a scheduled scan, said only in its log: `doctor`
  counts its watches against the limit and gives the line to raise it.

## Known gaps

- **Without a domain its only address is plain HTTP**: passwords cross the
  LAN unencrypted. Give the stack a domain (`traefik-setup`), or keep the
  host's network trusted.
- **A locked-out person is told "wrong password"**, even with the right one;
  authentik's log names each refusal:
  `./mediastack.sh logs authentik --no-follow | grep throttled`.
- **Some of its colours stay blue** — sliders, toggles, the loading ring are
  drawn in a fixed colour the accent cannot reach.
- **Messages inside Jellyfin** were tried and dropped: its web client shows one
  for about five seconds, too brief to read; notices go through the hub
  instead ([watchlist](../../docs/watchlist.md), "Jellyfin in-app toast").
- **Its media bytes need no sign-in — the edge guards them.** Jellyfin
  serves `/Videos/<id>/stream`, `/Audio/<id>/…` and `/Items/<id>/Download`
  to anyone with an item's ID, a hash of the file's path (its own known
  issue, #1501). Through the edge, the stream guard asks Jellyfin whether
  the app's token is good first (`JELLYFIN_STREAM_GUARD`, on;
  `services/traefik/guard.sh`); doctor proves it. Not guarded: the LAN port
  (8096, this host's only once there is a domain). An app that stops
  playing remotely sends no token with its stream: say which, and
  `JELLYFIN_STREAM_GUARD=no` then `up` meanwhile (doctor fails while it is
  off).
- **A plugin is not proven to load before an update, only after**: a build
  that claims the new version but crashes is caught after the restart (LDAP
  and Webhook put back, yours told), not in a rehearsal first
  ([roadmap](../../docs/roadmap.md), "Jellyfin plugins").

## Troubleshooting

- `./mediastack.sh doctor` checks it's claimed, that the stack's key works,
  its plugins are loaded — every one, yours named when it does not run — and
  their repository reachable, its trusted proxy,
  and transcodes left on the config disk — each with its fix.
- `./mediastack.sh wire jellyfin` sets it all again; `wire --verify` shows what
  drifted without changing anything.
- `./mediastack.sh logs jellyfin` — its own log.
- **Every session shows the same address**: it does not trust the edge —
  `wire jellyfin`.
- **"The stack API key is rejected (401)"**: the key was revoked — `wire
  jellyfin` makes a new one.
- **A plugin install fails with 404**: Jellyfin cannot reach its plugin
  repository; `wire` says what blocked it.
- **A TV app cannot find the server**: enter its address by hand —
  `https://jellyfin.<domain>` with a domain, `http://<host>:8096` without.
  An app set up with `:8096` before the stack had a domain stops connecting
  once it has one: give it the `https` address.
