-- Runs the whole plugin against a place that "another collaborator" (the test) changes, the way
-- Team Create replicates their edits: by writing to the marker.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, expect = JestGlobals.describe, JestGlobals.expect
local beforeEach, afterEach = JestGlobals.beforeEach, JestGlobals.afterEach

local Marker = require(ReplicatedStorage.RbxmPull.Apply.Marker)
local Helpers = require(ReplicatedStorage.Tests.Helpers)

-- Cloud tasks have no plugins, dock widgets or Studio theme, so this runs only in Studio.
-- selene: allow(global_usage)
local itStudio = if _G.RBXM_PULL_HOST == "cloud" then JestGlobals.it.skip else JestGlobals.it

local function collaboratorSaves(repo: string, channel: string, allowedRef: string)
	Marker.configure(Marker.findOrCreate(game), { repo = repo, channel = channel, allowedRef = allowedRef })
	task.wait()
end

describe("Settings fields in Team Create", function()
	local plugin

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

	local function shows(text: string): boolean
		for _, d in plugin.gui:GetDescendants() do
			if d:IsA("TextLabel") and string.find(d.Text, text, 1, true) then
				return true
			end
		end
		return false
	end

	local function start()
		local _, manifest = Helpers.build({ { path = "ServerScriptService/PluginTestSystems" } })
		plugin = Helpers.startPlugin({
			getManifest = function()
				return { unchanged = false, release = { manifest = manifest, artifactAssetId = 1 } }
			end,
			getArtifact = function()
				error("nothing here syncs")
			end,
		})
		plugin.gui.Enabled = true
		task.wait()
	end

	beforeEach(function()
		Helpers.cleanup()
	end)

	afterEach(function()
		plugin.stop()
		Helpers.cleanup()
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
