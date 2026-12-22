-- The lease's rule and format. Sync.spec has what it does for collaborators.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, it, expect, afterEach = JestGlobals.describe, JestGlobals.it, JestGlobals.expect, JestGlobals.afterEach

local Lease = require(ReplicatedStorage.RbxmPull.Lease)
local Marker = require(ReplicatedStorage.RbxmPull.Apply.Marker)
local Helpers = require(ReplicatedStorage.Tests.Helpers)

describe("Lease.holder", function()
	it("is the lease's user until the second it expires", function()
		local lease = { holder = 7, expiry = 1000 }
		expect(Lease.holder(lease, 999)).toBe(7)
		expect(Lease.holder(lease, 1000)).toBeNil()
		expect(Lease.holder(lease, 5000)).toBeNil()
	end)

	it("is nobody without a lease", function()
		expect(Lease.holder(nil, 0)).toBeNil()
	end)
end)

describe("The SyncLease attribute", function()
	afterEach(function()
		Helpers.cleanup()
	end)

	it("is <userId>:<unix expiry>, as other plugins write it", function()
		local marker = Marker.findOrCreate(game)
		Marker.writeLease(marker, { holder = 10000000001, expiry = 1795000060 })
		expect(marker:GetAttribute("SyncLease")).toBe("10000000001:1795000060")
		expect(Marker.read(marker).syncLease).toEqual({ holder = 10000000001, expiry = 1795000060 })

		Marker.writeLease(marker, nil)
		expect(marker:GetAttribute("SyncLease")).toBeNil()
		expect(Marker.read(marker).syncLease).toBeNil()
	end)

	it("counts as no lease when it isn't one", function()
		local marker = Marker.findOrCreate(game)
		for _, value in { "", "7", "7:", ":1795000060", "someone:1795000060", "7:soon", "7:1:2", 7, true } :: { any } do
			marker:SetAttribute("SyncLease", value)
			expect(Marker.read(marker).syncLease).toBeNil()
		end
	end)
end)
