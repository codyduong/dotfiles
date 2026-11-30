[CmdletBinding()]
param (
  # Kept for callers (update.ps1, the generated bootstrap alias): ireru apply is idempotent, so an update is the same apply.
  [switch]
  $update,

  [switch]
  $skip,

  [switch]
  $linux
)

try {
# ireru installs the catalog and deploys the dotfile trees (shared/home, windows/.files/%VAR%); it asks before applying.
if (-not $skip.IsPresent) {
  if (Get-Command uv -ErrorAction SilentlyContinue) {
    uv run --script (Join-Path $PSScriptRoot '..\..\tools\ireru\run.py') apply
    if ($LASTEXITCODE) { Write-Warning "ireru apply exited $LASTEXITCODE; continuing with the profile copy" }
  } else {
    Write-Warning 'uv not found, skipping ireru apply: run bootstrap/stage0.ps1, then ireru apply. Continuing with the profile copy.'
  }
}

function script:createDir {
  New-Item $args -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
}
####################
# Powershell Profile
####################
$script:profileDir = Split-Path -parent $profile
$script:aliasesDir = Join-Path $profileDir "aliases"
$script:componentDir = Join-Path $profileDir "components"
$script:functionsDir = Join-Path $profileDir "functions"

Remove-Item $aliasesDir -Recurse -ErrorAction SilentlyContinue
Remove-Item $componentDir -Recurse -ErrorAction SilentlyContinue
Remove-Item $functionsDir -Recurse -ErrorAction SilentlyContinue

createDir $profileDir
createDir $aliasesDir
createDir $componentDir
createDir $functionsDir

Copy-Item -Path $PSScriptRoot/../*.ps1 -Destination $profileDir -Exclude "bootstrap.ps1"
Copy-Item -Path $PSScriptRoot/../aliases/** -Destination $aliasesDir -Include **
Copy-Item -Path $PSScriptRoot/../components/** -Recurse -Destination $componentDir -Include **
Copy-Item -Path $PSScriptRoot/../functions/** -Destination $functionsDir -Include **

## Setup the custom bootstrap.alias
$script:bootstrapToPrepend = "`$script:pathToBootstrap = `"$PSCommandPath`"`r`n"
$script:bootstrapToRun = "Invoke-Expression `"`$pathToBootstrap -skip:``$`$(`$skip.IsPresent) -update:``$`$(`$update.IsPresent) -linux:``$`$(`$linux.IsPresent)`"`r`n"
$script:bootstrapAlias = Join-Path $aliasesDir "bootstrap.ps1"
$script:bootstrapContent = ($bootstrapToPrepend + (Get-Content -Path $bootstrapAlias -Raw))
$script:bootstrapLines = [regex]::split($bootstrapContent, "`r?`n")
for ($i = $bootstrapLines.Length; $i -ge 0; $i--) {
  if ($bootstrapLines[$i] -replace '\s','' -match '#BUILD_START') {
    $bootstrapLines[$i] = $bootstrapLines[$i] + "`r`n" + $bootstrapToRun
    break
  }
}
($bootstrapLines -join "`r`n") | Set-Content -Path $bootstrapAlias

## Setup oh-my-posh (precompute here to save time)
# https://ohmyposh.dev/docs/configuration/debug-prompt <-- this prompt I never use, so manually disable it
# because we precompute the script file, the call-stack is not empty, thus thinking we are debugging, so just replace
# Saves around 70-100ms
$script:ohMyPoshPath = Join-Path $componentDir "ohmyposh.ps1"
(Invoke-Expression (@"
  $(oh-my-posh init pwsh --config "$env:POSH_THEMES_PATH\M365Princess.omp.json")
"@ -replace "\|\s*Invoke-Expression",'')
) -replace '\$script:PromptType = \"debug\"',@"
  #`$script:PromptType = `"debug`" # Disabled by bootstrap.ps1
  `$script:PromptType = `"primary`"
"@
| Set-Content -Path $ohMyPoshPath

## Setup zoxide
$script:zoxidePath = Join-Path $aliasesDir "zoxide.ps1"
zoxide init powershell | Set-Content -Path $script:zoxidePath

#####
# WSL
#####
if ((wsl --list) -and $linux) {
  $script:dest = Join-Path $PSScriptRoot '/../../linux/home/'
  # Make sure the path is in the correct format for WSL
  $script:fixDest = wsl -e bash -ic "wslpath -u '$dest'"
  Write-Host "<wsl password>" $fixDest
  wsl sudo rsync -av --progress "$fixDest" '~/'
}

}
catch {
  Write-Host $_
}
finally {
# Reload the shell
Invoke-Command { & "pwsh.exe" -NoLogo } -NoNewScope
}
