# uv owns Python. --default also installs the unversioned python/python3 executables into uv's bin directory.
$ErrorActionPreference = 'Stop'
$in = $env:WINSTATE_INPUTS | ConvertFrom-Json
$mise = (Get-Command mise -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
& $mise exec -- uv python install $in.python --default
if ($LASTEXITCODE) { throw "uv python install $($in.python) --default failed ($LASTEXITCODE)" }