# Needs oh-my-posh on PATH, which the engine guarantees by refreshing PATH between waves. Runs elevated (system fonts).
$ErrorActionPreference = 'Stop'
$in = [pscustomobject]@{ font = 'Meslo' }
oh-my-posh font install $in.font
if ($LASTEXITCODE) { throw "oh-my-posh font install $($in.font) failed ($LASTEXITCODE)" }