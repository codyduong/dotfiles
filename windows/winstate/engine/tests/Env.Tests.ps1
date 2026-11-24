# Runs under pwsh 7 and Windows PowerShell 5.1 (stage0.ps1 shares Env.ps1), so it loads only Env.ps1.
BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Env.ps1')
}

Describe 'Merge-PathVariable' {
    It 'orders Machine, then User, then process-only entries' {
        Merge-PathVariable 'C:\m1;C:\m2' 'C:\u1' 'C:\m1;C:\venv\bin;C:\u1' | Should -Be 'C:\m1;C:\m2;C:\u1;C:\venv\bin'
    }

    It 'drops duplicates case-insensitively, ignoring a trailing backslash; the first spelling wins' {
        Merge-PathVariable 'C:\Tools\' 'c:\tools;C:\TOOLS\' $null | Should -Be 'C:\Tools\'
    }

    It 'expands %VARS% before comparing' {
        $env:WS_TEST_ROOT = 'C:\root'
        try { Merge-PathVariable '%WS_TEST_ROOT%\bin' 'C:\root\bin;C:\other' '' | Should -Be 'C:\root\bin;C:\other' }
        finally { Remove-Item env:WS_TEST_ROOT }
    }

    It 'drops empty and blank segments and tolerates missing inputs' {
        Merge-PathVariable ';C:\a;; ;' $null 'C:\b;' | Should -Be 'C:\a;C:\b'
        Merge-PathVariable $null $null $null | Should -Be ''
    }
}

Describe 'process environment' {
    BeforeEach { $script:SavedPath = $env:Path }
    AfterEach { $env:Path = $script:SavedPath; Remove-Item env:WS_TEST_DELTA -ErrorAction SilentlyContinue }

    It 'Update-ProcessEnv rebuilds PATH from Machine and User and keeps process-only entries' {
        $env:Path = 'C:\process-only-entry'
        Update-ProcessEnv
        $segments = $env:Path.Split(';')
        $machineFirst = [Environment]::ExpandEnvironmentVariables(([Environment]::GetEnvironmentVariable('Path', 'Machine')).Split(';')[0])
        $segments[0] | Should -Be $machineFirst
        $segments[-1] | Should -Be 'C:\process-only-entry'
    }

    It 'Update-ProcessEnv replays env deltas in arrival order, each keeping its own PATH order' {
        Update-ProcessEnv -Deltas @(@{ path_prepend = @('C:\ws-a', 'C:\ws-b') }, @{ path_prepend = @('C:\ws-c'); set = @{ WS_TEST_DELTA = 'second' } })
        ($env:Path.Split(';') | Select-Object -First 3) -join ';' | Should -Be 'C:\ws-c;C:\ws-a;C:\ws-b'
        $env:WS_TEST_DELTA | Should -Be 'second'
    }

    It 'Add-ProcessEnvDelta sets variables and prepends PATH entries without duplicating them' {
        $env:Path = 'C:\a;C:\shims'
        Add-ProcessEnvDelta @{ path_prepend = @('C:\shims'); set = @{ WS_TEST_DELTA = 'yes' } }
        $env:Path | Should -Be 'C:\shims;C:\a'
        $env:WS_TEST_DELTA | Should -Be 'yes'
    }
}
