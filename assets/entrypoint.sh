#!/bin/bash
set -euo pipefail

WG_SRC="${WG_CONFIG_PATH:-/run/wg/wg0.conf}"
WG_DST="/etc/wireguard/wg0.conf"
VPS_IP="${VPS_IP:?VPS_IP is required}"
VPS_WG_PORT="${VPS_WG_PORT:-51820}"
WG_DNS="${WG_DNS:-10.66.66.1}"
LOCAL_ALLOWED_PORTS="${LOCAL_ALLOWED_PORTS:-6080}"

if [ ! -f "$WG_SRC" ]; then
  echo "ERROR: WireGuard config not found at $WG_SRC" >&2
  exit 1
fi

DEV=$(ip -4 route show default | awk '/default/ {print $5; exit}')
DOCKER_SUBNET=$(ip -4 route show dev "$DEV" scope link | awk '{print $1; exit}')
if [ -z "$DEV" ] || [ -z "$DOCKER_SUBNET" ]; then
  echo "ERROR: could not detect Docker interface/subnet" >&2
  exit 1
fi
echo "Docker interface: ${DEV} | subnet: ${DOCKER_SUBNET}"

# 1. Arm iptables/ip6tables Kill Switch BEFORE bringing up wg0
iptables -F
iptables -X
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP

iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -i wg0 -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
for port in $LOCAL_ALLOWED_PORTS; do
  iptables -A INPUT -i "$DEV" -s "$DOCKER_SUBNET" -p tcp --dport "$port" -j ACCEPT
done

iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -o wg0 -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -o "$DEV" -d "$VPS_IP" -p udp --dport "$VPS_WG_PORT" -j ACCEPT

if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -F 2>/dev/null || true
  ip6tables -X 2>/dev/null || true
  ip6tables -P INPUT DROP 2>/dev/null || true
  ip6tables -P FORWARD DROP 2>/dev/null || true
  ip6tables -P OUTPUT DROP 2>/dev/null || true
fi
echo "Kill switch armed (INPUT/FORWARD/OUTPUT=DROP, ip6tables=DROP)."

# 2. Stage 0600 runtime config (strip DNS line so wg-quick skips resolvconf on Docker bind-mounted /etc/resolv.conf)
mkdir -p /etc/wireguard
umask 077
grep -vi '^[[:space:]]*DNS[[:space:]]*=' "$WG_SRC" > "$WG_DST"
chmod 600 "$WG_DST"

# 3. Force DNS strictly to tunnel resolver (no Docker 127.0.0.11 or host DNS fallback)
printf 'nameserver %s\n' "$WG_DNS" > /etc/resolv.conf

cleanup() {
  echo "Shutting down wg0..."
  wg-quick down wg0 2>/dev/null || true
  exit 0
}
trap cleanup TERM INT

# 4. Bring up WireGuard
wg-quick up wg0
printf 'nameserver %s\n' "$WG_DNS" > /etc/resolv.conf

echo "WireGuard wg0 is UP:"
wg show wg0

while true; do
  sleep 30 &
  wait $!
done
