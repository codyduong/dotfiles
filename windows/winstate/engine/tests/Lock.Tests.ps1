using module ../winstate.psm1
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    function New-Entry([string] $Version, [string] $Digest = 'sha256:d1', [string] $On = '2026-11-19') {
        [LockEntry]@{
            RequestDigest = $Digest; Resolution = 'pinned'; Version = $Version; ResolvedOn = $On
            Resolved = [ordered]@{ source = 'winget'; installers = @([ordered]@{ url = 'https://x/y.exe'; sha256 = 'ab'; meta = @{ deep = @{ deeper = 'kept' } } }); published = '2026-11-19T14:02:11Z' }
        }
    }
}

Describe 'Write-Lock / Read-Lock' {
    BeforeEach { $script:Dir = Join-Path $TestDrive ([guid]::NewGuid()) }

    It 'writes sorted keys, two-space indent, LF and a trailing newline, keeping deep resolved data' {
        $lock = [Lock]@{ Provider = 'winget' }
        $lock.Entries['winget:Git.Git'] = New-Entry '2.53.0.3'
        $path = Join-Path $script:Dir 'winget.lock.json'
        Write-Lock -Lock $lock -Path $path
        $expected = @'
{
  "entries": {
    "winget:Git.Git": {
      "request_digest": "sha256:d1",
      "resolution": "pinned",
      "resolved": {
        "installers": [
          {
            "meta": {
              "deep": {
                "deeper": "kept"
              }
            },
            "sha256": "ab",
            "url": "https://x/y.exe"
          }
        ],
        "published": "2026-11-19T14:02:11Z",
        "source": "winget"
      },
      "resolved_on": "2026-11-19",
      "version": "2.53.0.3"
    }
  },
  "lock_version": 1,
  "provider": "winget"
}

'@ -replace "`r`n", "`n"
        [IO.File]::ReadAllText($path) | Should -BeExactly $expected
    }

    It 'round-trips byte for byte, so a no-op rewrite leaves git clean' {
        $lock = [Lock]@{ Provider = 'mise' }
        $lock.Entries['mise:node'] = New-Entry '24.14.1'
        $lock.Entries['mise:cargo:cocogitto'] = [LockEntry]@{ RequestDigest = 'sha256:d2'; Resolution = 'accepted'; Version = '7.0.0'; ResolvedOn = '2026-11-18'; Resolved = @{} }
        $path = Join-Path $script:Dir 'mise.lock.json'
        Write-Lock -Lock $lock -Path $path
        $before = [IO.File]::ReadAllBytes($path)
        Write-Lock -Lock (Read-Lock -Path $path -Provider mise) -Path $path
        [IO.File]::ReadAllBytes($path) | Should -Be $before
        (Read-Lock -Path $path -Provider mise).Entries['mise:node'].Resolved.published | Should -BeOfType [string]
    }

    It 'reads a missing file as an empty lock' {
        $lock = Read-Lock -Path (Join-Path $script:Dir 'none.lock.json') -Provider winget
        $lock.Provider | Should -Be 'winget'
        $lock.Entries.Count | Should -Be 0
    }

    It 'refuses a lock written by a newer engine and a lock for another provider' {
        New-Item -ItemType Directory $script:Dir | Out-Null
        $path = Join-Path $script:Dir 'x.lock.json'
        '{"lock_version":2,"provider":"winget","entries":{}}' | Set-Content $path
        { Read-Lock -Path $path -Provider winget } | Should -Throw '*lock_version 2; this engine reads up to 1*'
        '{"lock_version":1,"provider":"mise","entries":{}}' | Set-Content $path
        { Read-Lock -Path $path -Provider winget } | Should -Throw "*is the lock for 'mise', expected 'winget'*"
    }
}

Describe 'lock rules' {
    BeforeAll { $script:Catalog = Get-FixtureCatalog }

    It 'classifies freshness by request digest' {
        $git = $script:Catalog.Entries['winget:Git.Git']
        $lock = [Lock]@{ Provider = 'winget' }
        Get-LockFreshness -Lock $lock -Entry $git | Should -Be 'Missing'
        $lock.Entries['winget:Git.Git'] = New-Entry '2.53.0.3' -Digest 'sha256:old'
        Get-LockFreshness -Lock $lock -Entry $git | Should -Be 'Stale'
        $lock.Entries['winget:Git.Git'] = New-Entry '2.53.0.3' -Digest $git.RequestDigest
        Get-LockFreshness -Lock $lock -Entry $git | Should -Be 'Fresh'
    }

    It 'compares the wire shape: entries that differ only in resolved_on or request_digest are the same' {
        Test-LockEntrySame (New-Entry '1' -On '2026-01-01') (New-Entry '1' -On '2026-11-19') | Should -BeTrue
        Test-LockEntrySame (New-Entry '1' -Digest 'sha256:a') (New-Entry '1' -Digest $null) | Should -BeTrue
        Test-LockEntrySame (New-Entry '1') (New-Entry '2') | Should -BeFalse
        Test-LockEntrySame $null (New-Entry '1') | Should -BeFalse
    }
}
