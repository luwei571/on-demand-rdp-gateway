# VPS-side deployment

[简体中文](../vps-setup.md)

The examples assume: Debian/Ubuntu Linux, Nginx installed with the `stream` module, systemd, and domain `rdp.example.com`. Adjust package names and paths for other distributions.

## 1. Prepare DNS and ports

- Point the A record of `rdp.example.com` at the VPS public IP (for example `203.0.113.10`);
- Allow inbound `80/tcp`, `443/tcp`, and `33890/tcp` in the cloud security group / firewall;
- **Do not** allow `23389` or `9393`; restrict `22/tcp` to your management IP;
- Public `33890` should be bound by Nginx only while the switch is ON; nothing else should occupy it.

## 2. Install base packages

Debian / Ubuntu:

```bash
sudo apt update
sudo apt install -y nginx-full python3 curl apache2-utils certbot
```

Confirm Nginx ships the `stream` module:

```bash
nginx -V 2>&1 | tr ' ' '\n' | grep -E 'with-stream|stream_module'
```

If nothing is printed, install an Nginx package with `stream` or load the dynamic module; otherwise `nginx -t` in step 5 will fail.

## 3. Create the restricted tunnel user

On the VPS:

```bash
sudo useradd -r -m -d /home/rdptunnel -s /usr/sbin/nologin rdptunnel
sudo -u rdptunnel mkdir -p /home/rdptunnel/.ssh
sudo chmod 700 /home/rdptunnel/.ssh
sudo touch /home/rdptunnel/.ssh/authorized_keys
sudo chmod 600 /home/rdptunnel/.ssh/authorized_keys
```

Then generate a dedicated key on the Linux bridge host and append its public key to the VPS `authorized_keys` with restrictions on the whole line:

```text
restrict,port-forwarding,permitlisten="127.0.0.1:23389" ssh-ed25519 AAAA... bridge-key-comment
```

Notes:

- `restrict` disables pty, X11, agent forwarding, etc., and `port-forwarding` re-enables only port forwarding;
- `permitlisten` limits the reverse port this key may bind to `127.0.0.1:23389`;
- If the VPS OpenSSH is older than 7.8 and does not support `permitlisten`, upgrade OpenSSH or drop that option and rely on user permissions plus loopback binding.

Recommended settings in `/etc/ssh/sshd_config`:

```text
GatewayPorts no
AllowTcpForwarding remote
ClientAliveInterval 30
ClientAliveCountMax 3
```

Apply:

```bash
sudo sshd -t && sudo systemctl reload sshd
```

## 4. Install the switch service files

From the repository root (or after uploading the repository to the VPS):

```bash
sudo sh deploy/vps/install.sh
```

The script installs:

| File | Destination |
|---|---|
| `deploy/vps/rdp-switch.py` | `/opt/rdp-gateway/rdp-switch.py` |
| `deploy/vps/rdp-switch.service` | `/etc/systemd/system/rdp-switch.service` |
| `deploy/vps/web/index.html` | `/var/www/rdp-gateway/index.html` |
| `deploy/vps/web/rdp-switch.html` | `/var/www/rdp-gateway/rdp-switch.html` |
| `.env.example` | `/etc/rdp-gateway/config.env` (first install only) |

Edit the configuration:

```bash
sudo nano /etc/rdp-gateway/config.env
```

At minimum adjust:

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

## 5. Nginx stream entry

Make sure the top level of `/etc/nginx/nginx.conf` (same level as `events {}` / `http {}`, not inside `http {}`) contains:

```nginx
stream {
    include /etc/nginx/stream.d/*.conf;
}
```

If this is the first time enabling `stream {}`, see the notes in `deploy/vps/nginx-rdp-stream.conf.example`. `rdp-switch.py` dynamically creates and removes `/etc/nginx/stream.d/rdp-tunnel.conf`, so the directory must exist.

## 6. Nginx HTTPS site

Copy the example and edit it:

```bash
sudo cp deploy/vps/nginx-rdp-site.conf.example /etc/nginx/conf.d/rdp-gateway.conf
```

Required edits:

- Change both `server_name` directives to `rdp.example.com`;
- Point `ssl_certificate` / `ssl_certificate_key` at the real certificate paths;
- If no certificate exists yet, obtain one first with certbot's webroot or standalone mode;
- On Nginx older than 1.25, replace `http2 on;` with `listen 443 ssl http2;` and delete the standalone `http2 on;` line.

Obtain a certificate (port 80 must be reachable):

```bash
sudo mkdir -p /var/www/rdp-gateway-acme
sudo certbot certonly --webroot -w /var/www/rdp-gateway-acme -d rdp.example.com
```

> If the HTTPS server has no certificate during the first request, temporarily enable only the HTTP server, obtain the certificate, then enable the HTTPS configuration.

Create Basic Auth credentials:

```bash
sudo htpasswd -c /etc/nginx/.rdp_switch_htpasswd admin
sudo chown root:www-data /etc/nginx/.rdp_switch_htpasswd
sudo chmod 640 /etc/nginx/.rdp_switch_htpasswd
```

The Nginx worker user differs across distributions (`nginx` or `www-data`); a wrong group causes 403. Check the `user` directive in `/etc/nginx/nginx.conf`.

Validate and reload:

```bash
sudo nginx -t
sudo systemctl reload nginx
```

If `nginx -t` warns or errors about `stream`, check the stream module and include position first.

## 7. Start the switch service

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now rdp-switch
sudo systemctl status rdp-switch --no-pager
```

Check health:

```bash
curl -fsS https://rdp.example.com/health
# {"status":"pass","service":"rdp-gate"}
```

At this point `ss -lntp | grep 33890` should print nothing (closed by default).

View logs:

```bash
journalctl -u rdp-switch -f
```

## 8. Test the switch via API

```bash
curl -u admin https://rdp.example.com/rdp-switch/api/status

curl -u admin -X POST \
  -H 'X-Requested-With: rdp-switch' \
  -H 'Content-Type: application/json' \
  -d '{"action":"on"}' \
  https://rdp.example.com/rdp-switch/api/switch
```

After `on`:

```bash
ss -lntp | grep 33890
# Expected: nginx listening on 0.0.0.0:33890
```

Once the Linux bridge and Windows side are ready, connect from a remote machine with `mstsc` to `203.0.113.10:33890` or `rdp.example.com:33890`. Remember to close the switch after testing:

```bash
curl -u admin -X POST \
  -H 'X-Requested-With: rdp-switch' \
  -H 'Content-Type: application/json' \
  -d '{"action":"off"}' \
  https://rdp.example.com/rdp-switch/api/switch
```

## 9. Troubleshooting

- **`/health` returns 404**: site config not active or `server_name` mismatch; check `nginx -t`, reload, and DNS.
- **Switch page returns 401**: wrong Basic Auth credentials or file permissions.
- **Switch page returns 403**: the Nginx worker cannot read `.rdp_switch_htpasswd` or the web root.
- **Enable fails with `nginx -t failed`**: stream directory/module/include not configured correctly; check `journalctl -u rdp-switch -n 30`.
- **33890 still not listening after enabling**: check `ss -lntp`, `journalctl -u rdp-switch`, and `nginx -T | grep -A5 33890` together.
- **33890 connects but RDP hangs**: the Linux bridge's SSH reverse tunnel or `socat` is not running; on the bridge host check `rc-service rdp-tunnel status` and `ps | grep socat`.
