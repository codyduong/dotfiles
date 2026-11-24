#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Provider logic against fake Appx cmdlets. Remove-* is never run for real by these tests.

BeforeAll {
    . (Join-Path $PSScriptRoot 'provider.ps1')

    $script:fake = @{ Packages = @(); Provisioned = @(); Calls = [System.Collections.Generic.List[string]]::new() }

    function New-Pkg([string] $Name, [string] $Version = '1.0.0.0', [bool] $NonRemovable = $false) {
        [pscustomobject]@{ Name = $Name; Version = [version] $Version; PackageFullName = "${Name}_${Version}_x64__abc"; NonRemovable = $NonRemovable }
    }
    function Get-AppxPackage { [CmdletBinding()] param([switch] $AllUsers) $script:fake.Calls.Add("get allusers=$($AllUsers.IsPresent)"); $script:fake.Packages }
    function Get-AppxProvisionedPackage { [CmdletBinding()] param([switch] $Online) $script:fake.Provisioned }
    function Remove-AppxPackage {
        [CmdletBinding()] param($Package, [switch] $AllUsers)
        $script:fake.Calls.Add("remove $Package")
        $script:fake.Packages = @($script:fake.Packages | Where-Object PackageFullName -NE $Package)
    }
    function Remove-AppxProvisionedPackage {
        [CmdletBinding()] param($PackageName, [switch] $Online, [switch] $AllUsers)
        $script:fake.Calls.Add("remove-prov $PackageName")
        $script:fake.Provisioned = @($script:fake.Provisioned | Where-Object PackageName -NE $PackageName)
    }

    function New-Req([bool] $Elevated, [object[]] $Entries) { @{ context = @{ elevated = $Elevated }; entries = $Entries } }
    function New-Entry([string] $Name, [string] $Action = 'remove') {
        @{ id = "appx:$Name"; native_id = $Name; state = 'absent'; policy = 'locked'; native = @{}; lock = $null; action = $Action; target_version = $null }
    }
}

Describe 'appx provider' {
    BeforeEach {
        $script:fake.Packages = @((New-Pkg 'Microsoft.BingNews'), (New-Pkg 'Facebook.Facebook.App'), (New-Pkg 'Microsoft.GamingApp' -NonRemovable $true))
        $script:fake.Provisioned = @([pscustomobject]@{ DisplayName = 'Microsoft.BingNews'; PackageName = 'Microsoft.BingNews_1.0.0.0_x64__abc'; Version = '1.0.0.0' }, [pscustomobject]@{ DisplayName = 'AmazonVideo.PrimeVideo'; PackageName = 'AmazonVideo.PrimeVideo_1_x64__abc'; Version = '1.0.0.0' })
        $script:fake.Calls.Clear()
    }

    It 'probes as the current user when not elevated, and matches wildcards' {
        $r = @(Invoke-Probe (New-Req $false @((New-Entry 'Microsoft.BingNews'), (New-Entry 'Facebook.Facebook*'), (New-Entry '*.TikTok'), (New-Entry 'AmazonVideo.PrimeVideo'))))
        @($r.state) | Should -Be @('installed', 'installed', 'missing', 'missing')
        $script:fake.Calls | Should -Contain 'get allusers=False'
    }
    It 'sees provisioned copies and all users when elevated' {
        $r = @(Invoke-Probe (New-Req $true @((New-Entry 'AmazonVideo.PrimeVideo'))))
        $r[0].state | Should -Be 'installed'
        $script:fake.Calls | Should -Contain 'get allusers=True'
    }
    It 'asks for elevation and changes nothing when not elevated' {
        $r = @(Invoke-Apply (New-Req $false @((New-Entry 'Microsoft.BingNews'))))
        $r[0].outcome | Should -Be 'needs-elevation'
        ($script:fake.Calls | Where-Object { $_ -like 'remove*' }) | Should -BeNullOrEmpty
    }
    It 'removes the installed and the provisioned copy when elevated' {
        $r = @(Invoke-Apply (New-Req $true @((New-Entry 'Microsoft.BingNews'), (New-Entry 'AmazonVideo.PrimeVideo'))))
        @($r.outcome) | Should -Be @('done', 'done')
        $script:fake.Calls | Should -Contain 'remove-prov AmazonVideo.PrimeVideo_1_x64__abc'
    }
    It 'is a noop when absent, skips non-removable, and refuses install' {
        $r = @(Invoke-Apply (New-Req $true @((New-Entry '*.TikTok'), (New-Entry 'Microsoft.GamingApp'), (New-Entry 'Microsoft.BingNews' 'install'))))
        @($r.outcome) | Should -Be @('noop', 'skipped', 'failed')
    }
}
