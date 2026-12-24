# slskd and Tubifarry — more places for Lidarr to find music — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 24 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`c53cff1`; slskd `0.25.1`; Lidarr pinned at 3.1.6.5079 (the first stable
release with plugins); Tubifarry from its own repository, version to pin
when it ships. **Images are tags, not digests**:
`scripts/check-registries.sh` pins them when it ships.

The owner's call (Dec 2026): music done arr-style. Requests go to Lidarr
(Aurral is the request app: drafts/aurral/); Lidarr searches, in order,
**torrents** (Prowlarr's indexers, as today), then **Soulseek** (slskd),
then **YouTube** as the last resort, and upgrades a release when a better one
turns up. Tubifarry is the Lidarr plugin that adds the last two.

## How the pieces fit

```
Aurral (requests) ─► Lidarr ─► Prowlarr's indexers ─► qBittorrent   ┐
                        │                                           ├─► torrent/… ─► music/
                        ├─► Tubifarry: Soulseek ─► slskd            ┘   (Lidarr imports, hardlinks)
                        └─► Tubifarry: YouTube (yt-dlp, in Lidarr)
```

- **slskd** is a service: a Soulseek client with a web UI and an API,
  behind the VPN by default (peers see the address).
- **Tubifarry** is not a service: a Lidarr plugin, installed in Lidarr. It
  gives Lidarr a Soulseek indexer and download client (talking to slskd's
  API) and a YouTube download client.
- **The plugin rule** (the owner's, Dec 2026): be picky about plugins, and
  take one when a design depends on it. This design depends on Tubifarry.

## Decisions

- **Quality tiers, the household's choice** (configure asks): *lossless*
  (FLAC only), *high* (FLAC, else 320 kbps), *any* (whatever is found).
  They become Lidarr's quality profile; Tubifarry's YouTube source is
  allowed only on *any*, or as a last resort Lidarr upgrades from later.
- **YouTube is lossy, and said so:** a YouTube-sourced album is marked as
  such (its tags, and Lidarr's quality), so an upgrade from torrents or
  Soulseek replaces it when one appears.
- **Sharing back.** Soulseek is a community: peers often ignore or ban an
  account that shares nothing. slskd shares the music library, read-only,
  with an upload cap (a few slots, about 1 MB/s). A household that won't
  share says so in configure; the cost (slower or no downloads from some
  peers) is said there.
- **Its listening port** works only with a forwarded port from the VPN
  provider. Without one, slskd still downloads (passive), reaching fewer
  peers: doctor says which.

## Tubifarry — what `wire` will do in Lidarr

1. Install the plugin from its repository address (Lidarr → System →
   Plugins), pinned to a version, as the stack's Jellyfin plugins are.
2. Add **Slskd** as an indexer and a download client: slskd's address and
   API key, the download folder `/data/torrent/soulseek`.
3. Add **YouTube** as a download client, lowest priority, allowed by the
   quality profile only as described above.
4. Leave Tubifarry's other features off (its own discovery and playlist
   imports: Aurral and Explo are the plan for those).

## Done

- `compose.yml` — slskd behind the VPN toggle, its config in
  `CONFIG_ROOT/slskd`, `DATA_ROOT` whole at `/data` (its downloads in
  `torrent/soulseek/`, so Lidarr's import is a hardlink), the music library
  shared read-only, behind the gate.
- `env.tsv` — the household's Soulseek account (asked), slskd's web login
  and its API key (generated).

## Not done

- **wire's half**, Lidarr's side (above), and slskd's `slskd.yml` written
  before first start: the API key (its environment name is to verify; the
  file is the sure way), upload limits, the share.
- **The quality profiles** for the three tiers, and how Tubifarry's YouTube
  source is limited to the last resort.
- **Health path and error labels,** checked against the image.
- **Tubifarry's pin and its Lidarr version:** plugins need a Lidarr that
  supports them (3.1.6 does); Tubifarry's release must match it.

## Shipping it — what changes outside this folder

- `lib/kinds.tsv` — nothing: music's category stays; slskd's downloads have a
  folder of their own (`torrent/soulseek`), added to the data tree's
  reserved download folders
- `lib/env.schema.tsv`, `.env.example` — `SLSKD_UID`, `SLSKD_UPDATE`,
  `SLSKD_VPN`, and the rows above; a schema bump and its migration
- `services/lidarr` — the Tubifarry plugin step, the tiers' profiles
- `services/recyclarr` — the music profiles, if TRaSH's music guides cover
  them, else the stack's own
- `docker-compose.yml`, an icon with its licence entry, a matrix fixture
