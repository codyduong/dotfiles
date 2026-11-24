#requires -Version 7.4
# Owns the lock envelope, the request digest and the staleness rule (canonical JSON lives in Json.ps1).
# The engine is the only writer of lock/<provider>.lock.json; providers return lock entries, never files.
# One file per provider, tracked in git, covering the union of every machine's accepted versions.

Set-StrictMode -Version Latest

$script:LockVersion = 1

function Get-LockPath { param([string] $DataDir, [string] $Provider) Join-Path $DataDir "lock/$Provider.lock.json" }

# The single definition of "the request changed": sha256 of canonical {native, state}.
function Get-RequestDigest {
    param([Parameter(Mandatory)][System.Collections.IDictionary] $Native, [Parameter(Mandatory)][string] $State)
    Get-Sha256Text (ConvertTo-CanonicalJson @{ native = $Native; state = $State } -Compress)
}

function ConvertTo-LockEntry {
    param([Parameter(Mandatory)][System.Collections.IDictionary] $Data)
    [LockEntry]@{
        RequestDigest = $Data['request_digest']
        Resolution    = $Data['resolution']
        Version       = $Data['version']
        ResolvedOn    = $Data['resolved_on']
        Resolved      = $Data['resolved']
    }
}

# The wire shape (protocol LockEntry). request_digest and resolved_on exist only in the lock file.
function ConvertFrom-LockEntry {
    param([Parameter(Mandatory)][LockEntry] $Entry)
    [ordered]@{
        resolution = $Entry.Resolution
        version    = $Entry.Version ? $Entry.Version : $null
        resolved   = $Entry.Resolved
    }
}

# Missing file is an empty lock (first run). A newer lock_version is refused.
function Read-Lock {
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Provider)
    $lock = [Lock]@{ Provider = $Provider }
    if (-not (Test-Path -LiteralPath $Path)) { return $lock }
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -DateKind String
    if ($data['lock_version'] -gt $script:LockVersion) {
        throw "$Path has lock_version $($data['lock_version']); this engine reads up to $script:LockVersion. Upgrade the engine."
    }
    if ($data['provider'] -ne $Provider) { throw "$Path is the lock for '$($data['provider'])', expected '$Provider'" }
    foreach ($id in $data['entries'].Keys) {
        $lock.Entries[$id] = ConvertTo-LockEntry $data['entries'][$id]
    }
    $lock
}

function Write-Lock {
    param([Parameter(Mandatory)][Lock] $Lock, [Parameter(Mandatory)][string] $Path)
    $entries = @{}
    foreach ($id in $Lock.Entries.Keys) {
        $e = $Lock.Entries[$id]
        $entries[$id] = (ConvertFrom-LockEntry $e) + @{ request_digest = $e.RequestDigest; resolved_on = $e.ResolvedOn }
    }
    Write-TextFile -Path $Path -Text ((ConvertTo-CanonicalJson @{ lock_version = $script:LockVersion; provider = $Lock.Provider; entries = $entries }) + "`n")
}

# Locks is provider -> Lock; $null when the provider keeps no lock or has no entry for this id.
function Get-LockEntryFor {
    param([Parameter(Mandatory)][hashtable] $Locks, [Parameter(Mandatory)][CatalogEntry] $Entry)
    if ($Locks.ContainsKey($Entry.Provider)) { $Locks[$Entry.Provider].Entries[$Entry.Id] }
}

# Missing: no entry. Stale: digest differs from the catalog entry's. Fresh otherwise.
function Get-LockFreshness {
    param([Parameter(Mandatory)][Lock] $Lock, [Parameter(Mandatory)][CatalogEntry] $Entry)
    $e = $Lock.Entries[$Entry.Id]
    if ($null -eq $e) { return 'Missing' }
    if ($e.RequestDigest -ne $Entry.RequestDigest) { return 'Stale' }
    'Fresh'
}

# Equal on the wire (resolution, version, resolved), so re-resolving an unchanged entry rewrites nothing.
# The engine-stamped request_digest and resolved_on do not count; callers check freshness first.
function Test-LockEntrySame {
    param([LockEntry] $A, [LockEntry] $B)
    if ($null -eq $A -or $null -eq $B) { return $false }
    (ConvertTo-CanonicalJson (ConvertFrom-LockEntry $A) -Compress) -ceq (ConvertTo-CanonicalJson (ConvertFrom-LockEntry $B) -Compress)
}
