local blobs = require("postilla.blobs")
local icons = require("postilla.icons")
local markers = require("postilla.markers")

local M = {}

local namespace = vim.api.nvim_create_namespace("postilla-unified")
local comment_namespace = vim.api.nvim_create_namespace("postilla-unified-comments")
local buffers = {}
local rows_by_buffer = {}
-- Per buffer: the line-number extmark of each row, the row the cursor is on,
-- and the rows marked for a comment being written.
local numbers_by_buffer = {}
-- Per buffer: the first row of every block of changed rows.
local starts_by_buffer = {}

local LINE_HIGHLIGHT = {
	added = "PostillaDiffAdded",
	removed = "PostillaDiffRemoved",
}
-- Numbers of changed lines use the normal text colour on the line's tint, so
-- they stay readable. The cursor's line uses the current-line number colour.
local NUMBER_HIGHLIGHT = {
	added = "PostillaDiffAddedNr",
	removed = "PostillaDiffRemovedNr",
	context = "LineNr",
}
local CURSOR_NUMBER_HIGHLIGHT = "PostillaDiffCursorNr"
local TEXT_HIGHLIGHT = {
	added = "PostillaDiffAddedText",
	removed = "PostillaDiffRemovedText",
}

local SIGN = {
	added = "+",
	removed = "-",
	context = " ",
}
-- The +/- signs in the colour of the change, on the line's tint.
local SIGN_HIGHLIGHT = {
	added = "PostillaDiffAddedSign",
	removed = "PostillaDiffRemovedSign",
	context = "LineNr",
}
-- Numbers of the lines a comment is being written for.
local MARKED_NUMBER_HIGHLIGHT = "PostillaSourceNr"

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

--- Find the part of two similar lines that differs. Returns the 0-based byte
--- ranges { start, end } of the change in each line, or nil when the lines
--- share too little to be worth comparing word by word.
function M.changed_ranges(old_text, new_text)
	local old_length = #old_text
	local new_length = #new_text
	local shorter = math.min(old_length, new_length)

	local prefix = 0
	while prefix < shorter and old_text:byte(prefix + 1) == new_text:byte(prefix + 1) do
		prefix = prefix + 1
	end
	local suffix = 0
	while suffix < shorter - prefix and old_text:byte(old_length - suffix) == new_text:byte(new_length - suffix) do
		suffix = suffix + 1
	end

	-- Keep the ranges on whole characters when they meet a multibyte one.
	while prefix > 0 and bit.band(old_text:byte(prefix + 1) or 0, 0xC0) == 0x80 do
		prefix = prefix - 1
	end
	while suffix > 0 and bit.band(old_text:byte(old_length - suffix + 1) or 0, 0xC0) == 0x80 do
		suffix = suffix - 1
	end

	if (prefix + suffix) * 2 < math.max(old_length, new_length) then
		return nil
	end
	return { prefix, old_length - suffix }, { prefix, new_length - suffix }
end

-- Comparing every removed row with every added row of a block costs their
-- product. Larger blocks pair rows by position instead.
local MAX_PAIRINGS = 2500

--- Pair the removed rows of a block with the added rows they most likely
--- became: each removed row takes the free added row that shares the most
--- text with it at both ends. Returns a list of { removed, added } indexes.
function M.pair_rows(rows, removed, added)
	local found = {}
	if #removed * #added > MAX_PAIRINGS then
		for offset = 1, math.min(#removed, #added) do
			table.insert(found, { removed[offset], added[offset] })
		end
		return found
	end

	local taken = {}
	for _, old_index in ipairs(removed) do
		local old_text = rows[old_index].text
		local best, best_shared
		for _, new_index in ipairs(added) do
			if not taken[new_index] then
				local old_range = M.changed_ranges(old_text, rows[new_index].text)
				if old_range then
					local shared = old_range[1] + #old_text - old_range[2]
					if not best_shared or shared > best_shared then
						best, best_shared = new_index, shared
					end
				end
			end
		end
		if best then
			taken[best] = true
			table.insert(found, { old_index, best })
		end
	end
	return found
end

-- Pair each block of removed rows with the added rows that follow it, and
-- highlight the changed part of each pair.
local function highlight_changed_words(bufnr, rows)
	local index = 1
	while index <= #rows do
		if rows[index].kind ~= "removed" then
			index = index + 1
		else
			local removed, added = {}, {}
			while index <= #rows and rows[index].kind == "removed" do
				table.insert(removed, index)
				index = index + 1
			end
			while index <= #rows and rows[index].kind == "added" do
				table.insert(added, index)
				index = index + 1
			end

			for _, pair in ipairs(M.pair_rows(rows, removed, added)) do
				local old_line, new_line = pair[1], pair[2]
				local old_range, new_range = M.changed_ranges(rows[old_line].text, rows[new_line].text)
				for _, change in ipairs({ { old_line, old_range, "removed" }, { new_line, new_range, "added" } }) do
					local line, range, kind = change[1], change[2], change[3]
					if range[2] > range[1] then
						vim.api.nvim_buf_set_extmark(bufnr, namespace, line - 1, range[1], {
							end_col = range[2],
							hl_group = TEXT_HIGHLIGHT[kind],
							priority = 4200,
						})
					end
				end
			end
		end
	end
end

--- Text shown for a folded run of unchanged lines.
function M.foldtext()
	local count = vim.v.foldend - vim.v.foldstart + 1
	return string.format("  %s %d unchanged %s", icons.get().fold, count, count == 1 and "line" or "lines")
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
	blobs.claim_name(bufnr, string.format("postilla://unified/%s", path))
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
			numbers_by_buffer[bufnr] = nil
			starts_by_buffer[bufnr] = nil
		end,
	})
	vim.api.nvim_create_autocmd("CursorMoved", {
		buffer = bufnr,
		callback = function()
			M.highlight_cursor_number(bufnr, vim.api.nvim_win_get_cursor(0)[1])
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

	local numbers = { marks = {}, texts = {}, cursor = nil, marked = nil }
	local starts = {}
	for index, row in ipairs(rows) do
		numbers.texts[index] = string.format(number_format, row.old or "", row.new or "")
		numbers.marks[index] = vim.api.nvim_buf_set_extmark(bufnr, namespace, index - 1, 0, {
			virt_text = {
				{ numbers.texts[index], NUMBER_HIGHLIGHT[row.kind] },
				{ SIGN[row.kind] .. " ", SIGN_HIGHLIGHT[row.kind] },
			},
			virt_text_pos = "inline",
			right_gravity = false,
			line_hl_group = LINE_HIGHLIGHT[row.kind],
		})
		if row.kind ~= "context" and (index == 1 or rows[index - 1].kind == "context") then
			table.insert(starts, index)
		end
	end

	highlight_changed_words(bufnr, rows)
	rows_by_buffer[bufnr] = rows
	numbers_by_buffer[bufnr] = numbers
	starts_by_buffer[bufnr] = starts
end

--- The first line of every block of changed lines.
function M.change_starts(bufnr)
	return starts_by_buffer[bufnr] or {}
end

-- Redraw the number of a row. The lines a comment is being written for win
-- over the cursor's line, so the whole range stays marked.
local function set_number(bufnr, numbers, index)
	local row = M.rows_of(bufnr)[index]
	if not row or not numbers.marks[index] then
		return
	end
	local highlight = NUMBER_HIGHLIGHT[row.kind]
	if numbers.marked and index >= numbers.marked[1] and index <= numbers.marked[2] then
		highlight = MARKED_NUMBER_HIGHLIGHT
	elseif index == numbers.cursor then
		highlight = CURSOR_NUMBER_HIGHLIGHT
	end
	vim.api.nvim_buf_set_extmark(bufnr, namespace, index - 1, 0, {
		id = numbers.marks[index],
		virt_text = {
			{ numbers.texts[index], highlight },
			{ SIGN[row.kind] .. " ", SIGN_HIGHLIGHT[row.kind] },
		},
		virt_text_pos = "inline",
		right_gravity = false,
		line_hl_group = LINE_HIGHLIGHT[row.kind],
	})
end

--- Draw the number of the cursor's line in the current-line colour, like the
--- number column of a normal buffer. On a changed line the diff colour hides
--- the cursor line highlight, so this is what shows where the cursor is.
function M.highlight_cursor_number(bufnr, line)
	local numbers = numbers_by_buffer[bufnr]
	if not numbers or numbers.cursor == line then
		return
	end
	local previous = numbers.cursor
	numbers.cursor = line
	if previous then
		set_number(bufnr, numbers, previous)
	end
	set_number(bufnr, numbers, line)
end

--- Mark the numbers of rows first to last, while a comment is written for
--- them. The rows keep their diff colour, so it stays visible whether the
--- comment is about added or removed lines. Without rows, clear the mark.
function M.mark_rows(bufnr, first, last)
	local numbers = numbers_by_buffer[bufnr]
	if not numbers then
		return
	end
	local previous = numbers.marked
	numbers.marked = first and { first, last } or nil
	for _, range in ipairs({ previous or { 1, 0 }, numbers.marked or { 1, 0 } }) do
		for index = range[1], range[2] do
			set_number(bufnr, numbers, index)
		end
	end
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

--- Return the first line of the next (direction 1) or previous (direction -1)
--- block of changed lines, or nil when there is none.
function M.next_change(bufnr, line, direction)
	local rows = M.rows_of(bufnr)
	local index = line + direction
	while index >= 1 and index <= #rows do
		local starts_block = rows[index].kind ~= "context" and (index == 1 or rows[index - 1].kind == "context")
		if starts_block then
			return index
		end
		index = index + direction
	end
	return nil
end

--- Return the line of the working file that a buffer line shows. A removed
--- line has none, so it maps to the nearest following line of the working
--- file, or the nearest one before it at the end of the file.
function M.working_line(bufnr, line)
	local rows = M.rows_of(bufnr)
	if rows[line] and rows[line].new then
		return rows[line].new, true
	end
	for index = line + 1, #rows do
		if rows[index].new then
			return rows[index].new, false
		end
	end
	for index = line - 1, 1, -1 do
		if rows[index].new then
			return rows[index].new, false
		end
	end
	return nil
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
--- options is the marker option: style "virtual_line" draws a card below the
--- commented lines, with up to max_lines lines of the comment, and "eol" a
--- label at the end of the last commented line. The unified layout is a
--- single window, so a card cannot push another side out of line.
function M.draw_comments(bufnr, comments, options)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	vim.api.nvim_buf_clear_namespace(bufnr, comment_namespace, 0, -1)
	options = options or {}
	local cards = options.style == "virtual_line"
	local width = cards and markers.text_width(bufnr) or nil

	for _, comment in ipairs(comments) do
		local side = comment.side == "old" and "old" or "new"
		local start_line = comment.start_line or comment.line
		local line = M.find_line(bufnr, side, comment.end_line or start_line)

		if line and cards then
			vim.api.nvim_buf_set_extmark(bufnr, comment_namespace, line - 1, 0, {
				virt_lines = markers.card_lines(comment, { max_lines = options.max_lines, width = width }),
			})
		elseif line then
			vim.api.nvim_buf_set_extmark(bufnr, comment_namespace, line - 1, 0, {
				virt_text = markers.label_chunks(
					comment.id,
					comment.comment,
					start_line,
					comment.end_line,
					comment.stale
				),
				virt_text_pos = "eol",
				hl_mode = "combine",
			})
		end
	end
end

return M
