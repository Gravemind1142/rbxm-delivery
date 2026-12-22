-- What the settings fields accept.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local JestGlobals = require(ReplicatedStorage.DevPackages.JestGlobals)
local describe, it, expect = JestGlobals.describe, JestGlobals.it, JestGlobals.expect

local Settings = require(ReplicatedStorage.RbxmPull.Settings)

local function parse(changes: { [string]: string })
	local typed: any = {
		repo = "o/r",
		channel = "dev-latest",
		allowedRef = "refs/heads/main",
		owners = "",
		intervalSeconds = "180",
	}
	for key, value in changes do
		typed[key] = value
	end
	return Settings.parse(typed)
end

describe("Settings.parse", function()
	it("reads what was typed, ignoring spaces around it", function()
		local settings, problem = parse({
			repo = " o/r ",
			channel = " beta",
			allowedRef = "refs/heads/beta ",
			owners = " 10000000001, 22 ,333,",
			intervalSeconds = " 60 ",
		})
		expect(problem).toBeNil()
		expect(settings).toEqual({
			repo = "o/r",
			channel = "beta",
			allowedRef = "refs/heads/beta",
			owners = { 10000000001, 22, 333 },
			intervalSeconds = 60,
		})
	end)

	it("keeps the owners' order, and the first of any duplicates", function()
		expect((parse({ owners = "3, 1, 3, 2, 1" }) :: any).owners).toEqual({ 3, 1, 2 })
	end)

	it("allows no owners, so that nothing syncs by itself", function()
		expect((parse({ owners = " " }) :: any).owners).toEqual({})
	end)

	for _, case in
		{
			{ field = "repo", values = { "", "name", "o/r/x", "o r/x" }, says = "owner/name" },
			{ field = "channel", values = { "", " " }, says = "Channel is required" },
			{ field = "allowedRef", values = { "", "main", "heads/main" }, says = "full ref" },
			{
				field = "owners",
				values = {
					"builderman",
					"1, builderman",
					"1 2",
					"-5",
					"0",
					"1.5",
					"0x10",
					"1e5",
					"99999999999999999999",
				},
				says = "user IDs separated by commas",
			},
			{
				field = "intervalSeconds",
				values = { "", "59", "0", "-60", "90.5", "1e3", "nan", "3 min" },
				says = "at least 60",
			},
		}
	do
		it(`refuses a bad {case.field}`, function()
			for _, value in case.values do
				local settings, problem = parse({ [case.field] = value })
				expect(settings).toBeNil()
				expect(problem).toContain(case.says)
			end
		end)
	end
end)
