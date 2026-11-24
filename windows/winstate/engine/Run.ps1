#requires -Version 7.4
# The verbs: load every boundary once, probe, ask Plan.ps1 what to do, hand the plan to Executor.ps1, freeze
# the rev. Policy decisions live in Plan.ps1, not here.
# Every Invoke-Ws<Verb> is one `ws <verb>`: ws.ps1 offers its parameters (all but -Context) as that verb's
# command line, so positional parameters start at 1 (position 0 is the verb). Each prints with Write-Host and
# returns the process exit code.

Set-StrictMode -Version Latest

# Machine state lives outside the repo; stage0 asks these two for the selection path instead of mirroring them.
function Get-StateDir { Join-Path $env:LOCALAPPDATA 'winstate' }
function Get-StatePath { param([string] $StateDir) Join-Path $StateDir 'selection.toml' }

# Loads and validates every boundary before anything probes the machine.
function Import-RunContext {
    param([Parameter(Mandatory)][string] $EngineRoot, [Parameter(Mandatory)][string] $DataDir)
    $stateDir = Get-StateDir
    $config = Read-WinstateConfig $DataDir
    $manifests = Get-ProviderRegistry -EngineRoot $EngineRoot -DataDir $DataDir -ThirdParty $config.Providers
    $catalog = Read-Catalog -DataDir $DataDir -Manifests $manifests
    $selection = Read-Selection (Get-StatePath $stateDir)
    $locks = @{}
    foreach ($m in $manifests.Values) { if ($m.LockKind -eq 'entries') { $locks[$m.Name] = Read-Lock -Path (Get-LockPath $DataDir $m.Name) -Provider $m.Name } }
    $events = @(Read-Ledger $stateDir)
    [RunContext]@{
        EngineRoot = $EngineRoot
        DataDir    = $DataDir
        StateDir   = $stateDir
        RunId      = "$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))-$([guid]::NewGuid().ToString('n').Substring(0, 4))"
        RevId      = Get-NextRevId -StateDir $stateDir -Events $events
        Manifests  = $manifests
        Ignore     = $config.Ignore
        Catalog    = $catalog
        Selection  = $selection
        Resolved   = if ($selection) { Resolve-Selection -Catalog $catalog -Selection $selection }
        Locks      = $locks
        Events     = $events
    }
}

function Assert-Selection {
    param([Parameter(Mandatory)][RunContext] $Context)
    if (-not $Context.Selection) { throw "no selection at $(Get-StatePath $Context.StateDir); run ws init" }
}

function Get-SelectedEntries {
    param([Parameter(Mandatory)][RunContext] $Context)
    @($Context.Resolved.Selected.Keys | ForEach-Object { $Context.Catalog.Entries[$_] })
}

# Probes Entries and returns the plan inputs: apply mode over the selection, or upgrade mode when Candidates
# (id -> candidate LockEntry from resolve latest) is given, which also probes against the candidates.
function New-PlanInputs {
    param([Parameter(Mandatory)][RunContext] $Context, [CatalogEntry[]] $Entries = (Get-SelectedEntries $Context), [hashtable] $Candidates, [bool] $CatchUp = $true)
    [PlanInputs]@{
        Mode        = if ($null -ne $Candidates) { 'upgrade' } else { 'apply' }
        Catalog     = $Context.Catalog
        Resolved    = $Context.Resolved
        Locks       = $Context.Locks
        Observed    = Invoke-ProviderVerb -Context $Context -Verb probe -Entries $Entries -LockFor $Candidates
        Manifests   = $Context.Manifests
        Candidates  = $Candidates ?? @{}
        LastResult  = Get-LastResult $Context.Events
        CatchUp     = $CatchUp
    }
}

function Get-InputsDigest {
    param([Parameter(Mandatory)][RunContext] $Context)
    $digests = @{}
    foreach ($e in $Context.Catalog.Entries.Values) { $digests[$e.Id] = "$($e.RequestDigest) $($e.Policy) $($e.Group)" }
    $locks = [ordered]@{}
    foreach ($p in $Context.Locks.Keys) {
        $path = Get-LockPath $Context.DataDir $p
        $locks[$p] = if (Test-Path -LiteralPath $path) { Get-Sha256Text ([IO.File]::ReadAllText($path)) }
    }
    [ordered]@{
        catalog_sha256   = Get-Sha256Text (ConvertTo-CanonicalJson $digests -Compress)
        selection_sha256 = Get-Sha256Text (ConvertTo-CanonicalJson @{ selected = @($Context.Resolved.Selected.Keys) } -Compress)
        locks            = $locks
    }
}

# Freezes the rev for a run that executed steps and prints the summary. Returns the exit code: 1 when a step
# failed or was blocked; a skipped step carries the provider's reason and is not a failure.
function Complete-Run {
    param([RunContext] $Context, [string] $Command, [StepResult[]] $Results, [hashtable] $Observed, [System.Collections.IDictionary] $LockBefore)
    $after = @{}
    foreach ($id in $Observed.Keys) { $after[$id] = if ($Observed[$id].State -eq 'installed') { $Observed[$id].Version } }
    foreach ($r in $Results) {
        $s = $Context.Catalog.Entries[$r.Id]
        if ($r.Outcome -in $script:Succeeded) { $after[$r.Id] = if ($s.State -eq 'absent') { $null } elseif ($r.VersionAfter) { $r.VersionAfter } else { $after[$r.Id] } }
    }
    $own = Get-Ownership (Read-Ledger $Context.StateDir)
    $inputs = Get-InputsDigest $Context
    $rev = New-Rev -StateDir $Context.StateDir -RevId $Context.RevId -Command $Command -Inputs $inputs -ObservedAfter $after -Ownership $own -Results $Results -Git (Get-GitState $Context.DataDir)
    Write-Host "$($rev.rev): $(Format-RevSummary $rev.summary) ($(Get-RevPath $Context.StateDir $rev.rev))"
    if ((ConvertTo-CanonicalJson $LockBefore -Compress) -ne (ConvertTo-CanonicalJson $inputs.locks -Compress)) { Write-Host "Lock changed: commit $(Join-Path $Context.DataDir 'lock')" }
    if (@($Results | Where-Object Outcome -In 'failed', 'blocked').Count) { return 1 }
    0
}

function Invoke-PlanAndRun {
    param([RunContext] $Context, [PlanInputs] $Inputs, [string] $Command, [switch] $Yes)
    $plan = New-Plan $Inputs
    Write-Host ((Format-Plan $plan) -join "`n")
    if (-not @(Get-PlanSteps $plan).Count) { return 0 }
    if (-not $Yes -and -not ((Read-Host 'Apply? [y/N]') -in 'y', 'yes')) { Write-Host 'Aborted.'; return 1 }
    $lockBefore = (Get-InputsDigest $Context).locks
    $results = Invoke-Waves -Context $Context -Plan $plan -Observed $Inputs.Observed
    Complete-Run -Context $Context -Command $Command -Results $results -Observed $Inputs.Observed -LockBefore $lockBefore
}

function Invoke-WsInit {
    param([Parameter(Mandatory)][RunContext] $Context, [string[]] $Preset, [string[]] $Add, [string[]] $Skip)
    $path = Get-StatePath $Context.StateDir
    if ($Context.Selection) { throw "$path already exists; change it with ws select" }
    $selection = New-Selection -Catalog $Context.Catalog -Machine $env:COMPUTERNAME -Preset $Preset -Add $Add -Skip $Skip
    $resolved = Resolve-Selection -Catalog $Context.Catalog -Selection $selection
    Save-Selection -Selection $selection -Path $path
    Write-Host "Wrote $path. Selected $($resolved.Selected.Count) of $($Context.Catalog.Entries.Count) catalog entries. Next: ws plan"
    0
}

function Invoke-WsSelect {
    param([Parameter(Mandatory)][RunContext] $Context, [Parameter(Mandatory, Position = 1)][ValidateSet('add', 'skip', 'unskip')][string] $Op, [Parameter(Mandatory, Position = 2)][string] $Ref)
    Assert-Selection $Context
    $next = switch ($Op) {
        'add' { Add-SelectionRef $Context.Selection $Ref }
        'skip' { Skip-SelectionRef $Context.Selection $Ref }
        'unskip' { Remove-SelectionSkip $Context.Selection $Ref }
    }
    $resolved = Resolve-Selection -Catalog $Context.Catalog -Selection $next
    Save-Selection -Selection $next -Path (Get-StatePath $Context.StateDir)
    Write-Host "$Op $Ref. Selected $($resolved.Selected.Count) entries."
    0
}

# Pending entries: add, not now (seen, offered again never), never (skip).
function Invoke-WsOffer {
    param([Parameter(Mandatory)][RunContext] $Context, [switch] $List)
    Assert-Selection $Context
    $pending = @($Context.Resolved.Pending)
    if (-not $pending) { Write-Host 'Nothing pending.'; return 0 }
    if ($List) {
        foreach ($id in $pending) { $e = $Context.Catalog.Entries[$id]; Write-Host ('{0,-45} group {1,-16} {2}' -f $id, $e.Group, $e.Note) }
        return 0
    }
    $selection = $Context.Selection
    foreach ($id in $pending) {
        $e = $Context.Catalog.Entries[$id]
        $answer = Read-Host "$id (group $($e.Group)) $($e.Note) [a]dd / [n]ot now / ne[v]er / [q]uit"
        if ($answer -eq 'q') { break }
        $selection = switch ($answer) {
            'a' { Add-SelectionSeen (Add-SelectionRef $selection $id) @($id) }
            'v' { Add-SelectionSeen (Skip-SelectionRef $selection $id) @($id) }
            default { Add-SelectionSeen $selection @($id) }
        }
    }
    $null = Resolve-Selection -Catalog $Context.Catalog -Selection $selection
    Save-Selection -Selection $selection -Path (Get-StatePath $Context.StateDir)
    0
}

function Invoke-WsPlan {
    param([Parameter(Mandatory)][RunContext] $Context)
    Assert-Selection $Context
    Write-Host ((Format-Plan (New-Plan (New-PlanInputs $Context))) -join "`n")
    0
}

# Marks the whole selection seen once the plan has printed, whether or not it ran.
function Invoke-WsApply {
    param([Parameter(Mandatory)][RunContext] $Context, [switch] $Yes, [switch] $NoCatchUp)
    Assert-Selection $Context
    $inputs = New-PlanInputs -Context $Context -CatchUp (-not $NoCatchUp)
    $code = Invoke-PlanAndRun -Context $Context -Inputs $inputs -Command "ws apply$(if ($NoCatchUp) { ' -NoCatchUp' })" -Yes:$Yes
    Save-Selection -Selection (Add-SelectionSeen $Context.Selection @($Context.Resolved.Selected.Keys)) -Path (Get-StatePath $Context.StateDir)
    $code
}

function Invoke-WsUpgrade {
    param([Parameter(Mandatory)][RunContext] $Context, [Parameter(Position = 1, ValueFromRemainingArguments)][ValidatePattern('^[a-z][a-z0-9-]*:.+$')][string[]] $Ids = @(), [switch] $All, [switch] $Yes)
    Assert-Selection $Context
    if ($All.IsPresent -eq [bool]$Ids.Count) { throw 'ws upgrade takes entry ids or -All, not both and not neither' }
    $targets = if ($All) {
        Get-SelectedEntries $Context | Where-Object { -not (Get-UpgradeIneligibleReason $_ $Context.Manifests[$_.Provider]) }
    }
    else {
        foreach ($id in $Ids) {
            if (-not $Context.Resolved.Selected.Contains($id)) { throw "$id is not selected on this machine" }
            $e = $Context.Catalog.Entries[$id]
            $why = Get-UpgradeIneligibleReason $e $Context.Manifests[$e.Provider]
            if ($why) { throw "$id $why" }
            $e
        }
    }
    $targets = @($targets)
    $resolved = Invoke-ProviderVerb -Context $Context -Verb resolve -Mode latest -Entries $targets
    $candidates = @{}
    foreach ($e in $targets) {
        $c = $resolved[$e.Id].Lock
        if (-not $c) { Write-Host "  resolve failed for $($e.Id): $($resolved[$e.Id].Error)" }
        $candidates[$e.Id] = $c
    }
    $inputs = New-PlanInputs -Context $Context -Entries @($targets | Where-Object { $candidates[$_.Id] }) -Candidates $candidates
    Invoke-PlanAndRun -Context $Context -Inputs $inputs -Command "ws upgrade $(if ($All) { '-All' } else { $Ids -join ' ' })" -Yes:$Yes
}

function Get-UnmanagedRows {
    param([Parameter(Mandatory)][RunContext] $Context)
    foreach ($m in $Context.Manifests.Values | Sort-Object Name) {
        if ('list' -notin $m.Verbs) { continue }
        $ctx = New-ProviderContext -Provider $m.Name -DataDir $Context.DataDir -StateDir $Context.StateDir -Elevated $false
        $reply = Invoke-ProviderCalls -Context $Context -Calls @(New-ProviderCall -Manifest $m -Verb list -Context $ctx)
        $globs = @($Context.Ignore[$m.Name])
        foreach ($item in $reply.Results['*']) {
            $id = "$($m.Name):$($item.NativeId)"
            if ($Context.Catalog.Entries.Contains($id)) { continue }
            if (@($globs | Where-Object { $_ -and $item.NativeId -like $_ }).Count) { continue }
            [StatusRow]@{ Id = $id; Kind = 'unmanaged'; Version = $item.Version; Why = 'installed, not in the catalog' }
        }
    }
}

# Exit 2 when apply has work or entries are pending.
function Invoke-WsStatus {
    param([Parameter(Mandatory)][RunContext] $Context)
    Assert-Selection $Context
    $plan = New-Plan (New-PlanInputs $Context)
    $rows = @($plan.Rows)
    $rows += foreach ($id in $Context.Resolved.Pending) { [StatusRow]@{ Id = $id; Kind = 'pending'; Why = 'new in the catalog; ws offer' } }
    $rows += @(Get-UnmanagedRows $Context)
    foreach ($r in $rows) { Write-Host ('{0,-10} {1,-45} {2,-16} {3,-16} {4}' -f $r.Kind, $r.Id, $r.Version, $r.LockVersion, $r.Why) }
    foreach ($x in $plan.Notices) { Write-Host "Notice: $x" }
    if (@(Get-PlanSteps $plan).Count -or $Context.Resolved.Pending.Count) { return 2 }
    0
}

function Invoke-WsHistory {
    param([Parameter(Mandatory)][RunContext] $Context)
    foreach ($rev in Get-Revs $Context.StateDir) { Write-Host "$($rev.rev) $($rev.ts) $($rev.command): $(Format-RevSummary $rev.summary)" }
    0
}

# `ws diff <rev> <rev|live>`; live is a fresh probe of the catalog entries the rev or the selection names.
function Invoke-WsDiff {
    param([Parameter(Mandatory)][RunContext] $Context, [Parameter(Mandatory, Position = 1)][string] $From, [Parameter(Mandatory, Position = 2)][string] $To)
    $side = {
        param($name)
        $map = @{}
        if ($name -ne 'live') {
            $rev = Read-Rev $Context.StateDir $name
            foreach ($id in $rev.observed_after.Keys) { $map[$id] = $rev.observed_after[$id].version }
            return $map
        }
        $ids = @($Context.Resolved ? $Context.Resolved.Selected.Keys : @())
        if ($From -ne 'live') { $ids += @((Read-Rev $Context.StateDir $From).observed_after.Keys) }
        $entries = @(Get-SortedUnique $ids | Where-Object { $Context.Catalog.Entries.Contains($_) } | ForEach-Object { $Context.Catalog.Entries[$_] })
        $observed = Invoke-ProviderVerb -Context $Context -Verb probe -Entries $entries
        foreach ($id in $observed.Keys) { $map[$id] = if ($observed[$id].State -eq 'installed') { $observed[$id].Version } }
        $map
    }
    $rows = @(Compare-Rev (& $side $From) (& $side $To) | Where-Object Kind -NE 'same')
    if (-not $rows) { Write-Host 'No differences.' }
    foreach ($r in $rows) { Write-Host ('{0,-8} {1,-45} {2} -> {3}' -f $r.Kind, $r.Id, $r.A, $r.B) }
    0
}
