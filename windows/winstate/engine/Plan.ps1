#requires -Version 7.4
# The decision core. Pure: (catalog, selection, locks, probe results) -> Plan. No file, process or network
# access. Status classification, action choice, dependency ordering and waves live here and nowhere else.

Set-StrictMode -Version Latest

function New-Decision {
    param([string] $Kind, [string] $Why, [Step] $Step)
    @{ Kind = $Kind; Why = $Why; Step = $Step; Notices = @(); Skipped = $false }
}

function Test-StepElevated {
    param([Parameter(Mandatory)][CatalogEntry] $Entry, [Parameter(Mandatory)][ProviderManifest] $Manifest)
    $Entry.Elevate -eq 'always' -or $Manifest.Elevation -eq 'required'
}

# Why `ws upgrade` cannot move this entry's lock, or $null when it can.
function Get-UpgradeIneligibleReason {
    param([Parameter(Mandatory)][CatalogEntry] $Entry, [Parameter(Mandatory)][ProviderManifest] $Manifest)
    if ($Entry.Policy -eq 'self-updating') { return 'is self-updating; winstate only observes it' }
    if ($Entry.State -ne 'present' -or $Manifest.LockKind -ne 'entries') { return 'has nothing to upgrade' }
}

<#
  apply mode, state = present:
    unknown probe                     -> unknown, no step (dependants are blocked)
    missing                           -> missing, install @ lock version when policy locked, lock fresh and the
                                         provider can pin; newest otherwise (a version on a missing probe means
                                         installed but not yet declared: the step declares it). A missing or
                                         stale lock entry is recorded after the install (resolve observe).
    installed, lock missing or stale  -> ok, record step (resolve observe)
    installed, self-updating          -> ok when the provider says equal, else drift; never a step
    installed, latest                 -> ok, or outdated when an update is available; no step
    installed, locked, behind         -> behind, upgrade @ lock version (skipped with CatchUp off)
    installed, locked, ahead          -> drift (degraded when the last run degraded it); never downgraded
    installed, locked, equal          -> ok, or outdated when an update is available
  state = absent: installed -> present, remove step; missing -> ok. Absent entries are never locked.
  apply never moves a fresh lock entry.
#>
function Get-ApplyDecision {
    param([Parameter(Mandatory)][CatalogEntry] $Entry, [Parameter(Mandatory)][PlanInputs] $Inputs)
    $m = $Inputs.Manifests[$Entry.Provider]
    $o = $Inputs.Observed[$Entry.Id]
    $locked = $m.LockKind -eq 'entries' -and $Entry.State -eq 'present'
    $lockEntry = if ($locked) { Get-LockEntryFor $Inputs.Locks $Entry }
    $freshness = if ($locked) { Get-LockFreshness -Lock $Inputs.Locks[$Entry.Provider] -Entry $Entry } else { 'Fresh' }
    $elevated = Test-StepElevated $Entry $m
    $step = { param($action, $target, $why, $lockWrite = 'none') [Step]@{ Id = $Entry.Id; Provider = $Entry.Provider; Action = $action; TargetVersion = $target; Elevated = $elevated; Why = $why; LockWrite = $lockWrite } }

    if ($o.State -eq 'unknown') { return New-Decision unknown "probe could not tell: $($o.Detail)" }
    if ($Entry.State -eq 'absent') {
        if ($o.State -eq 'installed') { return New-Decision present 'declared absent' (& $step remove $null 'declared absent') }
        return New-Decision ok 'absent'
    }
    if ($o.State -eq 'missing') {
        $lockWrite = if ($locked -and $freshness -ne 'Fresh') { 'observe' } else { 'none' }
        if ($locked -and $freshness -eq 'Fresh' -and $Entry.Policy -eq 'locked') {
            if ($m.Pin) { return New-Decision missing "install $($lockEntry.Version) (lock)" (& $step install $lockEntry.Version "install $($lockEntry.Version) (lock)") }
            $d = New-Decision missing 'install newest (provider cannot pin)' (& $step install $null 'install newest (provider cannot pin)')
            $d.Notices = @("$($Entry.Id): provider '$($m.Name)' cannot pin; installs newest instead of lock $($lockEntry.Version)")
            return $d
        }
        # A missing probe with a version: the provider sees it installed but not managed yet (an undeclared mise tool).
        $install = if ($o.Version) { "declare installed $($o.Version)" } else { 'install newest' }
        $why = switch ($freshness) {
            'Missing' { "$install, record lock" }
            'Stale' { "$install, re-record lock (catalog entry changed)" }
            default { $install }
        }
        return New-Decision missing $why (& $step install $null $why $lockWrite)
    }
    if ($locked -and $freshness -ne 'Fresh') {
        $why = "record installed $($o.Version) (lock entry $($freshness.ToLowerInvariant()))"
        return New-Decision ok $why (& $step record $null $why 'observe')
    }
    if (-not $locked) { return New-Decision ok '' }
    switch ($Entry.Policy) {
        'self-updating' {
            if ($o.Relation -in 'equal', 'n/a', $null) { return New-Decision ok 'self-updating' }
            return New-Decision drift "self-updating; lock observed $($lockEntry.Version)"
        }
        'latest' {
            if ($o.UpdateAvailable) { return New-Decision outdated 'newer version available (ws upgrade)' }
            return New-Decision ok ''
        }
    }
    switch ($o.Relation) {
        'behind' {
            if (-not $Inputs.CatchUp) { return New-Decision behind "behind lock $($lockEntry.Version) (catch-up off)" }
            return New-Decision behind "upgrade to lock $($lockEntry.Version)" (& $step upgrade $lockEntry.Version "upgrade to lock $($lockEntry.Version)")
        }
        'ahead' {
            $last = $Inputs.LastResult[$Entry.Id]
            $kind = if ($last -and $last.outcome -eq 'degraded') { 'degraded' } else { 'drift' }
            return New-Decision $kind "ahead of lock $($lockEntry.Version); never downgraded"
        }
    }
    if ($o.UpdateAvailable) { return New-Decision outdated 'newer version available (ws upgrade)' }
    New-Decision ok ''
}

<#
  upgrade mode, per target (Observed was probed against the candidate from resolve latest):
    no candidate        -> unknown (resolve failed), no step
    unknown probe       -> unknown
    missing             -> missing, install @ candidate, write candidate on success
    behind candidate    -> outdated, upgrade @ candidate, write candidate on success
    ahead of candidate  -> drift, never downgraded
    equal               -> ok; a record step writes the candidate only when it differs from the lock entry
#>
function Get-UpgradeDecision {
    param([Parameter(Mandatory)][CatalogEntry] $Entry, [Parameter(Mandatory)][PlanInputs] $Inputs)
    $m = $Inputs.Manifests[$Entry.Provider]
    $c = $Inputs.Candidates[$Entry.Id]
    $o = $Inputs.Observed[$Entry.Id]
    $elevated = Test-StepElevated $Entry $m
    $step = { param($action, $why) [Step]@{ Id = $Entry.Id; Provider = $Entry.Provider; Action = $action; TargetVersion = $c.Version; Elevated = $elevated; Why = $why; LockWrite = 'candidate'; Candidate = $c } }

    if ($null -eq $c) { return New-Decision unknown 'resolve failed; lock unchanged' }
    if ($o.State -eq 'unknown') { return New-Decision unknown "probe could not tell: $($o.Detail)" }
    if ($o.State -eq 'missing') { return New-Decision missing "install $($c.Version)" (& $step install "install $($c.Version)") }
    switch ($o.Relation) {
        'behind' { return New-Decision outdated "$($o.Version) -> $($c.Version)" (& $step upgrade "$($o.Version) -> $($c.Version)") }
        'ahead' { return New-Decision drift "ahead of newest $($c.Version); never downgraded" }
    }
    $current = Get-LockEntryFor $Inputs.Locks $Entry
    if ((Get-LockFreshness -Lock $Inputs.Locks[$Entry.Provider] -Entry $Entry) -eq 'Fresh' -and (Test-LockEntrySame $current $c)) { return New-Decision ok 'at newest; lock unchanged' }
    $from = if ($current) { $current.Version } else { 'none' }
    New-Decision ok "lock $from -> $($c.Version)" (& $step record "lock $from -> $($c.Version)")
}

<#
  Pure. Decide every entry in scope (the selection in apply mode, the candidates in upgrade mode), then order:
  an edge is an entry's `requires` (which includes its provider's requires.entries). In apply mode, a step the last
  run skipped with the same action is not planned again while the entry's observed state and version are what that
  run saw; a notice says so. A dependant of an unknown, skipped or
  blocked entry gets no step. Wave k holds steps whose dependencies with steps all sit in earlier waves; within a wave
  steps are sorted by provider then id, so plans diff cleanly run to run.
#>
function New-Plan {
    param([Parameter(Mandatory)][PlanInputs] $Inputs)
    $scope = if ($Inputs.Mode -eq 'upgrade') { @(Get-SortedUnique @($Inputs.Candidates.Keys)) } else { @($Inputs.Resolved.Selected.Keys) }
    $decisions = New-IdDictionary
    foreach ($id in $scope) {
        $entry = $Inputs.Catalog.Entries[$id]
        $d = if ($Inputs.Mode -eq 'upgrade') { Get-UpgradeDecision $entry $Inputs } else { Get-ApplyDecision $entry $Inputs }
        # A provider skips what does not apply here (a NonRemovable appx); asking again changes nothing until the
        # entry no longer looks the way it did when it was skipped.
        $last = $Inputs.LastResult[$entry.Id]
        $now = $Inputs.Observed[$entry.Id]
        $unchanged = $last -and $last['before'] -and $now -and $last.before.state -eq $now.State -and "$($last.before['version'])" -ceq "$($now.Version)"
        if ($Inputs.Mode -eq 'apply' -and $d.Step -and $unchanged -and $last.outcome -eq 'skipped' -and $last.action -eq $d.Step.Action) {
            $d.Notices += "$($entry.Id): not planned to $($last.action) again; the last run skipped it: $($last['reason'])"
            $d.Step = $null
            $d.Skipped = $true
        }
        $decisions[$entry.Id] = $d
    }

    $wave = @{}
    $blocked = @{}
    $visit = {
        param($id)
        if ($wave.ContainsKey($id)) {
            if ($wave[$id] -eq -1) { throw "requires cycle through $id (the catalog should have rejected it)" }
            return
        }
        $wave[$id] = -1
        $entry = $Inputs.Catalog.Entries[$id]
        $d = $decisions[$id]
        $deps = @($entry.Requires | Where-Object { $decisions.Contains($_) })
        $w = 0
        # $blocked maps a blocked id to its root cause: the first unknown or skipped entry up the requires chain.
        $via = $null
        $dependsOn = foreach ($dep in $deps) {
            & $visit $dep
            if (-not $via -and ($blocked.ContainsKey($dep) -or $decisions[$dep].Kind -eq 'unknown' -or $decisions[$dep].Skipped)) {
                $via = $dep
                $blocked[$id] = if ($blocked.ContainsKey($dep)) { $blocked[$dep] } else { $dep }
            }
            $depStep = $decisions[$dep].Step
            if ($depStep -and $depStep.Action -ne 'record' -and -not $blocked.ContainsKey($dep)) { $w = [Math]::Max($w, $wave[$dep] + 1); $depStep.Id }
        }
        if ($via -and $d.Step) {
            $cause = "$($blocked[$id]) ($($decisions[$blocked[$id]].Kind))"
            $d.Why = "blocked: requires $(if ($via -eq $blocked[$id]) { $cause } else { "$via, which waits on $cause" }); would $($d.Step.Action)"
            $d.Step = $null
        }
        if ($d.Step) { $d.Step.DependsOn = @(Get-SortedUnique $dependsOn) }
        $wave[$id] = $w
    }
    foreach ($id in @($decisions.Keys)) { & $visit $id }

    $plan = [Plan]::new()
    $byWave = @{}
    foreach ($id in $decisions.Keys) {
        $d = $decisions[$id]
        $entry = $Inputs.Catalog.Entries[$id]
        $lockEntry = Get-LockEntryFor $Inputs.Locks $entry
        $o = $Inputs.Observed[$id]
        $plan.Rows += [StatusRow]@{ Id = $id; Kind = $d.Kind; Version = $o ? $o.Version : $null; LockVersion = $lockEntry ? $lockEntry.Version : $null; Why = $d.Why }
        $plan.Notices += $d.Notices
        if ($blocked.ContainsKey($id)) { $plan.Notices += "${id}: $($d.Why)" }
        if ($d.Step) {
            if (-not $byWave.ContainsKey($wave[$id])) { $byWave[$wave[$id]] = [System.Collections.Generic.List[Step]]::new() }
            $byWave[$wave[$id]].Add($d.Step)
        }
    }
    $plan.Waves = @(foreach ($k in $byWave.Keys | Sort-Object) {
            [Wave]@{ Steps = @($byWave[$k] | Sort-Object Provider, @{ Expression = { $_.Id.ToLowerInvariant() } }) }
        })
    $plan
}

function Get-PlanSteps {
    param([Parameter(Mandatory)][Plan] $Plan)
    foreach ($w in $Plan.Waves) { $w.Steps }
}

# Pure. The lines `ws plan` prints: steps by wave with their reason, notices, then the lock summary.
function Format-Plan {
    param([Parameter(Mandatory)][Plan] $Plan)
    $steps = @(Get-PlanSteps $Plan)
    if (-not $steps) { 'Nothing to do.' }
    $n = 0
    foreach ($w in $Plan.Waves) {
        $n++
        "Wave $n"
        foreach ($s in $w.Steps) {
            $native = (Split-EntryId $s.Id).Native
            $target = if ($s.TargetVersion) { $s.TargetVersion } else { '' }
            $elev = if ($s.Elevated) { ' (elevated)' } else { '' }
            '  {0,-10} {1,-32} {2,-8} {3,-16} {4}{5}' -f $s.Provider, $native, $s.Action, $target, $s.Why, $elev
        }
    }
    foreach ($x in $Plan.Notices) { "Notice: $x" }
    $lockChanges = @($steps | Where-Object LockWrite -NE 'none').Count
    if ($lockChanges) { "Lock will change: $lockChanges entries." }
}
