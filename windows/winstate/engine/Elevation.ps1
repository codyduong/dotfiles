#requires -Version 7.4
# Per-wave elevation without running the engine as admin. All elevated provider calls of one wave go into
# one request file; one `Start-Process pwsh -Verb RunAs -Wait` runs them and writes a response file. One UAC
# prompt per elevated batch. The request file names providers, never manifest paths or command lines: the
# elevated side builds its own provider registry from the engine and the data dir, and runs the same
# Invoke-ProviderProcess as the unelevated side.

Set-StrictMode -Version Latest

<#
  Calls are @{ Manifest; Request; TimeoutSeconds }. EnvDeltas are the run's provider env deltas in arrival
  order, replayed on the elevated side after its own PATH refresh (an elevated process starts from the registry).
  Returns one outcome per call, shaped like Invoke-ProviderProcess's. A declined prompt or a missing response
  file makes every outcome a Crash.
#>
function Invoke-ElevatedBatch {
    param([Parameter(Mandatory)][string] $RunDir, [Parameter(Mandatory)][string] $DataDir, [Parameter(Mandatory)][object[]] $Calls, [object[]] $EnvDeltas = @())
    New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
    $name = [guid]::NewGuid().ToString('n')
    $requestPath = Join-Path $RunDir "elevated-$name.request.json"
    $responsePath = Join-Path $RunDir "elevated-$name.response.json"
    $doc = [ordered]@{
        env_deltas = @($EnvDeltas)
        calls      = @($Calls | ForEach-Object { [ordered]@{ provider = $_.Manifest.Name; timeout_seconds = $_.TimeoutSeconds; request = $_.Request } })
    }
    Write-TextFile -Path $requestPath -Text (ConvertTo-Json -InputObject $doc -Depth 32)

    $quote = { param($s) "'" + $s.Replace("'", "''") + "'" }
    $command = "`$ErrorActionPreference = 'Stop'; Import-Module $(& $quote (Join-Path $PSScriptRoot 'winstate.psm1')); Invoke-ElevatedRequestFile -RequestPath $(& $quote $requestPath) -ResponsePath $(& $quote $responsePath) -DataDir $(& $quote $DataDir)"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $crash = $null
    try { Start-Process -FilePath ([Environment]::ProcessPath) -ArgumentList '-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded -Verb RunAs -Wait }
    catch { $crash = "elevation declined or failed: $($_.Exception.Message)" }
    if (-not $crash -and -not (Test-Path -LiteralPath $responsePath)) { $crash = 'the elevated run wrote no response' }
    if ($crash) { return @($Calls | ForEach-Object { @{ Response = $null; Crash = $crash; Stderr = '' } }) }
    $response = Get-Content -LiteralPath $responsePath -Raw | ConvertFrom-Json -AsHashtable -DateKind String
    @($response.outcomes | ForEach-Object { @{ Response = $_['response']; Crash = $_['crash']; Stderr = $_['stderr'] } })
}

# The elevated side. Runs inside the RunAs process.
function Invoke-ElevatedRequestFile {
    param([Parameter(Mandatory)][string] $RequestPath, [Parameter(Mandatory)][string] $ResponsePath, [Parameter(Mandatory)][string] $DataDir)
    $doc = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -AsHashtable -DateKind String
    Update-ProcessEnv -Deltas @($doc.env_deltas)
    $registry = Get-ProviderRegistry -EngineRoot $PSScriptRoot -DataDir $DataDir -ThirdParty (Read-WinstateConfig $DataDir).Providers
    $outcomes = foreach ($call in $doc.calls) {
        $manifest = $registry[[string]$call.provider]
        $o = if ($manifest) { Invoke-ProviderProcess -Manifest $manifest -Request $call.request -TimeoutSeconds $call.timeout_seconds }
        else { @{ Response = $null; Crash = "provider '$($call.provider)' is not in the registry"; Stderr = '' } }
        [ordered]@{ response = $o.Response; crash = $o.Crash; stderr = $o.Stderr }
    }
    Write-TextFile -Path $ResponsePath -Text (ConvertTo-Json -InputObject @{ outcomes = @($outcomes) } -Depth 32)
}
