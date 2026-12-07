local M = {}

local configured_state_dir

local function normalized_root(root)
	local normalized = vim.fs.normalize(root or vim.fn.getcwd())
	return vim.uv.fs_realpath(normalized) or normalized
end

local function safe_basename(root)
	local name = vim.fs.basename(normalized_root(root))
	name = name:gsub("[^%w._-]", "-"):gsub("%-+", "-")

	if name == "" then
		return "project"
	end

	return name
end

function M.setup(opts)
	configured_state_dir = opts and opts.state_dir or nil
end

function M.root(override)
	return vim.fs.normalize(override or configured_state_dir or vim.fs.joinpath(vim.fn.stdpath("state"), "postilla"))
end

function M.project_key(root)
	local project_root = normalized_root(root)
	local digest = vim.fn.sha256(project_root):sub(1, 12)
	return string.format("%s-%s", safe_basename(project_root), digest)
end

function M.project_dir(root, state_root)
	return vim.fs.joinpath(M.root(state_root), "projects", M.project_key(root))
end

function M.session_path(root, state_root)
	return vim.fs.joinpath(M.project_dir(root, state_root), "session.json")
end

function M.last_review_path(root, state_root)
	return vim.fs.joinpath(M.project_dir(root, state_root), "last-review.md")
end

function M.write(path, content)
	local directory = vim.fs.dirname(path)
	vim.fn.mkdir(directory, "p")

	local suffix = string.format("%d-%d", vim.uv.os_getpid(), vim.uv.hrtime())
	local temporary_path = string.format("%s.tmp-%s", path, suffix)
	local lines = vim.split(content, "\n", { plain = true })
	local ok, write_result = pcall(vim.fn.writefile, lines, temporary_path, "b")

	if not ok or write_result ~= 0 then
		vim.fn.delete(temporary_path)
		return nil, string.format("could not write temporary state file for %s", path)
	end

	local renamed, rename_error = vim.uv.fs_rename(temporary_path, path)
	if not renamed then
		vim.fn.delete(temporary_path)
		return nil, string.format("could not replace %s: %s", path, rename_error or "unknown error")
	end

	return true
end

function M.write_json(path, value)
	return M.write(path, vim.json.encode(value))
end

return M
