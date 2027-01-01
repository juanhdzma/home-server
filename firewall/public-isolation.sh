#!/usr/bin/env bash
# Stops containers on public_network from opening connections to private addresses and to the home's public IP.
# `public-isolation check` only verifies that the rules are loaded.
set -euo pipefail

subnet=$(docker network inspect public_network -f '{{(index .IPAM.Config 0).Subnet}}')
chain=PUBLIC-ISOLATION
wan_chain=PUBLIC-ISOLATION-WAN
# connections to the server itself never reach DOCKER-USER
input_rule=(INPUT -s "$subnet" -m conntrack --ctstate NEW -j DROP)

private_rules() {
  echo "$chain -s $subnet -d $subnet -j RETURN"
  for private in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do
    echo "$chain -s $subnet -d $private -m conntrack --ctstate NEW -j DROP"
  done
  echo "$chain -j $wan_chain"
}

if [ "${1:-}" = check ]; then
  # without the timer the public IP rule goes stale when the IP changes
  systemctl is-active --quiet public-isolation.timer
  iptables -w -C DOCKER-USER -j "$chain"
  iptables -w -C "${input_rule[@]}"
  while read -ra rule; do
    iptables -w -C "${rule[@]}"
  done < <(private_rules)
  [ "$(iptables -w -S "$wan_chain" | grep -c -- '-j DROP')" -gt 0 ]
  exit
fi

# the router answers its admin on the public IP too (hairpin NAT), and that IP changes
wan=$(curl -fsS -m 10 https://1.1.1.1/cdn-cgi/trace | sed -n 's/^ip=//p') || wan=
[[ $wan =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "public IP not found, keeping the previous rule" >&2; wan=; }

# iptables-restore can't jump to a chain that doesn't exist yet
iptables -w -N "$wan_chain" 2>/dev/null || true
{
  echo '*filter'
  echo ":$chain - [0:0]"
  private_rules | sed 's/^/-A /'
  if [ -n "$wan" ]; then
    echo ":$wan_chain - [0:0]"
    echo "-A $wan_chain -s $subnet -d $wan/32 -m conntrack --ctstate NEW -j DROP"
  fi
  echo COMMIT
} | iptables-restore -w --noflush
iptables -w -C DOCKER-USER -j "$chain" 2>/dev/null || iptables -w -I DOCKER-USER -j "$chain"
iptables -w -C "${input_rule[@]}" 2>/dev/null || iptables -w -I "${input_rule[@]}"
