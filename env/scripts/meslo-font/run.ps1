# Installs the Meslo Nerd Font system-wide with oh-my-posh, a mise tool: ireru runs scripts after tools, so it is
# installed by now. Needs admin (system fonts). ireru never elevates, so an unelevated run relaunches this file
# elevated (one UAC prompt) and exits with its exit code. The elevated process gets a fresh environment without mise's
# PATH, so the unelevated run resolves oh-my-posh and passes its full path. test.ps1 runs unelevated.
param([string]$OhMyPosh = (Get-Command oh-my-posh -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source)
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $child = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -OhMyPosh `"$OhMyPosh`""
    exit $child.ExitCode
}

$in = [pscustomobject]@{ font = 'Meslo' }
& $OhMyPosh font install $in.font
if ($LASTEXITCODE) { throw "oh-my-posh font install $($in.font) failed ($LASTEXITCODE)" }
