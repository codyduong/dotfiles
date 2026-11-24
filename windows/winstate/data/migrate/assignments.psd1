@{
    # The group-assignment table read by from-inventory.ps1. Edit this file, rerun the generator, review the catalog diff.
    # Keys per entry: Group (required), Policy (locked|latest|self-updating), State (present|absent), Requires, Elevate, Note,
    # plus provider keys (Version, Prerelease). Everything else is an error.

    Groups   = @(
        @{ Name = 'core'; Description = 'Needed by the engine and by every machine' }
        @{ Name = 'shell'; Description = 'PowerShell profile, prompt, terminal, completions' }
        @{ Name = 'cli'; Description = 'Command-line tools' }
        @{ Name = 'dev'; Description = 'Languages, SDKs and build tooling' }
        @{ Name = 'editors'; Description = 'Editors and IDEs' }
        @{ Name = 'containers'; Description = 'Docker and friends' }
        @{ Name = 'cloud'; Description = 'Cloud and infrastructure CLIs' }
        @{ Name = 'desktop'; Description = 'Daily desktop apps and utilities' }
        @{ Name = 'browsers'; Description = 'Browsers' }
        @{ Name = 'comms'; Description = 'Chat, mail and meetings' }
        @{ Name = 'gaming'; Description = 'Games and launchers' }
        @{ Name = 'creative'; Description = 'Creative, media and streaming apps' }
        @{ Name = 'hardware'; Description = 'Peripheral and device utilities (keyboards, mice, controllers)' }
        @{ Name = '3d-printing'; Description = 'Slicers and printer tools' }
        @{ Name = 'windows-features'; Description = 'Optional Windows features and system components' }
        @{ Name = 'debloat'; Description = 'Strip inbox and consumer AppX apps, current user and provisioned' }
    )

    Winget   = @{
        # core
        'Microsoft.PowerShell'                        = @{ Group = 'core'; Note = 'engine host (pwsh 7)' }
        'Git.Git'                                     = @{ Group = 'core' }
        'jdx.mise'                                    = @{ Group = 'core'; Note = 'host for the mise provider; winget lags upstream and self-update is off' }
        'gerardog.gsudo'                              = @{ Group = 'core'; Note = 'interactive sudo for the human; the engine does not depend on it' }
        # shell
        'JanDeDobbeleer.OhMyPosh'                     = @{ Group = 'shell' }
        'Microsoft.WindowsTerminal'                   = @{ Group = 'shell'; Policy = 'self-updating' }
        'wez.wezterm'                                 = @{ Group = 'shell' }
        # cli
        '7zip.7zip'                                   = @{ Group = 'cli'; Note = 'stays on winget for Explorer shell integration' }
        'Gyan.FFmpeg'                                 = @{ Group = 'cli' }
        'ImageMagick.ImageMagick'                     = @{ Group = 'cli' }
        'jftuga.less'                                 = @{ Group = 'cli' }
        'GnuWin32.Grep'                               = @{ Group = 'cli'; Note = '2009 build, a removal candidate: Git for Windows ships GNU grep' }
        'Fastfetch-cli.Fastfetch'                     = @{ Group = 'cli' }
        'GnuPG.GnuPG'                                 = @{ Group = 'cli' }
        # cli tools that moved to mise (approved dedup): the winget copy is declared absent once the mise copy exists
        'junegunn.fzf'                                = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:fzf', 'script:mise-shims-path'); Note = 'moved to mise' }
        'ajeetdsouza.zoxide'                          = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:zoxide', 'script:mise-shims-path'); Note = 'moved to mise' }
        'sharkdp.bat'                                 = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:bat', 'script:mise-shims-path'); Note = 'moved to mise' }
        'dandavison.delta'                            = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:delta', 'script:mise-shims-path'); Note = 'moved to mise' }
        'sxyazi.yazi'                                 = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:yazi', 'script:mise-shims-path'); Note = 'moved to mise' }
        'BurntSushi.ripgrep.MSVC'                     = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:ripgrep', 'script:mise-shims-path'); Note = 'moved to mise' }
        'sharkdp.fd'                                  = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:fd', 'script:mise-shims-path'); Note = 'moved to mise' }
        'jqlang.jq'                                   = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:jq', 'script:mise-shims-path'); Note = 'moved to mise' }
        'GitHub.cli'                                  = @{ Group = 'cli'; State = 'absent'; Requires = @('mise:gh', 'script:mise-shims-path'); Note = 'moved to mise' }
        # dev
        'Microsoft.DotNet.SDK.8'                      = @{ Group = 'dev' }
        'Microsoft.DotNet.SDK.9'                      = @{ Group = 'dev' }
        'Microsoft.VisualStudio.2022.BuildTools'      = @{ Group = 'dev' }
        'Microsoft.WindowsSDK.10.0.28000'             = @{ Group = 'dev' }
        'WiXToolset.WiXToolset'                       = @{ Group = 'dev' }
        'Microsoft.WinDbg'                            = @{ Group = 'dev' }
        'Rustlang.Rustup'                             = @{ Group = 'dev' }
        'MSYS2.MSYS2'                                 = @{ Group = 'dev'; Note = 'base for the msys2 script step; replaces the GitHub release installer in install.ps1' }
        'Git.GCM'                                     = @{ Group = 'dev'; Requires = @('winget:Git.Git'); Note = 'replaces the GitHub release gcmuser installer; verify Git for Windows does not already bundle it' }
        'Anthropic.ClaudeCode'                        = @{ Group = 'dev'; Policy = 'self-updating'; Note = 'replaces the irm | iex installer' }
        'Yaak.app'                                    = @{ Group = 'dev'; Policy = 'self-updating' }
        'PostgreSQL.PostgreSQL.17'                    = @{ Group = 'dev' }
        'RProject.R'                                  = @{ Group = 'dev' }
        'Oracle.JDK.24'                               = @{ Group = 'dev'; Note = 'mise owns java (temurin-17); drop this if nothing needs a system JDK' }
        'WiresharkFoundation.Wireshark'               = @{ Group = 'dev' }
        'CoreyButler.NVMforWindows'                   = @{ Group = 'dev'; State = 'absent'; Requires = @('mise:node', 'script:mise-shims-path'); Note = 'NVM dropped, mise owns node (approved)' }
        'OpenJS.NodeJS.20'                            = @{ Group = 'dev'; State = 'absent'; Requires = @('mise:node', 'script:mise-shims-path'); Note = 'mise owns node (approved)' }
        'GoLang.Go'                                   = @{ Group = 'dev'; State = 'absent'; Requires = @('mise:go', 'script:mise-shims-path'); Note = 'moved to mise' }
        # editors
        'Microsoft.VisualStudioCode'                  = @{ Group = 'editors'; Policy = 'self-updating' }
        'Neovim.Neovim'                               = @{ Group = 'editors' }
        'vim.vim'                                     = @{ Group = 'editors' }
        # containers
        'Docker.DockerDesktop'                        = @{ Group = 'containers'; Policy = 'self-updating'; Requires = @('winget:Microsoft.WSL') }
        # cloud
        'Amazon.AWSCLI'                               = @{ Group = 'cloud' }
        'Amazon.SessionManagerPlugin'                 = @{ Group = 'cloud' }
        'Google.CloudSDK'                             = @{ Group = 'cloud'; Policy = 'self-updating' }
        # desktop
        'AutoHotkey.AutoHotkey'                       = @{ Group = 'desktop' }
        'voidtools.Everything'                        = @{ Group = 'desktop' }
        'LGUG2Z.komorebi'                             = @{ Group = 'desktop' }
        'valinet.ExplorerPatcher'                     = @{ Group = 'desktop'; Note = 'Windows 11 build 22621+ only; install.ps1 gated it on the build number' }
        'Microsoft.PowerToys'                         = @{ Group = 'desktop' }
        'lin-ycv.EverythingPowerToys'                 = @{ Group = 'desktop'; Requires = @('winget:Microsoft.PowerToys', 'winget:voidtools.Everything'); Note = 'replaces the GitHub zip copy in install.ps1' }
        'Microsoft.Sysinternals.ProcessExplorer'      = @{ Group = 'desktop' }
        'CrystalDewWorld.CrystalDiskInfo'             = @{ Group = 'desktop' }
        'TheDocumentFoundation.LibreOffice'           = @{ Group = 'desktop' }
        'SumatraPDF.SumatraPDF'                       = @{ Group = 'desktop' }
        'Splashtop.SplashtopBusiness'                 = @{ Group = 'desktop'; Policy = 'self-updating' }
        'PrivateInternetAccess.PrivateInternetAccess' = @{ Group = 'desktop'; Policy = 'self-updating' }
        'Microsoft.OneDrive'                          = @{ Group = 'desktop'; Policy = 'self-updating'; Note = 'bundled with Windows' }
        'Microsoft.365Copilot'                        = @{ Group = 'desktop'; Policy = 'self-updating' }
        # browsers
        'Google.Chrome'                               = @{ Group = 'browsers'; Policy = 'self-updating' }
        'Google.Chrome.Canary'                        = @{ Group = 'browsers'; Policy = 'self-updating' }
        'Mozilla.Firefox.ESR'                         = @{ Group = 'browsers' }
        'Mozilla.Firefox.DeveloperEdition'            = @{ Group = 'browsers'; Policy = 'self-updating' }
        'Microsoft.Edge'                              = @{ Group = 'browsers'; Policy = 'self-updating'; Note = 'bundled with Windows' }
        # comms
        'Discord.Discord'                             = @{ Group = 'comms'; Policy = 'self-updating' }
        'SlackTechnologies.Slack'                     = @{ Group = 'comms'; Policy = 'self-updating' }
        'Zoom.Zoom'                                   = @{ Group = 'comms' }
        'Microsoft.Teams'                             = @{ Group = 'comms'; Policy = 'self-updating' }
        'Microsoft.Outlook'                           = @{ Group = 'comms'; Policy = 'self-updating' }
        # gaming
        'Valve.Steam'                                 = @{ Group = 'gaming'; Policy = 'self-updating' }
        'Valve.SteamCMD'                              = @{ Group = 'gaming' }
        'EpicGames.EpicOnlineServices'                = @{ Group = 'gaming'; Policy = 'self-updating' }
        'Ubisoft.Connect'                             = @{ Group = 'gaming'; Policy = 'self-updating' }
        'ElectronicArts.EADesktop'                    = @{ Group = 'gaming'; Policy = 'self-updating' }
        'PrismLauncher.PrismLauncher'                 = @{ Group = 'gaming'; Policy = 'self-updating' }
        'Overwolf.CurseForge'                         = @{ Group = 'gaming'; Policy = 'self-updating' }
        'ppy.osu'                                     = @{ Group = 'gaming'; Policy = 'self-updating' }
        'Roblox.Roblox'                               = @{ Group = 'gaming'; Policy = 'self-updating' }
        'RiotGames.LeagueOfLegends.PBE'               = @{ Group = 'gaming'; Policy = 'self-updating' }
        'Zwift.Zwift'                                 = @{ Group = 'gaming'; Policy = 'self-updating' }
        # creative
        'KDE.Krita'                                   = @{ Group = 'creative' }
        'darktable.darktable'                         = @{ Group = 'creative' }
        'Audacity.Audacity'                           = @{ Group = 'creative' }
        'KDE.Kdenlive'                                = @{ Group = 'creative' }
        'Celsys.ClipStudioPaint'                      = @{ Group = 'creative'; Policy = 'self-updating' }
        'Autodesk.Fusion'                             = @{ Group = 'creative'; Policy = 'self-updating' }
        'HandBrake.HandBrake'                         = @{ Group = 'creative' }
        'OBSProject.OBSStudio'                        = @{ Group = 'creative' }
        'RoyShilkrot.obs-backgroundremoval'           = @{ Group = 'creative'; Requires = @('winget:OBSProject.OBSStudio') }
        'mulaRahul.Keyviz'                            = @{ Group = 'creative' }
        # hardware
        'Logitech.OptionsPlus'                        = @{ Group = 'hardware'; Policy = 'self-updating' }
        'TourBox.TourBoxConsole'                      = @{ Group = 'hardware'; Policy = 'self-updating' }
        'Vial.Vial'                                   = @{ Group = 'hardware' }
        'Olivia.VIA'                                  = @{ Group = 'hardware' }
        # 3d-printing (an add-on, not part of any preset)
        'Ultimaker.Cura'                              = @{ Group = '3d-printing' }
        'SoftFever.OrcaSlicer'                        = @{ Group = '3d-printing' }
        'Creality.CrealityPrint'                      = @{ Group = '3d-printing' }
        # windows-features
        'Microsoft.WSL'                               = @{ Group = 'windows-features'; Elevate = 'always'; Note = 'may need a reboot' }
    }

    # Present in the winget export but deliberately not cataloged. The reason is printed by the generator.
    UncatalogedWinget = @{
        'Pulumi.Pulumi'          = 'duplicate of mise pulumi; install.ps1 used the wrong id "pulumi" (fixed in the mise entry); not cataloged per instruction'
        'Python.Python.3.11'     = 'uv owns Python (approved); removal of winget Pythons and pyenv-win is not approved, so they are left out rather than declared absent'
        'Python.Python.3.12'     = 'uv owns Python (approved); removal of winget Pythons and pyenv-win is not approved, so they are left out rather than declared absent'
        'Python.Launcher'        = 'part of the Python install; see Python.Python.3.12'
        'Google.Protobuf'        = 'same tool as mise protoc (25.9 vs winget 34.1); which one wins is undecided'
        'Canonical.Ubuntu'       = 'the WSL distro is installed by the wsl script step (wsl --install -d)'
    }

    Mise     = @{
        # cli
        'ripgrep'                         = @{ Group = 'cli' }
        'fd'                              = @{ Group = 'cli' }
        'bat'                             = @{ Group = 'cli' }
        'jq'                              = @{ Group = 'cli' }
        'fzf'                             = @{ Group = 'cli' }
        'zoxide'                          = @{ Group = 'cli' }
        'delta'                           = @{ Group = 'cli' }
        'yazi'                            = @{ Group = 'cli' }
        'gh'                              = @{ Group = 'cli' }
        'age'                             = @{ Group = 'cli' }
        'uv'                              = @{ Group = 'cli'; Note = 'uv owns Python (approved); python itself is the uv-python-default script step, never a mise entry' }
        # dev
        'node'                            = @{ Group = 'dev'; Version = '24'; Note = 'mise owns node (approved); NVM and winget Node are declared absent' }
        'go'                              = @{ Group = 'dev'; Version = '1.26' }
        'zig'                             = @{ Group = 'dev' }
        'java'                            = @{ Group = 'dev'; Version = 'temurin-17' }
        'bun'                             = @{ Group = 'dev' }
        'yarn'                            = @{ Group = 'dev'; Note = 'replaces npm install -g yarn in install.ps1; Windows behaviour of the yarn backend is unverified' }
        'pipx:poetry'                     = @{ Group = 'dev'; Requires = @('mise:uv'); Note = 'replaces the curl | py poetry installer in install.ps1' }
        'npm:@yaakapp/cli'                = @{ Group = 'dev'; Requires = @('mise:node') }
        'go:golang.org/x/tools/gopls'     = @{ Group = 'dev'; Requires = @('mise:go'); Note = 'replaces go install gopls' }
        'aqua:boyter/scc'                 = @{ Group = 'dev'; Note = 'replaces go install scc' }
        'gofumpt'                         = @{ Group = 'dev' }
        'golangci-lint'                   = @{ Group = 'dev' }
        'sqlc'                            = @{ Group = 'dev' }
        'protoc'                          = @{ Group = 'dev' }
        'buf'                             = @{ Group = 'dev' }
        'grpcurl'                         = @{ Group = 'dev' }
        'd2'                              = @{ Group = 'dev' }
        'tbls'                            = @{ Group = 'dev' }
        'typst'                           = @{ Group = 'dev' }
        'typstyle'                        = @{ Group = 'dev' }
        'stylua'                          = @{ Group = 'dev' }
        'actionlint'                      = @{ Group = 'dev' }
        'gitleaks'                        = @{ Group = 'dev' }
        'k6'                              = @{ Group = 'dev' }
        'oxipng'                          = @{ Group = 'dev' }
        'cargo-binstall'                  = @{ Group = 'dev' }
        'github:oasdiff/oasdiff'          = @{ Group = 'dev' }
        'github:cargo-lambda/cargo-lambda' = @{ Group = 'dev' }
        'cargo:cargo-edit'                = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup'); Note = 'cargo backend: the lock records the version only, not an artifact hash' }
        'cargo:cocogitto'                 = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup') }
        'cargo:emmylua_check'             = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup') }
        'cargo:emmylua_formatter'         = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup') }
        'cargo:sea-orm-cli'               = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup') }
        'cargo:cargo-chef'                = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup') }
        'cargo:cargo-wix'                 = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup') }
        'cargo:diesel_cli'                = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup'); Note = 'source build needs native database libraries' }
        'cargo:flamegraph'                = @{ Group = 'dev'; Requires = @('winget:Rustlang.Rustup') }
        # cloud
        'kubectl'                         = @{ Group = 'cloud' }
        'helm'                            = @{ Group = 'cloud' }
        'pulumi'                          = @{ Group = 'cloud'; Note = 'fixes the wrong winget id "pulumi" in install.ps1; the winget Pulumi.Pulumi copy is not cataloged' }
        'k3d'                             = @{ Group = 'cloud' }
        'tilt'                            = @{ Group = 'cloud' }
        'aqua:cloudflare/cloudflared'     = @{ Group = 'cloud' }
        # containers
        'docker-cli'                      = @{ Group = 'containers' }
    }

    # In the mise inventory but deliberately not cataloged.
    UncatalogedMise = @{
        'python'          = 'uv owns Python (approved); no mise python entry'
        'rust'            = 'winget Rustlang.Rustup owns the toolchain; mise rust is a symlink onto it'
        'cargo'           = 'provided by rustup'
        'cargo:typst-cli' = 'same tool as the aqua typst entry'
    }

    # cargo.txt: installed crate -> mise key in the Mise table above, or $null with a reason in UncatalogedCargo.
    CargoMap = @{
        'cargo-binstall' = 'cargo-binstall'
        'cargo-chef'     = 'cargo:cargo-chef'
        'cargo-wix'      = 'cargo:cargo-wix'
        'diesel_cli'     = 'cargo:diesel_cli'
        'emmylua_check'  = 'cargo:emmylua_check'
        'flamegraph'     = 'cargo:flamegraph'
        'oxipng'         = 'oxipng'
        'ripgrep'        = 'ripgrep'
        'sea-orm-cli'    = 'cargo:sea-orm-cli'
        'stylua'         = 'stylua'
    }
    UncatalogedCargo = @{
        'hitokage'                            = 'local --path build; the mise cargo backend takes crates.io or git only'
        'hitokagec'                           = 'local --path build; the mise cargo backend takes crates.io or git only'
        'pay-respects'                        = 'local --path build; the mise cargo backend takes crates.io or git only'
        'pay-respects-module-runtime-rules'   = 'local --path build; the mise cargo backend takes crates.io or git only'
        'masir'                               = 'git source pinned to a rev; the mise version syntax for it is unverified'
    }

    # psgallery: modules named by Install-PowerShell in install.ps1 get Prerelease / Version from its flags;
    # the rest of this table is the group and note for each, including the Terminal-Icons fork build dependencies.
    PsGallery = @{
        'alias-tips'          = @{ Group = 'shell' }
        'git-aliases-plus'    = @{ Group = 'shell' }
        'CompletionPredictor' = @{ Group = 'shell' }
        'posh-git'            = @{ Group = 'shell' }
        'PSFzf'               = @{ Group = 'shell' }
        'PSProfiler'          = @{ Group = 'shell' }
        'PSReadLine'          = @{ Group = 'shell'; Note = 'the prerelease intent is stale: the installed 2.4.0-beta0 is older than the in-box stable 2.4.5' }
        'PSWindowsUpdate'     = @{ Group = 'shell' }
        'Terminal-Icons'      = @{ Group = 'shell'; Note = 'redundant: the profile imports the fork built by the terminal-icons-fork script' }
        'psake'               = @{ Group = 'shell'; Note = 'build dependency of the Terminal-Icons fork' }
        'BuildHelpers'        = @{ Group = 'shell'; Note = 'build dependency of the Terminal-Icons fork' }
        'PowerShellBuild'     = @{ Group = 'shell'; Note = 'build dependency of the Terminal-Icons fork' }
        'PSScriptAnalyzer'    = @{ Group = 'shell'; Note = 'build dependency of the Terminal-Icons fork' }
        'PowerHTML'           = @{ Group = 'shell'; Note = 'build dependency of the Terminal-Icons fork' }
        'PowerShellHumanizer' = @{ Group = 'shell'; Note = 'build dependency of the Terminal-Icons fork' }
    }
    UncatalogedPsGallery = @{
        'Pester'   = 'ships in-box; not named by install.ps1 or the fork requirements'
        'platyPS'  = 'not named by install.ps1 or the fork requirements'
    }

    Scripts  = @{
        'mise-shims-path'     = @{
            Group = 'core'
            Note  = 'mise shims on the User PATH for hosts without the pwsh profile; every winget entry mise replaces waits for it'
        }
        'terminal-icons-fork' = @{
            Group    = 'shell'
            Requires = @('winget:Git.Git', 'psgallery:psake', 'psgallery:BuildHelpers', 'psgallery:PowerShellBuild', 'psgallery:PSScriptAnalyzer', 'psgallery:PowerHTML', 'psgallery:PowerShellHumanizer')
            Inputs   = @{ repo = 'https://github.com/codyduong/Terminal-Icons.git'; rev = '518cb7d7dc9f8d3d87687490c52eb996e50ae645' }
            Note     = 'fork clone at a pinned commit plus psake build; replaces the inline block in install.ps1'
        }
        'meslo-font'          = @{
            Group    = 'shell'
            Requires = @('winget:JanDeDobbeleer.OhMyPosh')
            Elevate  = 'always'
            Inputs   = @{ font = 'Meslo' }
            Note     = 'needs oh-my-posh on PATH right after its install, the ordering bug this engine exists to fix'
        }
        'msys2'               = @{
            Group    = 'dev'
            Requires = @('winget:MSYS2.MSYS2')
            Inputs   = @{ pacman_targets = @('base-devel', 'mingw-w64-ucrt-x86_64-toolchain') }
            Note     = 'pacman targets from mingw.sh; reproducible only to "current repo"'
        }
        'uv-python-default'   = @{
            Group    = 'dev'
            Requires = @('mise:uv')
            Inputs   = @{ python = '3.13' }
            Note     = 'uv python install <v> --default; uv owns Python (approved)'
        }
        'wsl'                 = @{
            Group    = 'windows-features'
            Requires = @('winget:Microsoft.WSL')
            Elevate  = 'always'
            Inputs   = @{ distro = 'Ubuntu' }
            Note     = 'wsl --install -d <distro>; may need a reboot'
        }
    }
}
