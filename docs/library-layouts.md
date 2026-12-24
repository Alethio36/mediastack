# Library layouts: how files sit inside each kind's folder

*Status: the rules, written 24 Dec 2026. Films, series and music already
follow them through the apps that file them; books and audiobooks follow the
folder shape, with their sidecar files still to confirm; comics, YouTube and
games arrive with their drafts. What is still to do is listed under each
kind and in "To do". Where each kind's folder is,
and how to add folders: [libraries.md](libraries.md).*

## The principle

**Lay each kind out so every app that might read it can, now or later.**
The household picks its readers (Kavita or Calibre-Web-Automated for books,
say) and may change its mind; the files shouldn't have to move when it does.
So each kind's rule is the shape most of its readers agree on, checked
against each one's own documentation, and the metadata goes where readers
look for it first, usually *inside* the file, with a copy beside it where
some reader wants one.

Three rules hold for every kind:

- **One item per folder, never files at the top of the kind's folder.**
  Kavita reads only files inside a series folder; Audiobookshelf uses one
  library item per folder and ignores files at the root; Calibre imports
  "one book per directory".
- **The app that files it names it.** Nobody renames by hand: the arr, or
  the stack's settings for it, decide the names, so a rebuilt app files the
  same way.
- **Tags inside the file are the truth; sidecar files are copies.** A sidecar
  (`.nfo`, `.opf`, `cover.jpg`) helps the readers that read it, and is never
  the only place a fact lives.

## Films and series

```
movies/<Title> (<Year>)/<Title> (<Year>) <quality>.mkv
tv/<Series> (<Year>)/Season 01/<Series> - S01E01 - <Episode>.mkv
```

`movies-4k` and `tv-anime` the same. Filed by Radarr and Sonarr with the
naming the stack sets. Read by Jellyfin and ErsatzTV. Jellyfin writes nothing
into these folders (its art and trickplay live in `DATA_ROOT/jellyfin/`):
the folders stay the arrs'.

## Music

```
music/<Artist>/<Album> (<Year>)/<NN> - <Title>.<ext>
music/<Artist>/<Album> (<Year>)/cover.jpg
```

Filed by Lidarr, whatever source found the release (an indexer, and later
slskd or YouTube through Tubifarry: the drafts). One album per folder.
Navidrome and Jellyfin read the **tags**, not the folders, so a correctly
tagged file shows up right even in the wrong folder; the folder layout is
for people and for tools that don't read tags. The album's cover sits beside
it as `cover.jpg`, which Navidrome and Jellyfin both pick up.

**To do with the music drafts:** the quality tiers (lossless, high, any)
decide what Lidarr keeps, not where; a YouTube-sourced track is marked as
such in its tags so an upgrade can find it.

## Books

```
books/<Author>/<Title>/<Title> - <Author>.epub
books/<Author>/<Title>/<Title> - <Author>.pdf      (any other format, same folder)
books/<Author>/<Title>/metadata.opf
books/<Author>/<Title>/cover.jpg
```

Filed by LazyLibrarian (its folder pattern is `$Author/$Title`). Every
format of one book in one folder. Who reads it:

| Reader | What it uses |
|---|---|
| Kavita (the default reader) | the metadata **inside** the file (an epub's own title, author and series); it ignores sidecar files. A series is grouped by that metadata, not by folders |
| Calibre-Web-Automated (an option) | imports one book per folder; keeps its own `metadata.db` and its own copy laid out `<Author>/<Title> (<id>)/` |
| Grimmory (an option, later) | folders and embedded metadata |
| Calibre on a desktop | "Add books from directories, one book per directory" imports the tree as it is |
| Audiobookshelf (ebooks) | one item per folder, reads `metadata.opf` |

So the metadata goes in both places: embedded in the epub for Kavita, and
`metadata.opf` plus `cover.jpg` beside it for Calibre, Audiobookshelf and
anything else that reads Calibre's layout. The folder layout is already
Calibre's minus Calibre's `(<id>)` suffix, which only Calibre needs.

**To do (after the MVP promote):** confirm, then have `wire` set,
LazyLibrarian's file naming and whether it writes `metadata.opf` and
`cover.jpg` and embeds metadata. Check how Kavita treats Calibre's
`<Title> (<id>)` folder names, for a household moving from CWA to Kavita.

## Audiobooks

```
audiobooks/<Author>/<Series>/<NN> - <Title>/<files>
audiobooks/<Author>/<Title>/<files>                 (not in a series)
audiobooks/<Author>/<Title>/metadata.opf, cover.jpg
```

Audiobookshelf's own layout: it parses author, series and title from the
folders (`{Author}/{Series}/{Book}` or `{Author}/{Book}`), and reads the
file's tags and an OPF file too, with the folders lowest in priority. Every
file of one book in that book's folder, never loose under the author.
Filed by LazyLibrarian; Audiobookshelf may also edit metadata in place (it
mounts this folder read-write).

## Comics

```
comics/<Series> (<Volume year>)/<Series> #<NNN> (<Year>).cbz
```

ComicInfo.xml **inside** each archive is the metadata. Filed by Mylar3 (the
draft): its series folder format is `<Series> (<Year>)`, and it writes
ComicInfo.xml. Read by Kavita's *Comic Vine* library type, which uses
ComicInfo.xml first and falls back to the closest folder matching
`Series (Volume Year)`. Komga reads the same layout.

## Manga

```
manga/<Series>/<Series> Vol.<NN> Ch.<NNN>.cbz
```

One folder per series, volume and chapter in the file name, ComicInfo.xml
inside where the source has it. Read by Kavita's *Manga* library type.

## YouTube (the TubeSync draft)

```
youtube/<Source>/<file name TubeSync makes>.mkv
youtube/<Source>/<same name>.nfo
youtube/<Source>/<same name>.jpg
```

A new kind, `youtube`, shown in a Jellyfin **Shows** library: each source (a
channel, a playlist, the household's "To keep" playlist) is a show, each
video an episode. TubeSync writes an episode `.nfo` beside each video with
season and episode numbers, which is how Jellyfin orders them without an
online database knowing the channel. NFO files must be on for every source;
TubeSync can create missing ones afterwards if a source was added without.

## Games (the RomM draft)

```
games/<platform>/roms/<game files>
games/<platform>/bios/<BIOS files>
```

RomM's "structure B", one folder per platform with its BIOS beside it.

## Podcasts and recordings

- **Podcasts:** Audiobookshelf downloads and files its own, one folder per
  podcast.
- **Recordings:** Dispatcharr's, as it files them; Jellyfin shows them.

## To do

| What | When |
|---|---|
| LazyLibrarian: naming, `metadata.opf`, `cover.jpg`, embedded metadata set by `wire` | after the MVP promote |
| Kavita and Calibre's `(<id>)` folder names | with the CWA draft |
| Mylar3's folder and file naming set by `wire` | with the Mylar3 draft |
| TubeSync: NFO on by default, if its settings can be set by `wire`; otherwise a README step doctor checks | with the TubeSync draft |
| Music: YouTube-sourced tracks marked in their tags | with the music drafts |
