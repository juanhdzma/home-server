#!/usr/bin/env bash
set -euo pipefail

source /etc/home-backup.env
export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION

export RESTIC_CACHE_DIR=/var/cache/restic
VOLUMES_DIR="${VOLUMES_DIR:-/var/lib/docker/volumes}"
EXCLUDE_VOLUMES=" ${EXCLUDE_VOLUMES:-} "
STAGING=/var/tmp/home-backup
STOPPED_FOR_COPY=portainer

notify() {
  curl -fsS -m 20 "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "text=$1" >/dev/null || true
}

cleanup() {
  docker start "$STOPPED_FOR_COPY" >/dev/null 2>&1 || true
  rm -rf "$STAGING"
}
trap 'notify "Backup failed on home-server (line $LINENO)"' ERR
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

restic backup "$STAGING" --tag nightly --host home-server --quiet
restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune --quiet
restic check --quiet
