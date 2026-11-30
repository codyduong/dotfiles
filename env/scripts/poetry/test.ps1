# Read-only. Passes when uv lists the requested poetry among its installed tools.
$in = [pscustomobject]@{ poetry = '2.5.2' }
$mise = (Get-Command mise -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$tools = & $mise exec -- uv tool list 2>$null
if ($tools -contains "poetry v$($in.poetry)") { exit 0 }
exit 1
