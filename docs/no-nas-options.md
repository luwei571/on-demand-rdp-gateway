# 无 NAS 替代设计

> **状态说明**：本文件仍把无 NAS 方案作为主线的替代设计。主线方案（VPS + 家中 Linux 桥 + Windows RDP）已有部署脚本和实测记录；方案 C（Win7 轻量 Agent）已提供可构建实现（见 [agent-windows.md](agent-windows.md)），方案 A/B 仍为配置草案，尚未在真实环境验证。

如果想在发布或复用这套方案时去掉“家里的 Linux 桥 / NAS”，核心问题是：家庭宽带在 NAT 或 CGNAT 后面，没有可被 VPS 主动连接的入口。因此，**家里必须至少有一个常开设备主动向 VPS 发起出站连接**。不新增任何家里设备的“纯 VPS 方案”在 NAT 下不成立。

可以接替 Linux 桥角色的只有三类。

## 方案对比

| 方案 | 家里谁主动出站 | 控制端 Win | 被控端 Win | 路由器要求 | 稳定性 | 仓库状态 |
|---|---|---|---|---|---|---|
| **A. 路由器 WireGuard 客户端** | 家里路由器 | 零安装（浏览器 + `mstsc`） | 零安装（自带 RDP） | 支持 WireGuard 客户端、可做转发/NAT | 高 | 文档草案 |
| **B. Win7 原生 VPN 拨 VPS** | 被控 Win7 | 零安装 | 零安装（系统自带 VPN + RDP） | 普通 NAT 即可 | 中低 | 文档草案 |
| **C. Win7 轻量 Agent** | 被控 Win7 上的服务 | 零安装 | 需装一个轻量服务 | 普通 NAT 即可 | 高 | **已实现**（`deploy/windows/agent/`） |

如果目标只是“去掉 NAS，同时**两个 Windows 都不安装软件**”，首选 **方案 A：路由器做 WireGuard 客户端**。如果路由器不支持 WireGuard，可选方案 B 或 C。

---

## 方案 A：路由器 WireGuard 客户端（推荐）

### 拓扑

```text
[外网 Win11]
  浏览器 / mstsc -> VPS:443 / VPS:33890（仅开关 ON）
        |
[VPS]
  Nginx HTTPS + rdp-switch.py
  WireGuard 服务端: UDP 51820，wg0 = 10.8.0.1/24
  stream: 33890 -> 192.168.1.20:3389（经 wg0）
        ^
        | 路由器作为 WireGuard 客户端主动出站（UDP 51820，PersistentKeepalive）
[家庭路由器]
  wg0 = 10.8.0.2/24
  允许从 WireGuard 访问 LAN 192.168.1.0/24（转发 + 放行）
        |
[家中 Win7]
  RDP 3389，仅允许局域网 / 路由器 NAT 后的来源
```

特点：

- 家中不需要 NAS 或 Linux 主机，路由器本身就是桥；
- Win11 和 Win7 都不安装额外软件；
- 外网入口仍然由 `rdp-switch.py` 按需打开/关闭；
- 局域网内直连 `192.168.1.20:3389` 不变；
- 路由器必须长期在线并支持 WireGuard 客户端（OpenWrt、爱快、RouterOS、梅林/华硕、部分企业路由器等）。

### VPS 侧 WireGuard 示例

安装 WireGuard（Debian/Ubuntu）：`sudo apt install -y wireguard`。

`/etc/wireguard/wg0.conf`：

```ini
[Interface]
Address = 10.8.0.1/24
ListenPort = 51820
PrivateKey = <VPS_PRIVATE_KEY>
# 如 VPS 有 ufw，需要放行 UDP 51820

[Peer]
# 家庭路由器
PublicKey = <ROUTER_PUBLIC_KEY>
AllowedIPs = 192.168.1.0/24
```

```bash
sudo sysctl -w net.ipv4.ip_forward=1
sudo systemctl enable --now wg-quick@wg0
sudo wg show
```

路由器作为 peer 连接后，VPS 应能 ping 通 `192.168.1.20`，并且 `AllowedIPs` 会给 VPS 增加一条到 `192.168.1.0/24` 经 `wg0` 的路由。

### 家庭路由器侧 WireGuard 示例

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

路由器还需：

1. 允许 WireGuard 接口访问 LAN 的转发（防火墙 Forward 链放行 `wg0 -> lan`）；
2. 二选一：
   - 在路由器上对 `wg0 -> lan` 做 SNAT/MASQUERADE，让 Win7 看到的来源 IP 仍是路由器 LAN IP；
   - 或不做 SNAT，在 Win7 防火墙额外放行 VPS 的 WireGuard 地址 `10.8.0.1`（或整个 `10.8.0.0/24`）访问 TCP 3389。

### VPS 开关配置

主线脚本的 `rdp-switch.py` 已支持 `UPSTREAM_HOST`，无需反向 SSH 隧道时这样配置 `/etc/rdp-gateway/config.env`：

```ini
UPSTREAM_HOST=192.168.1.20
TUNNEL_PORT=3389
PUBLIC_HOST=203.0.113.10
PUBLIC_PORT=33890
```

此时开关开启后 Nginx stream 会监听公网 `33890` 并转发到 `192.168.1.20:3389`。关闭开关、TTL 自动关闭、Basic Auth、限流、`/health` 等其余逻辑不变。

注意：

- VPS 上需保证 Nginx 到 `192.168.1.20` 的路由走 `wg0`（`AllowedIPs` 已自动生成路由）；
- 安全组需放行 VPS 的 `UDP 51820`，但**不要**把 WireGuard 端口暴露成无密钥可访问；
- 家庭路由器防火墙只放行必要的 `wg0 -> 192.168.1.20:3389`，不要整体暴露 LAN；
- Win7 防火墙仍建议只允许局域网/VPN 网段，脚本参数可用 `-AllowedLanCidr 192.168.1.0/24 -AllowedVpnCidr 10.8.0.0/24`。

---

## 方案 B：Win7 原生 VPN 拨 VPS

### 思路

让被控的 Win7 使用系统自带的 VPN 客户端（L2TP/IPsec 或 SSTP）主动拨到 VPS。VPS 获得一个能到达 Win7 的 VPN 内网 IP（例如 `10.9.0.2`），Nginx stream 直接转发到 `10.9.0.2:3389`。

- 控制端 Win11 不装软件：浏览器 + `mstsc`；
- 被控端 Win7 不装额外软件：系统自带 VPN + 自带 RDP；
- 家中路由器只需允许出站 VPN 流量，不需要 WireGuard 或端口映射。

### 配置草案

1. VPS 安装 L2TP/IPsec 服务端（例如 strongSwan + xl2tpd），分配 Win7 地址 `10.9.0.2`；
2. Win7 创建“连接到工作区/我的工作场所”的 L2TP/IPsec 连接，服务器填 VPS 公网 IP，使用强预共享密钥或证书（**不要用 PPTP**，已不安全）；
3. Win7 上配置自动拨号（登录脚本或任务计划 `rasdial <连接名>`），并允许断线重拨；
4. VPS `/etc/rdp-gateway/config.env`：

   ```ini
   UPSTREAM_HOST=10.9.0.2
   TUNNEL_PORT=3389
   ```

5. Win7 防火墙允许来自 VPS VPN 地址/网段访问 TCP 3389，或让 VPN 适配器入站放行。

### 限制与风险

- Win7 的 VPN 客户端不如 Linux 桥稳定：睡眠/重启/网络切换后可能不会自动重拨，通常还需要 Win7 有用户登录会话；
- L2TP/IPsec 配置涉及证书/PSK、NAT-T（UDP 500/4500），排障成本比 WireGuard 高；
- SSTP 使用 TCP 443，会和 VPS 上的 Nginx HTTPS 冲突，除非分 IP 或调整 Nginx；
- VPN 在线时 Win7 的路由/DNS 可能被改变，需要限制默认路由，避免影响 Win7 原有业务；
- 此方案不适合作为默认推荐，仅在“路由器不支持 WireGuard 且绝对不能装 Agent”时考虑。

---

## 方案 C：Win7 轻量 Agent（已实现）

### 思路

在 Win7 上安装一个单文件 Windows 服务 `rdp-agent.exe`，主动向 VPS 建立出站 SSH 连接，并通过 OpenSSH `tcpip-forward` 请求 VPS 监听 `127.0.0.1:23389`；内嵌的转发逻辑把每个进入的连接转给本机 `127.0.0.1:3389`。之后 VPS 的开关、Nginx、Basic Auth、TTL 逻辑与主线完全一致。

- 控制端 Win11 零安装；
- 路由器无要求；
- 被控端需要一个单文件服务，但无需安装 Go/Python/.NET 运行时；
- 使用与 Linux 桥相同的受限 SSH 用户和 `permitlisten` 密钥；
- 不在 Win7 上监听新的入站端口，适合作为通用发布产品。

### 已实现内容

| 文件 | 作用 |
|---|---|
| `deploy/windows/agent/main.go` | 单文件 Go 源码：Windows 服务、SSH 反向隧道、keepalive、指数退避重连、`-keygen`、`-fetch-hostkey` |
| `deploy/windows/agent/go.mod` / `go.sum` | 依赖锁定（`golang.org/x/crypto`、`golang.org/x/sys`） |
| `deploy/windows/agent/config.example.json` | Agent 配置模板 |
| `deploy/windows/agent/install-agent.ps1` | 安装/卸载 `RdpAgent` 服务，写入配置并收紧目录 ACL（兼容 Win7 PowerShell 2.0） |
| `.github/workflows/build-rdp-agent.yml` | 使用 Go 1.20.14 自动 `go vet` 并构建 `rdp-agent-windows-amd64.exe` 产物 |

构建、密钥生成、主机指纹、安装服务、验证和排障的完整步骤见 **[agent-windows.md](agent-windows.md)**。

### 与主线的关系

- VPS 端不需要新增守护进程，沿用 `rdp-switch.py` 的默认 `UPSTREAM_HOST=127.0.0.1` / `TUNNEL_PORT=23389`；
- 安装 Agent 时应停用原 Linux 桥的 `rdp-tunnel`（同一 VPS 回环端口不能同时被两个隧道占用），或给 Agent 换 `remote_bind_port` 并同步改 VPS 配置；
- 控制端 Win11 仍然通过浏览器开关页 + `mstsc` 连接，无需安装 Agent。

---

## 结论

- **只想在文档里展示“去掉 NAS”的可能性**：把方案 A 作为推荐替代，方案 B/C 作为备选；
- **实际最少设备、最高稳定性**：方案 A（路由器 WireGuard）；
- **完全不想在家里运行 Linux 设备、也不想改路由器，且能接受在被控 Win7 安装一个单文件服务**：方案 C（`rdp-agent.exe`，已实现，见 [agent-windows.md](agent-windows.md)）；
- **实际最通用、不依赖路由器型号**：方案 C（Win7 轻量 Agent）；
- **完全不新增家中配置、只改 VPS**：在 NAT/CGNAT 下不可行，除非 VPS 与 Win7 之间有现成的可达网络（例如已有 Tailscale/Headscale、已有公网端口映射或已有 VPN）。
