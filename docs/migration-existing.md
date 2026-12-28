# Migrating an existing docker-compose deployment onto mediastack

**The recommendation is a clean build**: a fresh install, your media pointed
at, the apps set up anew. When you would rather keep an app's history, this
guide keeps it — by copying that app's config folder, which works because
the stack keeps each app in one folder, the media at the same paths in every
app, and each app's user a setting
([design-migrate.md](design-migrate.md)). All examples use placeholders;
substitute your own paths.

## What mediastack expects
What the stack takes as given about what comes in. Each one is either already
true of most setups or a one-time change on the old server. `migrate check`
reads each app's image, mounts and user and says what differs; `doctor`, once
installed, checks the rest (permissions, where the config lives, Jellyfin's
libraries).

| | What it expects | Why |
|---|---|---|
| **The media** | one root (`DATA_ROOT`), a folder per kind inside `media/` — `movies`, `tv`, `music`, `books` … (your own names allowed: `MEDIA_DIR_*` at `configure`) | every app finds a kind in the same place; the arrs, Jellyfin and the manifest agree on what is where |
| **Downloads** | `torrent/<category>/` on the same drive as `media/` | imports are hardlinks and moves are instant only within one filesystem |
| **Paths** | the media's paths kept where you can | a path changed is a new item to Jellyfin (its history reattached only in some cases: [below](#jellyfin-when-its-paths-must-change)) |
| **Permissions** | the media group-writable, its group shared by the arrs (setgid folders) | an arr that cannot write cannot import, rename or delete |
| **The config** | on a plain local disk, never a share, a pool or FUSE | the apps' databases (SQLite) corrupt there — `configure` refuses it |
| **Each app** | in one folder of its own (`CONFIG_ROOT/<service>`), as its image keeps it | copying the folder is what carries an app's history across |
| **Jellyfin** | the official image's layout (the fix for a linuxserver one: [below](#jellyfin-linuxserver--official-image)) | the database and settings are found where the stack looks |
| **Jellyfin's art and trickplay** | anywhere in its config — `up` moves them to `DATA_ROOT/jellyfin/` | out of restore points, with the media |
| **Nothing written beside the media by Jellyfin** | its libraries' "save … with media" settings off | the media is read-only to it (`doctor` names a library with one on) |
| **The old stack stopped** | before anything is copied, its auto-updater first | two stacks writing to one library lose data |

The stack does not convert another layout or migrate another media server's
database; what it gives you is the check, this guide, and a clean build as
the fallback that always works.

## Before you start: the old server
Done on the old server, while it still runs — the new one only reads the
media (its Jellyfin cannot write beside it), so what has to be written there
is written now. None of it changes how the old server works.

1. **A safety net.** A snapshot of the media and of the old config (a ZFS
   snapshot on a NAS, or each app's config folder copied with the app
   stopped), and each arr's own backup (System → Backup → Backup Now: a zip).
2. **Decide Jellyfin's way across.** Copying its config (section 5) keeps
   everything — watched history, its art, trickplay, collections — with no
   rescan, as long as the media keeps its paths. A fresh Jellyfin instead:
   its metadata files written beside the media first save it fetching
   everything again ([Jellyfin: when its paths must change](#jellyfin-when-its-paths-must-change),
   steps 2 and 4).
3. **Trickplay saved next to the media?** (a library's *Save trickplay images
   next to media*.) The new server keeps trickplay on the data drive, never
   beside the media, and does not read it there: copied across with the
   config, untick it in each library and run the scheduled task **Migrate
   Trickplay Image Location** first, which moves it into the config — the new
   server's first `up` moves it on to the data drive. *Not yet proven:* the
   task was seen moving trickplay toward the media (16 Dec 2026), not back.
   Skipped or failed, the new server makes it again in the background (time,
   nothing lost).
4. **The layout.** A folder per kind of media (`movies`, `tv`, `music` …):
   the stack's names, or yours set in `MEDIA_DIR_*` at `configure`. Keep the
   media's paths where you can — a path changed is a new item to Jellyfin.
5. **Permissions.** Group-writable media, owned by a group the arrs share
   (step 4 of the Jellyfin section below counts what is not).
6. **Stop the old writers last** — the arrs, the download clients, and any
   auto-updater first (Watchtower), so nothing restarts them — just before
   copying anything.

**Check first.** `./mediastack.sh migrate discover --from HOST:/old/stack`
then `./mediastack.sh migrate check` read your old stack and say, app by
app, whether its folder can be copied as it is, or what to do first or after
(another image, the media at other paths, another user). Read-only on both
sides (docs/commands.md).

**Two ways in:**
- *The same host*, the old stack's folders where they are: sections 1–4 —
  `.env` points at your existing paths. The apps' folders are used in place,
  so the cold copy of section 1 is your way back: the stack's images may be
  newer than the old ones, and an app's first start on a newer image
  upgrades its database, one way — the old image may refuse it after.
- *A new host*: section 5 — each app's folder copied across, the media
  visible on both (one NAS share mounted on each), or moved by you first.
  The old host's folders are only read: they are the way back.

Another web app on the same host (Nextcloud, a dashboard) with a proxy of its
own: [Other services on the same host](#other-services-on-the-same-host),
before you cut over.

## 1. Safety net
Three things, all before anything of mediastack starts.

**The old stack's definition, in Git, its secrets kept out.** Its `.env` (and
any secrets files) hold every password it has; a repo of them is a copy of
every secret, kept for good:
```
cd /path/to/old-stack
git init -q 2>/dev/null
printf '%s\n' '.env' '*.env' 'secrets/' '*.key' '*.pem' >> .gitignore
git add -A && git status --short      # check the list: no .env, no secrets — or unstage them (git rm --cached <file>)
git commit -qm "pre-migration state"
sudo docker compose images > ~/before-images.txt   # what ran: a floating tag (:latest) may pull something newer on the way back
( umask 077; sudo docker compose config > ~/before.yaml )   # the rendered definition holds its secrets: yours alone, deleted after section 3
```

**A cold copy of every app's config** — the old stack stopped while it is
taken (an app's database copied while the app writes is not a copy you can
start from), its auto-updater first:
```
cd /path/to/old-stack && sudo docker compose stop
( umask 077; sudo tar -C /your/config -cpzf ~/config-before-mediastack.tgz . )   # every app's keys and passwords: keep it private
sudo docker compose start        # only if you are not cutting over yet
```
It needs room for the configs once more (Jellyfin's art can be gigabytes). On
a new host the old host's folders, only ever read, are this copy already.

**Rehearse the way back once** (section 4): after mediastack's first `up` and
a look, go back — the old stack on the cold copy, its images as
`before-images.txt` names them — check it works as it did, then cut over
again. A way back you have used is one you can trust.

## 2. Bring in mediastack
Clone this repo (separate directory), `./mediastack.sh install`, then
`configure` — answer with your EXISTING paths: CONFIG_ROOT and DATA_ROOT
as they are today, profiles matching what you actually run. If your
current PUIDs differ from the defaults, put your numbers in the UID map —
matching UIDs means zero chown, zero data movement.

## 3. Prove equivalence before touching anything
```
./mediastack.sh doctor          # permissions vs your existing tree
( umask 077; sudo docker compose --project-directory . config > ~/after.yaml )
diff ~/before.yaml ~/after.yaml | less
```
Iterate on `.env` (ports, names, paths) until differences are intentional,
then `rm ~/before.yaml ~/after.yaml` — both hold secrets.
If your old project name differs from `mediastack`, stop the old stack
(`docker compose down` in the OLD directory) before step 4, or ports
collide.

## 4. Cut over
```
./mediastack.sh up
./mediastack.sh doctor && ./mediastack.sh status
```
**The way back, at any point:** the configs back as the cold copy had them —
mediastack's tries kept aside, never mixed in — then the old stack:
```
./mediastack.sh down
sudo mv /your/config /your/config.mediastack-tried
sudo mkdir /your/config && sudo tar -C /your/config -xpzf ~/config-before-mediastack.tgz
cd /path/to/old-stack && sudo docker compose up -d
```
`down` and `up` alone are not a way back once mediastack's images have
started on the old folders: a newer image upgrades an app's database, and
the old image may not open it again.

## 5. Onto a new host
Install and configure the new host first — its UID map matched to the old
stack's IDs where you can (`migrate check` names each one that differs) —
and leave it stopped. Then, for the apps you keep:
1. Stop the old stack, and its auto-updater first (Watchtower), so nothing
   restarts it. It stays stopped: it is your way back.
2. Copy each kept app's folder, as it is, into `CONFIG_ROOT/<service>` here,
   owners and modes kept — only the folders `check` named. One way, an
   archive per app (it holds the app's keys and passwords: delete it after):
   ```
   # on the old host
   sudo tar -C /old/config -cpzf ~/sonarr.tgz sonarr && sudo chown "$USER" ~/sonarr.tgz
   # here
   scp old:sonarr.tgz . && sudo tar -C /new/config -xpzf sonarr.tgz && rm sonarr.tgz && ssh old rm sonarr.tgz
   ```
3. The steps `check` gave each app, before its first start (a UID) or noted
   for after (paths changed in the app).
4. `./mediastack.sh fix-perms <service>` for each, then `up`, `wire`,
   `doctor`.
5. In each app, a look: the arrs' series and movies, Jellyfin's libraries
   and a person's *Continue watching*, the download client's torrents.
6. People: section "Your household's accounts" below.

Way back, until you are happy: `down` here, `up` on the old host — its
folders were only read.

## Jellyfin: linuxserver → official image
This stack uses the official `jellyfin/jellyfin` image. It keeps its
database at `/config/data/jellyfin.db` and its settings files in
`/config/config/`. The linuxserver image nests the database one level deeper
(`/config/data/data/jellyfin.db`) and keeps the settings files (`system.xml`,
`network.xml`, `encoding.xml`, `branding.xml` …) at the top of `/config`.

**First, the versions.** The new Jellyfin's first start upgrades the
database to its own version, one way. The old one's version (Dashboard →
About) must be the same as the stack's or older — the stack's is the tag in
`services/jellyfin/compose.yml` (`grep 'image: jellyfin/' services/jellyfin/compose.yml`).
Newer than the stack's: update the stack first, never downgrade Jellyfin.

One-time conversion, both stacks stopped — **built from a copy**: the
original is only renamed, its contents untouched, so the old image still
starts on it:
```
sudo mv /your/config/jellyfin /your/config/jellyfin-lsio          # the original: renamed, never changed
sudo cp -a --reflink=auto /your/config/jellyfin-lsio/data /your/config/jellyfin
sudo mkdir -p /your/config/jellyfin/config
sudo cp -a /your/config/jellyfin-lsio/*.xml /your/config/jellyfin/config/
# check: /your/config/jellyfin/data/jellyfin.db and /your/config/jellyfin/config/system.xml exist
```
It needs room for Jellyfin's folder twice (instant on btrfs or XFS: the
reflink shares the blocks). Jellyfin's way back alone: `down`, then
`sudo mv /your/config/jellyfin /your/config/jellyfin-tried && sudo mv /your/config/jellyfin-lsio /your/config/jellyfin`.
Keep `jellyfin-lsio` until the new Jellyfin has run and its settings look
right (server name, network, transcoding), then delete it. Then
`./mediastack.sh fix-perms jellyfin`. To keep the linuxserver image
instead, override the jellyfin image and the jellysearch mount in
`custom/override.yml`.

## Other services on the same host
mediastack's edge (Traefik) takes ports 80 and 443. Another web app on the
host with a proxy of its own on them — Nextcloud, a dashboard — keeps the
edge from starting. Settle it before cutting over:
- **Behind mediastack's edge:** the other app's proxy moved off 80 and 443
  (or off), and a route for the app in `custom/proxy.d/` — one file, its
  name and the address it answers on, a sign-in in front of it if it needs
  one ([edge.md](edge.md#proxying-something-that-isnt-in-the-stack)). Yours:
  applied by the next `up`, kept by every upgrade, in every restore point.
- **Apart:** on another host, or its proxy on other ports.

mediastack never starts, stops or updates another compose project; only the
ports are shared.

## Jellyfin: when its paths must change
Copied with the media at the same container paths, Jellyfin keeps
everything and scans nothing again. When a library's paths change — new
mount points, a different container path — every title is a new item to
Jellyfin: an item's ID is a hash of its type and its path. What follows was
proven on Jellyfin 12.4 (the test box, 16 Dec 2026), and is what keeps such
a move — or a fresh Jellyfin's first scan — cheap. Nothing here needs the
new stack: do it on the old server, any time before.

**1. A safety net.** A snapshot of the media and of the old config (a ZFS
snapshot on a NAS, or a copy of the config folder with Jellyfin stopped).

**2. Metadata and artwork beside the media**, so the new server reads them
from the files instead of fetching them again. In each library (Dashboard →
Libraries → the library → Manage library):
- *Metadata savers*: **Nfo** ticked
- **Save artwork into media folders** ticked

and in Libraries → **NFO Settings**: *Save image paths within nfo files*
**off** (it would write the old container's paths), *User for watch data*
**none** (watched state is carried another way, and a copy in the files only
goes stale).

These are the old server's settings only. On the new one the media is
read-only to Jellyfin — every write beside it would fail, said only in its
log — so untick them there (a copied config brings them along; `doctor`
names each library with one on). It reads the files either way.

Ticking these writes nothing for what you already have: Jellyfin writes a
metadata file only when it downloads metadata or someone edits the item. A
library scanned with them on from the start has them; count what is missing
(read-only — your media folder, your video extensions):
```
find /your/media/tv -type f \( -iname '*.mkv' -o -iname '*.mp4' \) > /tmp/vids.txt; wc -l < /tmp/vids.txt
while IFS= read -r f; do [ -e "${f%.*}.nfo" ] || [ -e "$(dirname "$f")/movie.nfo" ] || echo x; done < /tmp/vids.txt | wc -l; rm -f /tmp/vids.txt
```
Do not refresh with *Replace all metadata* to fill the gap: it fetches
everything from the internet again and overwrites your own edits.

**3. Trickplay.** The new server keeps it on the data drive
(`DATA_ROOT/jellyfin/trickplay`), never beside the media, and makes it again
in the background for every new item — a path change included. Nothing to do
here; time, not anything lost.

**4. Can the old server write beside the media?** A folder it cannot write
gets no metadata file, and only Jellyfin's log says so. The usual cause is a
`sudo mv` or `sudo cp` by hand: the result belongs to root. Count the
folders Jellyfin's user cannot write (its numeric user and group: your
compose file's `PUID`/`PGID`):
```
find /your/media -type d ! \( -uid 1000 -perm -u+w \) ! \( -gid 1000 -perm -g+w \) -printf '%u:%g %m  %p\n'
```
Fix only what it lists, mode first, then the owner the rest of that library
has (the arr that manages it) — `chmod 775` the folders and `664` the
files, then `chown <arr>:<group>`. On an NFS share, `sudo` on the client
writes as root only when the export lets root through (no root squash);
with root squash, change ownership on the NAS itself.

**5. When you move a library by hand** (a path changed in Jellyfin itself,
not through the arrs), the order matters:
1. move or remount the media first — the old path empty or gone;
2. remove the old path from the library, and scan;
3. add the new path, and scan.

Removing a path while its files are still there deletes each removed item's
trickplay folder beside the media. Adding the new path before removing the
old loses the watched state: Jellyfin gives a new item the history its
old item left behind only on the new item's first save.

**What survives a path change, on its own (Jellyfin 12.4):**

| | |
|---|---|
| Watched, favourite, play position | Kept for movies (by IMDb or TMDb ID) and for series with a TVDb, IMDb or custom ID. **Lost for a series with only a TMDb ID** — series never match on TMDb. Kept for 90 days after the old item goes. |
| Date added | Kept, from the metadata file's `<dateadded>` |
| Trickplay | Made again in the background (the new server keeps it on the data drive) |
| Playlists and collections | **Their entries are lost** — re-added by hand or through the API |
| Intro Skipper's segments, chapter images, per-item display settings | Lost; segments and chapter images are made again |

This is why the media's paths matter: keep them, and none of the table
above applies.

## Your household's accounts
Moving onto the portal (authentik) does not start everyone over. Invite each
person; once they have joined, `./mediastack.sh link-account <username>` ties
their existing Jellyfin, Kavita and Audiobookshelf accounts to the portal one,
keeping watch history, reading and listening progress and Seerr requests. You
choose which local account is theirs in each app and confirm a plan first —
see "The portal and the gate" in the README.

## First backup sizing
Your first `backup` archives the whole config tree — Jellyfin metadata can
be many GB. The command checks free space first and refuses rather than
writing a partial archive; point BACKUP_ROOT somewhere with room.
