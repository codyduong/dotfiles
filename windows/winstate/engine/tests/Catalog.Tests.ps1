using module ../winstate.psm1
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    function Get-Error([scriptblock] $Block) { try { & $Block; $null } catch { $_.Exception.Message } }
}

Describe 'ConvertTo-Catalog' {
    It 'parses the fixture catalog with provider defaults applied' {
        $c = Get-FixtureCatalog
        $c.Entries.Count | Should -Be 35
        $git = $c.Entries['WINGET:git.git']
        $git.Id | Should -Be 'winget:Git.Git'
        $git.Policy | Should -Be 'locked'
        $git.State | Should -Be 'present'
        $git.Elevate | Should -Be 'auto'
        $news = $c.Entries['appx:Microsoft.BingNews']
        $news.State | Should -Be 'absent'
        $news.Elevate | Should -Be 'always'
        $c.Entries['script:terminal-icons-fork'].Requires | Should -Be @('winget:Git.Git', 'psgallery:psake', 'psgallery:BuildHelpers')
        $c.Entries['script:terminal-icons-fork'].Native.Keys | Should -Be @('inputs')
        $c.Entries['mise:npm:@yaakapp/cli'].NativeId | Should -Be 'npm:@yaakapp/cli'
        $c.Entries['mise:ripgrep'].Requires | Should -Be @('winget:jdx.mise')
        $c.Entries['winget:jdx.mise'].Requires | Should -Be @()
    }

    It 'computes request_digest as sha256 of canonical {native, state}' {
        $c = Get-FixtureCatalog
        $expected = 'sha256:' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('{"native":{},"state":"present"}'))).ToLowerInvariant()
        $c.Entries['winget:Git.Git'].RequestDigest | Should -Be $expected
        $pinned = 'sha256:' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('{"native":{"version":"2.5.22"},"state":"present"}'))).ToLowerInvariant()
        $c.Entries['psgallery:PSFzf'].RequestDigest | Should -Be $pinned
    }

    It 'sorts entries by id, ignoring case' {
        $c = Get-FixtureCatalog
        @($c.Entries.Keys)[0..2] | Should -Be @('appx:Microsoft.BingNews', 'appx:Microsoft.BingWeather', 'mise:cargo:cocogitto')
    }

    It 'rejects tables for providers the engine cannot load, which is how scoop stays out' {
        $docs = @(Get-FixtureDocuments) + @{ Path = 'catalog/extra.toml'; Data = [ordered]@{ scoop = @{ git = @{ group = 'core' } }; github = @{} } }
        $msg = Get-Error { ConvertTo-Catalog -Documents $docs -Presets (Get-FixturePresets) -Manifests (Get-TestRegistry) }
        $msg | Should -BeLike '*catalog/extra.toml: unknown provider table `[scoop`]; providers: appx, mise, psgallery, script, winget*'
        $msg | Should -BeLike '*catalog/extra.toml: unknown provider table `[github`]*'
    }

    It 'collects every entry error into one report' {
        $bad = [ordered]@{
            winget    = [ordered]@{
                'git.git'  = @{ group = 'core' }
                'A.B'      = @{ group = 'nope' }
                'C.D'      = @{ group = 'core'; policy = 'sometimes' }
                'E.F'      = @{ group = 'core'; requires = @('winget:Missing.Thing') }
                'Loop.One' = @{ group = 'core'; requires = @('winget:Loop.Two') }
                'Loop.Two' = @{ group = 'core'; requires = @('winget:Loop.One') }
            }
            psgallery = @{ 'NoGroup' = @{ version = '1' } }
            script    = @{ 'no-test' = @{ group = 'core'; run = 'x.ps1' } }
        }
        $manifests = Get-TestRegistry
        $manifests.psgallery.ApplyActions = @('install')
        $bad.psgallery['Absent'] = @{ group = 'core'; state = 'absent' }
        $bad.psgallery['Elev'] = @{ group = 'core'; elevate = 'always' }
        $docs = @(Get-FixtureDocuments) + @{ Path = 'catalog/bad.toml'; Data = $bad }
        $msg = Get-Error { ConvertTo-Catalog -Documents $docs -Presets (Get-FixturePresets) -Manifests $manifests }
        $msg | Should -BeLike 'catalog is invalid:*'
        $msg | Should -BeLike '*catalog/bad.toml: winget:git.git: duplicate of the entry in catalog/core.toml*'
        $msg | Should -BeLike "*winget:A.B: group 'nope' is not declared*"
        $msg | Should -BeLike '*winget:C.D: *sometimes*'
        $msg | Should -BeLike "*winget:E.F requires unknown entry 'winget:Missing.Thing'*"
        $msg | Should -BeLike '*requires cycle: winget:Loop.One -> winget:Loop.Two -> winget:Loop.One*'
        $msg | Should -BeLike "*psgallery:NoGroup: missing required key 'group'*"
        $msg | Should -BeLike "*script:no-test: *run*"
        $msg | Should -BeLike "*psgallery:Absent: state 'absent' needs a provider that can remove*"
        $msg | Should -BeLike "*psgallery:Elev: elevate 'always' but provider 'psgallery' has elevation 'never'*"
    }

    It 'rejects provider-specific keys when the provider declares no entry_schema' {
        $m = Get-TestRegistry
        $m.winget.EntrySchemaJson = $null
        $msg = Get-Error { ConvertTo-Catalog -Documents (Get-FixtureDocuments) -Presets (Get-FixturePresets) -Manifests $m }
        $msg | Should -BeLike "*winget:wez.wezterm: provider 'winget' declares no entry_schema, so keys version are not allowed*"
    }

    It 'requires the entries a used provider depends on' {
        $docs = @(@{ Path = 'catalog/a.toml'; Data = [ordered]@{ group = @{ cli = @{ description = '' } }; mise = @{ fd = @{ group = 'cli' } } } })
        $msg = Get-Error { ConvertTo-Catalog -Documents $docs -Presets @{} -Manifests (Get-TestRegistry) }
        $msg | Should -BeLike "*provider 'mise' requires entry 'winget:jdx.mise', which is not in the catalog*"
    }

    It 'validates presets: undeclared groups, unknown extends, cycles' {
        $presets = [ordered]@{ preset = [ordered]@{
                a = @{ groups = @('core', 'ghost'); extends = @('b') }
                b = @{ extends = @('a') }
                c = @{ extends = @('zzz') }
            }
        }
        $msg = Get-Error { ConvertTo-Catalog -Documents (Get-FixtureDocuments) -Presets $presets -Manifests (Get-TestRegistry) }
        $msg | Should -BeLike "*preset 'a' names undeclared group 'ghost'*"
        $msg | Should -BeLike "*preset 'c' extends unknown preset 'zzz'*"
        $msg | Should -BeLike '*preset extends cycle: *a -> b -> a*'
    }
}
