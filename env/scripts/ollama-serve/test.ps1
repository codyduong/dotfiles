# Read-only. Passes when the `Ollama` logon task runs the ollama shim (a versioned install path breaks after a mise
# upgrade) and the server's user variables hold run.ps1's values.
$task = Get-ScheduledTask -TaskName 'Ollama' -TaskPath '\' -ErrorAction SilentlyContinue
if (-not $task) { exit 1 }
$ollama = Join-Path $env:LOCALAPPDATA 'mise\shims\ollama.exe'
if ($task.Actions[0].Arguments -ne "--headless `"$ollama`" serve") { exit 1 }
if ([Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User') -ne '65536') { exit 1 }
if ([Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'User') -ne 'q8_0') { exit 1 }
if ([Environment]::GetEnvironmentVariable('OLLAMA_MAX_LOADED_MODELS', 'User') -ne '1') { exit 1 }
exit 0
