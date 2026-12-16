# CrowdSec — an address stopped at the edge

Nothing else in the stack looks at addresses. Jellyfin's throttle counts per
person, so a guesser spreading over many names, a scanner probing every app,
and addresses already known to be bad go unseen. CrowdSec reads the requests
Traefik refuses, and an address that probes for weak spots or guesses
passwords is stopped at Traefik for 4 hours: at every app, not only the one
it tried. Each one is told to ops through the hub.

- **Password guessing** (repeated refused sign-ins on one address: Jellyfin's,
  any app's) gets a **captcha** when you give a captcha key. A family member
  who mistypes solves it and carries on. Without a key, it gets a ban.
- **Probes** (scanners, exploit attempts, known CVE paths, sensitive files)
  get a **ban**.
- **Your own network** (and the stack's) is never judged: private and local
  addresses are allowed, and so is anything you list in `CROWDSEC_ALLOW`.

Traefik only (not NPM). Its decisions reach Traefik through CrowdSec's own
Traefik plugin ([maxlerebourg/crowdsec-bouncer-traefik-plugin](https://github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin)).
`up` fetches it once per version from GitHub and checks it against the commit
pinned in `crowdsec.sh`; it is never fetched from plugins.traefik.io at
Traefik's start.

## Turning it on

```
./mediastack.sh enable crowdsec               # shows its terms first; asks to share or not
```

`enable` shows every term below before its yes/no. Traefik restarts once to
load the plugin; if someone is watching, it asks first, and CrowdSec stays
off the routes until that restart has happened. A captcha needs a site at
hCaptcha (dashboard.hcaptcha.com) or Cloudflare Turnstile, with your domain;
`./mediastack.sh configure` (full) asks for its two keys.

## Its terms

- **What it shares** (`CROWDSEC_LOCAL_ONLY=false`, the recommended answer).
  For each address it stops: the scenario's name, hash and version, the
  time, a random id for this install, and the address with its country.
  When it signs in: which scenarios run here (so which apps), and the
  versions of CrowdSec's parts. Never your logs, usernames or paths. It is
  not enrolled in CrowdSec's console, and its "alert context" (which would
  add usernames and paths) is off. In return, the community's blocklist:
  addresses others caught, stopped here before they try. One does not come
  without the other. `CROWDSEC_LOCAL_ONLY=true`: nothing shared, no list.
- **What is kept here.** Traefik writes each **refused** request (address,
  time, name, path, status, browser) to `CONFIG_ROOT/traefik/access-log`.
  It is trimmed daily, a week is kept, and it is never in a restore point.
  A request that worked is never written: its address can carry a token
  (Navidrome's music apps send `t` and `s`, Jellyfin's an `api_key`). Turned
  off, the log and its trimming are deleted.
- **Locking out.** A family member away from home who trips it is stopped:
  `./mediastack.sh crowdsec unban <address>`, or allow theirs for good in
  `CROWDSEC_ALLOW`. The community's list can hold a shared mobile address too.
- **What it is worth.** Only what reaches the stack from the Internet is
  judged. Straight from the Internet, Traefik sees the visitor's address.
  Through Cloudflare's tunnel, Traefik believes the address the tunnel
  forwards, from the tunnel's own fixed address only (`CLOUDFLARED_EDGE_ADDRESS`,
  outside the edge's pool). Through an upstream of yours (upstream mode), it
  judges the visitor the upstream names — from the upstream's addresses only
  (`UPSTREAM_PROXIES`); one that passes TLS through hands Traefik the visitor
  itself. Reached only on your own network, it does little. doctor reads the
  log and says which.
- **When CrowdSec is down**, Traefik lets everyone through, except the
  addresses it had already stopped (proven, the test box 8 Dec 2026). doctor says
  it is down. Closed instead, every app would be down for everyone during
  each of its restarts.

## Commands

```
./mediastack.sh crowdsec                      # the addresses it has stopped (its own; the community's list is not shown)
./mediastack.sh crowdsec unban 203.0.113.7    # let one through again (within a minute)
./mediastack.sh doctor                        # Traefik fetching its decisions, the log trimmed, who it actually sees
./mediastack.sh logs crowdsec
```

## Settings

| Setting | |
|---|---|
| `CROWDSEC_LOCAL_ONLY` | `false`: shares and gets the community list; `true`: nothing shared (asked by `enable`, after the terms) |
| `CROWDSEC_CAPTCHA` | `off` (a ban), `hcaptcha` or `turnstile` |
| `CROWDSEC_CAPTCHA_SITE_KEY`, `CROWDSEC_CAPTCHA_SECRET` | the captcha's two keys |
| `CROWDSEC_ALLOW` | addresses or ranges never judged nor reported, comma-separated |
| `CROWDSEC_BOUNCER_KEY` | Traefik's key to its decisions, generated; replacing it: `rotate-secrets` says how |

## How it fits

- It sits on a link of its own with Traefik (`crowdsec`, with a way out: its
  hub's parsers, the community's list while sharing), and on `notify` to
  reach the hub. Nothing else reaches it.
- `up` writes what it reads and decides into its config: `acquis.yaml`
  (Traefik's log), `profiles.yaml` (captcha or ban, for 4 hours, each told to
  ops: one message per 30 seconds at most, a line per address with every
  scenario that caught it), `notifications/mediastack.yaml` (the hub's ops stream) and
  `parsers/s02-enrich/mediastack-allow.yaml` (`CROWDSEC_ALLOW`). A changed one
  restarts it, which interrupts no one.
- Its parsers and scenarios come from CrowdSec's hub, and it updates them at
  each start. They are not pinned.

## Known gaps

- **IPv6 visitors arrive as a local address.** Docker's proxy hands Traefik
  an IPv6 connection from the edge's gateway, so they are never judged.
  doctor says so when every refused visitor looks local.
- **The portal's own sign-in is not watched.** authentik answers a wrong
  password with a page, not a refusal, and writes its log only to its
  container's output, which nothing here can read without the Docker socket.
  Its own lockout guards it.
- **Its parsers are not pinned.** A hub update could change what it catches.
- The ban and captcha pages are the plugin's own, not in the household's look.
- **`cscli notifications test` sends nothing here**: CrowdSec's test exits
  before the message's 30-second grouping is over. `./mediastack.sh notify
  test ops` proves the hub; a real decision proves the rest.
- **An address caught by several scenarios at once gets a decision from
  each** (CrowdSec weighs a batch of alerts before storing any): `crowdsec`
  lists it once, the ops message names it once.
