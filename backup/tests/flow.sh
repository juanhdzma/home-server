#!/usr/bin/env bash
# shellcheck disable=SC2154  # variables come from harness.sh
# Order of the steps, signals and the lock.

volume v_app/app/_data/file.txt
volume v_portainer/portainer_data/_data/file.txt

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
check "$(wc -c < "$work/curl.log" | tr -d ' ')" 0 "curl calls on a successful run"

run VOLUMES_DIR="$work/v_portainer" STUB_RSYNC_EXIT=23
check "$(grep -c '^docker start portainer' "$work/events.log")" 1 "portainer restarted after a failed copy"

run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23
check "$(grep -c '^docker' "$work/events.log" || true)" 0 "docker calls without portainer"

mkdir -p "$work/staging" && echo old > "$work/staging/left-by-a-crash.txt"
run VOLUMES_DIR="$work/v_app"
check "$(/usr/bin/find "$work/snapshot" -name left-by-a-crash.txt | wc -l | tr -d ' ')" 0 "staging left by a crashed run goes into the snapshot"

run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=24
check "$status" 0 "exit code when a file vanishes during rsync"
check "$(alerts)" 0 "alerts when a file vanishes during rsync"
check "$(backups)" 1 "snapshot taken when a file vanishes"

run VOLUMES_DIR="$work/v_app" STUB_FIND_RACE=1
check "$status" 0 "exit code when a folder vanishes while listing the volume"
check "$(alerts)" 0 "alerts when a folder vanishes while listing the volume"
check "$(backups)" 1 "snapshot taken when a folder vanishes while listing the volume"

run VOLUMES_DIR="$work/v_app" STUB_RESTIC_FAIL=unlock
check "$status" 0 "exit code when restic unlock fails"
check "$(alerts)" 0 "alerts when restic unlock fails"
check "$(backups)" 1 "snapshot taken when restic unlock fails"

run VOLUMES_DIR="$work/v_portainer" STUB_DOCKER_START_FAIL=1
[ "$status" != 0 ] || fail "exit code when portainer can't start after its copy"
has curl.log "Portainer quedó detenido" "alert when portainer can't start after its copy"
check "$(backups)" 0 "snapshot taken with portainer stopped"

run VOLUMES_DIR="$work/v_portainer" STUB_DOCKER_STOP_FAIL=1
[ "$status" != 0 ] || fail "exit code when portainer can't be stopped"
check "$(alerts)" 1 "alerts when portainer can't be stopped"
check "$(backups)" 0 "snapshot taken with portainer running"

# a signal between docker stop and the copy must still start portainer again
reset_logs
set -m
env VOLUMES_DIR="$work/v_portainer" STUB_DOCKER_STOP_HANG=1 PATH="$work/bin:$PATH" bash "$work/run.sh" >"$work/run.log" 2>&1 &
script_pid=$!
set +m
for _ in $(seq 50); do grep -q '^docker stop' "$work/events.log" && break; sleep 0.1; done
kill -TERM -- "-$script_pid"
status=0
wait "$script_pid" || status=$?
check "$status" 143 "exit code when terminated during docker stop"
has events.log "docker start portainer" "portainer left stopped after SIGTERM during docker stop"

run VOLUMES_DIR="$work/v_portainer" STUB_DOCKER_STOPPED=1
check "$status" 0 "exit code with Docker stopped"
check "$(alerts)" 1 "alerts with Docker stopped"
has curl.log "Docker está detenido" "alert does not say Docker is stopped"
check "$(grep -c '^docker' "$work/events.log" || true)" 0 "docker calls that would wake a stopped Docker"
check "$(backups)" 0 "snapshot taken with Docker stopped"
[ ! -s "$work/firewall.log" ] || fail "firewall check runs with Docker stopped"

reset_logs
set -m
env VOLUMES_DIR="$work/v_portainer" STUB_RSYNC_HANG=1 STUB_DOCKER_START_FAIL=1 PATH="$work/bin:$PATH" bash "$work/run.sh" >"$work/run.log" 2>&1 &
script_pid=$!
set +m
for _ in $(seq 50); do grep -q '^rsync' "$work/events.log" && break; sleep 0.1; done
kill -TERM -- "-$script_pid"
status=0
wait "$script_pid" || status=$?
check "$status" 143 "exit code when the backup is terminated"
check "$(alerts)" 2 "alerts when the backup is terminated and portainer can't start"
has events.log "docker start portainer" "portainer not restarted after SIGTERM"
has curl.log "Portainer quedó detenido" "alert that portainer stayed stopped after SIGTERM"
# no pipe waits for the stderr tee here, so give it a moment to write
for _ in $(seq 30); do grep -q "docker: simulated start failure" "$work/run.log" && break; sleep 0.1; done
has run.log "docker: simulated start failure" "reason of the failed start after SIGTERM is not logged"

if needs flock; then
  flock "$work/lock" sleep 3 &
  sleep 0.5
  run VOLUMES_DIR="$work/v_app"
  check "$status" 1 "exit code while another run holds the lock"
  check "$(alerts)" 0 "alerts while another run holds the lock"
  kill %1 2>/dev/null || true
fi
