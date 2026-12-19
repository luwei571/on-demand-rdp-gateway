# Roadmap

[简体中文](../roadmap.md)

## 1.2.0 (current)

- Cloudflare Tunnel edition (upgrade, no VPS): `deploy/cloudflare/`;
- Two `cloudflared` tunnels: switch page always on, RDP tunnel connector on demand;
- `rdp-switch-cf.py` (systemd / OpenRC / command connector managers), systemd and OpenRC service templates, switch page, `install-cloudflare.sh`;
- `docs/en/cloudflare-tunnel.md` covering Mode A (`cloudflared access rdp` + `mstsc`, Win7-compatible) and Mode B (browser-rendered RDP).

## 1.1.0

- Option C: Win7 lightweight agent implementation (`deploy/windows/agent/`);
- Single-file Go Windows service: SSH reverse tunnel, keepalive, exponential-backoff reconnect, `-keygen`, `-fetch-hostkey`;
- `install-agent.ps1` install/uninstall script (PowerShell 2.0 compatible);
- GitHub Actions builds `rdp-agent-windows-amd64.exe` with Go 1.20.14;
- Documentation `docs/agent-windows.md` with verification and troubleshooting.

## 1.0.0

- Mainline: VPS + home Linux bridge + built-in Windows RDP;
- VPS: HTTPS status page, Basic Auth, rate limiting, on-demand switch, TTL auto-close, `/health`;
- Linux bridge: OpenRC / systemd templates, SSH reverse tunnel + `socat`;
- Windows: hardening script for NLA + TLS, account policy, firewall scoping;
- Documentation: architecture, deployment, verification, security, FAQ, field notes, no-NAS alternatives.

## Possible next steps

### No-NAS options

- Option A: provide example configs and check scripts for a WireGuard server / home router peer;
- Option B: document Win7 L2TP/IPsec auto-dial caveats; not recommended by default;
- Option C: optional published binaries, code signing, auto-update, and multi-host profile support.

### Multi-host support

- Configure multiple upstreams with independent switches and TTLs;
- Show multiple host status cards on the page;
- Extend `rdp-switch.py` state model while staying backward compatible with single-host config.

### Security hardening

- Optional TOTP second factor;
- Optional login-failure audit and alerts (email/webhook);
- Immediately clear established stream connections when disabling (for example restart Nginx workers or use nftables rules);
- Optional source IP allowlist / Cloudflare Access integration notes.

### Operations experience

- systemd timer or periodic health checks;
- Log rotation examples;
- One-step installer that automates certificate issuance and Nginx configuration further;
- Containerized VPS side (switch page + Nginx only, preserving the existing security boundary).

### Testing

- Shell / Python static checks;
- Run the VPS install script on a clean VM;
- Sanitization check: CI verifies real IPs/domains/key formats never enter the repository.
