# Design: run records and the support bundle

*Status: agreed (13 Nov 2026), MVP plan step 2. Part 1 (run records) built
and proven live on the test box (13 Nov); part 2 (the failure notice from the
record, doctor's unfinished runs) built and proven live (13 Nov). Part 3 is
built in two: 3a — `support` with the system stamp, the install, settings,
the stack, what is in progress, doctor, wire --verify, run records, the
redaction and its final check, the summary and the warning (built and proven
live, 13 Nov, then trimmed after reading two live bundles); 3b — reachability
and `--logs`, `--custom`, `--host-events` (built and proven live, 13 Nov).
Part 4 — each service's facts: the mechanism and authentik, Jellyfin, the arrs
and Prowlarr, qBittorrent, Seerr, gluetun, Navidrome and Traefik (built, not
yet proven live); every other service folder says `# support: nothing yet`,
its facts to come as it is validated (MVP step 13).
Each part is proven live before the next.*

## Why

- **What happened is lost.** A run's output lives in a terminal, the panel's
  page, or the journal (timers): a dropped SSH session, a closed tab or a
  rotated journal takes it. Found live (Nov 2026): `logs` shows the last 100
  lines, which hid authentik's first start; a failed timer's notice quoted
  sudo's audit lines, home paths included, instead of the run's own words.
- **Helping someone means their output.** Today that is "paste what you
  see", which is partial, and nobody knows what in it is a secret.
- **The install matrix (step 13) needs it.** Many unattended installs are
  triaged from their records, not watched.

## Goals

- **Every run is recorded, whoever starts it** — a terminal, the panel, a
  timer, the boot guard — in one place, `local/runs/`. No new host footprint.
- **A record never changes a run.** Same output on screen, same exit code,
  same prompts; a full disk or an unwritable record does not stop the run.
- **The bundle holds nothing secret and is read before it leaves.** Built
  from an allowlist, checked against every secret the stack knows, written
  as one plain-text file the owner reads first. Nothing is ever sent by the
  script.
- **No new settings.** Fixed retention, no `.env` keys.

## Run records

### What is recorded — **agreed**
One file per run: `local/runs/<YYYYmmdd-HHMMSS>-<verb>-<pid>.log`, mode
0600, owned by the repo's owner (`repo_owned`, as for everything in
`local/`), git-ignored with `local/`. Beside it, under the same name, a run's
data where it has some, pruned with it: `<record>.json`, doctor's findings
(docs/design-host-health.md, section 6), and `<record>.events.jsonl`, one
line per notification the run sent — stream, type, title, body, and whether
it arrived.

```
# mediastack run
verb:     wire --dry-run
commit:   5e146a8 (unstable)
by:       terminal | panel | timer mediastack-people | boot guard | other
started:  2026-11-12T21:46:32-08:00
---
21:46:32 …everything the run printed, stdout and stderr, colours stripped,
21:46:33 each line stamped with the stack's local time (TZ)…
---
exit:     0 after 412s
```

- **Every line is timestamped** in the record, and on screen at a terminal
  (*23 Nov 2026*: a 400-second wait read as a hang — the screen's lines carry the
  record's times, in the stack's zone; a prompt is left unstamped, since
  readline's line editing counts from column 0; the panel and a pipe get the
  output as it was). Long health waits also say who they still wait for, every
  30 s, and a failed one shows the service's own words: its log's last error
  lines, else its last lines (`wait_verdict`, `verdict_evidence`). Both root
  causes found on 12 Nov came down to ordering between components (authentik's
  OAuth2 blueprint against our first pass; people-sync against Navidrome's
  `createAdmin`), which a record with only a start and an end cannot show.
  Bash stamps the lines itself (`printf '%(%T)T'`): no extra tool. The header
  gives the UTC offset, since container logs are in UTC.

- **by** is read, not guessed: a terminal on stdin; `SUDO_USER=olivetin` for
  the panel (its wrapper runs `sudo -n mediastack.sh …`); the unit's name from
  `scheduled_run`'s cgroup for a timer or the boot guard; `other` otherwise.
- **No footer means it never finished** — killed, an SSH drop, a reboot.
  Doctor names such runs from the last 7 days ("wire started 21:46, never
  finished").
- **Prompts are recorded, typed answers are not.** Only output is captured;
  stdin never is, so a typed password cannot reach a record.

### Verbs whose output is a secret — **agreed**
`credentials`, `invite`, `reset-password` and `set-credentials` print logins,
invitation links or sign-in links, and `logs` prints other people's activity
(and `logs -f` never ends). Their record keeps the header and the footer only
(`output: not recorded — …`), listed in `RUNS_HEADER_ONLY`. *As built:* every
record is also scrubbed when it ends — each secret `.env` holds (the schema's
`secret` type, families included) becomes `<secret:KEY>` — so a verb that
prints a stored secret leaves none in its record. That replaces the CI rule
first proposed (CI cannot tell what a verb prints); the bundle's own final
check stays.

### How — **agreed**
In `main()`, before the verb runs (`run_record_start`):

```
main ── stdout/stderr ──> tee ──> the screen, byte for byte (a terminal: \r\n)
                           └────> run_stamp ──> the record, then its footer
```

- **A terminal gets `\r\n`.** A sudo in the foreground puts the terminal in
  raw mode while it runs (`use_pty`, Debian's default), and the tee lags the
  script: a line it writes then goes down a row without going back to the
  left edge — the screen stair-steps (found live Nov 2026). `\r\n` draws the
  same in either mode, so the screen's copy goes through a perl filter
  (`run_tee`); the record keeps `\n`, and a pipe or a file gets the bytes
  unchanged. The filter reads what arrives, not lines: a prompt with no
  newline reaches the screen at once.

- **One `tee` when stdout and stderr go to the same place** (a terminal,
  `2>&1`, the journal): their order is kept exactly. Otherwise one `tee` and
  one stamper each, so a program reading stdout (`list --json`, for the
  panel) gets exactly the bytes it got before, and a line of one stream never
  splits a line of the other. `tee -p`: a stamper that stops (disk full) is
  reported once and the screen carries on.
- **The footer is written by the last stamper to finish**, from the exit
  status the run leaves in `<record>.end` as it ends — so it always follows
  the last line. No `.end`: the run never finished. The run waits for its
  stampers (up to `RUNS_FLUSH_WAIT`) before it exits: a systemd unit kills
  what is left of a run once its main process exits, and once cut a
  stamper's scrub off — no footer, its `.end` and temp file left behind,
  root's (found live Nov 2026).
- **One EXIT trap.** It runs hooks (`on_exit`, lib/common.sh); a second
  `trap … EXIT` in the main shell would silently drop the footer, so CI allows
  them only in subshells. The sudo keepalive lets go of the record's pipe.
- **Signals.** Bash's EXIT trap sees `$? = 0` after a signal, so Ctrl-C, a stop
  and a hang-up are noted (130, 143, 129) and then re-raised: the run ends as
  it always did.
- **`exec` keeps one record.** The record's path and owning pid travel in the
  environment; `exec` keeps the pid, so `upgrade`'s hand-over and `install`'s
  `configure` end the record; any other process that inherits it (configure's
  questionnaire, update's `wire --verify`) writes into it and ends nothing.
  `sudo` drops the environment, so a `sudo mediastack.sh …` inside a run makes
  a record of its own.
- **The terminal.** Colours are decided before the redirect and stay. Compose
  sees a pipe, so image pulls show a line per image (as an unattended install
  always did), not progress bars — which would bury the record.
- **Root-made records** (timers, the panel) are handed to the repo's owner.
- **Cost:** about 90 ms per run (the commit, the schema read for the scrub).

### Retention — **agreed**
Pruned at each run's start: per verb and its options (`vpn-watch` and
`vpn-watch --full` count apart), the newest 20; a run that failed or never
finished is also kept for 30 days. The every-5-minutes timers (`vpn-watch`,
`frontdoor-refresh`) therefore hold 20 records each, and a failure is never
pruned within a month by routine runs. Worst case is a few MB.

### The failure notice — **agreed**
`unit-failed` quotes the last lines of the failed run's record instead of the
journal: the run's own words, without sudo's `COMMAND=` audit lines (which
carry home paths) — the 12 Nov notice showed four of them for one useful
line.

## A reboot refused while the stack is half changed (31 Dec 2026)

A reboot typed during the night's update killed it part way (the test box, 29
Dec 2026); nothing had warned. While a run has the stack half changed — a
`restore`, a `rollback`, an `upgrade` or a `rotate-secrets` (the whole run), an
update's or a restore's recreate of containers, a backup with services stopped
(that part alone) — it holds systemd's shutdown lock (`systemd-inhibit
--what=shutdown --mode=block`), and a reboot or power-off is refused, saying
which run and how to go ahead anyway (`systemctl reboot -i`). systemd 257 holds
root to it too (proven on Debian 13). The lock is systemd's alone, nothing on
disk, and it ends with the run's process however that ends (`tail --pid`: an
upgrade's hand-over keeps the pid, a `kill -9` ends it). A plain image pull or
a read-only check holds nothing: a reboot is refused only when it would leave
something half done.

What no lock stops — a power cut, the hypervisor stopping the machine, `reboot
-f`, an override — the run records catch: at boot the boot guard tells ops which
runs the shutdown cut (a signal's exit, or no footer at all), and doctor lists
them for 7 days. A restore cut off is the one to finish first.

## The support bundle

### Usage — **agreed**
```
./mediastack.sh support [--note "what went wrong"] [--logs SVC,...] [--custom] [--host-events]
```
`--note` (or, at a terminal, one question) puts the symptom at the top, so
whoever reads the bundle starts from it.

The flow: the person runs `support` and sends the file to whoever helps them
— by e-mail, or attached to a GitHub issue. So `support` writes one plain-text
file, `local/support/support-<YYYYmmdd-HHMMSS>.txt` (0600, never an archive,
under a few MB with the caps below), and then prints, without a pager
(revised 13 Nov 2026: a pager is one more thing to get stuck in):
- **what is in it** — each part and its size in lines, the parts skipped and
  why;
- **what was taken out** — how many secrets, addresses, e-mails and names were
  replaced, by kind;
- **how to read it first** — the path, and `cat` or any text editor;
- **how to get it off the host** — the exact `scp` line to run on their own
  computer (this host's LAN address, their user, the file's path), since most
  people reach the host over SSH;
- **where it may go** — e-mail stays between them and the reader; **a GitHub
  issue on this project is public**, readable by anyone, so the redaction is
  all that protects it there.

Nothing is ever sent by the script. Its very last line, in bold, is the
warning (13 Nov 2026): **PLEASE PROOFREAD IT FOR SECRETS OR SENSITIVE
INFORMATION AND REDACT ANY BEFORE SENDING** — the redaction is automatic, the
last look is theirs.

### What goes in — an allowlist — **agreed**
Each part says where it came from; a part that fails says why and the bundle
carries on.

1. **The system stamp** — enough to rule the host out, or to build one like
   it at home:
   - hardware: CPU model, cores and threads, architecture; memory and swap;
     virtualisation (`systemd-detect-virt`: a VM, a container or bare metal);
     a GPU or not (`/dev/dri`, NVIDIA), for transcoding later;
   - each root (config, data, cache, transcodes, backups): size, free space,
     filesystem, local or network, SSD or spinning;
   - software: OS and version, kernel, Docker engine, compose, storage driver,
     cgroup version, and the tools the script leans on (bash, awk, jq, curl,
     sudo: gawk 5.3 once crashed the audit parser);
   - network: IPv6 route or not, the default interface's MTU (a tunnel inside
     a small MTU fails in odd ways);
   - clocks: host time, NTP sync, the host's time zone against the stack's
     (`TZ`): a mismatch and a future-dated restore point were both bugs once;
   - boots: the last five, and how each ended — rebooted by whom (a `sudo
     reboot`), the hypervisor's guest agent, the power button, a reboot asked
     with nobody named, or no clean shutdown at all (31 Dec 2026: a nightly
     update killed by a reboot someone typed took six commands to find).
2. **The install:** commit and branch, `ENV_SCHEMA`, and `git status --short`
   (a local edit to the script), the names of the files in `custom/`.
3. **Settings:** the `.env` keys the schema marks as not secret, nothing else.
   A key the schema does not know is listed by name only.
4. **The stack, per container:** state, health and its last three checks,
   restart count, OOM-killed or not, last exit code, started at; its image's
   digest, creation date and when it was pulled — Jellyfin 12, qBittorrent
   5.2 and Seerr's v3.5 API all changed overnight. Then the stack's timers and
   failed units, the restore points (date and kind) and the pins.
5. **State markers**, names and dates only: stopped with `down`, services a
   cut-off backup stopped, a leak-gate hold, the maintenance lock and who holds
   it, pending repoints, and the state that says what happened when (the
   version applied, the last leak proof, notifications sent and failed, the
   apps' logs read). The one-time setup marks are counted, never named: some
   names carry an id (a Discord sender's is its webhook's).
6. **Reachability from the host:** for each outside endpoint the stack needs —
   `repo.jellyfin.org` (blocked twice by a LAN filter), the image registries,
   GitHub (the TRaSH guides), NordVPN's and Cloudflare's APIs, RIPEstat — the
   name's lookup and the HTTP status, each with a short timeout; and whether
   the stack's own names resolve to this host.
7. **`doctor`** and **`wire --verify`**, run fresh: both read-only
   (`dryrun-live` proves `wire --dry-run` touches nothing); `--verify` is what
   caught Jellyfin 12 resetting its transcode path.
8. **Each service's own facts** (below).
9. **Run records:** the newest 10, plus every failed or unfinished run from
   the last 7 days; each cut to its last 400 lines. A timer that runs every few
   minutes (vpn-watch, activity, people-sync, the panel's refresh) gives only
   its latest.
10. **The apps' errors** (`log-errors`): each enabled app's kinds — the shape,
   its state, when it was first and last logged, how often in 28 days. Never
   a line itself: a line can hold a title, a name or a path.

Only when asked:
- `--logs jellyfin,authentik` — each one's last 300 lines. Apps log people's
  activity (titles, client addresses), so none are included by default.
- `--custom` — the contents of the files in `custom/`. They are yours and may
  hold secrets the stack does not know, which the final check cannot catch,
  so only their names go in by default.
- `--host-events` — the kernel's OOM kills from the last 7 days and the Docker
  daemon's errors from the last 24 hours.

Left out on purpose: the rendered compose config (full of the environment's
secrets; the settings and each service's facts cover it), the whole journal
(the run records replace it), and the household's own devices — TVs and phone
apps are beyond the host's reach.

### Each service's own facts — **agreed**
A service knows what is worth reading about it and what is safe to show, so
its folder holds a `support_<svc>` function that prints read-only facts; the
allowlist for a service lives with the service. CI holds every service to
having one or saying it has nothing to add, so a new service brings its own.
To start, from the issues that needed them:
- **authentik:** version; each blueprint's path, status and last applied time
  (the 12 Nov evidence); its outposts' health.
- **Jellyfin:** version; plugins with their version and status; the
  transcode path; library paths; the proxies it trusts.
- **The arrs:** version; their own health list; root folders; the download
  client by name and category (never its password); how many indexers; the
  recycle bin.
- **qBittorrent:** version; the interface transfers are bound to (`tun0`).
- **Seerr:** version; the servers it is set up with.
- **gluetun:** provider, country, version; the last leak-test verdicts.
- **Navidrome:** version; the people record (names and states).
- **Traefik:** version; the certificate's issuer, expiry and names.

### Cost — **agreed**
A hook per service is more code in every folder; `support` takes longer
(`wire --verify` and the probes): the target is under 3 minutes, each step
with its own time limit.

### Redaction — **agreed**
Applied to the whole file after it is assembled:
- **Every secret the stack knows** — each `.env` and `local/state` value the
  schema types as a secret — becomes `<secret:KEY>`, wherever it appears.
- **The domain** becomes `example.test`, keeping its names
  (`portal.example.test`). E-mail addresses become `<email-1>`, `<email-2>`.
- **Public IP addresses** become `<ip-1>`, `<ip-2>`…, the same address always
  the same token, so "the tunnel exits at `<ip-3>`, not your ISP's `<ip-1>`"
  still reads. Private ranges (LAN, the stack's networks) stay: they explain
  routing and identify no one. The ISP's name and AS number recorded in
  `local/host-identity` become `<isp>`.
- **Paths and names:** the host user's home becomes `~`, the host user's name
  `<user>`, the host name `<host>`. Webhook and other credential-bearing URLs
  keep their host only (`https://discord.com/<redacted>`).
- **Kept:** the portal's usernames, which are often the point of the question
  (agreed Nov 2026: no personal data beyond necessities like usernames).

Then a final check, fail-loud: if any secret value still appears in the file,
the bundle is deleted and `support` stops naming the key it found. The
allowlist decides what goes in; this check only proves the redaction held.

## Out of scope
- **Sending the bundle anywhere.** No upload, no paste service: the owner
  shares the file however they choose.
- **`logs` with a longer view** (`--tail N`): a small change to `logs`, not
  part of this design; noted for the batch after it.
- **Judging.** The bundle reports; `doctor` judges. A check worth a verdict
  goes into doctor, and from there into the bundle.
- **A `runs` listing verb.** `ls local/runs` and the records' names are enough
  until someone asks for more.

## Tests (CI)
- A run is recorded: header, the output both streams carried, each line
  timestamped, the footer with the real exit code; a failed and a killed run
  look as described.
- An interactive run keeps its colours and pull progress; a verb's stdout is
  byte-identical with and without the record.
- A record that cannot be written leaves the run's output and exit code
  unchanged.
- `upgrade`'s exec continues one record, with one footer.
- Retention: 20 per verb, failures kept 30 days.
- The secret-printing verbs record no output; an unmarked verb that prints a
  stored secret fails CI.
- The bundle from a fixture install with planted secrets, domain, public
  addresses, e-mails, home path and webhooks contains none of them; a planted
  secret the redaction misses deletes the bundle and fails loud.
- Every service has a `support_<svc>` or says it has nothing to add; a part
  that fails or times out is named and the bundle still completes.
- `custom/` contents and container logs appear only with their flags.

## Live proof (the test box)
An install from `base-cert` with the answers file, then: the records of
`install`, a timer and a panel action read back; `support` on that install,
read through by eye, with `grep` for the domain, the tokens and the home path
coming back empty.

## Build order
1. Run records (capture, header and footer, retention, the secret-printing
   verbs) — proven live before step 2.
2. The failure notice from the record; doctor's unfinished runs.
3. `support`: the system stamp, the allowlist, redaction, the final check,
   the summary and the proofread warning.
4. Each service's facts, service by service.
