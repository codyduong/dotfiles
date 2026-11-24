#requires -Version 5.1
# The PATH rule, in one place: PATH is rebuilt from Machine + User after each wave, and every provider call
# is a fresh child process that inherits it. winget never refreshes the running shell, and a child inherits
# its parent's environment block at spawn time, so the engine refreshes its own block between waves.
# Written in the Windows PowerShell 5.1 subset because stage0.ps1 dot-sources this file on a fresh machine.

Set-StrictMode -Version Latest

<#
  Pure. Machine entries, then User, then process-only entries not already present (an env-delta dir survives).
  Segments compare case-insensitively after expanding %VARS% and trimming a trailing '\'; the first wins.
  Empty segments are dropped.
#>
function Merge-PathVariable {
    [OutputType([string])]
    param([string] $Machine, [string] $User, [string] $Process)
    $seen = @{}
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($value in @($Machine, $User, $Process)) {
        if (-not $value) { continue }
        foreach ($segment in $value.Split(';')) {
            $expanded = [Environment]::ExpandEnvironmentVariables($segment.Trim())
            $key = $expanded.TrimEnd('\').ToLowerInvariant()
            if (-not $key -or $seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $out.Add($expanded)
        }
    }
    $out -join ';'
}

# Copies Machine then User variables into this process (except PSModulePath, USERNAME and
# PROCESSOR_ARCHITECTURE), rebuilds PATH with Merge-PathVariable, then replays the run's provider env deltas
# in the order they arrived, so a later delta's PATH entries come first and each delta keeps its own order.
function Update-ProcessEnv {
    param([object[]] $Deltas = @())
    $skip = @('Path', 'PSModulePath', 'USERNAME', 'PROCESSOR_ARCHITECTURE')
    foreach ($target in 'Machine', 'User') {
        $vars = [Environment]::GetEnvironmentVariables($target)
        foreach ($name in $vars.Keys) {
            if ($skip -contains $name) { continue }
            [Environment]::SetEnvironmentVariable($name, $vars[$name], 'Process')
        }
    }
    $env:Path = Merge-PathVariable ([Environment]::GetEnvironmentVariable('Path', 'Machine')) ([Environment]::GetEnvironmentVariable('Path', 'User')) $env:Path
    foreach ($d in $Deltas) { Add-ProcessEnvDelta $d }
}

# Applies a provider's env delta ({ path_prepend: [..], set: { name: value } }) to this process only.
function Add-ProcessEnvDelta {
    param([Parameter(Mandatory)][System.Collections.IDictionary] $Delta)
    if ($Delta.Contains('set')) {
        foreach ($name in $Delta['set'].Keys) { [Environment]::SetEnvironmentVariable($name, $Delta['set'][$name], 'Process') }
    }
    if ($Delta.Contains('path_prepend')) {
        $env:Path = Merge-PathVariable (@($Delta['path_prepend']) -join ';') $env:Path ''
    }
}
