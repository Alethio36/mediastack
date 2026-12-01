# Apprise — the notification hub

Apprise is the stack's one notification hub: every app, and mediastack
itself, tells it what happened, and it delivers to wherever you choose —
Discord, ntfy, email, Telegram, and a hundred more. Messages go out on two
streams, by audience: **ops** (you — errors, updates, backups, doctor,
requests) and **users** (the household — new media, invites, notices about
restarts and updates).

The full story — how messages look, your own colours, Seerr's events, what
each stream carries — is in the README, "Notifications (Apprise)".

## Turning it on

```
./mediastack.sh enable apprise
```

`configure` asks one URL per stream (a Discord channel's webhook works as-is;
any [Apprise URL](https://github.com/caronc/apprise/wiki) does); `notify set`
changes them later.

Its page: `https://notify.<your domain>`, behind the portal only. It has no
login of its own, so without the portal its address is refused to everyone
and its port answers this host alone — `notify` does what its page would.

## Commands

The ones that touch the hub; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh notify                        # each stream: its services (URLs hidden), last delivered, last failure
./mediastack.sh notify test users             # a test to the household (Seerr's own test included)
./mediastack.sh notify set ops                # replace a stream's URLs (hidden input), then test it
./mediastack.sh notify clear ops              # remove a stream's URLs
./mediastack.sh notify send users "Maintenance tonight" "Jellyfin is down 8-9pm"
./mediastack.sh brand colour success '#2E8B57' # a message type's colour on every card
./mediastack.sh vpn apprise on                # inside the VPN (off, the default: outside)
```

## What mediastack sets up

- **Its configuration**: your URLs under one key, mediastack's entries between
  two marker lines; anything you add outside them in its page is kept.
- **Every arr and Prowlarr** send to it through three entries — their news as
  info, a failing health check as failure, a recovered one as success.
- **Seerr's events**, routed per stream; **Cleanuparr** to ops; **Wizarr** if
  you add its agent ([services/wizarr/README.md](../wizarr/README.md)).
- **mediastack's own messages**: updates, backups, doctor, a failed timer, a
  heads-up to the household before a restart.
- **On Discord**: cards in each type's colour, Seerr's with the title's poster;
  the webhook named after the household, with its icon.
- **Outside the VPN** by default, so an alert that the tunnel is down still
  gets out ([docs/vpn-membership.md](../../docs/vpn-membership.md)).

## What stays yours

- Entries outside mediastack's markers, your own tags, a Discord webhook's
  name and avatar once you change them in Discord.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its configuration (your URLs), mediastack's card templates | `config/apprise/` | yes |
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
  names every send it could not deliver, with its sender and tag.
- **An app's notices never arrive**: `notify test` the stream; then `doctor`
  for that app's sends.
