# gluetun — the VPN

gluetun is the stack's VPN connection. The apps that search and download —
the download clients, the arrs, Prowlarr, FlareSolverr, LazyLibrarian — run
*inside* its network, so everything they send leaves through the tunnel, and
nothing at all if the tunnel is down (its kill switch).

It is in the **standard** pick: a download client brings it.

## Turning it on

`configure` asks your VPN: a provider from `services/gluetun/providers/` —
every provider gluetun knows, over WireGuard where it has it, OpenVPN
otherwise — or your own WireGuard or OpenVPN config (`custom`). It asks only
what yours needs, and says where its account page shows it. Only NordVPN is
tested live so far.

## How it is kept honest

- **The leak gate**: the apps behind the VPN start only after the tunnel is
  proven, every time — at `up`, after an update, at boot (`vpn-guard`), and in
  the 5-minute check (`vpn-watch`). A proven leak stops them until `up` proves
  it again.
- **Docker waits for the host's DNS at boot**: each container keeps the DNS
  server the host had when the container started. On a host whose network
  comes up after Docker — Debian's default, a DHCP interface marked
  `allow-hotplug`, where systemd calls the network online before the lease —
  Docker used to start the stack seconds before the host had one, and every
  app outside the VPN resolved nothing until restarted. `up` places a small
  drop-in for `docker.service` that holds Docker's start until
  `/etc/resolv.conf` names a usable server, at most 2 minutes, and never
  stops Docker starting. It is left out where the wait could never pass or
  could fail Docker's start: a resolver on this host's loopback (a local
  dnsmasq, or a Pi-hole on this host, which runs inside Docker itself), Snap
  or rootless Docker, a start timeout on `docker.service`. `doctor` says which.
  The host-level fix is `auto` in place of `allow-hotplug` for that
  interface in `/etc/network/interfaces`; doctor names it, the stack never
  changes it. As a backstop, the boot guard still restarts any app Docker
  started without a resolver — once that app has finished starting, never
  in the middle of it.
- **`leak-test`** proves the chain: who the internet sees over TCP and UDP,
  every resolver that answers, gluetun's DNS, firewall and control server, and
  the traffic the host itself sees leaving gluetun. A check it cannot run is
  UNPROVEN, never a pass.
- **The reattach guard**: an app left in an old gluetun's network after a
  restart is put back into the live one, or the command stops and says why.
- **Its DNS** goes encrypted through the tunnel, to the resolvers you choose
  (`VPN_DNS_RESOLVERS`: configure asks, `?` lists them; up refuses a name
  gluetun lacks) — or to Unbound, the stack's own resolver inside the tunnel
  ([services/unbound](../unbound/README.md)). Its own block list of known
  malware domains stays on. What leaves your box, and to whom — and every
  choice compared: [docs/privacy.md](../../docs/privacy.md).
- **No IPv6** in the tunnel's namespace, so nothing there can go around the
  tunnel over it; `leak-test` proves it off every run.
- **Its control server** listens inside it only, behind a key the stack holds.

## Commands

The ones that touch the VPN; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh leak-test                     # the proof, end to end
./mediastack.sh vpn                           # which apps are inside, which outside
./mediastack.sh vpn bazarr off                # move one out (on: back in) — then up
./mediastack.sh status gluetun                # state, health, the tunnel
./mediastack.sh logs gluetun                  # its log: the connection, the server, the port
./mediastack.sh configure                     # change provider, server location, keys
./mediastack.sh up                            # applies a VPN change: gluetun recreated, its apps with it
```

## What mediastack sets up

- **Your provider's settings**, from its folder in
  `services/gluetun/providers/` ([docs/design-vpn.md](../../docs/design-vpn.md)).
- **Which apps are inside**: each app's default, changed with `vpn` and
  audited ([docs/vpn-membership.md](../../docs/vpn-membership.md)). Only an
  enabled app's port is published on gluetun, so enabling or disabling one
  behind the VPN recreates gluetun at the next `up` or update. Its route
  reaches it at gluetun's address, from Traefik's routes file — never a
  label on gluetun. An app's other ports (`mediastack.ports.extra`) follow it
  in: its TCP ones are published on gluetun too; its UDP ones are not —
  gluetun's policy routing sends a reply from its own address back to the
  LAN, but a UDP reply from a socket bound to every address leaves by the
  tunnel, so a LAN client would never hear back (proven on the test box, 10 Dec
  2026). An app whose UDP ports matter (discovery, DLNA) stays outside.
- **Port forwarding**, where your provider gives a port: the download client
  listens on it (`VPN_PORT_FORWARDING`).
- **A fixed address** on the stack's network, so no other container's traffic
  is ever taken for its own.

## What stays yours

- Your VPN account, and which server or country you connect to
  (`VPN_SERVER_COUNTRIES`, `VPN_SERVER_CITIES` and the like, via `configure`).

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its state (servers list, the forwarded port's file) | `config/gluetun/` | yes |
| your VPN settings and keys | `.env` | yes (with `.env`) |

## Known gaps

- **Only NordVPN is proven live**; the other providers' folders are built from
  gluetun's own list.
- **NordVPN over OpenVPN TCP** ([watchlist](../../docs/watchlist.md), "NordVPN
  over OpenVPN TCP").
- **The leak gate once closed on an `up` right after gluetun was recreated**,
  watched ([watchlist](../../docs/watchlist.md), "The leak gate closing on an
  `up` right after gluetun is recreated").
- **Changing which apps are inside restarts them all**: they share gluetun's
  network, so it is recreated, and they with it.

## Troubleshooting

- `./mediastack.sh leak-test` — what is proven, and what is not.
- `./mediastack.sh doctor` — apps not attached to the live gluetun, and the fix.
- **Downloads stopped and nothing says why**: `status`; an app behind the VPN
  held stopped by the leak gate says so, with its reason.
- **"tunnel egress intermittent"** (a warning): a check through the tunnel
  failed, then worked on a later try. A VPN server's path can drop for minutes
  at a time while the tunnel stays up — the install matrix saw it a few times
  a day, on servers that never failed when tested on purpose. Checks through
  the tunnel (doctor's, leak-test's address) are tried 3 times, 10 s apart, so
  a drop is a warning, not a dead tunnel. If it keeps happening, choose other
  servers (`VPN_SERVER_*` in `.env`, then `./mediastack.sh up`).
- **"no egress through the tunnel in 3 tries"**: doctor then looks a name up
  alone and connects by address alone, and says which failed. *DNS fails, a
  connection by address works*: gluetun's resolvers are failing — try others
  (`VPN_DNS_RESOLVERS`). *DNS answers, a connection fails*: the server is
  failing, or the tunnel's packet size is too big for its path — try another
  server; if every server does it, lower the size in `custom/override.yml`
  (under `services: gluetun: environment:`, `- WIREGUARD_MTU=1280`), then
  `./mediastack.sh up` — `doctor` says the size in use. *Both fail*: the tunnel
  carries nothing — the VPN is down. *Both work now*: it came back right
  after; run doctor again.
