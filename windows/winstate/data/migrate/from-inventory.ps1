#requires -Version 7.4
<#
.SYNOPSIS
  Generates data/catalog/*.toml from the machine inventory and the group-assignment table. Rerun to regenerate.
.DESCRIPTION
  Inputs (all inside data/migrate, so a rerun never depends on files that are later deleted):
    inventory/winget-export.json        `winget export` of the dev machine
    inventory/mise-ls.txt, cargo.txt    `mise ls` and `cargo install --list`
    inventory/psmodules.txt             Get-InstalledPSResource
    inventory/install.ps1.snapshot      the Install-PowerShell lines name the PSGallery modules and their flags
    inventory/uninstall-bloat.ps1.snapshot  the uncommented Get-AppxPackage lines are the debloat list
    assignments.psd1                    group per entry, policy, requires, notes
    ../winstate.toml                    [ignore] winget globs (dependency runtimes that need no entry)
  Every inventory item must be assigned, ignored or listed as uncataloged with a reason; anything else fails the run,
  so a re-exported inventory cannot silently lose or gain packages.
  Output: one catalog/<group>.toml per group, plus a summary of entries per group. Ordering is deterministic.
  This is a migration lever: once the catalog is maintained by hand, delete data/migrate.
#>
[CmdletBinding()]
param(
    [string] $DataDir = (Join-Path $PSScriptRoot '..'),
    [string] $OutDir = (Join-Path $DataDir 'catalog')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$inventory = Join-Path $PSScriptRoot 'inventory'
$assign = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'assignments.psd1')
$problems = [System.Collections.Generic.List[string]]::new()

# ---- TOML writing -------------------------------------------------------------------------------------------

function ConvertTo-TomlValue {
    param($Value)
    if ($Value -is [bool]) { return $Value.ToString().ToLowerInvariant() }
    if ($Value -is [string]) { return '"' + ($Value -replace '\\', '\\' -replace '"', '\"') + '"' }
    if ($Value -is [System.Collections.IDictionary]) {
        $pairs = foreach ($k in ($Value.Keys | Sort-Object { $_ } -CaseSensitive)) { '{0} = {1}' -f $k, (ConvertTo-TomlValue $Value[$k]) }
        return '{ ' + ($pairs -join ', ') + ' }'
    }
    if ($Value -is [System.Collections.IEnumerable]) { return '[' + ((@($Value) | ForEach-Object { ConvertTo-TomlValue $_ }) -join ', ') + ']' }
    throw "cannot write $($Value.GetType()) as TOML"
}

$commonKeys = 'Group', 'Policy', 'State', 'Requires', 'Elevate'
$knownKeys = $commonKeys + 'Note', 'Version', 'Prerelease', 'Inputs'

function Test-Entry {
    param([string] $Where, [hashtable] $Entry, $Groups)
    foreach ($k in $Entry.Keys) { if ($k -notin $knownKeys) { $problems.Add("$Where : unknown key '$k'") } }
    if (-not $Entry.ContainsKey('Group')) { $problems.Add("$Where : no Group") }
    elseif ($Entry.Group -notin $Groups) { $problems.Add("$Where : group '$($Entry.Group)' is not declared in assignments.psd1") }
    if ($Entry.ContainsKey('Policy') -and $Entry.Policy -notin 'locked', 'latest', 'self-updating') { $problems.Add("$Where : bad Policy '$($Entry.Policy)'") }
    if ($Entry.ContainsKey('State') -and $Entry.State -notin 'present', 'absent') { $problems.Add("$Where : bad State '$($Entry.State)'") }
    if ($Entry.ContainsKey('Elevate') -and $Entry.Elevate -notin 'never', 'auto', 'always') { $problems.Add("$Where : bad Elevate '$($Entry.Elevate)'") }
}

# Common keys first in a fixed order, then provider keys, note last.
function Get-EntryPairs {
    param([hashtable] $Entry)
    $pairs = [System.Collections.Generic.List[string]]::new()
    $pairs.Add("group = $(ConvertTo-TomlValue $Entry.Group)")
    if ($Entry.ContainsKey('Policy')) { $pairs.Add("policy = $(ConvertTo-TomlValue $Entry.Policy)") }
    if ($Entry.ContainsKey('State')) { $pairs.Add("state = $(ConvertTo-TomlValue $Entry.State)") }
    if ($Entry.ContainsKey('Requires')) { $pairs.Add("requires = $(ConvertTo-TomlValue @($Entry.Requires))") }
    if ($Entry.ContainsKey('Elevate')) { $pairs.Add("elevate = $(ConvertTo-TomlValue $Entry.Elevate)") }
    if ($Entry.ContainsKey('Version')) { $pairs.Add("version = $(ConvertTo-TomlValue $Entry.Version)") }
    if ($Entry.ContainsKey('Prerelease')) { $pairs.Add("prerelease = $(ConvertTo-TomlValue $Entry.Prerelease)") }
    if ($Entry.ContainsKey('Inputs')) { $pairs.Add("inputs = $(ConvertTo-TomlValue $Entry.Inputs)") }
    if ($Entry.ContainsKey('Note')) { $pairs.Add("note = $(ConvertTo-TomlValue $Entry.Note)") }
    $pairs
}

# ---- inventory readers --------------------------------------------------------------------------------------

function Get-IgnorePatterns {
    $text = Get-Content (Join-Path $DataDir 'winstate.toml') -Raw
    if ($text -notmatch '(?ms)^\[ignore\]\s*\r?\n(?:[^\[]*?)^winget\s*=\s*\[(?<body>.*?)\]') { throw 'winstate.toml has no [ignore] winget = [...] list' }
    @([regex]::Matches($Matches.body, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
}

function Get-WingetInventory {
    $export = Get-Content (Join-Path $inventory 'winget-export.json') -Raw | ConvertFrom-Json
    @($export.Sources | ForEach-Object { $_.Packages } | ForEach-Object { $_.PackageIdentifier } | Sort-Object { $_ } -Unique)
}

function Get-MiseInventory {
    @(Get-Content (Join-Path $inventory 'mise-ls.txt') | Where-Object { $_.Trim() } | ForEach-Object { ($_ -split '\s+')[0] } | Sort-Object { $_ } -Unique)
}

function Get-CargoInventory {
    @(Get-Content (Join-Path $inventory 'cargo.txt') | Where-Object { $_ -match '^(?<n>\S+) v\S+.*:$' } | ForEach-Object { ($_ -split ' ')[0] })
}

function Get-PsModuleInventory {
    @(Get-Content (Join-Path $inventory 'psmodules.txt') | Where-Object { $_ -match '^(\S+)\s+\S+\s+PSGallery\s*$' } | ForEach-Object { ($_ -split '\s+')[0] })
}

function Get-InstallPs1Modules {
    $canonical = @{}
    foreach ($n in Get-PsModuleInventory) { $canonical[$n.ToLowerInvariant()] = $n }
    foreach ($line in Get-Content (Join-Path $inventory 'install.ps1.snapshot')) {
        if ($line -notmatch '^\s*Install-PowerShell\s+(?:-Name\s+)?(?<name>[A-Za-z][\w.-]*)(?<rest>.*)$') { continue }
        $written = $Matches.name
        $rest = $Matches.rest
        $name = if ($canonical.ContainsKey($written.ToLowerInvariant())) { $canonical[$written.ToLowerInvariant()] } else { $written }
        $version = if ($rest -match '-RequiredVersion\s+(?<v>\S+)') { $Matches.v } else { $null }
        [pscustomobject]@{ Name = $name; Prerelease = [bool] ($rest -match '-AllowPrerelease'); Version = $version }
    }
}

function Get-BloatPackages {
    @(Get-Content (Join-Path $inventory 'uninstall-bloat.ps1.snapshot') |
            ForEach-Object { if ($_ -match '^Get-AppxPackage "(?<n>[^"]+)"') { $Matches.n } } |
            Sort-Object { $_ } -Unique)
}

# ---- build entries ------------------------------------------------------------------------------------------

$groups = @($assign.Groups | ForEach-Object { $_.Name })
$entries = [System.Collections.Generic.List[object]]::new()   # @{ Provider; Native; Entry }
function Add-CatalogEntry {
    param([string] $Provider, [string] $Native, [hashtable] $Entry)
    Test-Entry "$Provider`:$Native" $Entry $groups
    $entries.Add([pscustomobject]@{ Provider = $Provider; Native = $Native; Entry = $Entry })
}

# winget
$ignore = Get-IgnorePatterns
foreach ($id in Get-WingetInventory) {
    $ignored = @($ignore | Where-Object { $id -like $_ }).Count -gt 0
    $assigned = $assign.Winget.ContainsKey($id)
    $uncataloged = $assign.UncatalogedWinget.ContainsKey($id)
    if (($ignored + $assigned + $uncataloged) -gt 1) { $problems.Add("winget:$id is in more than one of ignore / Winget / UncatalogedWinget") }
    if (-not ($ignored -or $assigned -or $uncataloged)) { $problems.Add("winget:$id is in the inventory but not assigned, ignored or uncataloged") }
}
foreach ($id in $assign.Winget.Keys) { Add-CatalogEntry 'winget' $id $assign.Winget[$id] }

# mise
$cargoInventory = Get-CargoInventory
foreach ($name in Get-MiseInventory) {
    if (-not ($assign.Mise.ContainsKey($name) -or $assign.UncatalogedMise.ContainsKey($name))) { $problems.Add("mise:$name is in the inventory but not assigned or uncataloged") }
}
foreach ($crate in $cargoInventory) {
    if ($assign.CargoMap.ContainsKey($crate)) {
        if (-not $assign.Mise.ContainsKey($assign.CargoMap[$crate])) { $problems.Add("cargo crate $crate maps to mise:$($assign.CargoMap[$crate]), which is not in the Mise table") }
    } elseif (-not $assign.UncatalogedCargo.ContainsKey($crate)) {
        $problems.Add("cargo crate $crate is in the inventory but not mapped or uncataloged")
    }
}
foreach ($key in $assign.Mise.Keys) { Add-CatalogEntry 'mise' $key $assign.Mise[$key] }

# psgallery
$installModules = @(Get-InstallPs1Modules)
$inventoryModules = @(Get-PsModuleInventory)
foreach ($name in (@($installModules.Name) + $inventoryModules | Sort-Object { $_ } -Unique)) {
    if (-not ($assign.PsGallery.ContainsKey($name) -or $assign.UncatalogedPsGallery.ContainsKey($name))) { $problems.Add("psgallery:$name is installed or named by install.ps1 but not assigned or uncataloged") }
}
foreach ($name in $assign.PsGallery.Keys) {
    $entry = @{} + $assign.PsGallery[$name]
    $fromScript = $installModules | Where-Object Name -EQ $name | Select-Object -First 1
    if ($fromScript) {
        if ($fromScript.Prerelease) { $entry.Prerelease = $true }
        if ($fromScript.Version) { $entry.Version = $fromScript.Version }
    } elseif ($name -notin $inventoryModules) { $problems.Add("psgallery:$name is in neither install.ps1 nor the module inventory") }
    Add-CatalogEntry 'psgallery' $name $entry
}

# appx
foreach ($name in Get-BloatPackages) { Add-CatalogEntry 'appx' $name @{ Group = 'debloat' } }

# scripts
foreach ($name in $assign.Scripts.Keys) {
    foreach ($f in 'run.ps1', 'test.ps1') {
        if (-not (Test-Path (Join-Path $DataDir "scripts/$name/$f"))) { $problems.Add("script:$name has no scripts/$name/$f") }
    }
    Add-CatalogEntry 'script' $name $assign.Scripts[$name]
}

# references and duplicates
$ids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($e in $entries) { if (-not $ids.Add("$($e.Provider):$($e.Native)")) { $problems.Add("duplicate entry $($e.Provider):$($e.Native)") } }
foreach ($e in $entries) {
    if ($e.Entry.ContainsKey('Requires')) {
        foreach ($r in $e.Entry.Requires) { if (-not $ids.Contains($r)) { $problems.Add("$($e.Provider):$($e.Native) requires $r, which is not in the catalog") } }
    }
}

if ($problems.Count -gt 0) {
    $problems | ForEach-Object { Write-Error $_ -ErrorAction Continue }
    throw "$($problems.Count) problem(s); nothing written"
}

# ---- write --------------------------------------------------------------------------------------------------

$header = @'
# GENERATED by data/migrate/from-inventory.ps1 from data/migrate/assignments.psd1 and data/migrate/inventory/.
# Rerunning the generator rewrites this file. Once the catalog is maintained by hand, delete data/migrate.
#
# Shape of one entry:   "<native id>" = { group = "...", <common keys>, <provider-specific keys> }
# The entry id is "<provider>:<native id>" (e.g. winget:Git.Git); the table name supplies the provider.
# Common keys: group (required), policy (locked | latest | self-updating), state (present | absent),
# requires (entry ids installed first), elevate (never | auto | always), note.
'@

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$providerOrder = 'winget', 'mise', 'psgallery', 'appx'
$summary = [System.Collections.Generic.List[object]]::new()
foreach ($g in $assign.Groups) {
    $mine = @($entries | Where-Object { $_.Entry.Group -eq $g.Name })
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add($header)
    $lines.Add('')
    $lines.Add("[group.$($g.Name)]")
    $lines.Add("description = $(ConvertTo-TomlValue $g.Description)")
    foreach ($p in $providerOrder) {
        $rows = @($mine | Where-Object Provider -EQ $p | Sort-Object { $_.Native.ToLowerInvariant() }, { $_.Native } )
        if ($rows.Count -eq 0) { continue }
        $lines.Add('')
        $lines.Add("[$p]")
        foreach ($r in $rows) { $lines.Add("$(ConvertTo-TomlValue $r.Native) = { $((Get-EntryPairs $r.Entry) -join ', ') }") }
    }
    foreach ($r in @($mine | Where-Object Provider -EQ 'script' | Sort-Object { $_.Native })) {
        $lines.Add('')
        $lines.Add("[script.$($r.Native)]")
        foreach ($pair in Get-EntryPairs $r.Entry) { $lines.Add($pair) }
    }
    $text = ($lines -join "`n") + "`n"
    [IO.File]::WriteAllText((Join-Path $OutDir "$($g.Name).toml"), $text, [Text.UTF8Encoding]::new($false))
    $summary.Add([pscustomobject]@{
            Group = $g.Name; Total = $mine.Count
            winget = @($mine | Where-Object Provider -EQ 'winget').Count; mise = @($mine | Where-Object Provider -EQ 'mise').Count
            psgallery = @($mine | Where-Object Provider -EQ 'psgallery').Count; appx = @($mine | Where-Object Provider -EQ 'appx').Count
            script = @($mine | Where-Object Provider -EQ 'script').Count
        })
}
$summary | Format-Table -AutoSize | Out-String | Write-Host
Write-Host "entries: $($entries.Count) in $($assign.Groups.Count) groups -> $OutDir"
Write-Host "winget absent declarations: $(@($entries | Where-Object { $_.Provider -eq 'winget' -and $_.Entry.ContainsKey('State') -and $_.Entry.State -eq 'absent' }).Count)"
