# Design: moving an existing media stack onto mediastack

*Status: **agreed** (17 Dec 2026, the owner's). Supersedes the same day's
earlier design (a `migrate` that carried every app itself — below, "Why not
a carrying tool"). Built: `migrate discover` and `migrate check`.*

**The recommendation is a clean build.** A fresh install, the media pointed
at, the apps set up anew. It is what the stack is tested on, and nothing old
comes along that the stack does not know.

**Keeping what you have stays possible**, by hand, because the stack is laid
out so a copied folder works: [migration-existing.md](migration-existing.md)
is the guide, and `migrate` the read-only check that says, app by app,
whether keeping one is a plain copy.

## 1. What makes a copy work — the stack's promises

These hold for every app the stack ships, and are part of its contract:

- **One folder per app.** Each app's own state lives in
  `CONFIG_ROOT/<service>` and nowhere else; caches and transcodes are apart
  and rebuilt.
- **The media at the same container paths in every app** — the media tree
  at `/data` (the TRaSH layout); an app's own stored paths stay valid as long
  as the media keeps them.
- **Each app's user is a setting.** `<SVC>_UID` and `MEDIA_GROUP_GID` in
  `.env`, set in configure's UID map: an old stack's IDs can be matched
  instead of re-owning the media.
- **Adoption tools exist and are kept working on adopted folders:**
  `fix-perms` (a copied folder handed to its app's user), `wire` (keys,
  links, clients and Prowlarr reconciled with the stack, whatever the folder
  held), `link-account` (existing Jellyfin, Kavita and Audiobookshelf
  accounts tied to the portal, history kept), `doctor` (what is still off).

A change that breaks one of these is a breaking change, named in the release
notes with the step that undoes it.

## 2. When a copied folder works as it is

All four, per app:
1. **The same image** (repository), or one whose folder layout is known to
   match — the guide names the pairs it knows (Jellyfin, linuxserver →
   official: a move inside the folder).
2. **The media at the same container paths.** Otherwise the paths the app
   stored point at nothing: change them in the app itself after the copy
   (the arrs: their own editor, no files moved), or start it fresh.
3. **The image here the same version or newer.** Apps migrate their own
   databases forward, never back.
4. **The media visible on this host** before anything starts.

And the IDs: the same user and group as before, or `fix-perms` after.

Jellyfin copied this way keeps everything — watched state, playlists,
collections, skip segments, trickplay — with no rescan: the same paths give
the same item IDs. What it brings that the stack would not have made — the
old admin account and API keys, plugin settings — is reconciled by `wire`
and cleaned up as the guide says.

## 3. The check: `migrate discover`, `migrate check`

Read-only on both sides (docs/commands.md):
- `discover` reads the old stack's compose project — over SSH with a key, or
  on this host — as root, through `sudo` (its password asked once, sent to
  `sudo` on stdin, never on a command line or on disk). It keeps names,
  images, versions, IDs, folders and networks; every environment value but
  the IDs and time zone, every label and every command line are left
  behind.
- `check` maps each old container to an app here (by name, then by the one
  app its image is left to fit; anything else named with the option that
  decides it), and gives each a verdict: **copy its folder as it is**, or
  the steps (§2) — with the folder to copy and the version it ran.

It copies nothing. The copy is the operator's, by the guide: its steps are
few, and a person doing them sees what each did.

## 4. Why not a carrying tool

The design agreed earlier on 17 Dec built every step: stage, carry each app,
rehearse, cutover, finish — a fresh Jellyfin with each person's history
written through its API, Seerr's users re-tied in its database, every
torrent re-added and checked. Weighed the same day against what a general
tool must meet — another image vendor's folder layout, other media paths,
the old stack on the same host, media on the old box's own disks, versions —
each step multiplied the cases, and every one of them existed to avoid
copying a folder. A copy, with the stack's promises (§1) and the check
(§3), keeps more (Jellyfin's database whole: no rescan, nothing rebuilt)
with less to go wrong, and leaves the unusual cases to the person who can
see them.

What the Jellyfin spike found (16 Dec 2026) stays in the guide: an item's ID
is a hash of its path, so a path change makes every title new — which is
why the media's paths matter, and what to do when they must change.

## 5. Tests

`scripts/test-migrate.sh`: discover's transport (SSH stub running the real
bootstrap and payload; sudo's question at a real terminal; nothing secret
kept), and each of check's verdicts — run as the entrypoint runs a verb, in
its own process with `set -Eeuo pipefail` and its error trap.
