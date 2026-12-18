# No-NAS alternatives

[简体中文](../no-nas-options.md)

> **Status**: This document treats "no NAS" designs as alternatives to the mainline architecture. The mainline (VPS + home Linux bridge + Windows RDP) ships with deployment scripts and field-test records; Option C (Win7 lightweight agent) ships a buildable implementation (see [agent-windows.md](agent-windows.md)); Options A and B are still configuration drafts and have not been validated in a real environment.

If you want to remove the "home Linux bridge / NAS" when publishing or reusing this design, the root problem is this: home broadband sits behind NAT or CGNAT and has no inbound entry the VPS can dial. Therefore **at least one always-on device at home must initiate an outbound connection to the VPS**. A "pure VPS" design with no home-side participant does not work behind NAT.

Only three classes of devices can take over the Linux bridge role.

## Comparison

| Option | Who dials out from home | Controlling Windows | Controlled Windows | Router requirement | Reliability | Repository status |
|---|---|---|---|---|---|---|
| **A. Router as WireGuard client** | Home router | Zero install (browser + `mstsc`) | Zero install (built-in RDP) | Supports WireGuard client and forwarding/NAT | High | Documentation draft |
| **B. Native Win7 VPN to VPS** | Controlled Win7 | Zero install | Zero install (built-in VPN + RDP) | Any ordinary NAT | Medium-low | Documentation draft |
| **C. Win7 lightweight agent** | Service on the controlled Win7 | Zero install | One lightweight service | Any ordinary NAT | High | **Implemented** (`deploy/windows/agent/`) |

If the goal is "drop the NAS while **neither Windows machine installs anything**", prefer **Option A: router as WireGuard client**. If the router does not support WireGuard, consider Option B or C.

---

## Option A: Router as WireGuard client (recommended)

### Topology

```text
[Remote Win11]
  browser / mstsc -> VPS:443 / VPS:33890 (only while the switch is ON)
        |
[VPS]
  Nginx HTTPS + rdp-switch.py
  WireGuard server: UDP 51820, wg0 = 10.8.0.1/24
  stream: 33890 -> 192.168.1.20:3389 (via wg0)
        ^
        | Router acts as WireGuard client and dials out (UDP 51820, PersistentKeepalive)
[Home router]
  wg0 = 10.8.0.2/24
  Allows WireGuard to reach LAN 192.168.1.0/24 (forwarding + firewall allow)
        |
[Win7 at home]
  RDP 3389, allowed only from LAN / router-NAT source addresses
```

Highlights:

- No NAS or Linux host is needed at home; the router itself is the bridge;
- Neither Win11 nor Win7 installs extra software;
- The public entry is still opened and closed on demand by `rdp-switch.py`;
- Direct LAN access to `192.168.1.20:3389` is unchanged;
- The router must stay online and support a WireGuard client (OpenWrt, iKuai, RouterOS, ASUS/Merlin, and some enterprise routers).

### VPS-side WireGuard example

Install WireGuard (Debian/Ubuntu): `sudo apt install -y wireguard`.

`/etc/wireguard/wg0.conf`:

```ini
[Interface]
Address = 10.8.0.1/24
ListenPort = 51820
PrivateKey = <VPS_PRIVATE_KEY>
# If ufw is enabled on the VPS, allow UDP 51820

[Peer]
# Home router
PublicKey = <ROUTER_PUBLIC_KEY>
AllowedIPs = 192.168.1.0/24
```

```bash
sudo sysctl -w net.ipv4.ip_forward=1
sudo systemctl enable --now wg-quick@wg0
sudo wg show
```

Once the router connects as a peer, the VPS should be able to ping `192.168.1.20`, and `AllowedIPs` adds a route for `192.168.1.0/24` via `wg0`.

### Home-router-side WireGuard example

```ini
[Interface]
PrivateKey = <ROUTER_PRIVATE_KEY>
Address = 10.8.0.2/24

[Peer]
PublicKey = <VPS_PUBLIC_KEY>
Endpoint = 203.0.113.10:51820
AllowedIPs = 10.8.0.0/24
PersistentKeepalive = 25
```

The router also needs:

1. Forwarding allowed from the WireGuard interface to the LAN (firewall Forward chain: allow `wg0 -> lan`);
2. One of the following:
   - SNAT/MASQUERADE on the router for `wg0 -> lan`, so Win7 still sees the router's LAN IP as the source;
   - Or no SNAT, with an extra Win7 firewall rule allowing the VPS WireGuard address `10.8.0.1` (or the whole `10.8.0.0/24`) to reach TCP 3389.

### VPS switch configuration

The mainline `rdp-switch.py` already supports `UPSTREAM_HOST`. Without a reverse SSH tunnel, configure `/etc/rdp-gateway/config.env` like this:

```ini
UPSTREAM_HOST=192.168.1.20
TUNNEL_PORT=3389
PUBLIC_HOST=203.0.113.10
PUBLIC_PORT=33890
```

With the switch enabled, Nginx `stream` listens on public `33890` and forwards to `192.168.1.20:3389`. Disabling, TTL auto-close, Basic Auth, rate limiting, and `/health` all behave as before.

Notes:

- Make sure Nginx on the VPS reaches `192.168.1.20` through `wg0` (`AllowedIPs` installs the route automatically);
- The cloud security group must allow VPS `UDP 51820`, but **never** expose WireGuard without keys;
- Limit the home router firewall to the required `wg0 -> 192.168.1.20:3389` traffic; do not expose the entire LAN;
- Keep the Win7 firewall scoped to LAN/VPN subnets; the hardening script accepts `-AllowedLanCidr 192.168.1.0/24 -AllowedVpnCidr 10.8.0.0/24`.

---

## Option B: Native Win7 VPN to the VPS

### Idea

Let the controlled Win7 host use its built-in VPN client (L2TP/IPsec or SSTP) to dial the VPS. The VPS gets a VPN-internal address that can reach Win7 (for example `10.9.0.2`), and Nginx `stream` forwards directly to `10.9.0.2:3389`.

- Controlling Win11 installs nothing: browser + `mstsc`;
- Controlled Win7 installs no extra software: built-in VPN + built-in RDP;
- The home router only needs to allow outbound VPN traffic; no WireGuard or port forwarding required.

### Draft configuration

1. Install an L2TP/IPsec server on the VPS (for example strongSwan + xl2tpd) and assign Win7 `10.9.0.2`;
2. On Win7 create a "Connect to a workplace / my workplace" L2TP/IPsec connection, with the VPS public IP as server and a strong pre-shared key or certificate (**never use PPTP**, which is insecure);
3. Configure automatic dialing on Win7 (logon script or scheduled task `rasdial <connection name>`) and allow reconnect on disconnect;
4. VPS `/etc/rdp-gateway/config.env`:

   ```ini
   UPSTREAM_HOST=10.9.0.2
   TUNNEL_PORT=3389
   ```

5. Allow TCP 3389 on the Win7 firewall from the VPS VPN address/subnet, or allow it on the VPN adapter profile.

### Limitations and risks

- Win7's VPN client is less reliable than a Linux bridge: after sleep, reboot, or network changes it may not redial automatically, and it usually needs a logged-in Win7 session;
- L2TP/IPsec involves certificates/PSK and NAT-T (UDP 500/4500), making troubleshooting harder than WireGuard;
- SSTP uses TCP 443 and conflicts with Nginx HTTPS on the VPS unless you separate IPs or adjust Nginx;
- While the VPN is up, Win7 routes/DNS may change; restrict the default route so existing Win7 services are not affected;
- Not recommended by default; consider it only when the router lacks WireGuard and an Agent is strictly forbidden.

---

## Option C: Win7 lightweight agent (implemented)

### Idea

Install a single-file Windows service `rdp-agent.exe` on Win7. It opens an outbound SSH connection to the VPS and requests, via OpenSSH `tcpip-forward`, that the VPS listen on `127.0.0.1:23389`; built-in forwarding then relays every incoming connection to local `127.0.0.1:3389`. After that, the VPS switch, Nginx, Basic Auth, and TTL logic are identical to the mainline.

- Controlling Win11 installs nothing;
- No router requirement;
- Controlled side needs one single-file service, with no Go/Python/.NET runtime;
- Uses the same restricted SSH user and `permitlisten` key as the Linux bridge;
- Opens no new listening port on Win7; well suited as a general-purpose release.

### Implemented files

| File | Purpose |
|---|---|
| `deploy/windows/agent/main.go` | Single-file Go source: Windows service, SSH reverse tunnel, keepalive, exponential-backoff reconnect, `-keygen`, `-fetch-hostkey` |
| `deploy/windows/agent/go.mod` / `go.sum` | Pinned dependencies (`golang.org/x/crypto`, `golang.org/x/sys`) |
| `deploy/windows/agent/config.example.json` | Agent configuration template |
| `deploy/windows/agent/install-agent.ps1` | Install/uninstall the `RdpAgent` service, write config, tighten directory ACL (PowerShell 2.0 compatible) |
| `.github/workflows/build-rdp-agent.yml` | GitHub Actions: Go 1.20.14 runs `go vet` and builds `rdp-agent-windows-amd64.exe` |

For building, key generation, host-key verification, service installation, verification, and troubleshooting, see **[agent-windows.md](agent-windows.md)**.

### Relationship to the mainline

- No new daemon on the VPS; reuse `rdp-switch.py` defaults `UPSTREAM_HOST=127.0.0.1` / `TUNNEL_PORT=23389`;
- When installing the Agent, stop the original Linux bridge's `rdp-tunnel` (the same VPS loopback port cannot be occupied by two tunnels), or give the Agent a different `remote_bind_port` and update the VPS config;
- The controlling Win11 still uses the browser switch page + `mstsc`; no Agent is installed there.

---

## Conclusion

- **For documentation purposes, to show "removing the NAS"**: present Option A as the recommended alternative, with B/C as backups;
- **Fewest devices and highest reliability**: Option A (router WireGuard);
- **No Linux device at home, no router changes, and acceptable to install one single-file service on the controlled Win7**: Option C (`rdp-agent.exe`, implemented, see [agent-windows.md](agent-windows.md));
- **Most universal and router-model independent**: Option C (Win7 lightweight agent);
- **No home-side changes at all, VPS-only**: impossible behind NAT/CGNAT unless there is already a reachable network path between the VPS and Win7 (for example existing Tailscale/Headscale, existing public port forwarding, or an existing VPN).
