#!/usr/bin/env bash
set -euo pipefail

script=$(cd "$(dirname "$0")/.." && pwd)/public-isolation.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
subnet=172.30.0.0/24

cat > "$work/docker" <<STUB
#!/bin/sh
[ -z "\${DOCKER_FAILS:-}" ] || exit 1
echo $subnet
STUB
cat > "$work/iptables" <<STUB
#!/bin/sh
echo "\$*" >> $work/log
[ "\$1" = -w ] || { echo "iptables called without -w" >&2; exit 99; }
shift
case "\$1" in
  -A) exit "\${APPEND_FAILS:-0}" ;;
  -N) exit "\${CHAIN_EXISTS:-0}" ;;
  -C) exit "\${RULE_EXISTS:-1}" ;;
esac
STUB
chmod +x "$work/docker" "$work/iptables"

PATH="$work:$PATH" bash "$script"
diff - "$work/log" <<EXPECTED || { echo "FAIL: first run"; exit 1; }
-w -N PUBLIC-ISOLATION
-w -A PUBLIC-ISOLATION -s $subnet -d $subnet -j RETURN
-w -A PUBLIC-ISOLATION -s $subnet -d 10.0.0.0/8 -m conntrack --ctstate NEW -j DROP
-w -A PUBLIC-ISOLATION -s $subnet -d 172.16.0.0/12 -m conntrack --ctstate NEW -j DROP
-w -A PUBLIC-ISOLATION -s $subnet -d 192.168.0.0/16 -m conntrack --ctstate NEW -j DROP
-w -A PUBLIC-ISOLATION -s $subnet -d 169.254.0.0/16 -m conntrack --ctstate NEW -j DROP
-w -A PUBLIC-ISOLATION -s $subnet -d 100.64.0.0/10 -m conntrack --ctstate NEW -j DROP
-w -C DOCKER-USER -j PUBLIC-ISOLATION
-w -I DOCKER-USER -j PUBLIC-ISOLATION
-w -C INPUT -s $subnet -m conntrack --ctstate NEW -j DROP
-w -I INPUT -s $subnet -m conntrack --ctstate NEW -j DROP
EXPECTED

: > "$work/log"
CHAIN_EXISTS=1 RULE_EXISTS=0 PATH="$work:$PATH" bash "$script"
grep -qx -- '-w -F PUBLIC-ISOLATION' "$work/log" || { echo "FAIL: rerun does not flush the chain"; exit 1; }
! grep -q -- '^-w -I' "$work/log" || { echo "FAIL: rerun duplicates the jump rules"; exit 1; }

: > "$work/log"
if DOCKER_FAILS=1 PATH="$work:$PATH" bash "$script" 2>/dev/null; then echo "FAIL: succeeds without the network subnet"; exit 1; fi
[ ! -s "$work/log" ] || { echo "FAIL: touches iptables without the network subnet"; exit 1; }
if APPEND_FAILS=1 PATH="$work:$PATH" bash "$script" 2>/dev/null; then echo "FAIL: succeeds when a rule can't be added"; exit 1; fi
! grep -q -- '^-w -I' "$work/log" || { echo "FAIL: activates the chain after a failed rule"; exit 1; }

echo "ok: public isolation rules"
