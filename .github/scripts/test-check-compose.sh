#!/usr/bin/env bash
set -euo pipefail

checker=$(cd "$(dirname "$0")" && pwd)/check-compose.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

base() {
  cat <<'E'
services:
  app:
    image: ghcr.io/juanhdzma/crewi:latest
    container_name: app
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    networks:
      - local_network

networks:
  local_network:
    external: true
E
}

after() { awk -v pattern="$1" -v added="$2" '{ print } $0 ~ pattern { print added }'; }

run_case() {
  local name=$1 expected=$2 transform=$3 env_content=${4:-} dir="$work/$1"
  mkdir -p "$dir/app"
  eval "base | $transform" > "$dir/app/docker-compose.yml"
  [ -z "$env_content" ] || printf '%s\n' "$env_content" > "$dir/app/example.env"
  local status=0
  (cd "$dir" && bash "$checker" > output 2>&1) || status=$?
  if [ -z "$expected" ]; then
    [ "$status" = 0 ] || { echo "FAIL $name: expected a clean run"; cat "$dir/output"; exit 1; }
  else
    [ "$status" = 1 ] || { echo "FAIL $name: expected exit 1, got $status"; exit 1; }
    grep -qF -- "$expected" "$dir/output" || { echo "FAIL $name: expected '$expected'"; cat "$dir/output"; exit 1; }
  fi
}

run_case valid '' cat
run_case container-name 'container_name must equal' "grep -v container_name"
run_case no-new-privileges 'missing no-new-privileges' "grep -v -e security_opt -e no-new-privileges"
run_case cap-drop 'missing cap_drop ALL' "grep -v -e cap_drop -e '- ALL'"
run_case cap-drop-watchtower 'missing cap_drop ALL' "grep -v -e cap_drop -e '- ALL' | sed 's#ghcr.io/juanhdzma/crewi#nickfedor/watchtower#'"
run_case repeated-healthcheck 'repeats the healthcheck' "after 'restart:' '    healthcheck:\n      test: [\"CMD\", \"true\"]'"
run_case missing-healthcheck 'needs a healthcheck' "sed 's#ghcr.io/juanhdzma/crewi#ghcr.io/other/app#'"
run_case both-networks 'must not be on local_network and public_network' "after '- local_network' '      - public_network' | after 'external: true' '  public_network:\n    external: true'"
run_case bind-mount 'bind mount outside the allowed list' "after '- ALL' '    volumes:\n      - /etc:/host-etc'"
run_case key-order 'restart is out of order' "grep -v restart: | after '- local_network' '    restart: unless-stopped'"
run_case low-port 'port below 1024 needs sysctl' "after '- ALL' '    ports:\n      - \"80:80\"'"
run_case volume-name 'must not set name' "after '- ALL' '    volumes:\n      - data:/data' | { cat; printf 'volumes:\n  data:\n    name: custom\n'; }"
run_case env-default 'must be written as' "after '- ALL' '    environment:\n      A: \${A:-x}'"
run_case env-undocumented 'A is required' "after '- ALL' '    environment:\n      A: \${A:?A is required}'"
run_case env-unused 'is in example.env but not required' cat 'B=1'
run_case env-digits '' "after '- ALL' '    environment:\n      S3_KEY: \${S3_KEY:?S3_KEY is required}'" 'S3_KEY=x'
run_case env-in-comment '' "after '- ALL' '    # \${IGNORED}'"
run_case env-unbraced '$FOO must be written as' "after '- ALL' '    environment:\n      A: \$FOO'"
run_case env-escaped '' "after '- ALL' '    environment:\n      A: \$\${FOO} \$\$BAR'"
run_case rules-crash 'compose rules could not run' "sed 's#image: .*#build: .#'"
run_case invalid-yaml 'docker compose config failed' "{ cat; echo '  : : bad'; }"

echo "ok: check-compose catches every rule"
