# Runs `ollama serve` at logon and sets the server's environment. The mise zip, unlike the winget installer, has no
# tray app or service to start it. The task runs as this user, so registering it needs no admin. Task Scheduler builds
# the task's environment from the registry, so the user variables below (and MISE_INSTALLS_DIR for the shim) reach
# it. conhost --headless gives the server a console nobody sees.
$ErrorActionPreference = 'Stop'
$vars = [ordered]@{
    OLLAMA_CONTEXT_LENGTH = '65536'  # Ollama's Claude Code page asks for 64k or more
    OLLAMA_KV_CACHE_TYPE  = 'q8_0'   # about half the memory of the default f16 KV cache, "no noticeable impact" (FAQ)
    OLLAMA_MAX_LOADED_MODELS = '1'   # default 3: a second model would otherwise squeeze in beside the first
}
foreach ($name in $vars.Keys) {
    [Environment]::SetEnvironmentVariable($name, $vars[$name], 'User')
}
$ollama = (Get-Command ollama -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument "--headless `"$ollama`" serve"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'Ollama' -TaskPath '\' -Action $action -Trigger $trigger -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName 'Ollama' -TaskPath '\'
Write-Output "Ollama logon task registered and started ($ollama)"
