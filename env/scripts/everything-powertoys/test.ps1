# Read-only. Passes when the Everything plugin is in PowerToys Run's user plugin folder. winget installs it but cannot
# match its per-user ARP entry (EverythingPT) back to lin-ycv.EverythingPowerToys, so `winget list` never sees it.
$plugin = Join-Path $env:LOCALAPPDATA 'Microsoft\PowerToys\PowerToys Run\Plugins\Everything\plugin.json'
if (Test-Path -LiteralPath $plugin) { exit 0 }
exit 1
