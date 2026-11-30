#!/bin/bash
# Claude Code PreToolUse hook (Bash and PowerShell tools): GitHub writes must go through `gh bot`.
# Lets through `gh bot ...`, known read-only gh commands, `gh api` reads, and issue/PR writes on someone else's repo
# named with -R; blocks every other gh call.
# A guardrail against forgetting, not a security boundary: `bash -c`, scripts and curl get past it.
set -uo pipefail

# This runs before every command, and jq costs about half a second through mise's shim: skip it when "gh" appears
# nowhere in the input, then use one call, the tool name on the first line and the command after.
input=$(cat)
[[ $input == *gh* ]] || exit 0
cmd=$(jq -r '(.tool_name // "") + "\n" + (.tool_input.command // "")' <<<"$input")
# jq.exe on Windows ends lines with CRLF, so drop the CRs. Then join line continuations: `\` in bash, a backtick in
# PowerShell (in bash a backtick at the end of a line closes a command substitution).
cmd=${cmd//$'\r'/}
tool=${cmd%%$'\n'*}
cmd=${cmd#*$'\n'}
if [[ $tool == PowerShell ]]; then cmd=${cmd//$'`\n'/ }; else cmd=${cmd//$'\\\n'/ }; fi
# Every word of the command, with quotes, separators and brackets as spaces. A quoted body can contain ; or a newline
# and so split a segment, so foreign_write checks for dangerous flags here, across the whole command.
flat=${cmd//[$'\n'\"\'\;\|\&\`\(\)]/ }
read -r -a all_words <<<"$flat"

own_owner=codyduong
read_verbs=' view list status diff checks search checkout clone watch '
read_top=' search status help version --version completion '

block() {
  echo "Blocked by the gh-bot hook: \`$1\`. GitHub writes to Cody's repos go through \`gh bot <gh args>\` so they show as codyduong-agent[bot]. On someone else's repo the app can't be installed, so plain \`gh issue\` and \`gh pr\` are allowed there when the command names the repo with \`-R owner/repo\` (put a body with escaped quotes in \`--body-file\`). For merges, approvals, deletes and anything else gh bot can't do, ask Cody to run the command with \`!\`." >&2
  exit 2
}

# The app is private, so it can only be installed on Cody's own account. On anyone else's repo, everyday issue and PR
# writes go out as Cody, but only when -R names that repo as OWNER/REPO, HOST/OWNER/REPO or an https URL.
# Merges, approvals, request-changes, transfers, locks, branch and comment deletes stay Cody's to run.
foreign_write() {
  local rest=$1 s='' span sub verb='' repo='' owner w i
  local -a words
  # Escaped quotes and $'...' would throw off the quote walk below, so refuse rather than guess.
  [[ $cmd == *'\"'* || $cmd == *"\\'"* || $cmd == *'`"'* || $cmd == *"\`'"* || $cmd == *"\$'"* ]] && return 1
  # Quoted text with spaces (titles, bodies) is not flags: walk the quoted spans left to right and blank those out,
  # so a body mentioning -R or -a counts for nothing. A quoted single word, like -R "owner/repo", keeps its value.
  while [[ $rest =~ ^([^\"\']*)(\"[^\"]*\"|\'[^\']*\')(.*)$ ]]; do
    s+=${BASH_REMATCH[1]}
    span=${BASH_REMATCH[2]}
    rest=${BASH_REMATCH[3]}
    [[ $span == *[[:space:]]* ]] && span=Q
    s+=$span
  done
  s+=$rest
  s=${s//[\"\']/}
  read -r -a words <<<"$s"
  sub=${words[1]:-}
  for ((i = 2; i < ${#words[@]}; i++)); do
    w=${words[i]}
    case $w in
      -R | --repo) repo=${words[i + 1]:-} && ((i++)) ;;
      --repo=*) repo=${w#--repo=} ;;
      -R*) repo=${w#-R} && repo=${repo#=} ;;
      -*) ;;
      *) [[ -n $verb ]] || verb=$w ;;
    esac
  done
  case "$sub $verb" in
    'issue create' | 'issue comment' | 'issue edit' | 'issue close' | 'issue reopen') ;;
    'pr create' | 'pr comment' | 'pr edit' | 'pr close' | 'pr reopen' | 'pr ready' | 'pr review') ;;
    *) return 1 ;;
  esac
  # Across the whole command, so a body that only mentions --approve blocks too; that errs the safe way.
  for w in "${all_words[@]}"; do
    case $verb in
      review) [[ $w =~ ^--(approve|request-changes)(=|$) || $w =~ ^-[A-Za-z]*[ar][A-Za-z]*(=.*)?$ ]] && return 1 ;;
      close) [[ $w =~ ^--delete-branch(=|$) || $w =~ ^-[A-Za-z]*d[A-Za-z]*(=.*)?$ ]] && return 1 ;;
      comment) [[ $w =~ ^--delete-last(=|$) ]] && return 1 ;;
    esac
  done
  repo=${repo#https://}
  [[ $repo =~ ^([A-Za-z0-9.-]+/)?([A-Za-z0-9-]+)/[A-Za-z0-9._-]+$ ]] || return 1
  owner=${BASH_REMATCH[2]}
  [[ ${owner,,} != "$own_owner" ]]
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
# A single & (background) also ends a command; brackets, braces and backticks start one inside a subshell, command
# substitution, group or PowerShell script block.
segments=${segments//[\&\(\)\{\}\`]/$'\n'}

while IFS= read -r seg; do
  # Drop leading whitespace, env assignments, wrapper words and shell keywords to find the real first word.
  seg="${seg#"${seg%%[![:space:]]*}"}"
  while [[ $seg =~ ^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|env|command|exec|xargs|time|nohup|sudo|then|do|else|\!)[[:space:]]+(.*)$ ]]; do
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
  if foreign_write "$seg"; then continue; fi
  block "$seg"
done <<<"$segments"
exit 0
