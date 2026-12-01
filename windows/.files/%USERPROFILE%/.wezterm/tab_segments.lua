-- Which attention segments a tab title draws, loaded by ~/.wezterm.lua with require("tab_segments"). Pure: no wezterm
-- API, so it runs under plain lua; the caller passes the column-width function (wezterm.column_width).
--
-- Segments run in pane order and each starts with its pane's number, so segment 2 is always the second pane. Space
-- goes to urgency: the most urgent pane gets its full text first, the others shrink to their number once the width
-- runs out. Hovering divides the width evenly instead. Panes with no state draw nothing.

local M = {}

-- lower is more urgent
local URGENCY = { failed = 1, blocked = 2, done = 3, background = 4 }

-- `text` cut to at most `width` columns with an ellipsis, "" when no cut fits
local function truncate(text, width, column_width)
	local ellipsis = "…"
	local room = width - column_width(ellipsis)
	if room < 0 then
		return ""
	end
	local out = ""
	for _, code in utf8.codes(text) do
		local char = utf8.char(code)
		if column_width(out .. char) > room then
			break
		end
		out = out .. char
	end
	return out .. ellipsis
end

-- `<n>▸<text>`, or `<n>` for a pane with no text
local function full_label(pane)
	if pane.text == "" then
		return tostring(pane.index)
	end
	return pane.index .. "▸" .. pane.text
end

-- the full label if it fits in `room` columns, else `<n>▸<cut text>`, else `<n>` when not even two columns of text fit
local function fit_label(pane, room, column_width)
	local full = full_label(pane)
	if column_width(full) <= room then
		return full
	end
	local head = pane.index .. "▸"
	local text_room = room - column_width(head)
	if text_room < 2 then
		return tostring(pane.index)
	end
	return head .. truncate(pane.text, text_room, column_width)
end

-- panes: list in pane_index order of { index = 1-based pane number, state = failed|blocked|done|background or nil,
-- text = the pane's short next action }. width: columns for all segments plus the one-space gap between neighbours.
-- Returns the segments to draw, in pane order, as { index, state, label }. A pane past the width is dropped, least
-- urgent first, so the total never exceeds `width`.
function M.segments(panes, width, hover, column_width)
	local by_urgency = {}
	for position, pane in ipairs(panes) do
		if pane.state ~= nil then
			table.insert(by_urgency, { pane = pane, position = position })
		end
	end
	table.sort(by_urgency, function(a, b)
		local ua, ub = URGENCY[a.pane.state], URGENCY[b.pane.state]
		if ua ~= ub then
			return ua < ub
		end
		return a.position < b.position
	end)

	-- keep the most urgent panes whose numbers and gaps fit
	local kept, used = {}, 0
	for _, entry in ipairs(by_urgency) do
		local cost = (#kept > 0 and 1 or 0) + column_width(tostring(entry.pane.index))
		if used + cost <= width then
			used = used + cost
			table.insert(kept, entry)
		end
	end
	if #kept == 0 then
		return {}
	end
	local spare = width - used

	local labels = {}
	if hover then
		-- the room beyond the numbers is split evenly, the odd columns going to the earliest panes
		local each, odd = spare // #kept, spare % #kept
		table.sort(kept, function(a, b)
			return a.position < b.position
		end)
		for i, entry in ipairs(kept) do
			local room = column_width(tostring(entry.pane.index)) + each + (i <= odd and 1 or 0)
			labels[entry.position] = fit_label(entry.pane, room, column_width)
		end
	else
		-- most urgent first: its full text, cut if even that does not fit; each next one gets its full text while room
		-- lasts, then the rest stay numbers
		local out_of_room = false
		for i, entry in ipairs(kept) do
			local number = tostring(entry.pane.index)
			local shown = number
			if not out_of_room then
				local room = column_width(number) + spare
				if column_width(full_label(entry.pane)) <= room then
					shown = full_label(entry.pane)
				else
					out_of_room = true
					if i == 1 then
						shown = fit_label(entry.pane, room, column_width)
					end
				end
			end
			labels[entry.position] = shown
			spare = spare - (column_width(shown) - column_width(number))
		end
	end

	local out = {}
	for position, pane in ipairs(panes) do
		if labels[position] then
			table.insert(out, { index = pane.index, state = pane.state, label = labels[position] })
		end
	end
	return out
end

return M
