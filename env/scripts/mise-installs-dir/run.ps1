# Installs mise tools under a short folder. A tool started through a shim gets every tool's directory on its PATH, and
# under %LOCALAPPDATA%\mise each is ~20 characters longer: 80+ tools pushed that PATH past the 8191 characters cmd.exe
# accepts (https://mise.jdx.dev/troubleshooting.html#path-limits). mise reads MISE_INSTALLS_DIR at startup, so it is
# a user environment variable, not generated config. Tools are not moved: the next `ireru apply`, from a new shell,
# reinstalls them here from env/mise.lock. The old %LOCALAPPDATA%\mise\installs and \i are then unused.
$ErrorActionPreference = 'Stop'
$dir = 'C:\.mise-installs'
New-Item -ItemType Directory -Force $dir | Out-Null
[Environment]::SetEnvironmentVariable('MISE_INSTALLS_DIR', $dir, 'User')  # also broadcasts WM_SETTINGCHANGE
Write-Output "MISE_INSTALLS_DIR=$dir for this user. Open a new shell and run ireru apply: it reinstalls the tools there."
