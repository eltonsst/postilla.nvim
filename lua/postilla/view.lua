local blobs = require("postilla.blobs")
local hunks = require("postilla.hunks")
local panel = require("postilla.panel")
local review_model = require("postilla.review")
local icons = require("postilla.icons")
local session = require("postilla.session")
local ui = require("postilla.ui")
local unified = require("postilla.unified")

local M = {}

local namespace = vim.api.nvim_create_namespace("postilla-panel")
local view

local function set_local(winid, name, value)
	vim.api.nvim_set_option_value(name, value, { win = winid, scope = "local" })
end

local function winbar_text(text)
	return " " .. vim.fn.escape(text, "%") .. " "
end

local function short_sha(sha)
	return sha:sub(1, 7)
end

-- Neovim's diff mode colours a line by whether the other buffer has it, so
-- lines that exist only in the old version would look "added". Each window
-- remaps the diff groups instead: removed on the old side, added on the new.
local WINDOW_HIGHLIGHTS = {
	old = table.concat({
		"DiffAdd:PostillaDiffRemoved",
		"DiffChange:PostillaDiffRemoved",
		"DiffText:PostillaDiffRemovedText",
		"DiffDelete:PostillaDiffFiller",
	}, ","),
	new = table.concat({
		"DiffAdd:PostillaDiffAdded",
		"DiffChange:PostillaDiffAdded",
		"DiffText:PostillaDiffAddedText",
		"DiffDelete:PostillaDiffFiller",
	}, ","),
}

local function blend(from, to, amount)
	local function channel(shift)
		local low = bit.band(bit.rshift(from, shift), 0xff)
		local high = bit.band(bit.rshift(to, shift), 0xff)
		return math.floor(low + (high - low) * amount + 0.5)
	end
	return bit.bor(bit.lshift(channel(16), 16), bit.lshift(channel(8), 8), channel(0))
end

-- Derive the diff colours from the colorscheme's own DiffAdd and DiffDelete
-- backgrounds. Only the background is used, so syntax colours stay readable.
local function define_diff_highlights()
	local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })

	for name, source in pairs({ PostillaDiffAdded = "DiffAdd", PostillaDiffRemoved = "DiffDelete" }) do
		local background = vim.api.nvim_get_hl(0, { name = source, link = false }).bg

		if background then
			vim.api.nvim_set_hl(0, name, { bg = background, default = true })
			vim.api.nvim_set_hl(0, name .. "Text", {
				bg = normal.fg and blend(background, normal.fg, 0.25) or background,
				default = true,
			})
			-- Line numbers of changed lines: the normal text colour on the line's
			-- tint. The dim line-number colour is unreadable on a tinted background.
			vim.api.nvim_set_hl(0, name .. "Nr", { fg = normal.fg, bg = background, default = true })
		else
			vim.api.nvim_set_hl(0, name, { link = source, default = true })
			vim.api.nvim_set_hl(0, name .. "Text", { link = "DiffText", default = true })
			vim.api.nvim_set_hl(0, name .. "Nr", { link = source, default = true })
		end
	end

	vim.api.nvim_set_hl(0, "PostillaDiffCursorNr", { link = "CursorLineNr", default = true })
	vim.api.nvim_set_hl(0, "PostillaDiffFiller", { link = "NonText", default = true })
end

-- Window options of the unified layout. The split layout puts the user's own
-- values back.
-- Window options of the unified layout: a plain diff like a pull-request
-- page, without the user's whitespace markers, and with folds that only say
-- how many unchanged lines they hide. The split layout puts the user's own
-- values back.
local function unified_options()
	local fillchars = vim.o.fillchars:gsub("fold:[^,]*,?", ""):gsub(",$", "")
	return {
		number = false,
		relativenumber = false,
		signcolumn = "no",
		foldcolumn = "0",
		foldmethod = "manual",
		foldenable = true,
		foldtext = "v:lua.require'postilla.unified'.foldtext()",
		fillchars = (fillchars ~= "" and fillchars .. "," or "") .. "fold: ",
		list = false,
		scrollbind = false,
		cursorbind = false,
	}
end

local function reset_to_global(winid, names)
	for name in pairs(names) do
		set_local(winid, name, vim.api.nvim_get_option_value(name, { scope = "global" }))
	end
end

local function has_old_window()
	return view.old_win ~= nil and vim.api.nvim_win_is_valid(view.old_win)
end

-- The windows that show code: the old version (split layout only) and the
-- main window.
local function code_windows()
	local windows = {}
	if has_old_window() then
		table.insert(windows, view.old_win)
	end
	if vim.api.nvim_win_is_valid(view.new_win) then
		table.insert(windows, view.new_win)
	end
	return windows
end

local function window_buffers()
	local buffers = {}
	for _, winid in ipairs(code_windows()) do
		table.insert(buffers, vim.api.nvim_win_get_buf(winid))
	end
	return buffers
end

local function diff_context()
	return tonumber(vim.o.diffopt:match("context:(%d+)")) or 6
end

-- Neovim remembers window options per buffer. Leave diff mode and clear the
-- title before a buffer leaves a diff window, so the file does not keep diff
-- folds, scroll binding, or the title when it is opened elsewhere later.
local function diff_off(winid)
	if not vim.api.nvim_win_is_valid(winid) then
		return
	end
	if vim.wo[winid].diff then
		vim.api.nvim_win_call(winid, function()
			vim.cmd.diffoff()
		end)
	end
	set_local(winid, "winbar", "")
	set_local(winid, "winhighlight", "")
	reset_to_global(winid, { foldenable = true })
end

local function create_panel_buffer()
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.bo[bufnr].buftype = "nofile"
	vim.bo[bufnr].bufhidden = "wipe"
	vim.bo[bufnr].swapfile = false
	vim.bo[bufnr].filetype = "postilla-panel"
	vim.bo[bufnr].modifiable = false
	blobs.claim_name(bufnr, "postilla://files")
	return bufnr
end

-- The panel's actions in the order the help window lists them, with their
-- default keys. Users replace the keys of an action, or disable it with
-- false, through the panel_keys option.
local PANEL_ACTIONS = {
	{ name = "open", keys = { "<CR>", "o" }, description = "Open the file's diff, or fold the group" },
	{ name = "click", keys = { "<2-LeftMouse>" }, description = "Same as open, with the mouse" },
	{ name = "reviewed", keys = { "r" }, description = "Mark the file as reviewed, or clear the mark" },
	{ name = "hide_reviewed", keys = { "H" }, description = "Hide or show reviewed files" },
	{ name = "refresh", keys = { "R" }, description = "Reload the changed files" },
	{ name = "close", keys = { "q" }, description = "Close the diff review" },
	{ name = "help", keys = { "g?" }, description = "Show this help" },
}

local UNIFIED_HELP = {
	{ "K", "Documentation from the file's language server" },
	{ "gf", "Open the working file at this line, to edit it" },
	{ "]c, [c", "Next or previous change" },
}

local COMMAND_HELP = {
	{ ":PostillaComment", "Comment on the line or selection" },
	{ ":PostillaNextFile", "Show the next changed file" },
	{ ":PostillaPrevFile", "Show the previous changed file" },
	{ ":PostillaReviewed", "Mark the file as reviewed and move on" },
	{ ":PostillaLayout", "Switch between split and unified" },
	{ ":PostillaPanel", "Show or hide this panel" },
	{ ":PostillaDone", "Copy the review and finish" },
}

--- Return the keys of a panel action as a list: the user's keys when set,
--- the default keys otherwise, and no keys when the user disabled it.
function M.panel_keys(action, configured)
	local keys = configured and configured[action.name]
	if keys == nil then
		return action.keys
	end
	if keys == false then
		return {}
	end
	return type(keys) == "table" and keys or { keys }
end

--- Build the text of the help window.
local MOUSE_LABELS = {
	["<LeftMouse>"] = "click",
	["<LeftRelease>"] = "click",
	["<2-LeftMouse>"] = "double-click",
}

function M.help_lines(configured)
	local rows = {}
	local width = 0
	for _, action in ipairs(PANEL_ACTIONS) do
		local labels = vim.tbl_map(function(key)
			return MOUSE_LABELS[key] or key
		end, M.panel_keys(action, configured))
		local keys = table.concat(labels, ", ")
		if keys ~= "" then
			table.insert(rows, { keys, action.description })
			width = math.max(width, #keys)
		end
	end
	for _, command in ipairs(COMMAND_HELP) do
		width = math.max(width, #command[1])
	end

	local row_format = string.format(" %%-%ds  %%s", width)
	local lines = { " Files panel", "" }
	for _, row in ipairs(rows) do
		table.insert(lines, string.format(row_format, row[1], row[2]))
	end
	vim.list_extend(lines, { "", " Unified diff", "" })
	for _, row in ipairs(UNIFIED_HELP) do
		table.insert(lines, string.format(row_format, row[1], row[2]))
	end
	vim.list_extend(lines, { "", " Commands", "" })
	for _, command in ipairs(COMMAND_HELP) do
		table.insert(lines, string.format(row_format, command[1], command[2]))
	end
	return lines
end

local function map_panel_keys(bufnr, handlers, configured)
	local function on_file(handler)
		return function()
			local file = M.file_under_cursor()
			if file then
				handler(file)
			end
		end
	end

	-- On a group heading, open collapses or expands the group.
	local function open()
		local group = M.group_under_cursor()
		if group then
			handlers.toggle_group(group)
		else
			on_file(handlers.open_file)()
		end
	end

	-- Act only on a click on a panel line: not on the empty space or the help
	-- hint below the list, and not in another window.
	local function click()
		local position = vim.fn.getmousepos()
		if not view or position.winid ~= view.panel_win or position.line < 1 then
			return
		end
		local line_row = vim.fn.screenpos(position.winid, position.line, 1).row
		if line_row ~= position.screenrow then
			return
		end
		vim.api.nvim_win_set_cursor(position.winid, { position.line, 0 })
		open()
	end

	local callbacks = {
		open = open,
		click = click,
		reviewed = on_file(handlers.toggle_reviewed),
		hide_reviewed = handlers.toggle_hide_reviewed,
		refresh = handlers.refresh,
		close = handlers.close,
	}
	callbacks.help = function()
		local help_action = PANEL_ACTIONS[#PANEL_ACTIONS]
		ui.open_help(M.help_lines(configured), M.panel_keys(help_action, configured))
	end

	for _, action in ipairs(PANEL_ACTIONS) do
		for _, key in ipairs(M.panel_keys(action, configured)) do
			vim.keymap.set("n", key, callbacks[action.name], {
				buffer = bufnr,
				nowait = true,
				desc = action.description,
			})
		end
	end
end

function M.is_open()
	return view ~= nil and vim.api.nvim_tabpage_is_valid(view.tab)
end

--- Tell whether the files panel is shown.
function M.panel_visible()
	return M.is_open() and view.panel_win ~= nil and vim.api.nvim_win_is_valid(view.panel_win)
end

local function equalize_windows()
	if vim.api.nvim_win_is_valid(view.new_win) then
		vim.api.nvim_win_call(view.new_win, function()
			vim.cmd("wincmd =")
		end)
	end
end

-- Create the panel window at the far left of the review tab. The review tab
-- must be the current tab.
local function open_panel()
	vim.cmd("topleft vsplit")
	local panel_win = vim.api.nvim_get_current_win()
	local panel_buf = create_panel_buffer()
	vim.api.nvim_win_set_buf(panel_win, panel_buf)

	for name, value in pairs({
		diff = false,
		scrollbind = false,
		cursorbind = false,
		foldenable = false,
		number = false,
		relativenumber = false,
		signcolumn = "no",
		foldcolumn = "0",
		wrap = false,
		list = false,
		cursorline = true,
		winfixwidth = true,
		winbar = "",
	}) do
		set_local(panel_win, name, value)
	end
	-- A width below 1 is a share of the editor width.
	local width = view.panel_width
	if width < 1 then
		width = math.floor(vim.o.columns * width)
	end
	vim.api.nvim_win_set_width(panel_win, math.max(math.floor(width), 20))

	view.panel_win = panel_win
	view.panel_buf = panel_buf
	map_panel_keys(panel_buf, view.handlers, view.panel_keys)
	equalize_windows()
end

--- Show or hide the files panel. The diff windows share the freed space.
--- Returns true when the panel is shown afterwards.
function M.toggle_panel()
	if not M.is_open() then
		return false
	end

	if M.panel_visible() then
		local panel_win = view.panel_win
		view.panel_win = nil
		if vim.api.nvim_get_current_win() == panel_win then
			vim.api.nvim_set_current_win(view.new_win)
		end
		vim.api.nvim_win_close(panel_win, true)
		equalize_windows()
		return false
	end

	local current_tab = vim.api.nvim_get_current_tabpage()
	local current_win = vim.api.nvim_get_current_win()
	vim.api.nvim_set_current_tabpage(view.tab)
	local focused_win = vim.api.nvim_get_current_win()

	open_panel()
	M.refresh_panel({ follow = true })

	-- Keep the focus on the code.
	vim.api.nvim_set_current_win(focused_win)
	if current_tab ~= view.tab then
		vim.api.nvim_set_current_tabpage(current_tab)
		vim.api.nvim_set_current_win(current_win)
	end
	return true
end

function M.in_review_tab()
	return M.is_open() and vim.api.nvim_get_current_tabpage() == view.tab
end

function M.current_file()
	return view and view.file or nil
end

function M.layout()
	return view and view.layout or nil
end

--- Return the side and line under the cursor of the code windows, so the
--- same place can be shown again after a redraw or a layout change.
function M.position()
	if not M.is_open() or not view.file then
		return nil
	end

	if view.layout == "unified" then
		local line = vim.api.nvim_win_get_cursor(view.new_win)[1]
		return unified.position(vim.api.nvim_win_get_buf(view.new_win), line)
	end

	if has_old_window() and vim.api.nvim_get_current_win() == view.old_win then
		return { side = "old", line = vim.api.nvim_win_get_cursor(view.old_win)[1] }
	end
	return { side = "new", line = vim.api.nvim_win_get_cursor(view.new_win)[1] }
end

--- Redraw the comment markers of the unified layout.
function M.refresh_comments()
	if not M.is_open() or view.layout ~= "unified" or not view.file then
		return
	end

	local bufnr = vim.api.nvim_win_get_buf(view.new_win)
	if unified.info(bufnr) then
		unified.draw_comments(bufnr, view.handlers.file_comments(view.file))
	end
end

--- Tell whether a buffer is shown in one of the two diff windows.
function M.contains_buffer(bufnr)
	if not M.is_open() then
		return false
	end
	return vim.tbl_contains(window_buffers(), bufnr)
end

function M.file_under_cursor()
	if not M.panel_visible() then
		return nil
	end
	return view.line_files[vim.api.nvim_win_get_cursor(view.panel_win)[1]]
end

function M.group_under_cursor()
	if not M.panel_visible() then
		return nil
	end
	return view.line_groups[vim.api.nvim_win_get_cursor(view.panel_win)[1]]
end

--- Redraw the files panel. With follow set, the panel cursor moves to the
--- current file.
function M.refresh_panel(options)
	if not M.panel_visible() or not vim.api.nvim_buf_is_valid(view.panel_buf) then
		return
	end

	local review = view.review
	local info = vim.fn.getwininfo(view.panel_win)[1]
	local lines, highlights, line_files, line_groups = panel.render(review_model.listed_files(review), {
		width = vim.api.nvim_win_get_width(view.panel_win) - (info and info.textoff or 0),
		current = review.current,
		grouped = review.group_files,
		collapsed = review.collapsed,
		comment_count = view.handlers.comment_count,
		empty_text = #review.files > 0 and "  Every file is reviewed" or nil,
	})

	vim.bo[view.panel_buf].modifiable = true
	vim.api.nvim_buf_set_lines(view.panel_buf, 0, -1, false, lines)
	vim.bo[view.panel_buf].modifiable = false

	vim.api.nvim_buf_clear_namespace(view.panel_buf, namespace, 0, -1)
	for _, highlight in ipairs(highlights) do
		vim.api.nvim_buf_set_extmark(view.panel_buf, namespace, highlight[1], highlight[2], {
			end_col = highlight[3],
			hl_group = highlight[4],
		})
	end
	view.line_files = line_files
	view.line_groups = line_groups

	-- Point at the help below the last line, without adding a buffer line.
	local help_keys = M.panel_keys(PANEL_ACTIONS[#PANEL_ACTIONS], view.panel_keys)
	if help_keys[1] then
		vim.api.nvim_buf_set_extmark(view.panel_buf, namespace, #lines - 1, 0, {
			virt_lines = { { { "" } }, { { string.format("  %s help", help_keys[1]), "PostillaPanelReviewed" } } },
		})
	end

	set_local(
		view.panel_win,
		"winbar",
		winbar_text(
			string.format(
				"%s %s %s %d/%d reviewed",
				review.base_ref,
				short_sha(review.base),
				icons.get().separator,
				review_model.reviewed_count(review),
				#review.files
			)
		)
	)

	if options and options.follow then
		for line, file in pairs(line_files) do
			if file.path == review.current then
				vim.api.nvim_win_set_cursor(view.panel_win, { line, 0 })
				break
			end
		end
	end
end

--- Close the review tab and return to the tab it was opened from.
function M.close()
	if not view then
		return
	end

	local closing = view
	view = nil
	pcall(vim.api.nvim_del_augroup_by_id, closing.augroup)

	local buffers = {}
	for _, winid in pairs({ old = closing.old_win, new = closing.new_win }) do
		if vim.api.nvim_win_is_valid(winid) then
			table.insert(buffers, vim.api.nvim_win_get_buf(winid))
			diff_off(winid)
		end
	end

	if vim.api.nvim_tabpage_is_valid(closing.tab) then
		if #vim.api.nvim_list_tabpages() > 1 then
			pcall(vim.cmd.tabclose, vim.api.nvim_tabpage_get_number(closing.tab))
		else
			for _, winid in pairs({ panel = closing.panel_win, old = closing.old_win }) do
				if vim.api.nvim_win_is_valid(winid) then
					pcall(vim.api.nvim_win_close, winid, true)
				end
			end
		end
	end

	if vim.api.nvim_tabpage_is_valid(closing.origin_tab) then
		vim.api.nvim_set_current_tabpage(closing.origin_tab)
	end

	closing.handlers.buffers_changed(buffers)
end

--- Switch to the review tab, leaving it as it is.
function M.focus()
	if M.is_open() then
		vim.api.nvim_set_current_tabpage(view.tab)
	end
end

--- Leave the review tab without closing it.
function M.focus_origin()
	if not M.is_open() then
		return
	end
	if vim.api.nvim_tabpage_is_valid(view.origin_tab) then
		vim.api.nvim_set_current_tabpage(view.origin_tab)
	else
		vim.cmd.tabnew()
		view.origin_tab = vim.api.nvim_get_current_tabpage()
	end
end

--- Open the review tab: files panel on the left, then the old version and the
--- working file side by side. Focuses the existing tab when it is open.
--- options.panel_width sets the panel width, options.panel_hidden starts
--- with the panel hidden, options.panel_keys replaces the panel's keys,
--- options.layout is "split" or "unified", and options.fold_unchanged = false
--- shows whole files instead of folding unchanged lines.
---
--- handlers: open_file(file), toggle_reviewed(file), refresh(),
--- toggle_hide_reviewed(), toggle_group(group), close(), comment_count(file),
--- file_comments(file), buffers_changed(bufnrs).
function M.open(review, handlers, options)
	if M.is_open() then
		view.review = review
		view.handlers = handlers
		vim.api.nvim_set_current_tabpage(view.tab)
		return
	end

	options = options or {}
	panel.define_highlights()
	define_diff_highlights()

	local origin_tab = vim.api.nvim_get_current_tabpage()
	vim.cmd.tabnew()
	local tab = vim.api.nvim_get_current_tabpage()
	local new_win = vim.api.nvim_get_current_win()
	vim.bo[vim.api.nvim_get_current_buf()].bufhidden = "wipe"

	local augroup = vim.api.nvim_create_augroup("postilla-review-view", { clear = true })
	view = {
		review = review,
		handlers = handlers,
		origin_tab = origin_tab,
		tab = tab,
		panel_width = options.panel_width or 40,
		panel_keys = options.panel_keys,
		panel_win = nil,
		panel_buf = nil,
		layout = options.layout == "unified" and "unified" or "split",
		fold_unchanged = options.fold_unchanged ~= false,
		old_win = nil,
		new_win = new_win,
		stale = false,
		augroup = augroup,
		line_files = {},
		line_groups = {},
		file = nil,
	}

	if not options.panel_hidden then
		open_panel()
	end

	-- The right-aligned counts depend on the panel width.
	vim.api.nvim_create_autocmd("WinResized", {
		group = augroup,
		callback = function()
			if view and view.panel_win and vim.tbl_contains(vim.v.event.windows or {}, view.panel_win) then
				M.refresh_panel()
			end
		end,
	})

	-- A colorscheme change clears the highlight groups.
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = augroup,
		callback = function()
			panel.define_highlights()
			define_diff_highlights()
		end,
	})

	-- The unified layout is a snapshot of the file. Draw it again when the
	-- file changes on disk, or when returning to the review tab afterwards.
	vim.api.nvim_create_autocmd({ "BufWritePost", "FileChangedShellPost", "TabEnter" }, {
		group = augroup,
		callback = function(event)
			if not view or view.layout ~= "unified" then
				return
			end
			if event.event ~= "TabEnter" then
				view.stale = true
			end
			vim.schedule(function()
				if view and view.stale and M.in_review_tab() then
					M.redraw()
				end
			end)
		end,
	})

	-- Closing either diff window ends the view, so it never stays half open.
	-- Closing the panel only hides it.
	vim.api.nvim_create_autocmd("WinClosed", {
		group = augroup,
		callback = function(event)
			if not view then
				return
			end
			local winid = tonumber(event.match)
			if winid == view.old_win or winid == view.new_win then
				diff_off(winid)
				vim.schedule(M.close)
			elseif winid == view.panel_win then
				view.panel_win = nil
				vim.schedule(function()
					if M.is_open() then
						equalize_windows()
					end
				end)
			end
		end,
	})

	M.refresh_panel()
end

local function place_cursor(winid, line)
	local bufnr = vim.api.nvim_win_get_buf(winid)
	local last_line = vim.api.nvim_buf_line_count(bufnr)
	vim.api.nvim_set_current_win(winid)
	vim.api.nvim_win_set_cursor(winid, { math.min(math.max(line, 1), last_line), 0 })
	vim.cmd("normal! zvzz")
end

-- Make the windows match the layout: two code windows for the split layout,
-- one for the unified layout. The review tab must be the current tab.
local function apply_layout()
	if view.layout == "unified" then
		if has_old_window() then
			local old_win = view.old_win
			view.old_win = nil
			diff_off(old_win)
			diff_off(view.new_win)
			vim.api.nvim_win_close(old_win, true)
			equalize_windows()
		end
		return
	end

	if not has_old_window() then
		reset_to_global(view.new_win, unified_options())
		set_local(view.new_win, "winbar", "")
		vim.api.nvim_set_current_win(view.new_win)
		vim.cmd("leftabove vsplit")
		view.old_win = vim.api.nvim_get_current_win()
		equalize_windows()
	end
end

-- The unified buffer is a read-only picture of the diff, not the file, so
-- editing and language servers don't work in it. These keys reach the real
-- working file instead.

-- The working file of the unified buffer and the cursor's place in it.
local function working_position(bufnr)
	local info = unified.info(bufnr)
	local file = info and view and review_model.find(view.review, info.path)
	local path = file and review_model.new_path(file)
	if not path then
		return nil, "Postilla: this file was deleted, so there is no working copy to open"
	end

	local cursor = vim.api.nvim_win_get_cursor(0)
	local line, same_line = unified.working_line(bufnr, cursor[1])
	if not line then
		return nil, "Postilla: this file has no lines in the working tree"
	end
	return { path = path, line = line, col = same_line and cursor[2] or 0, row = unified.rows_of(bufnr)[cursor[1]] }
end

local function open_working_file(bufnr)
	local position, reason = working_position(bufnr)
	if not position then
		vim.notify(reason, vim.log.levels.INFO)
		return
	end

	local working_buf = session.buffer_for_file(view.review.root, position.path)
	M.focus_origin()
	vim.api.nvim_set_current_buf(working_buf)
	local text = vim.api.nvim_buf_get_lines(working_buf, position.line - 1, position.line, false)[1] or ""
	vim.api.nvim_win_set_cursor(0, { position.line, math.min(position.col, #text) })
	vim.cmd("normal! zvzz")
end

local function lsp_character(text, byte_col, encoding)
	byte_col = math.min(byte_col, #text)
	if encoding == "utf-8" then
		return byte_col
	end
	if vim.fn.has("nvim-0.11") == 1 then
		return vim.str_utfindex(text, encoding, byte_col, false)
	end
	local utf32, utf16 = vim.str_utfindex(text, byte_col)
	return encoding == "utf-32" and utf32 or utf16
end

local function hover_lines(contents)
	if type(contents) == "string" then
		return vim.split(contents, "\n", { plain = true })
	end
	if contents.value then
		local value = vim.split(contents.value, "\n", { plain = true })
		if contents.language then
			table.insert(value, 1, "```" .. contents.language)
			table.insert(value, "```")
		end
		return value
	end
	local lines = {}
	for _, item in ipairs(contents) do
		vim.list_extend(lines, hover_lines(item))
	end
	return lines
end

-- Ask the working file's language server for the documentation under the
-- cursor. Unchanged and added lines are the same in both buffers.
local function hover(bufnr)
	local position, reason = working_position(bufnr)
	if not position then
		vim.notify(reason, vim.log.levels.INFO)
		return
	end
	if position.row and position.row.kind == "removed" then
		vim.notify("Postilla: removed lines are not in the code any more, so there is no documentation for them")
		return
	end

	local working_buf = session.buffer_for_file(view.review.root, position.path)
	local clients = vim.lsp.get_clients({ bufnr = working_buf, method = "textDocument/hover" })
	if #clients == 0 then
		vim.notify(
			string.format("Postilla: no language server is attached to %s yet", vim.fs.basename(position.path)),
			vim.log.levels.INFO
		)
		return
	end

	local text = vim.api.nvim_buf_get_lines(working_buf, position.line - 1, position.line, false)[1] or ""
	local params = {
		textDocument = { uri = vim.uri_from_bufnr(working_buf) },
		position = {
			line = position.line - 1,
			character = lsp_character(text, position.col, clients[1].offset_encoding or "utf-16"),
		},
	}
	vim.lsp.buf_request_all(working_buf, "textDocument/hover", params, function(results)
		local lines = {}
		for _, response in pairs(results or {}) do
			local contents = response.result and response.result.contents
			if contents then
				vim.list_extend(lines, hover_lines(contents))
			end
		end
		while lines[1] and vim.trim(lines[1]) == "" do
			table.remove(lines, 1)
		end
		while lines[#lines] and vim.trim(lines[#lines]) == "" do
			table.remove(lines)
		end
		if #lines == 0 then
			vim.notify("Postilla: no documentation under the cursor", vim.log.levels.INFO)
			return
		end

		local border = ui.float_border()
		vim.lsp.util.open_floating_preview(lines, "markdown", {
			border = border,
			title = " Info ",
			title_pos = "center",
			max_width = math.floor(vim.o.columns * 0.6),
			max_height = math.floor(vim.o.lines * 0.3),
			focus_id = "postilla-hover",
		})
	end)
end

local function jump_to_change(bufnr, direction)
	local line = unified.next_change(bufnr, vim.api.nvim_win_get_cursor(0)[1], direction)
	if line then
		vim.cmd("normal! m'")
		vim.api.nvim_win_set_cursor(0, { line, 0 })
		vim.cmd("normal! zv")
	end
end

local function map_unified_keys(bufnr)
	local function map(lhs, rhs, desc)
		vim.keymap.set("n", lhs, function()
			rhs(bufnr)
		end, { buffer = bufnr, desc = desc })
	end

	map("K", hover, "Documentation from the working file's language server")
	map("gf", open_working_file, "Open the working file at this line")
	map("]c", function(target)
		jump_to_change(target, 1)
	end, "Next change")
	map("[c", function(target)
		jump_to_change(target, -1)
	end, "Previous change")
end

local function show_unified(file, options)
	local review = view.review
	local path_label = file.path
	if file.old_path and file.old_path ~= file.path then
		path_label = string.format("%s %s %s", file.old_path, icons.get().arrow, file.path)
	end
	local bufnr

	if file.binary then
		bufnr = blobs.placeholder()
	else
		local old_lines = review_model.old_lines(review, file)
		local new_lines = review_model.new_lines(review, file)
		bufnr = unified.buffer(review.root, file.path)
		unified.render(bufnr, unified.rows(old_lines, new_lines, hunks.compute(old_lines, new_lines)))
		map_unified_keys(bufnr)
	end

	vim.api.nvim_win_set_buf(view.new_win, bufnr)
	for name, value in pairs(unified_options()) do
		set_local(view.new_win, name, value)
	end

	-- Fold the unchanged regions, as the split layout does, unless the whole
	-- file should stay expanded.
	vim.api.nvim_win_call(view.new_win, function()
		pcall(vim.cmd, "normal! zE")
		if view.fold_unchanged then
			for _, range in ipairs(unified.fold_ranges(unified.rows_of(bufnr), diff_context())) do
				vim.cmd(string.format("%d,%dfold", range[1], range[2]))
			end
		end
	end)

	local title = file.binary and "binary file"
		or string.format(
			"%s %s %s working tree %s %s",
			review.base_ref,
			short_sha(review.base),
			icons.get().arrow,
			icons.get().separator,
			path_label
		)
	set_local(view.new_win, "winbar", winbar_text(title))
	unified.draw_comments(bufnr, view.handlers.file_comments(file))

	local line = options.line and unified.find_line(bufnr, options.focus or "new", options.line)
	place_cursor(view.new_win, line or unified.first_change(bufnr) or 1)
	unified.highlight_cursor_number(bufnr, vim.api.nvim_win_get_cursor(view.new_win)[1])
	view.stale = false
end

--- Show a file's diff. options.focus selects the "old" or "new" side,
--- options.line the cursor line there, and options.old_buf replaces the old
--- version buffer of the split layout.
function M.show_file(file, options)
	if not M.is_open() then
		return false
	end

	options = options or {}
	local review = view.review
	local previous_buffers = window_buffers()
	apply_layout()

	if view.layout == "unified" then
		show_unified(file, options)
		review.current = file.path
		view.file = file
		M.refresh_panel({ follow = true })
		view.handlers.buffers_changed(previous_buffers)
		return true
	end

	local old_path = review_model.old_path(file)
	local new_path = review_model.new_path(file)
	local old_buf, new_buf

	if not file.binary then
		old_buf = options.old_buf or (old_path and blobs.buffer(review.root, review.base, old_path))
		new_buf = new_path and session.buffer_for_file(review.root, new_path)
	end
	local has_old = old_buf ~= nil
	local has_new = new_buf ~= nil
	old_buf = old_buf or blobs.placeholder()
	new_buf = new_buf or blobs.placeholder()

	for winid, bufnr in pairs({ [view.old_win] = old_buf, [view.new_win] = new_buf }) do
		diff_off(winid)
		vim.api.nvim_win_set_buf(winid, bufnr)
	end
	for _, winid in ipairs(code_windows()) do
		vim.api.nvim_win_call(winid, function()
			vim.cmd.diffthis()
		end)
		-- Diff mode folds unchanged lines; keep them open when asked to.
		if not view.fold_unchanged then
			set_local(winid, "foldenable", false)
		end
	end

	local old_title = file.binary and "binary file"
		or (has_old and string.format(
			"%s %s %s %s",
			review.base_ref,
			short_sha(review.base),
			icons.get().separator,
			old_path
		))
		or "new file"
	local new_title = file.binary and "binary file"
		or (has_new and string.format("Working tree %s %s", icons.get().separator, new_path))
		or "deleted file"
	set_local(view.old_win, "winbar", winbar_text(old_title))
	set_local(view.new_win, "winbar", winbar_text(new_title))
	set_local(view.old_win, "winhighlight", WINDOW_HIGHLIGHTS.old)
	set_local(view.new_win, "winhighlight", WINDOW_HIGHLIGHTS.new)

	review.current = file.path
	view.file = file

	local focus = options.focus or (has_new and "new" or "old")
	local line = options.line
	if not line then
		local first_hunk = review_model.hunks(review, file)[1]
		line = first_hunk and (focus == "old" and first_hunk[1] or first_hunk[3]) or 1
	end
	place_cursor(focus == "old" and view.old_win or view.new_win, line)

	M.refresh_panel({ follow = true })

	local changed = window_buffers()
	vim.list_extend(changed, previous_buffers)
	view.handlers.buffers_changed(changed)
	return true
end

--- Draw the current file again at the same place, keeping the focus.
function M.redraw()
	if not M.in_review_tab() or not view.file then
		return
	end

	local focused_win = vim.api.nvim_get_current_win()
	local position = M.position() or {}
	M.show_file(view.file, { focus = position.side, line = position.line })
	if vim.api.nvim_win_is_valid(focused_win) then
		vim.api.nvim_set_current_win(focused_win)
	end
end

--- Switch between the "split" and "unified" layouts, staying on the same
--- line of the same file.
function M.set_layout(layout)
	if not M.is_open() or view.layout == layout then
		return
	end

	local position = M.position() or {}
	view.layout = layout
	vim.api.nvim_set_current_tabpage(view.tab)
	if view.file then
		M.show_file(view.file, { focus = position.side, line = position.line })
	else
		apply_layout()
	end
end

return M
