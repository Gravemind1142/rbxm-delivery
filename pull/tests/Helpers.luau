--!strict
-- Shared test helpers (not a spec).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SerializationService = game:GetService("SerializationService")
local ServerStorage = game:GetService("ServerStorage")

local Apply = require(ReplicatedStorage.RbxmPull.Apply)
local CreatorStore = require(ReplicatedStorage.RbxmPull.CreatorStore)
local GitHubSource = require(ReplicatedStorage.RbxmPull.GitHubSource)
local Paths = require(ReplicatedStorage.RbxmPull.Apply.Paths)
local Sync = require(ReplicatedStorage.RbxmPull.Sync)
local Widget = require(ReplicatedStorage.RbxmPull.Widget)

local Helpers = {}

Helpers.COMMIT = string.rep("a", 40)

-- Builds an artifact like rbxm-publish's: a RbxmDeliveryBuild folder whose children are named
-- by container path. `containers` maps each path to a function that fills a fresh Folder.
function Helpers.build(
	containers: { { path: string, fill: ((Folder) -> ())? } },
	commit: string?
): (buffer, Apply.Manifest)
	local root = Instance.new("Folder")
	root.Name = "RbxmDeliveryBuild"
	local paths = {}
	for _, container in containers do
		local folder = Instance.new("Folder")
		folder.Name = container.path
		if container.fill then
			container.fill(folder)
		end
		folder.Parent = root
		table.insert(paths, container.path)
	end
	local rbxm = SerializationService:SerializeInstancesAsync({ root })
	root:Destroy()
	return rbxm,
		{
			schemaVersion = 1,
			commit = commit or Helpers.COMMIT,
			ref = "refs/heads/main",
			builtAt = "2026-11-22T10:15:00Z",
			artifact = { size = buffer.len(rbxm), sha256 = Apply.Sha256.hex(rbxm) },
			containers = paths,
		}
end

function Helpers.module(parent: Instance, name: string, source: string): ModuleScript
	local module = Instance.new("ModuleScript")
	module.Name = name
	module.Source = source
	module.Parent = parent
	return module
end

-- Instances tests create in services; removed after each test.
local created: { Instance } = {}

function Helpers.track<T>(instance: T & Instance): T
	table.insert(created, instance)
	return instance
end

function Helpers.folder(parent: Instance, name: string): Folder
	local folder = Instance.new("Folder")
	folder.Name = name
	folder.Parent = parent
	return Helpers.track(folder)
end

-- Removes the marker and everything at the given paths, plus tracked instances.
function Helpers.cleanup(paths: { string }?)
	local marker = ServerStorage:FindFirstChild("RbxmPull")
	if marker then
		marker:Destroy()
	end
	for _, path in paths or {} do
		local ok, parent = pcall(Paths.resolveParent, game, path)
		if ok and parent then
			for _, child in Paths.childrenNamed(parent, Paths.leaf(path)) do
				child:Destroy()
			end
		end
	end
	for _, instance in created do
		instance:Destroy()
	end
	table.clear(created)
end

-- A stand-in for GitHub's releases, holding one build of the container `path` per channel.
function Helpers.fakeGitHub(path: string)
	local hub = {
		checks = 0,
		-- Checks answered with the whole release, instead of "unchanged".
		fetches = 0,
		downloads = 0,
		-- Seconds each check takes.
		latency = 0,
		-- Why checks fail, if they do.
		failure = nil :: string?,
		-- Called while each artifact downloads.
		onDownload = nil :: (() -> ())?,
		channels = {} :: { [string]: { rbxm: buffer, release: GitHubSource.Release } },
	}
	local published = 0

	function hub.publish(channel: string, commit: string, ref: string?)
		published += 1
		local rbxm, manifest = Helpers.build({ { path = path } }, commit)
		manifest.ref = ref or manifest.ref
		local builds = { commit }
		if hub.channels[channel] then
			table.move(hub.channels[channel].release.builds :: { string }, 1, 100, 2, builds)
		end
		hub.channels[channel] = {
			rbxm = rbxm,
			release = { manifest = manifest, builds = builds, artifactAssetId = published, etag = `"{published}"` },
		}
	end

	-- Stands in for GitHubSource.new.
	function hub.source(options: { channel: string }): Sync.Source
		return {
			getManifest = function(_, etag): GitHubSource.ManifestResult
				hub.checks += 1
				local found = hub.channels[options.channel]
				if hub.latency > 0 then
					task.wait(hub.latency)
				end
				if hub.failure then
					error(hub.failure, 0)
				elseif found == nil then
					error(`release '{options.channel}' not found`, 0)
				end
				if etag == found.release.etag then
					return { unchanged = true }
				end
				hub.fetches += 1
				return { unchanged = false, release = found.release }
			end,
			getArtifact = function(_, release)
				hub.downloads += 1
				if hub.onDownload then
					hub.onDownload()
				end
				local found = hub.channels[options.channel]
				if found == nil or found.release.artifactAssetId ~= release.artifactAssetId then
					error("managed.rbxm not found", 0)
				end
				return found.rbxm
			end,
		}
	end
	return hub
end

-- Runs the real plugin script (init.server.luau) in a real dock widget, as one collaborator's
-- Studio would. `newSource` stands in for GitHubSource.new, and plugin settings stay in memory.
-- `callbacks` are what the widget's buttons call. `store` makes it a copy from the Creator Store
-- (or whatever Studio's `name` for it says), with its build time, and stands in for the store.
-- Without it, the plugin is a file in the plugins folder. Studio only.
function Helpers.startPlugin(
	newSource: (options: GitHubSource.Options) -> Sync.Source,
	store: { name: string, builtAt: number?, productInfo: (assetId: number) -> any }?
): {
	button: PluginToolbarButton,
	gui: DockWidgetPluginGui,
	view: Widget.View,
	callbacks: Widget.Callbacks,
	stop: () -> (),
}
	-- selene: allow(undefined_variable)
	local real = (PluginManager :: any)():CreatePlugin()
	local settings = {}
	local unloading = Instance.new("BindableEvent")
	local button, gui, view, callbacks
	local plugin = {
		Name = if store then store.name else "user_RbxmPull.rbxm",
		Unloading = unloading.Event,
		CreateToolbar = function(_, name)
			local toolbar = real:CreateToolbar(name)
			return {
				CreateButton = function(_, ...)
					button = toolbar:CreateButton(...)
					return button
				end,
			}
		end,
		CreateDockWidgetPluginGui = function(_, _id, _info)
			-- Its own id and "override restore", so no saved layout decides whether it starts open.
			gui = real:CreateDockWidgetPluginGui(
				"RbxmPullTest",
				DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Right, false, true, 320, 260, 260, 180)
			)
			return gui
		end,
		GetSetting = function(_, key)
			return settings[key]
		end,
		SetSetting = function(_, key, value)
			settings[key] = value
		end,
	}

	local github, widget = GitHubSource :: any, Widget :: any
	-- Never put back: a check may outlive the test, and must not reach GitHub. Jest gives each
	-- spec file its own copy of these modules.
	github.new = newSource;
	(CreatorStore :: any).productInfo = if store
		then store.productInfo
		else function()
			error("a local plugin asked the Creator Store")
		end
	local mount = widget.mount
	widget.mount = function(host, given)
		callbacks = given
		view = mount(host, given)
		return view
	end
	local script = ReplicatedStorage.RbxmPull
	script:SetAttribute("BuiltAt", if store then store.builtAt else nil)
	local main =
		Helpers.module(ReplicatedStorage, "RbxmPullMain", `return function(plugin, script)\n{script.Source}\nend`)
	local run = (require :: any)(main)
	main:Destroy()
	run(plugin, script)
	widget.mount = mount
	return {
		button = button,
		gui = gui,
		view = view,
		callbacks = callbacks,
		stop = function()
			unloading:Fire()
			real:Destroy()
		end,
	}
end

return Helpers
