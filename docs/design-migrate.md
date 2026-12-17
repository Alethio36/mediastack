# Design: `migrate` — a household moved onto mediastack, its history kept

*Status: **draft** (17 Dec 2026), for the owner's agreement — nothing
built. MVP step 15's verb (docs/roadmap.md). It brings together the
migration decisions of 15 Dec 2026, the September principles (roadmap,
"First-class migration") where they still stand, and the Jellyfin spike
of 16 Dec 2026 (docs/migration-existing.md, "Jellyfin: preparing a
library to move"). Section 12 lists what is still to decide.*

The official advice stays a clean rebuild. `migrate` is for a household
that wants to keep what it has: watched history, the arrs' libraries, the
torrents still seeding, the people. It moves an existing media stack — a
hand-kept compose file, an older layout of this project, an install on
another host — onto a fresh mediastack install, without damaging the old
one, with a way back until the household says it is done.

```
old stack (running) ──discover──► plan ──rehearse (copies, as often as needed)──► prepare ──► cutover ──► people join ──► finish
      └──────────────────────── untouched, kept stopped as the way back until finish ────────────────────────┘
```

## 1. Principles

- **Nothing old is damaged.** The old stack's configs are copied, never
  moved or edited; its media is read, never written, until cutover hands
  the media to the new stack. A rehearsal runs on copies. The only change
  to the old side is the operator's own, said beforehand: stopping it at
  cutover (and preparing Jellyfin's metadata files, §5).
- **Exactly one side writes the media.** Before cutover, the old stack;
  after, the new. A rehearsal never writes it: its download clients,
  searches and imports are off.
- **A real fix, never an alias.** Each app's stored paths are changed
  through that app's own supported route (its API, its own re-add), so the
  new stack runs on its own layout from day one. No container path kept
  alive to suit an old database; no database edited by hand.
- **No old secrets.** The old stack's admin accounts, API keys and tokens
  are not imported. The new stack makes its own (install's), companion
  apps are paired again. What the household itself supplied — indexer
  logins, a VPN account — is theirs and comes along.
- **Versions frozen for the move.** The old stack is updated first, then
  its auto-updaters (Watchtower and the like) stopped; the new stack runs
  the same app versions (or the next ones the carry is proven on), pinned
  until `finish`, then unpinned.
- **History kept, by each app's own data.** Watched state, favourites,
  positions, playlists, collections, skip segments; the arrs' libraries and
  history; the torrents. WatchState holds a copy of the watched state as
  the safety net.
- **People moved, not reset.** Each person's new account is tied to their
  old one before they join (`invite --for`); what they had arrives when
  they do. Old connections keep working for a while, with a warning.
- **General.** Discovery never assumes a layout. Each service's carry
  lives with the service (§4). A service mediastack does not ship is
  listed with generic advice, never refused.

## 2. The verb

| Step | What it does | Changes |
|---|---|---|
| `migrate discover --from PATH\|HOST:PATH` | Reads the old stack: its containers (`docker inspect`), images and versions, mounts, users, the apps' own APIs (read-only) | nothing; writes `local/migrate/discover.json` |
| `migrate plan` | The old service → new service map, the old paths → new paths, what each service's carry will do; the operator confirms and chooses | `local/migrate/plan.json` |
| `migrate rehearse` | The whole carry into this install from copies, the media read-only, downloads and searches off; judged (§9). Run as often as needed; `--reset` returns this install to fresh | this install only |
| `migrate prepare` | On the old stack, the steps that make the move cheap (§5): Jellyfin's missing metadata files written | the old stack's metadata files, said first |
| `migrate cutover` | Stops the old stack, copies its configs cold, carries every service, starts this one, verifies; the old hostname kept as an alias | the old stack stopped |
| `migrate carry <person>` | One person's history into their new account — run by itself when they join (§7) | this install |
| `migrate status` | Who has joined, what is waiting, the days left before `finish` | nothing |
| `migrate finish` | Ends the way back: the pins released, the alias removed, the export deleted; says what the old stack still holds (the operator removes it) | this install |

The source is a folder on this host or a host over SSH (`--from
host:/path`); every step after the copy is the same. Configs are copied
cold (the old app stopped: a live SQLite copy corrupts), in two phases —
the bulk while it runs, then the change while it is stopped.

## 3. What is carried, service by service

| Service | Carry | Why |
|---|---|---|
| Jellyfin | **A fresh Jellyfin**, scanned from the metadata files beside the media; each person's watched, favourite and position, playlists, collections and skip segments written through the API (§5) | An adopted database brings old admins, keys and plugin settings; a path change makes every item new anyway (its ID is a hash of its path); the API reads any version |
| Sonarr, Radarr (each instance), Lidarr | Config copied; then through their API: root folders replaced, every title's path changed in place (the editor, files not moved), download clients and paths set by `wire`; API key new | Their library and history are the household's; their own API re-paths without moving a file |
| Prowlarr | Config copied (the indexers and their logins); its links to the arrs set by `wire` | Indexers are the household's work |
| qBittorrent, Deluge, Transmission | **Each torrent added again through the client's API** from its `.torrent`, saving to its new path, paused, then checked against the files | The client's own route; no resume file edited; a check proves the data |
| Bazarr | Fresh | It rebuilds from the arrs; the subtitles are on disk already |
| Seerr | *To decide (§12)* | Its people are tied to Jellyfin's user IDs, which a fresh Jellyfin changes |
| WatchState | On the **old** stack first (the safety net, its first import reads what Jellyfin knows); on the new one afterwards, its copy compared with the carry | A second record of the watched state, kept by another tool |
| Kavita, Audiobookshelf, Navidrome, others shipped | Config copied as it is ("drag and drop"), unless the service's folder says otherwise | Most keep their state in one folder, with paths a remap fixes |
| A service mediastack does not ship | Listed: its folder, its image, generic advice; never refused, never carried | Not ours to promise |

Each service's carry lives in its own folder (September's three tiers):
nothing to declare for a config folder copied as it is; labels for a
service with media paths; a `migrate.sh` with the service's own steps
where code is needed (`<svc>_migrate_discover`, `_plan`, `_carry`,
`_verify`), found by name like every other per-service hook.

## 4. Paths

The plan holds one table: each old host folder → its new host folder (the
media's host path often stays the same — a NAS mount — and only the
container paths change). Everything a carry writes is worked out from that
table: an item's new path, so its new Jellyfin ID (no lookup); an arr
title's new path; a torrent's save path. A path the table does not cover
stops the plan, naming it.

## 5. Jellyfin

Proven on Jellyfin 12.4 (the spike, 16 Dec 2026), except where marked.

**Prepare** (on the old server, before cutover; any time):
- The library's metadata savers and "save artwork into media folders"
  on (docs/migration-existing.md); `prepare` checks them and says which
  folders the server cannot write.
- Items with no metadata file beside them: each re-saved through the API
  unchanged — an edit makes Jellyfin write its file from what it has, no
  internet. *To prove: that no field changes (people, tags, locked
  fields).*
- Trickplay beside the media if it exists (Jellyfin's own task moves it);
  if it does not, the new server makes it later.

**Export** (read-only, at cutover; also in every rehearsal): for each old
user, each item's played state, play count, last played, position and
favourite, by the item's path relative to its library; each playlist and
collection, its items by path; each item's media segments through
Jellyfin's core API (`GET /MediaSegments/{id}`, whatever made them).
Kept in `local/migrate/` until `finish` (mode 600: it is the household's
viewing history).

**Import:**
1. The fresh Jellyfin scans with its internet fetchers off: everything
   from the metadata files beside the media. Then the fetchers on.
2. Verified: every exported item has its new item (by path); a scan adds
   and removes nothing more.
3. Skip segments written through Intro Skipper's API to each new item
   (its automatic analysis off until done). *To prove (spike v4).*
4. Playlists and collections made again, their items by new ID.
5. Each person's history when they join (§7).

**Never:** the old server's library paths removed while the media is
there (Jellyfin then deletes each item's trickplay beside the media); a
person's history written before their account exists.

## 6. Rehearsal

The rehearsal is the carry, whole, into this install, judged, then
undone — as often as needed, while the old stack keeps serving.
- **The media**: read-only. On a filesystem that can clone (ZFS, btrfs),
  `plan` suggests a writable clone instead: free, and the arrs' checks see
  a real folder. Never the live media writable.
- **Off during a rehearsal**: download clients (no torrent starts),
  every arr's searches, RSS and imports, Seerr's requests, notifications
  to the household (the operator's ops stream says "rehearsal").
- **Judged**: §9's checks, and the time each step took — the cutover's
  downtime is known before the day.
- `--reset` returns this install to fresh (the stack's own restore point,
  taken before the first rehearsal).

## 7. People

- **`invite --for <old user>`**: the invitation carries the old account's
  name; when the person signs up, `migrate carry` writes their history to
  their new account by itself. The operator's own account is carried at
  cutover.
- **A banner** on the old Jellyfin before cutover, and on the new one
  after: the move's date, the new address, what to do (branding text,
  through the stack's own branding).
- **Doctor's list**: who has not joined yet, and the days left.
- **An optional deadline**: after it, the waiting history is kept until
  `finish`, and the operator is told who never came.
- **Old connections**: the old Jellyfin address kept as an alias of the
  new one until `finish`, every request through it logged and the people
  using it named to the operator; apps on old addresses are told by the
  banner.

## 8. Cutover and the way back

Cutover, in order: the banner's time comes; the old stack's last export;
the old stack stopped (its auto-updaters first); configs copied (the delta);
every carry; this stack up; verified (§9); the alias on. Any failure before
"up" stops with the old stack startable as it was.

**The way back, until `finish`**: this stack down, the old one up — its
configs were copied, never changed. What the household did on the new
stack since is lost there, except watched state: WatchState carries it
back. `finish` ends the window: the pins released (§1), the alias removed,
the export deleted; the old stack's folders are listed for the operator to
remove.

## 9. Verify

After every rehearsal and at cutover, each service's own counts against
the export:
- Jellyfin: items per library equal; each person's played and favourite
  counts equal once carried; playlists and collections equal; a scan adds
  and removes nothing.
- The arrs: titles equal; no title whose path does not exist; root
  folders only the new ones.
- Download clients: torrents equal; every one checked and complete (or as
  complete as before).
- doctor and `wire --verify` clean, as after any install.

A count that differs names the titles. Nothing is "probably fine".

## 10. What it never does

Writes the old media before cutover; deletes anything on the old side;
imports old secrets; edits an app's database; keeps a path alias for an
app; runs a rehearsal with downloads on; carries a service it does not
ship (it lists it).

## 11. Tests

Unit tests with stubs for every carry (as the rest of the stack). The
matrix (step 13, batch D): passes from made-up old stacks — an older
layout of this project, a hand-kept compose with other paths — installed
on the test box, migrated, judged by §9, nuked. The first real household
after them.

## 12. To decide

1. **Seerr**: fresh (its people join again from the new Jellyfin; open
   requests listed for the operator) — or carried, its people re-tied to
   the new Jellyfin users. *Recommended: fresh;* requests are short-lived,
   what was fulfilled is in the arrs.
2. **When a person's history is carried**: when they join (recommended:
   no account made for anyone before they sign up), or all at cutover into
   accounts made ahead.
3. **The alias's length**: until `finish` (recommended), or a fixed number
   of days.
4. **The first version's sources**: this host and a host over SSH, both
   (September's plan); or this host only (the old stack's folders reached
   by a mount), SSH after.
5. **Bazarr fresh** (recommended) or carried.
6. **Prepare's re-save**: to build only once the spike proves it changes no
   field; until then, `prepare` lists the items without a metadata file.
