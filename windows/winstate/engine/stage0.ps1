#requires -Version 5.1
# Fresh-machine bootstrap, Windows PowerShell 5.1 + winget only. Gets to `ws init` and stops:
#   1. asserts winget; 2. installs Microsoft.PowerShell and Git.Git with winget unless `winget list` shows them;
#   3. clones the repo if absent; 4. runs pwsh by absolute path to install PSToml 0.5.0 and
#   Microsoft.WinGet.Client for the current user; 5. starts `ws init` from the clone's engine unless this machine
#   already has a selection.
# Safe to rerun: installed packages, an existing clone, installed modules and an existing selection are left alone.
# Run it as a file from a copy of engine/ (it dot-sources Env.ps1 next to it), for example from an extracted
# repository archive:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\stage0.ps1 -RepoUrl <repository url> -Destination <clone dir> -Engine <engine dir, relative to the clone> -DataDir <data dir, relative to the clone>
# The catalog lists winget:Microsoft.PowerShell and winget:Git.Git too; the engine adopts them on first apply.

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $RepoUrl,
    [Parameter(Mandatory)][string] $Destination,
    # Relative to Destination.
    [Parameter(Mandatory)][string] $Engine,
    # Relative to Destination.
    [Parameter(Mandatory)][string] $DataDir,
    [string] $Preset
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Env.ps1')

$pwsh = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw 'winget was not found. Install or update App Installer from the Microsoft Store, then run stage0 again.'
}

foreach ($id in 'Microsoft.PowerShell', 'Git.Git') {
    winget list --id $id --exact --accept-source-agreements | Out-Null
    if ($LASTEXITCODE -eq 0) { continue }
    winget install --id $id --exact --source winget --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) { throw "winget install $id failed with exit code $LASTEXITCODE" }
}

Update-ProcessEnv

if (-not (Test-Path -LiteralPath $Destination)) {
    git clone $RepoUrl $Destination
    if ($LASTEXITCODE -ne 0) { throw "git clone $RepoUrl failed with exit code $LASTEXITCODE" }
}

& $pwsh -NoProfile -ExecutionPolicy Bypass -Command 'Install-PSResource -Name PSToml -Version ''[0.5.0]'' -Scope CurrentUser -TrustRepository; Install-PSResource -Name Microsoft.WinGet.Client -Scope CurrentUser -TrustRepository'
if ($LASTEXITCODE -ne 0) { throw "Install-PSResource failed with exit code $LASTEXITCODE" }

$engineDir = Join-Path $Destination $Engine
$module = (Join-Path $engineDir 'winstate.psm1').Replace("'", "''")
$selected = & $pwsh -NoProfile -ExecutionPolicy Bypass -Command "Import-Module '$module'; Test-Path -LiteralPath (Get-StatePath (Get-StateDir))"
if ($LASTEXITCODE -ne 0) { throw "reading the selection path from $engineDir failed with exit code $LASTEXITCODE" }
if ("$selected" -eq 'True') {
    Write-Output 'This machine already has a selection; change it with ws select.'
    exit 0
}

$initArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $engineDir 'ws.ps1'), 'init', '-DataDir', (Join-Path $Destination $DataDir))
if ($Preset) { $initArgs += @('-Preset', $Preset) }
& $pwsh @initArgs
exit $LASTEXITCODE
