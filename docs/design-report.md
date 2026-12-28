# Design: the report — a machine-readable status of one install

*Status: **agreed** (15 Dec 2026, the owner's), reviewed the same day by its
first consumer (an external watchdog that watches several installs). **Built
(15 Dec 2026, as `1-draft`):** lib/report.sh, lib/report-heartbeat.sh, the
schema in docs/report.schema.json; the probe through the edge and the
checksums' last cycle in `maintenance` since. **Second review (28 Dec 2026,
the same consumer), built:** `seq_epoch`, the identity in restore points and
`report new-id`; an unavailable section makes a report warn; the CPU's own
temperature; `maintenance.affected`; the cap enforced (`truncated`); the
schema holding each kind to its contents; doctor's check for a report or
heartbeat that stopped; example payloads. Not yet: doctor's stable check
IDs. Read-only and off by default. A general interface — any receiver of a
JSON POST can use it; the watchdog is its first. It stays
`mediastack.report/1-draft` until that consumer has built and tested against
it, then is frozen as `mediastack.report/1` (additions only after).*

The stack's people-facing streams (`ops`, `users`) say what happened in
words. The report says the same things as data, for dashboards and for a
watchdog watching many installs: one JSON document, pushed to an address the
owner chooses, plus the same numbers in Prometheus's text format.

## 1. Kinds

Every payload is JSON with one envelope; `kind` tells them apart.

| Kind | When | Holds |
|---|---|---|
| `heartbeat` | Its own timer, every 60 s by default (`REPORT_HEARTBEAT`) | The envelope alone. Runs none of the report's code, so a broken report still beats: a heartbeat with no report means the reporting broke; neither means the host or its network is down. |
| `report` | `REPORT_SCHEDULE` (hourly by default; a watchdog may set 5 minutes) | Every section (section 3) |
| `event` | As the stack sends an alert to `ops` | The alert as data: severity, source, title, body, its own time. No second set of alert rules: what counts as a failure stays the stack's one judgement. |

Envelope: `schema`, `kind`, `install_id` (a random UUID made once, kept in
`local/`), `label` (optional, the owner's), `seq` (a counter for each kind,
kept across reboots, taken when a payload is sent — a gap is a missed one; a
report only shown, never sent, carries `null`), `seq_epoch` (a random UUID made
when the counters start: a `seq` back at 1 under a new epoch is a restart, not
a replay), `boot_id`, `sent_at` (UTC, ISO 8601, `Z`). A report adds `status`
(the worst of its sections: ok, warn, fail — and a section `unavailable`
counts as warn: a part not read is never reported as fine), `unavailable`
(the sections it could not read) and `truncated` (section 2, the cap).

Examples of every kind — a heartbeat, an event, a report healthy, failing,
under maintenance, trimmed and minimal — are in `docs/report-examples/`; a
test builds each and fails when an example's shape differs from what the
stack sends now.

**Identity and its counting.** The ID and the token are in every full
restore point (`report-id`, `report-token`, mode 600, beside `env`, which
already holds every secret the stack has). `restore --all` puts the ID
back, so a rebuilt host reports as the install it was; its counters start
again under a new epoch. The token: the newest wins. A restore keeps the
install's own when it has one — a point's may be one rotated out since — and
brings the point's back only where there is none (a rebuilt host). Unlike
the apps' keys, no database needs the old one.

**Re-enrolling** (a rebuilt host, a token refused): the receiver issues the
install a token, `report set` takes it and sends a report at once. A refused
token (HTTP 401 or 403) is a doctor failure at once — not after 3 failed
sends, as a receiver that is down is — naming the fix. A clone is another matter: the stack cannot tell a copy
from a restore, so a clone runs `report new-id` (a new ID, its counting from
1 under a new epoch) and gets its own token from the receiver. Two live
streams on one ID are the receiver's to flag.

## 2. Delivery

- An HTTPS POST of the raw JSON (`Content-Type: application/json`) to
  `REPORT_URL`, with a bearer token kept in `local/` (mode 600), never in
  `.env` and never on a command line. Plain `http://` only to a private or
  tunnel address (RFC 1918, 100.64.0.0/10): the tunnel encrypts it. Any other
  `http://` is refused.
- The same report written to `local/report.json`, and its numbers to
  `local/metrics.prom` (section 6), for readers on the host.
- Not through Apprise: it wraps a message as a string in its own envelope,
  and chat targets cap the length.
- A failed send is said with its HTTP status and counted; doctor warns after 3
  in a row (reports and heartbeats each). No retry loop: the next payload
  replaces the missed one; `seq` shows the gap.
- A timer that stops sends nothing, so it never counts a failure: doctor
  fails when the report's or the heartbeat's timer is not running, its
  last try is more than 3 of its intervals old (systemd's own reading of
  the schedule), or it has been active that long and never tried once.
- **The cap: 64 KiB, enforced, in bytes** (not characters: accented text is
  more bytes than it looks). Over it, detail goes, the least telling
  first — log-error counts per app, each app's samples, doctor's findings,
  the disks, the roots, the apps, the containers — each list emptied and
  named in `truncated`. Never the envelope, the overall status,
  `unavailable`, or any section's `status` and counts. Still over: the
  minimal report — each section's `observed_at`, `source` and `status`
  alone, `truncated: ["*"]` — still over (only an outsized value could do
  it), it is sent and said. `REPORT_LABEL`, the one free text it keeps, is 64
  bytes at most: longer, no report is sent and doctor fails.
  `local/report.json` keeps the whole one.
- **The token** is changed by the receiver issuing a new one, `report set`
  taking it, and the receiver revoking the old.
- One way only. Nothing a receiver says changes what the stack does; the
  report is never a control channel.

## 3. Sections of a report

Each section carries `observed_at` and `source` (live, doctor, smart, backup,
apt …) and its own `status`. A section that cannot be read is
`"status": "unavailable"` with a reason — never left out. A value not known is
`null`, never `"unknown"` and never 0.

| Section | Holds |
|---|---|
| `mediastack` | channel, commit, env schema, whether an update is waiting |
| `host` | os, kernel, uptime; cpu (cores, load, `usage_pct` averaged since the last report from `/proc/stat` counters, steal, throttle events and `throttle_time_ms` — Intel only, `null` elsewhere); memory (total, available, pressure, swap); temperatures: `cpu`, the CPU's own sensor (Intel's `coretemp` package, the hottest socket's; AMD's `k10temp` or `zenpower` Tdie, else Tctl), named in `cpu_sensor`, `null` without one (most VMs), and `max`, the hottest sensor of any kind (a drive can be it); failed units; OOM kills this boot |
| `storage` | per root (config, data, backup, each extra library): `expected`, `mounted`, read-only, total, used, `available_bytes` (not total − used: reserved blocks) |
| `smart` | per disk (named `disk1` …, in a stable order of doctor's keys, never by serial or path): verdict, temperature, counts, NVMe wear, the last short test, long-test coverage — from doctor's last reading, never a new one |
| `containers` | every container the stack expects, found or not (`"state": "missing"`), state, health, restarts (since the container was made), image, memory and its limit |
| `app_health` | per running app, its newest sample (every 15 minutes): `cpu_pct` (of one core), `memory_bytes`, `pids`, `memory_limit_bytes` — numbers only; doctor's section holds the judgements (docs/design-host-health.md, "Each app") |
| `log_errors` | per app with errors read: kinds `waiting` for acknowledgement (`back_again`: a burst, creep or return among them), `acknowledged`, `fatal_24h`, `new_24h` — counts only, never the lines (they can hold paths and names) |
| `applications` | per enabled app: its own healthcheck — a running container is not an answering app — and `edge`, the probe through the edge (its public name's first label, the HTTP code, the time; `null` for an app with no route) |
| `doctor` | its last run: complete or not, counts, its fails and warnings (section, status, message; `id` once a check has one) |
| `updates` | system updates waiting (security ones counted), reboot required, mediastack's own update |
| `maintenance` | the lock (`held`, `by`, `since`); `affected`, the services maintenance has stopped (a backup's stop marker; `[]` none; `null` the lock held and the stack cannot say which — unknown, never none); the limits the stack knows (`CHECKSUM_MAX_HOURS`, `SMART_WINDOW_MIN` …); the next scheduled windows; the last backup, manifest, checksums cycle and update night, each with its outcome; failed timers |

No `maintenance_until`: the stack cannot know when a run ends, and would be
making a number up. A watchdog caps the quiet itself from `since` and the
limits: a lock held past them is an alert.

## 4. What it never does

- It never takes the maintenance lock, and never waits for it.
- It never wakes a sleeping disk: SMART comes from the last reading; space
  from `statfs`.
- It costs little: each report carries its `assembly_ms`, and a test fails it
  past its budget.
- No secrets: built from an allowlist, every field written by name; nothing
  copies `.env`, compose files or the apps' settings. Doctor's messages go
  through `support`'s redaction. No hostname, IP address, MAC, serial or disk
  path.

## 5. The schema and its stability

`docs/report.schema.json`, a JSON Schema; CI generates a report, a heartbeat
and an event and validates each. It holds each kind to its contents: a
`report` without its sections, `status`, `unavailable` or `truncated`, or an
`event` without its event, is invalid — an empty report never reads as a
healthy one. Under 64 KiB (section 2). Consumers ignore fields
they do not know. Adding a field, section, kind or doctor `id` keeps v1. A
rename, a removal or a type change is v2, and an install keeps sending v1
(a `REPORT_SCHEMA` setting, added with v2) for one release cycle while consumers move. Stable: section
and field names, counts, metrics, container names. Doctor's message text is
for people and is reworded often: not a key.

## 6. Metrics for Prometheus

The same run writes `local/metrics.prom`: every number in the report, with
stable names (`mediastack_disk_available_bytes{root="data"}`,
`mediastack_container_up{name="jellyfin"}`,
`mediastack_doctor_findings{status="fail"}` …). One assembler, two outputs:
the JSON for push and fleets, the metrics for a Prometheus (the monitoring
shard after the MVP reads them through node_exporter's textfile collector).

## 7. Settings and verb

`REPORT_URL` (empty: off), `REPORT_SCHEDULE`, `REPORT_HEARTBEAT`,
`REPORT_LABEL`. `report show | send | test | set | new-id | off` — `set` asks
for the URL and the token, starts the timers and sends the first; `new-id`
gives a clone its own identity; `off` stops both timers and removes the
token. Two timers, installed and removed like
the stack's others. A receiver that wants daily summaries makes them from its
own history: the stack keeps none to summarise.
