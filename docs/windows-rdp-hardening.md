# Windows 被控端加固

目标：让 Windows 只通过系统自带 RDP 被访问，开启 NLA+TLS，把 3389 限制在局域网/VPN 网段内，同时不影响局域网内直接用 `192.168.1.20:3389` 连接。

适用：Windows 7 SP1 / Windows 10 / Windows 11 均可。以下示例假设 Windows 局域网地址为 `192.168.1.20`，局域网网段 `192.168.1.0/24`。

## 1. 加固内容

### RDP 协议安全

注册表项：

```text
HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server
  fDenyTSConnections = 0
HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp
  UserAuthentication = 1      # 强制 NLA
  SecurityLayer = 2           # 强制 TLS
  MinEncryptionLevel = 3      # 高加密级别
```

`fDenyTSConnections = 0` 表示允许 RDP；另外三项要求连接先通过 NLA 身份验证，并使用 TLS 加密。

NLA 对兼容性的影响：

- 只影响 RDP 客户端。Windows 自带的 `mstsc` 从 Vista/7 起支持 NLA；
- 很老的第三方 RDP 客户端、某些精简版 PE/旧手机 RDP App 可能无法连接；
- 不影响局域网文件共享、打印、网站、WinRM 等其他功能；
- 不影响 `192.168.1.20:3389` 的局域网直连，只是直连时也要满足 NLA+TLS。

### 账户策略

```bat
net accounts /lockoutthreshold:5 /lockoutduration:30 /lockoutwindow:30 /minpwlen:12
net user Guest /active:no
```

- 5 次失败后锁定 30 分钟；
- 密码最小长度 12；
- 禁用 Guest。

### 防火墙范围

默认允许局域网/VPN 访问 3389，拒绝公网来源：

- 新建入站规则 `RDP-LAN-Allow`：TCP 3389，允许来源 `192.168.1.0/24`，配置文件 `domain,private`；
- 可选 `RDP-VPN-Allow`：允许 VPN 网段；
- 关闭系统自带 Remote Desktop 规则，避免它的“任何来源”覆盖自定义规则。

这样即使路由器不小心做了 3389 端口映射，公网来源也会被 Windows 防火墙挡住；同时，**不要**在路由器上把 3389 映射到公网。

## 2. 运行脚本

脚本位于 `deploy/windows/harden-rdp.ps1`。

1. 在 Windows 上以**管理员身份**打开 PowerShell；
2. 先查看脚本将做什么（可选）：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24 -WhatIf
```

3. 正式执行：

```powershell
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24
```

如果还需要让 VPN 网段访问（例如后续采用“无 NAS 方案”），加参数：

```powershell
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24 -AllowedVpnCidr 10.8.0.0/24
```

需要局域网 WinRM（5985）管理时：

```powershell
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24 -EnableWinRm
```

脚本会先把 Terminal Server 注册表键导出到 `C:\rdp-tcp-backup-YYYYMMDD-HHMMSS.reg`，再修改配置。不同系统语言的防火墙内置规则组名可能不同；脚本执行后建议人工到 `wf.msc` 核对。

## 3. 验证

### 注册表

```powershell
Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections
Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name UserAuthentication,SecurityLayer,MinEncryptionLevel
```

期望输出：`fDenyTSConnections : 0`、`UserAuthentication : 1`、`SecurityLayer : 2`、`MinEncryptionLevel : 3`。

### 防火墙

```powershell
netsh advfirewall firewall show rule name="RDP-LAN-Allow"
```

或在 `wf.msc` 中确认：

- `RDP-LAN-Allow` 已启用，作用域为本地子网 `192.168.1.0/24`；
- 内置“远程桌面”规则在公用配置下为禁用，最好域/专用也禁用，只保留自定义规则。

### 账户策略

```powershell
net accounts
```

### 功能回归

- 局域网设备用 `mstsc` 连接 `192.168.1.20:3389` 仍应成功；
- 经过网关时，开关开启后连接 `VPS_PUBLIC_IP:33890` 仍应成功；
- 检查 Windows 上其他服务（文件共享、打印机、Web 服务）不受影响。

## 4. 回滚

- 注册表：双击脚本生成的 `.reg` 备份文件导入，或手动把 `UserAuthentication=0`、`SecurityLayer=1`、`MinEncryptionLevel=2`，然后重启 `Terminal Services`；
- 防火墙：删除 `RDP-LAN-Allow`，在 `wf.msc` 重新启用内置远程桌面规则；
- 账户策略：用 `net accounts` 调整回原值。

## 5. 手动步骤（不想运行脚本时）

1. `Win+R` 运行 `SystemPropertiesRemote`，勾选“允许远程连接到此计算机”，勾选“仅允许运行使用网络级别身份验证的远程桌面的计算机连接”；
2. 确认系统属性“远程桌面”加密级别为高；
3. 在 `wf.msc` 关闭内置远程桌面规则，新建 TCP 3389 入站规则，远程 IP 只填 `192.168.1.0/24`，配置文件选域、专用；
4. 运行 `secpol.msc` 或 `net accounts` 配置锁定阈值和密码最小长度。

## 6. 提醒

- 使用强密码，不要用管理员默认空密码或弱密码；
- 不要把 3389 暴露到公网；
- 如果之前配置过公网端口映射或 UPnP 自动映射，检查路由器并删除；
- 使用本地账户时，Windows 用户名可写为 `主机名\用户名` 或 `.\用户名`。
