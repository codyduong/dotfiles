#requires -Version 7.4
# winstate provider: appx (remove inbox/consumer AppX packages).
# Wire contract: ../ProviderHost.ps1 (protocol v1).
# Removal needs elevation; this provider never elevates itself (context.elevated says whether the engine did).

. (Join-Path $PSScriptRoot '../ProviderHost.ps1')

# Name patterns may be wildcards ("*.TikTok", "Facebook.Facebook*"), matched case-insensitively with -like.
function Find-MatchingPackage {
    param($Packages, [string] $Pattern)
    @(foreach ($p in $Packages) { if ($p.Name -like $Pattern) { $p } })
}

function Get-Packages {
    param([bool] $Elevated)
    if ($Elevated) { @(Get-AppxPackage -AllUsers) } else { @(Get-AppxPackage) }
}

function Get-ProvisionedMatches {
    param([string] $Pattern)
    @(foreach ($p in Get-AppxProvisionedPackage -Online) { if ($p.DisplayName -like $Pattern) { $p } })
}

function Invoke-Probe {
    param($Request)
    $elevated = [bool] $Request.context.elevated
    $packages = @(Get-Packages $elevated)
    foreach ($e in $Request.entries) {
        $found = @(Find-MatchingPackage $packages $e.native_id)
        $provisioned = @(if ($elevated) { Get-ProvisionedMatches $e.native_id })
        if ($found.Count -eq 0 -and $provisioned.Count -eq 0) {
            [ordered]@{ id = $e.id; state = 'missing' }
            continue
        }
        $r = [ordered]@{ id = $e.id; state = 'installed'; relation = 'n/a'; update_available = $null }
        $r.version = if ($found.Count -gt 0) { [string] $found[0].Version } else { [string] $provisioned[0].Version }
        $r.detail = ('{0} installed package(s){1}' -f $found.Count, $(if ($elevated) { ", $($provisioned.Count) provisioned" } else { '; current user only (probe is not elevated)' }))
        $r
    }
}

function Invoke-ApplyEntry {
    param($Entry, [bool] $Elevated, $Packages)
    if ($Entry.action -ne 'remove') {
        return [ordered]@{ id = $Entry.id; outcome = 'failed'; error = New-Failure 'invalid-entry' "appx only supports remove, not '$($Entry.action)'" }
    }
    if (-not $Elevated) {
        return [ordered]@{ id = $Entry.id; outcome = 'needs-elevation'; reason = 'Remove-AppxPackage -AllUsers and Remove-AppxProvisionedPackage need an elevated process' }
    }
    $found = @(Find-MatchingPackage $Packages $Entry.native_id)
    $provisioned = @(Get-ProvisionedMatches $Entry.native_id)
    if ($found.Count -eq 0 -and $provisioned.Count -eq 0) {
        return [ordered]@{ id = $Entry.id; outcome = 'noop'; reason = 'not installed' }
    }
    $removable = @($found | Where-Object { -not $_.NonRemovable })
    if ($found.Count -gt 0 -and $removable.Count -eq 0 -and $provisioned.Count -eq 0) {
        return [ordered]@{ id = $Entry.id; outcome = 'skipped'; reason = "$($Entry.native_id) is marked NonRemovable by Windows" }
    }
    foreach ($p in $removable) { Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop }
    foreach ($p in $provisioned) { Remove-AppxProvisionedPackage -Online -AllUsers -PackageName $p.PackageName -ErrorAction Stop | Out-Null }
    $left = @(Find-MatchingPackage @(Get-Packages $true) $Entry.native_id | Where-Object { -not $_.NonRemovable })
    if ($left.Count -gt 0) {
        return [ordered]@{ id = $Entry.id; outcome = 'failed'; error = New-Failure 'postcondition-failed' "$($left.Count) package(s) matching $($Entry.native_id) are still installed" }
    }
    [ordered]@{ id = $Entry.id; outcome = 'done'; version_after = $null }
}

function Invoke-Apply {
    param($Request)
    $elevated = [bool] $Request.context.elevated
    $packages = @(if ($elevated) { Get-Packages $true })
    Invoke-EachEntry $Request { param($e) Invoke-ApplyEntry $e $elevated $packages }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ProviderHost $args[-1] @{ probe = ${function:Invoke-Probe}; apply = ${function:Invoke-Apply} }
}
