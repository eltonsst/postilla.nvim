local M = {}

local MAX_COUNTED_BYTES = 1024 * 1024

local function run(root, args, stdin)
	local command = { "git", "-C", root }
	vim.list_extend(command, args)

	local started, job = pcall(vim.system, command, { text = false, stdin = stdin })
	if not started then
		return nil, "git executable not found"
	end

	local result = job:wait()
	if result.code ~= 0 then
		local message = vim.trim(result.stderr or "")
		return nil, message ~= "" and message or string.format("git exited with code %d", result.code)
	end

	return result.stdout or ""
end

local function split_nul(output)
	local tokens = vim.split(output or "", "\0", { plain = true })
	if tokens[#tokens] == "" then
		table.remove(tokens)
	end
	return tokens
end

function M.is_repository(root)
	local output = run(root, { "rev-parse", "--is-inside-work-tree" })
	return output ~= nil and vim.trim(output) == "true"
end

--- Resolve a ref such as "HEAD" or "main" to a full commit SHA.
function M.resolve(root, ref)
	local output, err = run(root, { "rev-parse", "--verify", "--quiet", ref .. "^{commit}" })
	if not output or vim.trim(output) == "" then
		return nil, err or string.format("unknown revision %s", ref)
	end
	return vim.trim(output)
end

--- Return the commit where two revisions forked, or nil when they share no
--- history.
function M.merge_base(root, left, right)
	local output = run(root, { "merge-base", left, right })
	if not output or vim.trim(output) == "" then
		return nil
	end
	return vim.trim(output)
end

--- Return the remote's default branch, such as "origin/main", or nil.
function M.default_branch(root)
	local output = run(root, { "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD" })
	if output and vim.trim(output) ~= "" then
		return vim.trim(output)
	end
	return nil
end

--- Tell whether a commit is part of the history of a revision.
function M.is_ancestor(root, commit, revision)
	return run(root, { "merge-base", "--is-ancestor", commit, revision }) ~= nil
end

--- Look up git attributes for a list of paths. Returns a map of path to
--- { attribute = value }, where value is "set", "unset", "unspecified", or
--- the text given in .gitattributes.
function M.attributes(root, paths, names)
	local result = {}
	if #paths == 0 or #names == 0 then
		return result
	end

	local args = { "check-attr", "-z", "--stdin" }
	vim.list_extend(args, names)
	local output = run(root, args, table.concat(paths, "\0") .. "\0")
	local tokens = split_nul(output)

	for index = 1, #tokens - 2, 3 do
		local path, name, value = tokens[index], tokens[index + 1], tokens[index + 2]
		result[path] = result[path] or {}
		result[path][name] = value
	end

	return result
end

--- Return the lines of a file as it was at the given commit.
function M.show(root, sha, path)
	local output, err = run(root, { "show", string.format("%s:%s", sha, path) })
	if not output then
		return nil, err
	end

	local lines = vim.split(output, "\n", { plain = true })
	if lines[#lines] == "" then
		table.remove(lines)
	end
	return lines
end

function M.refs(root)
	local output = run(root, { "for-each-ref", "--format=%(refname:short)", "refs/heads", "refs/remotes", "refs/tags" })
	if not output then
		return {}
	end
	return vim.split(vim.trim(output), "\n", { plain = true, trimempty = true })
end

--- Parse `git diff --name-status -z` output into file entries.
function M.parse_name_status(output)
	local tokens = split_nul(output)
	local entries = {}
	local index = 1

	while index <= #tokens do
		local code = tokens[index]:sub(1, 1)

		if code == "R" or code == "C" then
			table.insert(entries, {
				status = code == "R" and "R" or "A",
				old_path = code == "R" and tokens[index + 1] or nil,
				path = tokens[index + 2],
			})
			index = index + 3
		else
			if code ~= "A" and code ~= "D" then
				code = "M"
			end
			table.insert(entries, { status = code, path = tokens[index + 1] })
			index = index + 2
		end
	end

	return entries
end

--- Parse `git diff --numstat -z` output into a map of path to line counts.
function M.parse_numstat(output)
	local tokens = split_nul(output)
	local counts = {}
	local index = 1

	while index <= #tokens do
		local added, removed, path = tokens[index]:match("^(%S+)\t(%S+)\t(.*)$")
		if not added then
			index = index + 1
		else
			if path == "" then
				-- Renames are written as "added\tremoved\t\0old\0new\0".
				path = tokens[index + 2]
				index = index + 3
			else
				index = index + 1
			end

			if path then
				counts[path] = {
					added = tonumber(added),
					removed = tonumber(removed),
					binary = added == "-" and removed == "-",
				}
			end
		end
	end

	return counts
end

local function untracked_entry(root, path)
	local entry = { status = "A", path = path, untracked = true }
	local full_path = vim.fs.joinpath(root, path)
	local stat = vim.uv.fs_stat(full_path)

	if not stat or stat.type ~= "file" or stat.size > MAX_COUNTED_BYTES then
		return entry
	end

	local ok, lines = pcall(vim.fn.readfile, full_path, "b")
	if not ok then
		return entry
	end

	for _, line in ipairs(lines) do
		-- readfile() in binary mode turns NUL bytes into newlines.
		if line:find("\n", 1, true) then
			entry.binary = true
			return entry
		end
	end

	if lines[#lines] == "" then
		table.remove(lines)
	end
	entry.added = #lines
	entry.removed = 0
	return entry
end

--- List every file that differs between the commit and the working tree,
--- including untracked files, sorted by path.
function M.changed_files(root, sha)
	local name_status, status_error = run(root, { "diff", "--name-status", "-z", "-M", sha })
	if not name_status then
		return nil, status_error
	end
	local numstat, numstat_error = run(root, { "diff", "--numstat", "-z", "-M", sha })
	if not numstat then
		return nil, numstat_error
	end

	local entries = M.parse_name_status(name_status)
	local counts = M.parse_numstat(numstat)
	local seen = {}

	for _, entry in ipairs(entries) do
		local count = counts[entry.path]
		if count then
			entry.added = count.added
			entry.removed = count.removed
			entry.binary = count.binary or nil
		end
		seen[entry.path] = true
	end

	local untracked = run(root, { "ls-files", "--others", "--exclude-standard", "-z" })
	for _, path in ipairs(split_nul(untracked)) do
		if not seen[path] then
			table.insert(entries, untracked_entry(root, path))
		end
	end

	table.sort(entries, function(left, right)
		return left.path < right.path
	end)

	return entries
end

return M
