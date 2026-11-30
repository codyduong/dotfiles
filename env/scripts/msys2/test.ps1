# Read-only. Passes when every requested pacman target is installed: a group counts as installed when all its members are.
$in = [pscustomobject]@{ pacman_targets = @('base-devel', 'mingw-w64-ucrt-x86_64-toolchain') }
$bash = 'C:\msys64\usr\bin\bash.exe'
if (-not (Test-Path -LiteralPath $bash)) { exit 1 }
$installed = @(& $bash -lc 'pacman -Qq')
foreach ($target in $in.pacman_targets) {
    $members = @(& $bash -lc "pacman -Sg $target" | ForEach-Object { ($_ -split ' ')[1] })
    if ($members.Count -eq 0) { $members = @($target) }
    if ($members | Where-Object { $_ -notin $installed }) { exit 1 }
}
exit 0