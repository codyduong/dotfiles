# uv owns Python, so uv installs poetry as a tool into its bin directory. Installing another version replaces it.
$ErrorActionPreference = 'Stop'
$in = [pscustomobject]@{ poetry = '2.5.2' }
$mise = (Get-Command mise -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
& $mise exec -- uv tool install "poetry==$($in.poetry)"
if ($LASTEXITCODE) { throw "uv tool install poetry==$($in.poetry) failed ($LASTEXITCODE)" }
