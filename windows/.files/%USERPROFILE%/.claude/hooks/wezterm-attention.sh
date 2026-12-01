#!/bin/bash
# Claude Code hook: tell the terminal why this agent wants attention. Works in WezTerm and in herdr.
# Usage: wezterm-attention.sh <blocked|failed|stop|working>. "stop" becomes "background" when the turn ended with
# background tasks or crons still pending (Claude wakes itself), else "done", and also passes on the reply's "**Tab:**"
# footer field (see ~/.claude/CLAUDE.md). "working" (UserPromptSubmit and PostToolUse, async; SessionEnd) means Claude
# resumed after you acted or exited, which clears the mark: WezTerm finds it in the state file without a bell, with
# this hook's start time so a late one from the previous turn can't clear a newer mark; herdr loses the label (a late
# one can still clear a newer label there).
# WezTerm (WEZTERM_PANE set): write the state and the Tab field to ~/.local/state/wezterm/attention/<pane id> (state on
# the first line, Tab field on the second), then ring the bell. .wezterm.lua's bell handler reads that file.
# herdr (HERDR_PANE_ID set; herdr removes WEZTERM_PANE, so only one path fires): herdr shows the state itself, so on
# "stop" with a Tab field, put the field on the pane's border with report-metadata. No state file, no bell.
# Neither set: do nothing.
[[ -n ${WEZTERM_PANE:-} || -n ${HERDR_PANE_ID:-} ]] || exit 0

# epoch milliseconds, without forking date: EPOCHREALTIME is seconds with six decimals
started=${EPOCHREALTIME/./}
started=${started:0:-3}
state=$1
tab=
if [[ $state == stop ]]; then
	# no jq, it costs ~0.5s through mise. session_crons holds objects, so a non-empty one has "[{" (whitespace aside).
	input=$(cat)
	crons='"session_crons":[[:space:]]*\[[[:space:]]*\{'
	# A background task is a flat object with a "type"; inside the reply's JSON string every quote is escaped, so the
	# pattern can't match there. Artifact watchers ("live updates for artifact ...") never wake Claude: skip them.
	# A task with a nested object, or a brace in its description, isn't matched; Claude Code's tasks are flat so far.
	waking=$(grep -o '{[^{}]*"type":[[:space:]]*"[^"]*"[^{}]*}' <<<"$input" | grep -vc 'live updates for artifact')
	if [[ $input =~ $crons ]] || ((waking > 0)); then
		state=background
	else
		state=done
	fi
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

if [[ -n ${WEZTERM_PANE:-} ]]; then
	dir=$HOME/.local/state/wezterm/attention
	if [[ $state == working ]]; then
		# The bell handler deletes the file once it reads it, so another state still in it is a mark it hasn't read
		# yet: newer than this late resume, so leave it. (read, a builtin: no fork per tool call.)
		first=
		[[ -f $dir/$WEZTERM_PANE ]] && read -r first <"$dir/$WEZTERM_PANE"
		[[ -n $first && $first != working ]] && exit 0
		# async hooks can't ring the bell, and "working" needs none; .wezterm.lua compares the start time to the mark's
		mkdir -p "$dir" && printf 'working\n%s' "$started" >"$dir/$WEZTERM_PANE"
	else
		mkdir -p "$dir" && printf '%s\n%s' "$state" "$tab" >"$dir/$WEZTERM_PANE"
		printf '{"terminalSequence":"\\u0007"}\n'
	fi
elif [[ $1 == working ]]; then
	"$HERDR_BIN_PATH" pane report-metadata "$HERDR_PANE_ID" --source claude-tab --clear-title >/dev/null 2>&1 || true
elif [[ $1 == stop && -n $tab ]]; then
	# $HERDR_BIN_PATH is the real herdr.exe; `herdr` goes through a slow mise shim. The pane ID must come before the options.
	"$HERDR_BIN_PATH" pane report-metadata "$HERDR_PANE_ID" --source claude-tab --title "$tab" >/dev/null 2>&1 || true
fi
