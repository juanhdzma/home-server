#!/usr/bin/env bash
set -euo pipefail

script=${1:-$(dirname "$0")/home-backup.sh}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin" "$work/v_app/app/_data" "$work/v_portainer/portainer_data/_data"
echo data > "$work/v_app/app/_data/file.txt"
echo data > "$work/v_portainer/portainer_data/_data/file.txt"
printf 'TELEGRAM_BOT_TOKEN=token\nTELEGRAM_CHAT_ID=1\n' > "$work/backup.env"
printf 'RESTIC_REPOSITORY=x\n' > "$work/backup-no-telegram.env"

printf '#!/bin/sh\necho "$@" >> "%s/curl.log"\n' "$work" > "$work/bin/curl"
printf '#!/bin/sh\necho "rsync: simulated failure" >&2\nexit "${STUB_RSYNC_EXIT:-0}"\n' > "$work/bin/rsync"
printf '#!/bin/sh\n[ -n "${STUB_FIND_FAIL:-}" ] && { echo "find: simulated failure" >&2; exit 1; }\nexec /usr/bin/find "$@"\n' > "$work/bin/find"
printf '#!/bin/sh\necho "$@" >> "%s/docker.log"\n' "$work" > "$work/bin/docker"
printf '#!/bin/sh\nexit 0\n' > "$work/bin/restic"
command -v flock >/dev/null || printf '#!/bin/sh\nexit 0\n' > "$work/bin/flock"
chmod +x "$work"/bin/*

prepare() {
  sed "s#/etc/home-backup.env#$1#; s#/run/lock/home-backup.lock#$work/lock#; s#^STAGING=.*#STAGING=$work/staging#" "$script" > "$work/run.sh"
}

run() {
  status=0
  rm -f "$work/curl.log" "$work/docker.log"
  touch "$work/curl.log" "$work/docker.log"
  env "$@" PATH="$work/bin:$PATH" bash "$work/run.sh" >/dev/null 2>&1 || status=$?
}

check() { [ "$1" = "$2" ] || { echo "FAIL: $3 (expected $2, got $1)"; exit 1; }; }
alerts() { grep -c sendMessage "$work/curl.log" || true; }

prepare "$work/backup.env"

run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23
check "$status" 23 "exit code when rsync fails"
check "$(alerts)" 1 "alerts when rsync fails"
grep -q "copiar los vol" "$work/curl.log" || { echo "FAIL: alert does not name the failed step"; exit 1; }
check "$(grep -c start "$work/docker.log" || true)" 0 "docker start when portainer was never stopped"

run VOLUMES_DIR="$work/v_portainer" STUB_RSYNC_EXIT=23
grep -q "^start portainer" "$work/docker.log" || { echo "FAIL: portainer not restarted after a failed copy"; exit 1; }

run VOLUMES_DIR="$work/v_app" STUB_FIND_FAIL=1
check "$status" 1 "exit code when find fails"
check "$(alerts)" 1 "alerts when find fails"

prepare "$work/backup-no-telegram.env"
run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23
check "$status" 23 "exit code without Telegram variables"

if command -v flock >/dev/null; then
  prepare "$work/backup.env"
  flock "$work/lock" sleep 3 &
  sleep 0.5
  run VOLUMES_DIR="$work/v_app"
  check "$status" 1 "exit code while another run holds the lock"
  check "$(alerts)" 0 "alerts while another run holds the lock"
  kill %1 2>/dev/null || true
fi

echo "ok: backup failure handling"
