# Grafana — the stack's numbers over time — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 23 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`9f37182` — its report's metric names (`report_metrics`, lib/report.sh);
Grafana OSS `13.2.4`, Prometheus `3.15.1`, node_exporter `1.12.1`, the
newest releases then. **Images are tags, not digests**: the workspace it was
drafted in could not reach the registries — `scripts/check-registries.sh`
pins them when it ships. Design: docs/roadmap.md "Monitoring: Prometheus and
Grafana" (agreed 15 Dec 2026, optional).

The report already measures the box and the stack each time it runs (disks,
SMART, memory, each app's CPU and memory, containers, doctor's findings,
updates) and writes the numbers as `metrics.prom`. This keeps them, so a
disk filling over weeks or an app's memory creeping up is a line on a graph
rather than one number at a time.

## Done

- `compose.yml` — a shard of three: `grafana` (primary, the page people
  open), `grafana-prometheus`, `grafana-exporter`. Its own UID, the media
  group. node_exporter runs **only its textfile collector** on the report's
  file: one set of numbers, and no host mounts, host network or host PID
  space — the usual node_exporter setup's root-level view of the box is not
  needed. Prometheus's history in `CACHE_ROOT/grafana/prometheus` (graphs
  start over if lost; not backed up), kept 90 days or 2 GB, whichever comes
  first; Grafana's own data (people, preferences, copies of dashboards) in
  `CONFIG_ROOT/grafana/data`, backed up. Backend; behind the gate at
  `graphs.<domain>`.
- Grafana signs in through the portal as Cleanuparr does: behind the gate,
  and its own OIDC sign-in application (`mediastack-signin-grafana`, on no
  dashboard) so it knows who you are — the portal's `admin` group →
  Grafana's Admin, anyone else the gate admits → Viewer, nobody without a
  role (`ROLE_ATTRIBUTE_STRICT`). Auto-login; the password form for its own
  admin stays at `/login?disableAutoLogin` (the way in with the portal down).
  `wire/sign-in.authentik.yaml` is the portal's side, made from Cleanuparr's.
- Nothing sent home: Grafana's usage stats, update and plugin checks, news
  feed off; plugins cannot be installed from its UI (the stack pins what
  runs).
- `prometheus/prometheus.yml` — one job, the exporter, every minute.
- `provisioning/` — the data source (the shard's Prometheus) and the
  dashboards folder, read-only.
- `dashboards/mediastack.json` — one dashboard, *Mediastack*: at a glance
  (doctor's failures and warnings, containers down, **the report's age**,
  updates, reboot, maintenance), host, storage (free space by root, mounted,
  SMART), apps (up, restarts, CPU, memory, answering, log errors). Every
  query names a metric `report_metrics` writes (checked when drafted).
  Read-only in Grafana: a copy saved under another name is the household's.
- `env.tsv` — its admin, its client secret, retention, and an optional
  `remote_write` to a central Prometheus.

## Two findings that shape shipping it

1. **With the report off, `metrics.prom` never changes.** The report's timer
   only runs when `REPORT_URL` is set (`report_apply`); the file is
   written by that run. Monitoring needs the numbers whether or not anything
   is sent: when `grafana` is enabled, a timer of its own writes the local
   files (`report_write_local`) — every 5 minutes, say — and sends nothing.
   The dashboard's *Report age* panel shows when this stops.
2. **`metrics.prom` sits in `local/` beside the report's token and id.**
   Mounting `local/` would hand the exporter the token; mounting the one
   file breaks on the report's atomic write (a bind mount keeps the old
   file's inode after `mv`). So the file moves to `local/metrics/`, a folder
   holding it alone, readable by the media group — the exporter mounts that.

## To build (`grafana.sh`)

- **Its sync**, at `up` (as authentik's blueprints): copy `provisioning/`
  and `dashboards/` to `CONFIG_ROOT/grafana/`, and render
  `prometheus.yml` there — the install's own label (`REPORT_LABEL`, else the
  host's name) as `external_labels`, and a `remote_write` block when
  `GRAFANA_REMOTE_WRITE_URL` is set (its password into a file Prometheus
  reads, `password_file`, never the YAML).
- **wire**: Grafana answers; its admin's password is the stack's
  (`set-credentials grafana` changes it through Grafana's API).
- **doctor**: the three healthy; the report's age (the textfile's mtime)
  under an hour; Prometheus's target up.

## Open — to settle before shipping

- **The timer's rate** (finding 1): every 5 minutes is cheap for the
  numbers; what does assembling the report cost on a small box
  (`mediastack_report_assembly_milliseconds` says — measure it)?
- **Alerts from Grafana?** The stack already tells ops (notify) on what
  doctor finds. Grafana's alerting would duplicate that; trends doctor cannot
  see ("the data disk fills in 10 days at this rate") are the case for it.
  Not in this draft.
- **Who besides admins** may see the graphs: the gate admits whoever the
  card's tier admits; Viewer is all they get.

## Shipping it — what changes outside this folder

- `docker-compose.yml` — its `compose.yml` in the include list
- `lib/networks.tsv` — the link `grafana-prometheus` (the shard's own)
- `lib/env.schema.tsv`, `.env.example` — `GRAFANA_UID`, `GRAFANA_PORT`,
  `GRAFANA_HOST`, `GRAFANA_UPDATE`; a schema bump and its migration
- `lib/report.sh` — `metrics.prom` into `local/metrics/` (finding 2; the
  migration moves an existing one), and the local-only timer when grafana
  is enabled (finding 1)
- `services/authentik/rotate.sh`, `authentik.sh` — its client secret beside
  Cleanuparr's
- the footprint registry: the new timer (`lib/footprint.sh` — every unit the
  code writes is one uninstall removes)
- the icon, with its licence entry
- the matrix: a fixture that runs it, the snapshot fixtures regenerated
