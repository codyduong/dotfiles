# Read-only. Passes when uv's default python executable reports the requested version.
$in = $env:WINSTATE_INPUTS | ConvertFrom-Json
$bin = if ($env:UV_PYTHON_BIN_DIR) { $env:UV_PYTHON_BIN_DIR } else { Join-Path $env:USERPROFILE '.local/bin' }
$python = Join-Path $bin 'python.exe'
if (-not (Test-Path -LiteralPath $python)) { exit 1 }
if ((& $python --version) -match "^Python $([regex]::Escape($in.python))(\.|$)") { exit 0 }
exit 1