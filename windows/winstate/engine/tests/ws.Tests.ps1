using module ../winstate.psm1
# End to end: ws.ps1 runs as a child process against a copy of the engine whose only official provider is the
# fake, plus the fake again as a third-party provider (fake2, which requires fake:host). Every test gets its own
# data dir, LOCALAPPDATA and fake machine state and runs `ws init` (and `ws apply`) itself, so each scenario
# stands alone. PSToml is replaced by the JSON stand-in in fixtures/PSToml-stub. No step here is elevated, so
# nothing can raise a UAC prompt.
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    $script:Engine = Join-Path $TestDrive engine
    New-Item -ItemType Directory $script:Engine | Out-Null
    Copy-Item (Join-Path $script:EngineRoot '*.ps1'), (Join-Path $script:EngineRoot '*.psm1') $script:Engine
    Copy-Item (Join-Path $script:EngineRoot 'contract') $script:Engine -Recurse
    Copy-FakeProvider (Join-Path $script:Engine 'providers/fake')
    $script:Ws = Join-Path $script:Engine 'ws.ps1'
    $modules = Join-Path $TestDrive modules
    New-Item -ItemType Directory (Join-Path $modules PSToml) | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'fixtures/PSToml-stub/PSToml.psm1') (Join-Path $modules PSToml)
    $env:PSModulePath = "$modules;$env:PSModulePath"
    Remove-Item env:WINSTATE_FAKE_MARK -ErrorAction SilentlyContinue
    $script:EmptyDigest = 'sha256:' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('{"native":{},"state":"present"}'))).ToLowerInvariant()

    function Write-Data([string] $Relative, $Value) {
        $path = Join-Path $script:Data $Relative
        New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
        ConvertTo-Json -InputObject $Value -Depth 16 | Set-Content -LiteralPath $path
    }
    function Invoke-Ws {
        $out = & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $script:Ws @args 2>&1
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String) }
    }
    # `ws init -Preset base`, then `ws apply -Yes` unless -NoApply; either failing fails the test.
    function Initialize-Machine([switch] $NoApply) {
        (Invoke-Ws init -Preset base).Code | Should -Be 0
        if (-not $NoApply) { (Invoke-Ws apply -Yes).Code | Should -Be 0 }
    }
    function Set-Machine([scriptblock] $Change) {
        $s = Get-FakeState
        & $Change $s
        $s.calls = @()
        ConvertTo-Json -InputObject $s -Depth 16 | Set-Content -LiteralPath $env:WINSTATE_FAKE_STATE
    }
    function Get-Lock([string] $Provider) { Get-Content (Join-Path $script:Data "lock/$Provider.lock.json") -Raw | ConvertFrom-Json -AsHashtable -DateKind String }
    function Set-LockVersion([string] $Id, [string] $Version) {
        $lock = Get-Lock fake
        $lock.entries[$Id].version = $Version
        [IO.File]::WriteAllText((Join-Path $script:Data 'lock/fake.lock.json'), (ConvertTo-Json $lock -Depth 16))
    }
    function Get-LockBytes { Get-ChildItem (Join-Path $script:Data lock) -File | Sort-Object Name | ForEach-Object { [IO.File]::ReadAllText($_.FullName) } }
}

Describe 'ws, end to end' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('n'))
        $script:Data = Join-Path $root data
        $env:WINSTATE_DATA = $script:Data
        $env:LOCALAPPDATA = Join-Path $root local
        $script:StateDir = Join-Path $env:LOCALAPPDATA winstate
        Copy-FakeProvider (Join-Path $script:Data 'vendor/fake2') -Name fake2 -RequiresEntries 'fake:host'
        $script:Main = [ordered]@{
            group = [ordered]@{ core = @{ description = 'core' }; apps = @{ description = 'apps' }; extras = @{ description = 'extras' }; later = @{ description = 'later' } }
            fake  = [ordered]@{
                host   = @{ group = 'core' }
                a      = @{ group = 'apps' }
                b      = @{ group = 'apps'; requires = @('fake:a') }
                envy   = @{ group = 'apps'; behavior = 'env' }
                c      = @{ group = 'extras' }
                broken = @{ group = 'extras'; behavior = 'fail' }
                needy  = @{ group = 'extras'; requires = @('fake:broken') }
            }
            fake2 = [ordered]@{ tool = @{ group = 'apps' } }
        }
        Write-Data 'winstate.toml' ([ordered]@{ providers = @{ fake2 = 'vendor/fake2' }; ignore = @{ fake = @('ignored-*') } })
        Write-Data 'presets.toml' @{ preset = @{ base = @{ description = 'base'; groups = @('core', 'apps') } } }
        Write-Data 'catalog/main.toml' $script:Main
        Set-FakeState -Path (Join-Path $root 'machine/fake.json') -Installed @{ 'fake:host' = '1.0.0' } -Available @{
            'fake:host' = @('1.0.0', '1.1.0'); 'fake:a' = @('1.0.0', '2.0.0'); 'fake:b' = @('1.0.0'); 'fake:envy' = @('1.0.0')
            'fake:c' = @('1.0.0'); 'fake:broken' = @('1.0.0'); 'fake:needy' = @('1.0.0'); 'fake2:tool' = @('3.0.0')
        }
    }

    It 'refuses to plan before init' {
        $r = Invoke-Ws plan
        $r.Code | Should -Be 1
        $r.Text | Should -BeLike '*run ws init*'
    }

    It 'rejects flags and arguments a verb does not take' {
        (Invoke-Ws apply -List).Text | Should -BeLike "*A parameter cannot be found that matches parameter name 'List'*"
        (Invoke-Ws diff r0001).Text | Should -BeLike '*missing mandatory parameters: To*'
        (Invoke-Ws upgrade fake:a -Bogus).Text | Should -BeLike "*Cannot validate argument on parameter 'Ids'*-Bogus*"
    }

    It 'init writes a selection that has already seen the whole catalog' {
        $r = Invoke-Ws init -Preset base
        $r.Code | Should -Be 0
        $r.Text | Should -BeLike '*Selected 5 of 8 catalog entries*'
        $sel = Get-Content (Join-Path $script:StateDir 'selection.toml') -Raw | ConvertFrom-Json -AsHashtable
        $sel.presets | Should -Be @('base')
        $sel.seen.Count | Should -Be 8
        (Invoke-Ws init -Preset base).Text | Should -BeLike '*already exists*'
    }

    It 'status reports missing entries and the unrecorded host, exit 2' {
        Initialize-Machine -NoApply
        $r = Invoke-Ws status
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'missing\s+fake:a\s'
        $r.Text | Should -Match 'ok\s+fake:host\s+1\.0\.0\s+record installed 1\.0\.0 \(lock entry missing\)'
        $r.Text | Should -Match 'missing\s+fake2:tool\s'
    }

    It 'plan orders by requires and provider requires, and changes nothing' {
        Initialize-Machine -NoApply
        Set-Machine { }
        $r = Invoke-Ws plan
        $r.Code | Should -Be 0
        $lines = $r.Text -split "`r?`n" | Where-Object { $_ -match '^(Wave|  \w)' } | ForEach-Object { ($_ -replace '\s+', ' ').Trim() }
        $lines | Should -Be @(
            'Wave 1'
            'fake a install install newest, record lock'
            'fake envy install install newest, record lock'
            'fake host record record installed 1.0.0 (lock entry missing)'
            'fake2 tool install install newest, record lock'
            'Wave 2'
            'fake b install install newest, record lock'
        )
        Test-Path (Join-Path $script:Data lock) | Should -BeFalse
        (Get-FakeState).calls.verb | Should -Be @('probe', 'probe')
    }

    It 'apply installs wave by wave, carries env deltas into later waves, records locks, ledger and a rev' {
        Initialize-Machine -NoApply
        Set-Machine { }
        $r = Invoke-Ws apply -Yes
        $r.Code | Should -Be 0
        $state = Get-FakeState
        ($state.installed.Keys | Sort-Object) | Should -Be @('fake:a', 'fake:b', 'fake:envy', 'fake:host', 'fake2:tool')
        $applies = @($state.calls | Where-Object verb -EQ 'apply')
        $applies | ForEach-Object { "$($_.entries.id -join ',') mark=$($_.mark)" } | Should -Be @('fake:a,fake:envy mark=', 'fake2:tool mark=set-by-env-delta', 'fake:b mark=set-by-env-delta')
        $bin = Split-Path -Parent $env:WINSTATE_FAKE_STATE
        $applies[2].path | Should -Be @("$bin\fake-bin1", "$bin\fake-bin2")
        $lock = Get-Lock fake
        ($lock.entries.Keys | Sort-Object) | Should -Be @('fake:a', 'fake:b', 'fake:envy', 'fake:host')
        $lock.entries['fake:a'].version | Should -Be '2.0.0'
        $lock.entries['fake:a'].resolution | Should -Be 'accepted'
        $lock.entries['fake:a'].request_digest | Should -Be $script:EmptyDigest
        $lock.entries['fake:a'].resolved_on | Should -Be ([DateTime]::UtcNow.ToString('yyyy-MM-dd'))
        (Get-Lock fake2).entries['fake2:tool'].version | Should -Be '3.0.0'
        $rev = Get-Content (Join-Path $script:StateDir 'revs/r0001.json') -Raw | ConvertFrom-Json -AsHashtable
        "$($rev.summary.done) $($rev.summary.failed)" | Should -Be '5 0'
        $rev.observed_after['fake:a'].ownership | Should -Be 'owned'
        $rev.observed_after['fake:host'].ownership | Should -Be 'adopted'
        $rev.observed_after['fake:host'].version | Should -Be '1.0.0'
        $r.Text | Should -BeLike '*Lock changed: commit*'
    }

    It 'a second apply is a no-op that leaves the lock bytes alone' {
        Initialize-Machine
        $before = Get-LockBytes
        $r = Invoke-Ws apply -Yes
        $r.Code | Should -Be 0
        $r.Text | Should -BeLike '*Nothing to do.*'
        Get-LockBytes | Should -Be $before
        (Invoke-Ws status).Code | Should -Be 0
    }

    It 'catches a behind entry up to the lock, unless -NoCatchUp' {
        Initialize-Machine
        Set-Machine { param($s) $s.installed['fake:a'] = '1.0.0' }
        (Invoke-Ws status).Text | Should -Match 'behind\s+fake:a\s+1\.0\.0\s+2\.0\.0'
        $r = Invoke-Ws apply -Yes -NoCatchUp
        $r.Text | Should -BeLike '*Nothing to do.*'
        (Get-FakeState).installed['fake:a'] | Should -Be '1.0.0'
        $r = Invoke-Ws apply -Yes
        $r.Code | Should -Be 0
        (Get-FakeState).installed['fake:a'] | Should -Be '2.0.0'
        @((Get-FakeState).calls | Where-Object verb -EQ 'apply').entries | ForEach-Object { "$($_.id) $($_.action) $($_.target)" } | Should -Be @('fake:a upgrade 2.0.0')
    }

    It 'degrades when the locked version is gone, keeps the lock, and status says degraded' {
        Initialize-Machine
        Set-LockVersion 'fake:b' '0.9.0'
        Set-Machine { param($s) $s.installed.Remove('fake:b') }
        $r = Invoke-Ws apply -Yes
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'degraded\s+fake:b\s+1\.0\.0 locked version 0\.9\.0 is gone'
        (Get-Lock fake).entries['fake:b'].version | Should -Be '0.9.0'
        (Invoke-Ws status).Text | Should -Match 'degraded\s+fake:b\s+1\.0\.0\s+0\.9\.0'
    }

    It 'upgrade moves the lock only for what it upgraded; a repeat is byte-identical' {
        Initialize-Machine
        Set-LockVersion 'fake:b' '0.9.0'
        Set-Machine { param($s) $s.available['fake:a'] = @('1.0.0', '2.0.0', '3.0.0') }
        $r = Invoke-Ws upgrade fake:a -Yes
        $r.Code | Should -Be 0
        (Get-FakeState).installed['fake:a'] | Should -Be '3.0.0'
        $lock = Get-Lock fake
        $lock.entries['fake:a'].version | Should -Be '3.0.0'
        $lock.entries['fake:a'].resolution | Should -Be 'pinned'
        $lock.entries['fake:b'].version | Should -Be '0.9.0'
        $r = Invoke-Ws upgrade -All -Yes
        $r.Code | Should -Be 0
        (Get-Lock fake).entries['fake:b'].version | Should -Be '1.0.0'
        (Get-Lock fake).entries['fake:host'].version | Should -Be '1.1.0'
        $before = Get-LockBytes
        $r = Invoke-Ws upgrade -All -Yes
        $r.Text | Should -BeLike '*Nothing to do.*'
        Get-LockBytes | Should -Be $before
    }

    It 'a skipped step with a reason does not fail the run' {
        $script:Main.fake['skippy'] = @{ group = 'later'; behavior = 'skip' }
        Write-Data 'catalog/main.toml' $script:Main
        Initialize-Machine -NoApply
        (Invoke-Ws select add fake:skippy).Code | Should -Be 0
        $r = Invoke-Ws apply -Yes
        $r.Text | Should -Match 'skipped\s+fake:skippy\s+fake: Windows marks it NonRemovable'
        $r.Code | Should -Be 0
        $r = Invoke-Ws status
        $r.Text | Should -BeLike '*Notice: fake:skippy: not planned to install again; the last run skipped it: fake: Windows marks it NonRemovable*'
        $r.Code | Should -Be 0
        (Invoke-Ws apply -Yes).Text | Should -BeLike '*Nothing to do.*'
    }

    It 'a failed step blocks only its dependants and the run exits 1' {
        Initialize-Machine -NoApply
        (Invoke-Ws select add group:extras).Code | Should -Be 0
        $r = Invoke-Ws apply -Yes
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'failed\s+fake:broken\s+installer-failed: exit 1603'
        $r.Text | Should -Match 'blocked\s+fake:needy\s+requires fake:broken, which did not succeed'
        (Get-FakeState).installed['fake:c'] | Should -Be '1.0.0'
        (Get-FakeState).installed.Contains('fake:needy') | Should -BeFalse
    }

    It 'surfaces a new catalog entry as pending until it is offered or skipped' {
        Initialize-Machine -NoApply
        $script:Main.fake['newbie'] = @{ group = 'later' }
        Write-Data 'catalog/main.toml' $script:Main
        (Invoke-Ws offer -List).Text | Should -Match 'fake:newbie\s+group later'
        (Invoke-Ws status).Text | Should -Match 'pending\s+fake:newbie'
        (Invoke-Ws select skip fake:newbie).Code | Should -Be 0
        (Invoke-Ws offer -List).Text | Should -BeLike '*Nothing pending.*'
    }

    It 'rejects a selection edit naming an unknown group and leaves the file alone' {
        Initialize-Machine -NoApply
        $path = Join-Path $script:StateDir 'selection.toml'
        $before = [IO.File]::ReadAllText($path)
        $r = Invoke-Ws select add group:ghost
        $r.Code | Should -Be 1
        $r.Text | Should -BeLike "*unknown group 'group:ghost'*"
        [IO.File]::ReadAllText($path) | Should -Be $before
    }

    It 'shows unmanaged packages except ignored ones' {
        Initialize-Machine -NoApply
        Set-Machine { param($s) $s.installed['fake:stray'] = '0.1.0'; $s.installed['fake:ignored-runtime'] = '9.9' }
        $r = Invoke-Ws status
        $r.Text | Should -Match 'unmanaged\s+fake:stray\s+0\.1\.0'
        $r.Text | Should -Not -BeLike '*ignored-runtime*'
    }

    It 'history lists every rev and diff compares a rev with the live machine' {
        Initialize-Machine
        Set-Machine { param($s) $s.available['fake:a'] = @('1.0.0', '2.0.0', '3.0.0') }
        (Invoke-Ws upgrade fake:a -Yes).Code | Should -Be 0
        (Invoke-Ws select add fake:c).Code | Should -Be 0
        (Invoke-Ws apply -Yes).Code | Should -Be 0
        $r = Invoke-Ws history
        $r.Text | Should -Match 'r0001 \S+ ws apply: 5 done, 0 noop, 0 degraded, 0 skipped, 0 failed, 0 blocked'
        $r.Text | Should -Match 'r0002 \S+ ws upgrade fake:a: 1 done'
        $r = Invoke-Ws diff r0001 live
        $r.Text | Should -Match 'changed\s+fake:a\s+2\.0\.0 -> 3\.0\.0'
        $r.Text | Should -Match 'added\s+fake:c\s+ -> 1\.0\.0'
    }
}
