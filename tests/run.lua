-- Run every tests/*_spec.lua file. From the repository root:
--   nvim --headless --clean +'set rtp+=.' +'luafile tests/run.lua' +qa
-- With POSTILLA_TEST="<test name>" set, only that test runs.
local helpers = require("tests.helpers")

for _, path in ipairs(vim.fn.glob("tests/*_spec.lua", false, true)) do
	dofile(path)
end

helpers.run()
