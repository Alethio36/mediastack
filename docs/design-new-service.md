# Design: your own services (`new-service`, refurbished)

*Status: agreed in discussion (9 Dec 2026), step 12a.9; built 9 Dec 2026 in
two batches — the contract (catalogue, kinds by label, folders, extra ports,
sign-in levels), then the verb (questions, `--from`, `--answers`), doctor's
checks and the guide ([your-own-app.md](your-own-app.md)). Proven on
the test box 10 Dec 2026 (section 17; what was found: the roadmap, 12a.9). Known limits: an app's database joins the app's zone
(a link network of its own would need a registry row: lib/networks.tsv is
the stack's); the header level's same-zone reach (section 6).*

`new-service` was one of the first verbs (Sept 2026). It writes a single
compose file into `custom/compose.d/` from ten questions. Since then the
stack grew a contract it knows nothing of: access per tool and the portal's
levels, the kinds of media and extra library folders (12a.8), the shared
question helpers and answers files, the label-driven portal cards, `doctor`'s
log and identity checks. A service made with it today runs, but sits on the
web with only its own login, cannot say what media it reads, and cannot be
installed unattended. This design brings it level with the shipped services,
and opens it to what an app's own docs give you: its compose example.

## 1. What it is for

Running an app mediastack does not ship, with the treatment a shipped one
gets: an HTTPS name, the portal in front and its card on the portal, the VPN
if wanted, its own host user and folders with the stack's permissions,
backups, image updates, `doctor`, the extra library folders — without
touching the stack's own files.

- **Yours to edit.** A service of yours lives in `custom/services/<name>/`;
  every file there is yours. Only the stack's tracked files stay untouched
  (`upgrade` refuses an edited tree); a shipped service is changed through
  `custom/override.yml`.
- **Upgrades.** Image updates: the nightly update run updates it like any
  service, a restore point first, `rollback` included. The stack's own
  upgrades never touch `custom/`: when a later version renames a label,
  `doctor` names the old one and its replacement. Version pinning (step 14)
  is the repo's for shipped services; yours stays on the tag you chose.
- **Sharing one.** Through an issue, not a pull request (the owner's call:
  contributors stay his own account, and every service lands reviewed and
  proven on the test box): the "Submit a service" template asks for the
  folder's files, what was tested, the app's docs. It is brought in as the
  owner's commit, moved to `services/<name>/`, plus what CI asks of a shipped
  service (an icon, its README's sections, tests).

## 2. The three ways in

```
./mediastack.sh new-service <name>                    # questions
./mediastack.sh new-service <name> --from <file>      # the compose example from the app's docs
./mediastack.sh new-service <name> --answers <file>   # either, unattended
```

Each writes the same folder:

```
custom/services/<name>/
  compose.yml   the service on the stack's contract — plain compose, yours to edit
  env.tsv       its settings: name, type, default, secret or not (the values live in .env)
  README.md     what was decided, what was replaced or refused, what to set in the app by hand
  icon.png      optional: its portal card (else a letter)
```

**No code in it.** A shipped service may bring `<svc>.sh`; a folder of yours
may not: `wire` and the timers run as root, and the stack would source your
code as root. Compose, settings, README, icon.

**Old files keep working.** `custom/compose.d/<name>.yml` is still read; the
new verb only writes folders. `doctor` mentions an old file once, with the
move (`mkdir custom/services/<name>`, the file as its `compose.yml`).

## 3. Before you start

The guide's first page, and a few lines the verb prints before its first
question:

- **The app's docs:** its compose example, the port it listens on, whether
  it takes `PUID`/`PGID`, whether its settings mention "reverse proxy
  authentication" (or "header authentication", "trusted header").
- **Folders of your own it needs:** make them first; a drive mounted at boot,
  a share through `add-mount`. The verb never creates a host folder.
- **Media:** which kinds it reads, which it writes.
- **Who uses it:** the household, admins, or nobody directly.
- **Secrets:** the passwords and keys it wants — the stack can generate them.

## 4. The steps

1. **Name** — lower case, digits, dashes; not a service already; not a
   reserved name (the stack's own services, `custom`, `local`…).
2. **Source.**
   - Questions: the image, looked up in its registry (a typo is asked again;
     a private image allowed past a question).
   - `--from`: section 5.
3. **Who opens it** — the household, admins, or nobody (internal: no
   address, no card). Then how sign-in works (section 6).
4. **VPN** — on or off, the rule of thumb said (fetching content: on;
   serving it: off); `vpn <name> on|off` flips it later.
5. **Ports** — its web port (the address, the host port), and extra ports
   (section 7).
6. **Folders** — section 8.
7. **Identity** — its own host user (section 9).
8. **Settings** — every variable it needs (section 10).
9. **Extras** — optional, safe to skip: an icon, its entry on the portal's
   Getting started page, the levels its log writes (for `doctor`), a
   healthcheck, services it cannot run beside. Offered from the label
   catalogue (section 11).

**Checked throughout.** Every answer by the types `.env` uses (port, path,
folder name, choice), an answers file the same; after writing: compose must
accept the file, its labels are held to the catalogue, its ports to the port
audit, the refused list applies. Anything failing before the stack is
touched removes the folder (and regenerates the overlay). Then it is
enabled, Docker's verdict awaited, and it says: its address, who opens it,
its VPN side, its ports, what to set in the app by hand.

## 5. `--from`: a compose example, translated

The script never reads compose YAML itself. `docker compose config
--no-interpolate --format json` turns any valid file — short or long syntax,
anchors, `extends`, list or map environment — into one form, and keeps every
`${VAR}` as written (proven 9 Dec 2026 in the sandbox: two very different
files came out the same; `${API_KEY:?…}` and `${APP_TAG:-latest}` survived).
Every field of that form lands in one of four buckets:

| Bucket | Fields | What happens |
|---|---|---|
| translated | `image`, `ports`, `environment`, `volumes`, `user`, `depends_on`, `healthcheck`, `env_file` | onto the stack's contract: sections 6–10 |
| kept as is | `devices`, `command`, `entrypoint`, `shm_size`, `ulimits`, `tmpfs`, `working_dir`, `cap_add`, `sysctls`, `stop_grace_period`, `group_add` | copied; the stack has no opinion |
| replaced, and said | `container_name`, `restart`, `networks`, `logging`, `labels`, `hostname`, `dns` | the stack's own; the README lists what was dropped |
| refused, with why | `network_mode: host`, `privileged`, `build:`, `pid: host`, `ipc: host`, `userns_mode: host` | nothing written; the reason and the way out said (host networking bypasses the stack's networks and the VPN) |

A field outside the four lists is shown to you, never dropped silently, and
asked: keep it, or leave it out. Several services in one example (an app
and its database) become one group: the one with a web port gets the
address; the rest stay internal, their volumes under the app's config
folder. An image that needs a local `build:` is refused: there is no image
to pull.

The translator is tested against real compose examples from apps' docs (an
lsio image, an official one, an app with a database, one with extra UDP
ports), each byte-compared with its expected translation like the snapshot
fixtures.

## 6. Who opens it, and how sign-in works

Four levels, each a label the edge already understands or a generic version
of one it has:

| Level | Traefik does | For apps that… | The stack also |
|---|---|---|---|
| portal, then its own login | the gate, then the app's page | have a login (the default when they do) | — |
| portal only | the gate | have no login | listens on 127.0.0.1 only (no LAN port) |
| portal + your name in a header | the gate, then passes the portal's username in a header the app trusts (`Remote-User` by default, asked) | support reverse-proxy / header authentication | closes its LAN port and strips that header from every incoming request: anything reaching it directly could fake it |
| portal + a stored login | the gate, then adds a Basic-auth header from a secret in `.env` | have one fixed account | the generic form of what Transmission and Dispatcharr do with code today |

The audience (household, admins) is the tier: its card goes on that shelf,
`access` moves it like any app's. "Nobody" means internal: no address, no
card, no host port. The README says, for the header level, where the app's
own switch usually is; the switch is the app's, not the stack's.

## 7. Ports

- **Its web port** — the one the address and the host port follow (today's
  `mediastack.port`).
- **Extra ports, TCP or UDP** — a new label (`mediastack.ports.extra:
  "7359/udp 1900/udp 6881/tcp 6881/udp"`): published on the service, each
  held to the port audit, UDP included.
- **The LAN; behind the VPN, TCP only.** An extra port opens on the LAN.
  Behind the VPN a TCP port is published on gluetun and a UDP port nowhere.
  gluetun routes what leaves from its own stack address back out `eth0`
  (`ip rule`: `from <its eth0 address> lookup 200`), and a TCP reply always
  leaves from the address the connection came in on. A UDP reply from a
  socket on every address takes the route to its destination instead —
  the tunnel, the leak protection the leak gate proves — and never reaches
  the LAN (proven on the test box, 9–10 Dec 2026: a UDP echo answered off the
  VPN, inside gluetun's namespace and through 127.0.0.1, never from the
  LAN; `ip route get <LAN>` in gluetun: `dev tun0`, `… from <its eth0
  address>`: `dev eth0`). The same holds for a VPN'd app's own web port: TCP,
  so it answers. Opening a LAN route into gluetun would be the leak itself,
  so `vpn_gen`, `new-service` and the README say it instead. A port the VPN
  provider forwards is VPN depth's (FIREWALL_VPN_INPUT_PORTS), and
  unaffected.

## 8. Folders

One vocabulary for every root — the compose file holds the mount, written
with the root's setting; a label says what it is, and backups, `doctor`, the
manifest and the 5-minute check read it:

| Folder | Where | Notes |
|---|---|---|
| config | `CONFIG_ROOT/<name>` | backed up. **On a network share: warned** — apps keep SQLite databases there, which corrupt over NFS/SMB (unreliable locking); `doctor` says the same |
| cache, transcodes | `CACHE_ROOT/<name>`, `TRANSCODE_ROOT/<name>` | not backed up |
| media by kind | `/comics`, `/books`… (`mediastack.kinds: "comics:/comics:ro"`) | read-only or not; the kind's extra library folders follow |
| all of the media, read-only | `/media` | a player or reader of everything |
| the whole data root | `/data`, one mount | importers: hardlinks and moves need the one mount |
| downloads | `torrent/<category>` | |
| scratch | `tmpfs` | in memory, gone at restart |
| a host file, read-only | `/etc/localtime` and the like | |
| **a host folder of yours** | any existing folder | the catch-all: it must exist (never created — a missing one is an unmounted drive, and one made would be on the system disk); refused for system folders (`/`, `/etc`, `/boot`, `/proc`, `/sys`, `/var/lib/docker`, `/root`) and for anything overlapping the stack's roots; read-only unless you say it writes, then its permissions checked like a library folder's; on a share, watched by the 5-minute check |
| the Docker socket | `/var/run/docker.sock` | **allowed only past a hard warning**: it gives the app root on the host |

`--from` maps each volume by where it points (`/config` to the config root;
a media-looking folder asks which kind; anything else asked), and says the
mapping in the README.

## 9. Identity: its own user

- **Its own host user** in the media group, made by `provision` like every
  shipped app's; its config folder its own, media shared through the group
  (group-writable, setgid folders). `fix-perms` repairs ownership.
- **Its id.** Generated (the default): the next number in the stack's range
  (`UID_BASE`, 13000) that no service in `.env` and no host user or group
  holds (`getent`), skipping any taken. Or typed: held to the same check,
  refused when taken. *The free-on-the-host check is new for every service:
  today's allocator takes the highest `*_UID` plus one without asking the
  host — fixed in this step for the shipped services too, with a test.*
- **How the image takes it:** `PUID`/`PGID` (the image switches itself),
  `user:` (it runs as whoever starts it), or neither (root, or a fixed user
  of its own). `--from` answers it when the example sets `PUID`. `doctor`
  fails a service whose processes don't run as its user.

## 10. Settings

Every variable it needs becomes a setting of the service, declared in its
`env.tsv` (so `.env` validates it by type), its value in `.env`:

| In the example | Becomes |
|---|---|
| a reference, `${DB_PASSWORD}`, `${API_KEY:?…}` | `<NAME>_DB_PASSWORD`, prefixed so it never clashes; asked, a required one must get a value |
| a reference whose name looks secret (`PASSWORD`, `TOKEN`, `KEY`, `SECRET`) | secret: a generated value offered, typed hidden, never printed; `credentials <name>` shows it |
| a secret-looking literal, `ADMIN_PASSWORD: changeme` | moved to `.env`, a generated value offered; a known placeholder is never kept |
| an ordinary literal, `BASE_URL: https://…` | kept as written; said, in case it should be the stack's own address |
| a default, `${APP_TAG:-latest}` | its default in `env.tsv` |
| `TZ`, `PUID`, `PGID`, `UMASK` | the stack's own values |
| an `env_file:`, the app's `.env.example` | its keys read the same way, asked once |

A variable the docs mention only in prose is added to `env.tsv` by hand
later; the guide shows how.

## 11. The label catalogue

One machine-readable list of every `mediastack.*` label (`lib/labels.tsv`):
its meaning, its allowed values, whether it is asked (and by which step),
whether it is an extra. Read by:

- `new-service` — the extras step offers from it;
- `doctor` — a service of yours is held to it: an unknown label is a typo
  (`mediastack.subdomian`), a renamed one names its replacement;
- check-registries — every label a shipped fragment uses is in it;
- the docs — the technical reference is generated from it, so it cannot
  drift from the code.

## 12. Kinds: who mounts which, and kinds of your own

- **Who mounts which kind moves to labels.** Today `lib/kinds.tsv` lists the
  apps that write or read each kind; a repo file a service of yours can never
  join. The table keeps what a kind *is* (its name, its folder setting, its
  download category, whether it is video); which app mounts it, where, and
  whether it writes moves to a label on each service
  (`mediastack.kinds: "comics:/comics:ro books:/books:ro"`; the arrs'
  `/data` writes from their existing root-folder labels). check-registries,
  the mounts of the extra folders, the 5-minute check and the docs read the
  labels. Shipped and yours alike.
- **Kinds of your own.** An optional `custom/kinds.tsv`, the stack's format,
  read with `lib/kinds.tsv`: yours add kinds, never change or remove the
  stack's (a clash is refused, named). Its folder setting is declared in your
  service's `env.tsv`. `provision` makes its folder, `libraries.ini` accepts
  it, the manifest and the deletion log cover it.
- **A new kind in the stack** (RomM's games, say) stays what it is today: a
  row, its setting, a migration filling in its default, the app's fragment
  naming its folder by the setting.

## 13. Afterwards

- **On its own:** its route, the gate, CrowdSec and the error pages; its
  portal card on its audience's shelf (the cards come from labels — checked:
  any gated app, or a household app with its own login); its config in
  backups; its ports in the audit; `doctor` on its labels, access, health,
  log levels and identity; `credentials <name>`.
- **`doctor`** fails a service of yours with an address but neither the
  gate nor a declared login of its own.
- **Changing it:** edit its files or `.env`, then `up`.
- **Removing it:** `disable <name>`, then delete its folder; its config
  folder and its settings in `.env` are named, never deleted unasked.

## 14. Docs

- **"Adding your own app"** — plain language, for someone who is not an IT
  professional: the preparation checklist; preparing folders and drives
  (`add-mount`, mounting at boot, permissions); the five examples below; a
  "which sign-in do I pick?" chooser written as questions about the app;
  ports and why one may not reach the internet; when it won't start.
- **The technical reference** — generated from the label catalogue.
- **The "Submit a service" issue template**
  (`.github/ISSUE_TEMPLATE/service.yml`), and a README line: services come
  as issues.

The five examples, used in the guide and as the translator's fixtures:
a comics reader with its own login (questions); Calibre-Web from its docs,
signed in by a header; an app with a database (two containers); a downloader
behind the VPN writing into the data root; a refused one (`network_mode:
host`).

## 15. Out of scope

- `docker run` commands as a source (compose only: nearly every app's docs
  give compose, and `docker run` flags are a long tail of edge cases).
- Code in a folder of yours (root runs it).
- `wire` setting up an app the stack doesn't know: its in-app settings are
  yours; the README says where.

## 16. Build order (one batch)

1. The label catalogue; who mounts which kind moved to labels;
   check-registries and the extra-folder mounts on the labels.
2. `custom/kinds.tsv`; folders under `custom/services/` (compose, `env.tsv`
   read into `.env`'s schema, README, icon); the UID allocator's host check.
3. Extra ports — proven live with Jellyfin's discovery and DLNA ports.
4. The four sign-in levels on the edge.
5. The question flow on the shared prompt helpers: access, VPN, ports,
   folders, identity, settings, extras; `--answers`.
6. `--from`, against the fixtures.
7. `doctor`'s checks on services of yours; the old `compose.d` file named.
8. Docs and the issue template.

## 17. To prove on the test box

- Each of the five examples installed, opened through the portal at its
  level, its card on the right shelf.
- The header level: the header from outside stripped (a request carrying a
  forged `Remote-User` straight to the app's port refused — it has none on
  the LAN — and through Traefik replaced by the portal's).
- Extra ports outside and behind the VPN; a UDP collision refused.
- A host folder on a drive or share of its own (the test box: a loop-mounted image): gone, the service stopped by the 5-minute check.
- A UID taken on the host skipped.
