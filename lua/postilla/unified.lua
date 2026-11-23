local markers = require("postilla.markers")

local M = {}

local namespace = vim.api.nvim_create_namespace("postilla-unified")
local comment_namespace = vim.api.nvim_create_namespace("postilla-unified-comments")
local buffers = {}
local rows_by_buffer = {}

local LINE_HIGHLIGHT = {
	added = "PostillaDiffAdded",
	removed = "PostillaDiffRemoved",
}
local SIGN = {
	added = "+",
	removed = "-",
	context = " ",
}

--- Merge two versions of a file into one list of rows. Each row is
--- { kind = "context" | "removed" | "added", old = line, new = line, text }.
--- Removed rows have no new line and added rows have no old line.
function M.rows(old_lines, new_lines, hunks)
	local rows = {}
	local old_index = 1
	local new_index = 1

	local function context_through(last_old_line)
		while old_index <= last_old_line do
			table.insert(
				rows,
				{ kind = "context", old = old_index, new = new_index, text = new_lines[new_index] or "" }
			)
			old_index = old_index + 1
			new_index = new_index + 1
		end
	end

	for _, hunk in ipairs(hunks) do
		local old_start, old_count, new_start, new_count = hunk[1], hunk[2], hunk[3], hunk[4]

		-- With no removed lines, old_start is the line the change follows.
		context_through(old_count > 0 and old_start - 1 or old_start)

		for offset = 0, old_count - 1 do
			table.insert(
				rows,
				{ kind = "removed", old = old_start + offset, text = old_lines[old_start + offset] or "" }
			)
		end
		for offset = 0, new_count - 1 do
			table.insert(rows, { kind = "added", new = new_start + offset, text = new_lines[new_start + offset] or "" })
		end
		old_index = old_index + old_count
		new_index = new_index + new_count
	end

	context_through(#old_lines)
	return rows
end

--- Return the row ranges of unchanged regions to fold, keeping `context` rows
--- visible around every change. A file without changes is not folded.
function M.fold_ranges(rows, context)
	local ranges = {}
	local has_change = false
	for _, row in ipairs(rows) do
		if row.kind ~= "context" then
			has_change = true
			break
		end
	end
	if not has_change then
		return ranges
	end

	local index = 1
	while index <= #rows do
		if rows[index].kind ~= "context" then
			index = index + 1
		else
			local run_start = index
			while index <= #rows and rows[index].kind == "context" do
				index = index + 1
			end
			local run_end = index - 1
			local first = run_start == 1 and run_start or run_start + context
			local last = run_end == #rows and run_end or run_end - context

			if last - first >= 1 then
				table.insert(ranges, { first, last })
			end
		end
	end

	return ranges
end

--- Describe a unified diff buffer, or return nil for any other buffer.
function M.info(bufnr)
	if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
		return nil
	end
	return vim.b[bufnr].postilla_unified
end

function M.rows_of(bufnr)
	return rows_by_buffer[bufnr] or {}
end

--- Return the read-only buffer that shows a file's unified diff.
function M.buffer(root, path)
	local key = root .. "\0" .. path
	local cached = buffers[key]
	if cached and vim.api.nvim_buf_is_valid(cached) then
		return cached
	end

	local bufnr = vim.api.nvim_create_buf(false, true)
	pcall(vim.api.nvim_buf_set_name, bufnr, string.format("postilla://unified/%s", path))
	vim.bo[bufnr].buftype = "nofile"
	vim.bo[bufnr].bufhidden = "hide"
	vim.bo[bufnr].swapfile = false
	vim.bo[bufnr].modifiable = false
	vim.b[bufnr].postilla_unified = { root = root, path = path }

	local filetype = vim.filetype.match({ filename = path })
	if filetype then
		vim.bo[bufnr].filetype = filetype
	end

	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = bufnr,
		callback = function()
			rows_by_buffer[bufnr] = nil
		end,
	})

	buffers[key] = bufnr
	return bufnr
end

--- Fill the buffer with the rows, colour removed and added lines, and show
--- the old and new line numbers in front of every line.
function M.render(bufnr, rows)
	local lines = {}
	local last_old = 0
	local last_new = 0
	for index, row in ipairs(rows) do
		lines[index] = row.text
		last_old = row.old or last_old
		last_new = row.new or last_new
	end
	local width = math.max(#tostring(last_old), #tostring(last_new))
	local number_format = string.format("%%%ds %%%ds ", width, width)

	vim.bo[bufnr].modifiable = true
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
	vim.bo[bufnr].modifiable = false
	vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)

	for index, row in ipairs(rows) do
		vim.api.nvim_buf_set_extmark(bufnr, namespace, index - 1, 0, {
			virt_text = {
				{ string.format(number_format, row.old or "", row.new or ""), "LineNr" },
				{ SIGN[row.kind] .. " ", LINE_HIGHLIGHT[row.kind] or "LineNr" },
			},
			virt_text_pos = "inline",
			right_gravity = false,
			line_hl_group = LINE_HIGHLIGHT[row.kind],
		})
	end

	rows_by_buffer[bufnr] = rows
end

--- Find the buffer line that shows the given line of the "old" or "new"
--- version.
function M.find_line(bufnr, side, line)
	for index, row in ipairs(M.rows_of(bufnr)) do
		if row[side] == line then
			return index
		end
	end
	return nil
end

function M.first_change(bufnr)
	for index, row in ipairs(M.rows_of(bufnr)) do
		if row.kind ~= "context" then
			return index
		end
	end
	return nil
end

--- Translate a buffer line to the side and line of the version it shows.
function M.position(bufnr, line)
	local row = M.rows_of(bufnr)[line]
	if not row then
		return nil
	end
	if row.kind == "removed" then
		return { side = "old", line = row.old }
	end
	return { side = "new", line = row.new }
end

--- Decide what a selection of buffer lines refers to. A selection with added
--- lines is about the new code. A selection of removed lines, with or without
--- unchanged lines around them, is about the old code. Unchanged lines alone
--- belong to the working file.
function M.selection(bufnr, first_line, last_line)
	local rows = M.rows_of(bufnr)
	local has_added = false
	local has_removed = false
	local range = { old = {}, new = {} }

	for index = first_line, last_line do
		local row = rows[index]
		if row then
			has_added = has_added or row.kind == "added"
			has_removed = has_removed or row.kind == "removed"
			for _, side in ipairs({ "old", "new" }) do
				if row[side] then
					range[side].first = range[side].first or row[side]
					range[side].last = row[side]
				end
			end
		end
	end

	local side = (has_removed and not has_added) and "old" or "new"
	if not range[side].first then
		return nil
	end

	return {
		side = side,
		first_line = range[side].first,
		last_line = range[side].last,
		change_type = side == "old" and "-" or (has_added and "+" or " "),
	}
end

--- Draw a marker for every comment of the file. The comments live in the
--- old version and the working file; the unified buffer only mirrors them.
function M.draw_comments(bufnr, comments)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	vim.api.nvim_buf_clear_namespace(bufnr, comment_namespace, 0, -1)

	for _, comment in ipairs(comments) do
		local side = comment.side == "old" and "old" or "new"
		local start_line = comment.start_line or comment.line
		local line = M.find_line(bufnr, side, comment.end_line or start_line)

		if line then
			vim.api.nvim_buf_set_extmark(bufnr, comment_namespace, line - 1, 0, {
				virt_text = {
					{
						markers.format_virt_text(
							comment.id,
							comment.comment,
							start_line,
							comment.end_line,
							comment.stale
						),
						comment.stale and "DiagnosticWarn" or "DiagnosticInfo",
					},
				},
				virt_text_pos = "eol",
			})
		end
	end
end

return M
