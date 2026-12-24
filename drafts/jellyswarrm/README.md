# Jellyswarrm — your Jellyfin and your friends' as one — DRAFT

*A draft (drafts/README.md): nothing in the stack reads this folder, it is
not offered, installed or tested. Drafted 24 Dec 2026.*

**Written against** (what to re-check when it is picked up): the stack at
`c53cff1`; Jellyswarrm v1.0.0 (11 Nov 2026, still marked "in development"
upstream), its `docs/config.md` read that day. **Images are tags, not
digests**: `scripts/check-registries.sh` pins them when it ships. Its
earlier evaluation: docs/roadmap.md, "Several households' Jellyfins as one".

Jellyswarrm sits in front of several Jellyfin servers and answers Jellyfin
apps as **one server**: libraries with the same name merged, the same film
on two servers shown once with a version from each, Continue Watching and
Next Up merged, each person's accounts on the servers mapped to one
Jellyswarrm login. The owner's call (Dec 2026): in the stack, end-user
configurable, everything documented.

## The words

- **The host:** the stack that runs Jellyswarrm. Only one of the households
  runs it.
- **A member server:** any Jellyfin it shows, this stack's included. A
  member installs nothing.
- **A mapping:** one person's Jellyswarrm account linked to their account on
  one member server.

## Its address

- `swarm.<your domain>`. People point their Jellyfin app at it, as at any
  Jellyfin server.
- **No portal gate in front:** a Jellyfin app can't sign in through the
  portal's web page, so the gate would lock every app out. Jellyswarrm's own
  login is the guard: it lets in only someone whose username and password one
  of its member servers accepts.
- **Its admin screens (`/ui`) are gated:** admins only, behind the portal,
  with Jellyswarrm's admin login behind that.
- **Never through the VPN:** household streams don't go out through a
  commercial VPN.
- People outside the network reach it only if the stack's public edge mode
  is on (docs/edge.md), like Jellyfin.

## How a stream travels: the two modes

Each member server has its own mode. The choice is about bandwidth and
reach.

### Proxy

The stream passes **through Jellyswarrm**. The viewer's device only ever
talks to Jellyswarrm.

- **Use it for this stack's own Jellyfin.** The files are on the same box,
  so the stream crosses the home's upload once either way: proxying costs
  nothing extra, and Jellyfin's address stays inside.
- **Use it for a member people can't reach directly:** a friend's server
  with no public address, reached over a private link between the two
  houses (a WireGuard mesh such as NetBird).
- **Don't use it for a friend's server that people can reach directly:**
  every stream would come from the friend's home to yours and then out again
  to the viewer, using **both** homes' upload. Two viewers of a 10 Mbps film
  from the friend's server would take 20 Mbps of your upload as well as
  theirs.

### Redirect

Jellyswarrm sends the viewer's device **straight to the member server** to
play. The stream never touches the host.

- **Use it for a friend's server that is open to the internet.** Their
  streams cost your connection nothing.
- **It needs every viewer to reach that server:** its address must be public
  and its certificate valid. A server reachable only from inside its own home
  won't play for anyone outside it.
- **The viewer's device sees the member's address.** For a friend's public
  server that is no secret, but it is one to know.

**Transcoding** always happens on the server that holds the file, in either
mode.

## Accounts: who signs in as what

### Automatic accounts (`JELLYSWARRM_AUTO_CREATE_USERS`, on by default)

Someone signs in to Jellyswarrm with a username and password. Jellyswarrm
tries them on its member servers; where they work, it **creates the
Jellyswarrm account and maps it** to that server's account. Nobody makes
accounts by hand.

- **This household's people** sign in with their **portal** username and
  password: this stack's Jellyfin checks them against the portal (LDAP), and
  they are mapped to their own accounts here.
- **A friend's people** sign in with their login **on the friend's server**,
  and are mapped to it.
- **Same username and password on two servers:** both are mapped at once.

Turn it off when only accounts made in Jellyswarrm's screens should get in:
safer, more work.

### Federation: a member's admin credentials

Given a member server's **admin** credentials, Jellyswarrm can create
accounts on that server for people who don't have one there, and map them.

- **Fine for a friend's server,** if the friend agrees: your people get
  accounts there without the friend making them.
- **Never this stack's.** Accounts Jellyswarrm made here would be plain
  Jellyfin users that bypass the portal: no two-step sign-in, no people-sync,
  none of the library access rules, and a username that may later clash with
  a portal account. And Jellyswarrm would hold this Jellyfin's admin
  password. **The stack never gives it this server's admin credentials.**

### The friend's people on this server: a guest invite

To let a friend's people watch this server's libraries, invite them to the
portal as **guests**:

```
./mediastack.sh invite --guest      (to build: see "Shipping it")
```

A guest is a portal account outside the household group, granted Jellyfin
alone (the portal's per-app grant, `app-jellyfin`). They get Jellyfin and
nothing else: no requests, no books, no music. The portal, two-step sign-in
and the library access rules all apply. To give a guest more later:

```
./mediastack.sh access grant <user> <app>
```

On a stack without the portal, Wizarr's invite does the same job: there is
no LDAP there, so nothing clashes.

### Different usernames or passwords on each server

Each person links the other server themselves, in Jellyswarrm's own
screens: **Connected Servers**, with that server's password or with Quick
Connect (approved from an app already signed in there).

## The settings

Each is a `.env` setting (`advanced`: read with a default, set it only to
change it), then `./mediastack.sh up`.

| Setting | Default | On | Off |
|---|---|---|---|
| `JELLYSWARRM_AUTO_CREATE_USERS` | on | anyone a member server accepts gets in and is mapped | only accounts made in its screens get in |
| `JELLYSWARRM_MERGE_LIBRARIES` | on | "Movies" here and "Movies" there are one library | each server's libraries listed apart |
| `JELLYSWARRM_DEDUPLICATE_MEDIA` | on | a film on both servers is one item, a version from each; Continue Watching and Next Up merged | the film listed twice |
| `JELLYSWARRM_SERVER_NAMES` | on | each title carries its server's name | titles look the same wherever they play from |
| `JELLYSWARRM_SERVER_NAME` | Jellyswarrm | the name apps show for it | — |

**Examples:**

- *Two households, the same films:* leave all on. People see one Movies
  library; a film both have shows once, and plays from whichever version
  they pick.
- *A friend with a very different library:* turn `MERGE_LIBRARIES` off if
  their "Movies" isn't a library your people want mixed in.
- *Server names cluttering the titles:* turn `SERVER_NAMES` off once people
  know where things come from. With deduplication on, the version picker
  still shows which server each version is on.

## Adding a friend's server

Once, in Jellyswarrm's admin screens (`swarm.<domain>/ui`, admins only):
**Servers → Add**: their public address, mode **Redirect** (if open to the
internet) or **Proxy** (if reached over a private link), a priority, and
their admin credentials only if they agree to federation. Typed there, the
friend's password never goes on a command line or into `.env`.

This stack's own Jellyfin is added by `wire`: its internal address, Proxy
mode, no admin credentials.

## Its secrets

| Secret | What it does | Rotated |
|---|---|---|
| its admin password | the `/ui` screens | by every `rotate-secrets` run, like any other |
| `JELLYSWARRM_SESSION_KEY` | encrypts its sessions (and, to verify, the passwords it stores for mappings) | only by `rotate-secrets --jellyswarrm` |

**Why the session key is apart:** a new key signs everyone out, and if it
also encrypts the stored mapping passwords, every mapping becomes unreadable:
each person signs in again and relinks their other servers, and federated
servers' admin credentials are typed again. `rotate-secrets --jellyswarrm`
says which of these happen before it runs, and asks.

**What a relink never loses:** watch history, progress, favourites and
played state live **on each member server**, in the person's account there,
not in Jellyswarrm. A relink maps the same account again, so it all comes
back. What can go: Jellyswarrm's own record of which accounts are linked,
and (to verify) anything an app cached against its item ids, such as
downloads for offline play.

The key is generated once, kept in backups as a must-keep item: losing it
costs the same as rotating it.

## Done

- `compose.yml` — port 3000, its data in `CONFIG_ROOT/jellyswarrm`
  (`jellyswarrm.toml` and its database), `swarm.<domain>`, its own login,
  never the VPN; the household's settings from `.env` with upstream's
  defaults.
- `env.tsv` — its admin and session key (generated), the four settings and
  its name.
- `wire.tsv` — wants the media server (this stack's Jellyfin).

## Not done

- **wire's half** (`jellyswarrm.sh`): this stack's Jellyfin as a server
  (`preconfigured_servers` in `jellyswarrm.toml`, or its API: internal
  address, Proxy, no admin credentials); doctor's checks (it answers, every
  member is reachable, this stack's entry is still right).
- **The `/ui` gate:** a Traefik route on that path with the portal's gate,
  the rest without (the routes-from-files mode can do it; to write).
- **Whether the image runs as a given user** (`user:`), its health path, its
  error labels.

## To settle in the spike

- **Same username, different people:** "john" here and "john" on the
  friend's server. With different passwords, can the second sign in under
  that name at all?
- **Watch progress on a merged item:** which server's progress shows, and
  where a new view is recorded.
- **What the session key encrypts,** and whether a new key can re-encrypt
  the stored mappings instead of losing them.
- **Item ids after a rotation:** whether apps' offline downloads survive.
- **Federation and automatic accounts together:** does federation also
  create accounts for people who signed in automatically?
- **Library defaults on the friend's server:** accounts made there get that
  server's defaults: the friend's setting, to tell them about.

## Shipping it — what changes outside this folder

- `lib/rotate.sh` — Jellyswarrm's `_secrets` and `_secret_rotate`: its admin
  password in every run; the session key only with a new
  `rotate-secrets --jellyswarrm` option, refused otherwise, with its cost
  tag ("everyone signs in to Jellyswarrm again; links to other servers may
  have to be made again")
- `lib/access.sh` — `invite --guest`: an invitation whose account lands
  outside the household group, granted `app-jellyfin` alone
- backups — `CONFIG_ROOT/jellyswarrm` as a must-keep item
- the Traefik route with `/ui` gated
- `lib/env.schema.tsv`, `.env.example` — `JELLYSWARRM_UID`,
  `JELLYSWARRM_UPDATE`, the rows above; a schema bump and its migration
- `docker-compose.yml`, an icon with its licence entry
- the matrix: a fixture that starts a throwaway second Jellyfin as the
  friend's server, testing both modes, automatic accounts and merging
