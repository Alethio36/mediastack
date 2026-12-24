# TubeSync — YouTube kept for Jellyfin — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 24 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`c53cff1`; TubeSync `v0.19.0` (Nov 2026; it releases about monthly, each
with a newer yt-dlp). **Images are tags, not digests**:
`scripts/check-registries.sh` pins them when it ships. Layout:
[docs/library-layouts.md](../../docs/library-layouts.md) "YouTube".

TubeSync is "Sonarr for YouTube" with its own downloader (yt-dlp, with a
proof-of-origin token helper built in): it follows channels and playlists,
downloads what is new, writes an NFO file beside each video, and asks the
media server to rescan. The owner's call (Dec 2026): TubeSync, in Jellyfin,
one pane; Pinchflat went stale. A Jellyfin plugin for one-off videos was
dropped: the shared "To keep" playlist covers it (below).

## Decisions

- **A new kind, `youtube`,** its folder `media/youtube/`, shown as a Jellyfin
  **Shows** library: each source a show, each video an episode, ordered by
  the season and episode numbers TubeSync writes in each NFO.
- **Outside the VPN by default; a household may put it behind it**
  (`TUBESYNC_VPN=yes`, or `./mediastack.sh vpn`): YouTube walls off many
  VPN exits, so through a tunnel it meets the bot check more often.
- **An admin tool,** behind the portal, admins only. No login of its own
  behind the gate (one sign-in, not two).
- **It updates faster than the rest:** YouTube changes often and yt-dlp
  follows within days, so TubeSync gets a shorter update interval than the
  stack's other images, written as a per-service update policy (step 14's
  rings: a fast lane, said in the open).

## Using it (the admin's guide — the README it ships with)

### Add a channel or a playlist

1. Open TubeSync (`tubesync.<your domain>`, admins only) → **Sources** →
   **Add a YouTube channel** (or playlist).
2. Paste the channel's or playlist's address.
3. Set, on every source:
   - **Write NFO files: on.** Jellyfin orders the videos by the season and
     episode numbers in them; without them, a channel is a heap.
   - **Copy thumbnails: on.** Jellyfin uses them as the episode pictures.
   - **Directory:** the channel's name. It becomes the show's name in
     Jellyfin.
   - **Index schedule:** how often it looks for new videos. Every 6 hours is
     plenty for most channels.
   - **Download cap / delete old media:** how far back to keep. "Keep the
     last 60 days" suits a news channel; "keep everything" a documentary
     channel.
   - **Quality** (below).
4. Save. TubeSync indexes the source, then downloads in the background; the
   first index of a big channel takes a while.

If a source was added with NFO files off, turn them on and recreate the
missing ones from TubeSync's own command (it creates missing NFO files and
thumbnails for media already downloaded):

```
docker exec -ti mediastack-tubesync python3 /app/manage.py sync-missing-metadata
```

### The household's "To keep" playlist: one-off videos

For a single video someone wants kept, not a whole channel:

1. On YouTube, with an account the household shares, make a playlist called
   **To keep**, visibility **Unlisted** (anyone with the link can see it; it
   isn't listed anywhere).
2. Share the playlist with the household so anyone can add to it.
3. Add the playlist to TubeSync as a source, as above (NFO on). Each video
   added to the playlist is downloaded on the next index.

**Removing a video from the playlist doesn't delete the download.** Delete it
in TubeSync if it should go.

### Quality

| Choice | When |
|---|---|
| 1080p, the best audio | the default: good on a TV, about 1 to 3 GB an hour |
| 720p | a phone or tablet household, or limited disk |
| 2160p (4K) | where the channel has it and the disk can take 10 GB or more an hour |
| audio only | lectures, podcasts on YouTube |

Prefer the codecs every device plays (H.264 and AAC) unless the household's
devices are known to direct-play VP9 or AV1: what doesn't play directly is
transcoded by Jellyfin at every view.

### Age-restricted and members-only videos: a cookies file

YouTube shows those only to a signed-in account. TubeSync can use that
account's cookies:

1. In a browser signed in to a **throwaway** YouTube account (never your
   own: TubeSync's traffic can get an account flagged), export the cookies
   for youtube.com in Netscape format with a cookies-export browser extension.
2. Save the file as `cookies.txt` in TubeSync's config folder
   (`CONFIG_ROOT/tubesync/`), readable by the media group.
3. Restart TubeSync: `./mediastack.sh up`.

Cookies expire; when age-restricted downloads start failing again, export
them again.

### The bot wall

YouTube sometimes answers "Sign in to confirm you're not a bot" instead of a
video. What it looks like: downloads fail in TubeSync's task list with that
message, many in a row. What to do, in order:

1. **Wait.** TubeSync retries failed downloads on its own, backing off;
   most walls lift within hours.
2. **Check the VPN.** Behind the VPN (`TUBESYNC_VPN=yes`), the exit address
   is often the cause: try it outside (`./mediastack.sh vpn`).
3. **Update.** A new TubeSync release usually brings the yt-dlp that gets
   past the newest change.
4. **Add a cookies file** (above), from a throwaway account.
5. **Slow down:** fewer workers, a longer index schedule.

## Done

- `compose.yml` — port 4848, its config in `CONFIG_ROOT/tubesync`, the
  youtube kind's folder as `/downloads`, outside the VPN by default with the
  toggle, behind the gate, its 30-minute stop grace (upstream's advice).
- `wire.tsv` — wants the media server (the rescan) and notifications.
- `env.tsv` — `MEDIA_DIR_YOUTUBE`.

## Not done

- **wire's half** (`tubesync.sh`): Jellyfin as its media server (address and
  API key), so it asks for a rescan after each download; NFO files and
  thumbnails on by default. If neither can be set by API or settings, they
  become README steps and doctor checks them were done (its source list
  read for NFO off).
- **doctor:** it answers; how old its last successful download is; how many
  failed recently (the bot wall shows as many failures at once).
- **Its health path and error labels,** checked against the running image.
- **Its database:** SQLite by default; fine at household scale. Its own
  PostgreSQL only if a big library proves slow.
- **The Jellyfin library:** made from `[kind:youtube]` once the library
  access design's "a kind's library" lands; until then, by hand.

## Shipping it — what changes outside this folder

- `lib/kinds.tsv` — `youtube	MEDIA_DIR_YOUTUBE	-	yes	everyone`
- `lib/env.schema.tsv`, `.env.example` — `MEDIA_DIR_YOUTUBE`, `TUBESYNC_UID`,
  `TUBESYNC_UPDATE`, `TUBESYNC_VPN`; a schema bump and its migration
- the update policy per service (step 14's rings): TubeSync's shorter
  interval
- `docker-compose.yml` — its `compose.yml` in the include list
- an icon with its licence entry
- the matrix: a fixture that runs it, behind the VPN and not; snapshots
  regenerated
