using module ../winstate.psm1
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    $script:Catalog = Get-FixtureCatalog
    $script:Manifests = Get-TestRegistry

    function Obs([string] $Id, [string] $State, [string] $Version, [string] $Relation, $Update = $null) {
        [Observed]@{ Id = $Id; State = $State; Version = $Version; Relation = $Relation; UpdateAvailable = $Update; Detail = 'probe detail' }
    }
    function Locked([string] $Id, [string] $Version, [string] $Digest) {
        if (-not $Digest) { $Digest = $script:Catalog.Entries[$Id].RequestDigest }
        [LockEntry]@{ RequestDigest = $Digest; Resolution = 'accepted'; Version = $Version; ResolvedOn = '2026-11-19'; Resolved = @{} }
    }
    # Every selected entry not named in $Observed is installed and equal to its lock (or has none).
    function New-Inputs([string[]] $Add, [hashtable] $Observed = @{}, [hashtable] $Locks = @{}, [hashtable] $Manifests = $script:Manifests) {
        $resolved = Resolve-Selection -Catalog $script:Catalog -Selection (New-SelectionValue -Machine m -Add $Add)
        $inputs = [PlanInputs]@{ Catalog = $script:Catalog; Resolved = $resolved; Manifests = $Manifests }
        foreach ($p in $Manifests.Keys) { $inputs.Locks[$p] = [Lock]@{ Provider = $p } }
        foreach ($id in $Locks.Keys) { $inputs.Locks[(Split-EntryId $id).Provider].Entries[$id] = $Locks[$id] }
        foreach ($id in $resolved.Selected.Keys) {
            $inputs.Observed[$id] = if ($Observed.ContainsKey($id)) { $Observed[$id] } else { Obs $id installed '1.0' equal }
            if (-not $Locks.ContainsKey($id) -and $script:Catalog.Entries[$id].State -eq 'present') {
                $inputs.Locks[(Split-EntryId $id).Provider].Entries[$id] = Locked $id '1.0'
            }
        }
        $inputs
    }
    function Row([Plan] $Plan, [string] $Id) { $Plan.Rows | Where-Object Id -EQ $Id }
    function Steps([Plan] $Plan) { , @(Get-PlanSteps $Plan) }
}

Describe 'New-Plan, apply mode' {
    It 'installs a missing locked entry at the lock version and leaves the lock alone' {
        $plan = New-Plan (New-Inputs -Add 'winget:Zoom.Zoom' -Observed @{ 'winget:Zoom.Zoom' = Obs 'winget:Zoom.Zoom' missing } -Locks @{ 'winget:Zoom.Zoom' = Locked 'winget:Zoom.Zoom' '6.2.0' })
        $s = Steps $plan
        $s.Count | Should -Be 1
        $s[0].Action | Should -Be 'install'
        $s[0].TargetVersion | Should -Be '6.2.0'
        $s[0].LockWrite | Should -Be 'none'
        (Row $plan 'winget:Zoom.Zoom').Kind | Should -Be 'missing'
    }

    It 'installs newest and records the lock when the entry has no lock or a stale one' {
        $inputs = New-Inputs -Add 'winget:Zoom.Zoom', 'winget:Neovim.Neovim' -Observed @{
            'winget:Zoom.Zoom'     = Obs 'winget:Zoom.Zoom' missing
            'winget:Neovim.Neovim' = Obs 'winget:Neovim.Neovim' missing
        } -Locks @{ 'winget:Neovim.Neovim' = Locked 'winget:Neovim.Neovim' '0.9' 'sha256:old' }
        $inputs.Locks.winget.Entries.Remove('winget:Zoom.Zoom')
        $s = Steps (New-Plan $inputs)
        $s | ForEach-Object { "$($_.Id) $($_.Action) [$($_.TargetVersion)] $($_.LockWrite) $($_.Why)" } | Should -Be @(
            'winget:Neovim.Neovim install [] observe install newest, re-record lock (catalog entry changed)'
            'winget:Zoom.Zoom install [] observe install newest, record lock'
        )
    }

    It 'degrades a locked entry to newest, with a notice, when the provider cannot pin' {
        $m = Get-TestRegistry
        $m.winget.Pin = $false
        $plan = New-Plan (New-Inputs -Manifests $m -Add 'winget:Zoom.Zoom' -Observed @{ 'winget:Zoom.Zoom' = Obs 'winget:Zoom.Zoom' missing } -Locks @{ 'winget:Zoom.Zoom' = Locked 'winget:Zoom.Zoom' '6.2.0' })
        (Steps $plan)[0].TargetVersion | Should -BeNullOrEmpty
        $plan.Notices | Should -Be @("winget:Zoom.Zoom: provider 'winget' cannot pin; installs newest instead of lock 6.2.0")
    }

    It 'adopts an installed entry with no lock entry by recording what is there' {
        $inputs = New-Inputs -Add 'winget:Zoom.Zoom' -Observed @{ 'winget:Zoom.Zoom' = Obs 'winget:Zoom.Zoom' installed '6.1' 'n/a' }
        $inputs.Locks.winget.Entries.Remove('winget:Zoom.Zoom')
        $plan = New-Plan $inputs
        $s = Steps $plan
        "$($s[0].Action) $($s[0].LockWrite)" | Should -Be 'record observe'
        (Row $plan 'winget:Zoom.Zoom').Why | Should -Be 'record installed 6.1 (lock entry missing)'
    }

    It 'catches a behind entry up to the lock, unless catch-up is off' {
        $observed = @{ 'winget:Zoom.Zoom' = Obs 'winget:Zoom.Zoom' installed '6.0' behind }
        $locks = @{ 'winget:Zoom.Zoom' = Locked 'winget:Zoom.Zoom' '6.2.0' }
        $s = Steps (New-Plan (New-Inputs -Add 'winget:Zoom.Zoom' -Observed $observed -Locks $locks))
        "$($s[0].Action) $($s[0].TargetVersion)" | Should -Be 'upgrade 6.2.0'
        $inputs = New-Inputs -Add 'winget:Zoom.Zoom' -Observed $observed -Locks $locks
        $inputs.CatchUp = $false
        $plan = New-Plan $inputs
        Steps $plan | Should -BeNullOrEmpty
        (Row $plan 'winget:Zoom.Zoom').Kind | Should -Be 'behind'
    }

    It 'never downgrades an ahead entry; it is drift, or degraded after a degraded run' {
        $observed = @{ 'winget:Microsoft.PowerToys' = Obs 'winget:Microsoft.PowerToys' installed '0.101.0' ahead }
        $plan = New-Plan (New-Inputs -Add 'winget:Microsoft.PowerToys' -Observed $observed)
        Steps $plan | Should -BeNullOrEmpty
        (Row $plan 'winget:Microsoft.PowerToys').Kind | Should -Be 'drift'
        $inputs = New-Inputs -Add 'winget:Microsoft.PowerToys' -Observed $observed
        $inputs.LastResult['winget:Microsoft.PowerToys'] = @{ action = 'install'; outcome = 'degraded' }
        (Row (New-Plan $inputs) 'winget:Microsoft.PowerToys').Kind | Should -Be 'degraded'
    }

    It 'observes self-updating and latest entries without steps' {
        $c = $script:Catalog
        $c.Entries['winget:Zoom.Zoom'].Policy = 'latest'
        try {
            $plan = New-Plan (New-Inputs -Add 'winget:Valve.Steam', 'winget:Zoom.Zoom' -Observed @{
                    'winget:Valve.Steam' = Obs 'winget:Valve.Steam' installed '3.0' ahead
                    'winget:Zoom.Zoom'   = Obs 'winget:Zoom.Zoom' installed '6.0' equal $true
                })
            Steps $plan | Should -BeNullOrEmpty
            $plan.Rows | ForEach-Object { "$($_.Id) $($_.Kind)" } | Should -Be @('winget:Valve.Steam drift', 'winget:Zoom.Zoom outdated')
        }
        finally { $c.Entries['winget:Zoom.Zoom'].Policy = 'locked' }
    }

    It 'removes a declared-absent entry that is present, elevated by the provider default' {
        $plan = New-Plan (New-Inputs -Add 'appx:Microsoft.BingNews', 'appx:Microsoft.BingWeather' -Observed @{
                'appx:Microsoft.BingNews'    = Obs 'appx:Microsoft.BingNews' installed '4.55'
                'appx:Microsoft.BingWeather' = Obs 'appx:Microsoft.BingWeather' missing
            })
        $s = Steps $plan
        "$($s.Id) $($s.Action) $($s.Elevated) $($s.LockWrite)" | Should -Be 'appx:Microsoft.BingNews remove True none'
        $plan.Rows | ForEach-Object { "$($_.Id) $($_.Kind)" } | Should -Be @('appx:Microsoft.BingNews present', 'appx:Microsoft.BingWeather ok')
    }

    It 'does not plan a removal again that the last run skipped, and says so in a notice' {
        $inputs = New-Inputs -Add 'appx:Microsoft.BingNews', 'appx:Microsoft.BingWeather' -Observed @{
            'appx:Microsoft.BingNews'    = Obs 'appx:Microsoft.BingNews' installed '4.55'
            'appx:Microsoft.BingWeather' = Obs 'appx:Microsoft.BingWeather' installed '4.53'
        }
        $inputs.LastResult['appx:Microsoft.BingNews'] = @{ action = 'remove'; outcome = 'skipped'; reason = 'Microsoft.BingNews is marked NonRemovable by Windows'; before = @{ state = 'installed'; version = '4.55' } }
        $inputs.LastResult['appx:Microsoft.BingWeather'] = @{ action = 'remove'; outcome = 'failed' }
        $plan = New-Plan $inputs
        (Steps $plan).Id | Should -Be @('appx:Microsoft.BingWeather')
        (Row $plan 'appx:Microsoft.BingNews').Kind | Should -Be 'present'
        $plan.Notices | Should -Be @('appx:Microsoft.BingNews: not planned to remove again; the last run skipped it: Microsoft.BingNews is marked NonRemovable by Windows')
    }

    It 'plans a skipped removal again once the observation differs from what the skipped run saw' {
        $inputs = New-Inputs -Add 'appx:Microsoft.BingNews', 'appx:Microsoft.BingWeather' -Observed @{
            'appx:Microsoft.BingNews'    = Obs 'appx:Microsoft.BingNews' installed '4.60'
            'appx:Microsoft.BingWeather' = Obs 'appx:Microsoft.BingWeather' installed '4.53'
        }
        $inputs.LastResult['appx:Microsoft.BingNews'] = @{ action = 'remove'; outcome = 'skipped'; reason = 'NonRemovable'; before = @{ state = 'installed'; version = '4.55' } }
        $inputs.LastResult['appx:Microsoft.BingWeather'] = @{ action = 'remove'; outcome = 'skipped'; reason = 'NonRemovable'; before = @{ state = 'installed'; version = '4.53' } }
        (Steps (New-Plan $inputs)).Id | Should -Be @('appx:Microsoft.BingNews')
    }

    It 'orders steps into waves by requires and provider requires' {
        $plan = New-Plan (New-Inputs -Add 'mise:ripgrep', 'script:meslo-nerd-font', 'winget:Zoom.Zoom' -Observed @{
                'mise:ripgrep'                   = Obs 'mise:ripgrep' missing
                'winget:jdx.mise'                = Obs 'winget:jdx.mise' missing
                'script:meslo-nerd-font'         = Obs 'script:meslo-nerd-font' missing
                'winget:JanDeDobbeleer.OhMyPosh' = Obs 'winget:JanDeDobbeleer.OhMyPosh' missing
                'winget:Zoom.Zoom'               = Obs 'winget:Zoom.Zoom' missing
            })
        $plan.Waves.Count | Should -Be 2
        $plan.Waves[0].Steps.Id | Should -Be @('winget:JanDeDobbeleer.OhMyPosh', 'winget:jdx.mise', 'winget:Zoom.Zoom')
        $plan.Waves[1].Steps.Id | Should -Be @('mise:ripgrep', 'script:meslo-nerd-font')
        ($plan.Waves[1].Steps | Where-Object Id -EQ 'mise:ripgrep').DependsOn | Should -Be @('winget:jdx.mise')
        ($plan.Waves[1].Steps | Where-Object Id -EQ 'script:meslo-nerd-font').Elevated | Should -BeTrue
    }

    It 'puts a dependant in the first wave when its dependency needs no step' {
        $plan = New-Plan (New-Inputs -Add 'mise:ripgrep' -Observed @{ 'mise:ripgrep' = Obs 'mise:ripgrep' missing })
        $plan.Waves.Count | Should -Be 1
        $plan.Waves[0].Steps.Id | Should -Be @('mise:ripgrep')
        $plan.Waves[0].Steps[0].DependsOn | Should -Be @()
    }

    It 'blocks the dependants of an entry the probe could not see' {
        $plan = New-Plan (New-Inputs -Add 'script:terminal-icons-fork' -Observed @{
                'winget:Git.Git'             = Obs 'winget:Git.Git' unknown
                'script:terminal-icons-fork' = Obs 'script:terminal-icons-fork' missing
            })
        Steps $plan | Should -BeNullOrEmpty
        (Row $plan 'winget:Git.Git').Kind | Should -Be 'unknown'
        $plan.Notices | Should -Be @('script:terminal-icons-fork: blocked: requires winget:Git.Git (unknown); would install')
    }

    It 'names the root cause when a block passes through a blocked dependency' {
        $catalog = ConvertTo-Catalog -Manifests $script:Manifests -Presets @{} -Documents @(@{ Path = 'x.toml'; Data = [ordered]@{
                    group  = @{ core = @{ description = 'core' } }
                    winget = [ordered]@{ root = @{ group = 'core' }; mid = @{ group = 'core'; requires = @('winget:root') }; leaf = @{ group = 'core'; requires = @('winget:mid') } }
                }
            })
        $resolved = Resolve-Selection -Catalog $catalog -Selection (New-SelectionValue -Machine m -Add 'group:core')
        $observed = @{ 'winget:root' = Obs 'winget:root' unknown; 'winget:mid' = Obs 'winget:mid' missing; 'winget:leaf' = Obs 'winget:leaf' missing }
        $locks = @{ winget = [Lock]@{ Provider = 'winget' } }
        $plan = New-Plan ([PlanInputs]@{ Catalog = $catalog; Resolved = $resolved; Locks = $locks; Observed = $observed; Manifests = $script:Manifests })
        $plan.Notices | Should -Be @(
            'winget:leaf: blocked: requires winget:mid, which waits on winget:root (unknown); would install'
            'winget:mid: blocked: requires winget:root (unknown); would install'
        )
    }
}

Describe 'New-Plan over a real mise probe' {
    BeforeAll {
        $env:WINSTATE_MISE_EXE = Join-Path $PSScriptRoot 'fixtures/fake-mise.ps1'
        $env:WINSTATE_MISE_CONF_FILE = Join-Path $TestDrive 'conf.d/winstate.toml'
    }
    AfterAll { Remove-Item Env:WINSTATE_MISE_EXE, Env:WINSTATE_MISE_CONF_FILE, Env:WINSTATE_FAKE_MISE_LS -ErrorAction SilentlyContinue }

    It 'removes a winget tool only in a wave after mise declares its replacement' {
        $manifests = Get-ProviderRegistry -EngineRoot $script:EngineRoot -DataDir $TestDrive
        $catalog = ConvertTo-Catalog -Manifests $manifests -Presets @{} -Documents @(@{ Path = 'x.toml'; Data = [ordered]@{
                    group  = [ordered]@{ cli = @{ description = 'cli' }; core = @{ description = 'core' } }
                    winget = [ordered]@{ 'jdx.mise' = @{ group = 'core' }; 'GitHub.cli' = [ordered]@{ group = 'cli'; state = 'absent'; requires = @('mise:gh') } }
                    mise   = [ordered]@{ gh = @{ group = 'cli' } }
                }
            })
        $resolved = Resolve-Selection -Catalog $catalog -Selection (New-SelectionValue -Machine m -Add 'group:cli')
        $env:WINSTATE_FAKE_MISE_LS = '{"gh":[{"version":"2.89.0","installed":true}]}'
        $run = [RunContext]@{ DataDir = $TestDrive; StateDir = $TestDrive; Manifests = $manifests; Locks = @{} }
        $probe = Invoke-ProviderVerb -Context $run -Verb probe -Entries @($catalog.Entries['mise:gh'])
        $observed = @{
            'mise:gh'           = $probe['mise:gh']
            'winget:jdx.mise'   = [Observed]@{ Id = 'winget:jdx.mise'; State = 'installed'; Version = '2026.4.0'; Relation = 'n/a' }
            'winget:GitHub.cli' = [Observed]@{ Id = 'winget:GitHub.cli'; State = 'installed'; Version = '2.80.0'; Relation = 'n/a' }
        }
        $locks = @{ winget = [Lock]@{ Provider = 'winget' }; mise = [Lock]@{ Provider = 'mise' } }
        $plan = New-Plan ([PlanInputs]@{ Catalog = $catalog; Resolved = $resolved; Locks = $locks; Observed = $observed; Manifests = $manifests })
        $plan.Waves | ForEach-Object { ($_.Steps | ForEach-Object { "$($_.Action) $($_.Id)" }) -join ', ' } | Should -Be @(
            'install mise:gh, record winget:jdx.mise'
            'remove winget:GitHub.cli'
        )
        (Row $plan 'mise:gh').Why | Should -Be 'declare installed 2.89.0, record lock'
    }
}

Describe 'New-Plan, upgrade mode' {
    It 'installs or upgrades to the candidate, records a changed lock, never downgrades' {
        $ids = 'winget:Zoom.Zoom', 'winget:Neovim.Neovim', 'winget:Microsoft.PowerToys', 'winget:Git.Git', 'winget:gerardog.gsudo', 'winget:OBSProject.OBSStudio'
        $inputs = New-Inputs -Add $ids
        $inputs.Mode = 'upgrade'
        $inputs.Candidates = @{
            'winget:Zoom.Zoom'            = Locked 'winget:Zoom.Zoom' '7.0'
            'winget:Neovim.Neovim'        = Locked 'winget:Neovim.Neovim' '0.12'
            'winget:Microsoft.PowerToys'  = Locked 'winget:Microsoft.PowerToys' '0.99'
            'winget:Git.Git'              = Locked 'winget:Git.Git' '1.0'
            'winget:gerardog.gsudo'       = Locked 'winget:gerardog.gsudo' '2.6'
            'winget:OBSProject.OBSStudio' = $null
        }
        $inputs.Observed['winget:Zoom.Zoom'] = Obs 'winget:Zoom.Zoom' installed '6.0' behind
        $inputs.Observed['winget:Neovim.Neovim'] = Obs 'winget:Neovim.Neovim' missing
        $inputs.Observed['winget:Microsoft.PowerToys'] = Obs 'winget:Microsoft.PowerToys' installed '0.101' ahead
        $inputs.Observed['winget:gerardog.gsudo'] = Obs 'winget:gerardog.gsudo' installed '2.6' equal
        $plan = New-Plan $inputs
        (Steps $plan) | ForEach-Object { "$($_.Id) $($_.Action) $($_.TargetVersion) $($_.LockWrite) $($_.Candidate.Version)" } | Should -Be @(
            'winget:gerardog.gsudo record 2.6 candidate 2.6'
            'winget:Neovim.Neovim install 0.12 candidate 0.12'
            'winget:Zoom.Zoom upgrade 7.0 candidate 7.0'
        )
        $plan.Rows | ForEach-Object { "$($_.Id) $($_.Kind) $($_.Why)" } | Should -Be @(
            'winget:gerardog.gsudo ok lock 1.0 -> 2.6'
            'winget:Git.Git ok at newest; lock unchanged'
            'winget:Microsoft.PowerToys drift ahead of newest 0.99; never downgraded'
            'winget:Neovim.Neovim missing install 0.12'
            'winget:OBSProject.OBSStudio unknown resolve failed; lock unchanged'
            'winget:Zoom.Zoom outdated 6.0 -> 7.0'
        )
    }
}

Describe 'Format-Plan' {
    It 'prints waves, notices and the lock summary' {
        $plan = New-Plan (New-Inputs -Add 'mise:ripgrep' -Observed @{
                'mise:ripgrep'    = Obs 'mise:ripgrep' missing
                'winget:jdx.mise' = Obs 'winget:jdx.mise' installed '2026.4.0' behind
            } -Locks @{ 'winget:jdx.mise' = Locked 'winget:jdx.mise' '2026.11.2' })
        Format-Plan $plan | Should -Be @(
            'Wave 1'
            '  winget     jdx.mise                         upgrade  2026.11.2        upgrade to lock 2026.11.2'
            'Wave 2'
            '  mise       ripgrep                          install  1.0              install 1.0 (lock)'
        )
    }

    It 'says when there is nothing to do' {
        Format-Plan (New-Plan (New-Inputs -Add 'winget:Zoom.Zoom')) | Should -Be 'Nothing to do.'
    }
}
