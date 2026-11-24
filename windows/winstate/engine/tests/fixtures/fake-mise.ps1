# Test double for the mise CLI: `mise ls ...` prints $env:WINSTATE_FAKE_MISE_LS; any other command fails.
if ($args[0] -ne 'ls') { [Console]::Error.WriteLine("fake mise: unsupported '$($args -join ' ')'"); exit 1 }
$env:WINSTATE_FAKE_MISE_LS
exit 0
