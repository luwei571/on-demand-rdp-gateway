<#
.SYNOPSIS
  Installs or uninstalls the RDP Agent Windows service (Windows 7 SP1 PowerShell 2.0 compatible).

.DESCRIPTION
  Copies rdp-agent.exe to the install directory, writes agent.json, optionally
  locks the directory ACL to SYSTEM + Administrators, and registers the
  RdpAgent service. If private key and known_hosts already exist, the service
  is started automatically; otherwise follow the printed steps to obtain them.

.PARAMETER AgentExe
  Path to rdp-agent.exe built for windows/amd64 (Go 1.20.x).

.PARAMETER VpsHost
  VPS IP address or hostname.

.PARAMETER VpsUser
  Restricted SSH user on the VPS (default: rdptunnel).

.PARAMETER RemotePort
  Remote listen port on the VPS loopback (default: 23389).

.PARAMETER TargetPort
  Local Windows RDP port (default: 3389).

.PARAMETER Uninstall
  Stop and remove the RdpAgent service.

.EXAMPLE
  .\install-agent.ps1 -AgentExe .\rdp-agent.exe -VpsHost 203.0.113.10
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
$serviceName = "RdpAgent"
$agentExeDest = Join-Path $InstallDir "rdp-agent.exe"
$configPath = Join-Path $InstallDir "agent.json"
$keyPath = Join-Path $InstallDir "agent_ed25519"
$knownHostsPath = Join-Path $InstallDir "known_hosts"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Stop-AgentService {
    $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    if (-not $svc) { return }
    if ($svc.Status -ne "Stopped") {
        Write-Host "Stopping $serviceName..."
        Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}

function Remove-AgentService {
    $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-Host "Service $serviceName is not installed."
        return
    }
    Stop-AgentService
    & sc.exe delete $serviceName | Out-Null
    Start-Sleep -Seconds 1
    Write-Host "Service $serviceName removed. Files in $InstallDir were kept."
    Write-Host "Delete $InstallDir manually if you no longer need keys or logs."
}

if (-not (Test-IsAdmin)) {
    Write-Error "Run this script from an elevated PowerShell prompt (Run as administrator)."
    exit 1
}

if ($Uninstall) {
    Remove-AgentService
    exit 0
}

if (-not $AgentExe) {
    Write-Error "-AgentExe is required. Example: -AgentExe .\rdp-agent.exe"
    exit 1
}
if (-not (Test-Path -LiteralPath $AgentExe)) {
    Write-Error "Agent executable not found: $AgentExe"
    exit 1
}
if (-not $VpsHost) {
    Write-Error "-VpsHost is required (VPS IP or hostname)."
    exit 1
}

Write-Host "Installing $serviceName to $InstallDir ..."
if (-not (Test-Path -LiteralPath $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
}

Stop-AgentService
Copy-Item -LiteralPath $AgentExe -Destination $agentExeDest -Force

function Escape-JsonString([string]$s) {
    return $s.Replace("\", "\\").Replace('"', '\"')
}

$keyPathJson = Escape-JsonString $keyPath
$knownHostsJson = Escape-JsonString $knownHostsPath
$logPathJson = Escape-JsonString (Join-Path $InstallDir "agent.log")

$configJson = @"
{
  "vps_host": "$VpsHost",
  "vps_port": $VpsPort,
  "vps_user": "$VpsUser",
  "private_key_path": "$keyPathJson",
  "known_hosts_path": "$knownHostsJson",
  "remote_bind_host": "127.0.0.1",
  "remote_bind_port": $RemotePort,
  "target_host": "127.0.0.1",
  "target_port": $TargetPort,
  "reconnect_min_seconds": 3,
  "reconnect_max_seconds": 60,
  "keepalive_seconds": 30,
  "max_connections": 16,
  "log_path": "$logPathJson"
}
"@

Set-Content -LiteralPath $configPath -Value $configJson -Encoding ASCII
Write-Host "Wrote config: $configPath"

# Restrict install dir to SYSTEM and Administrators only.
& icacls $InstallDir /inheritance:r | Out-Null
& icacls $InstallDir /grant:r "*S-1-5-18:(OI)(CI)F" | Out-Null
& icacls $InstallDir /grant:r "*S-1-5-32-544:(OI)(CI)F" | Out-Null
Write-Host "Restricted directory ACL to SYSTEM and Administrators."

$svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
if ($svc) {
    Write-Host "Service $serviceName already exists; updating binary and configuration in place."
} else {
    $binPath = '"' + $agentExeDest + '" -config "' + $configPath + '"'
    New-Service -Name $serviceName -DisplayName "On-demand RDP Agent" -Description "Outbound SSH reverse tunnel agent for on-demand RDP gateway" -BinaryPathName $binPath -StartupType Automatic
    & sc.exe failure $serviceName reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
    Write-Host "Service $serviceName installed (Automatic start, auto-restart on failure)."
}

if ((Test-Path -LiteralPath $keyPath) -and (Test-Path -LiteralPath $knownHostsPath)) {
    Write-Host "Private key and known_hosts found. Starting service..."
    Start-Service -Name $serviceName
    Start-Sleep -Seconds 2
    Get-Service -Name $serviceName | Format-List Name, Status, StartType
    Write-Host "Check log: $InstallDir\agent.log"
} else {
    Write-Host ""
    Write-Host "Manual steps still required before the agent can connect:"
    Write-Host "  1. Generate a key pair:"
    Write-Host "       $agentExeDest -keygen -out `"$keyPath`""
    Write-Host "  2. Append the generated line to ~$VpsUser/.ssh/authorized_keys on the VPS."
    Write-Host "  3. Fetch and verify the VPS SSH host key:"
    Write-Host "       $agentExeDest -fetch-hostkey -host $VpsHost -ssh-port $VpsPort -out `"$knownHostsPath`""
    Write-Host "  4. Start the service:  Start-Service $serviceName"
    Write-Host "  5. Check log:          $InstallDir\agent.log"
}
