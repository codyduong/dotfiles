#requires -Version 5.1
<#
  stage0 for Windows 11. Runs on a fresh machine with only Windows PowerShell 5.1 + winget (App Installer).
  Not yet run end to end on a fresh machine (parse-checked only).
  Job: get git, a pinned mise and a pinned uv onto the machine, then hand over to ireru (Python, run by uv).
  It does not know a package list, a catalog, or a selection.

    irm https://raw.githubusercontent.com/codyduong/dotfiles/main/bootstrap/stage0.ps1 -OutFile $env:TEMP\s0.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File $env:TEMP\s0.ps1

  Several UAC prompts happen on a fresh machine (Git for Windows, later machine-scope winget installers). Accepted.
#>
[CmdletBinding()]
param(
    [string] $Repo    = 'https://github.com/codyduong/dotfiles.git',
    [string] $RepoDir = (Join-Path $HOME 'dotfiles'),
    [string] $Tool    = 'ireru'
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Sync-ProcessPath {   # winget never refreshes the running shell: rebuild Machine + User from the registry
    $env:Path = ([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
}
function Get-Pin([string] $Key) {   # one regex over env/ireru.toml [bootstrap]; the only parsing stage0 does
    $m = Select-String -Path (Join-Path $RepoDir 'env\ireru.toml') -Pattern "^$Key\s*=\s*`"([^`"]+)`"" | Select-Object -First 1
    if (-not $m) { throw "env/ireru.toml has no [bootstrap] $Key pin" }
    $m.Matches[0].Groups[1].Value
}

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget is missing: install "App Installer" from the Microsoft Store, then rerun.' }

# 1. git, then the checkout (pins live in it)
if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    winget install --id Git.Git --exact --silent --accept-package-agreements --accept-source-agreements
    Sync-ProcessPath
}
if (Test-Path (Join-Path $RepoDir '.git')) { git -C $RepoDir pull --ff-only } else { git clone $Repo $RepoDir }

# 2. mise, pinned, from mise.run (checksum-verified, user PATH, no admin). Not `winget install jdx.mise`: it lags and is
#    pinned by nobody. Called by ABSOLUTE path from here on: the old winget mise (2026.4.0, no `bootstrap`) may precede it.
$misePin = Get-Pin 'mise'
$mise = Join-Path $HOME '.local\bin\mise.exe'
$have = if (Test-Path $mise) { ((& $mise --version) -split ' ')[0] } else { '' }
if ($have -ne $misePin) {
    $env:MISE_VERSION = $misePin
    Invoke-RestMethod https://mise.run/powershell | Invoke-Expression
    Sync-ProcessPath
}

# 3. launcher: one line, uv from PATH after the first apply installs it from the catalog
$bin = Join-Path $HOME '.local\bin'
Set-Content -Encoding ASCII (Join-Path $bin "$Tool.cmd") "@uv run --script `"$RepoDir\tools\$Tool\run.py`" %*"
# the checkout, for runs outside it (loader.repo_root). WriteAllText: no BOM, which 5.1's Set-Content -Encoding UTF8 adds
$state = New-Item -ItemType Directory -Force (Join-Path $HOME ".config\$Tool")
[IO.File]::WriteAllText((Join-Path $state 'home'), $RepoDir)

# 4. hand over. uv comes from mise for this first run only (mise exec installs it at the pin); python comes from uv.
$uvPin = Get-Pin 'uv'
foreach ($verb in 'init', 'apply') {
    & $mise exec "uv@$uvPin" -- uv run --script (Join-Path $RepoDir "tools\$Tool\run.py") $verb
    if ($LASTEXITCODE) { throw "$Tool $verb exited $LASTEXITCODE" }
}
