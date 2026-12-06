local wezterm = require("wezterm")
local act = wezterm.action

-- only hide the title bar when komorebi is managing windows
local _, tasklist = wezterm.run_child_process({ "tasklist", "/FI", "IMAGENAME eq komorebi.exe", "/NH" })
local komorebi_running = tasklist:find("komorebi.exe", 1, true) ~= nil

local config = {
	-- use pwsh
	default_prog = { "C:/Program Files/PowerShell/7/pwsh.exe", "-NoExit", "-NoLogo", "-command", "cls" },
	font = wezterm.font_with_fallback({
		{ family = "MesloLGS Nerd Font Mono", weight = "Regular" },
		"JetBrains Mono",
		"Noto Color Emoji",
	}),

	-- debug
	-- debug_key_events = true,

	-- appearance
	window_background_opacity = 0.75,
	colors = {
		background = "#000000",
	},

	win32_system_backdrop = "Disable",
	initial_rows = 30,
	initial_cols = 120,
	animation_fps = 15,
	max_fps = 120,
	-- also how late a tab title marquee step can land
	status_update_interval = 20,
	-- agents ring the bell to colour their tab (the bell event); no Windows ding as well
	audible_bell = "Disabled",
	switch_to_last_active_tab_when_closing_tab = true,
	tab_and_split_indices_are_zero_based = true,
	tab_bar_at_bottom = true,
	use_fancy_tab_bar = false,
	tab_max_width = 60,
	adjust_window_size_when_changing_font_size = false,
	window_decorations = komorebi_running and "RESIZE" or "TITLE|RESIZE",

	-- the 20240203 defaults link "(https://x.com)" as "https://x.com)": the longest match wins, and the rule that keeps
	-- a trailing ")" outlengths the parens rule. wezterm main (dd7ae90f1) still links "(https://x/a_(b))" as
	-- "https://x/a_(b))". So a URL here may hold "(...)" groups one level deep, and a ")" without its "(" ends it.
	hyperlink_rules = {
		-- URLs wrapped in brackets, e.g. [http://foo] (http://foo) <http://foo>
		{ regex = [[\((\w+://\S+)\)]], format = "$1", highlight = 1 },
		{ regex = [=[\[(\w+://\S+)\]]=], format = "$1", highlight = 1 },
		{ regex = [[<(\w+://\S+)>]], format = "$1", highlight = 1 },
		-- ending in a "(...)" group or a _, /, - or alphanumeric, so trailing punctuation stays out
		{ regex = [[\b\w+://(?:[^\s()]|\([^\s()]*\))*(?:[_/a-zA-Z0-9-]|\([^\s()]*\))]], format = "$0" },
		-- the same without a scheme when it starts with www., the one prefix GitHub Markdown links bare
		{ regex = [[\bwww\.(?:[^\s()]|\([^\s()]*\))*(?:[_/a-zA-Z0-9-]|\([^\s()]*\))]], format = "https://$0" },
		-- implicit mailto link
		{ regex = [[\b\w+@[\w-]+(\.[\w-]+)+\b]], format = "mailto:$0" },
	},

	-- use custom leaders
	leader = { key = "_", mods = "SHIFT|CTRL|SUPER|ALT" },
	disable_default_key_bindings = true,
	keys = {
		-- shared keys between wezterm/tmux
		{ key = "D", mods = "SHIFT|CTRL|ALT", action = act.ShowDebugOverlay },

		-- sensible defaults
		{ key = "v", mods = "SHIFT|CTRL", action = act.PasteFrom("Clipboard") },
		{ key = "c", mods = "SHIFT|CTRL", action = act.CopyTo("Clipboard") },
		{
			key = "-",
			mods = "CTRL",
			action = act.Multiple({ act.EmitEvent("disable-unseen-temp"), act.DecreaseFontSize }),
		},
		{
			key = "=",
			mods = "CTRL",
			action = act.Multiple({ act.EmitEvent("disable-unseen-temp"), act.IncreaseFontSize }),
		},
		{
			key = "0",
			mods = "CTRL",
			action = act.Multiple({ act.EmitEvent("disable-unseen-temp"), act.ResetFontSize }),
		},

		-- non leader keys
		{ key = "n", mods = "SHIFT|CTRL", action = "ToggleFullScreen" },
		{ key = "p", mods = "SHIFT|CTRL", action = act.ActivateCommandPalette },
		{ key = "t", mods = "SHIFT|CTRL", action = act.ShowTabNavigator },

		-- Dynamic Leader, appriopriately choose wezterm or tmux leader based on active pane
		{ key = "Space", mods = "CTRL", action = act.EmitEvent("check-pane") },
		-- Wezterm Leader
		{ key = "Space", mods = "SHIFT|CTRL", action = act.ActivateKeyTable({ name = "wezterm_leader" }) },
	},
	key_tables = {
		resize = {
			{ key = "Escape", action = "PopKeyTable" },
			{ key = "c", mods = "CTRL", action = "PopKeyTable" },
			{ key = "d", mods = "CTRL", action = "PopKeyTable" },
			{ key = "r", action = "PopKeyTable" },

			{ key = "h", action = act({ AdjustPaneSize = { "Left", 5 } }) },
			{ key = "j", action = act({ AdjustPaneSize = { "Down", 5 } }) },
			{ key = "k", action = act({ AdjustPaneSize = { "Up", 5 } }) },
			{ key = "l", action = act({ AdjustPaneSize = { "Right", 5 } }) },
			{ key = "h", mods = "SHIFT", action = act({ AdjustPaneSize = { "Right", 5 } }) },
			{ key = "j", mods = "SHIFT", action = act({ AdjustPaneSize = { "Up", 5 } }) },
			{ key = "k", mods = "SHIFT", action = act({ AdjustPaneSize = { "Down", 5 } }) },
			{ key = "l", mods = "SHIFT", action = act({ AdjustPaneSize = { "Left", 5 } }) },
		},
		wezterm_leader = {
			{ key = "Escape", action = "PopKeyTable" },
			{ key = "c", mods = "CTRL", action = "PopKeyTable" },
			{ key = "d", mods = "CTRL", action = "PopKeyTable" },
			{ key = "Space", mods = "CTRL", action = "PopKeyTable" },
			{ key = "Space", mods = "SHIFT|CTRL", action = "PopKeyTable" },

			{ key = "c", mods = "SHIFT", action = act.ReloadConfiguration },

			--------
			-- PANES
			--------
			{ key = "v", action = act({ SplitVertical = { domain = "CurrentPaneDomain" } }) },
			{ key = "v", mods = "CTRL", action = act({ SplitVertical = { domain = "CurrentPaneDomain" } }) },
			-- borizontal 😂
			{ key = "b", action = act({ SplitHorizontal = { domain = "CurrentPaneDomain" } }) },
			{ key = "b", mods = "CTRL", action = act({ SplitHorizontal = { domain = "CurrentPaneDomain" } }) },
			{ key = "f", action = "TogglePaneZoomState" },
			{ key = "f", mods = "CTRL", action = "TogglePaneZoomState" },
			{ key = "h", action = act({ ActivatePaneDirection = "Left" }) },
			{ key = "j", action = act({ ActivatePaneDirection = "Down" }) },
			{ key = "k", action = act({ ActivatePaneDirection = "Up" }) },
			{ key = "l", action = act({ ActivatePaneDirection = "Right" }) },

			-- modes
			{
				key = "r",
				action = act.ActivateKeyTable({ name = "resize", one_shot = false }),
			},
		},
		wezterm = {
			{ key = "w", mods = "CTRL", action = act.CloseCurrentPane({ confirm = true }) },
			{ key = "w", mods = "SHIFT|CTRL", action = act.CloseCurrentPane({ confirm = false }) },
			{ key = "t", mods = "CTRL", action = act({ SpawnTab = "CurrentPaneDomain" }) },
			{ key = "1", mods = "CTRL", action = act({ ActivateTab = 0 }) },
			{ key = "2", mods = "CTRL", action = act({ ActivateTab = 1 }) },
			{ key = "3", mods = "CTRL", action = act({ ActivateTab = 2 }) },
			{ key = "4", mods = "CTRL", action = act({ ActivateTab = 3 }) },
			{ key = "5", mods = "CTRL", action = act({ ActivateTab = 4 }) },
			{ key = "6", mods = "CTRL", action = act({ ActivateTab = 5 }) },
			{ key = "7", mods = "CTRL", action = act({ ActivateTab = 6 }) },
			{ key = "8", mods = "CTRL", action = act({ ActivateTab = 7 }) },
			{ key = "9", mods = "CTRL", action = act({ ActivateTab = 8 }) },
			-- CTRL+TAB and CTRL+SHIFT+TAB to cycle
			{ key = "raw:9", mods = "CTRL", action = act.ActivateTabRelative(1) },
			{ key = "raw:9", mods = "SHIFT|CTRL", action = act.ActivateTabRelative(-1) },

			{ key = "j", mods = "CTRL", action = act.ScrollByLine(-1) },
			{ key = "k", mods = "CTRL", action = act.ScrollByLine(1) },
			{ key = "e", mods = "CTRL", action = act.EmitEvent("scroll-half-up") },
			{ key = "d", mods = "CTRL", action = act.EmitEvent("scroll-half-down") },
		},
		-- typically empty, values are just passed to tmux terminal
		tmux_leader = {},
		-- herdr and herdr_escape are generated from the tmux tables below
		herdr_leader = {},
		tmux = {
			{ key = "w", mods = "CTRL", action = act.SendString("\x17") },
			{ key = "t", mods = "CTRL", action = act.SendString("\x14") },
			{ key = "1", mods = "CTRL", action = act.SendKey({ key = "1", mods = "CTRL" }) },
			{ key = "2", mods = "CTRL", action = act.SendKey({ key = "2", mods = "CTRL" }) },
			{ key = "3", mods = "CTRL", action = act.SendKey({ key = "3", mods = "CTRL" }) },
			{ key = "4", mods = "CTRL", action = act.SendKey({ key = "4", mods = "CTRL" }) },
			{ key = "5", mods = "CTRL", action = act.SendKey({ key = "5", mods = "CTRL" }) },
			{ key = "6", mods = "CTRL", action = act.SendKey({ key = "6", mods = "CTRL" }) },
			{ key = "7", mods = "CTRL", action = act.SendKey({ key = "7", mods = "CTRL" }) },
			{ key = "8", mods = "CTRL", action = act.SendKey({ key = "8", mods = "CTRL" }) },
			{ key = "9", mods = "CTRL", action = act.SendKey({ key = "9", mods = "CTRL" }) },
			-- tmux runs full screen, so WezTerm's scroll keys have nothing to scroll there: pass them on, as for nvim
			{ key = "d", mods = "CTRL", action = act.SendString("\x04") },
			{ key = "e", mods = "CTRL", action = act.SendString("\x05") },
			{ key = "j", mods = "CTRL", action = act.SendString("\x0a") },
			{ key = "k", mods = "CTRL", action = act.SendString("\x0b") },

			-- enter the escape mode to use wezterm non leader commands
			-- CTRL+SHIFT+~
			{ key = "raw:192", mods = "SHIFT|CTRL", action = act.ActivateKeyTable({ name = "tmux_escape" }) },
		},
		tmux_escape = {
			-- used to get back to wezterm
			-- the key/value pairs are a copy of config.key_tables.wezterm except these VVV
			{ key = "Escape", action = "PopKeyTable" },
			{ key = "c", mods = "CTRL", action = "PopKeyTable" },
			{ key = "d", mods = "CTRL", action = "PopKeyTable" },
		},
		nvim_leader = {},
		nvim = {
			{ key = "w", mods = "SHIFT|CTRL", action = act.CloseCurrentPane({ confirm = false }) },
			{ key = "w", mods = "CTRL", action = act.SendKey({ key = "w", mods = "CTRL" }) },
			{ key = "j", mods = "CTRL", action = act.SendKey({ key = "j", mods = "CTRL" }) },
			{ key = "k", mods = "CTRL", action = act.SendKey({ key = "k", mods = "CTRL" }) },
			{ key = "e", mods = "CTRL", action = act.SendKey({ key = "e", mods = "CTRL" }) },
			{ key = "d", mods = "CTRL", action = act.SendKey({ key = "d", mods = "CTRL" }) },
		},
	},
}

--------------
-- COMMON VARS
--------------
-- check for specific processes running in a pane
local tmuxPanes = {}
local herdrPanes = {}
local nvimPanes = {}
-- suppress update notifier by storing the latest line and checking if it has changed
local panesLogicalText = {}
-- scrolling titles for tabs too narrow to show them, key: tab_id, value: { start = ms, loop = bool, overflow, offset }
local tabMarquees = {}
-- the last two hover values format-tab-title got for each tab, key: tab_id, value: { older, newer }
local tabHover = {}
-- panes that rang the bell since they were last focused, key: pane_id, value: { state = a key of ATTENTION, text =
-- shorthand next action from the agent's "**Tab:**" footer field, "" when it gave none }
local paneAttention = {}
-- why an agent rang: ~/.claude/hooks/wezterm-attention.sh writes the state to a file named for its pane, and on a
-- stop the Tab field on a second line. A bell with no file (a shell, another program) shows as done.
local ATTENTION_DIR = wezterm.home_dir .. "/.local/state/wezterm/attention/"
local ATTENTION = {
	-- M365Princess has no red or green: crimson and fern extend it, fern kept clear of the teal mode segment
	blocked = { background = "#DA627D" }, -- blush: a prompt it can't get past without you
	failed = { background = "#C0143C" }, -- crimson: the turn errored (rate limit, auth, server)
	done = { background = "#3F8F4A" }, -- fern: your turn, nothing running
	background = { foreground = "#3F8F4A" }, -- fern text: turn over, background work will wake it, no action needed
}
-- key: window_id, see redraw_tab_bar
local tabBarFrames = {}

-- last run for ease of tracking
local lastRun = { "N/A", "", "" }

--------
-- TABLE
--------

-- Generate the generic key press to route to wezterm or tmux
for _, value in ipairs(config.key_tables.wezterm) do
	table.insert(config.keys, {
		key = value.key,
		mods = value.mods,
		action = act.EmitEvent("check-nolead-" .. value.mods .. "+" .. value.key),
	})
	table.insert(config.key_tables.tmux_escape, {
		key = value.key,
		mods = value.mods,
		action = value.action,
	})
end
for _, value in ipairs(config.key_tables.tmux) do
	local isUnique = true

	for _, value2 in ipairs(config.keys) do
		if (value.key == value2.key) and (value.mods == value2.mods) then
			isUnique = false
			break
		end
	end

	if isUnique then
		table.insert(config.keys, {
			key = value.key,
			mods = value.mods,
			action = act.EmitEvent("check-nolead-" .. value.mods .. "+" .. value.key),
		})
	end
end
-- ctrl+shift is the quick way out to WezTerm from tmux, herdr or nvim (like ctrl+shift+w): ctrl+shift+1..9 always
-- switches WezTerm tabs. phys: matches the key itself, since shift turns 1 into ! on the way in.
for i = 1, 9 do
	table.insert(config.keys, { key = "phys:" .. i, mods = "SHIFT|CTRL", action = act.ActivateTab(i - 1) })
end

-- herdr panes get the tmux tables, except that herdr on Windows ignores the raw control bytes tmux in WSL takes for
-- ctrl+space and ctrl+1..9, so those go as CSI-u key events (ESC [ codepoint ; 5 u). Raw ctrl+w/t/n bytes work as is.
config.key_tables.herdr = {}
for _, value in ipairs(config.key_tables.tmux) do
	local action = value.action
	if value.mods == "CTRL" and string.match(value.key, "^%d$") then
		action = act.SendString("\x1b[" .. string.byte(value.key) .. ";5u")
	elseif value.key == "raw:192" then
		action = act.ActivateKeyTable({ name = "herdr_escape" })
	end
	table.insert(config.key_tables.herdr, { key = value.key, mods = value.mods, action = action })
end
config.key_tables.herdr_escape = {}
for _, value in ipairs(config.key_tables.tmux_escape) do
	table.insert(config.key_tables.herdr_escape, value)
end

for _, value in ipairs(config.key_tables.nvim) do
	local isUnique = true

	for _, value2 in ipairs(config.keys) do
		if (value.key == value2.key) and (value.mods == value2.mods) then
			isUnique = false
			break
		end
	end

	if isUnique then
		table.insert(config.keys, {
			key = value.key,
			mods = value.mods,
			action = act.EmitEvent("check-nolead-" .. value.mods .. "+" .. value.key),
		})
	end
end

-- Multikey the leader keys so we can send it to lastKey
for k, value in pairs(config.key_tables) do
	if string.match(k, "_leader") then
		config.key_tables[k] = {}
		for _, value2 in ipairs(value) do
			local key, mods, action = value2.key, value2.mods, value2.action
			local event = "emit-" .. (mods or "") .. "+" .. key
			table.insert(config.key_tables[k], {
				key = key,
				mods = mods,
				-- action = action
				action = act.Multiple({
					wezterm.action_callback(function(window, pane)
						lastRun = { k, mods or "", key }
					end),
					action,
				}),
			})
		end
	end
	-- TODO also add escape
end

---------
-- EVENTS
---------

local function basename(s)
	return string.gsub(s, "(.*[/\\])(.*)", "%2")
end

local function is_in_tmux_pane(pane_id)
	return tmuxPanes[pane_id] ~= nil
end

local function is_in_nvim_pane(pane)
	local pname = pane:get_foreground_process_name()
	local by_process = false
	if pname ~= nil then
		local base = basename(pname)
		by_process = string.match(base, "vim") or string.match(base, "nvim")
	end
	-- either attempt to use process name or deduce by iterm2
	wezterm.log_info(nvimPanes, pane:pane_id())
	return by_process or nvimPanes[pane:pane_id()] ~= nil
end

local function is_in_herdr_pane(pane_id)
	return herdrPanes[pane_id] ~= nil
end

wezterm.on("window-config-reloaded", function(window, pane)
	wezterm.log_info("Configuration reloaded!")
end)

local MARQUEE_STEP_MS = 100
local MARQUEE_PAUSE_MS = 500

local function now_ms()
	return tonumber(wezterm.time.now():format("%s%.3f")) * 1000
end

-- cells a title has scrolled `elapsed` ms after it started: pause, one cell per step, then hold at the end, or with
-- `loop` pause there and start over
local function marquee_offset(elapsed, overflow, loop)
	if loop then
		elapsed = elapsed % (2 * MARQUEE_PAUSE_MS + overflow * MARQUEE_STEP_MS)
	end
	return math.min(overflow, math.max(0, (elapsed - MARQUEE_PAUSE_MS) // MARQUEE_STEP_MS))
end

-- a hover marquee outlives the hover (see format-tab-title), so only a still-hovered one counts
local function marquee_due(window)
	local now = now_ms()
	for _, tab in ipairs(window:mux_window():tabs()) do
		local marquee = tabMarquees[tab:tab_id()]
		if
			marquee ~= nil
			and (marquee.loop or tabHover[tab:tab_id()][2])
			and marquee_offset(now - marquee.start, marquee.overflow, marquee.loop) ~= marquee.offset
		then
			return true
		end
	end
	return false
end

-- wezterm rebuilds the tab bar (calling format-tab-title) on events, not on a timer. Changing the status text is
-- one such event, so flip the unused left status between two strings that both render as nothing. The flag is per
-- window: an unchanged status is a no-op.
local function redraw_tab_bar(window)
	local id = window:window_id()
	tabBarFrames[id] = not tabBarFrames[id]
	window:set_left_status(tabBarFrames[id] and "\x1b[0m" or "")
end

-- display-only shorthand that saves cells; the lists live in ~/.wezterm/tab_shorthand.lua
local SHORTHAND = require("tab_shorthand")

local function shorthand(text)
	for _, pair in ipairs(SHORTHAND.symbols) do
		text = text:gsub(pair[1]:gsub("%p", "%%%0"), pair[2])
	end
	text = " " .. text .. " "
	for _, pair in ipairs(SHORTHAND.words) do
		for _, word in ipairs({ pair[1], (pair[1]:gsub("^%l", string.upper)) }) do
			text = text:gsub("([%s(])" .. word .. "([%s,.;:!?)])", "%1" .. pair[2] .. "%2")
		end
	end
	return text:sub(2, -2)
end

-- which attention segments a tab draws and how wide; pure, so it lives in ~/.wezterm/tab_segments.lua
local TAB_SEGMENTS = require("tab_segments")

-- the goal gives way to the tail (the next action), which is the part to act on
local function fit_goal(goal, tail, width)
	if wezterm.column_width(goal) + wezterm.column_width(tail) <= width then
		return goal .. tail
	end
	local room = width - wezterm.column_width(tail) - 1
	if room < 1 then
		return (tail:gsub("^%s+", ""))
	end
	return wezterm.truncate_right(goal, room) .. "…" .. tail
end

local function tab_title(tab_info)
	local title = tab_info.tab_title
	-- if the tab title is explicitly set, take that
	if title and #title > 0 then
		return title
	end
	-- Otherwise, use the title from the active pane
	-- in that tab
	return tab_info.active_pane.title
end

wezterm.on("format-tab-title", function(tab, tabs, panes, config, hover, max_width)
	local prefix = ""
	local suffix = ""
	local title = tab_title(tab)
	local foreground = nil
	local background = nil

	-- wezterm formats each tab twice per redraw: first with hover = false to measure it, then with the real hover. So
	-- whether the previous redraw hovered this tab is the value from two calls back.
	local hoverCalls = tabHover[tab.tab_id] or { false, false }
	local hoveredBefore = hoverCalls[1]
	tabHover[tab.tab_id] = { hoverCalls[2], hover }

	local process = basename(title)
	local muxTab = wezterm.mux.get_tab(tab.tab_id)
	if muxTab == nil then
		return " " .. (tab.tab_index + 1) .. ": " .. tab_title(tab) .. " "
	end
	local actualPanes = muxTab:panes_with_info()

	for _, pane in ipairs(actualPanes) do
		if pane.is_zoomed then
			prefix = "[f] "
			foreground = "#FFFFFF"
			background = "#FCA17D"

			if tab.is_active then
				background = "#FF7F4D"
			end
		end
		local panePane
		-- pcall this, since it is possible for .pane to fail try to grab it from mux after we've deleted it
		local status, err = pcall(function()
			panePane = pane.pane
			-- If we change fontsize or any other action that modifies lines but not logically, don't mark as updated
			if
				panePane ~= nil
				-- TODO, some programs that should provide update use this altscreen char and so we need to find alternative way
				-- (panePane:is_alt_screen_active() ~= true) and -- nvim/less shouldn't have updates to report, this is just logical line change
				and panesLogicalText[panePane:pane_id()] ~= panePane:get_logical_lines_as_text(2)
				and panePane:has_unseen_output()
			then
				-- this works OK for increase/decrease font size in plain terminals, subterminals like nvim will still fail
				-- background = "#DA627D"
				-- @codyduong disabled because this was annoying -2024/10/21
			end
		end)
		if not status then
			wezterm.log_info(err)
			goto continue
		end
		-- check if we are in tmux
		if panePane then
			local inTmux = false
			local inHerdr = false
			local status, err = pcall(function()
				local vars = panePane:get_user_vars()
				inTmux = vars["TMUX"] == "1" and true or false
				inHerdr = vars["HERDR"] == "1" and true or false
			end)
			if not status then
				wezterm.log_warn(err)
				goto continue
			end
			if inTmux then
				foreground = "#FFFFFF"
				background = "#86BBD8"
				-- it is possible that we accidentally refreshed the config, in this case add back tmuxPane
				local paneId = panePane:pane_id()
				if not is_in_tmux_pane(paneId) then
					wezterm.log_info("Found orphaned tmux pane: " .. paneId .. ", adding back!")
					tmuxPanes[paneId] = panePane
				end
			end
			if inHerdr and not is_in_herdr_pane(panePane:pane_id()) then
				herdrPanes[panePane:pane_id()] = panePane
			end
		end
		::continue::
	end

	-- an agent's attention clears when its pane is focused, not when its tab is opened, so a second agent in the tab
	-- keeps its colour until you look at it
	local attentionPanes = {}
	for _, pane in ipairs(actualPanes) do
		local ok, paneId = pcall(function()
			return pane.pane:pane_id()
		end)
		if ok then
			-- an agent's mark lasts until it works again (see update-status); a plain bell's clears once you look
			local marked = paneAttention[paneId]
			if tab.is_active and pane.is_active and marked ~= nil and not marked.agent then
				paneAttention[paneId] = nil
			end
			local attention = paneAttention[paneId]
			table.insert(attentionPanes, {
				pane_id = paneId,
				index = pane.index + 1,
				state = attention and attention.state,
				text = attention and attention.text or "",
			})
		end
	end
	table.sort(attentionPanes, function(a, b)
		return a.index < b.index
	end)

	prefix = " " .. tab.tab_index + 1 .. ": " .. prefix
	suffix = suffix .. " "

	-- the active tab and a hovered tab show the full title, the rest only the process name
	if not (hover or tab.is_active) then
		title = process
	end

	-- a crowded tab bar can leave no room past the prefix
	local width = math.max(1, max_width - wezterm.column_width(prefix) - wezterm.column_width(suffix))
	local waiting = {}
	for _, pane in ipairs(attentionPanes) do
		if pane.state ~= nil then
			table.insert(waiting, pane)
		end
	end
	-- a tab with several panes waiting on you draws one segment per such pane, in pane order, each starting with the
	-- pane's number, which says where it is. ▸ separates number and text because the shorthand makes →
	-- of "then" and "->". Hovering spreads the width evenly over the segments.
	if #waiting > 1 then
		local segments = TAB_SEGMENTS.segments(attentionPanes, width, hover, wezterm.column_width)
		-- no title to scroll, and a stale marquee would keep asking for redraws
		tabMarquees[tab.tab_id] = nil
		local format = {}
		local function paint(fg, bg)
			table.insert(format, "ResetAttributes")
			if fg ~= nil then
				table.insert(format, { Foreground = { Color = fg } })
			end
			if bg ~= nil then
				table.insert(format, { Background = { Color = bg } })
			end
		end
		paint(foreground, background)
		table.insert(format, { Text = prefix })
		for i, segment in ipairs(segments) do
			if i > 1 then
				paint(foreground, background)
				table.insert(format, { Text = " " })
			end
			local style = ATTENTION[segment.state]
			paint(style.foreground or "#FFFFFF", style.background or background)
			-- the last segment's colour runs through the trailing space to the tab's edge
			table.insert(format, { Text = segment.label .. (i == #segments and suffix or "") })
		end
		return format
	end

	-- one pane waiting colours the whole tab and shows its goal (the agent pane's title, which need not be the active
	-- split) before its next action; hovering scrolls the whole line
	-- the tab number keeps the tab's own colours, so two marked tabs side by side still read as two
	local attentionStyle
	if #waiting == 1 then
		local agent = waiting[1]
		attentionStyle = ATTENTION[agent.state]
		local agentPane = wezterm.mux.get_pane(agent.pane_id)
		local goal = agentPane and shorthand(agentPane:get_title()) or shorthand(tab_title(tab))
		-- a plain bell, or a reply without a Tab field, has no next action to show
		local tail = agent.text ~= "" and " ▸ " .. agent.text or ""
		if hover then
			title = goal .. tail
		else
			title = fit_goal(goal, tail, width)
		end
	else
		title = shorthand(title)
	end
	local overflow = wezterm.column_width(title) - width
	local marquee = tabMarquees[tab.tab_id]
	if overflow <= 0 or not (hover or tab.is_active) then
		-- the measuring call (hover = false) must not end a hover marquee
		if marquee ~= nil and (marquee.loop or hover) then
			tabMarquees[tab.tab_id] = nil
		end
		if overflow > 0 then
			title = wezterm.truncate_right(title, width - 1) .. "…"
		end
	else
		-- hovering plays the title once (hover off and on to replay), the active tab loops it
		local loop = not hover
		-- keep the clock when only the text changes: agents animate a spinner in their title
		if marquee == nil or marquee.loop ~= loop or (hover and not hoveredBefore) then
			marquee = { start = now_ms(), loop = loop }
			tabMarquees[tab.tab_id] = marquee
		end
		local offset = marquee_offset(now_ms() - marquee.start, overflow, loop)
		marquee.overflow = overflow
		marquee.offset = offset
		local shown = wezterm.truncate_left(title, wezterm.column_width(title) - offset)
		if offset < overflow then
			shown = wezterm.truncate_right(shown, width - 1) .. "…"
		end
		title = shown
	end

	-- title = " " .. (tab.tab_index == tab.tab_id and tab.tab_index or (tab.tab_index .. "#" .. tab.tab_id)) .. ": " .. title .. " "

	local format = {}

	if foreground ~= nil then
		table.insert(format, { Foreground = { Color = foreground } })
	end
	if background ~= nil then
		table.insert(format, { Background = { Color = background } })
	end
	if attentionStyle == nil then
		table.insert(format, { Text = prefix .. title .. suffix })
		return format
	end
	table.insert(format, { Text = prefix })
	table.insert(format, { Foreground = { Color = attentionStyle.foreground or "#FFFFFF" } })
	if (attentionStyle.background or background) ~= nil then
		table.insert(format, { Background = { Color = attentionStyle.background or background } })
	end
	-- the colour runs through the trailing space to the tab's edge
	table.insert(format, { Text = title .. suffix })

	return format
end)

wezterm.on("format-window-title", function(tab, pane, tabs, panes, config)
	local zoomed = ""
	if tab.active_pane.is_zoomed then
		zoomed = "[🔎] "
	end

	local index = ""
	if #tabs > 1 then
		index = string.format("[%d/%d] ", tab.tab_index + 1, #tabs)
	end

	return zoomed .. index .. tab.active_pane.title
end)

wezterm.on("user-var-changed", function(window, pane, name, value)
	local paneId = pane:pane_id()

	if name == "TMUX" and value == "1" then
		tmuxPanes[paneId] = pane
		return
	elseif name == "TMUX" then
		tmuxPanes[paneId] = nil
		return
	end

	if name == "HERDR" and value == "1" then
		herdrPanes[paneId] = pane
		return
	elseif name == "HERDR" then
		herdrPanes[paneId] = nil
		return
	end

	wezterm.log_info(pane, name, value)
	
	if (name == "NVIM" and value == "1") then
	  nvimPanes[paneId] = pane
	  return
	elseif  (name == "NVIM") then
	  nvimPanes[paneId] = nil
	  return
	end
end)

wezterm.on("check-pane", function(window, pane)
	local paneId = pane:pane_id()
	if is_in_nvim_pane(pane) then
		window:perform_action(act.ActivateKeyTable({ name = "nvim_leader" }), pane)
	elseif is_in_tmux_pane(paneId) then
		-- by default suppress key presses
		window:perform_action(act.SendString("\x00"), pane)
		window:perform_action(act.ActivateKeyTable({ name = "tmux_leader" }), pane)
	elseif is_in_herdr_pane(paneId) then
		-- herdr's prefix is ctrl+space to match tmux, sent as a CSI-u key event (see the herdr table)
		window:perform_action(act.SendString("\x1b[32;5u"), pane)
		window:perform_action(act.ActivateKeyTable({ name = "herdr_leader" }), pane)
	else
		window:perform_action(act.ActivateKeyTable({ name = "wezterm_leader" }), pane)
	end
end)

-- dynamically generate a bunch of events
for _, value in ipairs(config.keys) do
	local actionstr = value.mods .. "+" .. value.key
	wezterm.on("check-nolead-" .. value.mods .. "+" .. value.key, function(window, pane)
		lastRun = { "", value.mods, value.key }

		if is_in_nvim_pane(pane) then
			wezterm.log_info("attempting nvim action: " .. value.mods .. "+" .. value.key)
			-- attempt to find the nvim action
			local nvim_action = (function()
				for _, value2 in ipairs(config.key_tables.nvim) do
					if (value2.key == value.key) and (value2.mods == value.mods) then
						return value2.action
					end
				end
				return nil
			end)()
			if nvim_action then
				wezterm.log_info("using nvim action: " .. actionstr)
				lastRun[1] = "nvim"
				window:perform_action(nvim_action, pane)
				return
			else
				wezterm.log_warn("unable to find nvim action")
			end
		end

		local mux = is_in_tmux_pane(pane:pane_id()) and "tmux" or is_in_herdr_pane(pane:pane_id()) and "herdr" or nil
		if mux then
			wezterm.log_info("attempting " .. mux .. " action: " .. actionstr)
			-- attempt to find the tmux or herdr action
			local mux_action = (function()
				for _, value2 in ipairs(config.key_tables[mux]) do
					if (value2.key == value.key) and (value2.mods == value.mods) then
						return value2.action
					end
				end
				return nil
			end)()
			if mux_action then
				wezterm.log_info("using " .. mux .. " action: " .. actionstr)
				lastRun[1] = mux
				window:perform_action(mux_action, pane)
				return
			else
				wezterm.log_warn("unable to find " .. mux .. " action")
			end
		end

		-- attempt to find the wezterm action
		wezterm.log_info("attempting wezterm action: " .. actionstr)
		local wezterm_action = (function()
			for _, value2 in ipairs(config.key_tables.wezterm) do
				if (value2.key == value.key) and (value2.mods == value.mods) then
					return value2.action
				end
			end
			return nil
		end)()
		if wezterm_action then
			wezterm.log_info("using wezterm action: " .. actionstr)
			lastRun[1] = "wezterm"
			window:perform_action(wezterm_action, pane)
			return
		else
			wezterm.log_warn("unable to find wezterm action")
		end

		wezterm.log_info("using default action: " .. actionstr)
		-- this can cause infinite loops if we are not careful... notably we should exhaust all options above
		-- window:perform_action(value.action)
	end)
end

wezterm.on("update-right-status", function(window, pane)
	local cells = {}

	local LEFT_ARROW = utf8.char(0xe0b3)
	local SOLID_LEFT_ARROW = utf8.char(0xe0b2)

	local colors = {
		-- https://github.com/JanDeDobbeleer/oh-my-posh/blob/main/themes/M365Princess.omp.json
		white = "#FFFFFF",
		tan = "#CC3802",
		teal = "#047E84",
		plum = "#9A348E",
		blush = "#DA627D",
		salmon = "#FCA17D",
		sky = "#86BBD8",
		teal_blue = "#33658A",
	}
	local text_fg = "#FFFFFF"

	-- last key pressed

	local mods, key = lastRun[2], lastRun[3]
	mods = mods:gsub("|", ""):gsub("CTRL", "C"):gsub("SHIFT", "S")

	-- ⍰ Mode
	-- local PLACEHOLDER = utf8.char(9072)

	-- wezterm.log_info(mods .. key)
	local key_table = window:active_key_table()
	local name = key_table or lastRun[1] or ""
	name = string.gsub(name, "_leader", "+")
	table.insert(cells, { Foreground = { Color = text_fg } })
	local isPlussed = string.match(name, "+")
	name = (isPlussed and name or (name .. " "))

	if not key_table then
		table.insert(cells, { Background = { Color = colors["teal"] } })
		table.insert(cells, {
			Text = " M: " .. wezterm.pad_left("normal", 8) .. " ",
		})
	else
		table.insert(cells, { Background = { Color = colors["teal"] } })
		table.insert(cells, {
			Text = " M: " .. wezterm.pad_left(name, 8) .. " ",
		})
	end

	if isPlussed then
		table.insert(cells, { Background = { Color = colors["teal_blue"] } })
		table.insert(cells, {
			Text = " L: " .. wezterm.pad_left(name .. mods .. (mods ~= "" and "-" or "") .. key, 14) .. " ",
		})
	else
		table.insert(cells, { Background = { Color = colors["teal_blue"] } })
		table.insert(cells, {
			Text = " N: " .. wezterm.pad_left(name .. mods .. (mods ~= "" and "-" or "") .. key, 14) .. " ",
		})
	end

	window:set_right_status(wezterm.format(cells))
end)

-- the hooks mark a pane "working" again when Claude resumes (UserPromptSubmit, PostToolUse, SessionEnd), with the
-- hook's start time on the second line. They run async, so they can't ring the bell: look at the marked panes' state
-- files instead, twice a second at most. A "working" that started before the mark is a late hook from the previous
-- turn, not a resume, so it only gets deleted.
local workingCheckedAt = 0
local function clear_working()
	local now = now_ms()
	if now - workingCheckedAt < 500 then
		return false
	end
	workingCheckedAt = now
	local cleared = false
	for paneId, marked in pairs(paneAttention) do
		if wezterm.mux.get_pane(paneId) == nil then
			-- there is no pane-closed event to clear a closed pane's entry
			paneAttention[paneId] = nil
			cleared = true
		elseif marked.agent then
			local path = ATTENTION_DIR .. paneId
			local file = io.open(path)
			if file ~= nil then
				local state = file:read("l")
				-- a "working" without a start time (an older hook) clears, as it did before stamps
				local startedAt = tonumber(file:read("l") or "") or math.huge
				file:close()
				if state == "working" then
					os.remove(path)
					if startedAt >= marked.at then
						paneAttention[paneId] = nil
						cleared = true
					end
				end
			end
		end
	end
	return cleared
end

wezterm.on("update-status", function(window, pane)
	if clear_working() then
		-- the cleared pane can be in any window
		for _, gui in ipairs(wezterm.gui.gui_windows()) do
			redraw_tab_bar(gui)
		end
	elseif window:is_focused() and marquee_due(window) then
		redraw_tab_bar(window)
	end
end)

-- agents ring the bell when they stop or need input (the hooks in ~/.claude/settings.json). Every window gets this
-- event; the one holding the pane takes the state file, so a later plain bell in that pane reads as done.
wezterm.on("bell", function(window, pane)
	local tab = pane:tab()
	if tab == nil or tab:window():window_id() ~= window:window_id() then
		return
	end
	local path = ATTENTION_DIR .. pane:pane_id()
	local state, nextAction = "done", ""
	local file = io.open(path)
	if file ~= nil then
		state, nextAction = file:read("a"):match("^([^\n]*)\n?(.-)%s*$")
		file:close()
		os.remove(path)
	end
	-- "working" never rings the bell, so finding it here means it was left by an earlier resume: a plain bell
	local agent = file ~= nil and state ~= "working"
	-- marked even while you look at it: only acting on it (the agent working again) clears an agent's mark
	paneAttention[pane:pane_id()] = {
		state = agent and ATTENTION[state] and state or "done",
		text = agent and shorthand(nextAction) or "",
		agent = agent,
		at = now_ms(),
	}
	redraw_tab_bar(window)
end)

wezterm.on("scroll-half-up", function(window, pane)
	local dims = pane:get_dimensions()
	local rows = dims.viewport_rows
	for _ = 1, rows // 2, 1 do
		wezterm.sleep_ms(1)
		window:perform_action(act.ScrollByLine(-1), pane)
	end
end)

wezterm.on("scroll-half-down", function(window, pane)
	local dims = pane:get_dimensions()
	local rows = dims.viewport_rows
	for _ = 1, rows // 2, 1 do
		wezterm.sleep_ms(1)
		window:perform_action(act.ScrollByLine(1), pane)
	end
end)

wezterm.on("pane-closed", function(pane)
	local paneId = pane:pane_id()
	tmuxPanes[paneId] = nil
	herdrPanes[paneId] = nil
	nvimPanes[paneId] = nil
	panesLogicalText[paneId] = nil
	paneAttention[paneId] = nil
end)

wezterm.on("disable-unseen-temp", function(window, pane)
	local tabs = window:mux_window():tabs_with_info()
	-- Iterate through all tabs/panes and store their latest text
	for _, tab in ipairs(tabs) do
		for _, pane2 in ipairs(tab.tab:panes_with_info()) do
			panesLogicalText[pane2.pane:pane_id()] = pane2.pane:get_logical_lines_as_text(2)
		end
	end
	-- for k, p in ipairs(panesLogicalText) do
	--   wezterm.log_info(p)
	-- end
end)

return config
