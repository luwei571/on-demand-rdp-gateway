# Register the win7rdp: URL protocol handler for the current Windows user.
# Run once on the controlling Windows machine after placing this folder in a
# permanent location. Does not require administrator privileges.
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$scriptPath = Join-Path $PSScriptRoot 'open-win7-rdp.ps1'
$key = 'HKCU:\Software\Classes\win7rdp'

New-Item -Path $key -Force | Out-Null
Set-ItemProperty -Path $key -Name '(Default)' -Value 'URL:Win7 RDP Gateway Protocol'
New-ItemProperty -Path $key -Name 'URL Protocol' -Value '' -PropertyType String -Force | Out-Null
Set-ItemProperty -Path $key -Name 'DefaultIcon' -Value 'C:\Windows\System32\mstsc.exe,0'

$cmdKey = Join-Path $key 'shell\open\command'
New-Item -Path $cmdKey -Force | Out-Null
$command = '"' + $ps + '" -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $scriptPath + '"'
Set-ItemProperty -Path $cmdKey -Name '(Default)' -Value $command

Write-Host 'Registered win7rdp: protocol.'
Write-Host ('Command: ' + $command)