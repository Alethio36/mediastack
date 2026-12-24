# Aurral — music requests, through Lidarr — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 24 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`c53cff1`; Aurral from `ghcr.io/lklynet/aurral` (published as `:latest`
while drafting: a release tag to find and pin). **Images are tags, not
digests**: `scripts/check-registries.sh` pins them when it ships.

Aurral is a music request app built for Lidarr: people search artists and
albums and ask for them; Lidarr finds and files them. The owner's call
(Dec 2026): Aurral now, SeerrNG later if it matures (the watchlist), so one
app could then take films, series, music and comics.

## Why Aurral

- **It signs in through the portal** (native OIDC): one login, the portal's
  rules, nothing to make by hand.
- **It never writes the music folder.** Every request goes through Lidarr,
  so Lidarr's quality tiers, sources and upgrades (drafts/slskd/) apply to
  everything, and Aurral mounts no media.
- **Per-person permissions** of its own, on top of the portal's tiers.
- **Playlist imports** (Spotify, YouTube Music, Last.fm, ListenBrainz) turn a
  playlist into requests. Spotify is only ever a source of track lists here:
  its audio is DRM-protected, and DRM is never stripped.

## Decisions

- **A household app,** frontend tier, `music-requests.<domain>`, outside
  the VPN (metadata and Lidarr only).
- **Its discovery features off for now:** its Weekly Flow downloads
  recommended tracks itself (through slskd or yt-dlp) into a folder of its
  own. Discovery is a later piece (Explo and ListenBrainz: the roadmap), kept
  temporary until a find earns a Lidarr request. So no downloads folder.
- **Last.fm's API key** is the household's own (free), asked by configure:
  Aurral's search and suggestions lean on it.

## Done

- `compose.yml` — port 3001, its data in `CONFIG_ROOT/aurral`, no media,
  outside the VPN, its own sign-in by OIDC.
- `wire.tsv` — wants the media manager (Lidarr), notifications, the portal's
  sign-in.
- `wire/sign-in.authentik.yaml` — the portal's side, as Kavita's.
- `env.tsv` — its OIDC client secret (generated), the Last.fm key (asked).

## Not done

- **Its OIDC settings' names** and callback path, from its docs; set in its
  environment, never in its UI.
- **wire's half** (`aurral.sh`): Lidarr's address and API key, its quality
  profile (the household's tier) and root folder; per-person permissions
  matched to the portal's tiers; Weekly Flow off.
- **A release tag** to pin (it publishes `:latest`).
- **Health path and error labels,** checked against the image.

## Shipping it — what changes outside this folder

- `lib/env.schema.tsv`, `.env.example` — `AURRAL_UID`, `AURRAL_UPDATE`, and
  the rows above; a schema bump and its migration
- `docker-compose.yml`, an icon with its licence entry
- the portal's card and guide line (from its labels)
- a matrix fixture with Lidarr and Aurral
