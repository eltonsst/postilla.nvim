-- A review comment: its fields, how its lines read, and the order comments
-- come in.
local M = {}

-- What a comment on changed lines is about, by change type.
M.CHANGE_LABELS = {
	["+"] = "added",
	["-"] = "removed",
}

--- A comment, from fields that have at least file and start_line. Only the
--- fields the session file keeps are copied. At runtime a comment also has
--- bufnr, the extmarks of its anchor and marker, and stale.
function M.new(fields)
	return {
		id = fields.id,
		root = fields.root,
		file = fields.file,
		-- Older session files have only "line".
		start_line = fields.start_line or fields.line,
		-- nil for a single line. A comment on the whole file has start_line 0
		-- and no end_line, as in revdiff.
		end_line = fields.end_line,
		-- "+" on added lines, "-" on removed ones, " " elsewhere.
		change_type = fields.change_type or " ",
		-- "old" for a comment on the old version of a file, at revision base.
		side = fields.side,
		base = fields.base,
		-- The commented lines and a few around them, to find them again.
		target = fields.target,
		context_before = fields.context_before or {},
		context_after = fields.context_after or {},
		comment = fields.comment or "",
	}
end

--- Tell whether a comment is about the whole file rather than some lines.
function M.is_file_level(comment)
	return comment.start_line == 0
end

--- "4", or "4-7" for a range.
function M.lines(comment)
	if comment.end_line then
		return string.format("%d-%d", comment.start_line, comment.end_line)
	end
	return tostring(comment.start_line)
end

--- "path:4-7", or "path (file-level)" for a comment on the whole file.
function M.where(comment)
	if M.is_file_level(comment) then
		return comment.file .. " (file-level)"
	end
	return comment.file .. ":" .. M.lines(comment)
end

function M.stale(comments)
	return vim.tbl_filter(function(comment)
		return comment.stale
	end, comments)
end

--- Comments by file and line, in the order they were written on the same line.
function M.sorted(comments)
	local order = {}
	for index, comment in ipairs(comments) do
		order[comment] = index
	end

	local sorted = vim.list_slice(comments)
	table.sort(sorted, function(left, right)
		if left.file ~= right.file then
			return left.file < right.file
		end
		if left.start_line ~= right.start_line then
			return left.start_line < right.start_line
		end
		return order[left] < order[right]
	end)
	return sorted
end

--- The comment after (direction 1) or before (direction -1) the cursor, which
--- is current = { bufnr, file, line, id }. id is the comment the cursor was
--- last moved to, to step through comments on the same line. The search wraps
--- around at either end.
function M.pick(comments, current, direction)
	local sorted = M.sorted(comments)

	local current_index
	for index, comment in ipairs(sorted) do
		local under_cursor = comment.bufnr == current.bufnr
			and current.line >= comment.start_line
			and current.line <= (comment.end_line or comment.start_line)
		if under_cursor then
			current_index = current_index or index
			if comment.id == current.id then
				current_index = index
				break
			end
		end
	end
	if current_index then
		return sorted[(current_index - 1 + direction) % #sorted + 1]
	end

	if direction > 0 then
		for _, comment in ipairs(sorted) do
			if comment.file > current.file or (comment.file == current.file and comment.start_line > current.line) then
				return comment
			end
		end
		return sorted[1]
	end

	for index = #sorted, 1, -1 do
		local comment = sorted[index]
		if comment.file < current.file or (comment.file == current.file and comment.start_line < current.line) then
			return comment
		end
	end
	return sorted[#sorted]
end

return M
