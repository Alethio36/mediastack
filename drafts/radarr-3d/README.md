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

## Not done — to decide before it ships

1. **Its quality rules.** TRaSH has no 3D profile: its guides treat 3D as
   unwanted (a custom format that scores it down), so trash-sync's profiles
   would score against what this instance exists for. It needs its own: a
   custom format matching 3D releases (`3D`, `HSBS`, `HOU`, `SBS`, `OU`,
   `MVC` in the name), required and scored up, on a profile of its own —
   and recyclarr told to leave this instance alone, or given that profile.
   (Its `mediastack.trashprofile` label is left out until then.)
2. **Seerr.** `wire seerr` registers each Radarr as a regular or a 4K
   server by its name (`*-4k`); Seerr has no 3D. Leave this instance out of
   Seerr (3D added in Radarr itself), or register it as a second regular
   server, not the default — people would then pick it per request.
3. **Jellyfin.** It shows 3D by the file's name (`.3d.hsbs`, `.3d.htab`,
   `.3d.mvc` before the extension); Radarr's renaming must keep that tag, or
   players see a side-by-side picture as a flat one.
4. **What a household's players can do.** 3D plays on few clients (some
   TVs, VR headsets, a few desktop players); the README should say so.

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

Whether each of these could come from the folder itself instead — the
design goal that adding a service is dropping a folder in — is worth
deciding before this ships: a third Radarr would meet the same list.
