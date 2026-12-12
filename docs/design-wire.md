# Design: wire from each folder (MVP step 12b)

*Status: **proposed** (12 Dec 2026), for the owner's approval before any
code. The direction was agreed 11 Dec (roadmap, "Wire from each folder");
this settles the names, the contract and the order of the move.*

**The goal in one line:** each service folder says what it needs and offers;
`wire` connects whatever is enabled; the core names no service. A new
service — core, catalogue or a household's own — joins the portal,
notifications and the rest by its folder alone.

## 1. What wire does today

Two kinds of work are mixed in the 43 `wire_` functions:

- **A service setting itself up** — Jellyfin's libraries and transcode path,
  qBittorrent's settings, the arrs' root folders and naming, authentik's
  flows, Seerr's first run. Nothing of another service's involved, or only
  as an input. This stays as it is: the service's own code.
- **Two services joined** — and here the knowledge sits in the hubs:

| What joins them today | Where it is written |
|---|---|
| The order of everything | `WIRE_ROLES` in `lib/wire.sh` — 19 roles, order load-bearing, the reasons in comments |
| Download clients → arrs, Prowlarr, Cleanuparr; live TV → Jellyfin | Data already: `lib/roles.sh`, `services/<provider>/provides/<role>.<consumer>.json` — but `ROLES` and `ROLE_CONSUMERS` are lists in the core |
| Who writes whose address (re-pointed after a VPN toggle) | `WIRE_CALLERS` in `lib/addr.sh` |
| Saving and putting back what an app holds for a service on `disable` / `enable` | Adapters in each consumer's folder (`<consumer>_links`, `_link_drop`, `_link_restore`), driven by `lib/unwire.sh` — already by folder |
| Each app's OIDC client in the portal | Hand-written in `services/authentik/blueprints/mediastack-portal.yaml`, its secret in `services/authentik/env.tsv` |
| The portal's gate and dashboard cards | Gathered by label already (`mediastack.auth`, ours by slug prefix) |
| People following the portal | By label already (`mediastack.people: follow` → `<svc>_people_follow`) |
| Roles that write without observing | `WIRE_BLIND` in `lib/wire.sh` |
| Apps doctor knows | `DOCTOR_APPS` in `lib/doctor.sh` |

The last three rows show the shape that works: a label in the folder, a
function by a fixed name, the core finds them. 12b makes the rest look like
them. `scripts/check-core-names.sh` counts the cost today: 352 namings of a
service in core code.

## 2. Declarations: labels

On the service's main container in its `compose.yml`, checked against the
label catalogue (`lib/labels.tsv`) like every other `mediastack.*` label:

| Label | Value | Example |
|---|---|---|
| `mediastack.needs` | relation names, space-separated; a trailing `?` makes one optional | Kavita: `"sso?"`; Sonarr: `"download-client indexer? scan?"` |
| `mediastack.offers` | relation names it provides | qBittorrent: `"download-client"`; authentik: `"sso"` |
| `mediastack.after` | services whose own setup must finish first, where no relation says so | Seerr: `"jellyfin"` (it signs in with Jellyfin's admin) |
| `mediastack.wire.blind` | `true` when its setup writes without reading back | Bazarr, Seerr — replaces `WIRE_BLIND` |

- **Required or optional.** A required need that nothing enabled offers stops
  `wire` with the evidence ("Sonarr needs a download-client; none is
  enabled — enable qBittorrent, Deluge or Transmission"). An optional one is
  left, said once (Kavita without the portal keeps its own sign-in).
- **Why labels, not a file of its own:** the catalogue already checks them,
  documents them (docs/labels.md is generated from it), `new-service` writes
  them, and Docker shows them at runtime — the stack's existing discovery.
- **A format version:** `mediastack.labels: "1"` on every service from 12b.
  Nothing reads it yet; catalogues from other repositories will.

## 3. Relations: one registry, two shapes

`lib/relations.tsv` — every relation, defined once (as `lib/labels.tsv`
defines labels). A label naming a relation not in it fails at render.

| Column | Meaning |
|---|---|
| name | `download-client`, `sso`, … |
| shape | `pair` or `gather` |
| choose | `one` (the stack uses one provider — `DOWNLOAD_CLIENT` picks it, else priority order) or `all` |
| setting | the `.env` setting that picks, for `one` |
| meaning | one line, for docs and `doctor` |

**Pair** — a consumer holds an entry for a provider: Sonarr's download
client, Seerr's Radarr server, Prowlarr's FlareSolverr proxy. The code that
makes the entry lives **in the folder of the app whose API is called**,
named for that app and the relation:

```
<app>_<relation>_connect OTHER      # make or update the entry (by its name: never a twin)
<app>_<relation>_disconnect OTHER   # take it out, saved first (today's unwire: put back on connect)
<app>_<relation>_check OTHER        # say "would:" for what differs; rc 1 on drift
```

Usually that app is the consumer (Sonarr adds the download client); for some
it is the provider (Prowlarr adds an arr as an application). The relation's
row does not care: `wire` calls whichever function exists, and CI fails when
neither side has one. Provider-specific data stays as today's templates
(`services/<provider>/provides/<relation>.<consumer>.json`).

**Gather** — one provider collects from every enabled consumer: the portal's
OIDC clients and cards, Synapse's appservice list (generated whole —
design-matrix.md, section 2). Each consumer ships a fragment:

```
services/<consumer>/needs/<relation>.<provider>.<ext>    # e.g. services/kavita/needs/sso.authentik.yaml
<provider>_<relation>_gather CONSUMER...                   # desired state: these, ours only — the rest of ours removed
<provider>_<relation>_check CONSUMER...
```

A gather has no disconnect: leaving the list is the disconnect, and the
provider removes only what it made (today's cards: ours by slug prefix).
Quirks live in the fragment (Kavita's front-channel sign-out,
Audiobookshelf's phone redirect), not in a label language.

## 4. The loop

```
order: every enabled service; edges provider → consumer for each need, and
       each `mediastack.after`; sorted by tsort (a cycle stops wire, named)
for each service, in that order:
    <svc>_wire                              its own setup, if it has one
    for each relation it offers, shape gather:
        <svc>_<rel>_gather <its consumers>
    for each relation it needs, shape pair:
        pick the provider (choose: one → the setting or priority; all → each)
        <consumer>_<rel>_connect or <provider>_<rel>_connect
```

- **Providers first** falls out of the sort: authentik before Kavita,
  Jellyfin before Seerr, a download client before the arrs. Today's
  `WIRE_ROLES` comments become edges.
- **`wire --verify`** runs the same loop calling `_check`; **`wire <svc>`**
  runs that service's own setup and every relation it is in, either side.
- **`disable X`**: each pair X is in, `_disconnect` (saved, as today);
  each gather X is in, re-gathered without it. **`enable X`**: its loop
  entries; connect puts a saved entry back onto the one of its name.
- **VPN toggles**: X's callers are the consumers of what X offers —
  `WIRE_CALLERS` is derived, not kept.
- **Fixed hook names, found by presence:** `<svc>_wire`, `<svc>_ready`
  (replaces the readiness waits written into each role), `<svc>_people_follow`
  (already), `<svc>_in_use` (interruptions), `<svc>_doctor` (replaces
  `DOCTOR_APPS`), `<svc>_provision` (already).
- **Bash, `jq`, `tsort`.** Revisit the language only on evidence: the engine
  past ~800 lines, or `wire` slower by more than ~10 s.

## 5. The first relations

Every join between two services becomes a relation; a new *shape* or
fragment format needs two users first (the rule of two).

| Relation | Shape | Provider → consumers (today) | Note |
|---|---|---|---|
| `download-client` | pair, one | qBittorrent, Deluge, Transmission → arrs, Prowlarr, Cleanuparr; qBittorrent → LazyLibrarian | data already; qBittorrent's API keys arrive here (watchlist) |
| `live-tv` | pair, all | Dispatcharr → Jellyfin | data already |
| `indexer` | pair, all | Prowlarr → arrs, LazyLibrarian | Prowlarr's API called |
| `solver` | pair, one | FlareSolverr → Prowlarr | an indexer proxy |
| `scan` | pair, all | ClamAV → arrs, LazyLibrarian | the import gate |
| `notify` | pair, all | Apprise → authentik, Cleanuparr, Seerr, LazyLibrarian, Bazarr, Audiobookshelf | `WIRE_CALLERS[apprise]` today |
| `arr` | pair, all | arrs → Seerr, Bazarr, Cleanuparr | `WIRE_CALLERS[arr]` today |
| `media-server` | pair, one | Jellyfin → Seerr, Wizarr | JellySearch and WatchState reach it by their settings, not by wire, today |
| `sso` | gather, one | authentik ← Kavita, Audiobookshelf, Cleanuparr (later ErsatzTV, ROMM, MAS) | the hard one |
| `directory` | pair, one | authentik → Jellyfin (LDAP) | one consumer; a pair, no new shape |

The gate and cards and people-following are label-driven already and stay
as they are.

## 6. The move, in order (MVP 12b)

Each stage leaves the matrix's results unchanged; the old and new run side
by side until the last.

1. **This design, agreed.**
2. **The engine** — labels in the catalogue, `lib/relations.tsv`, the loop
   (beside `WIRE_ROLES`: a role moved to the loop leaves the list);
   `download-client` and `live-tv` onto it (already data). Proof: the passes
   that wire them (`--only 02-library,05-wide,06-wizarr-npm-transmission,04-edge-livetv,10-livetv-only`).
3. **The hard batch** — `sso` (authentik's per-app clients into
   `needs/sso.authentik.yaml` in each app's folder; its generated blueprint),
   `directory`, `notify`, `indexer`, `solver`, `scan`, `arr`,
   `media-server`; every disconnect written; every connect by name, never a
   twin (Prowlarr's since 11 Dec; Seerr's, Cleanuparr's and Jellyfin's
   put-backs can still make one). Proof: the full matrix, one round, with
   `--edge` (12-portal is the sso proof).
4. **The lists gone** — `WIRE_ROLES`, `WIRE_BLIND`, `WIRE_CALLERS`, `ROLES`,
   `ROLE_CONSUMERS`, `DOCTOR_APPS`; `check-core-names` a ceiling that may
   only fall; `new-service` writing `needs`/`offers`. Proof: the full
   matrix, two rounds.

An install the old wire set up needs nothing: every connect finds its entry
by name and leaves it as it is (the matrix's upgrade passes prove it in step
13).

## 7. Decisions for the owner

1. **Labels as the declaration** (section 2) — or a file of its own per folder.
   *Recommended: labels.*
2. **`?` for optional** (`"sso?"`) — or two labels, `needs` and `wants`.
   *Recommended: `?`.*
3. **The function lives where the API is called** (section 3) — not always
   the provider's folder, as first sketched; the name says whose API.
   *Recommended: as written.*
4. **The relation names** in section 5.
5. **Own services may declare needs** — a household's own app in `custom/`
   joins `sso` or `notify` by labels and a fragment (data only, as the
   catalogue's would). *Recommended: yes — that is the point of 12b.*

**Not decided here:** the catalogue tier and other repositories' catalogues
(after the MVP; roadmap).
