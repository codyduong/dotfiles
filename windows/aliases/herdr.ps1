# Marks this WezTerm pane as running herdr (user var HERDR=1, base64 "MQ==") so .wezterm.lua forwards its leader
# keys to herdr, as tmux_entry in .zshrc does for tmux
function herdr
{
  # The marker is an escape for the terminal, so it must go to the host: Write-Output would put it in the pipeline
  # (`herdr status | ...`), and the rule flags [Console]::Write as well. An empty param() keeps $args (not advanced).
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'OSC escape for the terminal')]
  param()
  $exe = (Get-Command herdr -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
  Write-Host -NoNewline "`e]1337;SetUserVar=HERDR=MQ==`a"
  try
  {
    & $exe @args
  } finally
  {
    Write-Host -NoNewline "`e]1337;SetUserVar=HERDR=`a"
  }
}
