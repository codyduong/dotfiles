#requires -Version 7.4
# Fake winstate provider (protocol v1). State file ($env:WINSTATE_FAKE_STATE):
#   { "installed": { "<id>": "<version>" }, "available": { "<id>": ["<version>", ...] }, "calls": [] }
# Every call is appended to "calls" so tests can assert exactly what the engine sent.
param([Parameter(Mandatory)][string] $Verb)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

if ($env:WINSTATE_FAKE_EXIT_EARLY) { [Console]::Error.WriteLine('fake: exiting before reading stdin'); exit 4 }

$request = [Console]::In.ReadToEnd() | ConvertFrom-Json -AsHashtable -DateKind String
$statePath = $env:WINSTATE_FAKE_STATE
$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable -DateKind String
$name = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'provider.json') -Raw | ConvertFrom-Json).name
$entries = @($request.entries)
$behaviors = @($entries | ForEach-Object { $_.native['behavior'] })

$state.calls += , [ordered]@{
    verb     = $Verb
    mode     = $request['mode']
    elevated = $request.context.elevated
    mark     = $env:WINSTATE_FAKE_MARK
    path     = @($env:Path.Split(';') | Where-Object { $_ -ne $PSHOME } | Select-Object -First 2)
    entries  = @($entries | ForEach-Object { [ordered]@{ id = $_.id; action = $_['action']; target = $_['target_version']; lock = if ($_.lock) { $_.lock.version } } })
}
ConvertTo-Json -InputObject $state -Depth 16 | Set-Content -LiteralPath $statePath

if ('crash' -in $behaviors) { [Console]::Error.WriteLine('fake: crashing on purpose'); exit 3 }
if ('hang' -in $behaviors) { Start-Sleep -Seconds 60 }
if ('garbage' -in $behaviors) { 'this is not json'; exit 0 }

function Get-Newest([string] $Id) {
    $versions = @($state.available[$Id])
    if (-not $versions) { return $null }
    ($versions | Sort-Object { [version]$_ } | Select-Object -Last 1)
}
function Compare-To([string] $Have, [string] $Want) {
    if (-not $Want) { return 'n/a' }
    switch (([version]$Have).CompareTo([version]$Want)) { -1 { 'behind' } 0 { 'equal' } 1 { 'ahead' } }
}

$results = foreach ($e in $entries) {
    $id = $e.id
    $have = $state.installed[$id]
    switch ($Verb) {
        'probe' {
            if ($null -eq $have) { [ordered]@{ id = $id; state = 'missing' } }
            else {
                $want = if ($e.lock) { $e.lock.version } else { $null }
                [ordered]@{ id = $id; state = 'installed'; version = $have; relation = (Compare-To $have $want); update_available = ((Compare-To $have (Get-Newest $id)) -eq 'behind') }
            }
        }
        'resolve' {
            $version = if ($request.mode -eq 'observe') { $have } elseif ($e.native['version']) { $e.native['version'] } else { Get-Newest $id }
            if ($null -eq $version) { [ordered]@{ id = $id; ok = $false; error = @{ code = 'not-found'; message = "$id has no version to resolve" } } }
            else {
                $resolution = if ($request.mode -eq 'observe') { 'accepted' } else { 'pinned' }
                [ordered]@{ id = $id; ok = $true; lock = [ordered]@{ resolution = $resolution; version = $version; resolved = @{ source = $name } } }
            }
        }
        'apply' {
            $behavior = $e.native['behavior']
            if ($behavior -eq 'needs-elevation' -and -not $request.context.elevated) { [ordered]@{ id = $id; outcome = 'needs-elevation' }; continue }
            if ($behavior -eq 'skip') { [ordered]@{ id = $id; outcome = 'skipped'; reason = 'fake: Windows marks it NonRemovable' }; continue }
            if ($behavior -eq 'fail') { [ordered]@{ id = $id; outcome = 'failed'; error = @{ code = 'installer-failed'; message = 'exit 1603' } }; continue }
            if ($e.action -eq 'remove') {
                $state.installed.Remove($id)
                [ordered]@{ id = $id; outcome = 'done' }
                continue
            }
            $newest = Get-Newest $id
            $target = $e.target_version
            if ($target -and $target -in @($state.available[$id])) {
                $outcome = if ($have -eq $target) { 'noop' } else { 'done' }
                $state.installed[$id] = $target
                [ordered]@{ id = $id; outcome = $outcome; version_after = $target }
            }
            elseif ($target) {
                $state.installed[$id] = $newest
                [ordered]@{ id = $id; outcome = 'degraded'; version_after = $newest; reason = "locked version $target is gone; installed newest ($newest)" }
            }
            else {
                $state.installed[$id] = $newest
                [ordered]@{ id = $id; outcome = 'done'; version_after = $newest }
            }
        }
        'list' { }
    }
}
if ($Verb -eq 'list') {
    $results = foreach ($k in $state.installed.Keys) {
        if ($k.StartsWith("${name}:")) { [ordered]@{ native_id = $k.Substring($name.Length + 1); version = $state.installed[$k] } }
    }
}
if ('extra-id' -in $behaviors) { $results = @($results) + [ordered]@{ id = "${name}:extra"; state = 'missing' } }
if ('bad-schema' -in $behaviors) { $results = @([ordered]@{ id = $entries[0].id; bogus = 1 }) }

$response = [ordered]@{ protocol = 1; results = @($results) }
if ($Verb -eq 'apply' -and 'env' -in $behaviors) {
    $response.env = [ordered]@{ path_prepend = @("$(Split-Path -Parent $statePath)\fake-bin1", "$(Split-Path -Parent $statePath)\fake-bin2"); set = @{ WINSTATE_FAKE_MARK = 'set-by-env-delta' } }
}
if ($Verb -ne 'list') { ConvertTo-Json -InputObject $state -Depth 16 | Set-Content -LiteralPath $statePath }
ConvertTo-Json -InputObject $response -Depth 16 -Compress
