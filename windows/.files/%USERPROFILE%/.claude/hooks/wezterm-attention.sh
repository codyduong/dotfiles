#!/bin/bash
# Claude Code hook: tell WezTerm why this agent wants attention, then ring the bell.
# Usage: wezterm-attention.sh <blocked|failed|stop>. "stop" becomes "background" when the turn ended with background
# tasks or crons still pending (Claude wakes itself), else "done", and also passes on the reply's "**Tab:**" footer
# field (see ~/.claude/CLAUDE.md). .wezterm.lua's bell handler reads ~/.local/state/wezterm/attention/<pane id>:
# the state on the first line, the Tab field on the second.
[[ -n ${WEZTERM_PANE:-} ]] || exit 0

state=$1
tab=
if [[ $state == stop ]]; then
	# no jq, it costs ~0.5s through mise. Both arrays hold objects, so a non-empty one has "[{" (whitespace aside).
	input=$(cat)
	pending='"(background_tasks|session_crons)":[[:space:]]*\[[[:space:]]*\{'
	[[ $input =~ $pending ]] && state=background || state=done
	# The footer comes last, so take the last field. Inside the JSON string a newline is the two characters \n and the
	# string ends at a quote, so the field ends at the first backslash or quote (an escaped quote cuts it short).
	# grep, because bash's ${input##*pattern} takes seconds on a 100 KB reply.
	tab=$(grep -o '\*\*Tab:\*\*[^\\"]*' <<<"$input" | tail -n 1)
	if [[ -n $tab ]]; then
		tab=${tab#'**Tab:**'}
		tab=${tab//\`/}
		tab=${tab#"${tab%%[![:space:]]*}"}
		tab=${tab%"${tab##*[![:space:]]}"}
		# the field is at most 24 characters; anything this long is prose that mentions **Tab:**, not the footer
		((${#tab} <= 60)) || tab=
	fi
fi

dir=$HOME/.local/state/wezterm/attention
mkdir -p "$dir" && printf '%s\n%s' "$state" "$tab" >"$dir/$WEZTERM_PANE"
printf '{"terminalSequence":"\\u0007"}\n'
