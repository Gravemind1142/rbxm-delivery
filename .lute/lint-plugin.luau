--!strict
-- lute lint-plugin: lint rbxm-pull and its tests with Selene (Roblox std).
local task = require("./_lib/task")

task.parse("Lint rbxm-pull and its tests with Selene.", nil, ...)

task.must({ "selene", "--config", "pull/selene.toml", "pull/src", "pull/tests" })
