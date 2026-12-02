# Cleanuparr — the download queue kept clean

Cleanuparr watches the download client and the arrs' queues, and removes what
is stuck — stalled downloads, ones that never start, ones the arrs cannot
import — after a few strikes, so the arrs search again instead of waiting
forever.

## Turning it on

```
./mediastack.sh enable cleanuparr
```

Its address: `https://cleanup.<your domain>` with Traefik, or
`http://<host>:11011` on the LAN — this host only while the portal guards it.
It runs outside the VPN: it talks only to the stack's own apps.

## Signing in

**Its account** is the shared arr login: `wire` makes it with that, and
`set-credentials arr` changes its password (its username cannot be changed
through its API — keep the arr username, or change it there by hand).

**With the portal**, it is an admin tool behind the gate, and its login page
gets a **"Sign in with <portal name>"** button — one click, no password, about
once a week per browser. Its own login stays: the script's way in, and yours
with the portal off. `disable authentik` takes the button away first.

## Commands

The ones that touch Cleanuparr; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status cleanuparr             # a deep view: state, health, version, address
./mediastack.sh logs cleanuparr               # its log, live (--no-follow: what is there now)
./mediastack.sh wire cleanuparr               # its account, the download client, the arrs, the queue cleaner
./mediastack.sh credentials cleanuparr        # its login and API key
./mediastack.sh set-credentials arr           # a new shared login (its password follows)
./mediastack.sh rotate-secrets                # a new API key (Cleanuparr's among them)
./mediastack.sh disable cleanuparr            # off; config kept
```

## What mediastack sets up

- **Its account** (the arr login) and its first-run setup, once; its API key
  into `.env` (`CLEANUPARR_API_KEY`).
- **The download client** — the one `DOWNLOAD_CLIENT` names — connected; the
  others' entries switched off once it is.
- **Every arr** connected; an existing connection's address and key kept
  current.
- **Its queue cleaner on**, with its makers' conservative defaults.
- **Its update check off** (it asked `cleanuparr-status.pages.dev` every ten
  minutes; the stack owns updates), once: turned back on in its settings, it
  stays on.
- **Notifications** to you (`ops`) through the hub, when the hub is on.
- **The portal's button** (above), while the portal runs.

## What stays yours

- The queue cleaner's settings: strikes, what counts as stalled or slow.
- Its other cleaners, as its makers ship them: mediastack turns on only the
  queue cleaner.
- Connections you added yourself.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database, settings | `config/cleanuparr/` | yes |
| its API key | `.env`, `CLEANUPARR_API_KEY` | yes (with `.env`) |

## Known gaps

- **Its username cannot follow `set-credentials arr`**: its API changes the
  password only.
- **Behind the portal, anyone it lets in signs in as its one account** — it
  has a single account, so there is no telling admins apart in it.

## Troubleshooting

- `./mediastack.sh wire cleanuparr` — says each connection it made, kept or
  could not.
- `./mediastack.sh logs cleanuparr` — what it struck and removed, and why.
