#requires -Version 7.4
# The process side of protocol v1 (contract/protocol-v1.schema.json), shared by the official providers. A
# provider dot-sources this file, defines one function per verb that takes the parsed Request (nested
# hashtables; a missing native key reads as $null through the indexer) and returns result items, and calls
# Invoke-ProviderHost. This file owns the rest: stdin, verb dispatch, per-entry failure isolation, the
# Response envelope, and a stdout that carries nothing but that one JSON document.
# A pwsh child with redirected stdout writes warning, verbose, information and host output to stdout, so
# dot-sourcing this file silences those preferences, and Invoke-ProviderHost sends everything else a verb
# emits to stderr. A provider logs with Write-Information: stderr under the host, silent when a test calls a
# verb function directly.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$InformationPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

. (Join-Path $PSScriptRoot '../Json.ps1')

function New-Failure {
    param([string] $Code, [string] $Message, $ExitCode = $null)
    $f = [ordered]@{ code = $Code; message = $Message }
    if ($null -ne $ExitCode) { $f.exit_code = [int] $ExitCode }
    $f
}

# Runs $Body once per request entry. An entry that throws becomes its own unknown probe, unresolved resolve or
# failed apply result, so one entry never aborts the batch.
function Invoke-EachEntry {
    param([Parameter(Mandatory)] $Request, [Parameter(Mandatory)][scriptblock] $Body)
    foreach ($entry in $Request.entries) {
        try { & $Body $entry }
        catch {
            $message = $_.Exception.Message
            switch ($Request.verb) {
                'probe' { [ordered]@{ id = $entry.id; state = 'unknown'; detail = $message } }
                'resolve' { [ordered]@{ id = $entry.id; ok = $false; error = New-Failure 'other' $message } }
                default { [ordered]@{ id = $entry.id; outcome = 'failed'; error = New-Failure 'other' $message } }
            }
        }
    }
}

# Verbs maps each verb the provider implements to a scriptblock taking the Request and returning its results.
function Invoke-ProviderHost {
    param([Parameter(Mandatory)][string] $Verb, [Parameter(Mandatory)][hashtable] $Verbs)
    if (-not $Verbs.ContainsKey($Verb)) { throw "unknown verb: $Verb" }
    $request = [Console]::In.ReadToEnd() | ConvertFrom-Json -AsHashtable -DateKind String -Depth 32
    $results = [System.Collections.Generic.List[object]]::new()
    & $Verbs[$Verb] $request *>&1 | ForEach-Object {
        if ($_ -is [System.Collections.IDictionary]) { $results.Add($_) }
        else { [Console]::Error.WriteLine("$_") }
    }
    [Console]::Out.Write((ConvertTo-CanonicalJson ([ordered]@{ protocol = 1; results = $results.ToArray() }) -Compress))
}
