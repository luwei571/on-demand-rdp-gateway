# Roadmap

## 1.2.0（当前）

- Cloudflare Tunnel 版（升级方案，无 VPS）：`deploy/cloudflare/`；
- 两条 `cloudflared` 隧道：开关页常开、RDP 隧道连接器按需启停；
- `rdp-switch-cf.py`（systemd / OpenRC / command 三种连接器管理方式）、systemd 与 OpenRC 服务模板、开关页、`install-cloudflare.sh`；
- 文档 `docs/cloudflare-tunnel.md` 与英文版，覆盖模式 A（`cloudflared access rdp` + `mstsc`，兼容 Win7）与模式 B（浏览器渲染 RDP）。

## 1.1.0

- 方案 C：Win7 轻量 Agent 实现（`deploy/windows/agent/`）；
- 单文件 Go Windows 服务：SSH 反向隧道、keepalive、指数退避重连、`-keygen`、`-fetch-hostkey`；
- `install-agent.ps1` 安装/卸载脚本（兼容 Win7 PowerShell 2.0）；
- GitHub Actions 使用 Go 1.20.14 构建 `rdp-agent-windows-amd64.exe`；
- 文档 `docs/agent-windows.md` 与验收/排障说明。

## 1.0.0

- 主线：VPS + 家中 Linux 桥 + Windows 自带 RDP；
- VPS：HTTPS 状态页、Basic Auth、限流、按需开关、TTL 自动关闭、`/health`；
- Linux 桥：OpenRC / systemd 模板，SSH 反向隧道 + `socat`；
- Windows：NLA + TLS、账户策略、防火墙范围加固脚本；
- 文档：架构、部署、验证、安全、FAQ、实战记录、无 NAS 替代设计。

## 后续可做

### 无 NAS 方案脚本化

- 方案 A：提供 WireGuard server / 家庭路由器 peer 的示例配置和检查脚本；
- 方案 B：整理 Win7 L2TP/IPsec 自动拨号注意事项，不默认推荐；
- 方案 C：可选发布二进制、代码签名、自动更新与多主机配置文件支持。

### 多主机支持

- 配置多个 upstream，每个主机独立开关、独立 TTL；
- 页面支持多台主机状态卡片；
- 扩展 `rdp-switch.py` 的状态模型，保持向后兼容单主机配置。

### 安全增强

- 可选 TOTP 二次验证；
- 可选的登录失败审计与告警（邮件/webhook）；
- 关闭开关后立即清理已建立的 stream 连接（如重启 Nginx worker 或使用 nftables 规则）；
- 可选来源 IP 白名单 / Cloudflare Access 集成说明。

### 运维体验

- 提供 systemd timer 或定时检查；
- 日志轮转示例；
- 一键安装脚本进一步自动化证书申请与 Nginx 配置；
- 容器化 VPS 端（仅开关页 + Nginx，不改变现有安全边界）。

### 测试

- Shell / Python 静态检查；
- 在干净 VM 上跑通 VPS 安装脚本；
- 校验脱敏：CI 检查真实 IP/域名/密钥格式不会进入仓库。
