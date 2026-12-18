# LazyLibrarian — books, found and fetched

LazyLibrarian is the arrs' counterpart for books — the stack's Readarr
replacement: it follows authors, searches the indexers Prowlarr gives it for
their ebooks and audiobooks, sends them to the download client, and files them
where Kavita and Audiobookshelf read them.

## Turning it on

```
./mediastack.sh enable lazylibrarian
```

Its address: `https://books-dl.<your domain>` with Traefik, or
`http://<host>:5299` on the LAN — this host only while the portal guards it.
It runs behind the VPN by default, so its searches and grabs use the tunnel.

## Signing in

**Its page has no login of its own.** With the portal, the portal guards it
(an admin tool). Without, `wire` gives it the shared arr login — a browser
sign-in prompt — and `set-credentials arr` keeps it in step. Its API takes
only its key either way, so Prowlarr is unaffected.

## Commands

The ones that touch LazyLibrarian; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status lazylibrarian          # a deep view: state, health, version, address
./mediastack.sh logs lazylibrarian            # its log, live (--no-follow: what is there now)
./mediastack.sh wire lazylibrarian            # its API, download client, folders, login, telemetry off
./mediastack.sh wire --verify                 # what drifted, changing nothing (its settings included)
./mediastack.sh set-credentials arr           # a new shared login (its page's too)
./mediastack.sh vpn lazylibrarian off         # outside the VPN (on: back inside)
./mediastack.sh disable lazylibrarian         # off; Prowlarr's entry for it saved
```

## What mediastack sets up

- **Its API**, off on a fresh install, switched on with a key of its own.
- **The download client** the stack uses (`DOWNLOAD_CLIENT`: qBittorrent,
  Deluge or Transmission), with its login; downloads under the label `books`
  in `data/torrent/books`, picked up there and filed into `data/media/books`
  (ebooks) and `data/media/audiobooks` (`MEDIA_DIR_BOOKS`, `MEDIA_DIR_AUDIOBOOKS`).
- **A book source:** a fresh LazyLibrarian has none on (OpenLibrary is
  named, but its switch is off), so every search and import finds nothing,
  without an error. `wire` turns OpenLibrary on (it needs no key) the first
  time none is, and remembers: a source you pick instead (Hardcover, a Google
  Books key) stays yours, and turning them all off later gets a warning, not
  an override.
- **A drop folder for books you bring yourself:** `data/intake/books`, the
  media group's (copy into it over SSH or a share). In LazyLibrarian,
  Manage → **Import Books** files what is there into the library — authors
  added as needed — and leaves what it cannot match where it was. The import
  *moves* what it files: its "keep original files" switch is left off,
  because the same switch also keeps every finished download's source
  behind. A book it will not identify can be pinned by its id in the
  folder's name (`… LL.(12345)`).
- These live in its `config.ini`, so they are written while it is stopped —
  only when one differs — and each is read back after its start; its API
  could not set them reliably.
- **Registered in Prowlarr** as an app, Full Sync: its indexers come from
  Prowlarr like the arrs'.
- **Its login** (above).
- **No telemetry and no update check** (the stack owns updates), each turned
  off once; turned back on in its UI, they stay on. The update check is off
  from its very first start: it runs at every start before its web page
  opens, and with GitLab unreachable it held that page shut for 5 minutes —
  so a new install's `config.ini` is made with it off (provision).
- **Connected to Cleanuparr** (when it runs): a download keeps only books,
  comics and audiobooks — a program or a shortcut in it is skipped, and one
  with nothing left is removed and searched again
  ([services/cleanuparr](../cleanuparr/README.md)).
- **Its notifications to the hub** (with the `apprise` profile): two entries
  in its Apprise list, `mediastack-ops` (a book grabbed, a download that
  failed) and `mediastack-users` (a book filed: "your book is ready"). Its own
  Test button (Settings → Notifications) proves them; its API has no test.
- **The import gate** (with `enable clamav`): its preprocessor runs the gate
  before each import — every book and audiobook must start as its type does,
  and ClamAV scans the download ([services/clamav](../clamav/README.md)).

## What stays yours

- Authors and books it follows, its search and processing settings, its own
  notifications (every Apprise entry but mediastack's two, and every other
  notifier).
- Its folder naming pattern, once you change it.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database, `config.ini` (its API key, its download client's login), covers | `config/lazylibrarian/` | yes |
| downloads in progress | `data/torrent/books/` | no — the data tree |
| ebooks and audiobooks it filed | `data/media/books/`, `data/media/audiobooks/` | no — the data tree |
| books dropped for import, not filed yet | `data/intake/books/` | no — the data tree |

## Known gaps

- **Its `config.ini` holds passwords in plain text** — the download client's,
  and its page's login — and so does every restore point that holds it.
- **No portal sign-in of its own**: past the portal it is open to whoever the
  gate admits.
- **A download the import gate refuses fails for good** (read in its source,
  Dec 2026): marked *Failed* with the gate's words, the book back to *Wanted*
  so it searches for another release, the download moved to `<folder>.fail`
  — its torrent left with missing files, no longer seeding. It cannot tell
  "not checked" from "refused", so the gate waits up to 10 minutes for ClamAV
  before saying it ([services/clamav](../clamav/README.md)). Not yet seen
  live: the first real refusal confirms it.

## Troubleshooting

- `./mediastack.sh wire lazylibrarian` — says each setting it wrote or found,
  and the ones that did not read back.
- **Prowlarr skipped it**: it had no API key yet — `wire lazylibrarian`, then
  `wire prowlarr` (a full `wire` does both in order).
