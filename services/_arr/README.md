# The arrs — Sonarr, Radarr, Lidarr

The arrs keep the library: you tell one what to follow — a show, a film, an
artist — and it searches the indexers Prowlarr gives it, sends what it picks
to the download client, and files the finished download into the media
library, named and sorted, where Jellyfin and Navidrome find it.

This page is what all of them share; each instance's own page says what is
its own: [Radarr](../radarr/README.md), [Radarr (4K)](../radarr-4k/README.md),
[Sonarr](../sonarr/README.md), [Sonarr (Anime)](../sonarr-anime/README.md),
[Lidarr](../lidarr/README.md).

## Turning it on

Sonarr and Radarr are in the **standard** pick; the others:

```
./mediastack.sh enable lidarr
```

| Instance | For | Port | Media folder | Download category | Jellyfin library |
|---|---|---|---|---|---|
| radarr | films | 7878 | `data/media/movies` | `movies` | Movies |
| radarr-4k | films in 4K, kept apart | 7879 | `data/media/movies-4k` | `movies-4k` | Movies (4K) |
| sonarr | shows | 8989 | `data/media/tv` | `tv` | TV Shows |
| sonarr-anime | anime, kept apart | 8990 | `data/media/tv-anime` | `tv-anime` | Anime |
| lidarr | music | 8686 | `data/media/music` | `music` | Music (and Navidrome) |

Each instance stands on its own: `radarr-4k` needs no `radarr`. Their
addresses are `https://<instance>.<your domain>` with Traefik, and
`http://<host>:<port>` on the LAN — this host only while the portal guards
them. They run behind the VPN by default.

They see the whole data tree (`data/`) as one filesystem, so an import is a
hardlink: instant, no second copy, the torrent seeding on (the README, "The
rules the tooling enforces").

## Signing in

**Without the portal**, every arr — and Prowlarr and Bazarr — asks for one
shared login: `ARR_USER`, its password in `credentials`;
`set-credentials arr` changes it everywhere it is used.

**With the portal (authentik)**, the arrs are admin tools behind its gate:
the `admin` group gets in, and anyone given one (`access grant <user>
<instance>`). Past the gate the arrs ask nothing more — they trust the portal,
and their ports answer this host only. Their API still takes only its key.
Turning the portal off gives every arr its own login back, checked, before
their ports reopen.

**Phone apps** (nzb360 and the like) need each arr's address and API key
(`credentials`); with the portal, also a device password sent as a header —
the README, "A phone app for the arrs".

## Commands

The ones that touch the arrs; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status radarr                 # a deep view: state, health, version, address
./mediastack.sh logs sonarr                   # its log, live (--no-follow: what is there now)
./mediastack.sh wire arr                      # every arr: login, root folder, download client, recycle bin
./mediastack.sh wire --verify                 # what drifted anywhere, changing nothing
./mediastack.sh trash-sync --dry-run          # the TRaSH quality profiles: what would change
./mediastack.sh trash-sync                    # ...and apply them (Sonarr and Radarr)
./mediastack.sh credentials radarr            # its login, API key and what each is for
./mediastack.sh set-credentials arr           # a new shared login, for every arr at once
./mediastack.sh rotate-secrets                # new API keys — every app that holds one follows
./mediastack.sh enable radarr-4k              # a separate 4K instance
./mediastack.sh vpn lidarr off                # outside the VPN (on: back inside)
./mediastack.sh update sonarr                 # its newest image, after a restore point
./mediastack.sh rollback sonarr               # an update broke it: the image and config it had before
./mediastack.sh disable sonarr-anime          # off; what other apps hold for it saved
```

With the portal:

```
./mediastack.sh access grant sam radarr       # one person may open Radarr
```

## What mediastack sets up

`wire arr` (part of every `wire`), for each instance:

- **Its login**: the shared one, or trusting the portal (above).
- **Its name**: `Radarr (4K)`, `Sonarr (Anime)`… so notifications say which
  one; a name you gave it stays.
- **The recycle bin**: what it deletes or replaces is moved to
  `data/recycle/<instance>` and kept `RECYCLE_DAYS` (7) — the README, "Arr
  recycle bin".
- **Its root folder** (the table above). Lidarr's carries its library defaults
  too: the Standard profiles, every album monitored.
- **The download client** — the one `DOWNLOAD_CLIENT` names, else the first
  enabled — with its own category (the table above). Other clients' entries
  mediastack made are switched off, never deleted.
- **How it names files** (`NAMING`, asked by `configure`; `trash` by default):
  TRaSH's naming scheme, set once while the arr still names files as it ships.
  - Films: `Title (Year)/Title (Year) - {Edition} [Custom Formats][Quality]…-Group`.
    An Extended Edition or Director's Cut is named as such, and two editions
    in one folder show in Jellyfin as one film with a version picker.
  - Series: `Title (Year) [tvdbid-…]/Season 01/Title (Year) - S01E01 - Episode [Quality]…`,
    so Jellyfin matches each show by its ID; anime adds the absolute number.
  - Lidarr: TRaSH has no scheme for music, so it keeps its own formats with
    renaming on.

  Files already in the library keep their names (renaming them is the arr's
  Organize, by hand: Jellyfin tracks watch history by path). Once set, or
  once you change it, the naming is yours: `wire` never touches it again.
  `NAMING=keep` leaves the arrs as they ship (Radarr and Sonarr then keep a
  download's own name).

And around them:

- **Prowlarr** registers each one (Full Sync): the indexers you add there
  reach every arr ([services/prowlarr/README.md](../prowlarr/README.md)).
- **trash-sync** gives Sonarr and Radarr the TRaSH Guides quality profile
  `configure` chose for each (Radarr (4K) and Sonarr (Anime) carry theirs) ([docs/trash-sync.md](../../docs/trash-sync.md)).
  Its profiles are marked `[synced]`: hand edits to them are undone nightly —
  yours go in `custom/trash-overrides.yml`.
- **Seerr** gets a server entry for each Radarr and Sonarr
  ([services/seerr/README.md](../seerr/README.md)); **Bazarr** pairs with the
  base Sonarr and Radarr; **Cleanuparr** with every one.
- **Jellyfin** gets a library per root folder.
- **The import gate** (with `enable clamav`): *Import Using Script* runs it
  before each import — a video must hold a real video stream, a music file
  start as its type does, and ClamAV scans the download; a refused one stays
  in the queue, *Import failed* ([services/clamav/README.md](../clamav/README.md)).
- **The hub** (Apprise, when it is on) gets three entries in each: its news (grabs, imports, updates)
  as info, a failing health check as failure, a recovered one as success.
- **No telemetry**: their analytics are off.
- **Keys and addresses** kept current everywhere they are held: a VPN toggle
  or `rotate-secrets` breaks nothing. Disabling one saves what the others
  hold for it and takes it out; enabling it puts it back.

## What stays yours

- **What to follow**: series, films, artists, and how each is monitored.
- **Indexers** — in Prowlarr, not here.
- Quality profiles other than the `[synced]` ones, custom formats beyond
  TRaSH's, naming once set (above), import lists, release profiles, tags.
- Which edition Radarr prefers (one file per film: a second edition beside
  it is yours to add, and Radarr leaves it alone).
- Other download clients, other notifications, other root folders.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (what it follows, history), settings, its API key (`config.xml`) | `config/<instance>/` | yes |
| downloads in progress | `data/torrent/<category>/` | no — the data tree |
| the library it files into | `data/media/<folder>/` | no — the data tree |
| what it deleted or replaced, for `RECYCLE_DAYS` | `data/recycle/<instance>/` | no — the data tree |

## Known gaps

- **No indexers come with the stack** — as no provider does. Until you add one
  in Prowlarr, nothing is found; `doctor` and the install's closing list say
  so.
- **Archived releases** (`.rar` sets, from some private trackers) are not
  extracted, so the arr cannot import them ([watchlist](../../docs/watchlist.md),
  "Unpackerr").
- **Lidarr has no TRaSH profiles**: trash-sync covers Sonarr and Radarr only.
- **A title an arr adds on its own** (an import list, a manual add) is never
  announced to the household — only Seerr's requests are
  ([watchlist](../../docs/watchlist.md), "Announcing media that arrives
  outside Seerr").

## Troubleshooting

- `./mediastack.sh doctor` reads each arr's own health list, after asking it to
  re-check, and fails on its errors.
- `./mediastack.sh wire arr` sets it all again and says what it could not.
- `./mediastack.sh support --logs radarr` — a report for a bug report: each
  arr's version, health, root folders, download clients and indexers, and
  this one's log.
- **"All indexers are unavailable" after a restart**: their first searches
  failed while FlareSolverr was starting. `up`, an update and a restore point
  re-test them once it answers; `./mediastack.sh up` does it now.
- **A download finishes but never imports**: the arr's Activity → Queue says
  why — often an archived release (above), or a file it does not recognise.
