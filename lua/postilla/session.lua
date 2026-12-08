local blobs = require("postilla.blobs")
local comment_model = require("postilla.comment")
local review_model = require("postilla.review")
local storage = require("postilla.storage")

local M = {}

function M.path(root)
	return vim.fs.joinpath(storage.project_dir(root), "session.json")
end

function M.save(state)
	if not state.root or (#state.comments == 0 and not state.review) then
		return
	end

	local path = M.path(state.root)
	local data = {
		version = 4,
		root = state.root,
		next_id = state.next_id,
		comments = vim.tbl_map(comment_model.new, state.comments),
		review = state.review and review_model.serialize(state.review) or nil,
	}

	local saved, save_error = storage.write_json(path, data)
	if not saved then
		vim.notify(string.format("Could not save Postilla session: %s", save_error), vim.log.levels.ERROR)
	end

	return saved
end

function M.delete(root)
	if not root then
		return
	end

	local path = M.path(root)

	if vim.fn.filereadable(path) == 1 then
		vim.fn.delete(path)
	end
end

function M.buffer_for_file(root, file)
	local path = vim.fs.joinpath(root, file)

	if vim.fn.filereadable(path) ~= 1 then
		return nil
	end

	local bufnr = vim.fn.bufadd(path)
	vim.fn.bufload(bufnr)

	return bufnr
end

--- Return the buffer a comment belongs to: the old version of the file for
--- comments on the old side of a diff, the working file otherwise.
function M.buffer_for_comment(comment)
	if comment.side == "old" then
		if not comment.base then
			return nil
		end
		return (blobs.buffer(comment.root, comment.base, comment.file))
	end
	return M.buffer_for_file(comment.root, comment.file)
end

function M.load(root, state, restore_extmark)
	local path = M.path(root)

	if vim.fn.filereadable(path) ~= 1 then
		return false
	end

	local lines = vim.fn.readfile(path)
	local ok, data = pcall(vim.json.decode, table.concat(lines, "\n"))

	if not ok or type(data) ~= "table" or type(data.comments) ~= "table" then
		vim.notify("Could not restore Postilla session: invalid session file", vim.log.levels.WARN)
		return false
	end

	state.root = root
	state.next_id = data.next_id or 1
	state.comments = {}
	state.buffers = {}

	for _, saved_comment in ipairs(data.comments) do
		local comment = comment_model.new(saved_comment)
		comment.root = comment.root or root
		comment.bufnr = M.buffer_for_comment(comment)
		restore_extmark(comment)
		table.insert(state.comments, comment)
	end

	local review, review_error = review_model.restore(root, data.review)
	if review_error then
		vim.notify(string.format("Could not restore the Postilla diff review: %s", review_error), vim.log.levels.WARN)
	end
	state.review = review

	return #state.comments > 0 or state.review ~= nil
end

return M
