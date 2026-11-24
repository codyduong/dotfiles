#requires -Version 7.4
. (Join-Path $PSScriptRoot '../../../providers/ProviderHost.ps1')

function Invoke-Probe {
    param($Request)
    Write-Warning 'warn-line'
    Write-Host 'host-line'
    Write-Verbose 'verbose-line' -Verbose
    Write-Information 'info-line' -InformationAction Continue
    Write-Progress -Activity 'act' -PercentComplete 50
    cmd /c echo native-line
    $Request.entries | ForEach-Object { [ordered]@{ id = $_.id; state = 'missing' } }
}

Invoke-ProviderHost $args[-1] @{ probe = ${function:Invoke-Probe} }
