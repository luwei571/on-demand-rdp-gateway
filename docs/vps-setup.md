# VPS 端部署

以下示例假设：Ubuntu/Debian 系 Linux、Nginx 已安装并带 `stream` 模块、使用 systemd、域名为 `rdp.example.com`。其他发行版请对应替换包名和路径。

## 1. 准备域名与端口

- 把 `rdp.example.com` 的 A 记录指向 VPS 公网 IP（例如 `203.0.113.10`）；
- 云服务器安全组 / 防火墙放行入站 `80/tcp`、`443/tcp`、`33890/tcp`；
- **不要**放行 `23389`、`9393`；`22/tcp` 仅对自己的管理 IP 开放；
- 公网 `33890` 只应由 Nginx 在开关打开时监听，不要配置其他程序占用。

## 2. 安装基础软件

Debian / Ubuntu：

```bash
sudo apt update
sudo apt install -y nginx-full python3 curl apache2-utils certbot
```

确认 Nginx 带 stream 模块：

```bash
nginx -V 2>&1 | tr ' ' '\n' | grep -E 'with-stream|stream_module'
```

没有输出时，安装带 stream 的 Nginx 包或加载对应动态模块，否则第 5 步会 `nginx -t` 失败。

## 3. 创建受限隧道用户

在 VPS 上执行：

```bash
sudo useradd -r -m -d /home/rdptunnel -s /usr/sbin/nologin rdptunnel
sudo -u rdptunnel mkdir -p /home/rdptunnel/.ssh
sudo chmod 700 /home/rdptunnel/.ssh
sudo touch /home/rdptunnel/.ssh/authorized_keys
sudo chmod 600 /home/rdptunnel/.ssh/authorized_keys
```

随后在 Linux 桥主机上生成专用密钥，并把公钥追加到 VPS 的 `authorized_keys`，整行前面加限制：

```text
restrict,port-forwarding,permitlisten="127.0.0.1:23389" ssh-ed25519 AAAA... bridge-key-comment
```

说明：

- `restrict` 关闭 pty、X11、agent 转发等，仅通过 `port-forwarding` 重新允许端口转发；
- `permitlisten` 把该密钥能监听的反向端口限制为 `127.0.0.1:23389`；
- 如果 VPS 的 OpenSSH 低于 7.8 不支持 `permitlisten`，升级 OpenSSH 或去掉该选项并依赖用户权限和回环绑定。

`/etc/ssh/sshd_config` 建议保持：

```text
GatewayPorts no
AllowTcpForwarding remote
ClientAliveInterval 30
ClientAliveCountMax 3
```

修改后：

```bash
sudo sshd -t && sudo systemctl reload sshd
```

## 4. 安装开关服务文件

在本地仓库根目录执行（或把仓库上传到 VPS 后执行）：

```bash
sudo sh deploy/vps/install.sh
```

脚本会安装：

| 文件 | 安装位置 |
|---|---|
| `deploy/vps/rdp-switch.py` | `/opt/rdp-gateway/rdp-switch.py` |
| `deploy/vps/rdp-switch.service` | `/etc/systemd/system/rdp-switch.service` |
| `deploy/vps/web/index.html` | `/var/www/rdp-gateway/index.html` |
| `deploy/vps/web/rdp-switch.html` | `/var/www/rdp-gateway/rdp-switch.html` |
| `.env.example` | `/etc/rdp-gateway/config.env`（仅首次） |

编辑配置：

```bash
sudo nano /etc/rdp-gateway/config.env
```

至少修改：

```ini
PUBLIC_HOST=203.0.113.10
PUBLIC_PORT=33890
UPSTREAM_HOST=127.0.0.1
TUNNEL_PORT=23389
CONTROL_HOST=127.0.0.1
CONTROL_PORT=9393
TTL_SECONDS=3600
NGINX_BIN=/usr/sbin/nginx
NGINX_STREAM_CONF=/etc/nginx/stream.d/rdp-tunnel.conf
SWITCH_HTML=/var/www/rdp-gateway/rdp-switch.html
STATE_DIR=/var/lib/rdp-gateway
```

## 5. Nginx stream 入口

确认 `/etc/nginx/nginx.conf` 顶层（`events {}` / `http {}` 同级，不要放进 `http {}` 里面）包含：

```nginx
stream {
    include /etc/nginx/stream.d/*.conf;
}
```

如果 `stream {}` 是第一次启用，从 `deploy/vps/nginx-rdp-stream.conf.example` 查看说明。`rdp-switch.py` 会动态创建和删除 `/etc/nginx/stream.d/rdp-tunnel.conf`，目录必须存在。

## 6. Nginx HTTPS 站点

复制示例并修改：

```bash
sudo cp deploy/vps/nginx-rdp-site.conf.example /etc/nginx/conf.d/rdp-gateway.conf
```

需要修改的内容：

- `server_name` 两处改为 `rdp.example.com`；
- `ssl_certificate` / `ssl_certificate_key` 改为实际证书路径；
- 证书未申请时先用 certbot 的 webroot 或 standalone 方式获取；
- 如果 Nginx 版本低于 1.25，把 `http2 on;` 改成 `listen 443 ssl http2;` 并删除单独的 `http2 on;`。

申请证书示例（已放行 80）：

```bash
sudo mkdir -p /var/www/rdp-gateway-acme
sudo certbot certonly --webroot -w /var/www/rdp-gateway-acme -d rdp.example.com
```

> 如果首次申请前 HTTPS server 还没有证书，可临时只启用 HTTP server，申请成功后再启用 HTTPS 配置。

创建 Basic Auth：

```bash
sudo htpasswd -c /etc/nginx/.rdp_switch_htpasswd admin
sudo chown root:www-data /etc/nginx/.rdp_switch_htpasswd
sudo chmod 640 /etc/nginx/.rdp_switch_htpasswd
```

不同发行版 Nginx worker 用户可能是 `nginx` 或 `www-data`；用错组会导致 403。也可以参考 `/etc/nginx/nginx.conf` 的 `user` 指令。

校验并重载：

```bash
sudo nginx -t
sudo systemctl reload nginx
```

`nginx -t` 输出 `stream` 相关警告或错误时，先检查 stream 模块和 include 位置。

## 7. 启动开关服务

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now rdp-switch
sudo systemctl status rdp-switch --no-pager
```

验证状态：

```bash
curl -fsS https://rdp.example.com/health
# {"status":"pass","service":"rdp-gate"}
```

此时 `ss -lntp | grep 33890` 应该没有输出（默认关闭）。

查看日志：

```bash
journalctl -u rdp-switch -f
```

## 8. 用 API 验证开关

```bash
curl -u admin https://rdp.example.com/rdp-switch/api/status

curl -u admin -X POST \
  -H 'X-Requested-With: rdp-switch' \
  -H 'Content-Type: application/json' \
  -d '{"action":"on"}' \
  https://rdp.example.com/rdp-switch/api/switch
```

`on` 后：

```bash
ss -lntp | grep 33890
# 应看到 nginx 监听 0.0.0.0:33890
```

Linux 桥和 Windows 端都就绪后，用外网 `mstsc` 连接 `203.0.113.10:33890` 或 `rdp.example.com:33890`。测试完成记得：

```bash
curl -u admin -X POST \
  -H 'X-Requested-With: rdp-switch' \
  -H 'Content-Type: application/json' \
  -d '{"action":"off"}' \
  https://rdp.example.com/rdp-switch/api/switch
```

## 9. 常见问题

- **`/health` 404**：站点配置未生效或 `server_name` 不匹配；检查 `nginx -t`、reload 和 DNS。
- **开关页 401**：Basic Auth 账号/文件权限不对。
- **开关页 403**：Nginx worker 无法读取 `.rdp_switch_htpasswd` 或网站目录。
- **点击开启报 `nginx -t failed`**：stream 目录/模块/include 未配置好；看 `journalctl -u rdp-switch -n 30`。
- **开启后 33890 仍未监听**：`ss -lntp`、`journalctl -u rdp-switch`、`nginx -T | grep -A5 33890` 三项一起排查。
- **能连 33890 但 RDP 一直转圈**：Linux 桥的 SSH 反向隧道或 `socat` 未运行；去桥主机看 `rc-service rdp-tunnel status` 与 `ps | grep socat`。
