#!/usr/bin/env bash
set -euo pipefail

host=${HOME_SERVER:-juanhdzma@192.168.78.250}
repo=$(cd "$(dirname "$0")/.." && pwd)
ssh_opts=(-o RemoteCommand=none -o RequestTTY=no)

bash "$repo/backup/tests/run.sh"
bash "$repo/firewall/tests/public-isolation.sh"

remote=$(ssh "${ssh_opts[@]}" "$host" mktemp -d)
scp -q "${ssh_opts[@]}" "$repo"/backup/home-backup.{sh,service,timer} "$repo"/firewall/public-isolation.{sh,service,timer} "$host:$remote/"
ssh "${ssh_opts[@]}" "$host" "cd '$remote' \
  && sudo install -m 755 home-backup.sh /usr/local/bin/home-backup \
  && sudo install -m 755 public-isolation.sh /usr/local/bin/public-isolation \
  && sudo install -m 644 home-backup.service home-backup.timer public-isolation.service public-isolation.timer /etc/systemd/system/ \
  && sudo systemctl daemon-reload \
  && sudo systemctl enable --now home-backup.timer public-isolation.timer \
  && sudo systemctl restart public-isolation.service \
  && sudo public-isolation check \
  && rm -rf '$remote'"
echo "ok: backup and firewall files installed on $host"
