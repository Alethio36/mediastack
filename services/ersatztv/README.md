# ErsatzTV — your own TV channels

ErsatzTV builds live TV channels from your own library — a channel of
cartoons, one of old films, scheduled like broadcast TV — and hands them to
Jellyfin's Live TV. The household watches in Jellyfin; ErsatzTV is where you
build the channels.

## Turning it on

```
./mediastack.sh enable ersatztv
```

Its address: `https://tv.<your domain>` with Traefik, or `http://<host>:8409`
on the LAN — this host only while the portal guards it. It reads the media
library read-only.

## Signing in

**It has no login of its own.** With the portal, the portal guards it (an
admin tool). Without the portal, its page is open to anyone on the LAN (see
Known gaps).

## Commands

The ones that touch ErsatzTV; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status ersatztv               # a deep view: state, health, version, address
./mediastack.sh logs ersatztv                 # its log, live (--no-follow: what is there now)
./mediastack.sh wire jellyfin                 # its channels as Jellyfin's Live TV tuner and guide
./mediastack.sh disable ersatztv              # off; Jellyfin's tuner and guide for it saved
```

## What mediastack sets up

- **Jellyfin's Live TV**: its channels as a tuner (HDHomeRun) and their guide
  (XMLTV), from `provides/live-tv.jellyfin.json` — the same role Dispatcharr
  provides. With both on, Dispatcharr is the one wired, and ErsatzTV's
  channels reach Jellyfin through it: add
  `http://ersatztv:8409/iptv/channels.m3u` as a source in Dispatcharr
  ([services/dispatcharr/README.md](../dispatcharr/README.md)).
- Disabling it saves Jellyfin's tuner and guide for it and takes them out;
  enabling it puts them back.

## What stays yours

- Everything in it: libraries, collections, channels, schedules, filler.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database, channels, schedules, settings | `config/ersatztv/` | yes |
| the media it plays | `data/media/`, read-only to it | no — the data tree |

## Known gaps

- **Its page is open on the LAN without the portal**: no login of its own,
  so with Wizarr or no sign-in, anyone on your network can open it —
  channels, schedules and your library's titles. Accepted, watched
  ([watchlist](../../docs/watchlist.md), "ErsatzTV's UI without the portal").
- **It runs as root**, by its makers' design: its image maps no user.

## Troubleshooting

- **Channels do not show in Jellyfin**: `wire jellyfin` adds its tuner and
  guide; then refresh the guide in Jellyfin (Dashboard → Live TV).
- `./mediastack.sh logs ersatztv` — its scheduling and streaming.
