local anchors = require("postilla.anchors")
local blobs = require("postilla.blobs")
local git = require("postilla.git")
local hunks = require("postilla.hunks")
local icons = require("postilla.icons")
local location = require("postilla.location")
local markers = require("postilla.markers")
local navigation = require("postilla.navigation")
local paths = require("postilla.paths")
local revdiff = require("postilla.revdiff")
local review_model = require("postilla.review")
local session = require("postilla.session")
local state = require("postilla.state")
local storage = require("postilla.storage")
local ui = require("postilla.ui")
local unified = require("postilla.unified")
local view = require("postilla.view")

local M = {}

local config = {
	context_lines = 5,
	keymap = nil,
	next_keymap = nil,
	previous_keymap = nil,
	diff_keymap = nil,
	next_file_keymap = nil,
	previous_file_keymap = nil,
	reviewed_keymap = nil,
	panel_keymap = nil,
	layout_keymap = nil,
	icons = "default",
	marker = {
		style = "virtual_line",
		max_lines = 5,
	},
	comment_window = {
		layout = "bottom",
		height = 10,
		width = 80,
	},
	diff = {
		base = "HEAD",
		layout = "split",
		panel_width = 40,
		group_files = true,
		fold_unchanged = true,
		panel_keys = {},
	},
}

local function next_comment_id()
	local id = "R" .. state.next_id
	state.next_id = state.next_id + 1
	return id
end

local function line_label(comment)
	local first_line = comment.start_line or comment.line
	if comment.end_line and comment.end_line > first_line then
		return string.format("%d-%d", first_line, comment.end_line)
	end
	return tostring(first_line)
end

local function marker_options(comment)
	-- A virtual line exists on one side of a diff only, so it would push the
	-- two sides out of alignment. Buffers shown in the diff use end-of-line
	-- markers instead.
	if blobs.info(comment.bufnr) or view.contains_buffer(comment.bufnr) then
		return { style = "eol" }
	end
	return config.marker
end

local function restore_extmark(comment)
	anchors.resolve(comment)
	anchors.place(comment, state.anchor_namespace)
	local extmark_id = markers.place(comment, state.namespace, marker_options(comment))
	if extmark_id then
		comment.extmark_id = extmark_id
		state.buffers[comment.bufnr] = true
	end
end

--- Make sure the comment points at a live buffer, loading it again when the
--- previous one was wiped.
local function attach_comment_buffer(comment)
	if comment.bufnr and vim.api.nvim_buf_is_valid(comment.bufnr) then
		return true
	end

	comment.bufnr = session.buffer_for_comment(comment)
	if not comment.bufnr then
		return false
	end

	comment.anchor_id = nil
	comment.extmark_id = nil
	restore_extmark(comment)
	return true
end

local function save_session()
	for _, comment in ipairs(state.comments) do
		anchors.sync(comment, state.anchor_namespace)
	end
	session.save(state)
end

local function sync_comments()
	for _, comment in ipairs(state.comments) do
		local previous_start = comment.start_line or comment.line
		local previous_end = comment.end_line
		local previous_stale = comment.stale
		if
			anchors.sync(comment, state.anchor_namespace)
			and (
				previous_start ~= comment.start_line
				or previous_end ~= comment.end_line
				or previous_stale ~= comment.stale
			)
		then
			markers.refresh(comment, state.namespace, marker_options(comment))
		end
	end
end

--- Redraw the markers of buffers that entered or left the diff windows.
local function refresh_buffer_markers(bufnrs)
	local changed = {}
	for _, bufnr in ipairs(bufnrs) do
		changed[bufnr] = true
	end

	for _, comment in ipairs(state.comments) do
		if comment.bufnr and changed[comment.bufnr] and vim.api.nvim_buf_is_valid(comment.bufnr) then
			markers.refresh(comment, state.namespace, marker_options(comment))
		end
	end
end

local function add_comment(review_location, comment_text)
	local id = next_comment_id()
	local comment = {
		id = id,
		bufnr = review_location.bufnr,
		root = review_location.root,
		file = review_location.file,
		line = review_location.line,
		start_line = review_location.start_line or review_location.line,
		end_line = review_location.end_line,
		change_type = review_location.change_type or " ",
		scope = review_location.scope or "line",
		side = review_location.side,
		base = review_location.base,
		target = review_location.target,
		fingerprint = review_location.fingerprint,
		context_before = review_location.context_before,
		context_after = review_location.context_after,
		comment = comment_text,
	}

	restore_extmark(comment)

	table.insert(state.comments, comment)
	state.root = state.root or review_location.root
	save_session()
	view.refresh_panel()
	view.refresh_comments()

	return comment
end

local function reset_state()
	local root = state.root

	view.close()

	for bufnr in pairs(state.buffers) do
		if vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_clear_namespace(bufnr, state.namespace, 0, -1)
			vim.api.nvim_buf_clear_namespace(bufnr, state.anchor_namespace, 0, -1)
			markers.clear(bufnr)
		end
	end

	state.active = false
	state.comments = {}
	state.buffers = {}
	state.next_id = 1
	state.current_comment_id = nil
	state.root = nil
	state.review = nil

	session.delete(root)
end

--- Path of the working file that an old version is compared with, or nil
--- when the file was deleted.
local function counterpart_path(blob)
	local review = state.review
	if review and review.root == blob.root and review.base == blob.sha then
		local file = review_model.find_by_old_path(review, blob.path)
		if file then
			return review_model.new_path(file)
		end
	end
	return blob.path
end

--- Capture a comment made in the old version of a file. Removed or changed
--- lines stay on the old side. Unchanged lines still exist in the working
--- file, so the comment moves there and can follow later edits.
local function capture_old_side(blob, start_line, end_line)
	local captured = location.capture(config.context_lines, start_line, end_line, {
		root = blob.root,
		file = blob.path,
	})
	local first_line = captured.start_line
	local last_line = captured.end_line or first_line

	local new_path = counterpart_path(blob)
	local new_bufnr = new_path and session.buffer_for_file(blob.root, new_path) or nil
	local old_lines = vim.api.nvim_buf_get_lines(captured.bufnr, 0, -1, false)
	local new_lines = new_bufnr and vim.api.nvim_buf_get_lines(new_bufnr, 0, -1, false) or {}
	local kind, new_first, new_last =
		hunks.classify_old_range(hunks.compute(old_lines, new_lines), first_line, last_line)

	if kind == "context" and new_bufnr then
		local mapped = location.capture(config.context_lines, new_first, new_last, {
			bufnr = new_bufnr,
			root = blob.root,
			file = new_path,
		})
		mapped.change_type = " "
		return mapped
	end

	captured.side = "old"
	captured.base = blob.sha
	captured.change_type = "-"
	return captured
end

--- Tell whether a comment in the working file is on added or changed lines of
--- the active diff review.
local function new_side_change_type(captured)
	local review = state.review
	if not review or captured.root ~= review.root then
		return " "
	end

	local file = review_model.find(review, captured.file)
	if not file or file.status == "D" then
		return " "
	end
	if file.status == "A" then
		return "+"
	end

	local old_lines = git.show(review.root, review.base, review_model.old_path(file))
	if not old_lines then
		return " "
	end

	local new_lines = vim.api.nvim_buf_get_lines(captured.bufnr, 0, -1, false)
	local first_line = captured.start_line
	local last_line = captured.end_line or first_line
	return hunks.new_range_is_added(hunks.compute(old_lines, new_lines), first_line, last_line) and "+" or " "
end

--- Capture a comment made in the unified layout. The buffer there only
--- shows the diff, so the comment is stored against the old version or the
--- working file, depending on the selected lines.
local function capture_unified(bufnr, info, start_line, end_line)
	local review = state.review
	local file = review and review.root == info.root and review_model.find(review, info.path)
	if not file then
		return nil
	end

	local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
	local first_line = start_line or cursor_line
	local last_line = end_line or first_line
	if first_line > last_line then
		first_line, last_line = last_line, first_line
	end

	local selection = unified.selection(bufnr, first_line, last_line)
	if not selection then
		return nil
	end

	local captured
	if selection.side == "old" then
		local old_path = review_model.old_path(file)
		local old_bufnr = blobs.buffer(review.root, review.base, old_path)
		if not old_bufnr then
			return nil
		end
		captured = location.capture(config.context_lines, selection.first_line, selection.last_line, {
			bufnr = old_bufnr,
			root = review.root,
			file = old_path,
		})
		captured.side = "old"
		captured.base = review.base
	else
		local new_path = review_model.new_path(file)
		local new_bufnr = session.buffer_for_file(review.root, new_path)
		if not new_bufnr then
			return nil
		end
		captured = location.capture(config.context_lines, selection.first_line, selection.last_line, {
			bufnr = new_bufnr,
			root = review.root,
			file = new_path,
		})
	end

	captured.change_type = selection.change_type
	captured.source_range = { first_line, last_line }
	return captured
end

local function capture_location(start_line, end_line)
	local bufnr = vim.api.nvim_get_current_buf()
	local unified_info = unified.info(bufnr)
	if unified_info then
		return capture_unified(bufnr, unified_info, start_line, end_line)
	end

	local blob = blobs.info(bufnr)
	if blob then
		return capture_old_side(blob, start_line, end_line)
	end

	local captured = location.capture(config.context_lines, start_line, end_line)
	captured.change_type = new_side_change_type(captured)
	return captured
end

local review_handlers

-- With nothing to show against HEAD, the usual intent is to review the branch,
-- so point at the default branch when the current one has commits of its own.
local function no_changes_message(root, review)
	if review.base_ref ~= "HEAD" then
		return string.format("Postilla: no changes against %s (%s)", review.base_ref, review.base:sub(1, 7))
	end

	local branch = git.default_branch(root) or (git.resolve(root, "main") and "main")
	local head = git.resolve(root, "HEAD")
	if branch and head and git.merge_base(root, branch, "HEAD") ~= head then
		return string.format("Postilla: no uncommitted changes. To review this branch, run :PostillaDiff %s", branch)
	end
	return "Postilla: no uncommitted changes"
end

--- Reload the changed files of a review, grouped as configured.
local function load_review_files(review)
	review.group_files = config.diff.group_files ~= false
	return review_model.refresh(review)
end

local function open_review_file(file, options)
	if not state.review then
		return false
	end

	-- Showing a file from a collapsed group opens the group.
	if file.group then
		state.review.collapsed[file.group] = nil
	end

	view.open(state.review, review_handlers, {
		panel_width = config.diff.panel_width,
		panel_keys = config.diff.panel_keys,
		panel_hidden = state.review.panel_hidden,
		layout = state.review.layout or config.diff.layout,
		fold_unchanged = config.diff.fold_unchanged,
		marker = config.marker,
	})
	local shown = view.show_file(file, options)
	save_session()
	return shown
end

local function refresh_review()
	local review = state.review
	if not review then
		return nil
	end

	local files, err = load_review_files(review)
	if not files then
		vim.notify(string.format("Could not read the changed files: %s", err), vim.log.levels.ERROR)
		return nil
	end

	view.refresh_panel()
	return files
end

local function set_reviewed(file, reviewed)
	review_model.set_reviewed(state.review, file, reviewed)
	save_session()
	view.refresh_panel()
end

review_handlers = {
	open_file = function(file)
		open_review_file(file)
	end,
	toggle_reviewed = function(file)
		if state.review then
			set_reviewed(file, not file.reviewed)
		end
	end,
	refresh = function()
		refresh_review()
		view.redraw()
	end,
	toggle_group = function(group)
		if state.review then
			state.review.collapsed[group] = not state.review.collapsed[group] or nil
			save_session()
			view.refresh_panel()
		end
	end,
	toggle_hide_reviewed = function()
		if state.review then
			state.review.hide_reviewed = not state.review.hide_reviewed
			save_session()
			view.refresh_panel()
		end
	end,
	close = function()
		view.close()
	end,
	comment_count = function(file)
		return review_model.comment_count(file, state.comments)
	end,
	stale_count = function(file)
		local count = 0
		for _, comment in ipairs(review_model.file_comments(file, state.comments)) do
			if comment.stale then
				count = count + 1
			end
		end
		return count
	end,
	file_comments = function(file)
		return review_model.file_comments(file, state.comments)
	end,
	buffers_changed = refresh_buffer_markers,
}

function M.setup(opts)
	opts = opts or {}
	config = vim.tbl_deep_extend("force", config, opts)
	-- A preset name or a table of symbols replaces the previous choice whole.
	if opts.icons ~= nil then
		config.icons = opts.icons
	end
	-- The same goes for the keys of each panel action.
	for action, keys in pairs(opts.diff and opts.diff.panel_keys or {}) do
		config.diff.panel_keys[action] = keys
	end
	storage.setup({ state_dir = config.state_dir })
	icons.setup(config.icons)

	-- Comment boxes span the window, so draw them again when it is resized.
	vim.api.nvim_create_autocmd("WinResized", {
		group = vim.api.nvim_create_augroup("postilla-markers", { clear = true }),
		callback = function()
			if not state.active or config.marker.style ~= "virtual_line" then
				return
			end
			local bufnrs = {}
			for _, winid in ipairs(vim.v.event.windows or {}) do
				if vim.api.nvim_win_is_valid(winid) then
					table.insert(bufnrs, vim.api.nvim_win_get_buf(winid))
				end
			end
			refresh_buffer_markers(bufnrs)
		end,
	})

	if config.keymap then
		vim.keymap.set("n", config.keymap, M.comment, { desc = "Add Postilla comment" })
		vim.keymap.set("x", config.keymap, function()
			local anchor_line = vim.fn.line("v")
			local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
			M.comment(anchor_line, cursor_line)
		end, { desc = "Add Postilla range comment" })
	end
	if config.next_keymap then
		vim.keymap.set("n", config.next_keymap, M.next, { desc = "Next Postilla comment" })
	end
	if config.previous_keymap then
		vim.keymap.set("n", config.previous_keymap, M.previous, { desc = "Previous Postilla comment" })
	end
	if config.diff_keymap then
		vim.keymap.set("n", config.diff_keymap, function()
			M.diff()
		end, { desc = "Open Postilla diff review" })
	end
	if config.next_file_keymap then
		vim.keymap.set("n", config.next_file_keymap, M.next_file, { desc = "Next Postilla review file" })
	end
	if config.previous_file_keymap then
		vim.keymap.set("n", config.previous_file_keymap, M.previous_file, { desc = "Previous Postilla review file" })
	end
	if config.reviewed_keymap then
		vim.keymap.set("n", config.reviewed_keymap, M.toggle_reviewed, { desc = "Toggle Postilla file reviewed" })
	end
	if config.panel_keymap then
		vim.keymap.set("n", config.panel_keymap, M.toggle_panel, { desc = "Toggle Postilla files panel" })
	end
	if config.layout_keymap then
		vim.keymap.set("n", config.layout_keymap, function()
			M.layout()
		end, { desc = "Switch Postilla diff layout" })
	end
end

--- Start or restore a review session. options.quiet skips the messages, for
--- sessions that start on their own, for example with the first comment.
function M.start(options)
	local quiet = options and options.quiet
	if state.active then
		if not quiet then
			vim.notify("Postilla session already active", vim.log.levels.INFO)
		end
		return
	end

	state.active = true
	local root = location.project_root_for_current_buffer()

	if session.load(root, state, restore_extmark) then
		if quiet then
			return
		end
		vim.notify(
			string.format(
				"Restored Postilla session with %d comment(s)%s",
				#state.comments,
				state.review and string.format(" and a diff review against %s", state.review.base_ref) or ""
			),
			vim.log.levels.INFO
		)
		return
	end

	state.root = root
	if not quiet then
		vim.notify("Postilla session started", vim.log.levels.INFO)
	end
end

function M.comment(start_line, end_line)
	if not state.active then
		M.start({ quiet = true })
	end

	local review_location = capture_location(start_line, end_line)
	if not review_location then
		vim.notify("There is no line to comment on here", vim.log.levels.WARN)
		return
	end
	local window_options = vim.tbl_deep_extend("force", config.comment_window, {
		comment_count = #state.comments,
		source_range = review_location.source_range,
	})
	ui.open_comment_window(review_location, function(comment)
		local stored = add_comment(review_location, comment)
		vim.notify(
			string.format("Stored review comment %s for %s:%s", stored.id, stored.file, line_label(stored)),
			vim.log.levels.INFO
		)
	end, nil, window_options)
end

--- Open the diff review: every file changed against a base revision, with
--- the old version and the working file side by side.
--- options.resume shows the file the review was on last, instead of the file
--- in the current window.
---
--- Messages are kept to one line, so they never need "Press ENTER".
function M.diff(base_ref, options)
	local origin_path = vim.api.nvim_buf_get_name(0)
	local origin_line = vim.api.nvim_win_get_cursor(0)[1]
	local reopening = state.review ~= nil and view.is_open()
	local resume = options and options.resume

	if not state.active then
		M.start({ quiet = true })
	end

	local root = state.root or location.project_root_for_current_buffer()
	if not git.is_repository(root) then
		vim.notify("PostillaDiff needs a Git repository", vim.log.levels.ERROR)
		return false
	end

	local review = state.review
	local requested = base_ref or (review and review.base_ref) or config.diff.base
	-- A saved review is reused only while its starting commit is still in the
	-- history of the checkout. After a branch switch or a rebase it would
	-- compare two branches, so start again from the same revision name.
	local moved = review ~= nil and not git.is_ancestor(root, review.base, "HEAD")
	local changed_base = review ~= nil and base_ref ~= nil and base_ref ~= review.base_ref
	-- A review against another revision follows the fork point, as a pull request does.
	-- After a rebase onto a newer main the old fork point is still in the history, but the
	-- branch no longer starts there. A review of HEAD keeps the commit it started on.
	local forked = false
	if review and not moved and not changed_base and requested ~= "HEAD" and not requested:match("^HEAD[~^]") then
		local current = review_model.new(root, requested)
		forked = current ~= nil and current.base ~= review.base
	end
	if not review or moved or changed_base or forked then
		local created, resolve_error = review_model.new(root, requested)
		if not created then
			vim.notify(string.format("Could not resolve %s: %s", requested, resolve_error), vim.log.levels.ERROR)
			return false
		end
		if review then
			-- Keep how the review is shown; the reviewed marks belong to the old base.
			created.layout = review.layout
			created.panel_hidden = review.panel_hidden
			created.hide_reviewed = review.hide_reviewed
			created.collapsed = review.collapsed
		end
		review = created
	end

	local files, list_error = load_review_files(review)
	if not files then
		vim.notify(string.format("Could not read the changed files: %s", list_error), vim.log.levels.ERROR)
		return false
	end
	if #files == 0 then
		if moved then
			-- The saved review belongs to another branch, and there is nothing to
			-- show here, so forget it instead of checking again every time.
			state.review = nil
			if #state.comments == 0 then
				session.delete(root)
			else
				save_session()
			end
		end
		view.refresh_panel()
		vim.notify(no_changes_message(root, review), vim.log.levels.INFO)
		return false
	end

	if moved and not changed_base then
		vim.notify(
			string.format(
				"Postilla: %s is not on this branch any more, comparing against %s (%s) instead",
				state.review.base:sub(1, 7),
				review.base_ref,
				review.base:sub(1, 7)
			),
			vim.log.levels.INFO
		)
	end
	if forked then
		vim.notify(
			string.format(
				"Postilla: HEAD now forks from %s at %s, comparing against it instead of %s",
				review.base_ref,
				review.base:sub(1, 7),
				state.review.base:sub(1, 7)
			),
			vim.log.levels.INFO
		)
	end

	state.review = review
	state.root = root

	-- From a working file in the review, show its diff. When the review is
	-- already open, for example after gf, show it at the line the cursor is on;
	-- this also redraws edits made meanwhile. A new review starts at the first
	-- change.
	local relative_path = origin_path ~= "" and paths.relative_path(root, origin_path) or nil
	local origin_file = not resume and relative_path and review_model.find(review, relative_path)
	if origin_file and review_model.new_path(origin_file) then
		return open_review_file(origin_file, reopening and { focus = "new", line = origin_line } or nil)
	end

	-- From anywhere else, go back to the open review as it was left.
	if reopening and state.review == review and view.current_file() then
		view.focus()
		return true
	end

	local file = (review.current and review_model.find(review, review.current))
		or review_model.next_unreviewed(review)
		or files[1]

	return open_review_file(file)
end

-- A buffer that a session restore created from the name of one of Postilla's
-- buffers. Sessions keep names, not content, so it is empty.
local function is_session_stub(bufnr)
	return vim.startswith(vim.api.nvim_buf_get_name(bufnr), "postilla://") and not vim.b[bufnr].postilla_buffer
end

local function is_empty_unnamed(bufnr)
	return vim.api.nvim_buf_get_name(bufnr) == ""
		and not vim.bo[bufnr].modified
		and vim.api.nvim_buf_line_count(bufnr) == 1
		and vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] == ""
end

--- Clean up after a session restore, for example by :restart or :source of a
--- :mksession file. The diff review tab comes back as empty windows, so close
--- it and open the review again from Postilla's own saved state.
function M.restore_after_session()
	local current_tab = vim.api.nvim_get_current_tabpage()
	local stale_tabs = {}
	local stale_buffers = {}
	local review_was_current = false

	for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
		local windows = vim.api.nvim_tabpage_list_wins(tab)
		local stale = false
		for _, winid in ipairs(windows) do
			stale = stale or is_session_stub(vim.api.nvim_win_get_buf(winid))
		end
		if stale then
			table.insert(stale_tabs, tab)
			review_was_current = review_was_current or tab == current_tab
			for _, winid in ipairs(windows) do
				stale_buffers[vim.api.nvim_win_get_buf(winid)] = true
			end
		end
	end

	if #stale_tabs == 0 then
		return false
	end

	if #stale_tabs == #vim.api.nvim_list_tabpages() then
		vim.cmd.tabnew()
	end
	for _, tab in ipairs(stale_tabs) do
		if vim.api.nvim_tabpage_is_valid(tab) then
			pcall(vim.cmd.tabclose, { args = { vim.api.nvim_tabpage_get_number(tab) }, bang = true })
		end
	end

	-- Remove the empty buffers the session made for the review windows. Real
	-- files that were open in the review stay.
	for bufnr in pairs(stale_buffers) do
		if
			vim.api.nvim_buf_is_valid(bufnr)
			and #vim.fn.win_findbuf(bufnr) == 0
			and (is_session_stub(bufnr) or is_empty_unnamed(bufnr))
		then
			pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
		end
	end

	local root = state.root or location.project_root_for_current_buffer()
	if vim.fn.filereadable(session.path(root)) ~= 1 or not M.diff(nil, { resume = true }) then
		return true
	end
	if not review_was_current then
		view.focus_origin()
	end
	return true
end

function M.diff_close()
	if not view.is_open() then
		vim.notify("No Postilla diff review open", vim.log.levels.INFO)
		return
	end
	view.close()
end

--- Show or hide the files panel of the diff review. The choice is kept for
--- the rest of the review.
function M.toggle_panel()
	if not view.is_open() then
		vim.notify("No Postilla diff review open", vim.log.levels.INFO)
		return
	end

	state.review.panel_hidden = not view.toggle_panel()
	save_session()
end

--- Choose the "split" or "unified" layout of the diff review. Without an
--- argument, switch to the other one. The choice is kept for the rest of the
--- review.
function M.layout(name)
	local review = state.review
	if not review then
		vim.notify("No Postilla diff review. Run :PostillaDiff first", vim.log.levels.INFO)
		return
	end

	local current = view.layout() or review.layout or config.diff.layout
	name = name or (current == "unified" and "split" or "unified")
	if name ~= "split" and name ~= "unified" then
		vim.notify('PostillaLayout accepts "split" or "unified"', vim.log.levels.WARN)
		return
	end

	review.layout = name
	save_session()
	view.set_layout(name)
end

--- Revisions offered as completion for :PostillaDiff.
function M.diff_refs()
	return git.refs(state.root or location.project_root_for_current_buffer())
end

local function step_file(direction)
	if not state.review or not refresh_review() then
		vim.notify("No Postilla diff review. Run :PostillaDiff first", vim.log.levels.INFO)
		return
	end

	local file = review_model.neighbour(state.review, direction)
	if not file then
		vim.notify("No changed files", vim.log.levels.INFO)
		return
	end
	open_review_file(file)
end

function M.next_file()
	step_file(1)
end

function M.previous_file()
	step_file(-1)
end

--- Toggle the reviewed flag of the file shown in the diff. Marking a file as
--- reviewed moves on to the next file that is not reviewed yet.
function M.toggle_reviewed()
	local review = state.review
	local file = review and review.current and review_model.find(review, review.current)
	if not file then
		vim.notify("No Postilla diff review. Run :PostillaDiff first", vim.log.levels.INFO)
		return
	end

	local reviewed = not file.reviewed
	set_reviewed(file, reviewed)

	if reviewed and view.in_review_tab() then
		local next_file = review_model.next_unreviewed(review)
		if next_file then
			open_review_file(next_file)
		else
			vim.notify("No more files to review", vim.log.levels.INFO)
		end
	end
end

local function stale_comment_ids()
	sync_comments()
	local ids = {}
	for _, comment in ipairs(state.comments) do
		if comment.stale then
			table.insert(ids, comment.id)
		end
	end
	return ids
end

local function review_output()
	local stale_ids = stale_comment_ids()
	if #stale_ids > 0 then
		vim.notify(
			string.format(
				"Cannot export stale Postilla comments: %s. Delete and recreate them.",
				table.concat(stale_ids, ", ")
			),
			vim.log.levels.ERROR
		)
		return nil
	end
	return revdiff.build(state.comments)
end

local function export_review(clear_session)
	if not state.active then
		vim.notify("No active Postilla session", vim.log.levels.INFO)
		return false
	end

	if #state.comments == 0 then
		if clear_session then
			reset_state()
		end
		vim.notify("No Postilla comments to export", vim.log.levels.INFO)
		return false
	end

	local output = review_output()
	if not output then
		return false
	end
	local saved_path, save_error = revdiff.save(output, state.comments[1].root)
	if not saved_path then
		vim.notify(string.format("Could not save Postilla output: %s", save_error), vim.log.levels.ERROR)
		return false
	end
	local comment_count = #state.comments

	vim.fn.setreg("+", output)
	if clear_session then
		reset_state()
	else
		save_session()
	end

	vim.notify(
		string.format(
			"Copied %d review comment(s), saved %s%s",
			comment_count,
			saved_path,
			clear_session and ", and finished the session" or ""
		),
		vim.log.levels.INFO
	)
	return true
end

function M.export()
	return export_review(false)
end

function M.done()
	return export_review(true)
end

function M.status()
	sync_comments()
	local session_status = state.active and "active" or "inactive"
	local message = string.format("Postilla session: %s\nComments: %d", session_status, #state.comments)
	local stale_count = 0
	for _, comment in ipairs(state.comments) do
		if comment.stale then
			stale_count = stale_count + 1
		end
	end
	if stale_count > 0 then
		message = message .. string.format("\nStale: %d", stale_count)
	end
	if state.review then
		message = message
			.. string.format(
				"\nDiff review: %s (%s), %d/%d files reviewed",
				state.review.base_ref,
				state.review.base:sub(1, 7),
				review_model.reviewed_count(state.review),
				#state.review.files
			)
	end
	message = message .. string.format("\nState: %s", state.root and session.path(state.root) or storage.root())
	local latest = state.comments[#state.comments]

	if latest then
		message = message .. string.format("\nLatest: %s at %s:%s", latest.id, latest.file, line_label(latest))
	end

	vim.notify(message, vim.log.levels.INFO)
end

function M.list()
	if #state.comments == 0 then
		vim.notify("No Postilla comments", vim.log.levels.INFO)
		return
	end

	sync_comments()
	local items = {}

	for _, comment in ipairs(state.comments) do
		local first_line = vim.split(comment.comment, "\n", { plain = true })[1] or ""
		local range = comment.end_line and string.format(" [%s]", line_label(comment)) or ""
		local stale = comment.stale and " [stale]" or ""

		table.insert(items, {
			bufnr = comment.bufnr,
			lnum = comment.start_line or comment.line,
			col = 1,
			text = string.format("%s%s%s: %s", comment.id, range, stale, first_line),
		})
	end

	vim.fn.setqflist({}, " ", {
		title = "Postilla Comments",
		items = items,
	})
	vim.cmd.copen()
end

--- Find the diff review entry a comment belongs to.
local function review_file_for(comment)
	local review = state.review
	if not review or comment.root ~= review.root then
		return nil
	end
	if comment.side == "old" then
		return review_model.find_by_old_path(review, comment.file)
	end
	return review_model.find(review, comment.file)
end

local function jump_to_comment(comment)
	if not attach_comment_buffer(comment) then
		vim.notify(string.format("Could not open %s for comment %s", comment.file, comment.id), vim.log.levels.WARN)
		return false
	end

	local line = comment.start_line or comment.line
	local on_old_side = comment.side == "old"
	local file = review_file_for(comment)
	local in_review_tab = view.in_review_tab()

	if file and (in_review_tab or on_old_side) then
		-- Show the comment inside the diff, with its own old version on the
		-- left when it was written against another base.
		open_review_file(file, {
			focus = on_old_side and "old" or "new",
			line = line,
			old_buf = on_old_side and comment.bufnr or nil,
		})
	else
		if in_review_tab then
			view.focus_origin()
		end
		vim.api.nvim_set_current_buf(comment.bufnr)
		vim.api.nvim_win_set_cursor(0, { line, 0 })
		vim.cmd("normal! zz")
	end

	state.current_comment_id = comment.id
	return true
end

function M.preview()
	if #state.comments == 0 then
		vim.notify("No Postilla comments to preview", vim.log.levels.INFO)
		return
	end

	local output = review_output()
	if not output then
		return
	end
	local _, line_map = revdiff.build_index(state.comments)
	ui.open_preview(output, line_map, function()
		vim.fn.setreg("+", output)
		vim.notify(string.format("Copied %d Postilla comment(s)", #state.comments), vim.log.levels.INFO)
	end, jump_to_comment)
end

local function navigate(direction)
	if #state.comments == 0 then
		vim.notify("No Postilla comments", vim.log.levels.INFO)
		return
	end

	sync_comments()
	local bufnr = vim.api.nvim_get_current_buf()
	local line = vim.api.nvim_win_get_cursor(0)[1]
	local blob = blobs.info(bufnr)
	local file = blob and blob.path
		or paths.relative_path(state.root or vim.fn.getcwd(), vim.api.nvim_buf_get_name(bufnr))

	-- In the unified layout, search from the line of the old version or the
	-- working file that the cursor line shows.
	local unified_info = unified.info(bufnr)
	local review_file = unified_info and state.review and review_model.find(state.review, unified_info.path)
	local position = review_file and unified.position(bufnr, line)
	if position then
		line = position.line
		if position.side == "old" then
			file = review_model.old_path(review_file)
			bufnr = blobs.buffer(state.review.root, state.review.base, file)
		else
			file = review_model.new_path(review_file)
			bufnr = session.buffer_for_file(state.review.root, file)
		end
	end
	local comment = navigation.pick(state.comments, {
		id = state.current_comment_id,
		bufnr = bufnr,
		file = file,
		line = line,
	}, direction)

	if not comment then
		return
	end

	if not jump_to_comment(comment) then
		return
	end
	vim.notify(string.format("%s at %s:%s", comment.id, comment.file, line_label(comment)), vim.log.levels.INFO)
end

function M.next()
	navigate(1)
end

function M.previous()
	navigate(-1)
end

function M.delete(id)
	id = vim.trim(id or "")

	if id == "" then
		vim.notify("PostillaDelete requires a comment id, for example R1", vim.log.levels.WARN)
		return
	end

	for index, comment in ipairs(state.comments) do
		if comment.id == id then
			markers.delete(comment, state.namespace)
			anchors.delete(comment, state.anchor_namespace)

			table.remove(state.comments, index)
			if #state.comments == 0 and not state.review then
				session.delete(state.root)
			else
				save_session()
			end
			view.refresh_panel()
			view.refresh_comments()
			vim.notify(string.format("Deleted Postilla comment %s", id), vim.log.levels.INFO)
			return
		end
	end

	vim.notify(string.format("Postilla comment %s not found", id), vim.log.levels.WARN)
end

function M.edit(id)
	id = vim.trim(id or "")

	if id == "" then
		vim.notify("PostillaEdit requires a comment id, for example R1", vim.log.levels.WARN)
		return
	end

	for _, comment in ipairs(state.comments) do
		if comment.id == id then
			anchors.sync(comment, state.anchor_namespace)
			local window_options = vim.tbl_deep_extend("force", config.comment_window, {
				comment_count = #state.comments,
			})
			ui.open_comment_window(comment, function(updated_comment)
				comment.comment = updated_comment
				markers.refresh(comment, state.namespace, marker_options(comment))
				save_session()
				view.refresh_comments()
				vim.notify(string.format("Updated Postilla comment %s", id), vim.log.levels.INFO)
			end, comment.comment, window_options)
			return
		end
	end

	vim.notify(string.format("Postilla comment %s not found", id), vim.log.levels.WARN)
end

function M.abort()
	if not state.active then
		vim.notify("No active Postilla session", vim.log.levels.INFO)
		return
	end

	reset_state()
	vim.notify("Postilla session aborted", vim.log.levels.INFO)
end

return M
