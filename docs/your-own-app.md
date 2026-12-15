# Adding your own app

mediastack ships the apps most households want. Anything else — a recipe
manager, a photo library, a comics reader the stack does not carry — you add
with one command:

```
./mediastack.sh new-service <name>                    # it asks, one question at a time
./mediastack.sh new-service <name> --from <file>      # from the compose example in the app's docs
./mediastack.sh new-service <name> --answers <file>   # unattended, from a file of answers
```

It writes a folder, `custom/services/<name>/`, enables the app and starts
it. From then on the app is part of the stack: it sits behind the portal,
its card is on the portal, it is backed up, updated, watched by `doctor`,
and `vpn <name> on|off` works for it like for any other.

The technical reference (every label, what it does) is
[adding-a-service.md](adding-a-service.md). This page is the plain version.

## Before you start

Have these at hand — a few minutes with the app's own documentation:

1. **The app's install page.** Most apps show a *compose example* (a block
   starting with `services:`). Save it as a file: that is what `--from`
   reads. No example? The questions work without one.
2. **The port it listens on** — in the example's `ports:` line, the number
   after the colon (`8080:80` → `80`).
3. **Whether it takes `PUID` and `PGID`.** linuxserver.io and hotio images
   do; the example shows them in its `environment:`.
4. **Whether it can trust a reverse proxy for sign-in.** Look in its docs
   for "reverse proxy authentication", "header authentication", "trusted
   header" or `Remote-User`. Then nobody types a second password.
5. **Its folders.** Any folder of yours it needs must exist *before* you
   start (see *Preparing folders*). The stack never creates one for you.
6. **Who will use it:** the household, only admins, or nobody directly (a
   helper another app talks to).
7. **Its passwords and keys.** You do not need to invent any: press Enter
   and the stack generates one. `./mediastack.sh credentials <name>` shows
   them later.

## Preparing folders

The stack's own folders (config, media, downloads) are already there. A
folder *of yours* — scans, photos, a second drive — needs three things:

- **It exists, and its drive is mounted at boot.** A share from a NAS:
  `./mediastack.sh add-mount` sets it up so it comes back after a reboot. A
  local disk: an `/etc/fstab` line (your distribution's guide covers it).
  Why it matters: if the drive is missing and Docker is asked to mount the
  folder, Docker *creates an empty one on your system disk* and the app
  fills that instead. So `new-service` refuses a folder that is not there,
  and a folder on a drive or share of its own is marked: `up` will not
  start the app without it, and the 5-minute check stops the app if it
  disappears.
- **The app can read it** (and write, if you said it writes). Files the app
  shares with others belong to the `mediacenter` group:
  `sudo chgrp -R mediacenter /srv/scans && sudo chmod -R g+rwX /srv/scans`.
- **It is not a system folder** (`/etc`, `/boot`, `/root`, Docker's own…)
  and not one of the stack's (use the question for that instead). Both are
  refused.

Never put the stack's **config** folder on a network share: apps keep
databases there, and databases corrupt over NFS and SMB. `new-service` and
`doctor` both say so if it is.

## The questions, in order

| Question | What to answer |
|---|---|
| Docker image | `repository:tag` from the docs, e.g. `lscr.io/linuxserver/mealie:latest` |
| Description | one line for status and the portal |
| Who opens it | `household` (a card on the Media shelf), `admins` (with the Admin tools), `nobody` (no address) |
| Port | the port *inside* the container (item 2 above) |
| How sign-in works | see *Which sign-in do I pick?* |
| VPN | yes for apps that *fetch* things (downloaders, indexers); no for apps that *serve* you |
| Other ports | extra ports it needs, each with its protocol: `7359/udp 6881/tcp` |
| Folders | config, cache, transcode, kinds of media, all media, the data root, downloads, folders of yours, Docker's socket |
| Its user | `puid` (it takes PUID/PGID), `user` (official images, most others), `none` (it insists on root) |
| Its user's id | Enter: the next free number from 13000 up, checked against the host |
| Variables | any setting the docs ask for; a password-like name is a secret, generated if you press Enter |
| Extras | an icon, its line on the portal's Getting started page, what an error looks like in its log |

With `--from`, most of these are read from the example, and you are asked
only what it does not say.

## Which sign-in do I pick?

Answer these about the app, in order:

1. **Does its documentation mention reverse-proxy or header
   authentication?** → `header`. You sign in once, at the portal; the app
   is told who you are. Turn the setting on in the app (its README names
   the header).
2. **Does it have no login at all?** → `portal`. The portal is its login;
   its port on the LAN closes, so nothing reaches it except through the
   portal.
3. **Does it have exactly one fixed account** (a username and password set
   in a config file, the same for everyone)? → `login`. The stack stores
   it and signs in for you, past the portal.
4. **Otherwise** (its own users and logins) → `own`, the default. The
   portal first, then the app's own login page.

All four keep the portal in front: nobody reaches the app's page from the
internet without signing in to the portal first.

*One limit of `header`:* the app trusts the header from anyone who reaches
it. The stack closes its LAN port and strips a forged header at the door,
but another container on the same side of the stack could still talk to it
directly. Keep header sign-in for apps you would trust on that side.

## Ports, and why one may not reach the internet

Its web page needs no port of yours: it gets an address
(`https://<name>.<your domain>`). *Other* ports — a discovery port, a
game server, a BitTorrent port — open on your LAN, and the internet
reaches them only through your router. **Behind the VPN, only its TCP
ports open:** the VPN container sends a UDP answer into the tunnel (that
is what keeps your address from leaking), so a device on your LAN would
never hear back. An app whose UDP ports matter (discovery, DLNA) stays off
the VPN. A port already in use by
another app is refused; map it to another host port with `host:port/proto`
(`1901:1900/udp`).

## Five examples

**A comics reader with its own login** (questions):
household, `own`, no VPN, config at `/config`, `comics:/comics:ro`, `puid`.

**Calibre-Web from its docs, signed in by a header:**
save its compose example as `calibre-web.yml`, then
`./mediastack.sh new-service calibre-web --from calibre-web.yml`;
answer household, `header`, `books:/books` for its library; in
Calibre-Web, turn on *Allow reverse proxy authentication* with the header
`Remote-User`.

**An app with a database** (two containers in its example): `--from`
keeps the database as a member of the app — named `<app>-db`, its data in
the app's config folder, backed up and updated with it. The example's
placeholder passwords (`changeme`) are replaced by one generated secret,
shared by the app and its database.

**A downloader behind the VPN:** VPN yes, `downloads books` (its own folder
under `torrent/`), `data` if it moves files into the library itself.

**A refused one:** an example with `network_mode: host` is refused,
nothing written — host networking would bypass the stack's networks, the
VPN and the portal. Publish its ports instead (`ports:`), or ask on the
app's tracker whether it can run without it.

## An answers file

`--answers FILE` runs without questions — for a second machine, or to keep
the decisions in a file. One `key=value` a line, `#` comments. A key left
out takes its question's default, and the run says so; a question without a
default stops and names the key. The file must be yours alone (`chmod 600`),
as configure's is: it can hold a login's password or an app's secret, and
one others can read is refused before anything is written.

```
image=lscr.io/linuxserver/mealie:latest
desc=recipes for the household
audience=household
port=9000
signin=own
vpn=no
ports=
config=yes
config_target=/app/data
kinds=
folders=
identity=puid
SETTING.BASE_URL=https://mealie.example.com
extras=no
```

The keys: `image`, `desc`, `audience`, `port`, `signin`, `header`,
`login_user`, `login_password`, `vpn`, `ports`, `config`, `config_target`,
`cache`, `cache_target`, `transcode`, `transcode_target`, `kinds`,
`media`, `data`, `data_kinds`, `downloads`, `downloads_target`,
`folders`, `socket`, `socket_sure`, `identity`, `uid`, `extras`, `icon`,
`guide`, `guide_signin`, `errors`, `start`, `host_port`,
`image_unverified`; a variable the app needs: `SETTING.<NAME>=value`.
With `--from`: `primary`, `web_port`, `VOLUME.<target>=config|cache|transcode|kind <kind>|media|data|downloads <folder>|folder <host path>|sub|skip`,
`KEEP.<container>.<field>=yes|no`, `IMAGE.<container>`.

## Joining the stack's connections

The stack connects its own apps to each other: the arrs to the download
client, apps to the portal's sign-in, alerts to the notification hub. A
service of yours can join some of those connections too, by a file in its
folder: `custom/services/<name>/wire.tsv` (`new-service` writes one, with
nothing joined yet). Tab-separated, a word and its value on each line:

```
format	1
want	sign-in
```

- `format 1` — always the first line.
- `want <connection>` / `need <connection>` — it uses one; `need` means it
  cannot work without it.
- `offer <connection>` — it provides one to the stack's apps.
- `after <service>` — its turn in `wire` comes after that service's.

The connections are listed in [adding-a-service.md](adding-a-service.md#what-it-relates-to-wiretsv).
A service of yours can join only where the code that connects lives on the
stack's side — mediastack has no code for your app's own API:

- **Sign-in through the portal (`want sign-in`)**, for an app that speaks
  OIDC (its docs say "OpenID Connect", "OIDC" or "SSO"). Beside `wire.tsv`,
  `wire/sign-in.authentik.yaml`: the portal's side of it, as entries of an
  authentik blueprint. The stack's own apps ship the same file (Kavita's,
  `services/kavita/wire/sign-in.authentik.yaml`, is a good model).
- **A download client of yours (`offer download-client`)**: beside
  `wire.tsv`, one `provides/download-client.<app>.json` for each app that
  uses one (`arr`, `prowlarr`, `cleanuparr`, `lazylibrarian`), shaped like
  qBittorrent's (`services/qbittorrent/provides/`). The stack uses yours
  when `DOWNLOAD_CLIENT` names it.

A line asking for anything else — a connection made by calling your app's
API — is said and left out.

### A worked example: an app behind the portal by OIDC

Say the app is `recipes`, and its docs ask for an issuer URL, a client id,
a client secret and a redirect URL `https://<its address>/oauth/callback`.

1. Its client secret, as a setting of its own — a line in
   `custom/services/recipes/env.tsv`:
   ```
   RECIPES_OIDC_SECRET	secret	ok	script	-	-	its client secret at the portal
   ```
   and its value in `.env` — a long random one:
   `echo "RECIPES_OIDC_SECRET=$(openssl rand -hex 24)" >> .env`.
2. `custom/services/recipes/wire.tsv`: `format 1`, then `want sign-in`.
3. `custom/services/recipes/wire/sign-in.authentik.yaml` — a provider and
   an application, every name carrying `recipes`:
   ```yaml
     - model: authentik_providers_oauth2.oauth2provider
       id: provider-recipes
       identifiers:
         name: recipes-oidc
       attrs:
         client_type: confidential
         client_id: recipes
         client_secret: "{{env.RECIPES_OIDC_SECRET}}"
         authorization_flow: !Find [authentik_flows.flow, [slug, default-provider-authorization-implicit-consent]]
         invalidation_flow: !Find [authentik_flows.flow, [slug, default-provider-invalidation-flow]]
         signing_key: !Find [authentik_crypto.certificatekeypair, [name, authentik Self-signed Certificate]]
         redirect_uris:
           - matching_mode: strict
             url: "{{self.url}}/oauth/callback"
         property_mappings:
           - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-openid]]
           - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-email]]
           - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-profile]]
     - model: authentik_core.application
       id: app-recipes
       identifiers:
         slug: recipes-signin
       attrs:
         name: Recipes (sign-in)
         provider: !KeyOf provider-recipes
         meta_launch_url: blank://blank
         policy_engine_mode: any
     - model: authentik_policies.policybinding
       identifiers:
         target: !KeyOf app-recipes
         group: !Find [authentik_core.group, [name, frontend]]
         order: 0
   ```
   `blank://blank` keeps it off the portal's shelf: the app's own card is
   already there. The binding lets the household in (`admin` instead: the
   admins only). A reference to something of the portal's is `!Find`, by
   its name — `!KeyOf` reaches only entries of this same file.
   `{{self.url}}` becomes the app's own address, `{{env.NAME}}` a setting
   of its `env.tsv`.
4. `./mediastack.sh wire authentik` — it checks the file, writes it as a
   blueprint of its own and says when the portal has applied it.
5. In the app: issuer `https://portal.<your domain>/application/o/recipes-signin/`,
   client id `recipes`, the secret from step 1
   (`./mediastack.sh credentials recipes` shows it).

### Best effort, and what that means

- **Checked before it is applied.** A sign-in file is refused, named, when
  it has no entries, reads authentik's own environment or files (`!Env`,
  `!File` — use `{{env.NAME}}` from your `env.tsv`), or makes or takes over
  anything whose name (`identifiers`, `client_id`, `slug`) does not carry
  your service's name. A download-client file is refused when it is not
  JSON, or uses a placeholder that does not exist (`{self.host}`,
  `{self.port}`, `{self.addr}`, `{env.NAME}` are the ones).
- **It breaks alone.** Your app's sign-in is a blueprint of its own
  (`own-<name>.yaml`): if authentik refuses it, everyone still signs in to
  everything else. A file refused or failed is said by `wire`; it is never
  `wire`'s failure.
- **Said once.** The first time it joins, `wire` says so; `doctor` lists
  what each service of yours joins.
- **Not tested by the stack.** The stack's own connections are run through
  every configuration before a release; yours are not — check it by hand
  after an update.

## Afterwards

- **Change it:** edit `custom/services/<name>/compose.yml` (or its
  settings in `.env`), then `./mediastack.sh up`.
- **Its secrets:** `./mediastack.sh credentials <name>`.
- **It won't start:** `./mediastack.sh logs <name>`; `./mediastack.sh doctor`
  checks its labels, its user, its health.
- **Remove it:** `./mediastack.sh disable <name>`, then delete its folder.
  Its config folder and its settings in `.env` stay until you remove them.

## Sharing it with everyone

A service that works well for you could ship with mediastack. Open an
issue with the *Submit a service* template on the project's GitHub page and
paste your `custom/services/<name>/` files (never `.env`): the maintainer
turns it into a shipped service.
