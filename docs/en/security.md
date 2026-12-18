# Security design

[简体中文](../security.md)

## Threat model and boundaries

This project is not trying to replace an enterprise zero-trust gateway. It solves one specific problem: how to let a remote client reach a Windows host behind home NAT with standard RDP, without leaving 3389 exposed to the Internet for long periods.

Security goals:

- The public entry point is closed by default;
- Even while open, it can be operated only by a user authenticated over HTTPS;
- Scanning the VPS does not reveal a permanently open 3389;
- No inbound port is opened at home;
- Direct LAN access is unaffected.

## Layered controls

### 1. On-demand public entry

`rdp-switch.py` forces the gateway closed on startup and writes a state file. Only the switch API can generate the Nginx `stream` config that listens on `33890`. TTL defaults to 3600 seconds; a background thread deletes the config and reloads Nginx on expiry.

### 2. Management-plane protection

- HTTPS across the whole site;
- Both `/` and `/rdp-switch/` require Basic Auth;
- `/rdp-switch/` has `limit_req` rate limiting (example: 30r/m, burst 10);
- The switch API binds only to `127.0.0.1:9393` and is reverse-proxied by Nginx;
- POST `/api/switch` requires `X-Requested-With: rdp-switch`, so cross-site forms and cross-origin POSTs cannot toggle the switch directly; this is not a substitute for authentication, but reduces CSRF risk;
- API responses use `Cache-Control: no-store`.

### 3. Tunnel isolation

- The SSH tunnel listens only on `127.0.0.1:23389` on the VPS; `GatewayPorts no`;
- The tunnel user `rdptunnel` uses a dedicated key, and `authorized_keys` carries `restrict,port-forwarding,permitlisten="127.0.0.1:23389"`;
- `socat` on the bridge listens only on `127.0.0.1:13389`, never on a LAN address;
- The home router needs no port forwarding.

### 4. Windows hardening

- Require NLA + TLS;
- Firewall allows TCP 3389 only from LAN/VPN subnets; built-in Remote Desktop rules are disabled on the Public profile;
- Account lockout and strong passwords;
- Never map 3389 to the Internet.

## Known limitations

1. **Disabling the switch does not immediately drop established RDP sessions.** After deleting the stream config and reloading, new connections cannot be established, but existing long-lived connections may last until the client disconnects or the Nginx `stream` timeout expires (example: `proxy_timeout 12h`). To force disconnects, additionally clear Nginx `stream` connections or restart the relevant worker on disable.
2. **Basic Auth has no second factor.** Use long random passwords, restrict the management path by source IP (for example cloud security groups), and never reuse passwords from other accounts.
3. **TTL is an auto-close upper bound, not a hard session limit.** Close the gateway manually when done.
4. **While the switch is open, `33890` is visible to the whole Internet.** It is still protected by Windows NLA, but exposes an RDP service fingerprint; leaving it open for long periods increases scanning and brute-force risk.
5. **If the VPS is compromised, the gateway is compromised.** Use SSH key login, disable password login, keep the system updated, and expose the minimum number of ports.
6. **Logs.** `rdp-switch.py` writes access logs to stdout (systemd journal) by default and never logs passwords; Nginx access logs may contain client IPs — retain and rotate them as appropriate.
7. **Never commit sensitive data.** `config.env`, private keys, `authorized_keys`, `.rdp_switch_htpasswd`, state files, and real domains/IPs must not enter Git. The repository `.gitignore` provides basic exclusions, but review manually before committing.

## Operational recommendations

- Generate the management password with a password manager;
- Restrict `/rdp-switch/` source IPs in the VPS security group when your management IP is fixed;
- Give Windows a dedicated strong password and enable lockout;
- Regularly update the VPS, Nginx, OpenSSH, and bridge firmware;
- Do not enable the gateway on public Wi-Fi;
- Click "Disable gateway" immediately after use instead of relying solely on the 60-minute auto-close.
