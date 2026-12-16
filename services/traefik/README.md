# Traefik — the HTTPS edge

Traefik is the stack's front door: every app gets a name under your domain —
`jellyfin.example.com`, `requests.example.com` — with a real certificate, and
nothing is exposed to the internet: the names point at your LAN, and no port
is forwarded on your router.

The full guide: [docs/edge.md](../../docs/edge.md) (setup, hostnames,
proxying something outside the stack) and
[docs/certificates.md](../../docs/certificates.md) (where the certificate
comes from).

## Turning it on

Pick it in `configure` (**everything**, or **custom** with `traefik`). It needs:

- **A domain**, and a wildcard DNS record `*.<domain>` → this host's LAN
  address (on Cloudflare: proxy off, the grey cloud).
- **A certificate**: Let's Encrypt through Cloudflare's DNS (an API token with
  the single permission Zone / DNS / Edit, scoped to that zone), or a
  certificate of your own from a public CA covering `<domain>` and
  `*.<domain>`.
- **Staging first**: Let's Encrypt allows 5 identical real certificates a
  week. Switch to production with `traefik-setup --certs` once everything
  works.

The portal (authentik) needs it; it and Nginx Proxy Manager never run
together.

## Signing in

**Its dashboard** (`https://dash.<domain>`): with the portal, behind the gate
(admins only); without, its own login (`TRAEFIK_DASH_USER`, in `credentials`).

## Commands

The ones that touch Traefik; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh traefik-setup                 # the domain, the DNS token or your certificate
./mediastack.sh traefik-setup --certs         # staging or production; Let's Encrypt or your own
./mediastack.sh traefik-setup --hosts         # rename the services' addresses
./mediastack.sh status                        # every service's address
./mediastack.sh logs traefik                  # its log: certificates, routes
./mediastack.sh doctor                        # the certificate, the routes, the gate
```

## What mediastack sets up

- **Its config**, generated: HTTP redirected to HTTPS, no version check and no
  usage report (the stack owns updates), its dashboard.
- **Every route**, from each service's labels — a service declares its name and
  who signs it in, and the route, the gate and its headers follow.
- **The gate** on every admin tool while the portal runs; every route past a
  gate strips the portal's identity headers, so nobody can send them
  themselves.
- **No Docker API at all**: its routes are a file the stack writes from the
  apps' labels (`local/edge-routes.yml`, copied into its watched folder by
  `up`), not read from Docker — the socket is root on the host, and even a
  read-only view of it hands out every container's settings, most of the
  stack's secrets; Traefik faces the internet. A stopped app keeps its route:
  Traefik answers 502 for it.
- **Its own pages**: an app that is down, starting or being updated answers
  with a page in the household's look — its name and accent — saying what is
  happening (an update or a restore, with when it started) and trying again
  every 10 seconds, instead of a bare "Bad Gateway"; a name nobody serves
  answers "nothing here", with the portal's link. Traefik keeps the real
  status code, so apps and monitors still see the error. Not on a path past
  the gate (an app's API, Navidrome's music apps), not an app's own errors.
  Served by `traefik-pages`, a read-only web server as its own unprivileged
  user, on a network with Traefik alone. None during a backup's 20–40 s stop
  (Traefik stops too), with NPM, or without a domain.
- **Who is using which app**, counted: an app's streaming, playback or
  reading paths (`mediastack.activity` — Navidrome, Audiobookshelf, Kavita)
  are a router of their own, and Traefik counts their requests, per router
  only — no record of who played what (the access log CrowdSec reads, while it
  is on, holds refused requests alone). The counters are on
  its own loopback (a `metrics` entrypoint), never published; the stack reads
  them through `docker exec` every 5 minutes (`mediastack-activity.timer`)
  and before anything restarts an app, which then waits for — or asks about —
  whoever used it in the last 10 minutes. `doctor` warns when one has counted
  nothing for a week (a wrong path counts nothing, silently). A restart of
  Traefik itself asks about everyone first; one put off is done by the next
  `up`.
- **Fixed addresses** on the stack's networks, which the apps that trust it
  (Jellyfin, Navidrome, qBittorrent, Dispatcharr, WatchState) check.
- **The tunnel's visitors by their own address**: while Cloudflared runs,
  Traefik believes the address it forwards — from Cloudflared's fixed address
  on the edge alone (`CLOUDFLARED_EDGE_ADDRESS`), never the edge's pool, whose
  first address Docker gives the gateway its proxy speaks from.
- **An upstream's visitors by their own address**: in upstream mode (a proxy
  elsewhere, over your own tunnel: [the edge guide](../../docs/edge.md)),
  Traefik believes the visitor the upstream names — in `X-Forwarded-For` when
  it ends TLS, by the PROXY protocol when it passes TLS through — from the
  upstream's addresses alone (`UPSTREAM_PROXIES`). Never with the Cloudflare
  tunnel: one way in at a time.
- **CrowdSec**, when you turn it on ([its page](../crowdsec/README.md)): the
  refused requests (4xx) written to `config/traefik/access-log/`, a week kept;
  its plugin loaded from `config/traefik/plugins-local/` (fetched by `up`,
  checked against its pinned commit); its decisions on every route once
  Traefik has loaded the plugin.
- **Your own routes** in `custom/proxy.d/` — a NAS, a printer — kept, and in
  every restore point.

## What stays yours

- `custom/proxy.d/`: routes to anything outside the stack.
- The names, through `traefik-setup --hosts`.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| Let's Encrypt's certificates | `config/traefik/acme/` | yes |
| a certificate of your own | `config/traefik/certs/` | yes |
| its generated config and routes | `config/traefik/traefik.yml`, `dynamic/` | yes (regenerated anyway) |
| refused requests, while CrowdSec is on | `config/traefik/access-log/` (a week) | never |
| CrowdSec's plugin | `config/traefik/plugins-local/` | no (fetched again by `up`) |
| your routes | `custom/proxy.d/` | yes (with `custom/`) |
| its DNS token, dashboard login | `.env` | yes (with `.env`) |

## Known gaps

- **Automatic certificates through Cloudflare's DNS only**; another DNS
  provider means a certificate of your own
  ([docs/certificates.md](../../docs/certificates.md), "Other DNS providers").
- **Staging certificates are refused** by the apps that check the portal
  themselves: Kavita's portal sign-in waits, Audiobookshelf's fails.

## Troubleshooting

- [docs/edge.md](../../docs/edge.md), "Troubleshooting".
- **A name does not resolve**: the wildcard record, and its proxy off.
- **Browsers warn about the certificate**: still on staging —
  `traefik-setup --certs`.
