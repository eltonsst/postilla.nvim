local git = require("postilla.git")
local groups = require("postilla.groups")
local hunks = require("postilla.hunks")

local M = {}

--- Path of the file at the base commit, or nil for an added file.
function M.old_path(file)
	if file.status == "A" then
		return nil
	end
	return file.old_path or file.path
end

--- Path of the file in the working tree, or nil for a deleted file.
function M.new_path(file)
	if file.status == "D" then
		return nil
	end
	return file.path
end

local function loaded_buffer(full_path)
	local real_path = vim.uv.fs_realpath(full_path) or full_path

	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].buftype == "" then
			local name = vim.api.nvim_buf_get_name(bufnr)
			if name ~= "" and (name == full_path or vim.uv.fs_realpath(name) == real_path) then
				return bufnr
			end
		end
	end

	return nil
end

local function working_lines(root, path)
	local full_path = vim.fs.joinpath(root, path)
	local bufnr = loaded_buffer(full_path)

	-- Prefer the buffer, so unsaved edits count as part of the change.
	if bufnr then
		return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	end

	local ok, lines = pcall(vim.fn.readfile, full_path)
	return ok and lines or {}
end

--- Fingerprint of a file's change. A reviewed flag only holds while the
--- fingerprint stays the same, so new edits put the file back on the list.
function M.signature(review, file)
	local new_path = M.new_path(file)
	local content = ""

	if new_path then
		local ok, lines = pcall(vim.fn.readfile, vim.fs.joinpath(review.root, new_path), "b")
		content = ok and table.concat(lines, "\n") or ""
	end

	return vim.fn.sha256(table.concat({ review.base, file.status, file.old_path or "", content }, "\0"))
end

--- Start a review against a revision. The base is the commit where the
--- revision and HEAD forked, as in a pull request, so commits that landed on
--- the other branch afterwards do not show up as changes.
function M.new(root, base_ref)
	local resolved, err = git.resolve(root, base_ref)
	if not resolved then
		return nil, err
	end
	local base = git.merge_base(root, resolved, "HEAD") or resolved

	return {
		root = root,
		base_ref = base_ref,
		base = base,
		files = {},
		reviewed = {},
		collapsed = {},
		current = nil,
		hide_reviewed = false,
	}
end

--- Reload the changed-file list from git and recompute the reviewed flags.
--- Every file gets a group. With review.group_files set, the list is ordered
--- by group, which is also the order of next and previous file.
function M.refresh(review)
	local files, err = git.changed_files(review.root, review.base)
	if not files then
		return nil, err
	end

	groups.assign(review.root, files)
	if review.group_files then
		groups.sort(files)
	end

	local reviewed = {}
	for _, file in ipairs(files) do
		local saved = review.reviewed[file.path]
		if saved and saved == M.signature(review, file) then
			file.reviewed = true
			reviewed[file.path] = saved
		end
	end

	review.files = files
	review.reviewed = reviewed
	return files
end

function M.find(review, path)
	for index, file in ipairs(review.files) do
		if file.path == path then
			return file, index
		end
	end
	return nil
end

--- Find the entry whose old version lives at the given path.
function M.find_by_old_path(review, path)
	for index, file in ipairs(review.files) do
		if M.old_path(file) == path then
			return file, index
		end
	end
	return nil
end

function M.set_reviewed(review, file, reviewed)
	file.reviewed = reviewed or nil
	review.reviewed[file.path] = reviewed and M.signature(review, file) or nil
end

function M.reviewed_count(review)
	local count = 0
	for _, file in ipairs(review.files) do
		if file.reviewed then
			count = count + 1
		end
	end
	return count
end

function M.is_collapsed(review, file)
	return review.group_files and review.collapsed[file.group] == true
end

--- Files listed in the panel. The current file stays listed even when
--- reviewed files are hidden.
function M.listed_files(review)
	if not review.hide_reviewed then
		return review.files
	end

	local listed = {}
	for _, file in ipairs(review.files) do
		if not file.reviewed or file.path == review.current then
			table.insert(listed, file)
		end
	end
	return listed
end

--- Files that next and previous file move through: the listed files outside
--- collapsed groups.
function M.visible_files(review)
	local visible = {}
	for _, file in ipairs(M.listed_files(review)) do
		if not M.is_collapsed(review, file) or file.path == review.current then
			table.insert(visible, file)
		end
	end
	return visible
end

--- Return the file before or after the current one, wrapping at the ends.
function M.neighbour(review, direction)
	local files = M.visible_files(review)
	if #files == 0 then
		return nil
	end

	for index, file in ipairs(files) do
		if file.path == review.current then
			return files[((index - 1 + direction) % #files) + 1]
		end
	end

	return direction > 0 and files[1] or files[#files]
end

--- Return the next file that is not reviewed yet, starting after the current
--- one and skipping collapsed groups, or nil when there is none.
function M.next_unreviewed(review)
	local files = review.files
	local start = 0

	for index, file in ipairs(files) do
		if file.path == review.current then
			start = index
			break
		end
	end

	for offset = 1, #files do
		local file = files[((start - 1 + offset) % #files) + 1]
		if not file.reviewed and file.path ~= review.current and not M.is_collapsed(review, file) then
			return file
		end
	end

	return nil
end

function M.old_lines(review, file)
	local old_path = M.old_path(file)
	if not old_path then
		return {}
	end
	return git.show(review.root, review.base, old_path) or {}
end

function M.new_lines(review, file)
	local new_path = M.new_path(file)
	if not new_path then
		return {}
	end
	return working_lines(review.root, new_path)
end

function M.hunks(review, file)
	return hunks.compute(M.old_lines(review, file), M.new_lines(review, file))
end

--- Return the comments that belong to a file, on either side of its diff.
function M.file_comments(file, comments)
	local old_path = M.old_path(file)
	local new_path = M.new_path(file)
	local result = {}

	for _, comment in ipairs(comments) do
		if comment.side == "old" then
			if old_path and comment.file == old_path then
				table.insert(result, comment)
			end
		elseif new_path and comment.file == new_path then
			table.insert(result, comment)
		end
	end

	return result
end

function M.comment_count(file, comments)
	return #M.file_comments(file, comments)
end

function M.serialize(review)
	return {
		base_ref = review.base_ref,
		base = review.base,
		current = review.current,
		hide_reviewed = review.hide_reviewed or nil,
		panel_hidden = review.panel_hidden or nil,
		collapsed = next(review.collapsed) and vim.tbl_keys(review.collapsed) or nil,
		layout = review.layout,
		reviewed = next(review.reviewed) and review.reviewed or nil,
	}
end

--- Rebuild a review from saved session data. Returns nil when the saved base
--- commit no longer exists.
function M.restore(root, data)
	if type(data) ~= "table" or type(data.base) ~= "string" then
		return nil
	end

	local base = git.resolve(root, data.base)
	if not base then
		return nil, string.format("base commit %s no longer exists", data.base:sub(1, 12))
	end

	local collapsed = {}
	for _, group in ipairs(type(data.collapsed) == "table" and data.collapsed or {}) do
		collapsed[group] = true
	end

	return {
		root = root,
		base_ref = data.base_ref or data.base,
		base = base,
		files = {},
		reviewed = type(data.reviewed) == "table" and data.reviewed or {},
		collapsed = collapsed,
		current = data.current,
		hide_reviewed = data.hide_reviewed == true,
		panel_hidden = data.panel_hidden == true,
		layout = (data.layout == "split" or data.layout == "unified") and data.layout or nil,
	}
end

return M
