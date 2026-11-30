# Read-only. Passes when the `Ollama` logon task exists and the server's user variables hold run.ps1's values.
if (-not (Get-ScheduledTask -TaskName 'Ollama' -TaskPath '\' -ErrorAction SilentlyContinue)) { exit 1 }
if ([Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User') -ne '65536') { exit 1 }
if ([Environment]::GetEnvironmentVariable('OLLAMA_KV_CACHE_TYPE', 'User') -ne 'q8_0') { exit 1 }
if ([Environment]::GetEnvironmentVariable('OLLAMA_MAX_LOADED_MODELS', 'User') -ne '1') { exit 1 }
exit 0
