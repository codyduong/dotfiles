using module ../winstate.psm1
# Test builders, dot-sourced by every engine *.Tests.ps1 in BeforeAll. Each test file loads the engine itself
# with `using module ../winstate.psm1`, which is also what makes the engine's classes visible here.

$script:EngineRoot = Split-Path -Parent $PSScriptRoot

# The official providers exactly as the engine loads them; fresh objects on every call, so a test may change one.
function Get-TestRegistry { Get-ProviderRegistry -EngineRoot $script:EngineRoot -DataDir $script:EngineRoot }

# A small fixture catalog (four catalog files) and presets.toml, as parsed dictionaries.
function Get-FixtureDocuments {
    $core = [ordered]@{
        group     = [ordered]@{
            core  = @{ description = 'Needed by the engine and by every machine' }
            shell = @{ description = 'PowerShell profile, prompt, completions' }
            cli   = @{ description = 'Command-line tools (mise-owned)' }
        }
        winget    = [ordered]@{
            'Microsoft.PowerShell'      = @{ group = 'core' }
            'Git.Git'                   = @{ group = 'core' }
            'jdx.mise'                  = @{ group = 'core' }
            'gerardog.gsudo'            = @{ group = 'core' }
            'JanDeDobbeleer.OhMyPosh'   = @{ group = 'shell' }
            'Microsoft.WindowsTerminal' = @{ group = 'shell'; policy = 'self-updating' }
            'wez.wezterm'               = @{ group = 'shell'; version = '20240203-110809-5046fc22' }
        }
        psgallery = [ordered]@{
            'PSFzf'        = @{ group = 'shell'; version = '2.5.22' }
            'posh-git'     = @{ group = 'shell' }
            'alias-tips'   = @{ group = 'shell'; prerelease = $true }
            'psake'        = @{ group = 'shell' }
            'BuildHelpers' = @{ group = 'shell' }
        }
        mise      = [ordered]@{
            'ripgrep' = @{ group = 'cli' }
            'fd'      = @{ group = 'cli' }
            'uv'      = @{ group = 'cli' }
        }
        script    = [ordered]@{
            'terminal-icons-fork' = [ordered]@{ group = 'shell'; requires = @('winget:Git.Git', 'psgallery:psake', 'psgallery:BuildHelpers'); inputs = @{ rev = '518cb7d' } }
            'meslo-nerd-font'     = [ordered]@{ group = 'shell'; requires = @('winget:JanDeDobbeleer.OhMyPosh'); elevate = 'always'; inputs = @{ font = 'Meslo' } }
        }
    }
    $debloat = [ordered]@{
        group = @{ debloat = @{ description = 'Strip inbox/consumer apps (AppX)' } }
        appx  = [ordered]@{ 'Microsoft.BingNews' = @{ group = 'debloat' }; 'Microsoft.BingWeather' = @{ group = 'debloat' } }
    }
    $desktop = [ordered]@{
        group  = [ordered]@{
            desktop            = @{ description = 'Daily desktop apps' }
            browsers           = @{ description = 'Browsers' }
            comms              = @{ description = 'Chat and meetings' }
            gaming             = @{ description = 'Games and launchers' }
            creative           = @{ description = 'Creative apps' }
            '3d-printing'      = @{ description = 'Slicers and printer tools' }
            'windows-features' = @{ description = 'Optional Windows features' }
        }
        winget = [ordered]@{
            'Google.Chrome'        = @{ group = 'browsers'; policy = 'self-updating' }
            'Discord.Discord'      = @{ group = 'comms'; policy = 'self-updating' }
            'Zoom.Zoom'            = @{ group = 'comms' }
            'OBSProject.OBSStudio' = @{ group = 'desktop' }
            'Valve.Steam'          = @{ group = 'gaming'; policy = 'self-updating' }
            'KDE.Krita'            = @{ group = 'creative' }
            'Ultimaker.Cura'       = @{ group = '3d-printing' }
        }
    }
    $dev = [ordered]@{
        group  = [ordered]@{
            dev        = @{ description = 'Languages and build tooling' }
            cloud      = @{ description = 'Cloud and infra CLIs' }
            editors    = @{ description = 'Editors and IDEs' }
            containers = @{ description = 'Docker and friends' }
        }
        mise   = [ordered]@{
            'node'             = @{ group = 'dev'; version = '24' }
            'cargo:cocogitto'  = @{ group = 'dev' }
            'npm:@yaakapp/cli' = @{ group = 'dev' }
            'kubectl'          = @{ group = 'cloud' }
        }
        winget = [ordered]@{
            'Microsoft.VisualStudioCode' = @{ group = 'editors'; policy = 'self-updating' }
            'Neovim.Neovim'              = @{ group = 'editors' }
            'Docker.DockerDesktop'       = @{ group = 'containers'; requires = @('winget:Microsoft.WSL'); elevate = 'auto' }
            'Microsoft.WSL'              = @{ group = 'containers'; elevate = 'always' }
            'Microsoft.PowerToys'        = @{ group = 'dev' }
        }
    }
    @(
        @{ Path = 'catalog/core.toml'; Data = $core }
        @{ Path = 'catalog/debloat.toml'; Data = $debloat }
        @{ Path = 'catalog/desktop.toml'; Data = $desktop }
        @{ Path = 'catalog/dev.toml'; Data = $dev }
    )
}

function Get-FixturePresets {
    [ordered]@{
        preset = [ordered]@{
            base        = @{ description = 'Every machine'; groups = @('core', 'shell', 'cli') }
            dev         = @{ description = 'Dev tooling'; extends = @('base'); groups = @('dev', 'cloud', 'editors', 'containers') }
            server      = @{ description = 'No desktop'; extends = @('dev'); groups = @('windows-features') }
            workstation = @{ description = 'Daily driver'; extends = @('dev'); groups = @('desktop', 'browsers', 'comms', 'windows-features', 'debloat') }
            personal    = @{ description = 'Home machine'; extends = @('workstation'); groups = @('gaming', 'creative') }
        }
    }
}

function Get-FixtureCatalog {
    ConvertTo-Catalog -Documents (Get-FixtureDocuments) -Presets (Get-FixturePresets) -Manifests (Get-TestRegistry)
}

$script:FakeProviderDir = Join-Path $PSScriptRoot 'fixtures/fake-provider'

# Writes the fake provider's machine state and points $env:WINSTATE_FAKE_STATE at it.
function Set-FakeState {
    param([string] $Path, [hashtable] $Installed = @{}, [hashtable] $Available = @{})
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    ConvertTo-Json -Depth 8 -InputObject @{ installed = $Installed; available = $Available; calls = @() } | Set-Content -LiteralPath $Path
    $env:WINSTATE_FAKE_STATE = $Path
}

function Get-FakeState { Get-Content -LiteralPath $env:WINSTATE_FAKE_STATE -Raw | ConvertFrom-Json -AsHashtable -DateKind String }

# A copy of the fake provider under another name, for multi-provider and third-party tests.
function Copy-FakeProvider {
    param([string] $Destination, [string] $Name = 'fake', [string[]] $RequiresEntries)
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    Copy-Item (Join-Path $script:FakeProviderDir '*') $Destination
    $manifest = Get-Content (Join-Path $Destination 'provider.json') -Raw | ConvertFrom-Json -AsHashtable
    $manifest.name = $Name
    if ($RequiresEntries) { $manifest.requires = @{ entries = $RequiresEntries } }
    ConvertTo-Json -InputObject $manifest -Depth 16 | Set-Content (Join-Path $Destination 'provider.json')
}

# Scrubs inherited GIT_* variables and isolates global/system config, for tests that create git repos.
function Initialize-IsolatedGit {
    param([string] $Root)
    Get-ChildItem env: | Where-Object Name -Like 'GIT_*' | ForEach-Object { Remove-Item "env:$($_.Name)" }
    $env:GIT_CONFIG_GLOBAL = Join-Path $Root 'gitconfig-global'
    $env:GIT_CONFIG_NOSYSTEM = '1'
    Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value "[user]`n`tname = winstate-test`n`temail = test@example.invalid`n[init]`n`tdefaultBranch = main"
}
