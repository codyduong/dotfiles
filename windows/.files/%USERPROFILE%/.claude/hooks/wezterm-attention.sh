#!/bin/bash
# Claude Code hook: tell WezTerm why this agent wants attention, then ring the bell.
# Usage: wezterm-attention.sh <blocked|failed|stop>. "stop" becomes "background" when the turn ended with background
# tasks or crons still pending (Claude wakes itself), else "done". .wezterm.lua's bell handler reads the state from
# ~/.local/state/wezterm/attention/<pane id>.
[[ -n ${WEZTERM_PANE:-} ]] || exit 0

state=$1
if [[ $state == stop ]]; then
	# both arrays hold objects, so a non-empty one has "[{" (whitespace aside); no jq, it costs ~0.5s through mise
	pending='"(background_tasks|session_crons)":[[:space:]]*\[[[:space:]]*\{'
	[[ $(cat) =~ $pending ]] && state=background || state=done
fi

dir=$HOME/.local/state/wezterm/attention
mkdir -p "$dir" && printf '%s' "$state" >"$dir/$WEZTERM_PANE"
printf '{"terminalSequence":"\\u0007"}\n'
