# Win7 轻量 Agent（方案 C）

这是“无 NAS 替代设计”中**方案 C** 的实现：把家里 Linux 桥的“SSH 反向隧道 + `socat`”合并成一个运行在被控 Windows 上的单文件服务 `rdp-agent.exe`。

它适合作为通用发布产品，因为：

- 单个 `.exe` + 一个 JSON 配置 + 一个私钥文件 + 一个 `known_hosts` 文件，不需要安装 Go/Python/.NET 等运行时；
- 不依赖路由器型号，不需要公网 IP、端口映射、Tailscale 或 Docker；
- VPS 端的 Nginx、`rdp-switch.py`、开关页、Basic Auth、TTL 逻辑**完全不用改**；
- 控制端（外网 Windows）仍然零安装：浏览器 + 系统自带 `mstsc`；
- 被控端只多一个 Windows 服务，且只发起出站 SSH 连接，不开放任何新的入站端口。

> 验证状态：源码已用 Go 1.20.14（Windows 7 最后支持的 Go 版本线）通过 `go vet` 和 `GOOS=windows GOARCH=amd64` 构建；`-keygen` 与 `-fetch-hostkey` 已在本机冒烟测试。完整服务安装与真实 Win7 远程会话建议按 [verification.md](verification.md) 的 Agent 章节自测后再用于生产。

## 架构

```text
[外网 Windows]
  mstsc -> VPS_PUBLIC_IP:33890（开关 ON 才监听）
            |
[VPS]
  Nginx stream: 33890 -> 127.0.0.1:23389
  OpenSSH sshd: 127.0.0.1:23389（由 Agent 的 tcpip-forward 建立）
            ^
            | Agent 主动出站 SSH（TCP 22，使用 rdptunnel 受限密钥）
[家中 Win7]
  rdp-agent.exe（Windows 服务 RdpAgent）
    ssh client -> tcpip-forward 127.0.0.1:23389
    accept 每个转发连接 -> dial 127.0.0.1:3389
            |
       Windows 自带 RDP（3389，NLA + TLS）
```

和主线 Linux 桥的区别：

| 项目 | 主线：Linux 桥 | 方案 C：Win7 Agent |
|---|---|---|
| 主动出站设备 | 家中 Linux 桥 | 被控 Win7 本机 |
| 隧道实现 | OpenSSH 客户端 + `socat` | `rdp-agent.exe` 内置 SSH 客户端和端口转发 |
| 需要额外设备 | 需要常开 Linux 设备 | 不需要 |
| VPS 配置 | `rdptunnel` 用户 + 受限密钥 + `23389` | **完全相同** |
| 开关/页面/TTL | 现有 VPS 组件 | **完全相同** |
| Win7 入站端口 | 不需要新增 | 不需要新增（只连本机 `127.0.0.1:3389`） |

> 同一台 VPS 的 `127.0.0.1:23389` 同时只能被一个隧道占用。启用了 Linux 桥时不要同时启动 Agent（或给 Agent 换 `remote_bind_port` 并同步修改 VPS 开关配置）。

## 目录内容

```text
deploy/windows/agent/
├─ main.go               # 单文件 Go 源码：Windows 服务、SSH 反向隧道、密钥/主机指纹工具
├─ go.mod
├─ go.sum
├─ config.example.json   # agent.json 模板
└─ install-agent.ps1     # 安装/卸载 Windows 服务（兼容 PowerShell 2.0）
```

GitHub Actions 工作流 `.github/workflows/build-rdp-agent.yml` 会用 Go 1.20.14 构建 `rdp-agent-windows-amd64.exe` 作为工作流产物。

## 1. 前置条件

- VPS 已按 [vps-setup.md](vps-setup.md) 配好 Nginx、`rdp-switch.py` 和 `rdptunnel` 受限用户；
- 被控 Win7 已开启 RDP 并做加固（[windows-rdp-hardening.md](windows-rdp-hardening.md)），至少能局域网直连 `3389`；
- Win7 能出站访问 VPS 的 SSH 端口（默认 22/tcp）；
- 如果当前正在使用 Linux 桥的 `23389` 隧道，先停掉它（`rc-service rdp-tunnel stop` 等），避免端口冲突；
- VPS `/home/rdptunnel/.ssh/authorized_keys` 里允许 `permitlisten="127.0.0.1:23389"`。

## 2. 构建单文件 exe

必须在 **Go 1.20.x** 下构建，以保持 Windows 7 SP1 兼容性（Go 1.21+ 已不支持 Windows 7）。Go 1.20.14 是推荐的最终版本。

在 Linux / macOS / Git Bash：

```bash
cd deploy/windows/agent
go mod download
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
```

在 Windows PowerShell：

```powershell
cd deploy\windows\agent
$env:GOOS = "windows"
$env:GOARCH = "amd64"
go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
```

产物约 4 MB（`-s -w` 后），只依赖 Windows 系统 DLL，不依赖 Go 运行时。若要正式对外分发，建议用代码签名证书对 exe 签名，并附带 SHA-256 校验值。

## 3. 在 Win7 上准备文件和密钥

以下示例假设数据目录为 `C:\ProgramData\RdpAgent`。用管理员身份打开 CMD 或 PowerShell：

```bat
mkdir C:\ProgramData\RdpAgent
copy rdp-agent.exe C:\ProgramData\RdpAgent\rdp-agent.exe
cd /d C:\ProgramData\RdpAgent
```

### 3.1 生成专用 SSH 密钥

```bat
rdp-agent.exe -keygen -out C:\ProgramData\RdpAgent\agent_ed25519 -listen-addr 127.0.0.1:23389
```

会生成：

- `agent_ed25519`：OpenSSH 格式 ed25519 私钥；
- `agent_ed25519.pub`：已经带好限制的 `authorized_keys` 行，例如：

  ```text
  restrict,port-forwarding,permitlisten="127.0.0.1:23389" ssh-ed25519 AAAA... rdp-agent
  ```

在 VPS 上把该行追加到受限用户：

```bash
sudo -u rdptunnel sh -c 'cat >> /home/rdptunnel/.ssh/authorized_keys'
# 粘贴 agent_ed25519.pub 的内容并回车，再按 Ctrl-D
sudo chmod 600 /home/rdptunnel/.ssh/authorized_keys
```

确认 Key 的 `permitlisten` 与 `agent.json` 里的 `remote_bind_host:remote_bind_port` 一致（默认 `127.0.0.1:23389`）。

### 3.2 获取并核对 VPS 主机密钥

```bat
rdp-agent.exe -fetch-hostkey -host 203.0.113.10 -ssh-port 22 -out C:\ProgramData\RdpAgent\known_hosts
```

命令会打印 VPS 的 SSH 主机密钥指纹，并写入 `known_hosts`。**启动服务前**应通过 VPS 控制台核对指纹，例如在 VPS 上执行：

```bash
ssh-keygen -lf /etc/ssh/ssh_host_ecdsa_key.pub
# 或查看 /etc/ssh/ssh_host_*_key.pub 中与输出算法一致的指纹
```

确认指纹一致才继续。`known_hosts` 不匹配时 Agent 会拒绝连接。

> `-fetch-hostkey` 采用首次信任模式写入；如果 VPS 已重装或更换主机密钥，请删除旧 `known_hosts` 后重新获取并核对指纹。

### 3.3 写配置文件 `agent.json`

复制 `config.example.json` 并修改：

```json
{
  "vps_host": "203.0.113.10",
  "vps_port": 22,
  "vps_user": "rdptunnel",
  "private_key_path": "C:\\ProgramData\\RdpAgent\\agent_ed25519",
  "known_hosts_path": "C:\\ProgramData\\RdpAgent\\known_hosts",
  "remote_bind_host": "127.0.0.1",
  "remote_bind_port": 23389,
  "target_host": "127.0.0.1",
  "target_port": 3389,
  "reconnect_min_seconds": 3,
  "reconnect_max_seconds": 60,
  "keepalive_seconds": 30,
  "max_connections": 16,
  "log_path": "C:\\ProgramData\\RdpAgent\\agent.log"
}
```

配置项说明：

| 字段 | 默认 | 说明 |
|---|---|---|
| `vps_host` | 必填 | VPS 公网 IP 或域名 |
| `vps_port` | `22` | VPS SSH 端口 |
| `vps_user` | `rdptunnel` | VPS 受限隧道用户 |
| `private_key_path` | 必填 | Agent 私钥路径；相对路径按配置文件目录解析 |
| `known_hosts_path` | 必填 | `known_hosts` 路径；相对路径按配置文件目录解析 |
| `remote_bind_host` | `127.0.0.1` | VPS 上反向转发监听地址，保持回环 |
| `remote_bind_port` | `23389` | VPS 上反向转发端口，需与 VPS `rdp-switch.py` 的 `TUNNEL_PORT` 一致 |
| `target_host` | `127.0.0.1` | 被控 Windows 本机 RDP 地址 |
| `target_port` | `3389` | 被控 Windows RDP 端口 |
| `reconnect_min_seconds` | `3` | 断线重连最小间隔 |
| `reconnect_max_seconds` | `60` | 指数退避最大间隔 |
| `keepalive_seconds` | `30` | SSH keepalive 间隔；`0` 关闭 |
| `max_connections` | `16` | 同时转发的最大连接数 |
| `log_path` | 配置目录下 `agent.log` | 日志文件路径 |

### 3.4 前台测试

```bat
rdp-agent.exe -console -config C:\ProgramData\RdpAgent\agent.json
```

预期日志（同时写入 `agent.log`）：

```text
rdp-agent 0.1.0 starting in console mode (config: C:\ProgramData\RdpAgent\agent.json)
connected to rdptunnel@203.0.113.10:22; remote tunnel 127.0.0.1:23389 -> 127.0.0.1:3389
```

在 VPS 上确认：

```bash
ss -lntp | grep 23389
# 期望显示 sshd 监听 127.0.0.1:23389
```

按 `Ctrl+C` 停止前台测试。

## 4. 安装为 Windows 服务

把 `rdp-agent.exe`、`install-agent.ps1` 和配置/密钥放到同一目录，然后在**管理员 PowerShell** 中执行：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\install-agent.ps1 -AgentExe .\rdp-agent.exe -InstallDir C:\ProgramData\RdpAgent -VpsHost 203.0.113.10
```

脚本会：

1. 复制 `rdp-agent.exe` 到 `C:\ProgramData\RdpAgent`；
2. 若不存在 `agent.json` 则按参数生成（已存在则复用；加 `-Force` 覆盖）；
3. 用 `icacls` 把数据目录权限收紧到 `SYSTEM` 和 `Administrators`；
4. 注册服务 `RdpAgent`，启动类型为自动，并配置失败自动重启；
5. 如果私钥和 `known_hosts` 都存在则立即启动服务；否则提示先完成第 3 步，再执行 `Start-Service RdpAgent`。

常用服务命令：

```bat
sc query RdpAgent
sc config RdpAgent start= auto
Start-Service RdpAgent
Stop-Service RdpAgent
Restart-Service RdpAgent
```

日志查看：

```powershell
Get-Content C:\ProgramData\RdpAgent\agent.log -Tail 50 -Wait
```

> 若先安装服务、后补密钥/known_hosts，也没关系：Agent 会持续重试，补齐文件后最多等一个重连周期即可连上；也可以直接 `Restart-Service RdpAgent`。

## 5. 端到端验证

1. 打开 VPS 开关页，开启通路（`/rdp-switch/`）；
2. 外网 Windows 用 `mstsc` 连接 `203.0.113.10:33890`；
3. 使用 Win7 本地账号登录；
4. 在 Win7 上打开 `agent.log`，应看到 `forwarding connection to 127.0.0.1:3389`；
5. 关闭开关后，新连接应失败；局域网直连 `192.168.1.20:3389` 仍然可用。

也可以直接运行单段链路检查：

```bash
# VPS 上
ss -lntp | grep -E ':(33890|23389)\b'
```

## 6. 安全说明

- Agent 只主动出站连接 VPS SSH，不在 Win7 上监听任何新端口；
- Agent 登录 VPS 使用受限密钥（`restrict,port-forwarding,permitlisten="127.0.0.1:23389"`），即使私钥泄露，攻击者最多也只能让 VPS 监听回环 `23389`，不能执行命令或开放公网端口；
- 私钥和 `agent.json` 放在 `C:\ProgramData\RdpAgent`，安装脚本会收紧 ACL 到 SYSTEM 和 Administrators；请勿把它们提交到 Git；
- `known_hosts` 必须核对指纹，避免连到伪造的 VPS；
- Agent 只转发到 `127.0.0.1:3389`，所以 Windows 防火墙不需要对公网或局域网开放新的端口；局域网直连所需的入站规则仍由 [windows-rdp-hardening.md](windows-rdp-hardening.md) 管理；
- 不要和使用同一 `23389` 端口的 Linux 桥同时运行；
- 需要更强的发布安全性时，可为 `rdp-agent.exe` 做代码签名，并给安装包附带校验值。

## 7. 卸载

管理员 PowerShell：

```powershell
.\install-agent.ps1 -Uninstall
# 如需彻底清理：
# Remove-Item -Recurse -Force C:\ProgramData\RdpAgent
```

同时从 VPS 的 `/home/rdptunnel/.ssh/authorized_keys` 删除对应的 `rdp-agent` 公钥行，并按需删除 VPS 上可能残留的 `127.0.0.1:23389` 监听（停止 Agent 后会自动消失）。

## 8. 故障排查

| 现象 | 可能原因 | 处理 |
|---|---|---|
| 日志 `remote listen 127.0.0.1:23389: ... tcpip-forward request denied` | `authorized_keys` 缺少 `permitlisten` 限制，或 sshd 禁止转发 | 检查公钥行是否包含 `restrict,port-forwarding,permitlisten="127.0.0.1:23389"`，并确认 `AllowTcpForwarding remote` / `GatewayPorts no` |
| 日志 `Address already in use` 或 `cannot listen to port` | VPS 上 `23389` 已被其他隧道占用 | 停止 Linux 桥的 `rdp-tunnel`，或改用其他 `remote_bind_port` 并同步 VPS 配置 |
| 日志 `unable to authenticate` | 公钥没追加成功、权限不对、用户名错了 | 对比 `agent_ed25519.pub` 与 VPS `/home/rdptunnel/.ssh/authorized_keys`；确认文件所有者和 `600` 权限 |
| 日志 `knownhosts: key mismatch` 或 `knownhosts: key is unknown` | `known_hosts` 不含该主机，或 VPS 重装过 | 用 `-fetch-hostkey` 重新获取，核对指纹后替换 `known_hosts` |
| 日志 `read private key` / `parse private key` | 私钥路径错误、文件被 ACL 拒绝、格式损坏 | 确认 `agent.json` 路径；确认 Agent 服务账户可读；重新生成并替换 |
| 开关开启、33890 能连但 RDP 登录不上 | Win7 RDP 3389 未监听、凭据错误或 NLA 不匹配 | 在 Win7 本机测试 `127.0.0.1:3389`；检查 `agent.log` 是否有 `forwarding connection`；核对 Windows 账户密码 |
| 日志 `keepalive failed` 后反复重连 | 网络抖动、VPS 断开或防火墙回收长连接 | 检查出站 22 端口；默认 30 秒 keepalive，重连间隔 3–60 秒 |
| 服务无法启动 | `agent.json` 语法错误或 `config` 路径错误 | 在管理员 CMD 运行 `"C:\ProgramData\RdpAgent\rdp-agent.exe" -console -config "C:\ProgramData\RdpAgent\agent.json"` 查看报错 |
| `install-agent.ps1` 执行报执行策略错误 | PowerShell ExecutionPolicy | 使用 `powershell -ExecutionPolicy Bypass -File install-agent.ps1 ...` |

更多通用排查见 [verification.md](verification.md)。