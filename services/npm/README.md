# Nginx Proxy Manager — the edge you set up by hand

Nginx Proxy Manager (NPM) is the alternative to Traefik in front of the
stack: a reverse proxy with a web page where you add each host yourself —
`jellyfin.example.com` to Jellyfin, and so on — with its own Let's Encrypt
certificates. Choose it if you prefer clicking over mediastack's generated
routes; most people should use Traefik.

## Turning it on

Pick it in `configure` (custom), or `./mediastack.sh enable npm`. It and
Traefik never run together: they both want ports 80 and 443.

- **Its hosts**: ports 80 and 443 (`NPM_HTTP_PORT`, `NPM_HTTPS_PORT`).
- **Its admin page** listens on **this host only** at first:
  `ssh -L 81:127.0.0.1:81 <host>`, then open `http://localhost:81`.
  **Whoever opens it first sets its login** — open it before anyone else can.
  Once the login is yours, `NPM_ADMIN_ADDRESS=0.0.0.0` in `.env` (then `up`)
  opens it on the LAN.

## Commands

The ones that touch NPM; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status npm                    # state, health
./mediastack.sh logs npm                      # its log
./mediastack.sh wire jellyfin                 # Jellyfin trusts NPM's address (one Jellyfin restart)
./mediastack.sh disable npm                   # off; its hosts and certificates kept
```

## What mediastack sets up

- **Its place on the network**: the edge, with the same fixed address on the
  frontend Traefik would have (`TRAEFIK_FRONTEND_ADDRESS`), so it reaches every
  app the household opens as Traefik does.
- **Jellyfin trusts that address**, so Jellyfin sees each person's own address
  through NPM, not NPM's ([services/jellyfin/README.md](../jellyfin/README.md)).
- **The install's closing list** says how to reach its admin page.

## What stays yours

- **Everything else**: its hosts, certificates, access lists, redirections.
  mediastack writes no host into it.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its database (hosts, settings, its login) | `config/npm/data/` | yes |
| its certificates | `config/npm/letsencrypt/` | yes |

## Known gaps

- **Not wired**: no host, certificate or portal gate is set up in it — every
  route is yours to add.
- **No portal**: the portal (authentik) needs Traefik; with NPM, sign-in is
  Wizarr's or each app's own.
- **JellySearch's search routing** is Traefik's; behind NPM, Jellyfin answers
  its own searches.

## Troubleshooting

- **Its admin page does not open from another machine**: it listens on this
  host only until you change `NPM_ADMIN_ADDRESS` — use the `ssh -L` line.
- **Jellyfin shows one address for everyone**: `wire jellyfin`.
