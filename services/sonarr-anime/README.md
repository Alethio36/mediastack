# Sonarr (Anime) — anime, kept apart

A second Sonarr for anime: its own library, its own TRaSH profile (anime releases are named and grouped differently), so neither instance's rules get in the other's way.

The arrs share one page — signing in, what `wire` sets up, commands, what
stays yours, storage, troubleshooting: [services/_arr/README.md](../_arr/README.md).
This page is what is its own.

## Its own

- Its address: `https://sonarr-anime.<your domain>`, or `http://<host>:8990`.
- Files into `data/media/tv-anime` (`MEDIA_DIR_TV_ANIME`); downloads under the
  category `tv-anime`; Jellyfin's library *Anime*.
- In Seerr as a server, but not the default: pick it on a request.
- Its TRaSH profile is set by what it is for — TRaSH's anime profile — never
  asked (`TRASH_PROFILE_SONARR_ANIME`).
- Stands on its own: `sonarr` need not be enabled.

## Known gaps

The arrs' ([shared page](../_arr/README.md#known-gaps)). Bazarr pairs with the base Sonarr only, so anime gets no subtitles from it.
