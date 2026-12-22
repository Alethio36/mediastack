# Design: the long validation run — configurations, time and disturbances

*Status: **agreed** (20 Dec 2026, the owner's) — outcomes first; to be
built. Builds on what exists: the install matrix (`scripts/matrix.sh`), the
soak (`scripts/soak.sh`) and the outage runs (`scripts/chaos-live.sh`),
docs/testing.md.*

**What it answers:** with the versions pinned, does every configuration a
household can choose install, keep working through nights of updates and
backups, and come back by itself from the things that go wrong in a house —
a dropped tunnel, a dead uplink, a NAS that goes away — without leaking,
opening a gated tool, or losing anything? Each disturbance's outcome is
written here before any test runs: a test without one only makes noise.

It runs on the test box alone; everything it breaks is the box's own (its
own firewall chain, its own NFS export, its own loop disk), undone on any
exit, and a scenario that does not recover stops the run and leaves the box
as it is to look at.

## 1. Configurations: the chosen passes, and every pair

The fourteen hand-picked passes stay. Beside them, **generated passes that
put every pair of choices together at least once** — where two parts of the
stack meet is where conflicts and dependencies show. The choices:

| Choice | Values |
|---|---|
| Sign-in | none · the portal (authentik) · Wizarr |
| Edge | none · Traefik · NPM · the Cloudflare tunnel · upstream (a stand-in VPS) |
| VPN | gluetun · none |
| Download client | qBittorrent · Deluge · Transmission · none |
| Media server | Jellyfin · none |
| Arrs | base · base and extras (4K, anime) · extras only · books and music · none |
| Live TV | none · Dispatcharr · ErsatzTV · both |
| Readers | on · off |
| DNS | Pi-hole · none |

The generator keeps the rules configure enforces (CrowdSec and upstream
only with Traefik, among them) — read from configure itself, not copied — so
it never writes a pass configure would refuse; it is deterministic (the same
pairs, the same passes, every run) and writes ordinary fixtures. About
fifteen to twenty passes.

*Built (21 Dec 2026): `scripts/gen-pairs.sh`.* Configure turned out to
refuse almost nothing: it resolves — the portal brings Traefik, NPM is left
out beside it, Wizarr brings Jellyfin. So a pair counts as allowed only when
configure keeps it **as asked** (what it enabled, read back from its `.env`);
`--discover` writes the others, with configure's own words, to
`scripts/fixtures/matrix/pairs-forbidden.tsv`, and CI holds every generated
pass to configure taking it as asked (`--configure`). The floor is not
fifteen: edge (5 values) times arrs (5) is 25 pairs no pass can share, so
the set is about thirty passes — with the fourteen, about two nights a round.

**The household's own pass:** the owner's answers file, kept outside the
repo, run as one more pass — the configuration that will be lived in.
*Built: `scripts/matrix.sh --household FILE`*, the test box's domain,
certificate, tunnel and VPN login in place of the file's own, so a test box
never claims production's names; a pass with the Cloudflare tunnel needs
`--tunnel FILE`, a tunnel of the test box's own.

## 2. Each pass: install, churn, two nights, disturbances, nuke

1. Install, judged (today's judges).
2. Churn (today's).
3. **Two simulated nights** — an update night and a backup night (the soak's
   machinery, its judges after each).
4. **The disturbances that apply** to what the pass enabled (§3), each
   judged by its own outcome, then the baseline again.
5. Nuke, judged (today's).

*Built (21 Dec 2026): `scripts/matrix.sh --long` runs 3 and 4 in every pass —
`scripts/soak.sh --days 2`, then `scripts/chaos-live.sh --unattended`, whose
scenarios skip what does not apply. Rows 6b and 6c are `nas-empty` and
`nas-reboot` (an empty folder bound over the data root stands in for the
share), 7 is `dns-down`, 9 `docker-restart`, 11 `drift`. Part 3 (21 Dec 2026): row 6 is
`nas-hang`, 8a `config-full`, 8b `share-full`, 10 `offline-update` (this
host's own way out cut, the LAN and your SSH kept). For 6 and 8, `--long`
makes its own disks before the first pass — a 4 GiB config disk and a 4 GiB
share exported over NFS to the box itself, mounted hard — installs every pass
onto them (the config root and restore points on the one, the data root on
the other), empties them between passes and removes them, the export and an
NFS server it installed however the run ends: never a disk or a NAS of yours.
Beside 8b, doctor's space check learned the media's own measure: where the
media live, a warning under room for three of the library's large files (the
tenth largest in the newest manifest), whatever the percentage.

*First live run of part 3 (21 Dec 2026):* 8a and 8b passed as written; row 6
found the hang it was built to find — doctor waited forever on the dead
share. Its space check now gives every filesystem 10 seconds to answer and
names one that does not as a FAIL ("does not answer"), the NFS squash probe's
write is time-limited too, and chaos-live records doctor's stuck processes
(what each waits on) should anything else still wait. Row 10's first cut
blocked only the host: recyclarr reaches GitHub through the tunnel, so
trash-sync stayed online — it now cuts the stack's way out too, and judges
the update by container and image, not by restarts (its restore point stops
and starts each, cold, by design). Building
them found doctor dying, not reporting, when the data root's marker is gone:
it now fails naming it and goes on.*

## 3. The disturbances and their outcomes

Each lasts `OUTAGE_MIN` (3 minutes) unless said, then the stack must be back
at its baseline — every container as it was, `leak-test --local` passing, no
doctor FAIL beyond the baseline — **on its own, no command, within
`RECOVER_MIN`** (12 minutes). While broken, always: **nothing a VPN'd
service sends gets out, and no gated tool opens to a signed-out visit.**

| # | Disturbance | Applies when | While broken | After |
|---|---|---|---|---|
| 1 | gluetun restarted *(exists)* | VPN | the VPN group's traffic stops, none leaks | the group re-pinned and back |
| 2 | the tunnel's traffic dropped *(exists)* | Cloudflare tunnel | doctor FAIL names the tunnel | back by itself |
| 3 | the internet cut from the stack's networks *(exists)* | always | doctor FAILs name it; no app marks anything failed for good | everything back; no indexer left disabled, no download stuck failed |
| 4 | the portal's database hung *(exists)* | portal | gated tools refuse, none opens | sign-in back |
| 5 | an app killed *(exists: Radarr; widened to each enabled app in turn)* | always | doctor names it | restarted, its settings as before |
| 6 | **the NAS gone** — the box's own NFS export stopped, the data root mounted from it (`add-mount`); during it, a library scan in Jellyfin and a refresh in each arr | Jellyfin or an arr | doctor FAIL names the share; **no title removed from any library, nothing unmonitored, no file deleted, no trickplay removed** | the counts — library items, arr titles, files, trickplay folders — equal the baseline's |
| 6b | **the NAS serving an empty folder** — the export moved to an empty directory (a NAS whose pool is not imported yet) | Jellyfin or an arr | within one 5-minute check: every service mounting the data root stopped, Jellyfin included, ops told naming them | the export back: they start **on their own**, ops told; the counts equal the baseline's |
| 6c | **a reboot with the export empty**, then the export back | Jellyfin or an arr | after the boot: Pi-hole, the portal and the services not mounting the data root up; **Docker refused every one mounting it** (their markers gone), the first 5-minute check names them | the export back: they start on their own, ops told; the counts equal the baseline's |
| 7 | DNS down — unbound and Pi-hole crashed (their processes killed: `docker kill` is a stop by hand, which Docker's policy honours) | either enabled | — (Docker restarts a crash in seconds, before any look could see it down) | each started again by itself; nothing left failed |
| 8a | the config disk nearly full — the config root and the restore points on a small loop disk, filled to 200 MiB free | always | doctor fails it; **a backup refuses whole rather than writes half a restore point**; the apps keep running | freed: the next backup whole |
| 8b | the share nearly full — the share's own small disk filled to 1 GiB free | always | doctor fails it, naming the share; **nothing on it touched** | freed: everything back |
| 9 | Docker restarted | always | — | every container back; the VPN group through the leak gate (nothing out before gluetun is up) |
| 10 | GitHub and the image registries unreachable, through an update night and a TRaSH sync | always | update and trash-sync fail loud, ops told once; **nothing changed, nothing deleted** (recyclarr keeps its guides) | the next night succeeds |
| 11 | drift by hand — a wired setting changed in an app's own API (a client disabled in Sonarr) | an arr | `wire --verify` names it | `wire` puts it back |

A reboot and a clock jump are not here: a reboot ends the pass with the box
(it stays the canary's), and the soak's nights already move the clock.

**Expected to find something:** row 6. A Jellyfin library scan with the
share gone sees every title missing; the spike (16 Dec 2026) showed a
removed item takes its trickplay beside the media with it. Built ahead of
the run (20 Dec 2026): every service mounting a folder held to a marker is
stopped while it is gone, readers too, and Docker itself refuses to start
one without the marker (docs/design-libraries.md, section 8); rows 6, 6b and
6c prove it — a hard mount that hangs (6) is only said, by design.

## 4. The run

After the pins (docs/roadmap.md, versions from the repo), on exactly the
pinned images:
- the matrix: the fourteen passes, the generated ones and the household's,
  each with its nights and disturbances — about **two to three nights**,
  `--until` stopping it cleanly each morning, resumable where it stopped;
- then the long soak on the household's configuration (14+ simulated days,
  the short-retention run, the 48-hour real-time drift run);
- then the manual checklist ([validation-checklist.md](validation-checklist.md)),
  by a person, on the household's configuration;
- a finding fixed means the affected passes again, not the whole run.

## 5. What it needs first

- **The test box's names under a subdomain of its own** (one domain is
  enough: the test box under `test.<domain>`, the canary and production each
  under theirs, never shared, so no pass can claim a production name); its
  wildcard certificate reused across passes, as today.
- **An NFS export on the test box itself**, for row 6 (`nfs-kernel-server`,
  a folder exported to the box): registered in the footprint, removed after.
- **A small loop disk** for row 8, made and removed by the run.
- The household's answers file in the owner's home, never the repo.

## 6. Tests

The generator (every pair present; the rules kept; deterministic), each new
scenario's rules and refusals, and the judges of rows 6, 8, 10 and 11 against
stubs, in CI — as `scripts/test-chaos-live.sh` does for the five that exist.
