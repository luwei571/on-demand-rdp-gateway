# Hardening the controlled Windows host

[简体中文](../windows-rdp-hardening.md)

Goal: allow Windows to be reached only through built-in RDP, enable NLA + TLS, and restrict port 3389 to LAN/VPN subnets, without breaking direct LAN access to `192.168.1.20:3389`.

Applies to Windows 7 SP1, Windows 10, and Windows 11. The examples assume the Windows LAN address is `192.168.1.20` and the LAN subnet is `192.168.1.0/24`.

## 1. What gets hardened

### RDP protocol security

Registry values:

```text
HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server
  fDenyTSConnections = 0
HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp
  UserAuthentication = 1      # require NLA
  SecurityLayer = 2           # require TLS
  MinEncryptionLevel = 3      # high encryption
```

`fDenyTSConnections = 0` enables RDP; the other three require the client to pass NLA authentication and use TLS encryption.

Compatibility impact of NLA:

- Affects only RDP clients. Built-in `mstsc` has supported NLA since Vista/7;
- Very old third-party RDP clients, some stripped-down PE images, or old mobile RDP apps may fail to connect;
- Does not affect LAN file sharing, printing, web sites, WinRM, or other services;
- Does not affect direct LAN access to `192.168.1.20:3389`; direct connections simply need to satisfy NLA + TLS too.

### Account policy

```bat
net accounts /lockoutthreshold:5 /lockoutduration:30 /lockoutwindow:30 /minpwlen:12
net user Guest /active:no
```

- Lock for 30 minutes after 5 failures;
- Minimum password length 12;
- Disable Guest.

### Firewall scope

Allow LAN/VPN access to 3389 by default, and block public sources:

- New inbound rule `RDP-LAN-Allow`: TCP 3389, remote address `192.168.1.0/24`, profiles `domain,private`;
- Optional `RDP-VPN-Allow`: allow the VPN subnet;
- Disable the built-in Remote Desktop rules so their "any source" scope cannot override your custom rules.

This way, even if the router accidentally forwards 3389, Windows Firewall blocks public sources. Still, **never** map 3389 to the public Internet on the router.

## 2. Run the script

The script lives at `deploy/windows/harden-rdp.ps1`.

1. On Windows, open PowerShell **as Administrator**;
2. Preview what the script will do (optional):

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24 -WhatIf
```

3. Run it for real:

```powershell
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24
```

If a VPN subnet also needs access (for example with a "no-NAS" option later), add:

```powershell
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24 -AllowedVpnCidr 10.8.0.0/24
```

If you need LAN WinRM (5985) management:

```powershell
.\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24 -EnableWinRm
```

The script first exports the Terminal Server registry key to `C:\rdp-tcp-backup-YYYYMMDD-HHMMSS.reg`, then applies changes. The localized names of built-in firewall rule groups may differ across Windows languages; after running, verify manually in `wf.msc`.

## 3. Verify

### Registry

```powershell
Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections
Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name UserAuthentication,SecurityLayer,MinEncryptionLevel
```

Expected: `fDenyTSConnections : 0`, `UserAuthentication : 1`, `SecurityLayer : 2`, `MinEncryptionLevel : 3`.

### Firewall

```powershell
netsh advfirewall firewall show rule name="RDP-LAN-Allow"
```

Or check in `wf.msc`:

- `RDP-LAN-Allow` is enabled with remote scope `192.168.1.0/24`;
- Built-in "Remote Desktop" rules are disabled on the Public profile — ideally on Domain/Private too, leaving only your custom rules.

### Account policy

```powershell
net accounts
```

### Functional regression

- A LAN device can still connect with `mstsc` to `192.168.1.20:3389`;
- Through the gateway, a remote machine can still connect to `VPS_PUBLIC_IP:33890` after enabling the switch;
- Other Windows services (file sharing, printers, web services) are unaffected.

## 4. Rollback

- Registry: import the `.reg` backup created by the script, or manually set `UserAuthentication=0`, `SecurityLayer=1`, `MinEncryptionLevel=2`, then restart `Terminal Services`;
- Firewall: delete `RDP-LAN-Allow` and re-enable the built-in Remote Desktop rules in `wf.msc`;
- Account policy: restore previous values with `net accounts`.

## 5. Manual steps (if you prefer not to run the script)

1. Press `Win+R`, run `SystemPropertiesRemote`, enable "Allow Remote Connections to this Computer", and enable "Allow connections only from computers running Remote Desktop with Network Level Authentication";
2. Confirm the "Remote Desktop" encryption level in System Properties is High;
3. In `wf.msc`, disable the built-in Remote Desktop rules and create an inbound TCP 3389 rule with remote IP `192.168.1.0/24` and profiles Domain, Private;
4. Run `secpol.msc` or `net accounts` to configure lockout threshold and minimum password length.

## 6. Reminders

- Use strong passwords; never leave a blank or weak Administrator password;
- Never expose 3389 to the public Internet;
- If public port forwarding or UPnP mapping was configured earlier, check the router and remove it;
- For local accounts, the Windows username can be written as `HOSTNAME\Username` or `.\Username`.
