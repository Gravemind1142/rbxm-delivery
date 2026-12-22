local ReplicatedStorage = game:GetService("ReplicatedStorage")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, it, expect = JestGlobals.describe, JestGlobals.it, JestGlobals.expect
local afterEach = JestGlobals.afterEach

local CreatorStore = require(ReplicatedStorage.RbxmPull.CreatorStore)

local BUILT_AT = 1797900000
local UPLOAD = 3600

describe("CreatorStore.isNewer", function()
	for _, case in
		{
			{ name = "an asset older than this build", updatedAt = BUILT_AT - 1, newer = false },
			{ name = "an asset as old as this build", updatedAt = BUILT_AT, newer = false },
			{ name = "this build, just uploaded", updatedAt = BUILT_AT + 1, newer = false },
			{ name = "this build, uploaded as late as allowed", updatedAt = BUILT_AT + UPLOAD, newer = false },
			{ name = "a later build", updatedAt = BUILT_AT + UPLOAD + 1, newer = true },
			{ name = "a store that didn't answer", updatedAt = nil, newer = false },
		}
	do
		it(`is {case.newer} for {case.name}`, function()
			expect(CreatorStore.isNewer(BUILT_AT, case.updatedAt, UPLOAD)).toBe(case.newer)
		end)
	end

	it("gives a release a day to reach the store", function()
		expect(CreatorStore.isNewer(BUILT_AT, BUILT_AT + 12 * 3600, CreatorStore.UPLOAD_SECONDS)).toBe(false)
		expect(CreatorStore.isNewer(BUILT_AT, BUILT_AT + 48 * 3600, CreatorStore.UPLOAD_SECONDS)).toBe(true)
	end)
end)

describe("CreatorStore.assetId", function()
	it("reads it from the name of a plugin from the store", function()
		expect(CreatorStore.assetId("cloud_13916111004")).toBe(13916111004)
	end)

	for _, name in { "user_RbxmPull.rbxm", "user_cloud_123.rbxm", "cloud_", "cloud_12x", "builtin_1", "Instance", "" } do
		it(`is nil for '{name}'`, function()
			expect(CreatorStore.assetId(name)).toBeNil()
		end)
	end
end)

describe("CreatorStore.updatedAt", function()
	local real = CreatorStore.productInfo
	afterEach(function()
		CreatorStore.productInfo = real
	end)

	it("reads the time the store gives", function()
		local asked
		CreatorStore.productInfo = function(assetId)
			asked = assetId
			return { Updated = "2026-12-19T03:29:43.261Z" }
		end
		expect(CreatorStore.updatedAt(7)).toBe(1797650983)
		expect(asked).toBe(7)
	end)

	for name, productInfo in
		{
			["the lookup fails"] = function()
				error("MarketplaceService:getProductInfo() failed because HTTP 404")
			end,
			["the asset has no update time"] = function()
				return {}
			end,
			["the update time isn't a time"] = function()
				return { Updated = "yesterday" }
			end,
		}
	do
		it(`is nil if {name}`, function()
			CreatorStore.productInfo = productInfo :: any
			expect(CreatorStore.updatedAt(7)).toBeNil()
		end)
	end
end)
