# Read-only. Passes when a Scheduled Task named `TvRefresh` exists in the root folder and runs the command in the
# tracked XML, so a changed or stale action doesn't read as in sync.
$task = Get-ScheduledTask -TaskName 'TvRefresh' -TaskPath '\' -ErrorAction SilentlyContinue
if (-not $task) { exit 1 }
$path = Join-Path $PSScriptRoot '../../../windows/.files/%SystemRoot%/System32/Tasks/TvRefresh'
$exec = ([xml](Get-Content -LiteralPath $path -Raw)).Task.Actions.Exec
if ($task.Actions[0].Execute -ne $exec.Command -or $task.Actions[0].Arguments -ne $exec.Arguments) { exit 1 }
exit 0
