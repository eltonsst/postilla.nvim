local git = require("postilla.git")

local M = {}

local buffers = {}

local function cache_key(root, sha, path)
	return table.concat({ root, sha, path }, "\0")
end

--- Give a Postilla buffer its name. Another buffer may still hold the name,
--- for example a cached buffer from a review of another repository with the
--- same path. That one is only a cache, so it is removed when no window
--- shows it. Postilla buffers always need a name: a session (:mksession,
--- :restart) recognises them by it.
function M.claim_name(bufnr, name)
	for _, other in ipairs(vim.api.nvim_list_bufs()) do
		if other ~= bufnr and vim.api.nvim_buf_get_name(other) == name then
			if #vim.fn.win_findbuf(other) > 0 then
				break
			end
			pcall(vim.api.nvim_buf_delete, other, { force = true })
		end
	end
	-- Marks the buffer as Postilla's own, unlike an empty buffer that a
	-- session restore creates with the same name.
	vim.b[bufnr].postilla_buffer = true
	return pcall(vim.api.nvim_buf_set_name, bufnr, name)
end

local placeholder_count = 0

function M.name(sha, path)
	return string.format("postilla://%s/%s", sha:sub(1, 12), path)
end

--- Describe a buffer that shows an old version of a file, or return nil for
--- any other buffer.
function M.info(bufnr)
	if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
		return nil
	end
	return vim.b[bufnr].postilla_blob
end

--- Return a read-only buffer with the file as it was at the given commit.
function M.buffer(root, sha, path)
	local key = cache_key(root, sha, path)
	local cached = buffers[key]
	if cached and vim.api.nvim_buf_is_valid(cached) then
		return cached
	end

	local lines, err = git.show(root, sha, path)
	if not lines then
		return nil, err
	end

	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
	M.claim_name(bufnr, M.name(sha, path))
	vim.bo[bufnr].buftype = "nofile"
	vim.bo[bufnr].bufhidden = "hide"
	vim.bo[bufnr].swapfile = false
	vim.bo[bufnr].modifiable = false
	vim.b[bufnr].postilla_blob = { root = root, sha = sha, path = path }

	local filetype = vim.filetype.match({ filename = path, buf = bufnr })
	if filetype then
		vim.bo[bufnr].filetype = filetype
	end

	buffers[key] = bufnr
	return bufnr
end

--- Return an empty read-only buffer for a side that has no file, such as the
--- old side of an added file.
function M.placeholder()
	local bufnr = vim.api.nvim_create_buf(false, true)
	placeholder_count = placeholder_count + 1
	M.claim_name(bufnr, string.format("postilla://empty/%d", placeholder_count))
	vim.bo[bufnr].buftype = "nofile"
	vim.bo[bufnr].bufhidden = "wipe"
	vim.bo[bufnr].swapfile = false
	vim.bo[bufnr].modifiable = false
	return bufnr
end

return M
