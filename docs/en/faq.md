# FAQ

[简体中文](../faq.md)

### Q1: Can I configure only the VPS and leave everything at home uninvolved?

No. Home broadband is typically behind NAT/CGNAT, so the VPS cannot initiate a connection into the home LAN. At least one always-on home-side component must open an outbound connection to the VPS: a Linux bridge, a router acting as a WireGuard client, a VPN or lightweight agent on Windows. See [no-nas-options.md](no-nas-options.md).

### Q2: Does the controlling Windows machine need Tailscale, a client, or a browser extension?

No. The remote Windows machine only opens the switch page in a browser, then uses built-in `mstsc.exe` to connect to `VPS:33890` (or `domain:33890`).

### Q3: Does the controlled Windows machine need to install software?

The mainline does not: it uses built-in RDP. You only enable Remote Desktop, turn on NLA/TLS, and configure firewall scope and account policy. With Option C (Win7 lightweight agent), the controlled side additionally installs one single-file `rdp-agent.exe` service and still uses built-in RDP.

### Q4: Will 3389 be exposed to the public Internet?

No. In the mainline, Windows 3389 is reachable only inside the LAN; the VPS exposes only the switch-controlled 33890, which is not listening by default. Never map 3389 to the public Internet on your router.

### Q5: Does disabling the switch immediately disconnect an ongoing Remote Desktop session?

Not necessarily. Disabling removes the Nginx `stream` config and reloads, stopping new-connection listeners; established TCP/RDP sessions may continue until the client disconnects or `proxy_timeout` expires. To force disconnection, restart Nginx or clear the corresponding connections (not implemented in the current script).

### Q6: Can I still connect directly to `192.168.1.20:3389` inside the LAN?

Yes, without enabling the switch. Windows Firewall rules allow the LAN subnet, and direct connections do not go through the VPS.

### Q7: Do I need Tailscale, Headscale, DERP, or a public IP?

No. As long as the VPS has a public IP and the home network can reach the VPS SSH and 443 ports outbound, standard Nginx + SSH is enough.

### Q8: What if Nginx reports errors about the `stream` module?

Check that `nginx -V` output includes `--with-stream` or the corresponding dynamic module; `stream { include /etc/nginx/stream.d/*.conf; }` must sit at the top level of `nginx.conf`, next to `http {}`; `/etc/nginx/stream.d` must exist; run `nginx -t` after changes.

### Q9: I only have Windows computers at home and no Linux device. Can one act as the bridge?

Yes. The repository implements the **Win7 lightweight agent (Option C)**: the single-file `rdp-agent.exe` service under `deploy/windows/agent/` installs directly on the controlled Windows host, dials out to the VPS, and handles SSH reverse forwarding without a Linux bridge; VPS switch configuration is unchanged. See [agent-windows.md](agent-windows.md). Drafts for router WireGuard and native Win7 VPN are also in [no-nas-options.md](no-nas-options.md).

### Q10: Can one VPS manage multiple Windows hosts?

The current `rdp-switch.py` generates a stream config for one upstream and targets a single host. Supporting multiple hosts requires extending it to multiple upstreams (different public ports or different upstream addresses) and corresponding switch entries; this is on the roadmap.

### Q11: Is the `X-Requested-With` header on the switch API a form of authentication?

No. It prevents cross-site forms and cross-origin requests from triggering the API directly (cross-origin requests trigger a preflight that the service does not allow). Real access control comes from HTTPS + Basic Auth + loopback-only binding + optional source IP restrictions.

### Q12: Can I use an IP address instead of a domain?

Yes. Set `server_name` in Nginx to `_` or the IP, and use a self-signed or IP certificate. Browser experience and certificate trust are less convenient than a domain, so the documentation examples use a domain throughout.

### Q13: Does it support IPv6?

The Nginx example listens on `[::]`, and the script's listener detection reads both `/proc/net/tcp` and `/proc/net/tcp6`, so IPv6 listeners are generally recognized. Verify firewall rules and security groups for your actual environment before production use.

### Q14: Why keep the SSH reverse tunnel connected while the gateway is closed?

The reverse tunnel listens only on VPS `127.0.0.1:23389`, which is not externally reachable, and keeping it up avoids frequent reconnects as the switch toggles; enabling the switch then connects immediately with lower latency and fewer failures. If you want the switch to control the tunnel too, add that coupling on the bridge side; it is not the default behavior.

### Q15: Will TTL auto-close cut off my session halfway through?

TTL only controls closing the public entry; it does not actively terminate established sessions. However, after it closes, an RDP session that renegotiates or drops cannot reconnect. The page provides an "Extend 60 minutes" button. The default TTL can be adjusted in `/etc/rdp-gateway/config.env`.
