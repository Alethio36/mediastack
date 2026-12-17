# Radarr (3D) — 3D films, kept apart — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Started 17 Dec 2026.*

A Radarr for 3D copies, in a library of their own, the way Radarr (4K) keeps
4K apart: a 3D copy never replaces the regular one, and each follows its own
rules. A Radarr instance holds one copy of a film, so 3D needs its own.

## Done

- `compose.yml` — Radarr (4K)'s, made the 3D instance's: its own config,
  user, port (7880), category `movies-3d`, root folder
  `data/media/movies-3d` (`MEDIA_DIR_MOVIES_3D`), Jellyfin library
  *Movies (3D)*, behind the gate, inside the VPN like the other arrs.
- `wire.tsv` — Radarr (4K)'s relations: a media manager wanting a download
  client, indexers, the virus scan and notifications.

## Decided (17 Dec 2026) — not built yet

1. **Its quality: 1080p, half side-by-side or half over-under.** 3D
   Blu-ray is a 1080p format (there is no 4K 3D disc), so 1080p is the
   ceiling, not a compromise. Half SBS / half OU (`HSBS`, `HOU`,
   `Half-SBS`, `Half-OU` in the release name) plays on the most 3D TVs and
   VR headsets, and Jellyfin knows it by the file's name; full Blu-ray 3D
   (MVC) is better but few players show its second eye. TRaSH has no 3D
   profile — its guides block 3D as unwanted (-10000 in its 1080p
   streaming profile) — so this instance gets its own: 1080p qualities, a
   custom format for those layouts required and scored up, other 3D
   layouts scored down; recyclarr leaves this instance alone (no
   `mediastack.trashprofile` label).
2. **Seerr: a second regular Radarr, never the default.** Seerr keeps one
   default regular server and one default 4K server, any number of others
   (its source: settings are a list; marking a default clears only its own
   kind's). Ordinary requests go to the default; people with Seerr's
   *Advanced Requests* permission get a server picker in the request
   window (it appears once two servers of one kind exist) and choose
   *Radarr (3D)*. Its profile takes only 3D releases, so what lands there
   comes in 3D. Whoever should ask for 3D is given that permission.
3. **Jellyfin: the layout in the file's name.** Jellyfin shows 3D by the
   name (`.3d.hsbs`, `.3d.hou`/`.3d.htab`, before the extension); Radarr's
   `{MediaInfo 3D}` token writes only "3D", so the naming pattern carries
   the layout (from the matching custom format's name, or the release's
   tag) through to the file.
4. **Players**: the README, when shipped, says 3D plays on few clients
   (some TVs, VR headsets, a few desktop players).

## Shipping it — what changes outside this folder

Found while drafting: a second Radarr is more than its folder. When it moves
to `services/radarr-3d/`, these need it too (the same places Radarr (4K) is
named):

- `docker-compose.yml` — its `compose.yml` in the include list
- `lib/kinds.tsv` — the kind `movies-3d` (setting `MEDIA_DIR_MOVIES_3D`,
  category `movies-3d`, a video library)
- `lib/env.schema.tsv`, `.env.example` — `MEDIA_DIR_MOVIES_3D`, and
  `RADARR_3D_UID` (the next free user id); a schema bump and its migration
- an icon (`icon.png`, Radarr's, as Radarr (4K) uses — with its licence
  entry)

Each of these could come from the folder itself — the roadmap's "a service
is one folder" (after the MVP); this draft is its first test case.
