#!/usr/bin/env bash
set -Eeuo pipefail

ENV_FILE=/etc/home-backup.env
TIMEZONE=America/Bogota

now() {
  TZ=$TIMEZONE date '+%Y-%m-%d %H:%M'
}

send_telegram() {
  curl -fsS -m 20 "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN:-}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID:-}" \
    --data-urlencode "parse_mode=HTML" \
    --data-urlencode "text=$1" >/dev/null || true
}

# anything failing before the traps below would stop the backup without a word
backup_message() {
  local format=$1
  shift
  # shellcheck disable=SC2059  # callers pass literal formats
  printf "💾 <b>Backup en home-server</b>\n<code>%s</code>\n\n$format" "$(now)" "$@"
}

eval "$(grep '^TELEGRAM_' "$ENV_FILE")" 2>/dev/null || true
trap 'send_telegram "$(backup_message "🔴 No pude arrancar. Revisa %s y <code>journalctl -u home-backup</code>" "$ENV_FILE")"; exit 1' EXIT
# shellcheck source=/dev/null
source "$ENV_FILE"
export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION

export RESTIC_CACHE_DIR=/var/cache/restic
exec 9>/run/lock/home-backup.lock
flock -n 9 || { trap - EXIT; echo "home-backup is already running" >&2; exit 1; }
VOLUMES_DIR="${VOLUMES_DIR:-/var/lib/docker/volumes}"
EXCLUDE_VOLUMES=" ${EXCLUDE_VOLUMES:-} "
STAGING=/var/tmp/home-backup
ERROR_LOG=$(mktemp)
FILE_LIST=$(mktemp)
SNAPSHOT=$(mktemp)
# tee ignores the stop signals so the alert can still be written while systemd stops the unit
exec 2> >(exec 9>&-; trap '' TERM INT; tee "$ERROR_LOG" >&2)
STOPPED_FOR_COPY=portainer
container_stopped=0
alerted=0
EXCLUDES=('pihole-FTL.db*' 'gravity_old.db' '*-wal' '*-shm')
rsync_excludes=()
find_excludes=()
for pattern in "${EXCLUDES[@]}"; do
  rsync_excludes+=(--exclude "$pattern")
  find_excludes+=(! -name "$pattern")
done
escape_html() {
  sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

clip() {
  # cut counts bytes on Ubuntu; a split character makes Telegram reject the whole message
  cut -c1-"$1" | { iconv -c -f utf-8 -t utf-8 || true; } | escape_html
}

is_report_day() {
  [ "$(TZ=$TIMEZONE date +%u)" = 7 ]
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
print(f"{size:.1f} {unit} en uso · {snapshots} snapshots")
') || usage="No pude leer el uso"
  send_telegram "$(backup_message '📊 %s' "$usage")"
}

step_of() {
  case "$1" in
    "restic backup"*) echo "subir la copia a R2" ;;
    "restic forget"*) echo "borrar copias viejas" ;;
    "restic check"*) echo "verificar la copia" ;;
    "restic stats"*|"restic snapshots"*) echo "leer el uso" ;;
    rsync*) echo "copiar los volúmenes" ;;
    sqlite3*) echo "copiar una base de datos" ;;
    "docker stop"*|"docker start"*) echo "reiniciar Portainer" ;;
    *) echo "ejecutar un paso del script" ;;
  esac
}

advice_for() {
  case "$1" in
    *"dial tcp"*|*"no such host"*|*timeout*|*"connection refused"*)
      echo "No hubo conexión con R2. Revisa el internet; si se repite varias noches, revisa el token." ;;
    *"access denied"*|*unauthorized*|*forbidden*|*invalidaccesskeyid*|*signature*)
      echo "R2 rechazó las claves. Revisa que el token no esté vencido o borrado y que tu IP no haya cambiado." ;;
    *"wrong password"*|*"no key found"*)
      echo "La clave de restic no coincide con la del repositorio." ;;
    *"no space left"*)
      echo "El disco del server está lleno." ;;
    *damaged*|*"contains errors"*|*"ciphertext verification"*)
      echo "El repositorio tiene datos dañados. Hay que revisarlo con restic check." ;;
    *)
      echo "Error inesperado. Revisa el detalle de abajo." ;;
  esac
}

on_error() {
  local command=$1 lines reason context step advice
  [ "$alerted" = 0 ] || return 0
  alerted=1
  # tee copies stderr asynchronously; give it a moment to flush the last error lines
  sleep 1
  lines=$(grep -v '^$' "$ERROR_LOG" | tail -n 6 || true)
  reason=$(tail -n 1 <<<"$lines" | clip 200)
  context=$(sed '$d' <<<"$lines" | clip 300)
  step=$(step_of "$command")
  advice=$(advice_for "$(tr '[:upper:]' '[:lower:]' <<<"$lines")")
  send_telegram "$(backup_message '🔴 Falló al %s\n%s\n\n<pre>$ %s%s\n%s</pre>' \
    "$step" "$advice" "$(escape_html <<<"$command")" "${context:+$'\n'$context}" "${reason:-sin mensaje de error}")"
  if is_report_day; then
    report || true
  fi
}

on_signal() {
  if [ "$alerted" = 0 ]; then
    alerted=1
    send_telegram "$(backup_message '🔴 Se interrumpió antes de terminar (reinicio, detención o tiempo límite)')"
  fi
  exit 143
}

cleanup() {
  if [ "$container_stopped" = 1 ]; then
    docker start "$STOPPED_FOR_COPY" >/dev/null ||
      send_telegram "$(backup_message '🔴 Portainer quedó detenido: no pude volver a prenderlo.\nEn el server corre <code>sudo docker start portainer</code> y revisa el motivo con <code>journalctl -u home-backup</code>')"
  fi
  rm -rf "$STAGING" "$ERROR_LOG" "$FILE_LIST" "$SNAPSHOT"
}
trap 'on_error "$BASH_COMMAND"' ERR
trap cleanup EXIT
trap on_signal TERM INT

# a live volume can swap a file or folder for a symlink while rsync copies it, and we write as root
resolves_inside() {
  python3 -I -c 'import os, sys
path, root = map(os.path.realpath, sys.argv[1:])
print("yes" if path.startswith(root + os.sep) else "no")' "$1" "$2"
}

public_isolation_loaded() {
  local subnet
  subnet=$(docker network inspect public_network -f '{{(index .IPAM.Config 0).Subnet}}') &&
    iptables -w -C DOCKER-USER -j PUBLIC-ISOLATION &&
    iptables -w -C PUBLIC-ISOLATION -s "$subnet" -d 192.168.0.0/16 -m conntrack --ctstate NEW -j DROP &&
    iptables -w -C INPUT -s "$subnet" -m conntrack --ctstate NEW -j DROP
}

is_sqlite() {
  head -c 15 "$1" 2>/dev/null | cmp -s - <(printf 'SQLite format 3')
}

copy_volume() {
  local name=$1 source=$2
  mkdir -p "$STAGING/$name"
  rsync -a "${rsync_excludes[@]}" "$source/" "$STAGING/$name/" || {
    local status=$?
    # 24: a file vanished while copying, expected on live volumes
    [ "$status" = 24 ] || { on_error "rsync $source/"; exit "$status"; }
  }
  find "$source" -ignore_readdir_race -type f "${find_excludes[@]}" -print0 > "$FILE_LIST"
  while IFS= read -r -d '' file; do
    relative=${file#"$source"/}
    if is_sqlite "$file"; then
      inside=$(resolves_inside "$STAGING/$name/$relative" "$STAGING/$name")
      if [ "$inside" != yes ]; then
        printf 'skipped %q: it resolves outside staging\n' "$STAGING/$name/$relative" >&2
        continue
      fi
      # volume file names are untrusted: never put them inside a sqlite3 dot-command
      rm -f "$SNAPSHOT"
      sqlite_status=0
      sqlite3 -readonly -cmd '.timeout 30000' "$file" ".backup '$SNAPSHOT'" || sqlite_status=$?
      if [ "$sqlite_status" != 0 ]; then
        [ -e "$file" ] || continue
        on_error "sqlite3 $file"
        exit "$sqlite_status"
      fi
      mkdir -p "$(dirname "$STAGING/$name/$relative")"
      # a journal copied by rsync would be replayed over the snapshot on restore
      rm -f "$STAGING/$name/$relative-journal"
      cat "$SNAPSHOT" > "$STAGING/$name/$relative"
    fi
  done < "$FILE_LIST"
}

# a full run would replace and prune today's good snapshot, so an on-demand report must not back up
if [ "${REPORT:-}" = 1 ]; then
  report
  exit 0
fi

public_isolation_loaded 2>/dev/null ||
  send_telegram "$(backup_message '🔴 El firewall de las apps públicas no está cargado: pueden llegar a la LAN y al server.\nCorre <code>sudo systemctl restart public-isolation</code> y revisa <code>journalctl -u public-isolation</code>')"

rm -rf "$STAGING"
mkdir -p "$STAGING"

for source in "$VOLUMES_DIR"/*/_data; do
  name=$(basename "$(dirname "$source")")
  [[ "$EXCLUDE_VOLUMES" == *" $name "* ]] && continue
  if [ "$name" = portainer_data ]; then
    container_stopped=1
    docker stop "$STOPPED_FOR_COPY" >/dev/null
    copy_volume "$name" "$source"
    docker start "$STOPPED_FOR_COPY" >/dev/null
    container_stopped=0
  else
    copy_volume "$name" "$source"
  fi
done

# removes stale locks only; if it fails, the backup below fails too and alerts
restic unlock --quiet || true
restic backup "$STAGING" --tag nightly --host home-server --quiet
restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune --quiet
restic check --quiet

if is_report_day; then
  report
fi
