# FlareSolverr — past Cloudflare's challenge, for Prowlarr

Some indexers sit behind Cloudflare's "checking your browser" page, which
Prowlarr cannot pass on its own. FlareSolverr opens such a page in a real
browser, waits out the challenge, and hands Prowlarr the result.

## Turning it on

```
./mediastack.sh enable flaresolverr
```

It has no page of its own and publishes no port, and only Prowlarr talks to
it. It runs where the stack's VPN is: inside gluetun's network while there is
a VPN, on the backend when the household runs without one (`VPN=off`,
docs/vpn-membership.md).

**Then tag the indexers that need it**: in Prowlarr, give each
Cloudflare-protected indexer the tag `flared`. Only those go through
FlareSolverr; the rest never pay for it.

## Commands

The ones that touch FlareSolverr; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status flaresolverr           # state and health
./mediastack.sh logs flaresolverr             # each request it took, and why one failed
./mediastack.sh wire prowlarr                 # its proxy entry in Prowlarr, tag 'flared'
./mediastack.sh disable flaresolverr          # off; Prowlarr's entry for it saved
```

## What mediastack sets up

- **Prowlarr's proxy entry** for it, tagged `flared`
  ([services/prowlarr/README.md](../prowlarr/README.md)).
- **A real readiness check.** Its health check says only that its browser is
  up; its first page after a start — a cold browser, through a tunnel just
  proven — can outlast its own 60-second limit. So before Prowlarr tests it
  (on registering it, and after every start), mediastack asks it to fetch the
  same page itself, up to three times, and keeps its own reason when it
  cannot.
- **Its log level**: `FLARESOLVERR_LOG_LEVEL` in `.env` (default `info`).

## What it stores where

Nothing: it keeps no config folder and is not in restore points.

## Known gaps

- **Which indexers need it is yours to tell**: mediastack cannot know which of
  your indexers sit behind Cloudflare, so it tags none.
- **A challenge Cloudflare changes can beat it** until FlareSolverr's makers
  catch up; its log says "Error solving the challenge".

## Troubleshooting

- **Prowlarr's proxy was not registered**: `wire` gives FlareSolverr's own
  reason (a timeout, a challenge it could not solve); `logs flaresolverr`,
  then `./mediastack.sh wire prowlarr`.
- **An indexer behind Cloudflare still fails**: check it carries `flared`.
