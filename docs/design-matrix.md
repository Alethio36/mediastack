# Design: household chat on Matrix

*Status: decided (Nov 2026), after the MVP; nothing built. What the stack has
gained since, and what is still open, is compared in the roadmap ("Services
after the MVP — design notes"). Verify every version-sensitive claim below
at build time: Synapse, MAS and the clients move fast.*

A Matrix shard for a household or a small group moving off a hosted chat
service (Discord the usual one): text, voice and video calls, federation,
bots, history brought across. Generic defaults in the repo; everything
particular to one household lives in its `.env` and `custom/`.

## 1. Direction

- **A mediastack shard, not a separate project.** The same machine and the
  same machinery — Traefik, authentik, SMTP, Apprise, backups, doctor,
  per-service folders. A separate repo copying mediastack's patterns would be
  two copies of one framework drifting apart. Mediastack already spans more
  than media (authentik, Kavita, Audiobookshelf, live TV): "household
  services".
- **Getting traffic in from the internet is its own design** (section 9). The
  shard only states what it needs from an ingress.
- **Every permanent choice is gated at install** (section 2).

| Area | Decision |
|---|---|
| Homeserver | Synapse and PostgreSQL |
| Sign-in | MAS (Matrix Authentication Service) from day one; authentik as its optional upstream |
| Core | Traefik, PostgreSQL, Synapse, MAS, a static `.well-known` server |
| Web clients | Element Web, Cinny, FluffyChat web — each optional |
| Supported apps | Element X (phones), Element Desktop |
| Calls | One calls part (LiveKit and lk-jwt-service) serving every MatrixRTC client |
| Moderation | Draupnir; Meowlnir a later trial |
| Admin | Ketesa (formerly synapse-admin), LAN only; `synapse_auto_compressor` on a schedule |
| Bots | Maubot (a curated starter set, Giphy included), Hookshot, an LLM bot |
| Bridges | mautrix bridges (Telegram, Signal, WhatsApp…) opt-in; mautrix-discord dropped |
| Discord | Out Of Your Element (OOYE) as an optional bridge; the default is a hard cutover |
| Discord history | DiscordChatExporter → import-discord-to-matrix → the export kept as a cold archive |
| Emoji and stickers | MSC2545 image packs on the group's Space; GIFs through Maubot's Giphy plugin |
| Deferred | Postmoogle (email bridge), a sticker-picker widget |
| Backups | The stack's backup engine, reworked (roadmap, "Backups"); Matrix restores forward only |

## 2. The server

| Part | Role |
|---|---|
| **Synapse** | The homeserver: rooms, messages, the client API, federation, the media repository, appservices |
| **MAS** | Identity: sign-in, registration and invites, sessions, devices, account pages; issues the tokens |
| **PostgreSQL** | Two databases: Synapse's (rooms, events, devices, users' encrypted key backups) and MAS's (accounts, password hashes, sessions) |
| **Media store** | Uploaded files on disk; Synapse keeps only their metadata |
| **`.well-known`** | `matrix/client` (the homeserver's address, the call servers) and `matrix/server` (federation delegation) |
| **Calls** (optional) | LiveKit relays the media; lk-jwt-service authorises joining a call |
| **Push gateway** | Element's, external: wakes phones through Apple and Google; carries no message content |

**Flows.** A client reads `example.com/.well-known/matrix/client`, finds the
homeserver, asks it where sign-in lives (MAS). Sign-in is MAS's page in a
browser: Synapse never sees a password; MAS returns a short access token and
a refresh token, and Synapse checks each token with MAS (cached). In
encrypted rooms clients encrypt before sending; Synapse stores and forwards
ciphertext. Other servers read `example.com/.well-known/matrix/server` and
reach `matrix.example.com:443`; every federation request is signed with the
**signing key**. For a call, the client gets an OpenID token from Synapse,
lk-jwt checks it with Synapse and issues a LiveKit token, and the client
streams to LiveKit directly.

**Permanent — the installer enforces them:**
- `server_name` never changes after the first install (it is in every user
  ID): gated.
- The signing key is the server's identity in federation: a tier-1 backup
  item.
- A web client's hostname is permanent in practice (browser storage is per
  origin).
- Matrix user IDs are permanent: the username rules are settled before the
  first install (section 3).

**Hostnames** (defaults, configurable): the apex serves `.well-known` (and
whatever website is there); `matrix.` Synapse; `auth.` MAS; `chat.` Element
Web, `cinny.` Cinny, `fluffy.` FluffyChat; `rtc.` calls. One subdomain per
web client, never paths under one: a shared origin is shared storage, which
breaks sign-ins and keys.

**Synapse's configuration:**
- It reads a configuration directory, but a list-valued key is replaced, not
  merged: lists such as `app_service_config_files` are generated once, by
  `wire`, never contributed piecemeal by modules.
- MatrixRTC's requirements on from day one (harmless without calls):
  `msc3266_enabled`, `msc4222_enabled`, `max_event_delay_duration`, the
  delayed-event rate limits — checked against Element Call's self-hosting
  guide at build time.
- Registration closed; invites as MAS registration tokens.
- `encryption_enabled_by_default_for_room_type: all` (except rooms made
  unencrypted on purpose for an OOYE bridge, section 7).
- `/_synapse/admin` never on a public route; admin from the LAN only.
- Remote media cache purged after 30 days; URL previews off, or on with the
  default private-address blacklist (SSRF).

## 3. Identity: MAS and authentik

- **authentik cannot replace MAS.** Synapse's next-generation auth delegates
  to MAS specifically. Synapse's old built-in OIDC talks to authentik
  directly, but Element X does not support that flow.
- **The pattern:** authentik → MAS (an upstream OIDC provider) → Synapse.
  "Sign in with the portal", one account for media and chat.
- **By the stack's sign-in mode:** with the portal, authentik is MAS's
  upstream. With Wizarr or none, MAS keeps its own accounts and invite
  tokens; Wizarr cannot issue MAS invites, so media and chat are separate
  sign-ups. *Open:* accept that, or require the portal for Matrix.
- **Usernames:** the Matrix localpart is taken from the portal username at
  the first sign-in and never changes; a rename in the portal does not
  rename the Matrix ID.
- **Offboarding (unverified):** turning someone off in the portal stops new
  sign-ins; whether MAS ends their open sessions or deactivates the Matrix
  account is not confirmed. Assume a MAS-side step; `wire` and `doctor` can
  reconcile it.
- Synapse depends on MAS, and with the portal upstream, on authentik too —
  accepted, the stack's stance already (the directory down, nobody signs in).
- MAS's email (password reset, verification) uses the stack's SMTP settings.
  Many home connections block outbound port 25: a relay on 587 or 465.

## 4. Clients

- The server is the truth; clients are interchangeable views; one account
  signs in on many at once. Each sign-in is a separate encrypted device,
  verified or unlocked with the recovery key.
- **Installed apps** (Element X, Element Desktop, the FluffyChat app) come
  from their official sources; the stack hosts nothing for them beyond a
  correct `.well-known` and MAS.
- **Web clients** are static sites the stack hosts: the browser downloads
  the app, then talks to Synapse and MAS directly; the container sees no
  messages and holds no state. Why host them: the code that handles keys and
  passwords comes from the household's server; `config.json` sets the
  homeserver, hides sign-up and guest options, points calls at the
  household's LiveKit, turns off Element's integration manager and
  analytics; versions pinned against the server's; onboarding without an
  install ("go to chat.example.com"). Cost: one small static container per
  client, nothing to back up.

| Client | Platforms | MatrixRTC calls | Native MAS (OIDC) | Custom emoji and stickers | Discord-like |
|---|---|---|---|---|---|
| Element Web / Desktop | Web, desktop | ✅ reference | ✅ | ❌ | ❌ |
| Element X | Android, iOS | ✅ | ✅ | ❌ | ❌ |
| Cinny | Web, desktop | ✅ | ❌ (MAS compatibility sign-in) | ✅ | ✅ |
| FluffyChat | Phones, web, desktop | ✅ (beta, v2.10.0) | ✅ (v2.10.0) | ✅ | ❌ |
| Commet | Web, desktop, Android | ❓ | ❓ | ✅ | ✅ |

*(Researched Nov 2026.)* Cinny lacks native OIDC (it relies on MAS's
compatibility layer — kept on), device isolation, search in encrypted rooms,
and a phone app.

**Decided:** web clients Element Web, Cinny and FluffyChat web; the supported
set for docs and troubleshooting Element X and Element Desktop; Cinny and
FluffyChat documented as the way to custom emoji. Each client gets a
five-minute smoke test, results kept in a table in the docs: sign in through
MAS, out and in again; unlock history with the recovery key or verify, read
an old encrypted message; send and receive in an encrypted room with an
image; join a call started on another client (audio, video, screen share);
mixed clients — custom emoji, sticker, reply, thread, reaction.

**Wiring by role.** The core offers `homeserver` (base URL, server name),
`auth` (MAS's issuer), `rtc` (optional) and `brand`; each web client consumes
them, renders its `config.json` and declares its route; adding or removing
one changes nothing in the core. No MAS or Synapse wiring for them (Element
Web registers with MAS dynamically; Cinny uses the compatibility sign-in;
Synapse allows CORS). One template for every client: one subdomain;
`index.html` and `config.json` never cached, hashed assets cached long;
security headers (CSP, `frame-ancestors`, `Permissions-Policy` for camera
and microphone, Element Call's frame allowed and nothing more); doctor
checks `config.json` answers, its homeserver matches, its version matches
the pin.

## 5. Calls

- LiveKit is not part of Element: Element Call is the *UI* inside Element
  Web and Element X. LiveKit and lk-jwt-service are server-side and serve
  every MatrixRTC client, found through `.well-known/matrix/client`:
  ```json
  "org.matrix.msc4143.rtc_foci": [{"type": "livekit", "livekit_service_url": "https://rtc.example.com"}]
  ```
  FluffyChat uses Flutter's LiveKit SDK directly, not Element Call, and is
  still compatible — one calls part serves all clients.
- A compose project of its own: it runs on the home box or on a public host,
  with no change to the core but `.well-known`.
- `rtc.` is DNS-only (UDP cannot go through a CDN's proxy).
- `LIVEKIT_FULL_ACCESS_HOMESERVERS` set to the server name.
- *Before calls go live:* check whether clients fall back to an
  Element-hosted SFU when no `rtc_foci` is advertised; if they do, calls are
  turned off in Element Web's config until the household's own are up.

**Bandwidth.** The SFU's upload ≈ viewers × streams each receives; simulcast
and adaptive streams keep it down. Roughly, for ten people: voice only under
3 Mbps; three cameras in a grid 10–12; all ten cameras 18–20; one 1080p
screen share to nine 20–30; everyone on high layers (rare) about 60. Voice
through a home connection is fine; camera-heavy calls at peak can saturate a
modest upload. Plan: LiveKit at home first, a peak-hour test call (cameras
and a screen share), moved to a public host only if it struggles.

## 6. Extras

| Kind | How it attaches | Wiring | Examples |
|---|---|---|---|
| Appservice | Registered with Synapse, events pushed, a reserved namespace | A registration file `wire` assembles, a token pair | Bridges, Hookshot, OOYE |
| Bot account | An ordinary user signing in like a client; its own encryption | An account through MAS and a compatibility token | Maubot, Draupnir, an LLM bot |
| Synapse module | Python inside Synapse | A configuration snippet, the module in the image | synapse-http-antispam |
| Widget | A web page inside a client or room | Static hosting and client config | Sticker picker, Element Call |

**Moderation.** Draupnir: mature, the largest community and docs, anyone in
its management room commands it (suits a small team), public APIs only;
needs a Synapse rate-limit override for its account (the installer's).
Meowlnir later: faster, overrides single policies from lists one does not
control, stricter command auth — but it reads Synapse's database directly
(tied to an internal schema, needs database credentials). Only one hooks
synapse-http-antispam at a time. Mjolnir is superseded.

**Admin.** Ketesa: users, sessions (compatibility ones included), upstream
links, creating users through MAS; LAN only. `synapse_auto_compressor` on a
schedule, before backups.

**Bots.**
- **Maubot** hosts many Python plugins under bot accounts; its management
  API lets `wire` provision it declaratively. Its built-in account
  registration uses Synapse's shared secret, which does not work with MAS:
  accounts are made through MAS with compatibility tokens. Plugins run
  arbitrary Python with a bot's token: a curated list pinned by version and
  checksum; the household's own additions in `custom/`, flagged unvetted by
  doctor; `exec` and `manhole` (code execution) refused. Some plugins block
  the whole process on synchronous calls: doctor checks it answers;
  important plugins on accounts of their own. Starter set: reminder, dice,
  reactbot, welcome, giphy (a free Giphy key; the bot fetches, users never
  contact Giphy). Custom plugins when asked, nothing speculative.
- **Hookshot:** webhooks, RSS, GitHub and GitLab into rooms — replaces
  Discord webhooks; a target for the stack's Apprise. Preferred over
  Maubot's equivalents.
- **An LLM bot** (baibot, say) pointed at any OpenAI-compatible endpoint.

**Bridges.** mautrix bridges as opt-in parts, each with its registration;
they connect a person's own accounts elsewhere. Their docs say: a bridged
room is only as private as the bridge's host; some log in as the person's
real account on the other service (its terms may forbid it).
**mautrix-discord is dropped:** a legacy codebase (its rewrite unreleased);
backfill hits rate limits and reports success anyway (upstream issue #157 —
silent data loss); voice-channel rooms created despite restricted bridging
(v0.7.6); tokens stored in plain text.

**Emoji, stickers, GIFs.** Every client mostly *shows* custom emoji and
stickers; the gap is choosing and sending them. MSC2545 image packs, kept in
room state and attached to the group's Space so every room has them; made
and sent from Cinny or FluffyChat (and Nheko); Element sees them, cannot
send. GIFs through Maubot's Giphy plugin (any client, encrypted rooms too).
A sticker picker (maunium's widget, a sticker button in Element) is
deferred; if it comes, its pack files are *generated* from the Space's image
packs by a `wire` step (same `mxc://` addresses, no second upload) — never
two sets kept by hand. Its blockers: per-user widget setup (account data, no
clean admin push), who owns the converter, Element X untested. The docs say:
"custom emoji and stickers: Cinny on a desktop, FluffyChat on a phone;
everyone else still sees them".

**Differences from Discord** (a docs page): no mature music bots in voice;
roles become power levels (coarser); scheduled events only in Commet's
calendar rooms; sending custom emoji only from some clients.

**Deferred or skipped:** Postmoogle (email ↔ Matrix, one room one mailbox)
deferred — public 25/587, MX/SPF/DMARC/DKIM, an outbound relay, plain-text
mail; ntfy / UnifiedPush on request; Dimension (abandoned),
matrix-content-scanner (complex, needs client support), matrix-media-repo
(built for large scale) and a self-hosted Sygnal (needs custom app builds)
skipped.

## 7. Leaving Discord

**The default — export, import, hard cutover:**
1. **Export** with DiscordChatExporter and a bot token: JSON for the import,
   attachments downloaded (Discord's attachment links expire, since late
   2023 — media is fetched at export time).
2. **Kept as a cold archive**, read-only, in the backups: the import is lossy
   (embeds, pins, roles, some message types), it is the only way to redo an
   import (Matrix restores forward only), and once Discord is gone it is the
   only copy. HTML can be made from it later; not hosted.
3. **Import** with import-discord-to-matrix (the appservice API; original
   timestamps; Discord names mapped to Matrix accounts, the rest as ghost
   users; encrypted by default; resumable). A young project: vetted, and a
   test import into a scratch room first.
4. **Proven loudly:** message and attachment counts per channel compared
   between export and room; any difference is a failure.
5. **Cutover:** a date announced, an overlap week, Discord read-only, done.
   No bridge, no unencrypted rooms, nothing to remove.

Needs someone with admin on the Discord server (a bot created and added).

**Optional — the OOYE bridge:** a bot-based bridge for a community's own
server (replies, threads, stickers, edits, Spaces; v3.0 can link an existing
Space). Not for puppeting, no DMs, **no encrypted rooms**, and it needs a
publicly reachable web server on port 6693 — so it waits for the ingress
(section 9). Discord users appear as ghost users; Matrix users appear on
Discord through webhooks. With an import: Space and rooms made
*unencrypted* (encryption can be turned on later, never off); history
imported with `--no-encryption`; OOYE linked to the Space; an overlap; at
cutover unbridged, encryption on in every room, the export archived — what
came before cutover sits unencrypted on the server (it all passed through
Discord in plain text anyway; the household is told). Its SQLite database
(the message mapping) is backed up; disabling it unbridges and wipes the bot
token, the rooms stay. *To verify:* what its web server serves; whether v3.0
maps channels onto chosen rooms; whether it backfills by itself (off, or it
duplicates the import); whether an official image exists (else built and
pinned in CI).

## 8. What the stack needs first

| Earlier objection | Answer |
|---|---|
| A rollback corrupts Synapse | A `forward-only` restore policy (section 10) |
| A VPN failure stops the whole stack | The leak gate stops only the VPN group, never chat |
| Internet-facing beside unsegmented services | The shard's own internal network; only Traefik joins it |
| Unpinned images | Pinned from day one (one-way database migrations) |
| Mediastack is LAN-first | A public edge mode (PROXY protocol, trusted addresses) |
| Scope creep | Mediastack is household services already |

**Prerequisites, in the core:** the backup engine's rework (the largest;
helps the whole stack); per-service declarations (data paths and whether each
is backed up — whichever root it sits in — excludes, restore policy); the
leak gate scoped to the VPN group; the shard's own network; pinning; the
`server_name` gate; a public edge mode in Traefik; a Matrix-aware update guard
(section 10); a "call in progress" check for interruptions (an active
LiveKit room).

**Size:** like authentik's shard — several phases, not one container: many
interdependent containers, generate-once secrets (the signing key, MAS's
keys, each bridge's tokens), wiring inside the shard (MAS ↔ Synapse, the
appservice list), new doctor checks (federation, `.well-known`), onboarding
docs for encryption.

| Phase | Contents | Needs the ingress? |
|---|---|---|
| A | Synapse, MAS, PostgreSQL, `.well-known`, Element Web; LAN only, staging certificates, federation off; the prerequisites | No |
| B | The portal upstream of MAS, Apprise → Matrix (Hookshot or Apprise's matrix target), Ketesa | No |
| C | The public edge mode, federation on, calls, Draupnir | Yes |
| D | Cinny, FluffyChat web, Hookshot, Maubot, the LLM bot, other bridges, OOYE | OOYE yes; the rest no |

A and B can be built and soaked on a test box with no ingress at all.

## 9. Ingress — its own design

**What the shard asks of any ingress:** its Traefik listens on a
configurable port and terminates TLS itself (DNS-01 certificates); trusts
the PROXY protocol only from a configured address range; serves every public
hostname in `.env`; a LAN-only mode (staging certificates, federation off)
for development.

**Options weighed (Nov 2026):**

| Option | Verdict |
|---|---|
| Cloudflare Tunnel | Rejected — Cloudflare terminates TLS (sees credentials, tokens, unencrypted rooms); a 100 MB upload cap; no UDP for calls |
| Cloudflare's proxy | Rejected — the same TLS termination |
| NetBird's reverse proxy (TLS passthrough) | Viable — no plain text exposed, PROXY v2 for TCP; but beta, regions undocumented, the apex cannot be a service, it can issue certificates for the domain unless CAA forbids it |
| Tailscale Funnel | Rejected — no custom domains |
| A relay at another household | Viable with a public IPv4 and upload there; puts the risk on that household |
| **A small VPS as a layer-4 relay** | The lean |

**The relay's shape** — it keeps no data and no certificates:
- The home box dials out to it over WireGuard (keepalive 25 s), which gets
  through CGNAT.
- Its Traefik routes TCP by SNI, passed through, with PROXY protocol v2, to
  the home box over WireGuard — per hostname to per-stack home ports.
- LiveKit's ports (7881/tcp, 7882/udp) DNAT and masquerade on the relay
  (LiveKit sees the tunnel's address; harmless).
- Replies return through the tunnel; the household's own traffic and
  Synapse's outbound federation leave by the home connection.
- SSH only on the WireGuard interface; the provider's console as break-glass.
- Rejected: a bare nftables forwarder (connmark and policy routing tangled
  with Docker on the home box); asymmetric return (impossible through CGNAT).
- DNS: every record DNS-only, to the relay. A CAA lock: the apex to Let's
  Encrypt, the home box's ACME account, DNS-01 only; the DNS API token only on
  the home box.
- Pick the region nearest most users (check with `mtr` to the provider's
  looking glass); size it for calls if LiveKit may move there (2 GB); only
  outbound transfer usually counts — check the provider's quota and what
  happens past it.
- A DDoS null-routes the relay's address: a runbook — a new address or a
  rebuild from git, DNS updated (low TTL), the home box's WireGuard endpoint
  updated.
- An uptime check home → relay with alerts: the relay is a single point of
  failure for everything routed through it.
- *Open:* Matrix alone through the relay, or every public service (moving
  Jellyfin off a CDN removes that CDN's terms-of-service risk for video).

## 10. Backups

Matrix needs the backup engine reworked — designed here, built for the
whole stack (roadmap, "Backups"). Why the current engine does not fit: a
rollback restores an older Synapse database; a full nightly tar of the media
times retention is hundreds of GB; excludes are hard-coded; nothing is
encrypted or off-site.

**Capture — copy, then stop briefly** (any filesystem): each service's
folder rsynced into a local staging mirror while it runs (incremental after
the first); then per service or shard: stop, a final rsync (seconds), start —
shards and the VPN group stop together as today; the whole stack is never
down at once. restic then backs up the mirror while everything runs. The
mirror sits beside `CONFIG_ROOT` on the local disk, root-only, never under
`BACKUP_ROOT` (on a NAS, plain-text secrets and databases there would undo
the encryption). One capture path replaces the current one.

**Storage — restic** (AES-256 and Poly1305, a password-derived key,
deduplicated): restore points tagged by kind, with `meta` and `images.lock`
inside; `restic snapshots` and `restore`; the GFS retention knobs mapped to
`restic forget`; `restic check` alongside the checksums; off-site as an
optional second repository and `restic copy`.

**Keys:** the repository password in `local/` (0600) so timers run alone; a
recovery kit shown once at setup (the password and where backups live),
confirmed stored offline before the first backup; doctor warns while
unconfirmed. Losing the password loses every backup; encryption protects
against a stolen disk or a leaked off-site copy, not a compromised host.

**Matrix's media** lives under `DATA_ROOT` (`DATA_ROOT/matrix/media`), not
in restore points: uploads never change once made, so they are backed up
hot and incrementally under a tag and retention of their own (the current
state, deleted files kept N days — 30 suggested), right after each restore
point so the media always covers the database. That needs inclusion decided
by per-service declarations, not by which root a path is in (the stack
backs up no `DATA_ROOT` today: media there is re-downloadable, uploads are
not). Not backed up: remote media cache, URL-preview cache, images,
generated configuration, web clients.

**Restore policy `forward-only`:** `rollback` refuses Matrix's services with
a clear message; a full rollback leaves them out and says so; `restore
--disaster` is the only way, confirmed, its consequences printed first —
rooms with remote members catch up by federation; rooms with only local
members lose everything since the backup; devices whose keys changed since
may show "unable to decrypt" until signed out and in, or verified again.
Users' encrypted key backups are useless without each user's recovery key:
onboarding makes saving it mandatory.

**The update guard** (the only automatic restore anywhere): before an update
changes Synapse's or MAS's image, a database dump (tagged `update`; counts
as that day's backup), kept unencrypted, root-only, local, and deleted once
verified (the same data as the live database beside it — auto-restore must
not depend on decryption). After the restart, if the migration failed *and*
Synapse never served (its latest event position unchanged), the dump is
restored automatically; otherwise it stops loudly with the evidence.

**Proof:** doctor checks the last backup's age, the last off-site copy's,
that the signing key and secrets are in the latest snapshot, and growth. A
monthly automated restore test (the database into a throwaway PostgreSQL,
sanity queries, `restic check`) joins the stack's disaster-recovery drill.
Existing tar.gz points are imported into restic once, or the old reader kept
until they age out.

*Rejected:* filesystem snapshots (ZFS, Btrfs, LVM-thin — not on every host:
Debian's default ext4 cannot); app-native hot backups (`pg_dump`, SQLite's
online backup, the arrs' and Jellyfin's APIs — one capture method per app to
build and keep); a hot `pg_dump` for Matrix (superseded by copy-then-stop).

## 11. Operations

- **doctor:** `.well-known` answers and is right; a federation test;
  certificate expiry; database and media growth; the compressor's last run;
  the remote-media purge; backups (above); appservice registrations match
  what `wire` generated; web clients (config, homeserver, version); Maubot
  answers, unvetted plugins flagged, `exec` and `manhole` refused; a
  reminder while a bridge or other time-limited part is on.
- **Alerts:** ops alerts into a Matrix room (Hookshot or Apprise) *and* an
  out-of-band channel (email) — a dead homeserver cannot report its own
  death.
- **Updates:** Synapse releases about fortnightly (security fixes): pinned,
  a planned cadence; web clients bumped on the same schedule (encryption runs
  in the client). A PostgreSQL major upgrade is a deliberate verb of its own.
- **Onboarding docs:** the supported apps, the recovery key (mandatory),
  device verification; "differences from Discord"; custom emoji through Cinny
  and FluffyChat; the clients' smoke-test table.

## 12. Open

**To decide before building:** the order of the prerequisites; requiring
the portal for Matrix, or separate sign-ups in Wizarr or none mode; the
username rules (Matrix IDs are permanent); backup frequency defaults and the
installer's questions; the deleted-media retention default (30 days
suggested).

**To verify (believe, but validate):**
- Element clients with no `rtc_foci` advertised — a fallback to an
  Element-hosted SFU?
- MAS when its upstream (the portal) turns someone off.
- Element X with sticker widgets; UnifiedPush.
- How image-pack emoji and stickers render in Element Web and X.
- Commet's MatrixRTC interop.
- import-discord-to-matrix: a test import and the count check.
- OOYE: its web server, channel → existing-room mapping, backfill, an image.
- Element Call's current self-hosting requirements (Synapse's flags).
- The Giphy plugin: maintained, non-blocking.
