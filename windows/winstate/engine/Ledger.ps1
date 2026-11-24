#requires -Version 7.4
# The record of what each run did, the Windows analogue of NixOS generations stated honestly: an append-only
# per-machine journal (ledger.jsonl) and one frozen rev per run (revs/rNNNN.json). Nothing here is switchable;
# it is a record, never the source of truth for machine state (every plan re-derives state from probes).
# Ownership is derived by folding the ledger, never stored on its own.

Set-StrictMode -Version Latest

function Get-UtcStamp { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }

# One event per line, appended. `begin` is written before a provider call and `result` after, so a crash
# leaves a dangling begin.
function Add-LedgerEvent {
    param([Parameter(Mandatory)][string] $StateDir, [Parameter(Mandatory)][System.Collections.IDictionary] $Record)
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    [IO.File]::AppendAllText((Join-Path $StateDir 'ledger.jsonl'), (ConvertTo-CanonicalJson $Record -Compress) + "`n", [Text.UTF8Encoding]::new($false))
}

function Read-Ledger {
    param([Parameter(Mandatory)][string] $StateDir)
    $path = Join-Path $StateDir 'ledger.jsonl'
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    @(Get-Content -LiteralPath $path | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable -DateKind String })
}

<#
  Pure fold over `result` events: id -> 'owned' | 'adopted'.
    install that succeeded from state missing with no version -> owned (we created it)
    any other success on an entry not yet known -> adopted (we found it installed; a missing probe with a
    version is one the provider saw installed but not yet managed, such as an undeclared mise tool)
    remove that succeeded -> forgotten
#>
function Get-Ownership {
    param([object[]] $Events = @())
    $own = @{}
    foreach ($e in $Events) {
        if ($e.event -ne 'result' -or $e.outcome -notin $script:Succeeded) { continue }
        if ($e.action -eq 'remove') { $own.Remove($e.entry); continue }
        if ($e.action -eq 'install' -and $e.before.state -eq 'missing' -and -not $e.before['version']) { $own[$e.entry] = 'owned' }
        elseif (-not $own.ContainsKey($e.entry)) { $own[$e.entry] = 'adopted' }
    }
    $own
}

# id -> the entry's last `result` event (action, outcome, reason).
function Get-LastResult {
    param([object[]] $Events = @())
    $last = @{}
    foreach ($e in $Events) { if ($e.event -eq 'result') { $last[$e.entry] = $e } }
    $last
}

# Next rev number past both the frozen revs and the ledger, so a crashed run's events keep their own number.
function Get-NextRevId {
    param([Parameter(Mandatory)][string] $StateDir, [object[]] $Events = @())
    $numbers = @(0)
    $revs = Join-Path $StateDir 'revs'
    if (Test-Path -LiteralPath $revs) { $numbers += Get-ChildItem -LiteralPath $revs -Filter 'r*.json' | ForEach-Object { [int]$_.BaseName.Substring(1) } }
    foreach ($e in $Events) { $numbers += [int]$e.rev.Substring(1) }
    'r{0:d4}' -f ([int](($numbers | Measure-Object -Maximum).Maximum) + 1)
}

# Commit and dirty flag of the data dir's git checkout, or $null when it is not one.
function Get-GitState {
    param([Parameter(Mandatory)][string] $DataDir)
    $commit = git -C $DataDir rev-parse HEAD 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    [ordered]@{ commit = $commit; dirty = [bool](git -C $DataDir status --porcelain) }
}

function Get-RevPath { param([string] $StateDir, [string] $RevId) Join-Path $StateDir "revs/$RevId.json" }

# A rev's outcome counts, in summary order: "5 done, 0 noop, ...".
function Format-RevSummary {
    param([System.Collections.IDictionary] $Summary)
    ($script:Outcomes | ForEach-Object { "$($Summary[$_]) $_" }) -join ', '
}

# Written last, so a rev file existing means its run reached the end. Returns the rev.
function New-Rev {
    param(
        [Parameter(Mandatory)][string] $StateDir,
        [Parameter(Mandatory)][string] $RevId,
        [Parameter(Mandatory)][string] $Command,
        [Parameter(Mandatory)][System.Collections.IDictionary] $Inputs,
        [Parameter(Mandatory)][hashtable] $ObservedAfter,
        [Parameter(Mandatory)][hashtable] $Ownership,
        [StepResult[]] $Results = @(),
        [System.Collections.IDictionary] $Git
    )
    $observed = @{}
    foreach ($id in $ObservedAfter.Keys) {
        $observed[$id] = [ordered]@{ version = $ObservedAfter[$id]; ownership = $Ownership[$id] }
    }
    $summary = [ordered]@{}
    foreach ($k in $script:Outcomes) { $summary[$k] = @($Results | Where-Object Outcome -EQ $k).Count }
    $rev = [ordered]@{ rev = $RevId; ts = Get-UtcStamp; command = $Command; inputs = $Inputs; git = $Git; observed_after = $observed; summary = $summary }
    Write-TextFile -Path (Get-RevPath $StateDir $RevId) -Text ((ConvertTo-CanonicalJson $rev) + "`n")
    $rev
}

function Read-Rev {
    param([Parameter(Mandatory)][string] $StateDir, [Parameter(Mandatory)][string] $RevId)
    $path = Get-RevPath $StateDir $RevId
    if (-not (Test-Path -LiteralPath $path)) { throw "no rev $RevId in $(Join-Path $StateDir 'revs')" }
    Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -DateKind String
}

function Get-Revs {
    param([Parameter(Mandatory)][string] $StateDir)
    $dir = Join-Path $StateDir 'revs'
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    @(Get-ChildItem -LiteralPath $dir -Filter 'r*.json' | Sort-Object Name | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json -AsHashtable -DateKind String })
}

<# Pure. Each side is id -> version ($null = not installed). Rows: added | removed | changed | same. #>
function Compare-Rev {
    param([Parameter(Mandatory)][hashtable] $A, [Parameter(Mandatory)][hashtable] $B)
    foreach ($id in Get-SortedUnique (@($A.Keys) + @($B.Keys))) {
        $left = $A[$id]; $right = $B[$id]
        $kind = if ($null -eq $left -and $null -ne $right) { 'added' } elseif ($null -ne $left -and $null -eq $right) { 'removed' } elseif ($left -ceq $right) { 'same' } else { 'changed' }
        [pscustomobject]@{ Id = $id; A = $left; B = $right; Kind = $kind }
    }
}
