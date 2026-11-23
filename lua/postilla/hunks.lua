local M = {}

local function to_text(lines)
	if #lines == 0 then
		return ""
	end
	return table.concat(lines, "\n") .. "\n"
end

local function configured_algorithm()
	return vim.o.diffopt:match("algorithm:(%w+)")
end

--- Compare two line lists. Each hunk is { old_start, old_count, new_start,
--- new_count }. When a count is 0, its start is the line the change follows.
function M.compute(old_lines, new_lines)
	local diff = (vim.text and vim.text.diff) or vim.diff
	return diff(to_text(old_lines), to_text(new_lines), {
		result_type = "indices",
		algorithm = configured_algorithm(),
	}) or {}
end

--- Tell whether a line of the old version was removed or changed.
function M.is_removed(hunks, line)
	for _, hunk in ipairs(hunks) do
		local old_start, old_count = hunk[1], hunk[2]
		if old_count > 0 and line >= old_start and line < old_start + old_count then
			return true
		end
	end
	return false
end

--- Tell whether a line of the new version was added or changed.
function M.is_added(hunks, line)
	for _, hunk in ipairs(hunks) do
		local new_start, new_count = hunk[3], hunk[4]
		if new_count > 0 and line >= new_start and line < new_start + new_count then
			return true
		end
	end
	return false
end

--- Map an unchanged line of the old version to its line in the new version.
--- Returns nil when the line was removed or changed.
function M.to_new_line(hunks, line)
	local offset = 0

	for _, hunk in ipairs(hunks) do
		local old_start, old_count, new_count = hunk[1], hunk[2], hunk[4]

		if old_count > 0 then
			if line >= old_start and line < old_start + old_count then
				return nil
			end
			if old_start + old_count - 1 < line then
				offset = offset + new_count - old_count
			end
		elseif old_start < line then
			offset = offset + new_count
		end
	end

	return line + offset
end

--- Classify a range of the old version. Returns "removed" when any line was
--- removed or changed. Otherwise returns "context" and the matching range in
--- the new version.
function M.classify_old_range(hunks, first_line, last_line)
	for line = first_line, last_line do
		if M.is_removed(hunks, line) then
			return "removed"
		end
	end

	return "context", M.to_new_line(hunks, first_line), M.to_new_line(hunks, last_line)
end

--- Tell whether a range of the new version touches added or changed lines.
function M.new_range_is_added(hunks, first_line, last_line)
	for line = first_line, last_line do
		if M.is_added(hunks, line) then
			return true
		end
	end
	return false
end

return M
