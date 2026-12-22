local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, it, expect = JestGlobals.describe, JestGlobals.it, JestGlobals.expect
local beforeEach, afterEach = JestGlobals.beforeEach, JestGlobals.afterEach

local Apply = require(ReplicatedStorage.RbxmPull.Apply)
local Lease = require(ReplicatedStorage.RbxmPull.Lease)
local Sync = require(ReplicatedStorage.RbxmPull.Sync)
local Helpers = require(ReplicatedStorage.Tests.Helpers)

local Marker = Apply.Marker
local PATH = "ServerScriptService/SyncTestSystems"
local ME, OTHER = 7, 99

-- Cloud tasks have no ChangeHistoryService.
-- selene: allow(global_usage)
local itStudio = if _G.RBXM_PULL_HOST == "cloud" then it.skip else it

-- A source serving one build, counting downloads.
local function fakeSource(rbxm: buffer, manifest: Apply.Manifest, failure: string?)
	local source = { downloads = 0 }
	function source.getManifest(_self, _etag)
		if failure then
			error(failure, 0)
		end
		return { unchanged = false, release = { manifest = manifest, artifactAssetId = 1 } }
	end
	function source.getArtifact(self, _release)
		self.downloads += 1
		return rbxm
	end
	return source
end

local function setUp(allowedRef: string?)
	Marker.configure(Marker.findOrCreate(game), {
		repo = "o/r",
		channel = "dev-latest",
		allowedRef = allowedRef or "refs/heads/main",
	})
end

-- Syncs as ME, without a change history recording.
local function sync(source, status: Sync.Status, resync: boolean?): Sync.Outcome
	return Sync.syncNow(game, source, status, { appliedBy = ME, changeHistory = false, resync = resync })
end

beforeEach(function()
	Helpers.cleanup({ PATH })
	-- Only the tests of two Studios at once need the wait.
	Lease.REPLICATION_SECONDS = 0
end)

afterEach(function()
	Helpers.cleanup({ PATH })
end)

describe("Sync.check", function()
	it("reports a place that isn't set up", function()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		expect(Sync.check(game, fakeSource(rbxm, manifest)).kind).toBe("notSetUp")
		Marker.findOrCreate(game)
		expect(Sync.check(game, fakeSource(rbxm, manifest)).kind).toBe("notSetUp")
	end)

	it("says how many builds behind the place is, if the release records it", function()
		local A, B, C, D = string.rep("a", 40), string.rep("b", 40), string.rep("c", 40), string.rep("d", 40)
		local _, manifest = Helpers.build({ { path = PATH } }, D)
		for _, case in
			{
				{ commit = C, builds = { D, C, B, A }, message = "Dev is behind by 1 build: ccccccc → ddddddd." },
				{ commit = A, builds = { D, C, B, A }, message = "Dev is behind by 3 builds: aaaaaaa → ddddddd." },
				-- An older rbxm-publish, or a body this plugin can't read.
				{ commit = A, message = "Dev is behind: aaaaaaa → ddddddd." },
				-- The place's build is older than the list, or from another channel.
				{ commit = A, builds = { D, C }, message = "Dev is behind: aaaaaaa → ddddddd." },
				{ builds = { D, C }, message = "Dev is behind: nothing → ddddddd." },
				{ commit = D, builds = { D, C }, message = "Up to date." },
			} :: { { commit: string?, builds: { string }?, message: string } }
		do
			setUp()
			local marker = Marker.find(game) :: Configuration
			marker:SetAttribute("Commit", case.commit)
			local source = {
				getManifest = function()
					local release = { manifest = manifest, builds = case.builds, artifactAssetId = 1 }
					return { unchanged = false, release = release }
				end,
			}
			expect(Sync.check(game, source :: any).message).toBe(case.message)
		end
	end)

	it("is behind until the build is applied, then up to date", function()
		setUp()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local source = fakeSource(rbxm, manifest)
		local status = Sync.check(game, source)
		expect(status.kind).toBe("behind")
		expect(status.canSync).toBe(true)

		expect(sync(source, status).kind).toBe("applied")
		expect(ServerScriptService:FindFirstChild("SyncTestSystems")).never.toBeNil()
		expect(Marker.read(Marker.find(game) :: Configuration).appliedBy).toBe(ME)
		expect(Sync.check(game, source).kind).toBe("upToDate")
	end)

	it("doesn't fetch an unchanged release again, unless the place switched channel", function()
		setUp()
		local _, manifest = Helpers.build({ { path = PATH } })
		local sent = {}
		local source = {
			getManifest = function(_, etag)
				table.insert(sent, etag or "none")
				if etag == '"1"' then
					return { unchanged = true }
				end
				return { unchanged = false, release = { manifest = manifest, artifactAssetId = 1, etag = '"1"' } }
			end,
			getArtifact = function()
				error("nothing here syncs")
			end,
		} :: any
		local first = Sync.check(game, source)
		Marker.findOrCreate(game):SetAttribute("Commit", manifest.commit)
		expect(Sync.check(game, source, first).kind).toBe("upToDate")

		Marker.findOrCreate(game):SetAttribute("Channel", "beta")
		Sync.check(game, source, first)
		expect(sent).toEqual({ "none", '"1"', "none" })
	end)

	it("refuses a build from another ref", function()
		setUp("refs/heads/release")
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local status = Sync.check(game, fakeSource(rbxm, manifest))
		expect(status.kind).toBe("refused")
		expect(status.canSync).toBe(false)
	end)

	it("refuses a build with an unknown schema version", function()
		setUp()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local status = Sync.check(game, fakeSource(rbxm, manifest, `{Apply.Manifest.UNKNOWN_SCHEMA} 2`))
		expect(status.kind).toBe("refused")
		expect(status.message).toMatch("Update rbxm%-pull")
	end)

	it("reports fetch errors", function()
		setUp()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local status = Sync.check(game, fakeSource(rbxm, manifest, "GitHub rate limit reached"))
		expect(status.kind).toBe("error")
		expect(status.message).toBe("GitHub rate limit reached")
	end)

	it("is read-only when a newer protocol wrote the marker", function()
		setUp()
		Marker.findOrCreate(game):SetAttribute("Protocol", Marker.PROTOCOL + 1)
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local status = Sync.check(game, fakeSource(rbxm, manifest))
		expect(status.kind).toBe("readOnly")
		expect(status.canSync).toBe(false)
	end)
end)

describe("Sync.syncNow", function()
	it("does nothing if someone else applied the build meanwhile", function()
		setUp()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local source = fakeSource(rbxm, manifest)
		local status = Sync.check(game, source)
		Apply.apply(game, rbxm, manifest)
		local applied = ServerScriptService:FindFirstChild("SyncTestSystems")

		expect(sync(source, status).kind).toBe("alreadyApplied")
		expect(ServerScriptService:FindFirstChild("SyncTestSystems")).toBe(applied)
	end)

	it("refuses a status that can't sync", function()
		setUp("refs/heads/release")
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local source = fakeSource(rbxm, manifest)
		local status = Sync.check(game, source)
		expect(function()
			sync(source, status)
		end).toThrow("only accepts refs/heads/release")
		expect(source.downloads).toBe(0)
	end)

	it("re-applies the current build, discarding Studio edits", function()
		setUp()
		local rbxm, manifest = Helpers.build({
			{
				path = PATH,
				fill = function(folder)
					Helpers.module(folder, "Main", "return 1")
				end,
			},
		})
		local source = fakeSource(rbxm, manifest)
		sync(source, Sync.check(game, source))
		local edited = ServerScriptService:FindFirstChild("SyncTestSystems") :: Instance
		(edited:FindFirstChild("Main") :: any).Source = "return 'edited in Studio'"
		local stray = Instance.new("Folder")
		stray.Name = "Stray"
		stray.Parent = edited

		local status = Sync.check(game, source)
		expect(status.kind).toBe("upToDate")
		expect(status.canSync).toBe(false)
		expect(status.canResync).toBe(true)
		-- Sync now has nothing to do; Re-sync replaces the container.
		expect(function()
			sync(source, status)
		end).toThrow("Up to date")
		expect(sync(source, status, true).kind).toBe("applied")

		local fresh = ServerScriptService:FindFirstChild("SyncTestSystems") :: Instance
		expect(fresh).never.toBe(edited)
		expect((fresh:FindFirstChild("Main") :: any).Source).toBe("return 1")
		expect(fresh:FindFirstChild("Stray")).toBeNil()
		expect(Sync.check(game, source).kind).toBe("upToDate")
	end)

	it("only re-syncs a place that is up to date", function()
		setUp()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local source = fakeSource(rbxm, manifest)
		local behind = Sync.check(game, source)
		expect(behind.canResync).never.toBe(true)
		expect(function()
			sync(source, behind, true)
		end).toThrow("use Sync now")
		expect(source.downloads).toBe(0)
	end)

	it("won't re-sync over a build someone else applied meanwhile", function()
		setUp()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local source = fakeSource(rbxm, manifest)
		sync(source, Sync.check(game, source))
		local status = Sync.check(game, source)
		Marker.findOrCreate(game):SetAttribute("Commit", string.rep("e", 40))
		local before = ServerScriptService:FindFirstChild("SyncTestSystems")

		expect(sync(source, status, true).kind).toBe("changed")
		expect(ServerScriptService:FindFirstChild("SyncTestSystems")).toBe(before)
	end)

	for _, case in
		{
			{ name = "someone synced a different build", attribute = "Commit", value = string.rep("e", 40) },
			{ name = "the place switched channel", attribute = "Channel", value = "beta" },
			{ name = "the place switched repository", attribute = "Repo", value = "other/repo" },
			{
				name = "the place stopped accepting the build's ref",
				attribute = "AllowedRef",
				value = "refs/heads/beta",
			},
		}
	do
		it(`applies nothing if {case.name} since the check`, function()
			setUp()
			local source = fakeSource(Helpers.build({ { path = PATH } }))
			local status = Sync.check(game, source)
			local marker = Marker.findOrCreate(game)
			marker:SetAttribute(case.attribute, case.value)
			expect(sync(source, status).kind).toBe("changed")
			expect(ServerScriptService:FindFirstChild("SyncTestSystems")).toBeNil()
			expect(marker:GetAttribute(case.attribute)).toBe(case.value)
		end)
	end

	it("refuses a tampered download before touching the place", function()
		setUp()
		local rbxm, manifest = Helpers.build({ { path = PATH } })
		local tampered = buffer.create(buffer.len(rbxm))
		local source = fakeSource(tampered, manifest)
		expect(function()
			sync(source, Sync.check(game, source))
		end).toThrow("has sha256")
		expect(ServerScriptService:FindFirstChild("SyncTestSystems")).toBeNil()
		expect(Marker.read(Marker.find(game) :: Configuration).commit).toBeNil()
	end)
end)

describe("The sync lease", function()
	local function container(): Instance?
		return ServerScriptService:FindFirstChild("SyncTestSystems")
	end

	local function leaseOf(userId: number, secondsLeft: number)
		Marker.findOrCreate(game):SetAttribute("SyncLease", `{userId}:{os.time() + secondsLeft}`)
	end

	local function leaseAttribute(): any
		return Marker.findOrCreate(game):GetAttribute("SyncLease")
	end

	it("stops Sync now and Re-sync while someone else is syncing, and names them", function()
		setUp()
		local source = fakeSource(Helpers.build({ { path = PATH } }))
		leaseOf(OTHER, 30)
		local theirs = leaseAttribute()
		expect(sync(source, Sync.check(game, source))).toEqual({ kind = "leased", holder = OTHER })
		expect(container()).toBeNil()
		expect(leaseAttribute()).toBe(theirs)

		Marker.findOrCreate(game):SetAttribute("SyncLease", nil)
		sync(source, Sync.check(game, source))
		local synced = container()
		leaseOf(OTHER, 30)
		expect(sync(source, Sync.check(game, source), true)).toEqual({ kind = "leased", holder = OTHER })
		expect(container()).toBe(synced)
	end)

	for _, case in
		{
			{ name = "someone else's expired lease", userId = OTHER, secondsLeft = -1 },
			{ name = "our own lease, left by a Studio that crashed", userId = ME, secondsLeft = 30 },
		}
	do
		it(`takes over {case.name}`, function()
			setUp()
			local source = fakeSource(Helpers.build({ { path = PATH } }))
			leaseOf(case.userId, case.secondsLeft)
			expect(sync(source, Sync.check(game, source)).kind).toBe("applied")
			expect(leaseAttribute()).toBeNil()
		end)
	end

	it("applies nothing if someone else's sync lands while we wait for it", function()
		setUp()
		local source = fakeSource(Helpers.build({ { path = PATH } }))
		Lease.REPLICATION_SECONDS = 0.2
		task.delay(0.1, function()
			Marker.findOrCreate(game):SetAttribute("Commit", Helpers.COMMIT)
		end)
		expect(sync(source, Sync.check(game, source)).kind).toBe("alreadyApplied")
		expect(container()).toBeNil()
		expect(leaseAttribute()).toBeNil()
	end)

	it("is free again after a sync that failed", function()
		setUp()
		local source = fakeSource(Helpers.build({ { path = "ServerScriptService/Missing/Systems" } }))
		expect(function()
			sync(source, Sync.check(game, source))
		end).toThrow("the parent of container")
		expect(leaseAttribute()).toBeNil()
	end)

	it("stays with someone who took it over while we were applying", function()
		setUp()
		local marker = Marker.findOrCreate(game)
		local theirs = `{OTHER}:{os.time() + 60}`
		Lease.hold(marker, ME, function()
			marker:SetAttribute("SyncLease", theirs)
		end)
		expect(leaseAttribute()).toBe(theirs)
	end)

	-- Two Studios in Team Create, each with its own copy of the place. A marker change takes
	-- LATENCY to reach the server, and what the server has takes LATENCY to reach everyone, so
	-- if both change an attribute at once, both end up with the value that got there last.
	local LATENCY = 0.1

	local function studio()
		local services = { ServerStorage = Instance.new("Folder"), ServerScriptService = Instance.new("Folder") }
		return {
			FindFirstChild = function(_, name)
				return services[name]
			end,
			GetService = function(_, name)
				return services[name]
			end,
		} :: any
	end

	local function replicate(studios: { any })
		for _, from in studios do
			local marker = Marker.find(from) :: Configuration
			marker.AttributeChanged:Connect(function(name)
				local value = marker:GetAttribute(name)
				if from.known[name] == value then
					return -- it came from the server
				end
				from.known[name] = value
				task.delay(LATENCY * 2, function()
					for _, to in studios do
						to.known[name] = value;
						(Marker.find(to) :: Configuration):SetAttribute(name, value)
					end
				end)
			end)
		end
	end

	for _, case in
		{
			{ name = "at the same moment", apart = 0 },
			{ name = "before either sees the other's lease", apart = LATENCY * 1.5 },
			{ name = "once the first one's lease has arrived", apart = LATENCY * 3 },
		}
	do
		it(`lets exactly one of two Studios apply when both sync {case.name}`, function()
			Lease.REPLICATION_SECONDS = LATENCY * 5
			local source = fakeSource(Helpers.build({ { path = PATH } }))
			local studios = { studio(), studio() }
			for _, s in studios do
				Marker.configure(
					Marker.findOrCreate(s),
					{ repo = "o/r", channel = "dev-latest", allowedRef = "refs/heads/main" }
				)
				s.known = (Marker.find(s) :: Configuration):GetAttributes()
			end
			replicate(studios)

			local outcomes = {}
			for i, s in studios do
				task.delay((i - 1) * case.apart, function()
					local _, outcome = pcall(function()
						local status = Sync.check(s, source)
						return Sync.syncNow(s, source, status, { appliedBy = i, changeHistory = false })
					end)
					outcomes[i] = outcome
				end)
			end
			while outcomes[1] == nil or outcomes[2] == nil do
				task.wait()
			end

			local applied = if outcomes[1].kind == "applied" then 1 else 2
			local other = 3 - applied
			expect(outcomes[applied].kind).toBe("applied")
			expect(outcomes[other]).toEqual({ kind = "leased", holder = applied })
			expect(#studios[applied]:GetService("ServerScriptService"):GetChildren()).toBe(1)
			expect(#studios[other]:GetService("ServerScriptService"):GetChildren()).toBe(0)

			-- Both Studios then have the build's commit and a free lease.
			task.wait(LATENCY * 3)
			for _, s in studios do
				local state = Marker.read(Marker.find(s) :: Configuration)
				expect(state.commit).toBe(Helpers.COMMIT)
				expect(state.syncLease).toBeNil()
			end
		end)
	end

	-- 5,000 scripts.
	local function fillLarge(folder: Folder)
		for g = 1, 40 do
			local group = Instance.new("Folder")
			group.Name = `Group{g}`
			group.Parent = folder
			for m = 1, 125 do
				Helpers.module(group, `M{m}`, `return "{g}.{m}"`)
			end
		end
	end

	it("outlasts a large apply: nobody ever sees it free before the new commit", function()
		setUp()
		local source = fakeSource(Helpers.build({ { path = PATH, fill = fillLarge } }))
		local status = Sync.check(game, source)
		local marker = Marker.findOrCreate(game)
		-- Studio sends changes between frames, so this is what other collaborators can see.
		local secondsLeft = {}
		local watcher = task.spawn(function()
			while true do
				task.wait()
				local state = Marker.read(marker)
				if state.commit == nil then
					local lease = state.syncLease
					table.insert(secondsLeft, if lease then lease.expiry - os.time() else 0)
				end
			end
		end)
		Lease.REPLICATION_SECONDS = 0.2
		local expiresBy = os.time() + Lease.DURATION_SECONDS
		expect(sync(source, status).kind).toBe("applied")
		task.cancel(watcher)

		expect(#secondsLeft).toBeGreaterThan(0)
		expect(math.min(table.unpack(secondsLeft))).toBeGreaterThan(Lease.DURATION_SECONDS / 2)
		expect(expiresBy - os.time()).toBeGreaterThan(Lease.DURATION_SECONDS / 2)
	end)

	itStudio("leaves a sync one undo step, and undoing it doesn't bring the lease back", function()
		local ChangeHistoryService = game:GetService("ChangeHistoryService")
		setUp()
		ChangeHistoryService:SetWaypoint("test setup")
		local source = fakeSource(Helpers.build({ { path = PATH } }))
		Lease.REPLICATION_SECONDS = 0.1
		Sync.syncNow(game, source, Sync.check(game, source), { appliedBy = ME })
		expect(container()).never.toBeNil()

		ChangeHistoryService:Undo()
		task.wait()
		expect(container()).toBeNil()
		expect(Marker.read(Marker.findOrCreate(game)).commit).toBeNil()
		expect(leaseAttribute()).toBeNil()
	end)
end)
