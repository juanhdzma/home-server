#!/usr/bin/env bash
set -euo pipefail

dir=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC2034  # read by the sourced parts
script=${1:-$dir/home-backup.sh}

for part in harness copy alerts flow; do
  # shellcheck source=/dev/null
  . "$dir/tests/$part.sh"
done

echo "ok: backup failure handling"
