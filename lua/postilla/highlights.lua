-- Every highlight group Postilla draws with. Groups are defined with
-- `default = true`, so a colorscheme or the user's config can override any
-- of them. Colours that are mixed from the colorscheme need 'termguicolors';
-- without it the groups link to standard groups instead.
local M = {}

local defined = false

local PANEL_LINKS = {
	PostillaPanelAdded = "Added",
	PostillaPanelChanged = "Changed",
	PostillaPanelRemoved = "Removed",
	PostillaPanelDim = "Comment",
	PostillaPanelReviewed = "PostillaPanelDim",
	PostillaPanelPath = "PostillaPanelDim",
	PostillaPanelCurrent = "Title",
	PostillaPanelComments = "DiagnosticInfo",
	PostillaPanelStale = "DiagnosticWarn",
	PostillaPanelGroup = "Directory",
	PostillaProgressDone = "PostillaPanelAdded",
	PostillaProgressTodo = "PostillaPanelDim",
}

-- The diff groups take their background from these colorscheme groups, and
-- the colour of the +/- sign from the first of the others that has one.
local DIFF_SOURCES = {
	PostillaDiffAdded = { line = "DiffAdd", sign = { "Added", "diffAdded" } },
	PostillaDiffRemoved = { line = "DiffDelete", sign = { "Removed", "diffRemoved" } },
}

local function get(name)
	return vim.api.nvim_get_hl(0, { name = name, link = false })
end

local function foreground(...)
	for _, name in ipairs({ ... }) do
		local value = get(name).fg
		if value then
			return value
		end
	end
	return nil
end

local function set(name, spec)
	spec.default = true
	vim.api.nvim_set_hl(0, name, spec)
end

local function link(name, target)
	set(name, { link = target })
end

--- Mix two 24-bit colours: amount 0 gives `from`, 1 gives `to`.
function M.blend(from, to, amount)
	local function channel(shift)
		local low = bit.band(bit.rshift(from, shift), 0xff)
		local high = bit.band(bit.rshift(to, shift), 0xff)
		return math.floor(low + (high - low) * amount + 0.5)
	end
	return bit.bor(bit.lshift(channel(16), 16), bit.lshift(channel(8), 8), channel(0))
end

function M.define()
	local true_colour = vim.o.termguicolors
	local normal = get("Normal")
	local mixable = true_colour and normal.bg ~= nil and normal.fg ~= nil
	local function tint(amount)
		return mixable and M.blend(normal.bg, normal.fg, amount) or nil
	end
	local info = foreground("DiagnosticInfo", "Identifier")
	local warn = foreground("DiagnosticWarn", "WarningMsg")
	local dim = foreground("Comment", "NonText")

	-- Files panel. The current file's row is tinted with the accent colour,
	-- so it never looks like the grey cursor line.
	for name, target in pairs(PANEL_LINKS) do
		link(name, target)
	end
	if mixable and info then
		set("PostillaPanelCurrentLine", { bg = M.blend(normal.bg, info, 0.12) })
	else
		link("PostillaPanelCurrentLine", "Visual")
	end

	-- Diff colours from the colorscheme's DiffAdd and DiffDelete backgrounds.
	-- Only the background is used, so syntax colours stay readable.
	for name, source in pairs(DIFF_SOURCES) do
		local background = true_colour and get(source.line).bg or nil
		if background then
			set(name, { bg = background })
			set(name .. "Text", { bg = normal.fg and M.blend(background, normal.fg, 0.25) or background })
			-- Line numbers of changed lines: the normal text colour on the line's
			-- tint. The dim line-number colour is unreadable on a tinted background.
			set(name .. "Nr", { fg = normal.fg, bg = background })
			set(name .. "Sign", { fg = foreground(unpack(source.sign)) or normal.fg, bg = background, bold = true })
		else
			link(name, source.line)
			link(name .. "Text", "DiffText")
			link(name .. "Nr", source.line)
			link(name .. "Sign", source.line)
		end
	end
	link("PostillaDiffCursorNr", "CursorLineNr")
	if mixable then
		set("PostillaDiffFiller", { fg = tint(0.15) })
		set("PostillaFold", { fg = dim, bg = tint(0.04) })
	else
		link("PostillaDiffFiller", "NonText")
		link("PostillaFold", "Folded")
	end

	-- Comment markers: end-of-line labels, and the boxes below commented
	-- lines. A box has its own background, like a floating window, and a
	-- border in a muted accent colour, so it never reads as code. The box
	-- draws the other card groups on top of PostillaCard, so they only set
	-- the text colour.
	link("PostillaMarker", "DiagnosticInfo")
	link("PostillaMarkerStale", "DiagnosticWarn")
	link("PostillaMarkerText", "Comment")
	local float_bg = true_colour and get("NormalFloat").bg or nil
	local card = (float_bg and float_bg ~= normal.bg) and float_bg or tint(0.06)
	if card and info and warn then
		set("PostillaCard", { bg = card })
		set("PostillaCardBorder", { fg = M.blend(card, info, 0.55) })
		set("PostillaCardId", { fg = info, bold = true })
		set("PostillaCardStaleBorder", { fg = M.blend(card, warn, 0.7) })
		set("PostillaCardStaleId", { fg = warn, bold = true })
		set("PostillaCardMeta", { fg = dim })
		set("PostillaCardBody", { fg = normal.fg })
	else
		link("PostillaCard", "NormalFloat")
		link("PostillaCardBorder", "FloatBorder")
		link("PostillaCardId", "DiagnosticInfo")
		link("PostillaCardStaleBorder", "DiagnosticWarn")
		link("PostillaCardStaleId", "DiagnosticWarn")
		link("PostillaCardMeta", "Comment")
		link("PostillaCardBody", "NormalFloat")
	end

	-- Comment window: key hints in its winbar, and the lines being commented.
	link("PostillaSource", "PostillaMarker")
	if mixable and info then
		set("PostillaKey", { fg = normal.fg, bg = tint(0.15) })
		set("PostillaSourceNr", { fg = normal.bg, bg = info, bold = true })
	else
		link("PostillaKey", "Visual")
		link("PostillaSourceNr", "Visual")
	end
end

--- Define the groups once, and again whenever the colorscheme changes,
--- because a colorscheme clears them.
function M.setup()
	if defined then
		return
	end
	defined = true
	M.define()
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = vim.api.nvim_create_augroup("postilla-highlights", { clear = true }),
		callback = M.define,
	})
end

return M
