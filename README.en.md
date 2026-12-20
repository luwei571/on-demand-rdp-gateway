# on-demand-rdp-gateway

[简体中文](README.md)

A self-hosted, on-demand, NAT-friendly Windows Remote Desktop gateway.

It lets remote devices keep using the built-in Windows Remote Desktop client (`mstsc`) to reach a Windows host at home, while satisfying these constraints:

- No fixed public IP is required at home;
- Port 3389 is never exposed to the public Internet for long periods;
- The remote Windows client (the controller) installs nothing;
- The public entry point is closed by default, opened from a web page when needed, and closed automatically when its TTL expires;
- Every component runs on your own VPS; no third-party remote-desktop cloud is involved.

> The mainline in this repository is the **validated** `VPS + Linux bridge at home + native Windows RDP` architecture.
> The "no-NAS" designs (router running a WireGuard client, native Win7 VPN, and the Win7 lightweight agent) are documented as alternatives in [docs/en/no-nas-options.md](docs/en/no-nas-options.md). **Option C, the Win7 lightweight agent, is implemented**: see [deploy/windows/agent/](deploy/windows/agent/) for the source and installer, and [docs/en/agent-windows.md](docs/en/agent-windows.md) for the full guide.
> **1.2.0 adds the Cloudflare Tunnel edition (upgrade, no VPS)**: Cloudflare Tunnel + Cloudflare Access + an on-demand tunnel connector replace the VPS, Basic Auth, and Nginx. Guide: [docs/en/cloudflare-tunnel.md](docs/en/cloudflare-tunnel.md); implementation: [deploy/cloudflare/](deploy/cloudflare/).
> **1.3.0 adds one-click launch and an on-demand client for the Cloudflare edition**: the switch page enables the path and opens `mstsc` in one click, the `win7rdp:` protocol starts and stops `cloudflared` only while the RDP window is open, Access service tokens support unattended controller calls, and the controller reports its process status. Guide: [docs/en/cloudflare-on-demand-client.md](docs/en/cloudflare-on-demand-client.md); templates: [deploy/cloudflare/windows-client/](deploy/cloudflare/windows-client/).

## What problem does it solve?

Typical home or small-office networks have:

- No static public IP address;
- Carrier-grade NAT (CGNAT), so inbound port forwarding is impossible;
- No desire to leave 3389 open to the Internet;
- No desire to install third-party remote-desktop clients such as Sunlogin or ToDesk on work or home computers.

This project puts the public entry point on a VPS:

1. An always-on Linux device at home keeps an outbound SSH reverse tunnel to the VPS;
2. The VPS listens on a public port only when requested, and forwards traffic into that reversed tunnel;
3. At home, the traffic exits the tunnel on the Linux bridge and `socat` forwards it to the Windows host's `3389` inside the LAN;
4. Windows still serves native RDP, and direct LAN access to `3389` keeps working.

## Features

- **Closed by default**: the public RDP port only listens after you explicitly enable it.
- **Automatic expiry**: the gateway disables itself after 60 minutes by default; you can extend or close it early.
- **Loopback-only relay**: both the VPS tunnel port and the bridge listener bind to `127.0.0.1` only.
- **Single authenticated entry point**: Nginx Basic Auth over HTTPS plus request rate limiting.
- **Browser switch page**: shows status and remaining time, with enable / extend / disable controls.
- **Outbound connection**: the home device dials out to the VPS, so no public IP, DDNS, or router port forwarding is needed.
- **LAN direct access preserved**: Windows `3389` remains reachable directly inside the home LAN.
- **Windows hardening script**: NLA, TLS, encryption level, firewall scoping, account lockout, and more.
- **Win7 lightweight agent (Option C)**: a single-file `rdp-agent.exe` Windows service replaces the home Linux bridge; it dials out to the VPS, embeds the SSH reverse tunnel, reconnects automatically, and needs no VPS-side switch changes.
- **Cloudflare Tunnel edition (1.2.0, no VPS)**: two `cloudflared` tunnels (switch page always on, RDP tunnel on demand), with Cloudflare Access as the login gate; the controller can use `cloudflared access rdp` + `mstsc` (Win7-compatible) or browser-rendered RDP (Win10/11 Pro or similar servers). See [docs/en/cloudflare-tunnel.md](docs/en/cloudflare-tunnel.md).
- **One-click launch and on-demand client (1.3.0)**: the switch page button enables the path and triggers the `win7rdp:` protocol; the controller starts `cloudflared access rdp` only while `mstsc` is running, exits when the window closes, and reports its status; the page shows the controller process PID and uptime. See [docs/en/cloudflare-on-demand-client.md](docs/en/cloudflare-on-demand-client.md).
- **Very low resource usage**: measured bridge footprint is about 4 MB RSS with near-zero idle CPU.

## Architecture

```text
Remote Windows (mstsc)
        │
        │  HTTPS / 33890 (listening only while the switch is ON)
        ▼
┌──────────────────────────────────────────────┐
│ VPS                                          │
│  ├─ Nginx HTTPS + Basic Auth + rate limiting │
│  ├─ rdp-switch.py (switch API / TTL)         │
│  └─ Nginx stream: 33890 → 127.0.0.1:23389    │
└──────────────────┬───────────────────────────┘
                   ▲
                   │ SSH reverse tunnel, initiated by the home device
                   │ binds only to VPS loopback 127.0.0.1:23389
┌──────────────────┴───────────────────────────┐
│ Always-on Linux device at home (bridge role) │
│  ├─ ssh -N -R 127.0.0.1:23389:127.0.0.1:13389│
│  ├─ rdp-tunnel (OpenRC / systemd, auto-respawn)│
│  └─ socat: 127.0.0.1:13389 → Windows:3389    │
└──────────────────┬───────────────────────────┘
                   ▼
        Windows host on the home LAN
        └─ built-in Remote Desktop (3389 / NLA / TLS)
```

Default port map:

| Location | Port | Purpose |
|---|---:|---|
| VPS public | `33890` | Remote `mstsc` entry; listens only while the switch is ON |
| VPS loopback | `23389` | SSH reverse-tunnel remote listener |
| VPS loopback | `9393` | Switch API; local only |
| Linux bridge loopback | `13389` | `socat` listener |
| Windows host | `3389` | Built-in RDP |

## Quick start

1. **VPS**: follow [docs/en/vps-setup.md](docs/en/vps-setup.md) to configure HTTPS, Basic Auth, the Nginx `stream` block, the `rdp-switch` service, and the web pages.
2. **Home Linux bridge**: follow [docs/en/bridge-linux.md](docs/en/bridge-linux.md) to create a restricted SSH user, deploy the key, and run the reverse tunnel plus `socat`.
3. **Windows**: follow [docs/en/windows-rdp-hardening.md](docs/en/windows-rdp-hardening.md) to enable RDP and harden it.
4. **Verification**: walk through [docs/en/verification.md](docs/en/verification.md).
5. From a remote machine, use `mstsc` to connect to `VPS_PUBLIC_IP:33890` after enabling the switch page.
6. **No Linux bridge at home?** Build and install the single-file [docs/en/agent-windows.md](docs/en/agent-windows.md) agent; the VPS switch configuration stays unchanged.
7. **No VPS?** Use the Cloudflare Tunnel edition and deploy `deploy/cloudflare/` as described in [docs/en/cloudflare-tunnel.md](docs/en/cloudflare-tunnel.md); no public IP, port forwarding, or VPS is needed.
8. **Want one-click desktop launch on the Cloudflare edition?** Follow [docs/en/cloudflare-on-demand-client.md](docs/en/cloudflare-on-demand-client.md) to set `AGENT_TOKEN`, the Access service token, and the controller files in `deploy/cloudflare/windows-client/`; no startup item is required on the controller.

## Repository layout

```text
on-demand-rdp-gateway/
├─ README.md
├─ README.en.md
├─ CHANGELOG.md
├─ LICENSE
├─ .env.example
├─ .gitignore
├─ docs/
│  ├─ *.md              # Chinese docs
│  └─ en/
│     └─ *.md           # English docs
├─ deploy/
│  ├─ vps/
│  │  ├─ rdp-switch.py
│  │  ├─ rdp-switch.service
│  │  ├─ install.sh
│  │  ├─ nginx-rdp-site.conf.example
│  │  ├─ nginx-rdp-stream.conf.example
│  │  └─ web/
│  │     ├─ index.html
│  │     └─ rdp-switch.html
│  ├─ bridge-linux/
│  │  ├─ rdp-tunnel.openrc
│  │  ├─ rdp-tunnel.service
│  │  ├─ rdp-proxy.start
│  │  └─ rdp-proxy.stop
│  ├─ cloudflare/          # Cloudflare Tunnel edition (no VPS)
│  │  ├─ rdp-switch-cf.py
│  │  ├─ config.env.example
│  │  ├─ install-cloudflare.sh
│  │  ├─ cloudflared-switch.yml.example
│  │  ├─ cloudflared-rdp.yml.example
│  │  ├─ cloudflared-rdp-browser.yml.example
│  │  ├─ cloudflared-switch.service / .openrc
│  │  ├─ cloudflared-rdp.service / .openrc
│  │  ├─ rdp-switch-cf.service / .openrc
│  │  ├─ web/rdp-switch.html
│  │  └─ windows-client/   # 1.3.0 on-demand controller templates
│  │     ├─ agent-config.example.json
│  │     ├─ cloudflared-rdp.cmd.example
│  │     ├─ open-win7-rdp.ps1
│  │     └─ register-protocol.ps1
│  └─ windows/
│     ├─ harden-rdp.ps1
│     └─ agent/
│        ├─ main.go
│        ├─ go.mod
│        ├─ go.sum
│        ├─ config.example.json
│        └─ install-agent.ps1
├─ scripts/
│  └─ check-gateway.sh
└─ .github/workflows/
   └─ build-rdp-agent.yml
```

## No-NAS alternatives

If you do not want another always-on Linux box at home, [docs/en/no-nas-options.md](docs/en/no-nas-options.md) compares three alternatives:

1. **Router running a WireGuard client**: draft documentation; zero install on both Windows sides.
2. **Native Win7 L2TP/IPsec or SSTP VPN**: draft documentation; zero install on Windows, but requires one-time OS configuration and is less reliable.
3. **Win7 lightweight agent (implemented)**: one `rdp-agent.exe` + JSON config + restricted SSH key, registered as a Windows service; no router-model dependency and no new VPS daemon. See [docs/en/agent-windows.md](docs/en/agent-windows.md).

Runnable code currently covers the mainline architecture and Option C; `rdp-switch.py` also supports `UPSTREAM_HOST` / `TUNNEL_PORT` for non-loopback upstreams such as WireGuard. Full install scripts for Options A and B are not included.

## Security notes

- Never commit real IPs, domains, usernames, passwords, SSH private keys, `htpasswd` files, Cloudflare tokens, etc.
- Never expose Windows `3389` directly to the Internet for long periods.
- Serve the switch page over HTTPS only, and use a strong random Basic Auth password.
- See [docs/en/security.md](docs/en/security.md) for the threat model and hardening checklist.

## License

[MIT](LICENSE)