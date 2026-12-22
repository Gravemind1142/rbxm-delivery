-- Tests for rbxm-publish's command line, run as a process. Needs `rojo` on PATH; run from the
-- repository root.

local fs = require("@std/fs")
local pathlib = require("@std/path")
local process = require("@std/process")
local test = require("@std/test")

local version = require("../src/version")

local ROOT = "build/test-cli"
local LUTE = pathlib.format(process.execPath())
local COMMIT = string.rep("c", 40)
local MAIN = "refs/heads/main"
local DEV = "refs/heads/dev"

local function run(...: string)
	return process.run({ LUTE, "publish/src/main.luau", ... }, { stdio = "default" })
end

local function contains(haystack: string, needle: string): boolean
	return string.find(haystack, needle, 1, true) ~= nil
end

-- Builds a one-module project into `out` from `ref`, giving every build flag. The project isn't
-- fixtures/game because build.test.luau may be building that at the same time, and both would
-- write the same temporary project file.
local function buildProject(out: string, ref: string)
	fs.createDirectory(ROOT, { makeParents = true })
	fs.writeStringToFile(`{ROOT}/Shared.luau`, "return {}\n")
	fs.writeStringToFile(
		`{ROOT}/default.project.json`,
		'{ "name": "Cli", "tree": { "$className": "DataModel", "ReplicatedStorage": { "Shared": { "$path": "Shared.luau" } } } }'
	)
	fs.writeStringToFile(
		`{ROOT}/config.json`,
		'{ "project": "default.project.json", "containers": ["ReplicatedStorage/Shared"] }'
	)
	return run("build", "--config", `{ROOT}/config.json`, "--out", out, "--commit", COMMIT, "--ref", ref)
end

test.case("build takes its config, output folder, commit and ref from flags", function(check)
	local out = `{ROOT}/flags`
	local result = buildProject(out, DEV)
	check.eq(result.exitcode, 0)
	check.eq(contains(result.stdout, `built {COMMIT} ({DEV})`), true)
	check.eq(fs.exists(`{out}/managed.rbxm`), true)
	check.eq(fs.exists(`{out}/build.json`), true)
end)

test.case("every --allowed-ref counts, not just the last", function(check)
	local out = `{ROOT}/refs`
	check.eq(buildProject(out, MAIN).exitcode, 0)
	check.eq(run("verify", "--dir", out, "--allowed-ref", MAIN, "--allowed-ref", DEV).exitcode, 0)
	check.eq(run("verify", "--dir", out, "--allowed-ref", DEV, "--allowed-ref", MAIN).exitcode, 0)
	check.eq(run("verify", "--dir", out, "--allowed-ref", DEV).exitcode, 1)
end)

test.case("bad arguments print the problem and the usage, and exit 2", function(check)
	local cases: { { argv: { string }, problem: string } } = {
		{ argv = {}, problem = "missing command" },
		{ argv = { "deploy" }, problem = "deploy" },
		{ argv = { "build", "stray" }, problem = "stray" },
		{ argv = { "build", "--channel", "dev-latest" }, problem = "channel" },
		{ argv = { "build", "--out" }, problem = "out" },
		{ argv = { "build", "--out", "--ref", MAIN }, problem = "'--out' needs a value" },
		{ argv = { "build", "--ref", "--out" }, problem = "'--ref' needs a value" },
		{ argv = { "build", "--out", "a", "--out", "b" }, problem = "'--out' given more than once" },
	}
	for _, case in cases do
		local result = run(table.unpack(case.argv))
		local firstLine = string.match(result.stderr, "^[^\r\n]*") :: string
		check.eq(result.exitcode, 2)
		check.eq(string.sub(firstLine, 1, 7), "error: ")
		check.eq(contains(firstLine, case.problem), true)
		check.eq(contains(firstLine, ".luau:"), false)
		check.eq(contains(result.stderr, "rbxm-publish release [--dir build/]"), true)
		check.eq(result.stdout, "")
	end
end)

test.case("a missing required flag exits 1 with what to pass", function(check)
	local result = run("release", "--repo", "owner/name")
	check.eq(result.exitcode, 1)
	check.eq(contains(result.stderr, "--channel is required"), true)
end)

test.case("prints its version and help", function(check)
	for _, flag in { "--version", "-V" } do
		local result = run(flag)
		check.eq(result.exitcode, 0)
		check.eq(contains(result.stdout, `rbxm-publish {version}`), true)
		check.eq(contains(result.stdout, "Usage:"), false)
	end
	for _, flag in { "--help", "-h", "help" } do
		local result = run(flag)
		check.eq(result.exitcode, 0)
		check.eq(contains(result.stdout, "rbxm-publish release [--dir build/]"), true)
		check.eq(result.stderr, "")
	end
end)
