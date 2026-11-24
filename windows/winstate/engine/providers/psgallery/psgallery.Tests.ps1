#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Provider logic against fake PSResourceGet cmdlets (no module install ever happens in these tests).

BeforeAll {
    . (Join-Path $PSScriptRoot 'provider.ps1')

    $script:fake = @{ Installed = @(); Calls = [System.Collections.Generic.List[string]]::new(); FailVersion = $null }

    function New-FakeResource([string] $Name, [string] $Version, [string] $Prerelease = '') {
        [pscustomobject]@{ Name = $Name; Version = [version] $Version; Prerelease = $Prerelease; Repository = 'PSGallery' }
    }
    function Get-InstalledPSResource {
        [CmdletBinding()] param($Name)
        if ($Name) { $script:fake.Installed | Where-Object Name -EQ $Name } else { $script:fake.Installed }
    }
    function Install-PSResource {
        [CmdletBinding()] param($Name, $Version, $Prerelease, $Repository, $Scope, $TrustRepository, $AcceptLicense, $Quiet)
        $script:fake.Calls.Add("install $Name $Version")
        if ($Version -and $Version -eq "[$($script:fake.FailVersion)]") { throw "Resource '$Name' with version '$Version' could not be found" }
        $v = if ($Version) { $Version.Trim('[', ']') } else { '9.9.9' }
        $script:fake.Installed += New-FakeResource $Name $v
    }
    function Uninstall-PSResource {
        [CmdletBinding()] param($Name, $Version)
        $script:fake.Calls.Add("uninstall $Name")
        $script:fake.Installed = @($script:fake.Installed | Where-Object Name -NE $Name)
    }

    function New-Req([object[]] $Entries) { @{ entries = $Entries } }
    function New-Entry([string] $Name, [string] $Action = $null, $Target = $null, $LockVersion = $null, [hashtable] $Native = @{}) {
        @{
            id = "psgallery:$Name"; native_id = $Name; state = 'present'; policy = 'locked'; native = $Native
            lock = if ($LockVersion) { @{ version = $LockVersion } } else { $null }
            action = $Action; target_version = $Target
        }
    }
}

Describe 'psgallery provider' {
    BeforeEach {
        $script:fake.Installed = @((New-FakeResource 'PSFzf' '2.5.22'), (New-FakeResource 'PSProfiler' '1.0.5'), (New-FakeResource 'PSReadLine' '2.4.0' 'beta0'), (New-FakeResource 'PSReadLine' '2.4.5'))
        $script:fake.Calls.Clear()
        $script:fake.FailVersion = $null
    }

    Context 'Compare-GalleryVersion' {
        It 'orders numeric parts and treats a trailing .0 as equal' {
            Compare-GalleryVersion '1.0.5.0' '1.0.5' | Should -Be 0
            Compare-GalleryVersion '2.5.22' '2.5.3' | Should -Be 1
            Compare-GalleryVersion '0.1.1' '0.2.0' | Should -Be -1
        }
        It 'ranks a release above its prerelease' {
            Compare-GalleryVersion '2.4.0' '2.4.0-beta0' | Should -Be 1
            Compare-GalleryVersion '2.4.0-beta0' '2.4.0-beta1' | Should -Be -1
        }
    }

    Context 'probe' {
        It 'reports the locked version as equal even when a newer copy sits beside it' {
            $r = @(Invoke-Probe (New-Req @(New-Entry 'PSReadLine' -LockVersion '2.4.0-beta0')))
            $r[0].version | Should -Be '2.4.0-beta0'
            $r[0].relation | Should -Be 'equal'
        }
        It 'reports newest and behind/ahead against the lock, n/a without one, and missing' {
            $r = @(Invoke-Probe (New-Req @(
                    (New-Entry 'PSFzf' -LockVersion '3.0.0'), (New-Entry 'PSProfiler' -LockVersion '1.0.4.0'),
                    (New-Entry 'PSReadLine'), (New-Entry 'Nope'))))
            @($r[0].relation, $r[1].relation, $r[2].relation) | Should -Be @('behind', 'ahead', 'n/a')
            $r[2].version | Should -Be '2.4.5'
            $r[3].state | Should -Be 'missing'
        }
    }

    Context 'apply' {
        It 'installs a missing module at the exact locked version' {
            $r = @(Invoke-Apply (New-Req @(New-Entry 'posh-git' 'install' '1.1.0')))
            $r[0].outcome | Should -Be 'done'
            $r[0].version_after | Should -Be '1.1.0'
            $script:fake.Calls | Should -Contain 'install posh-git [1.1.0]'
        }
        It 'degrades to newest when the locked version cannot be found' {
            $script:fake.FailVersion = '0.0.1'
            $r = @(Invoke-Apply (New-Req @(New-Entry 'posh-git' 'install' '0.0.1')))
            $r[0].outcome | Should -Be 'degraded'
            $r[0].version_after | Should -Be '9.9.9'
        }
        It 'is a noop when the locked version is installed, and for install of a present module' {
            @(Invoke-Apply (New-Req @(New-Entry 'PSFzf' 'install' '2.5.22')))[0].outcome | Should -Be 'noop'
            @(Invoke-Apply (New-Req @(New-Entry 'PSFzf' 'install')))[0].outcome | Should -Be 'noop'
            $script:fake.Calls.Count | Should -Be 0
        }
        It 'installs a newer exact version side by side for upgrade' {
            $r = @(Invoke-Apply (New-Req @(New-Entry 'PSFzf' 'upgrade' '2.6.0')))
            $r[0].outcome | Should -Be 'done'
            $r[0].version_after | Should -Be '2.6.0'
        }
        It 'removes, and is a noop when absent' {
            $r = @(Invoke-Apply (New-Req @((New-Entry 'PSFzf' 'remove'), (New-Entry 'Nope' 'remove'))))
            $r.outcome | Should -Be @('done', 'noop')
        }
    }
}
