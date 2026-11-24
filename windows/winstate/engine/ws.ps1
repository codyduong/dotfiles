#requires -Version 7.4
# The engine's only entry point: `ws <verb>` runs Invoke-Ws<Verb> (Run.ps1), whose parameters are the verb's
# flags. The data dir comes from -DataDir or $env:WINSTATE_DATA; machine state lives in $env:LOCALAPPDATA\winstate.
# Nothing under engine/ refers to a path outside engine/ (tests/Paths.Tests.ps1).
#
#   ws init [-Preset p] [-Add ref..] [-Skip ref..]     ws select add|skip|unskip <id|group:x>
#   ws offer [-List]                                   ws plan
#   ws apply [-Yes] [-NoCatchUp]                       ws upgrade <id..>|-All [-Yes]
#   ws status                                          ws history
#   ws diff <rev> <rev|live>

[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('init', 'select', 'offer', 'plan', 'apply', 'upgrade', 'status', 'history', 'diff')][string] $Verb,
    [string] $DataDir = $env:WINSTATE_DATA
)
# The verb's own parameters: every parameter of Invoke-Ws<Verb> except -Context, so PowerShell's binder checks
# each verb's command line.
dynamicparam {
    Import-Module (Join-Path $PSScriptRoot 'winstate.psm1')
    $skip = @('Context') + [System.Management.Automation.Cmdlet]::CommonParameters + [System.Management.Automation.Cmdlet]::OptionalCommonParameters
    $dynamic = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
    foreach ($p in (Get-Command "Invoke-Ws$Verb").Parameters.Values | Where-Object Name -NotIn $skip) {
        $dynamic.Add($p.Name, [System.Management.Automation.RuntimeDefinedParameter]::new($p.Name, $p.ParameterType, $p.Attributes))
    }
    $dynamic
}

end {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if (-not $DataDir) { throw 'set -DataDir or $env:WINSTATE_DATA to the winstate data directory' }
    $null = $PSBoundParameters.Remove('Verb'), $PSBoundParameters.Remove('DataDir')
    Update-ProcessEnv
    $context = Import-RunContext -EngineRoot $PSScriptRoot -DataDir (Resolve-Path -LiteralPath $DataDir).Path
    exit (& "Invoke-Ws$Verb" -Context $context @PSBoundParameters)
}
