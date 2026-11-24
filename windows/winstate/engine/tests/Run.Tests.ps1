using module ../winstate.psm1
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-Module (Join-Path $PSScriptRoot 'fixtures/PSToml-stub/PSToml.psm1') -Force
}

Describe 'Invoke-WsOffer' {
    It 'adds, defers and skips pending entries one answer at a time' {
        $catalog = Get-FixtureCatalog
        $manifests = Get-TestRegistry
        $seen = @($catalog.Entries.Keys | Where-Object { $_ -notin 'winget:Valve.Steam', 'winget:KDE.Krita', 'winget:Zoom.Zoom' })
        $selection = New-SelectionValue -Machine m -Presets server -Seen $seen
        $context = [RunContext]@{
            StateDir  = Join-Path $TestDrive state
            Catalog   = $catalog
            Manifests = $manifests
            Selection = $selection
            Resolved  = Resolve-Selection -Catalog $catalog -Selection $selection
        }
        $script:answers = [System.Collections.Generic.Queue[string]]::new([string[]]@('a', 'n', 'v'))
        Mock Read-Host -ModuleName winstate { $script:answers.Dequeue() }
        Invoke-WsOffer -Context $context | Should -Be 0
        $saved = Read-Selection (Join-Path $TestDrive 'state/selection.toml')
        $saved.Add | Should -Be @('winget:KDE.Krita')
        $saved.Skip | Should -Be @('winget:Zoom.Zoom')
        @('winget:KDE.Krita', 'winget:Valve.Steam', 'winget:Zoom.Zoom' | Where-Object { $_ -in $saved.Seen }).Count | Should -Be 3
        (Resolve-Selection -Catalog $catalog -Selection $saved).Pending | Should -Be @()
    }
}
