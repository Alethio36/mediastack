# Matrix — household chat — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 23 Dec 2026.*

**The design is [docs/design-matrix.md](../../docs/design-matrix.md)** —
decided Nov 2026: what each part is for, identity, clients, calls, extras,
leaving Discord, ingress, backups, operations. This folder is its phases A
and B (the ones that need no ingress) written as the stack's files, so the
build starts from configs instead of from the design.

**Written against** (what to re-check when it is picked up): the stack at
`9f37182`; Synapse `v1.163.0`, MAS `1.28.0` (its configuration reference
read 23 Dec 2026 — the keys in `mas/config.yaml` are checked against it),
PostgreSQL `16` (authentik's line), nginx-unprivileged `1.28`. **Images are
tags, not digests**: the workspace it was drafted in could not reach the
registries — check-registries pins them when it ships. Element Call's
self-hosting guide could not be read when drafted: Synapse's MatrixRTC
settings are from memory of it, marked so, to verify.

## Done

- `compose.yml` — a shard of four: `matrix` (Synapse, primary),
  `matrix-auth` (MAS), `matrix-db` (PostgreSQL, two databases: Synapse's
  and MAS's), `matrix-wellknown` (the two `.well-known` files). Its own UID
  and network (the link `matrix-db`; only Traefik joins it from outside);
  never behind the VPN, never held by the leak gate. Media under
  `DATA_ROOT/matrix/media` (the design's section 10: uploads never change,
  backed up hot on their own — needs the backup rework).
- `synapse/homeserver.yaml` — sign-in delegated to MAS
  (`matrix_authentication_service`, the stack's internal address), its own
  passwords and registration off, every room encrypted by default,
  federation off (phase A), URL previews off, remote media kept 30 days,
  no stats sent, no trusted key server, MatrixRTC's flags on from day one
  (harmless without calls; to verify), appservices one generated list.
  `synapse/log.config` — the console, INFO, SQL at WARNING.
- `mas/config.yaml` — MAS behind Traefik, its database, its link to
  Synapse, its secrets and keys as files generated once, its own passwords
  off; **the portal as its upstream** (a fixed provider id): the Matrix ID's
  localpart is the portal username at the first sign-in, permanent
  (`action: require`, a conflict fails); the portal turning someone off
  signs them out of every session (`on_backchannel_logout: logout_all`, to
  verify that authentik sends it); email from the stack's SMTP settings;
  no telemetry.
- `initdb/10-mas.sh` — MAS's database and user at the first start, C
  collation as Synapse requires; its password from the environment.
- `wellknown/` — `client.json` (the homeserver, MAS's issuer and account
  page), `server.json` (federation, used from phase C), the nginx that
  serves them with CORS for web clients and no caching.
- `traefik.yml` — its routes: Synapse's client and federation APIs (never
  `/_synapse/admin`), the old sign-in endpoints on Synapse's host to MAS
  (Cinny, bots), MAS at `auth.`, and only `/.well-known/matrix/` at the
  apex.
- `wire/sign-in.authentik.yaml` — the portal's side: an OIDC provider for
  MAS, its callback from the fixed id, back-channel logout, the
  `email_verified` mapping.
- `env.tsv` — the server name (**permanent**: asked once, refused changed),
  the two database passwords, the client secret.
- [Element Web](../element-web/README.md), the first web client, is a
  draft of its own (each client its own service: the design's wiring by role).

## To build (`matrix.sh`)

1. **The `server_name` gate.** Recorded at the first start; `up` and
   `configure` refuse a different one with what it would break (every
   user ID, every room).
2. **Generate once, never again** (the design's generate-once secrets):
   Synapse's signing key (`generate_signing_key` in the image, or
   `--generate-keys`), MAS's encryption secret (32 bytes hex) and keys (an
   RSA and an EC key — `mas-cli config generate` makes both, or openssl),
   the Synapse ↔ MAS shared secret (one file each side). Into
   `CONFIG_ROOT/matrix/` at 0600, in every restore point; the signing key
   a tier-1 item doctor checks is in the latest.
3. **Its sync, at `up`:** render `homeserver.yaml`, `mas/config.yaml`,
   `wellknown/`, `traefik.yml` — replacing `{{env.…}}` and `{{host.…}}`
   only (MAS's own `{{ user.… }}` templates pass through); MAS's email
   section from the SMTP settings (`blackhole` with none); copy `initdb/`.
   The well-known files go to `wellknown/matrix/client` and `…/server`
   (no extension: the paths clients ask for).
4. **wire:** MAS answers and lists the portal as its upstream; a first
   admin (MAS's `mas-cli manage register-user --admin`, or the portal's
   admin on their first sign-in made admin by MAS); Synapse answers on
   `/health`, `/_matrix/client/versions`, and asks MAS successfully.
5. **doctor:** `.well-known` answers at the apex and is right; MAS and
   Synapse agree (a token check); the signing key in the latest restore
   point; database and media growth; certificate expiry on every host.
6. **The update guard** (design, section 10): a database dump before an
   update changes Synapse's or MAS's image; restored automatically only if
   the migration failed and Synapse never served.
7. **The restore policy `forward-only`:** `rollback` refuses the shard
   with the reason; `restore --disaster` alone, its consequences printed.

## To verify when building

- Synapse's image with `run` and two `--config-path`s; as an arbitrary UID.
- MAS's healthcheck: the image may have no shell or HTTP client — its
  internal `health` listener (localhost:8081) checked some other way.
- The authentik side: back-channel logout to MAS (its path), the groups
  claim if MAS ever maps admins from it.
- That `.well-known/matrix/client`'s `org.matrix.msc2965.authentication`
  is still read (newer clients ask Synapse's `auth_metadata` instead).
- Element Call's self-hosting guide: the MatrixRTC flags and rate limits.
- Everything the design's section 12 lists.

## Open — beyond the design's section 12

- **Wizarr or none mode:** this draft is the portal's (MAS's own passwords
  off). The design leaves open: require the portal for Matrix, or MAS's own
  accounts and registration tokens in the other modes. *Recommended:*
  require the portal — two sets of accounts for one household is the
  confusion the portal exists to end, and Wizarr cannot issue MAS invites.
- **The apex:** the well-known route claims only `/.well-known/matrix/` at
  the apex. If the stack ever serves something else there, the two must
  share the host — fine with Traefik's path rule, said here so it is not a
  surprise.

## Shipping it — what changes outside this folder

- `docker-compose.yml` — its `compose.yml` in the include list
- `lib/networks.tsv` — the link `matrix-db` (the shard's own)
- **A service's own routes:** Traefik's routes are generated from labels
  (one host per service, `mediastack.subdomain`); Matrix needs several
  hosts and paths. A routes file a service may bring
  (`services/<svc>/traefik.yml`), gathered as the sign-in files are —
  generic, so the web clients and bridges use it too
- **The shared `email_verified` mapping:** ROMM's draft defines the same
  scope mapping; shipping either moves `mediastack-email-verified` into the
  portal's own blueprint, found by name from each app's sign-in file
- `lib/env.schema.tsv`, `.env.example` — `MATRIX_UID`, the hosts
  (`MATRIX_HOST`, `MATRIX_AUTH_HOST`), `MATRIX_UPDATE`; a schema bump and its
  migration
- `services/authentik/rotate.sh`, `authentik.sh` — its client secret beside
  the others; the database passwords in rotate-secrets (`ALTER ROLE` inside
  the stopped shard); the signing key and MAS's keys **never** rotated
  (identity) — said by `rotate-secrets`
- the backup rework (the design's section 10): media under `DATA_ROOT`
  backed up by declaration, the `forward-only` policy, the update guard
- the leak gate scoped to the VPN group (already so: the design's
  prerequisite is met), "a call in progress" for the interruption gate
  (phase C)
- the matrix: a fixture (install, churn, a restore refused for the shard
  and `--disaster` allowed), the snapshot fixtures regenerated
- docs: onboarding (the supported apps, **the recovery key, mandatory**,
  verifying devices), differences from Discord
