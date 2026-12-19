# Cloudflare Tunnel edition (upgrade: no VPS)

[简体中文](../cloudflare-tunnel.md)

> Version: 1.2.0. Implementation: `deploy/cloudflare/`.
>
> The mainline remains `VPS + home Linux bridge + native Windows RDP`. This document describes the **Cloudflare Tunnel upgrade**: no VPS, no static public IP, no port forwarding, and no self-managed certificates. Cloudflare provides the public entry point, HTTPS certificates, identity verification (Cloudflare Access), and the tunnel rendezvous point.

## 1. What changes compared with the mainline

| Item | Mainline (VPS) | Cloudflare Tunnel edition |
|---|---|---|
| Public entry | Your VPS public IP | Cloudflare edge (domain must be on Cloudflare) |
| HTTPS certificate | Self-managed (Let's Encrypt / self-signed) | Issued automatically by Cloudflare |
| Management auth | Nginx Basic Auth + rate limiting | Cloudflare Access (one-time email PIN / your IdP) |
| Public listener | VPS listens on `33890` only while the switch is ON | No public listening port at all; the RDP tunnel connector is started/stopped on demand |
| Always-on home device | `ssh` reverse tunnel + `socat` (or Win7 agent) | Two `cloudflared` tunnels on the same always-on Linux device |
| VPS | Required | **Not required** |
| External dependency | None (fully self-hosted) | Cloudflare network, Access identity, TLS termination, and tunnel relay |
| Resource usage | About 4 MB RSS for `ssh + socat` | `cloudflared` typically tens of MB RSS (varies by version and connections) |

Constraints that stay the same:

- The public entry is closed by default, opened from a web page when needed, and closed automatically on expiry;
- The controlled Windows host still uses only built-in RDP, and direct LAN access keeps working;
- No public IP is needed at home; no router port forwarding.

### 1.1 Two ways to reach RDP

Cloudflare Tunnel itself only delivers traffic to the home `3389`. The controlling side can connect in two ways:

**Mode A: install `cloudflared` on the controlling machine + `mstsc` (recommended, works with Windows 7)**

Install `cloudflared` (a single executable) on the controlling Windows machine (for example Windows 11), then run:

```bat
cloudflared access rdp --hostname rdp.example.com --url rdp://localhost:13389
```

- `13389` is the local loopback port on the controlling machine; it avoids colliding with the local Windows RDP service that usually owns `3389`;
- The first run opens a browser window asking you to sign in to Cloudflare Access;
- Then open `mstsc` and connect to `localhost:13389`, entering the Windows username and password;
- This carries RDP as ordinary TCP traffic and **does not depend on the server OS version** — Windows 7 SP1 works (its RDP security layer must allow TLS; the hardening script in this repository sets `SecurityLayer=2`).

**Mode B: browser-rendered RDP (nothing to install on the controlling machine)**

The controlling machine only opens `https://rdp.example.com` (or the Access App Launcher at `https://<team>.cloudflareaccess.com`) in a browser, signs in to Cloudflare Access, and the browser-based renderer displays the Windows desktop; then enter the Windows username and password.

Limitations (per Cloudflare documentation as of 2026-12):

- Uses Cloudflare's "Access for Infrastructure" model: you need a Tunnel CIDR route, an Access Target, a DNS record, and an Access application with browser-based RDP enabled;
- Cloudflare's officially listed server systems are Windows 10/11 Pro, Windows 10/11 Enterprise, Windows Server 2016/2019/2022/2025 — **Windows 7 is not included**; use Mode A when the controlled host is Win7;
- The server's RDP security layer must be **Negotiate** or **SSL**; legacy RDP-only is not supported (our hardening script sets TLS);
- Browsers: Chrome, Edge, Firefox (recent), Safari work; IE does not;
- Access policies may only be Allow / Block; Bypass and Service Auth are not supported for browser-rendered apps;
- Initial setup also requires adjusting Gateway policy precedence as described in Cloudflare's guide — more steps than Mode A.

## 2. Architecture

```text
[Remote controlling Windows 11]
  ├─ Browser: https://switch.example.com/     (Cloudflare Access login)
  │     └─ Switch page: enable / extend / disable / remaining time
  └─ Remote desktop:
       Mode A (Win7-compatible): cloudflared access rdp --hostname rdp.example.com
                                 --url rdp://localhost:13389  ->  mstsc localhost:13389
       Mode B (Win10/11 Pro etc.): browser https://rdp.example.com
              │
              ▼  HTTPS 443 (all outbound; no public IP, no port forwarding, no VPS)
┌───────────────────────────────────────────────────────────┐
│ Cloudflare Edge                                           │
│  ├─ DNS + HTTPS certificates                              │
│  ├─ Cloudflare Access (identity verification)             │
│  └─ Tunnel routing: traffic reaches home only if a        │
│     connector is online                                   │
└──────────────────────────▲────────────────────────────────┘
                           │ cloudflared dials out (outbound 443 only)
┌──────────────────────────┴────────────────────────────────┐
│ Always-on Linux device at home (NAS / router / old PC)    │
│  ├─ cloudflared-switch (always on)                        │
│  │    switch.example.com -> 127.0.0.1:9393                │
│  ├─ rdp-switch-cf.py                                      │
│  │    switch API / TTL; starts/stops cloudflared-rdp      │
│  └─ cloudflared-rdp (on demand, stopped by default)       │
│       rdp.example.com -> rdp://192.168.1.20:3389          │
└──────────────────────────┬────────────────────────────────┘
                           ▼
        Home Windows host (Win7/10/11, built-in RDP 3389, NLA + TLS)
```

Roles:

| Role | Responsibility | Always on |
|---|---|---|
| Remote controlling side | Browser switch page; Mode A runs `cloudflared access rdp` + `mstsc`; Mode B only needs a browser | No |
| Cloudflare edge | DNS, HTTPS certificates, Access authentication, tunnel rendezvous and relay | Cloud service |
| Home Linux device | Two `cloudflared` tunnels + `rdp-switch-cf.py` | Yes |
| Home Windows host | Built-in RDP service (3389) | While being controlled |
| Home router | Ordinary NAT; **no** port forwarding needed | Yes |

Compared with the mainline: `ssh reverse tunnel + socat` is replaced by outbound `cloudflared` tunnels; `Nginx + rdp-switch.py` on the VPS is replaced by the Cloudflare edge plus local `rdp-switch-cf.py`.

## 3. Prerequisites

- A domain already managed by Cloudflare (full NS setup or CNAME/partial setup); examples below use `example.com`;
- Cloudflare account with Zero Trust enabled (the free plan is enough: up to 50 users, Free plan log retention up to 24 hours);
- An always-on Linux device at home (Alpine / Debian / Ubuntu, etc.) that can dial out to `443`; no public IP, no port forwarding, no VPS;
- The Linux device is on the same LAN as the Windows host and can reach `192.168.1.20:3389`;
- Windows has been hardened per [windows-rdp-hardening.md](windows-rdp-hardening.md) (NLA, TLS, `SecurityLayer=2`, firewall allowing only LAN/VPN subnets to reach 3389);
- Controlling side: Mode A needs `cloudflared` installed; Mode B needs only a supported browser.

## 4. Step 1: create two Cloudflare Tunnels

The Cloudflare Tunnel edition uses **two tunnels**:

| Tunnel | Purpose | Run policy |
|---|---|---|
| `rdp-gw-switch` | Publish the switch page (`switch.example.com` → `http://127.0.0.1:9393`) | Always on |
| `rdp-gw-rdp` | Publish RDP (`rdp.example.com` → Windows 3389) | **On demand**, stopped by default |

Two tunnels are needed because the switch page must stay online while the RDP connector is started/stopped by the switch service. When the connector is stopped, Cloudflare's edge has no healthy origin for that hostname, so new connections fail.

### 4.1 Create via CLI (recommended, reproducible)

Run on any computer with `cloudflared` installed (can also be the Linux device):

```bash
cloudflared tunnel login
cloudflared tunnel create rdp-gw-switch
cloudflared tunnel create rdp-gw-rdp
cloudflared tunnel list
cloudflared tunnel route dns rdp-gw-switch switch.example.com
cloudflared tunnel route dns rdp-gw-rdp rdp.example.com
```

Note both tunnel UUIDs and copy the credentials to the home Linux device:

```bash
install -d -m 0700 /etc/cloudflared
cp ~/.cloudflared/<SWITCH_UUID>.json /etc/cloudflared/switch.json
cp ~/.cloudflared/<RDP_UUID>.json    /etc/cloudflared/rdp.json
chmod 600 /etc/cloudflared/*.json
```

Prepare the two config files on the Linux device:

```bash
cp deploy/cloudflare/cloudflared-switch.yml.example /etc/cloudflared/switch.yml
cp deploy/cloudflare/cloudflared-rdp.yml.example    /etc/cloudflared/rdp.yml
```

Replace placeholders as noted inside each file:

- `cloudflared-switch.yml.example`: `<SWITCH_TUNNEL_UUID>` → tunnel UUID; `switch.example.com` → your management hostname (`service` stays `http://127.0.0.1:9393` unless you changed `CONTROL_PORT`);
- `cloudflared-rdp.yml.example`: `<RDP_TUNNEL_UUID>` → tunnel UUID; `rdp.example.com` → your RDP hostname; `192.168.1.20` → the Windows LAN IP.

> Mode B (browser-rendered RDP) uses a different server-side setup: Cloudflare's current guide uses a Tunnel CIDR route + Access Target instead of a public-hostname ingress. See `deploy/cloudflare/cloudflared-rdp-browser.yml.example` and section 5.2, and follow the config generated by the Cloudflare dashboard wizard.

> You can also create dashboard-managed (token) tunnels. The idea is the same, but the scripts in this repository default to local config files. If you switch to a token, replace the unit's `ExecStart` with `cloudflared tunnel run --token ...`, keep the token in a root-only file, and **never commit it**.

## 5. Step 2: protect with Cloudflare Access

The Cloudflare Tunnel edition does **not** use Nginx Basic Auth; all sign-in verification is done by Cloudflare Access. Both hostnames must have Access applications; otherwise anyone who knows the hostname can reach it.

### 5.1 Protect the switch page `switch.example.com`

Zero Trust dashboard → **Access controls** → **Applications** → **Create new application** → **Self-hosted**:

1. Domain: `switch.example.com`;
2. Access policy: Allow → **Emails** → your own email;
3. Identity provider: **One-time PIN** (email verification code) is enough;
4. Set Session Duration as appropriate (for example 24 hours).

After saving, unauthenticated visitors to `https://switch.example.com/` are redirected to the Cloudflare Access login page; only after passing email verification can they see the switch page.

### 5.2 Protect the RDP hostname `rdp.example.com`

**Mode A (client-side `cloudflared`)**

Create another Self-hosted Access application for `rdp.example.com` with a policy that Allows only your email.

When you run `cloudflared access rdp --hostname rdp.example.com --url rdp://localhost:13389` on the controlling machine, it opens a browser for Access login; the token is cached under `~/.cloudflared/` on that machine and reused later.

**Mode B (browser-rendered RDP, nothing to install on the controller)**

Follow Cloudflare's *Connect to RDP in a browser* guide (as of 2026-12):

1. **Networking → Tunnels**: confirm the RDP tunnel (`rdp-gw-rdp`) exists;
2. **Networking → Routes**: **Create route → Tunnel CIDR**, select `rdp-gw-rdp`, enter the Windows IP (for example `192.168.1.20/32`);
3. **Zero Trust → Access controls → Targets**: **Add a target** with a target hostname (for example `win-host`), IP address, and virtual network;
4. **DNS**: create a proxied DNS record for `rdp.example.com` (Cloudflare's example is an A record pointing to `240.0.0.0`, or a placeholder CNAME; for browser RDP, the DNS record only serves as the application URL — the Cloudflare RDP proxy routes to the selected target);
5. **Access application**: create a Self-hosted app for `rdp.example.com`; turn on **Allow access through browser-based RDP, SSH, or VNC sessions** and select **RDP**; choose your target in Target criteria, port `3389`; keep only Allow policies (no Bypass / Service Auth); leave "Authenticate with Cloudflare One Client" off;
6. Adjust Gateway precedence per the guide (create a `Access Infrastructure Target is Present → Allow` network policy and evaluate it before other policies);
7. To connect, open the App Launcher at `https://<team>.cloudflareaccess.com`, or navigate directly to the app's `https://rdp.example.com/rdp/<vnet-id>/<target-ip>/3389` URL; complete Access login, then enter the Windows username and password.

Again: Cloudflare's official compatibility list **does not include Windows 7**. If the controlled host is Win7, use Mode A.

Official references:

- Connect to RDP in a browser: `https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/use-cases/rdp/rdp-browser/`
- Connect to RDP with client-side cloudflared: `https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/use-cases/rdp/rdp-cloudflared-authentication/`
- Zero Trust plans and free-tier limits: `https://www.cloudflare.com/plans/zero-trust-services/`

## 6. Step 3: install the switch service on the home Linux device

### 6.1 Install dependencies

Alpine:

```sh
apk add --no-cache cloudflared python3
```

Debian / Ubuntu: install `cloudflared` following Cloudflare's official instructions, then:

```bash
sudo apt install -y python3
```

Check: `cloudflared --version`, `python3 --version`.

### 6.2 Edit configuration

```bash
install -m 0644 deploy/cloudflare/config.env.example /etc/rdp-gateway-cf/config.env
```

Edit `/etc/rdp-gateway-cf/config.env`; at minimum confirm:

| Variable | Meaning | Example |
|---|---|---|
| `CONNECTOR_MANAGER` | `systemd` or `openrc` (use `openrc` on Alpine) | `openrc` |
| `CONNECTOR_SERVICE` | Name of the on-demand RDP tunnel service | `cloudflared-rdp` |
| `CONTROL_HOST` / `CONTROL_PORT` | Loopback switch API | `127.0.0.1` / `9393` |
| `TTL_SECONDS` | Auto-disable interval | `3600` |
| `RDP_HOSTNAME` | RDP hostname shown on the switch page | `rdp.example.com` |
| `REMOTE_USER` | Windows username shown on the switch page | `WIN-HOST\Administrator` |
| `LAN_ADDR` | LAN direct address shown on the switch page | `192.168.1.20:3389` |
| `LOCAL_ACCESS_PORT` | Local port used by `cloudflared access rdp` on the controller | `13389` |
| `BROWSER_RDP` | Set to `1` when using Mode B with a supported server, otherwise `0` | `0` |
| `ACCESS_TEAM_DOMAIN` | Optional; shows the App Launcher URL on the page | `myteam.cloudflareaccess.com` |

> This file is parsed by the Python service as plain `KEY=VALUE` lines; it is not a shell script. Backslashes in `REMOTE_USER` are preserved as written.

### 6.3 Run the installer

```bash
sudo bash deploy/cloudflare/install-cloudflare.sh
```

The script will:

- Install `/usr/local/bin/rdp-switch-cf.py` and `/var/www/rdp-gateway-cf/rdp-switch.html`;
- Install three services for systemd or Alpine OpenRC:
  - `cloudflared-switch`: always on, enabled at boot;
  - `cloudflared-rdp`: **not enabled at boot and not started**; controlled only by the switch service;
  - `rdp-switch-cf`: switch control service, enabled at boot;
- If `/etc/cloudflared/switch.yml` or `rdp.yml` is missing, install files and enable services but do not start them yet.

Equivalent manual steps:

```bash
# systemd
sudo systemctl daemon-reload
sudo systemctl enable --now cloudflared-switch.service rdp-switch-cf.service
sudo systemctl disable cloudflared-rdp.service   # confirm not enabled at boot
sudo systemctl stop cloudflared-rdp.service      # confirm stopped by default
```

```sh
# Alpine / OpenRC
rc-update add cloudflared-switch default
rc-update add rdp-switch-cf default
rc-service cloudflared-switch start
rc-service rdp-switch-cf start
# Do not add cloudflared-rdp to any runlevel; confirm it is stopped
```

Check services:

```bash
systemctl status cloudflared-switch rdp-switch-cf cloudflared-rdp --no-pager
# or Alpine:
rc-service cloudflared-switch status
rc-service rdp-switch-cf status
rc-service cloudflared-rdp status

ss -lntp | grep 9393        # must show 127.0.0.1:9393 only
curl -s http://127.0.0.1:9393/api/status
```

## 7. Daily use

1. Open `https://switch.example.com/` in a browser and sign in with Cloudflare Access;
2. By default the page shows "gateway closed · tunnel connector stopped";
3. Click **Enable gateway (60 minutes)**: `rdp-switch-cf.py` starts `cloudflared-rdp`, and the page shows "gateway enabled · RDP tunnel connector running";
4. Remote desktop:
   - **Mode A**: on the controller run `cloudflared access rdp --hostname rdp.example.com --url rdp://localhost:13389` (first run opens Access login), then connect `mstsc` to `localhost:13389` with `WIN-HOST\Administrator` and the Windows password;
   - **Mode B**: open the App Launcher or the RDP app URL in a browser, pass Access, and enter the Windows credentials;
5. When done, click **Disable gateway**; it also auto-closes on expiry;
6. Click **Extend 60 minutes** if you need more time.

After disabling: `rdp-switch-cf.py` stops `cloudflared-rdp`; Cloudflare's edge has no live connector for that hostname, so new connections fail (commonly Cloudflare Error 1033 or an unavailable page). **Established RDP sessions are not guaranteed to drop immediately**; exit the client or close the local `cloudflared access` process.

Optional convenience (Mode A): create a shortcut or scheduled task for `cloudflared access rdp ...`; keep the window open during use and close it when finished.

## 8. Verification checklist

### 8.1 Closed by default

- Switch page shows "gateway closed · tunnel connector stopped";
- `systemctl is-active cloudflared-rdp` → `inactive` (OpenRC: `rc-service cloudflared-rdp status` → stopped);
- `cloudflared access rdp` or browser RDP fails (no healthy origin);
- `ss -lntp` shows no public listening port (no 33890, no 3389).

### 8.2 Access protection

- Visiting `https://switch.example.com/` or `https://rdp.example.com/` from a signed-out or private window redirects to Cloudflare Access login;
- An email not in the Allow policy is rejected;
- `http://<home/LAN address>:9393` is unreachable from outside (the service binds `127.0.0.1` only).

### 8.3 Enable / extend / disable / TTL

- After enabling, `cloudflared-rdp` is active and `/api/status` returns `enabled=true`, `connector=true`;
- Mode A completes `mstsc` login and shows the desktop; Mode B shows the desktop in a browser (if configured);
- Extending moves `expires_at` forward by about 3600 seconds;
- Disabling stops `cloudflared-rdp`, sets `connector=false`, and new connections fail;
- Temporarily set `TTL_SECONDS=120`, restart `rdp-switch-cf`, wait for expiry: the connector should stop automatically and the log should show `RDP switch auto-disabled`; restore `3600` afterwards.

### 8.4 Reboot and failure handling

- Reboot the home Linux device: `cloudflared-switch` and `rdp-switch-cf` start automatically, `cloudflared-rdp` stays stopped, and the switch page is back to closed by default;
- Kill the switch service process: after `systemctl restart rdp-switch-cf` it is closed by default again;
- Manually stop `cloudflared-rdp` and refresh the page: status shows "gateway enabled · tunnel connector not running"; click Extend or Disable to recover;
- Direct LAN RDP to `192.168.1.20:3389` still works.

### 8.5 Logs

- systemd: `journalctl -u rdp-switch-cf -u cloudflared-switch -u cloudflared-rdp -f`
- Alpine: `/var/log/rdp-switch-cf.log`, `/var/log/cloudflared-switch.log`, `/var/log/cloudflared-rdp.log`

## 9. Security and limitations

- **Third-party trust boundary**: the Cloudflare Tunnel edition hands DNS, TLS termination, identity verification, and traffic relay to Cloudflare. Choose it only if traffic through Cloudflare is acceptable; if you need full self-hosting, use the VPS mainline.
- **Access is the only entry**: both hostnames must have Access applications that Allow only your email; never configure Bypass for any hostname; enable MFA on the Cloudflare account.
- **Windows still needs hardening**: NLA + TLS, firewall limited to LAN/VPN subnets, account lockout, strong passwords. Cloudflare only delivers traffic to 3389; it does not manage the Windows password.
- **Client-side `cloudflared` is loopback-only**: `cloudflared access rdp` listens on `localhost` only and does not expose the local port to the LAN.
- **Closed by default**: `rdp-switch-cf.py` stops `cloudflared-rdp` on startup and resets state to disabled; if stopping fails it reports the error and retries every 2 seconds instead of pretending success.
- **Free plan limits**: Zero Trust Free allows up to 50 users; log retention up to 24 hours; no uptime SLA.
- **Browser-rendered compatibility**: Cloudflare's official list excludes Windows 7; use Mode A for a Win7 server.
- **Never commit secrets**: `switch.json`, `rdp.json`, `cert.pem`, tunnel tokens, real domains/IPs/usernames must not enter Git; `.gitignore` has basic exclusions.
- **Performance**: RDP traffic is relayed through Cloudflare's edge, so experience depends on your latency to the nearest Cloudflare edge and your home upload bandwidth; `cloudflared` typically uses tens of MB of RAM, notably more than the mainline's ~4 MB.

## 10. Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| RDP hostname shows Cloudflare Error 1033 / 530 | RDP tunnel connector is not running: switch is off, or `cloudflared-rdp` failed to start. Check page status, `systemctl status cloudflared-rdp`, logs |
| Switch hostname shows 502 / 1033 | `cloudflared-switch` is not running, or `switch.yml` service port differs from `CONTROL_PORT`, or `rdp-switch-cf` is not started |
| Switch page loops at Access login | Access app domain and DNS record disagree, or the policy email does not match; ensure DNS is proxied and the Access app hostname is exact |
| Mode A: `cloudflared access rdp` errors or mstsc cannot connect | Confirm the switch is on and `cloudflared-rdp` is active; confirm `rdp.yml` service points to the right Windows IP:3389; confirm local `13389` is free |
| Mode B: no browser RDP option in the Access app | Create the Tunnel CIDR route + Access Target and enable browser-based RDP as in section 5.2; Windows 7 servers are not supported |
| Mode B: black screen / auth failure | The server RDP security layer must be Negotiate or SSL; verify Windows credentials, NLA, and Cloudflare's compatibility notes |
| RDP stays connected after disabling | Stopping the connector blocks new connections only; established sessions are not dropped immediately. Exit mstsc or close local `cloudflared access` |
| Disable fails with "failed to stop connector" | Check `CONNECTOR_MANAGER` matches your init system (Alpine uses `openrc`) and service name is `cloudflared-rdp`; state stays enabled and retries automatically, never hiding the failure |
| Page shows "connector not running" after enabling | `cloudflared-rdp` exits right after start: check tunnel UUID, `credentials-file` path and permissions (600) in `/etc/cloudflared/rdp.yml` |

## 11. When to choose the Cloudflare edition vs. the VPS mainline

- **Choose Cloudflare Tunnel edition**:
  - Your domain is already on Cloudflare;
  - You do not want to maintain a VPS, public IP, certificate renewal, and Nginx;
  - You accept Cloudflare as identity provider and relay;
  - You prefer email PIN / SSO over Basic Auth;
  - The controller can install a small client (Mode A), or the controlled host is Win10/11 Pro or similar for Mode B.
- **Choose the VPS mainline**:
  - You need full self-hosting with no third-party traffic relay;
  - The controlled host is Windows 7 and the controller must install nothing (browser + `mstsc` directly to the VPS);
  - You already have a VPS and certificates.
- Both can coexist, but do not keep two paths for the same host just to add maintenance surface.