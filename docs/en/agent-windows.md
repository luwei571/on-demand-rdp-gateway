# Win7 Lightweight Agent (Option C)

[简体中文](../agent-windows.md)

This is **Option C** from the "No-NAS alternatives": the home Linux bridge's "SSH reverse tunnel + `socat`" pair collapsed into a single Windows service, `rdp-agent.exe`, running on the controlled Windows host.

It suits a general-purpose release because:

- One `.exe` + one JSON config + one private key + one `known_hosts` file. No Go/Python/.NET runtime is needed;
- No router-model dependency; no public IP, port forwarding, Tailscale, or Docker;
- The VPS side — Nginx, `rdp-switch.py`, switch page, Basic Auth, TTL — needs **no changes at all**;
- The controlling side (remote Windows) still installs nothing: browser + built-in `mstsc`;
- The controlled side adds only one Windows service that makes outbound SSH connections and opens no new inbound ports.

> Verification status: the source has passed `go vet` and a `GOOS=windows GOARCH=amd64` build with Go 1.20.14 (the last Go line that supports Windows 7); `-keygen` and `-fetch-hostkey` have been smoke-tested locally. Full service installation and a real Win7 remote session should be self-tested following the Agent section of [verification.md](verification.md) before production use.

## Architecture

```text
[Remote Windows]
  mstsc -> VPS_PUBLIC_IP:33890 (listening only while the switch is ON)
            |
[VPS]
  Nginx stream: 33890 -> 127.0.0.1:23389
  OpenSSH sshd: 127.0.0.1:23389 (created by the Agent's tcpip-forward)
            ^
            | Agent dials out to VPS over SSH (TCP 22, restricted rdptunnel key)
[Windows 7 at home]
  rdp-agent.exe (Windows service RdpAgent)
    ssh client -> tcpip-forward 127.0.0.1:23389
    accepts each forwarded connection -> dials 127.0.0.1:3389
            |
       Built-in Windows RDP (3389, NLA + TLS)
```

Differences from the mainline Linux bridge:

| Item | Mainline: Linux bridge | Option C: Win7 Agent |
|---|---|---|
| Outbound device | Home Linux bridge | The controlled Win7 host itself |
| Tunnel implementation | OpenSSH client + `socat` | SSH client and port forwarding built into `rdp-agent.exe` |
| Extra device needed | Always-on Linux device | None |
| VPS configuration | `rdptunnel` user + restricted key + `23389` | **Identical** |
| Switch / page / TTL | Existing VPS components | **Identical** |
| New inbound ports on Win7 | None | None (only connects to local `127.0.0.1:3389`) |

> `127.0.0.1:23389` on a given VPS can be occupied by only one tunnel at a time. If the Linux bridge is active, do not start the Agent simultaneously (or change the Agent's `remote_bind_port` and update the VPS switch config accordingly).

## Directory contents

```text
deploy/windows/agent/
├─ main.go               # Single-file Go source: Windows service, SSH reverse tunnel, key/host-key helpers
├─ go.mod
├─ go.sum
├─ config.example.json   # agent.json template
└─ install-agent.ps1     # Install/uninstall the Windows service (PowerShell 2.0 compatible)
```

The GitHub Actions workflow `.github/workflows/build-rdp-agent.yml` builds `rdp-agent-windows-amd64.exe` with Go 1.20.14 and uploads it as an artifact.

## 1. Prerequisites

- The VPS is already configured per [vps-setup.md](vps-setup.md) with Nginx, `rdp-switch.py`, and the restricted `rdptunnel` user;
- The controlled Win7 host has RDP enabled and hardened ([windows-rdp-hardening.md](windows-rdp-hardening.md)), and can reach `3389` over the LAN;
- Win7 can reach the VPS SSH port outbound (22/tcp by default);
- If the Linux bridge is currently using the `23389` tunnel, stop it first (for example `rc-service rdp-tunnel stop`) to avoid a port conflict;
- VPS `/home/rdptunnel/.ssh/authorized_keys` allows `permitlisten="127.0.0.1:23389"`.

## 2. Build the single-file exe

Build with **Go 1.20.x** to keep Windows 7 SP1 compatibility (Go 1.21+ no longer supports Windows 7). Go 1.20.14 is the recommended final release.

On Linux / macOS / Git Bash:

```bash
cd deploy/windows/agent
go mod download
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
```

On Windows PowerShell:

```powershell
cd deploy\windows\agent
$env:GOOS = "windows"
$env:GOARCH = "amd64"
go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
```

The output is about 4 MB after `-s -w` and depends only on Windows system DLLs, not on a Go runtime. For public distribution, consider code-signing the executable and publishing a SHA-256 checksum.

## 3. Prepare files and keys on Win7

The examples below use `C:\ProgramData\RdpAgent` as the data directory. Open an elevated CMD or PowerShell:

```bat
mkdir C:\ProgramData\RdpAgent
copy rdp-agent.exe C:\ProgramData\RdpAgent\rdp-agent.exe
cd /d C:\ProgramData\RdpAgent
```

### 3.1 Generate a dedicated SSH key

```bat
rdp-agent.exe -keygen -out C:\ProgramData\RdpAgent\agent_ed25519 -listen-addr 127.0.0.1:23389
```

This creates:

- `agent_ed25519`: an OpenSSH-format ed25519 private key;
- `agent_ed25519.pub`: a ready-to-use `authorized_keys` line with restrictions baked in, for example:

  ```text
  restrict,port-forwarding,permitlisten="127.0.0.1:23389" ssh-ed25519 AAAA... rdp-agent
  ```

Append that line to the restricted user on the VPS:

```bash
sudo -u rdptunnel sh -c 'cat >> /home/rdptunnel/.ssh/authorized_keys'
# Paste the contents of agent_ed25519.pub, press Enter, then Ctrl-D
sudo chmod 600 /home/rdptunnel/.ssh/authorized_keys
```

Make sure `permitlisten` matches `remote_bind_host:remote_bind_port` in `agent.json` (default `127.0.0.1:23389`).

### 3.2 Fetch and verify the VPS host key

```bat
rdp-agent.exe -fetch-hostkey -host 203.0.113.10 -ssh-port 22 -out C:\ProgramData\RdpAgent\known_hosts
```

The command prints the VPS SSH host-key fingerprint and writes `known_hosts`. **Before starting the service**, verify the fingerprint through the VPS console or another trusted channel, for example on the VPS:

```bash
ssh-keygen -lf /etc/ssh/ssh_host_ecdsa_key.pub
# or match the algorithm against /etc/ssh/ssh_host_*_key.pub
```

Only continue when the fingerprint matches. The Agent refuses to connect if `known_hosts` does not match.

> `-fetch-hostkey` uses trust-on-first-use when writing the file. If the VPS was reinstalled or its host key changed, delete the old `known_hosts`, fetch again, and verify the fingerprint.

### 3.3 Write `agent.json`

Copy `config.example.json` and adjust it:

```json
{
  "vps_host": "203.0.113.10",
  "vps_port": 22,
  "vps_user": "rdptunnel",
  "private_key_path": "C:\\ProgramData\\RdpAgent\\agent_ed25519",
  "known_hosts_path": "C:\\ProgramData\\RdpAgent\\known_hosts",
  "remote_bind_host": "127.0.0.1",
  "remote_bind_port": 23389,
  "target_host": "127.0.0.1",
  "target_port": 3389,
  "reconnect_min_seconds": 3,
  "reconnect_max_seconds": 60,
  "keepalive_seconds": 30,
  "max_connections": 16,
  "log_path": "C:\\ProgramData\\RdpAgent\\agent.log"
}
```

Configuration reference:

| Field | Default | Description |
|---|---|---|
| `vps_host` | Required | VPS public IP or domain |
| `vps_port` | `22` | VPS SSH port |
| `vps_user` | `rdptunnel` | Restricted tunnel user on the VPS |
| `private_key_path` | Required | Agent private key path; relative paths resolve against the config directory |
| `known_hosts_path` | Required | `known_hosts` path; relative paths resolve against the config directory |
| `remote_bind_host` | `127.0.0.1` | Reverse-forward listen address on the VPS; keep it on loopback |
| `remote_bind_port` | `23389` | Reverse-forward port on the VPS; must match `TUNNEL_PORT` in `rdp-switch.py` |
| `target_host` | `127.0.0.1` | Local RDP address on the controlled Windows host |
| `target_port` | `3389` | Local RDP port on the controlled Windows host |
| `reconnect_min_seconds` | `3` | Minimum reconnect delay |
| `reconnect_max_seconds` | `60` | Maximum exponential-backoff reconnect delay |
| `keepalive_seconds` | `30` | SSH keepalive interval; `0` disables it |
| `max_connections` | `16` | Maximum concurrent forwarded connections |
| `log_path` | `agent.log` in the config directory | Log file path |

### 3.4 Foreground test

```bat
rdp-agent.exe -console -config C:\ProgramData\RdpAgent\agent.json
```

Expected log lines (also written to `agent.log`):

```text
rdp-agent 0.1.0 starting in console mode (config: C:\ProgramData\RdpAgent\agent.json)
connected to rdptunnel@203.0.113.10:22; remote tunnel 127.0.0.1:23389 -> 127.0.0.1:3389
```

Confirm on the VPS:

```bash
ss -lntp | grep 23389
# Expected: sshd listening on 127.0.0.1:23389
```

Press `Ctrl+C` to stop the foreground test.

## 4. Install as a Windows service

Put `rdp-agent.exe`, `install-agent.ps1`, and the config/keys in the same directory, then open an **elevated PowerShell**:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\install-agent.ps1 -AgentExe .\rdp-agent.exe -InstallDir C:\ProgramData\RdpAgent -VpsHost 203.0.113.10
```

The script will:

1. Copy `rdp-agent.exe` to `C:\ProgramData\RdpAgent`;
2. Generate `agent.json` from the parameters if it does not exist (reuse it otherwise; `-Force` overwrites);
3. Tighten the data directory ACL to `SYSTEM` and `Administrators` with `icacls`;
4. Register the `RdpAgent` service with automatic start and failure restart actions;
5. Start the service immediately if both the private key and `known_hosts` exist; otherwise print the remaining steps first and then run `Start-Service RdpAgent`.

Common service commands:

```bat
sc query RdpAgent
sc config RdpAgent start= auto
Start-Service RdpAgent
Stop-Service RdpAgent
Restart-Service RdpAgent
```

View logs:

```powershell
Get-Content C:\ProgramData\RdpAgent\agent.log -Tail 50 -Wait
```

> Installing the service before the key/`known_hosts` exist is fine: the Agent keeps retrying, and once the files are in place it connects within at most one reconnect cycle. You can also run `Restart-Service RdpAgent`.

## 5. End-to-end verification

1. Open the VPS switch page and enable the gateway (`/rdp-switch/`);
2. From the remote Windows machine, connect with `mstsc` to `203.0.113.10:33890`;
3. Log in with the Win7 local account;
4. Open `agent.log` on Win7; it should contain `forwarding connection to 127.0.0.1:3389`;
5. Disable the switch; new connections should fail, while direct LAN access to `192.168.1.20:3389` still works.

You can also run a quick single-hop check:

```bash
# On the VPS
ss -lntp | grep -E ':(33890|23389)\b'
```

## 6. Security notes

- The Agent only dials out to the VPS SSH port; it opens no new listening port on Win7;
- The Agent logs in to the VPS with a restricted key (`restrict,port-forwarding,permitlisten="127.0.0.1:23389"`). Even if the private key leaks, an attacker can at most make the VPS listen on loopback `23389`; they cannot run commands or expose a public port;
- Keep the private key and `agent.json` in `C:\ProgramData\RdpAgent`; the install script tightens the ACL to SYSTEM and Administrators. Never commit them to Git;
- Verify the `known_hosts` fingerprint to avoid connecting to a spoofed VPS;
- The Agent forwards only to `127.0.0.1:3389`, so Windows Firewall does not need to open any new port to the LAN or Internet; the inbound rule required for LAN RDP remains managed by [windows-rdp-hardening.md](windows-rdp-hardening.md);
- Do not run the Agent at the same time as a Linux bridge using the same `23389` port;
- For stronger distribution security, code-sign `rdp-agent.exe` and ship a checksum with the installer package.

## 7. Uninstall

In an elevated PowerShell:

```powershell
.\install-agent.ps1 -Uninstall
# For complete cleanup:
# Remove-Item -Recurse -Force C:\ProgramData\RdpAgent
```

Also remove the corresponding `rdp-agent` public-key line from `/home/rdptunnel/.ssh/authorized_keys` on the VPS. Any residual `127.0.0.1:23389` listener on the VPS disappears once the Agent stops.

## 8. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Log `remote listen 127.0.0.1:23389: ... tcpip-forward request denied` | Missing `permitlisten` restriction in `authorized_keys`, or sshd forbids forwarding | Check that the key line contains `restrict,port-forwarding,permitlisten="127.0.0.1:23389"`, and confirm `AllowTcpForwarding remote` / `GatewayPorts no` |
| Log `Address already in use` or `cannot listen to port` | `23389` on the VPS is already used by another tunnel | Stop the Linux bridge's `rdp-tunnel`, or use a different `remote_bind_port` and update the VPS config |
| Log `unable to authenticate` | Public key not appended, wrong permissions, or wrong user | Compare `agent_ed25519.pub` with `/home/rdptunnel/.ssh/authorized_keys`; verify file ownership and `600` mode |
| Log `knownhosts: key mismatch` or `knownhosts: key is unknown` | `known_hosts` does not contain the host, or the VPS was rebuilt | Run `-fetch-hostkey` again, verify the fingerprint, and replace `known_hosts` |
| Log `read private key` / `parse private key` | Wrong key path, file blocked by ACL, or corrupted | Check the path in `agent.json`; ensure the Agent service account can read it; regenerate and replace if needed |
| Switch ON, port 33890 connects, but RDP login fails | Win7 RDP 3389 not listening, bad credentials, or NLA mismatch | Test `127.0.0.1:3389` locally on Win7; check `agent.log` for `forwarding connection`; verify the Windows account password |
| `keepalive failed` followed by repeated reconnects | Network jitter, VPS outage, or firewall dropping long-lived flows | Check outbound port 22; default keepalive is 30 seconds, reconnect delay 3–60 seconds |
| Service fails to start | Syntax error in `agent.json` or wrong config path | From an elevated CMD run `"C:\ProgramData\RdpAgent\rdp-agent.exe" -console -config "C:\ProgramData\RdpAgent\agent.json"` to see the error |
| `install-agent.ps1` blocked by execution policy | PowerShell ExecutionPolicy | Run `powershell -ExecutionPolicy Bypass -File install-agent.ps1 ...` |

For general troubleshooting see [verification.md](verification.md).
