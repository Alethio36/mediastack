# Navidrome — the music server

Navidrome plays the music Lidarr collects: in the browser, and in any
Subsonic app — phone, desktop, car stereo. It is a real music player where
Jellyfin's music is an afterthought. It serves; Lidarr owns the files.

## Turning it on

```
./mediastack.sh enable navidrome
```

Its addresses:

- `https://music.<your domain>` with Traefik (rename: `traefik-setup --hosts`).
- `http://<host>:4533` on the LAN when the stack has no domain. With one, or
  while the portal guards it, that port answers this host only (the script's
  way in) — people use the domain.

It reads `data/media/music` (`MEDIA_DIR_MUSIC`, the folder Lidarr files
into) read-only and scans it every hour.

## Signing in

**The stack's admin** (`NAVIDROME_ADMIN_USER`, its password in `credentials`;
`set-credentials navidrome` changes it): `wire navidrome` makes it on a fresh
install, before anyone else can claim Navidrome. Keep it — it is the way in
when nothing else works.

**Without the portal**, that admin adds people in Navidrome (Settings → Users).

**With the portal (authentik)**, nobody makes accounts:

- Navidrome sits behind the portal's *household* gate: everyone in `frontend`
  (and the admins) gets in, and the portal tells Navidrome who they are — it
  makes their account on their first visit. Admin rights follow the portal's
  `admin` group; an admin's account is made ahead of their first visit,
  already admin (with a password nobody chose: they set their own in
  Navidrome for their music apps, as everyone does). `access tier navidrome
  admin` makes it admins-only.
- **Music apps** cannot sign in through the portal (they speak the Subsonic
  API, `/rest/`, which skips the gate). Each person sets a password for them
  once, in Navidrome's own change-password form; the current-password field
  stays blank — nobody ever chose the first one.
- **Taking it away** — `access`, or their portal account turned off or
  deleted — replaces that password with a random one and removes admin
  rights: at once from `access`, within 15 minutes otherwise (`people-sync`).
  Their music and history stay; allowed again, they set a new password. A
  person deleted from the portal is also renamed `removed-<name>-<date>`, so
  someone who later signs up under that name starts fresh.
- An account made before the portal, or by hand, is never touched.

## Commands

The ones that touch Navidrome; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status navidrome              # a deep view: state, health, version, address
./mediastack.sh logs navidrome                # its log, live (--no-follow: what is there now)
./mediastack.sh wire navidrome                # its admin checked (made on a fresh install), people in step
./mediastack.sh credentials navidrome         # the stack's admin, and what it is for
./mediastack.sh set-credentials navidrome     # a new password for the stack's admin
./mediastack.sh update navidrome              # its newest image, after a restore point
./mediastack.sh rollback navidrome            # an update broke it: the image and config it had before
./mediastack.sh restore --service navidrome   # its config from the newest restore point
./mediastack.sh disable navidrome             # off; config and history kept
```

With the portal:

```
./mediastack.sh access tier navidrome admin   # admins only (frontend: the household again)
./mediastack.sh access grant sam navidrome    # one person, whatever its tier (revoke: taken back)
./mediastack.sh people-sync                   # what the 15-minute run does, now
```

## What mediastack sets up

- **Its admin**, the stack's own, while Navidrome has no account yet.
- **Telemetry off**: its daily usage report to Navidrome's makers is never
  sent.
- **No pictures from navidrome.org** behind its login page: it fetched their
  list at every start. Its theme's own colour shows instead (people sign in
  through the portal anyway); a picture of yours: `ND_UILOGINBACKGROUNDURL`
  in `custom/override.yml`.
- **The portal's sign-in** (above): the header naming the person is believed
  only from Traefik's address, and only while the portal runs; every route
  past the gate strips it, so nobody can send it themselves. Public shares
  (`/share/`) and music apps (`/rest/`) skip the gate.
- **Its people** kept in step with the portal (above), every 15 minutes and at
  once after an `access` command on Navidrome.
- A session lasts a day; the library is re-scanned every hour.

## What stays yours

- Everything in Navidrome's settings: players, transcoding, playlists,
  shares, scrobbling (Last.fm, ListenBrainz).
- People's own settings and passwords.
- Accounts not tied to the portal.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (accounts, plays, playlists, ratings), its settings | `config/navidrome/` | yes |
| the music | `data/media/music/`, read-only to it | no — the data tree |
| who the stack turned off (so only they are turned on again) | `local/navidrome-people` | no |

## Known gaps

- **Music apps need a second password**, set in Navidrome, that the portal
  never checks — Navidrome has no directory sign-in yet. Hence the take-back
  above: losing Navidrome replaces that password
  ([watchlist](../../docs/watchlist.md), "Navidrome LDAP").
- **Navidrome has no "disabled" state**: someone taken off keeps their
  account, with a password nobody knows, rather than a switched-off one.
- **An account made between two syncs, for someone gone from the portal
  before the next, stays.** Navidrome makes an account at a person's first
  visit and knows it is a portal person's at the next sync; gone from the
  portal before then (invited and deleted within 15 minutes, or a portal put
  back to an older point), people-sync cannot tell it from one made by hand
  and leaves it ("not tied to a portal account"). It cannot be opened — its
  pages are the portal's, and no music-app password was ever set — so
  removing it by hand (Settings → Users) is tidy, not urgent. Found by the
  restore drill, Dec 2026.
- **An install from before the stack made its admin** has its first visitor
  as admin; `wire navidrome` says how to add the stack's.

## Troubleshooting

- `./mediastack.sh wire navidrome` — checks the stack's admin signs in, and
  says how to add it if Navidrome was claimed by hand.
- `./mediastack.sh logs navidrome` — its own log.
- **A music app is refused**: the person has not set their Navidrome password
  yet, or lost Navidrome (it was replaced) — they set a new one in Navidrome.
- **New music does not show**: the scan runs hourly; or start one in
  Navidrome (the scan button).
