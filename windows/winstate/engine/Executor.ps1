#requires -Version 7.4
# Runs a Plan: builds provider calls, runs them unelevated or in one elevated batch, records the ledger and
# writes lock entries. What to do is decided in Plan.ps1; this file only carries it out.

Set-StrictMode -Version Latest

<#
  One New-ProviderCall per provider for the given entries. Each entry's `lock` is its current lock entry unless
  LockFor supplies one (upgrade probes against the resolved candidates). Steps maps id -> Step for apply.
#>
function New-ProviderCalls {
    param(
        [Parameter(Mandatory)][RunContext] $Context,
        [Parameter(Mandatory)][string] $Verb,
        [CatalogEntry[]] $Entries = @(),
        [hashtable] $Steps = @{},
        [hashtable] $LockFor,
        [string] $Mode,
        [switch] $Elevated
    )
    foreach ($group in $Entries | Group-Object Provider | Sort-Object Name) {
        $requests = foreach ($e in $group.Group) {
            $lock = if ($null -ne $LockFor) { $LockFor[$e.Id] } else { Get-LockEntryFor $Context.Locks $e }
            $s = $Steps[$e.Id]
            New-EntryRequest -Entry $e -Lock $lock -Action ($s ? $s.Action : $null) -TargetVersion ($s ? $s.TargetVersion : $null)
        }
        $ctx = New-ProviderContext -Provider $group.Name -DataDir $Context.DataDir -StateDir $Context.StateDir -Elevated $Elevated.IsPresent
        New-ProviderCall -Manifest $Context.Manifests[$group.Name] -Verb $Verb -Context $ctx -Entries @($requests) -Mode $Mode
    }
}

<#
  The one batch runner. Unelevated: one process per call, in order. Elevated: every call in one RunAs batch,
  which first replays EnvDeltas. When EnvDeltas is given, each reply's env delta is applied to this process
  before the next call spawns and appended to EnvDeltas. Returns one reply per call, in call order.
#>
function Invoke-ProviderCalls {
    param(
        [Parameter(Mandatory)][RunContext] $Context,
        [object[]] $Calls = @(),
        [switch] $Elevated,
        [System.Collections.Generic.List[System.Collections.IDictionary]] $EnvDeltas
    )
    if (-not $Calls.Count) { return }
    if ($Elevated) { $outcomes = @(Invoke-ElevatedBatch -RunDir (Join-Path $Context.StateDir "runs/$($Context.RunId)") -DataDir $Context.DataDir -Calls $Calls -EnvDeltas @($EnvDeltas)) }
    for ($i = 0; $i -lt $Calls.Count; $i++) {
        $c = $Calls[$i]
        $outcome = if ($Elevated) { $outcomes[$i] } else { Invoke-ProviderProcess -Manifest $c.Manifest -Request $c.Request -TimeoutSeconds $c.TimeoutSeconds }
        $reply = ConvertFrom-ProviderOutcome -Verb $c.Request.verb -Ids $c.Ids -Outcome $outcome
        Write-ProviderNoise $c.Manifest.Name $reply
        if ($null -ne $EnvDeltas -and $reply.Env.Count) {
            Add-ProcessEnvDelta $reply.Env
            $EnvDeltas.Add($reply.Env)
        }
        $reply
    }
}

# A read-only verb (probe, resolve) for the given entries, unelevated. Returns id -> result.
function Invoke-ProviderVerb {
    param([Parameter(Mandatory)][RunContext] $Context, [Parameter(Mandatory)][string] $Verb, [CatalogEntry[]] $Entries = @(), [hashtable] $LockFor, [string] $Mode)
    $results = @{}
    foreach ($reply in Invoke-ProviderCalls -Context $Context -Calls @(New-ProviderCalls -Context $Context -Verb $Verb -Entries $Entries -LockFor $LockFor -Mode $Mode)) {
        foreach ($id in $reply.Results.Keys) { $results[$id] = $reply.Results[$id] }
    }
    $results
}

# The engine stamps the request digest and the date; a provider returns neither.
function Save-LockEntry {
    param([RunContext] $Context, [CatalogEntry] $Entry, [LockEntry] $Lock)
    $Lock.RequestDigest = $Entry.RequestDigest
    $Lock.ResolvedOn = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
    $Context.Locks[$Entry.Provider].Entries[$Entry.Id] = $Lock
    Write-Lock -Lock $Context.Locks[$Entry.Provider] -Path (Get-LockPath $Context.DataDir $Entry.Provider)
}

<#
  Per wave: a step whose dependency did not succeed is blocked; unelevated apply steps run first; elevated
  steps, plus `auto` steps that answered needs-elevation, run in one elevated batch; a step's lock entry is
  written after it succeeded; then PATH is rebuilt from the registry and the run's env deltas are replayed
  before the next wave spawns anything. A failure blocks only its dependants. Returns the StepResults.
#>
function Invoke-Waves {
    param([Parameter(Mandatory)][RunContext] $Context, [Parameter(Mandatory)][Plan] $Plan, [Parameter(Mandatory)][hashtable] $Observed)
    $results = New-IdDictionary
    $envDeltas = [System.Collections.Generic.List[System.Collections.IDictionary]]::new()
    $catalog = $Context.Catalog

    $ledger = {
        param([Step] $s, [hashtable] $record)
        $o = $Observed[$s.Id]
        $record += @{ rev = $Context.RevId; ts = Get-UtcStamp; entry = $s.Id; action = $s.Action; before = if ($o) { @{ state = $o.State; version = $o.Version ? $o.Version : $null } } else { @{ state = 'unknown' } } }
        Add-LedgerEvent $Context.StateDir $record
    }
    $finish = {
        param([Step] $s, [StepResult] $r)
        if ($r.Outcome -eq 'needs-elevation') { $r = [StepResult]@{ Id = $s.Id; Outcome = 'failed'; Reason = 'provider needs elevation; set elevate = "auto" or "always" on the entry' } }
        $results[$s.Id] = $r
        & $ledger $s @{ event = 'result'; outcome = $r.Outcome; after = @{ version = $r.VersionAfter ? $r.VersionAfter : $null }; reason = $r.Reason; reboot_required = $r.RebootRequired }
        Write-Host ('  {0,-9} {1,-40} {2} {3}' -f $r.Outcome, $s.Id, $r.VersionAfter, $r.Reason)
    }

    $n = 0
    foreach ($wave in $Plan.Waves) {
        $n++
        Write-Host "Wave $n"
        $ready = [System.Collections.Generic.List[Step]]::new()
        foreach ($s in $wave.Steps) {
            $dep = $s.DependsOn | Where-Object { $results[$_].Outcome -notin $script:Succeeded } | Select-Object -First 1
            if ($dep) { & $finish $s ([StepResult]@{ Id = $s.Id; Outcome = 'blocked'; Reason = "requires $dep, which did not succeed" }) }
            else { $ready.Add($s) }
        }
        $observe = [System.Collections.Generic.List[Step]]::new()
        $retry = [System.Collections.Generic.List[Step]]::new()
        $run = {
            param([Step[]] $steps, [bool] $elevate)
            if (-not $steps) { return }
            $byId = @{}
            foreach ($s in $steps) { $byId[$s.Id] = $s }
            $calls = @(New-ProviderCalls -Context $Context -Verb apply -Entries @($steps | ForEach-Object { $catalog.Entries[$_.Id] }) -Steps $byId -Elevated:$elevate)
            $replies = @(Invoke-ProviderCalls -Context $Context -Calls $calls -Elevated:$elevate -EnvDeltas $envDeltas)
            for ($i = 0; $i -lt $calls.Count; $i++) {
                foreach ($id in $calls[$i].Ids) {
                    $s = $byId[$id]
                    $r = $replies[$i].Results[$id]
                    if (-not $elevate -and $r.Outcome -eq 'needs-elevation' -and $catalog.Entries[$id].Elevate -eq 'auto') { $retry.Add($s); continue }
                    & $finish $s $r
                    if ($results[$id].Outcome -notin $script:Succeeded) { continue }
                    if ($s.LockWrite -eq 'observe') { $observe.Add($s) }
                    elseif ($s.LockWrite -eq 'candidate' -and $r.Outcome -ne 'degraded') { Save-LockEntry $Context $catalog.Entries[$id] $s.Candidate }
                }
            }
        }

        $unelevated = @($ready | Where-Object { $_.Action -ne 'record' -and -not $_.Elevated })
        $elevated = @($ready | Where-Object { $_.Action -ne 'record' -and $_.Elevated })
        foreach ($s in $unelevated + $elevated) { & $ledger $s @{ event = 'begin' } }
        & $run $unelevated $false
        & $run (@($retry) + $elevated) $true

        foreach ($s in @($ready | Where-Object Action -EQ 'record')) {
            & $ledger $s @{ event = 'begin' }
            if ($s.LockWrite -eq 'observe') { $observe.Add($s); continue }
            Save-LockEntry $Context $catalog.Entries[$s.Id] $s.Candidate
            & $finish $s ([StepResult]@{ Id = $s.Id; Outcome = 'done'; VersionAfter = $s.Candidate.Version })
        }
        if ($observe.Count) {
            $locks = Invoke-ProviderVerb -Context $Context -Verb resolve -Mode observe -Entries @($observe | ForEach-Object { $catalog.Entries[$_.Id] })
            foreach ($s in $observe) {
                $r = $locks[$s.Id]
                if ($r.Lock) { Save-LockEntry $Context $catalog.Entries[$s.Id] $r.Lock }
                if ($s.Action -eq 'record') {
                    & $finish $s $(if ($r.Lock) { [StepResult]@{ Id = $s.Id; Outcome = 'done'; VersionAfter = $r.Lock.Version } } else { [StepResult]@{ Id = $s.Id; Outcome = 'failed'; Reason = $r.Error } })
                }
                elseif (-not $r.Lock) { Write-Host "  lock not recorded for $($s.Id): $($r.Error)" }
            }
        }

        Update-ProcessEnv -Deltas @($envDeltas)
    }
    @($results.Values)
}
