#!/usr/bin/env bash
# Stops containers on public_network from opening connections to private addresses.
set -euo pipefail

subnet=$(docker network inspect public_network -f '{{(index .IPAM.Config 0).Subnet}}')
chain=PUBLIC-ISOLATION

iptables -w -N "$chain" 2>/dev/null || iptables -w -F "$chain"
iptables -w -A "$chain" -s "$subnet" -d "$subnet" -j RETURN
for private in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do
  iptables -w -A "$chain" -s "$subnet" -d "$private" -m conntrack --ctstate NEW -j DROP
done
iptables -w -C DOCKER-USER -j "$chain" 2>/dev/null || iptables -w -I DOCKER-USER -j "$chain"

# connections to the server itself never reach DOCKER-USER
iptables -w -C INPUT -s "$subnet" -m conntrack --ctstate NEW -j DROP 2>/dev/null ||
  iptables -w -I INPUT -s "$subnet" -m conntrack --ctstate NEW -j DROP
