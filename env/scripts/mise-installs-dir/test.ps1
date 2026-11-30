# Read-only. Passes when this user's MISE_INSTALLS_DIR is the short folder run.ps1 sets.
if ([Environment]::GetEnvironmentVariable('MISE_INSTALLS_DIR', 'User') -eq 'C:\.mise-installs') { exit 0 }
exit 1
