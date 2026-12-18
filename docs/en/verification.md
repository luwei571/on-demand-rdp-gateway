# Verification checklist

[简体中文](../verification.md)

Examples use `rdp.example.com`, VPS `203.0.113.10`, and Windows `192.168.1.20`. Walk through the steps in order and record the observed result for each.

## 0. Pre-flight checks

On the VPS:

```bash
systemctl is-active rdp-switch
nginx -t
curl -fsS https://rdp.example.com/health
```

On the Linux bridge:

```bash
ps | grep -E 'socat|ssh'
# On systemd:
# systemctl status rdp-tunnel rdp-proxy --no-pager
```

On Windows, confirm RDP is listening on 3389 and another LAN device can connect directly to `192.168.1.20:3389`.

## 1. Default closed state

Expected:

- `ss -lntp | grep 33890` on the VPS prints nothing;
- External `nc -vz rdp.example.com 33890` fails (timeout or refused);
- `https://rdp.example.com/health` returns `{"status":"pass","service":"rdp-gate"}`;
- An unauthenticated browser gets 401 on both `https://rdp.example.com/` and `/rdp-switch/`;
- After login, the switch page shows "gateway closed".

If `33890` is listening while closed, check for leftover stream config files, whether Nginx reloaded successfully, and whether another process occupies 33890.

## 2. Management page and API

After logging in with a browser:

1. The home page shows health OK;
2. Click "Open RDP gateway switch" to enter `/rdp-switch/`;
3. The page shows status, countdown, connection info, and three buttons.

From the command line:

```bash
curl -u admin https://rdp.example.com/rdp-switch/api/status
```

Expected JSON includes `"enabled": false, "listening": false, "port": 33890, "ttl": 3600`.

## 3. Enable the gateway

Click "Enable gateway" or call the API:

```bash
curl -u admin -X POST \
  -H 'X-Requested-With: rdp-switch' \
  -H 'Content-Type: application/json' \
  -d '{"action":"on"}' \
  https://rdp.example.com/rdp-switch/api/switch
```

Expected:

- Response contains `ok: true`, `enabled: true`, `listening: true`;
- The switch page shows "gateway enabled" with remaining time;
- `ss -lntp | grep 33890` on the VPS shows Nginx listening;
- `/etc/nginx/stream.d/rdp-tunnel.conf` exists on the VPS and contains `listen 33890; proxy_pass 127.0.0.1:23389;`.

## 4. End-to-end RDP

1. On the remote Windows machine, connect with `mstsc` to `rdp.example.com:33890` (or `203.0.113.10:33890`);
2. Enter the Windows username/password and complete NLA login;
3. If it fails, check the chain segment by segment.

| Checkpoint | Command / location | Expected |
|---|---|---|
| VPS public listener | `ss -lntp \| grep 33890` | Nginx listening |
| VPS reverse-tunnel listener | `ss -lntp \| grep 23389` | `127.0.0.1:23389` |
| Bridge socat | `ss -lntp \| grep 13389` | `127.0.0.1:13389` |
| Bridge to Windows RDP | `nc -vz 192.168.1.20 3389` (on the bridge) | succeeded |
| Windows firewall | `netsh advfirewall firewall show rule name="RDP-LAN-Allow"` | Enabled, RemoteIP is the LAN/VPN subnet |
| Direct LAN access | Win11 on the LAN connects to `192.168.1.20:3389` | Succeeds without enabling the switch |

## 5. Extend and disable

- Click "Extend 60 minutes"; `expires_at` should move forward by about 3600 seconds;
- Click "Disable gateway"; `enabled=false`, `listening=false`, and `ss | grep 33890` prints nothing;
- After disabling, a new external `mstsc` or `nc` connection to 33890 should fail. An established RDP session may not drop immediately; that is expected. It cannot reconnect once dropped.

## 6. TTL auto-close

To shorten the wait in a test environment, temporarily set `TTL_SECONDS` to `120` and restart the service:

```bash
sudo systemctl restart rdp-switch
```

Enable the gateway and wait past the TTL. Expected:

- `journalctl -u rdp-switch` logs `RDP switch auto-disabled`;
- `ss -lntp | grep 33890` prints nothing;
- Refreshing the switch page shows disabled.

Restore `TTL_SECONDS` to `3600` and restart the service after testing.

## 7. Auto-recovery

- On the bridge run `killall ssh` (or stop and start `rdp-tunnel`) and confirm `supervise-daemon` reconnects within seconds and `23389` reappears on the VPS;
- Reboot the bridge and confirm `rdp-tunnel` and `socat` start at boot;
- On the VPS run `systemctl restart rdp-switch`; expected: the service forces the gateway closed on startup (`ss` shows no 33890) and state becomes disabled;
- Reboot the VPS and confirm Nginx and `rdp-switch` start automatically, closed by default.

## 8. Security checks

- `/` and `/rdp-switch/` return 401 without Basic Auth;
- POST `/api/switch` without `X-Requested-With: rdp-switch` returns 403;
- On the VPS, `23389` and `9393` do not listen on public addresses;
- On the bridge, `13389` listens on `127.0.0.1` only;
- On Windows, the built-in Remote Desktop firewall rules are disabled on the Public profile;
- From a non-allowed subnet (for example a phone hotspot, if reachable), Windows port 3389 is unreachable;
- Run a sensitive-value scan on the repository: search for your real VPS IP, domain, LAN addresses, hostnames, and usernames and confirm there are no hits (do not commit the real values as part of the check itself).

## 9. Resource usage (optional)

Record idle usage on the Linux bridge host:

```bash
ps -o pid,rss,vsz,comm -C ssh,socat,supervise-daemon
```

Reference: combined RSS of the three processes is on the order of 4 MB, with 0% idle CPU.

## 10. Option C: extra verification for the Win7 lightweight agent

Applies when `deploy/windows/agent/rdp-agent.exe` replaces the Linux bridge. VPS `rdp-switch` and switch-page checks still follow sections 1–8.

### 10.1 Build and files

```bash
cd deploy/windows/agent
GOOS=windows GOARCH=amd64 go vet ./...
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
```

Expected: a single `rdp-agent.exe` (about 4 MB); `rdp-agent.exe -version` prints `rdp-agent 0.1.0`.

### 10.2 Keys, host fingerprint, and service

```bat
rdp-agent.exe -keygen -out C:\ProgramData\RdpAgent\agent_ed25519 -listen-addr 127.0.0.1:23389
rdp-agent.exe -fetch-hostkey -host 203.0.113.10 -ssh-port 22 -out C:\ProgramData\RdpAgent\known_hosts
```

Expected:

- `agent_ed25519.pub` starts with `restrict,port-forwarding,permitlisten="127.0.0.1:23389"`;
- That line has been appended to `/home/rdptunnel/.ssh/authorized_keys` on the VPS;
- The `known_hosts` fingerprint matches the VPS host-key fingerprint;
- After `install-agent.ps1`, `sc query RdpAgent` reports `RUNNING`.

### 10.3 Tunnel and end-to-end

1. Foreground test `rdp-agent.exe -console -config C:\ProgramData\RdpAgent\agent.json`; the log shows `connected to ... remote tunnel 127.0.0.1:23389`;
2. On the VPS, `ss -lntp | grep 23389` shows only `127.0.0.1:23389`;
3. The Linux bridge's `rdp-tunnel` is stopped (otherwise 23389 conflicts);
4. After enabling the switch, a remote `mstsc` connects to `rdp.example.com:33890` successfully;
5. Win7 `agent.log` shows `forwarding connection to 127.0.0.1:3389`;
6. After disabling the switch, new connections fail; behavior of established sessions matches the mainline;
7. Reboot Win7: the service starts automatically and restores the tunnel; temporarily drop the VPS SSH connection and the Agent reconnects with 3–60 second backoff;
8. The Agent adds no new inbound listening port on Win7 (`netstat -ano | findstr LISTENING` shows only pre-existing services; 3389 remains restricted by the hardening rules).
