vim.api.nvim_create_user_command("PostillaStart", function()
	require("postilla").start()
end, {})

vim.api.nvim_create_user_command("PostillaComment", function(opts)
	if opts.range > 0 then
		require("postilla").comment(opts.line1, opts.line2)
	else
		require("postilla").comment()
	end
end, { range = true })

vim.api.nvim_create_user_command("PostillaCommentFile", function()
	require("postilla").comment_file()
end, {})

vim.api.nvim_create_user_command("PostillaDone", function()
	require("postilla").done()
end, {})

vim.api.nvim_create_user_command("PostillaExport", function()
	require("postilla").export()
end, {})

vim.api.nvim_create_user_command("PostillaPreview", function()
	require("postilla").preview()
end, {})

vim.api.nvim_create_user_command("PostillaAbort", function()
	require("postilla").abort()
end, {})

vim.api.nvim_create_user_command("PostillaStatus", function()
	require("postilla").status()
end, {})

vim.api.nvim_create_user_command("PostillaList", function()
	require("postilla").list()
end, {})

vim.api.nvim_create_user_command("PostillaNext", function()
	require("postilla").next()
end, {})

vim.api.nvim_create_user_command("PostillaPrev", function()
	require("postilla").previous()
end, {})

vim.api.nvim_create_user_command("PostillaDelete", function(opts)
	require("postilla").delete(opts.args)
end, {
	nargs = 1,
})

vim.api.nvim_create_user_command("PostillaEdit", function(opts)
	require("postilla").edit(opts.args)
end, {
	nargs = 1,
})

vim.api.nvim_create_user_command("PostillaDiff", function(opts)
	require("postilla").diff(opts.args ~= "" and opts.args or nil)
end, {
	nargs = "?",
	complete = function(arg_lead)
		return vim.tbl_filter(function(ref)
			return vim.startswith(ref, arg_lead)
		end, require("postilla").diff_refs())
	end,
})

vim.api.nvim_create_user_command("PostillaDiffClose", function()
	require("postilla").diff_close()
end, {})

vim.api.nvim_create_user_command("PostillaNextFile", function()
	require("postilla").next_file()
end, {})

vim.api.nvim_create_user_command("PostillaPrevFile", function()
	require("postilla").previous_file()
end, {})

vim.api.nvim_create_user_command("PostillaLayout", function(opts)
	require("postilla").layout(opts.args ~= "" and opts.args or nil)
end, {
	nargs = "?",
	complete = function(arg_lead)
		return vim.tbl_filter(function(layout)
			return vim.startswith(layout, arg_lead)
		end, { "split", "unified" })
	end,
})

vim.api.nvim_create_user_command("PostillaPanel", function()
	require("postilla").toggle_panel()
end, {})

vim.api.nvim_create_user_command("PostillaReviewed", function()
	require("postilla").toggle_reviewed()
end, {})

-- A session (:mksession, :restart) restores Postilla's diff windows as empty
-- buffers. Replace them with the review itself once the session is loaded.
-- Sessions fire SessionLoadPost once per buffer, so run only once.
local restore_pending = false
vim.api.nvim_create_autocmd("SessionLoadPost", {
	group = vim.api.nvim_create_augroup("postilla-session-restore", { clear = true }),
	desc = "Reopen the Postilla diff review after a session restore",
	callback = function()
		if restore_pending then
			return
		end
		restore_pending = true
		vim.schedule(function()
			restore_pending = false
			for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
				if vim.startswith(vim.api.nvim_buf_get_name(bufnr), "postilla://") then
					require("postilla").restore_after_session()
					return
				end
			end
		end)
	end,
})
