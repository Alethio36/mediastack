# Whisparr — adult content, restricted by default — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 24 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`c53cff1`; Whisparr **v3**, hotio's image `v3-3.1.0.2116` (the newest tag
seen; v3 has moved on since, recheck the line). **Images are tags, not
digests**: the workspace it was drafted in could not reach the registries;
`scripts/check-registries.sh` pins them when it ships. Design:
[docs/design-library-access.md](../../docs/design-library-access.md)
(restricted libraries) and docs/roadmap.md "Services after the MVP".

Whisparr is the arr for adult content, from the Sonarr and Radarr family.
v3 is the line to track (the owner's call, Dec 2026): it is the current one
upstream, and the only one Whisparr ships, as hotio's image.

## Decisions

- **Its own kind, `adult`,** restricted by default: a row in `lib/kinds.tsv`
  with `access` = `restricted` (the new column). Its Jellyfin library exists
  only for the people the household lists in `custom/libraries.ini`, plus
  anyone ticked by hand in Jellyfin. No separate adult or children groups.
- **Ungating is one section** (the owner's example):
  ```
  [kind:adult]
  access = everyone
  ```
- **An admin tool,** behind the portal, admins only (`tier: admin`). Seerr
  doesn't request from Whisparr: its own screens are where titles are added.
- **The arr pattern unchanged:** the VPN toggle (on by default), Prowlarr's
  indexer sync, its own download category (`adult`), the recycle bin,
  `wire`, the shared arr login.

## Done

- `compose.yml` — the arr pattern (radarr-3d's), Whisparr's port 6969, its
  root folder the `adult` kind's folder, its Jellyfin library named "Adult"
  by default.
- `wire.tsv` — the arr family: media manager; wants a download client,
  indexers, the virus scan and notifications.
- `env.tsv` — `MEDIA_DIR_ADULT`.

## Not done

- **Its arr type.** `services/_arr/arr.sh`'s `ARR_META` has no `whisparr`
  row: its API version (v3 speaks Radarr's v3 API, to confirm), its Jellyfin
  library type, its naming fields. `arr_meta` dies loud on a gap, as it
  should.
- **The Jellyfin library type.** v3 files both movies and scenes. A *movies*
  library suits films; scenes, filed by studio and date, may show better as
  *home videos*. Try both on the test box.
- **Prowlarr.** Prowlarr syncs indexers to Whisparr as an app; which
  indexers it is given (adult-only ones, tagged) is a setting to decide.
- **Its telemetry key.** `WHISPARR__LOG__ANALYTICSENABLED` follows the
  Servarr pattern; confirm v3 reads it.
- **Error labels** checked against its real log lines.

## Shipping it — what changes outside this folder

- **The library access design first** ([design-library-access.md](../../docs/design-library-access.md)):
  without it, the library is everyone's the moment it exists, which is the
  thing this draft must not do. Whisparr ships after it, or with it.
- `lib/kinds.tsv` — the row `adult	MEDIA_DIR_ADULT	adult	yes	restricted`
- `lib/env.schema.tsv`, `.env.example` — `MEDIA_DIR_ADULT`, `WHISPARR_UID`
  (the next free user id), `WHISPARR_UPDATE`; a schema bump and its migration
- `services/_arr/arr.sh` — `ARR_META`'s `whisparr` row
- `docker-compose.yml` — its `compose.yml` in the include list
- an icon (`icon.png`) with its licence entry
- the matrix: `pass_runs_service`'s arr list, `gen-pairs.sh`'s arr sets, a
  fixture with a restricted library and a listed person, snapshots
  regenerated; `test-logerrors.sh`'s arr list
