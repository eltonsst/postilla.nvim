local M = {}

local PRESETS = {
	default = {
		comment = "💬",
		stale = "⚠",
		current = "●",
		reviewed = "✓",
		expanded = "▾",
		collapsed = "▸",
		arrow = "→",
		separator = "·",
		connector = "└─",
		fold = "⋯",
		filetype = true,
	},
	ascii = {
		comment = "#",
		stale = "!",
		current = "*",
		reviewed = "x",
		expanded = "v",
		collapsed = ">",
		arrow = "->",
		separator = "-",
		connector = "`-",
		fold = "...",
		filetype = false,
	},
}

local current = PRESETS.default

--- Choose the symbols Postilla draws. Accepts a preset name ("default" or
--- "ascii"), or a table of single symbols to replace. The table may name the
--- preset it starts from in its `preset` field.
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
