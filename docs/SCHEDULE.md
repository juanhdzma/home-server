# Scheduled tasks

What runs on its own and was set up by hand. Ubuntu defaults and the internal cron jobs of each image (Pi-hole, Nginx Proxy Manager, Portainer) aren't listed.

The host runs in UTC. Times are Colombia time (UTC-5), with UTC in parentheses.

| Colombia time | Task | Frequency | Configured in |
|---|---|---|---|
| Every 15 minutes | [Public isolation](PUBLIC.md#block-private-addresses) follows the home's public IP | Always | [`firewall/public-isolation.timer`](../firewall/public-isolation.timer) |
| 00:30 (05:30 UTC) | [Backup](#backup) of the Docker volumes | Daily | [`backup/home-backup.timer`](../backup/home-backup.timer) |
| 01:00 (06:00 UTC) | [Watchtower](#watchtower) updates the images | Daily | [`watchtower/docker-compose.yml`](../watchtower/docker-compose.yml) |
| 01:30 (06:30 UTC) | [unattended-upgrades](#unattended-upgrades) | Weekly | `/etc/apt/apt.conf.d/20auto-upgrades` |
| 03:00 (08:00 UTC) | Automatic reboot, only if an update asks for it | When needed | `/etc/apt/apt.conf.d/51auto-reboot` |

## Backup

Every night at 00:30 Colombia time, an encrypted copy of every Docker volume goes to a Cloudflare R2 bucket with restic. It keeps 7 daily, 4 weekly and 6 monthly snapshots, and Telegram is told when something fails, in Spanish: which step failed, the likely cause and what to check, plus the command and its last error lines. On Sundays it also reports how much space the repository uses and how many snapshots it holds, even if that run failed; run `sudo REPORT=1 /usr/local/bin/home-backup` to get that report on demand; it only reports, it does not run a backup. Only one run can go at a time: a second one exits with `home-backup is already running`. Before copying, it also checks that the [public isolation](PUBLIC.md#block-private-addresses) rules are loaded and alerts on Telegram if they or their timer are not; the backup still runs. If Docker is stopped, for example for maintenance, it alerts and skips that night instead of starting Docker again. The files are in [`backup/`](../backup). It runs right before the weekly updates and Watchtower, so there is always a fresh copy ahead of them.

- **Left out:** Pi-hole's query history and the old gravity copy, which are large and regenerate on their own. To leave a whole volume out, add its name to `EXCLUDE_VOLUMES` in `/etc/home-backup.env`. Separate several with spaces and keep the quotes: `EXCLUDE_VOLUMES="first second"`.
- **Consistent copies:** SQLite databases are copied read-only with `sqlite3 .backup` while the apps run. A hot journal left by a crashed app makes the copy fail with an alert until the app opens the database again. Portainer is stopped for a few seconds, because its database isn't SQLite.
- **New volumes** are included without any change.

### Install

You need an R2 bucket, an R2 API token with **Object Read & Write** limited to that bucket, and an encryption password for restic. Keep that password outside the server: without it the backups can't be read.

If the repository already exists because you are rebuilding the server, follow [Restore after a rebuild](#restore-after-a-rebuild) instead. A backup taken before restoring uploads empty volumes as `latest`.

```sh
sudo apt install restic sqlite3 rsync
sudo install -m 755 backup/home-backup.sh /usr/local/bin/home-backup
sudo install -m 644 backup/home-backup.service backup/home-backup.timer /etc/systemd/system/
sudo install -m 600 backup/example.env /etc/home-backup.env
sudoedit /etc/home-backup.env
sudo bash -c 'set -a; source /etc/home-backup.env; restic init'
sudo systemctl daemon-reload
sudo systemctl start home-backup.service
sudo systemctl enable --now home-backup.timer
```

### Change it

Edit the files in [`backup/`](../backup) and, from your computer, run `bash backup/sync.sh`. It runs the backup and firewall tests, copies both scripts with their services and timers to the server, installs them, reloads systemd and applies the [public isolation](PUBLIC.md#block-private-addresses) rules again; it never touches `/etc/home-backup.env` and never enables `home-backup.timer`, so a server still being restored doesn't upload its empty volumes. Set `HOME_SERVER=user@host` if the server address changes. To do the same by hand on the server, run only the two `install` lines for the script and the units, then `sudo systemctl daemon-reload`. Don't run the whole [Install](#install) block on a server that already has backups: it overwrites `/etc/home-backup.env` with the placeholders from `example.env`. Retention is in `home-backup.sh`, the schedule in `home-backup.timer`, and the credentials and `EXCLUDE_VOLUMES` in `/etc/home-backup.env`.

### Inspect it

To see what is stored, run these through `sudo bash -c 'set -a; source /etc/home-backup.env; ...'`: `restic snapshots`, `restic ls latest <path>`, `restic find <file>` and `restic dump latest <path>`.

### Restore

To restore a volume, stop its stack in Portainer, restore a snapshot into a temporary folder and copy the volume back. Use `latest` or the ID of an older snapshot from `restic snapshots`:

```sh
sudo bash -c 'set -a; source /etc/home-backup.env; restic snapshots; restic restore latest --target /var/tmp/restore'
sudo rsync -a --delete /var/tmp/restore/var/tmp/home-backup/<volume>/ /var/lib/docker/volumes/<volume>/_data/
sudo rm -rf /var/tmp/restore
```

Then start the stack again. A restore is worth testing on a copy before you need it.

### Restore after a rebuild

1. Run the [Install](#install) commands up to `sudoedit /etc/home-backup.env`, with the same R2 keys and restic password. Skip `restic init`, and don't start the service or enable the timer yet.
2. Deploy the stacks so their volumes exist.
3. Pick the ID of the last snapshot taken before the rebuild from `restic snapshots` and [restore](#restore) each volume with that ID, not `latest`. For `portainer_data`, use `docker stop portainer` and `docker start portainer`, because Portainer isn't a stack.
4. Then turn the backup on:

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now home-backup.timer
```

The R2 token only accepts the home network's public IP, so edit its IP filter in Cloudflare if you restore from somewhere else.

## unattended-upgrades

Updates the host's Ubuntu packages. It isn't a custom script: `unattended-upgrades` ships with Ubuntu and runs on its own. What changed is its configuration, in three files under `/etc/apt/apt.conf.d/`.

| File | Ubuntu default | Change |
|---|---|---|
| `50unattended-upgrades` | Security patches only | Also installs `-updates` |
| `20auto-upgrades` | Installs every day | Installs every 7 days |
| `51auto-reboot` | Doesn't exist: never reboots on its own | Reboots at 03:00 Colombia if an update asks for it |

To apply it on a new server:

```sh
sudo sed -i 's|^//\(\s*"${distro_id}:${distro_codename}-updates";\)|\1|' /etc/apt/apt.conf.d/50unattended-upgrades
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "7";\n' | sudo tee /etc/apt/apt.conf.d/20auto-upgrades
printf 'Unattended-Upgrade::Automatic-Reboot "true";\nUnattended-Upgrade::Automatic-Reboot-Time "08:00";\n' | sudo tee /etc/apt/apt.conf.d/51auto-reboot
```

The timer fires at 01:30 instead of Ubuntu's default of 01:00 plus a random delay, so it runs after the backup and Watchtower:

```sh
sudo systemctl edit apt-daily-upgrade.timer
```

with this content, then save:

```ini
[Timer]
OnCalendar=
OnCalendar=*-*-* 06:30
RandomizedDelaySec=0
```

apt only updates host packages, not images. When `docker.io` is updated, the daemon restarts and so do the containers.

### How the weekly interval works

The check is daily; the install is weekly. `apt-daily-upgrade.timer` fires every day at 01:30 Colombia (06:30 UTC, with no random delay) and checks whether 7 days have passed since the last install (`APT::Periodic::Unattended-Upgrade "7"`):

- **Less than 7 days:** it does nothing.
- **7 days or more:** it installs.

The 7 days count from the last install (`/var/lib/apt/periodic/unattended-upgrades-stamp`), not from a fixed weekday, and apt compares dates, not hours. If the server is off on the day it's due, it installs the next day instead of waiting another week. A manual `unattended-upgrade` run restarts the cycle from that day.

The reboot only happens if the update leaves `/var/run/reboot-required`.

## Watchtower

Every day at 01:00 (`WATCHTOWER_SCHEDULE: "0 0 1 * * *"`, `TZ: America/Bogota`). It checks every container on the host: when there's a new image, it pulls it, recreates the container and deletes the old image. It reports to Telegram only when something was updated or failed.

### Force a run

```sh
curl -X POST -H "Authorization: Bearer <token>" "https://watchtower.nufi.com.co/v1/update?async=true"
```

- `<token>` is the value of `WATCHTOWER_HTTP_API_TOKEN` in the stack's environment variables.
- `async=true` makes it answer `202` right away. Without it, the response is cut off if the run updates Nginx Proxy Manager, which proxies the request.
- To update a single container: `?async=true&container=fondi`.
- The domain only resolves from the LAN or the VPN.
