local highlights = require("postilla.highlights")
local icons = require("postilla.icons")
local text = require("postilla.text")

local M = {}

-- Width of the comment preview in an end-of-line marker.
local PREVIEW_WIDTH = 30
-- Comment boxes span the window, less a margin on each side, but wrap their
-- text at CARD_TEXT_WIDTH at most, so long lines stay readable in wide
-- windows. They show DEFAULT_MAX_LINES lines of a comment unless the marker
-- option says otherwise.
local CARD_MARGIN = 1
local CARD_MIN_WIDTH = 24
local CARD_TEXT_WIDTH = 100
local DEFAULT_MAX_LINES = 5
-- Range signs sit above git and diagnostic signs: during a review, the
-- commented lines are what the user is looking for.
local SIGN_PRIORITY = 15

local sign_namespace = vim.api.nvim_create_namespace("postilla-comment-ranges")

local CHANGE_LABELS = {
	["+"] = "added",
	["-"] = "removed",
}

local function first_and_last(comment)
	local first = comment.start_line or comment.line
	return first, math.max(comment.end_line or first, first)
end

local function range_label(start_line, end_line)
	if start_line and end_line and end_line > start_line then
		return string.format("%d-%d", start_line, end_line)
	end
	return nil
end

--- Shorten the first line of a comment to max_width cells. A comment with
--- more lines ends with an ellipsis too, to show there is more to read.
function M.preview(comment_text, max_width)
	local lines = vim.split(comment_text, "\n", { plain = true })
	local first = vim.trim(lines[1] or ""):gsub("^[>#+*%-]+%s*", "")
	local ellipsis = icons.get().ellipsis

	local shortened = text.truncate(first, max_width, ellipsis)
	if shortened == first and #lines > 1 then
		shortened = text.with_ellipsis(first, ellipsis)
	end
	return shortened
end

--- The chunks of an end-of-line marker: the symbol, id, and range in the
--- marker colour, then a preview of the comment in a quieter one.
function M.label_chunks(id, comment_text, start_line, end_line, stale)
	highlights.setup()
	local symbols = icons.get()
	local label = (stale and symbols.stale or symbols.comment) .. " " .. id
	local range = range_label(start_line, end_line)
	if range then
		label = label .. " " .. range
	end
	return {
		{ label, stale and "PostillaMarkerStale" or "PostillaMarker" },
		{ "  " .. M.preview(comment_text, PREVIEW_WIDTH), "PostillaMarkerText" },
	}
end

--- The text of an end-of-line marker, for example "◆ R1 4-7  Review this".
function M.format_virt_text(id, comment_text, start_line, end_line, stale)
	local label = ""
	for _, chunk in ipairs(M.label_chunks(id, comment_text, start_line, end_line, stale)) do
		label = label .. chunk[1]
	end
	return label
end

-- "lines 4-7 · added", or "line 12" for an unchanged line, and "stale"
-- when the code no longer matches.
local function card_meta(comment)
	local separator = icons.get().separator
	local first, last = first_and_last(comment)
	local meta = last > first and string.format("lines %d-%d", first, last) or string.format("line %d", first)
	local change = CHANGE_LABELS[comment.change_type]
	if change then
		meta = string.format("%s %s %s", meta, separator, change)
	end
	if comment.stale then
		meta = string.format("%s %s stale", meta, separator)
	end
	return meta
end

-- The comment's text wrapped to width, at most max_lines lines. Blank lines
-- are left out, so a box shows as much text as it can.
local function body_lines(comment_text, width, max_lines)
	local wrapped = {}
	for _, line in ipairs(vim.split(comment_text, "\n", { plain = true })) do
		vim.list_extend(wrapped, text.wrap(line, width))
	end
	if #wrapped <= max_lines then
		return wrapped
	end

	local shown = vim.list_slice(wrapped, 1, max_lines)
	local ellipsis = icons.get().ellipsis
	shown[max_lines] = text.with_ellipsis(text.truncate(shown[max_lines], width - text.width(ellipsis), ""), ellipsis)
	return shown
end

--- The width of the text area of a window that shows the buffer, preferring
--- the current window. Comment boxes span it.
function M.text_width(bufnr)
	local winid = vim.api.nvim_get_current_win()
	if vim.api.nvim_win_get_buf(winid) ~= bufnr then
		winid = vim.fn.win_findbuf(bufnr)[1]
	end
	if not winid then
		return vim.o.columns
	end
	-- With 'signcolumn' "auto", the sign column appears at the next redraw
	-- after the first sign is placed, and a 'statuscolumn' can change width
	-- the same way. Until then textoff is short, and a box would be clipped.
	if vim.wo[winid].signcolumn:find("^auto") or vim.wo[winid].statuscolumn ~= "" then
		pcall(vim.cmd.redraw)
	end
	local info = vim.fn.getwininfo(winid)[1]
	return vim.api.nvim_win_get_width(winid) - (info and info.textoff or 0)
end

local ASCII_BOX = { "+", "-", "+", "|", "+", "+" }

-- The character repeated to fill cells, with spaces for what is left when
-- it is wider than one cell.
local function fill(character, cells)
	local width = math.max(text.width(character), 1)
	local count = math.max(math.floor(cells / width), 0)
	return string.rep(character, count) .. string.rep(" ", math.max(cells - count * width, 0))
end

-- A box chunk's highlight: PostillaCard gives the background and the group
-- on top of it the text colour, so setting PostillaCard alone recolours
-- every box.
local function on_card(group)
	return { "PostillaCard", group }
end

-- A row of the box: the border, the text padded to the inner width, and
-- the border again.
local function box_row(margin, side, border, cell, inner, highlight)
	return {
		margin,
		{ side .. " ", border },
		{ cell .. string.rep(" ", math.max(inner - text.width(cell), 0)), highlight },
		{ " " .. side, border },
	}
end

--- The virtual lines of a comment box, drawn below the commented lines like
--- a comment on a pull-request page:
---
---   ╭─ ◆ R2  lines 4-7 · added ──────────────────╮
---   │ The comment, wrapped to the box.           │
---   ╰───────────────────────── :PostillaEdit R2 ─╯
---
--- options.width is the width of the window's text area; the box spans it.
--- options.max_lines is how many lines of the comment it shows. A stale
--- comment's box is drawn in the warning colour and says how to fix it.
function M.card_lines(comment, options)
	highlights.setup()
	options = options or {}
	local symbols = icons.get()
	local box = type(symbols.box) == "table" and #symbols.box == 6 and symbols.box or ASCII_BOX
	local top_left, horizontal, top_right, side, bottom_right, bottom_left =
		box[1], box[2], box[3], box[4], box[5], box[6]
	local stale = comment.stale == true
	local border = on_card(stale and "PostillaCardStaleBorder" or "PostillaCardBorder")
	local margin = { string.rep(" ", CARD_MARGIN) }

	local width = math.max((options.width or vim.o.columns) - CARD_MARGIN * 2, CARD_MIN_WIDTH)
	local inner = width - 4
	local max_lines = math.max(math.floor(options.max_lines or DEFAULT_MAX_LINES), 1)
	local lines = {}

	-- Top border with the id and the lines the comment covers.
	local id = (stale and symbols.stale or symbols.comment) .. " " .. comment.id
	local meta = "  " .. card_meta(comment)
	local title_room = width - text.width(top_left .. horizontal .. " ") - text.width(" " .. horizontal .. top_right)
	if text.width(id .. meta) > title_room then
		meta = text.truncate(meta, math.max(title_room - text.width(id), 0), symbols.ellipsis)
	end
	local filled = width - text.width(top_left .. horizontal .. " " .. id .. meta .. " " .. top_right)
	table.insert(lines, {
		margin,
		{ top_left .. horizontal .. " ", border },
		{ id, on_card(stale and "PostillaCardStaleId" or "PostillaCardId") },
		{ meta, on_card("PostillaCardMeta") },
		{ " " .. fill(horizontal, filled) .. top_right, border },
	})

	for _, body in ipairs(body_lines(comment.comment, math.min(inner, CARD_TEXT_WIDTH), max_lines)) do
		table.insert(lines, box_row(margin, side, border, body, inner, on_card("PostillaCardBody")))
	end

	-- Bottom border with what to do next, on the right: the longest hint
	-- that fits.
	local hints = stale
			and {
				string.format(" The code changed: :PostillaDelete %s and comment again ", comment.id),
				string.format(" :PostillaDelete %s ", comment.id),
			}
		or { string.format(" :PostillaEdit %s ", comment.id) }
	local hint_room = width - text.width(bottom_left .. horizontal .. horizontal .. bottom_right)
	local hint = ""
	for _, candidate in ipairs(hints) do
		if text.width(candidate) <= hint_room then
			hint = candidate
			break
		end
	end
	local bottom_fill = width - text.width(bottom_left .. hint .. horizontal .. bottom_right)
	table.insert(lines, {
		margin,
		{ bottom_left .. fill(horizontal, bottom_fill), border },
		{ hint, on_card("PostillaCardMeta") },
		{ horizontal .. bottom_right, border },
	})

	return lines
end

-- A sign on every line the comment covers. A range comment's marker sits on
-- its last line only, so the signs show where the range starts.
local function place_range_signs(comment, first, last)
	local sign = icons.get().bar
	local width = text.width(sign)
	if width < 1 or width > 2 then
		return nil
	end

	local ids = {}
	for line = first, last do
		table.insert(
			ids,
			vim.api.nvim_buf_set_extmark(comment.bufnr, sign_namespace, line - 1, 0, {
				sign_text = sign,
				sign_hl_group = comment.stale and "PostillaMarkerStale" or "PostillaMarker",
				priority = SIGN_PRIORITY,
			})
		)
	end
	return ids
end

function M.place(comment, namespace, options)
	if not comment.bufnr or not vim.api.nvim_buf_is_valid(comment.bufnr) then
		return nil
	end
	highlights.setup()
	options = options or {}

	local line_count = vim.api.nvim_buf_line_count(comment.bufnr)
	local first, last = first_and_last(comment)
	first = math.min(math.max(first or 1, 1), line_count)
	last = math.min(math.max(last or first, first), line_count)
	comment.sign_ids = place_range_signs(comment, first, last)

	if options.style == "virtual_line" then
		return vim.api.nvim_buf_set_extmark(comment.bufnr, namespace, last - 1, 0, {
			virt_lines = M.card_lines(comment, {
				max_lines = options.max_lines,
				width = M.text_width(comment.bufnr),
			}),
			virt_lines_above = false,
		})
	end

	return vim.api.nvim_buf_set_extmark(comment.bufnr, namespace, last - 1, 0, {
		virt_text = M.label_chunks(
			comment.id,
			comment.comment,
			comment.start_line or comment.line,
			comment.end_line,
			comment.stale
		),
		virt_text_pos = "eol",
		-- Keep the line's diff colour behind the marker.
		hl_mode = "combine",
	})
end

function M.delete(comment, namespace)
	if comment.bufnr and vim.api.nvim_buf_is_valid(comment.bufnr) then
		if comment.extmark_id then
			pcall(vim.api.nvim_buf_del_extmark, comment.bufnr, namespace, comment.extmark_id)
		end
		for _, id in ipairs(comment.sign_ids or {}) do
			pcall(vim.api.nvim_buf_del_extmark, comment.bufnr, sign_namespace, id)
		end
	end
	comment.extmark_id = nil
	comment.sign_ids = nil
end

function M.refresh(comment, namespace, options)
	M.delete(comment, namespace)
	comment.extmark_id = M.place(comment, namespace, options)
end

--- Remove every range sign from a buffer.
function M.clear(bufnr)
	if vim.api.nvim_buf_is_valid(bufnr) then
		vim.api.nvim_buf_clear_namespace(bufnr, sign_namespace, 0, -1)
	end
end

return M
