local M = {}

local function target_lines(comment)
	if comment.target == nil then
		return nil
	end
	return vim.split(comment.target, "\n", { plain = true })
end

local function set_location(comment, first_line, last_line)
	comment.start_line = first_line
	comment.end_line = last_line > first_line and last_line or nil
end

local function matches_at(lines, target, first_line)
	if first_line < 1 or first_line + #target - 1 > #lines then
		return false
	end

	for index, expected in ipairs(target) do
		if lines[first_line + index - 1] ~= expected then
			return false
		end
	end

	return true
end

local function context_score(lines, comment, first_line, last_line)
	local score = 0
	local before = comment.context_before or {}
	local after = comment.context_after or {}

	for offset = 1, #before do
		local expected = before[#before - offset + 1]
		if lines[first_line - offset] == expected then
			score = score + 1
		else
			break
		end
	end

	for offset, expected in ipairs(after) do
		if lines[last_line + offset] == expected then
			score = score + 1
		else
			break
		end
	end

	return score
end

--- Find the comment's text in its buffer: at the saved line, or else the one
--- match with the best context around it. Sets comment.stale when the text
--- is gone or cannot be told apart, and returns whether it was found.
function M.resolve(comment)
	if not comment.bufnr or not vim.api.nvim_buf_is_valid(comment.bufnr) then
		comment.stale = true
		return false
	end

	local target = target_lines(comment)
	if not target then
		comment.stale = false
		return true
	end

	local lines = vim.api.nvim_buf_get_lines(comment.bufnr, 0, -1, false)
	if matches_at(lines, target, comment.start_line) then
		set_location(comment, comment.start_line, comment.start_line + #target - 1)
		comment.stale = false
		return true
	end

	local candidates = {}
	for first_line = 1, #lines - #target + 1 do
		if matches_at(lines, target, first_line) then
			local last_line = first_line + #target - 1
			table.insert(candidates, {
				first_line = first_line,
				last_line = last_line,
				score = context_score(lines, comment, first_line, last_line),
			})
		end
	end
	table.sort(candidates, function(left, right)
		return left.score > right.score
	end)

	local best, runner_up = candidates[1], candidates[2]
	comment.stale = not best or (runner_up ~= nil and runner_up.score == best.score)
	if not comment.stale then
		set_location(comment, best.first_line, best.last_line)
	end
	return not comment.stale
end

--- A comment on the whole file has no lines to follow, so it gets no anchor.
function M.place(comment, namespace)
	if comment.start_line == 0 or not comment.bufnr or not vim.api.nvim_buf_is_valid(comment.bufnr) then
		return nil
	end

	local line_count = vim.api.nvim_buf_line_count(comment.bufnr)
	local first_line = math.min(comment.start_line, line_count)
	local last_line = math.min(comment.end_line or first_line, line_count)

	comment.anchor_id = vim.api.nvim_buf_set_extmark(comment.bufnr, namespace, first_line - 1, 0, {
		id = comment.anchor_id,
		end_row = last_line,
		end_col = 0,
		right_gravity = false,
		end_right_gravity = true,
	})

	return comment.anchor_id
end

function M.sync(comment, namespace)
	if not comment.anchor_id or not comment.bufnr or not vim.api.nvim_buf_is_valid(comment.bufnr) then
		return false
	end

	local position = vim.api.nvim_buf_get_extmark_by_id(comment.bufnr, namespace, comment.anchor_id, { details = true })
	if #position == 0 then
		return false
	end

	local first_line = position[1] + 1
	local details = position[3] or {}
	local last_line = math.max(first_line, details.end_row or first_line)
	set_location(comment, first_line, last_line)

	local target = target_lines(comment)
	if target then
		local lines = vim.api.nvim_buf_get_lines(comment.bufnr, 0, -1, false)
		local expected_last_line = first_line + #target - 1
		if last_line ~= expected_last_line or not matches_at(lines, target, first_line) then
			if M.resolve(comment) then
				M.place(comment, namespace)
			end
			return true
		end
	end

	comment.stale = false
	return true
end

function M.delete(comment, namespace)
	if comment.anchor_id and comment.bufnr and vim.api.nvim_buf_is_valid(comment.bufnr) then
		pcall(vim.api.nvim_buf_del_extmark, comment.bufnr, namespace, comment.anchor_id)
	end
	comment.anchor_id = nil
end

return M
