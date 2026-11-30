$ErrorActionPreference = 'Stop'
winget install --id lin-ycv.EverythingPowerToys --exact --silent --accept-source-agreements --accept-package-agreements --disable-interactivity
if ($LASTEXITCODE) { throw "winget install lin-ycv.EverythingPowerToys failed ($LASTEXITCODE)" }
