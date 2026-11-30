# Installs Windows' OpenSSH Server for key-only logins from the home network and its VPN. The order matters: the
# default firewall rule (any address) goes before the service ever starts, and the tracked config replaces the default
# (password logins on) before the first start too. Needs admin. ireru never elevates, so an unelevated run relaunches
# this file elevated (one UAC prompt), passes the user along, and exits with its exit code. test.ps1 runs unelevated.
param([string]$User = $env:USERNAME)
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $child = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -User `"$User`""
    exit $child.ExitCode
}

$in = [pscustomobject]@{
    # the home LAN; the travel router's VPN subnet joins this list
    remote = @('192.168.1.0/24')
    shell  = "$env:ProgramFiles\PowerShell\7\pwsh.exe"
}
$src = Join-Path $PSScriptRoot '../../../windows/.files/%ProgramData%/ssh'
$dir = "$env:ProgramData\ssh"
$bin = "$env:SystemRoot\System32\OpenSSH"

$cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
Stop-Service sshd -ErrorAction SilentlyContinue

# The capability adds an allow-from-anywhere rule; reinstalling can add it back, which test.ps1 notices.
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Get-NetFirewallRule -Name 'OpenSSH-Server-LAN' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -Name 'OpenSSH-Server-LAN' -DisplayName 'OpenSSH Server (home network only)' -Direction Inbound `
    -Protocol TCP -LocalPort 22 -RemoteAddress $in.remote -Program "$bin\sshd.exe" -Action Allow -Profile Any | Out-Null

# Host keys first: sshd -t refuses a config without them.
New-Item -ItemType Directory -Force $dir | Out-Null
& "$bin\ssh-keygen.exe" -A
if ($LASTEXITCODE) { throw "ssh-keygen -A exited $LASTEXITCODE" }
$config = (Get-Content -LiteralPath "$src/sshd_config" -Raw) -replace '__USER__', $User.ToLower()
$staged = "$dir\sshd_config.ireru"
[IO.File]::WriteAllText($staged, $config)
& "$bin\sshd.exe" -t -f $staged
if ($LASTEXITCODE) { Remove-Item -LiteralPath $staged; throw "sshd -t rejected the config (exit $LASTEXITCODE)" }
Move-Item -Force -LiteralPath $staged -Destination "$dir\sshd_config"

# sshd ignores this file unless only Administrators and SYSTEM can touch it (SIDs, so any Windows language works).
$keys = "$dir\administrators_authorized_keys"
Copy-Item -Force -LiteralPath "$src/administrators_authorized_keys" -Destination $keys
icacls.exe $keys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
if ($LASTEXITCODE) { throw "icacls on $keys exited $LASTEXITCODE" }

New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $in.shell -PropertyType String -Force | Out-Null

Set-Service sshd -StartupType Automatic
Start-Service sshd
Write-Output "sshd running, key-only, reachable from $($in.remote -join ', ')"
