#requires -Version 7.4
# winstate provider: script (run.ps1 + mandatory test.ps1 per entry).
# Wire contract: ../ProviderHost.ps1 (protocol v1).
# Script contract: test.ps1 is side-effect free and exits 0 when the effect holds. run.ps1 is idempotent and never prompts.
# Both run in a fresh pwsh child with $env:WINSTATE_INPUTS (JSON of the entry's inputs) and $env:WINSTATE_SCRIPT_DIR set.

. (Join-Path $PSScriptRoot '../ProviderHost.ps1')

$script:RebootRequiredExitCode = 3010

# File content hashed as UTF-8 text with LF line endings and no BOM, so a CRLF checkout hashes like an LF one.
function Get-FileSha256 {
    param([string] $Path)
    Get-Sha256Text (([IO.File]::ReadAllText($Path)) -replace "`r`n", "`n")
}

function Get-ScriptPaths {
    param($Entry, $Context)
    if ($Entry.native_id -notmatch '^[a-z0-9][a-z0-9-]*$') { throw "script name '$($Entry.native_id)' must match ^[a-z0-9][a-z0-9-]*$" }
    $dir = Join-Path $Context.data_dir "scripts/$($Entry.native_id)"
    [pscustomobject]@{ Dir = $dir; Run = Join-Path $dir 'run.ps1'; Test = Join-Path $dir 'test.ps1' }
}

function Get-ScriptVersion {
    param($Entry, $Paths)
    $runHash = Get-FileSha256 $Paths.Run
    $testHash = Get-FileSha256 $Paths.Test
    $inputs = $Entry.native['inputs'] ?? @{}
    $inputsJson = ConvertTo-CanonicalJson $inputs -Compress
    @{ Version = Get-Sha256Text "run:$runHash`ntest:$testHash`ninputs:$inputsJson"; RunSha256 = $runHash; TestSha256 = $testHash; Inputs = $inputs; InputsJson = $inputsJson }
}

function Invoke-ScriptFile {
    param([string] $Path, $Paths, [string] $InputsJson)
    $pwsh = (Get-Process -Id $PID).Path
    $env:WINSTATE_INPUTS = $InputsJson
    $env:WINSTATE_SCRIPT_DIR = $Paths.Dir
    try {
        $output = & $pwsh -NoProfile -NonInteractive -File $Path 2>&1
        $code = $LASTEXITCODE
    } finally {
        Remove-Item Env:WINSTATE_INPUTS, Env:WINSTATE_SCRIPT_DIR -ErrorAction SilentlyContinue
    }
    foreach ($line in $output) { Write-Information "$line" }
    [pscustomobject]@{ ExitCode = $code; Output = @($output | ForEach-Object { "$_" }) }
}

function Invoke-ProbeEntry {
    param($Entry, $Context)
    $paths = Get-ScriptPaths $Entry $Context
    foreach ($f in $paths.Run, $paths.Test) {
        if (-not (Test-Path -LiteralPath $f)) { throw "missing $f" }
    }
    $v = Get-ScriptVersion $Entry $paths
    $test = Invoke-ScriptFile $paths.Test $paths $v.InputsJson
    if ($test.ExitCode -ne 0) { return [ordered]@{ id = $Entry.id; state = 'missing'; detail = "test.ps1 exited $($test.ExitCode)" } }
    $relation = if (-not $Entry.lock) { 'n/a' } elseif ($Entry.lock.version -ceq $v.Version) { 'equal' } else { 'behind' }
    [ordered]@{ id = $Entry.id; state = 'installed'; version = $v.Version; relation = $relation; update_available = $null }
}

function Invoke-Probe {
    param($Request)
    Invoke-EachEntry $Request { param($e) Invoke-ProbeEntry $e $Request.context }
}

function Get-LockEntry {
    param($V)
    [ordered]@{
        resolution = 'pinned'
        version    = $V.Version
        resolved   = [ordered]@{ run_sha256 = $V.RunSha256; test_sha256 = $V.TestSha256; inputs = $V.Inputs }
    }
}

# Both modes describe the scripts on disk. `observe` additionally requires test.ps1 to pass, so an unapplied script has no observation.
function Invoke-ResolveEntry {
    param($Entry, $Request)
    $paths = Get-ScriptPaths $Entry $Request.context
    $v = Get-ScriptVersion $Entry $paths
    if ($Request.mode -eq 'observe' -and (Invoke-ScriptFile $paths.Test $paths $v.InputsJson).ExitCode -ne 0) {
        return [ordered]@{ id = $Entry.id; ok = $false; error = New-Failure 'not-found' 'test.ps1 does not pass; nothing to observe' }
    }
    [ordered]@{ id = $Entry.id; ok = $true; lock = Get-LockEntry $v }
}

function Invoke-Resolve {
    param($Request)
    Invoke-EachEntry $Request { param($e) Invoke-ResolveEntry $e $Request }
}

function Invoke-ApplyEntry {
    param($Entry, $Context)
    $paths = Get-ScriptPaths $Entry $Context
    $v = Get-ScriptVersion $Entry $paths
    $before = Invoke-ScriptFile $paths.Test $paths $v.InputsJson
    if ($before.ExitCode -eq 0 -and $Entry.lock -and $Entry.lock.version -ceq $v.Version) {
        return [ordered]@{ id = $Entry.id; outcome = 'noop'; version_after = $v.Version }
    }
    $run = Invoke-ScriptFile $paths.Run $paths $v.InputsJson
    $reboot = $run.ExitCode -eq $script:RebootRequiredExitCode
    if ($run.ExitCode -ne 0 -and -not $reboot) {
        return [ordered]@{ id = $Entry.id; outcome = 'failed'; error = New-Failure 'installer-failed' "run.ps1 exited $($run.ExitCode)" $run.ExitCode }
    }
    $after = Invoke-ScriptFile $paths.Test $paths $v.InputsJson
    if ($after.ExitCode -ne 0) {
        return [ordered]@{ id = $Entry.id; outcome = 'failed'; error = New-Failure 'postcondition-failed' "run.ps1 succeeded but test.ps1 exited $($after.ExitCode)" }
    }
    # The run executes what is on disk; a lock naming other content can only be reported, not honored.
    $target = $Entry['target_version']
    if ($target -and $target -cne $v.Version) {
        return [ordered]@{ id = $Entry.id; outcome = 'degraded'; version_after = $v.Version; reason = "locked $target, but ran the scripts on disk ($($v.Version))"; reboot_required = $reboot }
    }
    [ordered]@{ id = $Entry.id; outcome = 'done'; version_after = $v.Version; reboot_required = $reboot }
}

function Invoke-Apply {
    param($Request)
    Invoke-EachEntry $Request { param($e) Invoke-ApplyEntry $e $Request.context }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ProviderHost $args[-1] @{ probe = ${function:Invoke-Probe}; resolve = ${function:Invoke-Resolve}; apply = ${function:Invoke-Apply} }
}
