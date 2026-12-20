# Changelog

## [1.3.0] - 2026-12-20

### Added

- One-click launch on the Cloudflare switch page: green **Enable and open Win7 desktop** button enables the 60-minute path, waits for `connector=true`, then opens the `win7rdp:` protocol; the button changes to **Open Win7 desktop** once the path is enabled.
- `GET /win7.rdp` endpoint that generates a `.rdp` file for `localhost:<LOCAL_ACCESS_PORT>`, plus a **Download Win7.rdp** fallback link on the page.
- Optional Windows controller on-demand client under `deploy/cloudflare/windows-client/`: `open-win7-rdp.ps1` (starts `cloudflared access rdp` only when needed, launches `mstsc`, sends heartbeats, stops `cloudflared` when `mstsc` exits), `register-protocol.ps1` (registers the per-user `win7rdp:` URL protocol), `cloudflared-rdp.cmd.example`, and `agent-config.example.json`.
- Cloudflare Access Service Auth support for unattended controller access to both the RDP hostname and the switch-page application.
- Controller process status reporting: `POST /api/agent-status` with `X-Agent-Token` (configured via `AGENT_TOKEN` in `config.env`) and Cloudflare Access service-token headers; status is stored in `agent.json` and exposed as `agent` in `GET /api/status` with 120-second staleness detection.
- Switch page **Win11 cloudflared process** row showing not running or running with PID and uptime, refreshed every 5 seconds.
- Documentation `docs/cloudflare-on-demand-client.md` and `docs/en/cloudflare-on-demand-client.md` covering architecture, service token setup, controller deployment, API reference, verification, troubleshooting, and security.

### Changed

- The controller no longer needs a Startup shortcut or a resident `cloudflared access rdp` process; `cloudflared` runs only while the remote desktop window is open.
- `deploy/cloudflare/config.env.example` adds the `AGENT_TOKEN` setting.

### Notes

- All new templates use placeholders only; real domains, tokens, `AGENT_TOKEN`, and LAN addresses must stay out of Git.

## [1.2.0] - 2026-12-20

### Added

- Cloudflare Tunnel edition (upgrade, no VPS): `deploy/cloudflare/` with `cloudflared` tunnel config examples, `rdp-switch-cf.py`, systemd and OpenRC service templates, switch web page, and `install-cloudflare.sh`.
- Two-tunnel on-demand model: an always-on tunnel publishes the Access-protected switch page; the RDP tunnel connector (`cloudflared-rdp`) is started/stopped by the switch service and keeps a default-closed, TTL auto-close behavior.
- Cloudflare Access guide for both modes: Mode A (`cloudflared access rdp` + `mstsc`, Windows 7 compatible) and Mode B (browser-rendered RDP via Access for Infrastructure; Cloudflare's official compatibility list excludes Windows 7).
- Documentation `docs/cloudflare-tunnel.md` and `docs/en/cloudflare-tunnel.md` covering architecture, setup, verification, security, limits, and troubleshooting.
- README (Chinese and English): Cloudflare Tunnel edition summary, quick-start step, features bullet, and repository layout.

### Notes

- `.gitignore` now excludes Cloudflare tunnel credentials (`switch.json`, `rdp.json`, `cert.pem`).

## [1.1.1] - 2026-12-18

### Added

- English documentation: `README.en.md` and full `docs/en/` set (architecture, VPS setup, Linux bridge, Windows hardening, no-NAS options, agent, verification, security, case study, FAQ, roadmap).
- Language switcher links between Chinese and English README; English docs link back to their Chinese counterparts.

## [1.1.0] - 2026-12-18

### Added

- 实现方案 C：Win7 轻量 Agent（`deploy/windows/agent/`）。
- `rdp-agent.exe` 单文件 Windows 服务：出站 SSH 反向隧道（OpenSSH `tcpip-forward`）、keepalive、指数退避重连、并发连接上限。
- CLI 工具模式：`-keygen` 生成受限 `authorized_keys` 行；`-fetch-hostkey` 获取并写入 `known_hosts`；`-console` 前台测试。
- `install-agent.ps1`：安装/卸载 `RdpAgent` 服务、生成配置、配置失败自动重启并收紧数据目录 ACL。
- GitHub Actions 工作流 `.github/workflows/build-rdp-agent.yml`，使用 Go 1.20.14 构建 Win7 兼容 exe。
- 文档 `docs/agent-windows.md`：构建、部署、配置、验证、安全与排障。

## [1.0.0] - 2026-12-18

### Added

- 初始化公开仓库 `on-demand-rdp-gateway`。
- 记录已验证的主线架构：VPS + 家里 Linux 桥接设备 + Windows 自带 RDP。
- 添加 VPS 开关控制服务 `rdp-switch.py`（配置化版本）。
- 添加 Nginx HTTPS 站点与 stream 配置示例。
- 添加开关页与状态页模板（已脱敏）。
- 添加家里 Linux 桥的 OpenRC / systemd 服务模板与 `socat` 脚本。
- 添加 Windows RDP 安全加固脚本与检查清单。
- 添加无 NAS 替代设计文档（路由器 WireGuard、Win7 原生 VPN、Win7 轻量 Agent）。
- 添加安全说明、验收清单、脱敏案例记录、FAQ 与路线图。
