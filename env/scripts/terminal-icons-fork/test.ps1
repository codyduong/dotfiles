# Read-only. Passes when the clone sits at the pinned commit and the built Output for its module version exists.
$in = [pscustomobject]@{ repo = 'https://github.com/codyduong/Terminal-Icons.git'; rev = '518cb7d7dc9f8d3d87687490c52eb996e50ae645' }
$dest = Join-Path $env:USERPROFILE 'Terminal-Icons'
if (-not (Test-Path -LiteralPath (Join-Path $dest '.git'))) { exit 1 }
if ((git -C $dest rev-parse HEAD) -ne $in.rev) { exit 1 }
$version = (Import-PowerShellDataFile (Join-Path $dest 'Terminal-Icons/Terminal-Icons.psd1')).ModuleVersion
if (-not (Test-Path -LiteralPath (Join-Path $dest "Output/Terminal-Icons/$version") -PathType Container)) { exit 1 }
exit 0