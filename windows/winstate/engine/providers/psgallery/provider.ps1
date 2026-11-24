#requires -Version 7.4
# winstate provider: PowerShell Gallery modules through PSResourceGet (in-box on pwsh 7.4+).
# Wire contract: ../ProviderHost.ps1 (protocol v1).

. (Join-Path $PSScriptRoot '../ProviderHost.ps1')


function Get-ResourceVersionString {
    param($Resource)
    if ($Resource.Prerelease) { "$($Resource.Version)-$($Resource.Prerelease)" } else { "$($Resource.Version)" }
}

# Gallery version strings: "<numeric>[-<prerelease label>]". Only this provider ever compares them.
# PSResourceGet drops a trailing .0 (1.0.5.0 is reported as 1.0.5), so numeric parts are padded to four before comparing.
function ConvertTo-PaddedVersion {
    param([string] $Numeric)
    $parts = @($Numeric -split '\.')
    while ($parts.Count -lt 4) { $parts += '0' }
    [version] ($parts -join '.')
}

function Compare-GalleryVersion {
    param([string] $Left, [string] $Right)
    $l = $Left -split '-', 2
    $r = $Right -split '-', 2
    $byNumber = (ConvertTo-PaddedVersion $l[0]).CompareTo((ConvertTo-PaddedVersion $r[0]))
    if ($byNumber -ne 0) { return $byNumber }
    $lPre = if ($l.Count -gt 1) { $l[1] } else { $null }
    $rPre = if ($r.Count -gt 1) { $r[1] } else { $null }
    if (-not $lPre -and -not $rPre) { return 0 }
    if (-not $lPre) { return 1 }
    if (-not $rPre) { return -1 }
    [Math]::Sign([string]::CompareOrdinal($lPre, $rPre))
}

function Get-InstalledIndex {
    $index = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in @(Get-InstalledPSResource)) {
        if (-not $index.ContainsKey($r.Name)) { $index[$r.Name] = [System.Collections.Generic.List[string]]::new() }
        $index[$r.Name].Add((Get-ResourceVersionString $r))
    }
    $index
}

function Get-NewestVersion {
    param([string[]] $Versions)
    $best = $null
    foreach ($v in $Versions) {
        if ($null -eq $best -or (Compare-GalleryVersion $v $best) -gt 0) { $best = $v }
    }
    $best
}

# Picks the version to report: the locked one when installed (so a side-by-side older/newer copy never hides it), else the newest.
function Get-ReportedState {
    param([string[]] $Versions, [string] $Wanted)
    $exact = if ($Wanted) { $Versions | Where-Object { (Compare-GalleryVersion $_ $Wanted) -eq 0 } | Select-Object -First 1 }
    $reported = if ($exact) { $exact } else { Get-NewestVersion $Versions }
    $relation = if (-not $Wanted) { 'n/a' } else {
        switch (Compare-GalleryVersion $reported $Wanted) { 0 { 'equal' } { $_ -lt 0 } { 'behind' } default { 'ahead' } }
    }
    @{ Version = $reported; Relation = $relation }
}

function Invoke-Probe {
    param($Request)
    $index = Get-InstalledIndex
    foreach ($e in $Request.entries) {
        if (-not $index.ContainsKey($e.native_id)) {
            [ordered]@{ id = $e.id; state = 'missing' }
            continue
        }
        $wanted = if ($e.lock) { $e.lock.version } else { $null }
        $s = Get-ReportedState $index[$e.native_id].ToArray() $wanted
        [ordered]@{ id = $e.id; state = 'installed'; version = $s.Version; relation = $s.Relation; update_available = $null }
    }
}

function Invoke-List {
    foreach ($r in @(Get-InstalledPSResource)) {
        [ordered]@{ native_id = $r.Name; version = Get-ResourceVersionString $r; detail = $r.Repository }
    }
}

function Get-LockEntry {
    param([string] $Version, $Resolved)
    [ordered]@{
        resolution = 'pinned'
        version    = $Version
        resolved   = $Resolved
    }
}

function Get-FindParameters {
    param($Entry, [string] $Version)
    $p = @{ Name = $Entry.native_id; Repository = $Entry.native['repository'] ?? 'PSGallery'; ErrorAction = 'Stop' }
    if ($Entry.native['prerelease'] -or ($Version -and $Version -match '-')) { $p.Prerelease = $true }
    if ($Version) { $p.Version = "[$Version]" }
    $p
}

function Invoke-ResolveEntry {
    param($Entry, [string] $Mode, $Index)
    $repository = $Entry.native['repository'] ?? 'PSGallery'
    if ($Mode -eq 'observe') {
        if (-not $Index.ContainsKey($Entry.native_id)) {
            return [ordered]@{ id = $Entry.id; ok = $false; error = New-Failure 'not-found' "$($Entry.native_id) is not installed; nothing to observe" }
        }
        $version = Get-NewestVersion $Index[$Entry.native_id].ToArray()
        return [ordered]@{ id = $Entry.id; ok = $true; lock = Get-LockEntry $version ([ordered]@{ repository = $repository }) }
    }
    $constraint = $Entry.native['version']
    $find = Get-FindParameters $Entry $constraint
    $found = @(Find-PSResource @find) | Select-Object -First 1
    if (-not $found) {
        $code = if ($constraint) { 'version-unavailable' } else { 'not-found' }
        return [ordered]@{ id = $Entry.id; ok = $false; error = New-Failure $code "$($Entry.native_id) $constraint not found in $repository" }
    }
    $resolved = [ordered]@{ repository = $repository; published = ([datetime] $found.PublishedDate).ToString('yyyy-MM-dd') }
    [ordered]@{ id = $Entry.id; ok = $true; lock = Get-LockEntry (Get-ResourceVersionString $found) $resolved }
}

function Invoke-Resolve {
    param($Request)
    $index = if ($Request.mode -eq 'observe') { Get-InstalledIndex } else { $null }
    Invoke-EachEntry $Request { param($e) Invoke-ResolveEntry $e $Request.mode $index }
}

function Invoke-GalleryInstall {
    param($Entry, [string] $Version)
    $p = Get-FindParameters $Entry $Version
    $p.Scope = 'CurrentUser'
    $p.TrustRepository = $true
    $p.AcceptLicense = $true
    $p.Quiet = $true
    Install-PSResource @p
}

function Invoke-ApplyEntry {
    param($Entry, $Index)
    $action = $Entry.action
    $target = $Entry.target_version
    $name = $Entry.native_id
    $versions = @(if ($Index.ContainsKey($name)) { $Index[$name].ToArray() })

    if ($action -eq 'remove') {
        if ($versions.Count -eq 0) { return [ordered]@{ id = $Entry.id; outcome = 'noop'; reason = 'not installed' } }
        Uninstall-PSResource -Name $name -Version '*' -ErrorAction Stop
        return [ordered]@{ id = $Entry.id; outcome = 'done'; version_after = $null }
    }

    if ($versions.Count -gt 0) {
        $s = Get-ReportedState $versions $target
        $satisfied = if ($target) { $s.Relation -in 'equal', 'ahead' } else { $action -eq 'install' }
        if ($satisfied) { return [ordered]@{ id = $Entry.id; outcome = 'noop'; version_after = $s.Version } }
    }

    $degraded = $null
    try {
        Invoke-GalleryInstall $Entry $target
    } catch {
        if (-not $target) { throw }
        $degraded = "locked version $target could not be installed ($($_.Exception.Message)); installed newest"
        Invoke-GalleryInstall $Entry $null
    }

    $after = @(Get-InstalledPSResource -Name $name | ForEach-Object { Get-ResourceVersionString $_ })
    if ($after.Count -eq 0) {
        return [ordered]@{ id = $Entry.id; outcome = 'failed'; error = New-Failure 'postcondition-failed' "$name is not installed after Install-PSResource" }
    }
    $installedVersion = if ($target -and -not $degraded) { $target } else { Get-NewestVersion $after }
    if ($target -and -not $degraded -and -not ($after | Where-Object { (Compare-GalleryVersion $_ $target) -eq 0 })) {
        return [ordered]@{ id = $Entry.id; outcome = 'failed'; error = New-Failure 'postcondition-failed' "$name $target is not installed after Install-PSResource" }
    }
    $out = [ordered]@{ id = $Entry.id; outcome = $(if ($degraded) { 'degraded' } else { 'done' }); version_after = $installedVersion }
    if ($degraded) { $out.reason = $degraded }
    $out
}

function Invoke-Apply {
    param($Request)
    $index = Get-InstalledIndex
    Invoke-EachEntry $Request { param($e) Invoke-ApplyEntry $e $index }
}

if ($MyInvocation.InvocationName -ne '.') {
    Import-Module Microsoft.PowerShell.PSResourceGet
    Invoke-ProviderHost $args[-1] @{ probe = ${function:Invoke-Probe}; resolve = ${function:Invoke-Resolve}; apply = ${function:Invoke-Apply}; list = ${function:Invoke-List} }
}
