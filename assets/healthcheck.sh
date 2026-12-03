#!/bin/sh
set -eu

VPS_IP="${VPS_IP:?VPS_IP is required}"

# 1. Verify wg0 has a recent handshake (< 180s)
HS=$(wg show wg0 latest-handshakes 2>/dev/null | awk 'NR==1 {print $2}')
NOW=$(date +%s)
[ -n "$HS" ] && [ "$HS" -gt 0 ] && [ $((NOW - HS)) -lt 180 ]

# 2. Verify egress IPv4 matches VPS public IP
IP=$(curl -4 -fsS --max-time 5 https://ifconfig.me)
[ "$IP" = "$VPS_IP" ]
