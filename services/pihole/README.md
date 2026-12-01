# Pi-hole — ad blocking for the whole network

Pi-hole is a DNS server that refuses to look up ads and trackers: point your
devices (or your router) at it and every device on the network stops loading
them, apps and TVs included.

## Turning it on

```
./mediastack.sh enable pihole
```

**Then point your network at it**: set this host's LAN address as the DNS
server in your router (every device follows) or on each device.

- **DNS**: port 53, TCP and UDP, on every address the host has.
- **Its admin page**: `https://pihole.<your domain>` with Traefik, or
  `http://<host>:83/admin/` (`PIHOLE_WEB_PORT`) — this host only while the
  portal guards it. DNS stays on the LAN either way.

## Signing in

**A password, no name** (`PIHOLE_PASSWORD`, in `credentials`;
`set-credentials pihole` changes it). **With the portal**, an admin tool behind
the gate, and its page and API ask no password: it reads that only at its
start, so `up` applies the change. A Pi-hole phone app then needs a device
password like the arrs' (the README, "A phone app for the arrs").

## Commands

The ones that touch Pi-hole; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh status pihole                 # a deep view: state, health, version, address
./mediastack.sh logs pihole                   # its log, live (--no-follow: what is there now)
./mediastack.sh doctor                        # asks it from this host's LAN address, as a LAN client would
./mediastack.sh credentials pihole            # its password, and what it is for
./mediastack.sh set-credentials pihole        # a new password (it is recreated)
./mediastack.sh disable pihole                # off — point your devices at another DNS first
```

## What mediastack sets up

- **DNS for every origin**: on Docker's network every LAN client looks like a
  stranger to it, and its default ignored them all — so it answers everyone.
- **Its password**, or none behind the portal (above); before the portal goes,
  its password is restored and proven while its port is still this host's
  alone.
- **A real check**: its own health check asks itself on 127.0.0.1 and says
  healthy while the LAN gets nothing, so `doctor` asks from this host's LAN
  address instead.
- **No DHCP**: the stack publishes DNS alone.

## What stays yours

- Block lists, allow and deny lists, local DNS records, groups, clients.
- **DHCP**, if you want Pi-hole to hand out addresses: a drop-in in
  `custom/override.yml` (`cap_add: [NET_ADMIN]`, and `67:67/udp`).

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its settings, lists, query log | `config/pihole/config/` | yes |
| its dnsmasq settings | `config/pihole/dns/` | yes |

## Known gaps

- **An open resolver on a public host**: it answers anyone who asks, and it
  cannot tell the LAN from the internet. At home behind a router that is the
  LAN; on a host with a public address, firewall port 53 to your own
  networks — open resolvers are used in amplification attacks.
- **Disabling it leaves your devices without DNS** until they are pointed
  elsewhere.

## Troubleshooting

- **Devices get no DNS**: `./mediastack.sh doctor` asks it as a LAN client
  would; failing there, `up` recreates it with its listening mode — still
  failing: a firewall on port 53.
- **Its page answers 403**: open it by its address or its route's name; other
  names are refused by Pi-hole itself.
