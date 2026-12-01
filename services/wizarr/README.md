# Wizarr — invitation links

Wizarr turns "set up my account" into a link: you send someone an invitation,
they choose a username and password on it, and they have a Jellyfin account.
It is the simple account model — each app keeps its own logins; the portal
(authentik) is the full one, and a stack has one or the other, never both.

## Turning it on

`configure` asks how people sign in; choose **Wizarr**. It brings Jellyfin.

Its address: `https://invites.<your domain>` with Traefik, or
`http://<host>:5690` on the LAN when the stack has no domain (with one, this
host only). Its links use the same: the domain, or this host's LAN address.

**Then its first run, once, in its own page** — Wizarr has no setup API:
create its admin account, add Jellyfin as a server (address
`http://jellyfin:8096`; its **External URL** the stack's Jellyfin address,
where someone lands after signing up; the stack's Jellyfin API key from
`credentials`), and make a Wizarr API key (Settings → General, at the
bottom). `wire wizarr` walks you through it with the exact values to paste,
and stores the key once Wizarr takes it.

## Signing in

**Its admin is its own** — made by you on its first run, not one of the
stack's logins. People never sign in to Wizarr: they only open its links.

## Commands

The ones that touch Wizarr; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh wire wizarr                   # its first run, walked through; its key stored and checked
./mediastack.sh invite                        # an invitation link that never expires
./mediastack.sh invite --expires 7            # ...or one that does (1, 7 or 30 days)
./mediastack.sh reset-password sam            # Wizarr's single-use reset link for sam (24 hours)
./mediastack.sh credentials wizarr            # its API key, and what it is for
./mediastack.sh status wizarr                 # state, health, address
```

## What mediastack sets up

- **Its API key**, stored once Wizarr takes it (a paste cut short is asked
  again); `doctor` checks it still works.
- **Its Jellyfin server's External URL**, checked against the stack's Jellyfin
  address — only Wizarr's page can change it, so `wire` says when it is wrong.
- **Its links**, built on the stack's address for Wizarr.

## What stays yours

- Its admin, its settings, invitation defaults, its notification agents.
  For invite notices to the household: Settings → Notifications, type
  *apprise*, URL `apprise://apprise:8000/mediastack?tags=users`
  (`gluetun:8000` if you moved Apprise into the VPN; an agent added before
  schema 32, when it ran inside, still says `gluetun:8000` — change it).

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (admin, invitations, settings) | `config/wizarr/` | yes |
| its API key | `.env`, `WIZARR_API_KEY` | yes (with `.env`) |

## Known gaps

- **No email**: Wizarr sends none, so links are yours to pass on
  ([watchlist](../../docs/watchlist.md), "Email from Wizarr").
- **After `rotate-secrets`**, paste the new Jellyfin API key into Wizarr's
  server entry (Settings → Servers): its API cannot set it.
- **A disabled Jellyfin account is reported, not enabled**, by
  `reset-password`.

## Troubleshooting

- `./mediastack.sh wire wizarr` — says what its first run still needs.
- **New people land in the wrong place**: the server's External URL —
  `wire wizarr` names the right one.
