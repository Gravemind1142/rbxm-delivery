-- Runs the whole plugin against a place that "another collaborator" (the test) changes, the way
-- Team Create replicates their edits: by writing to the marker.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, expect = JestGlobals.describe, JestGlobals.expect
local beforeEach, afterEach = JestGlobals.beforeEach, JestGlobals.afterEach

local Lease = require(ReplicatedStorage.RbxmPull.Lease)
local Marker = require(ReplicatedStorage.RbxmPull.Apply.Marker)
local Helpers = require(ReplicatedStorage.Tests.Helpers)

-- Cloud tasks have no plugins, dock widgets or Studio theme, so this runs only in Studio.
-- selene: allow(global_usage)
local itStudio = if _G.RBXM_PULL_HOST == "cloud" then JestGlobals.it.skip else JestGlobals.it

local PATH = "ServerScriptService/PluginTestSystems"
local MAIN = "refs/heads/main"
local A, B, C = string.rep("a", 40), string.rep("b", 40), string.rep("c", 40)
-- Another collaborator's user ID. No account has it, so nothing can depend on looking up a name.
local OTHER = 9007199254740991

local hub, plugin

local function collaboratorSaves(repo: string, channel: string, allowedRef: string)
	Marker.configure(Marker.findOrCreate(game), { repo = repo, channel = channel, allowedRef = allowedRef })
	task.wait()
end

local function shows(text: string): boolean
	for _, d in plugin.gui:GetDescendants() do
		if d:IsA("TextLabel") and string.find(d.Text, text, 1, true) then
			return true
		end
	end
	return false
end

local function waitUntilShown(text: string)
	local deadline = os.clock() + 4
	while not shows(text) do
		if os.clock() > deadline then
			error(`the widget never showed '{text}'`)
		end
		task.wait()
	end
end

local function managed(): Instance?
	return ServerScriptService:FindFirstChild("PluginTestSystems")
end

local function appliedCommit(): string?
	return Marker.read(Marker.findOrCreate(game)).commit
end

-- Starts the plugin with its widget open.
local function start()
	plugin = Helpers.startPlugin(hub.source)
	plugin.gui.Enabled = true
	task.wait()
end

beforeEach(function()
	Helpers.cleanup({ PATH })
	Lease.REPLICATION_SECONDS = 0
	hub = Helpers.fakeGitHub(PATH)
end)

afterEach(function()
	if plugin then
		plugin.stop()
		plugin = nil
	end
	Helpers.cleanup({ PATH })
end)

describe("Settings fields in Team Create", function()
	local function box(placeholder: string): TextBox
		for _, d in plugin.gui:GetDescendants() do
			if d:IsA("TextBox") and d.PlaceholderText == placeholder then
				return d
			end
		end
		error(`no field '{placeholder}'`)
	end

	local function panelIsOpen(): boolean
		return ((box("owner/name").Parent :: any) :: Frame).Visible
	end

	local function shown(): { string }
		return { box("owner/name").Text, box("dev-latest").Text, box("refs/heads/main").Text }
	end

	beforeEach(function()
		hub.publish("dev-latest", A)
		hub.publish("beta", B)
	end)

	itStudio("show what another collaborator saved while the panel was closed", function()
		collaboratorSaves("o/r", "dev-latest", "refs/heads/main")
		start()
		expect(panelIsOpen()).toBe(false)
		plugin.view.toggleSettings()
		expect(shown()).toEqual({ "o/r", "dev-latest", "refs/heads/main" })

		plugin.view.toggleSettings()
		collaboratorSaves("other/repo", "beta", "refs/heads/beta")
		plugin.view.toggleSettings()
		expect(panelIsOpen()).toBe(true)
		expect(shown()).toEqual({ "other/repo", "beta", "refs/heads/beta" })
	end)

	itStudio("update while the panel is open", function()
		collaboratorSaves("o/r", "dev-latest", "refs/heads/main")
		start()
		plugin.view.toggleSettings()
		collaboratorSaves("other/repo", "beta", "refs/heads/beta")
		expect(shown()).toEqual({ "other/repo", "beta", "refs/heads/beta" })
	end)

	itStudio("keep what the user typed and update the rest", function()
		collaboratorSaves("o/r", "dev-latest", "refs/heads/main")
		start()
		plugin.view.toggleSettings()
		box("owner/name").Text = "mine/repo"
		collaboratorSaves("other/repo", "beta", "refs/heads/beta")
		expect(shown()).toEqual({ "mine/repo", "beta", "refs/heads/beta" })
	end)

	itStudio("leave a focused field alone until it loses focus", function()
		collaboratorSaves("o/r", "dev-latest", "refs/heads/main")
		start()
		plugin.view.toggleSettings()
		local channel = box("dev-latest")
		channel:CaptureFocus()
		expect(channel:IsFocused()).toBe(true)
		collaboratorSaves("other/repo", "beta", "refs/heads/beta")
		expect(shown()).toEqual({ "other/repo", "dev-latest", "refs/heads/beta" })

		channel:ReleaseFocus()
		task.wait()
		expect(shown()).toEqual({ "other/repo", "beta", "refs/heads/beta" })
	end)

	itStudio("follow the marker again once the user's own edit is saved", function()
		collaboratorSaves("o/r", "dev-latest", "refs/heads/main")
		start()
		plugin.view.toggleSettings()
		box("owner/name").Text = " mine/repo "
		plugin.view.submitSettings()
		task.wait()
		expect(panelIsOpen()).toBe(false)
		expect(shown()).toEqual({ "mine/repo", "dev-latest", "refs/heads/main" })

		collaboratorSaves("other/repo", "beta", "refs/heads/beta")
		expect(shown()).toEqual({ "other/repo", "beta", "refs/heads/beta" })
	end)

	itStudio("go back to the defaults when the marker is gone", function()
		collaboratorSaves("o/r", "beta", "refs/heads/beta")
		start()
		ServerStorage.RbxmPull:Destroy()
		task.wait()
		plugin.view.toggleSettings()
		expect(shown()).toEqual({ "", "dev-latest", "refs/heads/main" })
	end)

	itStudio("fill in, and the channel is checked, when another collaborator sets the place up", function()
		start()
		expect(shows("isn't set up")).toBe(true)
		expect(shown()).toEqual({ "", "dev-latest", "refs/heads/main" })

		collaboratorSaves("o/r", "beta", "refs/heads/main")
		expect(shows("Dev is behind")).toBe(true)
		expect(shown()).toEqual({ "o/r", "beta", "refs/heads/main" })
	end)

	itStudio("do the same when the new marker arrives before its settings", function()
		start()
		Marker.findOrCreate(game)
		task.wait()
		expect(shows("isn't set up")).toBe(true)

		collaboratorSaves("o/r", "beta", "refs/heads/main")
		expect(shows("Dev is behind")).toBe(true)
		expect(shown()).toEqual({ "o/r", "beta", "refs/heads/main" })
	end)
end)

describe("Syncing while someone else is syncing", function()
	itStudio("says who is syncing, and works once they finish", function()
		collaboratorSaves("o/r", "dev-latest", MAIN)
		local marker = Marker.findOrCreate(game)
		hub.publish("dev-latest", A)
		start()
		waitUntilShown("Dev is behind")

		Marker.writeLease(marker, { holder = OTHER, expiry = os.time() + 60 })
		plugin.callbacks.onSync()
		waitUntilShown(`Sync didn't run: user {OTHER} is syncing this place.`)
		expect(managed()).toBeNil()

		Marker.writeLease(marker, nil)
		waitUntilShown("Dev is behind")
		plugin.callbacks.onSync()
		waitUntilShown("Up to date.")
		local synced = managed()
		expect(synced).never.toBeNil()

		Marker.writeLease(marker, { holder = OTHER, expiry = os.time() + 60 })
		plugin.callbacks.onResync()
		plugin.callbacks.onResync() -- the second click confirms
		waitUntilShown(`Re-sync didn't run: user {OTHER} is syncing this place.`)
		expect(managed()).toBe(synced)
	end)
end)

describe("Sync now after another collaborator changed the place", function()
	beforeEach(function()
		collaboratorSaves("o/r", "dev-latest", MAIN)
	end)

	itStudio("applies the channel they switched to, not the one checked before", function()
		hub.publish("dev-latest", A)
		hub.publish("beta", B)
		start()
		waitUntilShown("nothing → aaaaaaa")

		collaboratorSaves("o/r", "beta", MAIN)
		waitUntilShown("nothing → bbbbbbb")
		plugin.callbacks.onSync()
		waitUntilShown("Up to date.")
		expect(appliedCommit()).toBe(B)
	end)

	itStudio("notices a switch that arrives while the old channel is being checked", function()
		hub.publish("dev-latest", A)
		hub.publish("beta", B)
		hub.latency = 0.2
		start()
		collaboratorSaves("o/r", "beta", MAIN)
		waitUntilShown("nothing → bbbbbbb")
	end)

	itStudio("has nothing to do once they synced a newer build", function()
		hub.publish("dev-latest", B)
		start()
		waitUntilShown("nothing → bbbbbbb")

		hub.publish("dev-latest", C)
		Marker.findOrCreate(game):SetAttribute("Commit", C)
		waitUntilShown("Up to date.")
		plugin.callbacks.onSync()
		task.wait(0.1)
		expect(appliedCommit()).toBe(C)
		expect(managed()).toBeNil()
	end)
end)
