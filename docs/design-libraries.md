# Design: the data layout, several library folders, and pools

*Status: built (9 Dec 2026), step 12a.8; proven on the test box and promoted
9 Dec 2026 (roadmap, 12a.8). Still for step 13: the two questions below (Jellyfin's watched state after a move — answered in part 16 Dec 2026, §7; Jellyfin
with an unreachable folder during a scan). Built differently from the text
below, on purpose: up asks before marking any empty unmarked folder, not only
an empty mountpoint (an unmounted drive leaves a plain empty folder); the
template is two parts (`data_tree`, `data_mark_write`), joined by
`add-pool` when it comes; the 5-minute check also watches `DATA_ROOT`'s own
marker, and stops every service mounting a missing folder, readers too (read from the
render), not a list by kind; doctor says where Kavita and Audiobookshelf
show a folder rather than reading their libraries. Since 12a.9
(docs/design-new-service.md) the table's writers and readers columns are a
label on each service, `mediastack.kinds`, so a service of yours takes part
too. It began as
"several library folders per media type" and grew, on the owner's questions,
into the layout around it: a contract for the data tree that holds for one
drive, several folders and a mergerfs pool alike; the kinds of media as one
table; a marker that identifies each data drive; a live proof that hardlinks
and moves still work. The owner's calls (8 Dec 2026): Jellyfin joins an extra
video folder to its kind's library; the stack makes and grants Navidrome's
library for an extra music folder; the arrs keep their one recycle bin; the
layout made open for later uses (the contract, the registry, the markers);
`add-pool` after this step.*

## Why

- **One folder per kind.** Each kind of media lives in `DATA_ROOT/media/<kind>`.
  A household whose films fill a drive, or whose 2010s sit on a NAS share, can
  only give Radarr and Jellyfin a second folder by hand in every app, where
  `wire --verify`, the manifest, deletion auditing and doctor never look.
- **Pools work today only by luck.** The layout already suits mergerfs (one
  root for everything that hardlinks or moves), but nothing says so, nothing
  checks a pool's settings, and a pool set up the wrong way quietly turns
  every import into a copy, or makes qBittorrent fail.
- **A kind is defined in six places.** `provision`'s lists, the `MEDIA_DIR_*`
  settings, fixed paths in Kavita's, Audiobookshelf's and Navidrome's
  fragments, the arrs' labels: Navidrome ignores `MEDIA_DIR_MUSIC` because of
  it. A new kind later would be a hunt.
- **The right disk is told by its device name.** `up` checks what `DATA_ROOT`
  is mounted from (`/dev/sdb1`); add a drive and it may be `sdc1` on the next
  boot. That gets worse with several folders and pools.

## Goals

- **An install without changes runs as today.** No migration for the layout;
  the new settings default to today's names.
- **The container paths are the contract.** Every app sees `/data/...` (Jellyfin
  `/media/...`); host paths are free to move, so drives, pools and root moves
  never touch an app's settings.
- **Hardlinks and atomic moves, proven, not assumed** — on every folder, on a
  single drive or a pool.
- **Never write to the wrong disk**, at `up` and while running.
- **Never lose media to the design**: nothing deletes a file; removing a folder
  is refused while an arr still has titles there.
- **Open for later uses**: a new kind is a row; a new tool that moves files has
  a place to stage them; a later change to the tree has a version to migrate from.

## 1. The layout contract

```
DATA_ROOT/                     the media root — one drive, or a pool. Apps see it as /data
  media/<kind>/                the libraries (names from MEDIA_DIR_*)
  media/<extra folder>/        an extra folder with no `path` (section 4)
  torrent/<category>/          downloads
  usenet/                      reserved: a usenet client's downloads, someday
  recycle/<arr>/               the arrs' bin (RECYCLE_ROOT, default here)
  intake/books/                LazyLibrarian's drop folder
  jellyfin/metadata/           Jellyfin's art, read-write to it alone (below)
  jellyfin/trickplay/          Jellyfin's seek-bar previews, the same
  .staging/                    reserved: a tool that writes then moves into place
  .mediastack-data             this drive's marker (section 3)

CONFIG_ROOT/  CACHE_ROOT/  TRANSCODE_ROOT/  BACKUP_ROOT/   — never on a pool (section 5)
```

- **Container paths are the contract, host paths are free.** No app is ever
  given a host path. That is what makes a drive swap, a pool or a root move an
  edit on the host alone. CI fails a fragment that gives an app that imports
  or moves files a second mount inside its `/data`.
- **One mount for everything that hardlinks or moves.** Each app that imports
  or moves files (the arrs, LazyLibrarian, Bazarr) gets `DATA_ROOT` as one
  mount. A second mount inside it breaks both hardlinks and renames, even on
  the same disk: the kernel refuses them between mount points. The download
  clients mount `torrent/` alone (they move only within it), as today.
- **The players read; the arrs write.** Jellyfin, ErsatzTV, Navidrome and
  Kavita mount the media read-only (Audiobookshelf writes its audiobooks' and
  podcasts' folders: it downloads podcasts itself). For Jellyfin this is the
  security boundary, not tidiness: it is the most exposed app — the
  household's, reached from the internet — and its record holds flaws that let
  a signed-in account, or a crafted video file, run code on the server
  (FFmpeg argument injection before 10.10.7 and again before 10.11.7, a
  subtitle-upload path traversal before 10.11.7, a decoder flaw shown on
  10.11.9). Taken over with a read-write library, every film could be deleted
  or encrypted; read-only, it reaches its own files. Its art and trickplay
  still belong with the media — large, made again, worthless without it — so
  they get folders of their own beside `media/` (`jellyfin/`), read-write to it
  alone, and no restore point carries them (services/jellyfin/README.md).
  Nothing of Jellyfin's is written into `media/`: no `.nfo`, no artwork, no
  trickplay; the arrs' own metadata files stay theirs to turn on.
- **Reserved names.** The stack owns `media/`, `torrent/`, `usenet/`,
  `recycle/`, `intake/`, `jellyfin/`, `.staging/` and `.mediastack-data` at the top of
  `DATA_ROOT`. Anything else there is the owner's and never touched; doctor
  names it as the owner's, once. A future use adds a reserved name to this
  list, never takes one of the owner's.
- **No renames of today's names.** `torrent/` stays `torrent/` (not TRaSH's
  `torrents/`): qBittorrent stores each seeding torrent's path and the arrs
  each title's, and a rename would relocate them all for nothing that works
  better.

## 2. The kinds of media, one table

`lib/kinds.tsv`, one row per kind; everything that knows a kind reads it, and
`check-registries` holds the fragments, `provision`, the manifest and doctor to it.

| Column | |
|---|---|
| `kind` | `movies`, `movies-4k`, `tv`, `tv-anime`, `music`, `books`, `audiobooks`, `podcasts`, `comics`, `manga`, `recordings` |
| `setting` | its folder's name setting: `MEDIA_DIR_MOVIES` … (new: `MEDIA_DIR_BOOKS`, `_AUDIOBOOKS`, `_PODCASTS`, `_COMICS`, `_MANGA`, `_RECORDINGS`; defaults today's names) |
| `category` | its download folder under `torrent/` (`movies`, `tv`, `music`, `books` …; `-` for none) |
| `writers` | the apps that file into it (`radarr`, `lazylibrarian`, `dispatcharr` …) |
| `readers` | the apps that show it, with the path each sees (`jellyfin:/media`, `kavita:/<name>`, `navidrome:/<name>` …) |
| `video` | yes for the kinds Bazarr and Jellyfin's video libraries take |

- A **fragment names a kind, not a path**: Kavita's `books` mount becomes the
  kind's folder by its setting, as the arrs' root folders already are. That
  fixes Navidrome's `MEDIA_DIR_MUSIC` (a render test reproduces it first).
- A **new kind later** — home videos, photos, an archive nobody has thought of —
  is a row and the app that reads it.

## 3. A marker on every data drive

Each media root carries `.mediastack-data`, written once by the stack:

```
id=<random, 16 hex>   role=data-root | pool-member | folder:<name>   layout=1   created=<date>
```

- **`up` checks the marker, not the device name.** `DATA_ROOT`'s id is recorded
  in `.env` (`DATA_ROOT_ID`, a script setting); an extra folder's in
  `local/state`. The right marker passes whatever device name the disk has
  today; a marker with another id, another role, or none at all (an empty
  mountpoint is the system disk) refuses to start, naming the folder and what
  it found.
- **First time:** with no recorded id, a marker already there with the right
  role is adopted (a restored host, a drive moved from another install of
  yours); with none, one is written — and when the folder is a mountpoint
  that is empty, `up` asks first, since an unmounted drive looks exactly so.
- **`layout=1` is the tree's version.** A later change to the layout migrates
  from a recorded version, never from a guess about what a drive holds.
- `DATA_ROOT_SOURCE` stays as the check for the other roots (configs, cache,
  transcodes, backups); for `DATA_ROOT` the marker replaces it.

## 4. Extra library folders

### The file and its format (shared with the backup destinations)

`custom/libraries.ini`. No file: today's layout. One format, one parser
(`lib/ini.sh`) and one checker for every owner-written file of this kind; the
backup destinations will be the second.

```
# custom/libraries.ini — extra library folders (docs/design-libraries.md)
[movies-2010s]
kind = movies

[movies-nas]
kind = movies
path = /mnt/nas/films
```

- **Grammar.** `[name]` starts a section; `key = value` sets a key; lines
  starting with `#` are comments; blank lines skipped. A value is the rest of
  the line, trimmed — no quotes, no escapes, no inline comments.
- **Strict.** An unknown key, a key or a section twice, a name outside
  `[a-z0-9][a-z0-9-]{0,30}`, or a line that is neither: refused, every problem
  at once with its line, as `.env`'s are. Nothing half-read is ever used.
- **Typed by a schema** beside its code, in `.env`'s schema columns, with
  `.env`'s types (`env_type_ok`).
- **No secrets.** A value that would be one names a `.env` setting instead.
- **Read where it is used** (`up`, `wire`, doctor, the manifest); a change
  takes effect at the next `up` and `wire`.

### A folder

| Key | | |
|---|---|---|
| `[name]` | required | its name in every app, chosen once (the arrs store full paths). Not a kind's folder name, not another section's |
| `kind` | required | a kind from `lib/kinds.tsv` |
| `path` | optional | where it is on this host. None: `DATA_ROOT/media/<name>`, inside the data root (on a pool, pooled) |
| `jellyfin` | optional | video kinds: `join` (default: the library that has the kind's main folder; none: one of its own) or `own` |
| `label` | optional | its own library's name, where it has one (`own`; Navidrome) |

- **No `path`: inside the data root.** No mount of its own; hardlinks and
  moves stay instant; on a pool, it is pooled.
- **A `path`: deliberately outside.** For a NAS share, or a drive kept apart.
  A bind of its own in every app of its kind (the overlay makes it); imports,
  moves and deletes there are copies, and `wire` and doctor say so. On a pool,
  a local drive joins the pool instead — the README says so, and doctor
  warns when a `path` folder is a local disk while `DATA_ROOT` is a pool.

### Where it appears

| App | What it gets | Who adds it |
|---|---|---|
| Radarr, Sonarr, Lidarr (each instance of the kind) | a root folder at `/data/media/<name>`; the main one stays the default | `wire` |
| Bazarr (video kinds) | the folder, read-write, at the same path | its one `/data` mount, or the overlay's bind |
| Jellyfin | `/media/<name>`, in the kind's library (`join`) or its own (`own`) | `wire` |
| Navidrome (music) | `/<name>`, read-only, a library of its own (one folder per library since 0.58) | `wire` makes it; people-sync grants it to everyone it lets open Navidrome |
| Kavita (books, comics, manga) | `/<name>`, read-only | the owner, in its Libraries screen (its libraries are the owner's) |
| Audiobookshelf (audiobooks, podcasts) | `/<name>` | the owner, in its library's folders |
| LazyLibrarian | nothing: it files into the main ebook and audiobook folders | — |
| Seerr | nothing: it requests into the arr's default root folder; another is chosen per request | — |

doctor names an extra folder that an app of its kind lacks as information
where the app's libraries are the owner's (Kavita, Audiobookshelf), as drift
where the stack made them.

## 5. Pools (mergerfs)

- **What gets pooled: `DATA_ROOT`, whole.** Media, downloads, the recycle bin,
  the drop folder: everything that hardlinks or moves stays on one tree. The
  other roots stay off it: `CONFIG_ROOT` holds SQLite databases that want a
  plain local disk; cache and transcodes want speed; backups want a different
  disk from what they back up.
- **The recommended settings** (the README, and what doctor checks):
  `category.create=mfs` — most free space, a folder's path cloned onto the
  drive a file is already on, so hardlinks and moves stay on one drive (a
  path-preserving policy keeps titles together but turns many imports into
  copies); `cache.files=off` on Linux 6.6 or newer, where the kernel gives a
  file the page cache when a program maps it, and `auto-full` before 6.6
  (qBittorrent and Transmission map files into memory, and fail on an older
  kernel without it) — mergerfs's own quickstart; a minimum free space per
  drive; the pool mounted before Docker starts, or the data root's marker
  holding the apps until it is (section 8).
- **doctor recognises a pool** (its filesystem is `fuse.mergerfs`) and checks:
  the create policy (warned, naming the setting, when it turns hardlinks into
  copies); `cache.files` (a failure while qBittorrent or Transmission runs on
  a kernel before 6.6); the boot order (a failure only with no marker
  recorded: containers restarted by Docker at boot would write into an empty
  mountpoint — a marked data root holds them); each member drive's free space, by its
  marker; the live probe (section 6) on the pool.
- **The template**: one function writes the stack's tree onto a folder — a new
  drive before it joins the pool — with the media group's ownership and its
  marker, never touching a file. `provision` uses it for `DATA_ROOT` today's way.
- **`add-pool`, after this step** (the roadmap): the guided setup — the current
  drive as the first member, more added, the fstab line with these settings,
  the mountpoint made immutable while nothing is mounted, ordered before
  Docker, layouts and duplicates checked first, read-only.

## 6. Hardlinks and atomic moves, proven

Both need the source and the target on one filesystem and one mount as the
container sees them (on a pool: one drive). The stack's moves: a delete into
the recycle bin, an arr moving a title between folders, an arr's rename on an
upgrade, LazyLibrarian's import from the drop folder, a download client's
move within `torrent/`.

**doctor's live probe**, inside one arr's container, for each folder: a small
file written in `/data/torrent/`, hardlinked into the folder (one inode, two
names), renamed into the recycle bin (the same inode: a move, not a copy),
removed. On the main folders and the extra folders without a `path`, a
failure is a FAIL (a split mount, a pool policy, a `RECYCLE_ROOT` elsewhere);
on a `path` folder the copies are expected and said. On a pool, it tests what
mergerfs does, not what its options say. Today's only check —
`configure`'s same-filesystem warning — stays.

## 7. Day to day

- **Adding a title**: the arr's default folder (the main one); another chosen
  when adding, or in Seerr's advanced options. Nothing balances by itself on
  separate folders; a pool balances by its policy.
- **Imports**: hardlinks inside the data root; copies into a `path` folder
  (the title takes the space twice while it seeds).
- **Deleting**: in the arr, as today; into its one bin — from a `path` folder,
  a copy (decided: the bin stays; it is what saves a mistaken delete). The
  manifest and auditing record it.
- **Moving a title between folders**: the arr's own move (its editor or Mass
  Editor, "move files"), never by hand. Jellyfin sees it leave one path and
  arrive in another. *Found 16 Dec 2026* (Jellyfin 12.4, the test box —
  docs/migration-existing.md): its watched state survives only when the old
  item is gone before the new one is first saved — Jellyfin reattaches a
  removed item's history (kept 90 days, by its IMDb/TMDb ID, a series' by
  TVDb/IMDb/custom only) on a new item's first save, never later. One scan
  sees both folders, so it depends on the order it walks them: not
  guaranteed. The removed item's trickplay is deleted with it, and is
  made again. WatchState is the backstop; a
  `wire`-time check (the move's titles, their state before and after) is
  for step 13.
- **Retiring a folder**: move its titles out in each arr; remove its section;
  `up` refuses while an arr still has titles there (naming them — an arr whose
  root folder vanishes marks every title missing and may search for them all
  again), else unmounts it, and `wire` removes the arrs' root folder,
  Jellyfin's path and the Navidrome library it made; doctor reminds of
  Kavita's and Audiobookshelf's. The books, audiobooks, comics, manga and
  podcasts kinds have no arr to ask: retiring theirs is allowed, warning what
  Kavita or Audiobookshelf will stop showing. Music: moving tracks between
  Navidrome libraries makes them new tracks (play counts and stars can go) —
  said before a music folder is retired. The files are never touched.
- **Renaming a folder**: a retire and an add.

## 8. A drive that goes missing

- **At `up`**: the marker (section 3).
- **While running**: the 5-minute check reads each `path` folder's marker and
  the pool's members. A folder gone: ops told, and every service that mounts
  it (the arrs of its kind, LazyLibrarian, Bazarr, and Jellyfin and the other
  readers) stopped — without asking, as the leak gate stops the VPN group: a
  write there goes to the system disk, and a library scan of an empty folder
  drops every title it cannot see (decided Dec 2026; the stress run's row 6
  checks it). A share that hangs (a hard mount, the NAS off) is only said:
  reads there wait, they see nothing missing. Once the marker is back, the
  same check starts them again on its own (the VPN group's through the
  supervisor and its gate) and tells ops; one another gone folder still
  holds stays held. With `add-mount`'s immutable
  mountpoint, a write that slips through fails anyway; doctor warns for a
  `path` on a mount `add-mount` did not make.
- **Docker holds them to it too** (20 Dec 2026): each service that mounts a
  folder held to a marker — the data root, a library folder of its own place,
  a folder of yours — also mounts that folder's `.mediastack-data`, read-only
  at `/.mediastack-marks/<name>`, with `create_host_path: false`. With the
  file gone Docker refuses to start the service — at boot, on a crash
  restart, by hand — and creates nothing in its place (proven on the test
  box: refused on restart and on a daemon restart, the path never made, and
  never started again by Docker when the file came back: the 5-minute check
  does that). So a box that boots before its NAS serves the media starts
  Pi-hole, the portal and the rest, and holds the media apps until the share
  is there. The mounts are written by `vpn_gen` into `local/vpn-overlay.yml`
  from each service's own mounts (`data_marks_items`): a service of yours, or
  a library folder's app, is held without a line of its own; only a folder
  whose marker is recorded, so a first `up` writes the overlay again once it
  has marked one. Doctor lists each folder — what it is on, its marker, the
  services that need it — and fails one mounting it without its marker.
  Every other bind below such a folder (a kind's folder, the downloads) and
  every library folder's bind is written the same way, never created: the
  test box found Docker making a refused service's other missing folders on
  the empty share before refusing it (21 Dec 2026). The stack makes those
  folders itself before any start (`provision`, the data tree), so Docker never
  has to; one that is missing refuses the start, by name.
- **Space**: doctor checks each filesystem once (folders on one drive counted
  together; a pool's members each), and ops hears when one runs low.
- **Permissions**: the folder must be the media group's; `provision` sets it
  inside the data root, and only checks and says on a share.

## 9. What watches the media

- **The manifest** walks every folder, main and extra; paths are relative to
  their folder, prefixed with its name (`movies-nas/…`), so the snapshot's
  format does not change. A file gone from one folder and arrived in another
  with the same name and size is a **move**, not a loss — or every arr move
  would tell ops of a loss.
- **Deletion auditing** watches each folder's host path (an audit rule each).
- **The checksum manifests** (Media monitoring, when built) take the same list.
- **`wire --verify`** reports an arr's missing root folder, Jellyfin's missing
  path or Navidrome's missing library as drift.

## Not in this design

- **Rebalancing titles already on separate folders**: the arrs' own move, by
  choice. A pool balances new files; `mergerfs.balance` is the owner's tool.
- **Redundancy**: a pool is not one. SnapRAID beside mergerfs is the
  household's to add (the README may say how).
- **A per-folder quality or profile**: a separate arr instance, as today.
- **Downloads on several drives** outside a pool: one download folder.
- **Markers for the other roots** (configs, cache, transcodes, backups): their
  device-name check stays; markers there later, if it proves fragile.

## Build order and costs

One batch, tested on the test box with an extra folder on the main drive and one on
a share made with `add-mount`:

1. `lib/kinds.tsv` and its checks; the fragments name kinds; the six new
   `MEDIA_DIR_*` settings (a schema bump); Navidrome's bug fixed, its render
   test first.
2. The markers and `DATA_ROOT_ID` (the first `up` writes or adopts it);
   `up`'s check; the template function.
3. `lib/ini.sh`: the parser, the checker, the schema; `custom/libraries.ini`.
4. The overlay's binds for `path` folders; `provision` for the others.
5. `wire`: the arrs' root folders, Jellyfin's paths, Navidrome's libraries
   (removal included); people-sync's grants.
6. doctor: the live probe, the pool checks, per-drive space, the reserved
   names; the 5-minute check's missing-drive stop.
7. The manifest's walk and its moves between folders; auditing's rules.
8. The README's layout contract, pools and SnapRAID notes; the roadmap.

The largest pieces are `wire`'s removal paths, the missing-drive stop and the
kinds registry's reach into every fragment. Each is cheaper now, while this
code is open, than retrofitted after validation.
