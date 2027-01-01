#!/usr/bin/env bash
set -euo pipefail

SHIPS_HEALTHCHECK='["ghcr.io/juanhdzma/automati","ghcr.io/juanhdzma/crewi","ghcr.io/juanhdzma/fondi","ghcr.io/juanhdzma/moni","ghcr.io/juanhdzma/nufi-page","ghcr.io/juanhdzma/publi","pihole/pihole","ghcr.io/wg-easy/wg-easy","nickfedor/watchtower"]'
PUBLISHED_ON_ALL_INTERFACES='["nginx-proxy-manager:80","nginx-proxy-manager:443","wg-easy:51820","portainer:9443"]'
NEEDS_MEM_LIMIT='["crewi"]'
ALLOWED_BIND_MOUNTS='["/var/run/docker.sock"]'
SERVICE_KEY_ORDER="image container_name restart mem_limit security_opt cap_drop cap_add sysctls network_mode command environment ports volumes networks healthcheck"

failed=0
report() {
  echo "FAIL $1: $2"
  failed=1
}

RULES='
  def own: .image | test("^ghcr.io/juanhdzma/|^cloudflare/cloudflared|^nickfedor/watchtower");
  def networks_of: (.networks // {}) | keys;
  def only_public: networks_of == ["public_network"];
  def lacks($list; $value): ((.[$list] // []) | index($value)) == null;
  def ships_healthcheck: ((.image | sub(":.*$"; "")) as $base | $ships | index($base)) != null;
  def drops_all: ((.cap_drop // []) | index("ALL")) != null;
  def low_port: any(.ports[]?; .target < 1024);
  (
    .services | to_entries[] | .key as $name | .value |
    (if .container_name != $name then "\($name): container_name must equal the service name" else empty end),
    (if lacks("security_opt"; "no-new-privileges:true") then "\($name): missing no-new-privileges" else empty end),
    (if (own or only_public) and lacks("cap_drop"; "ALL") then "\($name): missing cap_drop ALL" else empty end),
    (if (.network_mode // "") != "host" and (only_public | not) and (networks_of | index("local_network")) == null
      then "\($name): must be on local_network" else empty end),
    (if (networks_of | index("local_network")) != null and (networks_of | index("public_network")) != null
      then "\($name): must not be on local_network and public_network at once" else empty end),
    (if .healthcheck == null and (ships_healthcheck | not) then "\($name): needs a healthcheck, its image does not ship one" else empty end),
    (if .healthcheck.disable == true or .healthcheck.test[0]? == "NONE" then "\($name): must not disable its healthcheck" else empty end),
    (if .healthcheck != null and ships_healthcheck then "\($name): repeats the healthcheck its image already ships" else empty end),
    (if any(.volumes[]?; .type == "bind" and ([.source] - $binds | length) > 0) then "\($name): bind mount outside the allowed list" else empty end),
    (if only_public and any(.volumes[]?; .type == "bind") then "\($name): public service must not have bind mounts" else empty end),
    (if $name == "portainer" then (if .restart != "always" then "\($name): restart must be always" else empty end)
      elif (.restart // "") != "unless-stopped" then "\($name): restart must be unless-stopped" else empty end),
    (if any(.ports[]?; . as $port | ($port.host_ip // "") != "127.0.0.1" and ($open | index("\($name):\($port.published)")) == null)
      then "\($name): published ports must bind 127.0.0.1" else empty end),
    (if any(.volumes[]?; .type == "volume" and (.source // "") == "") then "\($name): anonymous volumes are not allowed" else empty end),
    (if ($mem | index($name)) != null and .mem_limit == null then "\($name): needs mem_limit" else empty end),
    (if .privileged == true then "\($name): privileged is not allowed" else empty end),
    (if .volumes_from != null then "\($name): volumes_from can inherit mounts from another container" else empty end),
    (if drops_all and low_port and ((.sysctls // {}) | has("net.ipv4.ip_unprivileged_port_start") | not)
      then "\($name): port below 1024 needs sysctl net.ipv4.ip_unprivileged_port_start=0" else empty end)
  ),
  (if $project == "infra" then empty else (.networks // {} | to_entries[] | select(.value.external != true) | "network \(.key): must be external") end),
  (.volumes // {} | to_entries[] | select(.value.name != ($project + "_" + .key)) | "volume \(.key): must not set name"),
  ((.secrets // {}), (.configs // {}) | to_entries[] | select(.value.file != null) | "\(.key): secrets and configs must not mount host files"),
  (.volumes // {} | to_entries[] | select(.value.driver_opts != null) | "volume \(.key): driver_opts can hide a bind mount")
'

check_key_order() {
  awk -v order="$SERVICE_KEY_ORDER" '
    BEGIN {
      n = split(order, keys, " "); for (i = 1; i <= n; i++) rank[keys[i]] = i
      top["services"] = 1; top["networks"] = 2; top["volumes"] = 3
    }
    /^[a-z_]+:/ {
      key = $1; sub(":", "", key)
      in_services = (key == "services")
      if (key in top) { if (top[key] < last_top) print key ": top-level key out of order"; last_top = top[key] }
      next
    }
    in_services && /^  [A-Za-z0-9_.-]+:/ { service = $1; sub(":", "", service); last = 0; in_env = 0; next }
    in_services && /^    [a-z_]+:/ {
      key = $1; sub(":", "", key)
      in_env = (key == "environment")
      if (in_env && $0 ~ /environment:[ \t]*\[/) print service ": environment must be a map, not a list"
      if (key in rank) { if (rank[key] < last) print service ": " key " is out of order"; last = rank[key] }
      next
    }
    in_env && /^    +- / { print service ": environment must be a map, not a list"; in_env = 0 }
  ' "$1"
}

report_lines() {
  [ -n "$2" ] || return 0
  while IFS= read -r line; do
    report "$1" "$line"
  done <<<"$2"
}

errors=$(mktemp)
trap 'rm -f "$errors"' EXIT

for file in */docker-compose.yml; do
  dir=${file%/*}
  env="$dir/example.env"
  [ -f "$env" ] || env=/dev/null

  if config=$(docker compose --env-file "$env" --project-name "$dir" -f "$file" --profile '*' config --format json 2>"$errors"); then
    if violations=$(jq -r --arg project "$dir" --argjson ships "$SHIPS_HEALTHCHECK" --argjson binds "$ALLOWED_BIND_MOUNTS" --argjson open "$PUBLISHED_ON_ALL_INTERFACES" --argjson mem "$NEEDS_MEM_LIMIT" "$RULES" <<<"$config"); then
      report_lines "$file" "$violations"
    else
      report "$file" "compose rules could not run"
    fi
  else
    report "$file" "docker compose config failed: $(tr '\n' ' ' <"$errors")"
    continue
  fi

  violations=$(check_key_order "$file")
  report_lines "$file" "$violations"

  references=$(sed 's/[[:space:]]#.*$//; /^[[:space:]]*#/d; s/\$\$//g' "$file")
  while IFS= read -r reference; do
    [ -n "$reference" ] && report "$file" "$reference must be written as \${VAR:?VAR is required}"
  done < <(grep -oE '\$\{[A-Za-z0-9_]+[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*' <<<"$references" | grep -v ':?' || true)

  for key in $(grep -oE '^[A-Z][A-Z0-9_]*' "$env" || true); do
    grep -q "\${$key:?" "$file" || report "$file" "$key is in example.env but not required in the compose"
  done
done

# only <stack>/docker-compose.yml is checked, so any other compose file would deploy unchecked
while IFS= read -r stray; do
  report "${stray#./}" "compose files go in <stack>/docker-compose.yml"
done < <(find . \( -path ./.git -o -path ./.github/workflows \) -prune -o -name '*compose*.y*ml' -print | grep -vE '^\./[^/]+/docker-compose\.yml$' || true)

exit "$failed"
