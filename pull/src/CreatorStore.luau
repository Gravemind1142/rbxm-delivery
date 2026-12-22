--!strict
-- Tells if the Creator Store has a newer rbxm-pull than this one (spec §6.5). Studio updates a
-- plugin only when the user clicks Update in Manage Plugins.

local MarketplaceService = game:GetService("MarketplaceService")

local CreatorStore = {}

-- A build is uploaded some time after it was built, so its own asset is always a little newer
-- than it is. Only an asset newer by more than this is another build. If this is too short,
-- everyone who is up to date is told to update. If it is too long, a build published this soon
-- after the last one is announced only once there is another.
CreatorStore.UPLOAD_SECONDS = 24 * 60 * 60

-- How long to wait before asking the store again.
CreatorStore.CHECK_SECONDS = 6 * 60 * 60

-- The asset ID of the plugin that Studio calls `pluginName`, or nil if it isn't from the store.
-- Studio names those `cloud_<asset ID>`, and a file in the plugins folder `user_<file>`.
function CreatorStore.assetId(pluginName: string): number?
	return tonumber(string.match(pluginName, "^cloud_(%d+)$"))
end

-- `builtAt` and `updatedAt` are unix seconds. `updatedAt` is nil if the store didn't answer.
function CreatorStore.isNewer(builtAt: number, updatedAt: number?, uploadSeconds: number): boolean
	return updatedAt ~= nil and updatedAt - builtAt > uploadSeconds
end

-- Tests replace this.
CreatorStore.productInfo = function(assetId: number): { [string]: any }
	return MarketplaceService:GetProductInfoAsync(assetId, Enum.InfoType.Asset)
end

-- When the asset was last updated (unix seconds), or nil if the store can't say.
function CreatorStore.updatedAt(assetId: number): number?
	local ok, info = pcall(CreatorStore.productInfo, assetId)
	local updated = if ok and typeof(info.Updated) == "string" then DateTime.fromIsoDate(info.Updated) else nil
	return if updated then updated.UnixTimestamp else nil
end

return CreatorStore
