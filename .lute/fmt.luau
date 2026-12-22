--!strict
-- lute fmt [--check]: format all Luau with StyLua (--check only reports).
local task = require("./_lib/task")

local args = task.parse("Format all Luau with StyLua.", function(parser)
	parser:add("check", "flag", { help = "Report unformatted files instead of formatting them" })
end, ...)

local command = { "stylua" }
if args:has("check") then
	table.insert(command, "--check")
end
for _, dir in { ".lute", "pkg.luau", "publish", "pull" } do
	table.insert(command, dir)
end
task.must(command)
