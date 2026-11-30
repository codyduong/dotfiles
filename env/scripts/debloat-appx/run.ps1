# Removes every AppX package matching a line of patterns.txt, for all users and as a provisioned package. Not undoable.
# Ported from the v1 appx provider. Needs admin: Remove-AppxPackage -AllUsers and Remove-AppxProvisionedPackage refuse
# otherwise. ireru never elevates, so an unelevated run relaunches this file elevated (one UAC prompt) and exits with its
# exit code. The elevated window closes when it ends, so only its exit code comes back. test.ps1 runs unelevated.
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $child = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit $child.ExitCode
}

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
