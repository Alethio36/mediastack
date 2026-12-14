# authentik — the portal and the gate

authentik is the portal: one login for every app. People join by invitation
at `portal.<your domain>`, sign in once, and the portal's dashboard shows them
the apps they may open — and Jellyfin, Audiobookshelf, Kavita and Navidrome
take that one login. It is also the **gate** in front of every admin tool: the
arrs, the download clients, Prowlarr and the rest ask the portal first, and
only admins get through.

It is the full account model; Wizarr is the simple one, and a stack has one or
the other. Passwords, email, the gate and its tiers, the portal's look: "In
depth", below; each app's own sign-in is on its page; the household's how-tos
(a device's own password, a phone app for the arrs) are in the README, "The
portal and the gate"; the design and its decisions are
[docs/design-access.md](../../docs/design-access.md).

## Turning it on

`configure` asks how people sign in; choose **authentik**. It needs Traefik and
a domain (it is reached through Traefik), and production certificates for the
apps that check it themselves (Kavita, Audiobookshelf).

It is four containers that go together — the portal, its worker, its LDAP
outpost (Jellyfin's sign-in, at `ldap.<domain>`, reachable from the stack
only) and its PostgreSQL — kept together in restore points and updates. Its
version is pinned (`2026.8`): a new one comes with a mediastack release that
checked it.

After enabling it, `./mediastack.sh wire` once: it waits for the portal's first
start, attaches the gate, adds the dashboard's cards and switches each app's
sign-in to the portal.

## Signing in

- **Its own admin** is `akadmin` (its password in `credentials`;
  `set-credentials portal` changes it). Keep it for when no one else can get in.
- **You**: make your own account with `invite`, then `access admin <you> on`.
- **The household**: `invite` (or `invite --email <address>`, with email set
  up). Everyone who joins is in `frontend`; admins in `admin`.

## Commands

The ones that touch the portal; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh invite                        # a sign-up link (--email: the portal sends it)
./mediastack.sh users                         # everyone, with their email and groups
./mediastack.sh access                        # who may open what: each app's tier, grants, admins
./mediastack.sh access admin sam on           # sam becomes an admin (off: no longer)
./mediastack.sh access tier navidrome admin   # an app for admins only (frontend: the household again)
./mediastack.sh access grant sam radarr       # one person, one app (revoke: taken back)
./mediastack.sh reset-password sam            # locked out: a single-use sign-in link, their throttle cleared
./mediastack.sh set-email sam sam@example.com # their email — Kavita follows
./mediastack.sh link-account sam              # their accounts from before the portal, history kept
./mediastack.sh signout sam                   # out of Jellyfin on every device
./mediastack.sh email test you@example.com    # the portal's email; passing turns on "Forgot password?"
./mediastack.sh brand accent '#E6701E'        # the portal's buttons and links
./mediastack.sh disable authentik             # every app's own login back, proven, before ports reopen
```

## What mediastack sets up

- **Its configuration as blueprints**: the sign-up flow (invitation only), the
  groups, an application per app with who may open it, the gate's providers,
  the LDAP outpost.
- **Every app's sign-in** through it (each OIDC app's client lives in its own
  folder, `wire/sign-in.authentik.yaml`, gathered into the portal's setup —
  docs/adding-a-service.md) — LDAP for Jellyfin, OIDC for
  Audiobookshelf, Kavita and Cleanuparr, the gate's header for Navidrome and
  the web panel — and each app's accounts kept in step with it every 15
  minutes (`people-sync`).
- **The gate**: every admin tool's address asks the portal first; their ports
  answer this host alone while it runs.
- **Avatars from people's initials**, not Gravatar (authentik's default
  sends each person's email, hashed, to Gravatar), once: Gravatar chosen in
  its settings stays.
- **Safety on its sign-in**: a show-password button; app passwords refused on
  its website, kept so when authentik re-applies its own setup (`doctor` fails if that changes); usernames the
  apps would confuse refused at sign-up.
- **The household's manual**: the dashboard's first card, **Getting
  started**, opens a page listing the household's own apps — each one's
  link and address, what it is for, and how to sign in — written by `wire`
  from the apps' own labels (`mediastack.guide`, `mediastack.guide.signin`).
  It follows what runs and each app's tier: an app made admins-only leaves
  it at the next `wire` (or at once, from `access tier`).
- **Its look**: the household's name, logo, icon, background and accent
  (`brand`).
- **Email**, optional ([docs/email.md](../../docs/email.md)).
- **Two alerts to ops**, through the notification hub: a Jellyfin sign-in
  locked for someone, and a change made in its admin screens — who added,
  changed or deleted what, from where, once per person and object every 10
  minutes. Informational: nothing is undone. Left out: mediastack's own calls
  (they say so), authentik's own work, people signing up, resetting a password
  or changing their own account, app passwords and sessions.

## In depth

### Joining, groups and admins

With authentik enabled, `portal.<domain>` is where your users join (by
invitation: `./mediastack.sh invite`, or `invite --email <address>` to have the
portal send it) and log in; its dashboard shows each person
the apps they may use. Two groups decide access: `frontend` (everyone who
joins) and `admin` (you — `wire authentik` puts akadmin there; make your own
account with `invite`, then `./mediastack.sh access admin <you> on`, and use
akadmin only when no one else can get in; `access admin <user> off` takes it
back and ends their portal sessions. authentik's own admin screens are a
separate choice: `access portal <you> on` (an admin only, asked first) — the
verbs cover people, invites, groups and resets without them; before Nov 2026
the groups were named
`media-users` and `admins` — an upgrade renames them in place, members and
access kept; a group changed by hand there ends nobody's session, so end the
person's sessions too: Directory → Users → the person → Sessions). Sign-up refuses a username the
apps would confuse: the stack's own accounts there (Audiobookshelf's root,
Jellyfin's local admin) and an existing person's name in a different case.
After enabling authentik, run `./mediastack.sh wire` once: it waits for the
portal's first start, attaches the gate, adds the admin cards to your dashboard
and switches Jellyfin's sign-in to the portal (doctor fails until it has).

### Passwords and lockouts

The sign-in page has a show-password button, so a mistyped password can be
seen before it is sent (`wire authentik` adds it once; switched off in
authentik's UI, it stays off). The portal's website takes only a person's
password, never an app password (Settings → Credentials → Tokens and App passwords):
authentik's own sign-in would let one in as its owner, so `wire authentik`
turns that off — and switches off authentik's own sign-in blueprint, which
put it back whenever authentik applied it (late at install, on an upgrade);
`doctor` fails if either comes back on
([docs/design-access.md](../../docs/design-access.md)). The cost: a later
authentik's changes to its default sign-in flow are not applied (that flow is
the stack's to keep; to take them, switch the blueprint on in Customization →
Blueprints, let authentik apply it, then `wire authentik` switches it off again
and takes app passwords back off the website). Jellyfin takes app
passwords only with `LDAP_APP_PASSWORDS=yes` (a full `configure` asks; off by
default): then a person can give each device — a TV, a phone — its own
password, up to a year, so the device never holds their real one, and
deleting it stops that device signing in again (how: the README, "A device's own
password"). Someone locked out — a forgotten
password, or too many wrong ones from the Jellyfin app — helps themselves
once email works: the sign-in page's **Forgot password?** emails them a link
(30 minutes, single use) to choose a new one, which clears their login
throttle and works in every app. The link shows only while the portal's email
settings have passed `email test`, so a portal without email never offers a
dead one. Without email, `./mediastack.sh reset-password <username>` clears
their login throttle and prints a single-use sign-in link to send them; they
set a new password in the portal's Settings.

### Email

Each person's email is their own: sign-up refuses one another account already
has, and nobody can change their own (apps such as Kavita know people by it).
An admin changes one with `./mediastack.sh set-email <user> <address>` —
Kavita's account follows, and an address someone else already has is warned
about first. `./mediastack.sh users` lists everyone with their email and
groups. The portal can also send email — optional, through any SMTP service
(a Gmail account with an app password is the simplest):
[docs/email.md](../../docs/email.md), then `./mediastack.sh email test <address>` —
a passed test turns on **Forgot password?** on the sign-in page.

### Moving an existing household onto the portal

Invite each person, and once
they have joined, `./mediastack.sh link-account <username>` ties their local
accounts to the portal one — same accounts, so watch history, reading and
listening progress and Seerr requests stay. You pick which local account is
theirs in each app (never guessed from a name or an email) and confirm a plan
that says what changes, including admin rights: those follow the portal's
`admin` group from then on, so put them there first to keep them. Jellyfin
and Kavita are done at once; Audiobookshelf's own API cannot link an account,
so for one sign-in it matches by username — only after checking no other
account could be claimed that way, and closed again as soon as they sign in
(or after 10 minutes). Their old passwords stop working in these apps.

### The gate

Every web interface declares who logs it in —
`mediastack.auth: gate` (behind the portal), `native` (its own login) or `open`.
A gated interface's domain address asks the portal first: not logged in → the
portal's login, then straight back; logged in but not in `admin` → refused.
Each gated app has a gate of its own — an authentik provider for its one
address, with its dashboard card saying who may open it (`admin` and
`app-<svc>` for a tool) — and the domain-wide gate stays behind them as the
catch-all: an address without a gate of its own admits `admin` only. `doctor`
fails a card of ours that has a gate but no rule (authentik would let everyone
signed in through it).

### Tiers and grants

Each app behind the gate is for the household (`frontend` — the
household and its admins; on the dashboard's Media shelf) or for admins only
(`admin`; with the tools). The tools start as `admin`, Navidrome, Jellyfin,
Kavita and Audiobookshelf as `frontend`; `./mediastack.sh access` lists them and `access tier <app>
frontend|admin` moves one. One person, one app: `access grant <user> <app>`
(and `access revoke`) — the `app-<svc>` group. A grant made by hand in
authentik's admin shows on that person's dashboard only once the person is
saved there (Directory → Users → the person → Edit, saved unchanged) or a day later;
`access grant` does that itself.

### What sits behind the gate

Gated: the panel, Apprise, every admin tool (the arrs, Prowlarr, Bazarr, the
download clients, LazyLibrarian, Cleanuparr, WatchState, Pi-hole, ErsatzTV) and
Traefik's dashboard. Navidrome sits behind a *household* gate: anyone in
`frontend` gets in, and the portal tells Navidrome who they are (it creates
them on their first visit); music apps use `/rest/` with a password each user
sets once in Navidrome's settings, taken back when their portal account goes
([services/navidrome/README.md](../navidrome/README.md)). Past the gate, the arrs, Prowlarr, Bazarr and
LazyLibrarian ask for no login of their own either — without the portal they
take the shared arr login again — and qBittorrent asks none of the people the
portal let in (it skips its login for Traefik's address alone; the arrs and
the script still sign in), and Pi-hole's page and API ask no password (it
reads it only at its start, so `up` applies the change; a Pi-hole phone app
then needs a device password like the arrs'), and Transmission asks nothing
of them either (Traefik adds its login past the gate; everything else still
signs in), and WatchState signs them in without its own login (it trusts
Traefik's address alone, read at its start, so `up` applies the change; its
account is still the way in without the portal). Cleanuparr signs in through
the portal itself: its login page gets a "Sign in with <portal title>" button
— one click, no password, about once a week per browser — and keeps its own
login (the arrs') for the script and for when the portal is off; `wire
cleanuparr` sets it up and `disable authentik` takes the button away first.
Deluge alone still asks its own password past the gate: its web
UI cannot turn it off (`credentials` shows it; docs/watchlist.md). The rest
follow tool by tool: docs/design-logins.md. The panel needs no login of its own past
the gate (its own admin is only the way in without the portal): it trusts the portal's identity headers, on a network only the edge
joins (`mediastack-panel`; docs/frontdoor.md). Every route past a gate strips the portal's
identity headers, and Navidrome trusts only Traefik's address — Traefik keeps
one fixed address on the stack network's fixed range (`MEDIASTACK_BACKEND_SUBNET`,
`MEDIASTACK_BACKEND_IP_RANGE`, `TRAEFIK_BACKEND_ADDRESS`; change them only if they clash with
your LAN — the first `up` after the change recreates the network once). Your
household apps appear on everyone's dashboard under Media.

### The portal's look

The portal takes the household's kit (`brand`): its sign-in page says
*Welcome to* your name (`PORTAL_TITLE`), and in `custom/branding/` your
`logo.png` sits above the sign-in card and on the dashboard, your `icon.png`
is the browser tab's icon and the "Start here" card's (mediastack's on that
card without yours), and your `background.png` (or `.jpg`) is behind
the sign-in card. `brand accent '#E6701E'` colours its buttons and links,
and the button in its emails (quote the `#`, or leave it out). Each app's card
on the dashboard shows the app's own icon — mediastack ships one for each
(`services/<service>/icon.png`; where they come from:
`services/NOTICE-icons.md`) — or yours: `brand app-icon jellyfin
<file.png>` puts it in `custom/branding/icons/`, and an app you added
yourself takes one the same way. Without a file of yours the portal keeps
authentik's own (and its emails their blue). `wire authentik` keeps it so;
`brand` applies a change at once. A logo, icon or colour you set in
authentik's own screens is yours: mediastack leaves it as it is. The emails
carry the name and the accent but no logo: an image in an email needs an
address the Internet can reach, and the portal is on your network only.

**The apps.** Jellyfin, whose own sign-in page everyone sees (the TV and
phone apps too), takes the accent in its web client (its custom CSS, between
two marker lines — CSS of your own there stays; the parts it draws in a fixed
blue — sliders, toggles, the loading ring — stay blue), your background
behind its sign-in form, and with the portal a line under that form: *Sign in
with your* name *account — the same username and password as the portal*. A
line you wrote in its dashboard stays. Its logo stays Jellyfin's: replacing
it would put the picture inside the CSS every page loads. Seerr and the web
panel take the household's name as their title (a title written in Seerr's
settings stays). Kavita, Audiobookshelf and Navidrome take none of it:
people reach them signed in through the portal, which carries the look.

## What stays yours

- Anything you do in its own admin screens that mediastack does not manage:
  your own applications, flows, policies — and a logo, icon or colour you set
  there, which `brand` then leaves alone. ops hears of each change (above);
  one to something mediastack owns may be set back by the next `wire` or an
  upgrade, and the nightly settings check says which.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (people, groups, applications, sessions) | `config/authentik/db/` (PostgreSQL) | yes — its four containers together |
| its media, email templates, certificates | `config/authentik/data/`, `templates/`, `certs/` | yes |
| its secrets (secret key, database, LDAP, OIDC clients) | `.env` | yes (with `.env`) |

## Known gaps

- **Some apps keep their own sessions** after someone loses access or signs
  out of the portal: Seerr until its session expires, Kavita until a tab
  reloads ([watchlist](../../docs/watchlist.md), "Ending a person's Seerr
  session", "Ending a person's Kavita session", "Signing out of the portal,
  in the apps' own sessions").
- **Navidrome's music apps** need a second password the portal never checks
  ([watchlist](../../docs/watchlist.md), "Navidrome LDAP").
- **Deluge** still asks its own password past the gate.
- **A Jellyfin sign-in takes several seconds**: the password is checked live,
  every time.
- **Staging certificates**: Kavita's and Audiobookshelf's portal sign-in need
  production ones.

## Troubleshooting

- `./mediastack.sh doctor` — the portal, its gate, every app's sign-in, cards
  without a rule.
- `./mediastack.sh wire authentik` — applies its configuration again.
- **Someone is locked out**: `reset-password <user>`; with email working, the
  sign-in page's **Forgot password?** lets them do it themselves.
- **A grant made in its admin screens does not show**: save the person there
  once, or use `access grant`, which does.
