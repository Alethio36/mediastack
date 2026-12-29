# Mediastack

A self-hosted media server stack — VPN-isolated downloading, the *arr suite,
Jellyfin, a request site, optional HTTPS names and a sign-in portal — managed
by one script that installs, configures, wires, updates, backs up, and
diagnoses the whole thing.

Built to work for anyone: every setting has a sane default, every wizard
prompt explains itself, and every failure states its fix.

```
your users ──▶ edge (Traefik or NPM, optional) ──▶ jellyfin / seerr / dashboards
                                      │
                                      ▼ (watches)
media library  ◀── imports ──  sonarr / radarr / lidarr / bazarr
                                      │
                           download client + prowlarr
                                      │
internet  ◀──── VPN tunnel ────  gluetun  (kill-switch enforced)
```

Without a domain, every app answers on `http://<host>:<port>` on your LAN.
With Traefik and a domain, one wildcard certificate covers every service and
nothing is exposed to the internet — the hostnames resolve to your LAN.

**Pre-alpha** — see [Status](#status).

## Contents

* [What you get](#what-you-get)
  * [What runs](#what-runs)
  * [How people sign in](#how-people-sign-in)
* [Getting started](#getting-started)
  * [Requirements](#requirements)
  * [Install](#install)
  * [After install](#after-install)
* [Everyday use](#everyday-use)
  * [Command reference](#command-reference)
  * [Updates and release channels](#updates-and-release-channels)
  * [Backups and restore points](#backups-and-restore-points)
  * [Notifications (Apprise)](#notifications-apprise)
  * [The report: a status for a dashboard or a watchdog](#the-report-a-status-for-a-dashboard-or-a-watchdog)
  * [Reaching it from outside](#reaching-it-from-outside)
  * [Web front door](#web-front-door)
  * [Arr recycle bin](#arr-recycle-bin)
  * [Media folders, extra library folders and pools](#media-folders-extra-library-folders-and-pools)
* [The household](#the-household)
  * [The portal and the gate (authentik)](#the-portal-and-the-gate-authentik)
  * [Invites (Wizarr)](#invites-wizarr)
  * [Your household's look](#your-households-look)
* [How it's built](#how-its-built)
  * [The rules the tooling enforces](#the-rules-the-tooling-enforces)
  * [Where things live](#where-things-live)
* [Extending it](#extending-it)
  * [Adding your own services](#adding-your-own-services)
  * [One app's memory limit](#one-apps-memory-limit)
* [Project](#project)
  * [Status](#status)
  * [Docs](#docs)
  * [License](#license)

## What you get

### What runs

Pick any combination — the wizard walks you through it, and
`enable <service>` / `disable <service>` change it any time. Dependencies
are automatic (qBittorrent brings the VPN; JellySearch brings its search
engine; Seerr and Wizarr bring Jellyfin), and disabling something another
service needs is refused with an explanation.

| service | what it is |
|---|---|
| [gluetun](services/gluetun/README.md) | the VPN — the apps that search and download run inside it |
| [qbittorrent](services/qbittorrent/README.md) | the download client (inside the VPN); [deluge](services/deluge/README.md) and [transmission](services/transmission/README.md) are the others — most people need neither |
| [sonarr](services/sonarr/README.md) / [radarr](services/radarr/README.md) / [lidarr](services/lidarr/README.md) | shows / films / music: follow, find, download, file — [the arrs](services/_arr/README.md) |
| [radarr-4k](services/radarr-4k/README.md) / [sonarr-anime](services/sonarr-anime/README.md) | separate 4K-film and anime instances |
| [prowlarr](services/prowlarr/README.md) | the indexers, for every arr |
| [flaresolverr](services/flaresolverr/README.md) | past Cloudflare's challenge, for some indexers |
| [unbound](services/unbound/README.md) | optional: the VPN'd apps' own DNS resolver, inside the tunnel — no resolver company sees every name |
| [bazarr](services/bazarr/README.md) | subtitles |
| [cleanuparr](services/cleanuparr/README.md) | stalled downloads struck and removed; fake releases skipped |
| [clamav](services/clamav/README.md) | optional: the import gate — each download checked (its type, a virus scan) before it enters the library |
| [jellyfin](services/jellyfin/README.md) | the media server the household watches |
| [jellysearch](services/jellysearch/README.md) + [meilisearch](services/meilisearch/README.md) | instant, typo-tolerant Jellyfin search |
| [seerr](services/seerr/README.md) | the request site |
| [navidrome](services/navidrome/README.md) | music, in any Subsonic app |
| [audiobookshelf](services/audiobookshelf/README.md) | audiobooks and podcasts |
| [kavita](services/kavita/README.md) | ebooks, comics and manga |
| [lazylibrarian](services/lazylibrarian/README.md) | books, found and fetched (Readarr's replacement) |
| [watchstate](services/watchstate/README.md) | per-person watch history, synced and backed up |
| [dispatcharr](services/dispatcharr/README.md) / [ersatztv](services/ersatztv/README.md) | Live TV: IPTV playlists / channels built from your library |
| [traefik](services/traefik/README.md) | the HTTPS edge: a name and a certificate for every app; [npm](services/npm/README.md) is the hand-built alternative |
| [crowdsec](services/crowdsec/README.md) | optional: an address that probes or guesses passwords stopped at the edge, for every app (Traefik only; its terms shown first) |
| [authentik](services/authentik/README.md) | the portal and the gate — one login for every app |
| [wizarr](services/wizarr/README.md) | invitation links — the simple alternative to the portal |
| [apprise](services/apprise/README.md) | the notification hub (ops / users) |
| [olivetin](services/olivetin/README.md) | the web panel — the safe commands as buttons |
| [pihole](services/pihole/README.md) | ad-blocking DNS for the whole network |
| [cloudflared](services/cloudflared/README.md) | reaching the stack from outside, through Cloudflare |

[Recyclarr](services/recyclarr/README.md) rides along as a tool container (not a service) powering
`trash-sync`. The recommended "standard" pick: gluetun, qbittorrent, Sonarr,
Radarr, Prowlarr, Jellyfin, search and Seerr — no proxy.

Disabling loses nothing. The service's config folder stays (and stays in the
backups), and what other apps hold for it — Prowlarr's app for an arr, Seerr's
server for a Radarr, Cleanuparr's connection, Jellyfin's tuner for a live TV
source, Prowlarr's FlareSolverr proxy — is saved whole, then taken out so
nothing points at a service that is gone; a download client `DOWNLOAD_CLIENT`
names is cleared, the next taking its place. Enabling it again puts each back
as it was, your changes to it included. To remove a service for good, `disable
<svc> --purge` deletes all of that instead, its config folder too, after you
type its name (`--yes` for scripts). It keeps your media and downloads, its
settings in `.env` and its copies in the restore points (`restore --service
<svc>` brings it back from one).

### How people sign in

How your household signs in is your choice, and one at most — `configure`
asks it on its own, whatever services you picked: **none** (you make each
person's accounts in each app), **Wizarr** (invitation links; each app keeps
its own login) or **authentik** (the portal — one login for every app; see
[The portal and the gate](#the-portal-and-the-gate-authentik)). Re-run
`configure` to switch; leaving the portal warns you first (its accounts stay
in its database, unusable, and every app goes back to its own login — each one
put back and checked while the ports are still closed; if one cannot be, the
portal stays and nothing reopens). With Wizarr, its one-time first run is the
only hands-on step — `wire` walks you through it with the exact values to
paste.

## Getting started

### Requirements

* 64-bit Debian 13+ or Ubuntu 24.04+ (the installer handles Docker and
  dependencies). Debian 12 and Ubuntu 22.04 ship jq 1.6, which reads an
  app's empty answer as success: every command refuses to run on it
* 4 CPU cores, 8 GB RAM, 40 GB SSD for the OS and app configs
  * search profile with a large library: 12 GB+ (Meilisearch keeps its
    index in memory)
  * Jellyfin *transcoding* wants an iGPU or more cores; direct play is
    fine at the floor
* Media storage separate from configs — any size, NAS over NFS/SMB is fine
  (`add-mount` sets it up)
* A VPN subscription from one of the providers in
  `services/gluetun/providers/` — every provider gluetun knows, over WireGuard
  where it has it, OpenVPN otherwise (only NordVPN is tested live so far) — or
  your own WireGuard or OpenVPN config (`custom`). Recommended, not required:
  a household can run with no VPN at all (`VPN=off`, configure asks;
  [docs/vpn-membership.md](docs/vpn-membership.md), "No VPN at all")
* Optional, for HTTPS hostnames: a domain with DNS on Cloudflare, or a
  certificate of your own for it
* Optional, for people outside your home: a router you can forward ports
  on, the Cloudflare tunnel, or — behind CGNAT — a small VPS joined by your
  own tunnel ([Reaching it from outside](#reaching-it-from-outside))
* A home network behind a router, or a firewall you control. Without a
  domain, the apps people sign in to (and, without the portal, the admin
  tools) listen on every interface: on the LAN that is the way in, but on a
  host with a public address (a VPS) it is the internet's — Docker's
  published ports pass before ufw's rules. `doctor` FAILs when it sees one,
  naming each open port, and Pi-hole's DNS (an open resolver) separately.

### Install

Six steps. Run every command from the `mediastack` folder as your normal
user — the script asks for your `sudo` password when it needs it and
keeps it for the rest of that run, so a long step does not stop to ask again.

#### Before you start

`configure` asks for these, so have them ready:

* **A user that can use `sudo`.** A Debian install given a root password
  has no `sudo` at all: as root, `apt install sudo && usermod -aG sudo
  <your-user>`, then log out and back in.
* **Your VPN:** a NordVPN access token (nordvpn.com → Services → NordVPN →
  *Set up NordVPN manually*) — it gives the WireGuard key or the OpenVPN login;
  or your provider's WireGuard private key (and, for some, the address and
  pre-shared key of its config file), or its OpenVPN service login (and, for a
  few, the certificate and key files it gives) — configure asks only what yours
  needs, and says where its account page shows it; or your own WireGuard
  `.conf` or OpenVPN `.ovpn` file.
* **For HTTPS names and the authentik portal** (skip otherwise): a domain;
  a wildcard A record `*.<domain>` → this machine's LAN IP (on Cloudflare:
  proxy **off**, grey cloud); and either the domain's DNS on Cloudflare with
  an API token holding the single permission Zone / DNS / Edit, scoped to
  that zone (Let's Encrypt), or a certificate of your own from a public CA
  covering `<domain>` and `*.<domain>` ([docs/certificates.md](docs/certificates.md)).
* **For notifications** (optional): one URL per stream — `ops` (you) and
  `users` (your household). A Discord channel's webhook URL works as-is;
  any [Apprise URL](https://github.com/caronc/apprise/wiki) does.
* **For the portal's email** (optional, authentik only): an SMTP account —
  [docs/email.md](docs/email.md).

#### 1. Get the code

```
sudo apt update && sudo apt install -y git
git clone https://github.com/Alethio36/mediastack.git
cd mediastack
```

This follows `stable`, the release channel for everyday use (see
[Updates and release channels](#updates-and-release-channels)).

#### 2. Install the host dependencies

```
./mediastack.sh install
```

Installs curl, git, jq, ca-certificates, argon2 and rsync, leak-test's tools
(conntrack and tcpdump — uninstall removes them again unless they were
already there), and Docker with its compose plugin from Docker's own
repository (skipped when Docker is already there). Debian 13+ or Ubuntu
24.04+. Safe to re-run: an existing install gets the tools that way. At the
end it offers to carry straight on into `configure` (Enter).

#### 3. Set it up

```
./mediastack.sh configure
```

What it asks, in order:

1. **quick** or **full** (below);
2. your timezone;
3. where configs, media, cache, transcodes and backups live;
4. which disks' own health to watch (SMART — the ones under those folders,
   recommended);
5. which services run — **standard**, **everything** or **custom** — and how
   people sign in: **none**, **Wizarr** or **authentik**;
6. the download client, when you picked more than one;
7. your VPN;
8. each chosen service's own questions: with Traefik, your domain, its
   Cloudflare token (checked with Cloudflare as you paste it), where
   certificates come from, and how it is reached from outside (straight to
   this host, or through a proxy of yours elsewhere — a VPS for a home
   behind CGNAT; asked in full); with authentik, the portal's name and email;
   Jellyfin's server name; with Apprise, your notification URLs (kept
   privately until `wire` hands them to the hub; changed later with
   `notify`); each arr's TRaSH profile;
9. with Traefik, whether to install the web panel now (default yes);
10. **the stack's own logins** — one username for the download clients, the
    arrs, Jellyfin's admin, Audiobookshelf's and Kavita's roots, the
    dashboard and the panel, their passwords **generated** (default),
    **unified** (one for all) or typed for **each**;
11. when updates and backups run;
12. whether to start it now.

**Quick** (the default) asks only what has no recommended answer; **full**
asks everything. Every question explains itself, and Enter takes the
default. Re-run it any time: your answers become the new defaults.

**standard** has no proxy — services answer on `http://<host>:<port>`. The
authentik portal needs Traefik and a domain: pick **everything**, or
**custom** with `traefik`, if you want it.

#### 4. Start it, connect it, check it — configure's last steps

After the summary of your answers, configure asks **"Start everything
now?"** — Enter runs, in order: the web panel's install (when you chose
it), `up`, `wire` and `trash-sync`, then `doctor` and `leak-test`, and
lists what is still yours to do — each step headed "Step N of M", each
action on its own line as it happens. A first run takes a while (the
portal's setup is most of it).
Over SSH, run it in tmux or screen: configure warns when you are not, and
if the connection drops, running `./mediastack.sh configure` again carries
on — every step is safe to repeat. A step that fails stops the rest, and
the message names every step still to run. Answering **No** (to drop in a
saved certificate first, say) leaves those steps to run by hand, in the
order it prints. On a stack that is already running, the question is
**"Apply the changes now?"** and defaults to No.

Each step on its own, for reference:

```
./mediastack.sh up
```

The first start downloads every image, which takes several minutes.
Traefik's answers (domain, email, Cloudflare token, real or test
certificates) come from configure; `up` asks nothing. Pick **staging**
while you are still trying things out: Let's
Encrypt allows only 5 identical real certificates a week, and switching to
production later is one setting (`traefik-setup --certs`). Known limitation:
apps that check the portal's certificate themselves refuse a staging one,
so Kavita's portal sign-in is skipped until production (wire says so) and
Audiobookshelf's is expected to fail; Jellyfin's LDAP sign-in skips the
check on staging.

#### 5. Connect the apps (configure runs these)

```
./mediastack.sh wire
./mediastack.sh trash-sync
```

`wire` connects the apps to each other — download client and indexers to
the arrs, libraries to Jellyfin, the request site to the arrs, the portal's
sign-in to every app — with the logins configure recorded (it asks
nothing about them) — and hands the hub the notification URLs configure
recorded. The first wire on a deployment takes a restore point first. With Wizarr, it walks you through
Wizarr's one-time first run with the exact values to paste. Safe to re-run;
`wire --verify` shows what has drifted without changing anything.

`trash-sync` applies the [TRaSH Guides](https://trash-guides.info) quality
profile configure recorded for each arr (`--dry-run` previews;
[docs/trash-sync.md](docs/trash-sync.md)). An arr without one — enabled
after configure — is refused by name until configure asks it.

#### 6. Check it (configure runs these too)

```
./mediastack.sh doctor
./mediastack.sh leak-test
```

`doctor` audits the whole deployment and gives a fix for every problem it
finds; `leak-test` proves downloads cannot leave outside the VPN.

### After install

* Every service's address: `./mediastack.sh status`. The logins the stack
  generated: `./mediastack.sh credentials`.
* With authentik, people sign in at `https://portal.<domain>`. The portal's
  own admin is `akadmin` (its password is in `credentials`) — keep it for
  when no one else can get in. Make your own account with
  `./mediastack.sh invite`, make it an admin with
  `./mediastack.sh access admin <you> on`, and add your household with
  `invite` too — see **The portal and the gate**.
* A few Jellyfin settings stay yours — its page, "What stays yours"
  ([services/jellyfin/README.md](services/jellyfin/README.md)).
* `./mediastack.sh help` lists every command ([docs/commands.md](docs/commands.md)
  has each in full); `menu` gives you an interactive menu.
* Updates and backups run on the schedule you chose.
  `./mediastack.sh down` stops the stack and pauses them until
  `./mediastack.sh up`.

## Everyday use

### Command reference

Every command, with its options, sub-commands and examples:
**[docs/commands.md](docs/commands.md)** — or at the terminal,
`./mediastack.sh help <command>` (the same text). `./mediastack.sh help` lists
them all.

What the everyday commands print — `status`'s columns (HELD among them),
doctor's levels and what is normal on a fresh install, log-errors, backup
list, leak-test — and how to tell normal from a problem:
**[docs/reading-the-output.md](docs/reading-the-output.md)**.

### Updates and release channels

**Every image is pinned in the stack's code** — a version and its digest, so
an install runs exactly what was tested. New versions arrive with the stack's
own updates (`upgrade`, or `SCRIPT_UPDATES`), after the repo's owner moved the
pins and the test box passed them.

**The update run** (`UPDATE_SCHEDULE`, asked by `configure`) takes a restore
point, pulls the images the code names, recreates what changed — the apps
behind the VPN through the leak gate — checks their health, re-checks what
mediastack set up in any app whose version changed, and ends with
`trash-sync`. With the images pinned it changes nothing until the code does;
`update <svc> --to <tag>` still moves one app to a tag of your own (held
there, over the code's). Broken after an update: `rollback <svc>`. A held
app is skipped by updates until `./mediastack.sh unhold <svc>`.

When an update bounces a **user-facing** service, the **users** stream
gets a heads-up before the restore-point backup and a follow-up once it
is back (with a note that it may take a few minutes to fully warm up). A
full update or `update gluetun` bounces the whole stack ("Mediastack
maintenance"); a targeted `update <svc>` notifies only if that service
is user-facing, named for it. Which services count is the
`mediastack.user_facing` label (jellyfin, navidrome, audiobookshelf,
kavita and seerr by default) — change where one app's notices go with
`notify route <svc> users|ops`. Services that aren't user-facing
(the arrs, prowlarr, torrent clients, …) update quietly to `ops` only.

**Interruptions wait for people.** Anything that would restart, recreate or
stop an app someone is using — an update, a backup, `up`, `wire`'s restarts,
a restore — asks who is using what first: Jellyfin says who is playing; with
Traefik, Navidrome, Audiobookshelf and Kavita are seen through its counters of
their streaming, playback and reading paths (used in the last 10 minutes —
counts only, no record of who played what). At a terminal you are told who
and asked; from the panel the command does nothing and says so; `--now` on
any command goes ahead anyway. Scheduled updates and backups defer instead
(`UPDATE_DEFER_IF_ACTIVE`, on by default; `UPDATE_DEFER_MAX_MIN` caps the
wait, then `UPDATE_DEFER_ACTION` proceeds or skips the run — never more than
`UPDATE_DEFER_SKIP_MAX` runs in a row, default 2, each skip told to ops). One that goes
ahead while someone is in a user-facing app tells the household and pauses
`NOTIFY_GRACE` seconds (default 30; `0` = no pause) first. Without Traefik
(or through an app's own port) only Jellyfin is asked.

**Jellyfin's plugins**, every one — yours too — are updated by the update run
(their newest build for the server, one restart, waiting for nobody to be
watching), and a Jellyfin update that LDAP or Webhook has no build for yet is
held, told to ops ([services/jellyfin/README.md](services/jellyfin/README.md)).

**The host itself** is yours by default (`SYSTEM_UPDATES=off`): doctor and
ops say what waits — security updates, a reboot it wants — and nothing is
installed. `./mediastack.sh system-updates docker|os-tool|full` brings it into
the update window, after the restore point, under the same lock and waiting
for people: the Docker engine alone; that and the OS's own unattended-upgrades
(security updates); or the whole `apt-get upgrade`. Past `docker` it warns
first and asks. Never a dist-upgrade or a release upgrade — what needs one is
told to ops; reboots are their own choice (`--reboot on`). Every outcome goes
to ops. apt hosts only (Debian, Ubuntu) ([commands](docs/commands.md#system-updates)).

**Release channels.** A clone follows `stable`, the default branch, and
`upgrade` pulls whatever branch is checked out. `unstable` gets every change
first (for testing it: `git checkout -b unstable origin/unstable`, then
`upgrade`); `legacy` is the old project, kept frozen.

**Knowing an upgrade exists.** The update run pulls images, never mediastack
itself, so the script moves only when you run `upgrade`. To say when to,
`doctor` shows how far your checkout is behind its branch, and the update run
tells ops once per new commit there, with the newest subjects — a `git fetch`
as the repo's owner, never a pull (`SCRIPT_UPDATES=notify`, the default;
`off` never asks). A remote that needs your SSH key's passphrase cannot be
fetched unattended: the check says so once, and a public `https://` remote
needs none. Upgrading on its own comes with versions from the repo
(docs/roadmap.md).

### Backups and restore points

A **restore point** holds every service's config, `.env`, your `custom/`
folder and the pinned versions — taken cold: the stack stops for 20–40
seconds, so every app's database is consistent. One is taken before every
update, and the backup timer takes one daily (`BACKUP_SCHEDULE`, asked by
`configure`), skipped after an update's own point and waiting while someone is
watching. They are kept on a schedule — the last 7, one a week for 4 weeks,
one a month for 6 months (`BACKUP_KEEP_*`) — in `BACKUP_ROOT`; a NAS there is
encouraged (`doctor` warns while it shares a filesystem with the configs).
Media and downloads are never in them: back the data tree up your own way.

```
./mediastack.sh backup --note "before trying X"   # a point now
./mediastack.sh backup list                       # every point, newest first
./mediastack.sh backup verify                     # the newest point's checksums and archives
./mediastack.sh rollback sonarr                   # an update broke it: its image and config from before
./mediastack.sh restore --service sonarr          # its config from the newest point
./mediastack.sh restore --all --from <TS>         # the whole stack, from a point backup list names
```

How they work, what a point holds and leaves out, and which command fits
which mishap: [docs/backups.md](docs/backups.md). A whole machine lost:
[docs/disaster-recovery.md](docs/disaster-recovery.md).

### Notifications (Apprise)

The `apprise` profile gives the stack one notification hub with two streams,
routed by audience: **ops** (you — errors, the update pipeline, backups,
doctor, incoming requests, what was changed in the apps themselves) and **users** (the household — new media, invites,
notices before a restart). `configure` asks one URL per stream — a Discord
channel's webhook works as-is; any [Apprise URL](https://github.com/caronc/apprise/wiki)
does — and `notify` manages them after:

```
./mediastack.sh notify                   # each stream: its services (URLs hidden), last delivered, last failure
./mediastack.sh notify test [ops|users]  # a test to each stream, plus the apps' own (Seerr, Audiobookshelf) on ops
./mediastack.sh notify set users         # replace a stream's URLs (hidden input), then test it
./mediastack.sh notify clear ops         # remove a stream's URLs
./mediastack.sh notify send users "Maintenance tonight" "Jellyfin is down 8-9pm" [--type warning]
```

How messages look, your own colours, Seerr's events, what each app sends,
getting a URL: [services/apprise/README.md](services/apprise/README.md).

### The report: a status for a dashboard or a watchdog

Notifications are for people. The report is the same health as data: one
JSON document an hour (the host, its disks and their SMART verdicts, every
container the stack expects, each app's healthcheck, doctor's findings,
waiting updates, the stack's schedules), a heartbeat every minute from a
script of its own, and every ops alert as an event — pushed to an address you
choose, for a dashboard or a watchdog that watches one install or many. Off
until you give it one:

```
./mediastack.sh report set     # the address (https://…, or http:// over your own tunnel) and its token
./mediastack.sh report show    # what it would send, now
./mediastack.sh report test    # send one now
./mediastack.sh report off
```

It sends no secret, host name, address or serial — a random install ID names
it. The newest is also in `local/report.json`, and its numbers in
Prometheus's format in `local/metrics.prom`. The format, and how stable it
is: [docs/design-report.md](docs/design-report.md) (a draft until the next
promote; then additions only).

### Reaching it from outside

Nothing is reachable from the internet until you choose one way in: ports
forwarded to this host, the Cloudflare tunnel (`enable cloudflared`), or —
for a home behind CGNAT — an upstream: a proxy on a VPS joined to this host
by your own WireGuard, NetBird or Tailscale. `upstream set` trusts its tunnel
address; `upstream kit` writes its configuration (Traefik, nginx, or nginx
that caches Jellyfin's files, so viewers of a new release share one fetch
over your upload). How to choose, and the steps:
[docs/edge.md](docs/edge.md), "Reaching the stack from outside".

### Web front door

An optional OliveTin web panel exposes the stack's safe verbs as buttons, so
routine operations don't need a shell — live per-service status tiles plus
Diagnostics / Services / Maintenance actions. It is thin by design: no Docker
access, and it can only run a fixed allowlist of verbs, each as one SSH call
through a forced-command wrapper. Enable it with `./mediastack.sh
frontdoor-install`. See [docs/frontdoor.md](docs/frontdoor.md) for usage and
[docs/frontdoor-safety.md](docs/frontdoor-safety.md) for the safety model.

### Arr recycle bin

**On by default.** Files an arr (Radarr, Sonarr, Lidarr, every instance)
deletes — including the old copy it replaces on an upgrade — are *moved* to
`RECYCLE_ROOT/<arr>` (default `DATA_ROOT/recycle`) instead of deleted, and the
arrs remove them after `RECYCLE_DAYS` (default 7; 0 = never). `wire arr` sets
it up; a recycle bin you set in an arr's own UI is left alone.
`./mediastack.sh recycle` shows each arr's bin, and changes or empties it
([commands.md](docs/commands.md#recycle)).

**It costs disk.** The bin lives on the media drive and needs room for
`RECYCLE_DAYS` of deletes and upgrades — a 4K remux can be 50+ GB, and a
quality-profile change can replace a whole library at once. `doctor` and the
nightly manifest warn (and notify the ops stream) when the bin holds more than
10% of the media drive or the drive is under 10% free; each night something
moved in, ops gets one line saying what. mediastack never deletes from the bin
on its own: free space early with `recycle empty [<arr>] [--older-than <days>]`
(it shows what goes and asks first), or keep files fewer days: `recycle days <N>`.

**Where it may live:** inside `DATA_ROOT` (the arrs already see it), outside
`DATA_ROOT/media` (the library must not see recycled files), on the same drive
as the media (a recycle is a move; across drives it would be a full copy).
Anything else is refused with the reason. Turn it off: `./mediastack.sh recycle
off` (it clears only what it set).

It covers arr deletes only — a delete by Jellyfin, a person or another tool is
gone at once (deletion attribution, `audit`, still says who made it). When the
nightly manifest reports a lost file that is still in the bin, its report and
the ops alert say so, and where: move it back into its folder, and the arr
finds it on its next rescan.

### Media folders, extra library folders and pools

**The layout.** Every app sees the media at fixed paths inside its
container — the arrs, Bazarr and LazyLibrarian `DATA_ROOT` whole at `/data`,
Jellyfin `DATA_ROOT/media` at `/media` — so a drive swap, a pool or a moved
root is a change on the host alone. Hardlinks and instant moves need the
download and the library on one filesystem *and* one mount, which is why the
apps that import or move files get `DATA_ROOT` as one mount.

```
DATA_ROOT/              one drive, or a pool
  media/<kind>/         a folder per kind of media (MEDIA_DIR_* names them; lib/kinds.tsv)
  media/<extra>/        an extra library folder without a path (below)
  torrent/<category>/   downloads
  recycle/  intake/     the arrs' bin, LazyLibrarian's drop folder
  .mediastack-data      this drive's marker
```

The stack owns `media/`, `torrent/`, `usenet/`, `recycle/`, `intake/`,
`.staging/` and the marker at the top of `DATA_ROOT`; anything else there is
yours and never touched (`doctor` names it).

**The data drive is told by its marker, not its device name.** The first `up`
writes `.mediastack-data` into `DATA_ROOT` and records its id
(`DATA_ROOT_ID`); from then on `up` starts only when that drive is there — an
unmounted drive leaves an empty folder on the system disk, which has no
marker. An empty folder with no marker is never marked without asking. A new
or restored drive that is the right one: `./mediastack.sh configure` marks it
(it asks). Docker is held to it as well: each service that mounts the drive
also mounts its marker, so with the marker gone — the box booted before its
NAS, a share serving an empty folder — Docker refuses to start that service,
and starts the rest (Pi-hole, the portal). The 5-minute check reads the
markers too: a drive or share gone stops every service that mounts it,
Jellyfin too (a scan of an empty folder would drop its library), and tells
ops; once it is back, the check starts them again and says so. `doctor` lists
which service needs which folder.

**Extra library folders** go in `custom/libraries.ini`, one section each:

```
# DATA_ROOT/media/movies-2010s, on the data drive (pooled, on a pool)
[movies-2010s]
kind = movies

# a share or a drive kept apart; its own Jellyfin library (default: join the kind's)
[movies-nas]
kind = movies
path = /mnt/nas/films
jellyfin = own
label = Films (NAS)
```

A comment is a line of its own: nothing follows a value.

`up` checks the file strictly (every problem listed, nothing used from a file
with one), mounts each folder into its kind's apps and marks a `path` folder
as it marks the data drive; `wire` gives the arrs a root folder each,
Jellyfin the folder in the kind's library (or its own), Navidrome a library
each, open to everyone. Kavita and Audiobookshelf see it at `/<name>` — their
libraries are yours to add it to. Without a `path` a folder stays on the data
drive: hardlinks and instant moves. With one it is its own mount: imports,
moves and deletes there are copies (`wire` and `doctor` say so). To retire a
folder, move its titles out in each arr (Mass Editor, "move files"), then
remove its section: `up` refuses while an arr still has titles there, naming
them; `wire` then takes it out of the apps. The files are never touched.
`doctor` proves hardlinks and moves in each arr for every folder. The guide
(adding, renaming, retiring, who sees which library):
[docs/libraries.md](docs/libraries.md); how files sit inside each kind's
folder: [docs/library-layouts.md](docs/library-layouts.md); the design:
[docs/design-libraries.md](docs/design-libraries.md).

**Pools.** To spread one library over several drives, pool them with mergerfs
and make the pool `DATA_ROOT` — the whole data root, so downloads, media and
the bin stay one tree. `doctor` recognises a pool and checks what matters:
`category.create=mfs` (a path-preserving policy turns imports into copies),
`cache.files` (`off` on Linux 6.6 or newer; before 6.6 qBittorrent and
Transmission need `auto-full`), a minimum free space per drive, and the boot
order. A pool is not redundancy: SnapRAID beside it is yours to add. Keep
`CONFIG_ROOT`, the cache and the transcodes off the pool. The stack does not
set the pool up; [docs/mergerfs.md](docs/mergerfs.md) is the guide to one that
works with it.

## The household

### The portal and the gate (authentik)

With authentik, `portal.<domain>` is where your household joins — by
invitation, `./mediastack.sh invite` — and signs in once for every app:
Jellyfin (its TV and phone apps too), Audiobookshelf and Kavita take the same
username and password, Navidrome opens already signed in (its music apps take
a password each person sets once in it), and each person's dashboard shows the apps
they may open, with a **Getting started** page first: which app is for what,
where, and how to sign in. Two groups decide access: `frontend` (everyone who joins) and
`admin` (you). Each app is for the household or for admins only
(`access tier`), and one person can be given one app (`access grant`).

It is also the **gate**: every admin tool — the arrs, Prowlarr, the download
clients, the panel, Apprise — asks the portal first, and only admins (or
someone given that tool) get through; their ports answer this host alone
while it runs.

After enabling it, run `./mediastack.sh wire` once. Make your own account with
`invite`, then `access admin <you> on`, and keep `akadmin` (its password in
`credentials`) for when no one else can get in. Someone locked out:
`reset-password <user>` — or, once the portal's email works
([docs/email.md](docs/email.md)), **Forgot password?** on its sign-in page.
A household that already has accounts in the apps: `link-account` ties them to
the portal's, history kept.

In depth — passwords and lockouts, email, the gate and its tiers, what sits
behind it, the portal's look: [services/authentik/README.md](services/authentik/README.md);
the design and its decisions: [docs/design-access.md](docs/design-access.md).
Two how-tos for the household follow.

#### A device's own password

Jellyfin only, with `LDAP_APP_PASSWORDS=yes`. A TV or a phone can sign in to
Jellyfin with a password made just for it, so it never holds the person's real
one. The person makes it themselves:
1. In the portal: Settings (⚙) → Credentials → Tokens and App passwords →
   **New App Password**. Name it after the device (`living-room-tv`), one per
   device, so each can be taken away on its own.
2. Set its expiry: the form starts at 30 minutes from now, so change it —
   up to a year.
3. On the device, sign in to Jellyfin with the portal username and that
   password.

The portal's own website refuses these passwords. They open Jellyfin, and,
sent by an app as a header, the apps behind the portal their owner may open
(next how-to): an admin's TV password opens the arrs' API too, so keep one
per device and delete it with the device. When one expires, that device's next sign-in is refused; a
device already signed in stays signed in. To take a device's access away:
delete its password in the same list (its next sign-in is refused at once),
then `./mediastack.sh signout <user>`, which ends the sign-ins Jellyfin
already holds. `signout` signs the person out of Jellyfin on **every**
device, so their other devices sign in again, each with its own password. A
browser goes to the sign-in page on its next click; a phone app may spin
until it is closed and reopened. With `LDAP_APP_PASSWORDS=no` (the default)
Jellyfin takes only the real password. To change it: a full
`./mediastack.sh configure`, or `.env`, then `./mediastack.sh up` and
`./mediastack.sh wire authentik` (the portal's setup takes about four
minutes to apply).

#### A phone app for the arrs

For nzb360 and the like, with the portal. The arrs', Prowlarr's and Bazarr's
API is behind the portal's gate, like their pages: their API key is one key that everyone who ever opened the app could
read, so on its own it opens nothing. A phone app sends the key *and* a
device password, which the gate checks against who may open that app
(`./mediastack.sh access list <user>`). The person makes it:
1. A device password as above (Settings → Credentials → Tokens and App
   passwords), named after the phone and the app (`phone-nzb360`), expiry up
   to a year. Needs `LDAP_APP_PASSWORDS=yes`: with `no`, an app password lasts
   at most a day.
2. Turn it into the header's value, on any machine with bash (Git Bash on
   Windows) — it does not echo the password:
   ```bash
   read -rp 'portal username: ' U; read -rsp 'device password: ' AP; echo
   printf 'Basic %s\n' "$(printf '%s:%s' "$U" "$AP" | base64 -w0)"; unset U AP
   ```
   The printed line *is* the password, only encoded: treat it as one.
3. In the app, for each of the arrs: the https address and API key from
   `./mediastack.sh credentials`, and one custom header — name
   `Authorization`, value the whole printed line, starting `Basic ` (nzb360:
   the service's settings → Custom Headers).

Without the header the app reports it cannot reach the server. An app with
no custom-header setting cannot reach the arrs from outside. Taking the app
away from the person (`access tier`, or out of a group) or deleting the
password refuses the phone within a minute: the gate checks the password
afresh after that long, with no session to end. The stack's own calls between the apps never
pass the gate.

### Invites (Wizarr)

For a stack that chose Wizarr: `./mediastack.sh invite` makes an invitation
link — the person picks a username and password on it and has a Jellyfin
account; `reset-password <user>` makes them a single-use reset link. Wizarr's
one-time first run is the only hands-on step, and `wire` walks you through it
with the exact values to paste: [services/wizarr/README.md](services/wizarr/README.md).

### Your household's look

Your household's name, icon, logo, background and colours, carried into the
notification cards, the portal, Jellyfin's sign-in page and Seerr. Set with
`./mediastack.sh brand`: each change is checked, then applied at once, and a
value set in an app's own screens stays yours. What reaches where:
[docs/branding.md](docs/branding.md).

## How it's built

### The rules the tooling enforces

* **Configs on local disk only** — SQLite corrupts on NFS/SMB; the wizard
  refuses network paths for CONFIG_ROOT. Media on a NAS is fine; backups on
  a NAS is encouraged — `doctor` warns while BACKUP_ROOT shares a filesystem
  with the configs (the default does).
* **DATA_ROOT should be one filesystem.** Imports work by hardlinking
  torrent → media: instant, zero duplicate space, seeding uninterrupted —
  and hardlinks cannot cross filesystems. If your media spans multiple
  drives, don't point apps at per-drive folders (that forces slow, space-
  doubling copies); union the drives into one filesystem first — mergerfs
  is the standard tool — and use the pool as DATA_ROOT. `configure` warns
  when it detects a split.
* **Every update is preceded by a restore point**, and restore points are
  kept on a daily/weekly/monthly schedule (7 daily, one per week for 4
  weeks, one per month for 6 months — `BACKUP_KEEP_*` in `.env`).
  Anything broken after an update: `rollback <service>`. A new version that
  merely reset its settings shows up as drift (`wire --verify` runs after
  every version change) and `wire` puts them back.
* **Downloads cannot leak.** VPN'd services run inside gluetun's network
  namespace, start only after the tunnel is verifiably up, qBittorrent's
  transfers are additionally bound to the tunnel interface itself (tun0),
  and `leak-test` proves the chain — who the internet sees over TCP and UDP,
  every resolver that answers, gluetun's DNS, firewall and control server,
  and the traffic the host itself sees leaving gluetun — without
  telling any one outside party both of your addresses. A check it cannot run
  is UNPROVEN, never a pass. A proven leak stops the VPN'd services until
  `up` proves gluetun again. Membership is operator-selectable with the
  `vpn` command and audited by the tooling, down to no VPN at all — see
  [docs/vpn-membership.md](docs/vpn-membership.md); what leaves your box, and
  to whom: [docs/privacy.md](docs/privacy.md).
* **No telemetry by default.** Every app that reports usage, errors or its
  own installation to its makers has it switched off: the arrs and Prowlarr,
  Bazarr, Navidrome, Kavita, LazyLibrarian, authentik and Meilisearch; the
  version checks of authentik, Traefik, gluetun and LazyLibrarian too (the
  stack owns updates). Bazarr's, Kavita's and LazyLibrarian's live in their own
  settings, so `wire` turns them off once and a
  choice you make in their UI afterwards stays. What is left — version checks
  with no switch — is in [docs/privacy.md](docs/privacy.md).
* **Containers ignore the host's search domain.** A bare name inside the
  stack means a sibling container and nothing else — never
  `<name>.<your-domain>`, which a wildcard DNS record would answer with a
  public address. So a LAN machine you point an app at (a NAS, an SMTP
  relay) needs its full name or its address, not a short one.
* **Host ports are yours to move, and never collide.** Every service's
  host port is `<SVC>_PORT` in `.env` (default: its container port); the
  status table, `wire`, `doctor` and the readiness gates all follow the
  override. `up` and `enable` refuse to proceed when two enabled services
  would publish the same host port, naming both — you fix it in `.env`
  instead of docker failing halfway through a start.
* **With Traefik: one wildcard certificate, nothing exposed.** HTTPS via Let's Encrypt
  DNS-01: the hostnames point at your LAN, no ports are forwarded, and a
  staging mode exists so testing never hits production rate limits
  (`traefik-setup --certs` switches, safely, either way).
* **Machine-managed settings are marked.** Synced quality profiles carry a
  `[synced]` prefix and a banner custom format; hand edits to them are
  reverted nightly by design — durable tuning goes in
  `custom/trash-overrides.yml` ([docs/trash-sync.md](docs/trash-sync.md)).
* **No silent stops.** A command the script did not expect to fail names
  itself before the run ends — one `ERROR unhandled failure` line with the
  exit code, file:line, the functions it was called from and the command
  (as written, so no secret is printed). Paste that line into a bug report.
* **`git pull` is always safe, but it is half an upgrade.** Your state lives
  in `.env` and gitignored dirs; tracked files are never written at runtime.
  `upgrade` pulls, migrates `.env`, provisions, takes a restore point, then
  runs `up` and `wire`, and records the version it applied. After a hand
  `git pull`, every command at a terminal (and `doctor`) says the steps are missing;
  `upgrade` finishes them. From any old version straight to today: no
  stepping through the versions in between.

### Where things live

| Where | What | Who writes it |
|---|---|---|
| repo root | the code (`mediastack.sh`, `lib/`, `services/` — one folder per service, `docs/`) | the project — `upgrade` replaces it |
| `.env` | every setting | you (and `configure`) |
| `custom/` | `override.yml` (changes to shipped services), `services/` (your own services, a folder each; older single files in `compose.d/` still work), `proxy.d/` (your own Traefik routes), `trash-overrides.yml`, `libraries.ini` (extra library folders) | you — never touched by the script's upgrades, saved in every restore point |
| `local/` | the VPN overlay, Traefik's routes, the held services' images (`pins.yml`), `.env` backups (the first and the newest 9), a marker while a backup has services stopped, `state/` (what the script remembers between runs — the version applied among it), and `runs/`: a record of every run (below) | the script — delete it and it is rebuilt (holds and backups excepted) |
| `config/` `cache/` `transcodes/` `data/` `backups/` | the default roots | the apps — move them with `configure` |

A deployment is `.env` + `custom/` + the roots: that is what to keep, copy
or back up.

**`.env` is checked.** Every setting is described in `lib/env.schema.tsv`
(the shared ones) and `services/<name>/env.tsv` (each service's own) — its type, whether it may be empty, who writes it, its default, configure's recommended answer, what it means — including
the advanced ones read with a default, like `<SERVICE>_PORT` or
`WIZARR_HOST`). **Empty means the default.** `KEY=` with nothing after it and
no line at all read the same, for the script and compose alike: the
setting's default, written once in the schema. A setting without one (a
schedule, where empty means never; a secret, generated on first use) keeps
empty as a value of its own. Before any command runs, every value is checked against it: a
malformed one stops the command, naming the key and what is expected (a
secret's value is never shown). Write values plain — no quotes, no comment
after the value: compose would strip them but the script would not, so the
two would read different settings; a comment goes on its own line. `doctor`
lists keys nothing reads (a typo, a leftover); one that is yours on purpose
— say, for a script of your own — is marked with a line directly above it:

```
# mediastack: ignore
MY_OWN_VAR=value
```

Variables your `custom/` files use (`${MYAPP_API_KEY}`) count as used and need
no mark. The script's own pending work (a re-point after a VPN toggle, an
ownership handover) lives in `local/state/`, not in `.env`.

**Every run is recorded** in `local/runs/` — from a terminal, the panel, a
timer or the boot guard: one file per run, named for when it started and the
command, with who started it, the commit, everything it printed (each line
timestamped in the stack's time zone) and, at the end, its exit status. A
record without that last line never finished (a dropped SSH session, a
reboot): `doctor` names any from the last 7 days. When a timer's run fails,
the notice to ops quotes the last lines of its record and names the file. The screen shows exactly what it did before; one difference: image
pulls show a line per image, not the progress bars. `credentials`,
`invite`, `reset-password`, `set-credentials` and `logs` record only when
they ran and how they ended, and any secret from `.env` that a run prints is
kept in its record as `<secret:KEY>`. The newest 20 runs of each command are
kept, and a failed or unfinished one 30 days. Records are yours alone
(mode 600) and never leave the host by themselves.

**Outside this folder**, mediastack places only what its features need, and
one registry (`lib/footprint.sh`) lists all of it — `doctor` shows what is on
this host under "on this host, outside this folder", and `uninstall` removes
through the same list:

| Feature | What | Uninstall |
|---|---|---|
| timers | `/etc/systemd/system/mediastack-*` (updates, backups, the manifest, the VPN guard and leak checks, people-sync, who is using which app, doctor) | removed |
| web panel | its refresh units, `/etc/sudoers.d/mediastack-frontdoor`, `/usr/local/bin/olivetin-frontdoor`, the `olivetin` user | removed |
| deletion attribution | `/etc/audit/rules.d/99-mediastack.rules`, its units; auditd itself if mediastack installed it | removed (auditd: asked) |
| service users | one system user per service, the `mediacenter` group | asked (tier 2) |
| `add-mount` | an `/etc/fstab` entry (marked `# mediastack add-mount`), `/etc/mediastack-cifs-*` for SMB, the mountpoint | offered one at a time, default No |
| `add-mount` | the share client it installed (`nfs-common`, `cifs-utils`) | removed once no mount of its kind is left |
| `install` | Docker's apt source and key, the packages it installed | kept — your host may use them |
| `system-updates` | with `os-tool`: `/etc/apt/apt.conf.d/52mediastack-updates` (its update window runs unattended-upgrades); unattended-upgrades and `20auto-upgrades` if they were missing | the window's file removed — nothing upgraded is rolled back, and unattended-upgrades and its switch are kept: the OS goes on with its own security updates |
| `enable crowdsec` | `/etc/logrotate.d/mediastack-edge-log` (Traefik's access log trimmed daily, a week kept); logrotate itself is the host's | removed, with `disable crowdsec` too |
| `up` | `/etc/systemd/system/docker.service.d/50-mediastack-wait-resolver.conf` and `/usr/local/libexec/mediastack-wait-resolver`: at boot, Docker's start waits (at most 2 minutes, never failing it) until the host has a DNS server its containers can use — not placed where that wait could never pass (a resolver on loopback, Snap or rootless Docker) | removed — Docker starts as it did before |

CI fails a change that writes anywhere else outside the repo.

#### Removing a mount

`uninstall` offers each mount `add-mount` made; to remove one yourself
(stop the stack first, or anything using the share):

```
sudo systemctl stop "$(systemd-escape -p --suffix=automount /mnt/media)"
sudo umount /mnt/media                        # "target is busy": something still uses it
sudo sed -i '\|^# mediastack add-mount /mnt/media$|,+1d' /etc/fstab
sudo systemctl daemon-reload
sudo rm -f /etc/mediastack-cifs-media         # SMB only: the stored credentials
sudo chattr -i /mnt/media && sudo rmdir /mnt/media
```

The share itself (and everything on it) is not touched. Entries added before
the marker existed — or by hand — are yours: mediastack never claims them. Installs from before schema 28 are moved into this layout once,
on `upgrade`; a `docker-compose.override.yml` that later reappears at the
root is refused with where it belongs.

## Extending it

### Adding your own services

```
./mediastack.sh new-service <name>                  # questions
./mediastack.sh new-service <name> --from <file>    # the compose example from the app's docs
./mediastack.sh new-service <name> --answers <file> # unattended
```

writes `custom/services/<name>/` — its compose file on the stack's label
contract, its settings, a README of what was decided — then enables and
starts it: behind the portal at one of four sign-in levels, its card on the
right shelf, backed up, updated, watched by `doctor`, `vpn <name> on|off`
like any app. Untracked and upgrade-safe: yours to edit. The plain guide:
[docs/your-own-app.md](docs/your-own-app.md); the reference:
[docs/adding-a-service.md](docs/adding-a-service.md). Never add services to
`services/` or edit `docker-compose.yml`: those are the repo's territory and
local changes there block `upgrade` by design.

Adding a service to mediastack itself, for everyone: services come as
issues — open one with the *Submit a service* template and paste your
folder; the recipe the maintainer follows is
[docs/contributing-a-service.md](docs/contributing-a-service.md).

### One app's memory limit

The stack sets no limits: a transcode or a library scan spikes for good
reason, and one number cannot fit every host. `doctor` watches each app's
memory over two days instead and names a leak, and names who holds the most
when memory runs low. To cap one app yourself, in `custom/override.yml`:

```yaml
services:
  sonarr:
    mem_limit: 1g
```

then `./mediastack.sh up`. Past its limit the kernel kills the app and Docker
starts it again — so leave room above its normal use (`doctor` shows each
app's memory). With a limit set, `doctor` warns when the app nears it and
judges a leak against it.

## Project

### Status

Shipped: one-fragment-per-service architecture · app wiring (`wire`) ·
TRaSH Guides sync with ownership model and nightly automation · HTTPS edge
with staging/production certificates and guided hostnames · tiered backup
retention · Jellyfin + Seerr automated setup · JellySearch routing ·
invite management (Wizarr) · notification hub (Apprise) · download
cleanup (cleanuparr) · credential rotation, including one-password mode
(`set-credentials all`) · tunnel interface binding · runtime audits in
`doctor` · drift checks (`wire --verify`, `trash-sync --dry-run`) ·
manual grabs from Prowlarr · services of your own, from questions or an
app's compose example (`custom/services/`) · service URLs in `status` · watch-state
sync and backup (WatchState) · a dedicated music server (Navidrome) ·
audiobook/podcast and ebook/comic serving (Audiobookshelf, Kavita) ·
a web control panel over the safe verbs (OliveTin front door) · the portal
(authentik): one login for Jellyfin (LDAP), Audiobookshelf and Kavita (OIDC,
their apps included) and Navidrome, invitation-only sign-up, every admin tool
behind it · moving an existing household's accounts onto it with their
history (`link-account`) · password reset for someone locked out
(`reset-password`, with the portal or Wizarr) · every machine secret rotated
and proven in one run (`rotate-secrets`) · each person's email their own, changed by an admin
(`set-email`, `users`) · optional outgoing email for the portal (any SMTP
service, `email test`) · deletion attribution and the media manifest · the
arr recycle bin · restore points that keep a shard (authentik's four
containers) together · containers that ignore the host's search domain ·
live TV (Dispatcharr, ErsatzTV) · every VPN provider gluetun knows, OpenVPN,
server choices and port forwarding · the import gate (ClamAV) and the
tunnel's own resolver (Unbound), both opt-in · Traefik's routes from a file
(no Docker API) with the edge's own pages for a down app · CrowdSec at the
edge, opt-in · interruptions that wait for people in an app · Jellyfin's
plugins watched and updated · the host's own updates, your choice ·
extra library folders per kind of media, each drive marked and watched ·
`upgrade` from any version, with a restore point and the way back printed ·
the media's checksums, read back a slice a night against bitrot · the host's
health in `doctor` — memory, OOM kills, a disk gone read-only, the clock,
failed units, a pending reboot, temperatures; each app's CPU, memory and
processes over two days, a leak or a stuck core named; the apps' errors by
kind, a new one told until acknowledged (`log-errors`) — and each disk's SMART verdict
and self-tests, opt-in · doctor's findings kept as data · the report: this
install's health as JSON for a dashboard or a watchdog (a draft) · upstream
mode: reached through a proxy elsewhere over your own tunnel, with its
configuration written for it — a media cache among them.

**Pre-alpha.** The versions are pinned in the repo; validation is under way —
the install matrix, the soak and the outage runs on a test box
(docs/testing.md, docs/design-stress.md) — then the first household (see the
roadmap); changes from here are fixes,
polish and those steps. Project goals and forward direction live
in [docs/roadmap.md](docs/roadmap.md); what was evaluated and set aside, and
what would reopen it, in [docs/watchlist.md](docs/watchlist.md).

### Docs

* `services/<name>/README.md` — each service's own page, in its folder: what it is, how people sign in, what `wire` sets up and what stays yours, its commands, known gaps — e.g. [Jellyfin](services/jellyfin/README.md), [the arrs](services/_arr/README.md)
* [docs/commands.md](docs/commands.md) — every command: what it does, its options and sub-commands, examples (`./mediastack.sh help <command>` prints the same)
* [docs/reading-the-output.md](docs/reading-the-output.md) — what the everyday commands print, and how to read it
* [docs/edge.md](docs/edge.md) — HTTPS, hostnames, certificates, proxying non-stack hosts
* [docs/email.md](docs/email.md) — adding email (SMTP): picking a sender, the settings, testing, troubleshooting
* [docs/branding.md](docs/branding.md) — your household's look: its name, icon, logo, background and colours, and where each one shows
* [docs/certificates.md](docs/certificates.md) — where the certificate comes from: Let's Encrypt, your own, staging; renewal
* [docs/trash-sync.md](docs/trash-sync.md) — quality profiles, overrides, ownership
* [docs/vpn-membership.md](docs/vpn-membership.md) — moving services in/out of the VPN
* [docs/privacy.md](docs/privacy.md) — what leaves your box, to whom, from which address
* [docs/adding-a-service.md](docs/adding-a-service.md) — extend the stack
* [docs/contributing-a-service.md](docs/contributing-a-service.md) — adding a service to mediastack itself, in order: evaluate, folder, hooks, tests, prove it live
* [docs/migration-existing.md](docs/migration-existing.md) — adopt an existing deployment
* [docs/backups.md](docs/backups.md) — restore points, restores and rollbacks: what a point holds, when one is taken, which command for which mishap, the media manifest and checksums
* [docs/disaster-recovery.md](docs/disaster-recovery.md) — full rebuild from a restore point
* [docs/troubleshooting.md](docs/troubleshooting.md) — problems that look like the stack but aren't (e.g. Android phones blocked from the LAN)
* [docs/roadmap.md](docs/roadmap.md) — project goals, architecture rules, and open work
* [docs/watchlist.md](docs/watchlist.md) — rejected, parked and deferred items, each with what would reopen it
* [docs/frontdoor.md](docs/frontdoor.md) — the OliveTin web panel: what it is, enabling it, the buttons
* [docs/frontdoor-safety.md](docs/frontdoor-safety.md) — the front door's safety model and what is (and isn't) exposable
* [docs/testing.md](docs/testing.md) — the checks CI runs, the config matrix, the install matrix (one configuration after another, overnight on a test box) and the soak harness that simulates days of use on one
* [docs/your-own-app.md](docs/your-own-app.md) — running an app of your own beside the stack: the questions `new-service` asks, in plain words
* Design records — why it is built as it is, and the decisions taken:
  [access per tool and app passwords](docs/design-access.md),
  [the answers file](docs/design-answers.md),
  [ask once, then install](docs/design-install.md),
  [one login for the remaining tools](docs/design-logins.md),
  [rotate-secrets](docs/design-rotate.md),
  [run records and the support bundle](docs/design-runs.md),
  [every VPN provider](docs/design-vpn.md),
  [several library folders per media type](docs/design-libraries.md),
  [services of your own](docs/design-new-service.md),
  [household chat on Matrix](docs/design-matrix.md) (after the MVP; not built),
  [wire from each folder](docs/design-wire.md) (MVP step 12b; agreed, not built),
  [host health, disks, and doctor's record](docs/design-host-health.md) (step 13; built),
  [the report: a machine-readable status](docs/design-report.md) (step 13; built as a draft),
  [upstream mode: reached through a proxy elsewhere](docs/design-upstream.md) (step 13; built)

### License

MIT — see [LICENSE](LICENSE). Share it around.

**Others' work it ships:** the apps' icons on the portal's dashboard come from
[Dashboard Icons](https://github.com/homarr-labs/dashboard-icons) by Homarr
Labs (Apache License 2.0) and, for WatchState, its own logo by ArabCoders
(MIT) — thank you. Their licences are in [LICENSES/](LICENSES/); where they
come from and what was changed: [services/NOTICE-icons.md](services/NOTICE-icons.md).
The logos are their projects' trademarks, shown to name each app.
