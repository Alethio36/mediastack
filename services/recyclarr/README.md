# Recyclarr — the TRaSH Guides, applied

Recyclarr is the tool behind `trash-sync`: it gives Sonarr and Radarr the
quality profiles and custom formats of the [TRaSH Guides](https://trash-guides.info) —
what to prefer, what to avoid — and keeps them current as the guides change.
It is not a service: it runs for the length of a sync, then stops.

## Turning it on

Nothing to turn on: `trash-sync` runs it. `configure` asks each Sonarr and
Radarr's profile — **1080p**, **720p** (a space-saver), **4k**, or **skip**;
an instance with one obvious job carries its own and is not asked: Radarr
(4K)'s is UHD, Sonarr (Anime)'s anime. An arr enabled after `configure` is refused by name until
`configure` asks its profile.

## Commands

The ones that run it; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh trash-sync --dry-run          # what would change in each arr
./mediastack.sh trash-sync                    # apply it
./mediastack.sh configure                     # change an arr's profile (then trash-sync)
```

## What mediastack sets up

- **Its config**, generated from each arr's choice, every run.
- **Every Sonarr and Radarr instance** — Lidarr is outside Recyclarr's reach.
- **Ownership marks**: the profiles it makes are named with a `[synced]`
  prefix and carry a banner custom format, so they read as machine-managed.
  Hand edits to them are undone at the next sync — your changes belong in
  `custom/trash-overrides.yml`.
- **With the scheduled updates**: each update run ends with a `trash-sync`.
- **Inside gluetun's network** while there is a VPN, joining the running
  tunnel without restarting it, so the guides are fetched through the VPN; on
  the backend when the household runs without one (`VPN=off`,
  docs/vpn-membership.md).

## What stays yours

- `custom/trash-overrides.yml`: your score overrides, per instance
  ([docs/trash-sync.md](../../docs/trash-sync.md)).
- Every profile without the `[synced]` mark.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its generated config, the guides' cache | `config/recyclarr/` | no — regenerated every run |
| your overrides | `custom/trash-overrides.yml` | yes (with `custom/`) |

## Known gaps

- **Lidarr has no TRaSH profiles.**
- **A profile edited in the arr is undone**: by design (above).

## Troubleshooting

- `./mediastack.sh trash-sync --dry-run` — what it would change, and why.
- **An arr is refused by name**: it was enabled after `configure`, so its
  profile was never asked — `./mediastack.sh configure`.
- [docs/trash-sync.md](../../docs/trash-sync.md) — profiles, overrides,
  ownership.
