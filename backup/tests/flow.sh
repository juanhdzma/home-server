#!/usr/bin/env bash
# shellcheck disable=SC2154  # variables come from harness.sh
# Order of the steps, the healthcheck ping, signals and the lock.

volume v_app/app/_data/file.txt
volume v_portainer/portainer_data/_data/file.txt
ping_url=https://hc.invalid/uuid

run VOLUMES_DIR="$work/v_portainer"
check "$status" 0 "exit code on a successful run"
check "$(steps)" "docker stop portainer
rsync
docker start portainer
restic unlock
restic backup
restic forget
restic check" "order of a successful run"
check "$(grep '^restic ' "$work/events.log")" "restic repo unlock --quiet
restic repo backup $work/staging --tag nightly --host home-server --quiet
restic repo forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune --quiet
restic repo check --quiet" "restic calls on a successful run"
check "$(wc -c < "$work/curl.log" | tr -d ' ')" 0 "curl calls without HEALTHCHECK_URL"

run VOLUMES_DIR="$work/v_portainer" STUB_RSYNC_EXIT=23
check "$(grep -c '^docker start portainer' "$work/events.log")" 1 "portainer restarted after a failed copy"

run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23
check "$(grep -c '^docker' "$work/events.log" || true)" 0 "docker calls without portainer"

run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=24
check "$status" 0 "exit code when a file vanishes during rsync"
check "$(alerts)" 0 "alerts when a file vanishes during rsync"
check "$(backups)" 1 "snapshot taken when a file vanishes"

run VOLUMES_DIR="$work/v_app" STUB_RESTIC_FAIL=unlock
check "$status" 0 "exit code when restic unlock fails"
check "$(alerts)" 0 "alerts when restic unlock fails"
check "$(backups)" 1 "snapshot taken when restic unlock fails"

run VOLUMES_DIR="$work/v_app" HEALTHCHECK_URL=$ping_url
check "$status" 0 "exit code with a healthcheck"
check "$(steps | tail -n 2)" "restic check
ping $ping_url" "ping comes after restic check"
check "$(pings)" 1 "pings on success"

run VOLUMES_DIR="$work/v_app" HEALTHCHECK_URL=$ping_url STUB_PING_EXIT=22
check "$status" 0 "exit code when the ping fails"
check "$(alerts)" 0 "alerts when the ping fails"

for failure in STUB_RSYNC_EXIT=23 STUB_RESTIC_FAIL=backup STUB_RESTIC_FAIL=forget STUB_RESTIC_FAIL=check; do
  run VOLUMES_DIR="$work/v_app" HEALTHCHECK_URL=$ping_url "$failure"
  check "$(pings)" 0 "pings with $failure"
done

reset_logs
set -m
env VOLUMES_DIR="$work/v_portainer" HEALTHCHECK_URL=$ping_url STUB_RSYNC_HANG=1 PATH="$work/bin:$PATH" bash "$work/run.sh" >"$work/run.log" 2>&1 &
script_pid=$!
set +m
for _ in $(seq 50); do grep -q '^rsync' "$work/events.log" && break; sleep 0.1; done
kill -TERM -- "-$script_pid"
wait "$script_pid" || true
check "$(alerts)" 1 "alerts when the backup is terminated"
check "$(pings)" 0 "pings when the backup is terminated"
has events.log "docker start portainer" "portainer not restarted after SIGTERM"

if command -v flock >/dev/null; then
  flock "$work/lock" sleep 3 &
  sleep 0.5
  run VOLUMES_DIR="$work/v_app"
  check "$status" 1 "exit code while another run holds the lock"
  check "$(alerts)" 0 "alerts while another run holds the lock"
  kill %1 2>/dev/null || true
fi
