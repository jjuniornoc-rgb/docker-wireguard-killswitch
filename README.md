# docker-wireguard-killswitch

> Agent skill & templates to isolate Docker containers behind a WireGuard VPN sidecar with Unbound tunnel-only DNS and an `iptables`/`ip6tables` Kill Switch.

## What It Does

`docker-wireguard-killswitch` guides AI coding agents through building a hardened network-isolation sidecar (`network_mode: "service:vpn"`) that routes **100% of a container's egress traffic (TCP, UDP, ICMP, and DNS)** through an Oracle Cloud or Ubuntu VPS via WireGuard (`wg0`), while keeping the host OS on its normal internet connection.

## Key Features

- **Full Protocol Egress:** Routes TCP, UDP, ICMP, and DNS through `wg0` (no SOCKS5/TCP-only limitations).
- **Zero DNS & IPv6 Leaks:** Runs `unbound` strictly inside the tunnel (`10.66.66.1:53`), strips Docker's `127.0.0.11` / host DNS fallback, and disables IPv6 via sysctls + `ip6tables` `DROP`.
- **Real Kill Switch:** Arms `iptables` (`INPUT`/`FORWARD`/`OUTPUT = DROP`) *before* `wg0` comes up. If the tunnel drops, all container traffic halts immediately without falling back to the host IP.
- **Locked-Down App Container:** Drops `NET_ADMIN` from the application container (keeping it strictly on the `vpn` sidecar) so even `root` inside the app cannot alter firewall rules or tear down `wg0`.
- **Docker / WSL2 & Oracle Cloud Gotchas Pre-Solved:**
  - Patches `wg-quick`'s `src_valid_mark` check for read-only `/proc/sys` inside Docker without `--privileged`.
  - Handles Docker bind-mounted `/etc/resolv.conf` safely without `resolvconf` errors.
  - Respects Oracle Ubuntu `/etc/iptables/rules.v4` by inserting rules *before* `REJECT` (`iptables -I`), persisting with `netfilter-persistent save`, keeping a second SSH session open, and backing up `rules.v4` + the previous compose file for instant rollback.
- **9-Point Verification Suite:** Validates egress IPv4, DNS leak (`whoami.ds.akahelp.net` / `o-o.myaddr.l.google.com`), ICMP + MTU DF (`1380`), raw UDP, IPv6 block, live Kill Switch drop/recovery, `docker compose restart`, VPS handshake/RAM/SSH, and local UI + capability isolation.

## Repository Structure

```text
docker-wireguard-killswitch/
├── SKILL.md                          # Agent instructions & 4-phase workflow
├── README.md                         # Project documentation
├── LICENSE                           # MIT License
└── assets/
    ├── Dockerfile.vpn-wg             # Lightweight Alpine 3.22 WireGuard sidecar
    ├── entrypoint.sh                 # Kill Switch + DNS lock + wg-quick launcher
    ├── healthcheck.sh                # Handshake freshness + egress IP verification
    └── docker-compose.snippet.yml    # Sidecar + hardened app service template
```

## Installation

### Option 1: Skills CLI
```bash
npx skills add jjuniornoc-rgb/docker-wireguard-killswitch
```

### Option 2: Manual Clone
**Antigravity:**
```bash
git clone https://github.com/jjuniornoc-rgb/docker-wireguard-killswitch.git ~/.gemini/config/skills/docker-wireguard-killswitch
```

**Claude Code:**
```bash
git clone https://github.com/jjuniornoc-rgb/docker-wireguard-killswitch.git ~/.claude/skills/docker-wireguard-killswitch
```

## Example Usage

Ask your agent:
- *"Isolate my Kali Docker container behind a WireGuard VPN on my Oracle Ubuntu VPS with a strict Kill Switch and no DNS leaks."*
- *"Migrate this `tun2socks` SSH sidecar to WireGuard with `network_mode: service:vpn` and drop `NET_ADMIN` from the app container."*
- *"Fix `wg-quick: sysctl: error setting key 'net.ipv4.conf.all.src_valid_mark': Read-only file system` in my Docker WireGuard container."*

## License

[MIT](LICENSE)
