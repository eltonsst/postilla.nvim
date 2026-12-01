local groups = require("postilla.groups")
local icons = require("postilla.icons")

local M = {}

local STATUS_HIGHLIGHT = {
	A = "PostillaPanelAdded",
	M = "PostillaPanelChanged",
	R = "PostillaPanelChanged",
	D = "PostillaPanelRemoved",
}

local function display_width(text)
	return vim.fn.strdisplaywidth(text)
end

local function segments_width(segments)
	local width = 0
	for _, segment in ipairs(segments) do
		width = width + display_width(segment[1])
	end
	return width
end

--- Shorten a directory path from the left to fit max_width columns. It cuts
--- at "/" where it can, so the deepest directories stay readable: files in
--- one repository often share a long prefix, and the end tells them apart.
function M.shorten_path(path, max_width)
	if display_width(path) <= max_width then
		return path
	end
	if max_width <= 1 then
		return max_width == 1 and "…" or ""
	end

	local segments = vim.split(path, "/", { plain = true })
	local kept
	for index = #segments, 1, -1 do
		local candidate = kept and (segments[index] .. "/" .. kept) or segments[index]
		if display_width("…/" .. candidate) > max_width then
			break
		end
		kept = candidate
	end
	if kept then
		return "…/" .. kept
	end

	-- Not even the last directory fits: keep the end of it.
	local last = segments[#segments]
	local length = vim.fn.strchars(last)
	return "…" .. vim.fn.strcharpart(last, length - (max_width - 1), max_width - 1)
end

local function shorten_end(text, max_width)
	if display_width(text) <= max_width then
		return text
	end
	if max_width <= 1 then
		return "…"
	end

	local shortened = text
	while display_width(shortened) > max_width - 1 do
		shortened = vim.fn.strcharpart(shortened, 0, vim.fn.strchars(shortened) - 1)
	end
	return shortened .. "…"
end

-- File-type icon from mini.icons or nvim-web-devicons, when one is installed
-- and the icons option allows it.
local function file_icon(name)
	if not icons.get().filetype then
		return nil
	end

	local mini_icons = rawget(_G, "MiniIcons")
	if mini_icons then
		local ok, icon, highlight = pcall(mini_icons.get, "file", name)
		if ok and icon then
			return icon, highlight
		end
	end

	local ok, devicons = pcall(require, "nvim-web-devicons")
	if ok then
		local icon, highlight = devicons.get_icon(name, nil, { default = true })
		if icon then
			return icon, highlight
		end
	end

	return nil
end

-- A file line, like a pull-request file list: state, status, icon, the file
-- name, its directory dimmed, and the comment and line counts aligned on the
-- right when the panel width is known.
local function file_segments(file, options)
	local symbols = icons.get()
	local is_current = options.current == file.path
	local state_width = math.max(display_width(symbols.current), display_width(symbols.reviewed))
	local state = (is_current and symbols.current) or (file.reviewed and symbols.reviewed) or ""

	local name = vim.fs.basename(file.path)
	local directory = vim.fs.dirname(file.path)
	if directory == "." then
		directory = ""
	end

	local left = {
		{
			state .. string.rep(" ", state_width - display_width(state)),
			is_current and "PostillaPanelCurrent" or "PostillaPanelReviewed",
		},
		{ " " },
		{ file.status, STATUS_HIGHLIGHT[file.status] },
		{ " " },
	}
	local icon, icon_highlight = file_icon(name)
	if icon then
		table.insert(left, { icon, icon_highlight })
		table.insert(left, { " " })
	end

	local right = {}
	local function push_right(text, highlight, gap)
		if #right > 0 then
			table.insert(right, { gap })
		end
		table.insert(right, { text, highlight })
	end

	local comment_count = options.comment_count and options.comment_count(file) or 0
	if comment_count > 0 then
		push_right(string.format("%s %d", symbols.comment, comment_count), "PostillaPanelComments", "  ")
	end
	if file.binary then
		push_right("binary", "PostillaPanelReviewed", "  ")
	else
		if (file.added or 0) > 0 then
			push_right(string.format("+%d", file.added), "PostillaPanelAdded", "  ")
		end
		if (file.removed or 0) > 0 then
			push_right(
				string.format("-%d", file.removed),
				"PostillaPanelRemoved",
				(file.added or 0) > 0 and " " or "  "
			)
		end
	end

	local width = options.width
	local right_width = #right > 0 and segments_width(right) + 2 or 0
	if width then
		name = shorten_end(name, math.max(width - segments_width(left) - right_width, 1))
	end
	local name_highlight = (file.reviewed and "PostillaPanelReviewed") or (is_current and "PostillaPanelCurrent") or nil
	table.insert(left, { name, name_highlight })

	if directory ~= "" then
		local path = directory
		if width then
			local room = width - segments_width(left) - 2 - right_width
			path = room >= 3 and M.shorten_path(directory, room) or ""
		end
		if path ~= "" then
			table.insert(left, { "  " .. path, "PostillaPanelPath" })
		end
	end

	if #right > 0 then
		local padding = width and math.max(width - segments_width(left) - segments_width(right), 2) or 2
		table.insert(left, { string.rep(" ", padding) })
		vim.list_extend(left, right)
	end

	return left
end

local function group_segments(group, files, collapsed)
	local reviewed = 0
	for _, file in ipairs(files) do
		if file.reviewed then
			reviewed = reviewed + 1
		end
	end

	return {
		{ (collapsed and icons.get().collapsed or icons.get().expanded) .. " ", "PostillaPanelGroup" },
		{ groups.LABELS[group] or group, "PostillaPanelGroup" },
		{ string.format("  %d/%d", reviewed, #files), "PostillaPanelReviewed" },
	}
end

--- Build the panel content. Returns the lines, their highlights as
--- { line, start_col, end_col, group } with 0-based byte columns, a map from
--- line number to file, and a map from line number to group name for the
--- group headings.
---
--- options.grouped puts the files under a heading per group,
--- options.collapsed names the groups whose files are not listed, and
--- options.width is the width the lines are fitted to.
function M.render(files, options)
	options = options or {}
	local lines = {}
	local highlights = {}
	local line_files = {}
	local line_groups = {}

	local function add_line(segments)
		local text = ""
		for _, segment in ipairs(segments) do
			local start_col = #text
			text = text .. segment[1]
			if segment[2] then
				table.insert(highlights, { #lines, start_col, #text, segment[2] })
			end
		end
		table.insert(lines, text)
	end

	if options.grouped then
		local by_group = {}
		for _, file in ipairs(files) do
			local group = file.group or "implementation"
			by_group[group] = by_group[group] or {}
			table.insert(by_group[group], file)
		end

		for _, group in ipairs(groups.ORDER) do
			local group_files = by_group[group]
			if group_files then
				local collapsed = options.collapsed and options.collapsed[group] == true
				add_line(group_segments(group, group_files, collapsed))
				line_groups[#lines] = group

				if not collapsed then
					for _, file in ipairs(group_files) do
						add_line(file_segments(file, options))
						line_files[#lines] = file
					end
				end
			end
		end
	else
		for _, file in ipairs(files) do
			add_line(file_segments(file, options))
			line_files[#lines] = file
		end
	end

	if #lines == 0 then
		table.insert(lines, options.empty_text or "  No changed files")
	end

	return lines, highlights, line_files, line_groups
end

function M.define_highlights()
	local links = {
		PostillaPanelAdded = "Added",
		PostillaPanelChanged = "Changed",
		PostillaPanelRemoved = "Removed",
		PostillaPanelReviewed = "Comment",
		PostillaPanelCurrent = "Title",
		PostillaPanelComments = "DiagnosticInfo",
		PostillaPanelGroup = "Directory",
		PostillaPanelPath = "Comment",
	}

	for group, target in pairs(links) do
		vim.api.nvim_set_hl(0, group, { link = target, default = true })
	end
end

return M
