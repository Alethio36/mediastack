# Transmission — a download client

Transmission is one of the stack's three download clients; most households
need only qBittorrent. Pick it when you prefer it: the arrs, Prowlarr and
LazyLibrarian send to it like any other.

## Turning it on

```
./mediastack.sh enable transmission
```

Its address: `https://transmission.<your domain>` with Traefik, or
`http://<host>:9091` on the LAN — this host only while the portal guards it.
With more than one client enabled, choose which is used: `configure`.

## Signing in

**Its own login** (`TRANSMISSION_USER`, its password in `credentials`;
`set-credentials transmission` changes it, and every app that holds it
follows). Its container carries the login, so a change recreates it.

**With the portal**, it is an admin tool behind the gate, and asks nothing
more of the people the gate let through: Traefik adds its stored login to
their requests. Its own login stays on for everything else — its one switch
covers its page and its API alike.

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

The ones that touch Transmission; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status transmission           # a deep view: state, health, version, address
./mediastack.sh logs transmission             # its log, live (--no-follow: what is there now)
./mediastack.sh wire transmission             # its login, downloads on the data tree
./mediastack.sh leak-test                     # proves its traffic stays in the tunnel
./mediastack.sh credentials transmission      # its login, and what it is for
./mediastack.sh set-credentials transmission  # a new login (it is recreated) — every app holding it follows
./mediastack.sh disable transmission          # off; the next client takes its place
```

## What mediastack sets up

- **Its login**, carried by its container from `.env`; `wire` recreates it if
  the running one does not take it.
- **Downloads on the data tree** (`data/torrent`), finished ones in place.
- **Its web page and RPC on IPv4** — `rpc-bind-address` 0.0.0.0 in its
  `settings.json`, set before it starts. Transmission 4.1's own default,
  `[::]`, never opens where IPv6 is off, and gluetun's network has none;
  `doctor` fails on any other value.

## What stays yours

- Speed limits, queueing, seeding, schedules.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its settings, torrents list | `config/transmission/` | yes |
| the downloads | `data/torrent/<category>/` | no — the data tree |

## Known gaps

- **Not bound to the tunnel's interface**: Transmission binds to an address,
  and the tunnel's address changes. gluetun's kill switch is what keeps its
  traffic in the tunnel; `doctor` says so, and `leak-test` proves it.
- **A category it cannot take is renamed**: Radarr (4K)'s `movies-4k` is
  `movies-ultra` there, as Transmission's names allow only a–z and `-`.

## Troubleshooting

- `./mediastack.sh wire transmission` — says each step.
- `./mediastack.sh leak-test` — the proof its traffic stays in the tunnel.
- **Its API never answers** ("never became ready … HTTP 000"; the container
  "running, unhealthy" with no restarts; its log repeating `getaddrinfo: no
  address associated with nodename`): its web port is bound to an address
  that cannot open. `./mediastack.sh doctor` names it; `./mediastack.sh down
  && ./mediastack.sh up` sets it back before it starts.
