# Radarr — films

Radarr follows films: it finds them on the indexers Prowlarr gives it, sends each to the download client, and files the finished film into the library Jellyfin shows.

The arrs share one page — signing in, what `wire` sets up, commands, what
stays yours, storage, troubleshooting: [services/_arr/README.md](../_arr/README.md).
This page is what is its own.

## Its own

- In the **standard** pick. Its address: `https://radarr.<your domain>`, or
  `http://<host>:7878`.
- Files into `data/media/movies` (`MEDIA_DIR_MOVIES`); downloads under the
  category `movies`; Jellyfin's library *Movies*.
- Seerr's default server for film requests; its TRaSH profile is the one
  `configure` asked (`TRASH_PROFILE_RADARR`).
- Searches for a film once it is released (Seerr's entries ask for that).

## Known gaps

The arrs' ([shared page](../_arr/README.md#known-gaps)); none of its own.
