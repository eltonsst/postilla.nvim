local git = require("postilla.git")

local M = {}

--- Groups in the order they are reviewed: the core change first, files that
--- rarely need a close look last.
M.ORDER = { "implementation", "tests", "documentation", "generated" }

M.LABELS = {
	implementation = "Implementation",
	tests = "Tests",
	documentation = "Documentation",
	generated = "Generated",
}

-- Git attributes that set a file's group, most specific first. The review-*
-- names follow Linear's convention and the linguist-* names GitHub's.
local ATTRIBUTES = {
	{ "review-generated", "generated" },
	{ "linguist-generated", "generated" },
	{ "review-test", "tests" },
	{ "review-documentation", "documentation" },
	{ "linguist-documentation", "documentation" },
	{ "review-implementation", "implementation" },
}

local GENERATED_NAMES = {
	["package-lock.json"] = true,
	["npm-shrinkwrap.json"] = true,
	["yarn.lock"] = true,
	["pnpm-lock.yaml"] = true,
	["bun.lockb"] = true,
	["go.sum"] = true,
	["cargo.lock"] = true,
	["poetry.lock"] = true,
	["uv.lock"] = true,
	["gemfile.lock"] = true,
	["composer.lock"] = true,
	["flake.lock"] = true,
	["lazy-lock.json"] = true,
}
local GENERATED_PATTERNS = {
	"%.pb%.go$",
	"%.pb%.gw%.go$",
	"_gen%.go$",
	"%.gen%.go$",
	"_generated%.go$",
	"^zz_generated",
	"_pb2%.py$",
	"_pb2_grpc%.py$",
	"%.g%.dart$",
	"%.min%.js$",
	"%.min%.css$",
}
local GENERATED_DIRECTORIES = {
	vendor = true,
	node_modules = true,
	dist = true,
	generated = true,
	__generated__ = true,
}

-- Matched against the file name with its original case.
local TEST_PATTERNS = {
	"_test%.go$",
	"_test%.py$",
	"^test_.*%.py$",
	"%.test%.[cm]?[jt]sx?$",
	"%.spec%.[cm]?[jt]sx?$",
	"_spec%.rb$",
	"_test%.rb$",
	"_spec%.lua$",
	"_test%.lua$",
	"_test%.rs$",
	"_test%.exs$",
	"Tests?%.java$",
	"Tests?%.kt$",
	"Test%.scala$",
	"Spec%.scala$",
	"Suite%.scala$",
}
local TEST_DIRECTORIES = {
	test = true,
	tests = true,
	__tests__ = true,
	spec = true,
	specs = true,
	e2e = true,
	testdata = true,
	fixtures = true,
}

local DOCUMENTATION_EXTENSIONS = {
	md = true,
	mdx = true,
	markdown = true,
	rst = true,
	adoc = true,
}
local DOCUMENTATION_NAMES = {
	"^readme",
	"^changelog",
	"^license",
	"^licence",
	"^contributing",
	"^code_of_conduct",
	"^authors$",
	"^notice$",
}
local DOCUMENTATION_DIRECTORIES = {
	doc = true,
	docs = true,
	documentation = true,
}

local function matches_any(text, patterns)
	for _, pattern in ipairs(patterns) do
		if text:find(pattern) then
			return true
		end
	end
	return false
end

local function in_directory(directories, names)
	for _, directory in ipairs(directories) do
		if names[directory] then
			return true
		end
	end
	return false
end

--- Guess a file's group from its path alone.
function M.classify_path(path)
	local segments = vim.split(path, "/", { plain = true })
	local name = table.remove(segments)
	local lower_name = name:lower()
	local directories = vim.tbl_map(string.lower, segments)
	local extension = lower_name:match("%.([^.]+)$")

	if
		GENERATED_NAMES[lower_name]
		or matches_any(lower_name, GENERATED_PATTERNS)
		or in_directory(directories, GENERATED_DIRECTORIES)
	then
		return "generated"
	end
	if matches_any(name, TEST_PATTERNS) or in_directory(directories, TEST_DIRECTORIES) then
		return "tests"
	end
	if
		(extension and DOCUMENTATION_EXTENSIONS[extension])
		or matches_any(lower_name, DOCUMENTATION_NAMES)
		or in_directory(directories, DOCUMENTATION_DIRECTORIES)
	then
		return "documentation"
	end

	return "implementation"
end

--- Return the group that the file's git attributes ask for, or nil.
function M.from_attributes(attributes)
	for _, attribute in ipairs(ATTRIBUTES) do
		local value = attributes and attributes[attribute[1]]
		if value == "set" or value == "true" then
			return attribute[2]
		end
	end
	return nil
end

--- Tell whether the first lines of a file carry a "generated" notice, such
--- as Go's "Code generated ... DO NOT EDIT." header.
function M.has_generated_header(lines)
	for _, line in ipairs(lines) do
		if line:find("Code generated .* DO NOT EDIT") or line:find("@generated", 1, true) then
			return true
		end
	end
	return false
end

local function first_lines(path)
	local ok, lines = pcall(vim.fn.readfile, path, "", 5)
	return ok and lines or {}
end

--- Set the group of every file. Git attributes win over the path, and a
--- generated-code header moves an implementation file to the generated group.
function M.assign(root, files)
	local paths = {}
	local attribute_names = {}
	for _, file in ipairs(files) do
		table.insert(paths, file.path)
	end
	for _, attribute in ipairs(ATTRIBUTES) do
		table.insert(attribute_names, attribute[1])
	end
	local attributes = git.attributes(root, paths, attribute_names)

	for _, file in ipairs(files) do
		local group = M.from_attributes(attributes[file.path]) or M.classify_path(file.path)

		if group == "implementation" and file.status ~= "D" and not file.binary then
			if M.has_generated_header(first_lines(vim.fs.joinpath(root, file.path))) then
				group = "generated"
			end
		end

		file.group = group
	end
end

--- Sort files by group, then by path.
function M.sort(files)
	local rank = {}
	for index, group in ipairs(M.ORDER) do
		rank[group] = index
	end

	table.sort(files, function(left, right)
		local left_rank = rank[left.group] or 1
		local right_rank = rank[right.group] or 1
		if left_rank ~= right_rank then
			return left_rank < right_rank
		end
		return left.path < right.path
	end)
end

return M
