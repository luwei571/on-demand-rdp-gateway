# On-demand RDP client launcher for the Cloudflare Tunnel edition.
# Triggered by the win7rdp: URL protocol from the switch page.
# It starts cloudflared only when mstsc is about to open, reports status to the
# switch service, and stops cloudflared after the RDP window is closed.
$ErrorActionPreference = 'SilentlyContinue'
$cfgPath = Join-Path $PSScriptRoot 'agent-config.json'
$cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
$cmdPath = Join-Path $PSScriptRoot 'cloudflared-rdp.cmd'
$cfPid = 0
$startedAt = 0
$started = $false

function Get-ListenerPid {
    $c = Get-NetTCPConnection -LocalPort 13389 -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return [int]$c.OwningProcess }
    return 0
}

function Post-Agent([bool]$running, [string]$detail) {
    try {
        $payload = @{
            running = $running
            pid = $script:cfPid
            started_at = $script:startedAt
            detail = $detail
        } | ConvertTo-Json -Compress
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
        Invoke-RestMethod -Uri $cfg.status_url -Method Post -TimeoutSec 8 `
            -Headers @{
                'CF-Access-Client-Id' = $cfg.cf_client_id
                'CF-Access-Client-Secret' = $cfg.cf_client_secret
                'X-Agent-Token' = $cfg.agent_token
            } -ContentType 'application/json; charset=utf-8' -Body $bytes | Out-Null
    } catch { }
}

$cfPid = Get-ListenerPid
if ($cfPid -eq 0) {
    # Clean up any stale cloudflared listener for this gateway before starting a fresh one.
    Get-CimInstance Win32_Process -Filter "Name='cloudflared.exe'" |
        Where-Object { $_.CommandLine -like '*localhost:13389*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

    $arg = '/c "' + $cmdPath + '"'
    Start-Process -FilePath $env:ComSpec -ArgumentList $arg -WindowStyle Hidden
    $deadline = (Get-Date).AddSeconds(12)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        $cfPid = Get-ListenerPid
        if ($cfPid -ne 0) { break }
    }
    if ($cfPid -eq 0) {
        Post-Agent $false 'cloudflared start timeout'
        exit 1
    }
    $started = $true
    $startedAt = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}

$mstsc = Start-Process -FilePath 'C:\Windows\System32\mstsc.exe' -ArgumentList '/v:localhost:13389' -PassThru
if (-not $mstsc) {
    if ($started) { Stop-Process -Id $cfPid -Force -ErrorAction SilentlyContinue }
    Post-Agent $false 'mstsc start failed'
    exit 1
}
Post-Agent $true ''

$lastBeat = Get-Date
while (Get-Process -Id $mstsc.Id -ErrorAction SilentlyContinue) {
    Start-Sleep -Seconds 2
    if (((Get-Date) - $lastBeat).TotalSeconds -ge 25) {
        Post-Agent $true ''
        $lastBeat = Get-Date
    }
}

if ($started) {
    Stop-Process -Id $cfPid -Force -ErrorAction SilentlyContinue
}
Post-Agent $false ''