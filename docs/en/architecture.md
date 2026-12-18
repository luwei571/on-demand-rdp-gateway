# Architecture

[简体中文](../architecture.md)

## Goals

Let a remote device reach a LAN Windows host on demand with the built-in Remote Desktop client (`mstsc` / RDP), even though the home broadband has no static public IP and Windows port 3389 cannot be left open to the Internet.

Core constraints:

- The remote Windows device installs no client;
- The controlled Windows host uses only its built-in RDP service;
- The public entry point is closed by default, opened only after an explicit action, and closes automatically;
- No third-party remote-access cloud is required;
- Direct RDP access inside the LAN keeps working.

## Roles

| Role | Responsibility | Must stay online |
|---|---|---|
| Remote Windows host | Opens the switch page in a browser; connects `mstsc` to the VPS public port | No |
| VPS | HTTPS switch page, Basic Auth, rate limiting, switch API, on-demand public listener, forwarding into the reverse tunnel | Yes |
| Home Linux bridge | Opens the outbound SSH reverse tunnel to the VPS; uses `socat` to pass tunnel traffic to the LAN Windows host | Yes |
| Windows host at home | Built-in RDP service listening on 3389 | While remote control is needed |
| Home router | Ordinary NAT is enough; no port forwarding required | Yes |

## Mainline data flow

```text
[Remote Windows]
  mstsc -> VPS_PUBLIC_IP:33890
            |
            | Nginx stream listens on 33890 only while the switch is ON
            v
[VPS]
  Nginx stream: 0.0.0.0:33890 -> 127.0.0.1:23389
            ^
            | SSH reverse tunnel, initiated by the home Linux bridge
            | binds only to VPS loopback 127.0.0.1:23389
[Home Linux bridge]
  ssh -N -R 127.0.0.1:23389:127.0.0.1:13389 rdptunnel@VPS
  socat: 127.0.0.1:13389 -> WIN_HOST_LAN_IP:3389
            |
            v
[Windows host at home]
  RDP 3389 (NLA + TLS)
```

Ports and bind scopes:

| Port | Where | Bind scope | Purpose |
|---:|---|---|---|
| `33890` | VPS | Public, only while the switch is ON | Remote `mstsc` entry |
| `23389` | VPS | `127.0.0.1` | SSH reverse-tunnel remote listener |
| `9393` | VPS | `127.0.0.1` | Switch API, proxied by Nginx |
| `13389` | Linux bridge | `127.0.0.1` | `socat` listener |
| `3389` | Windows | LAN / VPN subnets | Built-in RDP |

## On-demand switch state machine

1. **Default / service start**: `rdp-switch.py` resets the state to disabled and makes sure the temporary stream config file is absent.
2. **Enable**: writes `rdp-tunnel.conf` (`listen 33890; proxy_pass 127.0.0.1:23389;`), runs `nginx -t` and reloads Nginx; stores `enabled=true` and `expires_at=now+TTL`.
3. **Expiry**: a background thread checks every 2 seconds; when expired it removes the file and reloads Nginx.
4. **Manual disable**: removes the file and reloads Nginx immediately.
5. **Extend**: pushes `expires_at` forward by one TTL; recreates the file if it is missing.

Note: disabling only stops accepting **new connections**. An established RDP session may continue until the client disconnects or the Nginx `stream` timeout (12 hours in the example config) expires.

## Security boundaries

- SSH reverse-tunnel port `23389` binds to the VPS loopback only;
- `socat` binds to the Linux bridge loopback `13389` only and never to the LAN;
- VPS port `33890` is opened by Nginx `stream` only while the switch is enabled;
- The management UI is protected by HTTPS, Basic Auth, and request rate limiting;
- The switch API binds only to `127.0.0.1:9393` and is not exposed directly;
- Windows allows RDP only from LAN / VPN subnets, never from the public Internet;
- The VPS uses a restricted SSH key and `permitlisten` so the tunnel user can bind only `127.0.0.1:23389`.

## No-NAS alternatives

If you want to remove the home Linux bridge, the role of maintaining the outbound connection to the VPS can move to the router or to Windows itself:

- Router as a WireGuard client: zero install on both Windows ends; works with OpenWrt, ASUS/Merlin, iKuai, RouterOS, and similar routers;
- Native Windows L2TP/IPsec or SSTP VPN: no third-party software, but requires native OS configuration and is less reliable;
- Windows lightweight agent service: most stable and most portable, but requires a single-file service on Windows. The repository implements `rdp-agent.exe`; see [agent-windows.md](agent-windows.md).

See [no-nas-options.md](no-nas-options.md) for the comparison and drafts. The runnable scripts in this repository cover the mainline architecture and Option C Agent.

## Relationship to Tailscale and third-party overlay networks

The mainline architecture does not depend on Tailscale or any third-party control plane. The VPS acts as the public rendezvous point, certificate/TLS entry, and TCP relay; the home Linux bridge only maintains the outbound SSH reverse tunnel. If your home already runs Tailscale/Headscale, you can point the VPS upstream at a tailnet address, but that is not the default deployment in this repository.
