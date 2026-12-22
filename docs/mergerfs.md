# A mergerfs pool that works with mediastack

mediastack does not set up mergerfs: pooling drives is the host's, and yours.
What it does is work with a pool — once it is mounted, the pool is a folder
like any other — and check the settings that matter (`doctor`). This is the
pool to build so it slots straight in. The reasoning behind each choice:
[design-libraries, section 5](design-libraries.md).

## The layout

```
/mnt/disk1, /mnt/disk2, …   each drive on its own (the pool's members; mount them by UUID)
/mnt/storage                the pool
/mnt/storage/data           ← DATA_ROOT: give this folder to configure when it asks
```

The whole data root goes on the pool: downloads, media, the recycle bin and
the drop folder stay one tree, so imports are hardlinks and moves are
instant. Make an empty `data` folder; `configure` makes everything inside it
and marks it as the stack's drive:

- `media/` — a folder per kind: `movies`, `movies-4k`, `tv`, `tv-anime`,
  `music`, `books`, `audiobooks`, `podcasts`, `comics`, `manga`, `recordings`
- `torrent/` — the downloads
- `intake/`, `recycle/`, `jellyfin/` — the drop folder, the arrs' bin,
  Jellyfin's art and trickplay

Media you have already: put it in those kind folders under `data/media/`
before you install, and nothing needs remapping later.

**Off the pool:** the config, cache, transcode and backup folders. Keep them
on a local disk, an SSD ideally. The apps keep SQLite databases in their
config, and those want a plain local filesystem; backups want a different
disk from what they back up.

## The pool's options

mergerfs's quickstart, which the stack follows:

| | Linux 6.6 or newer | before 6.6 |
|---|---|---|
| `cache.files` | `off` — the kernel caches a file a program maps | `auto-full` — qBittorrent and Transmission map files, and fail without it |
| `dropcacheonclose` | `false` | `true` |
| `category.create` | `mfs` | `mfs` |

`uname -r` shows your kernel. Add two more:

- **`allow_other`** — the apps run as their own users, not root, and must see
  the pool.
- **`minfreespace`** — above your largest single file (`100G`, say), so a
  download never starts on a drive that cannot hold it.

Why `mfs` (most free space): a new folder goes on the drive with the most
room, and a file's folder is made on the drive the file is already on, so
imports stay hardlinks. The path-preserving policies (`epmfs`, the default)
keep a title on one drive but turn every import onto another drive into a
full copy — `doctor` warns about them.

The `/etc/fstab` line, for Linux 6.6 or newer:

```
/mnt/disk* /mnt/storage fuse.mergerfs cache.files=off,category.create=mfs,dropcacheonclose=false,allow_other,minfreespace=100G,fsname=mergerfs 0 0
```

Before 6.6: `cache.files=auto-full` and `dropcacheonclose=true` instead.

## Once it runs

1. **`./mediastack.sh doctor`** reads the pool's options from mergerfs itself
   and checks the create policy, `cache.files` against your kernel, each
   member drive's free space and the boot order, and proves in each arr that
   imports are hardlinks and moves are instant.
2. **Hardlinks, by hand too.** After the first import:
   `stat -c %h "<the film's file under data/media/movies>"` prints `2` (the
   download and the library share one file). `1`: every import is a full
   copy — twice the space and twice the writes.
3. **The marker.** `configure` writes `.mediastack-data` into `data/`; on a
   pool, that one file sits on one member drive. If that drive fails, the
   stack sees the whole data root as gone: it holds every app that uses it
   and tells you, rather than writing into a pool with a hole in it. The safe
   direction — just not a surprise.
4. **Boot order needs nothing.** A pool that mounts after Docker starts: the
   marker holds the apps (Docker refuses each until it is there), and the
   5-minute check starts them once it is.
5. **Change files through the pool,** never on a member drive directly. A
   change made on a drive bypasses the pool: Jellyfin's real-time monitor
   does not see it (its scheduled scan does).

## Parity

mergerfs pools drives; it protects nothing. A failed drive loses what was on
it. SnapRAID beside the pool adds parity — yours to set up, and worth it when
the media has no other backup.

## Further reading

- mergerfs quickstart: <https://trapexit.github.io/mergerfs/quickstart>
- mergerfs FAQ, policies: <https://trapexit.github.io/mergerfs/pages/faq/configuration_and_policies>
