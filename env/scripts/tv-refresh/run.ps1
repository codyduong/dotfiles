# Registers the Scheduled Task `TvRefresh` from windows/.files/%SystemRoot%/System32/Tasks/TvRefresh, as komorebi-task
# does for Komorebi: Task Scheduler owns that directory, and every <UserId> in the XML is rewritten to the user who ran
# ireru, because the export names one machine's account. Unlike Komorebi the task runs with least privilege, so the
# user can register it and nothing elevates. The task runs .tv-refresh.ps1 from the profile aliases (bootstrap.ps1
# copies windows/aliases there).
$ErrorActionPreference = 'Stop'
$user = "$env:USERDOMAIN\$env:USERNAME"
$path = Join-Path $PSScriptRoot '../../../windows/.files/%SystemRoot%/System32/Tasks/TvRefresh'
$xml = (Get-Content -LiteralPath $path -Raw) -replace '<UserId>[^<]*</UserId>', "<UserId>$user</UserId>"
Register-ScheduledTask -TaskName 'TvRefresh' -TaskPath '\' -Xml $xml -Force | Out-Null
