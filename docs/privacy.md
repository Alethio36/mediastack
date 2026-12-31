# What leaves your box

Every service that talks to the internet tells someone something. This page
lists who that is, what they learn, and which of your two addresses they see:
your **home address** (the host's own internet address) or the **VPN's exit**.
Nothing here is a leak — a leak is traffic that was meant for the VPN leaving
outside it, and `leak-test` proves there is none. These are deliberate flows,
written down so the trade-offs are chosen, not discovered.

The one rule mediastack keeps itself: **no single outside party is asked
about both of your addresses.** A party that saw both could tie your
downloads to your home.

## Through the VPN — they see the VPN's exit, never your home

| Who | Asked by | What they learn |
|---|---|---|
| Indexers, trackers, torrent peers | Prowlarr, the torrent clients, FlareSolverr | what you search for and download |
| The arrs' metadata servers (Radarr's, Sonarr's, Lidarr's) | the arrs | the titles you follow |
| Subtitle providers | Bazarr | the titles you have |
| GitHub | recyclarr (TRaSH guides) | that a recyclarr runs |
| The DNS resolvers you choose (`VPN_DNS_RESOLVERS`; Quad9 and CIRA unless you change it) | gluetun, for every app in the tunnel | every name those apps look up — encrypted on the way (DNS over TLS), spread across them |
| Your VPN provider | gluetun | everything above, by its traffic (the provider sees your home address too: it is who you pay) |
| GitHub (gluetun's server list) | gluetun, every 15 days (`UPDATER_PERIOD=360h`) | that a gluetun runs, for your provider — fetched from gluetun's own list (`UPDATER_PREFER_DIRECT_DOWNLOAD=yes`), never by asking your provider's servers |
| gluetun's block lists | gluetun | that a gluetun runs |
| Cloudflare and Google (a ping to 1.1.1.1 or 8.8.8.8 every minute), cloudflare.com and github.com (a TLS handshake every 5 minutes) | gluetun's own health check | that a gluetun runs |
| With Unbound recursive: the root servers, each top-level domain's (`.com`, `.org`, ...) and each site's own name servers | Unbound, for every app in the tunnel | each only its part of every name (Unbound tells each server only as much as it answers for) — unencrypted past the VPN's exit, as DNS between servers always is, so your VPN provider could read them too |
| With Unbound over TLS: the servers you name (`UNBOUND_TLS_SERVERS`) | Unbound, for every app in the tunnel | every name those apps look up — encrypted on the way |
| Mullvad's address checker, Google's resolver, Akamai's nameserver (only when Google's answer names no subnet), bash.ws | `leak-test` and `doctor` | the VPN's exit address and which resolvers answer for it |

**Why public resolvers and not your VPN provider's DNS:** many queries from
the same VPN exit mix with other people's, so a resolver cannot build a
profile of you; your provider already knows who you are. Naming several
spreads your queries, so no one of them sees them all. A plaintext DNS server
is not offered: gluetun's own documentation warns that one on your network
sends every query outside the tunnel.

**The resolvers you can choose** are the ones gluetun can ask over TLS — it
takes no address of your own (`services/gluetun/resolvers.tsv`, from gluetun's
DNS library; configure lists them on `?`, and `up` refuses any other name).
What each says it keeps comes from its own published policy; "not reviewed
here" means mediastack has not read it.

| Resolver | Blocks | Who runs it, and what they keep |
|---|---|---|
| `quad9 unsecured` *(default)* | nothing | Quad9, a Swiss non-profit: keeps no addresses; no DNSSEC checking |
| `cira private` *(default)* | nothing | CIRA Canadian Shield, a Canadian non-profit: data kept in Canada, audited yearly |
| `quadrant` | nothing | Quadrant Information Security, a research project: says it keeps no logs |
| `libredns` | nothing | LibreDNS, a small operator: says it keeps no logs |
| `cloudflare` | nothing | Cloudflare: addresses kept no longer than 25 hours, audited |
| `google` | nothing | Google: addresses kept in temporary logs for 24 to 48 hours |
| `quad9`, `quad9 secured` (the same service) | malware | Quad9: keeps no addresses; DNSSEC |
| `cira protected` | malware | CIRA Canadian Shield |
| `cloudflare security` | malware | Cloudflare |
| `cleanbrowsing security` | malware | CleanBrowsing: not reviewed here |
| `opendns` | malware | OpenDNS (Cisco): not reviewed here |
| `cira family`, `cloudflare family`, `cleanbrowsing family` | malware, adult | as above |
| `cleanbrowsing adult` | adult | CleanBrowsing: not reviewed here |

**Unfiltered is recommended.** gluetun already blocks known malware domains
itself (its `BLOCK_MALICIOUS`, kept on), and a filtering resolver can block an
indexer or a tracker — with several named, only some lookups at a time, which
is harder to spot. Installs from before December 2026 keep the resolver they
had (Cloudflare, by then the default); `configure` offers the choice.

**Unbound instead of a resolver company** (`enable unbound`, or `configure`'s
DNS question, 2 or 3): the stack's own resolver, inside the tunnel. Recursive,
it resolves by itself — no resolver company sees every name, and your VPN
provider gains little it does not already see (every address the apps
connect to). Over TLS, it asks servers you name, any you trust — not only
gluetun's list. Either way it checks DNSSEC. gluetun's DNS server stays in
front, its block list and cache with it, and asks Unbound on loopback: the
one plain upstream `leak-test` allows. Recursive needs plain DNS to get out
of the VPN: some providers catch it and answer it themselves (NordVPN does),
and Unbound then resolves nothing — `up` finds that out before anything
VPN'd starts, and stops. DNS over TLS is the way round it.
[services/unbound/README.md](../services/unbound/README.md).

**IPv6 is off in the tunnel's namespace** (gluetun's `sysctls`): the tunnel
carries IPv4, and an IPv6 address there would be a way around it. `leak-test`
proves it off every run; where the host has IPv6, it also proves none gets out.

**Names the apps in the tunnel look up but do not exist** go back to gluetun,
never to your home network's DNS (gluetun's `dns: 127.0.0.1`). A VPN'd app
pointed at a machine on your LAN by a short name (`nas`) therefore fails — use
its address.

**A query sent to a private address from inside the tunnel** (your router's,
say) is routed into the tunnel, never onto your LAN — and gets an answer
anyway: something on the VPN's side answers port 53 for any private address,
even one with no server behind it (found with NordVPN, Oct 2026; gluetun has
no such redirect of its own). The apps never send such a query — they ask
gluetun — but an app configured with its own DNS server would be answered
by your VPN provider.

## From your home address

| Who | Asked by | What they learn |
|---|---|---|
| Metadata and artwork sites (TMDB, TheTVDB, MusicBrainz, ...) | Jellyfin, Seerr and the other household apps that look titles up | the titles in your library and the ones your household browses or requests |
| Your notification service (e.g. Discord) | Apprise | every message's text: titles and quality of what was grabbed and imported, health problems, updates, invitations |
| The address you give the report (`report set`; off until then) | the report, its heartbeat, and every ops alert as an event | this install's health every hour by default: the host's load, memory, temperatures and failed units, each disk's space and SMART verdict, every container's state, doctor's findings (redacted as `support` is), waiting updates, the stack's schedules — under a random install ID, never the host's name, an address, a serial or a secret ([design](design-report.md)) |
| Your upstream (upstream mode; off until `upstream set`) | every visitor through it | ending TLS (`terminate`): everything those visitors fetch, in the clear on that machine, and with the cache kit copies of the media they play; passing it through: the names they ask for (SNI) and their addresses — the upstream is yours, so is its provider's view of it ([the edge guide](edge.md)) |
| Your email provider | authentik (invitations, password resets) | your users' email addresses and your portal's name |
| Let's Encrypt and Cloudflare (DNS API) | Traefik | your domain; your public DNS records name the stack's hostnames and their address |
| Container registries (Docker Hub, GitHub, linuxserver.io) | `install`, `update` | which images you run |
| Your OS's package mirrors (Debian's or Ubuntu's) and Docker's apt repository (`download.docker.com`) | `install` (Docker and the tools it needs); the host's own updates, when `system-updates` is on (`docker`, `os-tool` or `full`), in the update window | that this host installs and updates packages: its OS release and which packages it fetches |
| ClamAV's signature mirrors (`database.clamav.net`, on Cloudflare's network; a DNS lookup of `current.cvd.clamav.net` through your host's resolver) | ClamAV (`enable clamav`), its freshclam once a day | that a ClamAV runs: its version, its build's system and processor (linux, x86_64), and a random ID it makes, new with each container (its User-Agent: libfreshclam) — never a file of yours: nothing is uploaded |
| GitHub | `upgrade`; `up` while CrowdSec is on (its Traefik plugin, once per version) | that a mediastack is updated; that one fetches the plugin |
| CrowdSec (`api.crowdsec.net`; its hub, `hub-data.crowdsec.net`) | CrowdSec (`enable crowdsec`) — sharing unless `CROWDSEC_LOCAL_ONLY=true` | sharing: for each address it stops, the scenario (name, hash, version), the time, a random id for this install, and the address with its country; at sign-in, which scenarios run here (so which apps) and its parts' versions — never a log, a username or a path (not enrolled in its console; "alert context" off). Local only: nothing but the hub's parsers fetched at its start (that a CrowdSec runs) |
| Jellyfin's plugin repository (`repo.jellyfin.org` and its mirrors) | Jellyfin | that a Jellyfin runs, and the plugins it installs (`wire jellyfin` installs Webhook and LDAP from it) |
| The search plugin's repository (GitHub: `raw.githubusercontent.com` for its list, `github.com` for its download) — with Meilisearch on | Jellyfin | that a Jellyfin runs, and when it checks for the plugin's updates (`wire jellyfin` installs the Meilisearch plugin from its stable feed) |
| RIPEstat (RIPE NCC) | `leak-test`, once a day | your home address, its network, that network's name (shown so you can tell it is yours) and its address blocks — so the tunnel can be compared against them locally |
| Your host's own DNS resolver | `up`, the boot guard and the 5-minute check — only with your own WireGuard or OpenVPN config (`VPN_PROVIDER=custom`) whose server is given by name | the server's name: it is looked up before the tunnel exists, so outside it — the server your own config names |

**Notifications are outside the VPN on purpose.** An alert that the tunnel is
down must not need the tunnel, and posting through it would tie the VPN's exit
to your notification account. The cost is the line above: the service you send
to reads the messages. The arrs' messages carry a title, its year or episode,
the quality and a poster link — not the release's name, its group or the
indexer. If that is too much to hand a third party, point a stream at a
self-hosted service instead (`notify set ops`).

**Metadata from your home address** reveals what is in your library, not how
it got there — the same as any media server. Sending Jellyfin's and Seerr's
lookups through the VPN is on the roadmap (Security & access).

**The names these apps look up go to your own network's DNS, unencrypted**:
Docker asks your host's resolvers for them, from the host's address (seen
with the day-long census, Dec 2026) — your router, and your ISP's or
whichever resolver it forwards to. The same names travel in the clear in
each HTTPS connection's opening (SNI), so encrypting only the lookups would
hide little; it is parked until after the MVP
([docs/watchlist.md](watchlist.md)).

## Telemetry — off by default

Apps that report to their makers — how they are used, their errors, that
they are installed — have it switched off by the stack (checked in each
app's source, Nov 2026):

| App | What it would send | Switched off by |
|---|---|---|
| Sonarr, Radarr, Lidarr, Prowlarr | error reports (Sentry), the web UI's page views (Piwik), whether the install is active, with each update check | `<APP>__LOG__ANALYTICSENABLED=false` in its compose file |
| Bazarr | a Google Analytics event for every subtitle download and provider throttle | `wire bazarr`, once |
| Navidrome | a daily usage report to insights.navidrome.org | `ND_ENABLEINSIGHTSCOLLECTOR=false` |
| Kavita | daily anonymous stats to Kavita's server | `wire kavita`, once — Kavita then tells its server once that this install opted out |
| LazyLibrarian | how it is set up and used, to lazylibrarian.telem.ch (on by default since late 2026, the first send a day after its start) | `wire lazylibrarian`, once — its notice acknowledged too |
| authentik | a "pageview" to goauthentik.io at every start; error reports | `AUTHENTIK_DISABLE_STARTUP_ANALYTICS`, `AUTHENTIK_ERROR_REPORTING__ENABLED=false` |
| Meilisearch | usage analytics | `MEILI_NO_ANALYTICS=true` |

Version checks — asking the maker's server whether a newer version exists,
which tells it a copy runs and from where — are off where the app has a
switch, because the stack owns updates: authentik (`AUTHENTIK_DISABLE_UPDATE_CHECK`),
Traefik (`checkNewVersion: false`), gluetun (`VERSION_INFORMATION=off`),
LazyLibrarian (its daily GitLab check: `wire lazylibrarian`, once),
Cleanuparr (its check every 10 minutes: `wire cleanuparr`, once), Seerr
(GitHub, whenever an admin's page loads: `wire seerr`, once — and npm's own
check for a newer npm at every start, `NPM_CONFIG_UPDATE_NOTIFIER=false`).
gluetun's other two lookups are off too, pinned whatever its own default
becomes: its check of which resolvers answer, through ipleak.net
(`DNS_RESOLVERS_CHECK=off`), and its lookup of the tunnel's exit address,
through ipinfo.io and others (`PUBLICIP_ENABLED=off`) —
`leak-test` and `doctor` learn that address from Mullvad's checker.
OliveTin's is off by its own default. **These have no switch, and still ask**,
from whichever address the app uses (an app inside the VPN asks through it):
the arrs and Prowlarr (their update server; without analytics it learns only
the version and platform), Wizarr (update.wizarr.dev, its
version in the request), Kavita (GitHub, every 4 to 5 hours and at each
start), Dispatcharr (GitHub, daily), Pi-hole (GitHub, daily) — and
Audiobookshelf's web page, which asks GitHub from each visitor's own browser.

Bazarr's, Kavita's, LazyLibrarian's, Cleanuparr's, Seerr's and Dispatcharr's switches live in their own settings, not in a file the
stack writes, so `wire` sets them once and remembers it: turn one back on in
the app's UI and wire leaves it on. The switches in compose files can be
turned back on in `custom/` (an override file).

Two catalogues are off too, found by the day-long census (Dec 2026):
Navidrome's login-page pictures, whose list it fetched from www.navidrome.org
at every start (`ND_UILOGINBACKGROUNDURL`: one clear pixel instead), and
Dispatcharr's plugin catalogue from dispatcharr.github.io, at start and every
6 hours (`wire dispatcharr`, once — the stack installs no plugin).

Not telemetry, and left on: the apps' lookups of metadata and artwork,
Navidrome's optional music services (Last.fm, ListenBrainz, Deezer artwork),
Seerr's anime lists (raw.githubusercontent.com, mapping anime between
databases), and Jellyfin's plugin repositories (above: its own, and the search plugin's with Meilisearch on).

## How `leak-test` keeps your two addresses apart

- **Your home side**, from the host: RIPEstat is asked for your address, its
  network (ASN), that network's name and all of its IPv4 blocks. The answer is
  kept in `local/host-identity` (private, never committed) and refreshed once a day at
  a random time (`host-identity`, its own timer) — never inside a leak-test, so
  no run asks about your home address and the VPN's side by side.
- **The VPN side**, from inside gluetun: Mullvad's checker gives the exit
  address, Google's resolver the subnet a UDP query came from (Akamai's
  nameserver its address, when Google's answer leaves the subnet out), bash.ws every
  resolver that answered ten never-seen names.
- **What the host itself sees**, with no outside party at all: every
  connection the host tracks from gluetun's address (conntrack) must go to the
  VPN server or the stack's own network, and a lookup of a name nobody knows,
  made inside the tunnel, must never leave the host as a query (tcpdump). Both
  tools are added by `install` and removed by uninstall — unless they were
  already on the host. gluetun changes servers on its own, and the old
  server's connection stays tracked for up to ~2 minutes: it is excused only
  on the tunnel's own port, so the test may wait that long while it watches
  (tcpdump, on the host) what gluetun's address sends that server. A packet
  from gluetun's address to it is a leak; the old server still calling in is
  not (it renews the tracked connection, but nothing leaves). On any other
  port it is a leak at once. Without a capture, a connection still tracked
  after the wait is a leak.
- **The comparison is local.** A VPN-side address that is one of yours, or
  inside your network's blocks, is a leak (`FAIL`); a resolver in your own
  network is a leak. None of these parties is told about the other side.
- A check that cannot run — a service down or rate-limited, no record of your
  address — is `UNPROVEN`, never a pass, and says why.
