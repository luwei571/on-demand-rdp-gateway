# 安全设计

## 威胁模型与边界

本方案不试图替代企业零信任网关，只解决一个具体问题：家庭 NAT 后面的 Windows 主机，如何在不长期暴露 3389 的前提下，供外网用标准 RDP 访问。

安全目标是：

- 默认关闭公网入口；
- 即使开关打开，也只允许通过 HTTPS 认证后的用户操作；
- 即使 VPS 被扫描，也看不到长期开放的 3389；
- 家庭侧不开放任何入站端口；
- 局域网直连不受影响。

## 分层控制

### 1. 公网入口按需开启

`rdp-switch.py` 启动时强制关闭，并写入状态文件；只有通过开关 API 才生成 Nginx stream 配置监听 `33890`。TTL 默认 3600 秒，到期由后台线程自动删除配置并 reload Nginx。

### 2. 管理面保护

- 全站 HTTPS；
- `/` 与 `/rdp-switch/` 均要求 Basic Auth；
- `/rdp-switch/` 有 `limit_req` 限流（示例 30r/m，burst 10）；
- 开关 API 仅绑定 `127.0.0.1:9393`，由 Nginx 反代；
- POST `/api/switch` 要求 `X-Requested-With: rdp-switch`，使跨站表单/跨域 POST 无法直接触发开关；这不能替代认证，但能减少 CSRF 风险；
- API 响应 `Cache-Control: no-store`。

### 3. 隧道隔离

- SSH 隧道在 VPS 上只监听 `127.0.0.1:23389`；`GatewayPorts no`；
- 隧道用户 `rdptunnel` 使用专用密钥，`authorized_keys` 加 `restrict,port-forwarding,permitlisten="127.0.0.1:23389"`；
- 桥主机上的 `socat` 只监听 `127.0.0.1:13389`，不监听 LAN 地址；
- 家庭路由器无需端口映射。

### 4. Windows 加固

- 强制 NLA + TLS；
- 防火墙只允许局域网/VPN 网段的 TCP 3389，内置远程桌面规则在 Public 配置下禁用；
- 账户锁定与强密码；
- 不要把 3389 映射到公网。

## 已知限制

1. **关闭开关不等于立即断开已有 RDP 会话**。删除 stream 配置并 reload 后，新连接无法建立；已建立的长连接可能持续到客户端断开或 Nginx stream 超时（示例 `proxy_timeout 12h`）。如需强制断流，可在关闭时额外执行 Nginx stream 连接清理或重启对应 worker。
2. **Basic Auth 没有二次验证**。建议使用长随机密码、限制管理路径来源 IP（如云安全组）、不要复用其他账户密码。
3. **TTL 是自动关闭上限，不是硬性会话时限**。开启后请手动关闭。
4. **开关打开期间，`33890` 对全网可见**。它仍然受 Windows NLA 保护，但会暴露 RDP 服务指纹；长期开启会增加被扫描和暴力尝试风险。
5. **VPS 被入侵则网关失守**。做好 SSH 密钥登录、禁用密码登录、系统更新、最少端口。
6. **日志**。`rdp-switch.py` 默认把访问日志输出到 stdout（systemd journal），不含密码；Nginx 访问日志可能包含客户端 IP，请按需保留/轮转。
7. **不要提交敏感信息**。`config.env`、私钥、`authorized_keys`、`.rdp_switch_htpasswd`、状态文件和真实域名/IP 不应进入 Git；仓库 `.gitignore` 已做了基础排除，提交前仍应人工检查。

## 操作建议

- 管理密码使用密码管理器生成；
- 在 VPS 安全组限制 `/rdp-switch/` 的来源 IP（如果管理端 IP 固定）；
- 给 Windows 单独设置强密码，并启用登录失败锁定；
- 定期更新 VPS、Nginx、OpenSSH 和桥设备固件；
- 不在公共 Wi-Fi 下打开开关；
- 使用完立即点击“关闭通路”，不要只依赖 60 分钟自动关闭。
