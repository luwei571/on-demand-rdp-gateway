# 方案 C：Windows 轻量 Agent（`rdp-agent`）

> 在 Windows 上安装一个单文件服务，替代家里的 Linux 桥。Agent 主动出站连接 VPS 并建立 SSH 反向隧道，VPS 端现有的开关页、Nginx、Basic Auth、TTL 逻辑完全复用，无需改动。

## 1. 定位

- **适合**：没有常开 Linux 设备/NAS，希望“只装一个小服务”的 Windows 家庭主机；也希望作为通用发布产品分发。
- **不适合**：完全不愿在被控端安装任何软件的强制零安装前提；这种情况请看 [no-nas-options.md](no-nas-options.md) 的方案 A（路由器/防火墙），或主线“VPS + Linux 桥”。
- **仍使用系统自带 RDP**：Agent 只负责网络隧道，不替代 RDP，不新建远程控制协议。

## 2. 架构

```
Win11 mstsc
   │  RDP + TLS + NLA（仅公网 33890，按需开放）
   ▼
VPS rdp-switch.py ←→ 127.0.0.1:23389 ←── SSH 反向隧道 ── Win7 rdp-agent.exe
   │  （开关页 + Basic Auth + TTL）                        │
   │  Nginx stream / 防火墙                                    │ 转 127.0.0.1:3389
   ▼                                                          ▼
经 VPS 转发                                               本地 Windows RDP
```

工作方式：

1. `rdp-agent.exe` 作为 Windows 服务（`RdpAgent`）启动，主动连接 VPS 的 `22/tcp`。
2. 使用 `rdptunnel` 受限用户和 `authorized_keys` 中的 `restrict,port-forwarding,permitlisten="127.0.0.1:23389"`，调用 SSH 的 remote forwarding，让 VPS 监听 `127.0.0.1:23389`。
3. 每个进入 23389 的连接，Agent 转发到本机 `127.0.0.1:3389`。
4. 外网访问时：开关页打开 → `rdp-switch.py` 监听公网 33890 并转发到 127.0.0.1:23389 → 经过隧道到 Win7 的 3389；TTL 到期自动关闭公网端口。

> 注意：23389 是 VPS 回环地址，不暴露公网；开关关闭时它不会把流量转给 Win7。

## 3. 与主线的关系

VPS 端**不需要改任何配置**：主线 `rdp-switch.py` 默认 `TUNNEL_PORT=23389`、`UPSTREAM_HOST=127.0.0.1`，Agent 建立的隧道正好占用同一目标端口。

因此 Linux 桥和 Windows Agent 是**二选一、互斥使用**：

- 用 Agent 时，请停止 Linux 桥的 `rdp-tunnel` 服务（避免两边争抢 23389）；
- 不要同时运行两个桥。

## 4. 目录结构

```
deploy/windows/agent/
├── main.go                 # 单文件源码：服务、SSH 反向隧道、重连、keygen、抓主机指纹
├── go.mod / go.sum         # Go 模块依赖（x/crypto、x/sys）
├── config.example.json     # 配置模板
└── install-agent.ps1       # Win7 兼容的安装/卸载脚本（PowerShell 2.0）
.github/workflows/build-rdp-agent.yml  # GitHub Actions：Go 1.20.14 构建 Windows amd64 产物
```

## 5. 前置条件

- **Win7 SP1 x64**（建议已安装 KB4474419 等 SHA-2 更新，RDP 端已按 [windows-rdp-hardening.md](windows-rdp-hardening.md) 加固：NLA + TLS）。
- Windows 自带 RDP 已启用，本地 `127.0.0.1:3389` 可连。
- VPS 已按 [vps-setup.md](vps-setup.md) 配置好 `rdptunnel` 用户、`authorized_keys` 中的 `permitlisten="127.0.0.1:23389"`、`Match` 限制（`AllowTcpForwarding remote`、`PermitTTY no` 等）。
- 构建产物用 **Go 1.20.14** 编译（Go 1.21+ 已不支持 Windows 7）。仓库自带 GitHub Actions 工作流会自动产出 `rdp-agent-windows-amd64.exe`。

### 获取构建产物

- 方式 1：推到 GitHub 后，打开仓库 **Actions → Build rdp-agent (Windows 7 compatible)**，下载 artifact `rdp-agent-windows-amd64`。
- 方式 2：本地用 Go 1.20.14 构建：

  ```powershell
  cd deploy\windows\agent
  $env:GOOS = "windows"; $env:GOARCH = "amd64"
  go vet ./...
  go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
  ```

> 如果 `go mod tidy` 时 `sum.golang.org` 超时，可临时设置 `GOOS=windows`、`GOARCH=amd64`、`GOPROXY=https://goproxy.cn,direct` 后重试。

## 6. 配置与启动步骤

以下操作以管理员身份在 Win7 上进行。

### 6.1 安装脚本（生成目录、配置、服务）

```powershell
.\install-agent.ps1 -AgentExe .\rdp-agent.exe -VpsHost 203.0.113.10
```

可选参数：`-VpsPort`（默认 22）、`-VpsUser`（默认 `rdptunnel`）、`-RemotePort`（默认 23389）、`-TargetPort`（默认 3389）、`-InstallDir`（默认 `%ProgramData%\RdpAgent`）。

脚本会：复制 exe；写入 `%ProgramData%\RdpAgent\agent.json`；用 `icacls` 将安装目录 ACL 收紧到 `SYSTEM` 与 `Administrators`；注册 `RdpAgent` 服务（自动启动、失败自动重启）。如果私钥和 `known_hosts` 还不存在，会提示剩余步骤。

### 6.2 生成密钥并授权到 VPS

在 Win7 上执行：

```powershell
& "$env:ProgramData\RdpAgent\rdp-agent.exe" -keygen -out "$env:ProgramData\RdpAgent\agent_ed25519"
```

会生成：

- `agent_ed25519`（私钥，仅本机保存，权限收紧）
- `agent_ed25519.pub`，其中一行类似：

  ```
  restrict,port-forwarding,permitlisten="127.0.0.1:23389" ssh-ed25519 AAAA... rdp-agent
  ```

把这一行追加到 VPS 上 `rdptunnel` 用户的 `~/.ssh/authorized_keys`（一行一条，保留原有限制项）。

### 6.3 抓取并核对 VPS 主机指纹

```powershell
& "$env:ProgramData\RdpAgent\rdp-agent.exe" -fetch-hostkey -host 203.0.113.10 -ssh-port 22 -out "$env:ProgramData\RdpAgent\known_hosts"
```

命令会打印 VPS SSH 主机指纹。请用**带外方式**（例如 VPS 控制台 `ssh-keygen -lf /etc/ssh/ssh_host_ecdsa_key.pub`）或其他可信渠道核对指纹，确认一致后再启动服务。不一致时删除 `known_hosts` 重新抓取，不要跳过核对。

### 6.4 前台快速验证（可选）

```powershell
& "$env:ProgramData\RdpAgent\rdp-agent.exe" -console -config "$env:ProgramData\RdpAgent\agent.json"
```

看到 `connected to rdptunnel@...; remote tunnel 127.0.0.1:23389 -> 127.0.0.1:3389` 即表示隧道建立。`Ctrl+C` 退出。

### 6.5 启动服务

```powershell
Start-Service RdpAgent
Get-Service RdpAgent
```

日志：`%ProgramData%\RdpAgent\agent.log`。

## 7. 配置项（`agent.json`）

| 字段 | 默认值 | 说明 |
|---|---|---|
| `vps_host` | 无（必填） | VPS IP 或域名 |
| `vps_port` | 22 | VPS SSH 端口 |
| `vps_user` | `rdptunnel` | 受限 SSH 用户 |
| `private_key_path` | 同目录 `agent_ed25519` | ed25519 私钥（OpenSSH 私钥格式） |
| `known_hosts_path` | 同目录 `known_hosts` | 由 `-fetch-hostkey` 生成，严禁 `StrictHostKeyChecking=no` |
| `remote_bind_host` | `127.0.0.1` | VPS 回环监听地址，不要改 0.0.0.0 |
| `remote_bind_port` | 23389 | 与 `rdp-switch.py` 的 `TUNNEL_PORT` 一致 |
| `target_host` | `127.0.0.1` | 本地 RDP 地址 |
| `target_port` | 3389 | 本地 RDP 端口 |
| `reconnect_min_seconds` | 3 | 初始重连间隔 |
| `reconnect_max_seconds` | 60 | 重连最大间隔（指数退避） |
| `keepalive_seconds` | 30 | SSH keepalive 间隔，0 为关闭 |
| `max_connections` | 16 | 并发连接上限 |
| `log_path` | 同目录 `agent.log` | 日志文件 |

## 8. 端到端验证

1. 确认 Win11 本机（不在家庭局域网时）或任意公网机器上打开开关页，点击开启通路。
2. Win11 的 `mstsc` 连接 `203.0.113.10:33890`，使用 Win7 的账户登录。
3. 断开后关闭通路（或等待 TTL 自动关闭）。
4. 确认 Win7 日志出现连接转发记录，且 VPS 上 `ss -ltnp | grep 33890` 在关闭后不再监听。
5. 在 Win7 本机执行 `netstat -ano | findstr 3389`，确认 3389 仅监听本机或所需范围；**不要**将 3389 暴露到公网。

## 9. 安全清单

- 私钥仅保留在 Win7 `%ProgramData%\RdpAgent`，目录 ACL 仅 `SYSTEM` 与 `Administrators`，绝不上传或提交到仓库。
- `authorized_keys` 保留 `restrict,port-forwarding,permitlisten="127.0.0.1:23389"`；不要把 `permitlisten` 放宽到 `0.0.0.0` 或其他端口。
- 核对 VPS 主机指纹；`known_hosts` 不关闭校验。
- Win7 仍启用 RDP 的 NLA + TLS，限制 3389 防火墙范围；外网只走 33890，由开关页按需开启。
- Agent 只出站连接 VPS，不在 Win7 上开入站端口；不安装、不依赖 Tailscale/Headscale。
- 若认为密钥泄露，立即从 VPS 移除对应 `authorized_keys` 行并重新执行 `-keygen`。

## 10. 卸载

```powershell
.\install-agent.ps1 -Uninstall
```

脚本会停止并删除 `RdpAgent` 服务，保留 `%ProgramData%\RdpAgent` 中的密钥与日志；不再需要时手动删除该目录，并从 VPS 移除对应公钥行。

## 11. 排障

| 现象 | 排查方向 |
|---|---|
| 服务启动后立即停止 | `agent.log` 是否有配置错误；`vps_host`、私钥路径是否正确 |
| `ssh handshake` 失败 / 权限拒绝 | VPS `authorized_keys` 是否包含公钥行，`Match` 限制是否允许 `AllowTcpForwarding remote`、`PermitListen 127.0.0.1:23389` |
| `remote listen` 失败 | 23389 是否已被 Linux 桥或另一个 Agent 占用；OpenSSH `AllowTcpForwarding` 是否为 `remote` 或 `yes` |
| `load known_hosts` 失败 | 先执行 `-fetch-hostkey`，核对指纹；文件路径是否存在 |
| 能连 VPS 但 RDP 失败 | Win7 本地 `127.0.0.1:3389` 是否可连，RDP 是否启用、NLA/TLS 是否正常；开关页是否已开启、公网 33890 是否监听 |
| 连接频繁断开 | 查看 `keepalive` 与网络情况；确认 VPS 未中断出站；`reconnect_*` 是否合理 |

## 12. 验证状态

当前版本源码已用 Go 1.20.14 在本地完成 `go vet`、Windows/amd64 构建、`-keygen` 与 `-fetch-hostkey` 冒烟测试，产物约 4.1 MB、`-version` 输出 `rdp-agent 0.1.0`。`install-agent.ps1` 已通过 PowerShell 语法解析，尚未在真实 Win7 上执行服务安装；完整服务安装与真实远程会话建议按 [verification.md](verification.md) 第 10 节自测确认。
