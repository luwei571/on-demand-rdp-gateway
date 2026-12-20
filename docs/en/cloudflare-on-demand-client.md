# Cloudflare edition 1.3.0: one-click launch, on-demand client, and agent status

> Version: 1.3.0. Implementation:
> - `deploy/cloudflare/rdp-switch-cf.py`
> - `deploy/cloudflare/web/rdp-switch.html`
> - `deploy/cloudflare/windows-client/`
>
> For the base deployment (two tunnels, Access applications, switch service), see [cloudflare-tunnel.md](cloudflare-tunnel.md). This document covers what 1.3.0 adds: opening the Windows desktop from a single button on the switch page, starting the controller-side `cloudflared` only when needed, and stopping it when the RDP window closes.

## 1. What 1.3.0 solves

Version 1.2.0 already gives you a web switch for the RDP tunnel connector, but opening `mstsc` on the controlling machine still required three manual steps: run `cloudflared access rdp`, wait for it to listen on `13389`, then run `mstsc /v:localhost:13389`. Turning `cloudflared access rdp` into a startup item works, but leaves a resident process consuming memory all day.

Version 1.3.0 moves that controller-side flow behind the page button:

- **One button**: a green **"Enable and open Win7 desktop"** button calls `/api/switch` to enable the 60-minute path, waits until `cloudflared-rdp` is ready, then navigates to the custom protocol `win7rdp:connect`.
- **On-demand start**: the `win7rdp:` handler runs `open-win7-rdp.ps1` on the controlling Windows machine. The script checks whether `127.0.0.1:13389` is already listening; only if not does it start `cloudflared access rdp` hidden (authenticated with a Cloudflare Access service token, so no browser login prompt), wait for the port, then start `mstsc`.
- **Stop on exit**: while `mstsc` is open the script posts a heartbeat to the switch service every 25 seconds; when `mstsc` exits, it terminates the `cloudflared` process it started. There is no startup entry and no resident `cloudflared` on the controller.
- **Visible status**: the switch page adds a **"Win11 cloudflared process"** row showing either "not running (started on demand when clicking Enable and open)" or "running · PID x · uptime mm:ss", refreshed every 5 seconds.
- **Fallback download**: `GET /win7.rdp` returns a ready-to-use `.rdp` file, and the page exposes a "Download Win7.rdp" link for manual connection to `localhost:13389`.
- **Service token**: both the RDP hostname and the switch-page Access application support Cloudflare Access Service Auth, so the controller can call them unattended without interactive one-time PIN login.

## 2. Data flow

```text
[Remote Win11 browser]
  | 1. Open https://switch.example.com/ (Access email login)
  | 2. Click "Enable and open Win7 desktop"
  v
[Cloudflare Access] --> [cloudflared-switch] --> [rdp-switch-cf.py :9393]
                                                       |
                                                       | starts cloudflared-rdp
                                                       v
                                           rdp.example.com connector online
                                                       |
  | 3. Page polls /api/status until connector=true
  | 4. Browser navigates to win7rdp:connect
  v
[Win11 controller]
  +- open-win7-rdp.ps1
       |- checks whether 127.0.0.1:13389 is listening
       |- if not: starts cloudflared-rdp.cmd hidden (with service token)
       |- starts mstsc /v:localhost:13389
       |- every 25s while running: POST /api/agent-status (heartbeat)
       +- when mstsc exits: stops cloudflared, POSTs running=false
                    |
                    v
       Cloudflare Access (service token) --> rdp.example.com --> rdp-switch tunnel
                    v
             Home Win7:3389
```

No new always-on process is needed on the home side: `cloudflared-switch` + `rdp-switch-cf` stay always on, and `cloudflared-rdp` remains on demand. On the controller, `cloudflared access rdp` exists only while the desktop session is actually open.

## 3. Prerequisites

- Base 1.2.0 deployment from [cloudflare-tunnel.md](cloudflare-tunnel.md) is working (switch page and both tunnels verified).
- Controller runs Windows 10/11 (PowerShell 5+ with `Get-NetTCPConnection` and `Invoke-RestMethod`).
- `cloudflared.exe` is available on the controller (same or close version to the one on the Linux device).
- The controlled Win7 host is hardened per [windows-rdp-hardening.md](windows-rdp-hardening.md) (NLA + TLS).

## 4. Home Linux device update

### 4.1 Update server files

Copy the two repository files to the Linux device:

```bash
install -m 0755 deploy/cloudflare/rdp-switch-cf.py /usr/local/bin/rdp-switch-cf.py
install -m 0644 deploy/cloudflare/web/rdp-switch.html /var/www/rdp-gateway-cf/rdp-switch.html
```

### 4.2 Configure `AGENT_TOKEN`

Edit `/etc/rdp-gateway-cf/config.env` and append a long random value:

```bash
AGENT_TOKEN=replace-with-at-least-32-random-characters
```

Generate one with:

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

Verify the API:

```bash
curl -s http://127.0.0.1:9393/api/status
```

The JSON response should now contain an `agent` object (before any report: `running=false`, `fresh=false`).

When `AGENT_TOKEN` is empty, `/api/agent-status` does not validate `X-Agent-Token`. Set it in production. The endpoint is still behind Cloudflare Access; `AGENT_TOKEN` is a second local check.

## 5. Cloudflare Access: service token

The controller script calls two hosts unattended:

- `POST https://switch.example.com/api/agent-status` (status report);
- `https://rdp.example.com` through `cloudflared access rdp` (RDP tunnel).

Create one Cloudflare Access **Service Token** and add it to both Access applications.

### 5.1 Create the service token

Zero Trust dashboard → **Access controls** → **Service Auth** → **Service tokens** → **Create service token**:

- Name example: `win-rdp-gateway-client`;
- Copy the `Client ID` (looks like `xxxxxxxx.access`) and `Client Secret` immediately; the secret is shown only once;
- Do not commit them to Git; store them in a restricted-ACL file on the controller.

### 5.2 Add a Service Auth policy to both Access applications

Open both applications:

1. The switch page application (`switch.example.com`);
2. The RDP application (`rdp.example.com`).

Add a policy to each:

- Action: **Service Auth** (`non_identity`);
- Include: **Service Token** → select the token created above;
- Keep the existing Allow email policy for interactive browser login.

If you add the service token only to the RDP application and not the switch-page application, `POST /api/agent-status` receives an Access login redirect and fails, and the page will keep showing the process as not running.

## 6. Controller Windows setup

Use a fixed folder such as `C:\rdp-tools\`. The repository provides sanitized templates under `deploy/cloudflare/windows-client/`:

| Repository file | Name on controller | Purpose |
|---|---|---|
| `agent-config.example.json` | `agent-config.json` | Service token, `AGENT_TOKEN`, status URL |
| `cloudflared-rdp.cmd.example` | `cloudflared-rdp.cmd` | Sets `TUNNEL_SERVICE_TOKEN_ID/SECRET` and runs `cloudflared access rdp` |
| `open-win7-rdp.ps1` | `open-win7-rdp.ps1` | On-demand start, `mstsc`, heartbeat, cleanup |
| `register-protocol.ps1` | `register-protocol.ps1` | Registers the per-user `win7rdp:` protocol |

Put `cloudflared.exe` in the same folder. Final layout:

```text
C:\rdp-tools\
├─ cloudflared.exe
├─ cloudflared-rdp.cmd
├─ agent-config.json
├─ open-win7-rdp.ps1
└─ register-protocol.ps1
```

### 6.1 Edit `cloudflared-rdp.cmd`

```bat
@echo off
set "TUNNEL_SERVICE_TOKEN_ID=YOUR_CLIENT_ID.access"
set "TUNNEL_SERVICE_TOKEN_SECRET=YOUR_CLIENT_SECRET"
"%~dp0cloudflared.exe" access rdp --hostname rdp.example.com --url rdp://localhost:13389 --logfile "%~dp0cloudflared-access.log" --loglevel info
```

Replace `rdp.example.com` with your RDP hostname; keep `13389` consistent with `LOCAL_ACCESS_PORT` on the Linux device.

### 6.2 Edit `agent-config.json`

```json
{
  "cf_client_id": "YOUR_CLIENT_ID.access",
  "cf_client_secret": "YOUR_CLIENT_SECRET",
  "agent_token": "same value as AGENT_TOKEN in the Linux config.env",
  "status_url": "https://switch.example.com/api/agent-status"
}
```

Replace `status_url` with your switch-page hostname.

### 6.3 Register the `win7rdp:` protocol

In PowerShell on the controller:

```powershell
cd C:\rdp-tools
powershell -NoProfile -ExecutionPolicy Bypass -File .\register-protocol.ps1
```

The script writes only `HKCU\Software\Classes\win7rdp`; no administrator rights and no startup entry are required. Re-run it after moving the folder so the recorded script path is updated.

### 6.4 Tighten file ACLs (recommended)

`cloudflared-rdp.cmd` and `agent-config.json` contain the service token and `AGENT_TOKEN`. Restrict them to the current user, SYSTEM, and Administrators. Administrator PowerShell example:

```powershell
$dir = 'C:\rdp-tools'
foreach ($f in 'cloudflared-rdp.cmd','agent-config.json','open-win7-rdp.ps1') {
    $p = Join-Path $dir $f
    icacls $p /inheritance:r
    icacls $p /grant:r "$($env:USERNAME):(R)" 'SYSTEM:(R)' 'Administrators:(R)'
}
```

If you previously created a startup shortcut, remove it; 1.3.0 does not use `CloudflaredAccessRDP.lnk` or any always-on scheduled task.

### 6.5 If an always-on startup item exists

- Remove `CloudflaredAccessRDP.lnk` from the Startup folder;
- Remove any script or scheduled task that runs `cloudflared access rdp` at logon;
- Confirm there is no resident `cloudflared.exe` listening on `13389` in Task Manager.

## 7. Daily use

1. Open `https://switch.example.com/` in a browser and complete Cloudflare Access login;
2. Click the green **"Enable and open Win7 desktop"** button:
   - the page calls `POST /api/switch` (`action=on`) to enable the 60-minute path;
   - it waits for `/api/status` to report `connector=true`;
   - the browser navigates to `win7rdp:connect`; accept the browser prompt to open the external app;
3. `open-win7-rdp.ps1` runs on the controller: checks/starts `cloudflared`, waits for `13389`, then starts `mstsc /v:localhost:13389`;
4. Enter the Win7 username and password in `mstsc` to see the desktop;
5. The switch-page button changes to **"Open Win7 desktop"**, and the "Win11 cloudflared process" row shows `running · PID x · uptime mm:ss`;
6. Close the `mstsc` window: the script stops the `cloudflared` it started, posts `running=false`, and the page returns to "not running";
7. If the path is still open, click **Disable path** on the page or wait for TTL auto-disable.

If the browser blocks the custom protocol, use the **"Download Win7.rdp"** fallback link: enable the path first, then double-click the downloaded `.rdp` file to connect to `localhost:13389` (this fallback does not trigger the on-demand script or status reporting).

## 8. API reference

| Endpoint | Method | Auth | Description |
|---|---|---|---|
| `/` | GET | Cloudflare Access | Switch page |
| `/win7.rdp` | GET | Cloudflare Access | Returns a generated `.rdp` file (`full address:s:localhost:<LOCAL_ACCESS_PORT>`) |
| `/api/status` | GET | Cloudflare Access | Path status plus `agent` status |
| `/api/switch` | POST | Cloudflare Access + `X-Requested-With: rdp-switch` | `action=on\|extend\|off` |
| `/api/agent-status` | POST | Cloudflare Access (service token) + `X-Agent-Token` | Controller process status report |

`agent` object in `/api/status`:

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

- Heartbeat interval is 25 seconds; updates older than 120 seconds are considered stale (`fresh=false`);
- The page treats stale state as not running, so a crashed process does not keep showing "running".

## 9. Verification checklist

- [ ] Before clicking the button, the controller has no resident `cloudflared.exe` and `127.0.0.1:13389` is not listening;
- [ ] After clicking "Enable and open Win7 desktop", `/api/status` on the Linux device reports `enabled=true` and `connector=true`;
- [ ] `cloudflared.exe` listens on `13389` on the controller, and `mstsc` opens and logs in to Win7;
- [ ] The switch page shows `Win11 cloudflared process: running · PID x · uptime mm:ss`, with the counter increasing;
- [ ] After closing `mstsc`, `cloudflared.exe` exits, `13389` closes, and the page returns to not running;
- [ ] "Download Win7.rdp" returns a file containing `full address:s:localhost:13389`;
- [ ] After rebooting the controller, no `cloudflared` auto-starts; the page button still starts it when needed;
- [ ] An email not in the Access Allow policy is rejected by Cloudflare Access.

## 10. Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| Clicking the button enables the path but `mstsc` never opens | The `win7rdp:` protocol is not registered or the folder was moved: re-run `register-protocol.ps1`; check `HKCU\Software\Classes\win7rdp\shell\open\command` |
| Browser says it cannot open the app or nothing happens | The browser blocked external protocols: allow `win7rdp:` from the address bar, or use the `.rdp` download fallback |
| `mstsc` opens but cannot connect to `localhost:13389` | Check `C:\rdp-tools\cloudflared-access.log`: invalid service token, RDP Access app missing Service Auth policy, wrong `rdp.example.com`, or the RDP tunnel is not enabled |
| Page keeps showing the Win11 cloudflared process as not running | Switch-page Access app missing Service Auth policy so `POST /api/agent-status` is intercepted; or `AGENT_TOKEN` mismatch; or wrong `status_url` |
| Page shows running but no process exists | After 120 seconds without a heartbeat it becomes stale/not running; wait for the next 5-second refresh; check whether security software blocked the script |
| `cloudflared` stays alive after closing `mstsc` | It may be an old manually started process; end the `cloudflared.exe` listening on `13389` in Task Manager and remove old startup entries |
| Downloaded `.rdp` reports bad credentials | The `.rdp` file only holds the address, not the Windows password; enter the controlled Win7 account credentials |

## 11. Security notes

- **The service token is a password**: keep `Client Secret` only in the restricted-ACL file on the controller; if leaked, rotate it in the Zero Trust dashboard and update `cloudflared-rdp.cmd` and `agent-config.json`;
- **`AGENT_TOKEN` only protects status reporting**: it is not a replacement for Cloudflare Access; do not reuse it elsewhere;
- **Keep Access policies limited to your own email and the service token**: never configure Bypass for these hostnames;
- **No resident controller process**: 1.3.0 creates no startup entry; `cloudflared` lives only for the `mstsc` session, reducing background memory use and attack surface;
- **The page remains closed by default**: the on-demand script only controls the controller-side connection and does not alter TTL or auto-disable behavior on the Linux device;
- **Sanitized repository**: all templates contain placeholders only; never commit real hostnames, emails, tokens, `AGENT_TOKEN`, or LAN IPs.