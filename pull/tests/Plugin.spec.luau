-- Runs the whole plugin against a place that "another collaborator" (the test) changes, the way
-- Team Create replicates their edits: by writing to the marker.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, expect = JestGlobals.describe, JestGlobals.expect
local beforeEach, afterEach = JestGlobals.beforeEach, JestGlobals.afterEach

local CreatorStore = require(ReplicatedStorage.RbxmPull.CreatorStore)
local Lease = require(ReplicatedStorage.RbxmPull.Lease)
local Marker = require(ReplicatedStorage.RbxmPull.Apply.Marker)
local Poll = require(ReplicatedStorage.RbxmPull.Poll)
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
		if d:IsA("TextLabel") and d.Visible and string.find(d.Text, text, 1, true) then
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
		plugin = Helpers.startPlugin(hub.source)
		plugin.gui.Enabled = true
		-- Studio focuses the widget's window a few frames after it opens, which takes the focus
		-- off any field that already has it.
		plugin.gui.WindowFocused:Wait()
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

	itStudio("include the sync owners and the interval", function()
		collaboratorSaves("o/r", "dev-latest", MAIN)
		start()
		local marker = Marker.findOrCreate(game)
		marker:SetAttribute("Owners", "22,10000000001")
		marker:SetAttribute("IntervalSeconds", 300)
		task.wait()
		expect({ box("1234567, 7654321").Text, box("180").Text }).toEqual({ "22, 10000000001", "300" })

		box("1234567, 7654321").Text = "22, builderman"
		plugin.view.submitSettings()
		expect(shows("Sync owners must be user IDs")).toBe(true)
		expect(marker:GetAttribute("Owners")).toBe("22,10000000001")

		box("1234567, 7654321").Text = "22, 33"
		box("180").Text = "600"
		plugin.view.submitSettings()
		expect(marker:GetAttribute("Owners")).toBe("22,33")
		expect(marker:GetAttribute("IntervalSeconds")).toBe(600)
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

		plugin.callbacks.onCheck()
		collaboratorSaves("o/r", "dev-latest", MAIN)
		waitUntilShown("nothing → aaaaaaa")
	end)

	itStudio("shows how many builds behind the place still is", function()
		for _, commit in { A, B, C } do
			hub.publish("dev-latest", commit)
		end
		start()
		waitUntilShown("Dev is behind: nothing → ccccccc")
		Marker.findOrCreate(game):SetAttribute("Commit", A)
		plugin.callbacks.onCheck()
		waitUntilShown("Dev is behind by 2 builds: aaaaaaa → ccccccc")

		hub.publish("dev-latest", string.rep("d", 40))
		plugin.callbacks.onCheck()
		waitUntilShown("Dev is behind by 3 builds: aaaaaaa → ddddddd")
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

describe("The toolbar button, with the widget closed", function()
	-- The name of its icon's file, or nil if it has no icon.
	local function icon(): string?
		return string.match(plugin.button.Icon, "([^/]+)%.png$")
	end

	local function waitForIcon(name: string?)
		local deadline = os.clock() + 6
		while icon() ~= name do
			if os.clock() > deadline then
				error(`the icon is {icon()}, not {name}`)
			end
			task.wait()
		end
	end

	beforeEach(function()
		Poll.MIN_INTERVAL_SECONDS = 0
		Poll.MIN_INTERVAL_SECONDS_WITHOUT_TOKEN = 0
	end)

	itStudio("shows if the place is up to date, behind, or can't sync", function()
		hub.publish("dev-latest", A)
		plugin = Helpers.startPlugin(hub.source)
		task.wait(0.7) -- until after the first poll
		expect(plugin.gui.Enabled).toBe(false)
		expect(icon()).toBeNil()

		collaboratorSaves("o/r", "dev-latest", MAIN)
		local marker = Marker.findOrCreate(game)
		marker:SetAttribute("IntervalSeconds", 0.1)
		waitForIcon("Warning")
		plugin.callbacks.onSync()
		waitForIcon("Success")

		hub.publish("dev-latest", B)
		waitForIcon("Warning")
		marker:SetAttribute("Commit", B) -- another collaborator syncs
		waitForIcon("Success")

		hub.failure = "couldn't reach GitHub"
		waitForIcon("Error")
		hub.failure = nil
		waitForIcon("Success")
		expect(plugin.gui.Enabled).toBe(false)
	end)

	itStudio("shows that the active owner can't sync", function()
		collaboratorSaves("o/r", "dev-latest", MAIN)
		Marker.findOrCreate(game):SetAttribute("Owners", tostring(game:GetService("StudioService"):GetUserId()))
		hub.publish("dev-latest", A, "refs/heads/wip")
		plugin = Helpers.startPlugin(hub.source)
		waitForIcon("Error")
		expect(shows("You are the active sync owner, but this plugin can't sync.")).toBe(true)
	end)

	itStudio("keeps its icon while a check runs", function()
		collaboratorSaves("o/r", "dev-latest", MAIN)
		hub.publish("dev-latest", A)
		plugin = Helpers.startPlugin(hub.source)
		waitForIcon("Warning")
		hub.latency = 0.2
		plugin.callbacks.onCheck()
		expect(icon()).toBe("Warning")
		task.wait(0.4)
		expect(icon()).toBe("Warning")
	end)
end)

describe("Automatic syncing", function()
	local ME, marker

	local function waitUntil(what: string, condition: () -> boolean)
		local deadline = os.clock() + 6
		while not condition() do
			if os.clock() > deadline then
				error(`never happened: {what}`)
			end
			task.wait()
		end
	end

	-- Waits until the plugin has had `count` more chances to act.
	local function waitForPolls(count: number)
		local target = hub.checks + count
		waitUntil(`{count} more polls`, function()
			return hub.checks >= target
		end)
		task.wait()
	end

	local function waitUntilApplied(commit: string)
		waitUntil(`{commit} is applied`, function()
			return Marker.read(marker).commit == commit
		end)
		task.wait()
	end

	beforeEach(function()
		-- Not while the file loads, because cloud tasks have no StudioService.
		ME = game:GetService("StudioService"):GetUserId()
		Poll.MIN_INTERVAL_SECONDS = 0
		Poll.MIN_INTERVAL_SECONDS_WITHOUT_TOKEN = 0
		collaboratorSaves("o/r", "dev-latest", MAIN)
		marker = Marker.findOrCreate(game)
		marker:SetAttribute("IntervalSeconds", 0.1)
		marker:SetAttribute("Owners", tostring(ME))
		hub.publish("dev-latest", A)
	end)

	itStudio("applies each new build for the active owner, with the widget closed", function()
		plugin = Helpers.startPlugin(hub.source)
		expect(plugin.gui.Enabled).toBe(false)
		waitUntilApplied(A)
		expect(managed()).never.toBeNil()
		expect(Marker.read(marker).appliedBy).toBe(ME)

		hub.publish("dev-latest", B)
		waitUntilApplied(B)
	end)

	itStudio("only shows that Dev is behind to someone who isn't an owner", function()
		marker:SetAttribute("Owners", tostring(OTHER))
		start()
		waitUntilShown("Dev is behind")
		waitForPolls(2)
		expect(managed()).toBeNil()

		plugin.callbacks.onSync()
		waitUntilApplied(A)
	end)

	itStudio("leaves it to the first owner until they leave", function()
		-- The only other player Studio lets a test add has user ID 0.
		local first = (game:GetService("Players") :: any):CreateLocalPlayer(0)
		marker:SetAttribute("Owners", `0,{ME}`)
		start()
		waitUntilShown("Dev is behind")
		waitForPolls(2)
		expect(managed()).toBeNil()

		first.Parent = nil
		waitUntilApplied(A)
	end)

	itStudio("applies nothing during a playtest, and catches up after it", function()
		local RunService = game:GetService("RunService")
		RunService:Run()
		plugin = Helpers.startPlugin(hub.source)
		task.wait(0.7) -- long enough for two polls
		local checksWhileRunning, appliedWhileRunning = hub.checks, managed()
		RunService:Pause()
		expect(checksWhileRunning).toBe(0)
		expect(appliedWhileRunning).toBeNil()
		waitUntilApplied(A)
	end)

	itStudio("does no work while the release is unchanged", function()
		plugin = Helpers.startPlugin(hub.source)
		waitUntilApplied(A)
		waitForPolls(1)
		local container, fetches, downloads = managed(), hub.fetches, hub.downloads
		local writes = 0
		marker.AttributeChanged:Connect(function()
			writes += 1
		end)
		waitForPolls(3)
		expect(hub.fetches).toBe(fetches)
		expect(hub.downloads).toBe(downloads)
		expect(managed()).toBe(container)
		expect(writes).toBe(0)
	end)

	itStudio("waits quietly while someone else is syncing", function()
		Marker.writeLease(marker, { holder = OTHER, expiry = os.time() + 60 })
		start()
		waitUntilShown("Dev is behind")
		waitForPolls(2)
		expect(managed()).toBeNil()
		expect(hub.downloads).toBe(0)
		expect(shows("is syncing this place")).toBe(false)

		Marker.writeLease(marker, nil)
		waitUntilApplied(A)
	end)

	itStudio("gives way quietly to someone who starts syncing during the download", function()
		hub.onDownload = function()
			Marker.writeLease(marker, { holder = OTHER, expiry = os.time() + 60 })
		end
		start()
		waitForPolls(3)
		expect(hub.downloads).toBe(1)
		expect(managed()).toBeNil()
		expect(shows("Dev is behind")).toBe(true)
		expect(shows("Auto-sync")).toBe(false)
	end)

	itStudio("doesn't keep retrying a build that fails, but applies the next one", function()
		hub.channels["dev-latest"].rbxm = buffer.create(1)
		start()
		waitUntilShown("Auto-sync failed: managed.rbxm is 1 bytes")
		waitForPolls(3)
		expect(hub.downloads).toBe(1)

		hub.publish("dev-latest", B)
		waitUntilApplied(B)
	end)

	itStudio("starts as soon as the user makes themselves an owner in the settings", function()
		marker:SetAttribute("Owners", "")
		marker:SetAttribute("IntervalSeconds", 1000)
		start()
		waitUntilShown("Dev is behind")
		task.wait(0.7) -- until after the next time it could poll
		expect(managed()).toBeNil()

		for _, d in plugin.gui:GetDescendants() do
			if d:IsA("TextBox") and d.PlaceholderText == "1234567, 7654321" then
				d.Text = tostring(ME)
			end
		end
		plugin.view.submitSettings()
		waitUntilApplied(A)
	end)

	itStudio("follows a new interval without reopening the place", function()
		marker:SetAttribute("IntervalSeconds", 1000)
		plugin = Helpers.startPlugin(hub.source)
		waitUntilApplied(A)
		hub.publish("dev-latest", B)
		task.wait(1.2)
		expect(Marker.read(marker).commit).toBe(A)

		marker:SetAttribute("IntervalSeconds", 0.1)
		waitUntilApplied(B)
	end)

	for _, case in
		{
			{
				name = "the build is from another ref",
				says = "only accepts refs/heads/main",
				break_ = function()
					hub.publish("dev-latest", B, "refs/heads/wip")
				end,
			},
			{
				name = "the build has an unknown schema version",
				says = "needs a newer rbxm-pull",
				break_ = function()
					hub.failure = "unknown build.json schemaVersion 2"
				end,
			},
			{
				name = "a newer rbxm-pull synced the place",
				says = "This place was synced by a newer rbxm-pull",
				break_ = function()
					marker:SetAttribute("Protocol", Marker.PROTOCOL + 1)
				end,
			},
		}
	do
		itStudio(`tells the active owner, and nobody else, that they hold things up when {case.name}`, function()
			case.break_()
			start()
			waitUntilShown(case.says)
			expect(shows("You are the active sync owner, but this plugin can't sync.")).toBe(true)
			expect(managed()).toBeNil()

			marker:SetAttribute("Owners", tostring(OTHER))
			task.wait()
			expect(shows(case.says)).toBe(true)
			expect(shows("You are the active sync owner")).toBe(false)
		end)
	end
end)

describe("Update available", function()
	local BUILT_AT = 1797900000
	local NOTICE = "Update available: the Creator Store has a newer rbxm-pull."
	local store

	local function updated(secondsAfterBuild: number)
		return function()
			return { Updated = DateTime.fromUnixTimestamp(BUILT_AT + secondsAfterBuild):ToIsoDate() }
		end
	end
	local LATER = CreatorStore.UPLOAD_SECONDS + 60

	local function launch()
		plugin = Helpers.startPlugin(hub.source, {
			name = store.name,
			builtAt = store.builtAt,
			productInfo = function(assetId)
				store.asked += 1
				store.assetId = assetId
				return store.answer()
			end,
		})
	end

	-- Starts the plugin in a place that is behind, and waits until it shows that.
	local function startBehind()
		collaboratorSaves("o/r", "dev-latest", MAIN)
		hub.publish("dev-latest", A)
		launch()
		plugin.gui.Enabled = true
		waitUntilShown("Dev is behind")
	end

	beforeEach(function()
		CreatorStore.CHECK_SECONDS = 0.1
		store = { name = "cloud_123", builtAt = BUILT_AT, answer = updated(LATER), asked = 0 }
	end)

	itStudio("is shown next to the sync status when the store has a newer rbxm-pull", function()
		startBehind()
		waitUntilShown(NOTICE)
		expect(store.assetId).toBe(123)
		expect(shows("click Update")).toBe(true)
		expect(shows("Dev is behind: nothing → aaaaaaa")).toBe(true)

		plugin.callbacks.onSync()
		waitUntilShown("Synced aaaaaaa")
		waitUntilShown("Up to date.")
		expect(shows(NOTICE)).toBe(true)
	end)

	itStudio("appears in a place that stays open, once a newer one is published", function()
		store.answer = updated(60)
		startBehind()
		task.wait(0.3)
		expect(store.asked).toBeGreaterThan(1)
		expect(shows(NOTICE)).toBe(false)

		store.answer = updated(LATER)
		waitUntilShown(NOTICE)
	end)

	for name, answer in
		{
			["the store has this build"] = updated(60),
			["the store has an older build"] = updated(-60),
			["the lookup fails"] = function()
				error("MarketplaceService:getProductInfo() failed because HTTP 404")
			end,
			["the lookup never ends"] = function()
				return coroutine.yield()
			end,
		}
	do
		itStudio(`isn't shown when {name}`, function()
			store.answer = answer
			startBehind()
			task.wait(0.3)
			expect(store.asked).toBeGreaterThan(0)
			expect(shows(NOTICE)).toBe(false)
			expect(shows("Dev is behind: nothing → aaaaaaa")).toBe(true)
			expect(shows("404")).toBe(false)
		end)
	end

	itStudio("is never looked up by a plugin that isn't from the store", function()
		store.name = "user_RbxmPull.rbxm"
		startBehind()
		task.wait(0.3)
		expect(store.asked).toBe(0)
		expect(shows(NOTICE)).toBe(false)
	end)

	itStudio("is never looked up by a plugin that doesn't know when it was built", function()
		store.builtAt = nil
		startBehind()
		task.wait(0.3)
		expect(store.asked).toBe(0)
		expect(shows(NOTICE)).toBe(false)
	end)

	itStudio("is left to the place itself by a playtest's copies of it", function()
		local RunService = game:GetService("RunService")
		RunService:Run()
		launch()
		task.wait(0.3)
		local asked = store.asked
		RunService:Pause()
		expect(asked).toBe(0)
	end)

	itStudio("isn't looked up again on every poll", function()
		Poll.MIN_INTERVAL_SECONDS = 0
		Poll.MIN_INTERVAL_SECONDS_WITHOUT_TOKEN = 0
		CreatorStore.CHECK_SECONDS = 1000
		store.answer = updated(60)
		collaboratorSaves("o/r", "dev-latest", MAIN)
		Marker.findOrCreate(game):SetAttribute("IntervalSeconds", 0.1)
		startBehind()
		local checks = hub.checks
		task.wait(1.6)
		expect(hub.checks).toBeGreaterThan(checks + 1)
		expect(store.asked).toBe(1)
	end)
end)
