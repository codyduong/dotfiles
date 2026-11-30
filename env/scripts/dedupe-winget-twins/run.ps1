# Each winget twin goes only after mise resolves the same executable, so nothing ends up missing from PATH.
# Some twins are machine-wide MSIs (GitHub CLI, Go, Node.js), whose silent uninstall fails with 1603 unless elevated.
# ireru never elevates. Without -Ids this picks the twins mise covers (the elevated process has no mise on PATH, which is
# why the check happens first), then uninstalls them directly when already elevated, else relaunches this file elevated
# with -Ids (one UAC prompt). With -Ids it only uninstalls. Only the exit code comes back from the elevated window.
# test.ps1 runs unelevated.
param([string]$Ids)  # comma-separated: -File passes one string, never an array
$ErrorActionPreference = 'Stop'
if (-not $PSBoundParameters.ContainsKey('Ids')) {
    $twins = [ordered]@{
        'sharkdp.bat' = 'bat'; 'dandavison.delta' = 'delta'; 'sharkdp.fd' = 'fd'; 'junegunn.fzf' = 'fzf'; 'GitHub.cli' = 'gh'
        'jqlang.jq' = 'jq'; 'BurntSushi.ripgrep.MSVC' = 'rg'; 'sxyazi.yazi' = 'yazi'; 'ajeetdsouza.zoxide' = 'zoxide'
        'GoLang.Go' = 'go'; 'OpenJS.NodeJS.20' = 'node'
    }
    $mise = (Get-Command mise -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $covered = @()
    foreach ($id in $twins.Keys) {
        $null = winget list --id $id --exact --accept-source-agreements --disable-interactivity
        if ($LASTEXITCODE -ne 0) { continue }
        $null = & $mise which $twins[$id] 2>$null
        if ($LASTEXITCODE -ne 0) { Write-Output "kept $id`: mise does not resolve $($twins[$id])"; continue }
        $covered += $id
    }
    if (-not $covered) { exit 0 }
    $Ids = $covered -join ','
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) {
        $child = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Ids $Ids"
        exit $child.ExitCode
    }
}

$failed = 0
foreach ($id in $Ids.Split(',')) {
    winget uninstall --id $id --exact --silent --accept-source-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0) { $failed++ }
}
exit [int]($failed -gt 0)
