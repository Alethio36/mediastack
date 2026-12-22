# Cloudflared — reaching the stack from outside, through Cloudflare

Cloudflared connects the stack to a Cloudflare Tunnel: people outside your
network reach your addresses through Cloudflare, with no port opened on your
router. It is optional, and it changes what the stack is — everything else
here assumes nothing is exposed to the internet.

## Turning it on

The tunnel is made on **Cloudflare's** side; the stack runs its connector.

1. dash.cloudflare.com → Zero Trust → Networks → Tunnels → create a tunnel
   (type *cloudflared*).
2. Copy only its token (the long string after `--token` in the command they
   show).
3. `./mediastack.sh enable cloudflared` — it asks for the token, hidden. No
   token: the tunnel stays off.

Then, in the same dashboard, add a **Public Hostname** per service — the same
names as your HTTPS routes — each pointing at `https://traefik:443`, with its
TLS *Origin Server Name* set to that hostname.

## How it reaches the stack

It sits on the **edge** network alone, with Traefik (or NPM): a hijacked
tunnel reaches the edge and nothing behind it. So a public hostname must point
at the edge, never straight at an app (`http://jellyfin:8096` does not
resolve from there). Traefik's port 80 only redirects to HTTPS, so the tunnel
goes to 443.

It has a fixed address there (`CLOUDFLARED_EDGE_ADDRESS`, 172.31.249.3 by
default, outside the pool the edge's other containers draw from). Traefik
believes the visitor's address the tunnel forwards from that address alone,
so its logs, and CrowdSec, see each visitor rather than the tunnel. Never the
whole pool: Docker gives the network's gateway the pool's first address, and
a connection through Docker's own proxy (from the host, or over IPv6) comes
from the gateway. A forged header from there was believed when the pool was
trusted (the test box, 8 Dec 2026).

## Commands

```
./mediastack.sh enable cloudflared            # asks for the tunnel's token
./mediastack.sh status cloudflared            # healthy: at least one connection to Cloudflare
./mediastack.sh logs cloudflared              # its connections
./mediastack.sh disable cloudflared           # the tunnel off
```

Every option: [docs/commands.md](../../docs/commands.md).

## What mediastack sets up

- **Its token** (`CLOUDFLARE_TUNNEL_TOKEN`), asked once; it never runs without
  one (it would only crash-loop).
- **A health check**: healthy once it holds at least one connection to
  Cloudflare's edge.

## What stays yours

- The tunnel itself, its public hostnames and any Cloudflare Access policy in
  front of them — all in Cloudflare's dashboard.

## What it stores where

Nothing: its token is in `.env`; the tunnel's settings live at Cloudflare.

## Known gaps

- **Not yet proven live**: no install test covers the tunnel, so the routing
  above (HTTPS to Traefik with the origin server name) is the design, not a
  tested path.
- **It exposes what you route** to the internet: put the portal in front
  (authentik) or a Cloudflare Access policy, and expose only what must be.
- **One way in at a time**: not with upstream mode (a proxy of your own
  elsewhere — [the edge guide](../../docs/edge.md)). `upstream set` refuses
  while the tunnel is on; turn one off before the other.
- **Cloudflare sees the traffic**: a tunnel's TLS ends at Cloudflare, which
  then opens its own connection to Traefik.
- **Names two levels deep need a paid certificate at Cloudflare.** Its free
  certificate (Universal SSL) covers `example.com` and `*.example.com` only:
  with `STACK_DOMAIN=media.example.com`, a public hostname such as
  `jellyfin.media.example.com` is refused at Cloudflare's edge, before the
  tunnel — the browser shows a TLS error, not the app. Either turn on Total
  TLS (part of Cloudflare's Advanced Certificate Manager, a paid add-on),
  or use a `STACK_DOMAIN` that is the zone itself (`example.com`: the
  stack's names are then one level deep). Your own certificate on Traefik
  does not help here: the visitor's TLS ends at Cloudflare, not at Traefik.

## Troubleshooting

- **Too many redirects**: a hostname points at `http://traefik:80` — point it
  at `https://traefik:443` instead.
- **502 / bad gateway**: a hostname points at an app directly, which the
  tunnel cannot reach — point it at Traefik.
