# Lidarr — music

Lidarr follows artists: their albums, from the indexers Prowlarr gives it, sent to the download client and filed into the music library Navidrome and Jellyfin play.

The arrs share one page — signing in, what `wire` sets up, commands, what
stays yours, storage, troubleshooting: [services/_arr/README.md](../_arr/README.md).
This page is what is its own.

## Its own

- Its address: `https://lidarr.<your domain>`, or `http://<host>:8686`.
- Files into `data/media/music` (`MEDIA_DIR_MUSIC`); downloads under the
  category `music`; Jellyfin's library *Music*, and Navidrome reads the same
  folder.
- Its root folder carries its library defaults: the Standard quality and
  metadata profiles, every album monitored.

## Known gaps

The arrs' ([shared page](../_arr/README.md#known-gaps)), and:
- **No TRaSH profiles**: trash-sync covers Sonarr and Radarr only.
- **Not in Seerr**: Seerr requests films and shows only.
