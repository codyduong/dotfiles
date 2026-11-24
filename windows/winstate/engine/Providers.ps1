#requires -Version 7.4
# The only file that knows the provider wire protocol (contract/protocol-v1.schema.json). Callers get
# Observed, LockEntry and StepResult values back; no JSON shape or process handle leaks past this file.
# A provider is a child process: `<entrypoint.command...> <verb>`, one Request on stdin, one Response on
# stdout, stderr free text. Every call is a fresh process that inherits the engine's current environment.

Set-StrictMode -Version Latest

function Get-SchemaPath { param([string] $Name) Join-Path $PSScriptRoot "contract/$Name" }

# Every schema violation of Json, against a schema file or an inline schema; empty when it validates.
function Get-JsonErrors {
    param([Parameter(Mandatory)][string] $Json, [string] $SchemaFile, [string] $Schema)
    $errs = $null
    $against = if ($SchemaFile) { @{ SchemaFile = $SchemaFile } } else { @{ Schema = $Schema } }
    if (Test-Json -Json $Json @against -ErrorAction SilentlyContinue -ErrorVariable errs) { return @() }
    @($errs | ForEach-Object { $_.Exception.Message })
}

function Read-ProviderManifest {
    param([Parameter(Mandatory)][string] $Path)
    $json = Get-Content -LiteralPath $Path -Raw
    $errs = Get-JsonErrors $json (Get-SchemaPath 'provider-manifest.schema.json')
    if ($errs) { throw "${Path}: invalid provider manifest: $($errs -join '; ')" }
    $d = $json | ConvertFrom-Json -AsHashtable -DateKind String
    if (1 -notin $d.protocols) { throw "${Path}: provider speaks protocols $($d.protocols -join ', '); this engine speaks 1" }
    if ($d.name -eq 'group') { throw "${Path}: 'group' is reserved for selection references" }
    $dir = Split-Path -Parent (Resolve-Path -LiteralPath $Path).Path
    $requires = @(if ($d.Contains('requires') -and $d.requires.Contains('entries')) { $d.requires.entries })
    $defaults = if ($d.Contains('defaults')) { $d.defaults } else { @{} }
    [ProviderManifest]@{
        Name            = $d.name
        HostKind        = $d.entrypoint.host
        Command         = @($d.entrypoint.command | ForEach-Object { $_.Replace('{dir}', $dir) })
        RequiresEntries = $requires
        Verbs           = $d.capabilities.verbs
        ApplyActions    = $d.capabilities.apply_actions
        Pin             = $d.capabilities.pin
        Elevation       = $d.capabilities.elevation
        LockKind        = $d.capabilities.lock
        DefaultState    = $defaults['state']
        DefaultElevate  = $defaults['elevate']
        EntrySchemaJson = if ($d.Contains('entry_schema')) { ConvertTo-Json -InputObject $d.entry_schema -Depth 32 -Compress }
    }
}

<#
  Official providers: <EngineRoot>/providers/*/provider.json. Third-party: winstate.toml [providers],
  name -> directory (relative to the data dir), trusted because you listed it. Every manifest is schema-checked
  before anything launches. A third-party name colliding with an official one, or a manifest name differing
  from its [providers] key, throws.
#>
function Get-ProviderRegistry {
    param([Parameter(Mandatory)][string] $EngineRoot, [Parameter(Mandatory)][string] $DataDir, [hashtable] $ThirdParty = @{})
    $registry = @{}
    foreach ($f in Get-ChildItem -LiteralPath (Join-Path $EngineRoot 'providers') -Directory | Sort-Object Name) {
        $m = Read-ProviderManifest (Join-Path $f.FullName 'provider.json')
        $registry[$m.Name] = $m
    }
    foreach ($name in $ThirdParty.Keys) {
        if ($registry.ContainsKey($name)) { throw "winstate.toml [providers] '$name' collides with the official provider of that name" }
        $dir = if ([IO.Path]::IsPathRooted($ThirdParty[$name])) { $ThirdParty[$name] } else { Join-Path $DataDir $ThirdParty[$name] }
        $m = Read-ProviderManifest (Join-Path $dir 'provider.json')
        if ($m.Name -ne $name) { throw "winstate.toml [providers] '$name' points at a manifest named '$($m.Name)'" }
        $registry[$name] = $m
    }
    $registry
}

function New-ProviderContext {
    param([Parameter(Mandatory)][string] $Provider, [Parameter(Mandatory)][string] $DataDir, [Parameter(Mandatory)][string] $StateDir, [bool] $Elevated)
    [ordered]@{
        protocol  = 1
        elevated  = $Elevated
        cache_dir = Join-Path $StateDir "cache/$Provider"
        data_dir  = $DataDir
    }
}

function New-EntryRequest {
    param([Parameter(Mandatory)][CatalogEntry] $Entry, [LockEntry] $Lock, [string] $Action, [string] $TargetVersion)
    $r = [ordered]@{
        id        = $Entry.Id
        native_id = $Entry.NativeId
        state     = $Entry.State
        policy    = $Entry.Policy
        native    = $Entry.Native
        lock      = if ($Lock) { ConvertFrom-LockEntry $Lock } else { $null }
    }
    if ($Action) { $r.action = $Action; $r.target_version = $TargetVersion ? $TargetVersion : $null }
    $r
}

function New-ProviderRequest {
    param([Parameter(Mandatory)][string] $Verb, [Parameter(Mandatory)][System.Collections.IDictionary] $Context, [object[]] $Entries = @(), [string] $Mode)
    $r = [ordered]@{ verb = $Verb; context = $Context; entries = @($Entries) }
    if ($Mode) { $r.mode = $Mode }
    $r
}

# One batch for one provider: @{ Manifest; Ids; Request; TimeoutSeconds }. apply gets 30 minutes, the rest 5.
function New-ProviderCall {
    param(
        [Parameter(Mandatory)][ProviderManifest] $Manifest,
        [Parameter(Mandatory)][ValidateSet('probe', 'resolve', 'apply', 'list')][string] $Verb,
        [Parameter(Mandatory)][System.Collections.IDictionary] $Context,
        [object[]] $Entries = @(),
        [string] $Mode
    )
    @{
        Manifest       = $Manifest
        Ids            = @($Entries | ForEach-Object { $_.id })
        Request        = New-ProviderRequest -Verb $Verb -Context $Context -Entries $Entries -Mode $Mode
        TimeoutSeconds = if ($Verb -eq 'apply') { 1800 } else { 300 }
    }
}

function Write-ProviderNoise {
    param([string] $Provider, [hashtable] $Reply)
    foreach ($line in @($Reply.Stderr -split "`r?`n" | Where-Object { $_ })) { Write-Host "  [$Provider] $line" }
    foreach ($d in $Reply.Diagnostics) { if ($d['level'] -ne 'info') { Write-Host "  [$Provider] $($d['level']): $($d['message'])" } }
}

<#
  One batch, one process. Returns @{ Response; Crash; Stderr }: Response is the parsed, schema-valid
  document, or Crash says why there is none (timeout, non-zero exit, unparseable or schema-invalid stdout).
#>
function Invoke-ProviderProcess {
    param([Parameter(Mandatory)][ProviderManifest] $Manifest, [Parameter(Mandatory)][System.Collections.IDictionary] $Request, [int] $TimeoutSeconds = 300)
    New-Item -ItemType Directory -Force -Path $Request.context.cache_dir | Out-Null
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $utf8 = [Text.UTF8Encoding]::new($false)
    $psi.StandardInputEncoding = $utf8
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $argv = switch ($Manifest.HostKind) {
        'pwsh' { @([Environment]::ProcessPath, '-NoProfile', '-NonInteractive', '-File') + $Manifest.Command }
        'powershell' { @("$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe", '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File') + $Manifest.Command }
        'exe' { $Manifest.Command }
    }
    $psi.FileName = $argv[0]
    foreach ($a in @($argv | Select-Object -Skip 1) + $Request.verb) { $psi.ArgumentList.Add($a) }

    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    # A provider that exits without reading stdin breaks the pipe; its exit code and stderr then explain the crash.
    try {
        $p.StandardInput.Write((ConvertTo-Json -InputObject $Request -Depth 32 -Compress))
        $p.StandardInput.Close()
    }
    catch [IO.IOException] { }
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        $p.Kill($true)
        $p.WaitForExit()
        return @{ Response = $null; Crash = "timed out after $TimeoutSeconds s"; Stderr = $err.GetAwaiter().GetResult() }
    }
    $stdout = $out.GetAwaiter().GetResult()
    $stderr = $err.GetAwaiter().GetResult()
    if ($p.ExitCode -ne 0) { return @{ Response = $null; Crash = "exit code $($p.ExitCode): $($stderr.Trim())"; Stderr = $stderr } }
    try { $doc = $stdout | ConvertFrom-Json -AsHashtable -DateKind String }
    catch { return @{ Response = $null; Crash = "stdout is not JSON: $($_.Exception.Message)"; Stderr = $stderr } }
    $errs = Get-JsonErrors $stdout (Get-SchemaPath 'protocol-v1.schema.json')
    if ($errs -or -not $doc.Contains('results')) { return @{ Response = $null; Crash = "response does not match protocol v1: $($errs -join '; ')"; Stderr = $stderr } }
    @{ Response = $doc; Crash = $null; Stderr = $stderr }
}

<#
  Turns one process outcome into per-entry domain results, keyed by the request's ids. A crash, or a response
  whose ids or result kind do not match the request, fails every entry with provider-crash.
    probe   -> Observed            resolve -> @{ Lock = LockEntry; Error = string }
    apply   -> StepResult          list    -> @{ NativeId; Version }[] under the key '*'
#>
function ConvertFrom-ProviderOutcome {
    param([Parameter(Mandatory)][string] $Verb, [string[]] $Ids = @(), [Parameter(Mandatory)][hashtable] $Outcome)
    $crash = $Outcome.Crash
    $results = @{}
    if (-not $crash -and $Verb -eq 'list') {
        $results['*'] = @($Outcome.Response.results | ForEach-Object { @{ NativeId = $_['native_id']; Version = $_['version'] } })
    }
    elseif (-not $crash) {
        $key = @{ probe = 'state'; resolve = 'ok'; apply = 'outcome' }[$Verb]
        $got = @($Outcome.Response.results | ForEach-Object { $_['id'] })
        $missing = @($Ids | Where-Object { $_ -notin $got })
        $extra = @($got | Where-Object { $_ -notin $Ids })
        if ($missing -or $extra -or $got.Count -ne $Ids.Count) { $crash = "provider bug: missing ids [$($missing -join ', ')], extra ids [$($extra -join ', ')]" }
        elseif (@($Outcome.Response.results | Where-Object { -not $_.Contains($key) })) { $crash = "provider bug: $Verb results must carry '$key'" }
    }
    if ($crash) {
        if ($Verb -eq 'list') { $results['*'] = @() }
        foreach ($id in $Ids) {
            $results[$id] = switch ($Verb) {
                'probe' { [Observed]@{ Id = $id; State = 'unknown'; Detail = "provider-crash: $crash" } }
                'resolve' { @{ Lock = $null; Error = "provider-crash: $crash" } }
                'apply' { [StepResult]@{ Id = $id; Outcome = 'failed'; Reason = "provider-crash: $crash" } }
            }
        }
        return @{ Results = $results; Env = @{}; Diagnostics = @(); Stderr = $Outcome.Stderr; Crash = $crash }
    }
    if ($Verb -ne 'list') {
        $byId = @{}
        foreach ($r in $Outcome.Response.results) { $byId[$r['id']] = $r }
        foreach ($id in $Ids) {
            $r = $byId[$id]
            $failure = if ($r.Contains('error')) { "$($r.error.code): $($r.error.message)" }
            $results[$id] = switch ($Verb) {
                'probe' { [Observed]@{ Id = $id; State = $r.state; Version = $r['version']; Relation = $r['relation']; UpdateAvailable = $r['update_available']; Detail = $r['detail'] } }
                'resolve' { @{ Lock = if ($r.ok) { ConvertTo-LockEntry $r.lock }; Error = if (-not $r.ok) { $failure ?? 'resolve failed' } } }
                'apply' { [StepResult]@{ Id = $id; Outcome = $r.outcome; VersionAfter = $r['version_after']; Reason = $r['reason'] ?? $failure; RebootRequired = [bool]$r['reboot_required'] } }
            }
        }
    }
    $envDelta = if ($Outcome.Response.Contains('env')) { $Outcome.Response.env } else { @{} }
    $diagnostics = if ($Outcome.Response.Contains('diagnostics')) { @($Outcome.Response.diagnostics) } else { @() }
    @{ Results = $results; Env = $envDelta; Diagnostics = $diagnostics; Stderr = $Outcome.Stderr; Crash = $null }
}
