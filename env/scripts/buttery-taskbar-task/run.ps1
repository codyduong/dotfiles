# Registers the Scheduled Task `ButteryTaskbar` from windows/.files/%SystemRoot%/System32/Tasks/ButteryTaskbar. Not a dotfile copy:
# Task Scheduler owns that directory. Every <UserId> in the XML is rewritten to the user who ran ireru, because the
# export names one machine's account. Needs admin (the task runs with highest privileges). ireru never elevates, so an
# unelevated run relaunches this file elevated (one UAC prompt), passes the user along, and exits with its exit code.
# test.ps1 runs unelevated.
param([string]$User = "$env:USERDOMAIN\$env:USERNAME")
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $child = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -User `"$User`""
    exit $child.ExitCode
}

$path = Join-Path $PSScriptRoot '../../../windows/.files/%SystemRoot%/System32/Tasks/ButteryTaskbar'
$xml = (Get-Content -LiteralPath $path -Raw) -replace '<UserId>[^<]*</UserId>', "<UserId>$User</UserId>"
Register-ScheduledTask -TaskName 'ButteryTaskbar' -TaskPath '\' -Xml $xml -Force | Out-Null
