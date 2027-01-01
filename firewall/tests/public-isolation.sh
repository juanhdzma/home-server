#!/usr/bin/env bash
set -euo pipefail

script=$(cd "$(dirname "$0")/.." && pwd)/public-isolation.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
subnet=172.30.0.0/24

cat > "$work/docker" <<STUB
#!/bin/sh
[ -z "\${DOCKER_FAILS:-}" ] || exit 1
[ "\$*" = "network inspect public_network -f {{(index .IPAM.Config 0).Subnet}}" ] || { echo "unexpected docker call: \$*" >&2; exit 1; }
echo $subnet
STUB
cat > "$work/curl" <<'STUB'
#!/bin/sh
[ -z "${CURL_FAILS:-}" ] || exit 7
[ "$1 $2 $3" = "-fsS -m 10" ] || { echo "curl called without a timeout: $*" >&2; exit 99; }
printf 'fl=1\nip=%s\nts=1\n' "${WAN_IP:-203.0.113.7}"
STUB
cat > "$work/iptables" <<STUB
#!/bin/sh
echo "\$*" >> $work/log
[ "\$1" = -w ] || { echo "iptables called without -w" >&2; exit 99; }
shift
case "\$1" in
  -N) exit "\${CHAIN_EXISTS:-0}" ;;
  -C) case " \$* " in *" \${MISSING_RULE:-none} "*) exit 1 ;; esac; exit "\${RULE_EXISTS:-1}" ;;
  -S) [ -n "\${WAN_EMPTY:-}" ] && echo "-N \$2" || printf -- '-N %s\n-A %s -s $subnet -d 203.0.113.7/32 -j DROP\n' "\$2" "\$2" ;;
esac
STUB
cat > "$work/iptables-restore" <<STUB
#!/bin/sh
echo "restore \$*" >> $work/log
[ "\$*" = "-w --noflush" ] || { echo "iptables-restore called without -w --noflush" >&2; exit 99; }
cat > $work/restore
exit "\${RESTORE_FAILS:-0}"
STUB
cat > "$work/systemctl" <<'STUB'
#!/bin/sh
[ "$*" = "is-active --quiet public-isolation.timer" ] || { echo "unexpected systemctl call: $*" >&2; exit 99; }
[ -z "${TIMER_INACTIVE:-}" ] || exit 3
STUB
chmod +x "$work/docker" "$work/curl" "$work/iptables" "$work/iptables-restore" "$work/systemctl"

run() { : > "$work/log"; : > "$work/restore"; env "$@" PATH="$work:$PATH" bash "$script"; }
fail() { echo "FAIL: $1"; exit 1; }

run
diff - "$work/restore" <<EXPECTED || fail "rules of the first run"
*filter
:PUBLIC-ISOLATION - [0:0]
-A PUBLIC-ISOLATION -s $subnet -d $subnet -j RETURN
-A PUBLIC-ISOLATION -s $subnet -d 10.0.0.0/8 -m conntrack --ctstate NEW -j DROP
-A PUBLIC-ISOLATION -s $subnet -d 172.16.0.0/12 -m conntrack --ctstate NEW -j DROP
-A PUBLIC-ISOLATION -s $subnet -d 192.168.0.0/16 -m conntrack --ctstate NEW -j DROP
-A PUBLIC-ISOLATION -s $subnet -d 169.254.0.0/16 -m conntrack --ctstate NEW -j DROP
-A PUBLIC-ISOLATION -s $subnet -d 100.64.0.0/10 -m conntrack --ctstate NEW -j DROP
-A PUBLIC-ISOLATION -j PUBLIC-ISOLATION-WAN
:PUBLIC-ISOLATION-WAN - [0:0]
-A PUBLIC-ISOLATION-WAN -s $subnet -d 203.0.113.7/32 -m conntrack --ctstate NEW -j DROP
COMMIT
EXPECTED
diff - "$work/log" <<EXPECTED || fail "order of the iptables calls in the first run"
-w -N PUBLIC-ISOLATION-WAN
restore -w --noflush
-w -C DOCKER-USER -j PUBLIC-ISOLATION
-w -I DOCKER-USER -j PUBLIC-ISOLATION
-w -C INPUT -s $subnet -m conntrack --ctstate NEW -j DROP
-w -I INPUT -s $subnet -m conntrack --ctstate NEW -j DROP
EXPECTED

run CHAIN_EXISTS=1 RULE_EXISTS=0 WAN_IP=198.51.100.9
! grep -q -- '^-w -I' "$work/log" || fail "rerun duplicates the jump rules"
grep -qx -- "-A PUBLIC-ISOLATION-WAN -s $subnet -d 198.51.100.9/32 -m conntrack --ctstate NEW -j DROP" "$work/restore" ||
  fail "rerun does not block the new public IP"
! grep -q 203.0.113.7 "$work/restore" || fail "rerun keeps blocking the old public IP"

for broken in CURL_FAILS=1 'WAN_IP=<html>' WAN_IP=203.0.113 WAN_IP=x203.0.113.7 WAN_IP=203.0.113.7x; do
  run CHAIN_EXISTS=1 "$broken" 2>/dev/null || fail "fails when the public IP lookup gives $broken"
  ! grep -q -- ':PUBLIC-ISOLATION-WAN' "$work/restore" || fail "replaces the public IP rule when the lookup gives $broken"
  grep -qx -- '-A PUBLIC-ISOLATION -j PUBLIC-ISOLATION-WAN' "$work/restore" || fail "drops the public IP jump when the lookup gives $broken"
  grep -qx -- "-A PUBLIC-ISOLATION -s $subnet -d 192.168.0.0/16 -m conntrack --ctstate NEW -j DROP" "$work/restore" ||
    fail "private rules missing when the lookup gives $broken"
done

if run DOCKER_FAILS=1 2>/dev/null; then fail "succeeds without the network subnet"; fi
[ ! -s "$work/log" ] && [ ! -s "$work/restore" ] || fail "touches iptables without the network subnet"

if run RESTORE_FAILS=1 2>/dev/null; then fail "succeeds when the rules can't be loaded"; fi
! grep -q -- '^-w -I' "$work/log" || fail "activates the chain after failing to load the rules"

checks() { : > "$work/log"; env RULE_EXISTS=0 "$@" PATH="$work:$PATH" bash "$script" check >/dev/null 2>&1; }
checks || fail "check fails with every rule loaded"
! grep -q -e '^restore' -e '^-w -[NIA]' "$work/log" || fail "check changes the rules"
[ "$(grep -c -- '^-w -C' "$work/log")" = 9 ] || fail "check does not verify the jump, the INPUT rule and the 7 chain rules"
for missing in "DOCKER-USER -j PUBLIC-ISOLATION" "INPUT -s $subnet" "-d 192.168.0.0/16" "-j PUBLIC-ISOLATION-WAN"; do
  if checks MISSING_RULE="$missing"; then fail "check passes without '$missing'"; fi
done
if checks WAN_EMPTY=1; then fail "check passes with no public IP rule"; fi
if checks TIMER_INACTIVE=1; then fail "check passes with the public IP timer stopped"; fi

# without these a reboot leaves the rule or its public IP refresh off
units=$(dirname "$script")
grep -qx 'WantedBy=docker.service' "$units/public-isolation.service" || fail "the rule is not started with Docker"
grep -qx 'WantedBy=timers.target' "$units/public-isolation.timer" || fail "the public IP timer is not started at boot"

echo "ok: public isolation rules"
