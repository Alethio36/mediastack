# WatchState — watch history that survives

WatchState keeps each person's play state — what they watched, where they
stopped — matched by the titles' own IDs rather than one server's internal
ones, so it survives a server rebuild or a library moved. It syncs that state
between media servers (this Jellyfin and any other Jellyfin, Plex or Emby you
point it at) and keeps portable backups of it.

## Turning it on

```
./mediastack.sh enable watchstate
```

Its address: `https://watch.<your domain>` with Traefik, or
`http://<host>:8080` on the LAN — this host only while the portal guards it.

**Then set it up in its own page, once**: add each server with an API key
(Jellyfin's: `credentials jellyfin`), choose import and/or export per server,
and turn on its scheduled tasks. Run exactly **one** WatchState per household:
state lives here, and two would be two truths.

## Signing in

**Its own account** — WatchState has one. Until it has it, its page offers
to make it to whoever opens it first, so `wire` makes it when it finds none:
the stack's username, a generated password (`./mediastack.sh credentials
watchstate`). An account you made yourself first is yours and left alone;
`doctor` fails while there is none.
**With the portal**, it is an admin tool behind the gate, and asks nothing more
of the people the gate let through: it trusts Traefik's fixed address alone
(wire proves it from that address). The account's password is the way in once
the portal is off. Changed in WatchState's settings, put the same in `.env`
(`WATCHSTATE_ADMIN_PASSWORD`): wire says when they differ.

## Commands

The ones that touch WatchState; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status watchstate             # a deep view: state, health, version, address
./mediastack.sh logs watchstate               # its log, live (--no-follow: what is there now)
./mediastack.sh wire watchstate               # its account when it has none; what the portal's people meet, proven
./mediastack.sh credentials watchstate        # the account the stack made
./mediastack.sh wire jellyfin                 # Jellyfin's Webhook plugin, which WatchState's webhooks need
./mediastack.sh up                            # applies its trust of the portal (it reads it at start)
./mediastack.sh disable watchstate            # off; its state kept
```

## What mediastack sets up

- **Jellyfin's Webhook plugin**, which its webhook mode needs — installed by
  `wire jellyfin` only while WatchState is on (no plugin, and no Jellyfin
  restart, otherwise). The webhook's destinations stay yours: its page gives
  the exact URL to paste in Jellyfin (Dashboard → Plugins → Webhook).
- **Its account**, when it has none (above).
- **Its trust of the portal** (`WATCHSTATE_TRUST_TRAEFIK`): on while the
  portal guards it, absent otherwise. It reads it only at its start, so `up`
  applies a change. Its own forwarded-header trust stays off — with it on, a
  caller could claim Traefik's address in a header.
- **Before the portal goes**, its login is restored and proven, while its port
  is still this host's alone.

## What stays yours

- An account you made before the stack did; its servers and their keys,
  import/export choices, schedules.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (everyone's play state), settings, its own backups | `config/watchstate/` | yes |

## Known gaps

- **No household-wide sign-in**: one account, the admin's. It is a tool, not a
  page for the household.

## Troubleshooting

- **Plays do not reach it**: Jellyfin's Webhook plugin needs its destination —
  WatchState's page shows the URL; `doctor` checks the plugin is loaded.
- `./mediastack.sh logs watchstate` — its imports and exports.
