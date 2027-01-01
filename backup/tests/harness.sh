#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2120,SC2154  # used by or set in the files that source this one
# Shared by backup/tests/run.sh: command stubs and helpers. Expects $script.

work=$(mktemp -d)
unset REPORT EXCLUDE_VOLUMES
trap 'rm -rf "$work"' EXIT
real_rsync=$(command -v rsync)
real_mktemp=$(command -v mktemp)

mkdir -p "$work/bin" "$work/tmp"
printf 'RESTIC_REPOSITORY=repo\nTELEGRAM_BOT_TOKEN=token\nTELEGRAM_CHAT_ID=1\n' > "$work/backup.env"

stub() {
  { printf '#!/bin/sh\nwork=%s\n' "$work"; cat; } > "$work/bin/$1"
  chmod +x "$work/bin/$1"
}

stub curl <<'STUB'
printf '%s\n' "$@" >> "$work/curl.log"
[ -z "${STUB_TELEGRAM_DOWN:-}" ] || { echo "curl: (6) Could not resolve host: api.telegram.org" >&2; exit 6; }
STUB
stub rsync <<STUB
# macOS rsync runs itself again through PATH for local copies
[ "\$1" != --server ] || exec $real_rsync "\$@"
echo "rsync \$*" >> "\$work/events.log"
[ -z "\${STUB_RSYNC_HANG:-}" ] || sleep 30
if [ "\${STUB_RSYNC_EXIT:-0}" != 0 ]; then
  if [ -n "\${STUB_RSYNC_STDERR:-}" ]; then cat "\$STUB_RSYNC_STDERR" >&2; else echo "rsync: simulated failure" >&2; fi
  exit "\$STUB_RSYNC_EXIT"
fi
$real_rsync "\$@" || exit
for last; do :; done
[ -z "\${STUB_RSYNC_AFTER:-}" ] || sh "\$STUB_RSYNC_AFTER" "\${last%/}"
STUB
stub sqlite3 <<'STUB'
[ -z "${STUB_SQLITE_REAL:-}" ] || exec "$STUB_SQLITE_REAL" "$@"
[ "$1" = -readonly ] || { echo "sqlite3 must open live databases read-only" >&2; exit 98; }
shift
if [ -n "${STUB_SQLITE_GONE:-}" ]; then
  rm -f "$3"
  echo "Error: unable to open database \"$3\"" >&2
  exit 1
fi
[ -z "${STUB_SQLITE_RECREATED:-}" ] || : > "$3"
echo "$3 $4" >> "$work/sqlite3.log"
dest=${4#*\'}
echo snapshot > "${dest%\'}"
[ -z "${STUB_SQLITE_FAIL:-}" ] || { echo "sqlite3: simulated failure" >&2; exit 1; }
STUB
stub find <<'STUB'
[ -z "${STUB_FIND_FAIL:-}" ] || { echo "find: simulated failure" >&2; exit 1; }
if [ -n "${STUB_FIND_RACE:-}" ]; then
  case " $* " in
    *" -ignore_readdir_race "*) ;;
    *) echo "find: '$1/gone': No such file or directory" >&2; exit 1 ;;
  esac
fi
exec /usr/bin/find "$@"
STUB
stub docker <<'STUB'
echo "docker $*" >> "$work/events.log"
[ "$1" != stop ] || [ -z "${STUB_DOCKER_STOP_HANG:-}" ] || sleep 30
[ "$1" != stop ] || [ -z "${STUB_DOCKER_STOP_FAIL:-}" ] || { echo "docker: simulated stop failure" >&2; exit 1; }
[ "$1" != start ] || [ -z "${STUB_DOCKER_START_FAIL:-}" ] || { echo "docker: simulated start failure" >&2; exit 1; }
STUB
stub systemctl <<'STUB'
[ "$*" = "is-active --quiet docker.service" ] || { echo "unexpected systemctl call: $*" >&2; exit 99; }
[ -z "${STUB_DOCKER_STOPPED:-}" ] || exit 3
STUB
stub public-isolation <<'STUB'
echo "$*" >> "$work/firewall.log"
[ "$*" = check ] && [ -z "${STUB_FIREWALL_MISSING:-}" ]
STUB
stub date <<'STUB'
[ "$1" = +%u ] && { echo "${STUB_WEEKDAY:-3}"; exit 0; }
exec /bin/date "$@"
STUB
stub restic <<'STUB'
echo "restic $RESTIC_REPOSITORY $*" >> "$work/events.log"
[ "$1" != backup ] || cp -a "$2" "$work/snapshot"
[ "$1" != stats ] || echo '{"total_size":1500000,"snapshots_count":3}'
[ "$1" != "${STUB_RESTIC_FAIL:-}" ] || exit "${STUB_RESTIC_EXIT:-1}"
STUB
stub mktemp <<STUB
exec $real_mktemp "\$work/tmp/XXXXXX"
STUB
stub tee <<'STUB'
sleep 0.6
exec /usr/bin/tee "$@"
STUB
command -v flock >/dev/null || stub flock <<'STUB'
exec python3 -c "import fcntl,sys; fcntl.flock(int(sys.argv[2]), fcntl.LOCK_EX | fcntl.LOCK_NB)" "$@"
STUB

volume() {
  mkdir -p "$(dirname "$work/$1")"
  printf '%s' "${2:-data}" > "$work/$1"
}

prepare() {
  sed "s#/etc/home-backup.env#${1:-$work/backup.env}#; s#/run/lock/home-backup.lock#$work/lock#; s#^STAGING=.*#STAGING=$work/staging#" "$script" > "$work/run.sh"
}

reset_logs() {
  rm -rf "$work/snapshot" "$work/tmp"/*
  : > "$work/curl.log"
  : > "$work/events.log"
  : > "$work/sqlite3.log"
  : > "$work/firewall.log"
}

run() {
  status=0
  reset_logs
  # the pipe waits for the stderr tee, so run.log is complete
  env "$@" PATH="$work/bin:$PATH" bash "$work/run.sh" 2>&1 | cat >"$work/run.log" || status=$?
}

fail() { echo "FAIL: $1"; sed "s/^/  | /" "$work/run.log"; exit 1; }
check() { [ "$1" = "$2" ] || fail "$3 (expected $2, got $1)"; }
# locally a missing tool only skips its tests; in CI it would hide them
needs() {
  command -v "$1" >/dev/null && return 0
  [ -z "${CI:-}" ] || { echo "FAIL: $1 is missing in CI, so its tests would be skipped"; exit 1; }
  return 1
}
needs_root() {
  [ "$(id -u)" = 0 ] && return 0
  [ -z "${CI:-}" ] || { echo "FAIL: the tests run without root in CI, so the owner tests would be skipped"; exit 1; }
  return 1
}
has() { grep -qF -- "$2" "$work/$1" || fail "$3"; }
alerts() { grep -c '/sendMessage$' "$work/curl.log" || true; }
backups() { grep -c '^restic [^ ]* backup ' "$work/events.log" || true; }
steps() { sed -E 's/^(rsync) .*/\1/; s/^(restic) [^ ]+ ([a-z]+).*/\1 \2/' "$work/events.log"; }

prepare
