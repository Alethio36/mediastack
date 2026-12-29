# Audiobookshelf — audiobooks and podcasts

Audiobookshelf is where the household listens: audiobooks and podcasts, with
progress kept across devices, in the browser and in its own phone apps. It
downloads new podcast episodes by itself.

## Turning it on

```
./mediastack.sh enable audiobookshelf
```

Its addresses:

- `https://audiobooks.<your domain>` with Traefik (rename: `traefik-setup --hosts`).
- `http://<host>:13378` on the LAN when the stack has no domain. With one,
  that port answers this host only (the script's way in) — people use the
  domain.

It uses `data/media/audiobooks` and `data/media/podcasts` (`MEDIA_DIR_AUDIOBOOKS`,
`MEDIA_DIR_PODCASTS`). **Its libraries are
yours to add** (Settings → Libraries), pointing at `/audiobooks` and
`/podcasts`.

Audiobooks you already have: with LazyLibrarian, drop them in
`data/intake/books` and run its Import Books — it files them into
`data/media/audiobooks` ([its drop folder](../lazylibrarian/README.md#what-mediastack-sets-up)).
Without it, upload them in Audiobookshelf or copy them into
`data/media/audiobooks` yourself.

## Signing in

**The stack's root account** (`ABS_ADMIN_USER`, its password in `credentials`;
`set-credentials audiobookshelf` changes it): `wire audiobookshelf` makes it on
a fresh install — an unclaimed Audiobookshelf lets any visitor make its root.
Keep it: it is the way in when nothing else works. Its name is the stack's
username, which the portal refuses to anyone joining.

**Without the portal**, root makes people's accounts in Audiobookshelf
(Settings → Users).

**With the portal (authentik)**, people sign in with their portal account
(OIDC) — in the browser and in its phone app:

- Its login page goes straight to the portal (the app shows a "Log in with
  <portal name>" button). Root signs in past it at
  `https://audiobooks.<domain>/audiobookshelf/login?autoLaunch=0` (in
  `credentials`).
- Their account is made on their first sign-in, never matched to an existing
  one — a username match would let someone who signs up under root's name
  sign in as root. Its role comes from the portal at every sign-in (admin
  for the portal's `admin` group, user for everyone else), so an admin is
  one from their first visit; between sign-ins the 15-minute sync keeps it
  in step. A guest you set in Audiobookshelf is a user again at their next
  sign-in: the portal decides.
- What they can do: listen and download. A household account cannot change,
  delete or upload anything — Audiobookshelf checks on every request.
- **Who may**: the same rule as Jellyfin (`access tier audiobookshelf`,
  `access grant`). Losing it turns their account off — and Audiobookshelf
  checks on every request, so even an open tab ends at its next click — at
  once from `access`, within 15 minutes otherwise; getting it back turns it
  on again (only if the stack turned it off). A person deleted from the
  portal is renamed `removed-<name>-<date>`, so someone joining later under
  that name can register.
- Existing local accounts keep their progress when tied to the portal's:
  `link-account <user>` (they sign in once, within 10 minutes).
- It needs production certificates: with staging ones its portal sign-in
  fails.

## Commands

The ones that touch Audiobookshelf; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status audiobookshelf             # a deep view: state, health, version, address
./mediastack.sh logs audiobookshelf               # its log, live (--no-follow: what is there now)
./mediastack.sh wire audiobookshelf               # its root, its portal sign-in and people, checked again
./mediastack.sh credentials audiobookshelf        # root, and where it signs in
./mediastack.sh set-credentials audiobookshelf    # a new root password — every root session ends
./mediastack.sh vpn audiobookshelf on             # its podcast downloads through the VPN (off: outside again)
./mediastack.sh update audiobookshelf             # its newest image, after a restore point
./mediastack.sh rollback audiobookshelf           # an update broke it: the image and config it had before
./mediastack.sh restore --service audiobookshelf  # its config from the newest restore point
./mediastack.sh disable audiobookshelf            # off; config and progress kept
```

With the portal:

```
./mediastack.sh access tier audiobookshelf admin  # admins only (frontend: the household again)
./mediastack.sh access grant sam audiobookshelf   # one person, whatever its tier (revoke: taken back)
./mediastack.sh link-account sam                  # tie their old account to their portal one
```

## What mediastack sets up

- **Its root**, the stack's own, on a fresh install.
- **The portal's sign-in** (above), checked on every `wire`: Audiobookshelf
  can answer "saved" while skipping a value, so each one is read back.
- **Root is never a portal identity.** Should root ever be linked to a portal
  sign-in, `wire` unlinks it and changes root's password, which ends every
  root session, and says so loudly — someone may have signed in as root.
- **Its people** kept in step with the portal: who may sign in, and admin
  rights, every 15 minutes and at once after an `access` command on it.
- **Its notifications to the hub** (with the `apprise` profile): its Apprise
  address the hub's, and an entry per event — a podcast episode downloaded to
  the household; a failed backup, a feed failing or turned off to ops. It has
  no event for a book added. An Apprise address of yours stays, and with it
  mediastack's entries. `notify test` sends its own test event through the
  hub, to ops ("Test Notification on Abs …"): an entry of mediastack's for it.
  It reaches the hub on a network of their own (`notify`) and nothing else of
  the tools behind the portal; the hub behind the VPN is out of its reach.
- **Outside the VPN** by default; `vpn audiobookshelf on` moves it in, so
  podcast downloads use the tunnel.

## What stays yours

- **Libraries**: making them, their settings and folders, who has which.
- Podcast subscriptions and their download schedule.
- Metadata, covers and collections.
- Guest accounts, and any account not tied to the portal.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (accounts, libraries, progress), settings | `config/audiobookshelf/` | yes |
| covers, metadata, its cache | `cache/audiobookshelf/` | no — rebuilt |
| the audiobooks and podcasts | `data/media/audiobooks/`, `podcasts/` — it writes there (podcast episodes, admins' uploads) | no — the data tree |
| who the stack turned off (so only they are turned on again) | `local/audiobookshelf-people` | no |

## Known gaps

- **A password change is the only way to end someone's sessions** in
  Audiobookshelf, and a page already open keeps working up to an hour after
  it — this applies to root's rotation.
- **No portal sign-in with staging certificates.**
- **Linking an existing account** needs the person to sign in within a
  10-minute window: Audiobookshelf's API cannot link an account itself.

## Troubleshooting

- `./mediastack.sh wire audiobookshelf` — checks root signs in, its sign-in
  settings, and that root is linked to nobody.
- `./mediastack.sh logs audiobookshelf` — its own log.
- **Someone signs in to an empty Audiobookshelf**: no library is set up yet,
  or none is shared with them (Settings → Users).
- **Set up by hand before mediastack**: `wire` says so and how to hand it over
  — its root login into `.env`, or start it fresh.
