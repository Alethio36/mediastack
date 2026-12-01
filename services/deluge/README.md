# Deluge — a download client

Deluge is one of the stack's three download clients; most households need only
qBittorrent. Pick it when you prefer it: the arrs, Prowlarr and LazyLibrarian
send to it like any other.

## Turning it on

```
./mediastack.sh enable deluge
```

Its address: `https://deluge.<your domain>` with Traefik, or
`http://<host>:8112` on the LAN — this host only while the portal guards it.
With more than one client enabled, choose which is used: `configure`.

## Signing in

**A password, no name** (`DELUGE_PASSWORD`, in `credentials`;
`set-credentials deluge` changes it, and every app that holds it follows):
`wire` replaces its first-run password with it.

**With the portal**, it is an admin tool behind the gate — and the one that
still asks its own password past it: its web UI cannot turn it off, and its
sign-in is a session cookie Traefik cannot add for you.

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

The ones that touch Deluge; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status deluge                 # a deep view: state, health, version, address
./mediastack.sh logs deluge                   # its log, live (--no-follow: what is there now)
./mediastack.sh wire deluge                   # its password, daemon, folders, Label plugin, tun0 bind
./mediastack.sh leak-test                     # proves its traffic stays in the tunnel
./mediastack.sh credentials deluge            # its password, and what it is for
./mediastack.sh set-credentials deluge        # a new password — every app holding it follows
./mediastack.sh disable deluge                # off; the next client takes its place
```

## What mediastack sets up

- **Its password**, from `.env`, in place of the first-run one.
- **Its web UI connected to its daemon**, at every start.
- **Downloads on the data tree** (`data/torrent`), not inside its container.
- **The Label plugin**, which the arrs' categories need.
- **Transfers bound to the tunnel** (`tun0`), on top of gluetun's kill switch.

## What stays yours

- Speed limits, queueing, seeding, plugins other than Label.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its settings, torrents list, session state | `config/deluge/` | yes |
| the downloads | `data/torrent/<category>/` | no — the data tree |

## Known gaps

- **Its own password past the portal** (above;
  [watchlist](../../docs/watchlist.md), "Deluge's own password behind the
  portal").

## Troubleshooting

- `./mediastack.sh wire deluge` — says each step; set up by hand with another
  password: put it in `.env` (`DELUGE_PASSWORD`), then `wire deluge`.
- **Its web UI shows no connection**: `wire deluge` connects it to its daemon.
