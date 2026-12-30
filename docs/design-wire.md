# Design: wire from each folder (MVP step 12b)

*Status: **agreed** (12 Dec 2026 — the owner's five decisions, section 7).
The direction was agreed 11 Dec (roadmap, "Wire from each folder"); this
settles the declaration, the names, the contract and the order of the move.*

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

The rows already by folder or label — the put-back adapters, the gate and
cards, people following — show the shape that works: a declaration in the
folder, a function by a fixed name, the core finds them. 12b makes the rest look like
them. `scripts/check-core-names.sh` counts the cost today: 352 namings of a
service in core code.

## 2. Declarations: a file in each folder

Each service folder gets `wire.tsv` — what the service needs, wants, offers
and must come after, one line each, tab-separated like the stack's other
tables (`env.tsv`, `lib/kinds.tsv`):

```
format	1
need	download-client
want	indexer
want	virus-scan
offer	media-manager
after	jellyfin
blind
```

| Line | Meaning | Example |
|---|---|---|
| `format N` | the file's format version — first line, always | `format	1` |
| `need RELATION` | required: nothing enabled offers it → `wire` stops, with the evidence | Sonarr: `need	download-client` |
| `want RELATION` | optional: connected when something offers it; when nothing does, undone where the pair has disconnect code (ClamAV off: the gate off), else left quietly (every wire would say it; `explain` shows it) | Kavita: `want	sign-in` |
| `offer RELATION` | it provides this | qBittorrent: `offer	download-client` |
| `after SERVICE` | its own setup must wait for that one's, where no relation says so | Seerr: `after	jellyfin` (it signs in with Jellyfin's admin) |
| `family NAME` | its relation code and templates go by NAME — several services sharing one code (*added 12 Dec 2026, stage 2*) | the arr instances: `family	arr` (`arr_download_client_connect`, `download-client.arr.json`) |
| `blind` | its setup writes without reading back | Bazarr, Seerr — replaces `WIRE_BLIND` |

- **A wrong line stops `wire` before anything is called:** an unknown word,
  a relation `lib/relations.tsv` does not define, a service that does not
  exist in `after`, a missing or newer `format` — each named with its file
  and line. Nothing is guessed.
- **Why a file, not labels** (the owner's call): one place to read
  everything a service relates to, and room to grow — a new kind of line or
  a column later (the backup engine's per-service declarations can live here
  too) without squeezing structure into a label's string.
- **Need and want, not one word with a mark** (the owner's call): the
  difference between "cannot work without" and "better with" is a word you
  read, not a character you might miss.
- **Its quirks beside it,** in a `wire/` folder (section 3).
- **Where it is found:** `services/<svc>/wire.tsv` for the stack's own,
  `custom/services/<svc>/wire.tsv` for a household's (section 6); a service
  without one relates to nothing — its own setup still runs.
- **Documented from the registry:** the relations table in
  `docs/adding-a-service.md` is generated from `lib/relations.tsv`
  (`scripts/relations-doc.sh`, as the label table is from the label
  catalogue), so each relation's meaning is written once.
- **Read when wire needs it,** once per run: a verb that never wires never
  reads them, so a broken file of a household's cannot stop `doctor` or
  `uninstall`.

## 3. Relations: one registry, two shapes

`lib/relations.tsv` — every relation, defined once (as `lib/labels.tsv`
defines labels). A `wire.tsv` naming a relation not in it stops `wire`, named.

| Column | Meaning |
|---|---|
| name | `download-client`, `sign-in`, … |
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
services/<consumer>/wire/<relation>.<provider>.<ext>     # e.g. services/kavita/wire/sign-in.authentik.yaml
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
       each `after` line; sorted by tsort (a cycle stops wire, named)
for each service, in that order:
    <svc>_wire                              its own setup, if it has one
    for each relation it offers, shape gather:
        <svc>_<rel>_gather <its consumers>
    for each relation it needs or wants, shape pair:
        pick the provider (choose: one → the setting or priority; all → each)
        <consumer>_<rel>_connect or <provider>_<rel>_connect
```

- **The order falls out of the sort:** the app whose API is called connects
  once the other side's own setup is done — a download client before the
  arrs (the arr's code reads its settings), but the arrs before Prowlarr
  (Prowlarr's code registers them, with their keys) — `rel_edges`;
  *corrected 13 Dec 2026, when indexer moved: "providers first" holds only
  where the consumer's code runs.* Today's `WIRE_ROLES` comments become
  edges.
- **`wire --verify`** runs the same loop calling `_check`; **`wire <svc>`**
  runs that service's own setup and every relation it is in, either side.
- **`disable X`**: each pair X is in, `_disconnect` (saved, as today);
  each gather X is in, re-gathered without it. **`enable X`**: its loop
  entries; connect puts a saved entry back onto the one of its name.
- **VPN toggles**: X's callers are the consumers of what X offers —
  `WIRE_CALLERS` is derived, not kept. *As built (4b, 14 Dec 2026): not even
  derived — `up` runs `wire X`, whose pairs are every one X is in, either
  side, so whoever holds X's address re-points it; no column says whose
  address an entry holds.*
- **Fixed hook names, found by presence:** `<svc>_wire`, `<svc>_ready`
  (replaces the readiness waits written into each role), `<svc>_people_follow`
  (already), `<svc>_in_use` (interruptions), `<svc>_doctor` (replaces
  `DOCTOR_APPS`), `<svc>_provision` (already). *As built (4b):* by family —
  `<family>_wire`; `<family>_session` (the readiness wait and the sign-in in
  one, for `wire` of another service whose pairs its code connects —
  Jellyfin, Seerr, Audiobookshelf, Wizarr, LazyLibrarian), not `_ready`;
  and `<family>_wire_done`, the steps that must follow its connects (Seerr's
  first-run initialise, last so one that stopped half-way runs as a
  bootstrap again; Cleanuparr's cleaners, after its clients and arrs, as
  before). A step that must stop what follows says `wire_halt`, never
  `return 1` (the error trap would end the run): a setup or session that
  halts has no session this run, and the pairs its code connects wait; a
  connect that halts stops its app's remaining pairs and done hook.
- **Bash, `jq`, `tsort`.** Revisit the language only on evidence: the engine
  past ~800 lines, or `wire` slower by more than ~10 s.

## 5. The first relations

Every join between two services becomes a relation; a new *shape* or
fragment format needs two users first (the rule of two). Named for what is
offered, in plain words — no app names, no jargon a newcomer would have to
look up — and hard to change once written (a rename is a migration).

| Relation | Shape | Provider → consumers (today) | Note |
|---|---|---|---|
| `download-client` | pair, one | qBittorrent, Deluge, Transmission → the arrs, Prowlarr, Cleanuparr; qBittorrent → LazyLibrarian | data already; qBittorrent's API key in place of its login where the app has the field (`arr_dl_keyed`: Lidarr and LazyLibrarian have none) |
| `live-tv` | pair, one | Dispatcharr, ErsatzTV → Jellyfin | data already; the first in priority order, as today |
| `indexer` | pair, all | Prowlarr → the arrs, LazyLibrarian | the arrs' own word; Prowlarr's API called |
| `captcha-solver` | pair, one | FlareSolverr → Prowlarr | Prowlarr calls it an indexer proxy |
| `virus-scan` | pair, all | ClamAV → the arrs, LazyLibrarian | the import gate |
| `notifications` | pair, all | Apprise → authentik, Cleanuparr, Seerr, LazyLibrarian, Bazarr, Audiobookshelf | `WIRE_CALLERS[apprise]` today |
| `media-manager` | pair, all | Sonarr, Radarr, Lidarr and their instances → Seerr, Bazarr, Cleanuparr | `WIRE_CALLERS[arr]` today |
| `media-server` | pair, one | Jellyfin → Seerr, Wizarr | WatchState reaches it by its settings, not by wire, today; search is Jellyfin's own plugin, pointed at Meilisearch by `wire jellyfin` |
| `sign-in` | gather, one | authentik ← Kavita, Audiobookshelf, Cleanuparr (later ErsatzTV, ROMM, MAS) | OIDC; the hard one |
| `user-directory` | pair, one | authentik → Jellyfin | LDAP; one consumer, a pair, no new shape |

The gate and cards and people-following are label-driven already and stay
as they are.

## 6. The move, in order (MVP 12b)

Each stage leaves the matrix's results unchanged; the old and new run side
by side until the last.

1. **This design, agreed.**
2. **The engine** — `wire.tsv` and its reader (`lib/wirefile.sh`),
   `lib/relations.tsv`, `relation_connect` and the order (`rel_order`,
   `tsort`); `download-client` and `live-tv` onto it — the role tables
   (`ROLES`, `ROLE_CONSUMERS`, `ROLE_SETTING`) gone, read from the files.
   *Refined when built (12 Dec 2026):* each consumer's own setup still calls
   its connect where it called its step before — through `relation_connect`
   — and CI checks the order the files give against `WIRE_ROLES`; the loop
   takes over driving in stage 4, once every relation is declared, so the
   order changes once, not per stage. Connects take only PROVIDER CONSUMER:
   Jellyfin's still reads the admin session `wire jellyfin` opened (stage 4:
   a connect signs in itself). Proof: the passes that wire them
   (`--only 02-library,05-wide,06-wizarr-npm-transmission,04-edge-livetv,10-livetv-only`).
3. **The hard batch** — `sign-in` (authentik's per-app clients into
   `wire/sign-in.authentik.yaml` in each app's folder; its generated
   blueprint), `user-directory`, `notifications`, `indexer`,
   `captcha-solver`, `virus-scan`, `media-manager`, `media-server`; every disconnect written; every connect by name, never a
   twin (Prowlarr's since 11 Dec; Seerr's, Cleanuparr's and Jellyfin's
   put-backs can still make one). Proof: the full matrix, one round, with
   `--edge` (12-portal is the sign-in proof).
   *Built in three batches (13 Dec 2026):* 3a `indexer`, `captcha-solver`;
   3b `virus-scan`, `notifications`, `media-manager`, `media-server` (a want
   with nothing enabled undoes the pair where disconnect code exists); 3c
   `sign-in`, `user-directory`, and the put-backs by name. `sign-in` gathers
   into the one blueprint authentik applies, not a second one: an app's
   entries refer to the portal's (its admin group), and the apply
   machinery (its status by the file's hash, the wait, the dry run) stays
   one. Values are filled in when gathered (`{{self.url}}`,
   `{{env.NAME}}`), not read from the worker's environment, so authentik's
   compose names no app; the file holds the client secrets, readable by
   authentik alone. Gathered for the enabled apps, so an app's client
   arrives when it is enabled (its `enable` runs authentik's prepare); a
   client of an app disabled since stays in authentik unused, as all three
   did before. A household's own service wanting sign-in is left out, said,
   until stage 4 checks fragments before they are applied (section 6a).
   qBittorrent's API keys waited for a live probe — done 15 Dec 2026
   (qBittorrent 5.3.1): `POST /api/v2/app/rotateAPIKey` makes one
   (`{"apiKey":"qbt_…"}`), `web_ui_api_key` in its preferences holds it, a
   Bearer header signs in with it; Sonarr, Radarr and Prowlarr take it in an
   `apiKey` field with the login empty (both at once are refused), Cleanuparr
   in `apiKey`. Built the same day: the key made only when qBittorrent has
   none, one made in its WebUI followed; each client given it once, listed in
   state (`role-key-given-qbittorrent`), the list emptied when the key changes.
4. **The lists gone, the loop driving** — `WIRE_ROLES`, `WIRE_BLIND`,
   `WIRE_CALLERS`, `DOCTOR_APPS` (`ROLES` and `ROLE_CONSUMERS` went in stage
   2); every connect signing in itself; `check-core-names` a ceiling that may
   only fall; `new-service` writing a `wire.tsv`; `docs/your-own-app.md`'s
   part on joining (section 6a). Proof: the full
   matrix, two rounds.
   *Split when built (14 Dec 2026):* **4a** — the lists that only needed
   reading from the folders: `DOCTOR_APPS` (each `<svc>_doctor` found by
   its name, run once per doctor run; a section that runs one in its own
   place says so with `doctor_own`), `WIRE_BLIND` (a `blind` line); and the
   check that nothing passes quietly: a relation with an enabled provider
   and none picked is a wire failure (the 13 Dec bug that left Prowlarr's
   FlareSolverr proxy unconnected, unnoticed, would have failed the first
   wire). **4b** — the loop driving: `WIRE_ROLES` gone (the order from the
   files), the connects called by the loop and signing in themselves,
   `WIRE_CALLERS` derived — which needs, per relation, whose address an
   entry holds (the provider's, or both: Prowlarr's apps), and LazyLibrarian's
   one config.ini write carrying several relations declared, or its callers
   are lost; and a household's own services joining (templates read from
   `custom/services/`, fragments checked before applied), with `new-service`
   writing a `wire.tsv` and `docs/your-own-app.md`'s part on joining —
   written once joining works, not before.
   *4b built (14 Dec 2026):* the loop drives (`wire_run`, `lib/wire.sh`): a
   turn per family in `rel_order`, each pair at the turn of whichever of its
   consumer and picked providers comes last — where the edges put the app
   whose code connects it. `wire <family>` is its setup and every pair it is
   in, either side (`wire qbit` and `wire panel` are `qbittorrent` and
   `olivetin` now); a VPN toggle runs it for the moved one. Found building it:
   Prowlarr's hub entries move to its own side (Apprise's side put Prowlarr
   after Apprise, Apprise after LazyLibrarian, LazyLibrarian after Prowlarr: a
   cycle); LazyLibrarian's client comes from each client's template
   (`provides/download-client.lazylibrarian.json`), its one `config.ini`
   write carrying both relations (`ll_settings_once`); a template's settings
   reach jq on its stdin, never its command line (they hold passwords).
   Household services joining is **4c**.
   *4c built (14 Dec 2026):* a household's own provider's templates are read
   from its folder (`role_file` by the `wire.tsv`'s folder), checked before
   use — one the stack's providers ship for a consumer it must ship too,
   valid, its placeholders known — else said once and left out, never a
   failure. Its sign-in is a blueprint of its own (`own-<name>.yaml`, mode
   600), never gathered into the portal's: refused before it is written for
   `!Env`/`!File`, for no entry, or for a name it makes or takes over
   (`identifiers`, `client_id`, `slug`) that does not carry its service's;
   filled from its own `env.tsv` only; its apply read back by its own name
   and said — a failure is a warning, the portal untouched. Joining is said
   once ever (local/state `wire-own-joined`) and listed by doctor;
   `new-service` writes a `wire.tsv` joining nothing, what it can join as
   comments; `docs/your-own-app.md` has the joining part, with a worked
   OIDC example.

An install the old wire set up needs nothing: every connect finds its entry
by name and leaves it as it is (the matrix's upgrade passes prove it in step
13).

## 6a. A household's own services — best effort

A household's own app (`custom/services/<name>/`, added with
`new-service`) can join as a core service does: a `wire.tsv`, and a
fragment where the relation is a gather. **Data only:** a file and
fragments, never code of its own that runs with the stack's rights (its
`<svc>_wire` code stays the household's own, as today). So it joins where
the code that connects lives on the stack's side:
- **as a consumer of a gather** — portal sign-in for its web page (the
  portal collects its fragment);
- **as a provider with templates** — a download client of its own, which the
  arrs reach from its `provides/` templates like qBittorrent's;
- **by a setting its compose reads,** where a relation defines one — its
  alerts through Apprise as an address in its environment (to design with
  `notifications`, stage 3).

It cannot join where connecting means calling *its* API (the stack has no
code for an app it does not know): such a line is refused, named, and left
out.

It is **best effort**, and said so:
- **On the terminal,** when `wire` connects one: "your own service 'x' joins
  sign-in — best effort: checked before it is applied; when it breaks, the
  stack's own services are kept working (docs/your-own-app.md)". Once per
  service and relation, not every run.
- **In `doctor`,** each own service's joins listed as info, with the same
  words.
- **Checked before applied:** a fragment the gatherer cannot use — wrong
  format, a redirect or name that collides with a core service's, a field
  the gatherer does not know — is refused, named with its file, and left
  out; the gather goes on with everything else. One household app can never
  take the portal's sign-in down for the rest.
- **A need it cannot have** (nothing enabled offers it) fails that service's
  wiring, named, never the run's.
- **Documented in full** in `docs/your-own-app.md`: what `wire.tsv` is, each
  line, each relation an own service can join and what it must bring (the
  fragment's fields, with a worked example per relation — a web app behind
  the portal by OIDC, an app sending alerts through Apprise), what "best
  effort" means (checked, refused cleanly, not tested by the matrix), what
  to do when a join is refused, and how to leave a relation (delete the
  line; `wire` takes it out).
- **Proof:** CI checks the refusals against broken fragments; the matrix
  gets an own service that joins sign-in and notifications (a step-13
  pass already planned: own services).

## 7. Decisions (the owner's, 12 Dec 2026)

1. **A file of its own per folder** (`wire.tsv`), not labels — room to grow
   (section 2).
2. **`need` and `want`** — two words, not a mark (section 2).
3. **The function lives where the API is called** — the name says whose API
   (section 3).
4. **The relation names** in section 5 — plain words, no jargon:
   `captcha-solver`, `virus-scan`, `notifications`, `media-manager`,
   `sign-in`, `user-directory` replace the first draft's `solver`, `scan`,
   `notify`, `arr`, `sso`, `directory`.
5. **A household's own services join, best effort** — warned on the terminal
   and in doctor, checked and refused cleanly, documented in full (section
   6a).

**Not decided here:** the catalogue tier and other repositories' catalogues
(after the MVP; roadmap). Whether link networks (`lib/networks.tsv`) later
follow from relations — two services joined by a relation are the two that
need a network path — is for after 12b.
