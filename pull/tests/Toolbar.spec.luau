local LogService = game:GetService("LogService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, it, expect = JestGlobals.describe, JestGlobals.it, JestGlobals.expect

local Marker = require(ReplicatedStorage.RbxmPull.Apply.Marker)
local Poll = require(ReplicatedStorage.RbxmPull.Poll)
local Sync = require(ReplicatedStorage.RbxmPull.Sync)
local Toolbar = require(ReplicatedStorage.RbxmPull.Toolbar)

-- Cloud tasks have no plugins, so this runs only in Studio.
-- selene: allow(global_usage)
local itStudio = if _G.RBXM_PULL_HOST == "cloud" then it.skip else it

local OLD, NEW = string.rep("a", 40), string.rep("b", 40)
local ME = 7

local function place(changes: { [string]: any }?): Marker.State
	local state: any = {
		repo = "o/r",
		channel = "dev-latest",
		allowedRef = "refs/heads/main",
		commit = OLD,
		protocol = Marker.PROTOCOL,
		owners = { ME },
		intervalSeconds = 180,
	}
	for key, value in changes or {} do
		state[key] = value
	end
	return state
end

local function release(commit: string, ref: string?)
	return { manifest = { commit = commit, ref = ref or "refs/heads/main" } :: any, artifactAssetId = 1 }
end

local CASES: { { name: string, status: Sync.Status?, state: Toolbar.State } } = {
	{ name = "a place that isn't checked yet", status = nil, state = "unknown" },
	{ name = "a place that isn't set up", status = Sync.localStatus(nil), state = "unknown" },
	{ name = "a place that has the build", status = Sync.releaseStatus(place(), release(OLD)), state = "upToDate" },
	{ name = "a place that has another build", status = Sync.releaseStatus(place(), release(NEW)), state = "behind" },
	{
		name = "a build from another ref",
		status = Sync.releaseStatus(place(), release(NEW, "refs/heads/wip")),
		state = "error",
	},
	{ name = "a channel it can't read", status = Sync.failedStatus(place(), "couldn't reach GitHub"), state = "error" },
	{
		name = "a build that needs a newer plugin",
		status = Sync.failedStatus(place(), "unknown build.json schemaVersion 2"),
		state = "error",
	},
	{
		name = "a place that a newer plugin synced",
		status = Sync.localStatus(place({ protocol = Marker.PROTOCOL + 1 })),
		state = "error",
	},
}

describe("Toolbar", function()
	for _, case in CASES do
		it(`shows {case.state} for {case.name}`, function()
			expect(Toolbar.state(case.status)).toBe(case.state)
		end)
	end

	it("shows an error whenever the active owner can't sync", function()
		local stalls = 0
		for _, case in CASES do
			local status = case.status
			if status and status.state then
				local situation = { state = status.state, playtest = false, me = ME, present = {}, now = 0 }
				if Poll.stall(situation, status) then
					stalls += 1
					expect(Toolbar.state(status)).toBe("error")
				end
			end
		end
		expect(stalls).toBe(4)
	end)

	it("has a different icon for each state it knows, in each theme", function()
		local seen = {}
		for _, theme in { "Dark", "Light" } do
			for _, state in { "upToDate", "behind", "error" } :: { Toolbar.State } do
				local icon = Toolbar.icon(state, theme)
				expect(seen[icon]).toBeNil()
				seen[icon] = true
			end
			expect(seen[Toolbar.icon("unknown", theme)]).toBeNil()
		end
	end)

	-- The icons belong to Studio, which could drop them in an update.
	itStudio("has icons that Studio can load", function()
		-- selene: allow(undefined_variable)
		local plugin = (PluginManager :: any)():CreatePlugin()
		local button = plugin:CreateToolbar("RbxmPullIcons"):CreateButton("icons", "", "")
		local complaints = {}
		local connection = LogService.MessageOut:Connect(function(message)
			complaints[message] = true
		end)
		for _, theme in { "Dark", "Light" } do
			for _, state in { "upToDate", "behind", "error" } :: { Toolbar.State } do
				button.Icon = Toolbar.icon(state, theme)
				task.wait()
			end
		end
		-- Studio does complain about an icon it doesn't have.
		local missing = "Unable to load plugin icon: rbxasset://textures/RbxmPullMissing.png"
		button.Icon = "rbxasset://textures/RbxmPullMissing.png"
		local deadline = os.clock() + 5
		while not complaints[missing] and os.clock() < deadline do
			task.wait()
		end
		connection:Disconnect()
		plugin:Destroy()

		expect(complaints[missing]).toBe(true)
		for message in complaints do
			if message ~= missing then
				expect(message).never.toContain("Unable to load plugin icon")
			end
		end
	end)
end)
