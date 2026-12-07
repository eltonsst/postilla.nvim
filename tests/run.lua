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

-- The 0-based rows of a list of extmarks, as "1|2|3".
local function extmark_rows(marks)
	local rows = {}
	for _, mark in ipairs(marks) do
		table.insert(rows, mark[2])
	end
	return table.concat(rows, "|")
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

test("formats virtual text with a compact preview", function()
	local markers = require("postilla.markers")
	local label = markers.format_virt_text("R1", "> Consider extracting this helper because it is long")

	assert_equal("◆ R1  Consider extracting this help…", label)
end)

test("formats multiline virtual text with an ellipsis", function()
	local markers = require("postilla.markers")
	local label = markers.format_virt_text("R2", "First line\nSecond line")

	assert_equal("◆ R2  First line…", label)
end)

test("includes the selected range in virtual text", function()
	local markers = require("postilla.markers")
	local label = markers.format_virt_text("R3", "Review this block", 4, 7)

	assert_equal("◆ R3 4-7  Review this block", label)
end)

test("marks stale review comments in virtual text", function()
	local markers = require("postilla.markers")
	local label = markers.format_virt_text("R4", "Original code changed", 8, nil, true)

	assert_equal("⚠ R4  Original code changed", label)
end)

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

test("refreshes an existing marker in place", function()
	local markers = require("postilla.markers")
	local namespace = vim.api.nvim_create_namespace("postilla-test")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "target" })

	local comment = {
		id = "R1",
		bufnr = bufnr,
		line = 1,
		comment = "old text",
	}

	comment.extmark_id = markers.place(comment, namespace)
	comment.comment = "new text"
	markers.refresh(comment, namespace)

	local extmarks = vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })
	assert_equal(1, #extmarks)
	assert_equal(comment.extmark_id, extmarks[1][1])
	assert_equal("◆ R1  new text", chunks_text(extmarks[1][4].virt_text))
end)

test("places a range comment marker on the final selected line", function()
	local markers = require("postilla.markers")
	local namespace = vim.api.nvim_create_namespace("postilla-range-marker-test")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four", "five" })

	markers.place({
		id = "R1",
		bufnr = bufnr,
		line = 2,
		start_line = 2,
		end_line = 4,
		comment = "Review this block",
	}, namespace)

	local extmarks = vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })
	assert_equal(1, #extmarks)
	assert_equal(3, extmarks[1][2])
	assert_equal("◆ R1 2-4  Review this block", chunks_text(extmarks[1][4].virt_text))
end)

test("renders comments below the source with virtual-line markers", function()
	local markers = require("postilla.markers")
	local namespace = vim.api.nvim_create_namespace("postilla-virtual-line-marker-test")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "target" })

	markers.place({ id = "R1", bufnr = bufnr, line = 1, comment = "Review this" }, namespace, {
		style = "virtual_line",
	})

	local extmarks = vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })
	local box = extmarks[1][4].virt_lines
	assert_equal(3, #box)
	assert_true(vim.startswith(chunks_text(box[1]), " ╭─ ◆ R1  line 1 ─"), chunks_text(box[1]))
	assert_true(vim.endswith(chunks_text(box[1]), "─╮"), chunks_text(box[1]))
	assert_true(vim.startswith(chunks_text(box[2]), " │ Review this "), chunks_text(box[2]))
	assert_true(chunks_text(box[3]):find(" :PostillaEdit R1 ─╯", 1, true) ~= nil, chunks_text(box[3]))
end)

test("fits a comment box in a window whose sign column appears with it", function()
	local markers = require("postilla.markers")
	local namespace = vim.api.nvim_create_namespace("postilla-box-width-test")
	local previous = vim.api.nvim_get_current_buf()
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "target" })
	vim.api.nvim_set_current_buf(bufnr)
	vim.wo.number = true
	vim.wo.signcolumn = "auto"
	vim.cmd.redraw()

	-- The range sign makes the sign column appear, but only at the next redraw.
	markers.place({ id = "R1", bufnr = bufnr, line = 1, comment = "Review this" }, namespace, {
		style = "virtual_line",
	})
	vim.cmd.redraw()
	local box = vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })[1][4].virt_lines
	local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
	local number = vim.wo.number

	vim.api.nvim_set_current_buf(previous)
	vim.wo.number = false
	vim.api.nvim_buf_delete(bufnr, { force = true })
	assert_true(number)
	assert_equal(info.width - info.textoff - 1, vim.fn.strdisplaywidth(chunks_text(box[1])))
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

test("registers the configured comment keymap in Normal and Visual modes", function()
	local postilla = require("postilla")
	local keymap = "<leader>rC"
	local original_comment = postilla.comment
	local captured_start
	local captured_end

	postilla.setup({ keymap = keymap })
	local normal_mapping = vim.fn.maparg(keymap, "n", false, true)
	local visual_mapping = vim.fn.maparg(keymap, "x", false, true)
	assert_true(normal_mapping.callback ~= nil, "Normal-mode comment mapping is missing")
	assert_true(visual_mapping.callback ~= nil, "Visual-mode comment mapping is missing")

	local bufnr = vim.api.nvim_get_current_buf()
	vim.bo[bufnr].swapfile = false
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four" })
	vim.bo[bufnr].modified = false
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	vim.cmd("normal! Vj")

	postilla.comment = function(start_line, end_line)
		captured_start = start_line
		captured_end = end_line
	end
	visual_mapping.callback()
	postilla.comment = original_comment
	vim.api.nvim_feedkeys("\27", "nx", false)

	assert_equal(2, captured_start)
	assert_equal(3, captured_end)
	assert_equal("two", vim.api.nvim_buf_get_lines(bufnr, 1, 2, false)[1])
	assert_equal("three", vim.api.nvim_buf_get_lines(bufnr, 2, 3, false)[1])
end)

test("creates a range comment from the Visual-mode keymap", function()
	local postilla = require("postilla")
	local revdiff = require("postilla.revdiff")
	local state = require("postilla.state")
	local storage = require("postilla.storage")
	local state_root = temporary_directory("postilla-visual-range-state")
	local keymap = "<leader>rR"
	local bufnr = vim.api.nvim_get_current_buf()

	postilla.setup({ keymap = keymap, state_dir = state_root })
	vim.bo[bufnr].swapfile = false
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four" })
	vim.bo[bufnr].modified = false
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	vim.cmd("normal! Vj")
	vim.fn.maparg(keymap, "x", false, true).callback()
	vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Review this range" })
	vim.fn.maparg("<C-s>", "i", false, true).callback()

	assert_equal(1, #state.comments)
	assert_equal("range", state.comments[1].scope)
	assert_equal(2, state.comments[1].start_line)
	assert_equal(3, state.comments[1].end_line)
	assert_equal("Review this range", state.comments[1].comment)
	assert_equal("## [No Name]:2-3 ( )\nReview this range\n", revdiff.build(state.comments))
	assert_equal("n", vim.api.nvim_get_mode().mode)
	assert_equal("two", vim.api.nvim_buf_get_lines(bufnr, 1, 2, false)[1])
	assert_equal("three", vim.api.nvim_buf_get_lines(bufnr, 2, 3, false)[1])
	assert_true(postilla.export())
	assert_equal(1, #state.comments)
	assert_true(state.active, "export should keep the review session active")

	postilla.abort()
	storage.setup()
	vim.fn.delete(state_root, "rf")
end)

test("forwards an explicit Ex range to PostillaComment", function()
	local postilla = require("postilla")
	local original_comment = postilla.comment
	local captured_start
	local captured_end

	vim.cmd("runtime plugin/postilla.lua")
	postilla.comment = function(start_line, end_line)
		captured_start = start_line
		captured_end = end_line
	end
	vim.cmd("2,4PostillaComment")
	postilla.comment = original_comment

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

test("shows and highlights the full range while writing a comment", function()
	local ui = require("postilla.ui")
	local original_win = vim.api.nvim_get_current_win()
	local original_buf = vim.api.nvim_get_current_buf()
	local original_matches = vim.api.nvim_win_call(original_win, vim.fn.getmatches)

	vim.api.nvim_buf_set_lines(original_buf, 0, -1, false, { "one", "two", "three", "four" })
	vim.bo[original_buf].modified = false
	ui.open_comment_window({
		file = "lua/example.lua",
		line = 2,
		start_line = 2,
		end_line = 4,
		bufnr = original_buf,
	}, function() end)

	local comment_win = vim.api.nvim_get_current_win()
	assert_true(vim.wo[comment_win].winbar:find("lua/example.lua:2%-4") ~= nil, "range is missing from the winbar")
	assert_true(vim.wo[comment_win].winbar:find("New comment", 1, true) ~= nil)
	-- The lines get a sign and a coloured number, so a diff colour stays visible.
	local marks = source_marks(original_buf)
	assert_equal("1|2|3", extmark_rows(marks))
	assert_equal("PostillaSourceNr", marks[1][4].number_hl_group)
	assert_equal(#original_matches, #vim.api.nvim_win_call(original_win, vim.fn.getmatches))

	local cancel_mapping = vim.fn.maparg("<Esc>", "n", false, true)
	cancel_mapping.callback()
	assert_equal(original_win, vim.api.nvim_get_current_win())
	assert_equal(0, #source_marks(original_buf))

	-- Without a number or sign column, the lines themselves are highlighted.
	vim.wo[original_win].signcolumn = "no"
	ui.open_comment_window({ file = "lua/example.lua", line = 2, end_line = 3, bufnr = original_buf }, function() end)
	local highlighted_matches = vim.api.nvim_win_call(original_win, vim.fn.getmatches)
	assert_equal(#original_matches + 1, #highlighted_matches)
	assert_true(highlighted_matches[#highlighted_matches].pattern:find("%%<4l") ~= nil)
	vim.fn.maparg("<Esc>", "n", false, true).callback()
	assert_equal(#original_matches, #vim.api.nvim_win_call(original_win, vim.fn.getmatches))
	vim.wo[original_win].signcolumn = "auto"
end)

test("supports the legacy floating comment editor layout", function()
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

test("previews review output and jumps from a record", function()
	local ui = require("postilla.ui")
	local original_win = vim.api.nvim_get_current_win()
	local copied = false
	local jumped
	local comment = { id = "R1", file = "lua/example.lua", line = 10 }

	ui.open_preview("## lua/example.lua:10 ( )\nPlease simplify this\n", {
		[1] = comment,
		[2] = comment,
	}, function()
		copied = true
	end, function(selected)
		jumped = selected
	end)

	local preview_buf = vim.api.nvim_get_current_buf()
	vim.fn.maparg("<C-s>", "n", false, true).callback()
	assert_true(copied)

	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	vim.fn.maparg("<CR>", "n", false, true).callback()
	assert_equal(comment, jumped)
	assert_equal(original_win, vim.api.nvim_get_current_win())
	assert_true(not vim.api.nvim_buf_is_valid(preview_buf), "preview buffer should be wiped")
end)

test("builds a RevDiff context annotation from a line comment", function()
	local revdiff = require("postilla.revdiff")
	local rendered = revdiff.build({
		{
			id = "R1",
			file = "lua/example.lua",
			line = 10,
			comment = "Please simplify this",
		},
	})

	assert_equal("## lua/example.lua:10 ( )\nPlease simplify this\n", rendered)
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

test("maps preview lines back to their RevDiff comments", function()
	local revdiff = require("postilla.revdiff")
	local first = { id = "R1", file = "alpha.lua", line = 2, comment = "First\nSecond" }
	local second = { id = "R2", file = "zeta.lua", line = 8, comment = "Third" }
	local rendered, line_map = revdiff.build_index({ second, first })

	assert_equal("## alpha.lua:2 ( )\nFirst\nSecond\n\n## zeta.lua:8 ( )\nThird\n", rendered)
	assert_equal(first, line_map[1])
	assert_equal(first, line_map[3])
	assert_equal(nil, line_map[4])
	assert_equal(second, line_map[5])
	assert_equal(second, line_map[6])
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

test("stores project state outside the project root", function()
	local session = require("postilla.session")
	local storage = require("postilla.storage")
	local project_root = vim.fs.normalize("/tmp/projects/example")
	local state_root = vim.fs.normalize("/tmp/postilla-state")
	local other_project = vim.fs.normalize("/tmp/other/example")
	local path = session.path(project_root, state_root)

	assert_true(vim.startswith(path, state_root .. "/"))
	assert_true(not vim.startswith(path, project_root .. "/"))
	assert_true(storage.project_key(project_root) ~= storage.project_key(other_project))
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

test("migrates valid legacy state and removes the empty legacy directory", function()
	local storage = require("postilla.storage")
	local project_root = temporary_directory("postilla-project")
	local state_root = temporary_directory("postilla-state")
	local legacy_dir = vim.fs.joinpath(project_root, ".local-review")
	local legacy_session = vim.fs.joinpath(legacy_dir, "session.json")
	local legacy_review = vim.fs.joinpath(legacy_dir, "last-review.md")

	vim.fn.mkdir(legacy_dir, "p")
	vim.fn.writefile({
		vim.json.encode({
			version = 1,
			next_id = 2,
			comments = {
				{
					id = "R1",
					file = "lua/example.lua",
					line = 4,
					comment = "Keep this validation",
				},
			},
		}),
	}, legacy_session)
	vim.fn.writefile({ "legacy output" }, legacy_review)

	local migrated, migration_error = storage.migrate_legacy(project_root, state_root)

	assert_equal(nil, migration_error)
	assert_true(migrated.session)
	assert_true(migrated.last_review)
	assert_equal(1, vim.fn.filereadable(storage.session_path(project_root, state_root)))
	assert_equal(1, vim.fn.filereadable(storage.last_review_path(project_root, state_root)))
	assert_equal(0, vim.fn.filereadable(legacy_session))
	assert_equal(0, vim.fn.isdirectory(legacy_dir))

	vim.fn.delete(project_root, "rf")
	vim.fn.delete(state_root, "rf")
end)

test("preserves invalid legacy session data", function()
	local storage = require("postilla.storage")
	local project_root = temporary_directory("postilla-invalid-project")
	local state_root = temporary_directory("postilla-invalid-state")
	local legacy_dir = vim.fs.joinpath(project_root, ".local-review")
	local legacy_session = vim.fs.joinpath(legacy_dir, "session.json")

	vim.fn.mkdir(legacy_dir, "p")
	vim.fn.writefile({ "{ invalid" }, legacy_session)

	local migrated, migration_error = storage.migrate_legacy(project_root, state_root)

	assert_true(not migrated.session)
	assert_true(migration_error ~= nil)
	assert_equal(1, vim.fn.filereadable(legacy_session))
	assert_equal(0, vim.fn.filereadable(storage.session_path(project_root, state_root)))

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

test("treats every line of a deleted or added file as changed", function()
	local hunks = require("postilla.hunks")

	assert_true(hunks.is_removed(hunks.compute({ "one", "two" }, {}), 2))
	assert_true(hunks.is_added(hunks.compute({}, { "one", "two" }), 1))
end)

test("renders the files panel with status, counts, and review state", function()
	local panel = require("postilla.panel")
	local files = {
		{ status = "M", path = "a.lua", added = 3, removed = 1, reviewed = true },
		{ status = "R", path = "renamed.lua", old_path = "moved.lua", added = 0, removed = 0 },
		{ status = "D", path = "gone.lua", added = 0, removed = 4 },
	}
	local lines, highlights, line_files = panel.render(files, {
		current = "renamed.lua",
		comment_count = function(file)
			return file.path == "a.lua" and 2 or 0
		end,
	})

	assert_equal("✓ M a.lua  ◆ 2  +3 -1", lines[1])
	assert_equal("▎ R renamed.lua", lines[2])
	assert_equal("  D gone.lua          -4", lines[3])
	assert_equal(files[3], line_files[3])
	assert_true(#highlights > 0)
	assert_equal("  No changed files", panel.render({})[1])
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

test("renders the files panel with a heading per group and folded groups", function()
	local panel = require("postilla.panel")
	local files = {
		{ status = "M", path = "main.go", group = "implementation", reviewed = true },
		{ status = "A", path = "util.go", group = "implementation" },
		{ status = "M", path = "main_test.go", group = "tests" },
		{ status = "M", path = "go.sum", group = "generated" },
	}
	local lines, _, line_files, line_groups = panel.render(files, {
		grouped = true,
		current = "util.go",
		collapsed = { generated = true },
	})

	assert_equal(
		"▾ Implementation  1/2|✓ M main.go|▎ A util.go|▾ Tests  0/1|  M main_test.go|▸ Generated  0/1",
		table.concat(lines, "|")
	)
	assert_equal("implementation", line_groups[1])
	assert_equal(nil, line_files[1])
	assert_equal(files[2], line_files[3])
	assert_equal("generated", line_groups[6])
end)

test("orders a diff review by group and skips collapsed groups", function()
	local postilla = require("postilla")
	local review_model = require("postilla.review")
	local state = require("postilla.state")
	local view = require("postilla.view")
	local root = vim.uv.fs_realpath(temporary_directory("postilla-diff-groups"))
	local state_root = temporary_directory("postilla-diff-groups-state")

	git(root, "init", "--quiet")
	write_file(root, "main.go", { "package main" })
	write_file(root, "main_test.go", { "package main" })
	write_file(root, "README.md", { "# Title" })
	write_file(root, "go.sum", { "sum" })
	write_file(root, "mocks/store.go", { "// Code generated by mockery. DO NOT EDIT.", "package mocks" })
	write_file(root, "docs/guide.go", { "package docs" })
	write_file(root, ".gitattributes", { "docs/guide.go review-implementation" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")
	for _, name in ipairs({ "main.go", "main_test.go", "README.md", "go.sum", "mocks/store.go", "docs/guide.go" }) do
		vim.fn.writefile({ "changed" }, vim.fs.joinpath(root, name), "a")
	end

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "main.go"))
	assert_true(postilla.diff())

	local order = {}
	for _, file in ipairs(state.review.files) do
		table.insert(order, file.group .. ":" .. file.path)
	end
	assert_equal(
		"implementation:docs/guide.go|implementation:main.go|tests:main_test.go|documentation:README.md"
			.. "|generated:go.sum|generated:mocks/store.go",
		table.concat(order, "|")
	)

	vim.cmd("wincmd t")
	local panel_lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
	assert_true(panel_lines[1]:find("^▾ Implementation%s+0/2$") ~= nil, panel_lines[1])
	assert_true(panel_lines[6]:find("^▾ Documentation%s+0/1$") ~= nil, panel_lines[6])
	assert_true(panel_lines[8]:find("^▾ Generated%s+0/2$") ~= nil, panel_lines[8])

	vim.api.nvim_win_set_cursor(0, { 8, 0 })
	vim.fn.maparg("<CR>", "n", false, true).callback()
	assert_true(state.review.collapsed.generated)
	assert_true(vim.api.nvim_buf_get_lines(0, 7, 8, false)[1]:find("^▸ Generated%s+0/2$") ~= nil)
	assert_equal(8, vim.api.nvim_buf_line_count(0))
	assert_true(view.is_open(), "folding a group should not open a file")

	state.review.current = "README.md"
	assert_equal("docs/guide.go", review_model.neighbour(state.review, 1).path)
	assert_equal("docs/guide.go", review_model.next_unreviewed(state.review).path)

	postilla.diff_close()
	local restored = { comments = {}, buffers = {} }
	assert_true(require("postilla.session").load(root, restored, function() end))
	assert_true(restored.review.collapsed.generated)

	finish_review(root, state_root)
end)

test("lists files by path without headings when grouping is off", function()
	local postilla = require("postilla")
	local state = require("postilla.state")
	local root = vim.uv.fs_realpath(temporary_directory("postilla-diff-flat"))
	local state_root = temporary_directory("postilla-diff-flat-state")

	git(root, "init", "--quiet")
	write_file(root, "main.go", { "package main" })
	write_file(root, "README.md", { "# Title" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")
	write_file(root, "main.go", { "package main", "changed" })
	write_file(root, "README.md", { "# Title", "changed" })

	postilla.setup({ state_dir = state_root, diff = { group_files = false } })
	vim.cmd.edit(vim.fs.joinpath(root, "main.go"))
	assert_true(postilla.diff())

	assert_equal("README.md", state.review.files[1].path)
	vim.cmd("wincmd t")
	local first_line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
	assert_true(first_line:find("^  M README%.md%s+%+1$") ~= nil, first_line)
	assert_equal(vim.api.nvim_win_get_width(0), vim.fn.strdisplaywidth(first_line))

	finish_review(root, state_root)
	postilla.setup({ diff = { group_files = true } })
end)

test("draws plain-text symbols with the ascii icons preset", function()
	local postilla = require("postilla")
	local markers = require("postilla.markers")
	local panel = require("postilla.panel")

	postilla.setup({ icons = "ascii" })
	local files = {
		{ status = "M", path = "main.go", group = "implementation", reviewed = true },
		{ status = "R", path = "new.go", old_path = "old.go", group = "implementation" },
		{ status = "M", path = "go.sum", group = "generated" },
	}
	local lines = panel.render(files, {
		grouped = true,
		current = "new.go",
		collapsed = { generated = true },
		comment_count = function(file)
			return file.path == "main.go" and 1 or 0
		end,
	})
	local label = markers.format_virt_text("R1", "Review this")
	local stale_label = markers.format_virt_text("R2", "Changed", 3, nil, true)
	postilla.setup({ icons = "default" })

	assert_equal("v Implementation  1/2|x M main.go  # 1|* R new.go|> Generated  0/1", table.concat(lines, "|"))
	assert_equal("# R1  Review this", label)
	assert_equal("! R2  Changed", stale_label)
	assert_equal("◆ R1  Review this", markers.format_virt_text("R1", "Review this"))
end)

test("replaces single symbols and keeps columns aligned", function()
	local postilla = require("postilla")
	local panel = require("postilla.panel")

	postilla.setup({ icons = { current = "=>", comment = "C" } })
	local lines = panel.render({
		{ status = "M", path = "a.lua" },
		{ status = "M", path = "b.lua", reviewed = true },
	}, {
		current = "a.lua",
		comment_count = function()
			return 2
		end,
	})
	postilla.setup({ icons = "default" })

	assert_equal("=> M a.lua  C 2", lines[1])
	assert_equal("✓  M b.lua  C 2", lines[2])
end)

test("uses the winborder option for the floating comment editor", function()
	local ui = require("postilla.ui")
	local supported = pcall(function()
		return vim.o.winborder
	end)

	local border, has_title = ui.float_border()
	assert_equal("rounded", border)
	assert_true(has_title)

	if supported then
		vim.o.winborder = "single"
		border, has_title = ui.float_border()
		assert_equal(nil, border)
		assert_true(has_title)

		ui.open_comment_window({ file = "lua/example.lua", line = 1 }, function() end, nil, { layout = "float" })
		local config = vim.api.nvim_win_get_config(0)
		vim.fn.maparg("<Esc>", "n", false, true).callback()
		assert_equal("┌", config.border[1])

		vim.o.winborder = "none"
		border, has_title = ui.float_border()
		assert_equal(nil, border)
		assert_true(not has_title, "a borderless float cannot carry a title")
		ui.open_comment_window({ file = "lua/example.lua", line = 1 }, function() end, nil, { layout = "float" })
		vim.fn.maparg("<Esc>", "n", false, true).callback()

		vim.o.winborder = ""
	end
end)

test("lists the panel keys in a help window and follows remapped keys", function()
	local postilla = require("postilla")
	local view = require("postilla.view")
	local root = changed_repository("postilla-panel-keys")
	local state_root = temporary_directory("postilla-panel-keys-state")

	postilla.setup({
		state_dir = state_root,
		diff = { panel_keys = { reviewed = "m", open = { "<CR>", "l" }, hide_reviewed = false } },
	})
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	vim.cmd("wincmd t")
	local panel_win = vim.api.nvim_get_current_win()

	assert_true(vim.fn.maparg("m", "n", false, true).callback ~= nil, "the remapped key is missing")
	assert_true(vim.fn.maparg("l", "n", false, true).callback ~= nil)
	assert_equal("", vim.fn.maparg("r", "n"))
	assert_equal("", vim.fn.maparg("H", "n"))
	assert_true(vim.fn.maparg("q", "n", false, true).callback ~= nil, "unchanged keys keep their default")

	local help = table.concat(view.help_lines({ reviewed = "m", open = { "<CR>", "l" }, hide_reviewed = false }), "\n")
	assert_true(help:find(" <CR>, l ", 1, true) ~= nil)
	assert_true(help:find(" m ", 1, true) ~= nil)
	assert_true(help:find("Hide or show reviewed files", 1, true) == nil, "disabled actions should not be listed")
	assert_true(help:find(":PostillaLayout", 1, true) ~= nil)

	vim.fn.maparg("g?", "n", false, true).callback()
	local help_win = vim.api.nvim_get_current_win()
	assert_true(help_win ~= panel_win, "the help window did not open")
	assert_equal("postilla-help", vim.bo.filetype)
	assert_equal("editor", vim.api.nvim_win_get_config(help_win).relative)
	vim.fn.maparg("q", "n", false, true).callback()
	assert_true(not vim.api.nvim_win_is_valid(help_win))
	assert_equal(panel_win, vim.api.nvim_get_current_win())
	assert_true(view.is_open(), "closing the help should not close the review")

	finish_review(root, state_root)
	postilla.setup({ diff = { panel_keys = { reviewed = "r", open = { "<CR>", "o" }, hide_reviewed = "H" } } })
end)

test("shortens directories from the left at path separators", function()
	local panel = require("postilla.panel")
	local path = "services/reporting/ex-ante-reports-service/internal/service"

	assert_equal(path, panel.shorten_path(path, 80))
	assert_equal("…/internal/service", panel.shorten_path(path, 20))
	assert_equal("…/service", panel.shorten_path(path, 12))
	assert_equal("…rvice", panel.shorten_path(path, 6))
	assert_equal("…", panel.shorten_path(path, 1))
	assert_equal("", panel.shorten_path(path, 0))
end)

test("fits file lines to the panel width with counts on the right", function()
	local panel = require("postilla.panel")
	local files = {
		{
			status = "M",
			path = "services/reporting/ex-ante-reports-service/internal/mapper/mapper.go",
			added = 44,
			removed = 34,
		},
		{ status = "M", path = "go.mod", added = 1, removed = 1 },
		{
			status = "A",
			path = "services/reporting/ex-ante-reports-service/internal/service/a_very_long_file_name_for_testing.go",
			added = 153,
		},
	}
	local lines, highlights = panel.render(files, { width = 40, current = "go.mod" })

	assert_equal("  M mapper.go  …/mapper          +44 -34", lines[1])
	assert_equal("▎ M go.mod                        +1 -1", lines[2])
	assert_equal("  A a_very_long_file_name_for…  +153", lines[3])
	-- The counts form a column: every added count ends at the same place.
	for _, line in ipairs(lines) do
		assert_true(vim.fn.strdisplaywidth(line) <= 40, line)
		local _, added_end = line:find("%+%d+")
		assert_equal(36, vim.fn.strdisplaywidth(line:sub(1, added_end)))
	end

	local path_highlighted = false
	for _, highlight in ipairs(highlights) do
		if highlight[1] == 0 and highlight[4] == "PostillaPanelPath" then
			path_highlighted = lines[1]:sub(highlight[2] + 1, highlight[3]) == "  …/mapper"
		end
	end
	assert_true(path_highlighted, "the directory should be dimmed")
end)

test("opens a file or folds a group with a double click in the panel", function()
	local postilla = require("postilla")
	local state = require("postilla.state")
	local view = require("postilla.view")
	local root = changed_repository("postilla-panel-click")
	local state_root = temporary_directory("postilla-panel-click-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	vim.cmd("wincmd t")
	local panel_win = vim.api.nvim_get_current_win()
	local click = vim.fn.maparg("<2-LeftMouse>", "n", false, true).callback
	assert_true(click ~= nil, "the double-click mapping is missing")

	local original_getmousepos = vim.fn.getmousepos
	local function click_at(winid, line, row_offset)
		local row = vim.fn.screenpos(panel_win, line, 1).row + (row_offset or 0)
		vim.fn.getmousepos = function()
			return { winid = winid, line = line, screenrow = row }
		end
		local ok, err = pcall(click)
		vim.fn.getmousepos = original_getmousepos
		assert_true(ok, err)
	end

	local panel_lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
	local gone_line
	for index, line in ipairs(panel_lines) do
		if line:find("gone.lua", 1, true) then
			gone_line = index
		end
	end
	click_at(panel_win, gone_line)
	assert_equal("gone.lua", state.review.current)
	assert_true(vim.api.nvim_get_current_win() ~= panel_win, "a file click should move to the code")

	vim.api.nvim_set_current_win(panel_win)
	click_at(panel_win, #panel_lines, 2)
	assert_equal("gone.lua", state.review.current)
	assert_equal(panel_win, vim.api.nvim_get_current_win(), "a click below the list should do nothing")

	click_at(panel_win, 1)
	assert_true(state.review.collapsed.implementation, "a click on a heading should fold the group")
	assert_equal(panel_win, vim.api.nvim_get_current_win())
	assert_true(view.is_open())

	local help = table.concat(view.help_lines({}), "\n")
	assert_true(help:find(" double%-click ") ~= nil, "the help should name the mouse action")

	finish_review(root, state_root)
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

test("toggles the files panel and gives its space to the diff", function()
	local postilla = require("postilla")
	local state = require("postilla.state")
	local view = require("postilla.view")
	local root = changed_repository("postilla-diff-panel")
	local state_root = temporary_directory("postilla-diff-panel-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	local code_win = vim.api.nvim_get_current_win()
	local width_with_panel = vim.api.nvim_win_get_width(code_win)

	postilla.toggle_panel()
	assert_true(not view.panel_visible())
	assert_true(view.is_open(), "hiding the panel should keep the review open")
	assert_equal(2, #vim.api.nvim_tabpage_list_wins(0))
	assert_equal(code_win, vim.api.nvim_get_current_win())
	assert_true(vim.api.nvim_win_get_width(code_win) > width_with_panel, "the diff did not get wider")
	assert_true(state.review.panel_hidden)

	postilla.next_file()
	assert_equal("gone.lua", state.review.current)
	postilla.diff_close()
	assert_true(postilla.diff())
	assert_true(not view.panel_visible(), "the panel should stay hidden when the review reopens")

	postilla.toggle_panel()
	assert_true(view.panel_visible())
	assert_equal(3, #vim.api.nvim_tabpage_list_wins(0))
	assert_true(vim.wo.diff, "the focus should stay on the code")
	vim.cmd("wincmd t")
	assert_equal("postilla-panel", vim.bo.filetype)
	assert_true(
		vim.api.nvim_get_current_line():find("▎ M " .. state.review.current, 1, true) ~= nil,
		"the panel cursor should be on the current file"
	)
	assert_true(not vim.wo.diff)

	vim.cmd("close")
	assert_true(view.is_open(), "closing the panel window should only hide it")
	assert_true(not view.panel_visible())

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

test("summarises folded unchanged lines", function()
	local unified = require("postilla.unified")
	local original = vim.v
	local function fold_text(first, last)
		vim.v = setmetatable({ foldstart = first, foldend = last }, { __index = original })
		local ok, text = pcall(unified.foldtext)
		vim.v = original
		assert_true(ok, text)
		return text
	end

	assert_equal("  ⋯ 24 unchanged lines", fold_text(1, 24))
	assert_equal("  ⋯ 1 unchanged line", fold_text(5, 5))
end)

test("folds unchanged regions of a unified diff but keeps context visible", function()
	local unified = require("postilla.unified")
	local rows = {}
	for index = 1, 30 do
		rows[index] = { kind = index == 15 and "added" or "context" }
	end

	local ranges = unified.fold_ranges(rows, 3)
	assert_equal(2, #ranges)
	assert_equal(1, ranges[1][1])
	assert_equal(11, ranges[1][2])
	assert_equal(19, ranges[2][1])
	assert_equal(30, ranges[2][2])

	local unchanged = {}
	for index = 1, 30 do
		unchanged[index] = { kind = "context" }
	end
	assert_equal(0, #unified.fold_ranges(unchanged, 3))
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

test("finds the changed words of two similar lines", function()
	local unified = require("postilla.unified")

	local old_range, new_range = unified.changed_ranges(
		'return nil, fmt.Errorf("parse cash amount: %v", amount)',
		'return nil, fmt.Errorf("failed to parse cash amount: %v", amount)'
	)
	assert_equal(24, old_range[1])
	assert_equal(24, old_range[2])
	assert_equal(24, new_range[1])
	assert_equal(34, new_range[2])

	old_range, new_range =
		unified.changed_ranges("total := ratio.Mul(years).Round(precision)", "total := ratio.Mul(years)")
	assert_equal(
		".Round(precision)",
		("total := ratio.Mul(years).Round(precision)"):sub(old_range[1] + 1, old_range[2])
	)
	assert_equal(new_range[1], new_range[2])

	assert_equal(nil, unified.changed_ranges("local a = 1", "return something_else()"))
	old_range = unified.changed_ranges("naïve = 1", "naïve = 2")
	assert_equal("1", ("naïve = 1"):sub(old_range[1] + 1, old_range[2]))
end)

test("highlights changed words and tints changed line numbers in the unified layout", function()
	local hunks = require("postilla.hunks")
	local unified = require("postilla.unified")
	local old_lines = { "a", 'fmt.Errorf("parse currency")', "c" }
	local new_lines = { "a", 'fmt.Errorf("failed to parse currency")', "c" }
	local bufnr = vim.api.nvim_create_buf(false, true)
	unified.render(bufnr, unified.rows(old_lines, new_lines, hunks.compute(old_lines, new_lines)))

	local word_marks = {}
	local number_highlight
	for _, mark in
		ipairs(vim.api.nvim_buf_get_extmarks(bufnr, vim.api.nvim_create_namespace("postilla-unified"), 0, -1, {
			details = true,
		}))
	do
		local details = mark[4]
		if details.hl_group then
			table.insert(word_marks, { mark[2], mark[3], details.end_col, details.hl_group })
		elseif mark[2] == 2 then
			number_highlight = details.virt_text[1][2]
		end
	end

	assert_equal(1, #word_marks)
	assert_equal(2, word_marks[1][1])
	assert_equal("failed to ", new_lines[2]:sub(word_marks[1][2] + 1, word_marks[1][3]))
	assert_equal("PostillaDiffAddedText", word_marks[1][4])
	assert_equal("PostillaDiffAddedNr", number_highlight)

	vim.api.nvim_buf_delete(bufnr, { force = true })
end)

test("draws the cursor line's number in the current-line colour", function()
	local hunks = require("postilla.hunks")
	local unified = require("postilla.unified")
	local old_lines = { "a", "removed", "c" }
	local new_lines = { "a", "added", "c" }
	local bufnr = vim.api.nvim_create_buf(false, true)
	unified.render(bufnr, unified.rows(old_lines, new_lines, hunks.compute(old_lines, new_lines)))
	local namespace = vim.api.nvim_create_namespace("postilla-unified")

	local function number_highlight(line)
		local marks = vim.api.nvim_buf_get_extmarks(
			bufnr,
			namespace,
			{ line - 1, 0 },
			{ line - 1, -1 },
			{ details = true }
		)
		for _, mark in ipairs(marks) do
			if mark[4].virt_text then
				return mark[4].virt_text[1][2], mark[4].line_hl_group
			end
		end
	end

	unified.highlight_cursor_number(bufnr, 2)
	assert_equal("PostillaDiffCursorNr", number_highlight(2))
	unified.highlight_cursor_number(bufnr, 3)
	local restored, line_highlight = number_highlight(2)
	assert_equal("PostillaDiffRemovedNr", restored)
	assert_equal("PostillaDiffRemoved", line_highlight, "the line keeps its diff colour")
	assert_equal("PostillaDiffCursorNr", number_highlight(3))

	vim.api.nvim_buf_delete(bufnr, { force = true })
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

test("opens the working file and asks its language server from the unified layout", function()
	local postilla = require("postilla")
	local view = require("postilla.view")
	local root = changed_repository("postilla-unified-keys")
	local state_root = temporary_directory("postilla-unified-keys-state")
	local working_path = vim.fs.joinpath(root, "a.lua")

	postilla.setup({ state_dir = state_root, diff = { layout = "unified" } })
	vim.cmd.edit(working_path)
	assert_true(postilla.diff())
	local unified_buf = vim.api.nvim_get_current_buf()
	local review_win = vim.api.nvim_get_current_win()
	assert_true(vim.fn.maparg("K", "n", false, true).callback ~= nil, "K is not mapped in the unified buffer")

	-- K on an added line asks the working file's language server.
	vim.api.nvim_win_set_cursor(0, { 4, 6 })
	local working_buf = vim.fn.bufnr(working_path)
	local requested
	local original_get_clients = vim.lsp.get_clients
	local original_request = vim.lsp.buf_request_all
	vim.lsp.get_clients = function(filter)
		if filter and filter.bufnr == working_buf then
			return { { id = 1, offset_encoding = "utf-16" } }
		end
		return {}
	end
	vim.lsp.buf_request_all = function(bufnr, method, params, handler)
		requested = { bufnr = bufnr, method = method, params = params }
		handler({ [1] = { result = { contents = { kind = "markdown", value = "```lua\nlocal added: integer\n```" } } } })
	end
	local ok, err = pcall(vim.fn.maparg("K", "n", false, true).callback)
	vim.lsp.get_clients = original_get_clients
	vim.lsp.buf_request_all = original_request
	assert_true(ok, err)

	assert_equal(working_buf, requested.bufnr)
	assert_equal("textDocument/hover", requested.method)
	assert_equal(2, requested.params.position.line, "line 3 of the working file")
	assert_equal(6, requested.params.position.character)
	local float_open = false
	for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		float_open = float_open or vim.api.nvim_win_get_config(winid).relative ~= ""
	end
	assert_true(float_open, "the documentation float did not open")
	vim.cmd("silent! fclose!")

	-- gf opens the working file at the same line, outside the review tab.
	vim.api.nvim_set_current_win(review_win)
	vim.api.nvim_win_set_cursor(0, { 4, 6 })
	vim.fn.maparg("gf", "n", false, true).callback()
	assert_true(not view.in_review_tab(), "the working file should open outside the review tab")
	assert_equal(working_path, vim.api.nvim_buf_get_name(0))
	assert_equal(3, vim.api.nvim_win_get_cursor(0)[1])
	assert_equal(6, vim.api.nvim_win_get_cursor(0)[2])
	assert_true(vim.bo.modifiable, "the working file can be edited")
	assert_true(vim.api.nvim_buf_is_valid(unified_buf))

	finish_review(root, state_root)
	postilla.setup({ diff = { layout = "split" } })
end)

test("goes back from the working file to the review at the same line", function()
	local postilla = require("postilla")
	local unified = require("postilla.unified")
	local view = require("postilla.view")
	local root = vim.uv.fs_realpath(temporary_directory("postilla-diff-return"))
	local state_root = temporary_directory("postilla-diff-return-state")
	local lines = {}
	for index = 1, 30 do
		lines[index] = "line " .. index
	end

	git(root, "init", "--quiet")
	write_file(root, "long.txt", lines)
	write_file(root, "other.txt", { "other" })
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")
	lines[5] = "changed 5"
	write_file(root, "long.txt", lines)
	write_file(root, "other.txt", { "other", "changed" })

	postilla.setup({ state_dir = state_root, diff = { layout = "unified", fold_unchanged = false } })
	vim.cmd.edit(vim.fs.joinpath(root, "long.txt"))
	assert_true(postilla.diff())
	local unified_buf = vim.api.nvim_get_current_buf()

	-- gf to the working file, move and edit there, then come back.
	vim.api.nvim_win_set_cursor(0, { 6, 0 })
	vim.fn.maparg("gf", "n", false, true).callback()
	assert_true(not view.in_review_tab())
	vim.api.nvim_win_set_cursor(0, { 20, 0 })
	vim.api.nvim_buf_set_lines(0, 19, 20, false, { "edited 20" })
	assert_true(postilla.diff())
	assert_true(view.in_review_tab(), ":PostillaDiff should go back to the review")
	assert_equal(unified_buf, vim.api.nvim_get_current_buf())
	local position = unified.position(unified_buf, vim.api.nvim_win_get_cursor(0)[1])
	assert_equal("new", position.side)
	assert_equal(20, position.line, "the review should show the line the cursor was on")
	assert_equal("edited 20", vim.api.nvim_get_current_line(), "edits made meanwhile should show in the diff")

	-- From a buffer that is not in the review, go back as it was left.
	local review_line = vim.api.nvim_win_get_cursor(0)[1]
	view.focus_origin()
	vim.cmd.enew()
	assert_true(postilla.diff())
	assert_true(view.in_review_tab())
	assert_equal(unified_buf, vim.api.nvim_get_current_buf())
	assert_equal(review_line, vim.api.nvim_win_get_cursor(0)[1])

	vim.cmd("silent! %bwipeout!")
	finish_review(root, state_root)
	postilla.setup({ diff = { layout = "split", fold_unchanged = true } })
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

test("redraws the unified layout when the file changes on disk", function()
	local postilla = require("postilla")
	local view = require("postilla.view")
	local root = changed_repository("postilla-unified-redraw")
	local state_root = temporary_directory("postilla-unified-redraw-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	postilla.layout("unified")
	local bufnr = vim.api.nvim_get_current_buf()
	assert_equal(5, vim.api.nvim_buf_line_count(bufnr))

	write_file(root, "a.lua", { "local a = 1", "local c = 3", "local added = 4", "local more = 5", "return a" })
	vim.cmd("checktime")
	view.redraw()
	assert_equal(6, vim.api.nvim_buf_line_count(bufnr))
	assert_equal("local more = 5", vim.api.nvim_buf_get_lines(bufnr, 4, 5, false)[1])

	finish_review(root, state_root)
end)

test("folds unchanged lines by default and shows whole files when asked", function()
	local postilla = require("postilla")
	local root = vim.uv.fs_realpath(temporary_directory("postilla-diff-expanded"))
	local state_root = temporary_directory("postilla-diff-expanded-state")
	local lines = {}
	for index = 1, 40 do
		lines[index] = "line " .. index
	end

	git(root, "init", "--quiet")
	write_file(root, "long.txt", lines)
	git(root, "add", ".")
	git(root, "commit", "--quiet", "--message", "init")
	lines[20] = "changed"
	write_file(root, "long.txt", lines)

	local function first_line_folded()
		return vim.fn.foldclosed(1) ~= -1
	end

	postilla.setup({ state_dir = state_root, diff = { layout = "unified" } })
	vim.cmd.edit(vim.fs.joinpath(root, "long.txt"))
	assert_true(postilla.diff())
	assert_true(first_line_folded(), "the unified layout should fold unchanged lines by default")
	postilla.diff_close()
	postilla.abort()

	postilla.setup({ state_dir = state_root, diff = { layout = "unified", fold_unchanged = false } })
	vim.cmd.edit(vim.fs.joinpath(root, "long.txt"))
	assert_true(postilla.diff())
	assert_true(not first_line_folded(), "the unified layout should show the whole file")
	assert_equal(0, vim.fn.foldlevel(1))

	postilla.layout("split")
	assert_true(vim.wo.diff)
	assert_true(not vim.wo.foldenable, "the split layout should not fold the whole file")
	vim.cmd("wincmd h")
	assert_true(not vim.wo.foldenable)
	postilla.diff_close()
	assert_equal(vim.go.foldenable, vim.wo.foldenable, "closing the review should restore folding")

	finish_review(root, state_root)
	postilla.setup({ diff = { layout = "split", fold_unchanged = true } })
end)

test("names review buffers uniquely across repositories", function()
	local unified = require("postilla.unified")
	local blobs = require("postilla.blobs")
	local first = unified.buffer("/tmp/postilla-first-repo", "go.mod")
	local second = unified.buffer("/tmp/postilla-second-repo", "go.mod")

	assert_equal("postilla://unified/go.mod", vim.api.nvim_buf_get_name(second))
	assert_true(not vim.api.nvim_buf_is_valid(first), "the cached buffer of the other repository should be gone")

	local placeholder = blobs.placeholder()
	assert_true(vim.startswith(vim.api.nvim_buf_get_name(placeholder), "postilla://empty/"))
	vim.api.nvim_buf_delete(second, { force = true })
	vim.api.nvim_buf_delete(placeholder, { force = true })
end)

test("reopens the diff review after a session restore", function()
	local postilla = require("postilla")
	local state = require("postilla.state")
	local view = require("postilla.view")
	local root = changed_repository("postilla-session-restore")
	local state_root = temporary_directory("postilla-session-restore-state")
	local session_file = vim.fn.tempname() .. ".vim"
	local cwd = vim.fn.getcwd()

	vim.cmd("runtime plugin/postilla.lua")
	postilla.setup({ state_dir = state_root, diff = { layout = "unified" } })
	vim.cmd.cd(root)
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	postilla.next_file()
	assert_equal("gone.lua", state.review.current)
	vim.cmd("mksession! " .. vim.fn.fnameescape(session_file))

	-- Simulate a new Neovim: Postilla's buffers and in-memory state are gone,
	-- its saved session file is not.
	view.close()
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if vim.startswith(vim.api.nvim_buf_get_name(bufnr), "postilla://") then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
	end
	state.active = false
	state.review = nil
	state.comments = {}
	state.root = nil

	vim.cmd("source " .. vim.fn.fnameescape(session_file))
	assert_true(
		vim.wait(2000, function()
			return view.is_open()
		end),
		"the review did not reopen"
	)

	assert_true(view.in_review_tab(), "the review tab was current, so it should be focused")
	assert_equal("gone.lua", state.review.current)
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		local name = vim.api.nvim_buf_get_name(bufnr)
		if vim.startswith(name, "postilla://") then
			assert_true(vim.b[bufnr].postilla_buffer == true, "an empty session buffer is left: " .. name)
		end
	end
	local review_tabs = 0
	for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
		for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
			if vim.bo[vim.api.nvim_win_get_buf(winid)].filetype == "postilla-panel" then
				review_tabs = review_tabs + 1
			end
		end
	end
	assert_equal(1, review_tabs)

	vim.cmd.cd(cwd)
	vim.fn.delete(session_file)
	finish_review(root, state_root)
	postilla.setup({ diff = { layout = "split" } })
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

test("jumps to an old-side comment inside the diff", function()
	local postilla = require("postilla")
	local blobs = require("postilla.blobs")
	local state = require("postilla.state")
	local view = require("postilla.view")
	local root = changed_repository("postilla-diff-jump")
	local state_root = temporary_directory("postilla-diff-jump-state")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(vim.fs.joinpath(root, "a.lua"))
	assert_true(postilla.diff())
	vim.cmd("wincmd h")
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	save_comment("Do not remove this")
	postilla.diff_close()
	assert_true(not view.is_open())

	postilla.next()
	assert_true(view.in_review_tab(), "the diff should reopen for an old-side comment")
	assert_equal("a.lua", blobs.info(vim.api.nvim_get_current_buf()).path)
	assert_equal(2, vim.api.nvim_win_get_cursor(0)[1])
	assert_equal("a.lua", state.review.current)

	finish_review(root, state_root)
end)

test("cuts marker previews by screen cells without splitting characters", function()
	local markers = require("postilla.markers")

	local preview = markers.preview(string.rep("ä", 40), 30)
	assert_equal("…", (preview:gsub("ä", "")), "the preview should hold whole characters and end with an ellipsis")
	assert_equal(30, vim.fn.strdisplaywidth(preview))
	assert_true(vim.fn.strdisplaywidth(markers.preview(string.rep("日本語", 6), 10)) <= 10)
	assert_equal("Fix validation…", markers.preview("Fix validation.\nMore detail", 30))
end)

test("wraps and truncates text by screen cells", function()
	local text = require("postilla.text")

	assert_equal("a bb|ccc|dddd", table.concat(text.wrap("a bb ccc dddd", 6), "|"))
	assert_equal("abcd|efgh|ij", table.concat(text.wrap("abcdefghij", 4), "|"))
	assert_equal("abc…", text.truncate("abcdefgh", 4, "…"))
	assert_equal("a...", text.truncate("abcdefgh", 4, "..."))
	assert_equal("abc", text.truncate("abc", 4, "…"))
end)

test("draws comments in a box with a title, wrapped text, and a hint", function()
	local markers = require("postilla.markers")
	local lines = markers.card_lines({
		id = "R2",
		comment = "First paragraph that is long enough to wrap around\n\nSecond",
		start_line = 4,
		end_line = 7,
		change_type = "+",
		stale = true,
	}, { max_lines = 2, width = 40 })

	assert_equal(4, #lines)
	assert_equal(" ╭─ ⚠ R2  lines 4-7 · added · stale ──╮", chunks_text(lines[1]))
	assert_equal(" │ First paragraph that is long       │", chunks_text(lines[2]))
	assert_equal(" │ enough to wrap around…             │", chunks_text(lines[3]))
	assert_equal(" ╰─────────────── :PostillaDelete R2 ─╯", chunks_text(lines[4]))
	assert_equal("PostillaCard|PostillaCardStaleBorder", table.concat(lines[1][2][2], "|"))
	assert_equal("PostillaCard|PostillaCardBody", table.concat(lines[2][3][2], "|"))

	-- The box spans the window, less a margin.
	local wide = markers.card_lines({ id = "R3", comment = "Short", line = 1 }, { width = 120 })
	for _, line in ipairs(wide) do
		assert_equal(119, vim.fn.strdisplaywidth(chunks_text(line)))
	end
end)

test("marks every line of a range comment with a sign", function()
	local markers = require("postilla.markers")
	local namespace = vim.api.nvim_create_namespace("postilla-range-sign-test")
	local sign_namespace = vim.api.nvim_create_namespace("postilla-comment-ranges")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four", "five" })
	local comment = { id = "R1", bufnr = bufnr, line = 2, start_line = 2, end_line = 4, comment = "Range" }

	comment.extmark_id = markers.place(comment, namespace)
	local signs = vim.api.nvim_buf_get_extmarks(bufnr, sign_namespace, 0, -1, { details = true })
	assert_equal("1|2|3", extmark_rows(signs))
	assert_equal("PostillaMarker", signs[1][4].sign_hl_group)

	markers.delete(comment, namespace)
	assert_equal(0, #vim.api.nvim_buf_get_extmarks(bufnr, sign_namespace, 0, -1, {}))
	vim.api.nvim_buf_delete(bufnr, { force = true })
end)

test("shows stale comments, finished groups, and the current file in the panel", function()
	local panel = require("postilla.panel")
	local lines, highlights, _, _, line_highlights = panel.render({
		{ status = "M", path = "a.lua", group = "implementation", reviewed = true },
		{ status = "A", path = "b.lua", group = "tests" },
	}, {
		grouped = true,
		current = "b.lua",
		comment_count = function(file)
			return file.path == "a.lua" and 1 or 0
		end,
		stale_count = function(file)
			return file.path == "a.lua" and 1 or 0
		end,
	})

	assert_equal("▾ Implementation  ✓ 1/1|✓ M a.lua  ⚠ 1|▾ Tests  0/1|▎ A b.lua", table.concat(lines, "|"))
	assert_equal("PostillaPanelCurrentLine", line_highlights[4])
	local groups_by_text = {}
	for _, highlight in ipairs(highlights) do
		groups_by_text[lines[highlight[1] + 1]:sub(highlight[2] + 1, highlight[3])] = highlight[4]
	end
	assert_equal("PostillaPanelStale", groups_by_text["⚠ 1"])
	assert_equal("PostillaPanelReviewed", groups_by_text["M"], "a reviewed file should be dimmed")
	assert_equal("PostillaPanelAdded", groups_by_text["A"])
end)

test("pairs changed lines by how much text they share", function()
	local unified = require("postilla.unified")
	local rows = {
		{ kind = "removed", text = "local x = compute(a)" },
		{ kind = "removed", text = "print(debug)" },
		{ kind = "added", text = "print(debug, extra)" },
		{ kind = "added", text = "local x = compute(a, b)" },
	}

	local found = unified.pair_rows(rows, { 1, 2 }, { 3, 4 })
	assert_equal(4, found[1][2], "the compute() lines belong together")
	assert_equal(3, found[2][2], "the print() lines belong together")
end)

test("keeps every symbol plain text with the ascii preset", function()
	local postilla = require("postilla")
	local markers = require("postilla.markers")
	local panel = require("postilla.panel")

	postilla.setup({ icons = "ascii" })
	local drawn = {}
	local card = markers.card_lines({
		id = "R1",
		comment = "One two three four five six seven",
		start_line = 1,
		end_line = 3,
		change_type = "-",
		stale = true,
	}, { max_lines = 1, width = 20 })
	vim.list_extend(
		card,
		markers.card_lines({ id = "R2", comment = "Text", line = 2, change_type = "+" }, { max_lines = 2 })
	)
	for _, line in ipairs(card) do
		table.insert(drawn, chunks_text(line))
	end
	table.insert(drawn, markers.format_virt_text("R3", string.rep("long comment ", 5)))
	table.insert(drawn, panel.shorten_path("services/reporting/internal/service", 12))
	local long_path = { status = "M", path = "a/very/long/path/name.lua", reviewed = true }
	local panel_lines = panel.render({ long_path }, { width = 20 })
	vim.list_extend(drawn, panel_lines)
	postilla.setup({ icons = "default" })

	for _, line in ipairs(drawn) do
		assert_true(line:find("[\128-\255]") == nil, "not plain text: " .. line)
	end

	postilla.setup({ icons = "nerd" })
	local nerd = require("postilla.icons").get()
	postilla.setup({ icons = "default" })
	for _, name in ipairs({ "comment", "stale", "reviewed", "branch", "lock" }) do
		assert_equal(1, vim.fn.strdisplaywidth(nerd[name]))
	end
end)

test("draws the split layout's winbars and leaves no window options behind", function()
	local postilla = require("postilla")
	local view = require("postilla.view")
	local root = changed_repository("postilla-split-chrome")
	local state_root = temporary_directory("postilla-split-chrome-state")
	local working_path = vim.fs.joinpath(root, "a.lua")

	postilla.setup({ state_dir = state_root })
	vim.cmd.edit(working_path)
	assert_true(postilla.diff())
	local new_win = vim.api.nvim_get_current_win()
	vim.cmd("wincmd h")
	local old_win = vim.api.nvim_get_current_win()
	vim.cmd("wincmd l")

	assert_true(vim.wo.foldtext:find("postilla", 1, true) ~= nil)
	assert_true(vim.wo.fillchars:find("diff:╱", 1, true) ~= nil)
	assert_equal("0", vim.wo.foldcolumn)
	assert_true(vim.wo.winhighlight:find("Folded:PostillaFold", 1, true) ~= nil)

	local function winbar(winid)
		vim.g.statusline_winid = winid
		local drawn = view.winbar()
		vim.g.statusline_winid = nil
		return drawn
	end
	local new_bar = winbar(new_win)
	assert_true(new_bar:find("Working tree", 1, true) ~= nil, new_bar)
	assert_true(new_bar:find("a.lua", 1, true) ~= nil, new_bar)
	assert_true(new_bar:find("change %d/2") ~= nil, new_bar)
	local old_bar = winbar(old_win)
	assert_true(old_bar:find("HEAD", 1, true) ~= nil, old_bar)
	assert_true(old_bar:find("read-only", 1, true) ~= nil, old_bar)
	assert_true(old_bar:find("a.lua", 1, true) == nil, "the old side repeats the path only for renames")

	-- Edits to the working file count again for "change n/m".
	vim.api.nvim_buf_set_lines(0, 0, 0, false, { "-- a new first line" })
	assert_true(winbar(new_win):find("change %d/3") ~= nil or winbar(new_win):find("3 changes", 1, true) ~= nil)
	vim.cmd("silent! undo")

	postilla.diff_close()
	assert_equal(working_path, vim.api.nvim_buf_get_name(0))
	assert_equal("", vim.wo.winbar)
	assert_equal(vim.go.foldtext, vim.wo.foldtext)
	assert_equal(vim.go.fillchars, vim.wo.fillchars)
	assert_equal(vim.go.foldcolumn, vim.wo.foldcolumn)

	finish_review(root, state_root)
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
