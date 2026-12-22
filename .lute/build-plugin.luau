--!strict
-- lute build-plugin: build rbxm-pull to build/RbxmPull.rbxm.
local fs = require("@std/fs")
local pathlib = require("@std/path")
local task = require("./_lib/task")

local dir = pathlib.join(task.root, "build")
if not fs.exists(dir) then
	fs.createDirectory(dir, { makeParents = true })
end
-- The plugin compares BuiltAt (unix seconds) with when its Creator Store asset was last updated.
fs.writeStringToFile(
	pathlib.join(dir, "plugin.project.json"),
	`\{"name":"RbxmPull","tree":\{"$path":"../pull","$attributes":\{"BuiltAt":{os.time()}}}}`
)
task.must({ "rojo", "build", "build/plugin.project.json", "--output", "build/RbxmPull.rbxm" })
