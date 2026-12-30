# Meilisearch — Jellyfin's instant search

Meilisearch makes Jellyfin's search instant and typo-tolerant: "strager
things" finds *Stranger Things*, an actor's name finds their films, a release
name finds its file. Jellyfin's own **Meilisearch plugin** keeps Meilisearch's
index in step with the library as it changes and asks it every search, in every
Jellyfin app — web, phones, TVs. People notice only that search got better.

## Turning it on

It is in the **standard** pick (as *instant search*); otherwise:

```
./mediastack.sh enable meilisearch
```

It brings Jellyfin with it. There is nothing to set: `wire` installs the plugin
into Jellyfin and builds the first index. It works with Traefik, NPM or no
proxy at all — the plugin runs inside Jellyfin.

It publishes no port, and sits on a private, internal network with Jellyfin
alone — never reachable from the LAN, never from the other apps.

## Commands

The ones that touch search; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status meilisearch            # state and health
./mediastack.sh logs meilisearch              # warnings only (its log level)
./mediastack.sh wire jellyfin                 # the plugin installed, pointed here, its first index started
./mediastack.sh rotate-secrets                # a new master key, proven (the old one refused); wire hands the plugin its new key
./mediastack.sh disable meilisearch           # off; Jellyfin's own search again
```

## What mediastack sets up

- **Jellyfin's Meilisearch plugin** (by Shadowghost, the author of Jellyfin's
  own interface for search plugins — jellyfin/jellyfin#16121), from its
  **stable** feed alone: `wire` lists that feed among Jellyfin's plugin
  repositories, installs the plugin, and restarts Jellyfin once to load it
  (asking first if someone is watching).
- **Its settings**: Meilisearch's address as Jellyfin reaches it, its index
  (`jellyfin`), real-time sync and its health monitor on. The rest of its page
  (synonyms such as `lotr=lord of the rings`, the matching strategy, the
  minimum score) is yours: Jellyfin's Dashboard → Plugins → Meilisearch.
- **A key of its own**, never the master key: limited to its index and the one
  it rebuilds into, with only what the plugin uses (search, its documents, its
  settings, its tasks, creating and swapping its indexes, reading their stats).
  Its value comes from the master key, so after `rotate-secrets` the next
  `wire` hands the plugin the new one.
- **The first index**, started by `wire` while the index is empty (Jellyfin's
  Scheduled Tasks → *Rebuild Meilisearch Index* shows its progress). After
  that the plugin keeps it current itself: an item added, changed or removed
  is in search within seconds, a sweep runs after every library scan and every
  hour, and a full rebuild goes into a second index swapped in when done — the
  live one is never empty.
- **Its master key** (`MEILI_MASTER_KEY`), generated once; `rotate-secrets`
  changes it and proves Meilisearch takes the new one and refuses the old.
- **Production mode, no analytics**, warnings-only logging.
- **Its limits**: `MEILI_MAX_INDEXING_MEMORY` (1 GB) and
  `MEILI_MAX_INDEXING_THREADS` (2), so indexing does not crowd out the
  rest of the stack.
- **A pinned version** (v1.34), not `latest`: its index format changes between
  versions.
- **The plugin's updates** come with Jellyfin's other plugins in the update run
  (`JELLYFIN_PLUGIN_UPDATES`), from its stable feed.

## When something is down

Jellyfin asks the plugin and its own search side by side, and takes the
plugin's answer when it has one. With Meilisearch stopped, the plugin not
loaded, or the index empty, search is Jellyfin's own — slower, and strict
about spelling — never nothing. `doctor` says which.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| the index | `cache/meilisearch/` | no — rebuilt from Jellyfin's library; delete it freely |
| the plugin, its settings and key | Jellyfin's config (`config/jellyfin/plugins/`) | yes, with Jellyfin's |

## Known gaps

- **The plugin is not Jellyfin's own project**: it comes from its author's
  repository, and it is built for Jellyfin 12. A Jellyfin release it has no
  build for leaves it not loaded — search falls back to Jellyfin's own, and
  `doctor` names it. The update run holds nothing for it (it is not needed for
  anyone to sign in or watch); ops is told before such a Jellyfin update.
- **It keeps its index in memory**: a large library wants 12 GB or more of RAM
  for the whole stack (the README, "Requirements"). The first index of a large
  library takes a while — Jellyfin's own search answers meanwhile.
- **Jellyfin fetches the plugin's list from GitHub**
  (raw.githubusercontent.com) when it looks for updates
  ([docs/privacy.md](../../docs/privacy.md)).

## Troubleshooting

- `./mediastack.sh doctor` — the plugin loaded, reaching Meilisearch with its
  key, and how many items its index holds.
- **Search finds nothing new / finds things only by exact spelling**: the
  plugin is not answering — `doctor`; then `./mediastack.sh wire jellyfin`.
- **After an upgrade it will not start** (an index from another version):
  delete `cache/meilisearch/` and start it, then `./mediastack.sh wire
  jellyfin` — it builds the index again.
- **An index named `jellyfin_rebuild` in Meilisearch**: a rebuild was
  interrupted; harmless — the next rebuild clears it.
