#!/usr/bin/env bash
set -euo pipefail

source /etc/home-backup.env
export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION

export RESTIC_CACHE_DIR=/var/cache/restic
VOLUMES_DIR="${VOLUMES_DIR:-/var/lib/docker/volumes}"
EXCLUDE_VOLUMES=" ${EXCLUDE_VOLUMES:-} "
STAGING=/var/tmp/home-backup
STOPPED_FOR_COPY=portainer

now() {
  TZ=America/Bogota date '+%Y-%m-%d %H:%M'
}

notify() {
  curl -fsS -m 20 "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "parse_mode=HTML" \
    --data-urlencode "text=$1" >/dev/null || true
}

cleanup() {
  docker start "$STOPPED_FOR_COPY" >/dev/null 2>&1 || true
  rm -rf "$STAGING"
}
trap 'notify "$(printf "🔴 <b>Backup failed on home-server</b> · <code>line %s</code>\n<code>%s</code>" "$LINENO" "$(now)")"' ERR
trap cleanup EXIT

is_sqlite() {
  head -c 15 "$1" 2>/dev/null | cmp -s - <(printf 'SQLite format 3')
}

copy_volume() {
  local name=$1 source=$2
  mkdir -p "$STAGING/$name"
  rsync -a \
    --exclude 'pihole-FTL.db*' --exclude 'gravity_old.db' \
    --exclude '*-wal' --exclude '*-shm' \
    "$source/" "$STAGING/$name/"
  while IFS= read -r -d '' file; do
    relative=${file#"$source"/}
    if is_sqlite "$file"; then
      sqlite3 "$file" ".backup '$STAGING/$name/$relative'"
    fi
  done < <(find "$source" -type f ! -name '*-wal' ! -name '*-shm' ! -name 'pihole-FTL.db*' ! -name 'gravity_old.db' -print0)
}

rm -rf "$STAGING"
mkdir -p "$STAGING"

for source in "$VOLUMES_DIR"/*/_data; do
  name=$(basename "$(dirname "$source")")
  [[ "$EXCLUDE_VOLUMES" == *" $name "* ]] && continue
  if [ "$name" = portainer_data ]; then
    docker stop "$STOPPED_FOR_COPY" >/dev/null
    copy_volume "$name" "$source"
    docker start "$STOPPED_FOR_COPY" >/dev/null
  else
    copy_volume "$name" "$source"
  fi
done

report=$(restic backup "$STAGING" --tag nightly --host home-server)
restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune --quiet
restic check --quiet

snapshot=$(grep -o 'snapshot [0-9a-f]* saved' <<<"$report" | cut -d' ' -f2 || true)
files=$(grep '^Files:' <<<"$report" | sed 's/^Files: *//' | tr -s ' ' || true)
added=$(grep '^Added to the repository' <<<"$report" | sed 's/^Added to the repository: *//' || true)
size=$(restic stats --mode raw-data | awk '/Total Size/ {print $3, $4}')
snapshots=$(restic snapshots --compact | tail -1)

notify "$(printf '📦 <b>Backup on home-server</b>\n<code>%s</code>\n\n🟢 <b>%s</b> · <code>%s</code>\nAdded <code>%s</code> · Repository <code>%s</code> in %s\nTook %s s' \
  "$(now)" "$snapshot" "$files" "$added" "$size" "$snapshots" "$SECONDS")"
