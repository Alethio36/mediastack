# The manual validation checklist

What a person checks by hand, after the automated run
([design-stress.md](design-stress.md)) — the flows only a person can judge,
on real clients. Copy it, tick as you go, and note anything odd beside the
line, even when it passed. Run it once on the configuration you will live
in, and again after the pins move.

Each line is **what to do → what must happen**. Lines that say *(the
portal)*, *(Wizarr)*, *(the VPN)* or *(no VPN)* apply only to that setup; the
rest apply to every one.

The automated run covers each line's mechanics on a test box. This list is
what it cannot see: real clients, real hardware failing, real time passing.

## Install
- [ ] A fresh install from the answers file → finishes; `doctor` shows no FAIL beyond "no indexers".
- [ ] The how-to page and the README's first chapter → match what you just saw.
- [ ] `./mediastack.sh status` → every service you chose, running.

## The portal and accounts
- [ ] Sign in to the portal as the admin → each app's tile opens it, signed in.
- [ ] A signed-out browser at a gated tool (an arr, the panel) → the sign-in page, never the tool.
- [ ] Invite a person (Wizarr or `invite`) → they sign up from the link, then reach Jellyfin and the readers without another password.
- [ ] `link-account` an existing Jellyfin account → the person signs in through the portal and finds their own history.
- [ ] Two people watching at once → each has their own *Continue watching*.
- [ ] *(the portal)* A phone companion app (nzb360, LunaSea) with a device's app password (the portal: Settings → Credentials → *New App Password*; [README](../README.md)) → it reaches the arrs; that app password deleted → refused within a minute.
- [ ] *(Wizarr, or no sign-in)* The panel from a signed-out browser, and its API by `curl` with no login → refused, both.

## Requests to playback
- [ ] A request in Seerr → it reaches the right arr (a 4K request: the 4K one).
- [ ] The arr finds a release through Prowlarr → the client downloads it, behind the VPN.
- [ ] *(the VPN)* The download client's own settings → bound to the tunnel (qBittorrent: *Network interface* `tun0`); `leak-test` → every check proven.
- [ ] *(no VPN)* The same settings → any interface, never `tun0`; `leak-test` → says there is no VPN to test, and nothing fails.
- [ ] The import → the file lands in the library folder, renamed, owned by the arr and the media group.
- [ ] Jellyfin → the title appears without a manual scan; it plays on a TV client, a phone and a browser.
- [ ] Subtitles (Bazarr) → found for the new title.
- [ ] Search (Meilisearch plugin) → finds it at once by a word from its title, misspelt too; with Meilisearch stopped, Jellyfin's own search still finds it.

## The other media
- [ ] Kavita, Audiobookshelf, Navidrome → each opens its library, signed in through the portal.
- [ ] LazyLibrarian and Lidarr → a search reaches the client and imports.
- [ ] Live TV → a channel plays in Jellyfin; the guide shows programmes.

## Reaching it
- [ ] From outside the house (a phone on mobile data) → the portal by its name, a valid certificate.
- [ ] The Cloudflare tunnel, if used → the same from outside; `doctor` shows it connected.
- [ ] The Cloudflare tunnel, end to end, without Total TLS (a stack two levels deep, `media.example.com`:
      services/cloudflared/README.md) → in the tunnel's dashboard, a public hostname one level deep
      (`mstest.example.com`) → service `https://traefik:443`, its *Origin Server Name* and *HTTP Host Header*
      both `jellyfin.media.example.com`; from a phone on mobile data, `https://mstest.example.com` shows
      Jellyfin's sign-in (Cloudflare → the tunnel → Traefik by the right name → Jellyfin). Jellyfin, not a
      gated app: the portal's redirects carry the real name. Delete the hostname after.
- [ ] NPM, if used → each proxy host answers with its certificate.
- [ ] Upstream, if used → reached through the VPS; the visitor's real address in the logs.

## The data
- [ ] `add-mount` for an NFS share → mounted, in fstab; `doctor` says whether root comes through and names any folder closed to the media group.
- [ ] A backup by hand → a restore point listed.
- [ ] Restore one app from it → the app back as it was at that point.
- [ ] `restore --all` on the test box → the whole stack back.
- [ ] A real outage of the share (on the test box: switch the NAS off, or stop its NFS service) → every service that mounts the data root stops and stays stopped; `doctor` names the share; nothing writes into the empty folder underneath.
- [ ] The share back → those services start again by themselves within ~15 minutes; nothing on the share lost.

## Keeping it running
- [ ] Notifications → a household message and an ops message each arrive where they should (phone).
- [ ] The next morning → the 06:00 doctor report arrives on the ops stream, on the phone, and reads true.
- [ ] Unplug the box's internet for a few minutes → `doctor` says *this box does not reach the internet* (not a VPN or app fault); plugged back → everything recovers by itself.
- [ ] A reboot of the host → the stack comes back by itself; *(CrowdSec)* a visit from outside still gets through Traefik (CrowdSec answering it), and `./mediastack.sh crowdsec` lists its decisions.
- [ ] A certificate inside its renewal window (Traefik renews ~30 days before expiry) → renewed by itself; the browser shows the new expiry date.
- [ ] `update --dry-run` → with the pins, nothing to change.
- [ ] `upgrade` to the next commit → its steps run; the stack healthy after.
- [ ] `leak-test` → every check proven.
- [ ] The panel (OliveTin) → each action it offers works and needs a sign-in.
- [ ] `support` → a report with no secret in it.

## Afterwards
- [ ] Anything noted → an issue or a line in the roadmap, before the next run.
