#requires -Version 7.4
# The engine as one module. ws.ps1, the tests (`using module`) and the elevated child load the engine only
# through this file. It holds the domain model, then dot-sources every other engine file, each a set of
# functions over these types. The classes live here, not in a dot-sourced file, because only classes in the
# root module file reach a `using module` caller, and a class in one dot-sourced file cannot reliably name a
# class from another.
# Closed sets are ValidateSet'd wire strings, so an instance holding any other value cannot be built.
# Entry ids are "<provider>:<native id>" strings; the first colon splits. PowerShell's default
# string comparison and hashtables are case-insensitive, which is the equality winget ids need.
# Versions are opaque: nothing here parses or orders them. Only a provider says behind/equal/ahead.

Set-StrictMode -Version Latest

class CatalogEntry {
    [string] $Id
    [string] $Provider
    [string] $NativeId
    [string] $Group
    [ValidateSet('locked', 'latest', 'self-updating')][string] $Policy = 'locked'
    [ValidateSet('present', 'absent')][string] $State = 'present'
    [ValidateSet('never', 'auto', 'always')][string] $Elevate = 'never'
    [string[]] $Requires = @()
    [string] $Note
    [System.Collections.IDictionary] $Native
    [string] $RequestDigest
    [string] $SourceFile
}

class Preset {
    [string] $Name
    [string] $Description
    [string[]] $Extends = @()
    [string[]] $Groups = @()
}

class Catalog {
    # id -> CatalogEntry, sorted by id
    [System.Collections.Specialized.OrderedDictionary] $Entries
    # group name -> description
    [hashtable] $Groups = @{}
    # preset name -> Preset
    [hashtable] $Presets = @{}
}

class Selection {
    [string] $Machine
    [string[]] $Presets = @()
    [string[]] $Add = @()
    [string[]] $Skip = @()
    [string[]] $Seen = @()
}

class ResolvedSelection {
    # id -> reason ("group dev (preset dev)", "added", "pulled in by mise:node"); keys are the selected set
    [System.Collections.Specialized.OrderedDictionary] $Selected
    [string[]] $Pending = @()
}

class LockEntry {
    [string] $RequestDigest
    [ValidateSet('pinned', 'accepted', 'floating')][string] $Resolution
    [string] $Version
    [string] $ResolvedOn
    [System.Collections.IDictionary] $Resolved
}

class Lock {
    [string] $Provider
    # id -> LockEntry
    [hashtable] $Entries = @{}
}

class ProviderManifest {
    [string] $Name
    [ValidateSet('pwsh', 'powershell', 'exe')][string] $HostKind
    [string[]] $Command
    [string[]] $RequiresEntries = @()
    [string[]] $Verbs
    [string[]] $ApplyActions
    [bool] $Pin
    [ValidateSet('never', 'per-entry', 'required')][string] $Elevation
    [ValidateSet('entries', 'none')][string] $LockKind
    [string] $DefaultState
    [string] $DefaultElevate
    [string] $EntrySchemaJson
}

class Observed {
    [string] $Id
    [ValidateSet('installed', 'missing', 'unknown')][string] $State
    [string] $Version
    [string] $Relation
    [Nullable[bool]] $UpdateAvailable
    [string] $Detail
}

class Step {
    [string] $Id
    [string] $Provider
    # record is engine-internal: no apply call, only a lock write
    [ValidateSet('install', 'upgrade', 'remove', 'record')][string] $Action
    [string] $TargetVersion
    [bool] $Elevated
    [string[]] $DependsOn = @()
    [string] $Why
    # observe: resolve(observe) after success; candidate: write $Candidate after success
    [ValidateSet('none', 'observe', 'candidate')][string] $LockWrite = 'none'
    [LockEntry] $Candidate
}

class Wave {
    [Step[]] $Steps
}

class StatusRow {
    [string] $Id
    [ValidateSet('ok', 'missing', 'behind', 'outdated', 'drift', 'degraded', 'pending', 'unmanaged', 'unknown', 'present')][string] $Kind
    [string] $Version
    [string] $LockVersion
    [string] $Why
}

class PlanInputs {
    [ValidateSet('apply', 'upgrade')][string] $Mode = 'apply'
    [Catalog] $Catalog
    [ResolvedSelection] $Resolved
    # provider -> Lock
    [hashtable] $Locks = @{}
    # id -> Observed
    [hashtable] $Observed = @{}
    # provider -> ProviderManifest
    [hashtable] $Manifests = @{}
    # upgrade: id -> candidate LockEntry from resolve(latest); the ids are the upgrade targets
    [hashtable] $Candidates = @{}
    # id -> the entry's last ledger result event (action, outcome, reason)
    [hashtable] $LastResult = @{}
    [bool] $CatchUp = $true
}

class Plan {
    [Wave[]] $Waves = @()
    [StatusRow[]] $Rows = @()
    [string[]] $Notices = @()
}

class RunContext {
    [string] $EngineRoot
    [string] $DataDir
    [string] $StateDir
    [string] $RunId
    [string] $RevId
    [hashtable] $Manifests
    # provider -> globs hidden from unmanaged rows
    [hashtable] $Ignore
    [Catalog] $Catalog
    [Selection] $Selection
    [ResolvedSelection] $Resolved
    [hashtable] $Locks
    [object[]] $Events = @()
}

class StepResult {
    [string] $Id
    [ValidateSet('done', 'noop', 'degraded', 'skipped', 'failed', 'needs-elevation', 'blocked')][string] $Outcome
    [string] $VersionAfter
    [string] $Reason
    [bool] $RebootRequired
}

function Split-EntryId {
    param([Parameter(Mandatory)][string] $Id)
    $i = $Id.IndexOf(':')
    if ($i -lt 1 -or $i -eq $Id.Length - 1) { throw "invalid entry id '$Id': expected <provider>:<native id>" }
    [pscustomobject]@{ Provider = $Id.Substring(0, $i).ToLowerInvariant(); Native = $Id.Substring($i + 1) }
}

# Sorted (ordinal, case-insensitive) and de-duplicated case-insensitively: the one ordering for ids.
function Get-SortedUnique {
    param([string[]] $Items)
    $set = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($i in $Items) { if ($i) { [void]$set.Add($i) } }
    [string[]]@($set)
}

function New-IdDictionary {
    [System.Collections.Specialized.OrderedDictionary]::new([StringComparer]::OrdinalIgnoreCase)
}

# Step outcomes in summary order. The first three are success: dependants run and the lock is written.
$script:Outcomes = 'done', 'noop', 'degraded', 'skipped', 'failed', 'blocked'
$script:Succeeded = $script:Outcomes[0..2]

# ws.ps1 ran the dot-sourced engine with Stop; a module function does not see its caller's preference.
$ErrorActionPreference = 'Stop'

foreach ($f in 'Env', 'Json', 'Lock', 'Catalog', 'Selection', 'Plan', 'Providers', 'Elevation', 'Ledger', 'Executor', 'Run') { . (Join-Path $PSScriptRoot "$f.ps1") }
