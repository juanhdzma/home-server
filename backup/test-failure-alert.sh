#!/usr/bin/env bash
set -euo pipefail

script=${1:-$(dirname "$0")/home-backup.sh}
work=$(mktemp -d)
unset REPORT EXCLUDE_VOLUMES
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin" "$work/v_app/app/_data" "$work/v_portainer/portainer_data/_data"
echo data > "$work/v_app/app/_data/file.txt"
echo data > "$work/v_portainer/portainer_data/_data/file.txt"
printf 'RESTIC_REPOSITORY=repo\nTELEGRAM_BOT_TOKEN=token\nTELEGRAM_CHAT_ID=1\n' > "$work/backup.env"
printf 'RESTIC_REPOSITORY=x\n' > "$work/backup-no-telegram.env"

printf '#!/bin/sh\necho "$@" >> "%s/curl.log"\n' "$work" > "$work/bin/curl"
printf '#!/bin/sh\necho "$@" >> "%s/rsync.log"\n[ -z "${STUB_RSYNC_HANG:-}" ] || sleep 30\n[ "${STUB_RSYNC_EXIT:-0}" = 0 ] || echo "rsync: simulated failure" >&2\nexit "${STUB_RSYNC_EXIT:-0}"\n' "$work" > "$work/bin/rsync"
printf '#!/bin/sh\necho "$3 $4 $5" >> "%s/sqlite3.log"\ndest=${4#*\\\047}\necho snapshot > "${dest%%\\\047}"\n' "$work" > "$work/bin/sqlite3"
printf '#!/bin/sh\n[ -n "${STUB_FIND_FAIL:-}" ] && { echo "find: simulated failure" >&2; exit 1; }\nexec /usr/bin/find "$@"\n' > "$work/bin/find"
printf '#!/bin/sh\necho "$@" >> "%s/docker.log"\n' "$work" > "$work/bin/docker"
printf '#!/bin/sh\n[ "$1" = +%%u ] && { echo "${STUB_WEEKDAY:-3}"; exit 0; }\nexec /bin/date "$@"\n' > "$work/bin/date"
printf '#!/bin/sh\necho "$RESTIC_REPOSITORY $*" >> "%s/restic.log"\n[ "$1" != backup ] || find "$2" -name "*-journal" > "%s/journals.log"\n[ "$1" != "${STUB_RESTIC_FAIL:-}" ]\n' "$work" "$work" > "$work/bin/restic"
printf '#!/bin/sh\nsleep 0.6\nexec /usr/bin/tee "$@"\n' > "$work/bin/tee"
command -v flock >/dev/null || printf '#!/bin/sh\nexec python3 -c "import fcntl,sys; fcntl.flock(int(sys.argv[2]), fcntl.LOCK_EX | fcntl.LOCK_NB)" "$@"\n' > "$work/bin/flock"
chmod +x "$work"/bin/*

prepare() {
  sed "s#/etc/home-backup.env#$1#; s#/run/lock/home-backup.lock#$work/lock#; s#^STAGING=.*#STAGING=$work/staging#" "$script" > "$work/run.sh"
}

run() {
  status=0
  rm -f "$work/curl.log" "$work/docker.log" "$work/rsync.log" "$work/sqlite3.log" "$work/restic.log"
  touch "$work/curl.log" "$work/docker.log" "$work/rsync.log" "$work/sqlite3.log" "$work/restic.log"
  env "$@" PATH="$work/bin:$PATH" bash "$work/run.sh" >"$work/run.log" 2>&1 || status=$?
}

check() { [ "$1" = "$2" ] || { echo "FAIL: $3 (expected $2, got $1)"; sed "s/^/  | /" "$work/run.log"; exit 1; }; }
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

mkdir -p "$work/v_sqlite/db/_data"
for file in live.db live.db-wal live.db-shm pihole-FTL.db gravity_old.db keep.db; do
  printf 'SQLite format 3' > "$work/v_sqlite/db/_data/$file"
done
run VOLUMES_DIR="$work/v_sqlite"
check "$status" 0 "exit code on a successful run"
for pattern in 'pihole-FTL.db*' gravity_old.db '*-wal' '*-shm'; do
  grep -qF -- "--exclude $pattern" "$work/rsync.log" || { echo "FAIL: rsync does not exclude $pattern"; exit 1; }
done
check "$(awk '{print $1}' "$work/sqlite3.log" | sed "s#.*/##" | sort | tr '\n' ' ')" "keep.db live.db " "files copied with sqlite3 (excluded ones must not appear)"
check "$(cat "$work/restic.log")" "repo backup $work/staging --tag nightly --host home-server --quiet
repo forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune --quiet
repo check --quiet" "restic calls on a successful run"

for step in backup forget check; do
  run VOLUMES_DIR="$work/v_app" STUB_RESTIC_FAIL=$step
  check "$status" 1 "exit code when restic $step fails"
  check "$(alerts)" 1 "alerts when restic $step fails"
done

run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=24
check "$status" 0 "exit code when a file vanishes during rsync"
check "$(alerts)" 0 "alerts when a file vanishes during rsync"
check "$(grep -c ' backup ' "$work/restic.log")" 1 "snapshot taken when a file vanishes"

printf 'RESTIC_REPOSITORY=repo\nEXCLUDE_VOLUMES="app db"\n' > "$work/backup-exclude.env"
mkdir -p "$work/v_exclude"
cp -R "$work/v_app/app" "$work/v_sqlite/db" "$work/v_portainer/portainer_data" "$work/v_exclude/"
prepare "$work/backup-exclude.env"
run VOLUMES_DIR="$work/v_exclude"
check "$status" 0 "exit code with two excluded volumes"
check "$(wc -l < "$work/rsync.log" | tr -d ' ')" 1 "only the volume that is not excluded gets copied"

if command -v sqlite3 >/dev/null; then
  real_sqlite3=$(command -v sqlite3)
  mkdir -p "$work/v_quote/q/_data"
  "$real_sqlite3" "$work/v_quote/q/_data/it's.db" 'create table t(x); insert into t values (1)'
  mv "$work/bin/sqlite3" "$work/sqlite3.stub"
  printf '#!/bin/sh\nexec %s "$@"\n' "$real_sqlite3" > "$work/bin/sqlite3"
  chmod +x "$work/bin/sqlite3"
  mv "$work/bin/rsync" "$work/rsync.stub"
  echo stale > "$work/v_quote/q/_data/it's.db-journal"
  prepare "$work/backup.env"
  run VOLUMES_DIR="$work/v_quote"
  check "$status" 0 "exit code with a quote in a database name"
  check "$(cat "$work/journals.log")" "" "journals left next to a sqlite snapshot"
  mv "$work/rsync.stub" "$work/bin/rsync"
  mv "$work/sqlite3.stub" "$work/bin/sqlite3"
fi

prepare "$work/backup.env"
rm -f "$work/curl.log" "$work/rsync.log" "$work/docker.log"
set -m
env VOLUMES_DIR="$work/v_portainer" STUB_RSYNC_HANG=1 PATH="$work/bin:$PATH" bash "$work/run.sh" >"$work/run.log" 2>&1 &
script_pid=$!
set +m
for _ in $(seq 50); do [ -f "$work/rsync.log" ] && break; sleep 0.1; done
kill -TERM -- "-$script_pid"
wait "$script_pid" || true
check "$(alerts)" 1 "alerts when the backup is terminated"
grep -q "^start portainer" "$work/docker.log" || { echo "FAIL: portainer not restarted after SIGTERM"; exit 1; }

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
