-- The unified layout, and switching between the two layouts.
local h = require("tests.helpers")
local test, assert_equal, assert_true = h.test, h.assert_equal, h.assert_true

local blobs = require("postilla.blobs")
local hunks = require("postilla.hunks")
local postilla = require("postilla")
local revdiff = require("postilla.revdiff")
local state = require("postilla.state")
local unified = require("postilla.unified")
local view = require("postilla.view")

-- A unified buffer that shows the change from old_lines to new_lines.
local function rendered(old_lines, new_lines)
	local bufnr = vim.api.nvim_create_buf(false, true)
	unified.render(bufnr, unified.rows(old_lines, new_lines, hunks.compute(old_lines, new_lines)))
	return bufnr
end

test("merges old and new lines into unified diff rows", function()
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
	local root = h.open_review({ diff = { layout = "unified" } })

	local bufnr = vim.api.nvim_get_current_buf()
	assert_equal("unified", view.layout())
	assert_equal(2, #vim.api.nvim_tabpage_list_wins(0))
	assert_equal("a.lua", unified.info(bufnr).path)
	assert_true(not vim.wo.diff)
	assert_equal(
		"local a = 1|local removed = 2|local c = 3|local added = 4|return a",
		table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "|")
	)
	assert_equal(2, vim.api.nvim_win_get_cursor(0)[1])

	h.save_comment("Do not remove this")
	vim.api.nvim_win_set_cursor(0, { 4, 0 })
	h.save_comment("Why was this added?")
	vim.api.nvim_win_set_cursor(0, { 3, 0 })
	h.save_comment("Unchanged line")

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

	-- The unified buffer mirrors the comments, and follows a deletion.
	local namespace = vim.api.nvim_create_namespace("postilla-unified-comments")
	assert_equal(3, #vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, {}))
	postilla.delete("R1")
	assert_equal(2, #vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, {}))

	postilla.setup({ diff = { layout = "split" } })
	h.finish_review()
end)

test("jumps between changes and maps lines to the working file", function()
	-- Rows: a, -removed, +added, c, d, e, f, +new, g
	local bufnr = rendered(
		{ "a", "removed", "c", "d", "e", "f", "g" },
		{ "a", "added", "c", "d", "e", "f", "new", "g" }
	)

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
	local bufnr = rendered({ "a", "removed", "c", "d" }, { "a", "c", "added", "d" })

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
	h.open_review()
	assert_equal("split", view.layout())
	vim.cmd("wincmd h")
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	h.save_comment("Do not remove this")

	postilla.layout()
	assert_equal("unified", view.layout())
	assert_equal("unified", state.review.layout)
	assert_equal(2, #vim.api.nvim_tabpage_list_wins(0))
	assert_true(unified.info(vim.api.nvim_get_current_buf()) ~= nil)
	assert_equal("local removed = 2", vim.api.nvim_get_current_line())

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
	vim.cmd("wincmd h")
	assert_true(blobs.info(vim.api.nvim_get_current_buf()) ~= nil)
	assert_true(vim.wo.diff)

	postilla.layout("unified")
	postilla.diff_close()
	assert_true(postilla.diff())
	assert_equal("unified", view.layout())

	h.finish_review()
end)
