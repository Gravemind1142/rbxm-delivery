--!strict
-- lute tests [--case <name>] [--suite <name>] [--verbose]: run rbxm-publish's tests (needs rojo
-- on PATH). rbxm-pull's tests run in the engine (Studio or Open Cloud); see `lute pull-tests`.
local task = require("./_lib/task")

local args = task.parse("Run rbxm-publish's tests with `lute test` (needs rojo on PATH).", function(parser)
	parser:add("case", "option", { aliases = { "c" }, help = "Run only the test cases with this exact name" })
	parser:add("suite", "option", { aliases = { "s" }, help = "Run only the test suite with this exact name" })
	parser:add("verbose", "flag", { aliases = { "v" }, help = "Print each test's name before running it" })
end, ...)

local command = { task.lute, "test" }
for _, option in { "case", "suite" } do
	local value = args:get(option)
	if value then
		table.insert(command, `--{option}`)
		table.insert(command, value)
	end
end
if args:has("verbose") then
	table.insert(command, "--verbose")
end
table.insert(command, "publish/tests")
task.must(command)
