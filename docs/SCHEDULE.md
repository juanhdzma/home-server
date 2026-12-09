# Scheduled tasks

What runs on its own and was set up by hand. Ubuntu defaults and the internal cron jobs of each image (Pi-hole, Nginx Proxy Manager, Portainer) aren't listed.

The host runs in UTC. Times are Colombia time (UTC-5), with UTC in parentheses.

| Colombia time | Task | Frequency | Configured in |
|---|---|---|---|
| 00:30 (05:30 UTC) | [Backup](#backup) of the Docker volumes | Daily | [`backup/home-backup.timer`](../backup/home-backup.timer) |
| 01:00 | [Watchtower](#watchtower) updates the images | Daily | [`watchtower/docker-compose.yml`](../watchtower/docker-compose.yml) |
| 01:30 (06:30 UTC) | [unattended-upgrades](#unattended-upgrades) | Weekly | `/etc/apt/apt.conf.d/20auto-upgrades` |
| 03:00 (08:00 UTC) | Automatic reboot, only if an update asks for it | When needed | `/etc/apt/apt.conf.d/51auto-reboot` |

## Backup

Encrypts and uploads every Docker volume to Cloudflare R2, right before the weekly updates and Watchtower, so there is always a fresh copy ahead of them. Setup and restore are in [Backups](SETUP.md#backups).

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
