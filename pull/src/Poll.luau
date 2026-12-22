--!strict
-- Automatic syncing (spec §6.7): who applies new builds, how often to check the channel, and
-- what to do about each check. Pure functions; init.server.luau acts on them.

local Lease = require(script.Parent.Lease)
local Sync = require(script.Parent.Sync)

local Marker = require(script.Parent.Apply.Marker)

local Poll = {}

-- GitHub allows 60 requests an hour from an IP address without a token, and counts checks that
-- find nothing new. Every 180 s is 20 an hour.
Poll.MIN_INTERVAL_SECONDS = 60
Poll.MIN_INTERVAL_SECONDS_WITHOUT_TOKEN = 180

-- How long to leave a build alone after it failed to apply. Each attempt downloads it again,
-- and most failures need someone to change the place or publish another build.
Poll.RETRY_SECONDS = 600

-- What this Studio sees when it decides.
export type Situation = {
	state: Marker.State?, -- from the marker
	playtest: boolean,
	me: number, -- this user's ID
	present: { number }, -- user IDs in `Players`
	now: number, -- unix seconds
	last: Sync.Status?, -- from the last check
	failed: { commit: string, at: number }?, -- the last build that failed to apply here
}

export type Decision =
	{ kind: "skip", reason: "playtest" | "notSetUp" | "unchanged" }
	| { kind: "fetch", etag: string? } -- ask the channel, then decide again with its answer
	| { kind: "show", status: Sync.Status }
	| { kind: "stalled", status: Sync.Status, reason: string } -- it's up to this user, who can't
	| { kind: "apply", status: Sync.Status }

-- Who applies new builds: the first of `owners` who is here. This user always is, even though
-- `Players` is empty outside Team Create.
function Poll.activeOwner(owners: { number }, present: { number }, me: number): number?
	for _, owner in owners do
		if owner == me or table.find(present, owner) then
			return owner
		end
	end
	return nil
end

local function isActiveOwner(situation: Situation): boolean
	local owners = if situation.state then situation.state.owners else {}
	return Poll.activeOwner(owners, situation.present, situation.me) == situation.me
end

-- What to tell this user if nobody gets new builds because their plugin can't apply them.
function Poll.stall(situation: Situation, status: Sync.Status): string?
	return if Sync.isProblem(status) and isActiveOwner(situation)
		then `You are the active sync owner, but this plugin can't sync. {status.message}`
		else nil
end

local function conclude(situation: Situation, status: Sync.Status): Decision
	local stall = Poll.stall(situation, status)
	if stall then
		return { kind = "stalled", status = status, reason = stall }
	end
	if status.canSync and status.state and status.release and isActiveOwner(situation) then
		local holder = Lease.holder(status.state.syncLease, situation.now)
		local failed = situation.failed
		local waiting = failed ~= nil
			and failed.commit == status.release.manifest.commit
			and situation.now < failed.at + Poll.RETRY_SECONDS
		if not waiting and (holder == nil or holder == situation.me) then
			return { kind = "apply", status = status }
		end
	end
	return { kind = "show", status = status }
end

-- What one check should do. Call it without `fetched` first. If it returns `fetch`, call it
-- again with what the channel answered.
function Poll.decide(situation: Situation, fetched: Sync.Fetched?): Decision
	if situation.playtest then
		return { kind = "skip", reason = "playtest" }
	end
	local blocked = Sync.localStatus(situation.state)
	if blocked then
		return if blocked.kind == "notSetUp"
			then { kind = "skip", reason = "notSetUp" }
			else conclude(situation, blocked)
	end
	local state = situation.state :: Marker.State

	if fetched == nil then
		local known = Sync.knownRelease(situation.last, state)
		if known and conclude(situation, Sync.releaseStatus(state, known)).kind == "apply" then
			-- This user may have become the active owner since that release was fetched, or an
			-- attempt to apply it may have found the lease taken. "Unchanged" would hide that
			-- there is work to do, so ask for the whole release.
			return { kind = "fetch" }
		end
		return { kind = "fetch", etag = known and known.etag }
	elseif fetched.kind == "unchanged" then
		return { kind = "skip", reason = "unchanged" }
	elseif fetched.kind == "failed" then
		return conclude(situation, Sync.failedStatus(state, fetched.message))
	end
	return conclude(situation, Sync.releaseStatus(state, fetched.release))
end

-- Seconds between checks for a place set to `intervalSeconds`.
function Poll.interval(intervalSeconds: number, hasToken: boolean): number
	return math.max(
		intervalSeconds,
		if hasToken then Poll.MIN_INTERVAL_SECONDS else Poll.MIN_INTERVAL_SECONDS_WITHOUT_TOKEN
	)
end

return Poll
