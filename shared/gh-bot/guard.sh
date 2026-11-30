#!/bin/bash
# Claude Code PreToolUse hook (Bash and PowerShell tools): GitHub writes must go through `gh bot`.
# Lets through `gh bot ...`, known read-only gh commands, and `gh api` reads; blocks every other gh call.
# A guardrail against forgetting, not a security boundary: `bash -c`, scripts and curl get past it.
set -uo pipefail

cmd=$(jq -r '.tool_input.command // empty')

read_verbs=' view list status diff checks search checkout clone watch '
read_top=' search status help version --version completion '

block() {
  echo "Blocked by the gh-bot hook: \`$1\`. GitHub writes go through \`gh bot <gh args>\` so they show as codyduong-agent[bot]. If gh bot can't do it (a merge, a repo the app doesn't cover, someone else's repo), ask Cody to run the command with \`!\`." >&2
  exit 2
}

api_is_read() {
  local seg=" $1 "
  [[ $seg =~ [[:space:]](-X[[:space:]]*|--method[[:space:]=])GET[[:space:]] ]] && return 0
  [[ $seg =~ [[:space:]](-f|-F|--field|--raw-field|--input)([[:space:]=]|[^[:space:]]) ]] && return 1
  [[ $seg =~ [[:space:]](-X|--method) ]] && return 1
  return 0
}

segments=${cmd//&&/$'\n'}
segments=${segments//||/$'\n'}
segments=${segments//;/$'\n'}
segments=${segments//|/$'\n'}

while IFS= read -r seg; do
  # Drop leading whitespace, PowerShell's call operator, env assignments and wrapper words to find the real first word.
  seg="${seg#"${seg%%[![:space:]]*}"}"
  while [[ $seg =~ ^(\&|[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|env|command|exec|xargs|time|nohup|sudo)[[:space:]]+(.*)$ ]]; do
    seg=${BASH_REMATCH[2]}
  done
  [[ $seg =~ ^gh(\.exe)?([[:space:]]|$) ]] || continue
  read -r -a words <<<"$seg"
  sub=${words[1]:-}
  verb=${words[2]:-}
  if [[ $sub == bot ]]; then continue; fi
  if [[ $read_top == *" $sub "* ]]; then continue; fi
  if [[ $sub == auth && $verb == status ]]; then continue; fi
  if [[ $sub == extension && $verb == list ]]; then continue; fi
  if [[ $sub == api ]]; then
    api_is_read "$seg" && continue
    block "$seg"
  fi
  if [[ $read_verbs == *" $verb "* ]]; then continue; fi
  block "$seg"
done <<<"$segments"
exit 0
