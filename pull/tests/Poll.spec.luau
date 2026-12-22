-- The rules of automatic syncing. Plugin.spec has what they do in Studio.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, it, expect = JestGlobals.describe, JestGlobals.it, JestGlobals.expect

local Manifest = require(ReplicatedStorage.RbxmPull.Apply.Manifest)
local Marker = require(ReplicatedStorage.RbxmPull.Apply.Marker)
local Poll = require(ReplicatedStorage.RbxmPull.Poll)
local Sync = require(ReplicatedStorage.RbxmPull.Sync)

local ME, FIRST, OTHER = 7, 8, 9
local NOW = 1795000000
local OLD, NEW = string.rep("a", 40), string.rep("b", 40)
local MAIN = "refs/heads/main"

local function with(base: any, changes: any?): any
	local copy = table.clone(base)
	for key, value in changes or {} do
		copy[key] = value
	end
	return copy
end

-- A place that is behind, where this user is the active owner.
local STATE: Marker.State = {
	repo = "o/r",
	channel = "dev-latest",
	allowedRef = MAIN,
	owners = { FIRST, ME },
	intervalSeconds = 180,
	commit = OLD,
	protocol = Marker.PROTOCOL,
	containers = {},
}
local SITUATION: Poll.Situation = { state = STATE, playtest = false, me = ME, present = { ME, OTHER }, now = NOW }

local function release(commit: string, ref: string?): any
	return {
		manifest = {
			schemaVersion = 1,
			commit = commit,
			ref = ref or MAIN,
			builtAt = "2026-11-22T10:15:00Z",
			artifact = { size = 1, sha256 = string.rep("0", 64) },
			containers = { "ReplicatedStorage/Systems" },
		},
		artifactAssetId = 1,
		etag = `"{commit}"`,
	}
end

local function answered(commit: string, ref: string?): Sync.Fetched
	return { kind = "release", release = release(commit, ref) }
end

describe("Poll.activeOwner", function()
	it("is the first owner who is here, whatever order people joined in", function()
		expect(Poll.activeOwner({ FIRST, ME, OTHER }, { OTHER, ME, FIRST }, ME)).toBe(FIRST)
		expect(Poll.activeOwner({ FIRST, ME, OTHER }, { OTHER, ME }, ME)).toBe(ME)
	end)

	it("is the same for everyone in the session", function()
		for _, me in { FIRST, ME, OTHER } do
			expect(Poll.activeOwner({ OTHER, FIRST }, { ME, FIRST, OTHER }, me)).toBe(OTHER)
		end
	end)

	it("can be this user when Players is empty, as outside Team Create", function()
		expect(Poll.activeOwner({ FIRST, ME }, {}, ME)).toBe(ME)
	end)

	it("is nobody if no owner is here, or there are none", function()
		expect(Poll.activeOwner({ FIRST }, { ME, OTHER }, ME)).toBeNil()
		expect(Poll.activeOwner({}, { ME, OTHER }, ME)).toBeNil()
	end)
end)

describe("Before asking the channel, a poll", function()
	it("skips a playtest and a place that isn't set up", function()
		expect(Poll.decide(with(SITUATION, { playtest = true }))).toEqual({ kind = "skip", reason = "playtest" })
		expect(Poll.decide({ playtest = false, me = ME, present = {}, now = NOW } :: any)).toEqual({
			kind = "skip",
			reason = "notSetUp",
		})
	end)

	it("sends the last release's ETag if there is nothing to apply", function()
		local upToDate = with(SITUATION, { last = Sync.releaseStatus(with(STATE, { commit = NEW }), release(NEW)) })
		upToDate.state = with(STATE, { commit = NEW })
		expect(Poll.decide(upToDate)).toEqual({ kind = "fetch", etag = `"{NEW}"` })

		local notMyTurn = with(SITUATION, { last = Sync.releaseStatus(STATE, release(NEW)), present = { FIRST } })
		expect(Poll.decide(notMyTurn)).toEqual({ kind = "fetch", etag = `"{NEW}"` })
	end)

	it("asks for the whole release if it is already this user's turn to apply it", function()
		local behind = with(SITUATION, { last = Sync.releaseStatus(STATE, release(NEW)) })
		expect(Poll.decide(behind)).toEqual({ kind = "fetch" })
	end)

	it("asks for the whole release if the last one came from another channel", function()
		local other = with(STATE, { channel = "beta" })
		local notMyTurn = with(SITUATION, { last = Sync.releaseStatus(other, release(NEW)), present = { FIRST } })
		expect(Poll.decide(notMyTurn)).toEqual({ kind = "fetch" })
	end)
end)

describe("Once the channel has answered, a poll", function()
	local cases: {
		{
			name: string,
			kind: string,
			state: any?,
			situation: any?,
			fetched: Sync.Fetched?,
			status: string?,
			says: string?,
		}
	} =
		{
			{ name = "applies a new build", kind = "apply", status = "behind" },
			{ name = "applies it outside Team Create", kind = "apply", situation = { present = {} } },
			{ name = "applies a place's first build", kind = "apply", state = { commit = false } },
			{
				name = "leaves it to an owner with a higher priority",
				kind = "show",
				status = "behind",
				situation = { present = { FIRST, ME } },
			},
			{
				name = "only shows it to someone who isn't an owner",
				kind = "show",
				status = "behind",
				situation = { me = OTHER },
			},
			{
				name = "only shows it in a place without owners",
				kind = "show",
				status = "behind",
				state = { owners = {} },
			},
			{
				name = "has nothing to apply when up to date",
				kind = "show",
				status = "upToDate",
				fetched = answered(OLD),
			},
			{ name = "stops at an unchanged release", kind = "skip", fetched = { kind = "unchanged" } },
			{
				name = "stops if a playtest started meanwhile",
				kind = "skip",
				situation = { playtest = true },
			},
			{
				name = "waits for someone else's sync",
				kind = "show",
				status = "behind",
				state = { syncLease = { holder = OTHER, expiry = NOW + 1 } },
			},
			{
				name = "doesn't wait for a lease that expired",
				kind = "apply",
				state = { syncLease = { holder = OTHER, expiry = NOW } },
			},
			{
				name = "doesn't wait for this user's own lease",
				kind = "apply",
				state = { syncLease = { holder = ME, expiry = NOW + 1 } },
			},
			{
				name = "leaves a build that just failed to apply alone",
				kind = "show",
				status = "behind",
				situation = { failed = { commit = NEW, at = NOW - Poll.RETRY_SECONDS + 1 } },
			},
			{
				name = "tries that build again later",
				kind = "apply",
				situation = { failed = { commit = NEW, at = NOW - Poll.RETRY_SECONDS } },
			},
			{
				name = "applies a newer build than the one that failed",
				kind = "apply",
				situation = { failed = { commit = OLD, at = NOW } },
			},
			{
				name = "stalls on a build from another ref",
				kind = "stalled",
				status = "refused",
				fetched = answered(NEW, "refs/heads/wip"),
				says = "only accepts refs/heads/main",
			},
			{
				name = "stalls on an unknown schema version",
				kind = "stalled",
				status = "refused",
				fetched = { kind = "failed", message = `{Manifest.UNKNOWN_SCHEMA} 2` },
				says = "Update rbxm-pull",
			},
			{
				name = "stalls if it can't read the channel",
				kind = "stalled",
				status = "error",
				fetched = { kind = "failed", message = "a private repo needs a GitHub token" },
				says = "a private repo needs a GitHub token",
			},
			{
				name = "stalls on a marker from a newer protocol",
				kind = "stalled",
				status = "readOnly",
				state = { protocol = Marker.PROTOCOL + 1 },
				says = "Update rbxm-pull",
			},
			{
				name = "doesn't call it a stall for anyone but the active owner",
				kind = "show",
				status = "refused",
				situation = { present = { FIRST } },
				fetched = answered(NEW, "refs/heads/wip"),
			},
		}
	for _, case in cases do
		it(case.name, function()
			local state = with(STATE, case.state)
			if state.commit == false then
				state.commit = nil
			end
			local decision = Poll.decide(
				with(with(SITUATION, { state = state }), case.situation),
				case.fetched or answered(NEW)
			) :: any
			expect(decision.kind).toBe(case.kind)
			if case.status then
				expect(decision.status.kind).toBe(case.status)
			end
			if case.says then
				expect(decision.reason).toContain("You are the active sync owner")
				expect(decision.reason).toContain(case.says)
			end
		end)
	end

	it("applies the release that was just fetched, not the last one shown", function()
		local shownBefore = with(SITUATION, { last = Sync.releaseStatus(STATE, release(string.rep("c", 40))) })
		local decision = Poll.decide(shownBefore, answered(NEW)) :: any
		expect(decision.kind).toBe("apply")
		expect(decision.status.release.manifest.commit).toBe(NEW)
	end)
end)

describe("Poll.interval", function()
	it("is the place's setting, within what GitHub allows", function()
		expect(Poll.interval(300, true)).toBe(300)
		expect(Poll.interval(300, false)).toBe(300)
		expect(Poll.interval(1, true)).toBe(60)
		-- 60 requests an hour, shared by everyone behind the same IP address.
		expect(3600 / Poll.interval(1, false)).toBeLessThanOrEqual(20)
	end)
end)
