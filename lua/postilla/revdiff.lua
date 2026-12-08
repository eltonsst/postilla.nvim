local comment_model = require("postilla.comment")
local storage = require("postilla.storage")

local M = {}

-- A comment line that reads like a record header gets a space in front, so
-- the comment is not cut there.
local function escape_header_lines(body)
	local lines = vim.split(body, "\n", { plain = true })
	for index, line in ipairs(lines) do
		if line:match("^%s*## ") then
			lines[index] = " " .. line
		end
	end
	return table.concat(lines, "\n")
end

--- The feedback in RevDiff format, and a map from its line numbers to the
--- comments they belong to.
function M.build(comments)
	local records = {}
	local line_map = {}
	local output_line = 1

	for _, comment in ipairs(comment_model.sorted(comments)) do
		local header = "## " .. comment_model.where(comment)
		if not comment_model.is_file_level(comment) then
			header = string.format("%s (%s)", header, comment.change_type)
		end
		local record = header .. "\n" .. escape_header_lines(comment.comment)
		local line_count = #vim.split(record, "\n", { plain = true })
		for line = output_line, output_line + line_count - 1 do
			line_map[line] = comment
		end
		output_line = output_line + line_count + 1
		table.insert(records, record)
	end

	if #records == 0 then
		return "", line_map
	end
	return table.concat(records, "\n\n") .. "\n", line_map
end

function M.save(review_output, root)
	local path = vim.fs.joinpath(storage.project_dir(root), "last-review.md")
	local saved, save_error = storage.write(path, review_output)

	if not saved then
		return nil, save_error
	end

	return path
end

return M
