# FAQ

### Q1：能不能只配置 VPS，家里什么设备都不参与？

不能。家庭宽带通常在 NAT/CGNAT 后面，VPS 无法主动连入家庭局域网。必须有一个家里常开的设备主动向 VPS 建立出站连接：可以是 Linux 桥、路由器（WireGuard 客户端）、Windows 上的 VPN 或轻量 Agent。见 [no-nas-options.md](no-nas-options.md)。

### Q2：控制端 Windows 要安装 Tailscale、客户端或浏览器插件吗？

不需要。外网 Windows 只用浏览器打开开关页，然后用系统自带 `mstsc.exe` 连接 `VPS:33890`（或域名:33890）。

### Q3：被控端 Windows 要安装软件吗？

主线方案不需要，使用系统自带 RDP。需要做的只是 Windows 自带的设置：启用远程桌面、开启 NLA/TLS、配置防火墙范围和账户策略。若采用方案 C（Win7 轻量 Agent），被控端只需额外安装一个单文件 `rdp-agent.exe` 服务，仍使用系统自带 RDP。

### Q4：3389 会暴露到公网吗？

不会。主线方案中 Windows 3389 只在局域网内可达；VPS 只开放由开关控制的 33890，且默认不监听。千万不要在路由器上把 3389 映射到公网。

### Q5：关闭开关后，正在进行的远程桌面会立刻断开吗？

不一定。关闭会删除 Nginx stream 配置并 reload，停止新连接监听；已建立的 TCP/RDP 会话可能持续到客户端断开或 `proxy_timeout` 到期。如果必须立即踢断，需要额外重启 Nginx 或清理对应连接（当前脚本未实现）。

### Q6：局域网内还能直接连 `192.168.1.20:3389` 吗？

可以，而且不需要打开开关。Windows 防火墙规则允许局域网网段，直连不经过 VPS。

### Q7：需要 Tailscale、Headscale、DERP 或公网 IP 吗？

不需要。只要 VPS 有公网 IP，家庭网络能出站访问 VPS 的 SSH 和 443 端口即可。VPS 使用标准 Nginx + SSH。

### Q8：Nginx 的 `stream` 模块报错怎么办？

确认 `nginx -V` 输出包含 `--with-stream` 或对应动态模块；`stream { include /etc/nginx/stream.d/*.conf; }` 必须位于 `nginx.conf` 顶层，与 `http {}` 同级；`/etc/nginx/stream.d` 目录要存在；改完先 `nginx -t`。

### Q9：家里只有 Windows 电脑，没有 Linux 设备，可以当桥吗？

可以。仓库已实现 **Win7 轻量 Agent（方案 C）**：`deploy/windows/agent/` 下的单文件 `rdp-agent.exe` 服务可以直接装在被控 Windows 上，主动连 VPS 并完成 SSH 反向转发，不需要 Linux 桥；VPS 端开关配置无需修改。步骤见 [agent-windows.md](agent-windows.md)。另外也可参考 [no-nas-options.md](no-nas-options.md) 中的路由器 WireGuard 或 Win7 原生 VPN 草案。

### Q10：一台 VPS 能管理多台 Windows 吗？

当前 `rdp-switch.py` 只生成一个 upstream 的 stream 配置，默认面向单台主机。要多台，需要扩展为多个 upstream（不同公网端口或不同上游）和对应开关项；属于 roadmap 内容。

### Q11：开关 API 的 `X-Requested-With` 请求头是安全认证吗？

不是认证。它用于让浏览器跨站表单/跨域请求无法直接触发 API（跨域请求会触发预检，而服务未允许跨域）。真正的访问控制是 HTTPS + Basic Auth + 仅回环监听 + 可选的来源 IP 限制。

### Q12：可以用 IP 而不是域名吗？

可以。把 Nginx `server_name` 改为 `_` 或 IP，证书可使用自签或 IP 证书；但浏览器体验和证书信任不如域名方便。文档示例统一用域名。

### Q13：支持 IPv6 吗？

Nginx 示例监听了 `[::]`，但脚本的端口监听检测只读取 `/proc/net/tcp` 与 `/proc/net/tcp6`，对 IPv6 监听通常也能识别。生产使用前请按实际环境验证防火墙与安全组。

### Q14：为什么关闭状态下还要保持 SSH 反向隧道连接？

反向隧道只监听 VPS 的 `127.0.0.1:23389`，不对外，不随开关开关频繁重连；这样开启开关后可以立即连接，降低延迟和失败率。如果希望开关同时控制隧道，可自行在桥侧增加联动，但不是默认行为。

### Q15：会不会因为 TTL 自动关闭导致用到一半断线？

TTL 只控制“关闭公网入口”，不会主动踢断已建立会话；但关闭后如果 RDP 会话重新协商或断线，将无法重连。页面提供“延长 60 分钟”按钮。默认 TTL 可在 `/etc/rdp-gateway/config.env` 中调整。
