local groups = require("postilla.groups")
local icons = require("postilla.icons")

local M = {}

local STATUS_HIGHLIGHT = {
	A = "PostillaPanelAdded",
	M = "PostillaPanelChanged",
	R = "PostillaPanelChanged",
	D = "PostillaPanelRemoved",
}

local function file_label(file)
	if file.old_path and file.old_path ~= file.path then
		return string.format("%s %s %s", file.old_path, icons.get().arrow, file.path)
	end
	return file.path
end

local function file_segments(file, options)
	local is_current = options.current == file.path
	local name_highlight = file.reviewed and "PostillaPanelReviewed" or (is_current and "PostillaPanelCurrent" or nil)
	local symbols = icons.get()
	local segments = {
		{ (is_current and symbols.current or icons.blank(symbols.current)) .. " ", "PostillaPanelCurrent" },
		{ (file.reviewed and symbols.reviewed or icons.blank(symbols.reviewed)) .. " ", "PostillaPanelReviewed" },
		{ file.status .. " ", STATUS_HIGHLIGHT[file.status] },
		{ file_label(file), name_highlight },
	}

	if file.binary then
		table.insert(segments, { "  binary", "PostillaPanelReviewed" })
	else
		if (file.added or 0) > 0 then
			table.insert(segments, { string.format("  +%d", file.added), "PostillaPanelAdded" })
		end
		if (file.removed or 0) > 0 then
			local gap = (file.added or 0) > 0 and " " or "  "
			table.insert(segments, { string.format("%s-%d", gap, file.removed), "PostillaPanelRemoved" })
		end
	end

	local comment_count = options.comment_count and options.comment_count(file) or 0
	if comment_count > 0 then
		table.insert(segments, { string.format("  %s %d", symbols.comment, comment_count), "PostillaPanelComments" })
	end

	return segments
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
--- options.grouped puts the files under a heading per group, and
--- options.collapsed names the groups whose files are not listed.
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
	}

	for group, target in pairs(links) do
		vim.api.nvim_set_hl(0, group, { link = target, default = true })
	end
end

return M
