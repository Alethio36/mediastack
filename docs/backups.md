# Backups, restores and rollbacks — how they work

Everything here is about the stack's own state: every app's config and
database, your settings, your own files, the versions that ran. Your media is
not in it — that is yours to back up ([the media itself](#the-media-itself-the-manifest-and-checksums)
says what the stack does keep about it). A machine lost whole:
[disaster-recovery.md](disaster-recovery.md). Each command's flags:
[commands.md](commands.md#backup).

```
./mediastack.sh backup --note "before trying X"   # a point now
./mediastack.sh backup list [svc]                 # every point, newest first (with svc: its versions, rollback's target)
./mediastack.sh backup verify [ts]                # a point's checksums and archives, checked
./mediastack.sh rollback sonarr                   # an update broke it: its image and config from before
./mediastack.sh restore --service sonarr          # its config from the newest point, same image
./mediastack.sh restore --all --from <ts>         # the whole stack, from a point backup list names
```

## Which one you want

| What happened | Run | What comes back | What goes |
| --- | --- | --- | --- |
| An update broke one app | `rollback <svc>` | its image **and** config from the newest point that ran a different image | its changes since that point |
| An app's config broke, same version | `restore --service <svc>` | its config from the newest point, held at the image the point recorded (the one it runs, if unchanged since) — release: `unhold <svc>` | its changes since that point |
| You want one app on a chosen version | `update <svc> --to <tag>` | the image only | nothing — but an older version may not read data a newer one upgraded: then `rollback` |
| The whole stack is wrong | `restore --all [--from <ts>]` | every config, every service held at the image it ran — release: `unhold all` | everything since that point |
| A mediastack `upgrade` went wrong | the lines the upgrade printed last | the code, `.env`, the configs and the images, as before it | everything since |
| The machine is gone | [disaster-recovery.md](disaster-recovery.md) | all of it, onto a new host | — |

Every restore keeps what it replaces: a service's folder as it was becomes
`<svc>.pre-restore.<ts>` beside it.

## What a restore point holds

A folder in `BACKUP_ROOT` named by its time (`20261222-040000`), taken
**cold**: the services it covers are stopped for the copy (20–40 seconds), so
every app's database is consistent, then started again. An app still
starting (Docker has not judged it healthy yet) is waited for first, up to
about 7 minutes: one stopped part way through its first run — its database
half made — can be broken for good.

| In it | What |
| --- | --- |
| `<svc>.tar.gz` | each service's config folder, its database included — readable by root only (every app's keys are in them) |
| `env` | `.env` as it was: your answers, the stack's logins and secrets |
| `custom.tar.gz` | your own files: `custom/` (your services, overrides, proxy routes, TRaSH overrides) |
| `images.lock` | the exact image each container ran — what `rollback` and `restore` hold it at |
| `pins.yml` | the holds in force, when there were any |
| `log-errors.tar.gz` | the log errors you acknowledged (`log-errors ack`): a rollback brings back an error you had fixed, and tells you again |
| `report-id`, `report-token` | (with the report on) its install ID and bearer token — readable by root only: `restore --all` puts them back, so a rebuilt host reports as the same install ([design-report.md](design-report.md)) |
| `meta` | its kind — manual, scheduled, update, update-scoped, upgrade, migrate or rotate — your note, each service's version |
| `SHA256SUMS` | every file's checksum: nothing is restored from a point that fails them |
| `env.pre-upgrade` | (an upgrade's point only) `.env` before the upgrade's migrations rewrote it |

**Not in it, on purpose:**

* your media and downloads (`DATA_ROOT`) — see [the media itself](#the-media-itself-the-manifest-and-checksums);
* Jellyfin's artwork and trickplay images: they live on the data drive
  (`DATA_ROOT/jellyfin/`), not in its config — gigabytes that Jellyfin can
  fetch and make again, which would swell every daily point;
* the cache and transcode folders, and Jellyfin's in-progress transcodes;
* Traefik's access log (kept a week, no further) and its local plugins
  (fetched again by `up`);
* the web panel's config and the stack's generated files: `up` and `wire`
  make them again.

## When points are taken

Two timers, asked together by `configure` (each can be `never`):

* **Updates** (`UPDATE_SCHEDULE`) take a full restore point before pulling.
* **Backups** (`BACKUP_SCHEDULE`, suggested daily, an hour after the update)
  take one on their own — and skip when a full point under 6 hours old
  exists, since an update's covers every service. A scoped `update <svc>`
  point never counts. Put the backup after the update: before it, update
  days get two points.

The two never run at once: a timer's run waits for the other (up to 6 hours;
past that it is skipped and ops is told), and one you start by hand refuses
while either runs — so do `restore` and `rollback`, which would otherwise
pull a service's config out from under a running point. Both wait while someone is using an app they
would interrupt — watching in Jellyfin; with Traefik, listening in Navidrome or Audiobookshelf, reading in
Kavita (`UPDATE_DEFER_IF_ACTIVE`, on by default: asked every `UPDATE_DEFER_RETRY_MIN`
minutes for up to `UPDATE_DEFER_MAX_MIN`, then `UPDATE_DEFER_ACTION` proceeds
or skips that run — at most `UPDATE_DEFER_SKIP_MAX` in a row, each told to ops). `backup`, `restore` and `rollback` by hand name who is
using what and ask first; `--now` goes ahead.

`upgrade` takes one too, every time, before its `up` applies the new
version ([undoing an upgrade](#undoing-an-upgrade)).

### The pre-update pool

A targeted `update <svc>` takes a *scoped* restore point — it stops and
snapshots only that one service, leaving the rest of the stack running — and
writes it under `BACKUP_ROOT/pre-update/` instead of the top-level pool. The
grandfather-father-son schedule ([below](#how-long-points-are-kept)) **never sees this pool** (it globs
top-level timestamp dirs only), so scoped update points can't displace a
daily/weekly/monthly slot. They have their own retention, `BACKUP_KEEP_PREUPDATE`
(3) — the newest N "undo that update" points, pruned after each targeted update;
the newest always stays, even at 0, since it is the one that update rolls back to.

## What happens during a backup

The services a point covers are stopped, copied and started again — the VPN
group last, through the leak gate, as `up` starts it. If gluetun is not healthy
by then, the group waits for the 5-minute check to start it, and ops is told.
Before any of it, a backup waits while someone is watching or listening
([when points are taken](#when-points-are-taken)).

### A backup that is cut off

A backup stops services, and Docker never restarts them on its own — `compose
stop` marks them deliberately stopped, which outlives a reboot. So whatever
ends a backup early (an error, Ctrl-C, a dropped SSH session, a shutdown), the
services it stopped are started again and ops is told. What no script can
catch (a power cut, `kill -9`) leaves `local/stopped-for-backup` behind: the
next boot starts those services and tells ops, `doctor` fails until they run,
and `up` settles it. `restore` is the exception, on purpose — a service is
never started on a half-extracted config; run the restore again.

A point is written as `<timestamp>.partial` and renamed only once complete,
so an incomplete one is never restored from, verified or counted as the
newest. A failed one stays for inspection until the next backup removes it.
If the services cannot start again, the alert may not arrive: Apprise is one
of them — `doctor` still says so.

## Getting something back

**`rollback <svc>`** returns a service to the image it ran before: the newest
point, in either pool, holding a different image than the one running (so a
second rollback undoes the first). Its config comes back with the image — a
newer version may have upgraded its data, which an older one cannot read — so
the service's data since that point is replaced; the current folder is kept as
`<svc>.pre-restore.<ts>`. It shows the plan and asks first (`--yes` skips the
question; the panel's button passes it after its own confirmation).
`rollback <svc> --from <ts>` takes any point; `backup list <svc>` shows each
point's version, marking the running image (`current`) and rollback's target.

**`restore --service <svc>`** is for a broken config on the same image: it
takes the newest point, losing the least (`--from <ts>` for another).

**`update <svc> --to <tag>`** moves to a chosen version instead — image only, so
going *back* that way can meet data a newer version upgraded; if it fails,
`rollback` returns to the point that update takes first.

**`restore --all`** draws only from the main pool, never a scoped pre-update
point. Full `update` (every service) and `update gluetun` take a full point
into that pool.

**How a restore starts things again.** As `update` applies images — the VPN
group through the leak gate, a restored gluetun proven before its group
re-joins; a service that is not enabled is restored, not started. Before
anything starts, what the stack wrote in `.env` for the restored services
(their logins and secrets) goes back to the point's copy of `.env` — the
restored app holds those, and a newer password in `.env` left wire unable to
sign in (the restore drill, Dec 2026); your own settings stay. After, `wire`
sets the apps up again around what came back.

**The portal.** Restoring `authentik` puts it back to before anyone it gained
since: their app accounts are held, not removed, until you invite them again
or run `./mediastack.sh people-sync --release`.

### What a restore trusts

Nothing restores from a point that fails its own proof: `restore` (and so
`rollback`) checks the point before the first service stops — `SHA256SUMS`
present and every sum matching, every archive listable — and dies naming the
damage if not. `backup verify [ts]` runs the same check by hand and fails
loud too. The service archives in a point are readable by root only (they
hold every app's keys and databases); `meta`, `images.lock` and `SHA256SUMS`
stay readable so `backup list` and the skip rule work without sudo.

A shard (authentik: server, worker, LDAP outpost, database — or a drop-in with
`mediastack.shard` members) is one unit everywhere: every point records each
of its containers' images, `restore` and `rollback` hold all of them back
together, and `unhold` (by the primary or any member) releases all of them,
authentik through its release check (never back, never a skipped release). A
member is never restored or rolled back alone — the command names its
primary. A point that records a shard's primary but not its members (taken
before 8 Oct 2026) is refused for that shard rather than restored onto mixed
versions: pick a newer one from `backup list <primary>`.

What `images.lock` records depends on Docker's image store. The classic store:
the registry digest of the image a container runs. The containerd store (the
default on new installs): the platform image compose created the container
from (`repo@sha256:…` of the `linux/amd64` entry, say) — the container's own
image is a multi-platform index, which loses its registry digest when a
re-pull moves the tag to a republished one. That makes a hold CPU-specific: a
dead-host rebuild onto another architecture fails at the pull, loudly. A
running container whose image cannot be identified is named in the backup's
output and to the ops stream, never dropped silently.

### Undoing an upgrade

`upgrade` moves the code and `.env` forward together: its migrations rewrite
`.env` for the new version, and the old one refuses a `.env` migrated past it
(".env schema is NEWER than this script"). Restore never puts `.env` back
whole — only the stack's own logins and secrets of what it restored — so
the point an upgrade takes holds `.env` as the old version left it,
`env.pre-upgrade`, copied before the migrations ran — beside the app configs
as they were (the new version's `up` and `wire` had not run yet). The
upgrade's last lines are the way back, with its own commit and point filled in:

```
git -C ~/mediastack reset --hard <the commit before>
sudo cat <BACKUP_ROOT>/<point>/env.pre-upgrade > ~/mediastack/.env
rm -f ~/mediastack/local/vpn-overlay.yml ~/mediastack/local/vpn-provider.yml
sudo rm -f <CONFIG_ROOT>/traefik/dynamic/10-routes.yml <CONFIG_ROOT>/traefik/dynamic/05-pages.yml
./mediastack.sh restore --all --from <point>
rm -f ~/mediastack/local/pins.yml   # or the point's pins.yml put back, when it had one
./mediastack.sh up
./mediastack.sh wire
```

The two generated compose files are the new version's: the old one would
read them (a stanza for a service it never knew) before its own `up` writes
them again, and refuse; Traefik's two generated route files likewise go (an older
version reads its routes another way, and would serve each one twice). `restore --all` holds every service at the image in
the point (the images an upgrade leaves alone); the pins line puts them back
as they were, so the next update moves them again — and `up` recreates the
containers on their tags (the same images) now, during the undo, not as a
restart of every service at whatever runs `up` next. `wire` last: the panel's
config is generated, never in a point, and the portal's setup is applied
again to the worker the restore recreated. Changes made since — a new person, a setting —
go with the configs. The next `upgrade` brings the new version back.

The first half of `upgrade` is the old version's code — the pull — and the
point is the new version's first act, so an upgrade from a version without
this one still takes it.

## How long points are kept

Tiered (grandfather-father-son), pruned after every backup, knobs in `.env`:

* `BACKUP_KEEP_DAILY` (7) — the newest N restore points, kept unconditionally.
* `BACKUP_KEEP_WEEKLY` (4) — beyond those, the newest point per ISO week,
  for N distinct weeks.
* `BACKUP_KEEP_MONTHLY` (6) — beyond those, the newest point per month,
  for N distinct months.

Defaults give ~6 months of reach at 17 points steady state. `0` disables a
tier. The newest point is never pruned, and nothing in `BACKUP_ROOT` that
isn't a restore-point directory is ever touched. Every prune prints what it
removed and a `retention 7d/4w/6m: kept X, pruned Y` summary.

## The media itself: the manifest and checksums

Restore points never hold media. What the stack keeps instead is a record of
it — what was there, and whether each file is still what it was — so a loss
is noticed and named, and you know what to fetch back.

### Media manifest — what was in the library

Restore points cover configs, not media. The media manifest is the record of
the media itself: a read-only snapshot of every file under `DATA_ROOT/media`
(size, mtime, inode, path), taken nightly by the `mediastack-manifest` timer
(`MANIFEST_SCHEDULE`, default `*-*-* 03:30`) into `BACKUP_ROOT/manifest/`,
one gzipped file per run, kept `MANIFEST_KEEP_DAYS` (365). The newest
snapshot is never pruned. Nothing else in `BACKUP_ROOT` is touched, and the
GFS schedule never sees this folder.

**Answering "what happened to X?"**

* `./mediastack.sh manifest find "the office"` — every path matching the
  text (case-insensitive), with the first and last snapshot it appears in and
  whether it is still there. The last-seen date bounds when it went.
* `./mediastack.sh manifest diff` — the folders that lost media files between
  the last two snapshots, with the file names; give timestamps (or a unique
  prefix of one) to compare any two.

**What alerts.** Files are identified by inode + size, so an arr renaming a
file or a whole folder is a move, not a loss. A folder alerts (ops stream,
warning) only when it lost more media files than it gained: an upgrade (one
out, one in) is quiet; a deleted movie or episodes are not. Artwork, NFO and
subtitle files never count. Known blind spot: an upgrade that also renames its
folder reads as one loss in the old folder.

**What refuses.** If the media-file count fell more than `MANIFEST_ALERT_PCT`
(5%) — and by at least 25 files — or the media root came back empty, the run
is refused: nothing is recorded, ops gets a failure, and the previous snapshot
stays the baseline. That is almost always an unmounted or half-visible share.
If the deletion was intended, `./mediastack.sh manifest --accept` records it.
A scan that cannot read a path also refuses (a partial scan would look like
lost media).

**Where it lives.** Keep `BACKUP_ROOT` off the disk that holds the media —
after a disk loss, the manifest is the list of what to re-add. `doctor` warns
when they share a filesystem. A snapshot lists your whole library, so the
script refuses to write one inside this repo unless the folder is gitignored
(the default `./backups` is).

**Who removed it.** With deletion attribution on (`./mediastack.sh audit on`),
the loss report, `manifest diff` and the ops alert name who removed each
folder — a service, or a person by their login — from the deletion log for
that window. "No deletion recorded here" means it did not happen through this
host (the NAS itself, another machine) or happened while attribution was off.
`./mediastack.sh audit report` lists every delete and rename with its time.
Without attribution, the manifest says *what* went and *when* (to within a
day), not *who*.

**Still in the recycle bin.** An arr moves what it deletes into its recycle
bin (`RECYCLE_ROOT`, on by default) and empties it after `RECYCLE_DAYS`. The
loss report, `manifest diff` and the ops alert say when a lost file is still
there, and where (matched by its name). Move it back into its folder; the arr
finds it on its next rescan.

Existing installs get the schedule on `upgrade`; install its timer with
`./mediastack.sh apply-timer`.

### Checksums — is each file still what it was

The manifest knows a file's size, time and inode, not its contents: a file
that rots on the disk (a failing drive, a bad copy, bitrot) keeps all three,
and its loss shows only when someone plays it. So each file's sha256 is kept
too (`BACKUP_ROOT/manifest/sums.tsv`), and every night the
`mediastack-checksums` timer (`CHECKSUM_SCHEDULE`, default `*-*-* 00:30`)
reads a slice of the library back against it — sized so the whole library is
read once every `CHECKSUM_CYCLE_DAYS` (30), for at most `CHECKSUM_MAX_HOURS`
(3) a night. New and changed files are read first; a first cycle reads the
whole library that way.

* **A file found changed** — its contents differ, its size and time do not:
  ops gets a failure naming it, `doctor` FAILs on it each run, and nothing is
  touched. Replace it from a backup or a fresh download (its new time takes
  it off the list). If the change was yours (a tool that rewrites in place
  and keeps the time): `./mediastack.sh manifest checksums accept <text>`.
* **Renames are free:** a file is known by its device and inode, so an arr's
  rename keeps its sum. A file moved to another drive is read again as new.
* **Network shares are read too** — a NAS can rot as well — over the network,
  once a cycle. A share whose reads cost too much: leave it out with
  `CHECKSUM_SKIP` (`:`-separated folders).
* **`doctor`** says how far reading has got: how many files are read once in
  a first cycle, then how long ago the file read longest ago was — a warning
  when that is twice the cycle (the nights end before their share, or the
  timer does not run).

Beside SMART's long self-test (docs/design-host-health.md, section 4): the
disk reads every sector, the checksums prove the files are what they were. The
two never read the same disk in one night: a night a self-test reads the media
disk, the checksums' slice waits for the next one.
