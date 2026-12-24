# Radarr (3D) — 3D films, kept apart — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Started 17 Dec 2026; drafted through on
23 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`9f37182`; Radarr `7.0.3.10918-ls331` (radarr-4k's pin), its API `v3`;
Jellyfin's `Emby.Naming` Format3DRules and Radarr's `FileNameBuilder`, read
from their sources on 23 Dec 2026.

A Radarr for 3D copies, in a library of their own, the way Radarr (4K) keeps
4K apart: a 3D copy never replaces the regular one, and each follows its own
rules. A Radarr instance holds one copy of a film, so 3D needs its own.

## Done

- `compose.yml` — Radarr (4K)'s, made the 3D instance's: its own config,
  user, port (7880), category `movies-3d`, root folder
  `data/media/movies-3d` (`MEDIA_DIR_MOVIES_3D`), Jellyfin library
  *Movies (3D)*, behind the gate, inside the VPN like the other arrs; the
  image pinned as radarr-4k's, doctor's error labels as every arr's, and
  two new labels (below).
- `wire.tsv` — Radarr (4K)'s relations: a media manager wanting a download
  client, indexers, the virus scan and notifications.
- `radarr-3d.sh` — its own setup, through a hook in `arr_wire` (below):
  - three custom formats: **3D HSBS** (half side-by-side: `H-SBS`, `HSBS`,
    `Half-SBS`…), **3D HTAB** (half top-and-bottom, also named over-under:
    `H-OU`, `HOU`, `Half-TAB`…), **3D other layout** (full-frame SBS/TAB,
    MVC, a disc image: `BD3D`, `BD25`/`BD50`, `COMPLETE.BLURAY`);
  - the profile **3D (1080p, half SBS/TAB)**, built from Radarr's own
    schema: Bluray-1080p and WEB 1080p allowed, cutoff Bluray-1080p; the
    two half layouts +100, other layouts −10000, minimum score 100 — so a
    release that is not half SBS or half TAB is never taken;
  - naming: `{Movie CleanTitle} ({Release Year}) {Custom Formats:3D HSBS,3D HTAB} {Quality Full}`
    → `Avatar (2009) 3D HSBS Bluray-1080p.mkv`, which Jellyfin reads as
    half side-by-side.
  Each piece is made once (`local/state/radarr-3d-setup`) and then left to
  the household: wire never rewrites a profile someone tuned; a piece
  someone removed is a warning, not put back.

## Decided (17 Dec 2026)

1. **Its quality: 1080p, half side-by-side or half over-under.** 3D
   Blu-ray is a 1080p format (there is no 4K 3D disc), so 1080p is the
   ceiling, not a compromise. Half SBS / half OU plays on the most 3D TVs
   and VR headsets, and Jellyfin knows it by the file's name; full Blu-ray
   3D (MVC) is better but few players show its second eye. TRaSH has no 3D
   profile — its guides block 3D as unwanted (−10000 in its 1080p streaming
   profile) — so this instance gets its own (built: `radarr-3d.sh`).
2. **Seerr: a second regular Radarr, never the default.** Seerr keeps one
   default regular server and one default 4K server, any number of others.
   Ordinary requests go to the default; people with Seerr's *Advanced
   Requests* permission get a server picker in the request window (it
   appears once two servers of one kind exist) and choose *Radarr (3D)*.
   Its profile takes only 3D releases, so what lands there comes in 3D.
   `seerr_arr_add` already adds a non-default regular server for an
   instance that is neither the base nor `-4k` — it needs the profile
   (below).
3. **Jellyfin: the layout in the file's name.** *Checked against its
   source (23 Dec 2026):* Jellyfin splits a file's name on space, `.`, `-`,
   `_`, `(`, `)`, `[`, `]`, any case, and knows `hsbs`, `sbs`, `htab`,
   `tab` after a `3d`, and `fsbs`, `hsbs`, `sbs`, `ftab`, `htab`, `tab`,
   `sbs3d`, `mvc` alone. It has **no `ou`/`hou` token**: over-under is
   `htab` to it — hence the format's name **3D HTAB**, whatever the release
   called it. Radarr's `{MediaInfo 3D}` writes only "3D" (MVC files), so
   the layout comes from the custom formats, through
   `{Custom Formats:3D HSBS,3D HTAB}` (only those two, space-joined:
   Radarr's `GetCustomFormatsToken`).
4. **Players**: the README, when shipped, says 3D plays on few clients
   (some TVs, VR headsets, a few desktop players).

## Open — to settle before shipping

- **A plain `SBS` / `TAB`** (no "half", no "full") is scored 0 and so
  refused. Most such releases are half; Jellyfin reads plain `sbs` as half.
  Take it as half (a third pattern, a lower score), or keep refusing?
- **Half SBS against half TAB**: scored equal, so whichever comes first
  stays. Prefer one (SBS is the commoner, and what most VR players expect)?
- **Who may ask for 3D in Seerr**: *Advanced Requests* is wider than 3D (it
  also picks profiles and folders for every request). A Seerr tag or a
  separate permission does not exist; say so in the README, or wire a
  household group that gets it?

## Shipping it — what changes outside this folder

Found while drafting: a second Radarr is more than its folder. When it moves
to `services/radarr-3d/`, these need it too (the places Radarr (4K) is named,
and three that 4K never needed because TRaSH serves it):

- `docker-compose.yml` — its `compose.yml` in the include list (name order:
  check-registries holds it)
- `lib/kinds.tsv` — the kind `movies-3d` (setting `MEDIA_DIR_MOVIES_3D`,
  category `movies-3d`, a video library)
- `lib/env.schema.tsv`, `.env.example` — `MEDIA_DIR_MOVIES_3D`,
  `RADARR_3D_UID` (the next free user id), `RADARR_3D_UPDATE`; a schema
  bump and its migration
- an icon (`icon.png`, Radarr's, as Radarr (4K) uses — with its licence
  entry)
- **`services/_arr/arr.sh`** — `arr_wire` calls an instance's own setup
  after its root folder: `declare -F "${s//-/_}_arr_setup" >/dev/null && "${s//-/_}_arr_setup" "$s" "$url" "$key"`
- **`services/recyclarr/recyclarr.sh`** — `mediastack.trashprofile: "own"`:
  `recyclarr_questions` sets `TRASH_PROFILE_RADARR_3D=skip` without asking,
  `trash_preset_words` says "its own profile (TRaSH has none for this)";
  `lib/labels.tsv`'s entry for the label names the value
- **`services/seerr/seerr.sh`** — `seerr_arr_profile` asks first for an
  instance's `mediastack.qualityprofile` (a new label: `lib/labels.tsv`),
  before its TRaSH profile, else Seerr asks for the first profile ("Any")
- the matrix: `scripts/matrix.sh`'s `pass_runs_service` arr list,
  `scripts/gen-pairs.sh`'s arr sets, a fixture that runs it, the snapshot
  fixtures regenerated (`test-snapshot.sh --bless`, the diff reviewed)
- `scripts/test-logerrors.sh`'s list of arrs carrying the error labels

Each of these could come from the folder itself — the roadmap's "a service
is one folder" (after the MVP); this draft is its first test case: seven of
the places above are that item's to make unnecessary.
