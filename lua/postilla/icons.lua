local M = {}

local DEFAULT = {
	comment = "◆",
	stale = "⚠",
	current = "▎",
	reviewed = "✓",
	expanded = "▾",
	collapsed = "▸",
	arrow = "→",
	separator = "·",
	fold = "⋯",
	ellipsis = "…",
	bar = "▎",
	-- Comment box: top left, horizontal, top right, vertical, bottom right,
	-- bottom left.
	box = { "╭", "─", "╮", "│", "╯", "╰" },
	filler = "╱",
	progress_done = "━",
	progress_todo = "━",
	branch = "⎇",
	lock = "",
	filetype = true,
}

local current = DEFAULT

--- Choose the symbols Postilla draws: a table of single symbols that replace
--- the default ones.
function M.setup(symbols)
	current = vim.tbl_extend("force", DEFAULT, type(symbols) == "table" and symbols or {})
end

function M.get()
	return current
end

return M
