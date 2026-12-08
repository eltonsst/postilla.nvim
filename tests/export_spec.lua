-- The exported feedback, and saving the session.
local h = require("tests.helpers")
local test, assert_equal, assert_true = h.test, h.assert_equal, h.assert_true

local comment_model = require("postilla.comment")
local paths = require("postilla.paths")
local revdiff = require("postilla.revdiff")
local session = require("postilla.session")
local storage = require("postilla.storage")

test("sorts RevDiff records and formats line and range annotations", function()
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
			comment = "Reduce the nesting.",
		},
	})

	assert_equal(
		"## alpha.lua:12-18 (+)\n"
			.. "Reduce the nesting.\n"
			.. "\n"
			.. "## zeta.lua:8 (-)\n"
			.. "Keep this validation.\n",
		rendered
	)
end)

test("writes a file-level record before the line records of its file", function()
	local rendered = revdiff.build({
		{ file = "a.lua", start_line = 3, change_type = "+", comment = "Rename this." },
		{ file = "a.lua", start_line = 0, change_type = " ", comment = "Split this file." },
	})

	assert_equal(
		"## a.lua (file-level)\n" .. "Split this file.\n" .. "\n" .. "## a.lua:3 (+)\n" .. "Rename this.\n",
		rendered
	)
end)

test("preserves multiline markdown and escapes RevDiff-like body headers", function()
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

test("saves only the persistent fields of a comment, and reads older sessions", function()
	local comment = comment_model.new({
		id = "R1",
		bufnr = 7,
		anchor_id = 11,
		stale = true,
		file = "a.lua",
		start_line = 2,
		end_line = 3,
		change_type = "-",
		side = "old",
		base = "abc123",
		target = "two\nthree",
		context_before = { "one" },
		comment = "Keep this",
	})

	assert_equal(nil, comment.bufnr)
	assert_equal(nil, comment.anchor_id)
	assert_equal(nil, comment.stale)
	assert_true(vim.deep_equal(comment, comment_model.new(vim.json.decode(vim.json.encode(comment)))))

	local older = comment_model.new({ id = "R2", file = "a.lua", line = 4, comment = "Why?" })
	assert_equal(4, older.start_line)
	assert_equal(" ", older.change_type)
end)

test("saves sessions and output below the configured state directory", function()
	local project_root = h.temporary_directory()
	local state_root = h.temporary_directory()

	storage.setup({ state_dir = state_root })
	local saved = session.save({
		root = project_root,
		next_id = 2,
		comments = {
			{
				id = "R1",
				root = project_root,
				file = "lua/example.lua",
				start_line = 3,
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

	h.finish_review()
end)

test("returns project-relative paths", function()
	local root = vim.fs.normalize("/tmp/postilla-root")
	local file = vim.fs.joinpath(root, "lua", "example.lua")

	assert_equal("lua/example.lua", paths.relative_path(root, file))
	assert_equal("[No Name]", paths.relative_path(root, ""))
end)
