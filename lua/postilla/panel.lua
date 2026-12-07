local groups = require("postilla.groups")
local icons = require("postilla.icons")
local text = require("postilla.text")

local M = {}

-- Modified is the usual case, so it stays quiet and the rarer added,
-- deleted, and renamed files stand out.
local STATUS_HIGHLIGHT = {
	A = "PostillaPanelAdded",
	M = "PostillaPanelDim",
	R = "PostillaPanelChanged",
	D = "PostillaPanelRemoved",
}

local display_width = text.width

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
	local ellipsis = icons.get().ellipsis
	local ellipsis_width = display_width(ellipsis)
	if max_width <= ellipsis_width then
		return vim.fn.strcharpart(ellipsis, 0, math.max(max_width, 0))
	end

	local segments = vim.split(path, "/", { plain = true })
	local kept
	for index = #segments, 1, -1 do
		local candidate = kept and (segments[index] .. "/" .. kept) or segments[index]
		if display_width(ellipsis .. "/" .. candidate) > max_width then
			break
		end
		kept = candidate
	end
	if kept then
		return ellipsis .. "/" .. kept
	end

	-- Not even the last directory fits: keep the end of it.
	local last = segments[#segments]
	local room = max_width - ellipsis_width
	local length = vim.fn.strchars(last)
	return ellipsis .. vim.fn.strcharpart(last, length - room, room)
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

-- The comment count of a file, with the stale symbol when one of its
-- comments no longer matches the code, since those block the export.
local function comment_cell(file, options)
	local count = options.comment_count and options.comment_count(file) or 0
	if count == 0 then
		return "", nil
	end
	local symbols = icons.get()
	local stale = options.stale_count and options.stale_count(file) or 0
	if stale > 0 then
		return string.format("%s %d", symbols.stale, count), "PostillaPanelStale"
	end
	return string.format("%s %d", symbols.comment, count), "PostillaPanelComments"
end

local function count_cells(file)
	local added = (file.added or 0) > 0 and ("+" .. file.added) or ""
	local removed = (file.removed or 0) > 0 and ("-" .. file.removed) or ""
	return added, removed
end

local function counts_width(widths)
	local gap = (widths.added > 0 and widths.removed > 0) and 1 or 0
	return widths.added + gap + widths.removed
end

-- Width of each column on the right, across all files, so the counts of
-- every line start at the same column.
local function column_widths(files, options)
	local widths = { comments = 0, added = 0, removed = 0 }
	local has_binary = false
	for _, file in ipairs(files) do
		widths.comments = math.max(widths.comments, display_width((comment_cell(file, options))))
		if file.binary then
			has_binary = true
		else
			local added, removed = count_cells(file)
			widths.added = math.max(widths.added, #added)
			widths.removed = math.max(widths.removed, #removed)
		end
	end
	-- A binary file shows "binary" where the line counts go.
	while has_binary and counts_width(widths) < #"binary" do
		widths.added = widths.added + 1
	end
	return widths
end

local function field(cell, width, align_left)
	local padding = string.rep(" ", math.max(width - display_width(cell), 0))
	return align_left and (cell .. padding) or (padding .. cell)
end

-- The right-hand columns of a file line: comments, added, and removed lines.
-- Every line has the same columns, so they line up like a table.
local function right_segments(file, options, widths, dim)
	local columns = {}
	local function add(gap, cell, width, highlight, align_left)
		if width > 0 then
			table.insert(columns, { gap, field(cell, width, align_left), highlight })
		end
	end

	local comments, comments_highlight = comment_cell(file, options)
	if dim and comments_highlight == "PostillaPanelComments" then
		comments_highlight = "PostillaPanelReviewed"
	end
	add("  ", comments, widths.comments, comments_highlight)

	if file.binary then
		add("  ", "binary", counts_width(widths), "PostillaPanelReviewed")
	else
		local added, removed = count_cells(file)
		add("  ", added, widths.added, dim and "PostillaPanelReviewed" or "PostillaPanelAdded")
		add(
			widths.added > 0 and " " or "  ",
			removed,
			widths.removed,
			dim and "PostillaPanelReviewed" or "PostillaPanelRemoved",
			true
		)
	end

	local segments = {}
	for index, column in ipairs(columns) do
		if index > 1 then
			table.insert(segments, { column[1] })
		end
		table.insert(segments, { column[2], column[3] })
	end
	return segments
end

-- A file line, like a pull-request file list: state, status, icon, the file
-- name, its directory dimmed, and the comment and line counts aligned on the
-- right when the panel width is known. Reviewed files are dimmed whole.
local function file_segments(file, options, widths)
	local symbols = icons.get()
	local is_current = options.current == file.path
	local dim = file.reviewed == true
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
		{ file.status, dim and "PostillaPanelReviewed" or STATUS_HIGHLIGHT[file.status] },
		{ " " },
	}
	local icon, icon_highlight = file_icon(name)
	if icon then
		table.insert(left, { icon, dim and "PostillaPanelReviewed" or icon_highlight })
		table.insert(left, { " " })
	end

	local right = right_segments(file, options, widths, dim)
	local width = options.width
	local right_width = #right > 0 and segments_width(right) + 2 or 0
	if width then
		name = text.truncate(name, math.max(width - segments_width(left) - right_width, 1), symbols.ellipsis)
	end
	local name_highlight = (dim and "PostillaPanelReviewed") or (is_current and "PostillaPanelCurrent") or nil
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

-- A group heading with its progress on the right, ticked when every file of
-- the group is reviewed.
local function group_segments(group, files, collapsed, width)
	local symbols = icons.get()
	local reviewed = 0
	for _, file in ipairs(files) do
		if file.reviewed then
			reviewed = reviewed + 1
		end
	end

	local done = reviewed == #files
	local left = {
		{ (collapsed and symbols.collapsed or symbols.expanded) .. " ", "PostillaPanelGroup" },
		{ groups.LABELS[group] or group, "PostillaPanelGroup" },
	}
	local progress = string.format("%d/%d", reviewed, #files)
	if done then
		progress = symbols.reviewed .. " " .. progress
	end
	local right = { progress, done and "PostillaPanelAdded" or "PostillaPanelDim" }

	local padding = width and math.max(width - segments_width(left) - display_width(right[1]), 2) or 2
	table.insert(left, { string.rep(" ", padding) })
	table.insert(left, right)
	return left
end

--- Build the panel content. Returns the lines, their highlights as
--- { line, start_col, end_col, group } with 0-based byte columns, a map from
--- line number to file, a map from line number to group name for the group
--- headings, and a map from line number to the highlight of the whole line.
---
--- options.grouped puts the files under a heading per group,
--- options.collapsed names the groups whose files are not listed,
--- options.width is the width the lines are fitted to, and
--- options.comment_count and options.stale_count count a file's comments.
function M.render(files, options)
	options = options or {}
	local lines = {}
	local highlights = {}
	local line_files = {}
	local line_groups = {}
	local line_highlights = {}
	local widths = column_widths(files, options)

	local function add_line(segments)
		local line = ""
		local line_marks = {}
		for _, segment in ipairs(segments) do
			local start_col = #line
			line = line .. segment[1]
			if segment[2] then
				table.insert(line_marks, { #lines, start_col, #line, segment[2] })
			end
		end
		-- Empty columns on the right leave trailing spaces behind.
		line = line:gsub("%s+$", "")
		for _, mark in ipairs(line_marks) do
			mark[3] = math.min(mark[3], #line)
			if mark[3] > mark[2] then
				table.insert(highlights, mark)
			end
		end
		table.insert(lines, line)
	end

	local function add_file(file)
		add_line(file_segments(file, options, widths))
		line_files[#lines] = file
		if file.path == options.current then
			line_highlights[#lines] = "PostillaPanelCurrentLine"
		end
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
				add_line(group_segments(group, group_files, collapsed, options.width))
				line_groups[#lines] = group

				if not collapsed then
					for _, file in ipairs(group_files) do
						add_file(file)
					end
				end
			end
		end
	else
		for _, file in ipairs(files) do
			add_file(file)
		end
	end

	if #lines == 0 then
		table.insert(lines, options.empty_text or "  No changed files")
	end

	return lines, highlights, line_files, line_groups, line_highlights
end

return M
