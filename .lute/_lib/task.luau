--!strict
-- Shared helpers for the repo's `lute <task>` scripts. Lives in `_lib/` (no init.luau) so
-- Lute doesn't list it as a command. Uses Lute's batteries, which `lute pkg install --vendor`
-- puts in .lpm/ (see pkg.luau).

local fs = require("@std/fs")
local io = require("@std/io")
local pathlib = require("@std/path")
local process = require("@std/process")
local system = require("@std/system")

local task = {}

-- The repository root: the nearest ancestor of the working directory with a `.lute` folder,
-- found the same way Lute finds these scripts. Tasks run from here wherever they're invoked.
task.root = (function(): string
	local dir = pathlib.format(process.cwd())
	while true do
		local candidate = pathlib.format(pathlib.join(dir, ".lute"))
		if fs.exists(candidate) and fs.type(candidate) == "dir" then
			return dir
		end
		local parent = pathlib.dirname(dir)
		if parent == dir or parent == "" then
			error("couldn't find the repository root (no .lute folder above the working directory)", 0)
		end
		dir = parent
	end
end)()

-- .lpm/ isn't committed, so a fresh clone or a Lute bump leaves @batteries missing. Say how to
-- fix that instead of failing on the require below.
local installed, problem = pcall(function()
	return require("@batteries/cli")
end)
if not installed then
	io.ewrite(`error: couldn't load Lute's batteries; run 'lute pkg install --vendor --locked' in {task.root}\n`)
	io.ewrite(`{problem}\n`)
	process.exit(1)
end

local cli = require("@batteries/cli")
local glob = require("@batteries/glob")
local richterm = require("@batteries/richterm")

export type Parser = cli.Parser

task.exe = if system.win32 then ".exe" else ""

-- The lute running this script, so tasks use the pinned version.
task.lute = pathlib.format(process.execPath())

function task.printError(message: string)
	io.ewrite(richterm.red(`error: {message}`) .. "\n")
end

-- Parses a task's arguments: call it with the script's own `...`. `declare` adds the task's
-- arguments to the parser, and every task gets --help (-h), which prints `description` and the
-- options. Anything the task doesn't declare prints an error and the usage, and exits 2.
function task.parse(description: string, declare: ((Parser) -> ())?, ...: string): Parser
	local argv = { ... }
	local name = table.remove(argv, 1) :: string

	local parser = cli.parser()
	if declare then
		declare(parser)
	end
	parser:add("help", "flag", { aliases = { "h" }, help = "Show this help" })
	local usage = parser:usage(`lute {name}`)

	local ok, err = pcall(parser.parse, parser, argv)
	-- Before looking at `ok`: cli checks for required arguments after reading them all, so
	-- `--help` without them fails with the flag already set.
	if parser:has("help") then
		print(`{usage}\n\n{description}\n\n{parser:help()}`)
		process.exit(0)
	end

	local message: string? = nil
	local extra = parser:forwarded() or {}
	if not ok then
		-- cli raises its errors with assert, which prefixes the file and line.
		message = string.gsub(tostring(err), "^.-:%d+: ", "")
	elseif #extra > 0 then
		-- cli passes these along for the caller to use; no task does.
		message = `Unexpected argument: {extra[1]}`
	end
	if message then
		task.printError(message)
		io.ewrite(`{usage}\n`)
		process.exit(2)
	end
	return parser
end

-- Runs a command with inherited stdio, from the repo root or `dir` (relative to it).
-- Returns whether it succeeded.
function task.run(command: { string }, dir: string?): boolean
	local shown = table.clone(command)
	if shown[1] == task.lute then
		shown[1] = "lute"
	end
	io.write(richterm.dim(`> {if dir then `(in {dir}) ` else ""}{table.concat(shown, " ")}`) .. "\n")
	local cwd = if dir then pathlib.format(pathlib.join(task.root, dir)) else task.root
	local ok, result = pcall(function()
		return process.run(command, { cwd = cwd, stdio = "inherit" })
	end)
	if not ok then
		task.printError(`couldn't run '{command[1]}' (is it installed? try 'foreman install'): {result}`)
		return false
	end
	return result.ok
end

-- Runs a command and exits with failure if it fails.
function task.must(command: { string }, dir: string?)
	if not task.run(command, dir) then
		process.exit(1)
	end
end

-- Every .luau file under `dir` (relative to the root), as root-relative paths, sorted.
function task.luauFiles(dir: string): { string }
	local files = {}
	for _, file in glob.discover(pathlib.join(task.root, dir, "**", "*.luau")) do
		local relative = pathlib.format(pathlib.relative(task.root, file))
		table.insert(files, (string.gsub(relative, "\\", "/")))
	end
	return files
end

return task
