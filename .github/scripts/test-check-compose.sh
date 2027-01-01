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

public() { sed 's/local_network/public_network/'; }
no_cap_drop() { grep -v -e cap_drop -e '- ALL'; }
profiled_service() {
  after '- local_network' '  evil:\n    image: ghcr.io/juanhdzma/crewi:latest\n    container_name: evil\n    profiles: ["x"]\n    privileged: true\n    security_opt:\n      - no-new-privileges:true\n    cap_drop:\n      - ALL\n    networks:\n      - local_network'
}
second_service() {
  after '- local_network' '  second:\n    image: ghcr.io/juanhdzma/crewi:latest\n    container_name: nope\n    security_opt:\n      - no-new-privileges:true\n    cap_drop:\n      - ALL\n    networks:\n      - local_network'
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
run_case published-on-all-interfaces 'published ports must bind 127.0.0.1' "after '- ALL' '    ports:\n      - \"8080:8080\"'"
run_case published-on-loopback '' "after '- ALL' '    ports:\n      - \"127.0.0.1:8080:8080\"'"
run_case restart-always 'restart must be unless-stopped' "sed 's/unless-stopped/always/'"
run_case network-not-external 'must be external' "grep -v 'external: true' | sed 's/^  local_network:\$/  local_network: {}/'"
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
run_case key-order-mem-limit 'app: mem_limit is out of order' "after '- local_network' '    mem_limit: 256m'"
mkdir -p "$work/second-stack/zz"
base | grep -v container_name > "$work/second-stack/zz/docker-compose.yml"
run_case second-stack 'FAIL zz/docker-compose.yml: app: container_name must equal' cat
mkdir -p "$work/stray-compose/zz/deep"
base > "$work/stray-compose/zz/deep/compose.yaml"
run_case stray-compose 'zz/deep/compose.yaml: compose files go in' cat
mkdir -p "$work/stray-override/app"
base > "$work/stray-override/app/docker-compose.override.yml"
mkdir -p "$work/stray-github/.github/deploy"
base > "$work/stray-github/.github/deploy/compose.yaml"
run_case stray-github '.github/deploy/compose.yaml: compose files go in' cat
run_case stray-override 'app/docker-compose.override.yml: compose files go in' cat
run_case second-service 'second: container_name must equal' second_service
run_case second-bind 'app: bind mount outside the allowed list' "after '- ALL' '    volumes:\n      - /var/run/docker.sock:/var/run/docker.sock\n      - /etc:/zz-etc'"
run_case second-volume-name 'volume more: must not set name' "after '- ALL' '    volumes:\n      - data:/data\n      - more:/more' | { cat; printf 'volumes:\\n  data:\\n  more:\\n    name: custom\\n'; }"
run_case second-low-port 'app: port below 1024 needs sysctl' "after '- ALL' '    ports:\n      - \"8080:8080\"\n      - \"80:80\"'"
run_case cap-drop-partial 'app: missing cap_drop ALL' "sed 's/- ALL/- NET_RAW/'"
run_case no-new-privileges-false 'app: missing no-new-privileges' "sed 's/privileges:true/privileges:false/'"
run_case cap-drop-public 'app: missing cap_drop ALL' "no_cap_drop | public | sed 's#ghcr.io/juanhdzma/crewi#ghcr.io/other/app#'"
run_case cap-drop-cloudflared 'app: missing cap_drop ALL' "no_cap_drop | sed 's#ghcr.io/juanhdzma/crewi#cloudflare/cloudflared#'"
run_case off-local-network 'app: must be on local_network' "sed 's/local_network/other/'"
run_case bridge-mode 'app: must be on local_network' "grep -v -e '- local_network' -e '    networks:' | after '- ALL' '    network_mode: bridge'"
run_case env-allows-empty '${A?x} must be written as' "after '- ALL' '    environment:\n      A: \${A?x}'" 'A=x'
run_case env-empty-literal 'B is in example.env but not required' "after '- ALL' '    environment:\n      B: \"\"'" 'B=1'
run_case public-bind 'app: public service must not have bind mounts' "public | after '- ALL' '    volumes:\n      - /var/run/docker.sock:/var/run/docker.sock'"
run_case volume-bind-opts 'volume data: driver_opts can hide a bind mount' "public | after '- ALL' '    volumes:\n      - data:/data' | { cat; printf 'volumes:\\n  data:\\n    driver_opts:\\n      type: none\\n      o: bind\\n      device: /etc\\n'; }"
run_case profile-hides-service 'evil: privileged is not allowed' profiled_service
run_case healthcheck-disabled 'must not disable its healthcheck' "sed 's#ghcr.io/juanhdzma/crewi#ghcr.io/other/app#' | after 'restart:' '    healthcheck:\n      disable: true'"
run_case healthcheck-none 'must not disable its healthcheck' "sed 's#ghcr.io/juanhdzma/crewi#ghcr.io/other/app#' | after 'restart:' '    healthcheck:\n      test: [\"NONE\"]'"
run_case env-flow-list 'app: environment must be a map' "after '- ALL' '    environment: [\"A=1\"]'"
run_case env-list-same-indent 'app: environment must be a map' "after '- ALL' '    environment:\n    - A=1'"
run_case env-list 'app: environment must be a map' "after '- ALL' '    environment:\n      - A=1'"
run_case published-on-any-address 'published ports must bind 127.0.0.1' "after '- ALL' '    ports:\n      - \"0.0.0.0:8080:8080\"'"
run_case published-on-any-ipv6 'published ports must bind 127.0.0.1' "after '- ALL' '    ports:\n      - \"[::]:8080:8080\"'"
rename() { sed "s/^  app:/  $1:/; s/container_name: app/container_name: $1/"; }
run_case npm-admin-open 'nginx-proxy-manager: published ports must bind 127.0.0.1' "rename nginx-proxy-manager | after '- ALL' '    ports:\n      - \"8181:81\"'"
run_case portainer-restart 'portainer: restart must be always' "rename portainer"
run_case anonymous-volume 'app: anonymous volumes are not allowed' "after '- ALL' '    volumes:\n      - /data'"
run_case crewi-mem-limit 'crewi: needs mem_limit' "rename crewi"
run_case secret-host-file 'shadow: secrets and configs must not mount host files' "after '- ALL' '    secrets:\n      - shadow' | { cat; printf 'secrets:\\n  shadow:\\n    file: /etc/shadow\\n'; }"
run_case config-host-file 'hosts: secrets and configs must not mount host files' "after '- ALL' '    configs:\n      - hosts' | { cat; printf 'configs:\\n  hosts:\\n    file: /etc/hosts\\n'; }"
run_case privileged 'app: privileged is not allowed' "after '- ALL' '    privileged: true'"
run_case volumes-from "app: volumes_from can inherit" "after '- ALL' '    volumes_from:\n      - container:other'"
run_case second-published 'app: published ports must bind 127.0.0.1' "after '- ALL' '    ports:\n      - \"127.0.0.1:8080:8080\"\n      - \"9090:9090\"'"
run_case second-public-bind 'app: public service must not have bind mounts' "public | after '- ALL' '    volumes:\n      - data:/data\n      - /var/run/docker.sock:/var/run/docker.sock' | { cat; printf 'volumes:\\n  data:\\n'; }"
run_case second-anonymous-volume 'app: anonymous volumes are not allowed' "after '- ALL' '    volumes:\n      - data:/data\n      - /anon' | { cat; printf 'volumes:\\n  data:\\n'; }"

echo "ok: check-compose catches every rule"
