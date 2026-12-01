# Radarr (4K) — films in 4K, kept apart

A second Radarr for 4K copies, in a library of their own, so a 4K copy never replaces the regular one and each can follow its own quality rules. People choose which library to watch.

The arrs share one page — signing in, what `wire` sets up, commands, what
stays yours, storage, troubleshooting: [services/_arr/README.md](../_arr/README.md).
This page is what is its own.

## Its own

- Its address: `https://radarr-4k.<your domain>`, or `http://<host>:7879`.
- Files into `data/media/movies-4k` (`MEDIA_DIR_MOVIES_4K`); downloads under
  the category `movies-4k`; Jellyfin's library *Movies (4K)*.
- Seerr's 4K server: a request marked 4K goes here.
- Its TRaSH profile is set by what it is for — UHD — never asked
  (`TRASH_PROFILE_RADARR_4K`).
- Stands on its own: `radarr` need not be enabled.

## Known gaps

The arrs' ([shared page](../_arr/README.md#known-gaps)). Two copies of a film take twice the disk — a 4K remux can be 50+ GB, and the recycle bin keeps replaced ones for `RECYCLE_DAYS`.
