# authentik — the portal and the gate

authentik is the portal: one login for every app. People join by invitation
at `portal.<your domain>`, sign in once, and the portal's dashboard shows them
the apps they may open — and Jellyfin, Audiobookshelf, Kavita and Navidrome
take that one login. It is also the **gate** in front of every admin tool: the
arrs, the download clients, Prowlarr and the rest ask the portal first, and
only admins get through.

It is the full account model; Wizarr is the simple one, and a stack has one or
the other. The whole guide — joining, passwords, the gate and tiers, each app's
sign-in, device passwords, phone apps, the portal's look — is the README's
"The portal and the gate"; the design and its decisions are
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
- **Every app's sign-in** through it — LDAP for Jellyfin, OIDC for
  Audiobookshelf, Kavita and Cleanuparr, the gate's header for Navidrome and
  the web panel — and each app's accounts kept in step with it every 15
  minutes (`people-sync`).
- **The gate**: every admin tool's address asks the portal first; their ports
  answer this host alone while it runs.
- **Safety on its sign-in**: a show-password button; app passwords refused on
  its website (`doctor` fails if an upgrade turns that back on); usernames the
  apps would confuse refused at sign-up.
- **Its look**: the household's name, logo, icon, background and accent
  (`brand`).
- **Email**, optional ([docs/email.md](../../docs/email.md)).

## What stays yours

- Anything you do in its own admin screens that mediastack does not manage:
  your own applications, flows, policies — and a logo, icon or colour you set
  there, which `brand` then leaves alone.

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
