# Read-only. Passes when WSL lists the requested distro (wsl.exe writes UTF-16).
$in = $env:WINSTATE_INPUTS | ConvertFrom-Json
[Console]::OutputEncoding = [Text.Encoding]::Unicode
$distros = @(& wsl.exe --list --quiet 2>$null | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($LASTEXITCODE) { exit 1 }
if ($distros -contains $in.distro) { exit 0 }
exit 1