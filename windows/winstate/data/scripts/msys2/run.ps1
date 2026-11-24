# Install the pacman targets (packages or groups) from the old mingw.sh into the MSYS2 base that winget:MSYS2.MSYS2 provides.
$ErrorActionPreference = 'Stop'
$in = $env:WINSTATE_INPUTS | ConvertFrom-Json
$bash = 'C:\msys64\usr\bin\bash.exe'
if (-not (Test-Path -LiteralPath $bash)) { throw "$bash not found; winget:MSYS2.MSYS2 must be installed first" }

& $bash -lc 'pacman -Syu --noconfirm'
if ($LASTEXITCODE) { throw "pacman -Syu failed ($LASTEXITCODE)" }
& $bash -lc "pacman -S --needed --noconfirm $($in.pacman_targets -join ' ')"
if ($LASTEXITCODE) { throw "pacman -S failed ($LASTEXITCODE)" }