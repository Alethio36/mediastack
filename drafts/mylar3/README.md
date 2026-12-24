# Mylar3 — comics, filed for Kavita — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 24 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`c53cff1`; LinuxServer's `mylar3` image `v0.10.0-ls263`, built from the
community fork mylar3 moved to in 2026. **Images are tags, not digests**:
`scripts/check-registries.sh` pins them when it ships. Layout:
[docs/library-layouts.md](../../docs/library-layouts.md) "Comics".

Mylar3 watches comic series, finds new issues, downloads them, and files
them with Comic Vine's metadata written into each archive (ComicInfo.xml).
Kavita shows them. The owner's call (Dec 2026): Mylar3 is the comics pick,
Kavita serves.

## Decisions

- **An importer, like the arrs:** `DATA_ROOT` whole at `/data`, its downloads
  in `torrent/comics/` (the kind's category, new: `comics` has none today),
  hardlinked into `media/comics/`.
- **Behind the VPN by default,** toggle-able: it searches indexers and
  downloads.
- **An admin tool,** behind the portal, admins only. Requests stay with the
  admins until a request app covers comics (SeerrNG, if it matures: the
  watchlist).
- **Kavita reads with its Comic Vine library type,** pointed at the comics
  folder: ComicInfo.xml first, then the series folder's
  `Series (Volume Year)` name. Kavita's libraries stay the household's to
  make (libraries.md): its README gets the steps.
- **Direct downloads (GetComics and the like) off:** Mylar3 can download from
  sites directly; whether to is the household's call in its settings, not a
  default the stack sets.

## Done

- `compose.yml` — the importer pattern, port 8090, `comics-admin.<domain>`
  (Kavita keeps `comics.` if it ever wants it), behind the VPN toggle.
- `wire.tsv` — wants a download client, indexers, the virus scan,
  notifications. Not an arr: no `family arr`, no media-manager offer.
- `env.tsv` — its API key (generated, read from its config), and **the
  household's Comic Vine API key**, asked by configure: Mylar3 matches
  nothing without one. It is the household's own key, so rotate-secrets
  leaves it alone.

## Not done

- **wire's half** (`mylar3.sh`): its config.ini before first start (the
  API key, the Comic Vine key, the comics folder as its destination, its
  folder format `$Series ($Year)`, ComicInfo.xml on, the download client
  with category `comics`); Prowlarr's app sync for Mylar.
- **Its own login** under the gate: set or off (one login is enough behind
  the portal; decide as the arrs' shared login is decided).
- **The health check** on a lighter endpoint than its home page.
- **Error labels** checked against its log lines.

## Shipping it — what changes outside this folder

- `lib/kinds.tsv` — `comics` gets a download category: `comics`
- `lib/env.schema.tsv`, `.env.example` — `MYLAR3_UID`, `MYLAR3_UPDATE`; a
  schema bump and its migration
- `docker-compose.yml` — its `compose.yml` in the include list
- `services/prowlarr` — Mylar as a Prowlarr app (the sync it already does for
  the arrs)
- an icon with its licence entry
- the matrix: a fixture that runs it; snapshots regenerated
