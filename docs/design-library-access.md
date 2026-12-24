# Design: library access, names and kinds of your own

*Status: designed 24 Dec 2026, not built; after the MVP. The owner's calls:
libraries declared in one place, renamed and re-gated by the household, not
hardcoded per service; restricted libraries for adult content, personal
libraries and the like; no separate adult or children groups; a person is
listed once and never has to be listed again for what they already have;
Kavita's and Audiobookshelf's access stays in those apps for now. Builds on
[design-libraries.md](design-libraries.md); the guide to what exists today
is [libraries.md](libraries.md).*

## Why

- **Every library is everyone's.** Portal accounts reach Jellyfin with "all
  libraries"; Navidrome's libraries go to everyone who may open it; Kavita's
  new people get every library. A library meant for some (Whisparr's, a
  person's own) is visible to everyone the moment it exists.
- **Names live in the apps.** A main library's name is whatever Jellyfin
  holds; a rebuilt Jellyfin gets the stack's defaults back.
- **A kind of your own is half-supported.** Its setting must be declared in a
  service folder even when no service uses it, and its Jellyfin library is
  made by hand (libraries.md, "Two gaps").

## Goals

- **One file says what libraries exist, what they are called, and who sees
  them:** `custom/libraries.ini`, the file that already lists extra folders.
- **Nothing changes for an install that doesn't use it.** No `access` or
  `people` anywhere: everyone sees everything, as today.
- **The stack only takes back what it gave.** A grant made by hand in an app
  is never undone; a person is never listed just to keep what they have.
- **Fail loud:** a name, kind or person the file mentions that doesn't exist
  is refused, every problem listed, as the file's other problems are.

## 1. The file

`custom/libraries.ini` gains a second kind of section, and three keys.

```
# A kind's main library: rename it, re-gate it
[kind:movies]
label  = Films

[kind:adult]                  # Whisparr's kind, restricted by default
access = everyone             # this household doesn't gate it

# An extra folder, as today, now with access
[my-videos]
kind     = home-videos
jellyfin = own
label    = My videos
access   = restricted
people   = alex
```

| Key | In | | |
|---|---|---|---|
| `label` | `[kind:X]`, folder sections | optional | the library's name in Jellyfin and Navidrome. On `[kind:X]`, `wire` renames the main library to it (today it never renames one) |
| `access` | `[kind:X]`, folder sections | optional | `everyone` or `restricted`. Default: the kind's (below) |
| `people` | `[kind:X]`, folder sections | optional | portal usernames, comma-separated, that the stack grants a restricted library to |

**Rules, each refused with its line when broken:**

- `[kind:X]`: X is a kind (the stack's or yours). It takes only `label`,
  `access` and `people`: folders, paths and `jellyfin` belong to folder
  sections.
- `people` only where the library is `restricted`: an `everyone` library is
  everyone's already.
- A folder that **joins** its kind's library (`jellyfin = join`, the
  default) can't set `access`, `label` or `people`: it is the same library,
  so it follows `[kind:X]`. Give it `jellyfin = own` to gate it apart.
- A name in `people` that isn't a portal account is refused, named. One that
  was deleted from the portal later is a doctor warning, not a refusal (the
  file shouldn't break `up` because someone left).

## 2. Where `access` comes from

In order, first found wins:

1. the folder's own section (`jellyfin = own` folders);
2. `[kind:X]`;
3. the kind's default: a new fifth column, `access`, in `lib/kinds.tsv`
   (`everyone` for every kind but Whisparr's `adult`, `restricted`).
   `custom/kinds.tsv` rows may add the column; without it, `everyone`.

## 3. Kinds of your own, finished

- **A kind's setting is declared by its own row** when no service declares
  it: type `dirname`, default the kind's name. A service of yours declaring it
  still wins (its description, its default).
- **`[kind:X]` makes the kind's Jellyfin library** when the kind is video and
  no arr makes one: named by its `label`, or the kind's name capitalised.
  A kind like `home-videos` then needs one row and one section, no service
  folder.

## 4. What each app gets

| App | New people | Restricted libraries | Who changes a grant |
|---|---|---|---|
| Jellyfin | every `everyone` library | the people listed, plus anyone ticked by hand | the file (`people`), or the app by hand |
| Navidrome | every `everyone` library | the same | the same |
| Kavita | every library except those on a restricted folder | ticked by hand in Kavita | Kavita, by hand (scripted grants: a maybe, below) |
| Audiobookshelf | its own default | ticked by hand | Audiobookshelf, by hand |

**Kavita and Audiobookshelf stay in their own screens** (the owner's call):
their libraries are the household's to arrange, and the stack only matches
each one to a folder by its location. What the stack does there is small:
Kavita's default for new people (which `wire` already keeps) leaves out
every library whose folders are all restricted, so a new person never gets
one by default. doctor lists their libraries on restricted folders and who
holds each, as information.

## 5. Grants: given once, taken back only if the stack gave them

The stack records each grant it makes in `local/people/library-grants`
(app, library, person, when; backed up with `local/`). On every `wire`
(and people-sync, for a new person):

| Situation | What the stack does |
|---|---|
| A name added to `people` | grants the library, records it. If they had it already (by hand), records nothing |
| A name removed from `people` | revokes it **only if the record says the stack granted it**. A hand grant stays |
| A new person | grants every `everyone` library, records each |
| A new `everyone` library | grants it to every person, records each |
| A grant taken away by hand | left away: the record says it was given; it is never given again |
| A library becomes `restricted` | everyone the stack granted it to loses it, unless listed in `people`; hand grants stay. Said before it happens, every name |
| A library becomes `everyone` | granted to every person who lacks it, recorded |

**Jellyfin's "all libraries" switch.** While no library is restricted,
nothing changes: portal accounts keep "all libraries", exactly as today.
The first time one is, `wire` says what it is about to do, then:

- sets the LDAP plugin's defaults for new accounts to the `everyone`
  libraries instead of "all libraries";
- turns every portal account on "all libraries" into an explicit list of the
  `everyone` libraries plus its listed restricted ones. Their own view of
  the `everyone` libraries doesn't change; they lose only what is
  restricted.

After that, "all libraries" set on a person by hand is the admin's choice:
doctor warns, naming the person and the restricted libraries it shows them;
`wire` leaves it. The stack's own admin account is never touched.

**Adding or removing a person is one line.** Add their name to `people`, or
take it out, then `./mediastack.sh wire`. Nobody has to be listed to keep a
library they have; a person granted by hand stays granted until someone
unticks them in the app.

## 6. Seeing it

`./mediastack.sh doctor` lists each restricted library with its holders,
each marked **listed** (in `people`), **by hand**, or **all libraries**
(a hand-set switch, warned). Kavita's and Audiobookshelf's are listed the
same way, as information.

A convenience verb is optional and later: `./mediastack.sh access library
<name> add|remove <user>`, which edits the file and runs `wire`, so nobody
has to open an editor. The file stays the truth.

## 7. Examples

**Whisparr, ungated.** The household doesn't want it hidden:

```
[kind:adult]
access = everyone
```

**Whisparr, for two people.** The default is restricted; list them:

```
[kind:adult]
people = alex, sam
```

**A personal library.** A kind of your own and a folder only one person
sees:

```
# custom/kinds.tsv
home-videos	MEDIA_DIR_HOME_VIDEOS	-	yes

# custom/libraries.ini
[my-videos]
kind     = home-videos
jellyfin = own
label    = My videos
access   = restricted
people   = alex
```

**Rename Movies:**

```
[kind:movies]
label = Films
```

**3D films** (drafts/radarr-3d): its kind gets `restricted` in its row if
the household wants it asked for, `everyone` otherwise; the same `people`
line works.

## 8. Not in this design

- **Groups.** No adult or children groups (the owner's call): people are
  listed by name. A household that wants a group lists the names.
- **Age ratings and parental controls.** Jellyfin's own per-person settings,
  untouched.
- **Kavita and Audiobookshelf grants by script.** A maybe (roadmap): Kavita
  can do it, two ways, and neither is wanted yet. Its admin API can set a
  person's libraries (the endpoint to confirm on the pinned version). Its
  OIDC sync reads `library-<Name>` roles from the portal at each login, but
  then its own Users screen can't edit access, so hand grants would end.

## 9. To verify before building

- The Jellyfin LDAP plugin's default library list for new accounts (its
  `EnabledFolders` beside `EnableAllFolders`) on the pinned plugin.
- Whether a Jellyfin library keeps its id, and people's access to it, when
  renamed through the API.
- Navidrome's per-person library API on the pinned version (0.58 or later).
- What Jellyfin's admins see: whether `IsAdministrator` reaches libraries
  outside a person's list.

## Build order and costs

1. The parser: `[kind:X]` sections, the three keys, the rules (section 1);
   `kinds.tsv`'s `access` column and its checks.
2. The record (`local/people/library-grants`) and the grant rules
   (section 5), Jellyfin first, Navidrome second.
3. The one-time switch from "all libraries", with its warning.
4. Kavita's default leaving out restricted folders; doctor's listing.
5. `label` renames; kinds of your own declared by their row; `[kind:X]`
   making a kind's Jellyfin library.
6. Docs: libraries.md's "Who sees which library" rewritten; the README.

The largest pieces are the grant rules and the one-time switch: they touch
every portal account, so the matrix needs a fixture with a restricted
library, a hand grant, a listed person and one removed.
