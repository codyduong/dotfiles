#requires -Version 7.4
# Parses and validates the hand-edited intent files (catalog/*.toml, presets.toml, winstate.toml).
# TOML crosses into the engine only through Read-TomlFile / Write-TomlFile (PSToml). Everything after
# that boundary works on dictionaries, so ConvertTo-Catalog is pure and tested without PSToml.

Set-StrictMode -Version Latest

$script:CommonKeys = @('group', 'policy', 'state', 'requires', 'elevate', 'note')

function Read-TomlFile {
    param([Parameter(Mandatory)][string] $Path)
    ConvertFrom-Toml -InputObject (Get-Content -LiteralPath $Path -Raw)
}

function Write-TomlFile {
    param([Parameter(Mandatory)][System.Collections.IDictionary] $Data, [Parameter(Mandatory)][string] $Path)
    Write-TextFile -Path $Path -Text ((ConvertTo-Toml -InputObject $Data -Depth 8) -replace "`r`n", "`n")
}

# winstate.toml: [providers] name = "<dir, relative to the data dir or absolute>", [ignore] provider = [globs].
function Read-WinstateConfig {
    param([Parameter(Mandatory)][string] $DataDir)
    $path = Join-Path $DataDir 'winstate.toml'
    $config = @{ Providers = @{}; Ignore = @{} }
    if (-not (Test-Path -LiteralPath $path)) { return $config }
    $data = Read-TomlFile $path
    foreach ($key in $data.Keys) {
        switch ($key) {
            'providers' { foreach ($n in $data.providers.Keys) { $config.Providers[$n] = [string]$data.providers[$n] } }
            'ignore' { foreach ($n in $data.ignore.Keys) { $config.Ignore[$n] = [string[]]@($data.ignore[$n]) } }
            default { throw "${path}: unknown table [$key]; expected [providers] or [ignore]" }
        }
    }
    $config
}

function Read-Catalog {
    param([Parameter(Mandatory)][string] $DataDir, [Parameter(Mandatory)][hashtable] $Manifests)
    $documents = foreach ($f in Get-ChildItem -LiteralPath (Join-Path $DataDir 'catalog') -Filter '*.toml' | Sort-Object Name) {
        @{ Path = $f.FullName; Data = Read-TomlFile $f.FullName }
    }
    $presetsPath = Join-Path $DataDir 'presets.toml'
    $presets = if (Test-Path -LiteralPath $presetsPath) { Read-TomlFile $presetsPath } else { @{} }
    ConvertTo-Catalog -Documents @($documents) -Presets $presets -Manifests $Manifests
}

function Find-Cycle {
    param([Parameter(Mandatory)][hashtable] $Edges)
    $state = @{}
    $found = [System.Collections.Generic.List[string]]::new()
    $visit = {
        param($node, $path)
        if ($state[$node] -eq 'done') { return }
        if ($state[$node] -eq 'visiting') { $found.Add((($path + $node) -join ' -> ')); return }
        $state[$node] = 'visiting'
        foreach ($next in @($Edges[$node])) { if ($next) { & $visit $next ($path + $node) } }
        $state[$node] = 'done'
    }
    foreach ($n in Get-SortedUnique @($Edges.Keys)) { & $visit $n @() }
    @($found)
}

<#
  Pure. Documents are @{ Path; Data } with Data as parsed TOML: a [group.<name>] table and one table per
  provider. Every error is collected and thrown once, before anything probes the machine.
#>
function ConvertTo-Catalog {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]] $Documents,
        [Parameter(Mandatory)][System.Collections.IDictionary] $Presets,
        [Parameter(Mandatory)][hashtable] $Manifests
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    $catalog = [Catalog]@{ Entries = New-IdDictionary }
    $raw = [System.Collections.Generic.List[object]]::new()
    $groupFile = @{}

    foreach ($doc in $Documents) {
        foreach ($table in $doc.Data.Keys) {
            if ($table -eq 'group') {
                foreach ($g in $doc.Data.group.Keys) {
                    if ($groupFile.ContainsKey($g)) { $errors.Add("$($doc.Path): group '$g' already declared in $($groupFile[$g])"); continue }
                    $groupFile[$g] = $doc.Path
                    $catalog.Groups[$g] = [string]$doc.Data.group[$g]['description']
                }
            }
            elseif ($Manifests.ContainsKey($table)) {
                foreach ($native in $doc.Data[$table].Keys) {
                    $raw.Add(@{ Provider = $table; Native = $native; Table = $doc.Data[$table][$native]; Path = $doc.Path })
                }
            }
            else {
                $errors.Add("$($doc.Path): unknown provider table [$table]; providers: $((Get-SortedUnique @($Manifests.Keys)) -join ', ')")
            }
        }
    }

    foreach ($r in $raw) {
        $id = "$($r.Provider):$($r.Native)"
        $where = "$($r.Path): $id"
        if ($r.Table -isnot [System.Collections.IDictionary]) { $errors.Add("${where}: entry must be a table"); continue }
        if ($catalog.Entries.Contains($id)) { $errors.Add("${where}: duplicate of the entry in $($catalog.Entries[$id].SourceFile)"); continue }
        $m = $Manifests[$r.Provider]
        $t = $r.Table
        $native = [ordered]@{}
        foreach ($k in $t.Keys) { if ($k -notin $script:CommonKeys) { $native[$k] = $t[$k] } }
        try {
            $entry = [CatalogEntry]@{
                Id         = $id
                Provider   = $r.Provider
                NativeId   = $r.Native
                Group      = $t['group']
                Policy     = if ($t.Contains('policy')) { $t['policy'] } else { 'locked' }
                State      = if ($t.Contains('state')) { $t['state'] } elseif ($m.DefaultState) { $m.DefaultState } else { 'present' }
                Elevate    = if ($t.Contains('elevate')) { $t['elevate'] } elseif ($m.DefaultElevate) { $m.DefaultElevate } else { 'never' }
                Requires   = [string[]]@($t['requires'] | Where-Object { $_ })
                Note       = $t['note']
                Native     = $native
                SourceFile = $r.Path
            }
        }
        catch { $errors.Add("${where}: $($_.Exception.Message)"); continue }
        if (-not $entry.Group) { $errors.Add("${where}: missing required key 'group'") }
        elseif (-not $catalog.Groups.ContainsKey($entry.Group)) { $errors.Add("${where}: group '$($entry.Group)' is not declared by any [group.$($entry.Group)] table") }
        if ($native.Count -gt 0 -and -not $m.EntrySchemaJson) { $errors.Add("${where}: provider '$($m.Name)' declares no entry_schema, so keys $($native.Keys -join ', ') are not allowed") }
        elseif ($m.EntrySchemaJson) { foreach ($e in Get-JsonErrors (ConvertTo-Json -InputObject $native -Depth 32 -Compress) -Schema $m.EntrySchemaJson) { $errors.Add("${where}: $e") } }
        if ($entry.State -eq 'absent' -and 'remove' -notin $m.ApplyActions) { $errors.Add("${where}: state 'absent' needs a provider that can remove; '$($m.Name)' cannot") }
        if ($entry.Elevate -ne 'never' -and $m.Elevation -eq 'never') { $errors.Add("${where}: elevate '$($entry.Elevate)' but provider '$($m.Name)' has elevation '$($m.Elevation)'") }
        $entry.RequestDigest = Get-RequestDigest -Native $native -State $entry.State
        $catalog.Entries[$id] = $entry
    }

    # From here on an entry's Requires also holds its provider's requires.entries; nothing else adds them.
    $edges = @{}
    foreach ($entry in $catalog.Entries.Values) {
        $fromProvider = @($Manifests[$entry.Provider].RequiresEntries | Where-Object { $_ -ne $entry.Id -and $_ -notin $entry.Requires })
        $entry.Requires = @($entry.Requires) + $fromProvider
        foreach ($dep in $entry.Requires | Where-Object { -not $catalog.Entries.Contains($_) }) {
            $msg = if ($dep -in $fromProvider) { "provider '$($entry.Provider)' requires entry '$dep', which is not in the catalog" } else { "$($entry.SourceFile): $($entry.Id) requires unknown entry '$dep'" }
            if ($msg -notin $errors) { $errors.Add($msg) }
        }
        $edges[$entry.Id] = $entry.Requires
    }
    foreach ($c in Find-Cycle $edges) { $errors.Add("requires cycle: $c") }

    foreach ($table in $Presets.Keys) {
        if ($table -ne 'preset') { $errors.Add("presets.toml: unknown table [$table]; expected [preset.<name>]"); continue }
        foreach ($name in $Presets.preset.Keys) {
            $p = $Presets.preset[$name]
            $catalog.Presets[$name] = [Preset]@{
                Name        = $name
                Description = $p['description']
                Extends     = [string[]]@($p['extends'] | Where-Object { $_ })
                Groups      = [string[]]@($p['groups'] | Where-Object { $_ })
            }
        }
    }
    $presetEdges = @{}
    foreach ($p in $catalog.Presets.Values) {
        foreach ($g in $p.Groups) { if (-not $catalog.Groups.ContainsKey($g)) { $errors.Add("presets.toml: preset '$($p.Name)' names undeclared group '$g'") } }
        foreach ($x in $p.Extends) { if (-not $catalog.Presets.ContainsKey($x)) { $errors.Add("presets.toml: preset '$($p.Name)' extends unknown preset '$x'") } }
        $presetEdges[$p.Name] = $p.Extends
    }
    foreach ($c in Find-Cycle $presetEdges) { $errors.Add("preset extends cycle: $c") }

    if ($errors.Count) { throw "catalog is invalid:`n  - $($errors -join "`n  - ")" }

    $sorted = New-IdDictionary
    foreach ($id in Get-SortedUnique @($catalog.Entries.Keys)) { $sorted[$id] = $catalog.Entries[$id] }
    $catalog.Entries = $sorted
    $catalog
}
