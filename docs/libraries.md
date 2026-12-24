# Libraries: kinds, folders and who sees what

How the stack organises media: what a *kind* is, what a *library folder* is,
why they work the way they do, and how to add, rename, retire and share
them. The design behind it is [design-libraries.md](design-libraries.md);
how files are laid out inside each folder is
[library-layouts.md](library-layouts.md). Restricted libraries (a library only
some people see) are designed but not built yet:
[design-library-access.md](design-library-access.md).

## The three words

- **A kind** is a type of media: `movies`, `tv`, `music`, `books` and so on.
  Each kind has a main folder, a download category, and the apps that file
  into it and show it. The stack's kinds are rows in `lib/kinds.tsv`; kinds
  of your own go in `custom/kinds.tsv`.
- **A library folder** is a folder that holds one kind. Every kind has one,
  its main folder: `DATA_ROOT/media/<kind>`. You can add more of your own in
  `custom/libraries.ini`: a folder for the 2010s, a NAS share, a drive kept
  apart.
- **A library** is what a person sees in an app: "Movies" in Jellyfin, a
  library in Navidrome or Kavita. One library can show several folders (an
  extra folder *joins* its kind's library), or a folder can have a library of
  its own.

## How it works, and why

**Every app sees fixed paths.** The arrs, Bazarr and LazyLibrarian see
`DATA_ROOT` as `/data`; Jellyfin sees `DATA_ROOT/media` as `/media`; Kavita,
Navidrome and Audiobookshelf see each kind's folder at a path of its own.
No app is ever given a host path. That is why swapping a drive, moving to a
pool or moving `DATA_ROOT` is a change on the host alone: the apps' settings
never change.

**The apps that import or move files get `DATA_ROOT` as one mount.**
Hardlinks and instant moves only work inside one filesystem *and* one mount,
so a download becomes a library file without being copied, and a delete into
the recycle bin is a move. A second mount inside `/data` would turn every
import into a copy, even on the same disk.

**The players read; the arrs write.** Jellyfin, Navidrome and Kavita mount
the media read-only. Jellyfin is the most exposed app (reached from the
internet), and read-only is the boundary that keeps a compromised Jellyfin
from deleting or encrypting the library.

**A kind is defined once.** Everything that knows a kind (the folders `up`
makes, the arrs' root folders, the readers' mounts, the manifest, backups'
lists, the deletion log, doctor) reads the kinds table. A service says which
kinds it files into or shows with one label, `mediastack.kinds`, so a service
of yours takes part exactly like a shipped one.

**Each data drive carries a marker.** `.mediastack-data` at the top of
`DATA_ROOT`, and of every extra folder with a `path`. `up` starts only when
the marker it recorded is there, and Docker refuses to start a service whose
folder's marker is missing. An unmounted drive leaves an empty folder on the
system disk, and writing there, or letting Jellyfin scan it and drop every
title, is the failure the markers prevent.

## Seeing what you have

```
./mediastack.sh doctor
```

doctor lists each folder: what disk it is on, its marker, the services that
need it, and whether hardlinks and moves work there (a live probe in each
arr). The files themselves:

- `lib/kinds.tsv`: the stack's kinds. Never edit it; upgrades replace it.
- `custom/kinds.tsv`: your kinds, if any.
- `custom/libraries.ini`: your extra folders, if any. No file means one
  folder per kind.

## Adding a library folder to a kind you already have

Say films have filled the data drive and a NAS share holds the rest.

1. **If the folder is a network share,** mount it the stack's way: it is
   tried before anything is written to `/etc/fstab`, and every step is undone
   if one fails:
   ```
   ./mediastack.sh add-mount
   ```
   A second local drive is yours to mount (an `/etc/fstab` line); the marker
   guards it the same way once `up` has marked it.
2. **Add a section** to `custom/libraries.ini` (create the file if it isn't
   there):
   ```
   # on the data drive: DATA_ROOT/media/movies-2010s (hardlinks and moves work)
   [movies-2010s]
   kind = movies

   # a share: its own mount (imports, moves and deletes there are copies)
   [movies-nas]
   kind = movies
   path = /mnt/nas/films
   jellyfin = own
   label = Films (NAS)
   ```
3. **Apply it:**
   ```
   ./mediastack.sh up
   ./mediastack.sh wire
   ```

What each key means:

| Key | | |
|---|---|---|
| `[name]` | required | the folder's name in every app. Chosen once: the arrs store full paths. Not a kind's folder name, not another section's |
| `kind` | required | a kind from `lib/kinds.tsv` or `custom/kinds.tsv` |
| `path` | optional | where the folder is on this host. Leave it out to keep the folder on the data drive (`DATA_ROOT/media/<name>`), where hardlinks and moves work |
| `jellyfin` | optional | video kinds only: `join` (the default) shows the folder in the kind's library; `own` gives it a library of its own |
| `label` | optional | the name of its own library (`jellyfin = own`, or a music folder's Navidrome library) |

The file is checked strictly: an unknown key, a name used twice, a `path`
inside the data drive or overlapping the stack's folders, and so on are all
refused, every problem listed with its line, and nothing is used from a file
with a problem. A comment is a line of its own: nothing may follow a value.

**What `up` and `wire` do with it:**

| App | What it gets |
|---|---|
| Radarr, Sonarr, Lidarr (each instance of the kind) | a root folder at `/data/media/<name>`; the main folder stays the default for new titles |
| Bazarr (video kinds) | the folder, read-write, at the same path |
| Jellyfin | the folder in the kind's library (`join`) or a library of its own (`own`) |
| Navidrome (music) | a library of its own, given to everyone who may open Navidrome |
| Kavita, Audiobookshelf | the folder mounted at `/<name>`; adding it to a library is yours, in the app (their libraries are yours to arrange) |

**Choosing where a new title goes:** the arr uses the main folder unless you
pick another when adding it (Seerr: the request's advanced options).
Separate folders never balance themselves; a pool does (below).

## Adding a kind of your own

For media the stack has no kind for: home videos, photos, lectures.

1. **Add a row** to `custom/kinds.tsv`, four TAB-separated columns, the
   stack's format (see the header of `lib/kinds.tsv`):
   ```
   home-videos	MEDIA_DIR_HOME_VIDEOS	-	yes
   ```
   The kind's name; the setting that names its folder under
   `DATA_ROOT/media`; its download category (`-` when nothing downloads it);
   `yes` if Jellyfin's video libraries should take it. Yours add kinds; they
   never change or remove the stack's (a clash is refused, by name).
2. **Declare its setting** in the `env.tsv` of a service of yours (its
   folder under `custom/services/`): type `dirname`, default the kind's name.
   A kind whose setting is declared nowhere is refused, by name.
3. **Name the kind on the service that reads or writes it**, with the
   `mediastack.kinds` label in its `compose.yml`.
   [your-own-app.md](your-own-app.md) walks through it.
4. `./mediastack.sh up`: `up` makes the folder; the manifest and the
   deletion log cover it from then on.

**Jellyfin and a kind of your own.** Jellyfin sees all of `DATA_ROOT/media`
at `/media`, so it needs no label to reach the folder. `wire` makes
Jellyfin's main libraries from the arrs (one per arr's root folder), so a
kind no arr files into gets no library on its own: add it in Jellyfin
(Dashboard → Libraries → Add Media Library, folder `/media/<its folder>`).
`wire` sees a library covering the folder and leaves it alone.

**Two gaps, today:**

- A kind that only Jellyfin shows still needs a service folder of yours, only
  to declare its setting (step 2).
- Its main library is made by hand, outside the settings the stack keeps.

Declaring a kind's setting in its own `custom/kinds.tsv` row, and a
`[kind:<name>]` section that makes and names its library, are part of
[design-library-access.md](design-library-access.md).

## Renaming a library

- **A main library** (Movies, TV and so on): rename it in Jellyfin itself.
  `wire` makes a main library only when no library covers its folder, and
  never renames one, so your name stays.
- **A folder's own library:** change its `label`, then
  `./mediastack.sh wire`.
- **A folder** (the `[name]`): a rename is a retire and an add (below). The
  arrs store each title's full path, so a folder's name is chosen once.

Renaming a main library from `custom/libraries.ini`, so the name lives with
the rest of your settings and survives a rebuilt Jellyfin, is part of the
access design: [design-library-access.md](design-library-access.md).

## Retiring a library folder

1. **Move its titles out** in each arr: its editor or Mass Editor, "move
   files". Never move them by hand: an arr whose root folder vanishes marks
   every title missing and may search for all of them again.
2. **Remove its section** from `custom/libraries.ini`.
3. `./mediastack.sh up`, then `./mediastack.sh wire`.

`up` refuses while an arr still has titles there, and names them. `wire`
then takes the folder out of the apps: the arrs' root folders, Jellyfin's
library or path, the Navidrome library it made. doctor reminds you of
Kavita's and Audiobookshelf's. **The files are never touched.**

Two things to know before moving titles between folders:

- **Jellyfin's watched state** survives a move only if the old item is gone
  before the new one is first saved, and one scan sees both folders. The
  order it walks them decides it, so it isn't guaranteed. WatchState, if
  enabled, is the backstop.
- **Music** moved between Navidrome libraries becomes new tracks: play counts
  and stars can go.

## Who sees which library

**Today, everyone sees everything, unless you change it in the app.**

| App | New people get | To give or take away a library for one person |
|---|---|---|
| Jellyfin | every library (portal accounts are made with "all libraries") | Dashboard → Users → the person → **Access** → untick *Enable access to all libraries*, tick the ones they keep. The stack never changes it back |
| Navidrome | every library the stack made | Navidrome → Users → the person → libraries. A library the stack made for an extra music folder is given to everyone it lets open Navidrome |
| Kavita | every library it has; `wire` keeps that default in step with its libraries | Kavita → Settings → Users → the person → libraries. Restrictions set there are kept |
| Audiobookshelf | its own default | Audiobookshelf → Settings → Users → the person → libraries |

Two consequences worth knowing:

- In Jellyfin, a person you have narrowed to some libraries **does not get a
  new library** until you tick it. Someone left on "all libraries" sees every
  new one at once.
- A library nobody should see by default (adult content, a personal library)
  can't be expressed yet: it is visible to everyone on "all libraries" the
  moment it exists. That is what
  [design-library-access.md](design-library-access.md) adds: an `access`
  setting per library, new people getting only the `everyone` libraries, and
  a `people` list the stack grants.

## Pools

To spread one library over several drives, pool them with mergerfs and make
the pool `DATA_ROOT`. The whole data root goes in the pool, so downloads,
media and the recycle bin stay one tree and hardlinks keep working. doctor
recognises a pool and checks the settings that matter. A pool is not
redundancy. The guide: [mergerfs.md](mergerfs.md).

## When something is wrong

- **`up` refuses a folder's marker:** the drive or share isn't mounted, or a
  different one is. Mount the right one. A new or restored drive that is the
  right one: `./mediastack.sh configure` marks it (it asks first).
- **A folder's apps are stopped:** the 5-minute check found its marker gone
  and stopped every service that mounts it, so nothing writes to the system
  disk and Jellyfin doesn't drop the library. Once the marker is back, the
  same check starts them again and tells ops.
- **Imports are slow, or the disk fills twice:** the folder has a `path`, or a
  pool's create policy turns hardlinks into copies. doctor's probe names it.
- **`custom/libraries.ini` has problems:** `up` lists every one with its line
  and uses nothing from the file until they are fixed.
