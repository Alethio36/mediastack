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

**Then choose your languages and providers**: mediastack picks neither — the
subtitle sites, like indexers, are yours. Until you do, it finds nothing.

## First steps

1. **A languages profile** — Settings → Languages: add your languages to the
   filter (Selection), then under Profiles, *Create profile* with them.
2. **It as the default** — on the same Profiles tab, *Default Language Profiles
   For Newly Added Shows*: turn on Series and Movies and pick it. **Save** (its
   counter shows what is unsaved). This applies to titles added from now on.
3. **Providers** — Settings → Providers → **+**, then **Save**:
   - *Embedded Subtitles*: the subtitles already inside a video count, so a
     file that carries your language needs nothing downloaded.
   - *OpenSubtitles.com*: the widest coverage; a free account, its login in the
     provider's own form.
   - Others to taste. Bazarr drops providers whose sites go away
     (Podnapisi and OpenSubtitles.org are gone), so pick from its list.
4. **What is already there** — the default does not reach titles Bazarr knew
   before: Movies (or Series) → *Select* → tick them → *Edit* → the profile.
5. **A first search** — open a title → *Search* for what its profile still
   misses, or *Manual* to see what every provider offers and pick one (it
   searches even when the profile is met).

It worked when the title's page lists the subtitle beside the video
(`<name>.en.srt` in its folder), *History* shows it, ops hears "subtitles
found", and Jellyfin's player offers it. Bazarr searches again on its own
schedule (Settings → Scheduler).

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
- **The host names it answers** (Settings → General → Allowed hosts): behind
  the portal its port is this host's alone, so the stack lists the names it is
  reached by — its HTTPS name and `127.0.0.1` — and Bazarr refuses any other
  (a DNS rebinding page). A name of yours stays. With its port open to your
  network the names are yours: the stack takes its own off and leaves the list
  to you (empty: any name, as Bazarr's health list then says).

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
