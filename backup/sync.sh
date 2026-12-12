#!/usr/bin/env bash
set -euo pipefail

host=${HOME_SERVER:-juanhdzma@192.168.78.250}
dir=$(cd "$(dirname "$0")" && pwd)
ssh_opts=(-o RemoteCommand=none -o RequestTTY=no)

bash "$dir/test-failure-alert.sh"

remote=$(ssh "${ssh_opts[@]}" "$host" mktemp -d)
scp -q "${ssh_opts[@]}" "$dir"/home-backup.sh "$dir"/home-backup.service "$dir"/home-backup.timer "$host:$remote/"
ssh "${ssh_opts[@]}" "$host" "cd '$remote' \
  && sudo install -m 755 home-backup.sh /usr/local/bin/home-backup \
  && sudo install -m 644 home-backup.service home-backup.timer /etc/systemd/system/ \
  && sudo systemctl daemon-reload \
  && rm -rf '$remote'"
echo "ok: backup files installed on $host"
