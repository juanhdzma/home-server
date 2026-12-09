#!/usr/bin/env bash
set -euo pipefail

source /etc/home-backup.env
export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION

export RESTIC_CACHE_DIR=/var/cache/restic
VOLUMES_DIR="${VOLUMES_DIR:-/var/lib/docker/volumes}"
EXCLUDE_VOLUMES=" ${EXCLUDE_VOLUMES:-} "
STAGING=/var/tmp/home-backup
ERROR_LOG=$(mktemp)
exec 2> >(tee "$ERROR_LOG" >&2)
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

escape_html() {
  sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

is_report_day() {
  [ "${REPORT:-}" = 1 ] || [ "$(TZ=America/Bogota date +%u)" = 7 ]
}

report() {
  local usage
  usage=$(restic stats --mode raw-data --json 2>/dev/null | python3 -c '
import json, sys
stats = json.load(sys.stdin)
size = float(stats["total_size"])
for unit in ("B", "KB", "MB", "GB"):
    if size < 1000 or unit == "GB":
        break
    size /= 1000
snapshots = stats["snapshots_count"]
print(f"{size:.1f} {unit} used · {snapshots} snapshots")
') || usage="Usage unavailable"
  notify "$(printf '💾 <b>Backup on home-server</b>\n<code>%s</code>\n\n📊 %s' "$(now)" "$usage")"
}

on_error() {
  local line=$1 command=$2 lines reason context
  sleep 1
  lines=$(grep -v '^$' "$ERROR_LOG" | tail -n 6 || true)
  reason=$(tail -n 1 <<<"$lines" | escape_html | cut -c1-200)
  context=$(sed '$d' <<<"$lines" | escape_html | cut -c1-300)
  notify "$(printf '💾 <b>Backup on home-server</b>\n<code>%s</code>\n\n🔴 Failed: %s\n<pre>$ %s%s</pre>' \
    "$(now)" "${reason:-the command exited with an error}" "$(escape_html <<<"$command")" "${context:+$'\n'$context}")"
  if is_report_day; then
    report || true
  fi
}

cleanup() {
  docker start "$STOPPED_FOR_COPY" >/dev/null 2>&1 || true
  rm -rf "$STAGING" "$ERROR_LOG"
}
trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR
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

if is_report_day; then
  report
fi
