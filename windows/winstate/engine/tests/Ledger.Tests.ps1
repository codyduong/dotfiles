using module ../winstate.psm1
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    function Result([string] $Entry, [string] $Action, [string] $Outcome, [string] $Before = 'installed', [string] $Rev = 'r0001') {
        [ordered]@{ rev = $Rev; event = 'result'; entry = $Entry; action = $Action; outcome = $Outcome; before = @{ state = $Before } }
    }
}

Describe 'ledger events' {
    It 'appends one JSON line per event and reads them back in order' {
        $dir = Join-Path $TestDrive l1
        Add-LedgerEvent $dir ([ordered]@{ rev = 'r0001'; event = 'begin'; entry = 'fake:a'; action = 'install'; ts = '2026-11-19T14:02:11Z' })
        Add-LedgerEvent $dir (Result 'fake:a' install done missing)
        (Get-Content (Join-Path $dir 'ledger.jsonl')) | Should -Be @(
            '{"action":"install","entry":"fake:a","event":"begin","rev":"r0001","ts":"2026-11-19T14:02:11Z"}'
            '{"action":"install","before":{"state":"missing"},"entry":"fake:a","event":"result","outcome":"done","rev":"r0001"}'
        )
        $events = Read-Ledger $dir
        $events.Count | Should -Be 2
        $events[0].ts | Should -BeOfType [string]
    }

    It 'folds ownership: installed from missing is owned, found is adopted, removed is forgotten' {
        $own = Get-Ownership @(
            (Result 'fake:a' install done missing)
            (Result 'fake:b' record done)
            (Result 'fake:c' upgrade done)
            (Result 'fake:a' record done)
            (Result 'fake:d' install failed missing)
            (Result 'fake:e' install done missing)
            (Result 'fake:e' remove done)
            [ordered]@{ event = 'begin'; entry = 'fake:f'; action = 'install' }
        )
        ($own.Keys | Sort-Object | ForEach-Object { "$_=$($own[$_])" }) | Should -Be @('fake:a=owned', 'fake:b=adopted', 'fake:c=adopted')
    }

    It 'folds an install of an installed but undeclared tool (missing with a version) to adopted' {
        $declare = Result 'mise:go' install done missing
        $declare.before.version = '1.26.11'
        (Get-Ownership @($declare))['mise:go'] | Should -Be 'adopted'
    }

    It 'keeps the last result outcome per entry' {
        $last = Get-LastResult @((Result 'fake:a' install degraded), (Result 'fake:b' install done), (Result 'fake:a' upgrade done))
        "$($last['fake:a'].action) $($last['fake:a'].outcome)" | Should -Be 'upgrade done'
        "$($last['fake:b'].action) $($last['fake:b'].outcome)" | Should -Be 'install done'
    }

    It 'numbers the next rev past frozen revs and dangling ledger runs' {
        $dir = Join-Path $TestDrive l2
        Get-NextRevId -StateDir $dir | Should -Be 'r0001'
        New-Item -ItemType Directory (Join-Path $dir revs) | Out-Null
        Set-Content (Join-Path $dir 'revs/r0002.json') '{}'
        Get-NextRevId -StateDir $dir -Events @((Result 'fake:a' install done -Rev r0004)) | Should -Be 'r0005'
        Get-NextRevId -StateDir $dir | Should -Be 'r0003'
    }
}

Describe 'revs' {
    It 'freezes inputs, observed versions with ownership, git state and outcome counts' {
        $dir = Join-Path $TestDrive l3
        $results = @(
            [StepResult]@{ Id = 'fake:a'; Outcome = 'done' }
            [StepResult]@{ Id = 'fake:b'; Outcome = 'degraded' }
            [StepResult]@{ Id = 'fake:c'; Outcome = 'failed' }
        )
        $written = New-Rev -StateDir $dir -RevId r0001 -Command 'ws apply' -Inputs @{ catalog_sha256 = 'sha256:c' } -ObservedAfter @{ 'fake:a' = '2.0.0'; 'fake:b' = $null } -Ownership @{ 'fake:a' = 'owned' } -Results $results -Git @{ commit = 'abc'; dirty = $true }
        $rev = Read-Rev $dir r0001
        Format-RevSummary $written.summary | Should -Be '1 done, 0 noop, 1 degraded, 0 skipped, 1 failed, 0 blocked'
        Test-Path (Join-Path $dir 'revs/r0001.json') | Should -BeTrue
        $rev.command | Should -Be 'ws apply'
        $rev.inputs.catalog_sha256 | Should -Be 'sha256:c'
        $rev.git.commit | Should -Be 'abc'
        $rev.observed_after['fake:a'].version | Should -Be '2.0.0'
        $rev.observed_after['fake:a'].ownership | Should -Be 'owned'
        "$($rev.summary.done) $($rev.summary.degraded) $($rev.summary.failed) $($rev.summary.noop)" | Should -Be '1 1 1 0'
        (Get-Revs $dir).rev | Should -Be @('r0001')
    }

    It 'reads git commit and dirty flag from an isolated temp repo, and $null outside one' {
        $repo = Join-Path $TestDrive repo
        New-Item -ItemType Directory $repo | Out-Null
        Initialize-IsolatedGit $TestDrive
        git -C $repo init -q
        Set-Content (Join-Path $repo f.txt) 'x'
        git -C $repo add f.txt
        git -C $repo commit -q -m init
        $head = git -C $repo rev-parse HEAD
        $state = Get-GitState $repo
        $state.commit | Should -Be $head
        $state.dirty | Should -BeFalse
        Set-Content (Join-Path $repo f.txt) 'y'
        (Get-GitState $repo).dirty | Should -BeTrue
        $outside = Join-Path ([IO.Path]::GetPathRoot($TestDrive)) "ws-no-repo-$([guid]::NewGuid())"
        New-Item -ItemType Directory $outside | Out-Null
        try { Get-GitState $outside | Should -BeNullOrEmpty } finally { Remove-Item $outside }
    }

    It 'compares two sides entry by entry' {
        $rows = Compare-Rev @{ 'fake:a' = '1'; 'fake:b' = '1'; 'fake:c' = '1' } @{ 'fake:a' = '1'; 'fake:b' = '2'; 'fake:d' = '1'; 'fake:c' = $null }
        $rows | ForEach-Object { "$($_.Id) $($_.Kind) $($_.A) $($_.B)" } | Should -Be @('fake:a same 1 1', 'fake:b changed 1 2', 'fake:c removed 1 ', 'fake:d added  1')
    }
}
