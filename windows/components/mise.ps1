# mise shims first, the same as `mise activate pwsh --shims` without starting mise. Not full activation: that adds one
# PATH entry per tool and pushed this shell past the 8191 characters cmd.exe accepts. A tool started through a shim
# still gets every tool's directory, so this shortens only the shell's own PATH.
$script:miseShims = Join-Path $env:LOCALAPPDATA 'mise\shims'
if (($env:PATH -split [IO.Path]::PathSeparator) -notcontains $miseShims) {
  $env:PATH = $miseShims + [IO.Path]::PathSeparator + $env:PATH
}
