# Removes every AppX package matching a line of patterns.txt, for all users and as a provisioned package. Not undoable.
# Ported from the v1 appx provider. ireru does not elevate, so this refuses to run in an unelevated shell.
$ErrorActionPreference = 'Stop'
$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $elevated) { throw 'debloat-appx needs an elevated shell: Remove-AppxPackage -AllUsers and Remove-AppxProvisionedPackage refuse otherwise' }
$patterns = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'patterns.txt') | Where-Object { $_ })
$packages = @(Get-AppxPackage -AllUsers)
$provisioned = @(Get-AppxProvisionedPackage -Online)
foreach ($pattern in $patterns) {
    foreach ($p in @($packages | Where-Object { $_.Name -like $pattern -and -not $_.NonRemovable })) {
        Remove-AppxPackage -Package $p.PackageFullName -AllUsers
    }
    foreach ($p in @($provisioned | Where-Object { $_.DisplayName -like $pattern })) {
        Remove-AppxProvisionedPackage -Online -AllUsers -PackageName $p.PackageName | Out-Null
    }
}
