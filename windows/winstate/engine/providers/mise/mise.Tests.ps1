#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Provider logic against a fake `mise` (Invoke-Mise replaced) and a temp generated fragment.

BeforeAll {
    . (Join-Path $PSScriptRoot 'provider.ps1')

    $script:fake = @{ Installed = @{}; Calls = [System.Collections.Generic.List[string]]::new(); Missing = @() }

    function Invoke-Mise {
        param([string[]] $Arguments)
        $script:fake.Calls.Add($Arguments -join ' ')
        switch ($Arguments[0]) {
            'ls' {
                $obj = [ordered]@{}
                foreach ($k in $script:fake.Installed.Keys) { $obj[$k] = @($script:fake.Installed[$k] | ForEach-Object { @{ version = $_; installed = $true; active = $false } }) }
                [pscustomobject]@{ ExitCode = 0; Output = @('mise WARN a newer mise is available', ($obj | ConvertTo-Json -Depth 5)) }
            }
            'install' {
                $tool, $v = $Arguments[2] -split '@', 2
                if ($v -in $script:fake.Missing) { return [pscustomobject]@{ ExitCode = 1; Output = @("mise ERROR no version matching $v") } }
                $exact = if ($v -eq 'latest') { '9.9.9' } elseif ($v -match '^\d+\.\d+\.\d+$') { $v } else { "$v.1.0" }
                $script:fake.Installed[$tool] = @($script:fake.Installed[$tool]) + $exact | Where-Object { $_ }
                [pscustomobject]@{ ExitCode = 0; Output = @('installed') }
            }
            'uninstall' {
                $tool, $v = $Arguments[2] -split '@', 2
                $script:fake.Installed[$tool] = @($script:fake.Installed[$tool] | Where-Object { $_ -ne $v })
                if ($script:fake.Installed[$tool].Count -eq 0) { $script:fake.Installed.Remove($tool) }
                [pscustomobject]@{ ExitCode = 0; Output = @() }
            }
        }
    }

    function New-Ctx { @{ cache_dir = (Join-Path $TestDrive 'cache') } }
    function New-Req([object[]] $Entries) { @{ context = New-Ctx; entries = $Entries } }
    function New-Entry([string] $Tool, [string] $Action = $null, $Target = $null, $LockVersion = $null, [hashtable] $Native = @{}) {
        @{
            id = "mise:$Tool"; native_id = $Tool; state = 'present'; policy = 'locked'; native = $Native
            lock = if ($LockVersion) { @{ version = $LockVersion } } else { $null }
            action = $Action; target_version = $Target
        }
    }
}

Describe 'mise provider' {
    BeforeEach {
        $env:WINSTATE_MISE_CONF_FILE = Join-Path $TestDrive 'conf.d/winstate.toml'
        Remove-Item (Split-Path $env:WINSTATE_MISE_CONF_FILE) -Recurse -Force -ErrorAction SilentlyContinue
        $script:fake.Installed = @{ node = @('22.23.3', '24.14.1'); go = @('1.26.9', '1.26.11'); 'cargo:cocogitto' = @('7.0.0') }
        $script:fake.Calls.Clear()
        $script:fake.Missing = @()
    }
    AfterAll { Remove-Item Env:WINSTATE_MISE_CONF_FILE -ErrorAction SilentlyContinue }

    Context 'version helpers' {
        It 'matches prefixes and orders numerically' {
            Test-VersionMatches '24.14.1' '24' | Should -BeTrue
            Test-VersionMatches '2.4.1' '24' | Should -BeFalse
            Test-VersionMatches 'temurin-17.0.19+10' 'temurin-17' | Should -BeTrue
            Get-NewestVersion @('1.26.9', '1.26.11', '1.26.10') | Should -Be '1.26.11'
            Compare-ToolVersion 'stable' '1.2.3' | Should -BeNullOrEmpty
        }
    }

    Context 'probe' {
        It 'matches the entry request, not just the tool name' {
            Write-Fragment ([ordered]@{ node = '24.14.1' })
            $r = @(Invoke-Probe (New-Req @((New-Entry 'node' -Native @{ version = '24' }), (New-Entry 'node' -Native @{ version = '20' }))))
            $r[0].version | Should -Be '24.14.1'
            $r[1].state | Should -Be 'missing'
        }
        It 'reports an installed tool the fragment does not declare as missing' {
            $r = @(Invoke-Probe (New-Req @(New-Entry 'go')))[0]
            "$($r.state) $($r.version) $($r.detail)" | Should -Be 'missing 1.26.11 installed, not declared'
        }
        It 'is behind until the locked version is declared in the fragment, then equal' {
            Write-Fragment ([ordered]@{ go = '1.26.9' })
            $e = New-Entry 'go' -LockVersion '1.26.11' -Native @{ version = '1.26' }
            @(Invoke-Probe (New-Req @($e)))[0].relation | Should -Be 'behind'
            Invoke-Apply (New-Req @((New-Entry 'go' 'upgrade' '1.26.11' -Native @{ version = '1.26' }))) | Out-Null
            @(Invoke-Probe (New-Req @($e)))[0].relation | Should -Be 'equal'
        }
        It 'reports every entry missing when mise is not installed' {
            $path = $env:PATH
            $env:PATH = $TestDrive
            try { $r = @(Invoke-Probe (New-Req @((New-Entry 'node'), (New-Entry 'go')))) }
            finally { $env:PATH = $path }
            $r | ForEach-Object { "$($_.id) $($_.state) $($_.detail)" } | Should -Be @('mise:node missing mise is not installed', 'mise:go missing mise is not installed')
        }
        It 'reads only: no install or uninstall call' {
            Invoke-Probe (New-Req @((New-Entry 'node'))) | Out-Null
            ($script:fake.Calls | Where-Object { $_ -match '^(un)?install' }) | Should -BeNullOrEmpty
        }
    }

    Context 'apply' {
        It 'installs a missing tool, records the exact version in the fragment, and writes nothing else' {
            $r = @(Invoke-Apply (New-Req @(New-Entry 'zig' 'install')))
            $r[0].outcome | Should -Be 'done'
            $r[0].version_after | Should -Be '9.9.9'
            Get-Content $env:WINSTATE_MISE_CONF_FILE | Should -Contain '"zig" = "9.9.9"'
            Get-ChildItem (Split-Path $env:WINSTATE_MISE_CONF_FILE) | Select-Object -ExpandProperty Name | Should -Be @('winstate.toml')
        }
        It 'declares an installed but undeclared tool at its newest matching version without installing' {
            $r = @(Invoke-Apply (New-Req @(New-Entry 'go' 'install' -Native @{ version = '1.26' })))
            "$($r[0].outcome) $($r[0].version_after)" | Should -Be 'done 1.26.11'
            Get-Content $env:WINSTATE_MISE_CONF_FILE | Should -Contain '"go" = "1.26.11"'
            $script:fake.Calls | Where-Object { $_ -match '^install' } | Should -BeNullOrEmpty
        }
        It 'lists installed tools once per batch, plus once after each install' {
            Invoke-Apply (New-Req @((New-Entry 'go' 'install' -Native @{ version = '1.26' }), (New-Entry 'node' 'install' -Native @{ version = '24' }), (New-Entry 'zig' 'install'))) | Out-Null
            @($script:fake.Calls | Where-Object { $_ -match '^ls' }).Count | Should -Be 2
        }
        It 'installs the exact locked version and resolves a prefix request to the newest exact one' {
            $r = @(Invoke-Apply (New-Req @((New-Entry 'k6' 'install' '2.3.0'), (New-Entry 'java' 'install' $null -Native @{ version = 'temurin-17' }))))
            $r[0].version_after | Should -Be '2.3.0'
            $r[1].version_after | Should -Be 'temurin-17.1.0'
        }
        It 'degrades to the request when the locked version cannot be installed' {
            $script:fake.Missing = @('0.0.1')
            $r = @(Invoke-Apply (New-Req @(New-Entry 'zig' 'install' '0.0.1')))
            $r[0].outcome | Should -Be 'degraded'
            $r[0].version_after | Should -Be '9.9.9'
        }
        It 'fails one entry without aborting the batch and keeps the other in the fragment' {
            $script:fake.Missing = @('latest')
            $r = @(Invoke-Apply (New-Req @((New-Entry 'bad' 'install'), (New-Entry 'k6' 'install' '2.3.0'))))
            $r[0].outcome | Should -Be 'failed'
            $r[1].outcome | Should -Be 'done'
            (Get-Content $env:WINSTATE_MISE_CONF_FILE) -join "`n" | Should -Not -Match 'bad'
        }
        It 'merges with the previous fragment and is deterministic' {
            Invoke-Apply (New-Req @(New-Entry 'node' 'upgrade' '24.14.1' -Native @{ version = '24' })) | Out-Null
            Invoke-Apply (New-Req @(New-Entry 'go' 'upgrade' '1.26.11')) | Out-Null
            $first = Get-Content $env:WINSTATE_MISE_CONF_FILE -Raw
            $first | Should -Match '"go" = "1.26.11"'
            $first | Should -Match '"node" = "24.14.1"'
            Invoke-Apply (New-Req @(New-Entry 'go' 'upgrade' '1.26.11')) | Out-Null
            Get-Content $env:WINSTATE_MISE_CONF_FILE -Raw | Should -BeExactly $first
        }
        It 'is a noop for an installed, declared tool' {
            Invoke-Apply (New-Req @(New-Entry 'go' 'upgrade' '1.26.11')) | Out-Null
            $script:fake.Calls.Clear()
            @(Invoke-Apply (New-Req @(New-Entry 'go' 'upgrade' '1.26.11')))[0].outcome | Should -Be 'noop'
            $script:fake.Calls | Where-Object { $_ -match '^install' } | Should -BeNullOrEmpty
        }
        It 'removes matching versions and the fragment line' {
            Invoke-Apply (New-Req @(New-Entry 'node' 'upgrade' '24.14.1' -Native @{ version = '24' })) | Out-Null
            $r = @(Invoke-Apply (New-Req @(New-Entry 'node' 'remove' -Native @{ version = '24' })))
            $r[0].outcome | Should -Be 'done'
            $script:fake.Installed['node'] | Should -Be @('22.23.3')
            Get-Content $env:WINSTATE_MISE_CONF_FILE -Raw | Should -Not -Match 'node'
        }
    }
}
