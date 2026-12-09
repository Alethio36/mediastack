# Design: several library folders per media type

*Status: design settled (8 Dec 2026), step 12a.8; nothing built. It settles
what the roadmap left open (Storage layout): the file and its format, which
the backup destinations will share; where an extra folder appears in each
app; mounts on another drive; the recycle bin; a missing drive; removing a
folder. The owner's three calls (8 Dec 2026): Jellyfin joins an extra video
folder to its kind's library by default; the stack makes Navidrome's library
for an extra music folder and grants it; the arrs keep their one recycle bin.*

## Why

- **One folder per kind today.** Each kind of media lives in
  `DATA_ROOT/media/<kind>` (`MEDIA_DIR_MOVIES` and the like name it). A
  household whose films fill one drive, or that keeps the 2010s on a NAS
  share, has no way to give Radarr and Jellyfin a second folder short of doing
  it by hand in every app, where `wire --verify` cannot see it and the
  manifest, deletion auditing and doctor never look.
- **Pooling is not ours.** mergerfs and the like stay a host decision (the
  roadmap's "No mergerfs in the tooling"): the stack already runs on a pool
  the owner builds. This design is for separate folders the owner wants to
  stay separate.

## Goals

- **An absent file changes nothing.** No migration: an install without
  `custom/libraries.ini` runs exactly as today.
- **One name, the same path everywhere.** An extra folder gets a short name,
  chosen once (the arrs store full paths), and appears at that name in every
  app of its kind. No app maps paths.
- **Never write to the wrong disk.** A folder on another drive that is not
  mounted stops `up`, as `DATA_ROOT` does today.
- **Never lose media to the design.** Nothing deletes a file; removing a
  folder from the file is refused while an app still holds titles there.
- **Everything that watches the media watches every folder**: the manifest,
  deletion auditing, doctor's space and permission checks, `wire --verify`.

## The file format (shared with the backup destinations)

One format, one parser (`lib/ini.sh`), one checker, for every owner-written
file of this kind in `custom/`. The backup destinations will be the second.

```
# custom/libraries.ini — extra library folders (docs/design-libraries.md)
[movies-disk2]
kind = movies
path = /mnt/disk2/movies

[tv-old]
kind = tv
```

- **Grammar.** `[name]` starts a section; `key = value` sets a key in it;
  lines starting with `#` are comments; blank lines are skipped. A value is
  the rest of the line, trimmed: no quotes, no escapes, no inline comments (a
  `#` in a value is part of the value). Nothing before the first section.
- **Strict.** An unknown key, a key twice in a section, a section twice, a
  section name outside `[a-z0-9][a-z0-9-]{0,30}`, or a line that is neither
  is refused, all problems listed at once, naming the line, as `.env`'s are
  (`env_validate`). Nothing half-read is ever used.
- **Typed by a schema.** Each file has a schema beside its code, in the
  columns `.env`'s schema uses: key, type, required, default, meaning. The
  types are `.env`'s (`env_type_ok`: `path`, `enum:a|b`, `dirname` …), so a
  value is checked the same way in both.
- **No secrets.** A value that would be one (a destination's password, its
  key) names a `.env` setting instead, and `.env`'s secret rule covers it.
  `custom/` is in every restore point, and is the owner's to share.
- **Read where it is used.** `up`, `wire`, doctor and the manifest read it
  through the parser; a change takes effect at the next `up` (and `wire` for
  the apps), as `.env` does.

## A library folder

| Key | | |
|---|---|---|
| `[name]` | required | the folder's name in every app, chosen once. Not a `MEDIA_DIR_*` value, not another section's |
| `kind` | required | `movies`, `movies-4k`, `tv`, `tv-anime`, `music`, `books`, `audiobooks`, `comics`, `podcasts` |
| `path` | optional | where it is on this host, absolute. None: `DATA_ROOT/media/<name>`, a sub-folder on the main drive |
| `jellyfin` | optional | video kinds: `join` (default: the kind's library takes it too) or `own` (a library of its own) |
| `label` | optional | its own library's name where it has one (`own`; Navidrome). Default from the kind and name |

- **The main folder stays as it is.** `MEDIA_DIR_*` keeps naming the first
  folder of each kind, the one every app defaults to. The books, audiobooks,
  comics and podcasts kinds get the keys the arr kinds have
  (`MEDIA_DIR_BOOKS`, `_AUDIOBOOKS`, `_COMICS`, `_PODCASTS`; defaults their
  current names: a schema bump, no change on an existing host).
- **A folder with no `path`** sits on `DATA_ROOT`'s drive, inside the mount
  every app already has: no new mount, and an import there stays a hardlink.
  A separate bind for it would break hardlinks even on one filesystem.
- **A folder with a `path`** is another drive or a share: a bind of its own in
  every app of its kind, made by the VPN overlay as the networks are. Imports
  to it are copies, not hardlinks (accepted; `wire` says so once).

## Where it appears

| App | What it gets | Who adds it |
|---|---|---|
| Radarr, Sonarr, Lidarr (each instance of the kind) | a root folder at `/data/media/<name>`; the main one stays the default | `wire`, as today's root folder |
| Bazarr (video kinds) | the folder, read-write at the same path: subtitles go beside the media | the overlay |
| Jellyfin | `/media/<name>`, in the library that has the kind's main folder (`join`; none: one of its own) or a library of its own (`own`) | `wire`, as today's libraries |
| Kavita (books, comics) | `/<name>`, read-only | the owner, in its Libraries screen (its libraries are the owner's today) |
| Audiobookshelf (audiobooks, podcasts) | `/<name>` | the owner, in its library's folders (as today) |
| Navidrome (music) | `/<name>`, read-only, as a library of its own (Navidrome takes one folder per library since 0.58; a new one reaches no one until granted) | `wire` makes it; people-sync grants it to everyone it lets open Navidrome, as it keeps their accounts today |
| LazyLibrarian | nothing: it files into one ebook folder and one audiobook folder, the main ones | — |
| Seerr | nothing: it requests into the arr's default root folder; another is chosen per request in its advanced options | — |

doctor names an extra folder no app of its kind has (a Kavita library not
made yet, say) as information, not a failure: some are the owner's to add.

## A folder on another drive

- **Recorded when first seen.** The first `up` that finds a `path` records
  what it is mounted from (`findmnt -o SOURCE`, as `DATA_ROOT_SOURCE` is).
  Every later `up` refuses to start when the folder is no longer on that
  source, or is not mounted at all: an unmounted mountpoint is a folder on
  the system disk, and an arr would fill it while Jellyfin dropped every title
  it no longer saw. The message says which folder and how to check it.
- **add-mount's poison layer is the advice.** A share added with `add-mount`
  has an immutable mountpoint, so even a write that slips past `up` fails.
  doctor warns for a `path` on a mount `add-mount` did not make.
- **Space per drive.** doctor's space check covers each filesystem once
  (folders sharing a drive counted together), and ops hears when one runs low,
  as it does for `DATA_ROOT` today.
- **Permissions.** The folder must be the media group's, as `DATA_ROOT/media`
  is (`provision` sets it on a sub-folder; on another drive it checks and
  says, never changing ownership on a share).

## The recycle bin

An arr has one recycle bin. A title deleted from a folder on another drive
is copied into the bin on `DATA_ROOT`'s drive, then removed: slow for a big
file, and it needs that space. The arrs offer no bin per root folder.
**Decided (the owner, 8 Dec 2026): the one bin stays**, and `wire` and doctor
say that a delete there is a copy. A delete is rare, and the bin is what
saves a mistaken one; turning it off for such an arr would take the safety
net from every folder it has.

## Removing or renaming a folder

- **Removing** a section is refused at `up` while an arr still has titles
  under it (it asks the arr: its root folder's titles), naming them and how
  to move them (the arr's own move, Mass Editor). Once empty, `wire` removes
  the root folder and Jellyfin's path; Kavita's, Audiobookshelf's and
  Navidrome's are the owner's. The files are never touched.
- **Renaming** is a remove and an add: the arrs store the full path, so a
  rename is a move of every title, which only the arr's own move does safely.

## What watches the media

- **The manifest** walks every folder, main and extra; a path is recorded
  relative to its folder, prefixed with the folder's name (`movies-disk2/…`),
  so the snapshot's format does not change.
- **Deletion auditing** watches each folder's host path (one more audit rule
  each), naming the folder in its report.
- **The checksum manifests** (Media monitoring, when built) take the same
  list of folders.
- **`wire --verify`** reports an arr missing a root folder, or Jellyfin a
  path, as drift, like any other setting it made.

## Found on the way

- **Navidrome ignores `MEDIA_DIR_MUSIC`**: it mounts `media/music` whatever
  that says, while Lidarr follows it. Fixed with this work, a render test
  reproducing it first.
- **Kavita's and Audiobookshelf's folders are fixed names** (`media/books`,
  `comics`, `audiobooks`, `podcasts`): the new `MEDIA_DIR_*` keys name them.

## Not in this design

- **Pooling drives** (mergerfs and the like): the host's decision. The README
  may say which two pool settings matter for hardlinks and qBittorrent.
- **Moving titles between folders**: the arrs' own move does it.
- **A per-folder quality or profile**: the arrs' root folders carry none;
  a separate instance (`radarr-4k`) is the way, as today.
- **Downloads on several drives**: one download folder, as today.

## Costs

- A parser and checker shared with the backup destinations (built once, for
  both).
- A bind per extra folder per app in the overlay; an `up` that refuses on a
  missing drive.
- `wire` code for the arrs' root folders, Jellyfin's paths and Navidrome's
  libraries (removal included); people-sync granting Navidrome's libraries.
- Four schema keys (`MEDIA_DIR_BOOKS` …), the manifest's and the audit's
  walk, doctor's per-drive checks, tests for each.
