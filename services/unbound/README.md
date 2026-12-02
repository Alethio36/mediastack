# Unbound — the VPN'd apps' own DNS resolver, inside the tunnel

Every name the apps behind the VPN look up (an indexer, a tracker, a
metadata site) is answered through the tunnel. Without Unbound, gluetun asks
public resolvers from its own list (`VPN_DNS_RESOLVERS`): encrypted to them,
but the ones you pick see every name. With Unbound, the stack runs its own
resolver inside the tunnel, in one of two ways:

- **Recursive** (`UNBOUND_MODE=recursive`, the default): Unbound resolves by
  itself, asking the root, then the `.com` servers, then the site's own — no
  resolver company sees every name, and each server is told only as much of
  the name as it answers for. Past the tunnel's exit those questions travel
  unencrypted, as all DNS between servers does: your VPN provider and the
  networks after it could read the names (your provider already sees every
  address the apps connect to).
- **DNS over TLS** (`UNBOUND_MODE=tls`): Unbound asks servers you name —
  any, not only gluetun's list (Mullvad's, dns0.eu, NextDNS, your own) —
  encrypted, each certificate checked against its name. One company sees
  every name again, the one you chose.

Either way Unbound checks DNSSEC: a forged answer for a signed name is
refused. [docs/privacy.md](../../docs/privacy.md) compares every choice.

## Turning it on

```
./mediastack.sh configure                     # full: the VPN step asks who answers DNS (2 or 3: Unbound)
./mediastack.sh enable unbound                # or this: it asks recursive or tls
./mediastack.sh up                            # gluetun is recreated asking Unbound; the leak gate proves it
```

It needs gluetun, and runs inside its network, always: it has no address of
its own and publishes no port. For DNS over TLS, each server is written
`address#its-TLS-name`, with `@port` after the address for one not on 853 —
an address, never a name, since Unbound would need DNS to look the name up:

```
UNBOUND_MODE=tls
UNBOUND_TLS_SERVERS=194.242.2.2#dns.mullvad.net,193.110.81.0#zero.dns0.eu
```

## Commands

The ones that touch Unbound; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status unbound                # state and health
./mediastack.sh logs unbound                  # what it refused, and why (a server's TLS, DNSSEC)
./mediastack.sh leak-test                     # proves the path: loopback only, TLS where set, recursion from the exit
./mediastack.sh doctor                        # it resolves, it refuses broken signatures, gluetun asks it
./mediastack.sh disable unbound               # off: gluetun asks its resolvers again (then up)
```

## What mediastack sets up

- **Its whole config**, generated from `.env` into `local/unbound.conf` on
  every `up` and mounted read-only: listening on 127.0.0.1:5335 in gluetun's
  namespace and answering nothing else, no IPv6, DNSSEC checked, no answer
  from the internet pointing at a private address, a small cache kept warm.
- **gluetun asks it**: while it is enabled, gluetun's DNS server (still in
  front — its malware block list, its cache) has Unbound as its upstream, on
  loopback. `VPN_DNS_RESOLVERS` is not used meanwhile.
- **Part of the tunnel**: it starts with gluetun, before the leak gate — the
  gate's DNS checks need it to answer, and gluetun's DNS asks it as soon as
  the tunnel is up. It sends nothing until it is asked (its DNSSEC key is a
  fixed file from its image, never fetched at start), and gluetun asks only
  through its firewall and tunnel; the gate's checks prove it. gluetun's own
  health check meanwhile dials its two sites by address, needing no DNS. A recreated
  gluetun takes it with it; one that crashed, or sits in a namespace gluetun
  left, is made again before any check asks it.
- **leak-test's checks**: gluetun's plain upstream is allowed only as Unbound
  on loopback; Unbound runs mediastack's config, read-only, on loopback
  alone; with tls, every server over TLS with a name; recursive, every
  resolver bash.ws sees is the tunnel's exit itself.
- **doctor's**: it resolves a signed name, refuses one whose signatures are
  broken, and gluetun asks it.

## What stays yours

- The mode and the servers (`UNBOUND_MODE`, `UNBOUND_TLS_SERVERS`). The config
  file itself is regenerated on every `up`: a change of your own belongs in
  `custom/override.yml` (another config mounted), and leak-test fails it
  while it does not listen on loopback alone.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its config (generated) | `local/unbound.conf` | no — made again from `.env` |
| its cache | inside its container | no — rebuilt on start |
| the root's DNSSEC key | in its image | no — renewed with every image update |

## Known gaps

- **Some VPN providers answer DNS themselves**: they catch plain DNS leaving
  their servers and answer it, so a recursive Unbound would be asking them
  without knowing. leak-test notices — bash.ws sees your provider's resolver,
  not the tunnel's exit — and reports it UNPROVEN, to ops. DNS over TLS
  (`UNBOUND_MODE=tls`) is the way round it.
- **The first lookup of a name is slower** recursive: three or more servers
  asked instead of one. The cache makes the next ones instant.

## Troubleshooting

- `./mediastack.sh doctor` — whether it resolves, checks DNSSEC, and is asked.
- `./mediastack.sh logs unbound` — a server refusing TLS, a certificate name
  that does not match, a DNSSEC failure.
- `./mediastack.sh leak-test` — the path end to end.
