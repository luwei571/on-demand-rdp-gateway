# on-demand-rdp-gateway

[English](README.en.md)

自托管、按需开启、跨 NAT 的 Windows 远程桌面网关。

它让外网设备继续使用 Windows 自带远程桌面（`mstsc`）访问家里的 Windows 主机，同时：

- 不需要家庭宽带具备固定公网 IP；
- 不长期把 3389 暴露到公网；
- 外网 Windows 主机不需要安装任何客户端；
- 默认关闭公网入口，需要时在网页上开启，到期自动关闭；
- 所有组件都可以部署在自己的 VPS 上，不依赖第三方远控云服务。

> 当前仓库的主线，是**已经验证过的** `VPS + 家中 Linux 桥接设备 + Windows 自带 RDP` 架构。
> “无 NAS”方案（家里路由器做 WireGuard 客户端、Win7 原生 VPN、Win7 轻量 Agent）作为替代设计记录在 [docs/no-nas-options.md](docs/no-nas-options.md)。其中**方案 C：Win7 轻量 Agent 已实现**，源码和安装脚本在 [deploy/windows/agent/](deploy/windows/agent/)，使用说明见 [docs/agent-windows.md](docs/agent-windows.md)。
> **1.2.0 新增 Cloudflare Tunnel 版（升级方案，无 VPS）**：用 Cloudflare Tunnel + Cloudflare Access + 按需启停的隧道连接器替代 VPS、Basic Auth 与 Nginx；文档见 [docs/cloudflare-tunnel.md](docs/cloudflare-tunnel.md)，实现见 [deploy/cloudflare/](deploy/cloudflare/)。
> **1.3.0 新增 Cloudflare 一键连接与按需客户端**：开关页一键开启并拉起 `mstsc`、`win7rdp:` 协议按需启动/退出即停 `cloudflared`、Access 服务令牌、控制端进程状态上报；说明见 [docs/cloudflare-on-demand-client.md](docs/cloudflare-on-demand-client.md)，脚本模板见 [deploy/cloudflare/windows-client/](deploy/cloudflare/windows-client/)。
> 英文文档见 [README.en.md](README.en.md) 与 [docs/en/](docs/en/)。

## 解决什么问题

常见家庭或小型办公网络通常：

- 没有固定公网 IP；
- 位于运营商 NAT（CGNAT）后面，无法直接做端口映射；
- 长期开放 3389 风险高；
- 不想在办公电脑或家里电脑上安装向日葵、ToDesk 之类的第三方客户端。

本项目把公网入口放到 VPS 上：

1. 家里一台常开的 Linux 设备主动通过 SSH 反向隧道连接 VPS；
2. VPS 只在需要时监听公网端口，并把流量转发到反向隧道；
3. 反向隧道到达家里 Linux 设备后，由 `socat` 转给局域网的 Windows `3389`；
4. Windows 仍使用原生 RDP，且继续保留局域网直连能力。

## 特性

- **默认关闭**：公网 RDP 端口只在手动开启后监听，默认关闭。
- **限时自动关闭**：开启后默认 60 分钟自动关闭，可手动延长或立即关闭。
- **仅回环中转**：VPS 隧道端口与家里桥接端口都只绑定 `127.0.0.1`。
- **单入口认证**：Nginx Basic Auth + HTTPS + 请求频率限制。
- **浏览器开关页**：状态显示、剩余时间、开启 / 延长 / 关闭。
- **反转连接**：家里设备主动连接 VPS，不需要公网 IP、DDNS 或路由器端口映射。
- **本地直连保留**：家庭局域网内仍可直接访问 Windows `3389`。
- **Windows 安全加固脚本**：NLA、TLS、加密级别、防火墙、账户锁定等。
- **Win7 轻量 Agent（方案 C）**：单文件 `rdp-agent.exe` 服务，取代家里的 Linux 桥；主动出站连接 VPS，内嵌 SSH 反向隧道，自动重连；VPS 端开关无需修改。
- **Cloudflare Tunnel 版（1.2.0，无 VPS）**：两条 `cloudflared` 隧道（开关页常开、RDP 隧道按需启停），Cloudflare Access 负责登录保护；控制端可用 `cloudflared access rdp` + `mstsc`（兼容 Win7）或浏览器渲染 RDP（受控端 Win10/11 Pro 等）。见 [docs/cloudflare-tunnel.md](docs/cloudflare-tunnel.md)。
- **一键连接与按需客户端（1.3.0）**：开关页“开启并打开 Win7 桌面”按钮串联开启通路与 `win7rdp:` 协议；控制端只在 `mstsc` 运行期间启动 `cloudflared access rdp`，关闭窗口即退出并上报状态；页面上显示控制端进程 PID 与运行时长。见 [docs/cloudflare-on-demand-client.md](docs/cloudflare-on-demand-client.md)。
- **极低资源占用**：Linux 桥接侧实测常驻内存约 4 MB，空闲 CPU 接近 0。

## 架构

```text
外网 Windows（mstsc）
        │
        │  HTTPS / 33890（仅在开关开启时监听）
        ▼
┌──────────────────────────────────────┐
│ VPS                                  │
│  ├─ Nginx HTTPS + Basic Auth + 限流  │
│  ├─ rdp-switch.py（开关 API / TTL）   │
│  └─ Nginx stream：33890 → 127.0.0.1:23389 │
└──────────────────┬───────────────────┘
                   ▲
                   │ SSH 反向隧道（家里设备主动发起）
                   │ 仅绑定 VPS 回环 127.0.0.1:23389
┌──────────────────┴───────────────────┐
│ 家中常开 Linux 设备（桥接角色）        │
│  ├─ ssh -N -R 127.0.0.1:23389:127.0.0.1:13389 │
│  ├─ rdp-tunnel（OpenRC / systemd，自动重连） │
│  └─ socat：127.0.0.1:13389 → Windows:3389 │
└──────────────────┬───────────────────┘
                   ▼
        家庭局域网 Windows 主机
        └─ 系统自带远程桌面（3389 / NLA / TLS）
```

默认端口约定：

| 位置 | 端口 | 说明 |
|---|---:|---|
| VPS 公网 | `33890` | 仅开关开启时监听 |
| VPS 回环 | `23389` | SSH 反向隧道远端端口 |
| VPS 回环 | `9393` | 开关 API，仅本地监听 |
| Linux 桥回环 | `13389` | `socat` 监听端口 |
| Windows 主机 | `3389` | 系统自带 RDP |

## 快速开始

1. **VPS**：按 [docs/vps-setup.md](docs/vps-setup.md) 配置 HTTPS 站点、Basic Auth、Nginx stream、`rdp-switch` 服务和网页开关。
2. **家中 Linux 桥**：按 [docs/bridge-linux.md](docs/bridge-linux.md) 创建受限 SSH 用户、部署密钥、反向隧道和 `socat`。
3. **Windows**：按 [docs/windows-rdp-hardening.md](docs/windows-rdp-hardening.md) 开启 RDP 并做安全加固。
4. **验收**：按 [docs/verification.md](docs/verification.md) 逐项检查。
5. 外网用 `mstsc` 连接 `VPS_PUBLIC_IP:33890`，在开关页开启后才可连接。
6. **不想用家中 Linux 桥**：按 [docs/agent-windows.md](docs/agent-windows.md) 构建并安装单文件 `rdp-agent.exe`，VPS 端开关配置无需修改。
7. **不想维护 VPS**：使用 Cloudflare Tunnel 版，按 [docs/cloudflare-tunnel.md](docs/cloudflare-tunnel.md) 部署 `deploy/cloudflare/`，不需要公网 IP、端口映射或 VPS。
8. **Cloudflare 版想一键打开桌面**：按 [docs/cloudflare-on-demand-client.md](docs/cloudflare-on-demand-client.md) 配置 `AGENT_TOKEN`、Access 服务令牌和控制端 `deploy/cloudflare/windows-client/` 脚本；控制端不需要开机启动项。

## 仓库结构

```text
on-demand-rdp-gateway/
├─ README.md
├─ README.en.md
├─ CHANGELOG.md
├─ LICENSE
├─ .env.example
├─ .gitignore
├─ docs/
│  ├─ architecture.md
│  ├─ vps-setup.md
│  ├─ bridge-linux.md
│  ├─ windows-rdp-hardening.md
│  ├─ no-nas-options.md
│  ├─ agent-windows.md
│  ├─ cloudflare-tunnel.md
│  ├─ cloudflare-on-demand-client.md
│  ├─ security.md
│  ├─ verification.md
│  ├─ case-study.md
│  ├─ faq.md
│  ├─ roadmap.md
│  └─ en/                  # 英文文档
│     ├─ architecture.md
│     ├─ vps-setup.md
│     ├─ bridge-linux.md
│     ├─ windows-rdp-hardening.md
│     ├─ no-nas-options.md
│     ├─ agent-windows.md
│     ├─ cloudflare-tunnel.md
│     ├─ security.md
│     ├─ verification.md
│     ├─ case-study.md
│     ├─ faq.md
│     └─ roadmap.md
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
│  ├─ cloudflare/          # Cloudflare Tunnel 版（无 VPS）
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
│  │  └─ windows-client/   # 1.3.0 控制端按需脚本模板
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
└─ scripts/
   └─ check-gateway.sh
```

## 无 NAS 替代设计

如果不想在家里多一台常开的 Linux 设备，[docs/no-nas-options.md](docs/no-nas-options.md) 记录了三种替代思路：

1. **家里路由器支持 WireGuard**：文档草案，Windows 端零安装；
2. **Win7 自带 L2TP/IPsec 或 SSTP VPN**：文档草案，Windows 端零安装，但需要一次系统原生配置，稳定性一般；
3. **Win7 轻量 Agent（已实现）**：一个 `rdp-agent.exe` + JSON 配置 + 受限 SSH 密钥，安装成 Windows 服务；不依赖路由器型号，VPS 端无需新增服务，详细步骤见 [docs/agent-windows.md](docs/agent-windows.md)。

目前仓库里的可运行脚本覆盖主线方案和方案 C Agent；`rdp-switch.py` 额外支持用 `UPSTREAM_HOST` / `TUNNEL_PORT` 改接非回环上游（供 WireGuard 等替代方案参考）。方案 A/B 的完整安装脚本尚未包含。

## 安全提醒

- 不要把真实 IP、域名、用户名、密码、SSH 私钥、`htpasswd`、Cloudflare token 等提交到仓库。
- 不要直接长期开放 Windows `3389` 到公网。
- 建议仅通过 HTTPS 访问开关页，并给 Basic Auth 使用足够强的随机密码。
- 详细威胁模型和加固清单见 [docs/security.md](docs/security.md)。

## 许可

[MIT](LICENSE)