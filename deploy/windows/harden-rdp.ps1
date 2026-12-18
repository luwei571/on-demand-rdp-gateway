#requires -Version 2.0
<#
.SYNOPSIS
    Basic RDP hardening for Windows 7 / 10 / 11.

.DESCRIPTION
    - Enables RDP with NLA + TLS.
    - Sets a backup of the Terminal Server registry key.
    - Applies account lockout / minimum password length settings.
    - Creates a scoped inbound firewall rule for TCP 3389.
    - Attempts to disable the built-in Remote Desktop firewall rules so the
      scoped rule is the one that controls access.

    Test first with -WhatIf, then run in an elevated PowerShell.

.PARAMETER AllowedLanCidr
    LAN subnet allowed to reach TCP 3389, e.g. 192.168.1.0/24.

.PARAMETER AllowedVpnCidr
    Optional VPN/tunnel subnet allowed to reach TCP 3389.

.PARAMETER EnableWinRm
    Optional: allow WinRM (TCP 5985) from AllowedLanCidr for LAN management.

.EXAMPLE
    .\harden-rdp.ps1 -AllowedLanCidr 192.168.1.0/24 -AllowedVpnCidr 10.8.0.0/24
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$AllowedLanCidr = "192.168.1.0/24",
    [string]$AllowedVpnCidr = "",
    [switch]$EnableWinRm
)

$ErrorActionPreference = "Stop"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Run this script in an elevated PowerShell (Run as Administrator)."
}

function Set-RegValue {
    param(
        [string]$Path,
        [string]$Name,
        $Value,
        [string]$Type = "DWord"
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }
    if ($PSCmdlet.ShouldProcess($Path, "Set $Name = $Value")) {
        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
    }
}

function Invoke-Netsh {
    param([string[]]$Arguments)
    if ($PSCmdlet.ShouldProcess("netsh", ($Arguments -join " "))) {
        & netsh.exe @Arguments | Out-Null
    }
}

$tsPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server"
$rdpTcpPath = Join-Path $tsPath "WinStations\RDP-Tcp"

if ($PSCmdlet.ShouldProcess("Terminal Server registry", "Export backup")) {
    $backup = Join-Path $env:SystemDrive ("rdp-tcp-backup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".reg")
    & reg.exe export "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server" $backup /y | Out-Null
    Write-Host "Registry backup: $backup"
}

# Enable RDP and require NLA + TLS.
Set-RegValue -Path $tsPath -Name "fDenyTSConnections" -Value 0
Set-RegValue -Path $rdpTcpPath -Name "UserAuthentication" -Value 1
Set-RegValue -Path $rdpTcpPath -Name "SecurityLayer" -Value 2
Set-RegValue -Path $rdpTcpPath -Name "MinEncryptionLevel" -Value 3
Write-Host "RDP registry settings updated (NLA=1, SecurityLayer=2, MinEncryptionLevel=3)."

if ($PSCmdlet.ShouldProcess("local accounts", "Apply lockout/password policy")) {
    & net.exe accounts /lockoutthreshold:5 /lockoutduration:30 /lockoutwindow:30 /minpwlen:12 | Out-Null
    & net.exe user Guest /active:no 2>$null | Out-Null
    Write-Host "Account policy updated (lockout 5 tries / 30 min, min password length 12, Guest disabled)."
}

# Remove our old scoped rules, then create the new ones.
Invoke-Netsh @("advfirewall", "firewall", "delete", "rule", "name=RDP-LAN-Allow")
Invoke-Netsh @(
    "advfirewall", "firewall", "add", "rule",
    "name=RDP-LAN-Allow", "dir=in", "action=allow", "protocol=TCP",
    "localport=3389", "remoteip=$AllowedLanCidr", "profile=domain,private"
)
Write-Host "Firewall rule RDP-LAN-Allow covers TCP 3389 from $AllowedLanCidr (domain, private)."

if ($AllowedVpnCidr -ne "") {
    Invoke-Netsh @("advfirewall", "firewall", "delete", "rule", "name=RDP-VPN-Allow")
    Invoke-Netsh @(
        "advfirewall", "firewall", "add", "rule",
        "name=RDP-VPN-Allow", "dir=in", "action=allow", "protocol=TCP",
        "localport=3389", "remoteip=$AllowedVpnCidr", "profile=any"
    )
    Write-Host "Firewall rule RDP-VPN-Allow covers TCP 3389 from $AllowedVpnCidr."
}

# Disable the built-in Remote Desktop rules so only the scoped rules above allow 3389.
# Group names are localized on some Windows versions; both common names are attempted.
foreach ($group in @("Remote Desktop", "Remote Desktop - Remote Desktop")) {
    Invoke-Netsh @("advfirewall", "firewall", "set", "rule", "group=$group", "new", "enable=no")
}

if ($EnableWinRm) {
    Invoke-Netsh @("advfirewall", "firewall", "delete", "rule", "name=WinRM-LAN-Allow")
    Invoke-Netsh @(
        "advfirewall", "firewall", "add", "rule",
        "name=WinRM-LAN-Allow", "dir=in", "action=allow", "protocol=TCP",
        "localport=5985", "remoteip=$AllowedLanCidr", "profile=domain,private"
    )
    if ($PSCmdlet.ShouldProcess("WinRM", "Set service to Automatic and start")) {
        Set-Service -Name WinRM -StartupType Automatic
        Start-Service -Name WinRM
    }
    Write-Host "WinRM-LAN-Allow covers TCP 5985 from $AllowedLanCidr."
}

Write-Host ""
Write-Host "Done. Verify in wf.msc that no built-in Remote Desktop rule is enabled for Public profile."
Write-Host "Recommended: reboot or verify a new RDP session uses NLA before closing your current session."
