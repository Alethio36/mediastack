# Prowlarr — the indexers, for every arr

Prowlarr holds the indexers — the sites the arrs search for releases — in one
place, and hands them to every arr and to LazyLibrarian: add an indexer once,
and they all have it. You can also search it by hand and send a result
straight to the download client.

## Turning it on

It is in the **standard** pick; otherwise:

```
./mediastack.sh enable prowlarr
```

Its address: `https://prowlarr.<your domain>` with Traefik, or
`http://<host>:9696` on the LAN — this host only while the portal guards it.
It runs behind the VPN by default, so its searches use the tunnel.

**Then add your indexers** (Indexers → Add Indexer): mediastack ships none, as
it ships no VPN provider. Until there is one, nothing is found anywhere.

## Signing in

As the arrs: the shared arr login without the portal; with it, an admin tool
behind the gate that asks nothing more past it
([services/_arr/README.md](../_arr/README.md#signing-in)).

## Commands

The ones that touch Prowlarr; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status prowlarr               # a deep view: state, health, version, address
./mediastack.sh logs prowlarr                 # its log, live (--no-follow: what is there now)
./mediastack.sh wire prowlarr                 # its apps, the FlareSolverr proxy, its download client
./mediastack.sh up                            # after a start: its proxies and indexers re-tested
./mediastack.sh credentials prowlarr          # its login, API key and what each is for
./mediastack.sh set-credentials arr           # a new shared login (Prowlarr's too)
./mediastack.sh enable flaresolverr           # the helper for Cloudflare-protected indexers
./mediastack.sh vpn prowlarr off              # outside the VPN (on: back inside)
./mediastack.sh update prowlarr               # its newest image, after a restore point
./mediastack.sh disable prowlarr              # off; its config kept
```

## What mediastack sets up

- **Its apps**: each arr, and LazyLibrarian, registered with Full Sync — the
  indexers you add in Prowlarr reach them all, and changes follow. Each app's
  address and API key are kept current (a VPN toggle, `rotate-secrets`, a key
  regenerated in the app's own UI).
- **FlareSolverr**, when it is on: registered as Prowlarr's proxy, with the
  tag `flared`. Only an indexer you give that tag goes through it — the ones
  behind Cloudflare's challenge; the rest do not pay for it. FlareSolverr is
  first asked to fetch a page itself, so a cold start does not fail the
  registration.
- **Its download client**: the stack's (`DOWNLOAD_CLIENT`), under the category
  `prowlarr` — a grab you make from its own search lands there, out of the
  arrs' way.
- **After every start** (`up`, an update, a restore point): once FlareSolverr
  can fetch, Prowlarr re-tests its proxy and indexers, then each arr re-tests
  its own. A cold start had failed their first searches and put them on hold;
  the re-test clears that.
- **Its login**, as the arrs'; **no telemetry**; the three hub entries for its
  own updates and health, with the hub on.
- Disabling an arr or FlareSolverr saves what Prowlarr holds for it and takes
  it out; enabling it puts it back.

## What stays yours

- **Indexers**: which, their settings, priorities, and which get `flared`.
- Sync profiles, app categories, other apps, other download clients.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (indexers, apps, history), settings, its API key (`config.xml`) | `config/prowlarr/` | yes |
| a grab from its own search, downloading | `data/torrent/prowlarr/` | no — the data tree |

## Known gaps

- **No indexers come with the stack** — yours to add; `doctor` and the
  install's closing list say so until there is one.
- **Cloudflare-protected indexers need the tag by hand**: mediastack cannot
  tell which of yours sit behind the challenge, so it tags none.
- **A grab from Prowlarr's own search is not imported by an arr**: it lands in
  `data/torrent/prowlarr/`, yours to move.

## Troubleshooting

- `./mediastack.sh doctor` reads Prowlarr's own health list, as the arrs'.
- `./mediastack.sh wire prowlarr` registers what is missing and says each app's
  state.
- **"All indexers are unavailable"** in an arr after a restart: `up` re-tests
  them once FlareSolverr can fetch.
- **An indexer behind Cloudflare fails**: enable FlareSolverr, then give the
  indexer the `flared` tag in Prowlarr.
- **The FlareSolverr proxy was not registered**: `wire` names FlareSolverr's
  own reason; `./mediastack.sh logs flaresolverr`, then `wire prowlarr`.
