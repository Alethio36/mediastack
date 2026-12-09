# Kavita — the reading server

Kavita is where the household reads: ebooks, comics and manga in one modern
reader, with OPDS for reading apps and Kobo/KOReader progress sync.

## Turning it on

```
./mediastack.sh enable kavita
```

Its addresses:

- `https://books.<your domain>` with Traefik (rename: `traefik-setup --hosts`).
- `http://<host>:5000` on the LAN when the stack has no domain. With one,
  that port answers this host only (the script's way in) — people use the
  domain.

It reads `data/media/books`, `comics` and `manga` (`MEDIA_DIR_BOOKS`,
`_COMICS`, `_MANGA`), read-only. **Its libraries
are yours to add** (Kavita → Settings → Libraries), pointing at `/books`,
`/comics` and `/manga`.

Ebooks you already have: with LazyLibrarian, drop them in `data/intake/books`
and run its Import Books — it files them into `data/media/books`
([its drop folder](../lazylibrarian/README.md#what-mediastack-sets-up)).
Without it, copy them into `data/media/books` yourself.

## Signing in

**The stack's admin** (`KAVITA_ADMIN_USER`, its password in `credentials`;
`set-credentials kavita` changes it): `wire kavita` makes it on a fresh
install — an unclaimed Kavita lets any visitor make its admin. Its email is
one nobody can sign up with (Kavita matches a portal sign-in by email); an
admin made by hand with a real address gets a warning from `wire`. Keep it:
it is the way in when nothing else works.

**Without the portal**, that admin makes people's accounts in Kavita
(Settings → Users).

**With the portal (authentik)**, people sign in with their portal account
(OIDC):

- Kavita's login page goes straight to the portal; its card on the portal's
  dashboard opens that sign-in (`/oidc/login`) and lands them inside. Its
  bare address works too, after an "unauthorized" notice and its login page.
  The stack's admin signs in past it at
  `https://books.<domain>/login?skipAutoLogin=true` (in `credentials`).
- Their account is made on their first sign-in, with every library that
  exists then and the roles to read, download and bookmark. A library added
  later reaches existing people only when you grant it (Settings → Users) —
  `doctor` lists who lacks one; restrictions you set there stay.
- Kavita's `Admin` role — libraries, settings, people — follows the portal's
  `admin` group; the household never gets it. A portal admin with an email
  gets their account before their first visit, already admin: invited ahead
  under their portal name (Kavita links a portal sign-in by email), its
  invite link ended at once by a password nobody holds — Kavita writes that
  link to its log, and the link would otherwise let its holder set the
  admin's password. An admin without an email in the portal is admin within
  15 minutes of their first visit. Its libraries are mounted
  read-only, so nobody can change or delete a book from Kavita.
- **Who may**: the same rule as Jellyfin (`access tier kavita`, `access
  grant`). Losing it takes their `Login` role away — at once from `access`,
  within 15 minutes otherwise; getting it back gives it back (only if the
  stack took it). A person deleted from the portal is renamed
  `removed-<name>-<date>`, with an email nobody can sign up with, so a
  newcomer with their name or email starts fresh. Someone you shut out
  yourself in Kavita stays out.
- Each person's email is their own: `set-email` changes it on the portal and
  in Kavita together.
- Existing local accounts keep their reading progress when tied to the
  portal's: `link-account <user>`.
- It needs production certificates: Kavita refuses the staging one, so its
  portal sign-in waits until `traefik-setup --certs` (wire says so).

## Commands

The ones that touch Kavita; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status kavita                 # a deep view: state, health, version, address
./mediastack.sh logs kavita                   # its log, live (--no-follow: what is there now)
./mediastack.sh wire kavita                   # its admin, its portal sign-in and people, checked again
./mediastack.sh credentials kavita            # the stack's admin, and where it signs in
./mediastack.sh set-credentials kavita        # a new password for the stack's admin
./mediastack.sh update kavita                 # its newest image, after a restore point
./mediastack.sh rollback kavita               # an update broke it: the image and config it had before
./mediastack.sh restore --service kavita      # its config from the newest restore point
./mediastack.sh disable kavita                # off; config and reading progress kept
```

With the portal:

```
./mediastack.sh access tier kavita admin      # admins only (frontend: the household again)
./mediastack.sh access grant sam kavita       # one person, whatever its tier (revoke: taken back)
./mediastack.sh set-email sam sam@example.com # their email, on the portal and in Kavita
./mediastack.sh link-account sam              # tie their old Kavita account to their portal one
```

## What mediastack sets up

- **Its admin**, the stack's own, on a fresh install.
- **Usage stats off**: its daily anonymous report to Kavita's makers. Turned
  back on in its UI, they stay on.
- **The portal's sign-in** (above), with one Kavita restart when it is first
  set up — the household is told first.
- **Its people** kept in step with the portal: who may sign in, admin
  rights, and accounts made ahead for admins — every 15 minutes and at once
  after an `access` command on Kavita.

## What stays yours

- **Libraries**: making them, their settings, and who has which.
- Restrictions, age ratings and roles you set on a person.
- Reading settings, collections, reading lists.
- Usage stats, once you turn them back on.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (accounts, libraries, progress), settings, covers | `config/kavita/` | yes |
| the books, comics and manga | `data/media/books/`, `comics/`, `manga/` — read-only to it | no — the data tree |
| who the stack took Login from (so only they get it back) | `local/kavita-people` | no |

## Known gaps

- **An open tab keeps reading** after someone loses Kavita, until it is
  reloaded: Kavita checks no role while a page runs, and an admin cannot end
  someone else's session ([watchlist](../../docs/watchlist.md), "Ending a
  person's Kavita session"). Signing out of the portal does sign that
  browser out of Kavita.
- **A demoted admin keeps admin rights** in a tab they already have open,
  until it reloads.
- **A library added later** is not given to existing people by itself —
  `doctor` names who lacks one; granting it is yours (it may be on purpose).
- **Staging certificates**: no portal sign-in until production ones.

## Troubleshooting

- `./mediastack.sh doctor` — Kavita claimed, the stack's admin signs in, and
  who among the portal's people lacks a library.
- `./mediastack.sh wire kavita` — sets it all again, and says what it could
  not (a staging certificate, a hand-made admin).
- `./mediastack.sh logs kavita` — its own log.
- **The portal button is missing** after setting up: its sign-in starts with
  Kavita; `wire kavita` restarts it once and checks. Still missing:
  `./mediastack.sh logs kavita --no-follow | grep -i openid`.
- **Someone signs in to an empty Kavita**: no library existed when they
  joined, or none is granted — Settings → Users.
