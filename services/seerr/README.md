# Seerr — the request site

Seerr is where the household asks for things to watch: they search, request a
film or a show, and it goes to Radarr or Sonarr; when it arrives, they hear
about it. It knows what Jellyfin already has, so nobody asks twice.

It needs Jellyfin: people sign in to Seerr with their Jellyfin accounts.

## Turning it on

It is in the **standard** pick; otherwise:

```
./mediastack.sh enable seerr
```

Its addresses:

- `https://requests.<your domain>` with Traefik (rename: `traefik-setup --hosts`).
- `http://<host>:5055` on the LAN when the stack has no domain. With one,
  that port answers this host only (the script's way in) — people use the
  domain.

## Signing in

Seerr has no logins of its own: everyone signs in with their **Jellyfin**
account — with the portal, that is their portal username and password
(Jellyfin checks it). Its owner is the stack's Jellyfin admin. Seerr's own
email-and-password accounts — which neither the portal nor Jellyfin knows, a
door around both — are turned off by `wire`: their button wore the household's
name, so it read like the portal's (found by the restore drill, Dec 2026).
Turned back on in its settings, it stays on.

**Portal admins are Seerr admins** (they approve requests and manage its
users): its admin permission follows the portal's `admin` group — in
`wire`, every 15 minutes, and at once after `access admin`. An admin
Jellyfin already knows gets a Seerr account before their first visit,
already admin; one who opens Seerr before ever signing in to Jellyfin is
admin within 15 minutes. Its owner is never changed.

Seerr asks Jellyfin only at sign-in and keeps its own session: someone whose
Jellyfin access you take away cannot sign in to Seerr again, but a Seerr page
they already have open keeps working until its session expires — they can
still request there (not watch).

## Commands

The ones that touch Seerr; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status seerr                  # a deep view: state, health, version, address
./mediastack.sh logs seerr                    # its log, live (--no-follow: what is there now)
./mediastack.sh wire seerr                    # first run, or its arr servers checked again
./mediastack.sh wire seerr --verify           # what drifted, changing nothing
./mediastack.sh credentials seerr             # its API key, and what it is for
./mediastack.sh notify test ops               # a test to you — Seerr's own test included
./mediastack.sh update seerr                  # its newest image, after a restore point
./mediastack.sh rollback seerr                # an update broke it: the image and config it had before
./mediastack.sh restore --service seerr       # its config from the newest restore point
./mediastack.sh disable seerr                 # off; config and requests kept
```

## What mediastack sets up

On its **first run** — Seerr not yet set up — `wire seerr` does it all:

- Signs in as the stack's Jellyfin admin, which makes it Seerr's owner.
- Turns on every Jellyfin library.
- Adds a server entry for each Radarr and Sonarr — the base ones as the
  defaults, `radarr-4k` as the 4K default, any other instance (`sonarr-anime`)
  there but not default. Each asks for the TRaSH profile `configure` chose
  for that arr (or, with none, its first); an entry whose profile `trash-sync`
  has not made yet waits for it, and `trash-sync` adds it. Radarr searches for
  a film once it is released; shows get season folders.
- Its title: the household's name (`brand`).

**After that, Seerr is yours.** On every run `wire seerr` only adds the server
entry of an arr that has none (matched by name), and keeps each entry's
address and API key current — a VPN toggle or `rotate-secrets` does not break
requests. Disabling an arr saves its entry and takes it out; enabling it puts
it back as it was.

**No version check**, once: it asked GitHub for its latest release whenever
an admin's page loaded (the stack owns updates). Turned back on in its
settings, it stays on. Nor does npm, which starts it, ask for a newer npm
(`NPM_CONFIG_UPDATE_NOTIFIER=false`).

**Notifications**, on any run once the hub (Apprise) has somewhere to send:
requests, approvals, availability and issues go to it, each tagged with its
event, so the hub routes them — *media available* to the household (`users`),
the rest to you (`ops`); on Discord, as cards with the title's poster.

## What stays yours

- Everything in Seerr's settings once it is set up: who may request what,
  auto-approval, quotas, request limits, the server entries' other settings.
- Its notification agents other than mediastack's, and a template you wrote
  for that one (left as it is).
- Its title, once you change it.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (requests, people, settings) | `config/seerr/` | yes |
| its image cache | `cache/seerr/` | no — rebuilt |
| Seerr's API key (doctor, `notify test`) | `.env`, `SEERR_API_KEY` | yes (with `.env`) |

## Known gaps

- **An open Seerr session outlives losing Jellyfin**: Seerr has no way to turn
  a person off or end their session ([watchlist](../../docs/watchlist.md),
  "Ending a person's Seerr session").
- **Only requested media is announced**: a title an arr adds on its own (an
  import list, a manual add) reaches the household with no notice
  ([watchlist](../../docs/watchlist.md), "Announcing media that arrives outside
  Seerr").
- **No Lidarr**: Seerr requests films and shows only.
- **It takes no logo** from the household's look, only the name.

## Troubleshooting

- `./mediastack.sh doctor` — Seerr set up, and its stored API key opens it.
- `./mediastack.sh wire seerr` — says each arr it added, kept or skipped, and
  why.
- `./mediastack.sh logs seerr` — its own log.
- **A request is never sent**: the arr's entry may be waiting for
  `trash-sync` to make its profile (`wire seerr` says so) — run
  `./mediastack.sh trash-sync`.
- **Nobody hears about new media**: `./mediastack.sh notify` shows the
  household's stream; `notify test users` sends one through Seerr too.
