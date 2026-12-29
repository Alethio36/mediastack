# Reading the output

What the everyday commands print, and how to tell normal from a problem.
Every command and option: [commands.md](commands.md).

## The words at the start of a line

| Word | Means | Do something? |
| --- | --- | --- |
| `OK` | checked and fine | no |
| `::` | information: what it did or found | no |
| `WARN` | worth knowing; nothing is broken by it | read it: most say what to do, if anything |
| `FAIL` | a problem; in `doctor`, followed by `why :` and `fix :` | yes: the `fix` line is the command or step |
| `ERROR` | the command stopped; nothing after it ran | yes: the line says why |
| `WARN UNPROVEN:` (leak-test) | could not be proven either way | run it again; not a pass |

A command's exit status says the same: 0 done, 1 a failure, and for
`leak-test` 2 for "nothing failed, but not everything was proven".

## Common commands

```
./mediastack.sh status                  # what runs, its health and version
./mediastack.sh doctor                  # the full audit, each problem with its fix
./mediastack.sh log-errors              # the apps' own errors, by kind
./mediastack.sh credentials             # the stack's logins and your apps' keys
./mediastack.sh backup list             # the restore points
./mediastack.sh update --dry-run        # what an update would pull, changing nothing
./mediastack.sh leak-test               # the VPN proven
./mediastack.sh notify test             # a test message to each stream
./mediastack.sh recycle                 # what the arrs' recycle bin holds
```

## status

```
SERVICE        PORT  VPN   STATE     HEALTH     VERSION      HELD  UPTIME    URL
jellyfin       8096  off   running   healthy    10.11.5      no    3d2h      https://jellyfin.media.example.com
radarr         7878  on    running   healthy    6.0.4.10291  yes   3d2h      https://radarr.media.example.com
sonarr         8989  on*   running   healthy    4.0.15.2941  no    3d2h      https://sonarr.media.example.com
gluetun        -     self  running   healthy    latest       no    3d2h      -
```

- **PORT** — the port on this host (`-`: none; reached only through
  Traefik or another container).
- **VPN** — `on` through the tunnel, `off` direct, `self` the tunnel itself.
  A `*` means you moved it off the recommended side (`./mediastack.sh vpn`).
- **STATE** — `running`, `exited`, `absent` (no container: not started yet).
- **HEALTH** — the container's own health check: `healthy`, `starting`
  (just started; give it a minute), `unhealthy`, `degraded` (a service of
  several containers with one not up), `-` (it has no check).
- **VERSION** — the app's version, as far as its image says; blank when it
  cannot be read.
- **HELD** — `yes`: restore, rollback or `update --to` keeps it at its
  version, and updates skip it until `./mediastack.sh unhold <svc>` (or
  `unhold all`). Every image is pinned to its exact build in the stack's code
  either way; held is a service kept back from the version the stack ships.
  After `restore --all` every service is held, on purpose: release them once
  you are satisfied.
- Below the table: the services available but not enabled, the newest
  restore point, and each disk's use.

`status <svc>` shows one service in depth: its container, user, restarts,
mounts and last 15 log lines.

## doctor

Sections, each with `OK`, `::`, `WARN` and `FAIL` lines; the last line
counts the problems. A failure looks like:

```
FAIL watchstate has no account: its sign-up page is open to whoever reaches it first
     why : WatchState makes its one account on the first visit
     fix : ./mediastack.sh wire watchstate   (the stack makes it: credentials watchstate)
```

**Normal on a fresh install** (each a `WARN` or `::`, not a problem):

- **no indexers yet** — one line while Prowlarr has none (you add them in
  Prowlarr, which gives them to every arr); each app's own indexer checks
  come back once it has some;
- a **reboot pending** after the host's own updates;
- **backups on the same disk** as the configs — fine to start, but a second
  disk or a NAS share protects against losing that disk;
- **your own certificate** expiring — when you bring your own, you renew it;
- **CrowdSec has seen only local addresses** — nothing from outside reached
  the edge yet;
- **host services failed** that are not the stack's (an `sssd` unit, say) —
  the host's, said so that you know;
- **held services**, with how long each has been held; after 14 days doctor
  asks whether it is still meant.

**Right after a boot**, the VPN'd services wait for the boot guard: it proves
gluetun first, then starts them (about a minute). Doctor says so instead of
calling them down.

The scheduled run (`DOCTOR_SCHEDULE`) sends what is new to the ops stream
rather than failing.

## log-errors

```
radarr         #3    WAITING (2)              last 0d ago     Indexer … returned HTTP 429
```

One line per **kind** of error an app logged (the same message with
different numbers is one kind), its number, its state (`WAITING` for you,
`acknowledged`, or `fatal` — the app's own worst level), and how many days
ago it was last seen.
`./mediastack.sh log-errors show <app> <number>` gives the line itself and
the days it appeared; `ack` acknowledges it, so only a new kind — or this one
coming back — is reported again. What every app prints while it installs
itself is left out.

## credentials

One block per service: each login the stack made (what it is, user,
password), then the keys your own apps ask for (an arr's API key for a phone
app, say), then notes. `credentials <svc>` shows everything one service
holds. Treat the output as a password list: no screenshots, nothing pasted
into a chat.

## backup list

```
  WHEN             KIND           NOTE
  20261228-030000  scheduled
  20261227-221500  manual         before trying a new theme
  20261227-030000  update
```

**KIND**: `scheduled` (the timer), `manual` (you, or the first wire),
`update` (an update's own, before it changed anything; `update-scoped` when
it covers the one service updated), `upgrade`, `rotate` (before
rotate-secrets). With a service
(`backup list radarr`) a column shows its version in each point, and which
one `rollback` would take.

## update --dry-run

```
OK nothing to pull: every service runs the build the stack ships (29)
```

Each service whose running build differs from the one the stack names gets
a line — `radarr: would pull lscr.io/linuxserver/radarr:…@sha256:… (now
6.0.4.10291)` — and the rest are counted. The builds come from the stack's
code: until a stack upgrade moves them, there is nothing to pull. Held
services are skipped and say so.

## leak-test

Each check prints `OK` (proven), `FAIL`, or `WARN UNPROVEN:`. Any `FAIL` stops the VPN'd
services (gluetun stays up to look at); only `up` starts them again, after
its own run passes. `UNPROVEN` is not a pass: something could not be checked
(an outside service did not answer, the tunnel came back mid-proof) — run it
again. `--killswitch` adds the disruptive proofs: the tunnel dropped, then
gluetun stopped.

## notify test

Sends one message to each stream (`ops`, `users`) — or one: `notify test
ops`. Each arriving is the proof; `notify status` shows where each stream
goes.

## recycle

```
  arr                 files       size  oldest in
  radarr                 12     48.1GiB  21 Dec 09:14
```

What each arr has moved to its recycle bin instead of deleting, and the
oldest file there. The arrs empty it themselves after `RECYCLE_DAYS`;
`recycle empty [<arr>] [--older-than <days>]` empties it now (it shows what
goes and asks first).
