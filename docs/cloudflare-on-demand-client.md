# Cloudflare 版 1.3.0：页面一键连接、按需客户端与代理状态

> 版本：1.3.0。对应实现：
> - `deploy/cloudflare/rdp-switch-cf.py`
> - `deploy/cloudflare/web/rdp-switch.html`
> - `deploy/cloudflare/windows-client/`
>
> 前置部署（两条隧道、Access 应用、开关服务）见 [cloudflare-tunnel.md](cloudflare-tunnel.md)。本文只说明 1.3.0 新增的“单击页面按钮打开 Win7 桌面”和“控制端按需启动、用完即退”的完整方案。

## 1. 1.3.0 解决了什么

1.2.0 已经做到“网页开关控制 RDP 隧道连接器”，但从开关页到真正打开 `mstsc` 仍要手动做三件事：在控制端运行 `cloudflared access rdp`、等它监听 `13389`、再手输 `mstsc /v:localhost:13389`。如果把它做成开机启动项，`cloudflared access rdp` 又会常驻后台占内存。

1.3.0 把这段控制端流程也收进页面按钮：

- **一个按钮**：开关页新增绿色按钮 **“开启并打开 Win7 桌面”**。点击后页面调用 `/api/switch` 开启 60 分钟通路，等 `cloudflared-rdp` 连接器就绪，然后跳转自定义协议 `win7rdp:connect`；
- **按需启动**：`win7rdp:` 协议调用控制端的 `open-win7-rdp.ps1`。脚本先检查 `127.0.0.1:13389` 是否已监听；没有才隐藏启动 `cloudflared access rdp`（使用 Cloudflare Access 服务令牌，不弹浏览器登录），等端口就绪后启动 `mstsc`；
- **用完即退**：`mstsc` 窗口存在期间脚本每 25 秒向 NAS 上报心跳；`mstsc` 退出后，脚本结束本次启动的 `cloudflared` 进程。控制端不保留开机启动项，也没有常驻 `cloudflared`；
- **状态可见**：开关页新增 **“Win11 cloudflared 进程”** 状态行，显示“未运行（点击‘开启并打开’时按需启动）”或“运行中 · PID x · 已运行 mm:ss”，每 5 秒刷新；
- **备用通道**：新增 `GET /win7.rdp` 下载入口，页面提供“下载 Win7.rdp”链接，可手动双击 `.rdp` 文件连接 `localhost:13389`；
- **服务令牌**：RDP 域名和开关页都支持 Cloudflare Access Service Auth，控制端无需人工完成一次性邮箱验证码，适合脚本后台调用。

## 2. 数据流

```text
[外网 Win11 浏览器]
  │ 1. 打开 https://switch.example.com/（Access 邮箱登录）
  │ 2. 点击“开启并打开 Win7 桌面”
  ▼
[Cloudflare Access] ──► [cloudflared-switch] ──► [rdp-switch-cf.py :9393]
                                                       │
                                                       │ 启动 cloudflared-rdp
                                                       ▼
                                           rdp.example.com 连接器上线
                                                       │
  │ 3. 页面轮询 /api/status，直到 connector=true
  │ 4. 浏览器跳转 win7rdp:connect
  ▼
[Win11 控制端]
  └─ open-win7-rdp.ps1
       ├─ 检查 127.0.0.1:13389 是否监听
       ├─ 未监听：隐藏运行 cloudflared-rdp.cmd（带服务令牌）
       ├─ 启动 mstsc /v:localhost:13389
       ├─ 运行期间每 25 秒 POST /api/agent-status（心跳）
       └─ mstsc 退出：结束 cloudflared，POST running=false
                    │
                    ▼
       Cloudflare Access（服务令牌）──► rdp.example.com ──► rdp-switch 隧道
                    ▼
             家中 Win7:3389
```

云端和家里不需要新增常驻进程：家里仍是 `cloudflared-switch` + `rdp-switch-cf` 常开，`cloudflared-rdp` 按需；控制端只在真正打开桌面期间存在 `cloudflared access rdp`。

## 3. 前置条件

- 已按 [cloudflare-tunnel.md](cloudflare-tunnel.md) 部署 1.2.0 并验证开关页、两条隧道正常；
- 控制端为 Windows 10/11（脚本使用 PowerShell 5+ 的 `Get-NetTCPConnection`、`Invoke-RestMethod`）；
- 控制端可下载 `cloudflared.exe`（与 NAS 上的版本保持一致或接近）；
- 被控端 Win7 已按 [windows-rdp-hardening.md](windows-rdp-hardening.md) 开启 NLA + TLS。

## 4. NAS 侧更新

### 4.1 更新服务端文件

把仓库里的两个文件覆盖到 NAS：

```bash
install -m 0755 deploy/cloudflare/rdp-switch-cf.py /usr/local/bin/rdp-switch-cf.py
install -m 0644 deploy/cloudflare/web/rdp-switch.html /var/www/rdp-gateway-cf/rdp-switch.html
```

### 4.2 配置 `AGENT_TOKEN`

编辑 `/etc/rdp-gateway-cf/config.env`，在末尾增加一个长随机串：

```bash
AGENT_TOKEN=请替换为至少32位随机字符串
```

生成示例：

```bash
python3 -c "import secrets; print(secrets.token_urlsafe(32))"
```

```sh
chmod 600 /etc/rdp-gateway-cf/config.env
# Alpine / OpenRC
rc-service rdp-switch-cf restart
# systemd
systemctl restart rdp-switch-cf
```

确认接口正常：

```bash
curl -s http://127.0.0.1:9393/api/status
```

返回 JSON 中应包含 `agent` 对象（首次未上报时为 `running=false`、`fresh=false`）。

`AGENT_TOKEN` 为空时，`/api/agent-status` 不校验 `X-Agent-Token`；生产环境建议设置。该接口仍受 Cloudflare Access 保护，`AGENT_TOKEN` 是第二道本地校验。

## 5. Cloudflare Access：服务令牌

控制端脚本要无人值守调用两个地址：

- `POST https://switch.example.com/api/agent-status`（上报进程状态）；
- 通过 `cloudflared access rdp` 访问 `https://rdp.example.com`（建立 RDP 隧道）。

因此需要创建一个 Cloudflare Access **Service Token**，并把它同时加入两个 Access 应用的策略。

### 5.1 创建服务令牌

Zero Trust 控制台 → **Access controls** → **Service Auth** → **Service tokens** → **Create service token**：

- 名称示例：`win-rdp-gateway-client`；
- 保存后立即复制 `Client ID`（形如 `xxxxxxxx.access`）和 `Client Secret`，Secret 只显示一次；
- 不要提交到 Git，控制端保存到受限 ACL 的本地文件。

### 5.2 给两个 Access 应用加 Service Auth 策略

分别打开：

1. 开关页应用（`switch.example.com`）；
2. RDP 应用（`rdp.example.com`）。

在各自应用的策略中新增一条：

- Action：**Service Auth**（`non_identity`）；
- Include：**Service Token** → 选择刚创建的服务令牌；
- 原有 Allow 邮箱策略保留，供浏览器人工登录使用。

只加 RDP 应用而不加开关页应用时，`/api/agent-status` 上报会拿到 Access 登录跳转而失败，页面状态会一直显示未运行。

## 6. 控制端 Windows 部署

建议固定目录，例如 `C:\rdp-tools\`。仓库里的 `deploy/cloudflare/windows-client/` 提供脱敏模板：

| 仓库文件 | 复制到控制端后的文件名 | 用途 |
|---|---|---|
| `agent-config.example.json` | `agent-config.json` | 服务令牌、`AGENT_TOKEN`、状态上报地址 |
| `cloudflared-rdp.cmd.example` | `cloudflared-rdp.cmd` | 设置 `TUNNEL_SERVICE_TOKEN_ID/SECRET` 并运行 `cloudflared access rdp` |
| `open-win7-rdp.ps1` | `open-win7-rdp.ps1` | 按需启动、`mstsc`、心跳与退出清理 |
| `register-protocol.ps1` | `register-protocol.ps1` | 注册当前用户的 `win7rdp:` 协议 |

另外把 `cloudflared.exe` 放到同一目录，最终目录结构：

```text
C:\rdp-tools\
├─ cloudflared.exe
├─ cloudflared-rdp.cmd
├─ agent-config.json
├─ open-win7-rdp.ps1
└─ register-protocol.ps1
```

### 6.1 编辑 `cloudflared-rdp.cmd`

```bat
@echo off
set "TUNNEL_SERVICE_TOKEN_ID=你的ClientID.access"
set "TUNNEL_SERVICE_TOKEN_SECRET=你的ClientSecret"
"%~dp0cloudflared.exe" access rdp --hostname rdp.example.com --url rdp://localhost:13389 --logfile "%~dp0cloudflared-access.log" --loglevel info
```

把 `rdp.example.com` 换成自己的 RDP 域名；`13389` 与 NAS 配置的 `LOCAL_ACCESS_PORT` 保持一致。

### 6.2 编辑 `agent-config.json`

```json
{
  "cf_client_id": "你的ClientID.access",
  "cf_client_secret": "你的ClientSecret",
  "agent_token": "与NAS config.env 中 AGENT_TOKEN 相同的值",
  "status_url": "https://switch.example.com/api/agent-status"
}
```

`status_url` 换成自己的开关页域名。

### 6.3 注册 `win7rdp:` 协议

在控制端打开 PowerShell：

```powershell
cd C:\rdp-tools
powershell -NoProfile -ExecutionPolicy Bypass -File .\register-protocol.ps1
```

脚本只写 `HKCU\Software\Classes\win7rdp`，不需要管理员权限，也不需要加入开机启动项。重复执行会覆盖为当前目录的脚本路径；移动目录后重新执行一次即可。

### 6.4 收紧文件 ACL（推荐）

`cloudflared-rdp.cmd` 和 `agent-config.json` 含有服务令牌与 `AGENT_TOKEN`，建议只允许当前用户、SYSTEM、Administrators 读取。管理员 PowerShell 示例：

```powershell
$dir = 'C:\rdp-tools'
foreach ($f in 'cloudflared-rdp.cmd','agent-config.json','open-win7-rdp.ps1') {
    $p = Join-Path $dir $f
    icacls $p /inheritance:r
    icacls $p /grant:r "$($env:USERNAME):(R)" 'SYSTEM:(R)' 'Administrators:(R)'
}
```

不要删除控制端原来的开机启动项后忘记清理旧文件；1.3.0 运行时不依赖任何 `CloudflaredAccessRDP.lnk` 或常驻计划任务。

### 6.5 如果之前配过常驻启动项

- 删除启动文件夹里的 `CloudflaredAccessRDP.lnk`；
- 删除任何开机即运行 `cloudflared access rdp` 的脚本/计划任务；
- 确认任务管理器里没有常驻的 `cloudflared.exe` 监听 `13389`。

## 7. 使用流程

1. 浏览器打开 `https://switch.example.com/`，完成 Cloudflare Access 登录；
2. 点击绿色按钮 **“开启并打开 Win7 桌面”**：
   - 页面调用 `POST /api/switch`（`action=on`），开启 60 分钟通路；
   - 页面等待 `/api/status` 返回 `connector=true`；
   - 浏览器跳转 `win7rdp:connect`，弹出“是否允许打开”时选择允许；
3. 控制端 `open-win7-rdp.ps1` 自动执行：检查/启动 `cloudflared` → 等待 `13389` → 启动 `mstsc /v:localhost:13389`；
4. 在 `mstsc` 中输入 Win7 用户名与密码，看到桌面；
5. 此时开关页按钮变为 **“打开 Win7 桌面”**，页面下方“Win11 cloudflared 进程”显示 `运行中 · PID x · 已运行 mm:ss`；
6. 关闭 `mstsc` 窗口：脚本结束本次启动的 `cloudflared`，上报 `running=false`，页面回到“未运行”；
7. 如未自动关闭通路，可回到页面点击 **关闭通路**，或等待 TTL 到期自动关闭。

如果浏览器拦截自定义协议，可点击页面上的 **“下载 Win7.rdp”** 备用链接下载 `win7.rdp`，先按按钮开启通路，再双击该文件连接 `localhost:13389`（这种方式不会触发按需脚本和状态上报）。

## 8. 接口说明

| 接口 | 方法 | 鉴权 | 说明 |
|---|---|---|---|
| `/` | GET | Cloudflare Access | 开关页 |
| `/win7.rdp` | GET | Cloudflare Access | 返回生成的 `.rdp` 文件（`full address:s:localhost:<LOCAL_ACCESS_PORT>`） |
| `/api/status` | GET | Cloudflare Access | 通路状态 + `agent` 状态 |
| `/api/switch` | POST | Cloudflare Access + `X-Requested-With: rdp-switch` | `action=on\|extend\|off` |
| `/api/agent-status` | POST | Cloudflare Access（服务令牌）+ `X-Agent-Token` | 控制端上报进程状态 |

`/api/status` 中 `agent` 字段：

```json
{
  "running": true,
  "pid": 12345,
  "started_at": 1766200000,
  "updated_at": 1766200030,
  "fresh": true,
  "detail": ""
}
```

- 心跳间隔 25 秒；超过 120 秒未更新视为过期，`fresh=false`；
- 页面把过期状态显示为未运行，避免进程崩溃后仍显示“运行中”。

## 9. 验收清单

- [ ] 未点击按钮时，控制端任务管理器没有常驻 `cloudflared.exe`，`127.0.0.1:13389` 未监听；
- [ ] 点击“开启并打开 Win7 桌面”后，NAS `/api/status` 的 `enabled=true`、`connector=true`；
- [ ] 控制端出现 `cloudflared.exe` 监听 `13389`，`mstsc` 打开并成功登录 Win7；
- [ ] 开关页显示 `Win11 cloudflared 进程：运行中 · PID x · 已运行 mm:ss`，且秒数持续增长；
- [ ] 关闭 `mstsc` 后，控制端 `cloudflared.exe` 退出、`13389` 关闭，页面状态变回未运行；
- [ ] 点击“下载 Win7.rdp”能得到文件，内容包含 `full address:s:localhost:13389`；
- [ ] 重启控制端后无任何自启动 `cloudflared`；需要时仍能通过页面按钮重新拉起；
- [ ] 换一个不在 Access Allow 策略内的邮箱访问页面，被 Cloudflare Access 拒绝。

## 10. 排障

| 现象 | 可能原因与处理 |
|---|---|
| 点击按钮后页面提示开启成功但浏览器没有弹出 `mstsc` | `win7rdp:` 协议未注册或目录移动过：重新运行 `register-protocol.ps1`；检查 `HKCU\Software\Classes\win7rdp\shell\open\command` 路径是否正确 |
| 浏览器提示“找不到应用”或没有反应 | 浏览器禁用了外部协议：在地址栏允许打开 `win7rdp:`，或改用页面上的 `.rdp` 下载 |
| `mstsc` 打开后连不上 `localhost:13389` | 查看 `C:\rdp-tools\cloudflared-access.log`：服务令牌无效、RDP Access 应用未加 Service Auth 策略、`rdp.example.com` 写错，或 RDP 隧道未开启 |
| 页面“Win11 cloudflared 进程”一直显示未运行 | 开关页 Access 应用未加 Service Auth 策略，`POST /api/agent-status` 被 Access 拦截；或 `AGENT_TOKEN` 与控制端不一致；或 `status_url` 写错 |
| 状态显示运行中但实际没有进程 | 心跳超过 120 秒后会自动变为过期/未运行；等待页面下一轮 5 秒刷新；检查脚本是否被安全软件拦截 |
| 关闭 `mstsc` 后 `cloudflared` 仍在 | 可能是用户手动启动的旧进程；在任务管理器结束监听 `13389` 的 `cloudflared.exe`，确认已删除旧启动项 |
| 下载的 `.rdp` 连接提示凭据错误 | `.rdp` 只负责地址，不包含 Windows 密码；输入被控 Win7 的账号密码即可 |

## 11. 安全说明

- **服务令牌等同密码**：`Client Secret` 只保存在控制端受限 ACL 文件里；泄露后立即在 Zero Trust 控制台轮换，并同步更新 `cloudflared-rdp.cmd` 与 `agent-config.json`；
- **`AGENT_TOKEN` 只保护状态上报**：它不能替代 Cloudflare Access；不要把 `AGENT_TOKEN` 复用到其它系统；
- **Access 应用策略只允许自己的邮箱和服务令牌**：不要为这两个域名配置 Bypass；
- **控制端不常驻**：1.3.0 不创建开机启动项，`cloudflared` 只随 `mstsc` 会话存活，减少后台内存占用与攻击面；
- **页面仍默认关闭**：按需脚本只负责控制端连接，不会修改 NAS 端 TTL 与自动关闭逻辑；
- **仓库脱敏**：仓库里的模板全部是占位符，真实域名、邮箱、令牌、`AGENT_TOKEN`、局域网 IP 都不要提交。