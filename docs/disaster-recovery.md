# Disaster recovery — full rebuild from a restore point

The machine is gone; its restore points are not. A restore point holds every
service's config, `.env`, your own files and the exact images that ran —
everything but media ([backups.md](backups.md#what-a-restore-point-holds):
what is in one, and how points, restores and rollbacks work). A dead host
rebuilds like this:

1. Fresh Debian/Ubuntu host with `git` (`sudo apt-get install -y git`).
   Mount/attach the disk or share holding your old `BACKUP_ROOT` (and your
   media).
2. Put the old answers back *before* installing — install offers to run
   configure, and configure should start from them:
   ```
   git clone <your-mediastack-repo> && cd mediastack
   cp /path/to/backups/<TIMESTAMP>/env .env && chmod 600 .env
   tar -xzf /path/to/backups/<TIMESTAMP>/custom.tar.gz   # if the point has one
   ```
   Edit `.env` if paths differ on the new host. With your own certificate,
   put its two files back where `TLS_CERT_FILE` and `TLS_KEY_FILE` point —
   they live outside the stack. Lost them? Points from Nov 2026 hold Traefik's
   copy: `sudo tar -xzf <TIMESTAMP>/traefik.tar.gz traefik/certs` gives
   `traefik/certs/fullchain.pem` and `privkey.pem`.
3. `./mediastack.sh install`, and at "Configure now?" answer yes: configure
   takes the restored answers and asks only what no longer works here (a
   certificate whose files are missing, say). It recreates users, group and
   folders from the UID map. At "Start everything now?" answer **no** — the
   restore starts it.
4. If the point is not already inside the new `BACKUP_ROOT`, copy it there
   (configure made that folder root-owned):
   `sudo cp -a /path/to/backups/<TIMESTAMP> <BACKUP_ROOT>/`
5. With the web panel on (the summary says "not installed yet"):
   `./mediastack.sh frontdoor-install`.
6. `./mediastack.sh restore --all --from <TIMESTAMP>` — restores every
   config, holds every service at the exact image it ran before, and
   starts the stack as `up` does (its checks, gluetun proven, then the VPN
   group). With the report on, it brings back its install ID and token: the
   watchdog sees the same install, its counters started again under a new
   `seq_epoch`. A token rotated since the point was taken is refused by the
   receiver (doctor says so): ask it for a current one, then
   `./mediastack.sh report set`. Restoring onto a second machine while the first still runs
   is a clone, not a recovery: run `./mediastack.sh report new-id` there.
7. `./mediastack.sh wire`, then `./mediastack.sh trash-sync` if you use TRaSH
   profiles — the steps configure would have run after `up`.
8. `./mediastack.sh doctor && ./mediastack.sh leak-test` — both must pass.
9. When satisfied, `./mediastack.sh unhold all` to resume normal updates
   (it only records the release; the next `update` applies the newer images).
   Until then every service is held: restore's last line says so, and
   doctor asks after 14 days.

Practice this once on a scratch VM before you need it. The restore drill is
the only real proof your backups work.

**Let's Encrypt certificates come back with the point.** Traefik's folder is
in every restore point, so a rebuilt host serves the certificate it had
instead of asking Let's Encrypt anew (it allows only 5 identical certificates
a week). Restore points made before Nov 2026 lack it: the certificate is then
issued again.

**Where restore points live.** All of this assumes the restore points outlived
the host. Keep `BACKUP_ROOT` on another disk or a NAS — `doctor` warns when it
shares a filesystem with the configs, which the default `./backups` does.

**With the portal (authentik).** Every sign-in goes through it, so it is the
part to get right. Its database lives in its config folder and is restored
with everything else; the secrets that open it (`AUTHENTIK_SECRET_KEY`,
`AUTHENTIK_DB_PASSWORD`, `AUTHENTIK_API_TOKEN`) are in the restore point's
`env` — restore the two together, never a new `.env` over an old database
(with those secrets missing from `.env`, the tooling refuses to start it). The stack's own app
accounts (Jellyfin's local admin, Audiobookshelf's root, Kavita's admin) stay
the way in while the portal is down: their logins are in `credentials`, and
the password forms are behind the addresses `credentials` prints.
