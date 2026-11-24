using module ../winstate.psm1
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    $script:Catalog = Get-FixtureCatalog
    function Resolve-Test([string[]] $Presets, [string[]] $Add, [string[]] $Skip, [string[]] $Seen) {
        Resolve-Selection -Catalog $script:Catalog -Selection (New-SelectionValue -Machine m -Presets $Presets -Add $Add -Skip $Skip -Seen $Seen)
    }
    function Get-Error([scriptblock] $Block) { try { & $Block; $null } catch { $_.Exception.Message } }
}

Describe 'Resolve-Selection' {
    It 'layers preset closure, group add, group skip and entry skip' {
        $r = Resolve-Test -Presets personal -Add 'group:3d-printing' -Skip 'winget:Discord.Discord', 'group:creative'
        $r.Selected.Count | Should -Be 33
        $r.Selected['winget:Git.Git'] | Should -Be 'group core (preset personal)'
        $r.Selected['winget:Ultimaker.Cura'] | Should -Be 'group 3d-printing (added)'
        $r.Selected.Contains('winget:Discord.Discord') | Should -BeFalse
        $r.Selected.Contains('winget:KDE.Krita') | Should -BeFalse
        $r.Pending | Should -Be @() -Because 'the skipped Discord and Krita are unseen but never pending'
    }

    It 'pulls in entry requires and provider requires, transitively' {
        $r = Resolve-Test -Add 'mise:ripgrep', 'script:terminal-icons-fork'
        @($r.Selected.Keys) | Should -Be @('mise:ripgrep', 'psgallery:BuildHelpers', 'psgallery:psake', 'script:terminal-icons-fork', 'winget:Git.Git', 'winget:jdx.mise')
        $r.Selected['winget:jdx.mise'] | Should -Be 'pulled in by mise:ripgrep'
        $r.Selected['psgallery:psake'] | Should -Be 'pulled in by script:terminal-icons-fork'
        $r.Selected['mise:ripgrep'] | Should -Be 'added'
    }

    It 'lets an entry add beat a group skip, using the catalog spelling of the id' {
        $r = Resolve-Test -Presets personal -Add 'WINGET:kde.krita' -Skip 'group:creative'
        $r.Selected['winget:KDE.Krita'] | Should -Be 'added'
        @($r.Selected.Keys) -ccontains 'winget:KDE.Krita' | Should -BeTrue
    }

    It 'lists unseen, unselected, unskipped entries as pending' {
        $seen = @($script:Catalog.Entries.Keys | Where-Object { $_ -notin 'winget:Valve.Steam', 'winget:KDE.Krita', 'winget:Zoom.Zoom', 'winget:Git.Git' })
        $r = Resolve-Test -Presets server -Skip 'group:creative' -Seen $seen
        $r.Pending | Should -Be @('winget:Valve.Steam', 'winget:Zoom.Zoom')
    }

    It 'throws when a required entry is skipped' {
        Get-Error { Resolve-Test -Add 'mise:fd' -Skip 'winget:jdx.mise' } | Should -BeLike '*mise:fd requires winget:jdx.mise, which is skipped*'
    }

    It 'collects reference errors into one report' {
        $msg = Get-Error { Resolve-Test -Presets ghost -Add 'winget:Git.Git', 'group:nope', 'winget:Not.There' -Skip 'winget:git.git' }
        $msg | Should -BeLike 'selection is invalid:*'
        $msg | Should -BeLike "*unknown group 'group:nope'*"
        $msg | Should -BeLike "*unknown entry 'winget:Not.There'*"
        $msg | Should -BeLike "*'winget:Git.Git' is in both add and skip*"
        $msg | Should -BeLike "*unknown preset 'ghost'*"
    }
}

Describe 'selection edits' {
    BeforeAll { $script:Base = New-SelectionValue -Machine m -Presets dev -Add 'winget:Zoom.Zoom' -Skip 'winget:Neovim.Neovim' -Seen 'a:1' }

    It 'add removes an earlier skip of the same ref' {
        $s = Add-SelectionRef $script:Base 'winget:neovim.neovim'
        $s.Add | Should -Be @('winget:neovim.neovim', 'winget:Zoom.Zoom')
        $s.Skip | Should -Be @()
    }

    It 'skip removes an earlier add of the same ref' {
        $s = Skip-SelectionRef $script:Base 'winget:Zoom.Zoom'
        $s.Add | Should -Be @()
        $s.Skip | Should -Be @('winget:Neovim.Neovim', 'winget:Zoom.Zoom')
    }

    It 'unskip only removes the skip' {
        $s = Remove-SelectionSkip $script:Base 'winget:Neovim.Neovim'
        $s.Skip | Should -Be @()
        $s.Add | Should -Be @('winget:Zoom.Zoom')
    }

    It 'seen de-duplicates case-insensitively and stays sorted' {
        (Add-SelectionSeen $script:Base 'A:1', 'b:2').Seen | Should -Be @('a:1', 'b:2')
    }

    It 'init seeds seen with the whole catalog, so nothing is pending' {
        $s = New-Selection -Catalog $script:Catalog -Machine box -Preset server
        $s.Seen.Count | Should -Be 35
        (Resolve-Selection -Catalog $script:Catalog -Selection $s).Pending | Should -Be @()
    }
}
