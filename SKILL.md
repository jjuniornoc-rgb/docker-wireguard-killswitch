---
name: docker-wireguard-killswitch
description: Isolate Docker containers (Kali Linux, pentest labs, headless browsers, scrapers, or dev tools) behind a dedicated WireGuard VPN sidecar (`network_mode: "service:vpn"`) routed through an Oracle Cloud or Ubuntu VPS with Unbound tunnel-only DNS, strict iptables/ip6tables Kill Switch, IPv6 disabled, and rollback safety. Use this skill whenever the user asks to isolate a Docker container's network via a VPS, route all container TCP/UDP/ICMP/DNS traffic through WireGuard, migrate from an SSH/SOCKS5 (`tun2socks`) tunnel to WireGuard, prevent DNS/IPv6 leaks, lock down `NET_ADMIN` on the app container, or troubleshoot `wg-quick` `src_valid_mark` / `/etc/resolv.conf` errors inside Docker or WSL2.
---

# Docker WireGuard Sidecar with Real Kill Switch

Route 100% of a Docker container's traffic (TCP, UDP, ICMP, and DNS) through a VPS using a dedicated WireGuard sidecar container (`network_mode: "service:vpn"`) while keeping the host OS on its normal internet connection.

## Non-Negotiable Safety Rules

1. **Never lose SSH access.** Keep a persistent SSH session open in the background (`ssh -N`) before touching firewall rules, and test a **fresh** SSH connection immediately after every `iptables` edit. Never reboot the VPS unless the user explicitly asks.
2. **Never modify kernel packages, GRUB, `crashkernel`, or `sshd_config`.**
3. **Respect Oracle Cloud Ubuntu `iptables`.** Oracle Ubuntu images ship `/etc/iptables/rules.v4` with a trailing `REJECT` on `INPUT` and `FORWARD`. Never flush chains and never enable `ufw` (which conflicts and can lock you out). Back up `/etc/iptables/rules.v4` first, insert rules *before* `REJECT` (`iptables -I`), and persist with `netfilter-persistent save`.
4. **Never leak secrets.** Never print, log, or bake SSH keys or WireGuard private keys into Docker images or command output. Generate keys under `umask 077`, restrict local config ACLs, and `shred -u` temporary staging files on the VPS.
5. **Preserve existing data & rollback path.** Never delete data volumes (e.g., `kali_home`, `./workspace`), and keep a backup of the previous `docker-compose.yml` until the WireGuard stack passes all 9 validation checks.

---

## Phase 0 — Read-Only Discovery

Before making changes:
1. Inspect the local project's `docker-compose.yml`, volumes, published ports, `.dockerignore`, and helper scripts.
2. Check whether `oci` CLI is installed locally (for cloud Security List updates in Phase 2).
3. Test native WireGuard kernel support inside Docker (especially on Windows Docker Desktop / WSL2):
   ```sh
   docker run --rm --cap-add NET_ADMIN alpine:3.22 sh -c \
     "apk add -q iproute2 && ip link add dev wgcheck0 type wireguard && ip link del wgcheck0 && echo KERNEL_WG_SUPPORTED"
   ```
   If unsupported, use `wireguard-go` (userspace) in the sidecar and inform the user.
4. On the VPS, inspect the outbound interface (`ip route show default`), existing `iptables` (`INPUT`, `FORWARD`, `nat`), `/etc/iptables/rules.v4`, and `netfilter-persistent`.

---

## Phase 1 — VPS Setup (WireGuard + Unbound + Oracle-Safe iptables)

1. **Back up firewall rules:**
   ```sh
   sudo cp -a /etc/iptables/rules.v4 /etc/iptables/rules.v4.bak-pre-wg
   ```
2. **Install packages minimally:**
   ```sh
   sudo apt-get update && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
     wireguard-tools unbound dns-root-data
   ```
3. **Generate server & client keys with `umask 077`:**
   - Save `/etc/wireguard/server.key` and `server.pub`.
   - Create `/etc/wireguard/wg0.conf` (`Address = 10.66.66.1/24`, `ListenPort = 51820`) with peer `10.66.66.2/32`.
   - Stage the client `wg0.conf` (`Address = 10.66.66.2/32`, `DNS = 10.66.66.1`, `MTU = 1380`, `Endpoint = <VPS_IP>:51820`, `AllowedIPs = 0.0.0.0/0`, `PersistentKeepalive = 25`) in a `0700` temp directory owned by `<VPS_USER>` (`install -d -m 700 -o <VPS_USER> -g <VPS_USER>`) so `scp` as `<VPS_USER>` succeeds without exposing permissions.
   - Transfer via `scp` to `<PROJECT_DIR>/secrets/wg0.conf`, restrict local ACL (`icacls "<PROJECT_DIR>\secrets\wg0.conf" /inheritance:r /grant:r "${env:USERNAME}:F"` on Windows or `chmod 600` on Linux/macOS), then `shred -u` and `rmdir` the temp staging folder on the VPS.
4. **Enable IPv4 forwarding only** in `/etc/sysctl.d/99-wireguard.conf`:
   ```ini
   net.ipv4.ip_forward = 1
   net.ipv6.conf.all.forwarding = 0
   ```
   Apply with `sudo sysctl --system`.
5. **Enable and start `wg-quick@wg0`:** `sudo systemctl enable --now wg-quick@wg0`.
6. **Configure Unbound strictly inside the tunnel** (`/etc/unbound/unbound.conf.d/wireguard.conf`):
   - Bind `interface: 10.66.66.1`, `port: 53`, `access-control: 10.66.66.0/24 allow`, `access-control: 0.0.0.0/0 refuse`, `do-ip6: no`. Use modest cache sizes (`msg-cache-size: 8m`, `rrset-cache-size: 16m`) on 1 GB RAM instances.
   - Add systemd drop-in `/etc/systemd/system/unbound.service.d/after-wg0.conf` with `After=wg-quick@wg0.service` and `Wants=wg-quick@wg0.service` so Unbound never races `wg0` at boot.
   - Validate with `sudo unbound-checkconf` and `sudo systemctl enable --now unbound`.
7. **Insert `iptables` rules BEFORE `REJECT` (`<OUT_IF>` from `ip route`) and persist:**
   - `INPUT`: `-I INPUT 1` for `wg0` `10.66.66.0/24 -> 10.66.66.1` TCP/UDP `53` and UDP `51820`.
   - `FORWARD`: `-I FORWARD 1` for `-i wg0 -o <OUT_IF> -s 10.66.66.0/24 -j ACCEPT` and `-I FORWARD 2` for `-i <OUT_IF> -o wg0 -d 10.66.66.0/24 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT`.
   - `nat POSTROUTING`: `-s 10.66.66.0/24 -o <OUT_IF> -j MASQUERADE`.
   - Run `sudo netfilter-persistent save` and immediately test a fresh SSH connection.

---

## Phase 2 — Cloud Firewall Gate (Oracle Security List)

WireGuard requires **UDP port 51820** open in the cloud firewall (Security List / NSG / Firewall).
- If `oci` CLI is not configured, **STOP** and instruct the user to add a Stateful Ingress rule on the subnet's Security List (`Source CIDR: 0.0.0.0/0`, `IP Protocol: UDP`, `Destination Port: 51820`). Wait for confirmation before cutting over local containers.

---

## Phase 3 — Local VPN Sidecar + App Container Hardening

Use the bundled templates in `assets/` (`Dockerfile.vpn-wg`, `entrypoint.sh`, `healthcheck.sh`, `docker-compose.snippet.yml`).

### Four Critical Docker Pitfalls Already Solved in `assets/`

1. **`wg-quick` `src_valid_mark` on read-only `/proc/sys`:** Even when `docker-compose.yml` sets `net.ipv4.conf.all.src_valid_mark=1` via `sysctls:`, `/proc/sys` is mounted read-only without `--privileged`, causing `wg-quick` to fail on `sysctl -q net.ipv4.conf.all.src_valid_mark=1`. `assets/Dockerfile.vpn-wg` patches `/usr/bin/wg-quick` in a `set -e`-safe block (`{ [[ $(sysctl -n net.ipv4.conf.all.src_valid_mark) == 1 ]] || cmd ...; }`).
2. **Arm Kill Switch BEFORE `wg0`:** `assets/entrypoint.sh` sets `INPUT/FORWARD/OUTPUT` to `DROP` and `ip6tables` to `DROP` *before* calling `wg-quick up wg0`, allowing only `lo`, `wg0`, `ESTABLISHED,RELATED`, outbound UDP `51820` to `<VPS_IP>`, and inbound local UI ports (e.g., `6080`) strictly from the Docker bridge subnet.
3. **Avoid Docker bind-mounted `/etc/resolv.conf` failures & DNS fallback:** `wg-quick`'s `resolvconf` fails inside Docker on `/etc/resolv.conf` (`Device or resource busy`). `assets/entrypoint.sh` strips `DNS =` from the runtime `/etc/wireguard/wg0.conf` copy (keeping the mounted `:ro` file untouched) and overwrites `/etc/resolv.conf` in-place with `nameserver 10.66.66.1` so there is zero fallback to Docker `127.0.0.11` or host DNS.
4. **Drop `NET_ADMIN` from the app container:** Keep `NET_ADMIN` *only* on the `vpn` sidecar, never on the app container. Sharing `network_mode: "service:vpn"` with `NET_ADMIN` on the app container would let `root` inside the app alter `iptables` or bring down `wg0`.

### Cutover & Rollback Protection

- Back up the old `docker-compose.yml` (e.g., `docker-compose.backup.yml`).
- Add `secrets/`, `wg*.conf`, and `*.key` to both `.gitignore` and `.dockerignore` (avoid a blanket `*.conf` in `.dockerignore` if the app build needs files like `supervisord.conf`).
- Bring down the old compose stack before `docker compose build vpn && docker compose up -d --no-build` so published localhost ports (e.g. `127.0.0.1:6080`) do not collide.

---

## Phase 4 — Mandatory 9-Point Verification

Run these checks after starting the stack (never report a test as passed unless observed):

1. **IPv4 egress:** `docker exec <app> curl -4 -fsS --max-time 8 https://ifconfig.me` → `<VPS_IP>`.
2. **DNS & DNS leak:** `cat /etc/resolv.conf` shows only `nameserver 10.66.66.1`; query `whoami.ds.akahelp.net` TXT or `o-o.myaddr.l.google.com` TXT via `10.66.66.1` (use `dig` or a short `python3` UDP socket if `dig` is missing) → `<VPS_IP>`.
3. **ICMP & MTU:** `ping -c 3 1.1.1.1` and `ping -c 3 -M do -s 1352 1.1.1.1` (verifies MTU 1380 without fragmentation; use `nmap -sn -PE` + `python3` raw ICMP `IP_PMTUDISC_DO` as `-u 0` fallback if `ping` is missing).
4. **Real UDP:** Query `@1.1.1.1 example.com` over UDP.
5. **IPv6 blocked:** `docker exec <app> curl -6 --max-time 5 https://ifconfig.me` must fail.
6. **Live Kill Switch:** Run `docker exec <vpn> wg-quick down wg0` → verify **both** hostname (`https://ifconfig.me`) and raw IP (`https://1.1.1.1`) fail/timeout inside `<app>` → run `wg-quick up wg0` and re-assert `nameserver 10.66.66.1` in `/etc/resolv.conf` → confirm egress returns `<VPS_IP>`.
7. **Restart resilience:** `docker compose restart` → wait for `healthy` → confirm `<VPS_IP>` and `nameserver 10.66.66.1`.
8. **VPS state:** New SSH connection succeeds; `sudo wg show` shows recent handshake; `free -h` confirms healthy RAM/swap.
9. **Local UI & `NET_ADMIN` isolation:** Local UI (`http://127.0.0.1:6080/vnc.html`) returns `200`, `CapAdd` on `<app>` excludes `NET_ADMIN`, and attempting an interface/socket change as `root` inside `<app>` fails with `Operation not permitted`.

---

## Rollback & Extra Peers

- **Rollback:** `docker compose down && docker compose -f docker-compose.backup.yml up -d`.
- **Extra peer (e.g., phone `10.66.66.3/32`):** Generate keypair with `umask 077` on the VPS, append `[Peer]` to `/etc/wireguard/wg0.conf`, reload live without dropping active tunnels via `wg syncconf wg0 <(wg-quick strip wg0)`, and write the client config (`DNS = 10.66.66.1`, `MTU = 1380`).
