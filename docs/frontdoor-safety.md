# Front-door safety

`mediastack.sh` is designed so it can be exposed through a thin web front door
(such as OliveTin) that runs its verbs via a narrow `sudo NOPASSWD` entry
limited to this one script. That model keeps the blast radius of a compromised
front end down to "can run this script's finite, validated verbs" rather than
"has root on the host" — but only while the script itself cannot be turned into
an arbitrary-root shell.

## The contract

Two properties must hold, and CI enforces them
(`scripts/audit-frontdoor-safety.sh`, run in the lint workflow):

1. No `eval`. Ever.
2. No interpolating `sh -c "…"` / `bash -c "…"`. Static single-quoted forms
   (`sh -c 'iptables -S …'`) are fine — they carry no caller data. The
   double-quoted form permits variable interpolation and is the injection
   vector; pass data as separate argv, never built into a shell string.

A third property is required but cannot be mechanically checked and stays a
human-review responsibility:

3. Every verb that takes user input validates it against an enumerated set
   before use (the existing `svc_exists` / label-whitelist guards). A new verb
   that takes free text and acts on it — or one that relays free text into a
   config file or another command — must not be exposed through the front door.

## What the audit does and does not do

The audit is a **tripwire, not a proof**. It catches the two patterns in (1)
and (2) that would definitely break the model, so a regression fails CI. It
does not verify (3); do not read a green audit as "safe to expose any verb."

## Host-side requirements (not checkable in CI)

- `mediastack.sh`, `lib/` and `services/` must **not be writable by the front-door user**
  (they are the operator's, as a clone is). If the sudo target is writable, a
  compromise rewrites what runs as root and the whole model collapses.
- **The trust boundary, stated plainly:** the panel's sudo entry and every
  timer (`mediastack-update`, `-backup`, `-manifest`, `-audit`, the VPN boot
  guard) run this tree *as root*, and the tree belongs to the operator.
  Whoever can write it — the operator, or anyone who has their account — is
  root at the next button press or at 04:00. One operator, one trust domain:
  that is the model, and it is why the operator's account is the thing to
  protect (key-only SSH, no shared logins), not the panel.
- The front end runs **unprivileged** with **no `docker.sock` mount** — its
  only elevation is the narrow sudo entry to this script.
- Front-door arguments come from **enumerated lists** (see the `list` verb),
  never free text.

## Where the line is

Two independent lines decide whether a verb can go on the panel:

1. **No free-text input reaches a verb (architectural, enforced).** The wrapper
   guarantees it: charset allowlist, then the whole command must match one a
   button runs (its pinned shape: the literal words, a name where a dropdown
   goes, one of the fixed choices where a choice goes), and argv is never a
   shell string. Behind the wrapper, the verb registry (`VERBS`
   in `mediastack.sh`) declares each verb's argument contract (`none` /
   `max=N` / `allow=<flags>`) and `main()` rejects anything outside it, so an argument the wrapper lets through still
   has to be one the verb accepts. In the panel this becomes one invariant — *every action
   argument is an entity/choice dropdown or a confirmation, never a bare
   `type: string` text box.* This is the big line and it's mechanical.
2. **Blast radius (judgment).** A few verbs take no free text yet are too
   destructive to sit one tap away for whoever is signed in to the panel (an
   admin, through the portal when it runs; the panel's own login otherwise).
   That — not input safety — is the only reason they stay off.

## Verbs exposed through the front door

**One table decides:** `PANEL` in `lib/frontdoor.sh`, one line per button. The
panel's actions and dashboard are generated from it, and so is the wrapper's
whitelist (at `frontdoor-install`): one pinned shape per button, so a command
is reachable through the panel's key exactly when a button runs it, in that
form, never otherwise. The whitelist used to hold verbs and an argument
count; a button for `access` (the list) would then have let `access grant` or
`access admin` through. Now a verb's other forms never pass, and an entity
slot takes a name, never a flag (`logs --yes …` is refused). Arguments come only from placeholders (a dropdown fed by a
host-refreshed list, or fixed choices); the format has no free-text input type,
so rule 1 above holds by construction. Adding a line to `PANEL` is the security
decision — review it as one. Existing installs pick up a changed whitelist on
the next `frontdoor-install`; until then a new button is refused ("not
permitted"): the table can never make the wrapper allow more than it lists.

**Where the boundary lives.** Everything that decides what can run as root —
`PANEL`, the wrapper, sudoers, the pinned key and host key — is in
`lib/frontdoor.sh`. The panel app (OliveTin) is a provider,
`services/olivetin/olivetin.sh`: it only turns `PANEL` into the app's own
config, theme and passwd (`panel_*`). A provider cannot widen access — a
command it renders still has to pass the wrapper's whitelist — and
`scripts/test-frontdoor.sh` fails if the boundary's pieces move out of
`lib/frontdoor.sh` or the provider's rendering moves into it.

Today's buttons run: `update`, `enable`, `disable`, `vpn-apply`, `wire <svc>`,
`backup`, `rollback`, `unhold`, `up`, `fix-perms`, `trash-sync`,
`notify test ops|users|all`, `invite --expires 1|7|30 --link-only`,
`frontdoor-refresh`, plus the read-only reports `doctor`, `status`,
`leak-test`, `logs`, `wire --verify`, `backup verify`, `backup list`,
`trash-sync --dry-run`, `access` (the list) and `users`. (`vpn` and `list`
were whitelisted with no button until the whitelist was generated; they are
no longer reachable.)

`invite` prints a credential: a sign-up link. OliveTin shows a run's output
to admins in its history, so the button always passes an expiry (never
Wizarr's never-expiring link) and `--link-only` (the link alone, for the
output's copy button); with the portal the link is single use too. mediastack's
own run record keeps only that invite ran and how it ended. `--email` stays
on the command line (an address is free text).

`scripts/test-frontdoor.sh` (CI) runs the real generated wrapper: every button
passes; every CLI-only verb below is refused, and so is every other form of a
button's verb (`access grant`, `notify clear`, a bare `invite`, …); shell
metacharacters and extra arguments are refused; a PANEL line the wrapper
cannot pin stops the render.

`logs` is exposed via `logs <svc> --no-follow` — the bounded snapshot. The
interactive default still follows (`-f`), which would hang a front-end action,
so the panel always passes `--no-follow` (a literal in the action, not input).

Held CLI-only:
- **Secrets:** `credentials`, `set-credentials` — their output is lasting
  passwords, and the panel keeps what a run printed.
- **Blast radius:** `restore` (overwrites config + holds every image across the
  whole stack), `down`, `uninstall`, and `access`'s changes (`tier`, `grant`,
  `revoke`, `admin`, `portal`: who may open what, and who is an admin). Note
  `rollback <svc>` — the single-service half of `restore` — *is* exposed; the
  stack-wide forms are not.
- **Free text (fails line 1):** `new-service`, `configure`, `add-mount`,
  `invite --email`, `notify set|send`, `traefik-setup`, `install`, `upgrade`,
  `frontdoor-install`.

## Control-plane services are disable-able from the panel — on purpose

`traefik` and `olivetin` both carry `mediastack.managed`, so they appear in the
panel's Disable dropdown. Disabling `traefik` kills all HTTPS routing; disabling
`olivetin` kills the panel itself. This is intentional — the operator keeps full
control from the panel. There is no guard; treat those two entries with care.
