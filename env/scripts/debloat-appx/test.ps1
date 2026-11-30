# Read-only. Passes when no removable AppX package matches a line of patterns.txt (wildcards, matched with -like).
# Unelevated it sees the current user only: Get-AppxPackage -AllUsers and Get-AppxProvisionedPackage need elevation to read.
$patterns = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'patterns.txt') | Where-Object { $_ })
$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$packages = @(if ($elevated) { Get-AppxPackage -AllUsers } else { Get-AppxPackage }) | Where-Object { -not $_.NonRemovable }
$provisioned = @(if ($elevated) { Get-AppxProvisionedPackage -Online })
foreach ($pattern in $patterns) {
    if ($packages | Where-Object { $_.Name -like $pattern }) { exit 1 }
    if ($provisioned | Where-Object { $_.DisplayName -like $pattern }) { exit 1 }
}
exit 0
