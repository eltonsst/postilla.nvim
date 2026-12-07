-- The exported feedback, and saving the session.
local h = require("tests.helpers")
local test, assert_equal, assert_true = h.test, h.assert_equal, h.assert_true

local paths = require("postilla.paths")
local revdiff = require("postilla.revdiff")
local session = require("postilla.session")
local storage = require("postilla.storage")

test("sorts RevDiff records and formats file, line, and range annotations", function()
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

test("serializes the diff side and base of old-side comments only", function()
	local serialized = session.serializable_comments({
		{ id = "R1", file = "a.lua", line = 2, side = "old", base = "abc123", change_type = "-", comment = "old" },
		{ id = "R2", file = "a.lua", line = 3, base = "abc123", change_type = "+", comment = "new" },
	})

	assert_equal("old", serialized[1].side)
	assert_equal("abc123", serialized[1].base)
	assert_equal(nil, serialized[2].side)
	assert_equal(nil, serialized[2].base)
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

	h.finish_review()
end)

test("returns project-relative paths", function()
	local root = vim.fs.normalize("/tmp/postilla-root")
	local file = vim.fs.joinpath(root, "lua", "example.lua")

	assert_equal("lua/example.lua", paths.relative_path(root, file))
	assert_equal("[No Name]", paths.relative_path(root, ""))
end)
