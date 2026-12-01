# Sonarr — shows

Sonarr follows shows: every episode as it airs, from the indexers Prowlarr gives it, sent to the download client and filed into season folders in the library Jellyfin shows.

The arrs share one page — signing in, what `wire` sets up, commands, what
stays yours, storage, troubleshooting: [services/_arr/README.md](../_arr/README.md).
This page is what is its own.

## Its own

- In the **standard** pick. Its address: `https://sonarr.<your domain>`, or
  `http://<host>:8989`.
- Files into `data/media/tv` (`MEDIA_DIR_TV`); downloads under the category
  `tv`; Jellyfin's library *TV Shows*.
- Seerr's default server for show requests (with season folders); its TRaSH
  profile is the one `configure` asked (`TRASH_PROFILE_SONARR`).
- Bazarr fetches its subtitles.

## Known gaps

The arrs' ([shared page](../_arr/README.md#known-gaps)); none of its own.
