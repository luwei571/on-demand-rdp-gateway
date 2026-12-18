# Field notes (sanitized)

[简体中文](../case-study.md)

This is the background of a deployment that actually runs. All domains, IPs, hostnames, and accounts are placeholders.

## Environment

| Component | Configuration / OS |
|---|---|
| VPS | Linux, Nginx with `stream`, systemd, one public IPv4 |
| Home Linux bridge | 2-core ARMv7, about 496 MiB RAM, Alpine Linux + OpenRC |
| Controlled Windows | Windows 7 SP1, LAN `192.168.1.20`, RDP 3389 |
| Controlling client | Windows 11, built-in `mstsc` when remote |
| Router | Ordinary home NAT, no public IP, no 3389 port forwarding |

## How it evolved

The first attempt used a self-hosted Tailscale stack (Headscale + DERP) and a Tailscale subnet router on the home Linux device. It worked, but introduced a whole extra control plane and relay layer; for occasional remote access to one Windows machine, the component count and troubleshooting surface were too large.

It was later simplified to the current mainline:

- Remove Headscale / DERP / Tailscale;
- The VPS keeps only Nginx, the switch page, and `rdp-switch.py`;
- The home Linux device keeps only the SSH reverse tunnel and `socat`;
- Windows uses only built-in RDP, hardened with NLA/TLS and firewall scoping.

This architecture also measured very low resource usage:

| Process | RSS |
|---|---:|
| `supervise-daemon` | about 220 kB |
| `ssh -N` | about 2.7 MB |
| `socat` | about 1.3 MB |
| Total | about 4.2 MB |

Idle CPU is about 0%, putting essentially no pressure on a 512 MB-class device.

## Lessons from real deployment

### 1. Allowing 33890 is not enough; Windows Firewall profiles matter

Windows Firewall operates on three profiles: Domain, Private, and Public. Adding one rule that allows 3389 is not enough: if the built-in Remote Desktop rule remains enabled on the Public profile, the source scope can be wider than expected. The final approach disables the built-in rule and keeps only custom rules whose `RemoteIP` is scoped to LAN/VPN subnets.

### 2. Direct LAN access must be preserved

The requirement was explicit: inside the LAN, `192.168.1.20:3389` must remain directly reachable without going through the VPS and without enabling the switch. Windows Firewall rules therefore have to allow the LAN subnet as well, not only tunnel sources.

### 3. A switch must close as well as open

Simple port forwarding would leave 33890 exposed permanently. The final design uses "config + reload" on demand: closed by default; enabling creates the stream config; disabling or TTL expiry removes it. The public entry thus stays in a non-listening state most of the time.

Note that disabling only blocks new connections; established RDP sessions may persist until disconnect or stream timeout. This is called out in the documentation to avoid misunderstanding.

### 4. Reverse-tunnel security details

- The VPS must set `GatewayPorts no`, otherwise the reverse port could listen publicly;
- `authorized_keys` uses `permitlisten` to restrict binding to `127.0.0.1:23389`;
- `socat` on the bridge binds only to `127.0.0.1:13389`;
- The tunnel process is supervised by `supervise-daemon` and reconnects after disconnects;
- The bridge's `known_hosts` must be pre-populated with the VPS host key, otherwise `StrictHostKeyChecking=yes` fails immediately.

### 5. Do not expose connection details on public pages

The original status page once displayed the connection address, username, and LAN direct-access info. It was later changed to:

- The home page performs only a health check and contains no connection details;
- Both the home page and switch page require Basic Auth;
- Connection details appear on the switch page only after login;
- Home and switch pages share the same Basic Auth credentials.

### 6. Do not rely on browser caching

Switch state changes frequently, so both pages and API use `Cache-Control: no-store`; the page refreshes state every 15 seconds and updates the countdown locally every second, avoiding stale status.

## When it fits

Fits:

- One or a few fixed Windows hosts;
- Occasional remote maintenance;
- Home network behind NAT/CGNAT;
- Controlling side uses built-in RDP with no third-party remote-access software.

Does not fit without extensions:

- Managing many Windows hosts on demand (the current script generates one upstream; extend to multiple hosts/ports);
- Forcibly terminating established sessions;
- Multi-user support, auditing, or MFA;
- Refusing to run any Linux device at home: see [no-nas-options.md](no-nas-options.md).
