# Bazarr — subtitles

Bazarr finds subtitles for what Sonarr and Radarr have, in the languages you
choose, and keeps looking for better ones; Jellyfin shows them.

## Turning it on

```
./mediastack.sh enable bazarr
```

Its address: `https://bazarr.<your domain>` with Traefik, or
`http://<host>:6767` on the LAN — this host only while the portal guards it.
It runs behind the VPN by default.

**Then choose your languages and providers** (Settings → Languages, Settings →
Providers): mediastack picks neither — the subtitle sites, like indexers, are
yours.

## Signing in

**Without the portal**, the shared arr login (`set-credentials arr` changes it
here too). **With the portal**, an admin tool behind the gate that asks nothing
more past it. Its API asks for its key either way, so dropping the login never
opens the API ([services/_arr/README.md](../_arr/README.md#signing-in)).

## Commands

The ones that touch Bazarr; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status bazarr                 # a deep view: state, health, version, address
./mediastack.sh logs bazarr                   # its log, live (--no-follow: what is there now)
./mediastack.sh wire bazarr                   # its login, analytics off, paired with Sonarr and Radarr
./mediastack.sh credentials bazarr            # its API key, and what it is for
./mediastack.sh rotate-secrets                # a new API key (Bazarr's among them)
./mediastack.sh vpn bazarr off                # outside the VPN (on: back inside)
./mediastack.sh disable bazarr                # off; config kept
```

## What mediastack sets up

- **Its login**: the shared arr login, or trusting the portal (above).
- **No analytics**: its Google Analytics (an event for every subtitle
  download) off once; turned back on in its UI, it stays on.
- **Paired with the base Sonarr and Radarr** — their addresses and keys.
- **Its notifications to the hub** (with the `apprise` profile): its "Apprise
  API" provider, on ops — subtitles found. A URL of yours there stays.

## What stays yours

- Languages and language profiles, providers and their accounts, scoring,
  schedules.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database, settings, its API key (`config/config.yaml`) | `config/bazarr/` | yes |
| the subtitles, beside each video | `data/media/` | no — the data tree |

## Known gaps

- **Only the base Sonarr and Radarr**: `radarr-4k` and `sonarr-anime` are not
  paired, so they get no subtitles from Bazarr.
- **No providers or languages come with the stack** — until you choose them,
  it finds nothing.

## Troubleshooting

- `./mediastack.sh wire bazarr` — a first start writes its key a while after
  the container starts; `wire` waits for it and says if it ran out of time.
- `./mediastack.sh logs bazarr` — its own log.
