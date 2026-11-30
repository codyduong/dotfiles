# Installs mise tools under a short folder. A tool started through a shim gets every tool's directory on its PATH, and
# under %LOCALAPPDATA%\mise each is ~20 characters longer: 80+ tools pushed that PATH past the 8191 characters cmd.exe
# accepts (https://mise.jdx.dev/troubleshooting.html#path-limits). mise reads MISE_INSTALLS_DIR at startup, so it is
# a user environment variable, not generated config.
# The tools are reinstalled into the new folder BEFORE the variable is set. The other order leaves a window in which
# every new shell's shims see an empty folder: mise auto-installs piecemeal and rebuilds the shared shims directory
# from only those tools. If the install fails, the variable stays unset and the next apply retries. The old
# %LOCALAPPDATA%\mise\installs and \i are then unused.
$ErrorActionPreference = 'Stop'
$dir = 'C:\.mise-installs'
New-Item -ItemType Directory -Force $dir | Out-Null
$mise = (Get-Command mise -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$env:MISE_INSTALLS_DIR = $dir
$env:MISE_LOCKED = '1'
& $mise install --locked
if ($LASTEXITCODE -ne 0) { throw "mise install --locked into $dir exited $LASTEXITCODE; MISE_INSTALLS_DIR not set" }
[Environment]::SetEnvironmentVariable('MISE_INSTALLS_DIR', $dir, 'User')  # also broadcasts WM_SETTINGCHANGE
Write-Output "tools reinstalled under $dir and MISE_INSTALLS_DIR set for this user; new shells use them"
