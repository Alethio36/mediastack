# Cleanuparr — the download queue kept clean

Cleanuparr watches the download client and the arrs' queues, and removes what
is stuck — stalled downloads, ones that never start, ones the arrs cannot
import — after a few strikes, so the arrs search again instead of waiting
forever. It also keeps fake releases out: from each download the arrs grab,
only the files that arr imports are downloaded.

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
./mediastack.sh wire cleanuparr               # its account, the download client, the arrs, the queue cleaner, the malware blocker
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
- **Every arr, and LazyLibrarian**, connected; an existing connection's
  address and key kept current. LazyLibrarian's is what its makers call
  experimental: its queue is read like an arr's.
- **Its queue cleaner on**, with its makers' conservative defaults.
- **Its malware blocker on**, once, with mediastack's lists
  (`services/cleanuparr/blocklists`, copied into
  `config/cleanuparr/mediastack-blocklists/` at every `wire`): Sonarr and
  Radarr keep only video and subtitle files, Lidarr only audio, LazyLibrarian
  only books, comics and audiobooks (its list is set once on its own where
  the blocker was set up before it was). Everything
  else in a download is skipped — a program, a shortcut, an archive. A
  download with nothing left (a fake release: `Episode.mkv.lnk`) is removed
  from the client, blocklisted in its arr, and searched again. Only downloads
  in an arr's queue are checked: a torrent you add by hand is never touched,
  so a Windows program you grab yourself downloads whole. qBittorrent's own
  "excluded file names" stays off for the same reason — it applies to every
  torrent.
- **Its update check off** (it asked `cleanuparr-status.pages.dev` every ten
  minutes; the stack owns updates), once: turned back on in its settings, it
  stays on.
- **Notifications** to you (`ops`) through the hub, when the hub is on.
- **The portal's button** (above), while the portal runs.

## What stays yours

- The queue cleaner's settings: strikes, what counts as stalled or slow.
- The malware blocker, once on: its lists, schedule and other settings —
  changed in its UI, mediastack leaves them (it keeps its own lists' files
  current, used or not).
- Its other cleaners, as its makers ship them: mediastack turns on only the
  queue cleaner and the malware blocker.
- Connections you added yourself.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database, settings | `config/cleanuparr/` | yes |
| the malware blocker's lists | `config/cleanuparr/mediastack-blocklists/` (from the repo) | yes |
| its API key | `.env`, `CLEANUPARR_API_KEY` | yes (with `.env`) |

## Known gaps

- **A release packed in an archive** (`.rar`, `.zip`) is removed and searched
  again, never unpacked: the arrs cannot import from one, and archived
  "video" is a common disguise on public trackers. A private tracker whose
  releases come packed needs an unpacker (Unpackerr) — not in the stack
  ([docs/watchlist.md](../../docs/watchlist.md)).
- **A video type not on the list** (`.flv`, `.ogv`, a disc image) is skipped
  like a program would be: the download goes back to the search.
- **Its malware blocker runs every 5 seconds** (its makers' schedule), so
  while the download client cannot be reached — the tunnel restarting, an
  update — it logs a failure for every arr at each run: about 2,000 lines
  an hour. `doctor`'s log check then warns for a day after the outage (found
  live 2 Dec 2026: 1,340 failures, all inside the night's tunnel restarts).

- **Its username cannot follow `set-credentials arr`**: its API changes the
  password only.
- **Behind the portal, anyone it lets in signs in as its one account** — it
  has a single account, so there is no telling admins apart in it.

## Troubleshooting

- `./mediastack.sh wire cleanuparr` — says each connection it made, kept or
  could not.
- `./mediastack.sh logs cleanuparr` — what it struck and removed, and why.
