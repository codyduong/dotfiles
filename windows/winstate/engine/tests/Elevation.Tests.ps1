using module ../winstate.psm1
# Exercises the request/response file plumbing with a non-elevated stand-in for the RunAs launch.
# Start-Process is always mocked here: these tests never raise a UAC prompt.
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    $script:Data = Join-Path $TestDrive data
    Copy-FakeProvider (Join-Path $script:Data 'vendor/fake')
    Copy-FakeProvider (Join-Path $script:Data 'vendor/fake2') -Name fake2
    Copy-FakeProvider (Join-Path $script:Data 'vendor/rogue') -Name rogue
    ConvertTo-Json @{ providers = @{ fake = 'vendor/fake'; fake2 = 'vendor/fake2' } } | Set-Content (Join-Path $script:Data 'winstate.toml')
    $modules = Join-Path $TestDrive modules
    New-Item -ItemType Directory (Join-Path $modules PSToml) | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'fixtures/PSToml-stub/PSToml.psm1') (Join-Path $modules PSToml)
    $env:PSModulePath = "$modules;$env:PSModulePath"
    $script:M = @{}
    foreach ($n in 'fake', 'fake2', 'rogue') { $script:M[$n] = Read-ProviderManifest (Join-Path $script:Data "vendor/$n/provider.json") }
    $script:Catalog = ConvertTo-Catalog -Presets @{} -Manifests $script:M -Documents @(@{ Path = 'c.toml'; Data = [ordered]@{
                group = @{ t = @{ description = '' } }
                fake  = @{ a = @{ group = 't'; behavior = 'needs-elevation' } }
                fake2 = @{ b = @{ group = 't' } }
                rogue = @{ x = @{ group = 't' } }
            }
        })
    function Call([string] $Provider, [string] $Id) {
        $ctx = New-ProviderContext -Provider $Provider -DataDir $script:Data -StateDir (Join-Path $TestDrive state) -Elevated $true
        $entry = New-EntryRequest -Entry $script:Catalog.Entries[$Id] -Action install
        @{ Manifest = $script:M[$Provider]; TimeoutSeconds = 60; Request = (New-ProviderRequest -Verb apply -Context $ctx -Entries @($entry)) }
    }
}

Describe 'Invoke-ElevatedBatch' {
    BeforeEach {
        Set-FakeState -Path (Join-Path $TestDrive "state-$([guid]::NewGuid()).json") -Available @{ 'fake:a' = @('1.0.0'); 'fake2:b' = @('3.0.0') }
    }

    It 'runs every call of the wave in one RunAs launch and returns each provider response' {
        Mock Start-Process -ModuleName winstate { & $FilePath @ArgumentList }
        $outcomes = Invoke-ElevatedBatch -RunDir (Join-Path $TestDrive run) -DataDir $script:Data -Calls @((Call fake 'fake:a'), (Call fake2 'fake2:b')) -EnvDeltas @(@{ set = @{ WINSTATE_FAKE_MARK = 'from-parent' } })
        Should -Invoke Start-Process -ModuleName winstate -Times 1 -Exactly -ParameterFilter { $Verb -eq 'RunAs' -and $Wait -and $FilePath -eq [Environment]::ProcessPath }
        $outcomes.Count | Should -Be 2
        $outcomes[0].Crash | Should -BeNullOrEmpty
        $outcomes[0].Response.results[0].outcome | Should -Be 'done'
        $outcomes[1].Response.results[0].version_after | Should -Be '3.0.0'
        $calls = (Get-FakeState).calls
        $calls.elevated | Should -Be @($true, $true)
        $calls.mark | Should -Be @('from-parent', 'from-parent')
        (Get-FakeState).installed.Keys | Sort-Object | Should -Be @('fake:a', 'fake2:b')
    }

    It 'resolves providers by name through the registry, so an unlisted provider never runs elevated' {
        Mock Start-Process -ModuleName winstate { & $FilePath @ArgumentList }
        $outcomes = Invoke-ElevatedBatch -RunDir (Join-Path $TestDrive run) -DataDir $script:Data -Calls @((Call rogue 'rogue:x'), (Call fake2 'fake2:b'))
        $outcomes[0].Crash | Should -Be "provider 'rogue' is not in the registry"
        $outcomes[1].Response.results[0].outcome | Should -Be 'done'
        (Get-FakeState).calls.entries.id | Should -Be @('fake2:b')
        Get-Content (Get-ChildItem (Join-Path $TestDrive run) -Filter '*.request.json' | Select-Object -Last 1).FullName -Raw | Should -Not -BeLike '*provider.json*'
    }

    It 'turns a declined UAC prompt into a crash for every call' {
        Mock Start-Process -ModuleName winstate { throw [ComponentModel.Win32Exception]::new(1223, 'The operation was canceled by the user.') }
        $outcomes = Invoke-ElevatedBatch -RunDir (Join-Path $TestDrive run) -DataDir $script:Data -Calls @((Call fake 'fake:a'), (Call fake2 'fake2:b'))
        $outcomes.Crash | Should -Be @('elevation declined or failed: The operation was canceled by the user.', 'elevation declined or failed: The operation was canceled by the user.')
        (Get-FakeState).calls | Should -BeNullOrEmpty
    }

    It 'reports an elevated run that wrote no response' {
        Mock Start-Process -ModuleName winstate { }
        (Invoke-ElevatedBatch -RunDir (Join-Path $TestDrive run) -DataDir $script:Data -Calls @((Call fake 'fake:a'))).Crash | Should -Be 'the elevated run wrote no response'
    }
}

Describe 'Invoke-Waves elevation' {
    It 'retries an auto entry that answered needs-elevation in the wave''s one elevated batch' {
        Set-FakeState -Path (Join-Path $TestDrive "state-$([guid]::NewGuid()).json") -Available @{ 'fake:a' = @('1.0.0') }
        Mock Start-Process -ModuleName winstate { & $FilePath @ArgumentList }
        $catalog = ConvertTo-Catalog -Presets @{} -Manifests $script:M -Documents @(@{ Path = 'c.toml'; Data = [ordered]@{
                    group = @{ t = @{ description = '' } }
                    fake  = @{ a = @{ group = 't'; behavior = 'needs-elevation'; elevate = 'auto' } }
                }
            })
        $context = [RunContext]@{ DataDir = $script:Data; StateDir = (Join-Path $TestDrive waves); RunId = 'r1'; RevId = 'r0001'; Manifests = $script:M; Catalog = $catalog; Locks = @{ fake = [Lock]@{ Provider = 'fake' } } }
        $plan = [Plan]@{ Waves = @([Wave]@{ Steps = @([Step]@{ Id = 'fake:a'; Provider = 'fake'; Action = 'install'; Why = 'test' }) }) }
        $results = Invoke-Waves -Context $context -Plan $plan -Observed @{} 6>$null
        "$($results.Id) $($results.Outcome) $($results.VersionAfter)" | Should -Be 'fake:a done 1.0.0'
        (Get-FakeState).calls.elevated | Should -Be @($false, $true)
        Should -Invoke Start-Process -ModuleName winstate -Times 1 -Exactly
    }
}
