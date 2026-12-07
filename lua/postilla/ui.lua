local highlights = require("postilla.highlights")
local icons = require("postilla.icons")
local text = require("postilla.text")
local unified = require("postilla.unified")

local M = {}

local source_namespace = vim.api.nvim_create_namespace("postilla-comment-source")
local placeholder_namespace = vim.api.nvim_create_namespace("postilla-comment-placeholder")

local PLACEHOLDER = "Feedback for the agent, in Markdown"
local CHANGE_LABELS = {
	["+"] = "added",
	["-"] = "removed",
}

--- Border for Postilla's floating windows. The user's 'winborder' option
--- (Neovim 0.11+) wins; without it the border is rounded. Returns the border
--- to pass to nvim_open_win(), or nil to use 'winborder', and whether the
--- window can carry a title.
function M.float_border()
	local ok, winborder = pcall(function()
		return vim.o.winborder
	end)
	if ok and winborder ~= "" then
		return nil, winborder ~= "none"
	end
	return "rounded", true
end

local function location_label(location)
	local first_line = location.start_line or location.line
	if location.end_line and location.end_line > first_line then
		return string.format("%s:%d-%d", location.file, first_line, location.end_line)
	end
	return string.format("%s:%d", location.file, first_line)
end

local function create_comment_buffer(initial_text)
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.bo[bufnr].buftype = "nofile"
	vim.bo[bufnr].bufhidden = "wipe"
	vim.bo[bufnr].filetype = "markdown"
	vim.bo[bufnr].swapfile = false

	if initial_text and initial_text ~= "" then
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.split(initial_text, "\n", { plain = true }))
	end

	return bufnr
end

local function open_float(bufnr, location, options)
	local width = math.min(options.width or 80, math.floor(vim.o.columns * 0.8))
	local height = math.min(options.height or 12, math.floor(vim.o.lines * 0.4))
	local row = math.floor((vim.o.lines - height) / 2)
	local col = math.floor((vim.o.columns - width) / 2)
	local border, has_title = M.float_border()

	return vim.api.nvim_open_win(bufnr, true, {
		relative = "editor",
		width = width,
		height = height,
		row = row,
		col = col,
		style = "minimal",
		border = border,
		title = has_title and string.format(" Review %s ", location_label(location)) or nil,
		title_pos = has_title and "center" or nil,
	})
end

-- A split opened from a diff window inherits its diff settings. Reset them, so
-- the new window does not scroll together with the diff.
local function detach_from_diff(winid)
	for name, value in pairs({
		diff = false,
		scrollbind = false,
		cursorbind = false,
		foldmethod = "manual",
		foldenable = false,
		foldcolumn = "0",
	}) do
		vim.api.nvim_set_option_value(name, value, { win = winid, scope = "local" })
	end
end

local function escape(value)
	return (tostring(value):gsub("%%", "%%%%"))
end

-- "added lines" or "removed line", for a comment on changed lines of a diff.
local function change_label(location)
	local change = CHANGE_LABELS[location.change_type]
	if not change then
		return nil
	end
	local first_line = location.start_line or location.line
	local count = (location.end_line or first_line) - first_line + 1
	return string.format("%s %s", change, count == 1 and "line" or "lines")
end

local function key_hint(key, action)
	return "%#PostillaKey# " .. key .. " %* %#Comment#" .. action .. "%*"
end

-- What the comment is about on the left, the keys on the right.
local function comment_winbar(location, options, editing)
	local parts = {
		" %#PostillaMarker#",
		escape(icons.get().comment),
		"%* %#Title#",
		escape(editing and location.id and ("Edit " .. location.id) or "New comment"),
		"%*  ",
		escape(location_label(location)),
	}
	local change = change_label(location)
	if change then
		table.insert(parts, "  %#Comment#" .. change .. "%*")
	end
	vim.list_extend(parts, {
		"%<%=%#Comment#",
		tostring(options.comment_count or 0),
		" saved%*   ",
		key_hint("C-s", "save"),
		"  ",
		key_hint("Esc", "cancel"),
		" ",
	})
	return table.concat(parts)
end

local function open_bottom_split(bufnr, location, options, editing)
	local max_height = math.max(3, math.floor(vim.o.lines * 0.4))
	local height = math.min(math.max(3, math.floor(options.height or 10)), max_height)
	vim.cmd(string.format("botright %dsplit", height))

	local winid = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(winid, bufnr)
	detach_from_diff(winid)
	for name, value in pairs({ number = false, relativenumber = false, signcolumn = "no", list = false }) do
		vim.api.nvim_set_option_value(name, value, { win = winid, scope = "local" })
	end
	vim.api.nvim_win_set_height(winid, height)
	vim.wo[winid].winfixheight = true
	vim.wo[winid].winbar = comment_winbar(location, options, editing)

	return winid
end

-- Tell whether a window shows a number or sign column to mark lines in.
local function has_gutter(winid)
	local window = vim.wo[winid]
	return window.number or window.relativenumber or window.signcolumn ~= "no"
end

-- Mark the reviewed lines in the window the comment was started from, and
-- return a function that removes the mark. source_range gives the lines when
-- that window shows another buffer than the one the comment is stored
-- against. The lines keep their diff colour: the mark is a sign and coloured
-- line numbers, or the numbers of the unified layout. Only a window without
-- a number or sign column highlights the lines themselves.
local function source_highlight(source_winid, location, source_range)
	local source_bufnr = vim.api.nvim_win_get_buf(source_winid)
	local first_line, last_line

	if source_range then
		first_line, last_line = source_range[1], source_range[2]
	elseif location.bufnr and source_bufnr == location.bufnr then
		first_line = location.start_line or location.line
		last_line = location.end_line or first_line
	else
		return nil
	end

	local line_count = vim.api.nvim_buf_line_count(source_bufnr)
	first_line = math.min(math.max(first_line, 1), line_count)
	last_line = math.min(math.max(last_line, first_line), line_count)
	vim.api.nvim_win_call(source_winid, function()
		vim.api.nvim_win_set_cursor(source_winid, { first_line, 0 })
		vim.cmd("normal! zz")
	end)

	if unified.info(source_bufnr) then
		unified.mark_rows(source_bufnr, first_line, last_line)
		return function()
			unified.mark_rows(source_bufnr, nil)
		end
	end

	if not has_gutter(source_winid) then
		local range_pattern = string.format("\\%%>%dl\\%%<%dl.*", first_line - 1, last_line + 1)
		local match_id = vim.api.nvim_win_call(source_winid, function()
			return vim.fn.matchadd("Visual", range_pattern, 10)
		end)
		return function()
			if vim.api.nvim_win_is_valid(source_winid) then
				vim.api.nvim_win_call(source_winid, function()
					pcall(vim.fn.matchdelete, match_id)
				end)
			end
		end
	end

	local sign = icons.get().bar
	local sign_fits = text.width(sign) >= 1 and text.width(sign) <= 2
	for line = first_line, last_line do
		vim.api.nvim_buf_set_extmark(source_bufnr, source_namespace, line - 1, 0, {
			sign_text = sign_fits and sign or nil,
			sign_hl_group = sign_fits and "PostillaSource" or nil,
			number_hl_group = "PostillaSourceNr",
			priority = 100,
		})
	end
	return function()
		if vim.api.nvim_buf_is_valid(source_bufnr) then
			vim.api.nvim_buf_clear_namespace(source_bufnr, source_namespace, 0, -1)
		end
	end
end

-- A hint in the empty comment buffer, gone as soon as there is text.
local function show_placeholder(bufnr)
	local function update()
		if not vim.api.nvim_buf_is_valid(bufnr) then
			return
		end
		vim.api.nvim_buf_clear_namespace(bufnr, placeholder_namespace, 0, -1)
		local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
		if #lines == 1 and lines[1] == "" then
			vim.api.nvim_buf_set_extmark(bufnr, placeholder_namespace, 0, 0, {
				virt_text = { { PLACEHOLDER, "Comment" } },
				virt_text_pos = "overlay",
			})
		end
	end

	update()
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { buffer = bufnr, callback = update })
end

function M.open_comment_window(location, on_confirm, initial_text, options)
	options = options or {}
	local layout = options.layout or "bottom"

	if layout ~= "bottom" and layout ~= "float" then
		error(string.format("Invalid Postilla comment window layout: %s", layout))
	end

	highlights.setup()
	local source_winid = vim.api.nvim_get_current_win()
	local source_view = vim.api.nvim_win_call(source_winid, vim.fn.winsaveview)
	local bufnr = create_comment_buffer(initial_text)
	local editing = initial_text ~= nil and initial_text ~= ""
	local winid

	if layout == "float" then
		winid = open_float(bufnr, location, options)
	elseif layout == "bottom" then
		winid = open_bottom_split(bufnr, location, options, editing)
	end

	vim.wo[winid].wrap = true
	vim.wo[winid].linebreak = true
	show_placeholder(bufnr)

	local clear_source_highlight = source_highlight(source_winid, location, options.source_range)
	local closed = false

	local function restore_source()
		if closed then
			return
		end
		closed = true

		if clear_source_highlight then
			clear_source_highlight()
		end

		if vim.api.nvim_win_is_valid(source_winid) then
			vim.api.nvim_set_current_win(source_winid)
			vim.api.nvim_win_call(source_winid, function()
				vim.fn.winrestview(source_view)
			end)
		end
	end

	local function close_window()
		if vim.api.nvim_win_is_valid(winid) then
			vim.api.nvim_win_close(winid, true)
		end
		restore_source()
	end

	vim.api.nvim_create_autocmd("WinClosed", {
		pattern = tostring(winid),
		once = true,
		callback = function()
			vim.schedule(restore_source)
		end,
	})

	local function confirm()
		-- An insert-mode mapping keeps Neovim in Insert mode even after its
		-- comment window is closed. Leave Insert mode before returning focus to
		-- the reviewed buffer so saving completes the comment interaction.
		vim.cmd.stopinsert()

		local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
		local comment = vim.trim(table.concat(lines, "\n"))

		close_window()

		if comment == "" then
			vim.notify("Postilla comment cancelled: empty comment", vim.log.levels.INFO)
			return
		end

		on_confirm(comment)
	end

	vim.keymap.set("n", "<C-s>", confirm, { buffer = bufnr, nowait = true, desc = "Save Postilla comment" })
	vim.keymap.set("i", "<C-s>", confirm, { buffer = bufnr, nowait = true, desc = "Save Postilla comment" })
	vim.keymap.set("n", "<Esc>", close_window, { buffer = bufnr, nowait = true, desc = "Cancel Postilla comment" })

	vim.api.nvim_win_set_cursor(winid, { vim.api.nvim_buf_line_count(bufnr), 0 })
	vim.cmd.startinsert()
end

function M.open_preview(output, line_map, on_copy, on_jump)
	local source_winid = vim.api.nvim_get_current_win()
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.bo[bufnr].buftype = "nofile"
	vim.bo[bufnr].bufhidden = "wipe"
	vim.bo[bufnr].swapfile = false
	vim.bo[bufnr].filetype = "markdown"
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.split(output, "\n", { plain = true }))
	vim.bo[bufnr].modifiable = false
	vim.bo[bufnr].readonly = true

	local height = math.min(20, math.max(8, math.floor(vim.o.lines * 0.45)))
	vim.cmd(string.format("botright %dsplit", height))
	local winid = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(winid, bufnr)
	detach_from_diff(winid)
	vim.wo[winid].wrap = true
	vim.wo[winid].linebreak = true
	vim.wo[winid].winfixheight = true
	local separator = icons.get().separator
	vim.wo[winid].winbar =
		string.format(" Postilla Preview %s <C-s> copy %s <CR> jump %s q close ", separator, separator, separator)

	local function close_preview()
		if vim.api.nvim_win_is_valid(winid) then
			vim.api.nvim_win_close(winid, true)
		end
		if vim.api.nvim_win_is_valid(source_winid) then
			vim.api.nvim_set_current_win(source_winid)
		end
	end

	vim.keymap.set("n", "q", close_preview, { buffer = bufnr, nowait = true, desc = "Close Postilla preview" })
	vim.keymap.set("n", "<Esc>", close_preview, { buffer = bufnr, nowait = true, desc = "Close Postilla preview" })
	vim.keymap.set("n", "<C-s>", on_copy, { buffer = bufnr, nowait = true, desc = "Copy Postilla review" })
	vim.keymap.set("n", "<CR>", function()
		local comment = line_map[vim.api.nvim_win_get_cursor(winid)[1]]
		if comment then
			close_preview()
			on_jump(comment)
		end
	end, { buffer = bufnr, nowait = true, desc = "Jump to Postilla comment" })
end

--- Show read-only help text in a centred float. q, <Esc>, or any of the
--- given keys closes it.
function M.open_help(lines, close_keys)
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
	vim.bo[bufnr].buftype = "nofile"
	vim.bo[bufnr].bufhidden = "wipe"
	vim.bo[bufnr].swapfile = false
	vim.bo[bufnr].modifiable = false
	vim.bo[bufnr].filetype = "postilla-help"

	local width = 0
	for _, line in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(line))
	end
	width = math.min(width + 1, vim.o.columns - 4)
	local height = math.min(#lines, vim.o.lines - 4)
	local border, has_title = M.float_border()

	local winid = vim.api.nvim_open_win(bufnr, true, {
		relative = "editor",
		width = width,
		height = height,
		row = math.floor((vim.o.lines - height) / 2),
		col = math.floor((vim.o.columns - width) / 2),
		style = "minimal",
		border = border,
		title = has_title and " Postilla " or nil,
		title_pos = has_title and "center" or nil,
	})

	local function close()
		if vim.api.nvim_win_is_valid(winid) then
			vim.api.nvim_win_close(winid, true)
		end
	end

	local keys = { "q", "<Esc>" }
	vim.list_extend(keys, close_keys or {})
	for _, key in ipairs(keys) do
		vim.keymap.set("n", key, close, { buffer = bufnr, nowait = true, desc = "Close Postilla help" })
	end
	vim.api.nvim_create_autocmd("BufLeave", { buffer = bufnr, once = true, callback = close })

	return winid
end

return M
