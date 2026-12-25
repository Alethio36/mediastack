# Testing

Four layers, from cheap to slow: the checks CI runs on every push, the
config matrix inside them, the install matrix that installs one
configuration after another on a test box overnight, and the soak harness
that simulates days of use on one.

## CI: every push

`.github/workflows/lint.yml` runs shellcheck over every script
(`scripts/lint.sh` — run it locally: it says when your shellcheck is not
the version CI runs, which reads the code differently), then each
`scripts/test-*.sh` and `scripts/check-*.sh`. Each test's header says what it
proves; run one locally from the repo root (`scripts/test-wire.sh`). A test
stubs Docker and the apps' APIs, so nothing in it needs a running stack.

Before a push, `scripts/ci-local.sh` runs every step of the workflow the way
CI does — read from `lint.yml`, so a step added there runs here too — and
lists every failure at the end instead of stopping at the first
(`--fail-fast` stops, as CI does; `--only REGEX` reruns some). A
hand-picked list of tests missed a step that is not a test
(`gen-answers.sh --check`), and CI stayed red for three pushes (2 Dec 2026).

A few render the compose config and need `docker compose` — the standalone
plugin renders without a daemon: `test-render`, `test-snapshot`,
`test-matrix`, `test-env-fuzz`. `test-snapshot` compares generated files with reviewed
copies; when a change to them is intended, review its diff, then
`scripts/test-snapshot.sh --bless` and commit the new copies with the code.

Some tests hold a contract rather than one behaviour. `test-questions` runs
whole questionnaires with failing shims on PATH for sudo, docker, useradd
and the rest — a question that acts instead of asking fails it — and fails
a `*_PASSWORD` setting no service declares as a login. `test-certs` builds a
real root, intermediate and leaf with openssl and runs your-own-certificate
checks against them.

Rules these taught, Nov 2026:

- **A snapshot fixture pins every generated secret** in its `env.set`
  (`MEILI_MASTER_KEY=fixture-secret-…`, `GLUETUN_CONTROL_APIKEY=…`), or the
  generated files differ on every run.
- **The pipe rule holds in tests too**: never `producer | grep -q` — `grep -q`
  exits early, the producer can die of SIGPIPE, and under `pipefail` the
  check fails by timing (a function body over 4 KB did, in a fresh clone).
  Write `grep -q PATTERN <<<"$(producer)"`. `test-pipes` holds `scripts/` to
  it as well as the stack.
- **A check of a fail-safe path runs the code the way it runs live**: a
  function that reports a failure is tested under `set -Ee` with an ERR trap,
  since that is where an empty `grep` once ended a whole `wire`.
  `test-reasons` holds every reason function (`*_why`, `*_reason`,
  `*_problem(s)`, `*_hint`) to that: empty input, everything unreachable,
  return 0. A new one is picked up by its name — and so is every getter whose
  header promises `""` when there is nothing (unless it names an rc of its own).
- **The code under test runs as a run runs it — outside a condition.** In
  `f || fail_`, `if f`, `! f` or a `[[ "$(f)" … ]] ||`, bash ignores
  `set -e` inside `f`, subshells included, even when `f` sets it again: a
  failure a real run stops on passes there (the questionnaire's, configure's
  and the answers file's tests could not see one, until Nov 2026). Call it
  with `as_run` (`scripts/testlib.sh`: set -eE and the ERR trap in its own
  subshell, the status in `RC`, the output in `OUT`), plainly, and check
  `RC` after; a runner of a test's own sets the same rules and records `RC`.
  `scripts/check-test-runners.sh` fails a runner called in a condition. A
  plain `x=$(f)` keeps `set -e` when `f` sets it.
- **A `grep` that may find nothing is an answer, not a failure — say so.**
  In a pipe under `pipefail`, or as an assignment's `$( )`, its "no match"
  (exit 1) ends a run; a fallback written after it (`${x:-default}`) is
  never reached. Read the result as `x=$(grep …) || [[ $? == 1 ]]` — no
  match is fine, an unreadable file still fails (`uid_max`, `lib/common.sh`,
  was eight copies of the pipe until Nov 2026).
- **New checks are mutation-checked** before they count: break the code they
  guard, see them fail, restore it.
- **CI's runner is not your machine.** It runs gawk 5.3 (a gawk bug there
  crashed the audit parser that passed on mawk), it has a real `sudo` and
  real processes (a check that fell through to the host's `sudo readlink` on a
  made-up pid failed when that pid existed), and it is slower (a check made a
  restore point exactly 120 hours ahead and read 119h a second later). So: a
  test's stubs stay in place until its last check, and a time-based check sits
  well inside a boundary, never on it. `test-audit` runs every awk installed:
  install gawk to run it the way CI does.

`stable` moves only through `scripts/promote.sh`: it waits for CI to be green
on exactly the commit it fast-forwards to. With no argument that is
unstable's tip; `scripts/promote.sh COMMIT` promotes a commit on unstable
behind its tip — what an overnight tested, when unstable has moved on since
(a hash only; one not on unstable is refused). If the push of `stable` fails, it
puts you back on `unstable` and GitHub's `stable` is unchanged: run it again.
It waits up to 45 minutes for CI (a full run takes over 20). A GitHub
call that fails is tried again, five times 30 seconds apart; failing
throughout, it promotes nothing and says so. It calls the API signed in
when it can — `GITHUB_TOKEN`, else `gh`'s login (`gh auth login`) — because
the anonymous limit of 60 calls an hour runs out over a few promotes; the
token reaches curl in a file, never on its command line. When this machine cannot reach
GitHub's API at all (Git Bash's curl on the workstation could not start its lookup
thread, Dec 2026), its steps by hand are the same bar: CI green on the commit
in the browser, then
`git fetch -q origin && git checkout -q -B stable origin/stable && git merge -q --ff-only origin/unstable && git push origin stable; git checkout -q unstable`.

## Upgrading from any version

`scripts/test-upgrade-path.sh` (CI) takes the `.env.example` of every schema
the history shipped (0 to the one before today's), runs today's migrations on
it in a scratch copy of the repo, and requires each to arrive at today's
schema, pass validation, have every service's UID after provisioning's
self-heal, hold no setting the schema does not know or knows as retired, and
render. It also requires every migration step and every entry of the lists of
what older versions left (`NET_LEGACY`, `NOTIFY_LEGACY_TAGS`) to stay. It needs
the whole history (CI checks out with `fetch-depth: 0`).

## Every .env value works or is refused

`scripts/test-env-fuzz.sh` (CI) puts a hostile corpus — quotes, `$`, backticks,
`#`, spaces, tabs, unicode, a 4 KB value, out-of-range numbers, malformed
addresses — through every type the schema uses, written as the stack writes it
and as a hand edit would: each is accepted, or refused in one message naming
its key, never with a shell error and never showing a secret. Every address
or range the network types accept goes through `up`'s address math without a
shell error. Then, for the settings a person sets that compose reads, the most
hostile value each type accepts goes through the `up` order on the portal
fixture: it must render and reach compose exactly as written. It found the
network settings typed as free text (a typo reached `up`'s address math), a
root path with a colon breaking compose's mounts, and NPM's admin address
typed as a host name where compose needs an IP.

## The speed budget and the coverage map

`scripts/check-forks.sh` (CI) counts the forks and execs of `help` and of one
answers-file configure run with strace, the fewest of three runs, each against
a budget written in the script. A `jq`, a `grep` or a `$( )` more per call
fails it. Work bash does without a process is not counted: time that on the
box. Over budget: find what forks in the strace log it names; a real need
raises the budget in the same commit, with the reason. Well under: it says
so — lower the budget, so it keeps the gain.

`scripts/coverage.sh` (by hand, ~15 min) runs every test and lists the
functions none of them ran: every bash the tests start records each function
it returns from. Function level: one run of a function counts it. Read its
list before writing tests for an area — that is where a bug no test sees
lives.

## The config matrix

Testing on an "everything" install hides a service that needs another one it
does not pull in: everything is always there. `scripts/test-matrix.sh`
renders every service on its own, with what `resolve_deps` adds (the VPN for
the arrs, Jellyfin for Seerr and Wizarr), plus the shipped default set and
everything at once. It also checks that `resolve_deps` answers service names
only — its notes once landed in `COMPOSE_PROFILES`, and `.env` validation
then refused every command.

Code-level dependencies are covered by `test-wire`: every wire step and
credential rotation first checks its service is enabled, and nothing a wire
step calls can end the whole run (see
[adding-a-service.md](adding-a-service.md#its-code)).

## The install matrix (test box only)

`scripts/test-matrix.sh` renders shapes; `scripts/matrix.sh` installs them.
Each answers file in `scripts/fixtures/matrix/` (`scripts/matrix.sh --list`
names them and what each covers) is installed unattended on the test box,
judged, nuked, and the folder reset for the next — overnight, one pass after
another. A pass is judged on:

* the install: exit 0, every step done, no FAIL line beyond the known ones
* `doctor` and `wire --verify`: nothing beyond the known (no indexers on a
  fresh install; Wizarr's API key, made in its UI only)
* `leak-test`: every check proven; containers: all running, none
  unhealthy, none restarted
* its churn (`# churn: SVC…` in the fixture): each disabled and enabled
  again, then judged again — what disable took out comes back
* nuke: exit 0; no container, network, volume, unit, failed unit, timer
  stamp or running `mediastack.sh` of the stack's (a host left so gets one
  nuke more, and the run stops if that does not clean it); nothing the
  footprint registry lists (nuke's own closing check); nothing in `/etc`
  changed by the pass (every path and checksum, before and after — never
  contents; `KNOWN_ETC` names what changes by design); and the folder a
  clean clone again (`git status --porcelain --ignored` empty — a reset it
  cannot make stops the run, since the next pass would start from it)

```
# the VPN's lines only, yours alone — the fixtures never hold a secret
( umask 077; grep -E '^(VPN_[A-Z_]+|WIREGUARD_[A-Z_]+|OPENVPN_[A-Z_]+|NORDVPN_TOKEN)=.' ~/answers.env > ~/matrix-secrets.env )
scripts/matrix.sh --test-box --secrets ~/matrix-secrets.env --edge ~/matrix-edge.env --until 17:00
tail -n 5 ~/matrix-*/progress.log        # where it is, from any session
cat ~/matrix-*/summary.txt               # the verdict, when it is done
scripts/matrix.sh --stop                 # end it after the current pass
scripts/matrix.sh --stop --now           # end it at once: the box left clean (stack nuked, folder reset)
                                         # also after a power cut: a run that died without an end, cleaned up
```

* **Two kinds of pass.** The hand-picked ones (`01-…`), each a household a
  person would choose, and the generated ones (`g01-…`): `scripts/gen-pairs.sh`
  builds them so that every pair of choices — sign-in, edge, VPN, download
  client, media server, arrs, live TV, readers, DNS — meets in at least one
  pass (docs/design-stress.md, section 1). The rules it keeps are configure's
  own: `scripts/gen-pairs.sh --discover` puts each pair of values through the
  real questionnaire and writes the ones it refuses to
  `scripts/fixtures/matrix/pairs-forbidden.tsv`; the passes are then built
  from that file, the same every time. After a change to what configure
  accepts, run `--discover` again, then `scripts/gen-pairs.sh`. CI checks the
  passes are current, cover every allowed pair, and are each taken by
  configure (`--check`, `--configure`).
* **A pass with the Cloudflare tunnel** (`# needs: tunnel`) needs `--tunnel
  FILE`: a `CLOUDFLARE_TUNNEL_TOKEN` line for a tunnel of the test box's own,
  mode 600 — never production's, whose names would then lead here. Without
  it those passes are left out, said at the start.
* **The long run** (`--long`, docs/design-stress.md): after its churn, each
  pass lives two simulated nights (`scripts/soak.sh --days 2`: the update and
  backup nights with the clock moved, judged after each) and then every
  disturbance that applies to it (`scripts/chaos-live.sh --unattended`: the
  tunnel dropped, the internet cut, the share gone empty and a reboot before
  it, DNS killed, Docker restarted, a setting changed by hand, …), each judged
  by its own outcome. For the share and the full disks it makes its own small
disks first (a 4 GiB config disk, a 4 GiB share exported over NFS to the box
itself) and installs every pass onto them, then removes them when the run
ends — about 9 GiB free on the box while it runs. `nights.log` and `disturbances.log` hold the evidence;
  the PASS lines of the disturbances go to the progress log too. faketime is
  installed before the first pass when missing. A pass then takes about an
  hour more; without `--long` a pass is what it always was.
* **Your own configuration** (`--household ~/answers-household.env`): your
  answers file, kept in your home (mode 600), runs as one more pass, with the
  test box's domain, certificate, tunnel and VPN login in place of yours —
  the box never claims production's names — and the box's folders in place
  of your roots (it tests your choices; your shares are not on the box). The preflight checks it before
  the run detaches.
* **It starts only from a clean clone** with no stack container: each pass
  resets the folder to one, so anything else in it would go.
* **It checks the first pass's answers through the real questions** before
  it detaches (a wrong token fails then, not at every pass), asks sudo once,
  then runs detached (`setsid nohup`): the session may close. A sudoers
  drop-in for the run, removed when it ends, lets the detached passes use
  sudo — a power cut leaves it, with the half-done pass's stack, the long
  run's disks and a dirty folder: **`--stop --now`** cleans all of it up
  (the newest run, when it is not running and wrote no end — nothing is
  killed, since its old session id may be another's after the reboot).
  Its ledger keeps every piece that finished: the same `--rerun` again goes
  on from there. Every other fixture's answers can be checked the same way before
  a night: `questionnaire --fresh --answers` on each, in a scratch copy.
* **Upstream passes** (a fixture's `# upstream: KIT TLS`): after the install,
  `upstream set` trusts a stand-in for the VPS on the box — its own Docker
  network for the tunnel (Traefik joins it at .2, the kit's proxy runs at .3, a
  whoami echo at .4), curl on the host for a visitor. Judged: the visitor's
  address reaches the app, a forged X-Forwarded-For never does (through the
  upstream, or straight to home's edge), Jellyfin answers through it with the
  kit's header, doctor's ingress section; with `nginx-cache`, a stream without
  a token refused, the first fetch a MISS then a HIT, and a file replaced at
  home never served from its old bytes. Then everything of the stand-in's
  removed and `upstream off`. `12-portal` goes through nginx-cache
  (terminate), `13-upstream` through a Traefik passthrough (the PROXY
  protocol), with CrowdSec at the edge; both `# needs: edge`.
* **The no-VPN pass** (`15-no-vpn`): a household with no VPN at all
  (`VPN=off`): qBittorrent, the arrs and Prowlarr with FlareSolverr, all
  outside; its leak-test is a note (nothing to test), and the generated
  passes with `vpn=none` write `VPN=off` the same way
  ([vpn-membership.md](vpn-membership.md), "No VPN at all").
* **The upgrade pass** (a fixture's `# from: REF`; `14-upgrade` from
  `origin/stable`, with the portal's answers): the stack installed at REF —
  judged only on finishing (exit 0, every step done); its FAIL lines are a
  `note:` under the pass in `summary.txt` and kept in
  `old-install-fails.txt`, never its verdict: stable's own flaws stay red
  until a promote ships their fix — then `./mediastack.sh upgrade`. Its pull comes
  from the run's own branch (the old version is checked out on a branch of
  its own that follows it), never the network: the version under test
  exactly. A fixture's `# restore: PATH...` is what the upgrade notes ask
  of an install at REF first (`git checkout -- PATH`, as its users will):
  REF's own flaw never holds back the promote that fixes it; the line goes
  once REF has the fix. Any tracked file still changed after the upgrade is
  a problem, named, with `git status` and `git diff --summary` in
  `upgrade.log` (upgrade refuses such a folder). Judged: exit 0, applied to the running stack, no FAIL beyond the
  known, HEAD the version under test, `.env` at its schema, the version
  applied recorded; then doctor, `wire --verify`, the leak test and the
  containers as after an install. A REF unknown or not behind this version
  stops the run before it starts; a REF that is this very version (a run on
  stable itself) leaves the pass out, said, unless named in `--only`. The
  old version must take the answers: keep them to keys it knows.
* **The portal pass** (`12-portal`: authentik, Traefik, every sign-in by
  LDAP and OIDC) says `# needs: edge`: it runs only with `--edge FILE`, mode
  600 — `STACK_DOMAIN`, `TLS_SOURCE=own`, `TLS_CERT_FILE`, `TLS_KEY_FILE`. A
  real certificate for the domain and its wildcard, made once and reused (a
  Let's Encrypt request a pass would meet its weekly limit; staging's is
  refused by the apps that check the portal's certificate); the domain's
  names must lead to the box. Without `--edge` it is left out, said at the
  start; the preflight checks the certificate too. From a Traefik
  `acme.json` (its certificate for the domain and its wildcard):
  `jq -r '.[].Certificates[0].certificate' acme.json | base64 -d >
  fullchain.pem` and `….key` likewise for `privkey.pem`. It must have more
  than 7 days left, or configure refuses it.
* **It runs from its own copy** (`~/matrix-<time>/tool`): a pass that checks
  out another version of the repo cannot replace the script mid-run. Still,
  **leave the folder alone while it runs** — no `git pull` there.
* **About 20 minutes a pass** on the test box (Dec 2026); a round of the
  fourteen is about 4½ hours. **`--until HH:MM`** runs rounds until then (a time earlier
  than now is tomorrow's), never starting a pass it does not expect to
  finish — its own last time this run, else the longest so far, else 45
  minutes — so the box is clean when you come back; the summary ends with
  each pass's tally across rounds (`06-…: 2 of 3 PASS`: a failure in every
  round is a finding, in one a race or a flake). `--rounds N` runs N instead.
  **`--first NAME,…`** runs those first in every round — what the batch
  under test touches. **`--stop`** ends a running one after its current
  pass. `--only NAME,…` runs some passes; `--keep-last` (with `--rounds`)
  leaves the last install standing.
* **The evidence** is in `~/matrix-<time>/r<round>-<pass>/`: each step's
  log, the run records, `/etc`'s changes, and on a problem each container's whole log,
  timestamped (`logs/<container>.log.gz`: read it with `zgrep` or `zcat`). `summary.txt` holds no secret; the install logs can — keep the
  folder yours.
* **The ledger** (`~/matrix-<time>/results.tsv`): a line for every piece of
  every pass — `install` (with doctor, wire, leak-test and the containers
  judged after it), `upstream`, `churn`, `nights`, each disturbance
  (`disturb:<name>`), `nuke` — its verdict (`PASS`, `FAIL`, `NOT-RUN`: a
  failure before it left it unreached, `N/A`: a disturbance that does not
  apply to the pass) and the commit it ran on. The newest line of a piece is
  its verdict. `services.tsv` beside it holds what each pass ran.
  `summary.txt` ends with what the ledger still owes and the one command that
  runs only that.
* **`--notify FILE`** tells a Discord channel how the run goes: started,
  each pass's verdict (a failed one with its first problems), and the end
  with what is owed — so a failure is seen the hour it happens, and its fix
  made while the other passes run. FILE is mode 600 with one line,
  `DISCORD_WEBHOOK=https://discord.com/api/webhooks/…`; the webhook reaches
  curl in a config it reads, never a command line. The start's message is
  sent from your terminal, so a webhook that refuses stops the run before
  anything starts; later, a refused post is said in `progress.log` and the
  run goes on.
* **`--rerun DIR`** runs only what that run's ledger owes, and writes its
  lines into the same ledger: a failed or unreached piece again, after an
  install (there must be a stack to judge) — its nights and other
  disturbances not; a failed install, the whole pass. **`--status DIR`** says
  what the ledger holds and what a rerun would do. **`--disturb A,B`** runs
  only those disturbances on each pass named with `--only` (no nights): for a
  fix you are still making, before the ledger's rerun.
* Its own judges are tested on a throwaway clone (`scripts/test-matrix-run.sh`).

### Fixing during validation

The long run is days. A fix must not make the passes that already passed
worth nothing — so while validating, **a fix stays inside the area that
failed**, and the rerun works out from the change what it could have
disturbed (the files changed between a pass's own commit in the ledger and
now):

| What the fix changes | What it disturbs | What a rerun does |
| --- | --- | --- |
| The harness (`scripts/`), the docs, the drafts (`drafts/`: no pass installs one) | No pass's stack | Only what failed |
| A pass's fixture (`scripts/fixtures/matrix/<pass>.answers`) | That pass | Its install and churn again, and what failed |
| A service's own folder (`services/<svc>/`) | The passes that run it (`services.tsv`) | Their install and churn again, and what failed |
| Shared code (`lib/`, `mediastack.sh`, the compose files) | Every pass | What failed — and the **final short run** over every pass is owed (said, never started on its own) |

The final short run is the whole set without `--long` (about 9 hours): what
shared code could have broken shows at install, doctor, wire, the leak test,
churn and nuke, which a short pass judges; the nights and the disturbances
already passed on code that differs only where the fix is. The rules:

1. **Fix where the failure is.** A service's bug in its folder; a
   disturbance's own flaw in `chaos-live.sh`; the matrix's in `matrix.sh`. A
   shared helper only when the bug is in it — then say so in the commit, and
   the final short run is owed.
2. **No refactors, renames or tidying** in shared code until the promote:
   each one makes the final run owed for no finding. Write it down in the
   roadmap for after.
3. **One fix batch, its blast radius named** in the commit message (harness,
   `<pass>`, `<service>`, or shared), so the rerun's plan holds no surprise —
   `scripts/matrix.sh --status DIR` before starting it shows what it will run.
4. **A fix to shared code waits** when it can: batched with the others,
   so the final short run is owed once, at the end, not after every fix.

What it found on its first night (30 Nov 2026, 22 passes, every one red) is
in the roadmap ("Finding hidden service dependencies").

## Dry runs touch nothing (live, on the test box)

`scripts/dryrun-live.sh` runs `wire --dry-run`, `update --dry-run` and
`trash-sync --dry-run` against a running stack, in a terminal, through
wrappers for `sudo`, `docker` and `curl`: every read goes through, every
write is blocked and recorded. It passes when each verb exits 0 with its
dry-run line, nothing was blocked, and `.env`, `local/` and every container
(id, start time, restarts, state) are unchanged — all but `local/runs/`,
where every run, a dry one too, keeps its record. It runs live because a dry
run's answers come from the apps — faking them in CI tests the fakes. What
counts as a write is pinned in CI by `scripts/test-dryrun-live.sh`; a write
by any other route is not seen; `curl`'s config file (`-K`, how `scurl`
passes a URL, body and headers) is judged too. Run it at the end of a batch,
beside `scripts/safety-live.sh`.

## A second run changes nothing (live, on the test box)

`scripts/settled-live.sh [--answers FILE]` settles a running stack
(`configure --answers FILE` when given — a private copy with `START=no` —
then `up`, then `wire`), and runs each again. The second `configure` and `up`
must leave `.env`, `local/` (but `local/runs/`), the host files the stack
places (units, sudoers, the panel's wrapper, `/etc/fstab`, audit rules, the
service users) and every container as they were. `wire` runs again one role
at a time, through the dry-run script's wrappers recording instead of
blocking: a settled role writes nothing. Roles that write blind (`WIRE_BLIND`)
run, unjudged. `wire --verify` asks a dry run whether anything would change;
this asks the real run — a step whose dry run reads as settled while its real
run rewrites, restarts or re-creates every time passes the one and fails this. It changes the
stack only as far as the first runs do; run it on the test box, at the end
of a batch.

## Outages: contained, reported, recovered from (live, test box only)

`scripts/chaos-live.sh --test-box [SCENARIO...]` breaks one thing the stack
depends on at a time: gluetun restarted (the VPN'd services left in its old
namespace), the tunnel's traffic dropped, every stack network cut off from
the internet, the portal's database hung, Radarr killed. For each: nothing a
VPN'd service sends gets out and no gated tool opens to a signed-out visit
while it is broken; doctor shows a new FAIL; and, once it is back, the stack
returns to its baseline — every container as it was, `leak-test --local`
passing, no doctor FAIL beyond the baseline's — on its own, with no command,
within `RECOVER_MIN` minutes (12: two of the supervisor's 5-minute runs). The
outage lasts `OUTAGE_MIN` minutes (3). A firewall drop is one chain of its
own, jumped to from `DOCKER-USER`, the LAN and private ranges exempt; it and a
paused container are undone on any exit. A scenario that does not recover
stops the run and leaves the box as it is to look at. CI proves the rules and
the refusals (`scripts/test-chaos-live.sh`). Takes 30-60 minutes: use tmux.

## What grows (live)

`scripts/drift-sample.sh` takes one read-only snapshot of everything that could
grow — each container's memory, processes, open files and log (with its own
log cap), each app's config folder, every root's filesystem and Docker's, the
host's memory and journal, Docker's images, dangling images and build cache,
and the stack's piles (restore points, pre-update points, manifests, audit
days against their retention; backups, `local/`, run records, state) — one
`EPOCH SERIES VALUE LIMIT` line each, `NA` when unreadable.
`scripts/drift-report.sh` judges the samples: any `NA` fails, a value past its
limit fails, and over at least 24 hours (`--min-span`) a series whose thirds
rise by more than its own swing grows — a FAIL when it reaches its limit
within 180 days, or, with no limit, when it grows more than 5% a day. Flat,
noisy, levelled-off and sawtooth series pass; a pile grows to its retention by
design and is judged by that limit only. CI pins the judge on generated series
(`scripts/test-drift.sh`). `scripts/drift-live.sh --hours N` samples every 15
minutes and reports at the end: an hour proves every series reads on the box;
48 hours and more is the long-term validation step (docs/roadmap.md). `soak.sh`
samples at each simulated day's end and fails on a pile past its retention, a
log past its cap, or a series it cannot read.

## The stack from outside (live, read only)

`scripts/audit-live.sh [--census MINUTES]` looks at a running install as an
outsider would, and changes nothing in it: what answers on the host's
network against what should (ssh and the edge only, with a domain); every
Traefik route without a sign-in — behind the gate it must stay shut — and
again with made-up identity headers (`X-Mediastack-User`, `Remote-User`, …),
which must change no route's answer; who the containers talk to on the
internet for MINUTES (15 by default; a day's run keeps its SSH session
open — sudo's ticket is that terminal's), with the names asked, so every
phone-home left is explained or switched off; gitleaks over every branch's
history (redacted); and who may read `.env`, the config root, the backups
and the certificate's key. `~/audit-<time>/summary.txt` marks each line
FINDING (fix or file it), REVIEW (a person decides) or OK, and ends with
what needs another machine: a port scan from the LAN, the LDAP route refused
from the LAN, and a torrent IP check in qBittorrent.

## Moving the pins (test box)

Every image line in `services/*/compose.yml` is pinned to a version and its
digest, and CI refuses one that is not (`scripts/pins.sh check`). Until
Renovate does it, the owner moves them by hand, on the test box:

```
scripts/pins.sh collect > ~/pins.tsv     # the version it last ran, the newest pulled, the tag and digest to write
cut -f3,7,8 ~/pins.tsv | column -t       # what moved: read those releases' notes
scripts/pins.sh apply ~/pins.tsv         # on the workstation's clone: every line, or none
```

A version tag is written only when upstream has that tag at the same digest;
otherwise the line keeps its tag (`latest` included) and the digest decides.
An image that should not move yet keeps its row's old tag and digest — edit
the row before `apply`. Then the usual: CI, the test box, promote.

## The soak harness (test box only)

`scripts/soak.sh` simulates days of use. Each simulated day runs the stack's
night jobs — the record of the host's own address, manifest, update and
backup, whichever timers are enabled, on
the days and times their `OnCalendar` gives (systemd reads it, so a weekly
update lands on its day) — with the clock moved forward by `faketime`, in
transient units named like the real ones, so the script behaves as on a real
night. Before the simulated days, each enabled timer's real unit runs once at
the real time. After each day it judges:

* every night job exited 0
* `doctor`: no FAIL line beyond the known file, no notification stream whose
  last send failed
* `wire --verify`, at the real time: no drift
* `scripts/safety-live.sh`, at the real time: the full `leak-test` and the
  edge's safety rules — every FAIL and every UNPROVEN check is a problem (a
  known pattern can name an expected one, e.g. a rate-limited checker)
* containers: all running, none unhealthy, no restart count went up
* restore points: no more than the retention keeps

**It leaves restore points, manifests and state dated in the future. Run it
only on a box you revert afterwards.** It refuses to start without
`--test-box`.

```
sudo apt install -y faketime tmux
echo 'No indexers' > ~/soak.known          # doctor FAILs expected on this box
scripts/soak.sh --plan --days 7            # the simulated schedule, nothing run
tmux new -s soak                           # survives a dropped SSH session
scripts/soak.sh --test-box --days 7 --known ~/soak.known
```

* **Take the box's snapshot first**, and revert to it afterwards. **After a
  revert, wait before running anything:** the box's clock jumps forward, and
  every `Persistent=true` timer (backup, update, the leak checks) catches up
  at once and holds the stack — `systemctl list-units 'mediastack-*'
  --state=activating,active` shows nothing but timers when it is done.
* **The leak checks run on the real clock meanwhile** (every 5 minutes, the
  full run hourly): a command the soak runs waits up to 2 minutes for one
  that holds the stack.
* **Run it in tmux.** A dropped SSH session would otherwise end it; `nohup`
  does not do, because sudo remembers the password per terminal.
* **About 1–2 hours for 7 days** (Nov 2026) — each backup stops the stack and
  restarts the VPN group through the leak gate's full run, and every day runs
  `safety-live` — and a couple of ops notifications per simulated day.
* **Every judge prints its verdict, a pass included** (`doctor: ok`,
  `wire --verify: no drift`, `safety-live: ok`): a missing line means a check
  did not run.
* **The log is `~/soak-<time>.log`.** Copy it off before reverting, or it goes
  with the snapshot. A failed run also keeps its evidence before the apps
  rotate it away — every stack container's log and the apps' own log folders
  — in `~/soak-<time>-evidence/<day>/`: copy that off too. The known file's entries that matched nothing are listed,
  so a stale one surfaces.

**Not covered:** only the script's own clock moves. Anything it runs through
`sudo`, and the containers, see the real time, so a check that reads a
timestamp they wrote is judged against the real time. `curl` keeps the real
clock too (`FAKETIME_SKIP_CMDS=curl`): moved, it judged an app's fresh session
cookie already expired and dropped it — Deluge took the login, then refused
the next call, and the update night's own `wire --verify` reported drift that
did not exist (proven Oct 2026). The daily `wire --verify` runs at the real
time as well.

**What it has found so far** (first run, Oct 2026): every full update
recreated gluetun's whole VPN group whether or not gluetun changed;
trash-sync then reached the restarted tunnel before its DNS served, and
recyclarr deleted its guide copy; Prowlarr kept "all indexer proxies are
unavailable" in its health list after a passing test. All three are fixed.

**Stages still to build** (roadmap, the pre-alpha rollout): synthetic media
through the arrs' imports, a daily mishap (gluetun killed, a full disk, drift,
a reboot), and the presets live — each from a fresh install.
