--!strict
-- Decides what the plugin shows and whether Sync now or Re-sync may run (spec §6.3, §6.5),
-- and runs them.

local Apply = require(script.Parent.Apply)
local GitHub = require(script.Parent.GitHubSource)
local Lease = require(script.Parent.Lease)

local Marker = require(script.Parent.Apply.Marker)

export type Kind =
	"notSetUp" -- no marker, or it lacks Repo/Channel/AllowedRef
	| "readOnly" -- the marker was written by a newer protocol: update the plugin
	| "error" -- couldn't fetch or read the release
	| "refused" -- the build can't be applied (unknown schema, wrong ref)
	| "upToDate"
	| "behind"

export type Status = {
	kind: Kind,
	message: string,
	canSync: boolean,
	-- Up to date, but the build can be applied again to discard Studio edits to managed code.
	canResync: boolean?,
	state: Marker.State?,
	release: GitHub.Release?,
}

-- Anything with GitHub's getManifest/getArtifact shape.
export type Source = {
	getManifest: (self: any, etag: string?) -> GitHub.ManifestResult,
	getArtifact: (self: any, release: GitHub.Release) -> buffer,
}

-- What the source answered about a channel. A failure is data here, for the widget to show.
export type Fetched =
	{ kind: "release", release: GitHub.Release }
	| { kind: "unchanged" } -- still the release whose ETag was sent
	| { kind: "failed", message: string }

local Sync = {}

local function short(commit: string?): string
	return if commit then string.sub(commit, 1, 7) else "nothing"
end

-- How many builds the channel has published since `commit`. Nil if the release doesn't say, or
-- doesn't list `commit`.
local function buildsBehind(release: GitHub.Release, commit: string?): number?
	local position = if release.builds and commit then table.find(release.builds, commit) else nil
	return if position then position - 1 else nil
end

-- Status from the marker alone, before asking the source anything.
function Sync.localStatus(state: Marker.State?): Status?
	if state == nil or state.repo == nil or state.channel == nil or state.allowedRef == nil then
		return {
			kind = "notSetUp",
			message = "rbxm-pull isn't set up in this place.",
			canSync = false,
			state = state,
		}
	end
	if not Marker.canWrite(state) then
		return {
			kind = "readOnly",
			message = `This place was synced by a newer rbxm-pull (protocol {state.protocol}). `
				.. "Update rbxm-pull in Manage Plugins.",
			canSync = false,
			state = state,
		}
	end
	return nil
end

-- Status for a release fetched from the source.
function Sync.releaseStatus(state: Marker.State, release: GitHub.Release): Status
	local manifest = release.manifest
	if manifest.ref ~= state.allowedRef then
		return {
			kind = "refused",
			message = `The channel's build is from {manifest.ref}, but this place only accepts {state.allowedRef}.`,
			canSync = false,
			state = state,
			release = release,
		}
	end
	if manifest.commit == state.commit then
		return {
			kind = "upToDate",
			message = "Up to date.",
			canSync = false,
			canResync = true,
			state = state,
			release = release,
		}
	end
	local count = buildsBehind(release, state.commit)
	local by = if count then ` by {count} {if count == 1 then "build" else "builds"}` else ""
	return {
		kind = "behind",
		message = `Dev is behind{by}: {short(state.commit)} → {short(manifest.commit)}.`,
		canSync = true,
		state = state,
		release = release,
	}
end

-- Status when the source couldn't give us a release.
function Sync.failedStatus(state: Marker.State, message: string): Status
	local refused = string.find(message, Apply.Manifest.UNKNOWN_SCHEMA, 1, true) ~= nil
	return {
		kind = if refused then "refused" else "error",
		message = if refused
			then `The channel's build needs a newer rbxm-pull ({message}). Update rbxm-pull in Manage Plugins.`
			else message,
		canSync = false,
		state = state,
	}
end

-- Whether `status` says that this plugin can't sync the place.
function Sync.isProblem(status: Status): boolean
	return status.kind == "error" or status.kind == "refused" or status.kind == "readOnly"
end

local function sameChannel(a: Marker.State, b: Marker.State): boolean
	return a.repo == b.repo and a.channel == b.channel
end

-- The release `last` found, if a marker in `state` still follows the channel it came from.
function Sync.knownRelease(last: Status?, state: Marker.State): GitHub.Release?
	return if last and last.state and sameChannel(last.state, state) then last.release else nil
end

-- What `status` becomes for a marker that is now in `state`, without asking the source. Nil if
-- only the source can tell: the marker follows another channel, or someone synced a build that
-- `status` doesn't know and that may be newer than the one it found.
function Sync.follow(status: Status?, state: Marker.State?): Status?
	local blocked = Sync.localStatus(state)
	if blocked then
		return blocked
	end
	local now = state :: Marker.State
	local before = status and status.state
	if status == nil or before == nil or status.kind == "readOnly" or not sameChannel(before, now) then
		return nil
	end
	local release = status.release
	if release == nil then
		return status
	elseif now.commit ~= before.commit and now.commit ~= release.manifest.commit then
		return nil
	end
	return Sync.releaseStatus(now, release)
end

-- Asks the source for its release, or whether it changed since `etag`. Never errors.
function Sync.fetch(source: Source, etag: string?): Fetched
	local ok, result = pcall(function(): any
		return source:getManifest(etag)
	end)
	if not ok then
		return { kind = "failed", message = tostring(result) }
	end
	return if result.unchanged then { kind = "unchanged" } else { kind = "release", release = result.release }
end

-- Full status: marker, then the source. Never errors; failures become `error`/`refused`.
-- `last` is the previous status, so that an unchanged release isn't fetched again.
function Sync.check(dataModel: Instance, source: Source, last: Status?): Status
	local marker = Marker.find(dataModel)
	local state = if marker then Marker.read(marker) else nil
	local early = Sync.localStatus(state)
	if early then
		return early
	end
	local now = state :: Marker.State

	local known = Sync.knownRelease(last, now)
	local fetched = Sync.fetch(source, known and known.etag)
	if fetched.kind == "failed" then
		return Sync.failedStatus(now, fetched.message)
	end
	return Sync.releaseStatus(now, if fetched.kind == "release" then fetched.release else known :: GitHub.Release)
end

export type SyncOptions = {
	-- User ID of whoever is syncing. They hold the lease and become the marker's AppliedBy.
	appliedBy: number,
	changeHistory: boolean?,
	-- Re-apply the build the place already has (status.canResync), replacing managed
	-- containers to discard Studio edits to them.
	resync: boolean?,
}

-- What a sync did. Failures are errors instead.
export type Outcome =
	{ kind: "applied", result: Apply.Result }
	| { kind: "alreadyApplied" } -- someone else applied this build since `status`
	| { kind: "leased", holder: number } -- this other user is applying, so nothing was done
	| { kind: "changed" } -- the marker changed since `status`, so nothing was done

-- The marker and its state. Errors if this plugin may not write to it.
local function writableMarker(dataModel: Instance): (Configuration, Marker.State)
	local marker = Marker.find(dataModel)
	local state = if marker then Marker.read(marker) else nil
	local blocked = Sync.localStatus(state)
	if blocked then
		error(blocked.message, 0)
	end
	return marker :: Configuration, state :: Marker.State
end

-- Downloads and verifies the release `status` describes, then applies it while holding the
-- sync lease. Reads the marker again once it has the lease, so it never applies a build twice,
-- rolls back one that someone else synced meanwhile, or applies from a channel the place left.
function Sync.syncNow(dataModel: Instance, source: Source, status: Status, options: SyncOptions): Outcome
	local allowed = if options.resync then status.canResync == true else status.canSync
	if not allowed or status.release == nil then
		error(if options.resync and status.canSync then "the place is behind: use Sync now" else status.message, 0)
	end
	local release = status.release :: GitHub.Release

	local rbxm = source:getArtifact(release)
	Apply.verify(rbxm, release.manifest)

	local marker = writableMarker(dataModel)
	local holder, outcome = Lease.hold(marker, options.appliedBy, function(): Outcome
		local _, state = writableMarker(dataModel)
		local current = Sync.follow(status, state)
		if current and current.kind == "upToDate" and not options.resync then
			return { kind = "alreadyApplied" }
		elseif current == nil or not (if options.resync then current.canResync else current.canSync) then
			return { kind = "changed" }
		end
		return {
			kind = "applied",
			result = Apply.apply(dataModel, rbxm, release.manifest, {
				appliedBy = options.appliedBy,
				changeHistory = if options.changeHistory == nil then true else options.changeHistory,
			}),
		}
	end)
	return if holder then { kind = "leased", holder = holder } else outcome :: Outcome
end

return Sync
