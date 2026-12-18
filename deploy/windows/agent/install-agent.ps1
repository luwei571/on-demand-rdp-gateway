#requires -Version 2.0
<#
.SYNOPSIS
    Install or remove the rdp-agent Windows service.

.DESCRIPTION
    Copies rdp-agent.exe into InstallDir, creates agent.json (unless one
    already exists), registers the RdpAgent Windows service, and starts it
    when the private key and known_hosts file are present.

    Run in an elevated PowerShell. Compatible with Windows 7 PowerShell 2.0.

.PARAMETER AgentExe
    Path to rdp-agent.exe. Defaults to rdp-agent.exe next to this script.

.PARAMETER InstallDir
    Data directory for the exe, config, keys, and log.
    Defaults to %ProgramData%\RdpAgent.

.PARAMETER VpsHost
    VPS public IP or DNS name.

.PARAMETER VpsPort
    VPS SSH port. Default 22.

.PARAMETER VpsUser
    SSH tunnel user on the VPS. Default rdptunnel.

.PARAMETER RemotePort
    Loopback port on the VPS to listen on. Default 23389.

.PARAMETER TargetPort
    Local Windows RDP port. Default 3389.

.PARAMETER Force
    Overwrite an existing agent.json (requires -VpsHost).

.PARAMETER Uninstall
    Stop and delete the RdpAgent service. Files are left in place.

.EXAMPLE
    .\install-agent.ps1 -VpsHost 203.0.113.10
#>
[CmdletBinding()]
param(
    [string]$AgentExe = "",
    [string]$InstallDir = "$env:ProgramData\RdpAgent",
    [string]$VpsHost = "",
    [int]$VpsPort = 22,
    [string]$VpsUser = "rdptunnel",
    [int]$RemotePort = 23389,
    [int]$TargetPort = 3389,
    [switch]$Force,
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$ServiceName = "RdpAgent"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Run this script in an elevated PowerShell (Run as Administrator)."
}

if ($Uninstall) {
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.Status -ne "Stopped") {
            Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
        }
        & sc.exe delete $ServiceName | Out-Null
        Write-Host "Service $ServiceName removed. Files in $InstallDir were left in place."
    } else {
        Write-Host "Service $ServiceName is not installed."
    }
    exit
}

function ConvertTo-JsonText {
    param([string]$Value)
    if ($null -eq $Value) { return "" }
    return $Value.Replace('\', '\\').Replace('"', '\"')
}

if ($RemotePort -lt 1 -or $RemotePort -gt 65535) { throw "RemotePort must be 1-65535." }
if ($TargetPort -lt 1 -or $TargetPort -gt 65535) { throw "TargetPort must be 1-65535." }
if ($VpsPort -lt 1 -or $VpsPort -gt 65535) { throw "VpsPort must be 1-65535." }

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $AgentExe) {
    $AgentExe = Join-Path $scriptDir "rdp-agent.exe"
}
if (-not (Test-Path -LiteralPath $AgentExe)) {
    throw "Agent executable not found: $AgentExe"
}

if (-not (Test-Path -LiteralPath $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
}

$installedExe = Join-Path $InstallDir "rdp-agent.exe"
$fullSource = [System.IO.Path]::GetFullPath($AgentExe)
$fullDest = [System.IO.Path]::GetFullPath($installedExe)
if ($fullSource.ToLower() -ne $fullDest.ToLower()) {
    Copy-Item -LiteralPath $AgentExe -Destination $installedExe -Force
}

$configPath = Join-Path $InstallDir "agent.json"
$keyPath = Join-Path $InstallDir "agent_ed25519"
$knownHostsPath = Join-Path $InstallDir "known_hosts"
$logPath = Join-Path $InstallDir "agent.log"

$configExists = Test-Path -LiteralPath $configPath
if ($configExists -and -not $Force) {
    Write-Host "Using existing config: $configPath"
} else {
    if (-not $VpsHost) {
        throw "-VpsHost is required to create agent.json."
    }
    $json = @"
{
  "vps_host": "$(ConvertTo-JsonText $VpsHost)",
  "vps_port": $VpsPort,
  "vps_user": "$(ConvertTo-JsonText $VpsUser)",
  "private_key_path": "$(ConvertTo-JsonText $keyPath)",
  "known_hosts_path": "$(ConvertTo-JsonText $knownHostsPath)",
  "remote_bind_host": "127.0.0.1",
  "remote_bind_port": $RemotePort,
  "target_host": "127.0.0.1",
  "target_port": $TargetPort,
  "reconnect_min_seconds": 3,
  "reconnect_max_seconds": 60,
  "keepalive_seconds": 30,
  "max_connections": 16,
  "log_path": "$(ConvertTo-JsonText $logPath)"
}
"@
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($configPath, $json, $utf8)
    Write-Host "Wrote config: $configPath"
}

# Restrict the data directory to SYSTEM and Administrators.
try {
    & icacls.exe $InstallDir /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "icacls returned $LASTEXITCODE; verify folder permissions manually."
    }
} catch {
    Write-Warning ("Could not tighten folder permissions: " + $_.Exception.Message)
}

# Recreate the service so the binary path is always current.
$existing = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($existing) {
    if ($existing.Status -ne "Stopped") {
        Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
    & sc.exe delete $ServiceName | Out-Null
    Start-Sleep -Seconds 1
}

$binPath = "`"$installedExe`" -config `"$configPath`""
New-Service -Name $ServiceName -BinaryPathName $binPath -DisplayName "On-demand RDP Agent" -StartupType Automatic | Out-Null
& sc.exe failure $ServiceName reset= 86400 actions= restart/5000/restart/10000/restart/30000 | Out-Null
Write-Host "Service $ServiceName installed."

$haveKey = Test-Path -LiteralPath $keyPath
$haveKnownHosts = Test-Path -LiteralPath $knownHostsPath
$displayHost = $VpsHost
if (-not $displayHost) { $displayHost = "<VPS_HOST>" }

if ($haveKey -and $haveKnownHosts) {
    Start-Service -Name $ServiceName
    Start-Sleep -Seconds 2
    Get-Service -Name $ServiceName | Format-Table -AutoSize
    Write-Host "Log file: $logPath"
} else {
    Write-Host ""
    Write-Host "Service installed but NOT started yet."
    if (-not $haveKey) {
        Write-Host "  1. Generate key:"
        Write-Host "     `"$installedExe`" -keygen -out `"$keyPath`" -listen-addr 127.0.0.1:$RemotePort"
        Write-Host "     Then append the contents of $keyPath.pub to VPS /home/rdptunnel/.ssh/authorized_keys"
    }
    if (-not $haveKnownHosts) {
        Write-Host "  2. Fetch VPS host key (verify fingerprint on the VPS):"
        Write-Host "     `"$installedExe`" -fetch-hostkey -host $displayHost -ssh-port $VpsPort -out `"$knownHostsPath`""
    }
    Write-Host "  3. Test foreground:"
    Write-Host "     `"$installedExe`" -console -config `"$configPath`""
    Write-Host "  4. Start service:"
    Write-Host "     Start-Service $ServiceName"
}