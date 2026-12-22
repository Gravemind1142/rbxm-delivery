--!strict
-- rbxm-publish: builds managed containers with Rojo and publishes them to a release channel.
-- See docs/spec.md §5.

local io = require("@std/io")
local process = require("@std/process")

local cli = require("@batteries/cli")

local actions = require("./actions")
local build = require("./build")
local github = require("./github")
local release = require("./release")
local verify = require("./verify")
local version = require("./version")

local USAGE = [[
Usage:
  rbxm-publish build   [--config rbxm-publish.json] [--out build/] [--commit <sha>] [--ref <ref>]
  rbxm-publish release [--dir build/] [--repo owner/name] --channel dev-latest --allowed-ref refs/heads/main...
  rbxm-publish verify  [--dir build/] [--allowed-ref refs/heads/main...] [--format text|json]
  rbxm-publish --version

release needs GITHUB_TOKEN; --repo defaults to GITHUB_REPOSITORY.
verify checks a build without publishing it, and exits 1 with the reason if it's bad.
]]

-- Each command's flags, which all take a value.
local COMMANDS: { [string]: { string } } = {
	build = { "config", "out", "commit", "ref" },
	release = { "dir", "repo", "channel", "allowed-ref" },
	verify = { "dir", "allowed-ref", "format" },
}

local argv = { ... }
table.remove(argv, 1) -- script name

local parser = cli.parser()
parser:add("version", "flag", { aliases = { "V" } })
parser:add("help", "flag", { aliases = { "h" } })
parser:subcommand("help")
for name, flags in COMMANDS do
	local subparser = parser:subcommand(name)
	for _, flagName in flags do
		subparser:add(flagName, "option")
	end
end

local parsed, parseError = pcall(parser.parse, parser, argv)
local command, options = parser:selected()

if parser:has("version") then
	print(`rbxm-publish {version}`)
	process.exit(0)
	return
elseif parser:has("help") or command == "help" then
	print(`rbxm-publish {version}\n\n{USAGE}`)
	process.exit(0)
	return
end

-- Every value given for a flag, in order. cli keeps only the last, which would drop all but one
-- --allowed-ref.
local function flagValues(name: string): { string }
	local values = {}
	for i, word in argv do
		if word == `--{name}` then
			table.insert(values, argv[i + 1])
		end
	end
	return values
end

local function usageError(problem: string)
	io.ewrite(`error: {problem}\n\n{USAGE}`)
	process.exit(2)
end

if not parsed then
	-- cli raises its errors with assert, which prefixes the file and line.
	usageError((string.gsub(tostring(parseError), "^.-:%d+: ", "")))
	return
elseif command == nil or options == nil then
	usageError("missing command (expected one of: build, release, verify)")
	return
end

-- cli takes any word as a flag's value, even another flag, and passes along words it doesn't
-- expect.
for _, name in COMMANDS[command] do
	local values = flagValues(name)
	for _, value in values do
		if string.sub(value, 1, 2) == "--" then
			usageError(`flag '--{name}' needs a value`)
		end
	end
	if #values > 1 and name ~= "allowed-ref" then
		usageError(`flag '--{name}' given more than once`)
	end
end
local extra = options:forwarded() or {}
if #extra > 0 then
	usageError(`unexpected argument '{extra[1]}'`)
end

local ok, failure = pcall(function()
	if command == "build" then
		local m = build.run({
			configPath = options:get("config") or "rbxm-publish.json",
			outDir = options:get("out") or "build",
			commit = options:get("commit"),
			ref = options:get("ref"),
		})
		print(
			`built {m.commit} ({m.ref}): {#m.containers} containers, {m.artifact.size} bytes, sha256 {m.artifact.sha256}`
		)
		actions.output("commit", m.commit)
		actions.output("sha256", m.artifact.sha256)
	elseif command == "verify" then
		local format = options:get("format") or "text"
		if format ~= "text" and format ~= "json" then
			error(`--format must be 'text' or 'json', not '{format}'`, 0)
		end
		local m = verify.run({
			dir = options:get("dir") or "build",
			allowedRefs = flagValues("allowed-ref"),
		}).manifest
		if format == "json" then
			print(verify.summaryJson(m))
		else
			print(
				`ok: {m.commit} ({m.ref}): {#m.containers} containers, {m.artifact.size} bytes, sha256 {m.artifact.sha256}`
			)
		end
		actions.output("commit", m.commit)
		actions.output("ref", m.ref)
		actions.output("sha256", m.artifact.sha256)
	else
		local repo = options:get("repo") or process.env.GITHUB_REPOSITORY
		if repo == nil then
			error("--repo is required (or set GITHUB_REPOSITORY)", 0)
		end
		local channel = options:get("channel")
		if channel == nil then
			error("--channel is required, e.g. --channel dev-latest", 0)
		end
		local token = process.env.GITHUB_TOKEN
		if token == nil or token == "" then
			error("GITHUB_TOKEN must be set to a token with contents:write on the repo", 0)
		end

		local result = release.run({
			dir = options:get("dir") or "build",
			channel = channel,
			allowedRefs = flagValues("allowed-ref"),
			client = github.new(repo, token, nil, process.env.GITHUB_API_URL),
			log = print,
		})
		actions.output("published", if result.published then "true" else "false")
		if result.published then
			print(`released {result.manifest.commit} to {channel}: {result.releaseUrl}`)
			actions.output("release-url", result.releaseUrl :: string)
		else
			actions.notice(`{channel} not updated: {result.reason}`)
		end
	end
end)

if not ok then
	io.ewrite(`error: {failure}\n`)
	process.exit(1)
end
