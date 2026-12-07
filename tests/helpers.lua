-- Shared helpers of the test files. Each tests/*_spec.lua file registers its
-- tests with M.test(), and tests/run.lua runs them.
local M = {}

local tests = {}
local temporary_directories = {}

function M.test(name, fn)
	table.insert(tests, { name = name, fn = fn })
end

-- Level 3 points the error at the test line that called the assertion.
local function fail(message)
	error(message, 3)
end

function M.assert_equal(expected, actual)
	if actual ~= expected then
		fail(string.format("expected %s, got %s", vim.inspect(expected), vim.inspect(actual)))
	end
end

function M.assert_true(value, message)
	if not value then
		fail(message or "expected value to be truthy")
	end
end

--- A new empty directory, removed again by M.finish_review(). Returns its
--- real path, because macOS keeps temporary files behind a symlink.
function M.temporary_directory()
	local path = vim.fn.tempname()
	vim.fn.mkdir(path, "p")
	table.insert(temporary_directories, path)
	return vim.uv.fs_realpath(path)
end

function M.git(root, ...)
	local result =
		vim.system({ "git", "-C", root, "-c", "user.name=Postilla", "-c", "user.email=postilla@example.com", ... })
			:wait()
	if result.code ~= 0 then
		fail(string.format("git %s failed: %s", table.concat({ ... }, " "), result.stderr or ""))
	end
end

function M.write_file(root, name, lines)
	local path = vim.fs.joinpath(root, name)
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	vim.fn.writefile(lines, path)
end

--- A new, empty repository on the given branch.
function M.repository(branch)
	local root = M.temporary_directory()
	M.git(root, "init", "--quiet", "--initial-branch", branch or "main")
	return root
end

--- Write the files, a map of path to lines, and commit every change.
function M.commit(root, message, files)
	for name, lines in pairs(files or {}) do
		M.write_file(root, name, lines)
	end
	M.git(root, "add", ".")
	M.git(root, "commit", "--quiet", "--message", message)
end

--- A repository with one commit and working-tree changes of every kind: a
--- modified file, a deleted file, a renamed file, and an untracked file.
function M.changed_repository()
	local root = M.repository()
	M.commit(root, "init", {
		["a.lua"] = { "local a = 1", "local removed = 2", "local c = 3", "return a" },
		["gone.lua"] = { "bye" },
		["moved.lua"] = { "one", "two", "three", "four", "five", "six" },
	})

	M.write_file(root, "a.lua", { "local a = 1", "local c = 3", "local added = 4", "return a" })
	vim.fn.delete(vim.fs.joinpath(root, "gone.lua"))
	M.git(root, "mv", "moved.lua", "renamed.lua")
	M.write_file(root, "new.lua", { "brand new" })

	return root
end

--- Call setup() with Postilla's state in a temporary directory, plus the
--- given options.
function M.setup(options)
	require("postilla").setup(vim.tbl_extend("force", { state_dir = M.temporary_directory() }, options or {}))
end

--- Open a diff review of a new M.changed_repository() from its a.lua, and
--- return the repository root. options are passed to setup().
function M.open_review(options)
	local root = M.changed_repository()
	M.setup(options)
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	M.assert_true(require("postilla").diff())
	return root
end

--- Write a comment for the line under the cursor and save it.
function M.save_comment(text)
	require("postilla").comment()
	vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
	vim.fn.maparg("<C-s>", "i", false, true).callback()
end

--- End the review session and remove the temporary directories.
function M.finish_review()
	require("postilla").abort()
	require("postilla.storage").setup()
	for _, path in ipairs(temporary_directories) do
		vim.fn.delete(path, "rf")
	end
	temporary_directories = {}
end

--- Run the tests, or only the one named in $POSTILLA_TEST, and exit with an
--- error when one fails.
function M.run()
	local only = os.getenv("POSTILLA_TEST")
	local failures = {}
	local count = 0

	for _, item in ipairs(tests) do
		if not only or item.name == only then
			count = count + 1
			local ok, err = pcall(item.fn)
			if ok then
				print("PASS " .. item.name)
			else
				table.insert(failures, "FAIL " .. item.name .. "\n" .. err)
			end
		end
	end

	if #failures > 0 then
		print(table.concat(failures, "\n\n"))
		vim.cmd.cquit(1)
	end
	print(string.format("postilla.nvim tests: %d passed", count))
end

return M
