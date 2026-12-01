# JellySearch — instant search for Jellyfin

JellySearch makes Jellyfin's search instant and typo-tolerant: it indexes
Jellyfin's library into Meilisearch and answers the searches Jellyfin's apps
send, in Jellyfin's own format. People notice only that search got better.

## Turning it on

It is in the **standard** pick (as *search*, with Meilisearch); otherwise:

```
./mediastack.sh enable jellysearch
```

It brings Meilisearch with it. There is nothing to set: with Traefik, its route
sits on Jellyfin's own address and takes only the requests that carry a search
term (`?searchTerm=`), at a higher priority than Jellyfin's — everything else
still reaches Jellyfin.

## Commands

The ones that touch JellySearch; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status jellysearch            # state
./mediastack.sh logs jellysearch              # its indexing runs
./mediastack.sh update jellysearch            # its newest image; the index is checked after
./mediastack.sh disable jellysearch           # off; Jellyfin's own search again
```

## What mediastack sets up

- **Read-only access to Jellyfin's database**: it runs as Jellyfin's user and
  mounts Jellyfin's config folder read-only — its whole job is reading it.
  `doctor` checks it can.
- **Its index**, rebuilt every two hours (`JELLYSEARCH_INDEX_CRON`, a Quartz
  cron expression), in Meilisearch, which only it reaches.
- **After an update**, the index is checked to exist and not be empty; an empty
  one fails the update's check, with what to try.

## What it stores where

Nothing of its own: the index lives in Meilisearch, in `cache/meilisearch/` —
re-derivable from Jellyfin, so never in a restore point
([services/meilisearch/README.md](../meilisearch/README.md)).

## Known gaps

- **Only through Traefik**: its route needs Traefik ≥ 3.0 on Jellyfin's
  address. Without Traefik — no domain, or NPM — Jellyfin's apps search
  Jellyfin directly, and JellySearch has nothing to answer.
- **New titles appear in search at the next index run** (two hours at most).
- **It has no health check** (its image has no tool to run one): `doctor`
  judges it by its index instead.

## Troubleshooting

- **Search finds nothing after an update**: the index is empty —
  `sudo docker restart mediastack-jellysearch` rebuilds it; still empty:
  `./mediastack.sh rollback jellyfin`.
- `./mediastack.sh doctor` — whether it can read Jellyfin's database.
