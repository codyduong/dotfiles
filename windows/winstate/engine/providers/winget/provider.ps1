#requires -Version 7.4
# winstate provider: winget, through the Microsoft.WinGet.Client module.
# Wire contract: ../ProviderHost.ps1 (protocol v1).
# Cmdlet parameters and output objects are from microsoft/winget-cli tag v1.29.380, src/PowerShell/Microsoft.WinGet.Client*.
# That release has no agreement parameters on any cmdlet; they land after it (winget-cli d9acda871).

. (Join-Path $PSScriptRoot '../ProviderHost.ps1')

# 0x8A150019 APPINSTALLER_CLI_ERROR_COMMAND_REQUIRES_ADMIN (AppInstallerErrors.h), as the Int32 HResult.
$script:HResultRequiresAdmin = [Convert]::ToInt32('8A150019', 16)
# Installer exit codes that mean "needs admin": 740 ERROR_ELEVATION_REQUIRED, 1925 MSI install-for-all-users privilege error.
$script:InstallerElevationCodes = @(740, 1925)

function Get-ExceptionName {
    param([System.Management.Automation.ErrorRecord] $ErrorRecord)
    $e = $ErrorRecord.Exception
    while ($e) {
        $e.GetType().Name
        $e = $e.InnerException
    }
}

function Get-InstalledIndex {
    $index = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($pkg in @(Get-WinGetPackage)) {
        if ($pkg.Source) { $index[$pkg.Id] = $pkg }
    }
    $index
}

function Get-InstalledPackage {
    param([string] $Id)
    @(Get-WinGetPackage -Id $Id -MatchOption Equals) | Select-Object -First 1
}

function Get-Relation {
    param($Package, [string] $Wanted)
    if (-not $Wanted) { return 'n/a' }
    if ($Package.InstalledVersion -ceq $Wanted) { return 'equal' }
    switch ($Package.CompareToVersion($Wanted).ToString()) {
        'Lesser' { 'behind' }
        'Equal' { 'equal' }
        'Greater' { 'ahead' }
        default { 'n/a' }
    }
}

function Invoke-Probe {
    param($Request)
    $index = Get-InstalledIndex
    foreach ($e in $Request.entries) {
        $pkg = $index[$e.native_id]
        if (-not $pkg) {
            [ordered]@{ id = $e.id; state = 'missing' }
            continue
        }
        $wanted = if ($e.lock) { $e.lock.version } else { $null }
        [ordered]@{
            id               = $e.id
            state            = 'installed'
            version          = $pkg.InstalledVersion
            relation         = Get-Relation $pkg $wanted
            update_available = [bool] $pkg.IsUpdateAvailable
        }
    }
}

function Invoke-List {
    foreach ($pkg in @(Get-WinGetPackage)) {
        if ($pkg.Source) {
            [ordered]@{ native_id = $pkg.Id; version = $pkg.InstalledVersion; detail = $pkg.Source }
        }
    }
}

function Get-LockEntry {
    param($Entry, [string] $Version, [string] $Source)
    $resolution = if ($Entry.policy -eq 'self-updating') { 'floating' } else { 'accepted' }
    [ordered]@{
        resolution = $resolution
        version    = $Version
        resolved   = [ordered]@{ source = $Source }
    }
}

function Invoke-ResolveEntry {
    param($Entry, [string] $Mode, $Index)
    $source = $Entry.native['source'] ?? 'winget'
    if ($Mode -eq 'observe') {
        $pkg = $Index[$Entry.native_id]
        if (-not $pkg) {
            return [ordered]@{ id = $Entry.id; ok = $false; error = New-Failure 'not-found' "$($Entry.native_id) is not installed; nothing to observe" }
        }
        return [ordered]@{ id = $Entry.id; ok = $true; lock = Get-LockEntry $Entry $pkg.InstalledVersion $source }
    }
    $found = @(Find-WinGetPackage -Id $Entry.native_id -MatchOption Equals -Source $source) | Select-Object -First 1
    if (-not $found) {
        return [ordered]@{ id = $Entry.id; ok = $false; error = New-Failure 'not-found' "$($Entry.native_id) not found in source '$source'" }
    }
    $constraint = $Entry.native['version']
    # AvailableVersions is the catalog's own ordering, newest first; the provider never sorts versions itself.
    $version = if ($constraint) { $found.AvailableVersions | Where-Object { $_ -ceq $constraint } | Select-Object -First 1 } else { $found.AvailableVersions | Select-Object -First 1 }
    if (-not $version) {
        return [ordered]@{ id = $Entry.id; ok = $false; error = New-Failure 'version-unavailable' "version '$constraint' is not listed for $($Entry.native_id)" }
    }
    [ordered]@{ id = $Entry.id; ok = $true; lock = Get-LockEntry $Entry $version $source }
}

function Invoke-Resolve {
    param($Request)
    $index = if ($Request.mode -eq 'observe') { Get-InstalledIndex } else { $null }
    Invoke-EachEntry $Request { param($e) Invoke-ResolveEntry $e $Request.mode $index }
}

function Get-FailureFromResult {
    param($Result, [bool] $Elevated)
    $hresult = if ($Result.ExtendedErrorCode) { $Result.ExtendedErrorCode.HResult } else { 0 }
    $installerCode = if ($Result.PSObject.Properties['InstallerErrorCode']) { $Result.InstallerErrorCode } elseif ($Result.PSObject.Properties['UninstallerErrorCode']) { $Result.UninstallerErrorCode } else { 0 }
    $needsAdmin = ($hresult -eq $script:HResultRequiresAdmin) -or ($installerCode -in $script:InstallerElevationCodes)
    if ($needsAdmin -and -not $Elevated) {
        return @{ Outcome = 'needs-elevation'; Failure = New-Failure 'needs-elevation' "installer requires administrator rights (status $($Result.Status), installer code $installerCode)" $installerCode }
    }
    $code = switch ($Result.Status) {
        'BlockedByPolicy' { 'blocked-by-policy' }
        'DownloadError' { 'network' }
        'InstallError' { 'installer-failed' }
        'InvalidOptions' { 'invalid-entry' }
        default { 'other' }
    }
    @{ Outcome = 'failed'; Failure = New-Failure $code $Result.ErrorMessage() $installerCode }
}

function Get-VersionAfter {
    param([string] $Id)
    $pkg = Get-InstalledPackage $Id
    if ($pkg) { $pkg.InstalledVersion } else { $null }
}

function Invoke-Mutation {
    param($Entry, [string] $Action, $Version)
    $p = @{
        Id          = $Entry.native_id
        MatchOption = 'Equals'
        Source      = $Entry.native['source'] ?? 'winget'
        Mode        = 'Silent'
        ErrorAction = 'Stop'
    }
    if ($Action -eq 'remove') {
        return Uninstall-WinGetPackage @p
    }
    if ($Version) { $p.Version = $Version }
    $scope = $Entry.native['scope']
    if ($scope) { $p.Scope = if ($scope -eq 'machine') { 'System' } else { 'User' } }
    $override = $Entry.native['override']
    if ($override) { $p.Override = $override }
    if ($Action -eq 'upgrade') { Update-WinGetPackage @p } else { Install-WinGetPackage @p }
}

function Invoke-ApplyEntry {
    param($Entry, [bool] $Elevated)
    $action = $Entry.action
    $target = $Entry.target_version
    $installed = Get-InstalledPackage $Entry.native_id

    if ($action -eq 'remove') {
        if (-not $installed) { return [ordered]@{ id = $Entry.id; outcome = 'noop'; reason = 'not installed' } }
    } elseif ($installed) {
        $alreadyThere = $action -eq 'install' -or ($target -and (Get-Relation $installed $target) -in 'equal', 'ahead')
        if ($alreadyThere) {
            return [ordered]@{ id = $Entry.id; outcome = 'noop'; version_after = $installed.InstalledVersion }
        }
    }
    if ($action -eq 'upgrade' -and -not $installed) { $action = 'install' }

    $degradedReason = $null
    try {
        $result = Invoke-Mutation $Entry $action $target
    } catch {
        $names = @(Get-ExceptionName $_)
        if ($target -and 'InvalidVersionException' -in $names) {
            $degradedReason = "locked version $target is no longer listed in winget; installed newest"
            $result = Invoke-Mutation $Entry $action $null
        } elseif ('NoPackageFoundException' -in $names) {
            return [ordered]@{ id = $Entry.id; outcome = 'failed'; error = New-Failure 'not-found' $_.Exception.Message }
        } else {
            throw
        }
    }

    if ($result.Status -eq 'NoApplicableUpgrade') {
        return [ordered]@{ id = $Entry.id; outcome = 'noop'; reason = 'no applicable upgrade'; version_after = Get-VersionAfter $Entry.native_id }
    }
    if (-not $result.Succeeded()) {
        $f = Get-FailureFromResult $result $Elevated
        return [ordered]@{ id = $Entry.id; outcome = $f.Outcome; error = $f.Failure }
    }
    $out = [ordered]@{
        id              = $Entry.id
        outcome         = if ($degradedReason) { 'degraded' } else { 'done' }
        version_after   = if ($action -eq 'remove') { $null } else { Get-VersionAfter $Entry.native_id }
        reboot_required = [bool] $result.RebootRequired
    }
    if ($degradedReason) { $out.reason = $degradedReason }
    $out
}

function Invoke-Apply {
    param($Request)
    $elevated = [bool] $Request.context.elevated
    Invoke-EachEntry $Request { param($e) Invoke-ApplyEntry $e $elevated }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not (Get-Module -ListAvailable -Name Microsoft.WinGet.Client)) {
        throw 'Microsoft.WinGet.Client is not installed. Install it (Install-PSResource Microsoft.WinGet.Client -Scope CurrentUser) before using the winget provider.'
    }
    Import-Module Microsoft.WinGet.Client
    Invoke-ProviderHost $args[-1] @{ probe = ${function:Invoke-Probe}; resolve = ${function:Invoke-Resolve}; apply = ${function:Invoke-Apply}; list = ${function:Invoke-List} }
}
