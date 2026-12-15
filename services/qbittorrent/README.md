# qBittorrent — the download client

qBittorrent downloads what the arrs, Prowlarr and LazyLibrarian send it, through
the VPN. It is the stack's default download client.

## Turning it on

It is in the **standard** pick; otherwise:

```
./mediastack.sh enable qbittorrent
```

Its address: `https://qbit.<your domain>` with Traefik, or `http://<host>:8085`
on the LAN — this host only while the portal guards it.

## Signing in

**Its own login** (`QBITTORRENT_USER`, its password in `credentials`;
`set-credentials qbit` changes it, and every app that holds it follows):
`wire` replaces the temporary password a fresh qBittorrent prints with it.

**With the portal (authentik)** it is an admin tool behind the gate, and asks
nothing more of the people the gate let through: it skips its login for
Traefik's fixed address alone. The script, the arrs and Cleanuparr still sign
in. Its reverse-proxy mode stays off — with it on, qBittorrent would believe a
client's own forwarded-address header ([docs/design-logins.md](../../docs/design-logins.md)).

## How the stack uses a download client

- **One is in use.** With several enabled, `DOWNLOAD_CLIENT` (asked by
  `configure`) names the one the arrs, Prowlarr, Cleanuparr and LazyLibrarian
  send to; the others' entries are switched off, kept. Disabling the one in
  use hands its place to the next (qBittorrent, then Deluge, then
  Transmission); enabling it again gives it back.
- **Behind the VPN**, started only through the leak gate once the tunnel is
  proven; `leak-test` proves its traffic cannot leave outside it. Moved out
  (`vpn <client> off`), it is warned about: its traffic would leave on your
  own address.
- **Downloads** go to `data/torrent/<category>`: one category per app that
  sends it work (each arr's, LazyLibrarian's `books`, Prowlarr's `prowlarr`).
  The arrs see the same folders, so an import is a hardlink — no copy, the
  torrent seeding on.
- **Port forwarding**, where the VPN provider gives a port: it listens on that
  port, its random port and UPnP off, set again when the port changes
  ([docs/design-vpn.md](../../docs/design-vpn.md)).
- **Cleanuparr**, when on, strikes and removes stalled downloads.

## Commands

The ones that touch qBittorrent; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status qbittorrent            # a deep view: state, health, version, address
./mediastack.sh logs qbittorrent              # its log, live (--no-follow: what is there now)
./mediastack.sh wire qbittorrent              # its login, tun0 bind, gate trust, categories
./mediastack.sh leak-test                     # proves its traffic stays in the tunnel
./mediastack.sh credentials qbittorrent       # its login, and what it is for
./mediastack.sh set-credentials qbit          # a new login — every app holding it follows
./mediastack.sh update qbittorrent            # its newest image, after a restore point
./mediastack.sh disable qbittorrent           # off; the next client takes its place
```

## What mediastack sets up

- **Its login**, from `.env`, in place of the temporary one.
- **Transfers bound to the tunnel** (`tun0`): on top of gluetun's kill switch,
  even a firewall gone wrong inside gluetun cannot send them past the tunnel.
- **Its categories**, each with its own folder (above), and `prowlarr` for
  grabs from Prowlarr's own search.
- **The gate's trust** of Traefik's address while the portal guards it, taken
  away — and its login proven to ask again — before the portal goes.

## What stays yours

- Speed limits, queueing, seeding ratios and times, schedules.
- Categories of your own, RSS, search plugins.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its settings, torrents list, session state | `config/qbittorrent/` | yes |
| the downloads | `data/torrent/<category>/` | no — the data tree |

## Known gaps

- **API keys** (qBittorrent 5.2+) are not used: Cleanuparr and LazyLibrarian
  can sign in only with the login, so it stays the one way in
  ([watchlist](../../docs/watchlist.md), "qBittorrent API keys").

## Troubleshooting

- `./mediastack.sh doctor` and `leak-test` — its bind and its tunnel.
- `./mediastack.sh wire qbittorrent` — sets it all again. Set up by hand with a
  password `.env` does not hold: put it in `.env` (`QBITTORRENT_USER` /
  `QBITTORRENT_PASSWORD`), then `wire qbittorrent`.
- **An arr says it cannot reach the download client** after
  `set-credentials`: `wire` puts the new login in every entry that holds it.
