--!strict
-- rbxm-pull: Studio plugin that pulls a build from a GitHub release channel and applies it.
-- See docs/spec.md §6. Syncs on demand (Sync now), and without being asked if this user is the
-- active owner.

local ChangeHistoryService = game:GetService("ChangeHistoryService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local StudioService = game:GetService("StudioService")

local CreatorStore = require(script.CreatorStore)
local Format = require(script.Format)
local GitHubSource = require(script.GitHubSource)
local Poll = require(script.Poll)
local Settings = require(script.Settings)
local Sync = require(script.Sync)
local Toolbar = require(script.Toolbar)
local Widget = require(script.Widget)

local Marker = require(script.Apply.Marker)

local plugin: Plugin = plugin

-- Tokens are per user and per repo, in plugin settings: never stored in the place (spec §8).
local function tokenKey(repo: string): string
	return `token:{repo}`
end

local function getToken(repo: string?): string?
	if repo == nil then
		return nil
	end
	local token = plugin:GetSetting(tokenKey(repo))
	return if typeof(token) == "string" and token ~= "" then token else nil
end

local toolbar = plugin:CreateToolbar("rbxm-pull")
local toggle = toolbar:CreateButton(
	"rbxm-pull",
	"Pull builds from GitHub into this place. The icon shows if it is up to date (tick), behind (triangle) "
		.. "or can't sync (cross).",
	""
)
toggle.ClickableWhenViewportHidden = true

local gui = plugin:CreateDockWidgetPluginGui(
	"RbxmPull",
	DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Right, false, false, 320, 260, 260, 180)
)
gui.Title = "rbxm-pull"
gui.Name = "RbxmPull"

local status: Sync.Status? = nil
local busy = false -- a check or sync is in flight
local syncing = false
-- Re-sync discards Studio edits to managed code, so it takes a second click to confirm.
local confirmingResync = false
-- When the last poll started (os.clock), or nil if one is due.
local lastPoll: number? = nil
-- The last build that failed to apply here, and when (unix seconds).
local failed: { commit: string, at: number }? = nil
local view: Widget.View

local function currentState(): Marker.State?
	local marker = Marker.find(game)
	return if marker then Marker.read(marker) else nil
end

local function sourceFor(state: Marker.State): GitHubSource.Source
	return GitHubSource.new({
		repo = state.repo :: string,
		channel = state.channel :: string,
		token = getToken(state.repo),
	})
end

-- What Poll decides from.
local function situation(state: Marker.State?): Poll.Situation
	local present = {}
	for _, player in Players:GetPlayers() do
		table.insert(present, player.UserId)
	end
	return {
		state = state,
		playtest = RunService:IsRunning(),
		me = StudioService:GetUserId(),
		present = present,
		now = os.time(),
		last = status,
		failed = failed,
	}
end

-- What the settings fields show for a marker's state, with defaults for what it doesn't set.
local function settingsValues(state: Marker.State?): Widget.SettingsValues
	return {
		repo = if state and state.repo then state.repo else "",
		channel = if state and state.channel then state.channel else "dev-latest",
		allowedRef = if state and state.allowedRef then state.allowedRef else "refs/heads/main",
		owners = if state then table.concat(state.owners, ", ") else "",
		intervalSeconds = tostring(if state then state.intervalSeconds else Marker.DEFAULT_INTERVAL_SECONDS),
		hasToken = getToken(state and state.repo) ~= nil,
		userId = StudioService:GetUserId(),
	}
end

local function render()
	local state = currentState()
	local manifest = if status and status.release then status.release.manifest else nil
	view.setStatus(
		Format.statusLine(state, manifest, os.time()),
		if status then Poll.stall(situation(state), status) or status.message else "Checking…",
		status ~= nil and Sync.isProblem(status)
	)
	toggle.Icon = Toolbar.icon(Toolbar.state(status), (settings() :: any).Studio.Theme.Name)
	view.setSyncEnabled(not busy and status ~= nil and status.canSync, if syncing then "Syncing…" else nil)
	local canResync = status ~= nil and status.canResync == true
	if not canResync then
		confirmingResync = false
	end
	view.setResync(
		canResync and (not busy or syncing),
		if syncing then "Re-syncing…" elseif confirmingResync then "Confirm re-sync" else nil
	)
	view.setCommitUrl(
		if state and state.repo and manifest then `https://github.com/{state.repo}/commit/{manifest.commit}` else nil
	)
	view.setSettingsEditable(state == nil or Marker.canWrite(state))
	view.fillSettings(settingsValues(state))
	if status and status.kind == "notSetUp" then
		view.showSettings()
	end
end

-- The widget only keeps the last result, so problems also go to Output.
local function reportProblem(text: string)
	warn(`[rbxm-pull] {text}`)
	view.setLastResult(text, true)
end

local function userName(userId: number): string
	local ok, name = pcall(Players.GetNameFromUserIdAsync, Players, userId)
	return if ok then name else `user {userId}`
end

local onMarkerChanged: () -> ()

local function check()
	if busy then
		return
	end
	busy = true
	render()
	task.spawn(function()
		local state = currentState()
		local early = Sync.localStatus(state)
		if early then
			status = early
		else
			local ok, source = pcall(sourceFor, state :: Marker.State)
			status = if ok
				then Sync.check(game, source, status)
				else Sync.failedStatus(state :: Marker.State, tostring(source))
		end
		busy = false
		onMarkerChanged() -- it may have, while the source was answering
	end)
end

local MODES = {
	sync = { verb = "Sync", done = "Synced" },
	resync = { verb = "Re-sync", done = "Re-synced" },
	auto = { verb = "Auto-sync", done = "Auto-synced" },
}

local function apply(mode: "sync" | "resync" | "auto")
	if RunService:IsRunning() then
		reportProblem("Stop the playtest first: rbxm-pull never applies during a playtest.")
		return
	end
	local applying = status :: Sync.Status
	busy = true
	syncing = true
	confirmingResync = false
	render()
	task.spawn(function()
		local ok, outcome = pcall(function()
			return Sync.syncNow(game, sourceFor(applying.state :: Marker.State), applying, {
				appliedBy = StudioService:GetUserId(),
				resync = mode == "resync",
			})
		end)
		local verb = MODES[mode].verb
		if not ok then
			failed = { commit = (applying.release :: GitHubSource.Release).manifest.commit, at = os.time() }
			reportProblem(`{verb} failed: {outcome}`)
		elseif outcome.kind == "applied" then
			local summary = Format.result(outcome.result, MODES[mode].done)
			print(`[rbxm-pull] {summary}`)
			view.setLastResult(summary, false)
		elseif mode ~= "auto" then
			-- Nobody is waiting for an automatic sync, so it says nothing. The next poll looks again.
			if outcome.kind == "leased" then
				reportProblem(
					`{verb} didn't run: {userName(outcome.holder)} is syncing this place. Try again in a minute.`
				)
			elseif outcome.kind == "changed" then
				reportProblem(
					`{verb} didn't run: the place's build or channel changed since the last check. Try again.`
				)
			else
				view.setLastResult("Already synced by someone else.", false)
			end
		end
		busy = false
		syncing = false
		check()
	end)
end

local function syncNow()
	if busy or status == nil or not status.canSync then
		return
	end
	apply("sync")
end

local function resync()
	if busy or status == nil or not status.canResync then
		return
	end
	if not confirmingResync then
		confirmingResync = true
		local manifest = (status.release :: GitHubSource.Release).manifest
		view.setLastResult(
			`Re-sync replaces every managed container with build {string.sub(manifest.commit, 1, 7)}, `
				.. "discarding Studio edits to them. Click Confirm re-sync to go ahead (Ctrl+Z undoes it).",
			false
		)
		render()
		return
	end
	apply("resync")
end

local function saveSettings(typed: Settings.Typed)
	local settings, problem = Settings.parse(typed)
	if settings == nil then
		reportProblem(problem :: string)
		return
	end

	local state = currentState()
	if state and not Marker.canWrite(state) then
		reportProblem("This place's settings belong to a newer rbxm-pull. Update rbxm-pull first.")
		return
	end
	if typed.token then
		plugin:SetSetting(tokenKey(settings.repo), typed.token)
	end

	local recording = ChangeHistoryService:TryBeginRecording("rbxm-pull: settings")
	Marker.configure(Marker.findOrCreate(game), settings)
	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end
	view.settingsSaved()
	view.setLastResult("Settings saved.", false)
	status = nil
	lastPoll = nil -- they may make this user the active owner
	check()
end

view = Widget.mount(gui, {
	onCheck = check,
	onSync = syncNow,
	onResync = resync,
	onOpenSettings = render,
	onSaveSettings = saveSettings,
})

toggle.Click:Connect(function()
	gui.Enabled = not gui.Enabled
end)
gui:GetPropertyChangedSignal("Enabled"):Connect(function()
	toggle:SetActive(gui.Enabled)
	if gui.Enabled then
		check()
	end
end)

-- Brings the status in line with the marker after another collaborator synced or changed the
-- settings. It asks the channel only if what we know about it doesn't cover the change.
function onMarkerChanged()
	if not busy then
		status = Sync.follow(status, currentState())
		if status == nil then
			check()
			return
		end
	end
	render()
end

local watched: RBXScriptConnection? = nil
local function watchMarker()
	if watched then
		watched:Disconnect()
		watched = nil
	end
	local marker = Marker.find(game)
	if marker then
		watched = marker.AttributeChanged:Connect(onMarkerChanged)
	end
end
local markerAdded = game:GetService("ServerStorage").ChildAdded:Connect(function(child)
	if child.Name == Marker.NAME then
		watchMarker()
		onMarkerChanged()
	end
end)
watchMarker()

local loggedStall: string? = nil

-- Checks the channel and, if this user is the active owner, applies a new build.
local function poll()
	local state = currentState()
	local decision = Poll.decide(situation(state))
	if decision.kind == "skip" then
		return
	end
	lastPoll = os.clock()
	if decision.kind == "fetch" then
		busy = true
		render()
		local ok, source = pcall(sourceFor, state :: Marker.State)
		local fetched: Sync.Fetched = if ok
			then Sync.fetch(source, decision.etag)
			else { kind = "failed", message = tostring(source) }
		busy = false
		-- `state` is still the marker the channel was asked for. syncNow catches later changes.
		decision = Poll.decide(situation(state), fetched)
	end

	local stall = if decision.kind == "stalled" then decision.reason else nil
	if stall and stall ~= loggedStall then
		warn(`[rbxm-pull] {stall}`) -- the widget may be closed
	end
	loggedStall = stall
	if decision.kind ~= "skip" then
		status = (decision :: any).status
	end
	if decision.kind == "apply" then
		apply("auto")
	else
		onMarkerChanged()
	end
end

local function pollIsDue(): boolean
	if busy then
		return false
	elseif lastPoll == nil then
		return true
	end
	local state = currentState()
	return state ~= nil and os.clock() - lastPoll >= Poll.interval(state.intervalSeconds, getToken(state.repo) ~= nil)
end

toggle:SetActive(gui.Enabled)
render()
-- Polls from the moment the place opens, whether or not the widget is open. It looks at the
-- marker twice a second, so a new interval counts at once.
local polling = true
task.spawn(function()
	while polling do
		if pollIsDue() then
			poll()
		end
		task.wait(0.5)
	end
end)
if gui.Enabled then
	check()
end

-- Only a copy from the Creator Store that knows when it was built can tell if the store has a
-- newer one. A playtest's copies of the place leave it to the place itself.
local assetId = CreatorStore.assetId(plugin.Name)
local builtAt = script:GetAttribute("BuiltAt")
if assetId and typeof(builtAt) == "number" and not RunService:IsRunning() then
	task.spawn(function()
		while polling do
			if CreatorStore.isNewer(builtAt, CreatorStore.updatedAt(assetId), CreatorStore.UPLOAD_SECONDS) then
				view.showUpdateAvailable()
				return
			end
			task.wait(CreatorStore.CHECK_SECONDS)
		end
	end)
end

plugin.Unloading:Connect(function()
	polling = false
	markerAdded:Disconnect()
	if watched then
		watched:Disconnect()
	end
end)
