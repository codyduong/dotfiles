# Clone the Terminal-Icons fork, check out the pinned commit, and build it when that version has no Output yet.
# Build dependencies (psake, BuildHelpers, PowerShellBuild, ...) are psgallery entries this script requires.
$ErrorActionPreference = 'Stop'
$in = [pscustomobject]@{ repo = 'https://github.com/codyduong/Terminal-Icons.git'; rev = '518cb7d7dc9f8d3d87687490c52eb996e50ae645' }
$dest = Join-Path $env:USERPROFILE 'Terminal-Icons'

if (-not (Test-Path -LiteralPath $dest -PathType Container)) {
    git clone $in.repo $dest
    if ($LASTEXITCODE) { throw "git clone failed ($LASTEXITCODE)" }
}
git -C $dest fetch origin
if ($LASTEXITCODE) { throw "git fetch failed ($LASTEXITCODE)" }
git -C $dest checkout --detach $in.rev
if ($LASTEXITCODE) { throw "git checkout $($in.rev) failed ($LASTEXITCODE)" }

$version = (Import-PowerShellDataFile (Join-Path $dest 'Terminal-Icons/Terminal-Icons.psd1')).ModuleVersion
if (-not (Test-Path -LiteralPath (Join-Path $dest "Output/Terminal-Icons/$version") -PathType Container)) {
    Push-Location $dest
    try { & (Join-Path $dest 'build.ps1') } finally { Pop-Location }
}