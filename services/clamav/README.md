# ClamAV — the import gate's virus scanner

The import gate checks every download before an app files it into the
library: Sonarr, Radarr (each instance), Lidarr and LazyLibrarian run it,
and refuse what it refuses. It checks two things:

- **The file is what its name says.** ffprobe must find a real video stream
  in a video (Sonarr, Radarr); an audio file (Lidarr) and a book or
  audiobook (LazyLibrarian) must start with its type's own bytes. A program
  renamed `.mkv`, `.mp3` or `.epub` is refused.
- **ClamAV finds nothing in the download.** Everything that came with it is
  scanned — a release carrying malware is not trusted, whatever its media
  file is.

It sits behind Cleanuparr's malware blocker
([services/cleanuparr](../cleanuparr/README.md)), which keeps the client from
downloading anything but media in the first place: the gate is the check at
the door for what got through. Seeding is untouched: a file that passes is
hardlinked into the library as without the gate.

## Turning it on

```
./mediastack.sh enable clamav                 # starts ClamAV; the arrs and LazyLibrarian restart with the gate
./mediastack.sh wire                          # switches the gate on in each, proven first
```

It costs memory: about 1 GB for its signatures (958 MiB measured, Dec 2026),
held while it runs
(`enable` says what your host has free). Its first start loads them — a
minute or two before it answers. It runs outside the VPN: its own updates
are its only traffic (below), and they carry nothing of yours.

## Commands

The ones that touch it; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status clamav                 # state and health
./mediastack.sh logs clamav                   # what it found, its signature updates
./mediastack.sh wire clamav                   # the gate on in each app, proven from inside it
./mediastack.sh doctor                        # it answers, its signatures' age, each app on the gate, what the gate refused today
./mediastack.sh disable clamav                # off: each app imports without the gate again
```

## What mediastack sets up

- **ClamAV** (`clamav/clamav`, its signatures in the image, kept current by
  its own freshclam): asked through a socket in `config/clamav/run/` — a
  folder only the media group may enter, so the apps that import, nothing
  else. No network port; alone on a network of its own, with a way out for
  its updates and to nothing of the stack's: it reads what strangers made.
  Its settings are `services/clamav/clamd.conf`: its `SHUTDOWN` command off,
  one copy of its signatures in memory (an update holds scans for under a
  minute instead of doubling its memory), files over 100 MB passed
  unscanned (a video, a long audiobook: the first check covers those).
  Its health check also holds it to the signatures freshclam fetched: at a
  start, freshclam can replace them just after clamd loaded the old ones in a
  way clamd never notices, so the check asks it to reload when the two differ.
- **The gate** (`services/clamav/gate/import-gate.sh`), mounted read-only into
  each app that imports downloads while ClamAV is enabled, with
  `config/clamav/` (its socket, its log).
- **Each app pointed at it**, proven first: `wire` runs the gate's own check
  inside the app, as the app's user — ClamAV answers, the log is writable,
  ffprobe is there for video — and only then switches it on. Sonarr, Radarr
  and Lidarr: *Settings → Media Management → Import Using Script*.
  LazyLibrarian: its external preprocessor (*Settings → Processing*,
  `EXT_PREPROCESS`), in its `config.ini` while it is stopped, read back; its
  test button there runs the gate's own check. `disable clamav` switches each
  back off (its rewire, right after ClamAV goes: an import in those seconds
  is not checked, and waits).

What the apps do with the gate's answer:

| The gate | Sonarr, Radarr | Lidarr | LazyLibrarian |
|---|---|---|---|
| checked | imports (hardlinks) as before | the same | the same |
| refused (exit 1) | *Import failed*, in its queue | the same | failed: the download moved to `<folder>.fail`, the book searched again |
| not checked (exit 4): ClamAV did not answer, or a check could not run | *Import failed*: import it again once ClamAV answers | the same | the same as refused — so for it the gate first waits up to 10 minutes for ClamAV to answer |

Lidarr reads a script's exit code, not its output (0 and 2 mean it copied
the file itself), so the gate answers it 3 — "let Lidarr move it" — and never
2.

LazyLibrarian has no "try again": any non-zero answer fails that download
for good (read in its source, Dec 2026: `postprocess.py`,
`_handle_failed_processing`). The grab is marked *Failed* with the gate's
words, the book goes back to *Wanted* so it searches for another release, and
the download's folder is moved to `<folder>.fail` beside it — out from under
the download client, whose torrent then shows missing files and stops
seeding (`DEL_DOWNLOADFAILED`, off by default, would delete it instead). So
a ClamAV restart, signature reload or nightly backup must not cost it a good
book: for LazyLibrarian the gate asks ClamAV every 10 seconds for up to 10
minutes before it answers "not checked". A file that is not what its name
says is refused at once — that check needs no ClamAV.

A season pack is scanned once: the gate remembers a download it found clean,
by its files' names, sizes and times, until the app is recreated.

## What stays yours

- An import script or preprocessor of your own: never replaced or cleared.
  `wire` fails for that app instead, saying its downloads are not checked.
- What to do with a refused download: for the arrs it stays in the download
  client and in the app's queue, out of the library; LazyLibrarian's is in
  `<folder>.fail` in its download folder, its torrent left with missing files.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its socket | `config/clamav/run/` | no |
| the gate's log: time, app, verdict, path, why | `config/clamav/log/refused.tsv` | no |
| each app's last download checked fine (one line: when) | `config/clamav/log/passed-<app>` | no |
| its signatures | inside its container: a new one starts from the image's, then fetches what changed | no |

## Known gaps

- **ClamAV knows malware, not media exploits.** Its signatures rarely cover a
  file crafted to break a player; the first check proves a video is a real
  container, not a harmless one.
- **Files over 100 MB pass unscanned**, as ClamAV ships: videos, and an
  audiobook in one large file. The type check still runs on them.
- **A disc image** (`.iso`, `.img`) is refused: ffprobe cannot read it as a
  video. Cleanuparr's list keeps the client from downloading one anyway.
- **A download ClamAV cannot read** (a file not readable by others in your
  data tree) is "not checked": the gate never passes what it could not scan.
- **An app's own download folder that is not a category the stack makes**:
  the gate scans that folder whole for each download in it — slower, and a
  neighbour's malware refuses it too ([the gate's list](gate/import-gate.sh),
  `CATEGORIES`).
- **LazyLibrarian's own preprocessing runs before the gate**: its ebook
  conversion (Calibre's `ebook-convert`) and its audiobook merging (`ffmpeg`)
  read the download first. Neither is in its image, so neither runs unless you
  add one.
- **Its image is one feature release** (`1.5`): ClamAV stops sending
  signatures to a release past its end of life, so the image is moved on by
  hand ([docs/watchlist.md](../../docs/watchlist.md)).
- **Cleanuparr's LazyLibrarian support is experimental**, as its makers say:
  its list for LazyLibrarian's downloads is on, but watch its first refusals.

## Troubleshooting

- `./mediastack.sh doctor` — names each app not on the gate, and what the gate
  refused or could not check in the last day, with why and when the last one
  was. A download tried again and again is named once. What an app could not
  check is said as stale, not a problem, once that app has had a download
  checked since (ClamAV back after the nightly backup, say).
- **Every import fails, "Script exited with non-zero exit code: 4"** (or
  Lidarr's "Moving with script failed! Exit code 4"): ClamAV is not answering —
  `./mediastack.sh logs clamav`; after a start it loads for a minute or two.
- **"Exit code 1"**: the gate refused it — `config/clamav/log/refused.tsv`
  says why. Remove it from the download client and blocklist the release in
  the app's queue.
- `./mediastack.sh wire clamav` after an app was recreated or re-enabled: it
  proves the gate in each again.
