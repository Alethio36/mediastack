# OliveTin — the web panel

The web panel puts the stack's safe commands behind buttons, so routine work
needs no shell: live per-service status tiles, and Diagnostics, Services,
Maintenance and People actions (an invitation link, ready to copy). It is thin by design: no Docker access, and it can run
only a fixed list of commands, each as one SSH call to a wrapper that allows
nothing else.

## Turning it on

It is installed by its own command — never by `enable` or `configure`, since
it needs a host user, an SSH key, the wrapper and a sudoers entry:

```
./mediastack.sh frontdoor-install
```

`configure` offers it when Traefik is on. Its address:
`https://panel.<your domain>`. The full guide:
[docs/frontdoor.md](../../docs/frontdoor.md); the safety model:
[docs/frontdoor-safety.md](../../docs/frontdoor-safety.md).

## Signing in

**Its admin** (`PANEL_ADMIN_USER`, its password in `credentials`;
`set-credentials panel` changes it) is one of the stack's own logins.
**With the portal**, it is behind the gate and needs no login of its own: it
trusts the portal's identity headers, which reach it only from the edge, on a
network the two share alone. Its own admin is then only the way in without
the portal.

## Commands

The ones that touch the panel; every option is in
[docs/commands.md](../../docs/commands.md), or `./mediastack.sh help <command>`.

```
./mediastack.sh frontdoor-install             # install it, or bring it up to date
./mediastack.sh frontdoor-refresh             # its config and status tiles, now (a timer does it on its own)
./mediastack.sh set-credentials panel         # a new admin password
./mediastack.sh uninstall                     # removes it with the rest (its user, key, sudoers)
```

## What mediastack sets up

- **The host side** (`lib/frontdoor.sh`): the `olivetin` user, its SSH key and
  pinned host key, the forced-command wrapper `/usr/local/bin/olivetin-frontdoor`
  and `/etc/sudoers.d/mediastack-frontdoor` — the only way the panel touches the
  host. `doctor` lists them under "on this host, outside this folder".
- **Its buttons**: the safe commands only, from one table; anything else —
  including another form of a button's command — is refused by the wrapper,
  whatever the panel sends.
- **Its look**: the household's name and colours (`brand`).
- **Its status tiles**, refreshed by a host timer.
- **The portal's sign-in**, while the portal runs.

## What stays yours

- Nothing to configure in it: its config is generated, read-only to it.

## What it stores where

| What | Where | In a restore point |
|---|---|---|
| its generated config, sessions, theme, tiles | `config/olivetin/` | yes |
| the host side | outside this folder (above) | no — `frontdoor-install` rebuilds it |

## Known gaps

- **The panel keeps what a run printed**: an invitation link stays in its
  history for admins to see. The Invite button always sets an expiry, and with
  the portal the link works once.
- **Only what the table allows**: anything not on it needs the shell — by
  design ([docs/frontdoor-safety.md](../../docs/frontdoor-safety.md)).

## Troubleshooting

- [docs/frontdoor.md](../../docs/frontdoor.md) — enabling it, the buttons,
  keeping it fresh.
- **A button fails**: its output says why; the same command in the shell
  shows more.
