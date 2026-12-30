# Mediastack — goals & roadmap

The project's north star, its standing rules, and its open work. The open work
is a **radar, not a mandate**: items marked *(explore)* are pursued only if the
appetite is real, and "lean scope" (below) is itself a goal — new work must
earn its place. Everything evaluated and *not* pursued (rejected tools, parked
features, deferred services) is in [watchlist.md](watchlist.md), each with the
condition that would reopen it.

## Project goals

- **FOSS-only, self-hosted, private.** Every component is open-source; nothing
  phones home; the stack runs entirely on operator-controlled hardware.
- **One script, one source of truth.** `mediastack.sh` is the only supported
  entry point — a finite set of validated, idempotent verbs. Operations go
  through it, never raw `docker compose` mid-session (that is the VPN safety
  boundary).
- **Modular by service.** One folder per service under `services/` (its fragment, `compose.yml`), explicitly
  included; user services live in `custom/services/<name>/` (a folder each) and
  changes to shipped ones in `custom/override.yml` — both survive upgrades.
- **Safe by construction.** VPN-gated, leak-tested torrent path; a front door
  that runs only allowlisted verbs; fail-loud over silent fallbacks; changes are
  health-gated and reversible (backup/restore, pinned images, rollback).
- **Lean scope.** Feature-complete for what it sets out to do; new services and
  features must earn their place against complexity and operational cost, not
  novelty.
- **Reproducible & recoverable.** Any box rebuilds from a restore point; every
  failure `doctor` reports states its own fix.

## Architecture rules

Standing decisions about how the stack is structured. Unlike the Direction
below, these are settled, not exploratory.

### Shards — the unit of isolation

The stack is organised into **shards**: one `services/<name>/` folder per shard (its fragment, `compose.yml`).

- **A single-container service is its own shard.**
- **A multi-container service is a single shard** when every extra container
  exists *exclusively* to serve it — its own database, cache, or worker. These
  **private dependencies live inside the service's shard**, never in a shard of
  their own. One fragment holds the whole stack (e.g. an `authentik.yml` holding
  server + worker + Postgres + its LDAP outpost).
- **Anything shared across services gets its own shard.** Cross-cutting
  infrastructure — the edge proxy (Traefik), the VPN gateway (gluetun), the web
  front door — is shared by design, so it is neither folded into a consumer's
  shard nor duplicated per consumer; it stands alone in its own fragment.
- **Members run as the primary's UID and keep their data inside the primary's
  folders** (`CONFIG_ROOT/<primary>/…`), so ownership, `fix-perms` and backups —
  all keyed to the primary's folders — cover them unchanged. A member carries
  `mediastack.shard: <primary>` and no `mediastack.managed`, shares the
  primary's profile, and the primary `depends_on` it; CI checks every rule
  (`shard_problems`). Verbs that act on containers take the whole shard:
  update, restore, logs, disable, status, doctor. *One exception (7 Dec
  2026):* a member that writes nothing of the shard's — every mount
  read-only, its label `mediastack.shard.readonly: "true"` — may run as its
  own user (Traefik's pages: nginx's unprivileged user, not Traefik's
  root); CI holds the read-only half.
- **The primary container owns the shard.** The `mediastack.managed` label, and
  the shard's identity in `status`, the dropdowns, and `enable`/`disable`, sit
  on the **primary** container. Private dependencies are members of the same
  shard with their health gated to the primary — the primary depends on them, so
  its health represents the whole shard; `status` reports the shard by its
  primary, not one row per container.

### No shared data tiers

A database — or cache, or similar stateful backend — is a **private dependency
by definition**, so each service or service-stack that needs one runs **its
own**, inside its own shard. Data tiers are **never shared** across services.
The marginal tidiness of a shared instance is not worth coupling independent
services' failure domains, upgrade cycles, and backup granularity — a shared
database's outage or bad migration would take down every service behind it. One
service, one shard, one database. And one network: a data store with one
consumer sits on an `internal` network with that consumer alone, so nothing
else in the stack can reach it or resolve its name, and it has no route out.

### Runtime & control plane — the deliberate choice

The stack is **Docker Compose driven by a single bash entry point**, and that is a
decision, not a default we haven't gotten around to revisiting. It is what makes
the project usable across its whole intended audience — from a newbie's first
self-host to a hardened veteran's box. The two invariants worth naming explicitly,
because they are what the old "one script" rule was really protecting:

- **One front door.** Operators drive the stack through `mediastack.sh` — a finite
  set of validated, idempotent, health-gated verbs. The *implementation* behind a
  verb is free to change; the guarded entry point is not. (This replaces the older,
  overloaded "one script" framing, which conflated the front door with an incidental
  "everything must be one bash file" preference. The front door is load-bearing; the
  single-file bit is not.)
- **One safety boundary.** The VPN leak boundary is inviolable: nothing may touch
  the container/network layer outside the guarded verbs, because raw
  `docker compose` mid-session is the one unguarded path that can drop the
  killswitch. `network_mode: "service:gluetun"` + a health-gated `depends_on` is the
  whole leak-proofing, and its legibility (one line a beginner can read) is a
  feature, not an accident.

**The rule for adopting any future tool or control surface:** it earns a place only
if it (a) reconciles its own domain natively — a real declarative diff of live
state, not a relocation of imperative logic — **and** (b) does not raise the floor
for the least-experienced user. A tool that fails either test is at most an opt-in
advanced path, never a dependency of the default install.

The tools assessed against this rule and rejected — Kubernetes, Ansible,
Terraform/OpenTofu, Podman as the default — are in
[watchlist.md](watchlist.md#runtime--tooling).

## Open work

Where the project goes next — decisions to make and work not yet built.

### Next: the pre-alpha rollout
The MVP queue is built (auditd, the arr recycle bin, structure, `.env`
validation, notifications, SSO). Before the first household moves onto it:
1. *Done:* `wire` finishes a fresh install in one run: `authentik` ahead of
   `jellyfin` in the role order (Jellyfin's portal sign-in needs the LDAP
   token), and `wire authentik` waits up to five minutes for the blueprint to
   be discovered after authentik's first start — a timeout is a wire failure,
   not a skip. *Proven live (Nov 2026)* on a clean install from stable: the
   blueprint was applied inside the wait; the one failure that run found (a
   slow save, past wire's 20s) is fixed.
2. *Done:* the account model stays the user's choice — none, Wizarr or
   authentik: `configure` asks it on its own, whatever the preset (before,
   "standard" chose none silently and "everything" hit a generic either/or
   prompt with no "neither"); leaving the portal warns first. Without a
   portal, every verb that needs one refuses with a way forward. *Proven live
   (Nov 2026) for none:* each arr's own login form and the dashboard's basic
   auth accept the stack's login and refuse a wrong one. Wizarr: not yet.
3. testhost rebuilt from zero: install, configure, snapshot, then a close look
   at installing and everyday use. Everyday use is simulated by the soak
   harness (`scripts/soak.sh`, [testing.md](testing.md)): stages 1 and 4
   (simulated nights, a verdict per day) built Oct 2026 — the first run found
   the VPN group recreated on every update, trash-sync failing on the
   restarted tunnel and Prowlarr's stale proxy health, all fixed. *Second run
   (Nov 2026):* clean — seven simulated days on a fresh install (standard,
   sign-in none, Traefik). Next: synthetic media through the arrs (stage 2), a
   daily mishap — gluetun killed, a full disk, drift, a reboot (stage 3) —
   and the presets live from a fresh install each (stage 5: standard,
   Deluge-only, Jellyfin-only, Wizarr, no Traefik). Watch there whether the household's files
   direct-play; frequent transcodes would pull the transcoding evaluation
   forward.
4. Front-loaded questions — **built and proven live (Nov 2026)**, as
   docs/design-install.md describes: configure asks everything first (quick
   or full) in its own process, each service's questions and logins are
   hooks in its folder, configure carries on into up, wire and trash-sync,
   and `up`, `wire`, `trash-sync` and `enable` ask nothing a terminal must
   answer (the Wizarr key aside). The certificate question gained "your
   own". The notes below were the plan:
   * `configure` asks everything; settings go to `.env` (most are already
     `.env` keys asked only when empty); the later steps stop prompting and
     a missing answer is one error shape: "X is not set — run configure";
   * notification URLs are one-shot: held in `local/state` (0600) and handed
     to Apprise by `wire apprise`, then deleted — a `.env` copy would drift
     from Apprise, which `notify set` edits;
   * library names are no longer asked (defaults; renamed in Jellyfin) —
     also fixes runs without a terminal skipping library creation; the
     first-wire restore point is always taken (it defaulted to Yes);
   * the Wizarr API key stays interactive (`wire wizarr`, upstream needs its
     UI) and becomes a to-do in the closing summary;
   * configure ends with a summary (secrets in outline) and "Start everything
     now?" -> up, panel install, wire, trash-sync unattended; stop at the
     first failed step; trash-sync only when wire had no failures; an ops
     notification when it finishes;
   * the Cloudflare token is verified at configure time, not after the pulls.

   The sudo refresher this needed shipped on its own (Oct 2026,
   `sudo_keepalive`): every run keeps the password it was given. The one
   operator login became the stack's own logins: one username, the
   passwords generated (default), unified or typed for each (`STACK_LOGINS`).
5. A restore drill — a disaster test: `backup`, `restore --service
   authentik`, `restore --all`, the portal's database, Kavita and
   Audiobookshelf included. *Done (Nov 2026) for standard with authentik,
   Traefik and the panel:* a host rebuilt from a restore point alone, by
   [disaster-recovery.md](disaster-recovery.md) (rewritten from the drill);
   the portal, its accounts and every app's settings came back, and the drill's
   13 findings are fixed. *Done (7 Dec 2026), the single-service drill:* the
   portal alone, then Kavita, Audiobookshelf, Navidrome and Seerr each put back
   to one point on the test box, and Kavita to before a `set-credentials`. Five
   findings, fixed: a portal at an older point no longer shuts out everyone it
   gained since (people-sync holds removals — `--release`); `restore` puts back
   the stack's own `.env` logins and secrets with the configs, then runs wire
   (a restored app held the old password, `.env` the new); Seerr's own
   sign-in off (a door around the portal, labelled with its name); a shard
   member's pin names `unpin <shard>`; an account Navidrome makes between two
   syncs, for someone gone from the portal before the next, is a known gap
   (services/navidrome/README.md).
6. *Done (30 Nov and 1 Dec 2026, MVP step 12):* the README as a
   chapter-style tutorial for every technical level, and a small built-in
   page with local how-tos and a household quick-start.
7. Then the first household moved (step 15): a clean build recommended;
   keeping an app is a copy of its folder, by the guide, with `migrate check`.

#### The MVP plan — decided Nov 9 2026
Done (Nov 2026): the unattended install from an answers file
([design-answers.md](design-answers.md)) — built, then proven on two clean
installs from `base-cert` (`install --answers` with no terminal; the second
also proved authentik's first-start fix). The rest, in this order — each
shipped and proven before the next; the large ones start with a design doc
agreed first:
0. *Done:* this plan, recorded.
1. *Done (Nov 2026, promoted at 5e146a8):* **Small-checks batch** — the first `wire` not stopping a first-start
   authentik; the schema's writer column (and a test holding it to the
   recommended column); the Wizarr-mode access review; Navidrome users
   disabled when their portal account goes (*done, Nov 2026*: a stack-owned
   Navidrome admin and a 15-minute sync, services/navidrome/people.sh); doctor seeing the apps' own sends to the hub; a
   `--dry-run` smoke test (live on the test box). Renovate's report-only
   trial moved to step 14 (Nov 2026, see there).
2. *Done (Nov 2026):* **Run records and the support bundle** — every run to
   `local/runs/`, rotated; the bundle redacted by allowlist and written as one
   file the owner proofreads before sending (no pager). Design:
   [design-runs.md](design-runs.md).
3. *Done (Nov 2026):* **`wire` reads a setting back** after a write that timed out —
   every API helper marks a call that got no answer; when the run ends, each role
   that had one is read back with its own `wire <role> --verify` (lib/wire.sh,
   scripts/test-wire-late.sh). A role that writes blind cannot be read back.
4. *Done (Nov 2026):* **`rotate-secrets`** — every machine secret rotated and
   proven in one run, proven live with the portal and with Wizarr; with it
   `set-credentials navidrome` and `reset-password` for Wizarr. Design:
   [design-rotate.md](design-rotate.md); see Credential coverage.
5. **Access per tool** — [design-access.md](design-access.md). Part 1 *done
   (16 Nov 2026)*, slices 1–3 proven live: the portal's website refuses app
   passwords, a switch `LDAP_APP_PASSWORDS` (off by default), `signout <user>`,
   the README's how-to. Then part 2: the `frontend`/`admin` rename,
   tiers, providers per app and grants — its decisions agreed 16 Nov 2026
   (the rename in place inside the blueprint; revoking ends portal sessions,
   proven needed live), built only after a keeper install from `stable`.
   Decision 9 (16 Nov 2026, proven live): the arrs' `/api` is behind the
   gate — phone apps send a device password as a header (nzb360). Slice 4,
   `access grant|revoke` for the apps behind the gate, proven live 16 Nov 2026.
   Part 3 (agreed 16 Nov 2026): every app under the same rule — slice A
   `people-sync` for every app (Navidrome's music apps first: they ignored
   `access`) *proven live 17 Nov 2026*; slice B, Jellyfin (its tier and
   grants, the LDAP rule, disabled and signed out on loss, Seerr's card
   following) *proven live 18 Nov 2026*; slice C, Kavita (its tier and
   grants, `Login` on loss, a deleted person's account renamed with an
   unusable email) *proven live 18 Nov 2026* — its open tab a kept gap
   (decision 15), its libraries read-only; slice D, Audiobookshelf (spiked:
   inactive cuts an open tab at once) *proven live 18 Nov 2026*. **Step 5
   done, 18 Nov 2026:** every app under one rule; Seerr's and Kavita's open
   sessions kept gaps (watchlist). A person
   deleted from the portal: their Jellyfin account renamed
   `removed-<name>-<date>`, as Navidrome's (decided 18 Nov 2026).
6. **One login for the remaining tools** — *done 19 Nov 2026*, tool by tool,
   behind step 5's gates: [design-logins.md](design-logins.md) (seven tools,
   LazyLibrarian already done; Deluge a documented gap). Proven live with the
   portal's removal and return, then every portal card walked as an admin in a
   fresh browser: no admin tool asks again (Cleanuparr: one click).
7. **Updating mediastack itself, notify** — `SCRIPT_UPDATES=notify`: a `git
   fetch` (never a pull), "N commits behind your branch — run upgrade" in
   doctor and in the update run's ops notification. *Built 19 Nov 2026*
   (lib/lifecycle.sh `script_behind`, doctor's "mediastack itself", the
   update run told once per new tip; `off` never asks; scripts/test-script-updates.sh).
   **Step 7 done, proven live 19 Nov 2026** (the test box): a checkout a commit
   behind seen by doctor, run as root too, git's files left the owner's; the
   update run's message reached ops; caught up, both say current. *Split 19 Nov 2026:* the
   `auto` half moved to step 14 — its nightly walk is the script's own
   auto-update, and pins, Renovate and auto-update ship together. Kept here,
   not later: the gap (images move nightly, the script only by hand) is open
   now on every box, and step 13's soak then tests it.
8. **VPN depth** — provider by provider, from gluetun's wiki. Designed in
   [design-vpn.md](design-vpn.md) (*agreed 19 Nov 2026*): one folder per
   provider, today's WireGuard fixes first, then OpenVPN, server choices and
   port forwarding. Landed first: `.env` carries any one-line value
   (`env_encode`), so no secret is refused for its characters. **Slice 1
   done, proven live 20 Nov 2026** (the test box, NordVPN): the provider layer,
   eight WireGuard providers and `custom` (endpoint names resolved and kept
   current), schema 51 — leak gate PASS, wire --verify no drift, an endpoint
   move and a provider switch both ways. Found live and fixed with it: a
   gluetun recreate now stops its VPN group first and re-joins it after the
   gate (up, update, the move); a switch drops the old provider's keys.
   **Slice 2 done, proven live 23 Nov 2026** (OpenVPN: every provider
   gluetun runs it for, `custom` OpenVPN by name, the leak gate's capture on
   the tunnel's protocol, schema 52). Found live and fixed with it: NordVPN on
   standard servers only (a Dedicated IP server refuses the login, over either
   tunnel), NordVPN's OpenVPN over UDP only (gluetun dials TCP on the wrong
   port — watchlist), configure's blank provider key, the 5-minute check
   holding the stack, and screen times, wait progress and a failed wait's log
   lines. **Slice 3 built 23 Nov 2026** (server choices: categories, regions,
   cities, ISPs and flags as each provider has them, every one checked against
   gluetun's own server list before gluetun starts; schema 53), **proven live
   the same day** (NordVPN's P2P servers in Zurich; an impossible city refused
   before anything restarted). **Slice 4 built 23 Nov 2026** (port
   forwarding: gluetun's own status file read into the download client by its
   own login, static ports for AirVPN and Windscribe, leak-test's way in,
   doctor, schema 54), **proven live the same day** as far as a NordVPN account
   allows (the sync into qBittorrent and Transmission, the way in with nothing
   forwarded, forwarding refused for a provider without it). **Step 8 done.**
9. **The household's look** — notifications, then branding. **Slice 1 built
   23 Nov 2026** (the notification layout): every message a card on Discord
   in its type's colour (Apprise's Discord templates, kept in
   `services/apprise/discord/`), Seerr's events with the title's poster (a
   per-message value of the hub's, a placeholder when there is none — both
   checked live on the test box first, with a poster address that 404s
   showing no picture), the webhook's own name and icon uploaded from the
   host (no public address), the hub's configuration made YAML with your own
   entries kept, titles that lead with what happened, a text too long for a
   card cut instead of refused. **Proven live 24 Nov 2026** on the test box:
   the stream tests, a card per type's colour, the webhook's name and icon,
   Seerr's real events (a request held for approval, blue; approved, green)
   and its own test. Two fixes from that run: Seerr's test (no event, nobody
   asking) showed stray markup — the event and who asked are now the hub's
   per-message values with defaults, so it reads *Seerr · test*; and the
   poster moved from Discord's ~80 px thumbnail to the card's large image
   (a dead poster address still shows no picture there). **Slice 2 built
   24 Nov 2026** (the kit, as messages show it): the name is `PORTAL_TITLE`
   (one name, the portal's and the sender's; Discord's refused names said
   before anything is sent), the icon `custom/branding/icon.png` (a square
   PNG, 128–1024 px, ≤ 1 MiB, checked by `brand` and doctor), a colour per
   message type (`BRAND_COLOUR_<TYPE>`: Apprise's own map at the hub's start
   for mediastack's cards, mediastack's entries for Seerr's); the `brand`
   verb shows the kit and changes a colour or the icon, applied at once. The
   name stays configure's question (it re-applies the portal and the apps
   that show it). **Proven live 24 Nov 2026** on the test box: the hub took
   the colour map at `up`; a new success and info colour reached
   mediastack's cards and Seerr's alike, each applied at once (the hub
   restarted, about 10 s); a non-square icon refused with its size; back to
   the defaults; doctor's brand section; `brand` shows each colour as itself
   on a terminal (24-bit); an icon of your own (a square PNG made on the
   host) became the webhook's avatar, and `brand icon default` put
   mediastack's back. Deferred: the background picture and
   accent colour (slice 3, the portal: nothing else shows them); a public
   icon address for platforms that cannot take an upload (Slack, ntfy) —
   when one is set up. **Slice 3 built 24 Nov 2026** (the portal): a spike
   on the test box first (authentik 2026.8 serves a file in its own media
   folder by name, and its brand's custom CSS reaches every component: the
   sign-in button took the accent, its hover darker); then the logo
   (`logo.png`), the tab icon (`icon.png`), the sign-in background
   (`background.png|.jpg`) and the accent (`BRAND_ACCENT`: buttons and
   links) on authentik's brand, the sign-in title *Welcome to* the name, each
   app card's icon (shipped per service from Dashboard Icons, Apache-2.0 —
   `services/NOTICE-icons.md`; yours in `custom/branding/icons/`), the
   emails' button in the accent. Set by `wire authentik` and `brand`, each
   value only while it is authentik's own or mediastack's last; files named
   by their content in authentik's media folder. No logo in the emails (an
   image needs a public address). **Proven live 24 Nov 2026** on the test
   box: an empty kit gave every card its app's icon and the title *Welcome
   to Mediastack*, nothing else; a logo, background, tab icon, an app icon of
   your own and an accent each reached the sign-in page and the dashboard
   (buttons and links alike); `default` on each put authentik's own back and
   kept the icons and the title. Found live: the portal setup's own "Start
   here" card was a bare letter — it takes the kit's icon now. **Slice 4
   built 24 Nov 2026** (app by app, surveyed in each app's source): a spike
   on the test box first (Jellyfin 12.4: its colour variables in its custom
   CSS recolour its buttons, a picture uploaded as its splashscreen shows
   behind its sign-in, its login disclaimer shows under the form); then
   Jellyfin takes the accent (its CSS, between marker lines, yours kept;
   what it draws in a fixed blue stays), the background and, with the
   portal, a sign-in line naming the household; Seerr and the web panel the
   name as their title. Not taken: Jellyfin's logo (only a picture inside
   its CSS could replace its banner); Kavita, Audiobookshelf, Navidrome
   (signed in through the portal; little of their own to brand). **Proven
   live 24 Nov 2026** on the test box: Jellyfin's sign-in with the accent
   (the button, the focused field and its label — its secondary colour,
   found in the spike) and the background behind it, the sign-in line;
   Seerr's tab "Sign In - Mediastack"; back to the defaults, the line kept.
   Found live: a change right after the accent reached authentik while it
   restarted for its email templates — `brand` now waits for it to be ready.
   **Step 9 done.** Everything else the kit could reach — Kavita's themes,
   Navidrome's sign-in, Jellyfin's logo and server name, error pages, a
   public icon address — is in the watchlist ("More of the household's look").
10. **Live TV (Dispatcharr)** — *done 25 Nov 2026* — evaluation, then the build. *Reframed 24 Nov
    2026:* also the first service added under the folder contract ("Organised
    by service" below), and its proof. A shipped service should slot in as
    `services/dispatcharr/` — its fragment, settings rows, questions, wire
    role, icon, kit hooks, README — plus only the changes the contract names
    as deliberate: its word in each explicit verb list (`WIRE_ROLES`,
    `DOCTOR_APPS`, …) and its lines in `.env.example`. Every other file it
    makes us touch — the installer, configure, the questionnaire, wire,
    doctor, backup, the edge — is recorded as it happens and is a finding:
    made generic in this step where cheap, else filed for step 11. It ends
    with the recipe written down for whoever adds the next one (a
    contributor's section beside `docs/adding-a-service.md`, which covers
    your own services in `custom/compose.d/`), held by `check-registries`
    where a rule can be checked.
    *Evaluated and spiked 24 Nov 2026* (the Dispatcharr entry under "Decisions
    pending" holds the results and the decisions): Jellyfin its only consumer,
    no route past the gate. Next: `services/dispatcharr/`, then Jellyfin's
    tuner and guide.
    *The service folder (24 Nov 2026)* — `services/dispatcharr/`: its
    fragment, settings rows, wire role, provision hook, login middleware,
    `set-credentials` rotation, icon, README; its own test
    (`scripts/test-dispatcharr.sh`). **Every file it touched outside its
    folder:**
    - *As the contract says* — `lib/wire.sh` (`WIRE_ROLES`, before
      `jellyfin`), `.env.example` (its UID, update flag and login) and so
      `ENV_SCHEMA` 55 with an empty migration (`lib/migrations.sh`,
      `SCRIPT_SCHEMA`) — no longer needed, below — `docker-compose.yml`
      (its `include:` line; `test-render` fails a fragment left out),
      `lib/access.sh`'s target list — gone, below.
    - *Made by the tools, not by hand* — `answers.example`
      (`gen-answers.sh`: configure's picker and its login came from its
      labels and `dispatcharr_logins` — no questionnaire code), the
      snapshot fixtures (`--bless`: its route on every fixture, its header
      removed while it is not enabled).
    - *Not touched at all* — the installer and configure (its UID from
      `_configure_selfheal`, its login from `logins_fill`), the
      questionnaire, doctor (its runtime and ownership audits pass), backup
      (restore points stop the stack: its database is copied cold), the
      edge (its route from its labels, its middleware found by name), the
      `disable authentik` path (`dispatcharr_gate_login`, found by name),
      migrations.
    - **Finding, made generic here:** no hook ran before a service's first
      start, so an image that makes files root's before switching user
      (its `uploads/` and token key) left doctor a mis-owned config —
      `provision` now runs `<name>_provision`, found by name
      (`mediastack.sh`, 3 lines; the contract in `docs/adding-a-service.md`).
    - **Finding, fixed in this step:** `lib/access.sh` named every login by
      hand — `credentials`' printout, `set-credentials`' usage text, its
      branch, and `all`'s call and both its texts: six edits for one login
      whose facts its `<stem>_logins` line and `sc_rotate_<stem>` already
      held. Both verbs are now made from the logins the services declare
      (`target=` and `ask_user` options; `sc_explain_<target>` and
      `<name>_credentials`, found by name, carry each service's words
      into its own folder), all twelve at once; `check-registries` holds
      every login to its rotation, `scripts/test-credentials.sh` the verbs
      to the old target list. What `credentials` prints changed shape: one
      block per login (its title, then user and password), only for
      services that are on. The companion apps' keys followed
      (`<name>_api_key`; an arr instance's by its type label), and the view
      now says what it leaves out — the secrets only the stack uses
      (`rotate-secrets`' list) and the user's own (VPN, Cloudflare, email);
      `set-credentials` asked bare lists the logins instead of failing with
      its usage. `lib/access.sh` names no app (its test fails if it does).
      Then (25 Nov 2026, agreed): one block per service under its name —
      its logins, then its own rows and notes, none floating loose — and
      `credentials <service>` / `--all`, showing everything a service
      holds, its settings' secrets too, each with its meaning and whose it
      is (the stack's own: `rotate-secrets`; yours: as you gave it), made
      from the schema: a service added later is covered with nothing to
      list. The owner of the box can read `.env` anyway; the plain view's
      leaving them out is for reading, not for hiding.
    - **Finding, fixed in this step:** a new service bumped the `.env`
      schema with a migration that did nothing — CI's schema-bump rule
      could not tell a new service's own lines from a layout change. It now
      passes lines added for a service added in the same range (its UID,
      update flag and `env.tsv` keys) and nothing else
      (`scripts/check-schema-bump.sh`, tested on a scratch repo).
    - **Finding, fixed in this step:** a service's own test needed its own
      line in `.github/workflows/lint.yml`. CI's last step now runs every
      `scripts/test-*.sh` / `check-*.sh` no step names
      (`scripts/ci-unlisted.sh`); Dispatcharr's line went, its test runs
      there.
    - **Found while fixing them:** `login_opt` (`lib/logins.sh`) returned 1
      for an option a login does not carry; its callers survived only
      because each ran inside `$( )`, where bash drops `set -e`. The new
      verbs read the logins through `<( )`, where it holds: `set-credentials
      all` would have stopped at the first login without `target=` —
      while its test, calling through `$( )` too, passed. Fixed in the
      helper; `test-credentials` now runs the verbs under `set -e`
      (`strict`), and fails without the fix. The same blind spot as step
      11's "configure tests run without the ERR trap", wider: any test that
      calls the code through `$( )`.
    - *Part 1 proven live (25 Nov 2026, the test box):* `enable dispatcharr`,
      wire, doctor and verify clean; in a browser, `iptv.` opened signed in
      as the stack's admin (Reverse Proxy Auth on, header
      `X-Mediastack-User`); signed out of the portal, it sent the browser to
      the portal's login.
    - *Part 2 — Jellyfin's tuner and guide (25 Nov 2026):* a role,
      `live-tv`, consumer Jellyfin: Dispatcharr ships
      `provides/live-tv.jellyfin.json` (an HDHomeRun tuner, an XMLTV guide,
      at `{self.addr}`) — and so does ErsatzTV, which makes it a role by the
      rule ("a role only where providers are interchangeable": two exist).
      Jellyfin's side is written once against the role
      (`services/jellyfin/livetv.sh`, one line in `wire_jellyfin`): its tuner
      found by the provider's DeviceID, its guide by port and path, added or
      re-pointed in place (the user's settings on them kept), read back;
      Jellyfin's other tuners and guides never touched
      (`scripts/test-livetv.sh`, each rule shown to fail when broken).
      **Outside the two folders:**
      - **Finding, made generic here:** `ROLE_CONSUMERS` was one list for
        every role (`arr prowlarr cleanuparr`), so a second role could not
        have other consumers; now per role, and a role's setting
        (`ROLE_SETTING`) optional — without one, the first in priority order
        (`lib/roles.sh`; `lib/questionnaire.sh`'s one caller;
        `test-roles` reads them per role and holds every consumer to a wire
        role).
      - **Finding, made generic here:** `WIRE_CALLERS` (`lib/addr.sh`) was
        written by hand, and `test-repoint`'s check that it is complete
        greps `svc_addr <name>` literals — which code written against a
        role never has: a new provider would have been missed by the check
        and not re-pointed after a VPN toggle. `wire_callers` now adds the
        consumers of every template the service ships; the table lost the
        download clients' lines (only LazyLibrarian's call to qBittorrent,
        outside the role, stays).
      - *Not touched:* the questionnaire's questions, configure, the
        installer, doctor, the edge, `WIRE_ROLES` (Jellyfin is already a
        role; it runs after Dispatcharr).
      - *Decided:* a tuner the user added for the same device by hand is
        taken over (found by DeviceID) rather than doubled — two tuners for
        one device double every channel. With both providers on, only
        Dispatcharr is wired: ErsatzTV becomes one of its sources (by hand,
        in Dispatcharr's UI — its README says how), one tuner and one guide
        in Jellyfin, as the entry under "Decisions pending" planned.
      *Proven live (25 Nov 2026, the test box):* `wire jellyfin` added the tuner
      and the guide (dry run first: exactly those two), a second run changed
      nothing; iptv-org's US and AU playlists in Dispatcharr, four channels,
      and they play in Jellyfin through `dispatcharr:9191` (H.264 passed
      through). Not ours, written into Dispatcharr's README: its add form
      starts on Xtream Codes (a plain playlist is Standard), and Jellyfin
      keeps the guide file up to an hour (saving the guide drops its copy).
      - **Found by the VPN toggle, fixed:** `up` re-pointed Jellyfin 17 s
        after Dispatcharr's container started, while its nginx answered 502
        for the app behind it — read as the tuner's answer, a FAIL. Running
        is not answering: the tuner's `discover.json` is now waited for
        (`http_ready`) and read with `curl -f`.
      - **Found by the same run, fixed:** a failed re-point returned 1 into
        `up`, unhandled — the ERR trap's "unhandled failure", and the rest of
        `up` skipped: Prowlarr's indexer re-test and the forwarded port's
        sync into the download client. Now said once, the rest runs, `up`
        exits 1 (`test-gate`, run as a plain command: written first inside
        `$( )`, it failed without the fix for the wrong reason — the stop it
        checks never happens there; step 11's blind spot again).
      *The VPN toggle, both ways (25 Nov 2026, the test box):* `vpn dispatcharr
      on`, `up` — once the retry ran (above), the tuner and the guide
      re-pointed in place to `gluetun:9191`; `off`, `up` — back to
      `dispatcharr:9191`, no FAIL, doctor clean for it. Across both: one
      tuner, one guide, the user's own "Allow hardware transcoding" off kept;
      a channel playing out of the VPN (in it, below). (Out of the VPN the leak gate gives Dispatcharr
      50 s to start: no wait; into it, below, the wait.)
      Again into the VPN with the fix (25 Nov 2026): `waiting for
      dispatcharr's API` for 30 s, then re-pointed in one run — the wait
      proven live. Channels would not play in it: measured, the same 10
      Bold stream opened in 16 s inside, 1 s outside; per request DNS
      0.17 s, connect 0.17 s, TLS 0.84 s against ~0.01 s/0.05 s outside —
      the exit's distance, not the tunnel (49 Mbit/s) nor gluetun's DNS.
      Past Dispatcharr's 8 s startup timeout; written into its README,
      and the reason its VPN stays off by default.
      **Part 2 done.**
      ErsatzTV's template is unproven live.
    - *Part 3 — the recipe (25 Nov 2026):* `docs/contributing-a-service.md`,
      the order a shipped service is added in — evaluate from source and a
      spike, the folder, its settings, logins, hooks, wiring, the portal,
      its README, its tests, the live proof, and the list of what it took
      outside the folder — each step pointing into `docs/adding-a-service.md`
      for the detail and naming what CI holds; Dispatcharr's folder is the
      worked example, and walked against it. Held by `check-registries` where
      checkable, three rules new (none broken in the tree when added): a
      `<service>_<hook>` outside its service's folder; a hook found by its
      service's name with no such service and no caller (a typo never runs);
      an app behind the portal without its icon, or an icon whose PNG text
      fields do not say its source, copyright, licence, change and trademark
      (what `services/NOTICE-icons.md` promises). Each shown failing in
      `scripts/test-registries.sh` (22 cases). Not checkable, so written
      down: a README in the folder (only Dispatcharr has one so far — the
      older services' are step 12's).
      **Step 10 done (25 Nov 2026).**
    - **Finding, filed for step 12:** the README's service table and
      `docs/edge.md`'s list of addresses are written by hand (both lines
      added); the README rewrite decides whether they are made from the
      labels or give way to the services' own READMEs.
11. **An audit of mediastack itself** (*agreed 14 Nov 2026*) — the whole
    repo read for inefficiencies, dead code, redundancies and needless
    complexity, each finding fixed or filed. Before the README, so it
    describes what is left. *Widened 24 Nov 2026:* a deep dive, not only the
    list below — every file read, looking for what fell through the cracks:
    - **dead code** — functions nothing calls, settings nothing reads, state
      keys written and never read, migrations past their window, tests of
      what is gone, comments describing what no longer happens;
    - **architecture** — the same pattern written more than once (the
      "set while it is the app's own or mediastack's last" rule lives in
      several places; how each app's API is reached and its answer judged),
      contracts that leak (a service reaching into another's internals,
      `lib/` knowing a service by name), state kept about another app where
      the app could be asked, order that only works by accident;
    - **drift** — docs and comments against the code, roadmap entries marked
      done against what is built, watchlist entries whose condition has
      fired, messages that say one thing and do another;
    - **the tests themselves** — what they cannot see (the ERR trap below; a
      stub that hides a real failure), the tools they run on (the
      shellcheck below), checks that cannot fail;
    - **security and safety** — every `sudo`, every secret's path, every
      place input reaches a shell, a file or an API.
    Every finding is written down (here or in its own file) with a verdict —
    fixed, filed, or kept with the reason — so nothing is dropped silently.
    Big by design: done in slices by area, each with its own fixes.
    *The noted items, by what causes them (25 Nov 2026)* — five themes:
    **A** the tests do not run the code as a run does (another shell mode:
    `$( )` and conditions drop `set -e`; no ERR trap; another shellcheck);
    **B** assuming instead of asking (state kept about another app, timings
    guessed, a container "running" taken for its app answering); **C** one
    costly action repeated per item (an apply, a restart, an `up`), and a
    step already done not passed as done; **D** what is printed is not what
    happened; **E** structure by name. A and B caused every bug step 10
    found (`login_opt`; the tuner's 502, the portal's expired token), so the
    audit starts there: A first, as what every later fix is proven by; then
    B as the deep dive's first sweep — every wait on a container rather than
    its app, every `sleep`, every value kept about another app. The noted
    items go in five patches: P1 housekeeping (D, E, the shellcheck),
    P2 the tests (A), P3 the portal, P4 one action once (C), P5 the arrs'
    health colour. Already noted for it (Nov 2026):
    - **One apply of the portal's setup takes about four minutes**, an
      unchanged one too (authentik's log, a fresh install) — every first
      wire and every rotation of its settings waits it out. Why, and whether
      the blueprint can be made cheaper. *Found (25 Nov 2026, the test box,
      profiled in the worker):* 93% of an apply is waiting on PostgreSQL,
      half of that on row locks; 330 of 432 s were the four
      `metaapplyblueprint` entries re-applying authentik's defaults (the
      default brand pulls in its four default flows) inside every apply of
      ours, holding their rows for the whole transaction. Sign-ins and API
      calls queued behind them: the 20 s `ak_api` timeouts. authentik
      itself queues two applies per file change (its file watcher and its
      discovery), and discovery queues another while the file's hash still
      differs; two at once took 7-10 minutes each, one past its 10-minute
      task limit and run again. An idle dry run: 140 s; with two applies
      beside it: 328-432 s. *Fixed (P3b):* no meta entries — the defaults
      are required references, so ours fails as a whole until they exist,
      which wire already waits out; the brand found by its pk (by domain it
      would have made a brand before authentik's, and authentik's would
      then fail on the domain); wire never adds an apply while one is
      queued or running (authentik's task list), and waits until none is
      left, so a failure is said when it ends, not after ten minutes
      (`test-authentik`). *Still authentik's:* the two applies it queues
      for one change, upstream. *Proved live (25 Nov 2026, the test box, the
      flood below stopped):* a dry run 24 s (9 of them `ak`'s start), from
      140 s idle and 328-432 s loaded; `wire authentik` found authentik's
      own apply in flight and added none; the next wire 4m08s, clean, and
      item 17's day-long token on all 13 gates. Most of the evening's
      slowness was the flood (item 17's entry), not the blueprint.
    - **State kept about another app, timings guessed** — where the bugs of
      Nov 2026 clustered (the blueprint's applied values, the apply's wait).
      Each such spot looked at for a simpler, app-native way.
      *The sweep (B, 26 Nov 2026), every spot read:* 29 of 31 fixed waits
      poll the app itself, bounded; 26 of 27 health checks are `up`'s wait,
      status and doctor, or authentik's own readiness; 42 "running" checks
      skip what is not running (a call after one waits or fails loud); 16 of
      17 kept values are by design (the kit's "last set by us" markers, the
      VPN endpoint pin, the port-forward notice, gluetun's provider list per
      image). Fixed: qBittorrent's fixed 2 s after setting its login, now
      tried until it signs in (three tries, under its ban of five:
      `qb_login_new`, `test-wire`); rotate-secrets proving the LDAP
      outpost's new token by its container's health, now by authentik
      hearing from it after the restart (`ak_outpost_seen`, compared before
      and after; an instance gone quiet stays listed with no last-seen, and
      is never counted — seen live, and caught by the live check: the first
      version would have counted it; `test-rotate`); and the digest of the worker's values at the last
      apply, gone — authentik answers it: its last successful apply after
      this worker was made (`authentik_applied_by_this_worker`, now
      three-way, unreadable never "current"; `test-authentik`). Its cost:
      one apply after a worker is recreated with the same values. *Proved
      live (26 Nov 2026, the test box):* current, no apply; the worker recreated,
      applied once ("applied before its worker was made"); current again.
    - **The sweep of C, one costly action per item (26 Nov 2026)** — every
      restart, recreate, `up` and wire-in-a-loop read. *Fixed:* a first
      `wire jellyfin` restarted Jellyfin up to three times — its proxies,
      the Webhook plugin, the LDAP plugin, each with a notice to the
      household; now each queues what it changed, the plugins install
      together, and one restart loads all, then each is read back
      (`jf_restart_pending`; `test-wire`, `test-jf-proxies`). *Decided,
      kept:* LazyLibrarian's two stop-writes (its API key, its login) meet
      only on a first wire without the portal; rotate-secrets' wire, then
      wire --verify (the second is the proof); the authentik templates'
      restart of server and worker (each reads them). *Next (C2):* `wire
      authentik` reads each gated app's provider, group and bindings one
      call at a time — ~3 calls an app, ~80 s of an idle run's 2 minutes on
      the test box (18 cards); one list read of each would do.
      *Done (C2, 26 Nov 2026):* `wire_authentik_cards` reads the groups, the
      gates, the applications and every binding once each, all pages
      (`ak_api_all`: authentik caps a page at its tenant's maximum, so the
      old `page_size=500` read could have missed applications past it);
      whatever the run writes is read from authentik again, so a card's
      rule is still read back before its gate reaches the outpost
      (`test-authentik`).
    - **The sweep of D, what is printed against what happened (26 Nov
      2026)** — every success message after a step whose failure was let
      through (`|| true`), and every promise ("by itself", "live", "takes
      effect"). *Fixed:* uninstall removed the service users by name — a
      host's own `jellyfin` from a native install too, since up makes a
      service's user only when none of that name exists — and said "users
      removed" whatever happened; now uninstall and nuke share one removal
      (users whose own group is mediacenter, each said, the group kept and
      said when one stays: `stack_users_remove`); a mount whose folder
      stayed was still called removed; the panel's refresh timer and the
      VPN boot guard were enabled with `|| true` and reported installed —
      now a failed enable stops the run, named (a boot guard that is not
      enabled starts the VPN'd services unproven at boot). `test-footprint`.
      Found and fixed before this sweep: the own certificate's "reloads it by
      itself" (P4), the LDAP outpost "healthy on its new token" (B).
    - **The sweep of E, structure by name (26 Nov 2026)** — every app named
      in `lib/` and `mediastack.sh` outside the migrations, sorted. *Fixed:*
      three verbs ran a service's hook from a list of one, by hand —
      `notify test` called Seerr's test from `lib/notify.sh`, `update`
      called JellySearch's probe by name, `brand` reached the portal and
      Jellyfin only (Seerr's title never followed a `brand` change, only its
      next wire). Each now runs every enabled service's `<svc>_notify_test`,
      `<svc>_update_probe`, `<svc>_brand_apply`, found by its name
      (`notify_test_apps`, `update_probes_failed`, `brand_apply_apps`); the
      portal's kit waits for it ready itself. Seerr's hub agent (its
      payloads, its events' bits) moved from `lib/notify.sh` to
      `services/seerr/hub.sh`. `check-registries` now fails a `<svc>_doctor`
      that `DOCTOR_APPS` leaves out and nothing calls (it never ran), and the
      three new hooks named for no service. `test-brand`, `test-notify`,
      `test-restore-point`, `test-registries`. *Kept, with why:* the ordered
      lists (`WIRE_ROLES`, `ROTATE_ORDER`, `DOCTOR_APPS`) — order is the
      reason they exist, and CI checks each; `WIRE_CALLERS` and
      `ROLE_CONSUMERS` — checked by `test-repoint`; `WIRE_BLIND` — three
      roles, a property only their wire knows; `signout` and the Wizarr
      reset — Jellyfin is the stack's media server, the verbs are about it;
      the update's user notice for Jellyfin (the one app with a live-session
      check); audiobookshelf's media-tree handover — one migration's, run
      once; the setup's closing hints and `support`'s reachability list —
      words about named things, nothing run by name.
    - **The whole-code audit (26 Nov 2026)** — every file read for bugs,
      dead code, hard-coded values and what could go wrong, before the
      promote. No dead code (every function is called or dispatched). Seven
      bugs and five risks, in patches F1–F6: F1 data safety, F2 secrets, F3
      the maintenance lock, F4 correctness, F5 modularity, F6 exposure.
      *F1, data safety (done):* a root moved across disks was deleted after
      a "verification" whose rsync had failed — the empty answer counted as
      nothing left (reproduced); `root_copy_verified` judges rsync's own rc
      first. `BACKUP_KEEP_PREUPDATE=0` pruned the point a targeted update had
      just made, so its rollback took an older nightly (reproduced); the
      newest always stays. nuke and uninstall deleted CONFIG/CACHE/TRANSCODE
      whole with no check of what they were: configure now refuses a system
      or shared folder, the home folder or one holding the repo
      (`root_unsafe`); nuke lists the folders it deletes; both keep a root
      that holds DATA_ROOT or BACKUP_ROOT and say so. `test-roots`.
      *F2a, secrets (done):* three keys went through sudo's command line,
      which sudo logs (proven on the test box: `COMMAND=` carries the arguments) —
      Meilisearch's and gluetun's control key on rotation, LazyLibrarian's
      when written. Each now goes in on stdin: Meilisearch's curl and
      JellySearch's probe read the header with `-H @-`, LazyLibrarian's key
      is in sed's script (`sed -f -`); gluetun's busybox wget still takes it
      as an argument inside its own namespace (out of sudo's log, not out of
      `ps` — F2b). `env_set` rewrites a value the same way, off sed's
      command line. `.env` is made 600 from its first byte (configure and
      `env_set`), configure's `chmod` fails loud, and doctor fails a `.env`
      others can read. `test-secrets`. *F2b, secrets (done):* every API
      helper put its key, login and body on curl's command line, where `ps`
      shows any user them — some keys in the URL itself (LazyLibrarian's
      `?apikey=`, a Discord webhook's token). `scurl` (lib/common.sh) takes
      curl's options and sends those through a config read from a pipe (`-K
      /dev/fd/N`), keeping only the timing and output options; an option it
      does not know is refused. Proven byte-identical to curl against a local
      server (headers, Basic, form, binary and JSON bodies, cookies,
      `-D -`). Every host call converted (65), NordVPN's and Cloudflare's
      included (NordVPN's gains the timeout F4 listed); gluetun's key check
      writes its own request into busybox `nc`, off every command line. The
      tests' 17 `curl` stubs became `scurl` stubs. `test-secrets` fails a
      bare host `curl` (a call inside a container says why: `# curl-ok:`).
      *15 Dec 2026:* jq's command line carried them still — about 100
      `--arg`/`--argjson` values were logins, keys, client secrets and
      entries holding them (found adding qBittorrent's API key). The
      stack's `jq` became a function (lib/common.sh) that binds every such
      value from one pipe ahead of the filter, so every call — and every one
      written later — is covered without a rule; `test-secrets` proves no
      value reaches jq's command line and every answer matches jq's own. *F3, the lock (done):* verbs that
      change the stack (`down`, `enable`/`disable`, `set-credentials`,
      `configure`, nuke/uninstall, `brand`, `trash-sync`, `notify`, `vpn` …)
      ran without the maintenance lock, so a nightly backup could start what
      `down` had stopped, or copy a `.env` half rewritten. `VERBS` has a lock
      column: `lock` (main() takes it before the verb), `own` (the verb takes
      it itself: update, backup, vpn-guard, vpn-watch, people-sync — their
      timers' waits) or `read`; a line without one is refused. The hold is
      exported with the lock's descriptor, so the children a holder starts
      (configure's up and wire) run inside it; the menu runs each verb
      through the dispatcher. `test-lock`. *F4, correctness (done):*
      qBittorrent's rotation PUT the stack's login into the first QBittorrent
      entry of each arr — a second one of yours took it — and hand-rolled
      Cleanuparr's; every download client's `set-credentials` now goes
      through `dl_login_follow` (the arrs' entries by mediastack's own name,
      then each service's `<svc>_dl_login_resync`, found by name —
      LazyLibrarian's moved to its folder). Found on the way: `ll_api` sent
      values unencoded, so a password with `&`, `#`, `+` or a space reached
      LazyLibrarian cut or changed; each value is URL-encoded now. The
      kill-switch proof first checks egress through the tunnel (none: it is
      unproven, nothing dropped) and reads a drop that failed as unproven,
      not "NOT working" (`killswitch_tunnel_drop`). `authentik_url` fails
      with no host port instead of building `http://127.0.0.1:/`. The
      timeouts were already in: NordVPN's (F2b), JellySearch's (F2a).
      `test-dl-login`, `test-leak`, `test-authentik`. *F5 (before step 12):*
      `_doctor_accounts` split to its owners; authentik's calls into Kavita,
      Jellyfin and Audiobookshelf and `sc_rotate_arr`'s follow-ups as hooks
      found by name; one `svc_local_url`; the longest functions split. *F6:*
      NPM's admin port open to the LAN before its first sign-in; the leak
      test's unpinned `curlimages/curl`; Traefik's DNS-check resolvers fixed
      at 1.1.1.1/8.8.8.8.
      *F5a, hooks by name (done):* `link-account` named Jellyfin, Kavita and
      Audiobookshelf and called each one's parts by hand: it now takes any
      app with `<svc>_link_users/_candidates/_conflict/_plan/_do` (Kavita's
      email checks moved into its own conflict hook), and after a link runs
      each app's `<svc>_people_follow` — admin rights and access in step, as
      people-sync would 15 minutes later. `set-email` called Kavita by name:
      `<svc>_email_follow`. `set-credentials arr` hand-coded LazyLibrarian,
      Bazarr and Cleanuparr: `<svc>_arr_login_follow`, for each running one.
      doctor's accounts section lived in authentik's file: the conflicts stay
      in `lib/doctor.sh`, the network check moved to the environment
      section, the portal's checks are `authentik_doctor_accounts` and
      Wizarr's line `wizarr_doctor_accounts`. One `svc_local_url` replaces
      the 15 copies of the same line in each `<svc>_url`. Watch items 10
      and 18 moved to the watchlist. `test-authentik`, `check-registries`.
      *F5b, the longest functions split (done):* `cmd_update` (197 lines)
      into `update_args`, `_targets`, `_dry_report`, `_household_start`,
      `_pull_apply`, `_health`, `_failed`, the ordering it is tested on kept
      in `cmd_update`; `cmd_frontdoor_install` (193) into its numbered steps
      (`fd_user_ensure` … `fd_verify`); `wire_seerr` (174) into the sign-in,
      the libraries, the arrs and the hub agent; `wire_cleanuparr` (167)
      into the account, the key, the download client, the arrs, the queue
      cleaner and the hub. No behaviour changed, shown by running old and
      new side by side with the same stubs: `update` (a new
      `scripts/test-update.sh`, the same results on both), frontdoor-install
      (116 calls, identical), wire seerr and wire cleanuparr (four cases
      each, identical traces).
      *F6, exposure (done):* NPM's admin UI listened on every address, and
      whoever opens it first sets its login: it listens on this host only
      now (`NPM_ADMIN_ADDRESS`, default 127.0.0.1 — `ssh -L`, or 0.0.0.0
      once the login is yours). The leak test pulled `curlimages/curl:latest`
      — unpinned, outside update and its pins — to probe from gluetun's
      namespace and the stack network: gluetun's own `wget` does it now,
      inside its namespace (`docker exec`) and from the stack network
      (gluetun's own image, the running one by ID: nothing pulled);
      busybox wget's words replace curl's exit codes. Traefik's DNS-check
      servers were fixed at 1.1.1.1 and 8.8.8.8: `ACME_DNS_RESOLVERS`, the
      same two by default (its traefik.yml unchanged), a bad entry refused
      before a traefik.yml is written. `test-leak`, `test-certs`, the npm
      snapshot (port 81's `host_ip`).
    - **The second-pass audit (28 Nov 2026)** — injection, temp files,
      file modes, secrets in run records, timeouts, masked failures and the
      compose files. Clean: no verb takes a secret as an argument (they
      prompt), no `local x=$(…)` hides a failure, every generated secret is
      600/700 from its first byte, the host reads app configs through sudo
      only, the docker socket is Traefik's alone and read-only. Six
      findings, G1–G6: G1 authentik's lists, G2 the people apps' ports, G3
      health without a check, G4 Pi-hole's LAN DNS, G5 CONFIG_ROOT's modes,
      G6 no-new-privileges.
      *G1, authentik's lists (done):* authentik caps a page at its tenant's
      maximum, 100, whatever `page_size` asks (proven on the test box: 100 of
      882), and 16 reads took one page as the whole list — the portal's
      people among them. Past 100, a person read as deleted from the portal
      (Jellyfin and Navidrome disable and rename theirs), and rotate-secrets
      ended the first 100 sessions and said every one. Every list read goes
      through `ak_api_all`; `test-authentik` fails an `ak_api GET` that asks
      a `page_size`. `test-authentik`, `test-rotate`.
      *G4, Pi-hole's LAN DNS (done):* on Docker's bridge its default
      listening mode (LOCAL) ignored every LAN client — proven on the test box:
      the workstation's query timed out, its log "ignoring query from non-local
      network", while its healthcheck (asked on 127.0.0.1) said healthy. It
      answers every origin now (`FTLCONF_dns_listeningMode=ALL`); doctor
      asks it from this host's LAN address with its own image's dig (the
      running one by ID); the README says to firewall port 53 on a public
      host. `test-pihole`.
      *G2, the people apps' ports (done):* Seerr and Wizarr published plain
      HTTP on every address — Docker's ports skip ufw, so a public host
      served their logins to the internet — while Kavita and Navidrome
      already listened on 127.0.0.1 ("people use the domain"). With a domain
      they listen on 127.0.0.1 now; without one, on the LAN: their LAN
      address is people's only way in (Wizarr's links say it).
      `domain_bind_sync` keeps `MEDIASTACK_DOMAIN_BIND` in step with
      `STACK_DOMAIN` at every provision. Jellyfin's LAN port stayed (TV apps
      were set up with `http://<host>:8096`) — *closed with a domain too (1
      Dec 2026, the live audit):* with the portal its password is everyone's
      one password, and it crossed the LAN unencrypted; TVs use
      `https://jellyfin.<domain>`. Schema 58: `JELLYFIN_BIND` (`0.0.0.0:`
      reopens it for an old TV app, `127.0.0.1:` closes it always; a closed
      `JELLYFIN_ADDRESS` stays closed).
      `test-addr`, the snapshots (open-edge, portal, wizarr).
      *Completed 30 Nov 2026:* Kavita, Navidrome and Audiobookshelf were left
      on 127.0.0.1 for the domain case only — without one (the standard
      pick has no proxy) nobody could reach them. They follow the same
      rule now (Audiobookshelf through `mediastack.hostport: "people"`;
      Navidrome, behind the household gate, also 127.0.0.1 while the
      portal guards it). `test-render` renders both ways.
      *G3, health without a check (done):* update passes a container with
      no healthcheck as soon as it runs (`wait_verdict`). Cloudflared and
      ErsatzTV had none, and nothing after the update either: Cloudflared
      asks its own `/ready` (at least one connection to Cloudflare's edge,
      exec form — its image is distroless), ErsatzTV its page (its image
      has curl). OliveTin's and Pi-hole's images ship theirs (proven on
      the test box; OliveTin's comment said it had no shell — its image has
      since): `mediastack.health: "image"`, and doctor fails one whose
      image dropped it. `check-registries` fails a long-running service
      with neither a healthcheck, an after-update check nor that label.
      Found on the way (G2's and the portal's): `up` runs provision
      silenced, so a port the domain or the portal just closed was never
      said — both say it on stderr now. `test-registries`, `test-gate`,
      `test-addr`, `test-pihole`.
      *G5, CONFIG_ROOT's modes (done):* every app's keys sit in it (an
      arr's config.xml is 644), and it was 755 — on the test box only a 700 home
      folder above it kept another account out. Provision makes it the
      repo owner's, mode 700; doctor fails it open. *Then BACKUP_ROOT (1 Dec
      2026, the live audit):* root's 755 — every restore point's listing and
      the media manifest readable (its tarballs and .env are 600); closed the
      same way at provision, a refusal (a share) said, not failed; doctor
      warns. And `local/state` files are 600 (a pending notification URL is a
      secret). Not root's 700: about
      20 host-side checks read it as the operator without sudo (provision's
      `! -f config.xml`, backup's `-d` per app — closed to the operator,
      backup would have skipped every app and provision rewritten configs;
      the audit's first sweep missed them). The apps reach their folders
      through Docker's bind mounts, made as root. `test-ownership`.
      *G6, no-new-privileges (done):* 34 of 36 containers ran without it: a
      setuid binary inside a hijacked one could make its process root in
      the container. Every container has it, the new-service template too;
      `check-registries` fails one without. `test-registries`, the
      snapshots.
    - **A hijacked container (28 Nov 2026)** — if a CVE hands one container
      to an attacker, what else do they get? Holding up: `BACKUP_ROOT` is in
      no container, authentik's database on its own network, nothing
      privileged, admin ports on 127.0.0.1, G5 and G6. Proven on the test box from
      inside Jellyfin: Sonarr's page answers with no login and hands out its
      API key (H2); from inside Prowlarr, on gluetun's localhost, the same
      (H3); qBittorrent refuses (its bypass is Traefik's address); Pi-hole's
      API is not open. Findings: H1 Traefik held the Docker socket (root on
      the host, and the Cloudflare DNS token beside it); H2 behind the portal
      the tools trust the Docker network — any container walks in; H3
      everything in gluetun's namespace shares one localhost (FlareSolverr's
      browser, qBittorrent's peers, the arrs); H4 the arrs and download
      clients write the library, and media is in no backup (snapshots below
      DATA_ROOT are the defence); H5 root containers keep NET_RAW (Traefik's
      address can be faked on the bridge); H6 keys travel (Seerr holds the
      arrs' and Jellyfin's, Wizarr a Jellyfin admin key). Order: H1, H5, H2
      as a design (people apps on a network without the admin tools), H3's
      trade-off, H4 and H6 in step 12's docs (with an incident runbook).
      *H1, the Docker socket (done):* Traefik mounted it — `:ro` does not
      narrow the API, so a Traefik hijack was root on this host. It is gone
      from Traefik: `traefik-socket` (linuxserver's socket-proxy, a member
      of Traefik's shard) holds it and passes CONTAINERS, EVENTS, PING and
      VERSION reads only, no writes; read-only filesystem, no capabilities,
      on `mediastack-docker` with Traefik alone and no route out.
      `check-registries` fails any other container mounting the socket.
      With it: doctor names a container on the stack's networks the stack
      did not start (a test's Dispatcharr sat on it three days); the leak
      test's own probe is labelled one. `test-registries`, `test-gate`,
      `test-leak`, the snapshots. Found validating it: `up` restarted
      Traefik for its new static config, then recreated it for its new
      definition — two stops. A restart is skipped when compose recreates it
      anyway (its definition's hash is not the running one's), and said.
      `test-certs`.
      *H5, raw sockets (done):* every container ran with Docker's default
      NET_RAW, so a root process in one could fake Traefik's address on the
      bridge and walk past every rule trusting it (qBittorrent's bypass,
      Navidrome's, Dispatcharr's and WatchState's header trust). Every
      container drops it, the new-service template too; gluetun keeps it —
      its own health check pings (ICMP) — and says so. `check-registries`
      fails a container that keeps it unsaid. `test-registries`, the
      snapshots.
      *H2, the zones (done):* one network held every app with Traefik, so
      a hijacked app the household opens walked into every tool behind the
      portal (proven: Jellyfin got Sonarr's key). The networks are a
      registry now, `lib/networks.tsv` — zones (`edge`, the DMZ: Traefik,
      NPM, Cloudflared; `frontend`, what the household opens; `backend`, the
      tools, gluetun, the portal) and links (`livetv`, `search`,
      `authentik-db`, `docker`, `panel`) — named as zones are elsewhere:
      edge and frontend/backend; zone is placement, tier (`access tier`) is
      access. A service says where it sits by label (`mediastack.zone`,
      `.bridges` with why, `.links`) and `vpn_gen` writes every service's
      networks from them: moving a service is one label, a network one row.
      Traefik has a fixed address on the frontend and the backend (what
      Jellyfin's and Navidrome's, and qBittorrent's, Dispatcharr's and
      WatchState's trust name); Seerr and WatchState bridge, and say why;
      behind the VPN a provider is on the backend and its consumers join it
      (Jellyfin, for Dispatcharr). The one network `mediastack` becomes
      `mediastack-backend`: schema 57 renames its settings
      (`MEDIASTACK_BACKEND_SUBNET`, `..._IP_RANGE`, `TRAEFIK_BACKEND_ADDRESS`)
      and adds the frontend's; the first up removes the old network (every
      container restarts once); a file of yours naming it is refused with
      compose's words and the fix. Found validating it: the generated
      overlay from before named the old network, so every command between
      the pull and the next up failed to render (`status`, on the test box) —
      schema 57 removes it; up writes it again. And the LDAP route's
      allow-list still admitted the backend's range alone: Jellyfin, now on
      the frontend, had every portal sign-in refused at the edge as a wrong
      password, and Seerr's with it (they sign in through Jellyfin). It
      admits the frontend and the backend; `test-safety` derives the need
      from where Jellyfin sits, so a move cannot strand it again. `check-registries` holds the registry,
      `docker-compose.yml` and every fragment's labels together;
      `test-render` that every container sits where its labels say.
      `test-registries`, `test-render`, `test-authentik`, `test-jf-proxies`,
      `test-footprint`, the snapshots (vpn-moved: Dispatcharr behind the VPN).
      *H3, gluetun's shared localhost (accepted, 29 Nov 2026):* the plan was
      FlareSolverr off the namespace, on a network of its own, out through
      gluetun's HTTP proxy. Proven on the test box against a throwaway gluetun
      (same image, a dummy peer): the proxy forwards GET and CONNECT to
      127.0.0.1 for a client outside the namespace as for one inside
      (gluetun's `internal/httpproxy` dials any host it is asked for), so
      an isolated FlareSolverr would still reach every arr on gluetun's
      localhost. And the namespace is no wider than H2's backend: gluetun's
      firewall lets it reach the backend, where the arrs trust whoever
      reaches them (the portal is their login). Moving FlareSolverr would
      buy nothing; the only lever left, a login on each arr, undoes the
      portal. Accepted: the VPN group and the backend are one trust domain,
      with the internet-facing parsers inside it (torrent peers,
      FlareSolverr's browser, indexer responses) — step 12's docs say so,
      with the H4/H6 incident runbook. What only gluetun's localhost hears
      stays shut: its control server asks for a key (leak-test).
    - **Assumptions, tested (29 Nov 2026)** — the code's beliefs about the
      tools and hosts it runs on, each run against the real thing.
      *Compose's floor (fixed):* install accepted 2.24.0 and only warned
      below it; every release before 2.24.6 cannot render the stack (a
      service from an included file cannot be overridden: "conflicts with
      imported resource"), and 2.29.0 drops `${VAR:-default}`s (2.29.1
      fixed it). Found by running test-render on 2.24.0–2.29.7 and 5.8.1,
      the newest. `COMPOSE_MIN` (2.24.6) and the broken release are refused
      at install, and a failed render names the compose instead of
      pointing at .env; CI runs test-render on `COMPOSE_MIN` itself, so the
      floor cannot drift back into fiction. `test-render-cache`.
      *bash 5.2's `&` (fixed):* in `${var//pattern/replacement}` a bare `&`
      is the matched text under bash 5.2 (patsub_replacement, on by
      default: Debian 12 and 13, Ubuntu 24.04) and a literal under 5.1
      (Ubuntu 22.04). Jellyfin's sign-in line escaped `<` as `<lt;`,
      leaving the tag whole. Quoted; env_set's `\\&` was right on both by
      luck, quoted too. `lint.sh` fails a bare `&` in a replacement;
      `test-brand`.
      *The drill: every service the test box did not run, on (29 Nov 2026).*
      Lidarr, LazyLibrarian, Radarr-4K, Sonarr-Anime, FlareSolverr,
      ErsatzTV and Deluge enabled one by one, wired, verified; Deluge and
      Transmission made the download client and back. Found: (1) Seerr asked
      every arr for its first profile, "Any": it looked the TRaSH choice
      ("1080p") up as a profile name, and wire runs before trash-sync made
      the profile anyway — every request downloaded any quality, 4K ones
      included. One source for the names (`trash_profile_name`); an entry
      whose profile is not made yet waits and trash-sync adds it; entries an
      earlier mediastack left on the fallback move once (`seerr-profiles`
      in local state), then a profile chosen in Seerr stays. (2)
      LazyLibrarian never had a download client: wire's writeCFG used names
      it has not (HOST, USER, TOR_DOWNLOADER…), the refusals were thrown
      away and "OK" said — its 65 error lines a day; the book folders went
      to the per-book folder pattern; its download folder was never set.
      And writeCFG looks the value up as a setting name, logging it: a
      password would have reached its log. Its settings now go to
      config.ini while it is stopped, under its real names, and are read
      back through readCFG; all three clients, label `books` in
      /data/torrent/books (a qBittorrent category for it); `--verify`
      checks it (off WIRE_BLIND). (3) A new arr's key read straight after
      `up` started it, before it wrote it: a false "no API key readable" —
      now read once it answers /ping. `test-wire`, `test-restore-point`.
      Then live: a switch reads back '1' on and '' off (its
      ConfigBool.get_str) — the off one, refused, broke every change of
      client; and LazyLibrarian had turned telemetry ON upstream (a notice
      in its UI, first send a day after start, against the stack's "no
      telemetry" rule): off once, remembered, as Bazarr's and Kavita's;
      its daily GitLab update check too (`versioncheck_interval = 0`, its
      "disabled" in startup.py).
      *The reverse drill: the same seven, off again (30 Nov 2026).* `disable`
      removed the container only: what other apps held for it stayed,
      pointing at nothing — Seerr's 4K server (every 4K request failed),
      Prowlarr's FlareSolverr proxy (every indexer tagged for it failed),
      Prowlarr's apps, Cleanuparr's connections (ErsatzTV had none in
      Jellyfin: Dispatcharr is its live TV source). Now (`lib/unwire.sh`)
      each such entry — a live TV source's tuner and guide too — is saved
      whole (local/state/unwired/<svc>/, folders 700, files 600) and taken
      out, then the rest
      of the stack is wired without it; `enable` (its `wire`) puts each back
      as it was — a 4K flag, a profile, Jellyfin's channel mappings — with
      the address and key kept current as ever. One mechanism for every
      consumer, not a switch-off per app: Prowlarr's apps cannot be turned
      off, only deleted. The config folder stays and stays backed up, so a
      service's own settings were never at risk. `disable <svc> --purge`
      deletes instead, after the service's name is typed: those entries and
      their saves, its download-client entries, its portal group, its config
      folder and the copies restore set aside; media, its `.env` settings
      and its restore points are kept. `doctor` names an app still holding
      entries for a service that is off (one disabled before this, or by
      hand); `disable` on a service already off takes them out.
      `test-unwire`. Live on the test box: the nine leftovers named by doctor,
      taken out and saved, doctor clean; Radarr-4K and FlareSolverr enabled
      again and put back in Prowlarr, Cleanuparr and Seerr; Dispatcharr off
      and on: Jellyfin's tuner and guide taken out and put back, one of
      each, the guide still filled.
      *The Wizarr + NPM install (30 Nov 2026), from the base-cert snapshot,
      by an answers file.* Found: (1) with NPM as the edge Jellyfin trusted
      no proxy — every client looked like NPM, one address, everyone counted
      local. NPM now takes the edge's fixed frontend address (Traefik's;
      they never run together), which Jellyfin trusts; nothing else trusts
      it without authentik, which needs Traefik. (2) Wizarr's External URL
      was the host's name (dead on a LAN whose DNS does not know it), its
      own link the host's address: one helper, the address. (3) The closing
      summary showed a first install's missing indexers as three failures,
      above the to-do that says to add them. (4) NPM had no to-do line: its
      login is whoever opens it first. (5) "Start: yes" said twice.
      `test-jf-proxies`, `test-questions`, `test-answers`.
      *jq 1.6 (gated):* the whole CI run on jq 1.6, 1.7 and 1.8.1: 1.7 and
      1.8.1 pass, 1.6 fails two tests for one reason — its `-e` exits 0 on
      empty input (1.7: 4), so every `… | jq -e` check of an app that
      answered nothing passes (LazyLibrarian down read as its new key
      taken; an arr's empty answer as its login already set). Debian 12 and
      Ubuntu 22.04 ship 1.6: dropped (Debian 13+, Ubuntu 24.04+, both
      1.7.1). Every verb but help and install refuses an older jq; install
      checks the one apt gave it. `test-render-cache`, which also fails on a
      jq that passes an empty answer.
    - **A failure summary names its role twice** (`wizarr: wizarr: …`,
      `authentik: authentik: …`): the summary adds the role, and the
      messages already start with it. *Done (P1, 25 Nov 2026):* a message
      that starts with its step is not named again (`test-wire`). *P1
      broke the read-back, fixed (25 Nov 2026):* the trim was made in the
      failure list itself, which the read-back also reads for each
      failure's step — "authentik refused the sign-in title" came back as
      steps `refused`, `the`, `sign-in`, `title` (found live, P3's first
      run). The list keeps `step: message` always; only the summary trims
      (`test-wire-late`, failing on the P1 code). P1's test held the
      summary and not the other reader of the same list.
    - **A restore point's stop prints compose's progress scattered across
      the screen** (its terminal redraws, captured line by line). *Done
      (P1):* captured, not drawn — and a failed stop now says compose's
      reason (`test-down`).
    - **Each secret compose carries runs a full `up`** in `rotate-secrets`
      (the leak gate's minute each); grouping them per service, as the
      portal's settings are, could save minutes per run. *Decided (P4, 25
      Nov 2026): kept as it is.* Three secrets take an `up` on the test box
      (authentik's, grouped already; Meilisearch's; gluetun's), ~1.5 min
      each: grouping saves at most ~3 minutes of a rare, typed command that
      stops the stack for a restore point anyway, and would cost what each
      `up` buys — each secret proven, or put back on its old value, alone.
    - **`set-credentials all` restarts Traefik twice** (19 Nov 2026, live):
      once for Transmission's login it adds past the gate, once for the
      dashboard's. One regeneration at the end would do. *Done (P4, 25 Nov
      2026), at its cause:* `traefik_gen` restarted Traefik for any change to
      its generated files, the watched dynamic folder too (the August fix
      was for the static file). Proven live that the folder loads by itself
      (a route added, served, removed: no restart); now a restart is only for
      the static file or your own certificate — none for a login, a route or
      P3c's middleware. Found on the way: `own_cert_install` said "Traefik
      reloads it by itself", and Traefik watches no certificate file, nor
      were the files in the restart check — a renewed certificate of your
      own was installed but not served until something else restarted
      Traefik (the test box's runs out 12 Jan 2027). It now restarts it
      (`test-certs`, failing on the old code).
    - **Grep the code for checks that use `grep -q` in a pipe or a `$( )`
      that can die** — test-pipes and test-reasons caught three new ones in
      one day; their rules belong in the contributor notes. *Done (P2, 25
      Nov 2026):* the rules in `docs/testing.md` and the recipe; the sweep of
      `x=$(grep …)` found one latent bug, eight times over — the highest UID
      looked up through a pipe (configure's self-heal and seven migrations)
      ended a run on an `.env` with no UID yet, before its `UID_BASE`
      fallback. Now `uid_max`: no match is none, an unreadable `.env` still
      fails (`test-authentik`, failing with the old pipe).
    - **The verb registry's `down` line has lost its indentation**
      (`mediastack.sh`): harmless to the dispatcher, but a line-based reader
      of the registry misses it (the docs check of Nov 2026 did). *Done (P1).*
    - **The same answers file run again is refused** once a one-shot answer
      is done (`PANEL=yes` with the panel installed, `NOTIFY_*` once the hub
      holds them — seen live 15 Nov 2026): loud and nothing written, but an
      unattended install that dropped after its first step cannot simply be
      run again. An answer that matches what is already done should pass.
      *Done (P4, 25 Nov 2026):* `PANEL=yes` with the panel installed,
      `PANEL=no` with no Traefik, notification URLs the hub holds (read from
      the hub, not a copy: `notify set` and Apprise's UI change it), and a
      password every made login already has pass; a different one is still
      refused, with the command that changes it (`test-answers`: the same
      file run twice, then each difference; failing on the old code).
    - **`scripts/test-runs.sh` failed twice, never reproduced** — *moved
      to the watchlist (26 Nov 2026)*: nothing to do until it recurs.
    - **Tests that call the code through `$( )` cannot see a `set -e` stop**
      (24 Nov 2026, `login_opt`, above): read every test for calls whose
      failure only a real run would hit — `test-credentials`' `strict` is
      one way to run them as a run does. *Done for the entry points (P2, 25
      Nov 2026):* worse than noted — bash ignores `set -e` inside anything
      called in a condition, subshells included, even when it sets it again,
      so no runner called as `run … || fail_` could ever see a stop.
      `scripts/testlib.sh`'s `as_run` (set -eE, the ERR trap, `RC`, `OUT`),
      called plainly; every verb, wire role, rotation and hook a test ran in
      a condition or a `$( )` now runs through it or a runner of the same
      rules (test-gate, -authentik, -rotate, -wire, -wire-late,
      -restore-point, -upgrade, -audit, -notify, -shard, -email,
      -credentials, -livetv, -dispatcharr), and `check-test-runners` fails a
      runner in a condition. None exposed a bug the code had — the sweep
      below did. Left for the deep dive's slices: the helpers those tests
      call one by one with `set -e` off (test-wire's 126 checks among
      them), each area's tests read as its slice comes up.
    - **The configure tests run without the ERR trap** (`set +e +E; trap -
      ERR` in test-configure, test-questions and test-answers, so each check
      reads its own status): an unguarded failure inside configure's code,
      which a real run stops on and names (`on_err`), carries on there and
      can pass. Run the code under test with the entrypoint's own `set -eE`
      and trap, each check in its own subshell, so a test sees what a run
      would. *Done (P2):* their runners run the code under the run's rules
      and record `RC`; a stray failure in the questionnaire, the services
      step or the answers file now fails them (shown by putting one in),
      and the real code passes.
    - **The arrs' health failures arrive as blue info cards** (seen 24 Nov
      2026 on Discord): Radarr, Sonarr and Prowlarr send every message to
      the hub as one type, so "Health Check Failure" looks like news. Their
      health messages should take the warning (or failure) colour — through
      the hub entry's type, a per-title rule, or whatever their Apprise
      settings offer (check their source first).
      *Done (P5, 25 Nov 2026):* their source (Radarr's `Apprise.cs`, the
      same in each Servarr app) sends every event of an entry with that
      entry's one `NotificationType`. So three entries each: the news
      (info), a failing check (failure; warnings stay off, the app's
      default) and one restored (success); `wire apprise` makes the two new
      ones, takes the health events off the old one, and keeps the three's
      tag, type and events (`apprise_arr_hub`, Prowlarr through the same;
      `test-notify`).
      *Proved live (26 Nov 2026, the test box):* each app's two new entries'
      Test buttons — red for the failing check, green for the restored, in
      Radarr, Sonarr and Prowlarr (whose form has the type too). *Left,
      for the next patch:* an app whose Apprise form has no type field
      would be reported "current" — nothing to set, nothing to differ; say
      so as a failure instead. *Done (B, 26 Nov 2026):* `apprise_entry_typed`.
    - **`authentik_prepare` is called by name** from `up` and `enable`;
      with `<name>_provision` now found by name, see whether its part fits
      there (it needs the edge first). *Decided (P3, 25 Nov 2026): it stays
      named.* `provision` runs silenced at `up` and `enable`, and in
      `configure`; `authentik_prepare` speaks (the release step) and may
      refuse (no edge yet) — as a hook it would refuse where nobody reads
      why. A pre-start hook only when a second service needs one; the reason
      sits at the call.
    - **Contributors' shellcheck is not CI's** (found 24 Nov 2026): CI runs
      Ubuntu 24.04's (0.9); a newer one (0.11) passed a test file CI failed
      (SC2218), and unstable stayed red until the promote noticed. A lint
      entry point that runs CI's checks and names the version it needs.
      *Done (P1):* `scripts/lint.sh`, CI's shellcheck step — it says when a
      local shellcheck is another version, and in CI a changed version fails
      until it is updated on purpose.
    - **`wire --dry-run` always ends "items marked as pending on credentials
      resolve mid-run"** (25 Nov 2026, the test box, `wire jellyfin --dry-run`),
      with nothing marked pending: say it only when a step said so. *Done
      (P1):* `w_pends` says a preview pends, and only then the note follows
      (`test-wire-late`).
    - **A gated app's open tab fails with "NetworkError" when its portal
      token runs out** *(done, P3, 25 Nov 2026: read live, authentik's own
      hour on every gate — now a day, `AUTHENTIK_TOKEN_VALIDITY`, made so
      and set back by `wire`, the shared gate's in the blueprint; nothing
      waits on it to lock anyone out — signing out and losing an app end
      sessions there and then)* (25 Nov 2026, the test box, Dispatcharr; authentik's log):
      the outpost answers the app's background calls with a redirect to the
      portal's authorize page, which a background call cannot follow
      (another site, no portal cookie): every call fails until a reload,
      which re-authorizes silently from the portal session. Every gated
      single-page app shares it (the arrs, qBittorrent, …). The blueprint
      sets no token validity on the proxy providers, so authentik's default
      decides how often: read it, then set it to the portal session's length
      (signing out of the portal already ends the apps' sessions).
      **Worse than a failure: a flood** *(found 25 Nov 2026, the test box, 21:20,
      authentik's request log)*: one Firefox tab on Dispatcharr
      (`iptv.…`) whose token had run out retried at once on every failed
      call — 1,357 forward-auth checks and 1,356 authorize calls in 3
      minutes, ~7.5 a second, each authorize ~5 s. authentik's database
      at 154% CPU, its server at 117%, load 13-15 on the test box's 4 cores:
      every API call 2-10 s (wire's 20 s timeouts, "applications
      unreadable") and every blueprint apply slowed beneath it — the
      evening's timings were all taken under it. The tab closed: zero.
      The day-long token only makes it rarer. To find: whether authentik's
      outpost can answer a background call 401 instead of a redirect (its
      forward-auth code: the request's `Sec-Fetch-Mode` /
      `X-Requested-With`), so a stale tab costs a cheap refusal, not an
      authorize; and whether Traefik can rate-limit the authorize path.
      *Found (25 Nov 2026):* the outpost has no such case — its Traefik
      handler redirects every unauthenticated call (2026.8,
      `proxyv2/application/mode_forward.go`), after saving a login state.
      The calls' `state` names what they were for: 9,304 of 9,307 were
      Dispatcharr's own token refresh (`/api/accounts/token/refresh/`),
      retried with no delay once the gate's sign-in had run out; its
      WebSocket and notifications back off (reproduced: a 2-minute gate
      token, a restart — 1 authorize a minute). *Done (P3c):* the portal's
      authorize page rate-limited per address at Traefik (2 a second, a
      burst of 20: `mediastack-authorize-limit`, `test-safety`'s
      `authorize`); Dispatcharr's README and the watchlist say it;
      the upstream issue drafted. Its cause, read in Dispatcharr's source: `logout()` → an
      authenticated `API.logout()` → `getToken()` → refresh → `logout()`
      (the watchlist). Left: the forward-auth check itself (~0.1 s and a
      login state saved per call) still runs at the tab's rate.
    - **Dispatcharr's stream URLs need no login** (read 25 Nov 2026 against
      its docs and source, v0.34.1): `/proxy/ts/stream/<channel>` is open to
      any address its Network Access lets in, and for streams that default is
      everyone. With the portal on, nothing outside the stack reaches it
      (the gate on its one route); without the portal (Wizarr mode) its
      route stays open with its own login, and a channel's URL plays for
      anyone who has it. Its docs advise restricting by network. To decide:
      wire sets Network Access for streams and the XC API to private
      ranges (Jellyfin and the LAN keep working; playing in its own page
      from outside stops), perhaps only while the portal is off.
    - **The leak gate closed once on `up` right after gluetun was
      recreated** — *moved to the watchlist (26 Nov 2026)*: nothing to do
      until it recurs.
    - **The stack from outside (1 Dec 2026, `scripts/audit-live.sh`, the test box)**
      — what listens, every route without a sign-in and with made-up identity
      headers, a census of who the containers talk to, gitleaks over every
      branch, who may read the secrets. Held: only ssh and the edge answer
      the LAN (nmap from another machine; UDP: the host's DHCP client); every
      gated route shut, no route moved by a made-up identity; LDAP refused
      from the LAN. Fixed: Jellyfin's plain-HTTP port open with a domain
      (schema 58, `JELLYFIN_BIND`); authentik asking Gravatar for every
      person (avatars from initials, once); Cleanuparr's update check every
      ten minutes (off, once); BACKUP_ROOT 755 and state files 644 (above,
      G5). gitleaks: every hit a fixture or a docs example (placeholder keys,
      gluetun's example WireGuard key) — fingerprinted in `.gitleaksignore`.
      Left by hand: a day-long census (`--census 1440`); the torrent IP check.
      The census ran 22 of its 24 hours (1–2 Dec 2026, stopped by hand: an
      idle stack, no users, the weekly update outside its window anyway).
      Every flow explained from the apps' source; what had a switch is off
      (Seerr's version check and npm's, Navidrome's login pictures,
      Dispatcharr's plugin catalogue — docs/privacy.md), the rest is the
      apps' own work or listed there as kept. Its gitleaks hits, gluetun's
      example key again in a new test: allowed by value in `.gitleaks.toml`
      instead of one more fingerprint. **A second census once people use
      the stack** — step 15, after the move: it sees only what the apps do
      by themselves, never what watching, requesting or signing in sends.
      The torrent IP check passed (every exit the VPN's). From its DNS
      review (1 Dec 2026): IPv6 off in the tunnel's namespace, proven by
      `leak-test` every run (it was tested only on a host with IPv6); the
      resolvers a choice of gluetun's sixteen over TLS, refused at `up` when
      not one of them, Quad9 and CIRA (unfiltered) the default for new
      installs; gluetun's malware block list kept on, watched. Fake
      releases: Cleanuparr's malware blocker on, with mediastack's
      allow-lists (video and subtitles, audio) — the arrs' downloads only,
      never one added by hand. Unbound, opt-in, the tunnel's own resolver
      (services/unbound): recursive by default, or DNS over TLS to any
      server; a part of the tunnel (`mediastack.tunnel`), started before the
      leak gate whose checks prove it. The import gate, opt-in
      (services/clamav, 2 Dec 2026): Sonarr, Radarr, Lidarr and
      LazyLibrarian run it before each import — a video proven a real
      container by ffprobe, audio and books by their first bytes, the
      download scanned by ClamAV (alone on its own network, asked through a
      socket only the media group reaches), seeding untouched; LazyLibrarian
      connected to Cleanuparr, its downloads held to a books list. Lidarr
      reads an import script's exit code, not its output: the gate answers
      it 3, never 2 ("copied"). An encrypted forwarder for the apps
      outside the VPN: parked past the MVP (2 Dec 2026, docs/watchlist.md —
      the names it would hide still travel in each HTTPS connection's SNI).
12. **The README as a chapter-style tutorial** and the built-in how-to page.
    *Agreed 18 Nov 2026:* documentation split by audience — each
    `services/<name>/README.md` the reference for that service (what it is,
    how mediastack wires it, sign-in and access, known gaps linking the
    watchlist, what it stores where, credentials, troubleshooting), next to
    its code so code and notes change in one commit; the root README the
    journey (install, the everyday verbs, the portal, backups), linking out
    instead of carrying each service's detail; `docs/` the cross-cutting
    designs, watchlist and roadmap. `check-registries` fails on a service
    folder without a README, or one without a "Known gaps" heading — a new
    service's folder brings its page. Done with this step (with the docs
    audit), not before: the per-service detail is the root README's middle
    third, rewritten rather than copied, and doing it while slices still
    change those services would do it twice. ~33 pages from one template;
    first batch Navidrome, Jellyfin, Seerr, Kavita.
    *Added 19 Nov 2026:* the portal's "Getting started" card opens the
    dashboard it sits on (`mediastack-getting-started`, its launch URL the
    portal's own). It becomes the household's manual — the built-in how-to
    page: which app to install for what, the one username and password, the
    portal's own address for each — written with this step's rewrite.
    *Done 30 Nov 2026 — the pages:* every service folder has its page, in the
    template's order (docs/contributing-a-service.md, step 7), each from its
    code; the arrs share `services/_arr/README.md`, each instance a short
    page of its own. `check-registries` fails a folder without one, and
    `check-commands` any `./mediastack.sh <command>` they name that does not
    exist. Writing them found, each fixed (with a test where code changed):
    doctor naming a `restart` command that never existed; Navidrome, Kavita
    and Audiobookshelf unreachable without a domain; gluetun publishing
    disabled apps' ports; Cloudflared's guidance (a hostname straight at an
    app, unreachable from the edge zone; `http://traefik:80`, which only
    redirects); the README saying the standard pick has Traefik. *Done 30 Nov
    2026 — the README:* the journey — what you get, getting started,
    everyday use (with backups and restore points, a chapter it lacked), the
    household, how it is built, extending it — and a link to each service's
    page from its table row. Per-service detail moved to the pages, not
    rewritten: the notification hub's to Apprise's, the portal's in-depth
    sections to authentik's; each sentence that left was checked to be on a
    page. Its docs index lists every doc, the design records included. *Done 1 Dec
    2026 — the portal's Getting started page:* its card opens a one-page
    flow (a static prompt field renders HTML — authentik's source, 2026.8)
    listing the household's apps on the Media shelf: link, address, what it
    is for and how to sign in, from each app's own `mediastack.guide` labels
    (`check-registries` asks every user-facing app for them); `wire
    authentik` writes it, the blueprint leaving that text alone.
    *Open:* Cloudflared's routing (HTTPS to Traefik, the origin server name)
    is the design, not yet proven live: no matrix pass covers the tunnel —
    to cover in step 13.
12a. **Before validation: the post-MVP review** (*agreed 7 Dec 2026*) — eight
    items pulled forward from "after the MVP", because each touches every
    route, the update path or the media paths, and step 13 should validate
    them once rather than be redone. Each section below has its scope; in
    this order:
    1. **ops told of changes made in the apps** — informational, never
       undone: drift in what mediastack set in every app it wires (`wire
       --verify` already finds it), admin and permission changes in every app
       with accounts (people-sync's baseline), authentik's event rule for who
       did it where the app can say (Security & access). *Built 7 Dec 2026*
       (`lib/inapp.sh`, each app's `<svc>_rights`, the blueprint's
       `mediastack-inapp-change`): the settings nightly after the scheduled
       backup, the rights in every people-sync run and nightly; the spike
       showed the script's calls and a person's both recorded as an admin,
       told apart by the user agent — the script's now says `mediastack/`.
    2. **Traefik's routes from files** — no Docker API at all (Security &
       access, "Traefik without the Docker socket"). *Built 7 Dec 2026*
       (`edge_routes_json`/`_gen`/`_apply`, services/traefik/edge.sh): every
       route from the same labels, the socket proxy and its network gone.
       Found on the way: compose renders a literal `$` in a label as `$$`
       (Pi-hole's redirect would have broken); JellySearch's fallback to
       Jellyfin's own search when it is down (the Docker provider dropped its
       route) needs Traefik's failover — see the section. With it: a
       Jellyfin right given on some libraries only is reported (12a.1's gap).
    3. **Error pages** — on 2's routes (Maybe, "Static pages", superseded).
       *Built 7 Dec 2026* (services/traefik/pages.sh, `traefik-pages`): the
       down page says an update or a restore while one runs; the 404 for an
       unknown name. With it, three fixes from 12a.2's live run: upgrade
       rewrites the overlay before its first render; any render that finds a
       stale overlay rewrites it once instead of failing; the printed way back
       from an upgrade removes Traefik's generated files. Found by its test:
       bash 5.2 reads a bare `&` in a substitution's replacement as the match.
    4. **Interruptions wait for people**, stack-wide (its section). *Built 7
       Dec 2026* (`lib/interrupt.sh`, `mediastack.activity` on Navidrome,
       Audiobookshelf and Kavita, `scripts/test-interrupt.sh`): one gate
       before every restart, recreate and stop — `up` (what compose would
       recreate), update, backup, restore, upgrade, the networks' move, a
       root's move, Traefik's restart, `wire`'s restarts (Jellyfin, Kavita,
       the portal's templates, what it recreates); every other one says why
       not (`gate-ok:`: a repair, a leak, by request, nobody's use). `--now`
       on any verb.
    5. **Jellyfin plugins**: watch, guard, update (its section). *Built 8 Dec
       2026* (`services/jellyfin/plugins.sh`, the update's `<svc>_update_ready`
       and `<svc>_update_after` hooks): doctor names every plugin that does
       not run; a Jellyfin update to a new minor or major waits for LDAP's and
       Webhook's builds (held: its tag pointed back at what it runs); every
       plugin's newer build installed by the update run, one restart through
       the gate, mediastack's put back when it does not load; Jellyfin's own
       updater off (`JELLYFIN_PLUGIN_UPDATES`). With it, the skip cap
       (`UPDATE_DEFER_SKIP_MAX`): skip means "not tonight", never "not ever".
    6. **System updates, the user's choice** (its section). *Built 8 Dec 2026*
       (`lib/system.sh`, `system-updates`): the four levels in the update
       window after the restore point, before the pulls; reboots their own
       opt-in, the window's last step through the gate; every outcome to
       ops. Two choices of the owner's (8 Dec 2026): uninstall rolls nothing
       back — only the window's own apt file goes, unattended-upgrades and
       the OS's switch stay, so the host keeps its security updates; and
       never a dist-upgrade — `full` is `apt-get upgrade`, what is held back
       for one is told to ops.
    7. **CrowdSec, an optional service** (Security & access). *Built 8 Dec
       2026* (services/crowdsec, `crowdsec` verb): its terms before its y/n,
       sharing asked in every mode (`CROWDSEC_LOCAL_ONLY`); the plugin
       fetched once per version and checked against its pinned commit; its
       middleware on every route only once Traefik has loaded the plugin (a
       restart put off leaves it off, never a route down); a captcha for
       guessing with a key, a ban otherwise; each decision to ops. Decided
       from the spike (the test box, 8 Dec 2026): Traefik logs refusals only (4xx)
       — a request that worked can carry a token in its address (Navidrome's
       `t`/`s`, Jellyfin's `api_key`), and a week of every request would have
       been a store of them; Traefik lets everyone through while CrowdSec is
       away (the bans it knew stay); Jellyfin's own log not read (its failed
       sign-ins are 401s in Traefik's); authentik's sign-in left to its own
       lockout (no socket to read its output). The spike also found Docker
       gives a network's gateway the first address of its ip-range, so
       trusting the edge's pool trusted the host's proxy: the edge has a
       fixed range now, Cloudflared a fixed address outside the pool, and
       Traefik believes forwarded addresses from that one address alone
       (whether CrowdSec runs or not).
    8. **Several library folders per media type** — a design doc first
       (Storage layout). *Designed 8 Dec 2026*
       ([design-libraries.md](design-libraries.md)), then widened on the
       owner's questions to the layout around it: a contract for the data tree
       (container paths fixed, host paths free; one mount for whatever
       hardlinks or moves; reserved names, `usenet/` and `.staging/` among
       them); the kinds of media as one table (`lib/kinds.tsv`); a marker on
       each data drive instead of its device name, with a layout version;
       doctor's live probe of hardlinks and atomic moves; pools checked;
       extra folders in `custom/libraries.ini`, a strict INI the backup
       destinations will share. The owner's calls — Jellyfin joins an extra
       folder to the kind's library, the stack makes and grants Navidrome's,
       the arrs keep one recycle bin, `add-pool` after. *Built 9 Dec 2026, in
       two batches; to prove on the test box (an extra folder on the main drive and
       one on an add-mount share).* *Proven on the test box and promoted 9 Dec 2026.*
    9. **Your own services: `new-service` refurbished** — the owner's (9 Dec
       2026): the Sept 2026 scaffold predates access per tool, the kinds and
       library folders, the shared questions and answers files. A folder of
       yours per service (`custom/services/<name>/`, no code), a compose
       example from the app's docs translated (`--from`), four sign-in
       levels, extra TCP/UDP ports, one folder vocabulary, settings from the
       example's variables, a label catalogue, kinds of your own, services
       shared as issues. *Agreed in discussion 9 Dec 2026*
       ([design-new-service.md](design-new-service.md)). *Built 9 Dec 2026 in
       two batches (the contract, then the verb, `--from`, doctor and the
       guide).* **Proven on the test box 10 Dec 2026:** header sign-in (Remote-User
       from the portal; LAN port closed; a forged header 302s), `--from` with a
       database member (one shared secret, the address rewritten), extra UDP
       ports off the VPN and a collision reverted, a taken UID skipped, a
       folder on a drive of its own marked, stopped when gone, back once.
       Found and fixed on the way: the port check read a stale render;
       Compose v5 keeps environment as a list; a helper with no address
       stopped vpn_gen; any failure before the start now reverts; marking
       covers any drive, not only shares. **The carried three, fixed 10 Dec
       2026:** `up`'s refusal names the drive's mount point; `disable
       --purge` forgets its `own-folders` rows; behind the VPN, gluetun's
       policy rule (`from` its own address, table 200 via eth0 — read on
       the test box) routes a TCP reply back to the LAN, while a wildcard UDP
       socket's reply goes into the tunnel — so extra TCP ports are
       published on gluetun and extra UDP ports are not (said). A live TCP
       check behind the VPN moves to step 13. **Promoted 10 Dec 2026**
       (86c0ee0), CI green on GitHub's runner after its newer Compose found
       three tests pinned to the older one's output.
    Weeks of work, not days: it moves step 13 out by a month or more.
12b. **Wire from each folder** (*agreed 11 Dec 2026, the owner's: before
    the MVP, so step 13 validates wiring once*). Each service folder says,
    in a `wire.tsv`, what it needs, wants and offers; `wire` connects the
    enabled ones; the core stops naming services. The design and its
    costs: "Wire from each folder" (after the services' design notes). In
    this order:
    0. **First, in batch 2 — done, proven 12 Dec 2026** (24 of 24 passes,
       two rounds, the portal included; promoted to stable): the matrix proven on batch 1 (11 Dec); the
       first night's fixes (Transmission's IPv4 bind, Radarr's cache race;
       Prowlarr's FlareSolverr proxy, refused on its put-back with the
       reason swallowed, then made new by the same wire: a failed put-back
       now carries the app's answer, and Prowlarr's lands on an entry of
       its name — the refusal's cause is for the next run to show); a pass with the portal and
       Traefik (`12-portal`, `--edge`) — no pass had either, and 12b
       rewires the portal's sign-in; `scripts/check-core-names.sh` in
       report mode (352 namings in code, 11 Dec); from now, new wiring
       between two services comes as connect, disconnect and check.
    1. **The design** — the declaration, the connect/disconnect/check contract,
       required and optional needs, the order from `tsort`, the hook
       names; a short doc, agreed before code: [design-wire.md](design-wire.md)
       (agreed 12 Dec 2026: the owner's five decisions).
    2. **The engine and the relations already data** — download clients
       and live TV onto it, order from the `wire.tsv` files beside
       `WIRE_ROLES`; proven on the passes that wire them. *Built 12 Dec
       2026, to prove:* `lib/relations.tsv` (the ten relations),
       `lib/wirefile.sh` (each folder's `wire.tsv`, a wrong line stopping
       wire by file and line — a household's own said and left out),
       `relation_connect` and `rel_order` (`tsort`) in `lib/roles.sh`; the
       role tables (`ROLES`, `ROLE_CONSUMERS`, `ROLE_SETTING`) gone; thirteen
       `wire.tsv` files (the three download clients and two live TV sources
       offering, the arrs — `family arr` — Prowlarr, Cleanuparr and Jellyfin
       wanting); each consumer's step now `<family>_<relation>_connect`,
       called where it was through `relation_connect`; CI checks the order
       the files give against `WIRE_ROLES` (`scripts/test-relations.sh`);
       the relations table in `docs/adding-a-service.md` generated. The loop
       drives from stage 4 (design-wire.md, section 6).
    3. **The rest of the relations**, in three batches, each its own night
       (13 Dec 2026: a night is now rounds until 17:00, so splitting costs
       no coverage): **3a** — the matrix's `--until`, `--first`, `--stop`
       and its tally across rounds; WireGuard's packet size pinned at 1400
       for pass 06's dead tunnel — a wrong diagnosis, taken back out the
       same day: failures went on with it, and 225 tries across 8 servers
       after gluetun starts never failed. The drops are the VPN server's
       path, minutes at a time; checks through the tunnel are now tried 3
       times (a later success a warning), and doctor's egress failure says
       which part failed (a lookup alone, a connection by address alone);
       `indexer` and `captcha-solver` (Prowlarr's apps and its FlareSolverr
       proxy); `relation_connect` wiring every provider of a relation that
       takes them all; the order by whose code runs; a stale call 12b stage
       2 left on an error path, and a check that every connect named
       exists. **3b** — `virus-scan` (ClamAV's gate in the arrs and
       LazyLibrarian), `notifications` (Apprise makes the arrs' and
       Prowlarr's entries; Bazarr, Cleanuparr, Seerr, Audiobookshelf and
       authentik point themselves), `media-manager` (the arrs and
       LazyLibrarian in Seerr, Bazarr and Cleanuparr), `media-server`
       (Jellyfin: Seerr's owner sign-in and libraries, Wizarr's entry
       checked); a want with nothing enabled undoes the pair where undo code
       exists (ClamAV off: the gate off; Apprise off: authentik's alerts
       off); Bazarr wires after Apprise. Found: LazyLibrarian's download
       client and hub entries ride in its one config.ini write (stopped,
       written, started), so neither is declared yet — stage 4 must let one
       write carry several relations. **3c, the hard one** — `sign-in`
       (authentik's per-app clients into the apps' folders:
       `wire/sign-in.authentik.yaml`, gathered into the portal's blueprint,
       values filled when gathered — authentik's compose names no app),
       `user-directory` (Jellyfin's LDAP); every put-back onto an entry of
       the same name (Seerr's, Cleanuparr's and Jellyfin's now, as
       Prowlarr's since 11 Dec). *Built 13 Dec 2026.* qBittorrent's API keys
       for Sonarr, Radarr, Prowlarr and Cleanuparr (Lidarr's master and
       LazyLibrarian have no field: their login stays) moved behind a live
       probe: qBittorrent 5.2 makes keys in its WebUI settings, but whether
       its API makes one, and the field each arr takes it in, is unseen here.
       *Probed and built 15 Dec 2026* (design-wire.md, stage 3): the key made
       by `wire qbittorrent`, given to each app once, rotated by
       `rotate-secrets`.
    4. **`WIRE_ROLES` and the hand-kept lists gone**, check-core-names a
       ceiling that only falls; the full matrix, two rounds. *Split 14 Dec
       2026 (design-wire.md, stage 4):* **4a, built** — `DOCTOR_APPS` and
       `WIRE_BLIND` read from the folders, and a relation with an enabled
       provider but none picked a wire failure, never quiet. **4b, built
       14 Dec 2026** — the loop driving (`WIRE_ROLES` gone: a turn per
       family in the order the files make), each app's code signing in for
       itself (`<family>_session`), `WIRE_CALLERS` gone, not derived (a VPN
       toggle runs `wire <moved>`: every pair it is in, either side), and
       LazyLibrarian's one write carrying both its relations (its client
       from each client's template). **4c, built 14 Dec 2026** — a
       household's own services joining: its download-client templates from
       its folder, its sign-in a blueprint of its own, both checked before
       applied and said, never the run's failure; `new-service` writing a
       `wire.tsv`; docs/your-own-app.md's part on joining. And a check
       that a relation offered by an enabled service is connected:
       `wire --verify` and doctor fail on "offered, enabled, not
       connected". Found 13 Dec 2026: the pick of one provider read the
       download clients' templates only, so `media-server` and
       `captcha-solver` (no templates) never found theirs — Seerr's need
       failed loudly, but Prowlarr's FlareSolverr proxy, a want, was
       skipped without a word from 3a on, and no check noticed.
    About a week of nights: 5 batches, one overnight proof each (rounds
    until 17:00, the batch's passes first), plus what the matrix finds. A wire bug from here shows in step 13's runs
    like any other.
13. **Validation** — soak stages 2 (synthetic media) and 3 (mishaps); the
    dependency layers below; Wizarr sign-in live; the household's own preset
    from an answers file; and soak stage 5 (from step 3, added 24 Nov 2026):
    each preset live from a fresh install — standard, Deluge-only,
    Jellyfin-only, Wizarr, no Traefik.
    *The matrix drives it (agreed 30 Nov 2026):* the soak finds what time does
    to one configuration, the matrix what a configuration does on install —
    every finding of its first night was in a configuration the canary never
    ran. Built in this order, each worth having alone: (1) one judge library
    for both (doctor beyond the known, containers, drift, restore points,
    notification streams) so their checks cannot drift apart; (2) a short
    soak inside each pass (`# soak: 2` — an update night and a backup
    night), the long soak (14+ days) kept to one configuration; the pass's
    nuke and reset replace the soak's snapshot revert (to confirm: nothing
    future-dated left outside the repo); (3) stage 3's mishaps as per-pass
    lines like the churn — gluetun killed, drift by hand, a near-full disk;
    a reboot stays on the canary (a pass dies with the box; resuming needs
    a boot unit); (4) stage 2's synthetic media in the passes with arrs;
    (5) generated passes covering every pair of choices (sign-in, edge,
    client, arr set) once the hand-picked eleven run green. Stage 5 is the
    matrix: its presets are passes.
    *The night of 16 Dec 2026* (thirteen passes, five rounds): every pass
    reached a running stack; what failed was the ground under the next
    one, all fixed in one batch — nuke killed the hourly leak test waiting
    for its lock, so every later install inherited a failed unit (the
    timers now stop first, the failure hook goes before any run is
    stopped, failed records and timer stamps go too); the host's own
    unattended-upgrades held apt's lock as nuke ran, and nuke stopped half
    done (every apt run now waits for the lock, nuke goes on past a failed
    step and ends naming it; the matrix nukes once more, then stops, rather
    than install on a host left dirty); Radarr's cache race met a second
    custom format (a retry per new format, up to three); the first wire's
    restore point stopped authentik while it still applied its own
    defaults, two of them deadlocked and its brand never came back
    (the point waits for every apply, a web page is never its API's
    answer, a failed default is applied again, doctor names one); the
    report's times were hours off (jq ignores an offset it parses).
    *The night of 17 Dec 2026* (fourteen passes, the upgrade pass first):
    the upgrade from stable applied and healed stable's own first-start
    flaw; one real find — the manifest's timer ran the person's `manifest`,
    whose 2-minute wait turned a busy 03:30 (an install holding the stack)
    into a failed unit and an ops alarm. The timer now runs `manifest
    --scheduled`, which waits as the backup's does; and since a unit keeps
    the command of the version that wrote it, `upgrade` rewrites the timers
    this version writes differently, and doctor warns about one left behind.
    One round a night (~6 h with the soak);
    each night's `summary.txt` kept beside the last, so a pass that turns
    red is a regression with a date.
    *Brought up to date (10 Dec 2026)* — the matrix was built on 30 Nov,
    before about 150 commits. A baseline night first (11 passes x 2 rounds,
    unchanged, started 10 Dec): investigate before fixing. Then:
    - **The matrix itself:** it runs from its own copy and installs into a
      clone it manages (an upgrade pass checks out an old version — in its
      own folder that would replace `matrix.sh` mid-run); the reset between
      passes is proven, not listed: the folder must equal a clean clone
      (`git status --porcelain --ignored` empty), or the run stops —
      today's list misses `custom/`, so an own service or `libraries.ini`
      would leak into the next pass; the leftovers after nuke judged by the
      footprint registry (`footprint_leftovers`) plus Docker's objects and
      `/etc` before and after, not the hand-written subset.
    - **New passes:** Traefik and authentik (`TLS_SOURCE=own`: a
      throwaway CA and a certificate for a test domain resolved on the box
      — to confirm nothing needs the domain to resolve publicly), bringing
      CrowdSec, the sign-in levels, the edge's pages and file routes;
      Cloudflared stays out (it publishes to the internet). Own services
      from answers files — one per sign-in level, one behind the VPN with
      an extra TCP port (the live check from 12a.9), one `--from` with a
      member — churned, then purged (their `own-folders` rows gone). The
      data root and an extra library folder on a loop-mounted image, a
      share from an NFS export on the box itself through `add-mount
      --answers`; the matrix removes the mounts (nuke never does) and
      checks fstab is as before; the mishap: the drive unmounted — `up`
      refuses, the watch says so, back once mounted. Each default-off
      feature in some pass: ClamAV, Unbound, CrowdSec, `SYSTEM_UPDATES`,
      the VPN's DNS resolvers. Upgrade passes: an older `stable` installed
      and judged, `upgrade` to the tip, judged again. *The first built
      16 Dec 2026* (`14-upgrade`, `# from: origin/stable`): the portal
      installed at stable — judged only on finishing, it is the start, not
      the test (its FAIL lines a note in the summary: on its first night
      stable's own install failed a check the version under test fixes, and
      counting it held back the promote that ships the fix, 17 Dec 2026) — then `upgrade` pulled from the run's own branch (never the
      network: exactly the version under test), judged on applying, every
      migration run and the version recorded, then as an install is.
      Before each promote it proves the jump everyone on stable is about to
      make.
    - **add-mount, brought to the later verbs' rules:** `--answers` (the
      SMB password from the answers file, mode 600); the share test-mounted
      before fstab is written, every failure reverted; its packages
      recorded in `host-packages`. Then a design note: the share's role
      (data root, an extra library folder, a folder of an own service)
      asked at the end, its marker and entry written, so it is guarded
      from its first `up`.
    - **Host health, disks, and doctor's record** (*agreed 12 Dec 2026,
      after 12b — [design-host-health.md](design-host-health.md)*):
      ten read-only host checks (memory pressure and swap, OOM kills,
      inodes, a root gone read-only, the clock, failed units, a pending
      reboot, CPU steal, restarts rising, containers near their memory
      limit); temperature from the kernel's sensors, throttling included;
      SMART on the disks the household chooses (`SMART_DISKS`:
      `roots`, `all`, a list by stable ID, or `off` — `smartmontools`
      through the footprint registry), judged on every run, rising counts
      a failure; self-tests — short daily, the long one's full surface
      monthly, in nightly slices where the drive allows and whole where it
      does not, started only when nobody streams and no backup runs, never
      aborted, interruptions and coverage said; every doctor run's results
      also kept as JSON beside its run record (no subcommand; an
      `untrusted` field for text from outside), notifications as JSON
      lines; `support` gains a doctor history of the last 7 days. The
      matrix and the soak judge doctor from its JSON. Real disks first at
      step 15 (the test boxes are VMs: no SMART, no sensors).
      *Batch 1 built 15 Dec 2026:* the record (sections 6 and 7) — every
      line doctor prints also in `local/runs/<record>.json` and
      `local/doctor-latest.json`, metrics for the next run, notifications as
      JSON lines, `support`'s doctor history, the matrix and the soak judging
      doctor from the record (and checking it against the screen).
      *Batch 2, the same day:* the host checks and temperature
      (lib/hosthealth.sh) — what moves judged against the previous run,
      within one boot. *Batch 3, the same day:* SMART (lib/smart.sh) —
      `SMART_DISKS` asked at configure (roots recommended; an upgrade leaves
      it off), smartmontools through apply-timer and the footprint, doctor's
      reading, the nightly short test and the long one in slices (whole where
      the drive cannot), the checksums off a disk under test. Proven against
      recorded smartctl answers; real disks at step 15.
    - **The report** (*agreed 15 Dec 2026, reviewed by its first consumer the
      same day — [design-report.md](design-report.md)*): a machine-readable
      JSON status of one install, pushed to an address its owner chooses —
      heartbeats, reports and the ops stream's alerts as events — with the
      same numbers in Prometheus's text format beside it. Read-only, off by
      default. Its schema lands as `1-draft` and freezes at promote.
      *Built 15 Dec 2026 as `1-draft`* (lib/report.sh, the heartbeat its own
      script, scripts/test-report.sh); the probe through the edge and
      doctor's stable IDs to follow.
    - **Upstream mode** (*agreed 15 Dec 2026, before the MVP —
      [design-upstream.md](design-upstream.md)*): the stack reached through a
      proxy elsewhere (a VPS, a LAN proxy) over any private path — WireGuard,
      NetBird, Tailscale — for households behind CGNAT. The upstream's
      addresses trusted by Traefik, CrowdSec and Jellyfin (one way in at a
      time: never with the Cloudflare tunnel), kits for the remote side
      (Traefik, nginx, nginx with a media cache), doctor's checks of the
      path, two new matrix passes. The tunnel stays the user's.
      *Built 16 Dec 2026* (lib/upstream.sh; passes 12-portal through
      nginx-cache and 13-upstream through a Traefik passthrough, with a
      stand-in for the VPS on the test box); configure's question to follow.
    About 18 passes, one round a night (~7 h); the short soak inside each
    pass waits until a round has room.
    *Batch 1 built 10 Dec 2026:* the matrix runs from its own copy
    (`$OUT/tool`), starts only from a clean clone, proves each reset (one
    it cannot make stops the run), and judges nuke by its own footprint
    check and `/etc` before and after (`scripts/test-matrix-run.sh`);
    add-mount takes `--answers` (the answers helpers shared with
    new-service, one rule for both: the file yours alone), mounts the
    share on its own before fstab is written, undoes every step on a
    failure, and records its client for uninstall. With them, from a
    review of the verbs: `traefik-setup --hosts` offers each web name from
    its label (it searched the compose files for `${X_HOST:-y}`, missed
    every app routed from a file and offered the portal's mail server);
    `set-user-facing` became `notify route <svc> users|ops`, which is all
    it ever changed (schema 64 carries the setting over); `menu` is built
    from the command registry; promote waits 45 minutes for CI and retries
    30 seconds apart.
    *The gate before a household's migration (step 15):* that household's
    own answers file as a matrix pass, then on the test box: 14 simulated
    days (~4 h: two update nights, the daily restore points pruned for a
    week), the same with a short retention (every tier's pruning reached),
    and a 48-hour real-time drift run — the simulated clock moves only the
    night jobs, never the containers, so months are proven by the drift
    run's trend, not by simulating them. A long weekend of the test box.
    *Checksum manifests, before the rollout (agreed 6 Dec 2026, from a
    review):* the media manifest knows a file's size, time and inode, not
    its contents — a file that rots on the disk keeps all three, and its
    loss shows only when someone plays it. Built and proven here, before the
    first household moves (step 15); the design under "Media monitoring".
14. **Versions from the repo** — *trimmed and done first (agreed 20 Dec 2026):*
    every image pinned to a version and digest (`scripts/pins.sh`: collect on
    the test box, apply, `check` in CI), so the long validation run tests
    exactly what ships; until Renovate, the owner re-pins by hand (collect →
    the release notes of what moved → apply → the test box → promote). The
    first pins: 20 Dec 2026, every image as pulled that day but
    Audiobookshelf, kept at 2.39.0 (the tested one — 3.0.0, a rewrite of its
    client, came out that day). It stays there through the validation runs
    and the first household (agreed 21 Dec 2026): its move to 3.x is the
    upgrade path's first real test in production — collect, its release
    notes, apply, the test box, promote, then the household's own update. Renovate's trial, `SCRIPT_UPDATES=auto` and the
    rings below follow the first household. *As first planned:* the final step, locking in a working
    configuration, with Renovate's report-only trial; see its section. With
    it `SCRIPT_UPDATES=auto` (moved from step 7, 19 Nov 2026): the switch on
    the nightly walk, which already carries the restore point, the health
    gate and the hand-over to each release's script. *Rings, automated
    (agreed 10 Dec 2026):* the canary, then the owner's household,
    then every other — each ring's own judges move a release on or hold it,
    so no one has to read a message to stop a bad one. *Superseded by the
    design agreed 27 Dec 2026: "Releases and updates" below — `candidate`
    between them, the veto, signing, the fallback, and the order to build.*
15. **The first household moved** — by docs/migration-existing.md (a clean
    build recommended; an app kept is its folder copied, `migrate check` saying
    whether that is a plain copy — docs/design-migrate.md, agreed 17 Dec 2026).
    Then, with the household on it, a
    day-long census (`scripts/audit-live.sh --census 1440`, left running):
    the first one (1–2 Dec 2026) saw an idle stack only, never what
    watching, requesting or signing in sends — compared with it
    (docs/privacy.md), every new flow explained or switched off.
    *The first days, pushed on purpose (agreed 7 Dec 2026):* the account
    paths fire a few times a year in a household, so a live run alone
    would leave them untried — and they are where Dec 2026's live bugs
    were. With a test person or two, each read back in every app:
    `access admin <user> on` (admin at their first visit, before any sync);
    an invite, then every app opened from the portal (one account each,
    under their portal name); one app's access taken and given back (shut
    out at once, back with their history); a test person deleted in the
    portal (each app renames the account, ops gets one card per app); a
    fresh admin opening Seerr before Jellyfin (admin within 15 minutes, the
    known gap); a portal sign-out at a shared browser (Kavita's session
    ends, Audiobookshelf's does not — decision 19). Anything else is a bug.

Until step 14, updates stay "update, then fix": a broken install beats one
with a known hole. Hidden costs on record: step 5 changes every gated route
(proven on a keeper install's `upgrade`); steps 8 and 10 depend on upstream
(gluetun's providers, Dispatcharr's maturity); step 14 ships pins, Renovate
and script auto-update together or installs freeze.

**Finding hidden service dependencies** (decided Nov 8 2026; step 13) — a
hand-picked preset list only tests what was thought of, and the dependencies
live in the shell code, not in compose (`svc_deps` sees only `depends_on` and
`network_mode`). Three layers, cheapest first: (1) a static audit in CI —
every reference a service's code makes to another service (its keys,
`svc_url`, helpers, container names) must go through a declared path (a
compose dependency, a role, an `svc_enabled`/role guard); (2) rendering in CI
for every leave-one-out set and a pairwise covering set of the choices (sign-in,
download client, edge, certificate, services); (3) a live matrix on the
canary — the pairwise set as answers files, each installed unattended from a
snapshot and judged by the soak's judges (needs scripted snapshot reverts, a
pull-through image cache for Docker Hub's limits, an own certificate rather
than Let's Encrypt's, run records to triage). *Started (30 Nov 2026):*
`scripts/matrix.sh` installs each answers file in `scripts/fixtures/matrix/`
unattended on the test box, judges it (install, doctor, `wire --verify`,
leak-test, containers), nukes it and resets the folder for the next — nuke
in place of a snapshot revert (it keeps the pulled images, so Docker Hub's
limits are not met), unattended overnight (a sudoers drop-in for the run,
a time limit on every step); eleven hand-chosen passes cover what the
canary never ran (no sign-in, no edge, each download client chosen, Wizarr
without a domain, NPM, live TV, Pi-hole, the extra instances without their
base, no media server, readers only), each churning a service or two
(disabled and enabled again: what disable takes out comes back, no drift).
*Its first night (30 Nov 2026, 22 passes, every one red, all but one
reproduced in both rounds):* `enable` without a terminal stopped at its
questions even when there were none to ask (every churn; the panel's enable
too) — now only a question that needs an answer refuses, by name; the arrs'
hub entries were created with the app's test, which a hub with no endpoint
yet fails ("There was no configuration found") — made with every event
off, then given them by an update with forceSave (forceSave alone did not
do it: Servarr still tests a new entry, dropping only warnings — the
second run caught it, and the test now answers as Servarr does); nuke left `mediastack-failure@.service`
(added after the teardown list; a check now holds every unit the code
writes to it); doctor asked for a recycle bin with no arr to make one; one
slow RIPEstat answer left an install without its host record (three tries
now). Wizarr's API key is the matrix's one known drift: its UI makes it. Traefik and authentik passes wait for the
own certificate in an answers file; the pairwise set for the generator.

After the MVP: ~~an install without a VPN provider~~ *(brought forward and
built 24 Dec 2026: `VPN=off`, [vpn-membership.md](vpn-membership.md), "No
VPN at all" — the per-service switches, addresses that follow a service's
side and a leak gate that acts on the group alone had already done most of
it; what was left was configure's question, the helpers following the VPN,
the download clients' tun0 bind and doctor's line)*; networks generated from the wire roles; several
library folders per media type; metadata through the VPN as a switch;
Pinchflat, Calibre-Web-Automated and Whisparr; the Matrix shard (the harder,
multi-container test of adding a shard, after Dispatcharr's); pre-transcoding.
Design notes for ROMM, an intake folder per kind, Matrix and YouTube: "Services
after the MVP — design notes", below.
Tabled: hardware transcoding (no GPU to test), the Jellyfin sign-in time.
Watching: Navidrome LDAP/OIDC ([watchlist.md](watchlist.md#navidrome-ldap)).
Lower priority: RAM and system requirements, measured on the rebuilt box.

### Organised by service — phases 1–2 done (Oct 2026), phase 3 under way
One folder per service, `services/<name>/`: its fragment (`compose.yml`),
its code (`<name>.sh`, more files by topic where it has more to say), its
settings' schema rows (`env.tsv`), its role templates (`provides/`) and
anything else it ships (authentik's blueprints). Adding a service means
adding a folder, plus its lines in `.env.example` and a word in each verb
list it joins.
1. *Done:* fragments, blueprints and every app's wire code moved in as a pure
   move (rendered config byte-identical; the same functions and globals).
2. *Done:* each verb's per-app code moved into the folders — credentials,
   doctor's app checks, link-account, update's probes, configure's secrets —
   with each verb keeping an explicit, ordered list of the services it covers
   (`WIRE_ROLES`, the set-credentials targets, `DOCTOR_APPS`;
   `scripts/check-registries.sh` holds the lists to the functions). Download
   clients became the first role (`lib/roles.sh`): qBittorrent, Deluge and
   Transmission, one chosen by `DOWNLOAD_CLIENT`. Each service's schema rows
   moved to its `env.tsv`.
   Decided against: a hook-dispatch framework (explicit lists instead), roles
   with a single provider (arr servers, the media server, the hub — a role
   when a second provider exists), and splitting `.env.example`.
3. *Decided (Oct 2026), for modularity rather than need:* the platform
   features with interchangeable providers (sign-in: authentik | Wizarr |
   none; edge: Traefik | NPM; the VPN; the hub; the panel) out of `lib/` as
   contracts, one slice at a time, least risky first: hub → panel → sign-in
   → edge → VPN. Each slice changes no behaviour: the snapshots stay
   identical, the live check passes, and the test box gets a snapshot
   before it lands. No `.env` or label changes during it.
   *Harness in place (Oct 2026):* `scripts/test-snapshot.sh` (what the stack
   generates, byte-compared for seven fixtures and the host's files),
   `scripts/test-safety.sh` (eleven safety rules on every reviewed snapshot,
   each proven able to fail) and `scripts/safety-live.sh` (the same rules on
   the running box, read-only). Not yet covered: what `frontdoor-install`
   writes beyond the panel's config, theme and wrapper (its sudoers file and
   refresh timer live inside the installer) — the panel slice makes them
   renderable first. *Done (Oct 2026):* all six are renderers
   (`_fd_*_render`, byte-identical to what the installer wrote), in the host
   snapshot, and held by a `panel` safety rule.
   *Panel — done (Oct 2026):* the security boundary (`PANEL`, the wrapper,
   sudoers, the pinned key and host key, install/teardown) stays in
   `lib/frontdoor.sh`; how OliveTin shows the panel (its config, theme,
   passwd) moved to `services/olivetin/olivetin.sh` behind `panel_*`.
   Proven by the snapshot (37 files identical, no bless) and, live, by
   `frontdoor-install` rewriting all nine installed files byte-identical;
   `scripts/test-frontdoor.sh` keeps the two apart.
   *Sign-in — done (Oct 2026):* the account model is asked once
   (`signin_model`/`signin_is`: authentik | wizarr | none), the portal's
   people and admins read once (`signin_people`, `signin_admins`), each
   provider's half of `invite` lives in its folder (`authentik_invite`,
   `wizarr_invite`), and `link-account` — portal-only — moved to
   `services/authentik/link.sh`; no sign-in provider's API is spoken from
   `lib/` (`scripts/test-authentik.sh` fails it). Not a provider interface on
   purpose: the three models are not interchangeable (authentik has the gate,
   LDAP, OIDC and email; Wizarr only invites), so OIDC and authentik's upkeep
   stay authentik's own. Proven identical old against new across all three
   models with the providers mocked, and live by four before/after baselines.
   The gate's Traefik half moves with the edge slice.
   *Edge — done (Oct 2026):* the edge is Traefik's folder —
   `lib/edge.sh` became `services/traefik/edge.sh` (with the gate's
   middleware), each service's route labels moved out of the VPN code
   (`edge_route_labels`, `edge_router_name`, `edge_enable_label`, which
   `vpn_gen` calls), and doctor's certificate checks are `traefik_doctor`;
   nothing in `lib/` writes Traefik's config or labels
   (`scripts/test-layout.sh` fails it). No edge interface: NPM ships unwired
   (its proxy hosts live in its own UI), so there is one provider to wire.
   Proven by the snapshot (37 files identical, no bless) and live baselines.
   *Shipped (Oct 2026, schema 36):* `TRAEFIK_DOMAIN` — the stack's domain,
   read by the portal, Wizarr, Jellyfin's LDAP host and new services — is
   `STACK_DOMAIN` (not `MEDIASTACK_DOMAIN`, already a container variable in
   the authentik shard); the migration renames it in place and rewrites any
   `custom/` file that read the old name, naming each. The old key is
   `retired:36`, so doctor names a leftover.
   *VPN — done (Oct 2026); phase 3 complete:* `lib/vpn.sh` became
   `services/gluetun/vpn.sh` (membership overlay, reattach guard and its boot
   unit, leak-test, the vpn verbs) and doctor's tunnel checks are
   `gluetun_doctor`. No VPN interface and no service-name variable for
   gluetun: the shared-namespace model is gluetun's, and a second provider
   would need different code, not a parameter. Gluetun's upkeep (up's health
   wait, update recreating its group, configure's provider questions) stays
   where it is, like authentik's. Proven by the snapshot (no bless) and live
   baselines. What phase 3 left in `lib/`: the platform's own machinery
   (render, wire, roles, addressing, backup/update, doctor's frame, the
   front door's security boundary) and the call sites into each provider.
   *Hub — done (Oct 2026):* everything that speaks Apprise's HTTP API is
   behind the hub interface (`hub_*`, `services/apprise/hub.sh`: send, what an
   answer means, the stored configuration, "is it set up"); `lib/notify.sh`
   (streams, routing, the verb, doctor), Seerr and Cleanuparr call only that,
   and `scripts/test-notify.sh` fails anything else that reaches past it.
   Proven identical: every request and every line of output, old code against
   new, with the hub mocked. Left as code, by the phase 2 rule: the apps' own
   hub entries (the arrs, Prowlarr, Seerr, Cleanuparr) — a notification-hub
   role waits for a second provider.

Guardrails in place: a template holds data and placeholders only;
`scripts/test-roles.sh` fails an unknown role, consumer or placeholder, a
provider missing a consumer's template, and a setting whose allowed values
drift from the providers.

### Release channels — decided (Sept 2026)
`stable` is the default branch (what a clone gets and end users run),
`unstable` gets every change first (the test box runs it), `legacy` is the old
project, frozen. Promotion is a fast-forward once a change is proven and CI
is green on it: `scripts/promote.sh` waits for the checks on `unstable`'s
tip, refuses on any red one, then fast-forwards `stable` and pushes.
`upgrade` follows the checked-out branch. *27 Dec 2026:* a `candidate`
branch between them, followed by the owner's household — see "Releases and
updates" below.

### Releases and updates — the design agreed 27 Dec 2026 (replaces "Versions from the repo", Oct–Dec 2026)
*The pins are done (step 14, 20 Dec 2026); everything here follows the first
household, in the build order at the end.* The aim: every install runs only
what was validated, updates still arrive without anyone watching, and a bad
one is stopped by the ring before it, not by someone reading a message.

**Branches and boxes.**

| Branch | Followed by | Its job |
|---|---|---|
| `unstable` | the **test box** (the matrix: fresh installs, every combination, disturbances) and the **canary** (a long-lived stack built from the owner's household answers, with history: weeks of restore points, databases and settings) | catch what is broken, fresh and lived-in |
| `candidate` | the **owner's household** | real use before anyone else: `stable` is public, every new install takes it |
| `stable` | every other household and every new install | the release |
| `legacy` | nobody | frozen |

The test box answers "does it work everywhere, fresh?", the canary "does it
work on a stack that has lived?" — the canary never runs the matrix (its
history is the point), it runs `upgrade` like a household, then the judges
(doctor, `wire --verify`, leak-test, containers, drift).

**A change's way through.**
1. **It appears** — a commit, or **Renovate**: run daily in the repo's own
   GitHub Actions (the FOSS CLI, a GitHub App token scoped to this repo, its
   commits authored as the owner); minor, patch and digest bumps grouped into
   one weekly branch; a bump fixing a critical or high CVE (the daily Trivy
   scan) skips the batch for the urgent path. Majors and authentik wait for
   the owner; PostgreSQL and Recyclarr majors frozen; linuxserver tags get a
   versioning rule.
2. **CI** — lint, tests, the snapshot, the pin check. Red: it stops.
3. **The test box** — checks GitHub hourly (`git ls-remote`: no API cost;
   one API call, for CI's verdict, when the commit changed), only a commit
   CI passed; runs what the change owes **against the last green commit**
   (so a commit that lands mid-run owes everything since), and posts green or
   red **on that commit** (a token that writes statuses and nothing else).
   One run at a time: urgent first, then the newest `unstable` commit, then
   Renovate's branch; a run in progress finishes, superseded commits are
   skipped.
4. **Into `unstable`** — Renovate's minor and patch bumps merge on their own
   once CI and the test box are green; majors and authentik on the owner's
   approval.
5. **The canary** — takes `unstable` each night; **two green nights on the
   same commit**. Docs and harness commits do not restart its count.
6. **→ `candidate`** — when the test box and the canary are green on **the
   same commit**; `promote.sh` takes the commit id and refuses a verdict for
   any other (otherwise a commit pushed during night two rides along
   untested). An older commit green on its own can be promoted while a newer
   one is still judged: branches only move forward.
7. **The owner's household** — takes `candidate` in its update window,
   lives on it; red, or not liked: it rolls back, `stable` never moves.
8. **→ `stable`** — the owner clears it, or **nobody vetoes** within
   `VETO_DAYS` (a repo setting, default 21); a security fix 48 hours. **Majors
   and `attended` releases never move on their own.** The owner is told when
   the clock starts, 3 days before, and 24 hours before; `promote.sh --hold
   "<reason>"` stops every ring until lifted.
9. **Every other household** — takes it on its next update.

**Fast paths.**
- **`--urgent`** (a critical CVE): the matrix picks from the diff the 3–5
  passes that cover the changed service's real variations (sign-in none,
  Wizarr, portal; VPN on and off; its edges) — about an hour — the canary
  runs it at once, no wait at `candidate`, a 48-hour veto: 2–3 hours end to
  end, every ring still in the path. **An urgent fix is built on validated
  code** (`candidate` or `stable`, a hotfix branch), never on `unstable`, and
  merged back after: `promote.sh --urgent` refuses a commit carrying anything
  the test box and the canary have not passed.
- **`--scope smoke --reason "…"`** — the owner's call, written into the
  release: a change judged small (a typo in shared code owes the 12-hour
  short run otherwise) goes on CI and a 3-pass smoke run (01-minimal,
  12-portal, household); the full run follows in the next weekly batch.
- **`promote.sh --freeze-unstable`** — merges held for a few days so one
  commit can settle when commits keep restarting the canary's count.

**On each install.**
- `update` (images) — as built: on its timer, a restore point first, held
  while someone is using an app, the pins only. New: **nothing moves
  backwards on its own** — a pin older than what runs is left alone, the
  service marked "ahead of pins", until the pins pass it.
- `upgrade` (mediastack) — as built: every migration in order from the
  recorded version, `wire` catching up skipped versions, a restore point,
  the way back printed. New: **the walk** — a box behind takes each release
  (a tag on every move of a branch) in order, never a jump, so a one-way
  database migration upstream is never skipped; and **`SCRIPT_UPDATES=auto`**,
  opt-in, in the update window after the images, with four guards: a restore
  point then a health gate and, failed, a **self-rollback** (`restore --all`
  to that point, held at the last good release, ops told); it stops at
  `attended` releases; the walk; its own branch only.
- **`attended` releases** — a structural change (a folder layout, a moved
  root) is flagged: automatic updates stop there and say what needs a
  person; a small tested helper does the moves the stack can validate (dry
  run, restore point, refuses a layout it does not recognise) — never a
  general "fix anything" tool.
- **A downgrade by hand** (`update <svc> --to <older>`) — not blocked: the
  user's call, made knowingly. At a terminal it says the data may have been
  migrated one way, points to `rollback` (the image back *with* its data),
  and asks for `yes`; without a terminal, `--yes`. Recorded in the run.

**Trust and continuity.**
- **Signed releases** — the timers run the tree as root, so whoever can
  push `stable` could run anything on every install. Each move of `stable`
  is signed at home; installs verify against keys pinned in `local/` at
  install (never read from the repo) and check revocations, and refuse and
  say so otherwise. Keys: two signing keys (the owner's household box and the
  canary, either signs under the rules) and one **cold recovery key**
  (offline, kept in two places) whose only use is "revoke X, trust Y". A box
  lost: nothing noticed. A key stolen: revoked. Both boxes lost: the recovery
  key vouches for new ones. Everything lost: installs keep running their
  release and re-trust a new key by hand against a fingerprint published out
  of band — the same path an attacker would need, slow on purpose.
- **Handing over** — `docs/handover.md` (access, keys, branches, secrets,
  what a new maintainer checks first) and a trust statement signed by the
  current key, so installs accept the new maintainer's key on their own.
  Unplanned: each household re-trusts by hand, as above.
- **The fallback to floating tags** — on by default: after a window with no
  release (default 3 weeks, configurable), an install follows its upstream
  tags **within the same major**, announced every night it applies; a
  household can turn it off. It ends at the next signed release; with the
  no-backwards rule, an install that floated ahead stays put until the pins
  pass it. The maintainer's first release back is a **catch-up release**
  (pins collected fresh, at or past anything a floating install could have
  reached). No telemetry tells the maintainer who floated where; each
  install records its own (`local/state`), and its doctor says it.

**Notifications: a "releases" channel** — its own Discord webhook, apart from
every household's ops: the test box (the matrix's notify file), the canary
(its ops stream is this channel) and a GitHub Action post to it.
**Critical:** the canary red (the judge, whether it rolled back), an urgent
CVE fix waiting, a promotion refused (bad signature, a verdict for another
commit), the pipeline silent. **Warning:** the test box red (the passes,
the first problem, the evidence path), a major waiting, the owner's
household rolling back. **Action:** the veto countdown, holds.
**Info:** Renovate's batch, promotions. Greens go in one daily digest; red at
once. **Silence is an alarm:** no verdict from the test box or the canary in
48 hours is critical (a scheduled Action), since a quiet pipeline lets a
veto clock run with nothing validating.

**Noted 28 Dec 2026 (a review) — fail closed, details when it is built.** An
alarm alone still lets the clock run: the veto clock should count only
while the evidence is current, and pause (said in the releases channel, not
reset) when it is not — the test box or the canary silent, or the owner's
household not confirming `candidate`. As designed, the household posts
nothing, so "nobody objected" cannot tell a happy household from a dead box:
it would post its own status on the `candidate` commit (the same
status-only token as the test box), green daily, red on a rollback. "Nobody
vetoed" becomes "positively confirmed, every day, for `VETO_DAYS`".

**Scale-out, when the queue backs up** — more test boxes as VMs cloned from
the test box's base snapshot, not several stacks on one host (host ports,
unit and container names, mounts, and every disturbance — internet-down,
docker-restart, nas-empty — are host-wide; a multi-stack host is also a
setup nobody runs). A coordinator splits the passes (`--only`) and merges the
ledgers; the edge passes (real names and certificates) stay on one box, the
others run the local ones. Added when an urgent fix has waited behind a batch
or a weekly run outgrows the week; the canary's nights are not shortened by
more boxes.

**The test box itself — set up before it runs unattended** *(27 Dec 2026)*.
Today it is set up by hand, and nuked dozens of times a day. Before it runs
on its own (the hourly check, scale-out), it needs to be rebuildable and to
ask nothing of upstream services per nuke:
- **Certificates.** *Today:* the edge passes already reuse one real
  certificate for the test box's domain and its wildcard, made once (`--edge`
  with `TLS_SOURCE=own`; `scripts/matrix.sh`'s header) — no pass asks Let's
  Encrypt, whose production limit is 5 identical certificates a week and
  whose staging certificates the apps that check the portal's refuse. *The
  gap:* it is made and renewed by hand, and a lapsed one fails every edge
  pass. *To build:* a renewal job on the test box, outside the stack (it
  survives every nuke): DNS-01 through a Cloudflare token scoped to the test
  box's own zone, renewing at 30 days left — one issuance about every 60
  days, whatever the number of passes — writing the files `--edge` points
  at (key mode 600, never leaving the box); a failed renewal said on the
  releases channel at once, and 14 days left is critical. Scale-out VMs get
  no certificate of their own: the edge passes stay on the box that holds it.
  The canary is a household: its own Traefik renews its own, like any
  install.
- **Other upstream asks per nuke.** Every install pulls images (pinned:
  cached on the box, so a pull asks the registry for the manifest only), the
  VPN provider's server list and a login (one tunnel per pass), Cloudflare's
  tunnel (one connector, reused), Discord (the verdicts). To check before it
  runs unattended: none of them is asked more than a household would in a
  week, or the box is the one being rate-limited — the registry's limit
  already cost a night's update once (25 Dec 2026).
- **The test box as code.** Its setup written down and scripted, so it (or a
  scale-out VM) is rebuilt the same way: the base snapshot and its packages,
  the matrix's files (`--secrets`, `--edge`, `--tunnel`, `--notify`, mode
  600, outside the repo), the certificate job, later the hourly check — in
  `docs/testing.md`, with a check that says what a box is missing.

**Where it stands (27 Dec 2026).**
- *Stands as is:* CI (with an upgrade from every past schema); the matrix
  (ledger, `--status`/`--rerun` plans, `--stop --now` for a dead run, Discord
  verdicts); every image pinned by digest and `pins.sh`; `update` on its
  timer (restore point, held while watched, longer pull waits); `upgrade`
  (71 migrations, the version applied recorded, missing steps said, restore
  point, the way back); `rollback` with data, `restore --all`, `unpin`; each
  household's ops stream; authentik's own step-through.
- *Refurbish:* `promote.sh` — two directions, a judged commit id, `--hold`,
  `--urgent`, `--scope`, `--freeze-unstable`; `update --to`'s downgrade
  warning; the no-backwards rule in `update`; `matrix.sh` — `--urgent`'s own
  pass choice, plans against the last green commit, a status posted on the
  commit, the releases channel; `SCRIPT_UPDATES` gains `auto`; gluetun's pin
  from its master build (`latest`) to a release tag, and version tags for
  the other eight `latest` images where upstream has them (cloudflared,
  kavita, unbound, ersatztv, wizarr, jellysearch, npm, watchstate) — before
  Renovate's trial, so it sees versions; the fallback as above (was: after
  ~3 weeks to floating tags, any).
- *Build:* the test box's certificate job and its setup as code;
  `candidate`; the self-rollback; the walk; `attended` and its
  helpers; `SCRIPT_UPDATES=auto`; the canary box; the releases channel and
  its silence alarm; the test box's hourly check and verdicts; the urgent
  hotfix flow; Renovate (report-only, then automerge); Trivy; signing, the
  recovery key and revocation; the handover; the veto; the fallback;
  scale-out only when needed.

**Build order** — each step useful alone, safety first:
1. `candidate` and `promote.sh` refurbished (the commit check first: without
   it the gates do not gate); the downgrade warning; the no-backwards rule.
2. The self-rollback.
3. The walk; `attended`; `SCRIPT_UPDATES=auto` (opt-in).
4. The canary box; the releases channel and its silence alarm.
5. The pins' tags (gluetun's release first); Renovate report-only.
6. The test box itself (its certificate job, the upstream asks checked,
   its setup as code), then its hourly check and verdicts; `--urgent`'s pass
   choice; the hotfix flow.
7. Automerge; Trivy.
8. Signing, the recovery key, revocation; the handover.
9. The veto (it moves `stable` while the owner is away: signing first).
10. The fallback, with the catch-up rules.

**Costs.** About 3,000 lines with tests over 8–10 batches; with the canary
and Renovate needing real weeks to show their worth, 2–3 months to all of it
running. The owner: a canary VM, a GitHub App, a Discord webhook, a key
ceremony (an hour, the recovery key stored twice), and after that majors
(30–60 minutes each, a few a year per app, authentik most), the red
messages, and nothing in most weeks.

*Earlier on record, kept:* rings each moved by the one before (10 Dec 2026),
CVE scanning beside Renovate never a gate (4 Dec), every pin change a
release tagged by `promote.sh`, Jellyfin plugins locked the same way for the
plugins mediastack installs (third phase), a household's own rollback; the
households never report to the maintainer (the privacy rule stands).

### Jellyfin plugins — watch every one, guard what mediastack owns, manage none (agreed 30 Nov 2026)
*7 Dec 2026: step 12a.* Plugin updates are checked every night on their own,
not only when Jellyfin's image moves: plugins alone take one restart; with a
new image too, both share it. Either way only when no one is watching
(the interruption gate, step 12a.4), else the next window, ops told why.
wire's own plugin restarts go through the same gate. The guard's warnings
use step 12a.1's in-app changes, not a mechanism of their own.
The plugin world is too varied and too opinionated to manage: no curated
"top plugins" tier (weighed with Jellyfin Enhanced, which would qualify —
per-major manifests, a dependency chain, Seerr settings wire knows — and
KefinTweaks, which would not: its documented setup loads unpinned code from
a CDN in every viewer's browser). Mediastack installs and configures only
the plugins it needs itself (LDAP, Webhook). All three parts land before the
migration (step 15), built in this order — each reuses the one before
(combined 30 Nov 2026: nothing technical set the updates after the MVP).
- **Watch** — doctor reads every plugin's status:
  one of mediastack's not loaded is a FAIL (today), anyone else's is a
  warning to ops naming it and its state (Malfunctioned, NotSupported — how
  Jellyfin 12 broke older plugins). Before a Jellyfin version update, each
  installed plugin's repository manifest is read for a version built for the
  new server: one of mediastack's without one holds the update (an LDAP
  plugin that will not load locks everyone out), anyone else's is told to
  ops and the update goes on; after the restart, every plugin is checked
  loaded.
- **Guard** — mediastack's surfaces in Jellyfin are
  few, and a plugin can fight it only through them: portal users' sign-in
  (their auth provider is LDAP's), the access sync's user policies (admin,
  disabled), its block of the custom CSS, the sign-in line and splash, the
  read-only media mount, its Webhook destination. Doctor tells ops in plain
  words when something else changed one (a portal user signing in through
  another provider; a policy the sync set back several nights running; its
  CSS block gone) — warned, never fought (the stance on deliberate changes,
  18 Nov 2026). The README lists the surfaces, so a plugin's chooser knows
  which kinds may collide.
- **Updates** — mediastack checks every plugin's updates
  (installed vs the catalog) in the update window and takes them with the
  image's, one restart, only when no one is watching or active (the
  existing idle wait and household notice); busy past the window, the next
  window — ops told why. Jellyfin's own "Update Plugins" task is turned off
  so the two do not race (said in the README; `.env` turns it back on). A
  throwaway container of the new image with a copy of the plugin folder
  (no ports, a fresh config, about a minute) proves they load before the
  real update; after it, one of mediastack's that fails is put back (the
  catalog's previous version, else the restore point's plugin folder),
  anyone else's is told to ops. A plugin that migrated its own data rolls
  back only with Jellyfin's whole config (the restore point).
- *Built 8 Dec 2026, with these choices:* the shapes from the test box
  (Jellyfin 12.4): a build's `targetAbi` is the oldest server it loads on, for
  that major (LDAP 24.0, built for 12.0.0.0, Active on 12.4.0) — so a build for
  the new server means the same major, not built for a later one; plugins
  built into the image (`CanUninstall` false) come with its version. The image
  says its version (`org.opencontainers.image.version`, "12.4"), read after
  the pull. A held update points the tag back at the running image, so no
  later `up` applies it; the next update pulls and asks again. The update run
  updates plugins after the health gate, not with the image's recreate: on a
  night Jellyfin's image moves too, it restarts twice. The guard is the
  in-app check of 12a.1 — a portal account switched to a password of its own
  is a right of its own (`own-password`); the README lists the surfaces.
  **Not built — a maybe:** the throwaway rehearsal container. The catalog's
  `targetAbi` catches the known break (an older major's builds), and the
  put-back after the restart catches a build that claims the version and
  fails; the rehearsal would add a container's whole lifecycle for what is
  left.

### System updates — the user's choice (agreed 7 Dec 2026, step 12a)
*Widened 7 Dec 2026* from the Docker engine alone (below, kept as the
`docker` level): `SYSTEM_UPDATES=off|docker|os-tool|full`, off by default.
`docker` — the engine's packages in the update window (below). `os-tool` —
mediastack turns on the OS's own `unattended-upgrades` (security by default,
everything as an option) and moves its daily run into the stack's update
window under the maintenance lock: one downtime. `full` — mediastack runs
the host's whole upgrade itself: keeps the host's own config files (no
prompt), leaves held packages alone, refuses a half-configured dpkg and
says so. A reboot the host asks for: a separate opt-in, in the window,
through the interruption gate, the VPN proven again after the boot.
Anything past `docker` warns before its y/n that it reaches outside
mediastack, onto a host that is the owner's (the rule of 1 Oct and 17 Nov
2026, relaxed by choice); every host change is in the footprint registry
and `uninstall` takes it back. doctor reports pending updates and reboots
at every level. Hidden costs: a reboot hits whatever else the host runs;
NFS automounts must come back at boot; Debian and Ubuntu configure
`unattended-upgrades` differently.
*Built 8 Dec 2026, on the test box's Debian 13 (apt 3, apt's daily timers,
no unattended-upgrades):* what waits is read from apt's simulation (its
`Inst` lines; held back = what only `dist-upgrade` would bring). `os-tool`
installs unattended-upgrades when missing, writes the OS's own switch
(`20auto-upgrades`) only when missing, and moves its daily run into the
window with one file of mediastack's (`52mediastack-updates`:
`APT::Periodic::Unattended-Upgrade "0"`, no reboot of its own, every origin
with `SYSTEM_UPDATES_ORIGINS=all`) — removed by uninstall or another level,
the OS's own run takes over again. With `off`, ops hears of waiting security
updates only when nothing else installs them. The engine's move restarts the
daemon: the run waits for it (2 minutes) before the pulls.

#### The Docker engine in the update window — agreed (Nov 17 2026); now the `docker` level
*Found live (17 Nov 2026, the test box):* an `apt upgrade` run by hand just after a
boot moved Docker 29.9.3 → 29.10.0; the package restarted the daemon under the
stack, gluetun came back on another server, and the leak gate's boot run
failed on the old server's tracked connection. Of the host's packages, only
Docker's restart the stack — so only Docker's join its update.
- **The nightly update upgrades the Docker engine** *(opt-in)* — `docker-ce`,
  `docker-ce-cli`, `containerd.io` and the compose plugin, with
  `apt-get install --only-upgrade`, inside the maintenance lock and before the
  image pulls: one downtime, not two, ending in the update's own recreate, full
  leak-gate checks and rewire. The update's restore point covers it. apt's lock
  held by someone else: skipped that night, said in the run.
- **doctor reports, never acts** — a pending Docker engine upgrade, a pending
  reboot (`/var/run/reboot-required`), and whether the host installs security
  updates on its own.
- **The rest of the OS stays the OS's** — `unattended-upgrades` is the tool;
  mediastack never upgrades other packages and never reboots the host.
  Rejected: a full `apt upgrade` in the update (other software on the host,
  conffile prompts, held packages, a half-configured dpkg inside our run,
  kernels that need a reboot — outside the stack, against the design rule).
- **Later, with versions from the repo:** the engine version vouched for by the
  repo like the images (a Docker major can break the stack).

### Long-term validation — agreed (4 Dec 2026), a later MVP step
*Why later:* a 48-hour run means something only once the stack stops changing
every few hours; during the audit stretch it would measure a moving target and
hold the test box. The tools are built (Dec 2026); this step uses them.
- **Real-time drift, 48 h and longer** — `scripts/drift-live.sh --hours 48`
  on a running stack: every container's memory, processes and open files, its
  log, each app's config folder, every filesystem, the journal, Docker's
  images and build cache, the stack's piles; `scripts/drift-report.sh` judges
  the trend (docs/testing.md). Leaks and fast growth show in two days; slow
  monthly growth (a database adding 50 MB a month) only as a projection.
- **A soak past its retention** — the piles (restore points, manifests, run
  records) level off only after their retention's span: soak with a short
  retention (`BACKUP_KEEP_*` of a few days), or for longer than the default's
  (~6 months simulated), and judge their trend, not only their limits.
- **Longer soaks** — `scripts/soak.sh --days 30` and more, beside the drift run.
- **Failure paths not yet driven live** *(6 Dec 2026, from a review's
  "failure-recovery testing")*. Covered: the tunnel dropped, the internet
  down, the portal's database hung, an app crashed (`chaos-live`); an
  interrupted or repeated install (`settled-live`); a backup without room
  (refused before it starts); a share unmounted (the add-mount poison
  layer). Not yet: an update that fails halfway (the image pulled, the app
  refusing its migrated database) — `rollback` restores image and config
  together, unproven against a real migration; and the guide's copy of a
  representative existing Jellyfin (users, watch history, favourites,
  playlists) — kept whole, nothing rescanned — with nothing else on the host
  touched.

### Interruptions wait for people, stack-wide — agreed (30 Nov 2026); before validation (step 12a, 7 Dec 2026)
Built before plugin updates and system updates, which both wait on it.
*The gap:* only Jellyfin is asked whether someone is using it (its sessions
API, `jellyfin_sessions_active`), and only the update and backup timers ask
(`defer_while_streaming`). Someone listening in Navidrome or Audiobookshelf, or
reading in Kavita, is cut off at 4am; and every other disruption is blind to
everyone — the restarts `wire` makes (Jellyfin for its plugins, Kavita for its
sign-in, authentik and its LDAP outpost, which every Jellyfin sign-in goes
through), `rotate-secrets` and `set-credentials` recreating apps, gluetun
recreated by `up` after a VPN app is enabled or disabled. Asking each app was
weighed in Sept 2026 and set aside (their session reporting is spotty:
watchlist, "Deferring for other apps' sessions").

- **The signal: what Traefik counts, not what the apps report.** Traefik v3
  counts requests per router (`traefik_router_requests_total`, with
  `metrics.prometheus.addRoutersLabels` on); per-service open connections are
  gone in v3, so counts it is. A service declares the paths that mean someone
  is *consuming*, not just connected — `mediastack.activity:
  "/rest/stream /rest/download"` for Navidrome; Audiobookshelf's playback
  sync; Kavita's page images — and `vpn_gen` writes one extra router for
  them, which Traefik counts. Any request would not do: an open tab or a
  phone app's background sync polls all day. Only counters: no access log, no
  record of who played what; the metrics on an internal entrypoint, never
  published.
- **"In use" = its counter rose recently** (about 10 minutes — a paused
  audiobook stops counting; recently used, not "playing now"). The 5-minute
  check keeps the last samples in `local/state`. Jellyfin keeps its sessions
  API (exact), the counters beside it.
- **One gate for every interruption** — `interrupt_gate SVC... WHAT`: what it
  stops (a VPN app means gluetun's whole group; authentik means every portal
  sign-in; Meilisearch means search) checked against who is using it, then:
  a timer's run defers as today (`UPDATE_DEFER_*`); a command by hand names
  who is using what and asks (`--now` skips); the household's notice
  (`notify_interruption`) and the Jellyfin grace pause move into it. A CI
  rule holds every raw restart and recreate to calling it, as
  `test-inspect-cache` holds them to clearing the inspect cache (a command
  only shown is marked, as `cache-ok:`).
- **Proven per app, live** — each `mediastack.activity` path played on the
  test box and seen to count; `doctor` warns when an activity router has
  never counted a request since it was added (a wrong path fails silently
  otherwise).
- **Limits, said where it applies**: it sees only what passes through
  Traefik — without a domain (the standard pick), with NPM, or an app's own
  LAN port, only Jellyfin is asked, as today.
- *Built as agreed (7 Dec 2026), with these choices:* the paths go on copies
  of the route that takes them (`activity-<svc>`, one priority above it),
  made in the routes file (12a.2) rather than by `vpn_gen`'s labels. Traefik's
  counters on its loopback, read with `docker exec`. The portal reaches the
  apps behind its gate, not every app: its LDAP outpost and worker reach
  sign-ins, nobody's use. Meilisearch is not counted: a search falls back to
  Jellyfin's own while JellySearch is down (12a.2). Without a terminal (the
  panel) a command that would interrupt someone does nothing and says so.
  Not counted yet: Dispatcharr's streams (its paths unproven).

### Services after the MVP — design notes (11 Dec 2026, the owner's)
Game plans, not an order: what each will have to settle, written down while
fresh. The owner's stance: mediastack is modular, so anything may ship and the
household decides what runs.
- **ROMM (games)** — a shard (`romm`, `romm-db` MariaDB, `romm-cache`
  Valkey; watchlist). *Agreed:* a kind of its own in `lib/kinds.tsv`
  (`media/games/<platform>/`, a BIOS folder), so the data drive's marker,
  library folders, backups and the mount watch cover it with no new code;
  sign-in through the portal by OIDC; admins upload, the household plays
  (the tiers). *To settle:* the portal asserting `email_verified` on its
  provider, and portal emails unique — a portal policy that Kavita's
  sign-in by email wants too; IGDB (and ScreenScraper) keys as secrets
  `configure` asks and `rotate-secrets` leaves to the owner; no
  acquisition — a library, never a downloader.
- **An intake folder for every kind** (the owner's, from ROMM's uploads) —
  `data/intake/<kind>/` for what the household brings by hand, generalising
  books' drop folder (built, 6 Dec 2026): each kind's importer named in
  `lib/kinds.tsv` (books → LazyLibrarian's Alternate Directory, games →
  ROMM, music → Lidarr's manual import, films and series → the arrs' manual
  import), each file through the import gate (ClamAV, the file checks)
  before it lands. One worker, one table, the same review queue to ops for
  what an importer cannot match. Absorbs the books intake worker (Security &
  access, a maybe).
- **Matrix (household chat)** — *decided (Nov 2026, a design discussion
  outside this repo):* a mediastack shard after the MVP — Synapse, MAS,
  PostgreSQL, `.well-known`, the web clients, calls (LiveKit and lk-jwt);
  authentik upstream of MAS (one account for media and chat; Wizarr or
  none: MAS's own sign-ups); `server_name` immutable, gated at install; the
  signing key a tier-1 backup; images pinned from day one (one-way
  migrations). *Its design: [design-matrix.md](design-matrix.md).*
  *Compare at build time — what the stack has gained since (Dec 2026):* the
  shard pattern with healthy `depends_on` and members (12a.9); networks by
  zone and link (the shard's own internal network is a link now, not new
  work); Traefik's routes from files (the public-ingress mode it needs — TCP
  passthrough or PROXY protocol from a relay — is still open); CrowdSec at
  the edge (an internet-facing homeserver wants it on); the leak gate holds
  only the VPN group (chat is never stopped by a tunnel); interruptions
  that wait for people (a call is someone in use — its paths to prove);
  versions from the repo and the rings (step 14 — its pinning is the
  stack's, no longer a shard exception); a household rolling itself back
  (one-way migrations make a restore the only way back: a restore point
  before each Synapse or MAS bump). Still open from the design: offboarding
  (does MAS end sessions when the portal disables someone), sign-ups in
  Wizarr or none mode, voice's UDP and TURN exposure, and the relay for a
  household behind CGNAT.
- **YouTube: TubeSync** *(decided 24 Dec 2026; `drafts/tubesync/`)* —
  channels and playlists kept for Jellyfin, one pane. A new kind,
  `youtube`, a Jellyfin Shows library from TubeSync's NFO files (season and
  episode numbers); a shared, unlisted "To keep" YouTube playlist the
  household adds one-off videos to, followed as a source (in place of a
  Jellyfin plugin: that gap is accepted). Outside the VPN by default, the
  household's option to put it behind (`TUBESYNC_VPN`); an admin tool;
  doctor watches its last success and its failures (the bot wall); a
  shorter update interval than the stack's other images (a fast lane in
  step 14's rings, said in the open). Its README is the admin's guide.
  Pinchflat rejected (stale; the watchlist).
- **Music: requests and sources** *(decided 24 Dec 2026; `drafts/aurral/`,
  `drafts/slskd/`)* — arr-style. **Aurral** takes the household's
  requests (native OIDC through the portal; never writes the music folder,
  everything through Lidarr); **SeerrNG** replaces Seerr and Aurral if it
  matures (the watchlist). Lidarr searches torrents first, then Soulseek
  (**slskd**, behind the VPN), then YouTube as the last resort, both through
  **Tubifarry**, a Lidarr plugin, and upgrades what it found when a better
  release appears. **Quality tiers**, configure's question: lossless,
  high, any. **spotDL** an optional tool, never the pipeline. Spotify only
  ever a source of track lists: DRM is never stripped. **Plugins** (the
  owner's rule, softened): be picky; take one when a design depends on it,
  as this one does on Tubifarry.
- **Music discovery: ListenBrainz and Explo** *(wanted, the owner's: later,
  after requests and sources work)* — players report what is played to
  ListenBrainz, which builds personal playlists (Weekly Exploration, Weekly
  and Daily Jams); Navidrome's ListenBrainz plugin imports them (only songs
  already in the library); Explo downloads the recommended tracks (YouTube
  or Soulseek) and makes the playlist. Discovery stays **temporary**: a find
  lives in a folder of its own until it earns a Lidarr request. To verify
  first: whether ListenBrainz listening histories are public by default,
  which each person must know before they scrobble.
- **Books: the reader is the household's** *(decided 24 Dec 2026)* —
  configure asks: Kavita (the default), Calibre-Web-Automated, or both
  (Grimmory later). The books tree is laid out for all of them
  ([library-layouts.md](library-layouts.md)): one book per folder, every
  format, `metadata.opf` and `cover.jpg` beside, metadata embedded. CWA runs
  with its split library and network-share mode, LazyLibrarian dropping
  into its ingest folder; switching readers moves no files (a documented
  command each way, a matrix test). Kavita's e-reader delivery: Kobo sync
  (v0.9.2 or later: confirm the pin), KOReader, send-to-Kindle through the
  stack's mail settings. *After the MVP promote:* `wire` sets LazyLibrarian's
  naming, `metadata.opf`, `cover.jpg` and embedded metadata.
- **Comics: Mylar3** *(decided 24 Dec 2026; `drafts/mylar3/`)* — finds and
  files comics with Comic Vine metadata (ComicInfo.xml in each archive),
  rides Prowlarr, behind the VPN toggle; Kavita's Comic Vine library type
  reads them. The household's own Comic Vine key, asked by configure.
- **Library access, names and kinds of your own** *(designed 24 Dec 2026)*
  — [design-library-access.md](design-library-access.md): `custom/libraries.ini`
  names, re-gates and restricts libraries (`[kind:X]` sections; `access =
  everyone | restricted`; a `people` list); new people get the `everyone`
  libraries; the stack only takes back what it gave; Kavita and
  Audiobookshelf grants stay in those apps. Whisparr ships after it, or
  with it. The guide to what exists today: [libraries.md](libraries.md).
- **Several households' Jellyfins as one: Jellyswarrm** *(decided 24 Dec
  2026; `drafts/jellyswarrm/`, its README the full walkthrough)* — on the
  host stack only; this stack's Jellyfin in Proxy mode, a friend's open
  server in Redirect; automatic accounts on first sign-in; federation with a
  friend's admin credentials only, never this stack's; the friend's people
  invited to the portal as **guests** (`invite --guest`, Jellyfin alone);
  its session key rotated only by `rotate-secrets --jellyswarrm`. The spike
  settles same-name users, merged watch progress, what the key encrypts.
- **Adult content: Whisparr v3** *(decided 24 Dec 2026; `drafts/whisparr/`)*
  — its own kind, `adult`, restricted by default, granted per person (no
  separate groups); ungated by one line (`[kind:adult] access = everyone`).
  The arr pattern otherwise. Needs the library access design first.
- **Monitoring: Prometheus and Grafana** (*agreed 15 Dec 2026, after the MVP;
  optional*) — a shard: Prometheus, Grafana and node_exporter, no cAdvisor
  (the report's containers cover it). Prometheus reads the report's
  `metrics.prom` through node_exporter's textfile collector — one set of
  numbers, no exporter of mediastack's own; Grafana signs in through the
  portal (OIDC), its dashboards provisioned; `remote_write` offered for a
  central Prometheus. Backend network only: none of them has a login of its
  own. About 0.5 GB of memory, which is why it is optional.

- **A service is one folder** *(agreed 17 Dec 2026, after the MVP)* —
  adding a service should be dropping its folder in. Today a second Radarr
  also needs `docker-compose.yml`'s include list, `lib/kinds.tsv`, the
  `.env` schema and `.env.example` (its library folder and user id) and a
  licence entry for its icon (found drafting `drafts/radarr-3d/`). None of
  it is the framework's limit: Compose's `include:` needs explicit paths,
  but `custom/compose.d/` already reaches compose from a folder, passed by
  the script — the same for `services/*/compose.yml`; a service's library
  kinds and settings can live in its folder and be merged (most settings
  already do: `services/<svc>/env.tsv`); its user id can be allocated
  (`uid_free` exists) instead of listed. The 3D Radarr is the first to ship
  that way.

### Wire from each folder — agreed (11 Dec 2026), MVP step 12b; tiers of services after the MVP
**Each service folder says what it needs and offers; `wire` connects the
enabled ones.** Today what joins apps together lives in the core: the order
of the roles in `lib/wire.sh` (`WIRE_ROLES`), each OIDC client in
authentik's blueprint and its secret in `services/authentik/env.tsv`,
Apprise's consumers in `lib/addr.sh`, the apps doctor knows in
`lib/doctor.sh` — `scripts/check-core-names.sh` counts 352 namings of a
service in core code (11 Dec 2026). Download clients and live TV already
work the other way (`lib/roles.sh`: a provider ships a template per
consumer), and this extends it — kept simple, the owner's way: a loop.
- **The design, agreed 12 Dec 2026:** [design-wire.md](design-wire.md) —
  the owner's five calls: a `wire.tsv` in each service folder (`need`,
  `want`, `offer`, `after`, `blind`, a format version — a file of its own,
  room to grow, not labels); `need` and `want` as two words; the code for a
  connection lives with the app whose API is called; relations in plain
  words (`download-client`, `live-tv`, `indexer`, `captcha-solver`,
  `virus-scan`, `notifications`, `media-manager`, `media-server`,
  `sign-in`, `user-directory`); a household's own services join too, best
  effort — warned on the terminal and in doctor, checked and refused
  cleanly, documented in full. Quirks in a `wire/` folder beside the file
  (Kavita's front-channel sign-out, Audiobookshelf's phone redirect). A new
  verb, `explain <svc>`, says what it needs, offers and was given.
- **The loop:** the enabled services in the order their pairs need — the
  app whose API is called after the other side (`tsort`, which stops on a
  cycle); for each need or want, the connect of the app whose API is
  called. `disable` disconnects; `wire --verify` checks. A need nothing
  enabled offers fails loud; a want is left, said once.
- **Gathers too:** some relations collect from every enabled service — the
  portal's OIDC clients and dashboard cards, Apprise's targets, Synapse's
  appservice list (generated whole: design-matrix.md, section 2).
- **A service setting itself up stays its own code** — Jellyfin's
  libraries, qBittorrent's settings, Seerr's setup: `<svc>_wire`, ordered
  with the rest. Only what joins two services moves.
- **Fixed hook names**, found by presence: `<svc>_ready`, `_wire`,
  `_verify`, `_unwire`, `_people_follow`, `_in_use`, `_doctor` — they
  replace the hand-kept lists.
- **A ceiling:** check-core-names reports today; once 12b lands its total
  may only fall (migrations, history, are not counted).
- **Bash stays:** no big data structure, only loops, `jq` and `tsort`.
  Revisit the language only on evidence: the engine past ~800 lines, or a
  `wire` slower by more than ~10 s.
- **Costs, said:** the engine is small, the move is not — 43 `wire_`
  functions (~1,500 lines in them, more in their helpers), authentik's
  hand-written clients, disconnects that mostly never existed; order that
  `WIRE_ROLES` encodes without saying will surface as matrix failures. One
  relation at a time beside the old list, never a big switch. A new wire
  on an install the old one set up finds its connections and leaves them
  (every step checks before it acts).

**Tiers of services** (after the MVP; worth exploring, to refine):

| Tier | Where | Proven by | Supported by |
|---|---|---|---|
| Core | `services/` | the install matrix, every release | the project |
| Catalogue | a catalogue folder in the repo | CI (it renders, its labels, ports and privileges checked) | best effort |
| Own | the household's `custom/` | nothing | the household |

A catalogue service installs with `new-service --from <catalogue>/<name>`
and, once wire reads each folder's `wire.tsv`, takes part fully (sign-in,
notifications) —
without that it would be second-class or need core edits, i.e. be core. It
is how "ship anything, the household decides" stays affordable: a core
service costs matrix passes and support, a catalogue one a review.
Promotion is a matrix fixture and a review. (Not the *label* catalogue,
`lib/labels.tsv`.)
- **Other repositories' catalogues** (the owner's idea): added by git
  address; data only — compose, `wire.tsv`, fragments; a folder carrying code
  is refused (it would run with the stack's sudo); pinned to a commit, an
  update shown as a diff before it applies; every service through
  `new-service`'s checks; doctor and `status` name each service's origin;
  images pinned. `wire.tsv`'s format version, there from 12b on, is what
  lets the stack refuse a catalogue written for a newer one.
- *Open:* who reviews the project's catalogue; how a catalogue service's
  breakage is reported; whether own services may carry code when
  catalogue ones may not.

### Changing the stack's domain — agreed (29 Dec 2026), after the household migration and Renovate
`STACK_DOMAIN` is set at install and nothing handles it changing: about 30
files read it, and several apps keep URLs built from it in their own
databases. A verb, `domain set <new>`:
1. **Preflight, before anything changes** — the name is a valid domain;
   `portal.<new>` and a never-seen `*.<new>` name resolve to this host (or
   the tunnel); the certificate covers `<new>` and `*.<new>` (your own), or
   the Cloudflare token can write the new zone (Let's Encrypt). Any miss:
   refuse, naming it.
2. **A restore point**, the old domain recorded, the way back printed at the
   end (as `upgrade` does).
3. **`STACK_DOMAIN` set, then `up`** — Traefik's routes, pages and guard
   regenerated, every container whose labels or environment carry the
   domain recreated, the new wildcard requested.
4. **`wire`, rewriting every value built from the domain** — the portal's
   base URL and cookie domain, every proxy provider's external host, the
   outposts, `ldap.<domain>` (Jellyfin checks its certificate), each app's
   portal sign-in, Seerr's application URL. The real work: every wire step
   that reports "already set — untouched" is audited first; each that holds
   a domain-derived value becomes "kept current".
5. **Doctor, then what stays yours, printed** — TV and phone apps, companion
   apps, a Cloudflare tunnel's public hostnames, an upstream proxy,
   bookmarks; everyone signs in again.
6. **Tests** — a guard that every wire write derived from `STACK_DOMAIN` is
   overwritten on a change, not only filled when missing; live on the test
   box: change to a second domain, doctor clean, change back.

Order: the wire audit (step 4) first, as its own batch; then the verb.

### Decisions pending
- **Updating mediastack itself** — *`notify` done (step 7, 19 Nov 2026);
  `auto` is step 14*. Doctor and the update run's ops message say "N commits
  behind your branch — run upgrade" (`git fetch` only, never a pull;
  `SCRIPT_UPDATES=notify`, the default). `auto` ships with versions from the
  repo (above) as the switch on its release walk: a restore point first, a
  health check with rollback, a minimum version per release, fast-forward
  only.
- *Pinchflat, Calibre-Web-Automated and Whisparr: decided 24 Dec 2026 —
  "Services after the MVP" above (TubeSync in Pinchflat's place, CWA an
  optional reader, Whisparr v3 restricted).*
- *Jellyswarrm: decided 24 Dec 2026 — "Services after the MVP" above. The
  earlier questions are answered there: Redirect for a friend's public
  server (no link between houses needed), Proxy for this stack's own or one
  reached over a private mesh (never gluetun); no portal password reaches a
  friend's server (automatic accounts map to each server's own login).*
- **Hardware transcoding in Jellyfin** *(tabled, Oct 2026: no GPU to test
  on)*. Jellyfin's encoding settings are an API `wire` already uses (the
  transcode path), so a wire step could set the hardware type (VAAPI, QSV,
  NVENC), the device and the codecs it may decode, after detecting
  `/dev/dri/renderD128` or an NVIDIA runtime and asking Jellyfin's bundled
  `vainfo`. Hidden costs: the render group's ID differs per host, support
  differs per GPU generation, and a VM needs passthrough on its host (outside
  mediastack: detect and advise only). Default off; software stays the
  fallback.
  *Revisited 28 Dec 2026 (a review; an Intel Quick Sync host offered for
  validation):* the comment in Jellyfin's compose file (`devices: /dev/dri`)
  is not enough on its own — Jellyfin runs as a non-root user, so it also
  needs the host's `render` group (`group_add`, its ID read per host), and
  compose cannot make a device conditional, so it is a generated file. The
  shape agreed: the passthrough on request (`configure` detects
  `/dev/dri/renderD*`, or an NVIDIA runtime — the toolkit is the host's,
  checked, never installed); no encoding settings chosen for anyone — QSV or
  VA-API is switched on in Jellyfin's dashboard, and `wire` already keeps
  what is set there; doctor runs `vainfo` in the container and says what the
  GPU can do; CPU limits a worked example in `custom/override.yml`. Intel
  validated on the offered host (a throwaway container: the passthrough, the
  group, the check); AMD and NVIDIA marked untested until someone confirms
  them. Open questions settled when it is built.
- **Pre-transcoding: every file direct-plays** *(decided Oct 2026; ships after
  the rollout, measuring starts at the rebuild)*. Goal: every file plays
  directly on the household's own devices, fully automated, never in the way
  of someone watching, and losing no picture quality where it can be avoided.
  * **Tool: Unmanic** (GPL-3, since 2019; watches the libraries, a plugin
    pipeline per file, CPU or GPU encoders — VAAPI, QSV, NVENC — schedules
    and an API). Weighed: Tdarr is the most capable but proprietary (an EULA
    with paid tiers), FileFlows is commercial, HandBrake is one file at a
    time. To confirm in the evaluation: whether CPU and GPU can work at once
    (in Unmanic the encoder is a plugin setting, roughly per library).
  * **The measurement, decided 24 Dec 2026:** a small reader of Jellyfin's
    log — each playback's `PlayMethod` and `TranscodeReason` lines, with the
    `User policy for <name>` line before them — counting by client, reason
    and source format, plus the files that transcode most.
    a new verb, `playback`, prints the last 30 days; doctor a one-line
    summary; the counts go to Grafana when it runs. No per-person viewing
    history unless an admin turns it on. About four weeks of data before
    anything expensive; the cheap, safe fixes (subtitles, client bitrate
    caps, (2) below) don't wait for it. Why measure rather than guess: the
    guess (H.264, AAC stereo, MP4) is easy, but converting to it costs hours
    of CPU a film and loses HDR and 4K, and many transcodes are subtitles or
    bitrate caps no format fixes.
  * **Order, cheapest and safest first:** (1) *measure* — Jellyfin records why
    each playback transcoded (video codec, audio, subtitles, bitrate); a
    doctor check or verb summarises it over the rollout, so the target comes
    from real devices; (2) *prevent at download* — Recyclarr scores
    incompatible formats down (e.g. AV1, Dolby Vision without an HDR10
    fallback), lossless and free; (3) *fix losslessly* — new container, an
    added compatible audio track beside the original, subtitles handled;
    (4) *re-encode the video only where (1) shows the codec is the reason*,
    at visually transparent quality (lossy but not visible; CPU gives the
    best quality per size, a GPU is faster).
  * **Never in the way:** a night window (like the 04:00 update); a hook that
    pauses Unmanic through its API while Jellyfin has an active playback
    (the update's session wait, reused); one worker at low CPU priority; a
    shared GPU paused too (Jellyfin needs its encoder).
  * **Safe replacement:** work on a copy on the cache disk, check it (same
    length, every track, it decodes), keep the name and container, then
    replace and have the arrs and Jellyfin rescan; ops hears a nightly
    summary through the hub. The replaced original goes to the arr recycle
    bin (`RECYCLE_ROOT`, kept `RECYCLE_DAYS`), not deleted on the spot.
  * **Storage:** a re-encode's size follows the target codec and quality,
    not the source. Re-encoding *to a more compatible* codec usually grows a
    file (HEVC to H.264: roughly 1.3–1.6x for the same look; AV1 to H.264:
    more); to HEVC shrinks it but plays on fewer devices. Lossless steps:
    repackaging keeps the size; an added stereo AAC track is ~170 MB for a
    two-hour film (192 kb/s). Also: the recycle bin holds replaced originals
    for `RECYCLE_DAYS` (its space checks already warn); the cache disk needs
    room for the file in progress; preferring H.264 at download (2) makes
    new files larger than their HEVC equivalents — (1) decides whether the
    household's devices need it. Media is not in mediastack's backups, so
    those do not grow.
  * **Hidden costs:** a re-encoded file can score below the arr's quality
    cutoff and be downloaded again (an upgrade loop) — the target must meet
    the profile, or the file be excluded from upgrades; CPU-only on a 4-core
    box is hours per film (fine overnight if (2) keeps the list short);
    remote playback over a slow uplink and picture-based subtitles still
    force a live transcode, whatever the files are.
  *Nov 9 2026:* after the MVP; not critical.
- **Live TV from outside sources — Dispatcharr** *(chosen to try, Oct 2026;
  evaluated and spiked 24 Nov 2026 — built in step 10, done 25 Nov 2026)*.
  An IPTV manager in the arr style: it takes M3U playlists and Xtream Codes
  accounts, matches the programme guide (EPG), and hands the result to
  Jellyfin as one tuner (M3U + XMLTV, or an HDHomeRun-style device); it
  proxies streams (fewer connections to a provider), records (DVR), and has
  VOD, users and plugins. ErsatzTV also outputs M3U + XMLTV, so it could be
  one of Dispatcharr's sources later — one guide and one tuner in Jellyfin.
  Alternatives weighed (Oct 13 2026, from each repo's history): Threadfin
  (dormant), StreamMaster (repo deleted, fork dormant), TVHeadend (mature but
  built around tuners and muxes — pruning thousands of IPTV channels is the
  part it doesn't solve), m3u-editor (closest, smaller); Dispatcharr is the
  most active and the most complete.
  * **Evaluated from source, v0.34.1 (24 Nov 2026):** AGPL-3.0; versions are
    tagged (`ghcr.io/dispatcharr/dispatcharr:0.34.1`, 3.7 GiB); the
    all-in-one image bundles PostgreSQL, Redis, Celery, uWSGI, Daphne and its
    own nginx, all on one `/data` folder; it switches to `PUID`/`PGID`
    itself. Header sign-in ("Reverse Proxy Auth", a setting) trusts a header
    only from `DISPATCHARR_TRUSTED_PROXIES`, which must be set explicitly
    (its private-network default is never trusted for sign-in). The first
    admin comes from `initialize-superuser` (open to private addresses until
    an admin exists). Sign-ins — password and header alike — share a limit of
    3 a minute per client address.
  * **The spike (24 Nov 2026, the test box, 30 checks passed):** behind its
    own nginx, `REMOTE_ADDR` is Traefik's — with only Traefik's `/32`
    trusted, Traefik's header signs in as the admin, a client's own copy is
    overwritten, the same header from another container is refused (its
    nginx's 9191 and uWSGI's own 5656 alike), and the underscore spelling is
    dropped by its nginx. A route that skips the gate passes a client's
    header through from Traefik's address, so it **signs in as the admin**.
    Idle with 2 uWSGI + 2 Celery workers and no sources: 948 MiB. First
    start 30 s. Its HDHomeRun `BaseURL` follows the address it is called on
    (stack-internal stays internal); the lineup, M3U and guide answer without
    a login. Its own backup (a `pg_dump` in a zip, through its API) took
    under 10 s. Workers run as `PUID`; the entrypoint, `su` and nginx's
    master as root. Root-owned by design: `/data/jwt` (its token-signing
    key, read by the root entrypoint); by an upstream slip: `/data/uploads`
    (`mkdir -p` of its subfolders as root — nothing writes there directly).
    Phone-home: the public-IP lookup has a switch
    (`DISPATCHARR_ENABLE_IP_LOOKUP`); the version check to `api.github.com`
    (at start, then daily) has none.
  * **Decided (24 Nov 2026):** the all-in-one image, pinned (pre-1.0, so
    the pin leads step 14 by one service); VPN off by default, toggleable;
    one Dispatcharr admin — the stack's own login — signed in by a header
    Traefik adds past the admin gate (no per-admin accounts, no people-sync);
    `DISPATCHARR_TRUSTED_PROXIES` = Traefik's address alone. **Jellyfin is its
    only consumer**: Jellyfin reaches it inside the stack, the admin through
    the gate, and no route skips the gate — so no client can ever bring the
    header in (IPTV players pulling its M3U/Xtream output from the LAN: the
    watchlist). Sources are the household's: mediastack ships no playlist
    and no provider, as it ships no indexer; built generically for lists of
    thousands of channels (organising them is Dispatcharr's job).
  * **Hidden cost:** guide matching across thousands of channels, live
    transcodes in Jellyfin (IPTV formats rarely direct-play everywhere), one
    more database to back up, and 3.7 GiB of image.

### Storage layout — decided (Sept 2026); library folders before validation (step 12a, 7 Dec 2026)
*8 Dec 2026: designed — [design-libraries.md](design-libraries.md) settles
the open points below.*
*7 Dec 2026, the layout proposed (a design doc settles it):* each kind keeps
its main folder (`DATA_ROOT/media/<kind>`) — one folder, nothing changes —
and extra folders, each with a short name chosen once (the arrs store full
paths), appear at the same path in every app of that kind
(`/data/media/movies-disk2`; Jellyfin `/media/movies-disk2`), so no app maps
paths. An extra folder on DATA_ROOT's drive is a sub-folder with no mount of
its own (a separate mount breaks hardlinks even on one filesystem); one on
another drive is its own mount, imports there copied. The arrs get a root
folder each, Jellyfin a location in that kind's library, Kavita,
Audiobookshelf and Navidrome a folder; the manifest, deletion auditing and
the checksums walk every folder; doctor checks each drive's space. Kept in a
file of the owner's (`custom/`), not `.env` — room for options per folder
(its own Jellyfin library, say), in the format the backup destinations use
(below): one parser and one checker for both. Books, comics, audiobooks and
podcasts get the folder-name keys the arr kinds have. To settle: an arr's
one recycle bin (a delete on a second drive copies into the first's — warn,
not split), a missing mount never written into (add-mount's poison layer),
the format. Found on the way: Navidrome mounted `media/music` whatever
`MEDIA_DIR_MUSIC` said (Lidarr follows it) — fixed (8 Dec 2026): every kind is
a row of `lib/kinds.tsv` and every fragment names its folder by its setting, a
render step and check-registries holding them to it. *Built (9 Dec 2026),
to prove on the test box:* the kinds table and six new `MEDIA_DIR_*` settings; the
data drive's marker (`.mediastack-data`, `DATA_ROOT_ID`), which `up` checks in
place of the device name; `custom/libraries.ini` (`lib/ini.sh`), each folder
mounted into its kind's apps, wired into the arrs, Jellyfin and Navidrome,
let go only once no arr has titles there; the 5-minute check stopping what
writes under a drive gone; doctor's hardlink and move probe and pool checks;
the manifest and deletion watch over every folder
([the design](design-libraries.md)).
- **`add-pool`: a guided mergerfs pool** — *after step 12a.8 (the owner,
  8 Dec 2026), replacing "no mergerfs in the tooling"*. 12a.8 makes the stack
  pool-ready (the layout contract, doctor's pool checks, the live probe for
  hardlinks and moves, the template that writes the tree onto a new drive);
  `add-pool` sets one up as `add-mount` sets up a share: the current drive as
  the first member, more added, the fstab line with the settings doctor checks
  (`category.create=mfs`, `cache.files=partial`, a minimum free space), the
  mountpoint made immutable while nothing is mounted, the mount ordered before
  Docker, layouts and duplicates checked first, read-only, and nothing moved.
  `DATA_ROOT` moves to the pool as a root move (the apps' `/data` unchanged).
  Costs: a host package (mergerfs) in the footprint, ~150–250 lines and tests,
  a pool's own failure modes in doctor. SnapRAID for parity stays the
  household's (the README may say how).
- **More than one library folder per media type, across the board** — the
  arrs' root folders, Jellyfin's libraries, Kavita, Audiobookshelf and
  Navidrome each take several folders (e.g. movies on two drives). An import
  onto a different drive than the download is a copy, not a hardlink: accepted.
  To work out with it: the recycle bin (today one bin, refused per arr when its
  library is on another drive), the manifest and deletion auditing (every
  folder, not just `DATA_ROOT/media`), and doctor's space checks per drive.
  Not needed for the first migration (that household matches oldhost's single
  data root), so it comes after the MVP.
  *Nov 9 2026:* stays after the MVP — for a household with media on several folders or drives.

### Backups to other places — agreed (7 Dec 2026), details to follow
Today a restore point lives in `BACKUP_ROOT` alone (a NAS mount there is
encouraged), and media is never backed up. The direction: an automated
backup that copies configs (the restore points) or media — the user's
choice, each on its own — to one or more destinations, over the protocols a
household has (scp/ssh, rsync, NFS, SMB and the like), configured as code: the
destinations, what goes to each and when, in a file the user keeps, checked
like `.env`. Open, to settle in its design: encryption (wanted, Nov 2026, for
an off-site copy), retention at each destination, how a copy is proven
restorable, and how it relates to the selective media backups under Maybe.
Its file shares one format, parser and checker with the library folders'
(Storage layout) — decided there first.

**The engine itself, reworked** *(designed Nov 2026 for Matrix —
[design-matrix.md](design-matrix.md), section 10; for the whole stack; first
after the MVP, 11 Dec 2026)*. Today a restore point is the stack stopped, a
gzip tar of each service's folder, unencrypted, whole every time; excludes
hard-coded; nothing under `DATA_ROOT`. The design: **capture** by copying
first and stopping briefly — each folder rsynced into a root-only staging
mirror beside `CONFIG_ROOT` while it runs, then per service or shard a stop,
a final rsync of seconds, a start (shards and the VPN group together; the
whole stack never down at once); **storage** in restic — encrypted,
deduplicated, tagged by kind, the GFS knobs mapped to `restic forget`,
`restic check` beside the checksums, an off-site copy as a second repository
(this item's destinations); **keys** — the password in `local/`, a recovery
kit shown once and confirmed stored offline before the first backup, doctor
warning while unconfirmed; **per-service declarations** in each service's
folder — its data paths and whether each is backed up (whichever root it
sits in), excludes, a restore policy (`forward-only` for databases that
migrate one way: `rollback` refuses them, only `restore --disaster` with its
consequences printed), one-off items; **an update guard** — a dump before a
forward-only service's image changes, restored automatically only if the
migration failed and the service never served. Existing tar.gz points
imported once or read until they age out. Rejected: filesystem snapshots
(not on every host), app-native hot backups (one method per app). Why after
the MVP, not in it: it replaces a capture path the matrix and soak have
proven, and would put the MVP's validation back to the start. Open: backup
frequency defaults and the installer's questions; retention for deleted
uploads; the declarations' format (one with "Wire from each folder" below).

### End-user experience
- **VPN depth** — *done (step 8, 23 Nov 2026)*: a folder per provider,
  WireGuard and OpenVPN, server categories, regions, cities and hostnames
  asked per provider, port forwarding where the provider has it
  ([design-vpn.md](design-vpn.md)). Open: every provider but NordVPN is
  untested (best effort, on users' reports); an install without a VPN
  at all: built 24 Dec 2026 (`VPN=off`, above).
- **Password reset by email** — *shipped (Oct 2026)*. The
  `mediastack-recovery` flow (blueprint): identify by username or email (an
  unknown one gets the same answer), a 30-minute single-use link in
  mediastack's own template (no inline logo: Gmail showed authentik's as a
  broken image plus a file), a new password, the login throttle cleared, signed
  in; a deactivated account stays deactivated. `wire authentik` links it from
  the sign-in page and the brand only while the email settings have passed
  `email test` (`email test` and `configure` update it at once; doctor fails a
  link without working email); a recovery flow set in authentik's UI is left
  alone. `reset-password` stays the way back without email. Still open: the
  email's look follows the branding kit below (a logo needs a public address —
  the portal is LAN-only, so a linked image would not load in Gmail either);
  the "check your inbox" page is a dead end — it wants a link back to the
  sign-in page. *Tabled (Oct 2026).* Checked in authentik's source: the
  page's text is fixed, but every flow page renders the footer links
  (`login/base_full.html`), so the minimal fix is one footer link back to
  the sign-in page; a deeper look at the flow stays open.
- **Invitations by email** — *shipped (Oct 2026)*: `invite --email <address>`
  has authentik send the sign-up link (its send endpoint, mediastack's
  template; the request names the portal so the link is the portal's, not the
  script's 127.0.0.1). Its subject is authentik's own. Possible later: pre-fill
  the address on the sign-up page (the invitation's fixed data).
- **The household's own look** — *done (step 9, 24 Nov 2026)*: the branding
  kit (files in `custom/branding/`, the words in `.env`, the `brand` verb)
  reaches the portal and its emails, the notification cards and each app as
  far as it allows; a value changed in an app's own settings is left alone.
  What the kit could not reach is listed in step 9; the built-in how-to page
  in the same look is step 12.
- Web panel polishing.
- Script polishing for the end user (clearer prompts, output, ergonomics).
  - *`up`/`down` output is truncated on short terminals.*
    Compose's interactive progress view draws only as many rows as fit the
    terminal and folds the rest into "… N more", so a 29-container stack can
    hide services. Preferred fix: keep Compose's live view as progress, then
    print our own complete one-line-per-service result at the end (fits with
    a verdict-based wait, so the list shows health, not just "Started").
    Rejected: `--progress plain` — complete, but ~4 lines per container.
- Extend `--dry-run` / what-if to `enable`/`disable`/`vpn-apply`. (`update`,
  `wire` and `trash-sync` have it; `wire --verify` adds a non-zero exit on
  drift for scripts and cron.)
- **Richer notification layout** — *done (step 9, 24 Nov 2026)*: every
  message a card in its type's colour, Seerr's events with the title's
  poster — the household's look, above.
- **A self-hosted endpoint for the `ops` stream** *(tabled, Oct 2026 —
  kept here so it isn't lost)*. Likely not mediastack's to host: it may
  belong to a separate communications stack (Nextcloud, Matrix, Element),
  with Apprise pointing at it. Note too that an endpoint on the same box
  goes down with the alerts it should carry; Discord stays meanwhile.
  Moving Apprise outside the VPN settled where notifications leave from, not
  what they say: release names, titles and household activity sit on the
  notification service either way. An endpoint the household hosts (ntfy,
  Gotify or Matrix) keeps `ops` at home; `users` can stay on Discord ("a new
  film is available" says little). Less detail per message ("1 film
  imported") is the other lever, and fits the richer layout above.
- **A Jellyfin sign-in takes ~8–12 s** *(parked, Oct 2026)*. Since
  the LDAP binds went direct (Security & access), every bind runs authentik's
  sign-in, ~3.5 s each, and a sign-in makes three (measured Oct 13: 11.7 s):
  the search account, the person, then the search account again — Jellyfin's
  LDAP plugin reconnects to check the admin filter. The two searches take
  0.25–0.5 s. Passwords are PBKDF2-SHA256 at 1,000,000 iterations; lowering
  that is off the table (safety). Candidate lever: the search account binds
  with an app password (the LDAP flow's password stage already has the token
  backend) and keeps no usable password, so two of the three binds skip the
  hash — if the hash, not the flow's round trips, is where the time goes.
  Where a bind's ~3.3 s goes (measured Oct 13): the flow's first GET ~1.5 s,
  the password POST ~1.06 s (one PBKDF2 hash alone: 0.97 s on 4 CPUs), the
  last GET ~0.3 s (the throttle and the login), the outpost's own checks
  ~0.3 s. In the first GET, planning takes 0.1 s (plan from cache, the
  throttle marker 70 ms) and then the server logs nothing for 1.35 s even
  at debug level — below what authentik logs (a new session and its plan
  being saved, or the server process); finding it needs a profiler inside
  authentik. Parked: the token lever saves ~2 s for one more moving part
  (wire keeps the search account's token; a one-time change on existing
  installs), and Jellyfin keeps its session, so people sign in rarely. The
  server's request log is JSON: `event` is the path, with `method` and
  `runtime` beside it.
  *Nov 9 2026:* tabled — explore later.

### Media monitoring
Answering "what happened to X?" after the fact: the nightly media manifest
(docs/disaster-recovery.md), the arr recycle bin and deletion attribution are
all built; what each still leaves open is noted below.
- *Checksums — built (14 Dec 2026): `manifest checksums`, its own timer
  (`CHECKSUM_SCHEDULE`, 00:30), sha256 kept by device and inode in
  `BACKUP_ROOT/manifest/sums.tsv`, a 30-day cycle (`CHECKSUM_CYCLE_DAYS`) of at
  most 3 h a night (`CHECKSUM_MAX_HOURS`), network shares read unless left out
  (`CHECKSUM_SKIP`); docs/disaster-recovery.md. Kept off a disk under
  SMART's long test (`smart_testing_under`, 15 Dec 2026).* Agreed (6 Dec 2026), before the MVP rollout (step 13). The
  manifest records size, time and inode, so a file whose contents change
  while those stay the same (bitrot, a failing disk, a bad copy) is
  invisible until it is played. Hashing a whole library every night is too
  slow (terabytes), so: a file is hashed once when it arrives or its size or
  time changes, its hash kept by inode beside the manifest; each night
  re-reads a slice of the library (a share sized so the whole is read once
  a month, say), and a file whose contents no longer match while its size
  and time do is corruption — doctor FAILs naming it, ops hears, the fix
  is its copy from a backup or a fresh download. To decide when built: the
  hash (`sha256sum` everywhere, or a faster one installed), the monthly
  cycle against a disk's read load, and network mounts (read over the
  network once a month). Beside SMART's long self-test (design-host-health.md,
  section 4): two proofs — the disk reads every sector, the files are what
  they were — never reading the same disk in the same night window.
- *Arr recycle bin — built (Sept 2026).* On by default (existing installs too,
  with the warning), `RECYCLE_ENABLED` / `RECYCLE_ROOT` / `RECYCLE_DAYS`; set by
  `wire arr`, checked by doctor, its space watched nightly with the manifest
  (ops notified); mediastack never empties it. The manifest's loss report
  and its ops alert say when a lost file is still in the recycle bin, and
  where — matched by name, so the operator can move it back (15 Dec 2026).
- *Deletion attribution via auditd (opt-in) — built (phases 1–3).* The
  `audit` verb: `on` installs auditd (or joins one the host already runs,
  touching nothing of it) and loads the watch for the media root; `off`
  removes it (and auditd, if mediastack installed it); `status` and doctor
  check it with a live test delete; `report` reads the durable log, which an
  hourly timer copies out of auditd's rotating one (`BACKUP_ROOT/audit/`, kept
  `AUDIT_KEEP_DAYS`, gaps flagged and notified). Proven live on testhost (local
  disk, Sept 2026): operator and container deletes, a rename, a relative path,
  rules surviving a reboot; a container logs its own view of the path
  (`/data/media/x`), translated through that service's bind mounts. Earlier
  (oldhost's NFS mount): a `-F dir=` rule fires on an NFS client mount, and NFS
  refuses `renameat2` so callers retry with `renameat` — the rules keep
  successes only. Sees this host's syscalls only: NAS-side and other-host
  deletes are the manifest's to catch. The manifest's loss report, `manifest
  diff` and its ops alert name who removed each folder from the durable log
  (phase 3). Still open:
  - *Unproven live:* a watch loaded at boot onto an NFS automount that is not
    yet mounted (reboot a host with an NFS media root; doctor's live check
    catches it either way); SMB (doctor warns); ARM and the other 64-bit
    architectures (the calls come from `ausyscall`, never proven on a real
    one); and the parser's hand-built cases — `log_format=RAW`, a nested
    `rm -r` (a folder inside the folder being removed) — until a real capture
    of each replaces its lines in `scripts/fixtures/audit-synthetic.raw`. Hex
    names, a rename over an existing file and `rm -r` naming files only
    relative to their open folder are proven live (`audit2.raw`).

### Portability
- **More DNS providers for Let's Encrypt** *(after the MVP, Nov 2026)*. Today
  certificates come only through Cloudflare's DNS (DNS-01): a domain hosted
  anywhere else has no automatic certificate (a certificate of your own is the
  way until then — docs/design-install.md). Traefik's ACME client speaks to
  many DNS providers; the question becomes "which DNS provider, and its API
  token", each provider's token checked at configure time like Cloudflare's.
- De-hardcode Debian; open up the OS assumptions.
- Podman support as an opt-in path (not the default — see the watchlist).
- Multi-arch / ARM as an explicit target.
- Rootless operation *(explore)* — folds together with the phase-2 sudo
  narrowing below into one "shrink the root surface" goal.
- **Forks** *(after the MVP, for consideration; raised 23 Dec 2026)* — almost
  nothing names this repo: `upgrade` and doctor's "an upgrade is available"
  follow the branch the checkout tracks (`@{u}`), so a fork installs and
  upgrades from itself today. No repo setting: the git remote is the setting,
  and a second copy in `.env` would drift from it. What is left:
  - the fallback poster for notifications (`NOTIFY_NO_POSTER`,
    lib/notify.sh) is a raw.githubusercontent.com URL on this repo's
    `stable` — a `.env` key, this URL its default;
  - a "Forking" section in the docs: clone the fork, upgrades follow its
    branch; an install moving to a fork (`git remote set-url origin URL`,
    `git fetch origin`, `git branch -u origin/stable`); what a fork changes
    (the README's clone line, the poster, the report schema's `$id` if it
    changes the report, `scripts/promote.sh`'s branch names if it does not
    keep `stable`/`unstable`);
  - a test that fails on a link to this repo outside the docs, so none
    creeps back in.
  The risk to write down: upgrade only fast-forwards, so a fork that
  rewrites a branch its users follow (a rebase, a squash) leaves every
  install on it refusing with "diverged history" — a fork only ever adds
  commits to those branches.

### Maybe
- **Backup and update buttons back in the panel** *(28 Dec 2026, the
  owner's: non-critical, reconsider later)* — both were taken out of the
  panel because their restore point stops every service, the panel
  included, so the page loses its job (found on the test box: the backup
  finished, the page said "Still running" for good). Options weighed: the
  panel rebuilt from code rather than backed up (never stopped, never
  archived — everything in its folder is regenerated, and its host key has
  to be made again on a new host anyway); stack-stopping actions run as
  host units, their output followed from the run record (a `runs follow`
  verb and button); a live copy of its folder (tar's "file changed"
  exception and atomic entity writes — judged clunky). The same applies to
  "Apply / reconcile" when it recreates the panel itself.
- **Kavita's and Audiobookshelf's grants by script** *(24 Dec 2026, the
  owner's: a good idea, not now)* — the library access design leaves them
  in those apps. Kavita can do it two ways: its admin API sets a person's
  libraries (the endpoint to confirm), or its OIDC sync reads
  `library-<Name>` roles from the portal at each login (but then its own
  Users screen can't edit access, so hand grants end). Revisit once the
  design is built for Jellyfin and Navidrome.
- **`access library <name> add|remove <user>`** *(24 Dec 2026)* — a verb
  that edits `custom/libraries.ini` and runs `wire`, so nobody opens an
  editor to add a person to a library. The file stays the truth.
- **A beta tier for services** *(17 Dec 2026; if the project grows)* —
  services offered but not yet proven: a marker in the service's folder,
  offered only behind an opt-in and labelled, their own matrix pass that does
  not hold a promote. Until then a service is either shipped or a draft
  (`drafts/`, which nothing in the stack reads).
- **Selective media backups** *(6 Dec 2026, from a review; after the MVP)* —
  the media itself is the household's to back up today (README). A library
  at a time to a destination of its own (restic: incremental, checksummed,
  a file restored alone), the rare or irreplaceable first; a destination
  missing or a run failed tells ops. Builds on the checksum manifests
  (Media monitoring): they say what changed, this keeps a copy.
- **The hub's own logins** *(6 Dec 2026; not critical)* — the hub runs
  locked (its configuration is a file mediastack writes; its API stores,
  shows and changes none), so anything that reaches it can send and nothing
  more. Its API can also require a login (`APPRISE_AUTH_REQUIRED`): an
  admin for mediastack, a send-only login per sender — closing "who may
  send" too (today every container that reaches it can post). The cost:
  every sender proven to take a login (each arr's Apprise entry, Prowlarr,
  Seerr's webhook header, Cleanuparr, authentik's webhook, LazyLibrarian and
  Bazarr through `apprise://user:pass@…`), one more secret for
  `rotate-secrets` to carry to all of them — and Audiobookshelf cannot: its
  stateless send would need the admin's password. Revisit with that answer.
- **Jellyfin's "new in the library" to the household** *(6 Dec 2026)* — it
  needs its Webhook plugin (mediastack installs none it does not own), and
  a season imported is a message per episode unless batched. Seerr already
  tells people what they asked for arrived; revisit if the household wants
  everything new.
- Transcodes on tmpfs *(look at later, Oct 2026)* — RAM-backed scratch suits
  segments written once, read once and deleted, but after a reboot the
  tmpfs is empty: Docker restarts Jellyfin before `up` re-creates
  `TRANSCODE_ROOT/jellyfin` with its owner, so transcoding breaks until `up`
  (not yet proven live). Needs the folders made at boot before the
  containers start (or the mount's uid/gid options) before the wizard
  suggests it again; the hint was taken out of configure.
- *Settled (30 Dec 2026): JellySearch retired (docs/watchlist.md) —* JellySearch
  + Meilisearch as one shard: Meilisearch is now the search feature alone,
  Jellyfin's Meilisearch plugin its one user.
- *Superseded (7 Dec 2026) by step 12a's error pages, on Traefik's file
  routes:* a route stays when its app stops, so the error middleware turns
  its 502/503/504 into a page in the household's look (keeping the code),
  with what is happening from a state file the update, backup, restore and
  `up` write ("Jellyfin is updating — started 3:02"); a catch-all for an
  unknown name (404). Not 401 (it would break the dashboard's browser
  password prompt), not API routes (`-api`, Navidrome's `/rest`), not an
  app's own 404. Traefik only; with an Internet-facing edge, no app named.
  **Maybe:** Traefik kept up through a backup's 20–40 s stop (the live
  `acme.json` copy below), so a page shows then too.
- Static pages through the proxy *(designed, parked Oct 2026 — too small to
  focus on before shipping)* — "updating / starting", "backup in progress"
  and "this page does not exist" instead of Traefik's bare 404. Today a
  stopped or unhealthy service and an unknown name look the same: the
  Docker provider drops the router of a stopped container and, by default,
  creates no server for an unhealthy one. Design:
  * an `edge-pages` container in the Traefik shard
    (`nginxinc/nginx-unprivileged`, generated byte-stable config) — nginx
    because the unavailable page must answer 503, not 200 (companion apps
    and monitors would read a 200 as up);
  * traefik_gen writes one low-priority file-provider router per known
    service host -> `/unavailable` (file routes survive a stopped
    container), plus a priority-1 `HostRegexp` catch-all -> 404 page;
    regenerated on enable, disable and host renames;
  * the script swaps `unavailable.html` for the state (updating, backup,
    starting); both pages reload themselves every 10 s;
  * pages are ungated and name the service — acceptable only while the edge
    is LAN-only; revisit before the Internet-facing edge;
  * backup keeps `traefik` + `edge-pages` running (`mediastack.backup.live`
    label, skipped by `stopped_run`; restore still stops everything);
    `acme.json` is copied hot, so the copy is parsed and re-copied once,
    failing loudly. Without this, the nightly backup is exactly when no
    page shows.

  Rejected: an always-on layer in front of Traefik for automatic takeover —
  only one thing can hold 80/443 and DNS points at one IP, so it moves the
  single point of failure down a layer and adds SNI passthrough, PROXY
  protocol for client IPs and a second cert export on every renewal, to
  cover windows of seconds (Traefik's own update, a crash). `down` shows no
  page by design: it frees 80/443. Still to verify live: whether a
  container in health state *starting* also loses its route.

### Security & access
- *Both items below merged (7 Dec 2026) into step 12a's "ops told of changes
  made in the apps" — every app mediastack manages, its admin settings
  above all; informational, never undone.*
- **A permission changed in Seerr tells ops** *(found live 24 Nov 2026;
  done 7 Dec 2026, step 12a.1 — lib/inapp.sh: every app's account rights,
  Seerr, Jellyfin, Kavita, Audiobookshelf and Navidrome, each people-sync run
  and nightly)*. The design, as built: Seerr has no event for it — its notifications are
  requests and issues only (`Notification` in Seerr's
  `server/lib/notifications/index.ts`) — so turning on *Manage Requests* for
  someone in its screens reaches nobody. people-sync (every 15 minutes) does
  not read Seerr today; it would read Seerr's users too, keep each user's
  permission bits in local/state and send ops a **warning** when they change — who, which permissions were
  added or taken, that it was done in Seerr. Mind: the first run records
  without telling; a user Seerr makes at first sign-in is new, not a change;
  `access` changes mediastack makes itself are said by `access` already.
  Jellyfin, Kavita, Audiobookshelf and Navidrome likewise, each where its
  own events do not tell (check each first).
- **A hand edit in authentik's screens tells ops** *(agreed 18 Nov 2026;
  done 7 Dec 2026, step 12a.1 — the portal blueprint's rule
  `mediastack-inapp-change`; mediastack's own calls are told apart by their
  `mediastack/` agent, which answered the spike below)*. The design, as built: authentik re-applies the portal's blueprint only when its
  file changes (2026.8: `check_blueprint_v1_file` compares
  `last_applied_hash`), and `wire authentik` only when mediastack's version
  is newer — so a change made by hand to anything the blueprint owns stays,
  unreported. That is the owner's call, never undone: an authentik event
  rule (like the Jellyfin lockout alert) on `model_updated`/`model_deleted`
  of the blueprint's objects sends ops a **warning** — who changed what,
  that mediastack keeps it, that a mediastack update touching that object
  may set it back; a group changed by hand also says it ended nobody's
  session. Spike first: whether authentik's events tell `wire`'s token
  calls (akadmin's token) from someone using the screens; if not, `wire`
  records its own run windows and the warning skips them.
- **Jellyfin's media bytes need a token at the edge** *(found 15 Dec 2026, on
  the test box; built 16 Dec 2026: the stream guard,
  `services/traefik/guard.sh`)*. Jellyfin serves `/Videos/<id>/stream`,
  `/Audio/<id>/…` and `/Items/<id>/Download` to anyone with an item's ID, no
  sign-in (its own known issue, #1501 and #5415; an ID is a hash of the file's
  path, so it can be guessed; the same unauthenticated path has carried its
  ffmpeg injection bugs). Built: Traefik's `jellyfin-media` router takes those
  paths in any case, and every route under them, past `jellyfin-guard`
  (forwardAuth) to `traefik-guard`, a read-only nginx in Traefik's shard with
  the cache kit's token rules (api_key/ApiKey, X-Emby-Token, the MediaBrowser
  header in Authorization or X-Emby-Authorization), asking `/System/Info`,
  the answer kept a minute per token; nothing logged; down, it refuses. On by
  default (`JELLYFIN_STREAM_GUARD`, schema 69); doctor proves an item nobody
  has refused without a token (401, before Jellyfin), in lower case too, and
  let through with the stack's key. Considered and set aside: closing the
  paths (no remote playback at all); a token merely present (`api_key=x`
  passes — Jellyfin never checks it there); a Jellyfin plugin (none does
  this; ours would be a C# plugin per Jellyfin major); ForwardAuth straight
  at Jellyfin (a token in the address never reaches it, nothing cached).
  Proven live 16 Dec 2026 on the test box (13-upstream, the guard on): Firefox
  and Chrome (direct play, transcoding at several qualities, seeking — the
  HLS segments Jellyfin's own code worried about included), the Android app
  2.7.3 (direct play, transcoding, an offline download) and Android's browser
  — the access log's refusals were doctor's two probes alone. Its first start
  failed (its cache under a root-owned tmpfs: fixed the same night; doctor
  said every stream refused, never one leaked). Not tested, for want of the
  devices: TV apps, Chromecast, Kodi — the household's own, at the migration
  rehearsal; anyone else's has the off switch, and doctor's failure while it
  is off.
- **A token in CrowdSec's access log** *(found 16 Dec 2026, a note)*. Traefik
  writes every refused request (4xx) to the file CrowdSec reads, its address
  whole: an app's `api_key` on a request refused for another reason (a 404, a
  416) is written down working. Traefik cannot strip a query from its log.
  The file sits in two root-only folders, is rotated within days and is never
  in a restore point: root alone reads it, who reads everything anyway.
  Kept as it is unless CrowdSec's parsers can do with the path alone.
- **Traefik without the Docker socket** *(recommended, Oct 2026; built 7 Dec
  2026, step 12a.2: routes from files — the socket proxy, its network and the
  Docker provider gone)*. *Status before it:* the socket left Traefik on 28 Nov 2026 (step 11,
  H1: `traefik-socket`, a read-only proxy) — the hole below stays, since the
  proxy must pass inspects. Approved: routes from files, the proxy, its
  network and the Docker provider gone; nothing else reads them (checked 7
  Dec 2026: only the tests). The generator takes every rendered `traefik.*`
  label (the fragments', the overlay's, the drop-ins'). Found on the way: a
  route change no longer recreates gluetun (a VPN'd app's routes are labels
  on it today, so a rename bounces the tunnel). The text below is from Oct
  2026, when Traefik mounted the socket itself. Traefik
  mounts `/var/run/docker.sock:ro` to read routes from labels; `:ro` covers
  the socket file, not the API, so Traefik holds the whole Docker API — root
  on the host — and it is the one container the Internet reaches.
  * *A socket proxy* (the usual answer: a filtered API allowing list,
    inspect, events) narrows it but leaves a hole: Traefik's Docker provider
    *inspects* containers, and an inspect returns every container's
    environment — most of the stack's secrets. Root becomes "every secret in
    `.env`", plus one more container to keep.
  * *The recommendation: no socket at all.* Traefik's file provider is
    already on (`/dynamic`); mediastack already renders every label
    (`RENDERED_JSON`, drop-ins included) and knows every address (`svc_addr`,
    `gluetun:<port>` for VPN'd services). A generator turns the `traefik.*`
    labels into route files on every `up`/`enable`/`disable`/VPN toggle — as
    the VPN overlay is regenerated today — and the Docker provider and the
    mount go. A Traefik compromise then reaches Traefik only.
  * Costs: the generator (~100-150 lines + tests; label semantics translated
    exactly, the gate middleware included); a stopped service's route stays
    and answers 502 instead of vanishing; a route only appears through
    mediastack (no labels added by hand at runtime).
- **Edge protection: CrowdSec** *(after the MVP, Nov 2026; an optional
  service in step 12a, 7 Dec 2026; built 8 Dec 2026 — step 12a.7 says what
  changed from the text below: refusals only in the log, Jellyfin's and
  authentik's logs not read, the tunnel trusted from its fixed address)*. `enable crowdsec` shows every warning
  before its y/n — what it shares and the local-only switch, locking
  yourself out (the household's addresses allowlisted), that its worth
  depends on how the stack is reached — and asks how: straight from the
  Internet (the address trusted), through Cloudflare's tunnel (Cloudflare's
  client-address header trusted from Cloudflare's addresses alone), or the
  LAN only (warned it does little). Its Traefik plugin shipped locally, not
  fetched from plugins.traefik.io at each start; the captcha only with an
  hCaptcha or Turnstile key, bans otherwise. Traefik only. Nothing today
  looks at addresses: the Jellyfin throttle is per person (every LDAP bind
  reaches authentik from Traefik's address), so a guesser spreading over many
  names, scanners probing every app and known-bad addresses go unseen. Only
  Traefik knows the real client. CrowdSec as one container reading Traefik's
  access log plus Jellyfin's and authentik's (community collections:
  LePresidente/jellyfin, firix/authentik), its decisions enforced in Traefik by
  its plugin (maxlerebourg/crowdsec-bouncer-traefik-plugin — not the
  deprecated forward-auth bouncer) on every route; a ban told to ops through
  the hub, like the Jellyfin lockout. Captcha rather than a ban for password
  guessing (a person mistyping solves it); a ban for exploit probes.
  * *Sharing (the owner's call, 17 Nov 2026: acceptable here).* The community
    blocklist needs the install to share its own signals — one cannot be had
    without the other. A signal is the scenario's name, hash and version, the
    time, the install's random machine id and the offending address (with its
    location); at login the list of enabled scenarios (so which apps run here
    shows) and the versions of CrowdSec's own parts. Logs never leave the
    host. Not enrolled in CrowdSec's console, and its "alert context" off — that
    is what would add attacked usernames and paths. The household's own
    addresses and the stack's network allowlisted, so no family member's
    address is ever reported. A switch for local-only (no sharing, no
    community list); privacy.md says all of it.
  * Costs: one more container and key; community parsers to pin and keep
    working through Jellyfin and authentik updates; it is only as good as the
    client address Traefik sees — behind a proxy or tunnel every visitor is
    the same few addresses and a ban hits everyone, so doctor checks it. GeoIP
    blocking (a MaxMind account; breaks for someone abroad) and CrowdSec's
    AppSec web firewall: later options on the same engine, not in the first
    build. A ban at the edge also covers what JellyfinSecurity's IP bans would
    (watchlist), for every app.
- **Books you bring yourself — the drop folder built, an intake worker a
  maybe** *(6 Dec 2026, from a review's "audiobook intake worker")*.
  Built: `wire` makes `data/intake/books` and sets it as LazyLibrarian's
  Alternate Directory, so its Import Books files what is dropped there (a
  move: its keep-originals switch also keeps every download's source, so it
  stays off). *To validate when there is media:* real audiobooks of each
  kind — a tagged M4B, a folder of MP3s, a badly named one — and ebooks,
  through the import; what LazyLibrarian cannot match shows what is still
  missing. *Built since (6 Dec 2026):* "your book is ready" — LazyLibrarian's
  entry `mediastack-users` tells the household when a book is filed.
  *Validated (6 Dec 2026) with a LibriVox audiobook* (The Canterville Ghost,
  MP3s in a folder named "Author - Title"): imported, filed, "Added to
  Library" on the household's stream — once a book source was on (a fresh
  LazyLibrarian has none: wire now turns OpenLibrary on). An author new to
  it is added without his books (`NEWAUTHOR_BOOKS`, off), and the import's
  own title search still found this one; turn it on only if real imports
  show books it cannot find that way. Still to see: a tagged M4B, a badly
  named folder, and ebooks.
  *The maybe, decided after:* a check of each file (ffprobe: a truncated
  download — not in LazyLibrarian's image, where the import gate runs, so it
  needs a home of its own), duplicates and alternate narrations (neither app
  tells editions apart), its audiobook folder pattern in Audiobookshelf's
  layout (Author/Series/NN - Title, if its tokens allow), and Audiobookshelf's
  match through its API once a book is filed, what it cannot match listed to
  ops as the review queue — the stack driving the apps it has, not another
  chain of tools (beets-audible, auto-m4b) or a matcher of its own.
- **Each importer sees only its own kinds** — *a maybe (8 Dec 2026, the
  owner's: after validation)*. Today Radarr, Sonarr, Lidarr, Bazarr and
  LazyLibrarian each see all of `DATA_ROOT`, so a compromised or misconfigured
  one could touch another kind's media. Separate mounts per folder would
  break hardlinks and moves (the kernel refuses them between mount points);
  instead, the one `/data` mount kept, with empty read-only placeholders over
  what an app should not see, generated from the kinds registry's writers
  (12a.8) and proven by doctor's probe. Worth little now: the arrs act only
  in their root folders, and the manifest, auditing, the recycle bin and the
  restore points already detect and recover. Costs: a mask per foreign folder
  per app, recreations when a kind or a folder is added, surprises for a root
  folder added by hand elsewhere. **Revisit when:** an app is ever seen
  touching another kind's files, or an importer is exposed more widely.
- **A verb to proxy something outside the stack** — *a maybe (9 Dec 2026,
  the owner's: consider later)*. Today a device or app on another host (a NAS
  page, a printer, a service on another box) is proxied by hand: a Traefik
  file in `custom/proxy.d/` ([docs/edge.md](edge.md)). A verb would ask the
  name, the address it is at, and who opens it, and write that file: its
  HTTPS name under the stack's domain, the portal gate at the level asked
  (the same four as `new-service`), CrowdSec and the error pages, its portal
  card; `doctor` checking the address answers. Small: the route and gate
  code exist, this only writes the file they read.
- **CI in parallel jobs** — *a maybe (8 Dec 2026, the owner's: no hurry,
  after validation)*. CI is one job running about 90 checks in a row, 10–20
  minutes on GitHub, and `promote` waits on all of it. Split into a few
  parallel jobs (lint and registries; the unit tests; render, snapshot and
  safety; the slow ones — answers, the speed budget, install), it would take
  about 5. Costs: each job repeats its setup (shellcheck's pinned version, the
  compose plugin), a failure is one page among several, and `promote` must
  wait for every job by name (it counts checks today). Worth measuring first:
  the slowest steps alone might be most of the time.
- **Egress census as a standing check** — *a maybe (6 Dec 2026), from a
  review's "outbound traffic monitoring"*. `scripts/audit-live.sh --census`
  is today a one-off audit read by a person (it found Navidrome's and
  Dispatcharr's catalogues phoning home, Dec 2026). Made continuous, each
  service would carry its expected destinations with a reason
  (`services/<svc>/egress.tsv`, the machine-checked version of
  docs/privacy.md), collected all day and judged nightly: a destination off
  its list a doctor FAIL and an ops notice. It would catch new phone-home
  after an image update, a compromised container calling out, and a
  service reaching the internet outside the VPN that should not.
  *Why only a maybe:* the lists are upkeep for every service, an upstream
  CDN change reads as a FAIL, and it is unclear what would be done with
  most findings — the risk is a FAIL nobody reads, which is worse than none.
  *The light version, if any:* no lists — the existing census run on the
  test box before and after a pinned image bump (versions from the repo),
  and the destinations new in the "after" run shown in the bump's review.
  Decide with the pins and Renovate, once there is a bump to judge.
- **Container DNS: no host search domain** — *decided (7 Oct 2026), shipped*.
  Docker copies the host's search domain into every container, so a bare
  sibling name looked up while that sibling is off the network falls through
  to the LAN resolver, and a wildcard record there (a `*.<domain>` front door
  is the common case) answers with a public address. Seen live twice: the
  LDAP outpost dialed Cloudflare for 4.5 minutes (1 Oct 2026), and the
  authentik server got a Cloudflare IPv6 address for its database while an
  update recreated it (6 Oct 2026). gluetun keeps the search line when it
  rewrites the nameserver, so the VPN group had it too. Every shipped service
  now runs with `dns_search: ["."]` (fragments, vpn_gen's off-VPN stanza,
  gluetun for the VPN group); test-render enforces it. The cost, accepted: a
  short LAN name typed into an app (an SMTP relay, a NAS) must be written in
  full or as an address.
- **Protect the unauthenticated UIs** — *done (Nov 2026)*: a tool with no
  login of its own (`mediastack.auth.ownlogin: "false"`, Apprise) is served
  only through the portal — without one its route is refused and its port
  binds 127.0.0.1; the panel has its own login. See "Wizarr mode" below for
  what stays open (ErsatzTV without the portal).
- **SSO: authentik** *(decided Sept 2026; built and proven live Sept 2026)* — reasoning and
  per-app evidence in [watchlist.md](watchlist.md#identity--sso). Build order:
  1. *Done:* shard support in the tooling (members, whole-shard verbs, CI rules).
  2. *Done:* `authentik.yml` — server, worker and its own PostgreSQL (pinned),
     secrets generated at the first `up` and refused if a database exists
     without them, the first admin created at first start (`credentials`),
     `portal.<domain>`, the API on 127.0.0.1 only. Upgrades walk its releases
     one at a time and never go back (`AUTHENTIK_RELEASES`; the release is
     recorded beside the database, so a restore point brings the right mark
     back). Backups are the existing cold restore points (the stack stops; a
     stopped PostgreSQL copies consistently). The account model is either/or,
     declared by `mediastack.conflicts`: `enable` refuses the second,
     `configure` asks which one, doctor fails both enabled.
  3. *Done:* the portal's setup as a blueprint (`services/authentik/blueprints/`,
     applied by the worker from a copy `up` keeps current): groups `media-users`
     and `admins`, sign-up by invitation only (username, password, name, email —
     all required) creating *internal* non-admin users in `media-users`, the
     portal's name (`PORTAL_TITLE`, asked by `configure`), a "Getting started"
     dashboard card. `wire authentik` sets the base URL; `invite` mints a
     single-use link (7 days; `--expires 1|7|30`). The LDAP outpost comes with
     Jellyfin (5).
  4. The gate. *Milestone 1 done:* `mediastack.auth: gate | native | open` on
     every web interface (CI: declared, and the gate middleware on exactly the
     gated routes); Traefik's `mediastack-gate` middleware asks authentik's
     built-in outpost when authentik runs and is a no-op without it; one
     domain-wide forward-auth provider ("Admin tools") lets `admins` through;
     `wire authentik` attaches it to the outpost (added, never replacing), puts
     akadmin in `admins` once, and keeps an admins-only dashboard card per gated
     tool. *Milestone 2 done:* every admin tool gated (the arrs, Prowlarr, Bazarr,
     the download clients, LazyLibrarian, Cleanuparr, WatchState, Pi-hole,
     Traefik's dashboard). With the portal on, their host ports listen on
     127.0.0.1 only (`MEDIASTACK_GATE_BIND`); an arr (and Prowlarr) then trusts the portal
     (`External`) — only once it is gated and unreachable by IP — and its `/api`
     skips the gate for companion apps (the API still demands its key;
     `mediastack.auth.bypass`). Disabling authentik restores and *verifies* each
     arr's own login before the ports reopen. Still their own login behind the
     gate (two logins): qBittorrent (its only bypass also opens its API),
     Pi-hole (one password for UI and API), and the rest until each is checked.
  5. Per app. *Done:* household cards (Media, for `media-users` and `admins`)
     for every `mediastack.user_facing` app; ErsatzTV behind the admin gate (its
     UI is for building channels; households watch through Jellyfin); Navidrome
     behind a *household* gate (`mediastack.auth.group: media-users` — its own
     forward-auth rule for its one address), told who the user is by the portal
     (`ExtAuth`, trusting only Traefik, which now has a fixed address on a fixed
     network range), with `/rest/` (music apps: a password each user sets once
     in Navidrome) and `/share/` past the gate — and every route past any gate
     strips the portal's headers, so no client can name itself a user. *Done
     (LDAP, part 1):* the LDAP outpost joins the shard (the server's release,
     moved in lockstep by `update --to`); the blueprint adds an LDAP provider
     (`dc=ldap,dc=mediastack`) whose binds run a flow with no MFA step,
     throttled per person on the Jellyfin path (their score at Traefik's
     address, floor -5 — authentik's own reputation policy summed every address
     and web sign-ins hid the guessing, fixed Oct 12 2026), open to `media-users`, `admins` and one
     search account (the only one with search rights); Traefik serves it as
     LDAPS on `ldap.<domain>` with the wildcard certificate, to the stack network
     only; `wire authentik` fetches the outpost's token. *Done (LDAP, part 2):*
     `wire jellyfin` installs the LDAP plugin and points it at
     `ldap.<domain>:443` (certificate checking on with production certificates),
     `media-users` or `admins` may sign in, created on first sign-in with every
     library; administrator rights follow `admins` for directory users; the
     stack's own Jellyfin admin stays a local account (the script's and the
     emergency login). Seerr follows Jellyfin (proven). *Done:*
     Audiobookshelf through OIDC — `wire audiobookshelf` does its first run
     (the stack's root account), sets up sign-in through the portal (created on
     first sign-in, never matched to an existing account: by username the root
     account was claimable at sign-up; a root already linked is unlinked
     loudly), keeps admin rights in step with `admins` (a guest stays a guest); the portal's address leads to Traefik inside the stack (an app's
     server talks to authentik there — production certificates required).
     *Done (Kavita, D4 part 2 — proven live):* `wire kavita` does its
     first run (the stack's own admin, with an email nobody can sign up with:
     Kavita always matches an existing account by email), sets up OIDC (one
     restart: it is set up at start-up), its login page straight to the portal
     (`?skipAutoLogin=true` for the admin), every current library for new
     people (refreshed each run; existing people's access never changed —
     `doctor` lists gaps), admin rights synced by wire; its verified-email
     check off (authentik sends `email_verified: false`).
  6. *Done (E — proven live: history, reading and listening progress kept):*
     `link-account <portal-user>` — the
     operator picks each app's local account (never guessed), a plan shows the
     change and its admin effect, then: Jellyfin's login method becomes the LDAP
     plugin (it adopts an account by name only then — checked in its source);
     Kavita's email becomes the portal's (it links by email), its own password
     replaced; Audiobookshelf (no API to link) gets a fenced 10-minute
     username-matching window for the person's one sign-in, refused when any
     other unlinked account could be claimed. Navidrome (links by username at
     the household gate) needs only a rename — later.
  First milestone: the gate in front of the panel and Apprise.
- **One login for the remaining tools** — *done (step 6, 19 Nov 2026)*:
  each gated tool dropped its own login where its API stays protected
  ([design-logins.md](design-logins.md); Deluge a documented gap).
- **Wizarr mode: Apprise and the panel** — *reviewed and closed (Nov 2026)*.
  The panel has its own login (`frontdoor-install` sets it without the portal):
  LAN-reachable behind it, like the arrs. Apprise has none — anyone on the LAN
  could read its URLs (a webhook is a credential), change them or send — so a
  tool marked `mediastack.auth.ownlogin: "false"` is served only through the
  portal: without one, Traefik refuses its route (`mediastack-portal-only`)
  and its host port binds 127.0.0.1; `notify` covers what its UI did.
  ErsatzTV has no login either (only OIDC, if set up) and stays LAN-open
  without the portal — accepted and watched (30 Nov 2026;
  [watchlist.md](watchlist.md#ersatztvs-ui-without-the-portal-nov-2026)). WatchState's login is claimed by its
  first visitor (as Navidrome's admin was).
- **Access per tool** — *done (step 5, 18 Nov 2026)*: two tiers, `frontend`
  and `admin`, each service's default a label (`access tier`), grants per
  person outside their tier (`access grant|revoke`, groups `app-<svc>`), an
  authentik application per gated app ([design-access.md](design-access.md)).
- **LDAP app passwords** *(built, Nov 2026 — plan step 5: the switch
  `LDAP_APP_PASSWORDS`, off by default)*: authentik lets a user bind with a
  per-device app password (a TV gets its own, revocable without changing the
  main password). Breaks "one password for everything", so an option, not a
  default.
  *Nov 9 2026: wanted, to verify first* (plan step 5): one account, extra
  revocable passwords, one per device. LDAP binds run a flow whose password stage
  can accept app passwords (users report binding with a token). To prove on
  authentik 2026.8 before designing further: ordinary users can create them,
  a direct bind accepts one, revoking stops the next bind. Then a switch
  (`LDAP_APP_PASSWORDS`).
  *Proven 15 Nov 2026* (all three, plus: a day's limit raised to a year by a
  group attribute; a signed-in Jellyfin device survives the deletion; the
  portal's **website** accepts an app password too — closed regardless of
  the switch). Decisions and build: [design-access.md](design-access.md).
- **Email for authentik** — *SMTP shipped (Oct 2026)*: the portal sends
  through any SMTP server (`configure`, `email test`, docs/email.md). What
  email is for stays the standard: (1) a user resets their own forgotten
  password — see End-user experience; (2) `invite` can e-mail the link;
  (3) authentik's own update notices reach its admins. Nothing else (no
  marketing, no digests). Still to build: (1)–(3). **Follow-up:** Kavita's
  verified-email check (wire keeps it off) can come on now that a portal
  email is unique and only an admin changes it (Oct 2026) — it needs a scope
  mapping of mediastack's own asserting `email_verified`, the same one ROMM
  needs (authentik's default sends false).
- **Credential coverage** *(done, 14 Nov 2026 — plan step 4; Wizarr's admin and
  its API key stay its own UI's, Navidrome's music-app logins an upstream gap)*: every login the
  stack stores rotates with `set-credentials` (arr, qBittorrent, Jellyfin admin,
  Pi-hole, Traefik dashboard, Audiobookshelf root, Kavita's admin, the portal's
  akadmin), and a locked-out portal user comes back with `reset-password`. Still
  to do: (1) service secrets, each with its own mechanism: the LDAP search account's
  password and the OIDC client secrets, Audiobookshelf's and Kavita's (regenerate → blueprint →
  wire), the LDAP outpost token, authentik's API token and database password,
  the Meilisearch key, the arr/Seerr/Wizarr/cleanuparr API keys (each app, then
  everything that stores it); (2) Wizarr mode's `reset-password` through Jellyfin's API (today it
  points at Jellyfin's dashboard); (3) Wizarr's admin (no API found yet — UI
  only); (4) Navidrome's per-user Subsonic password, reset by the admin.
  *Nov 9 2026: in the MVP* (plan step 4). *13 Nov 2026:* `rotate-secrets`,
  no arguments — every machine secret at once ([design-rotate.md](design-rotate.md));
  the stack's own logins stay with `set-credentials`. *14 Nov 2026: built and
  proven on a clean install* — (1) done (Wizarr's API key excepted: made in
  its UI only), (2) built (`reset-password` with Wizarr — since 14 Nov 2026
  Wizarr's own single-use reset link, see below), Navidrome's admin through
  `set-credentials navidrome`.
  Navidrome's music-app logins stay an upstream gap (watchlist).
  *Built (14 Nov 2026): the web panel's admin is one of the stack's own
  logins* — the stack's username, generated, unified or typed with
  `STACK_LOGINS`, shown by `credentials`, changed with `set-credentials
  panel` (also in `all`); configure offers the panel right before the logins,
  `frontdoor-install` records the login when missing and asks nothing (an
  answers-file install in Wizarr or no-account mode no longer stops for it);
  the config's argon2id hash is kept while it still matches; doctor fails
  when the installed admin is not `.env`'s. `--set-password` and the
  portal-mode generated fallback are gone. An install from before records a
  new panel login at its next `up` and keeps the old one until
  `frontdoor-install` writes it (doctor says so) — accepted: no install
  outside the test boxes predates it. Still to prove live on the test box.
  *Decided and built (14 Nov 2026):* with Wizarr, `reset-password` prints
  Wizarr's own reset link (`POST /api/users/<id>/reset-password`: single-use,
  24 hours, a newer link voids the last; the person sets their own password,
  so no one else sees it) in place of the temporary password. Proven live on
  a Wizarr-invited user before building (both links, the new password taken,
  the old refused, the used link refused). Wizarr has no mailer, so the link
  is passed on by hand — email for it waits on upstream
  ([watchlist.md](watchlist.md#email-from-wizarr)). Proven live too: a
  Jellyfin user made outside Wizarr gets a link (its user list imports them).
- **A Jellyfin lockout tells ops** — *shipped (Oct 2026)*. The throttle,
  refusing a right password after too many wrong ones, raises
  `mediastack_jellyfin_lockout` (once per person per 6 hours); a notification
  rule matches it (an expression policy — the event matcher chooses only
  authentik's own actions) and posts it through the hub to `ops`, shaped as
  the hub's message. The transport is wire's (`wire_authentik_alerts`,
  via `hub_notify_url`): it follows the hub's VPN move, and without a hub the
  rule sends nothing.
- **The panel signs people in through the portal** — *shipped (Oct 2026)*.
  One sign-in: while the portal runs, OliveTin trusts the gate's identity
  headers (`X-authentik-username`, `X-authentik-groups`, split on authentik's
  `|`), and the `admins` list decides. That is safe because Traefik's
  forwardAuth deletes any copy of those headers a caller sent before adding
  authentik's, and the panel sits on its own network (`mediastack-panel`) that
  only the edge joins — the reason a header was first rejected (every stack
  container reached the panel) no longer holds. A signed token was tried first
  and dropped (proven live): authentik's proxy providers clear their signing
  key on every save, so the gate's token is HS256 with an internal secret and
  its keys endpoint publishes nothing to verify against. The local admin
  stays — the only login without the portal. `frontdoor-install` writes it and
  restarts the panel when its config changed (auth settings load at start);
  `wire panel` says when the installed panel does not sign in through the
  portal yet. Held by the `panelauth` safety rule (headers only with the
  portal; nothing but the panel and the edge on its network).
- **LDAP bind cache** — *closed (Oct 12 2026): `bind_mode: direct`*. The
  outpost's cached binds answered a remembered username + password without
  running authentik's sign-in, so they bypassed the Jellyfin throttle: with
  `t2` at the -5 floor, its correct password still got in until the outpost
  was restarted (proven live), meaning a correct guess would too while its
  owner had a recent Jellyfin sign-in. The same cache kept a changed password
  (proven Sept 2026) or a deactivated person working for the session's life.
  Direct binds run the real sign-in each time; Jellyfin binds only at sign-in,
  so the cost is a slower sign-in, not playback. Searches went direct the same
  day (a cached directory hid a new sign-up for up to 5 minutes).
- Post-migration hardening: move the panel off LAN-open once SSO lands; phase-2
  sudo narrowing (read-only verbs drop root); staging→production certs once a box
  stops being a test box.
- Secrets handling *(explore)* — Docker secrets or an external store instead of
  plaintext `.env`.

- **Metadata through the VPN** *(after MVP, Oct 2026 — approach chosen)*.
  Jellyfin and Seerr fetch metadata and artwork from the home address
  (docs/privacy.md): what is in the library, not how it got there, but still a
  flow to TMDB and the rest. No self-hosted "metadata server" exists to put in
  between (looked for: TMDB proxies only move the requests to whoever hosts
  them).
  * *Chosen: gluetun's built-in HTTP proxy* (`HTTPPROXY=on`, with a user and
    password), Jellyfin pointed at it with the standard `HTTPS_PROXY` /
    `NO_PROXY` variables (.NET honours them), Seerr through its own proxy
    setting. Serving stays off the VPN; only their outbound lookups ride it.
  * Costs: metadata fails while the tunnel is down (playback does not); the
    `NO_PROXY` list must hold every internal address they call (WatchState,
    the portal) — wrong, it breaks quietly, so doctor checks it; VPN exits are
    rate-limited or challenged by some image hosts more often.
  * *Alternative on record:* the arrs write `.nfo` files and artwork beside
    the media (their Kodi/Emby metadata), Jellyfin reads them with its
    internet fetchers off. Thinner metadata (cast and people), nothing for
    media no arr manages. Jellyfin itself never writes beside the media (it
    is read-only to it: docs/design-libraries.md, section 1), so nothing
    competes for those files.
  * Not chosen: Jellyfin inside gluetun's namespace — playback would then die
    with the tunnel, and a leak-test stop would take streaming down.
  *Nov 9 2026:* the design stands, as a user switch (`METADATA_VIA_VPN=on|off`, configure and the answers file; doctor checks either way); after the MVP.
- **Network segmentation** *(after MVP, Oct 2026 — hardening, not a hole;
  a maybe, 7 Dec 2026)*. *Status:* the zones are done (step 11, H2: edge,
  frontend, backend, and links for authentik's database, search, live TV,
  the edge's pages, the panel, the hub, the import gate and CrowdSec; the
  socket proxy's link went with it, 7 Dec 2026), so what is left buys little. Two small wins, to check
  first: Seerr and WatchState join a whole zone to reach an app or two —
  Seerr's backend bridge reaches Apprise's login-less API, which may hand
  back the webhook URLs — narrow links instead; and Apprise reached only
  through its `notify` link. *Below, Oct–Nov 2026:* every container shared
  one network (`mediastack`), so a compromised one could reach every
  other's API. The easy part is done (Nov 2026): a data store
  with exactly one consumer sits on its own `internal` network with it alone —
  authentik's database (`mediastack-authentik-db`) and Meilisearch
  (`mediastack-search`); test-render pins both.
  The rest is a design job, because:
  * *the VPN group cannot be split* — every service in gluetun's namespace
    joins whatever networks gluetun joins, and gluetun must be on the network
    of every app that talks to an arr or a torrent client (Seerr, Jellyfin,
    Cleanuparr, Traefik, Apprise), so that zone stays nearly flat;
  * *Traefik is a hub* — it joins every network it routes to;
  * *addressing assumes one network* — wire's addresses (`svc_addr`), the
    address tests, Navidrome trusting Traefik's fixed address; every role
    edge would need a declared network, and existing installs recreate their
    networks (downtime).
  * What it buys: a compromised household app could no longer reach Apprise's
    API (no login), FlareSolverr or another app's database directly.
  *Chosen (Nov 9 2026), after the MVP:* networks generated from the wire
  roles — each service joins only the networks of the services it talks to;
  the VPN group stays one zone, because which services sit behind the VPN is
  each household's choice (moving all but the torrent client out was rejected
  for that reason). Later option: several tunnels (a gluetun per group, each
  with its leak test; counts against the provider's device limit). Rejected:
  host firewall rules in `DOCKER-USER` (fragile, outside the stack). A design
  doc — the who-talks-to-whom map from the roles — comes first.
- **Upgrades check who wrote the code** *(after the MVP, for consideration;
  raised 23 Dec 2026, with forks)* — `upgrade` runs, with sudo, whatever the
  checkout's remote serves, and nothing checks its author. Signed tags (or
  signed commits) on the branches users follow, and `upgrade` verifying the
  signature against a key the install trusts before it applies anything:
  where that key comes from, how it is rotated, and what a fork does with
  its own, to settle first.

### Project health
- **Optimization & project-health pass** — *under way as step 11* (the audit
  of mediastack itself: the H series, the assumptions drill, the install
  matrix). What step 11 leaves is filed there.
- **Doctor sees what the apps send the hub, not only the script's sends** —
  *done (Nov 2026)*. Three weeks of arr events answered 424 (a retired tag)
  had shown only as log noise. `doctor` reads the hub's own log for the past
  week (`hub_failed_sends`; Apprise logs the sender's address and the tags,
  checked live on apprise-api 2.1) and names each sender and tag: a
  container, the VPN group (its apps all send as gluetun — no finer than
  that), this host, or an address nothing holds now. A week, not "since the
  last run": doctor stays read-only, and a failure that keeps happening keeps
  showing. The record is only as long as Docker keeps the hub's log.
- **An ERR trap that names an unexpected stop** — *shipped (Oct 2026)*.
  `set -E` + `on_err` (lib/common.sh): an unguarded failure prints one line
  (exit code, file:line, caller chain, the command unexpanded) and the exit
  code is kept; silent under if/||/&&; only the main shell reports (where a
  failure ends the run), so a `$( )`, `( )` or pipeline part is named once,
  at its line in the caller, and a process substitution's failure (status
  unread) not at all; `die` never fires it. Not sent to notifications yet; the panel shows it as it
  shows any stderr. Pinned by scripts/test-errtrap.sh.
- **A scheduled run that dies tells `ops`** — *shipped (Oct 2026)*. Three
  nightly updates died before trash-sync with no alert (the wire-lock bug,
  fixed); nobody noticed for three nights. Every service unit mediastack
  ships (the scheduled ones, the panel's refresh, the boot guard) carries
  `OnFailure=mediastack-failure@%n.service`, which runs `unit-failed`: the
  unit, its result and exit status, and that run's last journal lines, to
  `ops` — however the run ended, the ERR trap's line included. Once per unit
  per 6 hours (the panel refreshes every 5 minutes). Pinned by the host
  snapshot, the `units` safety rule and scripts/test-notify.sh. Existing
  installs: `apply-timer`, `audit on` and `frontdoor-install` rewrite their
  units; `up` the boot guard's.
- **`upgrade` takes the maintenance lock** — *shipped (Oct 2026)*. A `git
  pull` landed mid-update: one nightly run mixed old and new code. `upgrade`
  now refuses at once while an update, backup or wire holds the lock, and
  holds it across its hand-over to the pulled script (pinned by
  scripts/test-upgrade.sh).
- **A `--dry-run` smoke test** — *built (Nov 2026), live on the test box, not
  CI*: `scripts/dryrun-live.sh` (docs/testing.md). In CI a dry run needs a
  fake Docker and fake app answers for every wire role — brittle, and it
  proves the fakes. Its write rules are pinned in CI
  (`scripts/test-dryrun-live.sh`). First live run: at the end of the
  small-checks batch; expect a few reads to tune into the rules.
- *Superseded 17 Dec 2026:* a first-class `migrate` that carried every app
  (stage, carry, rehearse, cutover, finish; a fresh Jellyfin with each
  person's history through its API, Seerr re-tied in its database, every
  torrent re-added). Weighed against what a general tool must meet (other
  images' folder layouts, other media paths, the same host, media on the old
  box's own disks), each step multiplied the cases, and each existed to avoid
  copying a folder. Instead: a clean build recommended; the stack's layout
  kept copyable (one folder per app, the media at the same paths, each app's
  user a setting) as a promise; the guide; and `migrate discover` / `check`,
  read-only, a verdict per app ([design-migrate.md](design-migrate.md)). The
  Jellyfin spike's findings (16 Dec) stay in the guide.
- **A data root on NFS: doctor says where ownership is fixed** (*agreed 17 Dec
  2026; built 20 Dec 2026 — doctor's permissions section,
  scripts/test-doctor-perms.sh; only folders closed to the media group are
  named: a root-owned one the group can write is fine*) — on an export that lets the
  client's root through (no root squash), `fix-perms` works from the host and
  a `sudo mv` there leaves root-owned titles; with root squash, `chown` from
  the host fails and the fix belongs on the NAS. Doctor tells which (a test
  file made and removed through `sudo`), names root-owned folders under the
  data root, and points the fix at the right side.
- **The test box and the canary on names of their own** (*agreed 17 Dec
  2026; one domain is enough — agreed 20 Dec 2026*) — each box under a
  subdomain of its own, never shared (the test box `test.<domain>`, the canary
  `canary.<domain>`, the household `media.<domain>`), so no pass can claim a
  household's name: the stack touches only its own configured names. What
  remains is the token's reach — a Cloudflare token is scoped to a whole zone,
  so the test box's could change any record in it — accepted for the owner's
  own boxes; a household's real zone with other live records would want a
  second domain. The test box keeps one wildcard certificate
  reused across passes (`TLS_SOURCE=own`: a request a pass meets Let's
  Encrypt's weekly limit), renewed by a small DNS-challenge script rather
  than by hand; the canary renews its own. The matrix never runs on the
  canary: it wipes the box every pass, and the canary's history is the
  point of it.
