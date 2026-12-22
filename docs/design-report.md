# Design: the report — a machine-readable status of one install

*Status: **agreed** (15 Dec 2026, the owner's), reviewed the same day by its
first consumer (an external watchdog that watches several installs). **Built
(15 Dec 2026, as `1-draft`):** lib/report.sh, lib/report-heartbeat.sh, the
schema in docs/report.schema.json. Not yet: the probe through the edge
(`applications[].edge` is null), doctor's stable check IDs, the checksums'
last cycle in `maintenance`. Read-only and off by default. Its schema
lands on unstable as `mediastack.report/1-draft` and is frozen as
`mediastack.report/1` at promote, once its consumer has built against it.*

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
report only shown, never sent, carries `null`), `boot_id`, `sent_at` (UTC, ISO 8601,
`Z`). A report adds `status` (the worst of its sections: ok, warn, fail) and
`unavailable` (the sections it could not read).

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
| `host` | os, kernel, uptime; cpu (cores, load, `usage_pct` averaged since the last report from `/proc/stat` counters, steal, throttle events and `throttle_time_ms` — Intel only, `null` elsewhere); memory (total, available, pressure, swap); the hottest sensor; failed units; OOM kills this boot |
| `storage` | per root (config, data, backup, each extra library): `expected`, `mounted`, read-only, total, used, `available_bytes` (not total − used: reserved blocks) |
| `smart` | per disk (named `disk1` …, in a stable order of doctor's keys, never by serial or path): verdict, temperature, counts, NVMe wear, the last short test, long-test coverage — from doctor's last reading, never a new one |
| `containers` | every container the stack expects, found or not (`"state": "missing"`), state, health, restarts (since the container was made), image, memory and its limit |
| `app_health` | per running app, its newest sample (every 15 minutes): `cpu_pct` (of one core), `memory_bytes`, `pids`, `memory_limit_bytes` — numbers only; doctor's section holds the judgements (docs/design-host-health.md, "Each app") |
| `log_errors` | per app with errors read: kinds `waiting` for acknowledgement (`back_again`: a burst, creep or return among them), `acknowledged`, `fatal_24h`, `new_24h` — counts only, never the lines (they can hold paths and names) |
| `applications` | per enabled app: its own healthcheck — a running container is not an answering app — and `edge`, the probe through the edge (`null` in the draft: it comes before the schema is frozen) |
| `doctor` | its last run: complete or not, counts, its fails and warnings (section, status, message; `id` once a check has one) |
| `updates` | system updates waiting (security ones counted), reboot required, mediastack's own update |
| `maintenance` | the lock (`held`, `by`, `since`); the limits the stack knows (`CHECKSUM_MAX_HOURS`, `SMART_WINDOW_MIN` …); the next scheduled windows; the last backup, manifest and update night, each with its outcome; failed timers |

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

`docs/report.schema.json`, a JSON Schema; CI generates a report and validates
it. Under 64 KB (doctor's fails and warnings only). Consumers ignore fields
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
`REPORT_LABEL`. `report show | send | test | set | off` — `set` asks for the
URL and the token, starts the timers and sends the first; `off` stops both
timers and removes the token. Two timers, installed and removed like
the stack's others. A receiver that wants daily summaries makes them from its
own history: the stack keeps none to summarise.
