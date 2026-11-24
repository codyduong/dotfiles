#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Runs real child pwsh processes against throwaway scripts in TestDrive.

BeforeAll {
    . (Join-Path $PSScriptRoot 'provider.ps1')

    function New-Script([string] $Name, [string] $Run, [string] $Test) {
        $dir = Join-Path $TestDrive "scripts/$Name"
        New-Item -ItemType Directory -Force $dir | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir 'run.ps1'), $Run)
        [IO.File]::WriteAllText((Join-Path $dir 'test.ps1'), $Test)
    }
    function New-Req([object[]] $Entries, [string] $Verb = 'apply') {
        @{ verb = $Verb; mode = 'latest'; context = @{ data_dir = $TestDrive }; entries = $Entries }
    }
    function New-Entry([string] $Name, $Inputs = $null, $LockVersion = $null) {
        $native = if ($Inputs) { @{ inputs = $Inputs } } else { @{} }
        @{
            id = "script:$Name"; native_id = $Name; state = 'present'; policy = 'locked'; native = $native
            lock = if ($LockVersion) { @{ version = $LockVersion } } else { $null }
            action = 'install'; target_version = $null
        }
    }
}

Describe 'script provider' {
    BeforeEach {
        $script:marker = Join-Path $TestDrive 'marker.txt'
        Remove-Item $script:marker -ErrorAction SilentlyContinue
        $m = $script:marker
        New-Script 'demo' "Set-Content -LiteralPath '$m' -Value (`$env:WINSTATE_INPUTS | ConvertFrom-Json).word" "if ((Test-Path -LiteralPath '$m') -and ((Get-Content -LiteralPath '$m') -eq (`$env:WINSTATE_INPUTS | ConvertFrom-Json).word)) { exit 0 } else { exit 1 }"
    }

    It 'probe runs test.ps1: missing before apply, installed after, with a sha256 version' {
        $e = New-Entry 'demo' @{ word = 'hello' }
        @(Invoke-Probe (New-Req @($e)))[0].state | Should -Be 'missing'
        $a = @(Invoke-Apply (New-Req @($e)))
        $a[0].outcome | Should -Be 'done'
        $a[0].version_after | Should -Match '^sha256:[0-9a-f]{64}$'
        Get-Content $script:marker | Should -Be 'hello'
        $p = @(Invoke-Probe (New-Req @($e)))[0]
        $p.state | Should -Be 'installed'
        $p.version | Should -Be $a[0].version_after
    }
    It 'is equal to a lock of its own version, behind after inputs change, and noop when locked and passing' {
        $e = New-Entry 'demo' @{ word = 'hello' }
        $v = @(Invoke-Apply (New-Req @($e)))[0].version_after
        @(Invoke-Probe (New-Req @((New-Entry 'demo' @{ word = 'hello' } $v))))[0].relation | Should -Be 'equal'
        @(Invoke-Probe (New-Req @((New-Entry 'demo' @{ word = 'hello' } 'sha256:old'))))[0].relation | Should -Be 'behind'
        @(Invoke-Apply (New-Req @((New-Entry 'demo' @{ word = 'hello' } $v))))[0].outcome | Should -Be 'noop'
        $changed = New-Entry 'demo' @{ word = 'bye' } $v
        @(Invoke-Probe (New-Req @($changed)))[0].state | Should -Be 'missing'
        @(Invoke-Apply (New-Req @($changed)))[0].outcome | Should -Be 'done'
    }
    It 'hashes the same for CRLF and LF checkouts, and differently for different inputs' {
        $e = New-Entry 'demo' @{ word = 'hello' }
        $before = @(Invoke-Resolve (New-Req @($e)))[0].lock.version
        $dir = Join-Path $TestDrive 'scripts/demo'
        foreach ($f in 'run.ps1', 'test.ps1') { [IO.File]::WriteAllText((Join-Path $dir $f), ([IO.File]::ReadAllText((Join-Path $dir $f)) -replace "`n", "`r`n")) }
        @(Invoke-Resolve (New-Req @($e)))[0].lock.version | Should -Be $before
        @(Invoke-Resolve (New-Req @((New-Entry 'demo' @{ word = 'x' }))))[0].lock.version | Should -Not -Be $before
    }
    It 'reports degraded when the scripts on disk no longer hash to the locked target' {
        $e = New-Entry 'demo' @{ word = 'hello' }
        $e.target_version = 'sha256:old'
        $r = @(Invoke-Apply (New-Req @($e)))[0]
        $r.outcome | Should -Be 'degraded'
        $r.version_after | Should -Match '^sha256:[0-9a-f]{64}$'
        $r.reason | Should -Be "locked sha256:old, but ran the scripts on disk ($($r.version_after))"
    }
    It 'fails when run.ps1 succeeds but test.ps1 still fails' {
        New-Script 'liar' 'exit 0' 'exit 1'
        $r = @(Invoke-Apply (New-Req @((New-Entry 'liar'))))[0]
        $r.outcome | Should -Be 'failed'
        $r.error.code | Should -Be 'postcondition-failed'
    }
    It 'fails when run.ps1 exits non-zero, and reports reboot_required for 3010' {
        New-Script 'broken' 'exit 7' 'exit 1'
        New-Script 'reboot' 'exit 3010' 'exit 0'
        $r = @(Invoke-Apply (New-Req @((New-Entry 'broken'), (New-Entry 'reboot'))))
        $r[0].outcome | Should -Be 'failed'
        $r[0].error.exit_code | Should -Be 7
        $r[1].outcome | Should -Be 'done'
        $r[1].reboot_required | Should -BeTrue
    }
    It 'reports unknown, not missing, for a script that is not on disk or has a bad name' {
        $r = @(Invoke-Probe (New-Req @((New-Entry 'nope'), (New-Entry '..\evil')) probe))
        "$($r[0].state) $($r[0].detail)" | Should -BeLike "unknown missing *scripts*nope*run.ps1"
        "$($r[1].state) $($r[1].detail)" | Should -BeLike "unknown script name '..\evil' must match*"
    }
    It 'passes inputs to children as WINSTATE_INPUTS and cleans the environment up' {
        Invoke-Apply (New-Req @((New-Entry 'demo' @{ word = 'env' }))) | Out-Null
        $env:WINSTATE_INPUTS | Should -BeNullOrEmpty
    }
}
