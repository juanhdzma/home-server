#!/usr/bin/env bash
set -euo pipefail

failed=0
report() {
  echo "FAIL $1: $2"
  failed=1
}

RULES='
  def own: .image | test("^ghcr.io/juanhdzma/|^cloudflare/cloudflared");
  def only_public: ((.networks // {}) | keys) == ["public_network"];
  def lacks($list; $value): ((.[$list] // []) | index($value)) == null;
  (
    .services | to_entries[] | .key as $name | .value |
    (if .container_name != $name then "\($name): container_name must equal the service name" else empty end),
    (if lacks("security_opt"; "no-new-privileges:true") then "\($name): missing no-new-privileges" else empty end),
    (if (own or only_public) and lacks("cap_drop"; "ALL") then "\($name): missing cap_drop ALL" else empty end),
    (if (.network_mode // "") != "host" and (only_public | not) and (((.networks // {}) | has("local_network")) | not)
      then "\($name): must be on local_network" else empty end)
  ),
  (.volumes // {} | to_entries[] | select(.value.name != ($project + "_" + .key)) | "volume \(.key): must not set name")
'

for file in */docker-compose.yml; do
  dir=${file%/*}
  env="$dir/example.env"
  [ -f "$env" ] || env=/dev/null

  while IFS= read -r problem; do
    report "$file" "$problem"
  done < <(docker compose --env-file "$env" --project-name "$dir" -f "$file" config --format json | jq -r --arg project "$dir" "$RULES")

  while IFS= read -r reference; do
    report "$file" "$reference must be written as \${VAR:?VAR is required}"
  done < <(grep -oE '\$\{[A-Za-z_]+[^}]*\}' "$file" | grep -v ':?' || true)

  for key in $(grep -oE '^[A-Z_]+' "$env" || true); do
    grep -q "\${$key:?" "$file" || report "$file" "$key is in example.env but not required in the compose"
  done
done

exit "$failed"
