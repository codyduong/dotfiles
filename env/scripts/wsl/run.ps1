# Enables the WSL optional features and installs the distro. Exit 3010 means a reboot is required.
# Needs admin. ireru never elevates, so an unelevated run relaunches this file elevated (one UAC prompt) and exits with
# its exit code, 3010 included. The elevated window closes when it ends, so only its exit code comes back. test.ps1
# runs unelevated.
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $child = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit $child.ExitCode
}

$in = [pscustomobject]@{ distro = 'Ubuntu' }
$output = & wsl.exe --install -d $in.distro --no-launch 2>&1 | ForEach-Object { ("$_" -replace "`0", '') }
$output | Write-Output
if ($LASTEXITCODE) { throw "wsl --install failed ($LASTEXITCODE)" }
if ($output -match 'restart|reboot') { exit 3010 }
