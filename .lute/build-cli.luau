--!strict
-- lute build-cli [--out <path>]: compile rbxm-publish into a standalone executable
-- (default build/rbxm-publish, plus .exe on Windows).
local fs = require("@std/fs")
local pathlib = require("@std/path")
local task = require("./_lib/task")

local default = `build/rbxm-publish{task.exe}`
local args = task.parse("Compile rbxm-publish into a standalone executable.", function(parser)
	parser:add("out", "option", { default = default, help = `Where to write it (default {default})` })
end, ...)
local out = args:get("out") :: string

local dir = pathlib.dirname(pathlib.join(task.root, out))
if not fs.exists(dir) then
	fs.createDirectory(dir, { makeParents = true })
end
task.must({ task.lute, "compile", "publish/src/main.luau", "--output", out })
