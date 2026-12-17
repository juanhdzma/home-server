#!/usr/bin/env bash
set -euo pipefail

script=$(cd "$(dirname "$0")" && pwd)/public-isolation.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
subnet=172.30.0.0/24

cat > "$work/docker" <<STUB
#!/bin/sh
echo $subnet
STUB
cat > "$work/iptables" <<STUB
#!/bin/sh
echo "\$*" >> $work/log
case "\$1" in
  -N) exit "\${CHAIN_EXISTS:-0}" ;;
  -C) exit "\${RULE_EXISTS:-1}" ;;
esac
STUB
chmod +x "$work/docker" "$work/iptables"

PATH="$work:$PATH" bash "$script"
diff - "$work/log" <<EXPECTED || { echo "FAIL: first run"; exit 1; }
-N PUBLIC-ISOLATION
-A PUBLIC-ISOLATION -s $subnet -d $subnet -j RETURN
-A PUBLIC-ISOLATION -s $subnet -d 10.0.0.0/8 -m conntrack --ctstate NEW -j DROP
-A PUBLIC-ISOLATION -s $subnet -d 172.16.0.0/12 -m conntrack --ctstate NEW -j DROP
-A PUBLIC-ISOLATION -s $subnet -d 192.168.0.0/16 -m conntrack --ctstate NEW -j DROP
-C DOCKER-USER -j PUBLIC-ISOLATION
-I DOCKER-USER -j PUBLIC-ISOLATION
-C INPUT -s $subnet -m conntrack --ctstate NEW -j DROP
-I INPUT -s $subnet -m conntrack --ctstate NEW -j DROP
EXPECTED

: > "$work/log"
CHAIN_EXISTS=1 RULE_EXISTS=0 PATH="$work:$PATH" bash "$script"
grep -qx -- '-F PUBLIC-ISOLATION' "$work/log" || { echo "FAIL: rerun does not flush the chain"; exit 1; }
! grep -q -- '^-I' "$work/log" || { echo "FAIL: rerun duplicates the jump rules"; exit 1; }

echo "ok: public isolation rules"
