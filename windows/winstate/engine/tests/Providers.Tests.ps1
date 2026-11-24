using module ../winstate.psm1
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    $script:Fake = Read-ProviderManifest (Join-Path $script:FakeProviderDir 'provider.json')
    $script:FakeCatalog = ConvertTo-Catalog -Presets @{} -Manifests @{ fake = $script:Fake } -Documents @(@{ Path = 'fake.toml'; Data = [ordered]@{
                group = @{ t = @{ description = 'test' } }
                fake  = [ordered]@{
                    a       = @{ group = 't' }
                    b       = @{ group = 't' }
                    crash   = @{ group = 't'; behavior = 'crash' }
                    hang    = @{ group = 't'; behavior = 'hang' }
                    garbage = @{ group = 't'; behavior = 'garbage' }
                    schema  = @{ group = 't'; behavior = 'bad-schema' }
                    surplus = @{ group = 't'; behavior = 'extra-id' }
                    fail    = @{ group = 't'; behavior = 'fail' }
                    elev    = @{ group = 't'; behavior = 'needs-elevation' }
                    envy    = @{ group = 't'; behavior = 'env' }
                    pinned  = @{ group = 't'; version = '1.5.0' }
                }
            }
        })
    function Req([string] $Native, [string] $Action, [string] $Target, [string] $LockVersion) {
        $lock = if ($LockVersion) { [LockEntry]@{ RequestDigest = 'x'; Resolution = 'pinned'; Version = $LockVersion; ResolvedOn = '2026-11-19'; Resolved = @{} } }
        New-EntryRequest -Entry $script:FakeCatalog.Entries["fake:$Native"] -Lock $lock -Action $Action -TargetVersion $Target
    }
    function Ctx([bool] $Elevated = $false) { New-ProviderContext -Provider fake -DataDir (Join-Path $TestDrive data) -StateDir (Join-Path $TestDrive state) -Elevated $Elevated }
    # The production path: one New-ProviderCall through Invoke-ProviderCalls, unelevated.
    function Invoke-Fake([string] $Verb, [object[]] $Entries = @(), [string] $Mode, [System.Collections.IDictionary] $Context = (Ctx), [int] $Timeout) {
        $call = New-ProviderCall -Manifest $script:Fake -Verb $Verb -Context $Context -Entries $Entries -Mode $Mode
        if ($Timeout) { $call.TimeoutSeconds = $Timeout }
        Invoke-ProviderCalls -Context ([RunContext]::new()) -Calls @($call) 6>$null
    }
}

Describe 'Read-ProviderManifest' {
    It 'validates against the contract and expands {dir}' {
        $m = $script:Fake
        $m.Name | Should -Be 'fake'
        $m.HostKind | Should -Be 'pwsh'
        $m.Command | Should -Be @("$((Resolve-Path $script:FakeProviderDir).Path)/provider.ps1")
        $m.Verbs | Should -Be @('probe', 'resolve', 'apply', 'list')
        $m.DefaultElevate | Should -Be 'never'
        $m.EntrySchemaJson | Should -BeLike '*"behavior"*'
    }

    It 'accepts the official winget manifest' {
        (Read-ProviderManifest (Join-Path $script:EngineRoot 'providers/winget/provider.json')).Elevation | Should -Be 'per-entry'
    }

    It 'refuses invalid manifests, other protocols and the reserved name group' {
        $dir = Join-Path $TestDrive bad
        New-Item -ItemType Directory $dir | Out-Null
        $path = Join-Path $dir provider.json
        '{"name":"bad","version":"0.1.0","protocols":[1],"entrypoint":{"host":"pwsh","command":["x"]}}' | Set-Content $path
        { Read-ProviderManifest $path } | Should -Throw '*invalid provider manifest*capabilities*'
        $ok = Get-Content (Join-Path $script:FakeProviderDir provider.json) -Raw | ConvertFrom-Json -AsHashtable
        $ok.protocols = @(2)
        ConvertTo-Json $ok -Depth 16 | Set-Content $path
        { Read-ProviderManifest $path } | Should -Throw '*speaks protocols 2; this engine speaks 1*'
        $ok.protocols = @(1); $ok.name = 'group'
        ConvertTo-Json $ok -Depth 16 | Set-Content $path
        { Read-ProviderManifest $path } | Should -Throw "*'group' is reserved*"
    }

    It 'requires resolve only from a provider that keeps lock entries' {
        $dir = Join-Path $TestDrive noresolve
        New-Item -ItemType Directory $dir | Out-Null
        $path = Join-Path $dir provider.json
        $m = Get-Content (Join-Path $script:FakeProviderDir provider.json) -Raw | ConvertFrom-Json -AsHashtable
        $m.capabilities.verbs = @('probe', 'apply')
        ConvertTo-Json $m -Depth 16 | Set-Content $path
        { Read-ProviderManifest $path } | Should -Throw '*invalid provider manifest*'
        $m.capabilities.lock = 'none'
        ConvertTo-Json $m -Depth 16 | Set-Content $path
        (Read-ProviderManifest $path).Verbs | Should -Be @('probe', 'apply')
    }
}

Describe 'official providers' {
    It '<name> hands the host exactly the verbs its manifest declares' -ForEach @(
        Get-ChildItem (Join-Path (Split-Path -Parent $PSScriptRoot) 'providers') -Directory | ForEach-Object { @{ name = $_.Name; dir = $_.FullName } }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $dir 'provider.ps1'), [ref]$null, [ref]$null)
        $hostCall = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-ProviderHost' }, $true)
        $table = $hostCall.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.HashtableAst] }
        $handed = @($table.KeyValuePairs | ForEach-Object { $_.Item1.Value } | Sort-Object)
        $handed | Should -Be @((Read-ProviderManifest (Join-Path $dir 'provider.json')).Verbs | Sort-Object)
    }
}

Describe 'Get-ProviderRegistry' {
    BeforeAll {
        $script:Root = Join-Path $TestDrive engine
        Copy-FakeProvider (Join-Path $script:Root 'providers/fake')
        Copy-FakeProvider (Join-Path $TestDrive 'data/vendor/fake2') -Name fake2
    }

    It 'loads official providers and third-party providers listed by path' {
        $r = Get-ProviderRegistry -EngineRoot $script:Root -DataDir (Join-Path $TestDrive data) -ThirdParty @{ fake2 = 'vendor/fake2' }
        ($r.Keys | Sort-Object) | Should -Be @('fake', 'fake2')
        $r.fake2.Command | Should -Be @("$((Resolve-Path (Join-Path $TestDrive 'data/vendor/fake2')).Path)/provider.ps1")
    }

    It 'refuses a third-party name that collides with an official one or mismatches its manifest' {
        { Get-ProviderRegistry -EngineRoot $script:Root -DataDir (Join-Path $TestDrive data) -ThirdParty @{ fake = 'vendor/fake2' } } | Should -Throw "*'fake' collides with the official provider*"
        { Get-ProviderRegistry -EngineRoot $script:Root -DataDir (Join-Path $TestDrive data) -ThirdParty @{ other = 'vendor/fake2' } } | Should -Throw "*'other' points at a manifest named 'fake2'*"
    }
}

Describe 'provider calls against a real child process' {
    BeforeEach {
        Set-FakeState -Path (Join-Path $TestDrive "fake-$([guid]::NewGuid()).json") -Installed @{ 'fake:a' = '1.0.0' } -Available @{ 'fake:a' = @('1.0.0', '2.0.0'); 'fake:b' = @('1.0.0', '2.0.0'); 'fake:pinned' = @('1.5.0', '2.0.0') }
    }

    It 'probes a batch in one process and maps results to Observed' {
        $r = Invoke-Fake probe -Entries @((Req a -LockVersion '2.0.0'), (Req b))
        $r.Results['fake:a'].State | Should -Be 'installed'
        $r.Results['fake:a'].Version | Should -Be '1.0.0'
        $r.Results['fake:a'].Relation | Should -Be 'behind'
        $r.Results['fake:a'].UpdateAvailable | Should -BeTrue
        $r.Results['fake:b'].State | Should -Be 'missing'
        $calls = (Get-FakeState).calls
        $calls.Count | Should -Be 1
        $calls[0].entries.id | Should -Be @('fake:a', 'fake:b')
        $calls[0].entries[0].lock | Should -Be '2.0.0'
    }

    It 'resolves latest, honours a version constraint, observes what is installed' {
        $latest = Invoke-Fake resolve -Mode latest -Entries @((Req b), (Req pinned))
        $latest.Results['fake:b'].Lock.Version | Should -Be '2.0.0'
        $latest.Results['fake:b'].Lock.Resolution | Should -Be 'pinned'
        $latest.Results['fake:pinned'].Lock.Version | Should -Be '1.5.0'
        $observe = Invoke-Fake resolve -Mode observe -Entries @((Req a), (Req b))
        $observe.Results['fake:a'].Lock.Version | Should -Be '1.0.0'
        $observe.Results['fake:a'].Lock.Resolution | Should -Be 'accepted'
        $observe.Results['fake:b'].Lock | Should -BeNullOrEmpty
        $observe.Results['fake:b'].Error | Should -Be 'not-found: fake:b has no version to resolve'
        (Get-FakeState).calls.mode | Should -Be @('latest', 'observe')
    }

    It 'applies installs, degrades when the target is gone, and reports failures per entry' {
        $r = Invoke-Fake apply -Entries @(
            (Req a upgrade '9.9.9'), (Req b install '1.0.0'), (Req fail install), (Req elev install))
        $r.Results.Keys | Sort-Object | ForEach-Object { $x = $r.Results[$_]; "$_ $($x.Outcome) $($x.VersionAfter) $($x.Reason)" } | Should -Be @(
            'fake:a degraded 2.0.0 locked version 9.9.9 is gone; installed newest (2.0.0)'
            'fake:b done 1.0.0 '
            'fake:elev needs-elevation  '
            'fake:fail failed  installer-failed: exit 1603'
        )
        (Get-FakeState).installed['fake:b'] | Should -Be '1.0.0'
    }

    It 'sends null, never an empty string, for an absent target or lock version' {
        $lock = [LockEntry]@{ RequestDigest = 'x'; Resolution = 'floating'; Version = $null; ResolvedOn = '2026-11-19'; Resolved = @{} }
        $json = ConvertTo-Json -Compress -Depth 8 -InputObject (New-EntryRequest -Entry $script:FakeCatalog.Entries['fake:b'] -Lock $lock -Action install -TargetVersion $null)
        $json | Should -BeLike '*"target_version":null*'
        $json | Should -BeLike '*"version":null*'
        Invoke-Fake apply -Entries @((Req b install)) | Out-Null
        $null -eq (Get-FakeState).calls[0].entries[0].target | Should -BeTrue
    }

    It 'passes the elevated flag through the context' {
        $r = Invoke-Fake apply -Context (Ctx $true) -Entries @((Req elev install))
        $r.Results['fake:elev'].Outcome | Should -Be 'done'
        (Get-FakeState).calls[0].elevated | Should -BeTrue
    }

    It 'returns the env delta' {
        $r = Invoke-Fake apply -Entries @((Req envy install))
        $r.Env.set.WINSTATE_FAKE_MARK | Should -Be 'set-by-env-delta'
        $r.Env.path_prepend | Should -Be @("$(Split-Path -Parent $env:WINSTATE_FAKE_STATE)\fake-bin1", "$(Split-Path -Parent $env:WINSTATE_FAKE_STATE)\fake-bin2")
    }

    It 'lists installed packages' {
        $r = Invoke-Fake list
        $r.Results['*'] | ForEach-Object { "$($_.NativeId) $($_.Version)" } | Should -Be @('a 1.0.0')
    }

    It 'fails every entry with provider-crash when <name>' -ForEach @(
        @{ name = 'the process exits non-zero'; native = 'crash'; reason = 'provider-crash: exit code 3: fake: crashing on purpose' }
        @{ name = 'stdout is not JSON'; native = 'garbage'; reason = 'provider-crash: stdout is not JSON*' }
        @{ name = 'the response breaks the schema'; native = 'schema'; reason = 'provider-crash: response does not match protocol v1*' }
        @{ name = 'the response carries an extra id'; native = 'surplus'; reason = 'provider-crash: provider bug: missing ids `[`], extra ids `[fake:extra`]' }
    ) {
        $r = Invoke-Fake apply -Entries @((Req a install), (Req $native install))
        foreach ($id in 'fake:a', "fake:$native") {
            $r.Results[$id].Outcome | Should -Be 'failed'
            $r.Results[$id].Reason | Should -BeLike $reason
        }
        $probe = Invoke-Fake probe -Entries @((Req $native))
        $probe.Results["fake:$native"].State | Should -Be 'unknown'
    }

    It 'fails with provider-crash when the provider exits before reading a request larger than the pipe buffer' {
        $env:WINSTATE_FAKE_EXIT_EARLY = '1'
        try { $r = Invoke-Fake probe -Entries @(1..2000 | ForEach-Object { Req a }) }
        finally { Remove-Item Env:WINSTATE_FAKE_EXIT_EARLY }
        $r.Results['fake:a'].State | Should -Be 'unknown'
        $r.Results['fake:a'].Detail | Should -Be 'provider-crash: exit code 4: fake: exiting before reading stdin'
    }

    It 'kills a provider that outlives its timeout' {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-Fake probe -Entries @((Req hang)) -Timeout 3
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 30
        $r.Results['fake:hang'].Detail | Should -Be 'provider-crash: timed out after 3 s'
    }
}

Describe 'provider stdout hygiene' {
    It 'keeps stdout one JSON document when the provider writes to every other stream' {
        $m = Read-ProviderManifest (Join-Path $PSScriptRoot 'fixtures/noisy-provider/provider.json')
        $ctx = New-ProviderContext -Provider noisy -DataDir (Join-Path $TestDrive data) -StateDir (Join-Path $TestDrive state) -Elevated $false
        $outcome = Invoke-ProviderProcess -Manifest $m -Request (New-ProviderRequest -Verb probe -Context $ctx -Entries @(@{ id = 'noisy:a' }))
        $outcome.Crash | Should -BeNullOrEmpty
        $outcome.Response.results[0].state | Should -Be 'missing'
        $outcome.Stderr | Should -Match 'host-line'
    }
}

Describe 'contract examples' {
    It 'every example message validates against protocol v1' {
        foreach ($f in Get-ChildItem (Join-Path $script:EngineRoot 'contract/examples') -Filter *.json) {
            Get-JsonErrors (Get-Content $f.FullName -Raw) (Get-SchemaPath 'protocol-v1.schema.json') | Should -Be @() -Because $f.Name
        }
    }
}
