# Cloudflare Tunnel 版（升级方案：无 VPS）

> 版本：1.2.0。对应实现目录：`deploy/cloudflare/`。
>
> 主线方案仍是 `VPS + 家中 Linux 桥 + Windows 自带 RDP`。本文是“利用 Cloudflare Tunnel 的升级版”：不再需要 VPS、固定公网 IP、端口映射和自己签发证书，由 Cloudflare 提供公网入口、HTTPS 证书、身份认证（Cloudflare Access）和隧道汇合点。

## 1. 和主线相比变了什么

| 项目 | 主线（VPS） | Cloudflare Tunnel 版 |
|---|---|---|
| 公网入口 | 自己的 VPS 公网 IP | Cloudflare 边缘（域名需托管在 Cloudflare） |
| HTTPS 证书 | 自备（Let's Encrypt / 自签） | Cloudflare 自动签发 |
| 管理认证 | Nginx Basic Auth + 限流 | Cloudflare Access（邮箱一次性验证码 / 你的 IdP） |
| 公网监听 | 开关开启时 VPS 监听 `33890` | 无任何公网监听端口；RDP 隧道连接器按需启停 |
| 家中常开设备 | `ssh` 反向隧道 + `socat`（或 Win7 Agent） | 同一台常开 Linux 设备上运行两条 `cloudflared` 隧道 |
| VPS | 需要 | **不需要** |
| 外部依赖 | 无（完全自托管） | Cloudflare 网络、Access 身份、TLS 终止与隧道中继 |
| 资源占用 | `ssh + socat` 约 4 MB RSS | `cloudflared` 通常数十 MB RSS（随版本与连接数变化） |

不变的约束：

- 公网入口默认关闭，需要时在网页上开启，到期自动关闭；
- 被控 Windows 仍只用系统自带 RDP，并保留局域网直连；
- 家里不需要公网 IP，路由器不做端口映射。

### 1.1 两种远程桌面接入方式

Cloudflare Tunnel 本身只解决“把流量送到家里 3389”。控制端怎么连，有两种方式：

**模式 A：控制端安装 `cloudflared` + `mstsc`（推荐，兼容 Windows 7）**

控制端 Windows（如 Win11）安装 `cloudflared`（单文件可执行程序），运行：

```bat
cloudflared access rdp --hostname rdp.example.com --url rdp://localhost:13389
```

- `13389` 是控制端本机回环端口，避免与 Windows 本机 RDP 占用的 `3389` 冲突；
- 首次运行会弹出浏览器窗口，要求登录 Cloudflare Access；
- 然后打开 `mstsc`，连接 `localhost:13389`，输入 Windows 用户名和密码；
- 这种方式把 RDP 当作普通 TCP 流量承载，**不依赖被控端版本**，Windows 7 SP1 可用（需 RDP 安全层允许 TLS，本项目加固脚本已设置 `SecurityLayer=2`）。

**模式 B：浏览器渲染 RDP（控制端零安装）**

控制端只用浏览器打开 `https://rdp.example.com`（或 Access App Launcher `https://<team>.cloudflareaccess.com`），登录 Cloudflare Access 后，云端的浏览器渲染器直接显示 Windows 桌面，再输入 Windows 账号密码。

限制（以 Cloudflare 2026-12 官方文档为准）：

- 使用 Cloudflare “Access for Infrastructure” 模型：需要 Tunnel CIDR 路由、Access Target、DNS 记录和开启 browser-based RDP 的 Access 应用；
- Cloudflare 官方列出的被控端系统为 Windows 10/11 Pro、Windows 10/11 Enterprise、Windows Server 2016/2019/2022/2025，**不包含 Windows 7**；被控端是 Win7 时请用模式 A；
- 被控端 RDP 安全层必须是 **Negotiate** 或 **SSL**，纯 Legacy RDP 不行（本项目加固脚本设置为 TLS）；
- 浏览器：Chrome、Edge、Firefox（新版）、Safari 可用，IE 不可用；
- Access 策略只能用 Allow / Block，不支持 Bypass 和 Service Auth；
- 首次配置还需要按 Cloudflare 文档调整 Gateway 策略优先级，配置步骤比模式 A 多。

## 2. 架构

```text
[外网控制端 Windows 11]
  ├─ 浏览器：https://switch.example.com/      （Cloudflare Access 登录）
  │     └─ 开关页：开启 / 延长 / 关闭 / 剩余时间
  └─ 远程桌面：
       模式 A（兼容 Win7）：cloudflared access rdp --hostname rdp.example.com
                              --url rdp://localhost:13389  →  mstsc localhost:13389
       模式 B（受控端 Win10/11 Pro 等）：浏览器 https://rdp.example.com
              │
              ▼  HTTPS 443（全部主动出站，无公网 IP、无端口映射、无 VPS）
┌───────────────────────────────────────────────────────────┐
│ Cloudflare Edge                                           │
│  ├─ DNS + HTTPS 证书                                       │
│  ├─ Cloudflare Access（身份认证）                          │
│  └─ 隧道路由：有可用连接器才把流量送到家里                  │
└──────────────────────────▲────────────────────────────────┘
                           │ cloudflared 主动出站长连接（仅出站 443）
┌──────────────────────────┴────────────────────────────────┐
│ 家中常开 Linux 设备（NAS / 软路由 / 旧电脑，同主线的桥）      │
│  ├─ cloudflared-switch（常开）                             │
│  │    switch.example.com → 127.0.0.1:9393                  │
│  ├─ rdp-switch-cf.py                                       │
│  │    开关 API / TTL；启停 cloudflared-rdp 服务             │
│  └─ cloudflared-rdp（按需，默认停止）                      │
│       rdp.example.com → rdp://192.168.1.20:3389            │
└──────────────────────────┬────────────────────────────────┘
                           ▼
        家中 Windows 主机（Win7/10/11，内置 RDP 3389，NLA + TLS）
```

角色说明：

| 角色 | 职责 | 需要常开 |
|---|---|---|
| 外网控制端 | 浏览器开关页；模式 A 运行 `cloudflared access rdp` + `mstsc`，模式 B 只用浏览器 | 否 |
| Cloudflare 边缘 | DNS、HTTPS 证书、Access 身份认证、隧道汇合与转发 | 云服务 |
| 家中 Linux 设备 | 两条 `cloudflared` 隧道 + `rdp-switch-cf.py` 开关服务 | 是 |
| 家中 Windows 主机 | 系统自带 RDP 服务（3389） | 被控时在线 |
| 家庭路由器 | 普通 NAT 上网即可；**不需要**端口映射 | 是 |

和主线对比：主线里 `ssh 反向隧道 + socat` → 换成了 `cloudflared` 出站隧道；VPS 上的 `Nginx + rdp-switch.py` → 换成了 Cloudflare 边缘 + 家里的 `rdp-switch-cf.py`。

## 3. 前置条件

- 一个已托管到 Cloudflare 的域名（NS 全托管或 CNAME 接入均可），下文以 `example.com` 为例；
- Cloudflare 账号已启用 Zero Trust（免费版即可：最多 50 个用户，Free 版日志留存最长 24 小时）；
- 家中一台常开 Linux 设备（Alpine / Debian / Ubuntu 等），能出站访问 `443`；不需要公网 IP、端口映射或 VPS；
- 该 Linux 设备与 Windows 在同一局域网，能访问 `192.168.1.20:3389`；
- Windows 已完成 [windows-rdp-hardening.md](windows-rdp-hardening.md) 的加固（NLA、TLS、`SecurityLayer=2`，防火墙只允许 LAN/VPN 网段访问 3389）；
- 控制端：模式 A 需要安装 `cloudflared`；模式 B 只需要受支持的浏览器。

## 4. 第一步：创建两条 Cloudflare Tunnel

Cloudflare Tunnel 版需要**两条隧道**：

| 隧道 | 用途 | 运行策略 |
|---|---|---|
| `rdp-gw-switch` | 发布开关页（`switch.example.com` → `http://127.0.0.1:9393`） | 常开 |
| `rdp-gw-rdp` | 发布 RDP（`rdp.example.com` → 被控端 3389） | **按需启停**，默认停止 |

拆成两条的原因是：开关页必须一直在线，而 RDP 隧道连接器要能由开关服务启停；连接器停止后，Cloudflare 边缘没有该主机名的可用后端，新连接自然失败。

### 4.1 CLI 创建（推荐，可复现）

在任意一台已安装 `cloudflared` 的电脑上执行（也可以在 Linux 设备上执行）：

```bash
cloudflared tunnel login
cloudflared tunnel create rdp-gw-switch
cloudflared tunnel create rdp-gw-rdp
cloudflared tunnel list
cloudflared tunnel route dns rdp-gw-switch switch.example.com
cloudflared tunnel route dns rdp-gw-rdp rdp.example.com
```

记下两条隧道的 UUID，并把凭据文件复制到家中 Linux 设备：

```bash
install -d -m 0700 /etc/cloudflared
cp ~/.cloudflared/<SWITCH_UUID>.json /etc/cloudflared/switch.json
cp ~/.cloudflared/<RDP_UUID>.json    /etc/cloudflared/rdp.json
chmod 600 /etc/cloudflared/*.json
```

在家里 Linux 设备上准备两份配置文件：

```bash
cp deploy/cloudflare/cloudflared-switch.yml.example /etc/cloudflared/switch.yml
cp deploy/cloudflare/cloudflared-rdp.yml.example    /etc/cloudflared/rdp.yml
```

按文件内注释替换：

- `cloudflared-switch.yml.example`：`<SWITCH_TUNNEL_UUID>` → 隧道 UUID；`switch.example.com` → 你的管理域名（`service` 保持 `http://127.0.0.1:9393`，除非改了 `CONTROL_PORT`）；
- `cloudflared-rdp.yml.example`：`<RDP_TUNNEL_UUID>` → 隧道 UUID；`rdp.example.com` → 你的 RDP 域名；`192.168.1.20` → 被控 Windows 的局域网 IP。

> 模式 B（浏览器渲染）是另一种服务端配置：Cloudflare 当前文档要求用 Tunnel CIDR 路由 + Access Target，而不是公网主机名 ingress。参考 `deploy/cloudflare/cloudflared-rdp-browser.yml.example` 与下方 5.2 节，并以 Cloudflare 控制台向导生成的配置为准。

> 也可以用 Dashboard 创建“远程管理隧道”（令牌模式）。原理相同，但本仓库脚本默认按本地配置文件方式管理；如果改用令牌，把对应 unit 的 `ExecStart` 换成 `cloudflared tunnel run --token ...`，令牌放在只有 root 可读的文件里，**不要提交仓库**。

## 5. 第二步：用 Cloudflare Access 保护

Cloudflare Tunnel 版**不使用 Nginx Basic Auth**，所有登录验证由 Cloudflare Access 完成。两个域名都必须加 Access 应用，否则任何知道域名的人都能访问。

### 5.1 保护开关页 `switch.example.com`

Zero Trust 控制台 → **Access controls** → **Applications** → **Create new application** → **Self-hosted**：

1. 域名填 `switch.example.com`；
2. 策略（Access policies）：Allow，选择 **Emails**，填你自己的邮箱；
3. 身份提供商：使用 **One-time PIN**（邮箱一次性验证码）即可；
4. Session Duration 按需要设置（例如 24 小时）。

保存后，未登录的访客访问 `https://switch.example.com/` 会被重定向到 Cloudflare Access 登录页；通过邮箱验证码后才能看到开关页。

### 5.2 保护 RDP 域名 `rdp.example.com`

**模式 A（客户端 `cloudflared`）**

同样创建一个 Self-hosted Access 应用，域名 `rdp.example.com`，策略只 Allow 你自己的邮箱。

之后在控制端运行 `cloudflared access rdp --hostname rdp.example.com --url rdp://localhost:13389` 时，会弹出浏览器要求完成 Access 登录，登录成功后 token 缓存在本机 `~/.cloudflared/`，后续自动复用。

**模式 B（浏览器渲染 RDP，控制端零安装）**

按 Cloudflare 官方文档 *Connect to RDP in a browser* 配置（2026-12 口径）：

1. **Networking → Tunnels**：确认 RDP 隧道（`rdp-gw-rdp`）已存在；
2. **Networking → Routes**：**Create route → Tunnel CIDR**，选择 `rdp-gw-rdp`，填被控 Windows 的 IP（如 `192.168.1.20/32`）；
3. **Zero Trust → Access controls → Targets**：**Add a target**，填 target hostname（如 `win-host`）、IP 地址和对应 virtual network；
4. **DNS**：给 `rdp.example.com` 建一条代理状态开启的 DNS 记录（官方示例为 A 记录指向 `240.0.0.0`，或占位 CNAME；浏览器 RDP 的 DNS 记录只用于打开应用地址，路由由 Cloudflare 的 RDP 代理处理）；
5. **Access 应用**：创建 Self-hosted 应用，域名 `rdp.example.com`；打开 **Allow access through browser-based RDP, SSH, or VNC sessions**，选择 **RDP**；Target criteria 选刚才的 target，端口 `3389`；策略只保留 Allow（不要 Bypass / Service Auth）；关闭 “Authenticate with Cloudflare One Client”；
6. 按文档在 **Traffic controls → Firewall policies** 里调整 Gateway 优先级（创建一条 `Access Infrastructure Target is Present → Allow` 的网络策略，并确保其先于其它策略评估）；
7. 使用时浏览器打开 `https://<team>.cloudflareaccess.com` 的 App Launcher，或直接访问应用提供的 `https://rdp.example.com/rdp/<vnet-id>/<target-ip>/3389` 地址，先过 Access 登录，再输入 Windows 账号密码。

再次强调：Cloudflare 官方兼容列表**不含 Windows 7**。如果被控端是 Win7，请使用模式 A。

官方参考：

- Connect to RDP in a browser：`https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/use-cases/rdp/rdp-browser/`
- Connect to RDP with client-side cloudflared：`https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/use-cases/rdp/rdp-cloudflared-authentication/`
- Zero Trust 套餐与免费额度：`https://www.cloudflare.com/plans/zero-trust-services/`

## 6. 第三步：在家中 Linux 设备上安装开关服务

### 6.1 安装依赖

Alpine：

```sh
apk add --no-cache cloudflared python3
```

Debian / Ubuntu：按 Cloudflare 官方方式安装 `cloudflared`，再执行：

```bash
sudo apt install -y python3
```

确认：`cloudflared --version`、`python3 --version`。

### 6.2 编辑配置

```bash
install -m 0644 deploy/cloudflare/config.env.example /etc/rdp-gateway-cf/config.env
```

编辑 `/etc/rdp-gateway-cf/config.env`，至少确认：

| 变量 | 说明 | 示例 |
|---|---|---|
| `CONNECTOR_MANAGER` | `systemd` 或 `openrc`（Alpine 填 `openrc`） | `openrc` |
| `CONNECTOR_SERVICE` | 按需 RDP 隧道服务名 | `cloudflared-rdp` |
| `CONTROL_HOST` / `CONTROL_PORT` | 本地回环开关 API | `127.0.0.1` / `9393` |
| `TTL_SECONDS` | 自动关闭时间 | `3600` |
| `RDP_HOSTNAME` | 开关页显示的 RDP 域名 | `rdp.example.com` |
| `REMOTE_USER` | 开关页显示的 Windows 用户名 | `WIN-HOST\Administrator` |
| `LAN_ADDR` | 开关页显示的局域网直连地址 | `192.168.1.20:3389` |
| `LOCAL_ACCESS_PORT` | 控制端 `cloudflared access rdp` 使用的本机端口 | `13389` |
| `BROWSER_RDP` | 使用模式 B 且受控端受支持时改为 `1`，否则 `0` | `0` |
| `ACCESS_TEAM_DOMAIN` | 可选，开关页显示 App Launcher 地址 | `myteam.cloudflareaccess.com` |

> 该文件由 Python 服务直接按 `KEY=VALUE` 读取，不是 shell 脚本；`REMOTE_USER` 里的反斜杠保持原样即可。

### 6.3 运行安装脚本

```bash
sudo bash deploy/cloudflare/install-cloudflare.sh
```

脚本会：

- 安装 `/usr/local/bin/rdp-switch-cf.py` 与 `/var/www/rdp-gateway-cf/rdp-switch.html`；
- 根据 init 系统（systemd 或 Alpine OpenRC）安装三个服务：
  - `cloudflared-switch`：常开，开机自启；
  - `cloudflared-rdp`：**不加入开机自启、不启动**，只由开关服务启停；
  - `rdp-switch-cf`：开关控制服务，开机自启；
- 若 `/etc/cloudflared/switch.yml`、`rdp.yml` 尚未准备好，只安装不启动，并给出提示。

手动步骤等价于：

```bash
# systemd
sudo systemctl daemon-reload
sudo systemctl enable --now cloudflared-switch.service rdp-switch-cf.service
sudo systemctl disable cloudflared-rdp.service   # 确认未开机自启
sudo systemctl stop cloudflared-rdp.service      # 确认默认停止
```

```sh
# Alpine / OpenRC
rc-update add cloudflared-switch default
rc-update add rdp-switch-cf default
rc-service cloudflared-switch start
rc-service rdp-switch-cf start
# cloudflared-rdp 不要加入 runlevel，确认其处于 stopped
```

检查服务：

```bash
systemctl status cloudflared-switch rdp-switch-cf cloudflared-rdp --no-pager
# 或 Alpine:
rc-service cloudflared-switch status
rc-service rdp-switch-cf status
rc-service cloudflared-rdp status

ss -lntp | grep 9393        # 只应看到 127.0.0.1:9393
curl -s http://127.0.0.1:9393/api/status
```

## 7. 日常使用

1. 外网浏览器打开 `https://switch.example.com/`，用 Cloudflare Access 验证码登录；
2. 开关页默认显示“通路已关闭 · 隧道连接器已停止”；
3. 点击 **开启通路（60 分钟）**：`rdp-switch-cf.py` 启动 `cloudflared-rdp`，状态变为“通路已开启 · RDP 隧道连接器运行中”；
4. 远程桌面：
   - **模式 A**：在控制端运行 `cloudflared access rdp --hostname rdp.example.com --url rdp://localhost:13389`（首次会弹出 Access 登录），然后 `mstsc` 连接 `localhost:13389`，输入 `WIN-HOST\Administrator` 与 Windows 密码；
   - **模式 B**：浏览器打开 App Launcher 或 RDP 应用地址，过 Access 后输入 Windows 账号密码；
5. 用完回到开关页点击 **关闭通路**；到期也会自动关闭；
6. 需要更长时间可点 **延长 60 分钟**。

关闭后：`rdp-switch-cf.py` 停止 `cloudflared-rdp`，Cloudflare 边缘没有该域名的可用连接器，新连接会失败（常见 Cloudflare Error 1033 或不可用页面）。**已经建立的 RDP 会话不保证立即断开**，可能需要等客户端断开或手动退出。

控制端加速（模式 A，可选）：把 `cloudflared access rdp ...` 做成快捷方式或计划任务；也可用 `cloudflared access rdp --hostname ... --url rdp://localhost:13389` 保持运行，用完后关闭该窗口即可。

## 8. 验收清单

### 8.1 默认关闭

- 开关页显示“通路已关闭 · 隧道连接器已停止”；
- `systemctl is-active cloudflared-rdp` → `inactive`（OpenRC：`rc-service cloudflared-rdp status` → stopped）；
- `cloudflared access rdp` 或浏览器 RDP 连接失败（无可用后端）；
- `ss -lntp` 中没有任何公网监听端口（无 33890、无 3389）。

### 8.2 Access 保护

- 退出 Access 或换浏览器无痕窗口访问 `https://switch.example.com/`、`https://rdp.example.com/`，会被跳转到 Cloudflare Access 登录；
- 用未在 Allow 策略里的邮箱验证，会被拒绝；
- 直接访问 `http://<家庭/局域网地址>:9393` 从外部不可达（服务只绑定 `127.0.0.1`）。

### 8.3 开启 / 延长 / 关闭 / TTL

- 开启后 `cloudflared-rdp` 为 active，`/api/status` 中 `enabled=true`、`connector=true`；
- 模式 A 能完成 `mstsc` 登录并看到桌面；模式 B 能在浏览器看到桌面（如已配置）；
- 点延长后 `expires_at` 顺延约 3600 秒；
- 点关闭后 `cloudflared-rdp` 停止，`connector=false`，新连接失败；
- 临时把 `TTL_SECONDS` 改为 `120` 并重启 `rdp-switch-cf`，等待到期应自动停止连接器并记录 `RDP switch auto-disabled`；测完改回 `3600`。

### 8.4 重启与故障

- 重启家中 Linux 设备：`cloudflared-switch` 和 `rdp-switch-cf` 自动启动，`cloudflared-rdp` 仍为停止，开关页恢复默认关闭；
- 手动 `kill` 开关服务对应进程：`systemctl restart rdp-switch-cf` 后恢复默认关闭；
- 手动停止 `cloudflared-rdp` 后刷新开关页：状态变为“通路已开启 · 隧道连接器未运行”，点延长或关闭可恢复；
- 家里局域网直连 `192.168.1.20:3389` 不受影响。

### 8.5 日志

- systemd：`journalctl -u rdp-switch-cf -u cloudflared-switch -u cloudflared-rdp -f`
- Alpine：`/var/log/rdp-switch-cf.log`、`/var/log/cloudflared-switch.log`、`/var/log/cloudflared-rdp.log`

## 9. 安全与限制

- **第三方信任边界**：Cloudflare Tunnel 版把 DNS、TLS 终止、身份认证和流量中继都交给 Cloudflare。能接受流量经过 Cloudflare 再选此方案；如果要求完全自托管，请用 VPS 主线。
- **Access 是唯一入口**：两个域名都必须配置 Access 应用且只 Allow 自己的邮箱；不要给任何主机名配置 Bypass；Cloudflare 账号务必开启 MFA。
- **Windows 端仍需加固**：NLA + TLS、防火墙限定 LAN/VPN 网段、账户锁定、强密码；Cloudflare 只把流量送到 3389，不管理 Windows 密码。
- **控制端 `cloudflared` 只绑定本机回环**：`cloudflared access rdp` 默认只监听 `localhost`，不会把本机端口暴露给局域网。
- **开关默认关闭**：`rdp-switch-cf.py` 启动时会把 `cloudflared-rdp` 停掉并把状态重置为关闭；关闭失败时不会假装成功，会报错并每 2 秒重试。
- **免费版限制**：Zero Trust 免费版最多 50 个用户；日志留存最长 24 小时；SLA 不含免费版。
- **浏览器渲染兼容性**：Cloudflare 官方列表不含 Windows 7；被控端为 Win7 请用模式 A。
- **不要提交敏感信息**：`switch.json`、`rdp.json`、`cert.pem`、任何 tunnel token、真实域名/IP/用户名不要进 Git；仓库 `.gitignore` 已加入基本排除规则。
- **性能**：RDP 流量经 Cloudflare 边缘转发，实际体验取决于你家到 Cloudflare 边缘的线路延迟与上行带宽；`cloudflared` 内存占用通常是数十 MB 量级，明显高于主线的约 4 MB。

## 10. 排障

| 现象 | 可能原因与处理 |
|---|---|
| 浏览器打开 rdp 域名报 Cloudflare Error 1033 / 530 | RDP 隧道连接器未运行：开关未开启，或 `cloudflared-rdp` 启动失败。看开关页状态、`systemctl status cloudflared-rdp` / 日志 |
| 打开开关页报 502 / 1033 | `cloudflared-switch` 未运行，或 `switch.yml` 里的 `service` 端口与 `CONTROL_PORT` 不一致，或 `rdp-switch-cf` 未启动 |
| 开关页一直停在 Access 登录循环 | Access 应用域名与 DNS 记录不一致，或策略邮箱没匹配；确认 DNS 代理开启、Access 应用域名正确 |
| 模式 A：`cloudflared access rdp` 报错或 mstsc 连不上 | 先确认开关是开启、`cloudflared-rdp` 为 active；确认 `rdp.yml` 的 `service` 指向正确的 Windows IP:3389；确认本机 `13389` 未被占用 |
| 模式 B：Access 应用里没有浏览器 RDP 选项 | 需要按 5.2 节创建 Tunnel CIDR 路由 + Access Target，并在应用里打开 browser-based RDP；被控端为 Win7 时不支持 |
| 模式 B：连接后黑屏 / 认证失败 | 被控端安全层需为 Negotiate 或 SSL；确认 Windows 账号密码、允许的 NLA 设置；查看 Cloudflare 文档的兼容性说明 |
| 点击关闭后 RDP 仍连着 | 停止连接器只阻断新连接，已建立会话不会立刻断开；退出 mstsc 或关闭本机 `cloudflared access` 进程 |
| 点关闭报错“failed to stop connector” | 检查 `CONNECTOR_MANAGER` 是否与系统一致（Alpine 为 `openrc`）、服务名是否为 `cloudflared-rdp`；状态会保持开启并自动重试，不会掩盖失败 |
| 启动后状态显示“连接器未运行” | `cloudflared-rdp` 启动后立即退出：检查 `/etc/cloudflared/rdp.yml` 的 UUID、`credentials-file` 路径和权限（600） |

## 11. 何时选 Cloudflare 版，何时选 VPS 主线

- **选 Cloudflare Tunnel 版**：
  - 域名已经在 Cloudflare 托管；
  - 不想维护 VPS、公网 IP、证书续期和 Nginx；
  - 能接受 Cloudflare 作为身份与流量中继；
  - 喜欢邮箱验证码 / SSO 登录代替 Basic Auth；
  - 控制端可以装一个小客户端（模式 A），或受控端是 Win10/11 Pro 等可用模式 B。
- **选 VPS 主线**：
  - 要求完全自托管、流量不经过第三方；
  - 被控端是 Windows 7 且控制端必须零安装（浏览器 + `mstsc` 直连 VPS）；
  - 已经有现成 VPS 和证书。
- 两套可以并存，但不要为了同一个主机同时开两条链路，增加维护面。