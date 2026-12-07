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

local PRESETS = {
	default = DEFAULT,
	-- Symbols from a Nerd Font (https://www.nerdfonts.com). Written as byte
	-- escapes because the private-use glyphs are invisible without the font.
	nerd = vim.tbl_extend("force", DEFAULT, {
		comment = "\239\129\181", -- nf-fa-comment
		stale = "\239\129\177", -- nf-fa-warning
		reviewed = "\239\128\140", -- nf-fa-check
		branch = "\238\156\165", -- nf-dev-git_branch
		lock = "\239\128\163", -- nf-fa-lock
	}),
	ascii = {
		comment = "#",
		stale = "!",
		current = "*",
		reviewed = "x",
		expanded = "v",
		collapsed = ">",
		arrow = "->",
		separator = "-",
		fold = "...",
		ellipsis = "...",
		bar = "|",
		box = { "+", "-", "+", "|", "+", "+" },
		filler = "-",
		progress_done = "#",
		progress_todo = "-",
		branch = "",
		lock = "",
		filetype = false,
	},
}

local current = PRESETS.default

--- Choose the symbols Postilla draws. Accepts a preset name ("default",
--- "nerd", or "ascii"), or a table of single symbols to replace. The table
--- may name the preset it starts from in its `preset` field.
function M.setup(value)
	if type(value) == "string" then
		if not PRESETS[value] then
			vim.notify(string.format('Unknown Postilla icons preset "%s"', value), vim.log.levels.WARN)
		end
		current = PRESETS[value] or PRESETS.default
	elseif type(value) == "table" then
		current = vim.tbl_extend("force", PRESETS[value.preset] or PRESETS.default, value)
	else
		current = PRESETS.default
	end
end

function M.get()
	return current
end

--- Return spaces as wide as the symbol, to keep columns aligned where the
--- symbol is absent.
function M.blank(symbol)
	return string.rep(" ", vim.fn.strdisplaywidth(symbol))
end

return M
