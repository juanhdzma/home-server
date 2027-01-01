#!/usr/bin/env bash
# shellcheck disable=SC2154  # variables come from harness.sh
# What reaches Telegram.

volume v_app/app/_data/file.txt
volume v_portainer/portainer_data/_data/file.txt

message() { sed -n '/^text=/,$p' "$work/curl.log" | sed '1s/^text=//'; }

run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23
check "$status" 23 "exit code when rsync fails"
check "$(alerts)" 1 "alerts when rsync fails"
has curl.log "copiar los vol" "alert does not name the failed step"
grep -qx 'https://api.telegram.org/bottoken/sendMessage' "$work/curl.log" || fail "Telegram URL"
grep -qx 'chat_id=1' "$work/curl.log" || fail "chat_id"
grep -q '^text=' "$work/curl.log" || fail "text field"

long=$(printf '%05000d' 0)
for _ in 1 2 3 4 5; do echo "$long"; done > "$work/stderr.txt"
echo "<x> & y $long" >> "$work/stderr.txt"
run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23 STUB_RSYNC_STDERR="$work/stderr.txt"
check "$(alerts)" 1 "alerts with long stderr"
has curl.log '&lt;x&gt; &amp; y' "stderr is not HTML escaped"
[ "$(message | wc -c)" -lt 4096 ] || fail "message is too long for Telegram"

# an odd ascii prefix makes both byte limits fall in the middle of a two-byte character
wide="x$(printf '%01000d' 0 | sed 's/0/ñ/g')"
printf '%s\n%s\n' "$wide" "$wide" > "$work/stderr.txt"
run VOLUMES_DIR="$work/v_app" LC_ALL=C STUB_RSYNC_EXIT=23 STUB_RSYNC_STDERR="$work/stderr.txt"
check "$status" 23 "exit code with long non-ASCII stderr"
check "$(alerts)" 1 "alerts with long non-ASCII stderr"
has curl.log 'xññ' "non-ASCII stderr is missing"
iconv -f utf-8 -t utf-8 "$work/curl.log" >/dev/null 2>&1 || fail "alert is not valid UTF-8"

run VOLUMES_DIR="$work/v_app"
check "$(alerts)" 0 "alerts with the public isolation rules loaded"
check "$(cat "$work/firewall.log")" check "public isolation rules checked"
run VOLUMES_DIR="$work/v_app" STUB_FIREWALL_MISSING=1
check "$status" 0 "exit code without the public isolation rules"
check "$(alerts)" 1 "alerts without the public isolation rules"
has curl.log "firewall de las apps públicas" "alert without the rules does not name the firewall"
check "$(backups)" 1 "snapshot taken without the public isolation rules"

volume 'v_odd/db/_data/a<b&c.db' 'SQLite format 3'
run VOLUMES_DIR="$work/v_odd" STUB_SQLITE_FAIL=1
check "$(alerts)" 1 "alerts when sqlite3 fails on an odd file name"
has curl.log 'a&lt;b&amp;c.db' "failed command is not HTML escaped"
! grep -qF 'a<b&c.db' "$work/curl.log" || fail "raw file name reaches Telegram"

run VOLUMES_DIR="$work/v_app" STUB_FIREWALL_MISSING=1 STUB_TELEGRAM_DOWN=1
check "$status" 0 "exit code when Telegram is down"
check "$(backups)" 1 "snapshot taken when Telegram is down"
run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23 STUB_TELEGRAM_DOWN=1
check "$status" 23 "exit code of a failed copy when Telegram is down"

run VOLUMES_DIR="$work/v_app" STUB_FIND_FAIL=1
check "$status" 1 "exit code when find fails"
check "$(alerts)" 1 "alerts when find fails"

for step in backup forget check; do
  run VOLUMES_DIR="$work/v_app" STUB_RESTIC_FAIL=$step
  check "$status" 1 "exit code when restic $step fails"
  check "$(alerts)" 1 "alerts when restic $step fails"
done

# restic exits 3 when some files could not be read: the snapshot is incomplete
run VOLUMES_DIR="$work/v_app" STUB_RESTIC_FAIL=backup STUB_RESTIC_EXIT=3
check "$status" 3 "exit code when the snapshot is incomplete"
check "$(alerts)" 1 "alerts when the snapshot is incomplete"
if grep -q '^restic [^ ]* forget ' "$work/events.log"; then fail "pruned after an incomplete snapshot"; fi

grep -qx 'WantedBy=timers.target' "$dir/home-backup.timer" || fail "the backup timer is not started at boot"

run VOLUMES_DIR="$work/v_portainer" STUB_RSYNC_EXIT=23 STUB_DOCKER_START_FAIL=1
check "$status" 23 "exit code when portainer cannot be restarted"
check "$(alerts)" 2 "alerts when portainer cannot be restarted"
has curl.log 'Portainer quedó detenido' "no alert about portainer staying stopped"
has run.log 'docker: simulated start failure' "reason of the failed start is not logged"
check "$(ls -A "$work/tmp")" "" "temp files left behind"
[ ! -e "$work/staging" ] || fail "staging left behind"

printf 'RESTIC_REPOSITORY=x\n' > "$work/no-telegram.env"
prepare "$work/no-telegram.env"
run VOLUMES_DIR="$work/v_app" STUB_RSYNC_EXIT=23
check "$status" 23 "exit code without Telegram variables"
prepare

usage='1.5 MB en uso · 3 snapshots'
run VOLUMES_DIR="$work/v_app" STUB_WEEKDAY=7
check "$(alerts)" 1 "messages on Sunday"
has curl.log "$usage" "Sunday report without usage"
run VOLUMES_DIR="$work/v_app" STUB_WEEKDAY=3
check "$(alerts)" 0 "messages on Wednesday"
run VOLUMES_DIR="$work/v_app" REPORT=1
has curl.log "$usage" "REPORT=1 does not send the report"
check "$status" 0 "exit code of REPORT=1"
check "$(backups)" 0 "REPORT=1 must not upload a snapshot"
check "$(grep -c -e '^rsync' -e 'restic [^ ]* forget' "$work/events.log" || true)" 0 "REPORT=1 must not copy volumes or prune"
run VOLUMES_DIR="$work/v_app" REPORT=1 STUB_RESTIC_FAIL=stats
has curl.log 'No pude leer el uso' "report when stats fails"
run VOLUMES_DIR="$work/v_app" STUB_WEEKDAY=7 STUB_RSYNC_EXIT=23
check "$(alerts)" 2 "alert and report on a failed Sunday"

for broken in 'EXCLUDE_VOLUMES=first second' 'RESTIC_PASSWORD=ab$unset_variable' 'EXCLUDE_VOLUMES="first'; do
  printf 'TELEGRAM_BOT_TOKEN=token\nTELEGRAM_CHAT_ID=1\n%s\n' "$broken" > "$work/broken.env"
  prepare "$work/broken.env"
  run VOLUMES_DIR="$work/v_app"
  [ "$status" != 0 ] || fail "broken env ($broken) succeeds"
  check "$(alerts)" 1 "alerts with a broken env ($broken)"
  has curl.log 'No pude arrancar' "alert does not explain the broken env ($broken)"
  grep -qx 'chat_id=1' "$work/curl.log" || fail "chat_id with a broken env ($broken)"
done
prepare
