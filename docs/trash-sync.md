# trash-sync — TRaSH Guides quality profiles via Recyclarr

`./mediastack.sh trash-sync` keeps quality profiles on the managed arr
instances (sonarr, sonarr-anime, radarr, radarr-4k) aligned with the
TRaSH Guides using Recyclarr v8 guide-backed profiles. Lidarr is out of
scope: recyclarr supports sonarr and radarr only.

## First run

Per instance `configure` asks one of: `1080p` (TRaSH default, what quick
takes), `720p` (our space-saver: WEB-preferred, smaller grabs), `4k` (TRaSH
UHD), or `skip`. radarr-4k and sonarr-anime are pre-answered (`uhd` /
`anime`). Choices persist in `.env` as `TRASH_PROFILE_*`; change one with a
full `configure`, or in `.env`, then re-run. `trash-sync` itself asks
nothing: an instance with no profile (enabled after configure) stops it,
named, rather than being skipped quietly.

## Ownership model

Everything the sync manages is marked two ways:

* Profile names carry a `[synced]` prefix. Recyclarr tracks profiles by
  `trash_id`, not name, so the rename is stable. Constraint from upstream:
  when multiple profiles share a trash_id, at most one may be renamed per
  sync — relevant only if you add profile variants by hand.
* A custom format named `[!] Synced by mediastack — tune via
  custom/trash-overrides.yml` exists on every managed instance (installs from
  before schema 28 had it named for `local/`; the next sync renames it in
  place). It matches
  nothing (regex `\b\B`) and exists purely as a banner: it sorts to the top
  of every profile-edit dialog. Deleting it does nothing — the next sync
  recreates it. That is by design.

Do NOT hand-tune scores on `[synced]` profiles in the GUI: every sync runs
with `reset_unmatched_scores`, which zeroes anything the config does not
own. Profiles you create yourself in the GUI are never touched.

## Score overrides that survive sync

Put them in `custom/trash-overrides.yml`, sectioned by service name, as
native recyclarr `custom_formats` lists (indented for instance level):

```yaml
sonarr:
    custom_formats:
      - trash_ids: [47435ece6b99a0b477caf360e79ba0bb]  # x265 (HD)
        assign_scores_to:
          - name: "[synced] WEB-1080p"
            score: -10000
```

The generator splices each section verbatim into that instance's block and
confirms with "(N overridden)". Recyclarr schema-validates the result, so a
malformed override fails the sync loudly rather than being skipped.

## Mechanics

`trash-sync` regenerates `${CONFIG_ROOT}/recyclarr/recyclarr.yml` from `.env` +
overrides on every run (generated file — never edit it), adds each arr's
managed-by notice (idempotent: a custom format named "[!] Synced by mediastack —
tune via custom/trash-overrides.yml" that never matches a release and sorts
first, a "don't touch here" sign for anyone opening the arr's custom formats),
then runs the one-shot recyclarr container
(`services/recyclarr/compose.yml`, profile-gated so `up` never starts it; it shares
gluetun's namespace, so instance URLs are localhost and guide fetches ride
the tunnel). Success stamps `local/trash-last-sync`; `doctor` warns when it
is missing, or when the last scheduled update ran (more than 6h ago) without
the sync stamping after it. The sync's age follows the update schedule — a
weekly schedule syncs weekly — so age alone is never the warning.

**The arrs' cache race.** Radarr and Sonarr can answer HTTP 500 ("The given
key '23' was not present in the dictionary") on a custom format they did
save: they read the new one back from a cache that does not have it yet
(seen once in 22 installs, Radarr v7.0.3, Dec 2026; Sonarr's anime instance,
28 Dec 2026). When that is the sync's only error,
trash-sync says so, restarts that instance — its cache still lacks the
format, and a second sync straight after would create it again and be refused
(HTTP 409 "constraint failed", seen once in 36 installs) — and syncs once
more: Recyclarr adopts the saved format by name (and says that it "already
existed … replaced", which trash-sync explains as expected). The race can meet another
format in that next sync (seen Dec 2026), so it restarts and syncs again,
up to three times, as long as each time is on formats not met before; every
run is in `local/trash-sync.log`, and the summary counts every run's changes. On the same format twice, or beside any
other error, the sync fails as it always does.

The pinned `recyclarr:8` image is refreshed (patch releases) at the start of every trash-sync; a major version bump is a schema migration and stays a deliberate manual tag change in `services/recyclarr/compose.yml`.

Preview without applying: `./mediastack.sh trash-sync --dry-run`. It regenerates the config to a scratch copy (`recyclarr.preview.yml`, removed afterwards), reports whether the live `recyclarr.yml` would change, previews the managed-by notices, and runs `recyclarr sync --preview` against the scratch copy — nothing is written to the arrs, `.env`, or the run records in `local/`. It needs a prior real run (recyclarr provisioned, profile choices answered) and a terminal, and refuses otherwise: recyclarr renders its preview only on a TTY (any redirected stdout, or `--debug`, switches it to log mode and the preview is discarded), so the preview container is run with a forced pseudo-TTY.

## Nightly pipeline

Once any TRaSH profile is chosen, every scheduled update run finishes with
a trash-sync step — same UPDATE_SCHEDULE the operator already picked, so
sync cadence inherits update cadence (daily here; weekly deployments sync
weekly). In timer context, instances without a stored choice are set to
`skip` with a warning rather than blocking the pipeline on a prompt; a
failed sync step fails the pipeline's exit status loudly but never rolls
back or masks the update result. Last-run summary: doctor's TRaSH line and
local/trash-sync.log. Never set up (no profile chosen yet, with arrs it
could manage): the update says it skipped the step, in its log and in ops'
"updated" message, every run until `./mediastack.sh trash-sync` is run once
at a terminal.

Sonarr 4.0.20 has a custom-format cache bug (Nov 2026, upstream): recyclarr's
create can fail with HTTP 500 (KeyNotFound), and the retry then with 409
(UNIQUE constraint) — the format was half-written. One restart of that Sonarr
instance clears it: `sudo docker restart mediastack-sonarr`, then `trash-sync`
again (mediastack has no restart command of its own).
