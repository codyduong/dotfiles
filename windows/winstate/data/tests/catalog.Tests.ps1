using module ../../engine/winstate.psm1
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Checks on data/: every TOML file parses (through python tomllib, because PSToml is not installed), the engine's
# own ConvertTo-Catalog accepts the catalog and presets against the official provider registry (groups, requires,
# cycles, entry_schema, provider tables), and the rules specific to this data hold.
# Python: $env:WINSTATE_PYTHON, else the newest pyenv-win version that has tomllib.

BeforeDiscovery {
    $script:DataDir = Join-Path $PSScriptRoot '..'
    $script:HasGenerator = Test-Path (Join-Path $script:DataDir 'migrate/from-inventory.ps1')
}

BeforeAll {
    $dataDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $engineDir = (Resolve-Path (Join-Path $dataDir '../engine')).Path

    function Find-Python {
        if ($env:WINSTATE_PYTHON) { return $env:WINSTATE_PYTHON }
        $candidates = Get-ChildItem (Join-Path $HOME '.pyenv/pyenv-win/versions') -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending
        foreach ($c in $candidates) {
            $exe = Join-Path $c.FullName 'python.exe'
            if ((Test-Path $exe) -and ((& $exe -I -c 'import tomllib' 2>&1) -eq $null)) { return $exe }
        }
        throw 'no python with tomllib found; set WINSTATE_PYTHON'
    }

    # One python process: parse every .toml under the given files and print {path: parsed} as JSON.
    function ConvertFrom-TomlFile {
        param([string[]] $Path)
        $code = 'import sys, json, tomllib; print(json.dumps({p: tomllib.load(open(p, "rb")) for p in sys.argv[1:]}))'
        $json = & (Find-Python) -I -c $code @Path
        if ($LASTEXITCODE) { throw "tomllib failed on one of: $($Path -join ', ')" }
        $json | ConvertFrom-Json -AsHashtable -Depth 32
    }

    $catalogFiles = @(Get-ChildItem (Join-Path $dataDir 'catalog') -Filter *.toml | ForEach-Object FullName)
    $parsed = ConvertFrom-TomlFile ($catalogFiles + (Join-Path $dataDir 'presets.toml') + (Join-Path $dataDir 'winstate.toml'))
    $declaredIn = @{}
    foreach ($f in $catalogFiles) { foreach ($g in @($parsed[$f]['group'].Keys)) { $declaredIn[$g] = Split-Path $f -Leaf } }
    $script:CatalogError = $null
    try {
        $script:Catalog = ConvertTo-Catalog -Presets $parsed[(Join-Path $dataDir 'presets.toml')] -Manifests (Get-ProviderRegistry -EngineRoot $engineDir -DataDir $dataDir) -Documents @(
            $catalogFiles | ForEach-Object { @{ Path = $_; Data = $parsed[$_] } })
    }
    catch { $script:CatalogError = $_.Exception.Message }
    function Get-Entries([string] $Provider) { @($script:Catalog.Entries.Values | Where-Object Provider -EQ $Provider) }
}

Describe 'winstate data' {
    It 'parses every TOML file and is a catalog the engine accepts' {
        $parsed.Count | Should -Be ($catalogFiles.Count + 2)
        $script:CatalogError | Should -BeNullOrEmpty
    }

    It 'has exactly the expected groups, each declared in the file named after it, and the expected presets' {
        @($script:Catalog.Groups.Keys | Sort-Object) | Should -Be @('3d-printing', 'browsers', 'cli', 'cloud', 'comms', 'containers', 'core', 'creative', 'debloat', 'desktop', 'dev', 'editors', 'gaming', 'hardware', 'shell', 'windows-features')
        @($declaredIn.GetEnumerator() | Where-Object { $_.Value -ne "$($_.Key).toml" } | ForEach-Object Key) | Should -BeNullOrEmpty
        @($script:Catalog.Presets.Keys | Sort-Object) | Should -Be @('base', 'dev', 'personal', 'server', 'workstation')
    }

    It 'puts every entry in the file of its group' {
        @($script:Catalog.Entries.Values | Where-Object { (Split-Path $_.SourceFile -Leaf) -ne "$($_.Group).toml" } | ForEach-Object Id) | Should -BeNullOrEmpty
    }

    It 'keeps the opt-in groups 3d-printing and debloat out of every preset' {
        foreach ($p in $script:Catalog.Presets.Keys) {
            $selected = (Resolve-Selection -Catalog $script:Catalog -Selection (New-SelectionValue -Machine m -Presets $p)).Selected.Keys
            @($selected | Where-Object { $script:Catalog.Entries[$_].Group -in '3d-printing', 'debloat' }) | Should -BeNullOrEmpty -Because "preset $p"
        }
    }

    It 'has a run.ps1 and test.ps1 for every script entry' {
        $scripts = Get-Entries script
        $scripts.Count | Should -Be 6
        $missing = foreach ($s in $scripts) { foreach ($f in 'run.ps1', 'test.ps1') { if (-not (Test-Path (Join-Path $dataDir "scripts/$($s.NativeId)/$f"))) { "$($s.NativeId)/$f" } } }
        @($missing) | Should -BeNullOrEmpty
    }

    It 'catalogs the debloat packages as plain appx entries (absent and elevated by provider default)' {
        $appx = Get-Entries appx
        $appx | Should -Not -BeNullOrEmpty
        @($appx | Where-Object { $_.Group -ne 'debloat' -or $_.State -ne 'absent' -or $_.Elevate -ne 'always' -or $_.Native.Count }) | Should -BeNullOrEmpty
        $appx.NativeId | Should -Not -Contain 'Microsoft.WindowsAlarms'
    }

    It 'keeps PSFzf pinned to 2.5.22 and python out of mise' {
        $script:Catalog.Entries['psgallery:PSFzf'].Native['version'] | Should -Be '2.5.22'
        @(Get-Entries mise | Where-Object NativeId -Match '^python') | Should -BeNullOrEmpty
        $script:Catalog.Entries.Contains('mise:node') | Should -BeTrue
    }

    It 'makes every winget entry that mise replaces wait for its mise copy and for mise shims on the User PATH' {
        $script:Catalog.Entries['script:mise-shims-path'].Group | Should -Be 'core'
        $replaced = @(Get-Entries winget | Where-Object State -EQ 'absent')
        $replaced.Count | Should -Be 12
        @($replaced | Where-Object { -not ($_.Requires -match '^mise:') -or 'script:mise-shims-path' -notin $_.Requires } | ForEach-Object Id) | Should -BeNullOrEmpty
    }

    It 'makes every npm:, go: and pipx: mise entry require the mise tool that runs it' {
        $runtime = @{ npm = 'mise:node'; go = 'mise:go'; pipx = 'mise:uv' }
        @(Get-Entries mise | Where-Object { $_.NativeId -match '^(npm|go|pipx):' -and $runtime[$Matches[1]] -notin $_.Requires } | ForEach-Object Id) | Should -BeNullOrEmpty
    }

    It 'is exactly what the generator produces' -Skip:(-not $script:HasGenerator) {
        $out = Join-Path $TestDrive 'catalog'
        & pwsh -NoProfile -File (Join-Path $dataDir 'migrate/from-inventory.ps1') -OutDir $out *> $null
        $LASTEXITCODE | Should -Be 0
        $diff = foreach ($f in Get-ChildItem (Join-Path $dataDir 'catalog') -Filter *.toml) {
            $regenerated = Join-Path $out $f.Name
            if (-not (Test-Path $regenerated) -or ([IO.File]::ReadAllText($regenerated) -cne [IO.File]::ReadAllText($f.FullName))) { $f.Name }
        }
        @($diff) | Should -BeNullOrEmpty
        @(Get-ChildItem $out -Filter *.toml).Count | Should -Be @(Get-ChildItem (Join-Path $dataDir 'catalog') -Filter *.toml).Count
    }
}
