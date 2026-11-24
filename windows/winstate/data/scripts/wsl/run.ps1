# Enables the WSL optional features and installs the distro. Elevated. Exit 3010 tells the provider a reboot is required.
$ErrorActionPreference = 'Stop'
$in = $env:WINSTATE_INPUTS | ConvertFrom-Json
$output = & wsl.exe --install -d $in.distro --no-launch 2>&1 | ForEach-Object { ("$_" -replace "`0", '') }
$output | Write-Output
if ($LASTEXITCODE) { throw "wsl --install failed ($LASTEXITCODE)" }
if ($output -match 'restart|reboot') { exit 3010 }