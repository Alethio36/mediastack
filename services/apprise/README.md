# Apprise — the notification hub

Apprise is the stack's one notification hub: the apps that can send
notifications, and mediastack itself, tell it what happened, and it delivers
to wherever you choose —
Discord, ntfy, email, Telegram, and a hundred more. Messages go out on two
streams, by audience: **ops** (you — errors, updates, backups, doctor,
requests) and **users** (the household — new media, invites, notices about
restarts and updates).

How messages look, your own colours, Seerr's events and what each app sends:
"In depth", below.

## Turning it on

```
./mediastack.sh enable apprise
```

`configure` asks one URL per stream (a Discord channel's webhook works as-is;
any [Apprise URL](https://github.com/caronc/apprise/wiki) does); `notify set`
changes them later.

Its page: `https://notify.<your domain>`, behind the portal only. It has no
login of its own, so without the portal its address is refused to everyone
and its port answers this host alone. Its configuration is locked (below):
the page sends, but shows and changes none — `notify` does that.

## Commands

The ones that touch the hub; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh notify                        # each stream: its services (URLs hidden), last delivered, last failure
./mediastack.sh notify test                   # a test to each stream, plus the apps' own (Seerr, Audiobookshelf) on ops
./mediastack.sh notify test users             # a test to the household alone
./mediastack.sh notify set ops                # replace a stream's URLs (hidden input), then test it
./mediastack.sh notify clear ops              # remove a stream's URLs
./mediastack.sh notify send users "Maintenance tonight" "Jellyfin is down 8-9pm"
./mediastack.sh notify route                  # where each app's update and restart notices go: users (and ops) or ops alone
./mediastack.sh notify route kavita ops       # keep one app's notices off the household's stream
./mediastack.sh brand colour success '#2E8B57' # a message type's colour on every card
./mediastack.sh vpn apprise on                # inside the VPN (off, the default: outside)
```

## What mediastack sets up

- **Its configuration, locked**: the hub's API stores, shows and deletes no
  configuration, for anyone. An app that reaches it can send and nothing
  more: never read your streams' webhook URLs, never change where alerts go.
  mediastack keeps the configuration as a file instead,
  `config/apprise/mediastack.yml` — your URLs, mediastack's entries between
  two marker lines; anything you add outside them in that file is kept.
- **Every arr and Prowlarr** send to it through three entries — their news as
  info, a failing health check as failure, a recovered one as success.
- **Seerr's events**, routed per stream; **Cleanuparr** to ops; **Wizarr** if
  you add its agent ([services/wizarr/README.md](../wizarr/README.md)).
- **LazyLibrarian, Bazarr and Audiobookshelf**, which send through Apprise
  themselves: each is given the hub's own address for a stream
  (`apprise://…/mediastack?tags=ops`), so no stream's URL is copied into an
  app and `notify set` reaches them too. What each sends: below.
- **mediastack's own messages**: updates, backups, doctor, a failed timer, a
  heads-up to the household before a restart.
- **On Discord**: cards in each type's colour, Seerr's with the title's poster;
  the webhook named after the household, with its icon.
- **Its own network for the household's apps** (`notify`): Audiobookshelf,
  on the household's side, reaches the hub there and nothing else of the
  tools behind the portal — with the configuration locked, all it can do is
  send. Behind the VPN the hub is out of its reach (`wire` says so).
- **Outside the VPN** by default, so an alert that the tunnel is down still
  gets out, and your downloads' address is never tied to your notification
  account ([docs/vpn-membership.md](../../docs/vpn-membership.md)).

## In depth

### How messages look

Every message is a title, a short markdown text and
a type — info, success, warning or failure — so any service Apprise reaches
shows it its own way. On **Discord** each message is a card in its type's
colour, with the host and stream at its foot (`media01 · ops`; the host's
name is yours with `brand host`), and the app after them on a card an arr or
Prowlarr sent (`media01 · ops · radarr`); Seerr's events are cards with
the title's poster, large below the text (a neutral placeholder when Seerr has none; a poster
address that stopped working simply shows no picture). Every message comes
from the webhook itself, named *Mediastack* with mediastack's icon:
`notify set` and `wire apprise` set the webhook's name and avatar once
(uploaded from this host — no public address needed). Change either in
Discord afterwards and it stays as you set it.

### What each app sends

Each arr and Prowlarr sends through three hub entries, because an entry
sends every event as its one type: its news (grabs, imports, updates) as
info, a failing health check as failure, and a check that recovered as
success. Only failing checks are sent, not warnings, as the apps default.
`wire apprise` keeps the three named `mediastack-apprise`,
`mediastack-apprise-health` and `mediastack-apprise-restored`; the other
settings in them are yours. Their messages carry no app name (a fixed title,
"Health Check Failure", and the message), so each app posts under a key of
its own, `mediastack-<app>`: a copy of the configuration that mediastack
writes on every change to it, with the app's name added to each card's foot.
Edit the configuration, never a copy — `wire apprise` rewrites them. A
service other than Discord shows the message as the app sent it.

| App | ops (you) | users (the household) |
|---|---|---|
| Sonarr, Radarr, Lidarr, Prowlarr | grabs, imports, updates, health | — |
| Seerr | new requests | what someone asked for is available |
| LazyLibrarian | a book grabbed, a download that failed | a book filed into the library |
| Bazarr | subtitles found | — |
| Audiobookshelf | a backup failed, a podcast feed failing or turned off | a podcast episode downloaded |
| Cleanuparr | its own events | — |
| authentik | someone locked out of Jellyfin | — |
| mediastack | updates, backups, doctor, failed timers | restarts ahead, invites |

**Not sending:** Jellyfin (no notifications without a plugin; Seerr already
tells people their request arrived), Kavita and Navidrome (none to send).
Audiobookshelf has no event for a book added: LazyLibrarian's "filed" is the
one. LazyLibrarian's entries are `mediastack-ops` and `mediastack-users` in its
Apprise list (its own Test button proves them: its API has none); Bazarr's is
its "Apprise API" provider; Audiobookshelf's are an entry per event. A URL of
yours in any of them is left alone, and `wire` re-points mediastack's own when
the hub moves in or out of the VPN.

### Your own look

The sender's name is the household's
(`PORTAL_TITLE`), its icon `custom/branding/icon.png` when you put one
there, and each message type's colour is yours to pick:
`./mediastack.sh brand colour success '#2E8B57'` (quote the `#`: the shell
reads the rest of the line as a comment otherwise; or leave it out). Every
card follows — mediastack's own messages (the colour is the hub's start-up
setting, so `brand` restarts it) and Seerr's events. `brand` alone shows the
kit (on a terminal each colour is shown as itself, beside its code). A colour edited in `.env` by hand reaches the hub at the next `up`,
and Seerr's cards at the next `wire apprise`.

### Its configuration

The hub's configuration is a file, `config/apprise/mediastack.yml`
(Apprise's YAML; owned by the hub's user, mode 600 — it holds every
stream's webhook URLs), which the hub reads on every send: an edit counts at
once. Its API is locked (`APPRISE_CONFIG_LOCK`): it stores, shows and
deletes none, so the apps that send to it can only send. It runs four
workers: a send that comes back through it (Audiobookshelf's) never waits
on itself, and one slow delivery holds up no other message. mediastack's
entries sit between two marker lines and are rewritten from the streams'
URLs (on Discord one webhook becomes a few entries — the stream's own
messages and Seerr's events by outcome, each through a template of
mediastack's in the hub's folder). `set` and `clear` change only that
stream's URLs — anything you add to the file outside the markers (your own
tags) is kept. An install from before the lock (Dec 2026) had its
configuration in the hub's own store; the first `up` copies it into the
file and leaves the store as it was, for a rollback. A configuration in Apprise's older text format is converted the
first time `wire apprise` runs, your own lines entry for entry. A Discord
webhook's own options (`?avatar=...`) are mediastack's to set; keep your
own on a URL outside the markers. A notification that fails is recorded: `notify` and `doctor` show
the last failure and why. `doctor` also reads the hub's own log for the
past week: any send it could not deliver — the apps' own (the arrs, Seerr,
Prowlarr) included — is named with its sender and tag (an app behind the
VPN sends as gluetun, so those show as the VPN group) and when the last one
failed. Once that stream has delivered since (a `notify test`, doctor's own
report), the failures are said as stale, not warned about.

### Seerr's events

Seerr's events (requests, approvals, availability, failures, issues)
reach the hub tagged with the event's own name, and each stream's URLs
carry the events that stream receives, so the hub routes them: *media
available* goes to **users**, everything else to **ops**. The card leads
with Seerr's event and who asked, then the title (with its year) and its
overview — Seerr's own words (Seerr's own test, which has neither, reads
*Seerr · test*). The table is `NOTIFY_EVENTS` in `lib/notify.sh` (the
card colour per event: `NOTIFY_EVENT_TYPE`); `wire apprise` keeps
mediastack's entries current. Seerr only announces media that was *requested* through it — a
title an arr adds on its own (an import list, a manual add) is not
announced.

### Upgrading from an older install

`wire seerr` updates the message template
of the agent it made in any earlier version (tag `activity`, then `ops`,
then the plain one before the cards, then the first card) to the current one; the events you turned on in Seerr and its poster
setting stay as they are, and a template you wrote yourself is never
touched. A hub line tagged `activity` (the stream before `ops`) receives
nothing any more — `wire apprise`, `notify` and `doctor` name it; remove
it in Apprise's UI.

### Getting an endpoint URL

* **Discord** — channel -> gear (Edit Channel) -> Integrations ->
  Webhooks -> New Webhook -> Copy Webhook URL. Paste the
  `https://discord.com/api/webhooks/...` URL as-is.
* **ntfy** (zero signup) — pick any unique topic name; the URL is
  `ntfy://ntfy.sh/your-topic`. Subscribe to the topic in the ntfy app.
* **Anything else** — email, Telegram, Slack, 100+ services:
  [the Apprise wiki](https://github.com/caronc/apprise/wiki).

## What stays yours

- Entries outside mediastack's markers, your own tags, a Discord webhook's
  name and avatar once you change them in Discord.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its configuration (your URLs), each arr's and Prowlarr's copy of it, mediastack's card templates | `config/apprise/` | yes |
| each stream's last delivery and failure | `local/state/` | no |

## Known gaps

- **What a message says is read by the service you send it to**: for the
  `ops` stream, an endpoint you host yourself keeps it at home.
- **Only Seerr's requests are announced** as new media
  ([watchlist](../../docs/watchlist.md), "Announcing media that arrives outside
  Seerr").

## Troubleshooting

- `./mediastack.sh notify` — each stream's last delivery and last failure, and
  why.
- `./mediastack.sh doctor` — reads the hub's own log for the past week and
  names every send it could not deliver, with its sender, tag and when —
  stale once the stream has delivered since.
- **An app's notices never arrive**: `notify test` the stream; then `doctor`
  for that app's sends.
