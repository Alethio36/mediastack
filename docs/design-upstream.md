# Design: upstream mode — the stack reached through a proxy elsewhere

*Status: **agreed** (15 Dec 2026, the owner's), to build before the MVP
rollout (step 13). Off unless `UPSTREAM_PROXIES` is set. **Built (16 Dec
2026):** lib/upstream.sh — the settings and `upstream set|off|show|kit`, the
trust in Traefik, CrowdSec and Jellyfin, the three kits, doctor's ingress
section; scripts/test-upstream.sh; two matrix passes (12-portal through
nginx-cache, 13-upstream through a Traefik passthrough). Decided while
building: one way in at a time (the Cloudflare tunnel or an upstream: the
bouncer reads one forwarded header, and each names the visitor in its own);
`UPSTREAM_PROXIES` takes addresses, never ranges (Jellyfin's known proxies
take addresses). Not yet: configure's question (set by `upstream set` until
then).*

A household behind CGNAT, or one that wants its public front somewhere else,
is reached through a proxy on another machine — a VPS, a LAN proxy — over any
private path: WireGuard, NetBird, Tailscale. mediastack never configures the
tunnel. It trusts the upstream's addresses, writes the upstream's
configuration, and checks the whole path.

```
viewer --internet--> upstream (Traefik | nginx | nginx + cache) --private path--> home: Traefik -> apps
```

## 1. What is whose

| Part | Owner |
|---|---|
| Settings at home, the trust list, the kits, doctor's checks, docs | mediastack |
| The tunnel; its access policy (the upstream reaches home's port 443 only); running the kit on the upstream | the user |
| Public DNS following the upstream's public IP (it may change); the upstream's certificates | the user, guided by the docs |

## 2. Settings at home

| Setting | Meaning |
|---|---|
| `UPSTREAM_PROXIES` | The upstream's addresses on the private path, comma-separated — single IPv4 addresses, never ranges (Jellyfin's known proxies take addresses). Empty: off. Never its public IP — a tunnel address stays when the public IP moves. |
| `UPSTREAM_TLS` | `terminate`: the upstream ends TLS and sends the client in `X-Forwarded-For`. `passthrough`: raw TCP, the client in the PROXY protocol. |
| `UPSTREAM_URL` | Optional: a public URL doctor checks the whole path with. |

`upstream set` writes them and applies them (`up`, then `wire jellyfin`);
`upstream off` empties them. To come: configure asking how the internet
reaches the stack — directly, through the Cloudflare tunnel, or through a
proxy elsewhere. (Home's certificates come by DNS-01 or from your own files,
never by HTTP-01, so CGNAT does not touch them.)

## 3. One way in, one trust

One way in at a time: the Cloudflare tunnel or an upstream, never both —
CrowdSec's bouncer reads one forwarded header, and each names the visitor in
its own (`CF-Connecting-IP`, `X-Forwarded-For`). `upstream set` refuses while
cloudflared is on, and Traefik's config is never written with both. The way
in that is on decides whom Traefik's entrypoint believes
(`forwardedHeaders.trustedIPs` for the tunnel and a terminating upstream,
`proxyProtocol.trustedIPs` for a passthrough one), whom CrowdSec's bouncer
believes (a terminating upstream's addresses; a passthrough one's visitor is
the connection itself), and what Jellyfin trusts besides Traefik (a
terminating upstream's addresses — it names the visitor before Traefik does).

## 4. Client addresses and forged headers

`X-Forwarded-For` is only a header: anyone can send one. Believed from anyone,
it lets an attacker dodge CrowdSec or get someone else banned, slip past or
trip Jellyfin's lockout throttle, and write any address into the logs. (The
edge's IP allow-lists match the connection, not the header.) Two rules:

1. Home believes the header only from the trust list; from anywhere else
   Traefik drops it and uses the connection's address.
2. The upstream overwrites, never appends. nginx's usual
   `$proxy_add_x_forwarded_for` turns a forged `1.2.3.4` into
   `1.2.3.4, <real>`, and an app reading the leftmost takes the forgery. The
   kits set `X-Forwarded-For $remote_addr` (nginx) and trust no incoming
   header on the public entrypoint (Traefik).

## 5. Where TLS ends

| | terminate | passthrough |
|---|---|---|
| A media cache | possible | impossible: the upstream sees only encrypted bytes |
| The upstream sees plaintext | yes | no |
| The client's address by | `X-Forwarded-For` | PROXY protocol |
| Certificates | both sides, the same names (home's CA shipped in the kit with `TLS_SOURCE=own`) | home only |

## 6. The kits

`upstream kit --proxy traefik|nginx|nginx-cache` writes the upstream's files
filled with this install's values: every public host name (`traefik-setup
--hosts`) and home's private address. Each carries a compose file, a README
and a version header doctor reads, so a kit older than the stack is said.

| Kit | Holds |
|---|---|
| `traefik` | A dynamic file: every host name to home on 443, TLS ended with DNS-01, or TCP passthrough with the PROXY protocol |
| `nginx` | The same; terminate passes websockets and long timeouts; passthrough uses the stream module with `proxy_protocol on` |
| `nginx-cache` | `nginx` plus the media cache (section 7); terminate only |

Traefik's plugins were checked for the cache (15 Dec 2026) and cannot be it:
Simple Cache and its forks hold a whole response in memory and key on the
path alone (no Range, no query), so a 4 GB file would sit in memory and a
seek could be answered with the wrong bytes; Souin and the memory caches are
for short-lived web responses.

## 7. The media cache (nginx-cache)

For a home upload that cannot carry many viewers of one new release: home
sends one copy, the upstream serves the rest.

- Only Jellyfin's direct-play and download requests (`/Videos/<id>/stream`
  with `static=true`, `/Items/<id>/Download`), in 8 MB slices; everything else
  passes through.
- Viewers missing the same slice at once: one fetch home, the rest wait
  (`proxy_cache_lock`).
- The key is the item, its version and the slice — never the user's token.
  Each request's token is checked at home (`/Users/Me`), the answer kept per
  token for 60 s: only that small check crosses the home connection.
- Each slice revalidated with home after about an hour (`If-None-Match`,
  304): a file an upgrade replaced is never served from old bytes.
- `max_size` from `--cache-size`; the slice index sized to match (about
  64 MB of memory indexes 4 TB). A status header (HIT, MISS, EXPIRED) and the
  kit's version on every response.
- Transcodes and HLS remuxes are not cached: the hit rate rests on viewers'
  apps playing files directly. The docs say so plainly.

Read from Jellyfin 12.4 on the test box (15 Dec 2026): range requests answer
206; **no ETag**, Last-Modified with 304 to If-Modified-Since — the cache
revalidates by Last-Modified (a replacement carrying an *older* modification
time than the cached file would look unchanged: an arr's import gives a new
one, and the matrix pass replaces a file and checks it); `/Users/Me` answers
400 to an API key, `/System/Info` 200 — the check asks `/System/Info`, in the
MediaBrowser header (Jellyfin 12 turns the legacy carriers off elsewhere);
`/Items/<id>/Download` answers 206. And the stream answers **without any
token** — Jellyfin's own known issue (#1501): through the cache a token is
required, so the upstream is stricter than Jellyfin itself (the same guard at
home's edge is on the roadmap: Security & access).

## 8. Encrypting the cache (documented)

The cache in a LUKS volume of fixed size on the upstream. Clevis on the
upstream binds it to a Tang server at home: at boot it reaches Tang over the
tunnel and rebuilds the key; Tang never sees or stores it. The key is nowhere
on the upstream at rest; a copied disk booted elsewhere stays locked; reboots
need no one. Tang must be reachable only through the tunnel. A passphrase
kept offline may be a second way in. Home or the tunnel down at boot: the
cache stays locked, nginx down, doctor FAILs. No software protects against a
provider with root on the running machine.

## 9. A public IP that moves

Home sees only the upstream's tunnel address, so nothing at home changes. The
public names (and a self-hosted NetBird's own domain) must follow the IP — a
DNS updater on the upstream with its DNS-01 token; for NetBird its relay's
external IP too.

## 10. Doctor and tests

Doctor (its ingress section): the settings hold together (addresses, Traefik
on, not with the tunnel); Traefik's loaded config trusts each upstream
address; with `UPSTREAM_URL`, the public name answers through the upstream,
and its kit header says whether the kit is this version's (a kit older than
the stack is a warning; a passthrough kit sends no header — it sees no HTTP).

Tests: scripts/test-upstream.sh — the settings' refusals, Traefik's and
CrowdSec's trust by mode, every kit (no appended `X-Forwarded-For`, the
cache's key and token, the YAML parsed); the nginx kits pass `nginx -t`, and
the cache kit was run against a stand-in Jellyfin (a token required, MISS then
HIT, REVALIDATED on a 304, a replaced file fetched fresh). Two matrix passes
with a stand-in for the VPS on the test box (docs/testing.md): 12-portal
through nginx-cache with terminate, 13-upstream through a Traefik passthrough
with CrowdSec — where the forged-header proofs live: a forged
`X-Forwarded-For` never reaches the app, through the upstream or straight to
home's edge.

## 11. Later (after the MVP)

- Warming the cache ahead of viewers: new releases read through it at a
  capped rate. Needs a Jellyfin token of a user with no rights beyond its
  libraries kept on the upstream; simultaneous viewers are already one fetch.
- A Tang service in the stack (documented only until then).
