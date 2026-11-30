# Read-only. Passes when mise's shims directory is on the User PATH, so programs that do not run the pwsh
# profile's `mise activate` (git running core.pager = delta, cmd, other shells) still find mise tools.
$shims = Join-Path $env:LOCALAPPDATA 'mise\shims'
$user = [Environment]::GetEnvironmentVariable('Path', 'User')
if (@("$user".Split(';') | Where-Object { [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') -ieq $shims }).Count) { exit 0 }
exit 1
