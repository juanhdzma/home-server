#!/usr/bin/env bash
# shellcheck disable=SC2154  # variables come from harness.sh
# What ends up in the snapshot.

volume v_many/app/_data/file.txt one
volume v_many/app/_data/sub/dir/nested.txt nested
volume v_many/db/_data/live.db 'SQLite format 3'
volume v_many/app_db/_data/file.txt excluded
printf 'RESTIC_REPOSITORY=repo\nEXCLUDE_VOLUMES="other app_db"\n' > "$work/exclude.env"
prepare "$work/exclude.env"
run VOLUMES_DIR="$work/v_many"
check "$status" 0 "exit code with an excluded volume"
check "$(cd "$work/snapshot" && /usr/bin/find . -type f | LC_ALL=C sort | tr '\n' ' ')" \
  "./app/file.txt ./app/sub/dir/nested.txt ./db/live.db " "files in the snapshot"
check "$(cat "$work/snapshot/app/sub/dir/nested.txt")" nested "content of a nested file"
check "$(cat "$work/snapshot/db/live.db")" snapshot "sqlite database must hold the sqlite3 copy, not the live file"
prepare

for file in live.db live.db-wal live.db-shm pihole-FTL.db pihole-FTL.db-journal gravity_old.db keep.db; do
  volume "v_sqlite/db/_data/$file" 'SQLite format 3'
done
run VOLUMES_DIR="$work/v_sqlite"
check "$status" 0 "exit code with excluded files"
check "$(cd "$work/snapshot/db" && echo *)" "keep.db live.db" "excluded files must stay out"
check "$(awk '{print $1}' "$work/sqlite3.log" | sed "s#.*/##" | sort | tr '\n' ' ')" "keep.db live.db " "files copied with sqlite3"

run VOLUMES_DIR="$work/v_sqlite" STUB_SQLITE_FAIL=1
check "$status" 1 "exit code when sqlite3 fails"
check "$(alerts)" 1 "alerts when sqlite3 fails"
check "$(backups)" 0 "restic backup after a failed sqlite3"

volume v_race/vol/_data/gone.db 'SQLite format 3'
volume v_race/vol/_data/kept.db 'SQLite format 3'
printf 'mkdir -p %s/new\nprintf "SQLite format 3" > %s/new/born.db\n' "$work/v_race/vol/_data" "$work/v_race/vol/_data" > "$work/born.sh"
run VOLUMES_DIR="$work/v_race" STUB_RSYNC_AFTER="$work/born.sh"
check "$status" 0 "exit code with a database created after rsync"
check "$(cat "$work/snapshot/vol/new/born.db")" snapshot "database created after rsync"
run VOLUMES_DIR="$work/v_race" STUB_SQLITE_RECREATED=1
check "$status" 0 "exit code with a database the app recreated during the copy"
check "$(/usr/bin/find "$work/v_race" -name '*.db' | wc -l | tr -d ' ')" 3 "databases the app recreated were deleted from the live volume"
rm -rf "$work/v_race"
volume v_race/vol/_data/gone.db 'SQLite format 3'
run VOLUMES_DIR="$work/v_race" STUB_SQLITE_GONE=1
check "$status" 0 "exit code with a database deleted during the copy"
check "$(alerts)" 0 "alerts when a database is deleted during the copy"
check "$(/usr/bin/find "$work/v_race" -name '*.db' | wc -l | tr -d ' ')" 0 "deleted databases recreated in the live volume"

volume v_link/vol/_data/file.db 'SQLite format 3'
volume v_link/vol/_data/sub/inner.db 'SQLite format 3'
volume v_link/vol/_data/ok.db 'SQLite format 3'
volume outside/victim untouched
volume outside/dir/inner.db untouched
volume outside/dir/inner.db-journal journal
printf 'rm -rf "$1/file.db" "$1/sub"\nln -s %s "$1/file.db"\nln -s %s "$1/sub"\n' \
  "$work/outside/victim" "$work/outside/dir" > "$work/plant.sh"
run VOLUMES_DIR="$work/v_link" STUB_RSYNC_AFTER="$work/plant.sh"
check "$status" 0 "exit code with symlinks in staging"
check "$(cat "$work/outside/victim")" untouched "file behind a symlinked database"
check "$(cat "$work/outside/dir/inner.db")" untouched "file behind a symlinked folder"
check "$(cat "$work/outside/dir/inner.db-journal")" journal "journal behind a symlinked folder"
check "$(cat "$work/snapshot/vol/ok.db")" snapshot "regular database next to the symlinks"
has run.log "vol/file.db: it resolves outside staging" "skipped database is not logged"
has run.log "vol/sub/inner.db: it resolves outside staging" "skipped folder is not logged"

if command -v sqlite3 >/dev/null; then
  real_sqlite3=$(command -v sqlite3)
  mkdir -p "$work/v_quote/q/_data"
  "$real_sqlite3" "$work/v_quote/q/_data/it's.db" 'create table t(x); insert into t values (1)'
  : > "$work/v_quote/q/_data/it's.db-journal"
  run VOLUMES_DIR="$work/v_quote" STUB_SQLITE_REAL="$real_sqlite3"
  check "$status" 0 "exit code with a quote in a database name"
  check "$(/usr/bin/find "$work/snapshot" -name '*-journal')" "" "journals left next to a sqlite snapshot"
  check "$("$real_sqlite3" "$work/snapshot/q/it's.db" 'select x from t')" 1 "rows in the copied database"
  check "$(/usr/bin/find "$work/v_quote" -name '*-journal' -size 0 | wc -l | tr -d ' ')" 1 "the backup touched the live journal"

  # only the app may roll back its hot journal; the backup must alert instead
  echo hot > "$work/v_quote/q/_data/it's.db-journal"
  run VOLUMES_DIR="$work/v_quote" STUB_SQLITE_REAL="$real_sqlite3"
  check "$status" 1 "exit code with a hot journal"
  check "$(alerts)" 1 "alerts with a hot journal"
  check "$(cat "$work/v_quote/q/_data/it's.db-journal")" hot "the backup rolled back the live journal"
fi

volume v_sibling/vol/_data/sub/inner.db 'SQLite format 3'
printf 'mkdir -p %s/vol-evil\nrm -rf "$1/sub"\nln -s %s/vol-evil "$1/sub"\n' "$work/staging" "$work/staging" > "$work/sibling.sh"
run VOLUMES_DIR="$work/v_sibling" STUB_RSYNC_AFTER="$work/sibling.sh"
check "$status" 0 "exit code with a symlink to a sibling of the volume folder"
check "$(/usr/bin/find "$work/snapshot/vol-evil" -type f | wc -l | tr -d ' ')" 0 "database written into a sibling folder of staging"
has run.log "vol/sub/inner.db: it resolves outside staging" "sibling folder is not logged"
