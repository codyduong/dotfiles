# The fork seam: nothing under engine/ may reach outside engine/ (`git subtree split --prefix=<engine dir>`
# must yield a working project). The data dir arrives only through -DataDir or $env:WINSTATE_DATA.
BeforeAll {
    $script:EngineRoot = Split-Path -Parent $PSScriptRoot
    $script:Patterns = @(
        '(?i)\bdotfiles\b'
        '(?i)\bwinstate[\\/]data\b'
        '(?i)\bwindows[\\/]winstate\b'
    )
    # A parent-directory reference only leaks when it resolves outside $Root from the file that names it.
    function Test-EscapesRoot([string] $Root, [string] $File, [string] $Line) {
        foreach ($m in [regex]::Matches($Line, '[^\s''"(),]*\.\.[\\/][^\s''"(),]*')) {
            $rel = $m.Value -replace '^\$PSScriptRoot[\\/]', ''
            $full = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $File) $rel))
            if (-not $full.StartsWith($Root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        $false
    }
    function Find-OutsideReference([string] $Root) {
        Get-ChildItem -LiteralPath $Root -Recurse -File |
            Where-Object { $_.FullName -ne $PSCommandPath } |
            Select-String -Pattern (@($script:Patterns) + '\.\.[\\/]') |
            Where-Object { ($_.Line | Select-String -Pattern $script:Patterns -Quiet) -or (Test-EscapesRoot $Root $_.Path $_.Line) } |
            ForEach-Object { "$($_.Path.Substring($Root.Length + 1)):$($_.LineNumber): $($_.Line.Trim())" }
    }
}

Describe 'fork seam' {
    It 'engine/ names no path outside itself' {
        @(Find-OutsideReference $script:EngineRoot) | Should -Be @()
    }

    It 'catches a parent-directory reference and a repo-specific data path' {
        $root = Join-Path $TestDrive engine
        New-Item -ItemType Directory $root | Out-Null
        Set-Content (Join-Path $root 'Bad.ps1') @('. $PSScriptRoot/../scripts/utils.ps1', '$d = "windows\winstate\data"')
        Find-OutsideReference $root | Should -Be @('Bad.ps1:1: . $PSScriptRoot/../scripts/utils.ps1', 'Bad.ps1:2: $d = "windows\winstate\data"')
    }
}
