#!/usr/bin/env bash
# Makes the Ghostunnel gateway the only way from the network to CloudCore: drops TCP to CloudCore's own
# ports (10000, 10002-10004, IPv4 and IPv6) unless it comes from this host or its containers.
# A node that has to connect directly (such as the lab VM win11-edge: add "virbr0" to the list below)
# would get around the TPM check.
# It has to sit on the host: inside minikube, IPv6 clients arrive through docker-proxy and look local.
#   ke-port-guard.sh on | off | -s
# Container with its own nftables table (inet ke_guard); no other rule of the host is touched, "off"
# removes the table. The rules stay when the container dies and come back with it after a reboot.
set -euo pipefail
IMG=ke-port-guard:1
nft() { docker run --rm --network host --cap-add NET_ADMIN --entrypoint nft $IMG "$@"; }
case "${1:-}" in
on)
  docker build -q -t $IMG - >/dev/null <<'D'
FROM alpine:3.22
RUN apk add --no-cache nftables && printf '%s\n' \
 'table inet ke_guard' \
 'delete table inet ke_guard' \
 'table inet ke_guard {' \
 '  chain pre {' \
 '    type filter hook prerouting priority mangle; policy accept;' \
 '    iifname { "lo", "docker0", "br-*" } accept' \
 '    tcp dport { 10000, 10002, 10003, 10004 } counter drop' \
 '  }' \
 '}' > /guard.nft
ENTRYPOINT ["sh", "-c", "nft -f /guard.nft && exec sleep infinity"]
D
  docker rm -f ke-port-guard >/dev/null 2>&1 || true
  docker run -d --init --name ke-port-guard --restart unless-stopped --network host --cap-add NET_ADMIN $IMG >/dev/null
  sleep 1; nft list table inet ke_guard ;;
off) docker rm -f ke-port-guard >/dev/null 2>&1 || true; nft delete table inet ke_guard; echo "guard removed" ;;
-s) nft list table inet ke_guard ;;
*) echo "usage: ke-port-guard.sh on|off|-s"; exit 2 ;;
esac
