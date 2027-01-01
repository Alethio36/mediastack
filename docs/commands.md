# Commands

Every command is `./mediastack.sh <command>`, run from the mediastack folder.
`./mediastack.sh help` lists them all; `./mediastack.sh help <command>` prints
that command's section of this page in the terminal.

A few things hold for all of them:

- **Wrong arguments are refused**, with the usage line — a command never
  guesses what you meant.
- **One change at a time.** A command that changes the stack — starts or
  stops it, or changes `.env` or an app's settings — waits up to two minutes
  while an update, a backup or another such command runs, then refuses and
  says so; the scheduled jobs wait their turn the same way. So does anything
  that changes people's accounts in the apps (`access`, `set-email`,
  `link-account`), since people-sync and `wire` change them too. Commands
  that only read (`status`, `logs`, `doctor`, `credentials`, `access list`,
  `manifest diff`, `audit report` …) run any time, as do the portal's
  one-off changes (`invite`, `reset-password`, `signout`). A command that
  needs the portal and finds it restarting (a backup stops and starts it)
  waits up to 90 seconds for it, saying so.
- **Every failure says its fix.** A command that stops tells you why and what
  to run next; `doctor` does the same for everything at once.
- **People come first.** A command that would restart, recreate or stop an
  app someone is using right now — watching in Jellyfin; with Traefik,
  listening in Navidrome or Audiobookshelf, reading in Kavita (used in the
  last 10 minutes) — names who and asks first; without a terminal (the
  panel) it does nothing and says so. `--now`, on any command, goes ahead
  anyway. Scheduled updates and backups wait instead (`UPDATE_DEFER_*` in
  `.env`).
- **Services** are named as `status` lists them: `jellyfin`, `radarr-4k`,
  `qbittorrent`. A service that is one of several containers (authentik and
  its database, say) is named by its main one.

Each section below starts with the command's usage line, as `help` prints it:
`[ ]` is optional, `|` separates choices, `<name>` is a value you give.

- **Setup:** [install](#install) · [configure](#configure) · [add-mount](#add-mount) · [upstream](#upstream)
- **Run:** [up](#up) · [down](#down) · [enable](#enable) · [disable](#disable) · [status](#status) · [logs](#logs)
- **Maintain:** [update](#update) · [system-updates](#system-updates) · [apply-timer](#apply-timer) · [backup](#backup) · [manifest](#manifest) · [recycle](#recycle) · [restore](#restore) · [rollback](#rollback) · [unhold](#unhold) · [upgrade](#upgrade)
- **Connect:** [wire](#wire) · [invite](#invite) · [credentials](#credentials) · [set-credentials](#set-credentials) · [rotate-secrets](#rotate-secrets) · [reset-password](#reset-password) · [signout](#signout) · [access](#access) · [set-email](#set-email) · [users](#users) · [email](#email) · [link-account](#link-account) · [notify](#notify) · [brand](#brand) · [traefik-setup](#traefik-setup) · [trash-sync](#trash-sync)
- **Check:** [support](#support) · [doctor](#doctor) · [report](#report) · [audit](#audit) · [crowdsec](#crowdsec) · [leak-test](#leak-test) · [vpn](#vpn) · [fix-perms](#fix-perms)
- **Other:** [help](#help) · [new-service](#new-service) · [frontdoor-install](#frontdoor-install) · [uninstall](#uninstall) · [menu](#menu)
- **Internal** (run by timers, the panel and system units — not by hand): [list](#list) · [vpn-apply](#vpn-apply) · [vpn-guard](#vpn-guard) · [vpn-watch](#vpn-watch) · [questionnaire](#questionnaire) · [host-identity](#host-identity) · [unit-failed](#unit-failed) · [activity](#activity) · [smart](#smart) · [frontdoor-refresh](#frontdoor-refresh) · [audit-extract](#audit-extract) · [people-sync](#people-sync)

## Setup

### install
`install [--answers FILE] [--domain D] [--services a,b] [--signin X]`

Run once, on a fresh box. It installs what the stack needs on the host
(Docker from Docker's own repository, jq, curl, git and a few small tools;
the leak test's `conntrack` and `tcpdump`), then goes straight on to
`configure` — the questions, then starting, connecting and checking
everything, step by step ("Step N of M").

Without a terminal (a script, a provisioning tool), sudo must not ask for a
password: run `sudo -v` first, or run it as root.

**Options** — the same as `configure`'s:
- `--answers FILE` — answers written ahead ([design-answers.md](design-answers.md)):
  `cp answers.example answers.env && chmod 600 answers.env`, fill in what you
  know, leave the rest blank to take the recommendation (`answers*.env` is
  git-ignored). Every problem in the file is listed before anything is asked
  or written; with no terminal, every answer it would ask must be in it.
  `START=yes|no` answers the closing "start now?".
- `--domain D` — your domain (the services' addresses become `<name>.D`).
- `--services a,b` — exactly these services (their dependencies come along).
- `--signin X` — how people sign in: `none`, `wizarr` or `authentik`.

**Examples**
```
./mediastack.sh install                               # asks what it needs
./mediastack.sh install --answers answers.env         # asks only what the file leaves out
./mediastack.sh install --services jellyfin,sonarr,radarr,prowlarr,qbittorrent --signin none
```

### configure
`configure [--answers FILE] [--domain D] [--services a,b] [--signin X]`

The setup questions: which services, how people sign in, your VPN, where
things live, the schedules. **Quick** (the default) asks only what has no
sensible default; **full** asks everything, each with its recommended answer.
Your current settings are the defaults, so re-running it changes only what
you change. Every question comes first and nothing is applied until they are
all answered, so Ctrl-C leaves the stack as it was. Moving a folder (config,
cache, backups) offers to move its contents, verified before the old copy
goes; the media folder is never moved by the script. Its last question is whether to start now: then it starts the
stack, connects the apps and checks the result. Options as `install`'s.

**Examples**
```
./mediastack.sh configure                             # change an answer, keep the rest
./mediastack.sh configure --answers answers.env       # apply a changed answers file
```

### add-mount
`add-mount [--answers FILE]`

A guided NFS or SMB mount on this host, for media on a NAS. It mounts the
share once on its own first; only then does it write the `fstab` line
(mounted when first used, so a slow NAS never blocks boot) and make the
empty mount folder untouchable, so if the share is ever missing the stack's
writes fail instead of quietly filling the local disk. If any step fails,
every step before it is undone: no `fstab` line, no stored login, no folder
it made. The share must already exist on the NAS. The client it needs
(`nfs-common`, `cifs-utils`) is installed if missing, and uninstall removes
it again once no mount of yours needs it. Removing a mount: README,
"Removing a mount".

`--answers FILE` runs it unattended, from `KEY=value` lines: `type` (`nfs`
or `cifs`), `remote` (`server:/export` or `//server/share`), `mountpoint`,
and for SMB `smb_user` and `smb_password`. The file must be yours alone
(`chmod 600`), as configure's is: it can hold the share's password.

**Examples**
```
./mediastack.sh add-mount
./mediastack.sh add-mount --answers ~/nas.answers
```

### migrate
`migrate discover --from HOST:PATH|PATH | check [--map OLD=NEW]... [--skip OLD]... [--path OLD=NEW]... [--fresh]`

A read-only check of a media stack you already run, before you keep any of
it. The stack recommends a clean build; when you would rather keep an app's
history, its config folder is copied in by hand
([migration-existing.md](migration-existing.md)) — this says, app by app,
whether that is a plain copy. Nothing is copied or changed, here or there.
Install and configure this stack first.

**Sub-commands**
- `migrate discover --from HOST:PATH` — reads the old stack: every container
  of the compose project in that folder (its image, version, folders,
  network, IDs). `HOST` is the old box over SSH, signed in with a key: once,
  `ssh HOST` by hand (this host learns its fingerprint — check it), then
  `ssh-copy-id HOST` (`ssh-keygen -t ed25519` first if you have no key);
  `--from PATH` alone is a stack on this host. Reading containers needs root
  there: when its `sudo` wants a password, it is asked once at your terminal
  and goes to `sudo` over the connection — never on a command line, never
  saved. Its environment values (API keys, passwords), labels and commands
  are left behind: only the IDs (`PUID`, `PGID`, `UMASK`) and time zone are
  kept, with the setting names. Writes `local/migrate/discover.json` (yours
  alone).
- `migrate check` — which old container is which app here, and for each:
  **copy its folder as it is**, or the steps first or after — another image
  (its folder may be laid out differently), its media at other paths (change
  them in the app after the copy), another user or group (match it in
  configure's UID map, or `fix-perms` after), not enabled here yet. It names
  each app's folder there and the version it ran (the image here must be that
  or newer). A container named as one of ours, or the one app its image is
  left to fit, is decided for you; a media folder already inside `DATA_ROOT`
  stays as it is. Anything else is named with the option that decides it:
  - `--map OLD=NEW` — old container `OLD` is app `NEW` (two Radarrs: which is the 4K one).
  - `--skip OLD` — leave it out.
  - `--path OLD=NEW` — a media folder of the old host is `NEW` here, inside `DATA_ROOT`.
  - `--fresh` — forget earlier choices; otherwise each run adds to them.

  A container whose app this stack does not ship is listed — add it as your
  own with `new-service`, or skip it. A folder at the same path on both hosts
  is taken to be the same folder (one NAS share mounted alike): if it is not,
  `--path` it.

**Examples**
```
./mediastack.sh migrate discover --from oldbox:/opt/mediastack
./mediastack.sh migrate check
./mediastack.sh migrate check --map radarr4k=radarr-4k --skip watchtower --path /mnt/tv=/srv/data/media/tv
```

## Run

### up
`up`

Starts everything enabled. Services behind the VPN start only after the leak
gate has proven gluetun's tunnel (no leak, the right exit address, DNS inside
the tunnel); a failed proof leaves them stopped. Applies whatever changed
since the last `up` — a moved VPN setting, a renamed address, a new
certificate — and finishes any pending one-time step (re-pointing the apps
that call a service you moved in or out of the VPN), retrying until it
succeeds. An app Docker started before this host had its resolver (at boot,
when the network comes up after Docker) is restarted, so it can resolve
names: Docker never hands a running container a new one. The boot guard does
the same at every boot, once the host's resolver is there and the app has
finished starting. `up` also places (or refreshes) a drop-in that holds
Docker's own start at boot until the host has a usable DNS server, so that
restart is only a backstop — at most 2 minutes, never failing Docker's start,
and never placed where it could not pass ([gluetun's README](../services/gluetun/README.md)).

**Examples**
```
./mediastack.sh up
```

### down
`down`

Stops the whole stack and pauses its scheduled jobs (updates, backups, the
media manifest, the leak checks, the boot guard) until the next `up`;
`doctor` says the stack is down on purpose. Configs and media are untouched.
To keep one VPN'd service stopped, `disable` it: a plain `docker stop` is
undone by the 5-minute leak check.

**Examples**
```
./mediastack.sh down
```

### enable
`enable <svc>`

Turns one service on: its dependencies come along, its questions are asked
(only the ones it needs — a service enabled again usually asks none, and
then it runs without a terminal too), it starts as `up` starts things, and
`wire` connects it and everything that uses it. An arr also gets its TRaSH
profiles. Whatever `disable` took out of other apps for it is put back as it
was.

**Examples**
```
./mediastack.sh enable lidarr
./mediastack.sh enable radarr-4k        # Seerr, Prowlarr and Cleanuparr get it back as they had it
```

### disable
`disable <svc> [--purge [--yes]]`

Turns one service off and removes its container. Refused while another
enabled service needs it — the message says which. Its config folder stays
(and stays in the backups). What other apps hold for it — Prowlarr's app for
an arr, Seerr's server, Cleanuparr's connection, Jellyfin's live TV tuner,
Prowlarr's FlareSolverr proxy — is saved, then taken out, and the rest of the
stack is rewired without it; `enable` puts it all back. The download client
`DOWNLOAD_CLIENT` names is cleared too (the next in priority order takes its
place) and named again on `enable`, unless you chose another since.

**Options**
- `--purge` — delete everything instead: those entries and their saves, its
  download-client entries, its portal group, its config folder and the copies
  restore set aside. Asks you to type the service's name first. Kept: your
  media and downloads, its settings in `.env`, its restore points.
- `--yes` — with `--purge`, skip the typed name (for scripts).

Run on a service that is already off, it takes out whatever other apps still
hold for it (`doctor` names such leftovers).

**Examples**
```
./mediastack.sh disable lidarr                    # off, nothing lost
./mediastack.sh disable lidarr --purge            # gone for good (asks first)
./mediastack.sh disable sonarr-anime --purge --yes
```

### status
`status [svc]`

A table of every enabled service: port, VPN, state, health, version, held
or not, uptime and its address. HELD means restore, rollback or `update --to`
keeps it at its version and updates skip it until `unhold` — every image is
pinned to its exact build in the stack's code either way. How to read each
column, and what is normal: [reading-the-output.md](reading-the-output.md). A `*` after the VPN column means you moved it
off its recommended setting. With a service: a deep view of that one.

**Examples**
```
./mediastack.sh status
./mediastack.sh status jellyfin
```

### logs
`logs <svc> [--no-follow]`

Follows one service's log as it is written (Ctrl-C stops).

**Options**
- `--no-follow` — print the recent lines and stop.

**Examples**
```
./mediastack.sh logs sonarr
./mediastack.sh logs gluetun --no-follow
```

## Maintain

### update
`update [svc] [--to TAG] [--dry-run|--now]`

Updates the container images to the versions the stack's code pins (each
image's version and digest — see the README, "Updates and release
channels"): until the code moves a pin it finds nothing to change. A restore
point first, then pull, recreate
(the VPN'd services through the leak gate — refused while it is closed) and
a health check, then `wire --verify` when a version changed: a new version
that reset settings mediastack owns is reported to ops with the fix, never
applied unattended. Held services stay put. The timer runs it on
`UPDATE_SCHEDULE`, waiting while someone is using an app it would interrupt;
by hand it names who and asks first. The household is warned before a
user-facing app restarts. An app can hold its own update after the pull: a
Jellyfin version that LDAP or Webhook has no build for yet keeps Jellyfin on
the version it runs (ops told; the next update asks again). After the health
check, Jellyfin's plugins — every one — get their newest build for the
server, with one restart (`JELLYFIN_PLUGIN_UPDATES`).

**Options**
- `svc` — one service only; its restore point covers just it, and only it
  stops (a full update stops the whole stack for its restore point).
- `--to TAG` — with a service: move it to that image tag and hold it there.
- `--dry-run` — show what would update, change nothing: a line for each service whose running build differs from the one the stack names, the rest counted ("nothing to pull" when none differs).
- `--now` — don't wait for people to stop watching (any command takes it: see the top of this page).

**Examples**
```
./mediastack.sh update --dry-run
./mediastack.sh update
./mediastack.sh update jellyfin
./mediastack.sh update sonarr --to 4.0.14     # and held there: ./mediastack.sh unhold sonarr
```

### system-updates
`system-updates [off|docker|os-tool|full] [--reboot on|off]`

Who updates the host itself — off by default. With no arguments: what is
set, whether the OS updates itself, what waits (security updates among it,
packages held back for a dist-upgrade) and whether a reboot is wanted. Each
level runs in the update window, after its restore point and before the
image pulls, under the same lock and waiting for whoever is using an app:

- `off` — nothing; with nothing else updating the host, ops is told when
  security updates wait.
- `docker` — the Docker engine's packages (its upgrade restarts the daemon,
  and the stack with it: the update's recreate and leak gate follow).
- `os-tool` — `docker`, and the OS's own unattended-upgrades (installed if
  missing): security updates, or every package with
  `SYSTEM_UPDATES_ORIGINS=all` in `.env` (then this again). Its daily run
  moves into the window.
- `full` — `apt-get upgrade`, every package, your config files kept, held
  packages left alone; never a dist-upgrade or a release upgrade: what needs
  one is told to ops, yours to run.

`--reboot on`: a reboot the host asks for is the window's last step; `off`
(the default) tells ops instead. Past `docker`, or with reboots on, every
warning is shown first and you are asked (a terminal only). Every outcome —
upgraded, skipped (apt busy), refused (dpkg half-configured), held back, a
reboot — is told to ops. apt only (Debian, Ubuntu). Uninstall rolls nothing
back: what was upgraded stays, and so does the OS's own security run.

**Examples**
```
./mediastack.sh system-updates
./mediastack.sh system-updates docker
./mediastack.sh system-updates os-tool --reboot on
```

### apply-timer
`apply-timer`

Writes the systemd timers from the schedules in `.env` (`UPDATE_SCHEDULE`,
`BACKUP_SCHEDULE`, `MANIFEST_SCHEDULE`, `CHECKSUM_SCHEDULE`,
`DOCTOR_SCHEDULE`). `configure` runs it; run it yourself after editing one of
those by hand. `upgrade` rewrites the ones installed when the new version
runs them differently, and doctor warns when one was written by an older
version.

**Examples**
```
./mediastack.sh apply-timer
```

### backup
`backup [--note TEXT] | verify [TS] | list [svc]`

Takes a restore point now: the stack stops for a consistent copy of every
config (20–40 seconds) and starts again. Old points are pruned by the
`BACKUP_KEEP_*` policy (by default the last 7, one a week for 4 weeks, one a
month for 6 months). The timer takes one daily: skipped after an update's
restore point under 6 hours old, waiting for a running update, and waiting
while someone is using an app (top of this page). After it, the timer's run checks what
changed in the apps themselves and tells ops, once for each change: what
mediastack set that an app no longer holds (`wire --verify`'s drift — the next
`wire` puts it back), and each account's rights (as `people-sync` does).

**Sub-commands**
- `backup [--note TEXT]` — a point now, with a note saying why.
- `backup verify [TS]` — check a point's checksums and archives (the newest,
  or the one named by its timestamp).
- `backup list [svc]` — every point, newest first, with its kind (manual,
  scheduled, update, update-scoped, upgrade, migrate, rotate) and note; with a service, its
  version in each and which one is running.

**Examples**
```
./mediastack.sh backup --note "before trying the new theme"
./mediastack.sh backup list
./mediastack.sh backup list jellyfin
./mediastack.sh backup verify 20261130-050000
```

### manifest
`manifest [--accept|--scheduled|diff [A [B]]|find <text>|checksums [accept <text>]]`

A snapshot of every file in the media library, kept to answer "what happened
to X". The timer takes one nightly, and ops hears when a folder loses media
files (an arr's renames and upgrades are not losses). A snapshot whose file
count fell more than `MANIFEST_ALERT_PCT` (usually a share not mounted) is
not kept as the new baseline. With `audit` on, the alert names who removed
each folder; a lost file still in the arrs' recycle bin is named with where
it sits.

**Sub-commands**
- `manifest` — take one now.
- `manifest --scheduled` — the timer's run: it waits for a long run (an
  install, an update, a backup) as the scheduled backup does, rather than
  refusing after 2 minutes; only a stack held for hours skips the night,
  and ops hears.
- `manifest --accept` — the drop was meant (you deleted those files): keep
  this snapshot as the baseline.
- `manifest diff [A [B]]` — what disappeared between two snapshots (the last
  two by default; a timestamp may be shortened to a unique start).
- `manifest find <text>` — when each path matching the text was first and
  last seen, and whether it is still there.
- `manifest checksums` — read tonight's slice of the library back against
  each file's checksum (its timer, `CHECKSUM_SCHEDULE`, runs it nightly): a
  file whose contents changed while its size and time did not is named to
  ops and by `doctor`. `manifest checksums accept <text>` — the files found
  changed whose path holds the text: their contents now are right
  ([backups.md](backups.md#checksums--is-each-file-still-what-it-was)).

**Examples**
```
./mediastack.sh manifest diff
./mediastack.sh manifest find "Blade Runner"
./mediastack.sh manifest --accept
```

### recycle
`recycle [status | days <N> | on | off | empty [<arr>] [--older-than <days>] [--yes]]`

The arrs' recycle bin (on by default): a file an arr deletes — the old copy
an upgrade replaces among them — is moved to `DATA_ROOT/recycle/<arr>`, and
the arr empties it after `RECYCLE_DAYS` (7). Each night, with the manifest,
ops gets one message when something moved in since the night before (how
many per arr, their size, what the bin holds), and a warning when the bin
passes 10% of the media drive or the drive drops under 10% free. mediastack
never empties the bin on its own: `empty` is yours.

**Sub-commands**
- `recycle` / `recycle status` — each arr's bin: files, size, the oldest
  moved in; the media drive's free space.
- `recycle days <N>` — keep files N days (0: the arrs never empty it),
  applied to every running arr at once.
- `recycle on` / `recycle off` — the bin on or off for every arr. Off, the
  arrs delete at once; what is in the bin stays until you empty it.
- `recycle empty [<arr>] [--older-than <days>]` — delete for good, from one
  arr's bin or all, everything or what has been in it longer than that. It
  shows what goes (files and size per arr) and asks first; without a
  terminal (the panel, a script) it needs `--yes`. Ops is told what went.

**Examples**
```
./mediastack.sh recycle
./mediastack.sh recycle days 14
./mediastack.sh recycle empty radarr-4k --older-than 3
```

### restore
`restore --service <svc>|--all [--from TS]`

Puts configs (and the image they ran with) back from a restore point. The
service's current config is set aside first, not deleted. What the stack
itself wrote in `.env` for the restored services — their logins and secrets,
which the restored apps hold as the point had them — goes back to the point's
values too (named, never printed); what you chose there stays as it is. Then
`wire` sets the apps up again around what came back: with `--service`, that
app's own setup and every connection it is in (`wire <svc>`) — a service with
no setup of its own (gluetun, Unbound) gets the whole wire, as `--all` does.
What came back is held at the point's image: its last line names what, and
the release (`unhold`). Restoring the portal
(`authentik`) holds people-sync's removals: see [people-sync](#people-sync).

**Options**
- `--service <svc>` — one service, from the newest point that has it (an
  update's own point included).
- `--all` — the whole stack, from the newest full point.
- `--from TS` — a particular point (its timestamp, from `backup list`).

**Examples**
```
./mediastack.sh restore --service sonarr
./mediastack.sh restore --service jellyfin --from 20261128-050000
./mediastack.sh restore --all
```
Which command for which mishap: [backups.md](backups.md#which-one-you-want). A whole new box: [disaster-recovery.md](disaster-recovery.md).

### rollback
`rollback <svc> [--from TS] [--yes]`

An update broke one service: puts back the image it ran before (from the
newest restore point holding a different one), with its config from that
time, and holds it there so the next update leaves it alone. Its data since
then is replaced — the current folder is set aside, not deleted. It shows the
plan and asks first. A service of several containers (authentik) goes back
as one. To move to a chosen version instead: `update <svc> --to <tag>`.

**Options**
- `--from TS` — roll back to a particular point instead (`backup list <svc>`
  shows them, and which one rollback takes).
- `--yes` — don't ask.

**Examples**
```
./mediastack.sh rollback radarr
./mediastack.sh unhold radarr         # later, when a fixed version is out
```

### unhold
`unhold <svc>|all`

Releases a held service back to the version the stack ships, so updates move
it again. `restore`, `rollback` and `update --to` hold what they put back or
moved — each says so in its last line, with this command — and doctor asks
about a hold older than 14 days. A service of several containers (authentik)
is released whole. It only records the release: the next `update` applies it,
through its restore point and the leak gate. `all`: every held service (after
`restore --all`, that is every one). What is held: `status` (the HELD column).
It was called `unpin` until Dec 2026; the old name stops and names this one.

**Examples**
```
./mediastack.sh unhold radarr
./mediastack.sh unhold all
```

### upgrade
`upgrade`

Updates mediastack itself: pulls the new version of the script from its
branch and migrates `.env` to it (run by the freshly pulled code), takes a
restore point, and starts the stack again with `up` on the new version —
naming the services it changed. Images don't move — that is `update`.
`doctor` and the update run's message tell you when there is one to run.

The restore point (kind `upgrade`) stops the stack, and holds `.env` as the
old version left it (`env.pre-upgrade`) beside the app configs; `up` then
starts everything, recreating what the new version changed — gluetun proven
by the leak gate first — then `wire`, which brings the apps' setup up to this
version (it changes only what differs, so versions skipped since the last
upgrade are caught up too: there is no need to upgrade one version at a
time). Its last lines are the way back — the commands that
return the code, `.env`, the configs and the pins to the old version
([backups.md](backups.md#undoing-an-upgrade)). With no
room for the point it stops before applying anything, and says how to go
back or carry on. A stack stopped with `down` stays stopped: it says what
`up` would change.

It records the version it applied (`local/state/applied`). Code that arrived
without its upgrade steps — a `git pull` by hand, an upgrade that stopped
halfway, an install older than 25 Sep 2026 — is said before every command at
a terminal and by `doctor`; `upgrade`, with nothing new to pull, then finishes
it (from the version recorded, when git still knows it).

**Examples**
```
./mediastack.sh upgrade
./mediastack.sh wire        # if it says wire is next
```

## Connect

### wire
`wire [app] [--dry-run|--verify]`

Connects the apps to each other — the arrs to the download client and
Prowlarr, Seerr to the arrs, Jellyfin's libraries and live TV, sign-in
through the portal, notifications — and keeps it that way. Safe to run any
time: it only changes what differs, and never overwrites a setting you
changed in an app on purpose — with one exception: an address mediastack
itself wrote (how one app reaches another) follows a service you move in or
out of the VPN. An app slow to answer may still have made the change, so
`wire` reads its settings back before calling it a failure. The first run on
a new install takes a restore point first.

**Options**
- `app` — only one, by its service's name: its own setup and every connection
  it is in, either side (`wire apprise` also re-points each app's
  notifications; `wire qbittorrent`, each app's download client). `arr` (or
  any arr: `radarr`, `radarr-4k`, …) is every arr; `olivetin` is the web
  panel (its config the stack's, its admin the login in `.env`). Renamed in
  Dec 2026: `qbit` is `qbittorrent`, `panel` is `olivetin`.
- `--dry-run` — show what it would change.
- `--verify` — the same, but exits 1 if anything would change (drift) — for
  scripts and checks. Bazarr and Seerr write without reading back, so they
  cannot be verified and are skipped.

**Examples**
```
./mediastack.sh wire
./mediastack.sh wire jellyfin
./mediastack.sh wire --verify
```

### invite
`invite [--expires 1|7|30] [--email ADDRESS] [--link-only]`

Makes an invitation link to share. With the portal: single-use, valid for 7
days unless you say otherwise; the person signs up and gets the household's
apps. `--email` needs the portal's email to have passed `email test`. With Wizarr: a Wizarr invite (Wizarr's API key must be set — `wire
wizarr` asks for it); with no `--expires` it never expires.

**Options**
- `--expires 1|7|30` — days until the link stops working.
- `--email ADDRESS` — with the portal and working email: send it to them.
- `--link-only` — print the link and nothing else (the panel's Invite button
  uses it, so its copy button copies just the link).

**Examples**
```
./mediastack.sh invite
./mediastack.sh invite --expires 1 --email sam@example.com
```

### credentials
`credentials [service|--all]`

The stack's own logins (the arrs', qBittorrent's, Jellyfin's admin…) and the
keys your phone apps ask for (nzb360, LunaSea, Home Assistant, a dashboard),
with the address to give them. With a service: everything it holds — its
logins, its key, every secret in its settings, each saying what it is for and
whose it is (the stack's own: `rotate-secrets` changes it). `--all`: that,
for every service that is on.

**Examples**
```
./mediastack.sh credentials
./mediastack.sh credentials seerr
./mediastack.sh credentials --all
```

### set-credentials
`set-credentials <target|all>`

Changes a stored login everywhere it lives — in the app and in `.env` — and
proves it. Refused, nothing changes. Taken by the app but not proven (signing
in with it fails), `.env` keeps the new one — what the app now holds — and
the run stops saying so. Interactive. Bare, it lists the targets.

**Targets:** `arr` (one login for every arr), `qbit`, `deluge`,
`transmission`, `jellyfin` (the operator's admin, also Seerr's owner),
`kavita`, `navidrome`, `audiobookshelf`, `dispatcharr`, `pihole`, `traefik`
(its dashboard), `panel`, `portal` (authentik's `akadmin` — kept out of
`all`); and `all` — one password across every login above that is set up
(usernames stay put). Each says what it changes before it asks. Wizarr's
admin is its own account: change it in Wizarr's page.

**Examples**
```
./mediastack.sh set-credentials              # which logins there are
./mediastack.sh set-credentials arr
./mediastack.sh set-credentials all
```
Someone else locked out: [reset-password](#reset-password).

### rotate-secrets
`rotate-secrets`

Gives every secret the stack made for itself (API keys, database passwords,
the portal's signing key, Meilisearch's and gluetun's keys) a new value,
rewires everything that holds it and proves each (the new one taken, the old
refused) — a restore point first; a secret an app refuses goes back to its
old value. With the portal it ends by signing everyone out of it. Your own logins are not touched (`set-credentials`). Phone
apps and integrations holding an old key must be given the new one — it says
which at the end ([design-rotate.md](design-rotate.md)).

**Examples**
```
./mediastack.sh rotate-secrets
```

### reset-password
`reset-password <user>`

Someone is locked out: prints a single-use link for them, valid 24 hours —
with the portal, it also clears their sign-in throttle, and the link signs
them in to set a new password in the portal's Settings (not for `akadmin`:
`set-credentials portal`); with Wizarr, Wizarr's reset link, where they
choose their own password (a newer link voids the last). Send it to them
yourself, privately.

**Examples**
```
./mediastack.sh reset-password sam
```

### signout
`signout <user>`

Signs someone out of Jellyfin on every device: a browser goes to sign-in on
its next click; an app may spin until it is reopened, then asks. Their
password is unchanged, so it alone does not keep them out — with the portal,
delete a device's app password first; otherwise change their password. A
device two people share signs out both (the other is named). Never the
stack's own Jellyfin admin.

**Examples**
```
./mediastack.sh signout sam
```

### access
`access [list [user]] | access tier <app> frontend|admin [--yes] | access grant|revoke <user> <app> | access admin <user> on|off | access portal <user> on|off [--yes]`

With the portal only. Who may open which app behind it. Every app has a tier: `frontend`
(the household) or `admin` (admins only); a person can also be given one app
outside their tier.

**Sub-commands**
- `access` / `access list [user]` — every app's tier and who has what; or one
  person's.
- `access tier <app> frontend|admin [--yes]` — move an app between the
  household and admins. Moving a download or settings tool to `frontend`
  warns and asks (`--yes` skips).
- `access grant <user> <app>` / `access revoke <user> <app>` — one person, one
  app.
- `access admin <user> on|off` — make someone an admin of the stack's apps, or
  not.
- `access portal <user> on|off [--yes]` — let an admin manage the portal
  itself (authentik's admin screens) — a separate, deliberate step.

Taking access away ends that person's portal sessions. Jellyfin, Kavita and
Audiobookshelf sign people in themselves: losing one turns off their account
there instead (and getting it back turns it on again). Someone who has never
opened Kavita, Audiobookshelf or Navidrome gets their account there at their
first visit. An admin is one from that first visit in Audiobookshelf (its role
comes from the portal at every sign-in), Navidrome and Kavita (their account
is made ahead; in Kavita, for an admin with an email) and Seerr (made ahead
where Jellyfin knows them); otherwise within 15 minutes (`people-sync`).

**Examples**
```
./mediastack.sh access
./mediastack.sh access list sam
./mediastack.sh access grant sam sonarr
./mediastack.sh access tier kavita frontend
./mediastack.sh access admin alex on
```

### set-email
`set-email <user> <address> [--yes]`

An admin changes a person's portal email (people cannot change their own);
Kavita, which signs people in by email, follows, so their next sign-in lands
on the same account. Use this rather than authentik's admin page, which
changes the portal only. An address someone else already has warns and asks.

**Options**
- `--yes` — use it anyway.

**Examples**
```
./mediastack.sh set-email sam sam@newmail.com
```

### users
`users`

The portal's people: username, name, email, groups, and whether they can
sign in.

**Examples**
```
./mediastack.sh users
```

### email
`email [status|test <address>]`

The portal's outgoing email (password resets, invitations) — set up with
`configure` ([email.md](email.md)).

**Sub-commands**
- `email` / `email status` — the settings, and whether they passed a test.
- `email test <address>` — send a real test message; if the mail server
  refuses, it says why that usually happens. A pass turns on the sign-in
  page's **Forgot password?**.

**Examples**
```
./mediastack.sh email test you@example.com
```

### link-account
`link-account <portal-user>`

Someone had Jellyfin, Kavita or Audiobookshelf accounts before the portal:
ties them to their portal account, watch history kept. Interactive — you
confirm which account is whose, see the plan, then it links (Audiobookshelf
needs them to sign in once, within 10 minutes).

**Examples**
```
./mediastack.sh link-account sam
```

### notify
`notify [status|test [stream|all]|set <stream>|clear <stream>|send <stream> <title> <message> [--type T]|route [<svc> users|ops]]`

The notification hub's two streams: **ops** (you: errors, updates, backups,
requests) and **users** (the household: new media, restarts, invites).

**Sub-commands**
- `notify` / `notify status` — each stream's destinations (shown masked) and
  its last delivery or failure.
- `notify test [stream|all]` — send a test to one stream, or every stream (`all`, or no stream).
  With every stream or `ops`, the apps that send to the hub themselves send
  their own test through it too (Seerr, Audiobookshelf).
- `notify set <stream>` — change a stream's destination (a Discord webhook,
  pasted as-is, or any Apprise URL).
- `notify clear <stream>` — remove a stream's destinations.
- `notify send <stream> <title> <message> [--type T]` — send your own message;
  `T` is `info`, `success`, `warning` or `failure` (its colour).
- `notify route [<svc> users|ops]` — which stream an app's update and
  restart notices reach: `users` (the household, and ops) or `ops` alone.
  Bare, it lists every enabled app's. The default is the app's own
  (`mediastack.user_facing`); this changes only where its notices go — the
  portal's household cards are `access`'s. (It replaced `set-user-facing`,
  10 Dec 2026: `upgrade` carries an old setting over.)

**Examples**
```
./mediastack.sh notify test
./mediastack.sh notify route kavita ops
./mediastack.sh notify set ops
./mediastack.sh notify send users "Movie night" "The server restarts at 9" --type warning
```

### brand
`brand [status|colour <type> <#hex>|default|accent <#hex>|default|host <name>|default|icon|logo|background <file>|default|app-icon <svc> <file.png>|default]`

The household's look: name, icon, logo, background, colours and app icons,
carried into the notification cards, the portal and each app as far as it
allows. Each change is checked (a colour is six hex digits; an icon a square
PNG, 128–1024 pixels, at most 1 MiB; the logo a PNG up to 1 MiB; the
background a PNG or JPEG up to 5 MiB), stored in `custom/branding/` or
`.env`, and applied at once — the hub or the portal restarts for a few
seconds. What you set in authentik's own screens stays yours.

**Sub-commands**
- `brand` / `brand status` — what is set, and whether each file is usable.
- `brand colour <type> <#hex>|default` — a notification card's colour, for
  `info`, `success`, `warning` or `failure`.
- `brand accent <#hex>|default` — the accent colour (the portal, the apps).
- `brand host <name>|default` — the name a notification card's footer gives
  this host (`<name> · ops`); by default its hostname.
- `brand icon|logo|background <file>|default` — your picture, or back to the
  default.
- `brand app-icon <svc> <file.png>|default` — a service's icon on the portal.

The name is `PORTAL_TITLE`, asked by `configure`. What each piece reaches, the
file rules, and what happens to a value set in an app's own screens:
[branding.md](branding.md).

**Examples**
```
./mediastack.sh brand
./mediastack.sh brand accent "#E6701E"
./mediastack.sh brand logo ~/logo.png
./mediastack.sh brand app-icon jellyfin default
```

### traefik-setup
`traefik-setup [--hosts|--certs]`

The HTTPS front door (Traefik must be enabled): your domain, the DNS token for
its certificate, staging or production certificates, the dashboard login
([edge.md](edge.md), [certificates.md](certificates.md)). Apply with `up`.

**Options**
- `--hosts` — rename the services' addresses (`jellyfin.<domain>` → anything): every enabled service with a web name, yours included, the portal's LDAP name and the dashboard.
- `--certs` — where the certificate comes from: Let's Encrypt, your own
  files, or staging.

**Examples**
```
./mediastack.sh traefik-setup
./mediastack.sh traefik-setup --hosts
```

### trash-sync
`trash-sync [--dry-run]`

Syncs the TRaSH Guides' quality profiles and custom formats into the arrs
through Recyclarr ([trash-sync.md](trash-sync.md)). Your own overrides in
`custom/trash-overrides.yml` are kept.

**Options**
- `--dry-run` — show what would change.

**Examples**
```
./mediastack.sh trash-sync --dry-run
./mediastack.sh trash-sync
```

## Check

### support
`support [--note TEXT] [--logs SVC,...] [--custom] [--host-events]`

One text file to send to whoever helps you: the system and its recent boots
(and how each ended), settings (never secrets), each container, each
service's own view, whether this host reaches what the stack needs, a fresh
`doctor` and `wire --verify`, the apps' kinds of error, and recent runs.
Secrets, your domain, public addresses, emails and names are taken out, and a
bundle that still holds a secret is deleted. It is written to
`local/support/` and never sent anywhere by itself: it tells you how to copy
it off the box, and asks you to read it first. A GitHub issue is public —
email it if unsure.

**Options**
- `--note TEXT` — what went wrong, in a line (else it asks).
- `--logs SVC,...` — add these services' last 300 log lines (they can hold
  people's names and titles).
- `--custom` — add the contents of your files in `custom/` (their names are
  always listed).
- `--host-events` — add the kernel's out-of-memory kills (7 days) and
  Docker's errors (24 hours).

**Examples**
```
./mediastack.sh support --note "Sonarr stopped importing yesterday"
./mediastack.sh support --logs sonarr,qbittorrent
```

### doctor
`doctor [--scheduled]`

Checks everything — services, permissions, ports, disk space, backups, the
VPN, sign-in, every app's own health — and every failure states its fix.
It includes each arr's and Prowlarr's own health list (on a fresh install,
"no indexers" until you add some in Prowlarr), room on every disk the stack
writes to, runs that never finished, and — on a host with a public address —
every app port open to the internet (a FAIL, each named), and the host
itself: memory pressure and swap, the kernel's OOM kills, a filesystem gone
read-only, the clock, failed systemd units, a pending reboot, CPU steal on a
VM, containers that restarted since the last run or sit near their memory
limit, the temperature sensors (throttling included), and each disk's own
health (SMART: its verdict, worn sectors rising, its self-tests, how much of
its surface the long test read this cycle); the report's deliveries, an
upstream's trust and path (upstream mode), and a data root on NFS: whether
the share lets this host's root through (no root squash — a `sudo mv` there
leaves root's folders, and this host can fix them) or not (the fix belongs on
the NAS), and the folders that are root's and closed to the media group,
named with that fix; and each folder held to a marker (the data root, a
library folder of its own place, a folder of yours): what it is on, its
marker, the services that need it — a FAIL for one mounting it without its
marker, which Docker would start on an empty folder. It judges each app over time too: CPU, memory and processes sampled every
15 minutes for two days — a leak, a process leak or a core held for 3 hours a
FAIL, a config or cache folder growing a warning, and who holds the memory —
and the apps' errors by kind (`log-errors`). Run it whenever something seems
off. The timer runs it daily (`DOCTOR_SCHEDULE`): ops hears its problems when
they change, and once a week while they stand; that run also reads every
app's log and tells ops what is new, back again or waiting (`log-errors`).
A report the hub could not deliver (the internet down, the hub stopped) is
not taken as told: the next run sends it again.

One cause is one failure. With this box off the internet, the checks that
only fail because of it (the tunnel's way out, the indexers, Jellyfin's
plugin repository, the branch check) say so and are no problem of their own.
Every indexer in Prowlarr failing is one line naming them, not each arr's
own warnings. A failed send through the hub, or a download the import gate
could not check, says when it last happened, and is said as stale once the
stream has delivered (or the app has had a download checked) since.

Every run also keeps what it found as data: `local/runs/<record>.json`
beside its run record, and `local/doctor-latest.json`, a copy of the
newest — each check's section, status, message, why and fix, and the
numbers the next run compares against (docs/design-host-health.md).
`support` reads a week of them for its doctor history.

**Options**
- `--scheduled` — the timer's run: problems go to the ops stream, and the run
  itself counts as a success.

**Examples**
```
./mediastack.sh doctor
```

### upstream
`upstream [show | set [--address A[,B]] [--tls terminate|passthrough] [--url URL] | off | kit traefik|nginx|nginx-cache --home ADDRESS [--out DIR] [--cache-size SIZE] [--fresh SECONDS] [--host NAME]...]`

Upstream mode: the stack reached through a proxy elsewhere — a VPS, a LAN
proxy — over your own private path (WireGuard, NetBird, Tailscale), for a home
behind CGNAT (docs/design-upstream.md). mediastack never sets up the tunnel; it
trusts the upstream's address on it and writes the upstream's configuration.
Never together with the Cloudflare tunnel: one way in at a time.

**Sub-commands**
- `upstream` / `upstream show` — what is set, and who trusts it.
- `upstream set` — the upstream's address on the private path (never its
  public IP), whether it ends TLS (`terminate`: the visitor in
  X-Forwarded-For, a cache possible) or passes it through (`passthrough`: the
  PROXY protocol), and a public URL doctor checks the whole path with. Then
  applies it: Traefik, CrowdSec and Jellyfin trust that address alone.
- `upstream off` — stop trusting it.
- `upstream kit traefik|nginx|nginx-cache --home ADDRESS` — the upstream's own
  configuration in `local/upstream-kit/<kit>/` (`--out` elsewhere), filled with
  every public name of this install and this host's address on the private
  path: a compose file, the proxy's configuration, and a README of what to fill
  in. `nginx-cache` keeps Jellyfin's direct-play bytes on the upstream
  (`--cache-size`, 200g by default; `--fresh`, seconds before a cached slice is
  checked with home again, 3600); `--host` adds a name of your own.

**Examples**
```
./mediastack.sh upstream set --address 100.64.0.7 --tls terminate --url https://jellyfin.example.com
./mediastack.sh upstream kit nginx-cache --home 100.64.0.2 --cache-size 500g
```

### report
`report [show|send|test|set|new-id|off]`

This install's status as JSON, for a dashboard or a watchdog that watches one
install or many (docs/design-report.md; the schema: docs/report.schema.json,
`mediastack.report/1-draft` until it is frozen). Off until it has an address.
Read-only: it never takes the stack's lock and never wakes a sleeping disk.

What goes out, each with the install's random ID and a counter (a gap is a
missed one): a report at `REPORT_SCHEDULE` (hourly) — the host, its storage
and disks, every container the stack expects, each app's own healthcheck,
doctor's last findings, waiting updates, the stack's lock and its schedules;
a heartbeat at `REPORT_HEARTBEAT` (every minute), from a script of its own so
a broken report still beats; and every ops alert as an event. A POST of JSON,
with a bearer token kept in `local/` — https, or http to an address on your
private network or tunnel. No secret of `.env`, no host name, address, serial
or disk path. The newest report is also in `local/report.json`, and its
numbers in Prometheus's text format in `local/metrics.prom`.

**Sub-commands**
- `report` / `report show` — print a report now (nothing is sent).
- `report test` — assemble and send one now, and say what came back.
- `report set` — ask for the address and its token, start the timers, send the first.
  Also how a token is changed (one compromised, say): the receiver issues a
  new one, `report set` takes it, then the receiver revokes the old one. A
  restore keeps the install's current token; a refused one (HTTP 401/403)
  is a doctor failure at once.
- `report new-id` — a cloned install's own identity: a new install ID, its
  counters started again under a new `seq_epoch`. A clone keeps the
  original's token: give it its own at the receiver, then `report set`.
  (A restore is not a clone: `restore --all` brings the point's ID back, so
  a rebuilt host reports as the install it was.)
- `report off` — stop sending; the token is removed.
- `report send` — the timer's run.

Over 64 KiB, a report is sent with its bulkiest detail left out and named in
`truncated` (every status and count stays); `local/report.json` keeps the
whole one. Doctor fails when the report or the heartbeat has stopped — its
timer down, or nothing tried for 3 of its intervals.

**Examples**
```
./mediastack.sh report set
./mediastack.sh report show | jq .storage
```

### log-errors
`log-errors [list | show <app> <number> | ack <app> <number>... | unack <app> <number>...]`

The apps' error lines, by kind (docs/design-host-health.md, "Each app's
errors"). Each line is reduced to its shape — numbers, ids, addresses, paths
and quoted text taken out — and each kind gets a number within its app, kept
for good. The scheduled doctor (06:00) reads every app's log since its last
run and tells ops, in one message: a new kind of error, every night until
you acknowledge it; an acknowledged one that bursts (far outside its usual
range since it was acknowledged), creeps (a week at twice the week before)
or returns (back after 14 days or more), waiting again; fatal, every night
it occurs. Warnings — where an app logs a level — are never nightly: the
weekly roll-up lists the kinds first seen since the one before (the first, a
week after the first read, everything since). The acknowledgements
ride in every restore point: a rollback brings them back as they were, so an
error acknowledged since waits again. Quiet nights send nothing. An app's
first read starts where its install ended (configure's steps, or `enable`):
what it logged while being installed — first starts, migrations, the
install's own restarts — is the install's to report, and it does.

- `list` (the default) — every kind of error and fatal, by app: waiting (and
  why: new, a burst, a creep, a return), acknowledged, when last seen.
- `show <app> <number>` — one kind: its shape, a line as the app wrote it,
  first and last seen, its count each day.
- `ack <app> <number>...` — acknowledged: quiet unless it bursts, creeps or
  returns (judged against its days from now). A fatal kind is still told every
  night it occurs.
- `unack <app> <number>...` — waiting again, in the next nightly message.

**Examples**
```
./mediastack.sh log-errors
./mediastack.sh log-errors show sonarr 3
./mediastack.sh log-errors ack sonarr 3 7
```

### audit
`audit [status|on|off|report [--since DATE] [--path TEXT]]`

Deletion attribution, opt-in: the kernel logs every delete and rename in the
media folder with who made it — each service runs as its own user, so the
user names the service; a person is named by their login, even through sudo.
It sees this host only: deletes made on the NAS itself are the manifest's to
catch.

**Sub-commands**
- `audit` / `audit status` — whether it is on and working, proven live.
- `audit on` / `audit off` — start or stop it. `on` installs auditd if the
  host has none (a host that runs its own keeps it; one rules file and one
  timer are added), asks how long to keep the history (`AUDIT_KEEP_DAYS`,
  default 365) and proves it with a test delete; `off` removes it again (the
  history stays).
- `audit report [--since DATE] [--path TEXT]` — the deletions and renames
  (the last 7 days unless `--since YYYY-MM-DD`; only paths containing
  `--path`).

**Examples**
```
./mediastack.sh audit on
./mediastack.sh audit report --since 2026-11-01 --path "Breaking Bad"
```

### crowdsec
`crowdsec [decisions|unban <address>]`

CrowdSec at the edge (`enable crowdsec`, [its page](../services/crowdsec/README.md)):
the addresses it has stopped, and letting one through again — someone of
yours who tripped it away from home.

**Sub-commands**
- `crowdsec` / `crowdsec decisions` — the addresses it has stopped, why and
  for how long (its own; the community's list is not shown).
- `crowdsec unban <address>` — let it through again: Traefik takes it at its
  next fetch, within a minute. For good, add it to `CROWDSEC_ALLOW` in `.env`,
  then `up`.

**Examples**
```
./mediastack.sh crowdsec
./mediastack.sh crowdsec unban 203.0.113.7
```

### leak-test
`leak-test [--killswitch|--local]`

Proves no VPN'd service can leak: the tunnel's exit address and network, DNS,
IPv6 (off in the tunnel's namespace), the firewall, what the host sees leaving. A failure stops the VPN'd services
(gluetun stays up to look at), and only `up` starts them again, after its own
leak-test passes; ops hears each change of verdict once. Exit 0 every check
proven, 1 a leak or a missing safeguard, 2 nothing failed but something could
not be proven (not a pass).

**Options**
- `--killswitch` — the disruptive proof too: drops the tunnel and stops
  gluetun, and checks nothing gets out. The tunnel-drop probe asks a fixed
  address (no name to look up) for 3 seconds and is judged by where it got
  out from: gluetun's own healthcheck can bring the tunnel back within
  seconds, and a probe that went out through the VPN again — or found the
  tunnel back up — is UNPROVEN with gluetun's log lines beside it (run it
  again), never a FAIL. Out from any other address with the tunnel down is
  a FAIL, the address named.
- `--local` — only the checks that ask no outside party.

**Examples**
```
./mediastack.sh leak-test
./mediastack.sh leak-test --killswitch
```

### vpn
`vpn [svc on|off] [--i-know]`

Which services run behind the VPN. Bare, it lists them. Apply a change with
`up`, which also re-points every app that calls the moved service; if that
fails, the next `up` retries and `doctor` says it is pending
([vpn-membership.md](vpn-membership.md)).

**Options**
- `--i-know` — needed to move a torrent client out of the VPN (its traffic
  would leave on your own address).

**Examples**
```
./mediastack.sh vpn
./mediastack.sh vpn prowlarr off && ./mediastack.sh up
```

### fix-perms
`fix-perms [svc]`

Repairs ownership of a service's config, cache and transcode folders (each
service runs as its own user). Bare, every service. `doctor` says when it is
needed.

**Examples**
```
./mediastack.sh fix-perms sonarr
```

## Other

### help
`help [command|--all]`

The commands, one line each: the name and the first sentence of what it does,
cut to the terminal's width. `--all` adds the internal ones (the panel's, the
timers'). With a command, its section of this page: usage, options, examples.
An unknown command says so in one line, with the commands it may have meant
(`nuke` → `uninstall --nuke`).

**Examples**
```
./mediastack.sh help
./mediastack.sh help --all
./mediastack.sh help disable
```

### new-service
`new-service <name> [--from <compose file>] [--answers <file>]`

Adds an app of your own as `custom/services/<name>/` — its compose file on
the stack's label contract, its settings (`env.tsv`) and a README — then
enables and starts it. From questions at a terminal, from the compose
example in the app's docs (`--from`: translated, its database a member of
its shard, anything the stack cannot carry refused with why), or
unattended (`--answers`: `key=value` lines; a key left out takes its
default). The guide: [your-own-app.md](your-own-app.md); the reference:
[adding-a-service.md](adding-a-service.md).

**Examples**
```
./mediastack.sh new-service mealie
./mediastack.sh new-service calibre-web --from calibre-web.yml
./mediastack.sh new-service mealie --answers mealie.answers
```

### frontdoor-install
`frontdoor-install`

Installs the web panel (OliveTin): buttons for the safe commands, in a
browser ([frontdoor.md](frontdoor.md)).

**Examples**
```
./mediastack.sh frontdoor-install
```

### uninstall
`uninstall [--nuke]`

Removes the stack, in tiers, asking at each: the containers and timers; then
the service users and group; then (typed confirmation) every service's
config. Mounts added by `add-mount` are offered one by one, kept unless you
say so. Media and backups are never touched. Everything placed outside this
folder is removed through one list, and anything that should have gone but
did not is named at the end.

**Options**
- `--nuke` — everything in one go, after typing `nuke mediastack`. `.env`,
  media, backups and the pulled images are kept. A step that fails (say,
  the host's own updates holding apt's lock past ten minutes) is said, the
  rest still runs, and it ends naming what did not finish — run it again.

**Examples**
```
./mediastack.sh uninstall
```

### menu
`menu`

A numbered menu of every command, grouped as `help` groups them, each with
its one line — for when you'd rather pick than type. Picking one shows its
usage and asks for its arguments (Enter for none; a command that needs them
asks again). Arguments are split on spaces, so one with a space in it (a
`notify send` title) needs the command line. It is built from the same
registry as `help`: a new command appears in it by itself.

**Examples**
```
./mediastack.sh menu
```

## Internal

Run by the timers, the web panel and system units. Listed so you know what
they are when you see them in `systemctl` or a log; you don't need to run
them.

### list
`list [all|managed|enabled|disabled|vpntoggle|wire|held] [--json]`

Services by set, one per line (the managed ones by default; `--json`: the
panel's records).

### vpn-apply
`vpn-apply <svc> on|off`

The panel's VPN button: `vpn` and `up` for one service.

### vpn-guard
`vpn-guard [--boot]`

Starts the VPN'd services through the leak gate (the boot unit).

### vpn-watch
`vpn-watch [--full]`

The 5-minute leak check; starts a VPN'd service that stopped, through the gate
(`--full`: the hourly run).

### questionnaire
`questionnaire [--fresh] [--answers FILE] | --for SVC...`

`configure`'s questions, in their own process (`--for`: those of the services
`enable` brings).

### host-identity
`host-identity`

Refreshes the record of this host's own address that `leak-test` compares the
tunnel against (daily). Run it by hand if `leak-test` reports UNPROVEN for
lack of it.

### unit-failed
`unit-failed <unit>`

Tells ops that a scheduled or boot run failed (systemd's failure hook).

### activity
`activity`

Reads Traefik's counters of who is using which app (every 5 minutes, its
timer): what the interruption gate asks besides Jellyfin.

### smart
`smart`

The night's disk self-tests (its timer, `SMART_SCHEDULE`): a short one when
due (`SMART_SHORT`), the long one's next slice — or, on a drive that cannot
test in slices, the whole test once a cycle (`SMART_LONG`). Nothing starts
while someone streams or another run holds the stack; a running test is never
aborted. Doctor reads what they found (docs/design-host-health.md).

### frontdoor-refresh
`frontdoor-refresh`

Regenerates the web panel's buttons and lists.

### audit-extract
`audit-extract`

Copies new deletion events into the durable log (hourly, with `audit on`).

### people-sync
`people-sync [--release]`

With the portal, every 15 minutes: the apps' own accounts follow it —
Navidrome's music apps stop for anyone no longer allowed in, admin rights in
Jellyfin, Kavita, Audiobookshelf, Navidrome and Seerr follow the portal's admin
group, and an admin gets a Navidrome, a Kavita (with an email) and, where
Jellyfin knows them, a Seerr account before their first visit. It prints each change, then the apps it
checked — a run with no changes still names them.

Before the apps follow, each app with accounts of its own (Jellyfin, Seerr,
Kavita, Audiobookshelf, Navidrome) is compared with what the stack saw last:
a right changed in the app's own screens — an admin made there, a delete
permission ticked — is printed and told to ops, once. One the portal decides
(admin) that moved against it says people-sync sets it back; one moved its
way (`access`, the group) is not a change made in the app. Informational:
nothing else is undone. Without the portal, the nightly run (`backup`)
compares them.

After `restore` puts the portal back to an older point, anyone it gained
since is missing from it — not deleted. Their app accounts are held, not
removed: each run names them, and ops hears the list once. Invite them again,
or, once the portal holds who it should, `--release` lets the removals go
ahead.
