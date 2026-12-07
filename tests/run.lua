local tests = {}

local function test(name, fn)
	table.insert(tests, { name = name, fn = fn })
end

local function fail(message)
	error(message, 2)
end

local function assert_equal(expected, actual)
	if actual ~= expected then
		fail(string.format("expected %q, got %q", expected, actual))
	end
end

local function assert_true(value, message)
	if not value then
		fail(message or "expected value to be truthy")
	end
end

-- The text of a list of virtual-text chunks, without trailing padding.
local function chunks_text(chunks)
	local text = ""
	for _, chunk in ipairs(chunks) do
		text = text .. chunk[1]
	end
	return (text:gsub("%s+$", ""))
end

-- Marks of the lines a comment is being written for.
local function source_marks(bufnr)
	local namespace = vim.api.nvim_get_namespaces()["postilla-comment-source"]
	if not namespace then
		return {}
	end
	return vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })
end

local function temporary_directory(label)
	local path = vim.fn.tempname() .. "-" .. label
	vim.fn.mkdir(path, "p")
	return vim.fs.normalize(path)
end

test("tracks line ranges as the buffer changes", function()
	local anchors = require("postilla.anchors")
	local namespace = vim.api.nvim_create_namespace("postilla-anchor-movement-test")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four" })
	local comment = {
		bufnr = bufnr,
		line = 2,
		start_line = 2,
		end_line = 3,
		scope = "range",
	}

	anchors.place(comment, namespace)
	vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "inserted" })
	assert_true(anchors.sync(comment, namespace))
	assert_equal(3, comment.start_line)
	assert_equal(4, comment.end_line)
end)

test("marks active comments stale when reviewed text changes", function()
	local anchors = require("postilla.anchors")
	local namespace = vim.api.nvim_create_namespace("postilla-active-stale-test")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "review me", "three" })
	local comment = {
		bufnr = bufnr,
		line = 2,
		start_line = 2,
		target = "review me",
		fingerprint = anchors.fingerprint("review me"),
	}

	anchors.place(comment, namespace)
	vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "changed" })
	assert_true(anchors.sync(comment, namespace))
	assert_true(comment.stale)
	assert_equal("reviewed text changed", comment.stale_reason)

	vim.api.nvim_buf_delete(bufnr, { force = true })
end)

test("relocates saved comments when their target moved", function()
	local anchors = require("postilla.anchors")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "intro", "before", "target one", "target two", "after" })
	local comment = {
		bufnr = bufnr,
		line = 1,
		start_line = 1,
		end_line = 2,
		target = "target one\ntarget two",
		context_before = { "before" },
		context_after = { "after" },
	}

	assert_true(anchors.resolve(comment))
	assert_equal(3, comment.start_line)
	assert_equal(4, comment.end_line)
	assert_true(comment.relocated)
	assert_true(not comment.stale)
end)

test("marks saved comments stale when their target cannot be resolved", function()
	local anchors = require("postilla.anchors")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "new code" })
	local comment = {
		bufnr = bufnr,
		line = 1,
		start_line = 1,
		target = "old code",
	}

	assert_true(not anchors.resolve(comment))
	assert_true(comment.stale)
	assert_equal("reviewed text changed", comment.stale_reason)
end)

test("navigates through comments in file and line order", function()
	local navigation = require("postilla.navigation")
	local comments = {
		{ id = "R3", file = "z.lua", bufnr = 3, start_line = 2 },
		{ id = "R2", file = "a.lua", bufnr = 2, start_line = 8 },
		{ id = "R1", file = "a.lua", bufnr = 2, start_line = 3, end_line = 5 },
	}

	local next_comment = navigation.pick(comments, { bufnr = 2, file = "a.lua", line = 4 }, 1)
	local previous_comment = navigation.pick(comments, { bufnr = 2, file = "a.lua", line = 4 }, -1)
	local wrapped_comment = navigation.pick(comments, { id = "R3", bufnr = 3, file = "z.lua", line = 2 }, 1)

	assert_equal("R2", next_comment.id)
	assert_equal("R3", previous_comment.id)
	assert_equal("R1", wrapped_comment.id)
end)

test("captures a normalized line range with surrounding context", function()
	local location = require("postilla.location")
	local original_buf = vim.api.nvim_get_current_buf()
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(bufnr)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four", "five", "six" })

	local captured = location.capture(1, 5, 3)

	assert_equal(3, captured.line)
	assert_equal(3, captured.start_line)
	assert_equal(5, captured.end_line)
	assert_equal("range", captured.scope)
	assert_equal("three\nfour\nfive", captured.target)
	assert_equal("two", captured.context_before[1])
	assert_equal("six", captured.context_after[1])

	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(bufnr, { force = true })
end)

test("forwards an explicit Ex range to PostillaComment", function()
	local postilla = require("postilla")
	local original_comment = postilla.comment
	local captured_start
	local captured_end

	local original_buf = vim.api.nvim_get_current_buf()
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four" })
	vim.api.nvim_set_current_buf(bufnr)

	vim.cmd("runtime plugin/postilla.lua")
	postilla.comment = function(start_line, end_line)
		captured_start = start_line
		captured_end = end_line
	end
	-- Put the real function back even when the command fails, so later tests
	-- don't run against the stub.
	local ok, err = pcall(vim.cmd, "2,4PostillaComment")
	postilla.comment = original_comment
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(bufnr, { force = true })

	assert_true(ok, err)
	assert_equal(2, captured_start)
	assert_equal(4, captured_end)
end)

test("returns to Normal mode after saving a comment", function()
	local ui = require("postilla.ui")
	local original_win = vim.api.nvim_get_current_win()
	local original_buf = vim.api.nvim_get_current_buf()
	local saved_comment

	vim.bo[original_buf].swapfile = false
	vim.api.nvim_buf_set_lines(original_buf, 0, -1, false, { "one", "two", "three", "four" })
	vim.bo[original_buf].modified = false
	vim.api.nvim_win_set_cursor(original_win, { 3, 0 })
	local original_view = vim.api.nvim_win_call(original_win, vim.fn.winsaveview)

	ui.open_comment_window({ file = "lua/example.lua", line = 3, bufnr = original_buf }, function(comment)
		saved_comment = comment
	end)
	local comment_win = vim.api.nvim_get_current_win()
	assert_true(comment_win ~= original_win, "comment editor did not open in a separate window")
	assert_equal("", vim.api.nvim_win_get_config(comment_win).relative)
	assert_true(vim.wo[comment_win].winfixheight, "comment split height is not fixed")
	assert_true(not vim.wo[comment_win].number, "the comment window should not show line numbers")
	assert_equal(1, #source_marks(original_buf))
	local placeholder = vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })
	assert_equal(1, #placeholder, "the empty comment window should show a placeholder")
	vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Please simplify this" })
	vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
	assert_equal(0, #vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, {}), "typing should remove the placeholder")

	local save_mapping = vim.fn.maparg("<C-s>", "i", false, true)
	local original_stopinsert = vim.cmd.stopinsert
	local stopped_insert = false
	vim.cmd.stopinsert = function()
		stopped_insert = true
		original_stopinsert()
	end

	local ok, err = pcall(save_mapping.callback)
	vim.cmd.stopinsert = original_stopinsert

	assert_true(ok, err)
	assert_true(stopped_insert, "saving did not leave Insert mode")
	assert_equal(original_win, vim.api.nvim_get_current_win())
	local restored_view = vim.api.nvim_win_call(original_win, vim.fn.winsaveview)
	assert_equal(original_view.lnum, restored_view.lnum)
	assert_equal(original_view.topline, restored_view.topline)
	assert_equal(0, #source_marks(original_buf))
	assert_equal("Please simplify this", saved_comment)
end)

test("opens the comment editor in a floating window", function()
	local ui = require("postilla.ui")
	local original_win = vim.api.nvim_get_current_win()
	local original_buf = vim.api.nvim_get_current_buf()

	ui.open_comment_window({ file = "lua/example.lua", line = 1, bufnr = original_buf }, function() end, nil, {
		layout = "float",
		height = 6,
		width = 40,
	})
	local comment_win = vim.api.nvim_get_current_win()
	assert_equal("editor", vim.api.nvim_win_get_config(comment_win).relative)

	local cancel_mapping = vim.fn.maparg("<Esc>", "n", false, true)
	cancel_mapping.callback()
	assert_equal(original_win, vim.api.nvim_get_current_win())
end)

test("sorts RevDiff records and formats file, line, and range annotations", function()
	local revdiff = require("postilla.revdiff")
	local rendered = revdiff.build({
		{
			file = "zeta.lua",
			start_line = 8,
			change_type = "-",
			comment = "Keep this validation.",
		},
		{
			file = "alpha.lua",
			start_line = 12,
			end_line = 18,
			change_type = "+",
			scope = "range",
			comment = "Reduce the nesting.",
		},
		{
			file = "alpha.lua",
			scope = "file",
			comment = "Split this module.",
		},
	})

	assert_equal(
		"## alpha.lua (file-level)\n"
			.. "Split this module.\n"
			.. "\n"
			.. "## alpha.lua:12-18 (+)\n"
			.. "Reduce the nesting.\n"
			.. "\n"
			.. "## zeta.lua:8 (-)\n"
			.. "Keep this validation.\n",
		rendered
	)
end)

test("preserves multiline markdown and escapes RevDiff-like body headers", function()
	local revdiff = require("postilla.revdiff")
	local rendered = revdiff.build({
		{
			file = "lua/example.lua",
			start_line = 4,
			change_type = "+",
			comment = "First paragraph\n## not a record\n  ## also not a record\n### safe subheading",
		},
	})

	assert_equal(
		"## lua/example.lua:4 (+)\n"
			.. "First paragraph\n"
			.. " ## not a record\n"
			.. "   ## also not a record\n"
			.. "### safe subheading\n",
		rendered
	)
end)

test("serializes comments without runtime fields", function()
	local session = require("postilla.session")
	local serialized = session.serializable_comments({
		{
			id = "R1",
			bufnr = 7,
			extmark_id = 11,
			root = "/tmp/project",
			file = "lua/example.lua",
			line = 3,
			start_line = 3,
			end_line = 5,
			change_type = "+",
			scope = "range",
			target = "target",
			context_before = { "before" },
			context_after = { "after" },
			comment = "comment",
		},
	})

	assert_equal(1, #serialized)
	assert_equal(nil, serialized[1].bufnr)
	assert_equal(nil, serialized[1].extmark_id)
	assert_equal("R1", serialized[1].id)
	assert_equal("lua/example.lua", serialized[1].file)
	assert_equal(3, serialized[1].start_line)
	assert_equal(5, serialized[1].end_line)
	assert_equal("+", serialized[1].change_type)
	assert_equal("range", serialized[1].scope)
end)

test("saves sessions and output below the configured state directory", function()
	local revdiff = require("postilla.revdiff")
	local session = require("postilla.session")
	local storage = require("postilla.storage")
	local project_root = temporary_directory("postilla-save-project")
	local state_root = temporary_directory("postilla-save-state")

	storage.setup({ state_dir = state_root })
	local saved = session.save({
		root = project_root,
		next_id = 2,
		comments = {
			{
				id = "R1",
				root = project_root,
				file = "lua/example.lua",
				line = 3,
				target = "return value",
				context_before = {},
				context_after = {},
				comment = "Keep this",
			},
		},
	})
	local review_path, review_error = revdiff.save("review output\n", project_root)

	assert_true(saved)
	assert_equal(nil, review_error)
	assert_true(vim.startswith(session.path(project_root), state_root .. "/"))
	assert_true(vim.startswith(review_path, state_root .. "/"))
	assert_equal(0, vim.fn.isdirectory(vim.fs.joinpath(project_root, ".local-review")))

	storage.setup()
	vim.fn.delete(project_root, "rf")
	vim.fn.delete(state_root, "rf")
end)

test("returns project-relative paths", function()
	local paths = require("postilla.paths")
	local root = vim.fs.normalize("/tmp/postilla-root")
	local file = vim.fs.joinpath(root, "lua", "example.lua")

	assert_equal("lua/example.lua", paths.relative_path(root, file))
	assert_equal("[No Name]", paths.relative_path(root, ""))
end)

local function git(root, ...)
	local result =
		vim.system({ "git", "-C", root, "-c", "user.name=Postilla", "-c", "user.email=postilla@example.com", ... })
			:wait()
	if result.code ~= 0 then
		fail(string.format("git %s failed: %s", table.concat({ ... }, " "), result.stderr or ""))
	end
end

local function write_file(root, name, lines)
	local path = vim.fs.joinpath(root, name)
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	vim.fn.writefile(lines, path)
end

-- A repository with one commit and working-tree changes of every kind: a
-- modified file, a deleted file, a renamed file, and an untracked file.
local function changed_repository(label)
	local root = vim.uv.fs_realpath(temporary_directory(label))

	git(root, "init", "--quiet")
	write_file(root, "a.lua", { "local a = 1", "local removed = 2", "local c = 3", "return a" })
	write_file(root, "gone.lua", { "bye" })
	write_file(root, "moved.lua", { "one", "two", "three", "four", "five", "six" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")

	write_file(root, "a.lua", { "local a = 1", "local c = 3", "local added = 4", "return a" })
	vim.fn.delete(vim.fs.joinpath(root, "gone.lua"))
	git(root, "mv", "moved.lua", "renamed.lua")
	write_file(root, "new.lua", { "brand new" })

	return root
end

local function save_comment(text)
	require("postilla").comment()
	vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
	vim.fn.maparg("<C-s>", "i", false, true).callback()
end

local function finish_review(...)
	require("postilla").abort()
	require("postilla.storage").setup()
	for _, directory in ipairs({ ... }) do
		vim.fn.delete(directory, "rf")
	end
end

test("parses changed files with renames from git name-status output", function()
	local git_module = require("postilla.git")
	local entries =
		git_module.parse_name_status("M\0a.lua\0D\0gone.lua\0R100\0moved.lua\0renamed.lua\0A\0new file.lua\0")

	assert_equal(4, #entries)
	assert_equal("M", entries[1].status)
	assert_equal("a.lua", entries[1].path)
	assert_equal("D", entries[2].status)
	assert_equal("R", entries[3].status)
	assert_equal("moved.lua", entries[3].old_path)
	assert_equal("renamed.lua", entries[3].path)
	assert_equal("new file.lua", entries[4].path)
end)

test("parses line counts, renames, and binary files from git numstat output", function()
	local git_module = require("postilla.git")
	local counts = git_module.parse_numstat("3\t1\ta.lua\0002\t0\t\0moved.lua\0renamed.lua\0-\t-\timage.png\0")

	assert_equal(3, counts["a.lua"].added)
	assert_equal(1, counts["a.lua"].removed)
	assert_equal(2, counts["renamed.lua"].added)
	assert_true(counts["image.png"].binary)
end)

test("classifies old lines as removed or maps them to the new version", function()
	local hunks = require("postilla.hunks")
	local computed = hunks.compute({ "a", "removed", "c", "d" }, { "a", "c", "added", "d" })

	assert_true(hunks.is_removed(computed, 2))
	assert_true(not hunks.is_removed(computed, 3))
	assert_equal(1, hunks.to_new_line(computed, 1))
	assert_equal(nil, hunks.to_new_line(computed, 2))
	assert_equal(2, hunks.to_new_line(computed, 3))
	assert_equal(4, hunks.to_new_line(computed, 4))
	assert_true(hunks.is_added(computed, 3))
	assert_true(not hunks.is_added(computed, 2))

	local kind = hunks.classify_old_range(computed, 1, 2)
	assert_equal("removed", kind)
	local context_kind, first_line, last_line = hunks.classify_old_range(computed, 3, 4)
	assert_equal("context", context_kind)
	assert_equal(2, first_line)
	assert_equal(4, last_line)
end)

test("groups files by path into implementation, tests, documentation, and generated", function()
	local groups = require("postilla.groups")
	local expected = {
		["lua/postilla/init.lua"] = "implementation",
		["cmd/server/main.go"] = "implementation",
		["requirements.txt"] = "implementation",
		["internal/store/store_test.go"] = "tests",
		["tests/run.lua"] = "tests",
		["src/app.test.tsx"] = "tests",
		["src/test/scala/FooSpec.scala"] = "tests",
		["README.md"] = "documentation",
		["doc/postilla.txt"] = "documentation",
		["LICENSE"] = "documentation",
		["go.sum"] = "generated",
		["lazy-lock.json"] = "generated",
		["api/v1/service.pb.go"] = "generated",
		["vendor/github.com/pkg/errors/errors.go"] = "generated",
	}

	for path, group in pairs(expected) do
		assert_equal(path .. " " .. group, path .. " " .. groups.classify_path(path))
	end
end)

test("reads the group from git attributes and generated-code headers", function()
	local groups = require("postilla.groups")

	assert_equal("generated", groups.from_attributes({ ["linguist-generated"] = "true" }))
	assert_equal("tests", groups.from_attributes({ ["review-test"] = "set", ["review-generated"] = "unspecified" }))
	assert_equal(nil, groups.from_attributes({ ["review-test"] = "unset" }))
	assert_true(groups.has_generated_header({ "// Code generated by mockery v2. DO NOT EDIT.", "", "package mocks" }))
	assert_true(not groups.has_generated_header({ "package main" }))
end)

test("serializes the diff side and base of old-side comments only", function()
	local session = require("postilla.session")
	local serialized = session.serializable_comments({
		{ id = "R1", file = "a.lua", line = 2, side = "old", base = "abc123", change_type = "-", comment = "old" },
		{ id = "R2", file = "a.lua", line = 3, base = "abc123", change_type = "+", comment = "new" },
	})

	assert_equal("old", serialized[1].side)
	assert_equal("abc123", serialized[1].base)
	assert_equal(nil, serialized[2].side)
	assert_equal(nil, serialized[2].base)
end)

test("lists modified, deleted, renamed, and untracked files in a diff review", function()
	local postilla = require("postilla")
	local state = require("postilla.state")
	local view = require("postilla.view")
	local root = changed_repository("postilla-diff-list")
	local state_root = temporary_directory("postilla-diff-list-state")
	local tab_count = #vim.api.nvim_list_tabpages()

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())

	local files = state.review.files
	assert_equal(4, #files)
	assert_equal("M", files[1].status)
	assert_equal("a.lua", files[1].path)
	assert_equal("D", files[2].status)
	assert_equal("A", files[3].status)
	assert_equal("new.lua", files[3].path)
	assert_equal("R", files[4].status)
	assert_equal("moved.lua", files[4].old_path)

	assert_true(view.in_review_tab(), "the review tab is not focused")
	assert_equal(tab_count + 1, #vim.api.nvim_list_tabpages())
	assert_equal(3, #vim.api.nvim_tabpage_list_wins(0))
	assert_equal("a.lua", state.review.current)
	assert_true(vim.wo.diff, "the working file is not in diff mode")
	assert_equal(vim.fs.joinpath(root, "a.lua"), vim.api.nvim_buf_get_name(0))
	assert_true(vim.wo.winhighlight:find("DiffAdd:PostillaDiffAdded", 1, true) ~= nil)
	vim.cmd("wincmd h")
	assert_true(
		vim.wo.winhighlight:find("DiffAdd:PostillaDiffRemoved", 1, true) ~= nil,
		"lines only in the old version should be coloured as removed"
	)
	vim.cmd("wincmd l")

	postilla.diff_close()
	assert_equal(tab_count, #vim.api.nvim_list_tabpages())
	assert_equal(vim.fs.joinpath(root, "a.lua"), vim.api.nvim_buf_get_name(0))
	assert_true(not vim.wo.diff, "closing the review should leave diff mode")
	assert_equal("", vim.wo.winhighlight)

	finish_review(root, state_root)
end)

test("exports comments on removed, added, and context lines of a diff", function()
	local postilla = require("postilla")
	local blobs = require("postilla.blobs")
	local revdiff = require("postilla.revdiff")
	local state = require("postilla.state")
	local root = changed_repository("postilla-diff-comments")
	local state_root = temporary_directory("postilla-diff-comments-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	local window_count = #vim.api.nvim_tabpage_list_wins(0)

	vim.cmd("wincmd h")
	assert_true(blobs.info(vim.api.nvim_get_current_buf()) ~= nil, "the old version is not left of the working file")
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	save_comment("Do not remove this")
	vim.api.nvim_win_set_cursor(0, { 3, 0 })
	save_comment("Unchanged line, commented in the old version")

	vim.cmd("wincmd l")
	vim.api.nvim_win_set_cursor(0, { 3, 0 })
	save_comment("Why was this added?")

	assert_equal("old", state.comments[1].side)
	assert_equal(state.review.base, state.comments[1].base)
	assert_equal(nil, state.comments[2].side)
	assert_equal(2, state.comments[2].start_line)
	assert_equal(window_count, #vim.api.nvim_tabpage_list_wins(0))
	assert_equal(
		"## a.lua:2 (-)\n"
			.. "Do not remove this\n"
			.. "\n"
			.. "## a.lua:2 ( )\n"
			.. "Unchanged line, commented in the old version\n"
			.. "\n"
			.. "## a.lua:3 (+)\n"
			.. "Why was this added?\n",
		revdiff.build(state.comments)
	)

	for _, comment in ipairs(state.comments) do
		local extmarks = vim.api.nvim_buf_get_extmarks(comment.bufnr, state.namespace, 0, -1, { details = true })
		assert_true(extmarks[1][4].virt_text ~= nil, "markers inside the diff should not use virtual lines")
	end

	finish_review(root, state_root)
end)

test("comments on a deleted file from its old version", function()
	local postilla = require("postilla")
	local revdiff = require("postilla.revdiff")
	local review_model = require("postilla.review")
	local state = require("postilla.state")
	local root = changed_repository("postilla-diff-deleted")
	local state_root = temporary_directory("postilla-diff-deleted-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	postilla.next_file()

	assert_equal("gone.lua", state.review.current)
	assert_equal("bye", vim.api.nvim_get_current_line())
	save_comment("Why delete this file?")
	assert_equal("## gone.lua:1 (-)\nWhy delete this file?\n", revdiff.build(state.comments))
	assert_equal(1, review_model.comment_count(review_model.find(state.review, "gone.lua"), state.comments))

	finish_review(root, state_root)
end)

test("moves through files and clears the reviewed flag when a file changes", function()
	local postilla = require("postilla")
	local review_model = require("postilla.review")
	local state = require("postilla.state")
	local root = changed_repository("postilla-diff-reviewed")
	local state_root = temporary_directory("postilla-diff-reviewed-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())

	postilla.toggle_reviewed()
	assert_true(review_model.find(state.review, "a.lua").reviewed)
	assert_equal("gone.lua", state.review.current)
	postilla.previous_file()
	assert_equal("a.lua", state.review.current)
	postilla.previous_file()
	assert_equal("renamed.lua", state.review.current)

	write_file(root, "a.lua", { "local a = 1", "return a" })
	review_model.refresh(state.review)
	assert_true(not review_model.find(state.review, "a.lua").reviewed, "an edited file should need review again")

	postilla.diff_close()
	vim.cmd.edit(vim.fs.joinpath(root, "renamed.lua"))
	assert_true(not vim.wo.diff, "a reviewed file should open outside diff mode afterwards")
	assert_equal("", vim.wo.winbar)

	finish_review(root, state_root)
end)

test("merges old and new lines into unified diff rows", function()
	local hunks = require("postilla.hunks")
	local unified = require("postilla.unified")
	local old_lines = { "a", "removed", "c", "d" }
	local new_lines = { "a", "c", "added", "d" }
	local rows = unified.rows(old_lines, new_lines, hunks.compute(old_lines, new_lines))

	local summary = {}
	for _, row in ipairs(rows) do
		table.insert(summary, string.format("%s %s/%s %s", row.kind, row.old or "-", row.new or "-", row.text))
	end
	assert_equal(
		"context 1/1 a|removed 2/- removed|context 3/2 c|added -/3 added|context 4/4 d",
		table.concat(summary, "|")
	)

	local deleted = unified.rows({ "one", "two" }, {}, hunks.compute({ "one", "two" }, {}))
	assert_equal(2, #deleted)
	assert_equal("removed", deleted[2].kind)
	local added = unified.rows({}, { "one" }, hunks.compute({}, { "one" }))
	assert_equal("added", added[1].kind)
	assert_equal(1, added[1].new)
end)

test("comments on removed, added, and unchanged lines in the unified layout", function()
	local postilla = require("postilla")
	local revdiff = require("postilla.revdiff")
	local state = require("postilla.state")
	local unified = require("postilla.unified")
	local view = require("postilla.view")
	local root = changed_repository("postilla-unified-comments")
	local state_root = temporary_directory("postilla-unified-comments-state")

	postilla.setup({ state_dir = state_root, diff = { layout = "unified" } })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())

	local bufnr = vim.api.nvim_get_current_buf()
	assert_equal("unified", view.layout())
	assert_equal(2, #vim.api.nvim_tabpage_list_wins(0))
	assert_equal("a.lua", unified.info(bufnr).path)
	assert_true(not vim.wo.diff)
	assert_true(not vim.wo.list, "the unified layout should not show whitespace markers")
	assert_true(vim.wo.foldtext:find("postilla") ~= nil)
	assert_true(vim.wo.fillchars:find("fold: ", 1, true) ~= nil)
	assert_equal(
		"local a = 1|local removed = 2|local c = 3|local added = 4|return a",
		table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "|")
	)
	assert_equal(2, vim.api.nvim_win_get_cursor(0)[1])

	save_comment("Do not remove this")
	vim.api.nvim_win_set_cursor(0, { 4, 0 })
	save_comment("Why was this added?")
	vim.api.nvim_win_set_cursor(0, { 3, 0 })
	save_comment("Unchanged line")

	assert_equal("old", state.comments[1].side)
	assert_equal(state.review.base, state.comments[1].base)
	assert_equal(nil, state.comments[2].side)
	assert_equal(vim.fs.joinpath(root, "a.lua"), vim.api.nvim_buf_get_name(state.comments[2].bufnr))
	assert_equal(
		"## a.lua:2 (-)\n"
			.. "Do not remove this\n"
			.. "\n"
			.. "## a.lua:2 ( )\n"
			.. "Unchanged line\n"
			.. "\n"
			.. "## a.lua:3 (+)\n"
			.. "Why was this added?\n",
		revdiff.build(state.comments)
	)

	local mirrored = vim.api.nvim_buf_get_extmarks(
		bufnr,
		vim.api.nvim_create_namespace("postilla-unified-comments"),
		0,
		-1,
		{ details = true }
	)
	assert_equal(3, #mirrored)
	assert_equal(1, mirrored[1][2])
	assert_true(chunks_text(mirrored[1][4].virt_lines[1]):find("◆ R1  line 2 · removed", 1, true) ~= nil)
	assert_true(chunks_text(mirrored[1][4].virt_lines[2]):find("│ Do not remove this", 1, true) ~= nil)
	assert_true(vim.wo.winbar:find("postilla", 1, true) ~= nil, "the winbar should be drawn by Postilla")
	vim.g.statusline_winid = vim.api.nvim_get_current_win()
	local winbar = view.winbar()
	vim.g.statusline_winid = nil
	assert_true(winbar:find("a.lua", 1, true) ~= nil, winbar)
	assert_true(winbar:find("change 1/2", 1, true) ~= nil, winbar)
	assert_true(winbar:find("◆ 3", 1, true) ~= nil, winbar)

	postilla.delete("R1")
	assert_equal(
		2,
		#vim.api.nvim_buf_get_extmarks(bufnr, vim.api.nvim_create_namespace("postilla-unified-comments"), 0, -1, {})
	)

	finish_review(root, state_root)
	postilla.setup({ diff = { layout = "split" } })
end)

test("jumps between changes and maps lines to the working file", function()
	local hunks = require("postilla.hunks")
	local unified = require("postilla.unified")
	local old_lines = { "a", "removed", "c", "d", "e", "f", "g" }
	local new_lines = { "a", "added", "c", "d", "e", "f", "new", "g" }
	local bufnr = vim.api.nvim_create_buf(false, true)
	unified.render(bufnr, unified.rows(old_lines, new_lines, hunks.compute(old_lines, new_lines)))
	-- Rows: a, -removed, +added, c, d, e, f, +new, g

	assert_equal(2, unified.next_change(bufnr, 1, 1))
	assert_equal(8, unified.next_change(bufnr, 2, 1))
	assert_equal(nil, unified.next_change(bufnr, 8, 1))
	assert_equal(2, unified.next_change(bufnr, 8, -1))

	assert_equal(2, unified.working_line(bufnr, 3))
	local line, same = unified.working_line(bufnr, 2)
	assert_equal(2, line, "a removed line maps to the next line of the working file")
	assert_true(not same)

	vim.api.nvim_buf_delete(bufnr, { force = true })
end)

test("treats a selection of removed and added lines as a comment on the new code", function()
	local hunks = require("postilla.hunks")
	local unified = require("postilla.unified")
	local old_lines = { "a", "removed", "c", "d" }
	local new_lines = { "a", "c", "added", "d" }
	local bufnr = vim.api.nvim_create_buf(false, true)
	unified.render(bufnr, unified.rows(old_lines, new_lines, hunks.compute(old_lines, new_lines)))

	local removed = unified.selection(bufnr, 1, 2)
	assert_equal("old", removed.side)
	assert_equal(1, removed.first_line)
	assert_equal(2, removed.last_line)
	assert_equal("-", removed.change_type)

	local mixed = unified.selection(bufnr, 2, 4)
	assert_equal("new", mixed.side)
	assert_equal(2, mixed.first_line)
	assert_equal(3, mixed.last_line)
	assert_equal("+", mixed.change_type)

	local context = unified.selection(bufnr, 5, 5)
	assert_equal("new", context.side)
	assert_equal(4, context.first_line)
	assert_equal(" ", context.change_type)

	vim.api.nvim_buf_delete(bufnr, { force = true })
end)

test("switches between the split and unified layouts on the same line", function()
	local postilla = require("postilla")
	local blobs = require("postilla.blobs")
	local state = require("postilla.state")
	local unified = require("postilla.unified")
	local view = require("postilla.view")
	local root = changed_repository("postilla-layout-switch")
	local state_root = temporary_directory("postilla-layout-switch-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	assert_equal("split", view.layout())
	vim.cmd("wincmd h")
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	save_comment("Do not remove this")

	postilla.layout()
	assert_equal("unified", view.layout())
	assert_equal("unified", state.review.layout)
	assert_equal(2, #vim.api.nvim_tabpage_list_wins(0))
	assert_true(unified.info(vim.api.nvim_get_current_buf()) ~= nil)
	assert_equal("local removed = 2", vim.api.nvim_get_current_line())
	assert_true(not vim.wo.number, "the unified layout shows its own line numbers")

	postilla.next()
	assert_true(unified.info(vim.api.nvim_get_current_buf()) ~= nil, "comment jumps should stay in the diff")
	assert_equal("local removed = 2", vim.api.nvim_get_current_line())
	postilla.next_file()
	assert_equal("gone.lua", state.review.current)
	assert_equal("bye", vim.api.nvim_get_current_line())
	postilla.previous_file()

	vim.api.nvim_win_set_cursor(0, { 4, 0 })
	postilla.layout("split")
	assert_equal("split", view.layout())
	assert_equal(3, #vim.api.nvim_tabpage_list_wins(0))
	assert_true(vim.wo.diff)
	assert_equal("local added = 4", vim.api.nvim_get_current_line())
	assert_equal(vim.o.number, vim.wo.number)
	assert_equal(vim.o.list, vim.wo.list)
	assert_equal(vim.o.foldtext, vim.wo.foldtext)
	vim.cmd("wincmd h")
	assert_true(blobs.info(vim.api.nvim_get_current_buf()) ~= nil)
	assert_true(vim.wo.diff)

	postilla.layout("unified")
	postilla.diff_close()
	assert_true(postilla.diff())
	assert_equal("unified", view.layout())

	finish_review(root, state_root)
end)

test("starts the review again when the checkout leaves its base", function()
	local postilla = require("postilla")
	local state = require("postilla.state")
	local root = vim.uv.fs_realpath(temporary_directory("postilla-diff-moved"))
	local state_root = temporary_directory("postilla-diff-moved-state")

	git(root, "init", "--quiet")
	git(root, "checkout", "--quiet", "-b", "trunk")
	write_file(root, "shared.lua", { "shared" })
	write_file(root, "other.lua", { "other" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")

	git(root, "checkout", "--quiet", "-b", "first")
	write_file(root, "first.lua", { "first branch" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "first branch work")
	write_file(root, "shared.lua", { "shared", "uncommitted on first" })

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "shared.lua"))
	assert_true(postilla.diff())
	local first_base = state.review.base
	postilla.layout("unified")
	postilla.diff_close()

	-- Committing on top keeps the review and its base.
	git(root, "commit", "--quiet", "--all", "--message", "more work on first")
	write_file(root, "other.lua", { "other", "uncommitted" })
	assert_true(postilla.diff())
	assert_equal(first_base, state.review.base)
	assert_equal(2, #state.review.files)
	postilla.diff_close()

	-- Switching to a branch without that base starts again from HEAD.
	vim.cmd("silent! %bwipeout!")
	git(root, "checkout", "--quiet", "--", "other.lua")
	git(root, "checkout", "--quiet", "-b", "second", "trunk")
	write_file(root, "other.lua", { "other", "second branch" })
	vim.cmd.edit(vim.fs.joinpath(root, "other.lua"))
	assert_true(postilla.diff())

	local head = vim.trim(vim.fn.system({ "git", "-C", root, "rev-parse", "HEAD" }))
	assert_equal(head, state.review.base)
	assert_equal("HEAD", state.review.base_ref)
	assert_equal(1, #state.review.files)
	assert_equal("other.lua", state.review.files[1].path)
	assert_equal("unified", state.review.layout, "how the review is shown should carry over")

	finish_review(root, state_root)
end)

test("forgets a review from another branch quietly when there is nothing to show", function()
	local postilla = require("postilla")
	local session = require("postilla.session")
	local state = require("postilla.state")
	local root = vim.uv.fs_realpath(temporary_directory("postilla-diff-stale"))
	local state_root = temporary_directory("postilla-diff-stale-state")

	git(root, "init", "--quiet")
	git(root, "checkout", "--quiet", "-b", "main")
	write_file(root, "shared.lua", { "shared" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")
	git(root, "checkout", "--quiet", "-b", "first")
	write_file(root, "first.lua", { "first" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "first")
	write_file(root, "shared.lua", { "shared", "uncommitted" })

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "shared.lua"))
	assert_true(postilla.diff())
	postilla.diff_close()

	vim.cmd("silent! %bwipeout!")
	git(root, "checkout", "--quiet", "--", "shared.lua")
	git(root, "checkout", "--quiet", "-b", "second", "main")
	write_file(root, "second.lua", { "second" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "second")
	vim.cmd.edit(vim.fs.joinpath(root, "second.lua"))

	local messages = {}
	local original_notify = vim.notify
	vim.notify = function(message)
		table.insert(messages, message)
	end
	local opened = postilla.diff()
	local opened_again = postilla.diff()
	vim.notify = original_notify

	assert_true(not opened and not opened_again)
	assert_equal(2, #messages)
	assert_equal("Postilla: no uncommitted changes. To review this branch, run :PostillaDiff main", messages[1])
	assert_equal(messages[1], messages[2])
	assert_equal(nil, state.review)
	assert_equal(0, vim.fn.filereadable(session.path(root)), "the stale review should not be saved any more")

	finish_review(root, state_root)
end)

test("compares a branch with the commit where it forked", function()
	local postilla = require("postilla")
	local state = require("postilla.state")
	local root = vim.uv.fs_realpath(temporary_directory("postilla-diff-fork"))
	local state_root = temporary_directory("postilla-diff-fork-state")

	git(root, "init", "--quiet")
	git(root, "checkout", "--quiet", "-b", "trunk")
	write_file(root, "shared.lua", { "shared" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")
	git(root, "checkout", "--quiet", "-b", "feature")
	write_file(root, "feature.lua", { "feature" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "feature work")
	git(root, "checkout", "--quiet", "trunk")
	write_file(root, "later.lua", { "landed on trunk after the fork" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "later trunk work")
	git(root, "checkout", "--quiet", "feature")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "feature.lua"))
	assert_true(postilla.diff("trunk"))

	assert_equal("trunk", state.review.base_ref)
	assert_equal(1, #state.review.files)
	assert_equal("feature.lua", state.review.files[1].path)
	assert_equal("A", state.review.files[1].status)

	finish_review(root, state_root)
end)

test("restores a diff review and its old-side comments", function()
	local postilla = require("postilla")
	local review_model = require("postilla.review")
	local session = require("postilla.session")
	local state = require("postilla.state")
	local root = changed_repository("postilla-diff-restore")
	local state_root = temporary_directory("postilla-diff-restore-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	vim.cmd("wincmd h")
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	save_comment("Do not remove this")
	postilla.next_file()
	postilla.next_file()
	assert_equal("new.lua", state.review.current)
	postilla.toggle_reviewed()
	postilla.diff_close()
	local base = state.review.base

	local restored = { comments = {}, buffers = {} }
	assert_true(session.load(root, restored, function(comment)
		require("postilla.anchors").resolve(comment)
	end))

	assert_equal(1, #restored.comments)
	assert_equal("old", restored.comments[1].side)
	assert_equal("-", restored.comments[1].change_type)
	assert_true(not restored.comments[1].stale, "the old-side comment should find its text again")
	assert_equal(base, restored.review.base)
	review_model.refresh(restored.review)
	assert_true(review_model.find(restored.review, "new.lua").reviewed)

	finish_review(root, state_root)
end)

test("wraps and truncates text by screen cells", function()
	local text = require("postilla.text")

	assert_equal("a bb|ccc|dddd", table.concat(text.wrap("a bb ccc dddd", 6), "|"))
	assert_equal("abcd|efgh|ij", table.concat(text.wrap("abcdefghij", 4), "|"))
	assert_equal("abc…", text.truncate("abcdefgh", 4, "…"))
	assert_equal("a...", text.truncate("abcdefgh", 4, "..."))
	assert_equal("abc", text.truncate("abc", 4, "…"))
end)

local failures = {}

for _, item in ipairs(tests) do
	local ok, err = pcall(item.fn)
	if ok then
		print("PASS " .. item.name)
	else
		table.insert(failures, "FAIL " .. item.name .. "\n" .. err)
	end
end

if #failures > 0 then
	print(table.concat(failures, "\n\n"))
	vim.cmd.cquit(1)
end

print(string.format("postilla.nvim tests: %d passed", #tests))
