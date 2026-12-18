# Home Linux bridge deployment

[简体中文](../bridge-linux.md)

The home Linux bridge is an always-on small Linux device — for example a NAS, Raspberry Pi, software router, old PC, or mini PC. Any Linux that can run an OpenSSH client and `socat` will do. The mainline in this repository uses Alpine/OpenRC as the example and also provides a systemd unit.

## What it does

1. Opens an outbound SSH reverse tunnel to the VPS: `VPS 127.0.0.1:23389` → local `127.0.0.1:13389`;
2. Runs `socat` on local loopback `127.0.0.1:13389`, forwarding to the LAN Windows host's `3389`;
3. Reconnects automatically after disconnects and starts at boot;
4. Never listens on a LAN address and opens no inbound port on the router.

## 1. Install dependencies

Alpine:

```sh
apk add --no-cache openssh-client socat
```

Debian / Ubuntu:

```bash
sudo apt update
sudo apt install -y openssh-client socat
```

## 2. Generate a dedicated SSH key

On the Linux bridge host:

```bash
ssh-keygen -t ed25519 -f /root/.ssh/rdptunnel_ed25519 -N "" -C "on-demand-rdp-bridge"
chmod 600 /root/.ssh/rdptunnel_ed25519
cat /root/.ssh/rdptunnel_ed25519.pub
```

Append the public key to `/home/rdptunnel/.ssh/authorized_keys` on the VPS with restrictions in front (see step 3 of [vps-setup.md](vps-setup.md)):

```text
restrict,port-forwarding,permitlisten="127.0.0.1:23389" ssh-ed25519 AAAA... on-demand-rdp-bridge
```

After generating the key, add the VPS host key to the bridge's `known_hosts`. `StrictHostKeyChecking=yes` will not accept an unknown host key automatically:

```bash
ssh-keyscan -H 203.0.113.10 >> /root/.ssh/known_hosts
chmod 600 /root/.ssh/known_hosts
```

Verify the fingerprint from `ssh-keyscan` through the VPS console or another trusted channel before using it.

## 3. Test the tunnel

First start `socat` manually on the Linux bridge host:

```bash
socat TCP-LISTEN:13389,bind=127.0.0.1,reuseaddr,fork TCP:192.168.1.20:3389 &
```

Then test the SSH reverse tunnel manually:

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

Confirm the listener on the VPS:

```bash
ss -lntp | grep 23389
```

You should see only `127.0.0.1:23389`. Press `Ctrl+C` to stop the manual test.

## 4A. Alpine / OpenRC installation

Copy the templates and replace the placeholders:

```bash
install -m 0755 deploy/bridge-linux/rdp-tunnel.openrc /etc/init.d/rdp-tunnel
# Edit /etc/init.d/rdp-tunnel: replace 203.0.113.10 and other placeholders

install -m 0755 deploy/bridge-linux/rdp-proxy.start /etc/local.d/rdp-proxy.start
install -m 0755 deploy/bridge-linux/rdp-proxy.stop  /etc/local.d/rdp-proxy.stop
# Edit /etc/local.d/rdp-proxy.start: replace 192.168.1.20 with the Windows LAN IP; adjust ports if needed

rc-update add local default
rc-update add rdp-tunnel default
rc-service rdp-tunnel start
```

The `local` service runs `/etc/local.d/*.start`, which starts `socat`. Confirm:

```bash
rc-service local status
rc-service rdp-tunnel status
ps | grep -E 'socat|ssh'
netstat -lnt | grep 13389
tail -f /var/log/rdp-tunnel.log
```

`rdp-tunnel` is supervised by `supervise-daemon`; if SSH disconnects, it is restarted automatically.

## 4B. Debian / Ubuntu / systemd installation

```bash
sudo install -m 0644 deploy/bridge-linux/rdp-tunnel.service /etc/systemd/system/rdp-tunnel.service
sudo nano /etc/systemd/system/rdp-tunnel.service  # replace 203.0.113.10
sudo systemctl daemon-reload
sudo systemctl enable --now rdp-tunnel
```

The systemd version does not ship a matching socat unit. Create `/etc/systemd/system/rdp-proxy.service`:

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

Confirm:

```bash
systemctl status rdp-tunnel rdp-proxy --no-pager
ss -lntp | grep 13389
```

## 5. Verify the chain

On the Linux bridge host:

```bash
# socat should listen on 127.0.0.1:13389
ss -lntp | grep 13389

# The SSH reverse tunnel should listen on VPS port 23389; on the VPS:
ss -lntp | grep 23389
```

After enabling the switch on the VPS, verify end to end:

```bash
# Probe the RDP port without completing a login
nc -vz rdp.example.com 33890
```

For the full end-to-end checklist see [verification.md](verification.md).

## 6. Resource usage reference

Measured on a small 2-core ARMv7 Alpine device with about 496 MiB RAM (2026-12-17, idle):

| Process | RSS |
|---|---:|
| `supervise-daemon` | about 220 kB |
| `ssh -N` | about 2.7 MB |
| `socat` | about 1.3 MB |
| Total | about 4.2 MB |

Idle CPU usage is about 0%. Actual numbers vary with distribution, SSH version, and connection count, but the footprint stays very small.

## 7. Notes

- The controlled Windows host sees the RDP source IP as the Linux bridge's LAN IP (for example `192.168.1.10`), not the remote client's public IP;
- No 3389 port forwarding on the router is needed;
- Tailscale/Headscale is not required; if you previously configured autostart entries for them, make sure they no longer consume resources or conflict;
- If the bridge's SSH connection is unstable, inspect `ServerAliveInterval`, `ServerAliveCountMax`, and `supervise-daemon`'s `--respawn-delay`;
- Never commit `/root/.ssh/rdptunnel_ed25519` to Git or copy it to public places.
