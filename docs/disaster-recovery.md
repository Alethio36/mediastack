# Disaster recovery — full rebuild from a restore point

A restore point contains everything except media: service configs, the stack
definition (`env`), your own files (`custom.tar.gz`: your services, overrides,
proxy routes, TRaSH overrides) and the exact image digests (`images.lock`).
Its `meta` says what made it — manual, scheduled, update, update-scoped,
upgrade, migrate or rotate, with an optional note (`backup --note "why"`) — and each service's
version; `backup list [svc]` shows them all, newest first. A dead host
rebuilds like this:

1. Fresh Debian/Ubuntu host with `git` (`sudo apt-get install -y git`).
   Mount/attach the disk or share holding your old `BACKUP_ROOT` (and your
   media).
2. Put the old answers back *before* installing — install offers to run
   configure, and configure should start from them:
   ```
   git clone <your-mediastack-repo> && cd mediastack
   cp /path/to/backups/<TIMESTAMP>/env .env && chmod 600 .env
   tar -xzf /path/to/backups/<TIMESTAMP>/custom.tar.gz   # if the point has one
   ```
   Edit `.env` if paths differ on the new host. With your own certificate,
   put its two files back where `TLS_CERT_FILE` and `TLS_KEY_FILE` point —
   they live outside the stack. Lost them? Points from Nov 2026 hold Traefik's
   copy: `sudo tar -xzf <TIMESTAMP>/traefik.tar.gz traefik/certs` gives
   `traefik/certs/fullchain.pem` and `privkey.pem`.
3. `./mediastack.sh install`, and at "Configure now?" answer yes: configure
   takes the restored answers and asks only what no longer works here (a
   certificate whose files are missing, say). It recreates users, group and
   folders from the UID map. At "Start everything now?" answer **no** — the
   restore starts it.
4. If the point is not already inside the new `BACKUP_ROOT`, copy it there
   (configure made that folder root-owned):
   `sudo cp -a /path/to/backups/<TIMESTAMP> <BACKUP_ROOT>/`
5. With the web panel on (the summary says "not installed yet"):
   `./mediastack.sh frontdoor-install`.
6. `./mediastack.sh restore --all --from <TIMESTAMP>` — restores every
   config, pins every service to the exact image digest it ran before, and
   starts the stack as `up` does (its checks, gluetun proven, then the VPN
   group).
7. `./mediastack.sh wire`, then `./mediastack.sh trash-sync` if you use TRaSH
   profiles — the steps configure would have run after `up`.
8. `./mediastack.sh doctor && ./mediastack.sh leak-test` — both must pass.
9. When satisfied, `unpin` services to resume normal updates (unpin only
   records the release; the next `update` applies the newer image).

Practice this once on a scratch VM before you need it. The restore drill is
the only real proof your backups work.

**Let's Encrypt certificates come back with the point.** Traefik's folder is
in every restore point, so a rebuilt host serves the certificate it had
instead of asking Let's Encrypt anew (it allows only 5 identical certificates
a week). Restore points made before Nov 2026 lack it: the certificate is then
issued again.

**Where restore points live.** All of this assumes the restore points outlived
the host. Keep `BACKUP_ROOT` on another disk or a NAS — `doctor` warns when it
shares a filesystem with the configs, which the default `./backups` does.

**With the portal (authentik).** Every sign-in goes through it, so it is the
part to get right. Its database lives in its config folder and is restored
with everything else; the secrets that open it (`AUTHENTIK_SECRET_KEY`,
`AUTHENTIK_DB_PASSWORD`, `AUTHENTIK_API_TOKEN`) are in the restore point's
`env` — restore the two together, never a new `.env` over an old database
(with those secrets missing from `.env`, the tooling refuses to start it). The stack's own app
accounts (Jellyfin's local admin, Audiobookshelf's root, Kavita's admin) stay
the way in while the portal is down: their logins are in `credentials`, and
the password forms are behind the addresses `credentials` prints.

## When restore points are taken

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
version (below).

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
version reads its routes another way, and would serve each one twice). `restore --all` pins every service to the image in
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

## What a restore trusts

Nothing restores from a point that fails its own proof: `restore` (and so
`rollback`) checks the point before the first service stops — `SHA256SUMS`
present and every sum matching, every archive listable — and dies naming the
damage if not. `backup verify [ts]` runs the same check by hand and fails
loud too. The service archives in a point are readable by root only (they
hold every app's keys and databases); `meta`, `images.lock` and `SHA256SUMS`
stay readable so `backup list` and the skip rule work without sudo.

A shard (authentik: server, worker, LDAP outpost, database — or a drop-in with
`mediastack.shard` members) is one unit everywhere: every point records each
of its containers' images, `restore` and `rollback` pin all of them back
together, and `unpin` (by the primary or any member) releases all of them,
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
re-pull moves the tag to a republished one. That makes a pin CPU-specific: a
dead-host rebuild onto another architecture fails at the pull, loudly. A
running container whose image cannot be identified is named in the backup's
output and to the ops stream, never dropped silently.

## Restore-point retention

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

### Pre-update points (separate pool)

A targeted `update <svc>` takes a *scoped* restore point — it stops and
snapshots only that one service, leaving the rest of the stack running — and
writes it under `BACKUP_ROOT/pre-update/` instead of the top-level pool. The
grandfather-father-son schedule above **never sees this pool** (it globs
top-level timestamp dirs only), so scoped update points can't displace a
daily/weekly/monthly slot. They have their own retention, `BACKUP_KEEP_PREUPDATE`
(3) — the newest N "undo that update" points, pruned after each targeted update;
the newest always stays, even at 0, since it is the one that update rolls back to.

`rollback <svc>` returns a service to the image it ran before: the newest
point, in either pool, holding a different image than the one running (so a
second rollback undoes the first). Its config comes back with the image — a
newer version may have upgraded its data, which an older one cannot read — so
the service's data since that point is replaced; the current folder is kept as
`<svc>.pre-restore.<ts>`. It shows the plan and asks first (`--yes` skips the
question; the panel's button passes it after its own confirmation).
`rollback <svc> --from <ts>` takes any point; `backup list <svc>` shows each
point's version, marking the running image (`current`) and rollback's target.
`restore --service <svc>` is for a broken config on the same image: it takes
the newest point, losing the least. To move to a chosen version instead, use
`update <svc> --to <tag>` — image only, so going *back* that way can meet data
a newer version upgraded; if it fails, `rollback` returns to the point that
update takes first. A full
`restore --all` only ever draws from the top-level GFS pool, never a partial
pre-update point. A restore starts what it restored as `update` applies
images — the VPN group through the leak gate, a restored gluetun proven
before its group re-joins; a service that is not enabled is restored, not
started. Before anything starts, what the stack wrote in `.env` for the
restored services (their logins and secrets) goes back to the point's copy of
`.env` — the restored app holds those, and a newer password in `.env` left
wire unable to sign in (the restore drill, Dec 2026); your own settings stay.
After, `wire` sets the apps up again around what came back. Restoring the
portal (`authentik`) puts it back to before anyone it gained since: their app
accounts are held, not removed, until you invite them again or run
`./mediastack.sh people-sync --release`. Full `update` (all services) and `update gluetun` still take
the full stop-the-world restore point into the GFS pool as before.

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

## Media manifest — what was in the library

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
