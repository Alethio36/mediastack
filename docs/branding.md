# Your household's look (branding)

The stack can carry your household's name, picture and colours into the
places people see. These are the notification cards, the portal's sign-in
and dashboard, Jellyfin's sign-in page, and Seerr's title. Nothing here is
required: an empty kit is the shipped look. Everything is done with one
command, [`brand`](commands.md#brand), and every change is checked, then
applied at once.

```
./mediastack.sh brand                      # what is set, and whether each file is usable
```

## What each piece reaches

| Piece | Set with | Where it shows | Unset |
|---|---|---|---|
| **Name** | `PORTAL_TITLE` (`configure` asks it with the portal) | the portal's sign-in ("Welcome to …") and sign-up pages, the Discord sender's name, Seerr's title (its browser tab, sign-in page and installed app), the web panel's title, the line under Jellyfin's sign-in | Mediastack |
| **Icon** | `brand icon <file.png>` | the Discord sender's avatar, the portal's tab icon and its "Start here" card | mediastack's for messages, authentik's on the portal |
| **Logo** | `brand logo <file.png>` | the portal's logo | authentik's |
| **Background** | `brand background <file>` | the portal's sign-in background, and the picture behind Jellyfin's sign-in | each app's own |
| **App icons** | `brand app-icon <service> <file.png>` | that app's card on the portal's dashboard | the shipped icon (`services/<name>/icon.png`) |
| **Accent** | `brand accent <#hex>` | the portal's buttons and links, the button in its emails, Jellyfin's web client | each app's own |
| **Host name** | `brand host <name>` | the foot of each message card: `<name> · ops`, and `· radarr` after it on a card an arr or Prowlarr sent | the host's short name |
| **Message colours** | `brand colour info\|success\|warning\|failure <#hex>` | the colour bar of each kind of message card (mediastack's and Seerr's, through the hub) | mediastack's colours |

Kavita, Audiobookshelf and Navidrome take none of it. People reach them
signed in through the portal, which carries the look.

## The files

Your files are stored in `custom/branding/`. That folder is yours: upgrades
never touch it, and every restore point holds it. The checks:

| File | Format | Size |
|---|---|---|
| icon, app icons | PNG, square | 128–1024 pixels a side, 1 MiB at most |
| logo | PNG | 1 MiB at most |
| background | PNG or JPEG | 5 MiB at most |

A file is judged by its content, not its name: a JPEG renamed `.png` is
refused. A file that later becomes unusable (replaced by hand with a bad
one) is reported by `brand` and by wire. The app keeps showing what it had.

## Changes made in an app's own screens

Each place takes the kit only where the value is still the app's own, or the
one mediastack set last. Suppose you set a logo in authentik's admin screens,
or write a title in Seerr's settings. That value is yours: the next `brand`
or wire leaves it alone and says so ("set in its own screens — yours,
untouched"). To hand it back to the kit, set it back to the app's default in
that app's own screens.

In Jellyfin, the accent lives between two marker lines in its custom CSS.
CSS of your own outside those lines stays.

## Examples

```
./mediastack.sh brand accent "#E6701E"
./mediastack.sh brand icon ~/house.png
./mediastack.sh brand logo ~/logo.png
./mediastack.sh brand background ~/garden.jpg
./mediastack.sh brand app-icon jellyfin ~/our-jellyfin.png
./mediastack.sh brand colour failure "#C0392B"
./mediastack.sh brand logo default         # back to authentik's
```

To see the result, open the portal's sign-in page in a private window.
`./mediastack.sh notify test` sends a test message, with the sender's name and
icon.

To change the name, set `PORTAL_TITLE` in `.env` and run
`./mediastack.sh wire`. Running `configure` again also asks for it.
