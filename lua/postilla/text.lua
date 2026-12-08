-- Text helpers that measure in screen cells, not bytes, so a multibyte
-- character is never cut in half and wide characters keep columns aligned.
local M = {}

--- Text for a winbar or statusline, with "%" doubled so it is not read as
--- an item.
function M.escape(value)
	return (tostring(value):gsub("%%", "%%%%"))
end

function M.width(text)
	return vim.fn.strdisplaywidth(text)
end

--- Add the ellipsis to text that was cut short. Trailing spaces and dots are
--- dropped first, so "validation." does not end up as "validation.…".
function M.with_ellipsis(text, ellipsis)
	return (text:gsub("[%s%.]+$", "")) .. ellipsis
end

--- Shorten text from the end to fit max_width cells, finishing it with the
--- ellipsis when something was cut.
function M.truncate(text, max_width, ellipsis)
	if M.width(text) <= max_width then
		return text
	end

	local ellipsis_width = M.width(ellipsis)
	if max_width <= ellipsis_width then
		return vim.fn.strcharpart(ellipsis, 0, math.max(max_width, 0))
	end

	local room = max_width - ellipsis_width
	local shortened = vim.fn.strcharpart(text, 0, room)
	while M.width(shortened) > room do
		shortened = vim.fn.strcharpart(shortened, 0, vim.fn.strchars(shortened) - 1)
	end
	return M.with_ellipsis(shortened, ellipsis)
end

--- Break text into lines of at most width cells, at spaces where it can.
--- A word longer than a whole line is split.
function M.wrap(text, width)
	width = math.max(width, 1)
	local lines = {}
	local current = ""

	local function flush()
		if current ~= "" then
			table.insert(lines, current)
			current = ""
		end
	end

	for word in text:gmatch("%S+") do
		while M.width(word) > width do
			flush()
			local piece = vim.fn.strcharpart(word, 0, width)
			while M.width(piece) > width and vim.fn.strchars(piece) > 1 do
				piece = vim.fn.strcharpart(piece, 0, vim.fn.strchars(piece) - 1)
			end
			table.insert(lines, piece)
			word = word:sub(#piece + 1)
		end

		if word ~= "" then
			local candidate = current == "" and word or (current .. " " .. word)
			if M.width(candidate) <= width then
				current = candidate
			else
				flush()
				current = word
			end
		end
	end
	flush()

	return lines
end

return M
