# Claude Code on a local Ollama model: claude-local <model> [claude args...], e.g. claude-local gpt-oss:20b
# `ollama launch claude` points Claude Code at Ollama. Claude Code doesn't know local model names and would assume a
# 200k window, so CLAUDE_CODE_MAX_CONTEXT_TOKENS tells it Ollama's real one (OLLAMA_CONTEXT_LENGTH, set by
# ollama-serve). Set only for this launch: globally it would also cap sessions on Anthropic's models.
# Plain $args: an advanced function would take claude's -p as PowerShell's own -ProgressAction. The empty param() only
# carries the suppression and keeps the function simple.
function claude-local
{
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'a shell command named after claude, not a cmdlet')]
  param()
  $model, $rest = $args
  if (-not $model)
  {
    Write-Error "usage: claude-local <model> [claude args...]; models: ollama list"
    return
  }
  $window = [Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User')
  if (-not $window)
  {
    Write-Error "OLLAMA_CONTEXT_LENGTH is not set: install the ollama-serve item"
    return
  }
  $before = $env:CLAUDE_CODE_MAX_CONTEXT_TOKENS
  $env:CLAUDE_CODE_MAX_CONTEXT_TOKENS = $window
  try
  {
    ollama launch claude --model $model -- @rest
  } finally
  {
    $env:CLAUDE_CODE_MAX_CONTEXT_TOKENS = $before
  }
}
