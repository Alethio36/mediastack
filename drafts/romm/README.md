# ROMM — the household's game library — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 23 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`9f37182`; ROMM `5.4.1` (the newest release then; `5.5.0-beta.1` out on
22 Nov), its `env.template` on `master` read that day; MariaDB `11.4`;
Valkey `8`. **Images are tags, not digests**: the workspace it was drafted
in could not reach the registries — `scripts/check-registries.sh` pins them
when it ships. Design: docs/roadmap.md "Services after the MVP" (ROMM) and
docs/watchlist.md "Games".

ROMM is a ROM library: metadata from IGDB and others, play in the browser
(EmulatorJS), saves and states kept per person, many platforms. A library,
never a downloader: the household brings the games.

## Done

- `compose.yml` — a shard of three, as authentik's: `romm` (primary),
  `romm-db` (MariaDB), `romm-cache` (Valkey). Its own UID, the media group;
  its data under `CONFIG_ROOT/romm/` (database, `assets/` — saves, states,
  uploads — and `config/`), covers in `CACHE_ROOT/romm` (fetched again if
  lost). The library is the kind's folder, `DATA_ROOT/media/games`, laid out
  as ROMM's *structure B*: `games/<platform>/roms/`, `games/<platform>/bios/`
  — the agreed `media/games/<platform>/` with its BIOS folder. Frontend,
  household tier, outside the VPN (metadata only), address `games.<domain>`,
  port 8099 on the host.
- Sign-in through the portal, set in its environment: OIDC on, auto-login,
  a first sign-in makes the account, the portal's `admin` group → ROMM's
  admin role, `frontend` (the household) → viewer; signing out of ROMM
  ends its portal session (RP-initiated logout). Its setup wizard off: wire
  makes the stack's own admin (below), so the first visitor cannot.
- `wire/sign-in.authentik.yaml` — the portal's side, as Kavita's: its OIDC
  provider, and **the `email_verified` mapping** the watchlist requires
  (ROMM refuses an unverified email, silently; authentik sends false unless
  it proved the address by mail). Asserted only because the portal's emails
  are its own to give — unique, refused at sign-up when taken (the rule
  since Oct 2026).
- `env.tsv` — its secrets (generated), its admin (as Kavita's), IGDB and
  ScreenScraper as wizard questions with *skip* (ROMM scans without any
  metadata source since 4.4; IGDB is a Twitch developer app's id and secret
  — yours, so `rotate-secrets` leaves them to you).
- `wire.tsv` — it wants a sign-in.
- Privacy, in its environment: no error reports (`SENTRY_DSN` empty);
  LaunchBox on (a download of its whole database — nothing of the library is
  sent); Hasheous and PlayMatch off, as ROMM ships them (below).

## To build (wire, `romm.sh`)

Not written: ROMM's API was not read closely enough to write it blind.
What it has to do, each against ROMM's source first:

1. **The stack's admin.** With the setup wizard off, nobody can make the
   first user from the page. wire makes `ROMM_ADMIN_USER` through ROMM's
   API on a fresh install (the wizard's own endpoint, or the CLI if ROMM has
   one), then signs in with it — the script's way in, and the household's
   with the portal down (as Kavita's password form).
2. **Its accounts follow the portal** (`mediastack.people: follow`): a person
   removed or disabled at the portal is disabled in ROMM (people-sync, as
   Kavita's) — ROMM's sessions end only when they expire, otherwise.
3. **The share's folders**: `games/` made by provision (a kind's folder);
   the platform folders are ROMM's (it makes them on upload). Whether
   ROMM, running as the shard's UID, writes uploads group-writable for the
   media group — to verify.
4. **doctor**: its heartbeat (`/api/heartbeat`), its database and cache
   healthy, the metadata sources configured or said absent.

## To verify when building

- That `user:` works: the image runs as its own user by default.
- That a first OIDC sign-in *makes* the account (`OIDC_ALLOW_REGISTRATION`)
  and does not only link one; the role mapping against the portal's groups
  (claim `groups`, from authentik's profile scope).
- The sign-out redirect URI ROMM sends to authentik (the provider allows
  `/` for now).
- `curl` in the image (the healthcheck), ROMM's log format (the errors
  label), the routes that mean someone is playing (the activity label).
- That a scan on a filesystem change sees changes on an NFS share (inotify
  does not cross NFS: a scheduled rescan may be needed instead —
  `ENABLE_SCHEDULED_RESCAN`).

## Open — to settle before shipping

- **PostgreSQL instead of MariaDB?** ROMM supports both
  (`ROMM_DB_DRIVER`). The stack already runs, pins and understands
  PostgreSQL 16 for authentik (arbitrary UID, health, error label, upgrade
  policy): one engine is one set of knowledge. *Recommended:
  PostgreSQL*, unless ROMM's PostgreSQL path proves less tested than its
  MariaDB one (its issues, at build time). The roadmap agreed MariaDB, so
  the draft keeps it until decided.
- **Hasheous and PlayMatch** identify a game by its file's hash at a third
  party — better matches, and every file's hash sent out. Off, as ROMM ships
  them; offered as a question, or left off?
- **Editors**: admins upload and edit, the household plays. A role between
  (someone who may upload but is not an admin) — a portal group of its own,
  or not now?
- **An intake folder** (`data/intake/games/`, the roadmap's "an intake folder
  for every kind"): uploads through ROMM's page are the way in until then.
- **Netplay and in-browser streaming** (ROMM 5): reachable from outside only
  as the page is; nothing extra exposed. Confirm nothing in ROMM 5 opens a
  port of its own.

## Shipping it — what changes outside this folder

- `docker-compose.yml` — its `compose.yml` in the include list
- `lib/networks.tsv` — the link `romm-db` (the shard's own: ROMM, its
  database and its cache, nothing else)
- `lib/kinds.tsv` — the kind `games` (setting `MEDIA_DIR_GAMES`, no
  download category, not a video library)
- `lib/env.schema.tsv`, `.env.example` — `MEDIA_DIR_GAMES`, `ROMM_UID`,
  `ROMM_PORT`, `ROMM_HOST`, `ROMM_UPDATE`; a schema bump and its migration
- **The shared `email_verified` mapping:** the matrix draft defines the
  same scope mapping; shipping either moves `mediastack-email-verified` into
  the portal's own blueprint, found by name from each app's sign-in file
- `services/authentik/rotate.sh` — `AUTHENTIK_ROMM_CLIENT_SECRET` beside
  Kavita's; `ROMM_AUTH_SECRET_KEY` and the database passwords in
  rotate-secrets (a database password: `ALTER USER` inside the stopped
  shard, as authentik's)
- `services/authentik/authentik.sh` — its client secret in the list that is
  checked at start (`AUTHENTIK_*_CLIENT_SECRET`)
- `set-email` — ROMM's account moves with the portal's email, as Kavita's
  (the watchlist: "ROMM's account move joins Kavita's")
- the icon, with its licence entry
- the matrix: a fixture that runs it (a shard: install, churn, a restore),
  the snapshot fixtures regenerated
- docs: its README (what it is for, how to make IGDB's Twitch app, where
  games go on the share, which platforms play in the browser)
