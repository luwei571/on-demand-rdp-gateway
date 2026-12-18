# 验证清单

以下以 `rdp.example.com`、VPS `203.0.113.10`、Windows `192.168.1.20` 为例。建议按顺序验证，每一步都记录预期结果。

## 0. 验证前检查

在 VPS 上：

```bash
systemctl is-active rdp-switch
nginx -t
curl -fsS https://rdp.example.com/health
```

在 Linux 桥上：

```bash
ps | grep -E 'socat|ssh'
# 或 systemd 环境：
# systemctl status rdp-tunnel rdp-proxy --no-pager
```

在 Windows 上确认 RDP 3389 在监听，并且局域网内另一台设备可以直连 `192.168.1.20:3389`。

## 1. 默认关闭态

预期：

- VPS 上 `ss -lntp | grep 33890` 无输出；
- 外网 `nc -vz rdp.example.com 33890` 失败（超时或拒绝）；
- `https://rdp.example.com/health` 返回 `{"status":"pass","service":"rdp-gate"}`；
- 未登录浏览器访问 `https://rdp.example.com/` 和 `/rdp-switch/` 返回 401；
- 登录后开关页显示“通路已关闭”。

如果 `33890` 在关闭状态下仍监听，检查是否有旧配置文件残留、Nginx 是否 reload 成功、是否还有其他进程占用 33890。

## 2. 管理页与 API

浏览器登录后：

1. 首页健康检查显示正常；
2. 点击“打开 RDP 通路开关”进入 `/rdp-switch/`；
3. 页面显示状态、倒计时、连接信息和三个按钮。

命令行：

```bash
curl -u admin https://rdp.example.com/rdp-switch/api/status
```

预期 JSON 包含 `"enabled": false, "listening": false, "port": 33890, "ttl": 3600`。

## 3. 开启通路

点击“开启通路”或调用 API：

```bash
curl -u admin -X POST \
  -H 'X-Requested-With: rdp-switch' \
  -H 'Content-Type: application/json' \
  -d '{"action":"on"}' \
  https://rdp.example.com/rdp-switch/api/switch
```

预期：

- 返回 `ok: true`、`enabled: true`、`listening: true`；
- 开关页状态变为“通路已开启”，显示剩余时间；
- VPS 上 `ss -lntp | grep 33890` 显示 Nginx 监听；
- VPS 上 `cat /etc/nginx/stream.d/rdp-tunnel.conf` 存在 `listen 33890; proxy_pass 127.0.0.1:23389;`。

## 4. 端到端 RDP

1. 外网 Windows 用 `mstsc` 连接 `rdp.example.com:33890`（或 `203.0.113.10:33890`）；
2. 输入 Windows 用户名/密码，完成 NLA 登录；
3. 如果失败，按下面的链路逐段排查。

| 检查点 | 命令/位置 | 期望 |
|---|---|---|
| VPS 公网监听 | `ss -lntp \| grep 33890` | Nginx 监听 |
| VPS 反向隧道监听 | `ss -lntp \| grep 23389` | `127.0.0.1:23389` |
| 桥主机 socat | `ss -lntp \| grep 13389` | `127.0.0.1:13389` |
| 桥到 Win RDP | `nc -vz 192.168.1.20 3389`（在桥上） | succeeded |
| Win 防火墙 | `netsh advfirewall firewall show rule name="RDP-LAN-Allow"` | 已启用且 RemoteIP 为 LAN/VPN 网段 |
| 局域网直连 | Win11 在 LAN 内连 `192.168.1.20:3389` | 无需开关即可成功 |

## 5. 延长与关闭

- 点击“延长 60 分钟”，`expires_at` 应顺延约 3600 秒；
- 点击“关闭通路”，`enabled=false`、`listening=false`，`ss | grep 33890` 无输出；
- 关闭后外网 `mstsc` 或 `nc` 连接 33890 应失败；已建立的 RDP 会话可能不会立即断开，这是预期行为，断开后无法重连。

## 6. TTL 自动关闭

为了缩短等待时间，可在测试环境临时把 `TTL_SECONDS` 改为 `120`，重启服务：

```bash
sudo systemctl restart rdp-switch
```

开启通路后等待超过 TTL，预期：

- `journalctl -u rdp-switch` 出现 `RDP switch auto-disabled`；
- `ss -lntp | grep 33890` 无输出；
- 刷新开关页显示已关闭。

测试完把 `TTL_SECONDS` 改回 `3600` 并重启服务。

## 7. 自动恢复

- 在桥上执行 `killall ssh`（或停掉 `rdp-tunnel` 再启动），观察 `supervise-daemon` 是否在数秒内重连，VPS 上 `23389` 重新出现；
- 重启桥设备，确认 `rdp-tunnel` 和 `socat` 开机自启；
- 在 VPS 上 `systemctl restart rdp-switch`，预期服务启动时强制关闭开关（`ss` 无 33890），状态变为关闭；
- 重启 VPS 后确认 Nginx、`rdp-switch` 自启，默认关闭。

## 8. 安全项核对

- 未带 Basic Auth 访问 `/` 与 `/rdp-switch/` 返回 401；
- 不带 `X-Requested-With: rdp-switch` 的 POST `/api/switch` 返回 403；
- VPS 上 `23389`、`9393` 未监听在公网地址；
- 桥主机上 `13389` 只监听 `127.0.0.1`；
- Windows 上内置远程桌面防火墙规则在 Public 配置下禁用；
- Windows 上从非允许网段（如手机热点所在网段，若可达）无法连 3389；
- 仓库执行敏感值检查：搜索你的真实 VPS IP、域名、局域网地址、主机名和用户名，确认无结果（不要把这些真实值写入检查命令本身并提交）。

## 9. 资源占用（可选）

在 Linux 桥主机上记录空闲资源：

```bash
ps -o pid,rss,vsz,comm -C ssh,socat,supervise-daemon
```

参考值：三进程 RSS 合计约 4 MB 量级，空闲 CPU 0%。

## 10. 方案 C：Win7 轻量 Agent 额外验证

适用：使用 `deploy/windows/agent/rdp-agent.exe` 替代 Linux 桥时。VPS 的 `rdp-switch` 与开关页验收仍按第 1–8 节。

### 10.1 构建与文件

```bash
cd deploy/windows/agent
GOOS=windows GOARCH=amd64 go vet ./...
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
```

预期：生成单个 `rdp-agent.exe`（约 4 MB）；`rdp-agent.exe -version` 输出 `rdp-agent 0.1.0`。

### 10.2 密钥、主机指纹与服务

```bat
rdp-agent.exe -keygen -out C:\ProgramData\RdpAgent\agent_ed25519 -listen-addr 127.0.0.1:23389
rdp-agent.exe -fetch-hostkey -host 203.0.113.10 -ssh-port 22 -out C:\ProgramData\RdpAgent\known_hosts
```

预期：

- `agent_ed25519.pub` 以 `restrict,port-forwarding,permitlisten="127.0.0.1:23389"` 开头；
- 该行已追加到 VPS `/home/rdptunnel/.ssh/authorized_keys`；
- `known_hosts` 指纹与 VPS 主机密钥指纹一致；
- `install-agent.ps1` 安装服务后 `sc query RdpAgent` 为 `RUNNING`。

### 10.3 隧道与端到端

1. 前台测试 `rdp-agent.exe -console -config C:\ProgramData\RdpAgent\agent.json`，日志出现 `connected to ... remote tunnel 127.0.0.1:23389`；
2. VPS 上 `ss -lntp | grep 23389` 只显示 `127.0.0.1:23389`；
3. 控制 Linux 桥的 `rdp-tunnel` 已停止（否则 23389 冲突）；
4. 打开开关后，外网 `mstsc` 连接 `rdp.example.com:33890` 成功；
5. Win7 的 `agent.log` 出现 `forwarding connection to 127.0.0.1:3389`；
6. 关闭开关后，新连接失败，已建立会话行为与主线一致；
7. 重启 Win7 后服务自动启动并恢复隧道；临时断开 VPS SSH 后，Agent 按 3–60 秒退避自动重连；
8. Win7 上没有因 Agent 新增任何入站监听端口（`netstat -ano | findstr LISTENING` 仅见原有服务，3389 仍按加固规则受限）。
