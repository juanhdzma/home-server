#!/usr/bin/env bash
set -euo pipefail

script=${1:-$(dirname "$0")/home-backup.sh}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin" "$work/volumes/app/_data"
echo data > "$work/volumes/app/_data/file.txt"
printf 'TELEGRAM_BOT_TOKEN=token\nTELEGRAM_CHAT_ID=1\n' > "$work/backup.env"

printf '#!/bin/sh\necho "$@" >> "%s/curl.log"\n' "$work" > "$work/bin/curl"
printf '#!/bin/sh\necho "rsync: simulated failure" >&2\nexit 23\n' > "$work/bin/rsync"
printf '#!/bin/sh\nexit 0\n' > "$work/bin/docker"
cp "$work/bin/docker" "$work/bin/restic"
chmod +x "$work"/bin/*

sed "s#/etc/home-backup.env#$work/backup.env#; s#^STAGING=.*#STAGING=$work/staging#" "$script" > "$work/run.sh"

status=0
PATH="$work/bin:$PATH" VOLUMES_DIR="$work/volumes" bash "$work/run.sh" >/dev/null 2>&1 || status=$?

[ "$status" = 23 ] || { echo "FAIL: expected exit 23, got $status"; exit 1; }
[ "$(grep -c sendMessage "$work/curl.log" 2>/dev/null || true)" = 1 ] || { echo "FAIL: expected exactly one Telegram alert"; exit 1; }
grep -q "copiar los vol" "$work/curl.log" || { echo "FAIL: alert does not name the failed step"; exit 1; }
echo "ok: a failure inside copy_volume sends one alert"
