# Read-only. Passes when the clone sits at the pinned commit and the built Output for its module version exists.
$in = $env:WINSTATE_INPUTS | ConvertFrom-Json
$dest = Join-Path $env:USERPROFILE 'Terminal-Icons'
if (-not (Test-Path -LiteralPath (Join-Path $dest '.git'))) { exit 1 }
if ((git -C $dest rev-parse HEAD) -ne $in.rev) { exit 1 }
$version = (Import-PowerShellDataFile (Join-Path $dest 'Terminal-Icons/Terminal-Icons.psd1')).ModuleVersion
if (-not (Test-Path -LiteralPath (Join-Path $dest "Output/Terminal-Icons/$version") -PathType Container)) { exit 1 }
exit 0