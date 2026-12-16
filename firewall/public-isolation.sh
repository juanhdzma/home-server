#!/usr/bin/env bash
# Stops containers on public_network from opening connections to private addresses.
set -euo pipefail

subnet=$(docker network inspect public_network -f '{{(index .IPAM.Config 0).Subnet}}')
chain=PUBLIC-ISOLATION

iptables -N "$chain" 2>/dev/null || iptables -F "$chain"
iptables -A "$chain" -s "$subnet" -d "$subnet" -j RETURN
for private in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do
  iptables -A "$chain" -s "$subnet" -d "$private" -m conntrack --ctstate NEW -j DROP
done
iptables -C DOCKER-USER -j "$chain" 2>/dev/null || iptables -I DOCKER-USER -j "$chain"

# connections to the server itself never reach DOCKER-USER
iptables -C INPUT -s "$subnet" -m conntrack --ctstate NEW -j DROP 2>/dev/null ||
  iptables -I INPUT -s "$subnet" -m conntrack --ctstate NEW -j DROP
