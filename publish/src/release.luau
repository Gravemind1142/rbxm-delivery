--!strict
-- `rbxm-publish release` (spec §5.2): publishes a build to a rolling GitHub release.
--
-- Order of operations, chosen so a consumer polling mid-publish only ever sees something it
-- already refuses safely (a missing asset, or a build.json whose hash doesn't match):
--   1. Verify the build locally and check its ref is allowed. No network before this.
--   2. If the channel's tag already points at a newer commit, skip (an older run finished late).
--   3. Get or create the release; upload both files under temporary names.
--   4. For each file: delete the old asset, rename the new one into place.
--   5. Update the release body, then move the tag, so the tag reflects what's published.
--
-- The release body also records the channel's latest builds (spec §4.3), so that a consumer can tell
-- how many of them a place is behind.

local github = require("./github")
local manifest = require("./manifest")
local verify = require("./verify")

export type Options = {
	dir: string,
	channel: string,
	allowedRefs: { string },
	client: github.Client,
	log: ((string) -> ())?,
}

export type Result = {
	published: boolean,
	reason: string?,
	releaseUrl: string?,
	manifest: manifest.Manifest,
}

local UPLOADING_SUFFIX = ".uploading"

-- How many builds the release body records. GitHub allows 125,000 characters; this takes about 4,100.
local MAX_BUILDS = 100

local release = {}

function release.validateChannel(channel: string)
	if
		channel == ""
		or not string.match(channel, "^[%w%-%._/]+$")
		or string.sub(channel, 1, 5) == "refs/"
		or string.find(channel, "..", 1, true)
		or string.sub(channel, 1, 1) == "/"
		or string.sub(channel, -1) == "/"
	then
		error(`channel '{channel}' is not a valid tag name (e.g. dev-latest)`, 0)
	end
end

-- The channel's latest builds as commits, newest first and each once, or nil if `body` doesn't
-- record them: an older rbxm-publish wrote it, or someone edited it.
local function recordedBuilds(body: string): { string }?
	local record = string.match(body, "<!%-%- rbxm%-publish:builds ([^\n]-) %-%->")
	if record == nil then
		return nil
	end
	local builds = string.split(record, " ")
	for i, build in builds do
		if
			not string.match(build, "^[0-9a-f]+$")
			or (#build ~= 40 and #build ~= 64)
			or table.find(builds, build) ~= i
		then
			return nil
		end
	end
	return builds
end

-- `builds` with `commit` as the newest.
local function withBuild(builds: { string }, commit: string): { string }
	local updated = { commit }
	for _, build in builds do
		if build ~= commit and #updated < MAX_BUILDS then
			table.insert(updated, build)
		end
	end
	return updated
end

function release.body(channel: string, m: manifest.Manifest, builds: { string }): string
	return table.concat({
		`Rolling channel \`{channel}\`, published by rbxm-publish. Its assets are replaced on every publish.`,
		"",
		`- Commit: {m.commit}`,
		`- Ref: {m.ref}`,
		`- Built: {m.builtAt}`,
		"",
		`<!-- rbxm-publish:builds {table.concat(builds, " ")} -->`,
		"",
	}, "\n")
end

function release.run(options: Options): Result
	local log = options.log or function(_: string) end
	release.validateChannel(options.channel)
	if #options.allowedRefs == 0 then
		error("at least one --allowed-ref is required", 0)
	end

	local build = verify.run({ dir = options.dir })
	local m = build.manifest
	if not table.find(options.allowedRefs, m.ref) then
		error(`refusing to release a build of '{m.ref}': allowed refs are {table.concat(options.allowedRefs, ", ")}`, 0)
	end

	local client = options.client
	local channel = options.channel

	-- Never move the channel backwards.
	local published = client:getTagCommit(channel)
	if published and published ~= m.commit then
		local relation = client:compare(published, m.commit)
		if relation == "behind" then
			local reason = `{channel} already has {published}, which is newer than {m.commit}`
			log(`skipping: {reason}`)
			return { published = false, reason = reason, manifest = m }
		elseif relation == "diverged" then
			log(`warning: {m.commit} is not a descendant of {published} (history rewritten?); publishing anyway`)
		elseif relation == nil then
			log(`warning: GitHub can't compare {published} with {m.commit}; publishing anyway`)
		end
	end

	local target = client:getReleaseByTag(channel)
	local recorded = if target then recordedBuilds(target.body) else nil
	-- A release without a record still has one build we know of: the one its tag points at.
	local before = recorded or (if target and published then { published } else {})
	local body = release.body(channel, m, withBuild(before, m.commit))
	if target == nil then
		if published == nil then
			log(`creating tag {channel} at {m.commit}`)
			client:createTag(channel, m.commit)
			published = m.commit
		end
		log(`creating release {channel}`)
		target = client:createRelease(channel, channel, body)
	end
	local rel = target :: github.Release

	local files = {
		{ name = manifest.ARTIFACT_NAME, contents = build.artifact, contentType = "application/octet-stream" },
		{ name = manifest.MANIFEST_NAME, contents = build.manifestSource, contentType = "application/json" },
	}

	-- Clear temporary assets left by an interrupted run.
	for _, asset in rel.assets do
		for _, file in files do
			if asset.name == file.name .. UPLOADING_SUFFIX then
				client:deleteAsset(asset.id)
			end
		end
	end

	local uploaded: { [string]: github.Asset } = {}
	for _, file in files do
		log(`uploading {file.name} ({#file.contents} bytes)`)
		uploaded[file.name] = client:uploadAsset(rel, file.name .. UPLOADING_SUFFIX, file.contents, file.contentType)
	end

	for _, file in files do
		for _, asset in rel.assets do
			if asset.name == file.name then
				client:deleteAsset(asset.id)
			end
		end
		client:renameAsset(uploaded[file.name].id, file.name)
	end

	client:updateRelease(rel.id, channel, body)
	if published ~= m.commit then
		log(`moving tag {channel} to {m.commit}`)
		client:moveTag(channel, m.commit)
	end

	return { published = true, releaseUrl = rel.htmlUrl, manifest = m }
end

return release
