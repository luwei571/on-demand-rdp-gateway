# 架构说明

## 设计目标

在家庭宽带没有固定公网 IP、且不能长期暴露 Windows 3389 的前提下，让外网设备用系统自带远程桌面（`mstsc` / RDP）按需访问局域网 Windows 主机。

核心约束：

- 外网 Windows 主机不安装任何客户端；
- 被控 Windows 主机只使用系统自带 RDP；
- 公网入口默认关闭，开启后才能建立连接，并自动到期关闭；
- 不依赖第三方远控云服务；
- 局域网内直连 RDP 不被破坏。

## 角色

| 角色 | 职责 | 需要常开 |
|---|---|---|
| 外网 Windows 主机 | 浏览器打开开关页，`mstsc` 连接 VPS 公网端口 | 否 |
| VPS | HTTPS 开关页、Basic Auth、限流、开关 API、按需监听公网端口、转发到反向隧道 | 是 |
| 家中 Linux 桥 | 主动向 VPS 建立 SSH 反向隧道；用 `socat` 把隧道流量转给局域网 Windows | 是 |
| 家中 Windows 主机 | 系统自带 RDP 服务，监听 3389 | 需要被控时在线 |
| 家庭路由器 | 正常上网 NAT 即可；主方案不需要端口映射 | 是 |

## 主线数据流

```text
[外网 Windows]
  mstsc -> VPS_PUBLIC_IP:33890
            |
            | 仅在开关 ON 时，Nginx stream 监听 33890
            v
[VPS]
  Nginx stream: 0.0.0.0:33890 -> 127.0.0.1:23389
            ^
            | SSH 反向隧道：由家中 Linux 桥主动发起
            | 仅绑定 VPS 回环 127.0.0.1:23389
[家中 Linux 桥]
  ssh -N -R 127.0.0.1:23389:127.0.0.1:13389 rdptunnel@VPS
  socat: 127.0.0.1:13389 -> WIN_HOST_LAN_IP:3389
            |
            v
[家中 Windows]
  RDP 3389（NLA + TLS）
```

端口与绑定范围：

| 端口 | 位置 | 绑定 | 用途 |
|---:|---|---|---|
| `33890` | VPS | 公网（仅开关 ON 时） | 外网 `mstsc` 入口 |
| `23389` | VPS | `127.0.0.1` | SSH 反向隧道远端监听 |
| `9393` | VPS | `127.0.0.1` | 开关 API（由 Nginx 反代） |
| `13389` | Linux 桥 | `127.0.0.1` | `socat` 监听 |
| `3389` | Windows | 局域网 / VPN 网段 | Windows 自带 RDP |

## 按需开关状态机

1. **默认 / 服务启动**：`rdp-switch.py` 将状态重置为关闭，并确保临时 stream 配置文件不存在。
2. **点击开启**：写入 `rdp-tunnel.conf`（`listen 33890; proxy_pass 127.0.0.1:23389;`），执行 `nginx -t` 后 reload；保存 `enabled=true` 和 `expires_at=now+TTL`。
3. **到期**：后台线程每 2 秒检查一次，到期后删除配置文件并 reload Nginx。
4. **手动关闭**：立即删除配置文件并 reload Nginx。
5. **延长**：把 `expires_at` 顺延一个 TTL；如果文件不存在会重新开启。

注意：关闭后停止**新连接**的监听；已经建立的 RDP 会话可能持续到客户端断开或 Nginx stream 超时（示例配置为 12 小时）。

## 安全边界

- SSH 反向隧道端口 `23389` 只监听 VPS 回环；
- `socat` 只监听 Linux 桥回环 `13389`，不暴露到家庭局域网；
- VPS 的 `33890` 只由 Nginx stream 在开关打开时监听；
- 管理入口经过 HTTPS + Basic Auth + 请求频率限制；
- 开关 API 只绑定 `127.0.0.1:9393`，不直接对外；
- Windows 只允许局域网/VPN 网段访问 3389，不能把 3389 直接暴露到公网；
- VPS 使用受限 SSH 密钥与 `permitlisten` 限制该用户只能绑定 `127.0.0.1:23389`。

## 无 NAS 替代设计

如果希望去掉家里的 Linux 桥，可以把“主动出站连接 VPS”的角色移动到路由器或 Windows 本身：

- 路由器做 WireGuard 客户端：Windows 两端都零安装，推荐有支持的 OpenWrt/华硕/梅林/爱快/ROS 路由器；
- Windows 自带 L2TP/IPsec 或 SSTP VPN：零第三方软件，但需要一次原生配置且稳定性一般；
- Windows 轻量 Agent 服务：最稳定、最通用，但需要在 Windows 安装一个单文件服务；仓库已实现 `rdp-agent.exe`，见 [agent-windows.md](agent-windows.md)。

具体对比和草案见 [no-nas-options.md](no-nas-options.md)。仓库当前的可运行脚本覆盖主线方案和方案 C Agent。

## 与 Tailscale / 第三方组网的关系

主线方案不依赖 Tailscale 或其他第三方控制面。VPS 充当公网汇合点、证书入口和 TCP 中继；家中 Linux 桥只负责主动出站建立 SSH 反向隧道。若家庭已有 Tailscale/Headscale 等组网，也可以把 VPS 换成 tailnet 内地址，但这不是本仓库的默认部署方式。
