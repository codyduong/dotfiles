#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Provider logic against fake Microsoft.WinGet.Client cmdlets. The real module is not installed on this
# machine, so cmdlet behaviour (exception types, Status strings, CompareToVersion direction) is unverified.
# Each fake declares only parameters the real cmdlet has at winget-cli tag v1.29.380, so a call with a
# parameter the module lacks fails here instead of on a real machine.

BeforeAll {
    class InvalidVersionException : System.Exception {
        InvalidVersionException([string] $m) : base($m) {}
    }

    . (Join-Path $PSScriptRoot 'provider.ps1')

    $script:fake = @{ Installed = @{}; Calls = [System.Collections.Generic.List[string]]::new(); InstallStatus = 'Ok'; InstallerCode = 0; MissingVersion = $null }

    function New-FakePackage([string] $Id, [string] $Version) {
        $p = [pscustomobject]@{ Id = $Id; InstalledVersion = $Version; Source = 'winget'; IsUpdateAvailable = $false }
        $p | Add-Member -MemberType ScriptMethod -Name CompareToVersion -Value {
            param($v)
            $c = ([version] $this.InstalledVersion).CompareTo([version] $v)
            if ($c -lt 0) { 'Lesser' } elseif ($c -gt 0) { 'Greater' } else { 'Equal' }
        }
        $p
    }
    function New-FakeResult {
        $r = [pscustomobject]@{ Status = $script:fake.InstallStatus; InstallerErrorCode = $script:fake.InstallerCode; ExtendedErrorCode = $null; RebootRequired = $false }
        $r | Add-Member -MemberType ScriptMethod -Name Succeeded -Value { $this.Status -eq 'Ok' }
        $r | Add-Member -MemberType ScriptMethod -Name ErrorMessage -Value { "status $($this.Status)" }
        $r
    }
    function Get-WinGetPackage {
        [CmdletBinding()] param($Id, $MatchOption)
        if ($Id) { $script:fake.Installed[$Id] } else { $script:fake.Installed.Values }
    }
    function Install-WinGetPackage {
        [CmdletBinding()] param($Id, $MatchOption, $Source, $Mode, $Version, $Scope, $Override)
        $script:fake.Calls.Add("install $Id $Version")
        if ($Version -and $Version -eq $script:fake.MissingVersion) { throw [InvalidVersionException]::new("no $Version") }
        if ($script:fake.InstallStatus -eq 'Ok') { $script:fake.Installed[$Id] = New-FakePackage $Id ($Version ?? '9.9.9') }
        New-FakeResult
    }
    function Uninstall-WinGetPackage {
        [CmdletBinding()] param($Id, $MatchOption, $Source, $Mode)
        $script:fake.Calls.Add("uninstall $Id")
        $script:fake.Installed.Remove($Id)
        New-FakeResult
    }
    function Update-WinGetPackage {
        [CmdletBinding()] param($Id, $MatchOption, $Source, $Mode, $Version, $Scope, $Override)
        $script:fake.Calls.Add("update $Id $Version")
        $script:fake.Installed[$Id] = New-FakePackage $Id ($Version ?? '9.9.9')
        New-FakeResult
    }

    function New-Req([object[]] $Entries) {
        @{ verb = 'x'; context = @{ elevated = $false }; entries = $Entries }
    }
    function New-Entry([string] $Id, [string] $Action = $null, $Target = $null, $LockVersion = $null) {
        @{
            id = "winget:$Id"; native_id = $Id; state = 'present'; policy = 'locked'; native = @{}
            lock = if ($LockVersion) { @{ version = $LockVersion } } else { $null }
            action = $Action; target_version = $Target
        }
    }
}

Describe 'winget provider' {
BeforeEach {
    $script:fake.Installed = @{ 'Git.Git' = New-FakePackage 'Git.Git' '2.53.0' }
    $script:fake.Calls.Clear()
    $script:fake.InstallStatus = 'Ok'
    $script:fake.InstallerCode = 0
    $script:fake.MissingVersion = $null
}

Describe 'probe' {
    It 'reports installed with relation against the lock, and missing' {
        $r = @(Invoke-Probe (New-Req @((New-Entry 'Git.Git' -LockVersion '2.54.0'), (New-Entry 'Valve.Steam'))))
        $r[0].state | Should -Be 'installed'
        $r[0].version | Should -Be '2.53.0'
        $r[0].relation | Should -Be 'behind'
        $r[1].state | Should -Be 'missing'
    }
    It 'says n/a without a lock and equal for an identical version string' {
        @(Invoke-Probe (New-Req @(New-Entry 'Git.Git')))[0].relation | Should -Be 'n/a'
        @(Invoke-Probe (New-Req @(New-Entry 'Git.Git' -LockVersion '2.53.0')))[0].relation | Should -Be 'equal'
    }
    It 'serialises to a single JSON document the protocol accepts' {
        $json = ConvertTo-Json -Depth 32 -Compress -InputObject @{ protocol = 1; results = @(Invoke-Probe (New-Req @(New-Entry 'Git.Git'))) }
        $schema = Join-Path ($env:WINSTATE_CONTRACT_DIR ?? (Join-Path $PSScriptRoot '../../contract')) 'protocol-v1.schema.json'
        Test-Json -Json $json -SchemaFile $schema | Should -BeTrue
    }
}

Describe 'apply' {
    It 'installs a missing package and reports the version after' {
        $r = @(Invoke-Apply (New-Req @(New-Entry 'Valve.Steam' 'install')))
        $r[0].outcome | Should -Be 'done'
        $r[0].version_after | Should -Be '9.9.9'
    }
    It 'is a noop for install when already present' {
        @(Invoke-Apply (New-Req @(New-Entry 'Git.Git' 'install')))[0].outcome | Should -Be 'noop'
        $script:fake.Calls.Count | Should -Be 0
    }
    It 'installs the locked version when it exists' {
        $r = @(Invoke-Apply (New-Req @(New-Entry 'Valve.Steam' 'install' '2.10.91')))
        $r[0].version_after | Should -Be '2.10.91'
    }
    It 'degrades to newest when the locked version is gone' {
        $script:fake.MissingVersion = '0.98.1'
        $r = @(Invoke-Apply (New-Req @(New-Entry 'Microsoft.PowerToys' 'install' '0.98.1')))
        $r[0].outcome | Should -Be 'degraded'
        $r[0].version_after | Should -Be '9.9.9'
        $r[0].reason | Should -Match '0\.98\.1'
    }
    It 'upgrades a behind package to the target version' {
        $r = @(Invoke-Apply (New-Req @(New-Entry 'Git.Git' 'upgrade' '2.54.0')))
        $r[0].outcome | Should -Be 'done'
        $r[0].version_after | Should -Be '2.54.0'
    }
    It 'never downgrades an ahead package' {
        @(Invoke-Apply (New-Req @(New-Entry 'Git.Git' 'upgrade' '2.50.0')))[0].outcome | Should -Be 'noop'
    }
    It 'asks for elevation when the installer exits with 740' {
        $script:fake.InstallStatus = 'InstallError'
        $script:fake.InstallerCode = 740
        $r = @(Invoke-Apply (New-Req @(New-Entry 'Valve.Steam' 'install')))
        $r[0].outcome | Should -Be 'needs-elevation'
    }
    It 'fails (not needs-elevation) on a plain installer error' {
        $script:fake.InstallStatus = 'InstallError'
        $script:fake.InstallerCode = 1603
        $r = @(Invoke-Apply (New-Req @(New-Entry 'Valve.Steam' 'install')))
        $r[0].outcome | Should -Be 'failed'
        $r[0].error.code | Should -Be 'installer-failed'
    }
    It 'removes an installed package and is a noop when absent' {
        $r = @(Invoke-Apply (New-Req @((New-Entry 'Git.Git' 'remove'), (New-Entry 'Nope.Nope' 'remove'))))
        $r[0].outcome | Should -Be 'done'
        $r[1].outcome | Should -Be 'noop'
    }
    It 'keeps going after one entry throws' {
        function Install-WinGetPackage { throw 'boom' }
        $r = @(Invoke-Apply (New-Req @((New-Entry 'A.A' 'install'), (New-Entry 'Git.Git' 'install'))))
        $r[0].outcome | Should -Be 'failed'
        $r[1].outcome | Should -Be 'noop'
    }
}
}
