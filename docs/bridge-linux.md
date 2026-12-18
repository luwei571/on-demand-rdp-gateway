# 家中 Linux 桥部署

家中 Linux 桥是一个常开的 Linux 小设备，例如 NAS、树莓派、软路由、旧 PC、小主机。它可以是任何能运行 OpenSSH 客户端和 `socat` 的 Linux；本仓库主线用 Alpine 系统的 OpenRC 服务作为示例，同时给出 systemd 版本。

## 它做什么

1. 主动向 VPS 建立 SSH 反向隧道：`VPS 127.0.0.1:23389` → 本机 `127.0.0.1:13389`；
2. 在本机回环 `127.0.0.1:13389` 启动 `socat`，转发到局域网 Windows 的 `3389`；
3. 断线自动重连，设备重启后开机自启；
4. 不监听局域网地址，不在路由器上开放任何入站端口。

## 1. 安装依赖

Alpine：

```sh
apk add --no-cache openssh-client socat
```

Debian / Ubuntu：

```bash
sudo apt update
sudo apt install -y openssh-client socat
```

## 2. 生成专用 SSH 密钥

在 Linux 桥主机上执行：

```bash
ssh-keygen -t ed25519 -f /root/.ssh/rdptunnel_ed25519 -N "" -C "on-demand-rdp-bridge"
chmod 600 /root/.ssh/rdptunnel_ed25519
cat /root/.ssh/rdptunnel_ed25519.pub
```

把公钥内容追加到 VPS 的 `/home/rdptunnel/.ssh/authorized_keys`，并在前面加限制（见 [vps-setup.md](vps-setup.md) 第 3 步）：

```text
restrict,port-forwarding,permitlisten="127.0.0.1:23389" ssh-ed25519 AAAA... on-demand-rdp-bridge
```

生成密钥后，把 VPS 公钥加入桥主机的 `known_hosts`。`StrictHostKeyChecking=yes` 不会自动接受新主机密钥：

```bash
ssh-keyscan -H 203.0.113.10 >> /root/.ssh/known_hosts
chmod 600 /root/.ssh/known_hosts
```

建议通过 VPS 控制台或其他可信渠道核对 `ssh-keyscan` 输出的指纹后再使用。

## 3. 测试隧道

先在 Linux 桥主机上手动启动 `socat`：

```bash
socat TCP-LISTEN:13389,bind=127.0.0.1,reuseaddr,fork TCP:192.168.1.20:3389 &
```

再手动测试 SSH 反向隧道：

```bash
ssh -N -T \
  -i /root/.ssh/rdptunnel_ed25519 \
  -o BatchMode=yes \
  -o StrictHostKeyChecking=yes \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 \
  -o ServerAliveCountMax=3 \
  -R 127.0.0.1:23389:127.0.0.1:13389 \
  rdptunnel@203.0.113.10
```

在 VPS 上确认监听：

```bash
ss -lntp | grep 23389
```

应只看到 `127.0.0.1:23389`。确认后 `Ctrl+C` 停止手动测试。

## 4A. Alpine / OpenRC 安装

复制模板并修改其中的占位符：

```bash
install -m 0755 deploy/bridge-linux/rdp-tunnel.openrc /etc/init.d/rdp-tunnel
# 编辑 /etc/init.d/rdp-tunnel：替换 203.0.113.10 等占位符

install -m 0755 deploy/bridge-linux/rdp-proxy.start /etc/local.d/rdp-proxy.start
install -m 0755 deploy/bridge-linux/rdp-proxy.stop  /etc/local.d/rdp-proxy.stop
# 编辑 /etc/local.d/rdp-proxy.start：替换 192.168.1.20 为 Windows 局域网 IP；按需调整端口

rc-update add local default
rc-update add rdp-tunnel default
rc-service rdp-tunnel start
```

`local` 服务会执行 `/etc/local.d/*.start`，从而启动 `socat`。确认：

```bash
rc-service local status
rc-service rdp-tunnel status
ps | grep -E 'socat|ssh'
netstat -lnt | grep 13389
tail -f /var/log/rdp-tunnel.log
```

`rdp-tunnel` 使用 `supervise-daemon` 管理，SSH 断开后会自动拉起。

## 4B. Debian / Ubuntu / systemd 安装

```bash
sudo install -m 0644 deploy/bridge-linux/rdp-tunnel.service /etc/systemd/system/rdp-tunnel.service
sudo nano /etc/systemd/system/rdp-tunnel.service  # 替换 203.0.113.10
sudo systemctl daemon-reload
sudo systemctl enable --now rdp-tunnel
```

`systemd` 版本没有配套的 socat 单元文件，可新建 `/etc/systemd/system/rdp-proxy.service`：

```ini
[Unit]
Description=Loopback socat forwarder to Windows RDP
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:13389,bind=127.0.0.1,reuseaddr,fork TCP:192.168.1.20:3389
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now rdp-proxy
```

确认：

```bash
systemctl status rdp-tunnel rdp-proxy --no-pager
ss -lntp | grep 13389
```

## 5. 验证链路

在 Linux 桥主机上：

```bash
# socat 应在 127.0.0.1:13389 监听
ss -lntp | grep 13389

# SSH 反向隧道应在 VPS 23389 监听；在 VPS 上：
ss -lntp | grep 23389
```

在 VPS 上把开关打开后，再验证端到端：

```bash
# 用 Port 测试 RDP 端口是否可连（不需要真的登录）
nc -vz rdp.example.com 33890
```

更完整的端到端验证步骤见 [verification.md](verification.md)。

## 6. 资源占用参考

在 2 核 ARMv7、约 496 MiB 内存的 Alpine 小设备上实测（2026-12-17，空闲状态）：

| 进程 | RSS |
|---|---:|
| `supervise-daemon` | 约 220 kB |
| `ssh -N` | 约 2.7 MB |
| `socat` | 约 1.3 MB |
| 合计 | 约 4.2 MB |

空闲时 CPU 占用约 0%。实际数值随发行版、SSH 版本和连接数量变化，但整体很轻。

## 7. 说明

- 被控 Windows 看到的 RDP 来源 IP 会是 Linux 桥的局域网 IP（例如 `192.168.1.10`），不是外网设备 IP；
- 不需要在路由器上做 3389 端口映射；
- 不需要 Tailscale/Headscale；如果之前配过相关自动启动项，确认它们不会再占用资源或冲突；
- 如果桥主机的 SSH 连接长期不稳定，可检查 `ServerAliveInterval`、`ServerAliveCountMax` 与 `supervise-daemon` 的 `--respawn-delay`；
- 不要把 `/root/.ssh/rdptunnel_ed25519` 提交到 Git 或复制到公开场所。
