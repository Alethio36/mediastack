# Meilisearch — JellySearch's index

Meilisearch is the search engine behind JellySearch: it holds the index of
Jellyfin's library that JellySearch answers searches from. Nobody uses it
directly.

## Turning it on

It comes with JellySearch (the *search* part of the **standard** pick):
`./mediastack.sh enable jellysearch` brings it.

It publishes no port, and sits on a private, internal network with JellySearch
alone — never reachable from the LAN, never from the other apps.

## Commands

```
./mediastack.sh status meilisearch            # state and health
./mediastack.sh logs meilisearch              # warnings only (its log level)
./mediastack.sh rotate-secrets                # a new master key, proven (the old one refused)
```

Every option: [docs/commands.md](../../docs/commands.md).

## What mediastack sets up

- **Its master key** (`MEILI_MASTER_KEY`), generated once; `rotate-secrets`
  changes it and proves Meilisearch takes the new one and refuses the old.
- **Production mode, no analytics**, warnings-only logging.
- **Its limits**: `MEILI_MAX_INDEXING_MEMORY` (1 GB) and
  `MEILI_MAX_INDEXING_THREADS` (2), so indexing does not crowd out the
  rest of the stack.
- **A pinned version** (v1.34), not `latest`: its index format changes between
  versions.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| the index | `cache/meilisearch/` | no — rebuilt from Jellyfin's library; delete it freely |

## Known gaps

- **It keeps its index in memory**: a large library wants 12 GB or more of RAM
  for the whole stack (the README, "Requirements").

## Troubleshooting

- **After an upgrade it will not start** (an index from another version):
  delete `cache/meilisearch/` and start it — JellySearch rebuilds the index.
