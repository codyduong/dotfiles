#requires -Version 7.4
# Owns "what does this machine want": presets, add, skip, seen and pending.
# Nothing else reads selection.toml or computes the selection closure.

Set-StrictMode -Version Latest

function Test-GroupRef { param([string] $Ref) $Ref.StartsWith('group:', [StringComparison]::OrdinalIgnoreCase) }

<#
  Pure. groups   = closure(presets via extends) + group:add - group:skip
        selected = entries(groups) + add - skip, then the transitive closure over entry `requires`, which
                   includes the provider's requires.entries (pulled in, never written back to selection.toml)
        pending  = catalog - selected - skipped - seen
  skip beats add beats preset. The same ref in add and skip, unknown refs and presets, and a required entry
  that is skipped are errors, collected and thrown once.
#>
function Resolve-Selection {
    param(
        [Parameter(Mandatory)][Catalog] $Catalog,
        [Parameter(Mandatory)][Selection] $Selection
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    foreach ($ref in @($Selection.Add) + @($Selection.Skip)) {
        if (Test-GroupRef $ref) {
            if (-not $Catalog.Groups.ContainsKey($ref.Substring(6))) { $errors.Add("selection names unknown group '$ref'") }
        }
        elseif (-not $Catalog.Entries.Contains($ref)) { $errors.Add("selection names unknown entry '$ref'") }
    }
    foreach ($ref in $Selection.Add) { if ($ref -in $Selection.Skip) { $errors.Add("'$ref' is in both add and skip") } }
    foreach ($p in $Selection.Presets) { if (-not $Catalog.Presets.ContainsKey($p)) { $errors.Add("selection names unknown preset '$p'") } }
    if ($errors.Count) { throw "selection is invalid:`n  - $($errors -join "`n  - ")" }

    $groupReason = @{}
    $visitPreset = {
        param($name, $via)
        foreach ($g in $Catalog.Presets[$name].Groups) { if (-not $groupReason.ContainsKey($g)) { $groupReason[$g] = "group $g (preset $via)" } }
        foreach ($x in $Catalog.Presets[$name].Extends) { & $visitPreset $x $via }
    }
    foreach ($p in $Selection.Presets) { & $visitPreset $p $p }
    $skipGroups = @($Selection.Skip | Where-Object { Test-GroupRef $_ } | ForEach-Object { $_.Substring(6) })
    $skipEntries = @($Selection.Skip | Where-Object { -not (Test-GroupRef $_) })
    foreach ($ref in $Selection.Add) {
        if (Test-GroupRef $ref) { $g = $ref.Substring(6); if (-not $groupReason.ContainsKey($g)) { $groupReason[$g] = "group $g (added)" } }
    }
    foreach ($g in $skipGroups) { $groupReason.Remove($g) }

    $selected = New-IdDictionary
    foreach ($e in $Catalog.Entries.Values) { if ($groupReason.ContainsKey($e.Group)) { $selected[$e.Id] = $groupReason[$e.Group] } }
    foreach ($ref in $Selection.Add) { if (-not (Test-GroupRef $ref) -and -not $selected.Contains($ref)) { $selected[$Catalog.Entries[$ref].Id] = 'added' } }
    foreach ($ref in $skipEntries) { $selected.Remove($ref) }

    $queue = [System.Collections.Generic.Queue[string]]::new([string[]]@($selected.Keys))
    while ($queue.Count) {
        $entry = $Catalog.Entries[$queue.Dequeue()]
        foreach ($dep in $entry.Requires) {
            if (-not $dep -or $dep -eq $entry.Id -or $selected.Contains($dep)) { continue }
            if ($dep -in $skipEntries) { $errors.Add("$($entry.Id) requires $dep, which is skipped"); continue }
            $selected[$Catalog.Entries[$dep].Id] = "pulled in by $($entry.Id)"
            $queue.Enqueue($dep)
        }
    }
    if ($errors.Count) { throw "selection is invalid:`n  - $($errors -join "`n  - ")" }

    $sorted = New-IdDictionary
    foreach ($id in Get-SortedUnique @($selected.Keys)) { $sorted[$id] = $selected[$id] }
    $skipped = foreach ($e in $Catalog.Entries.Values) {
        if (-not $sorted.Contains($e.Id) -and ($e.Id -in $skipEntries -or $e.Group -in $skipGroups)) { $e.Id }
    }
    $pending = foreach ($e in $Catalog.Entries.Values) {
        if (-not $sorted.Contains($e.Id) -and $e.Id -notin $skipped -and $e.Id -notin $Selection.Seen) { $e.Id }
    }
    [ResolvedSelection]@{ Selected = $sorted; Pending = @(Get-SortedUnique $pending) }
}

function New-SelectionValue {
    param([string] $Machine, [string[]] $Presets, [string[]] $Add, [string[]] $Skip, [string[]] $Seen)
    [Selection]@{
        Machine = $Machine
        Presets = @(Get-SortedUnique $Presets)
        Add     = @(Get-SortedUnique $Add)
        Skip    = @(Get-SortedUnique $Skip)
        Seen    = @(Get-SortedUnique $Seen)
    }
}

# `ws init`: seen starts as the whole catalog, so only entries added to the repo later surface as pending.
function New-Selection {
    param([Parameter(Mandatory)][Catalog] $Catalog, [Parameter(Mandatory)][string] $Machine, [string[]] $Preset, [string[]] $Add, [string[]] $Skip)
    New-SelectionValue -Machine $Machine -Presets $Preset -Add $Add -Skip $Skip -Seen @($Catalog.Entries.Keys)
}

# `ws select add`: explicit intent wins over an earlier skip.
function Add-SelectionRef {
    param([Parameter(Mandatory)][Selection] $Selection, [Parameter(Mandatory)][string] $Ref)
    New-SelectionValue $Selection.Machine $Selection.Presets (@($Selection.Add) + $Ref) @($Selection.Skip | Where-Object { $_ -ne $Ref }) $Selection.Seen
}

# `ws select skip` and `ws offer` "never".
function Skip-SelectionRef {
    param([Parameter(Mandatory)][Selection] $Selection, [Parameter(Mandatory)][string] $Ref)
    New-SelectionValue $Selection.Machine $Selection.Presets @($Selection.Add | Where-Object { $_ -ne $Ref }) (@($Selection.Skip) + $Ref) $Selection.Seen
}

# `ws select unskip`.
function Remove-SelectionSkip {
    param([Parameter(Mandatory)][Selection] $Selection, [Parameter(Mandatory)][string] $Ref)
    New-SelectionValue $Selection.Machine $Selection.Presets $Selection.Add @($Selection.Skip | Where-Object { $_ -ne $Ref }) $Selection.Seen
}

# `ws offer` "not now", and `ws apply` marking what it handled.
function Add-SelectionSeen {
    param([Parameter(Mandatory)][Selection] $Selection, [string[]] $Ids)
    New-SelectionValue $Selection.Machine $Selection.Presets $Selection.Add $Selection.Skip (@($Selection.Seen) + $Ids)
}

# selection.toml keys are the Selection properties, lower-cased, in declaration order.
function Get-SelectionKeys { @([Selection]::new().PSObject.Properties.Name | ForEach-Object { $_.ToLowerInvariant() }) }

function Read-Selection {
    param([Parameter(Mandatory)][string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $d = Read-TomlFile $Path
    $keys = Get-SelectionKeys
    foreach ($k in $d.Keys) { if ($k -notin $keys) { throw "${Path}: unknown key '$k'" } }
    New-SelectionValue -Machine $d['machine'] -Presets @($d['presets']) -Add @($d['add']) -Skip @($d['skip']) -Seen @($d['seen'])
}

function Save-Selection {
    param([Parameter(Mandatory)][Selection] $Selection, [Parameter(Mandatory)][string] $Path)
    $data = [ordered]@{}
    foreach ($k in Get-SelectionKeys) { $data[$k] = $Selection.$k }
    Write-TomlFile -Path $Path -Data $data
}
