# Read-only. Passes when no installed winget twin is one mise resolves, i.e. nothing is left for run.ps1 to remove.
$ErrorActionPreference = 'Stop'
$twins = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'twins.psd1')
$mise = (Get-Command mise -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
foreach ($id in $twins.Keys) {
    $null = winget list --id $id --exact --accept-source-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0) { continue }
    $null = & $mise which $twins[$id] 2>$null
    if ($LASTEXITCODE -eq 0) { exit 1 }
}
exit 0
