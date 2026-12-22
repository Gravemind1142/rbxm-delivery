--!strict
-- Checks what the user typed into the settings fields (spec §6.2).

local Poll = require(script.Parent.Poll)

local Marker = require(script.Parent.Apply.Marker)

export type Typed = {
	repo: string,
	channel: string,
	allowedRef: string,
	owners: string,
	intervalSeconds: string,
	token: string?, -- stays out of the marker, so `parse` leaves it alone
}

local Settings = {}

-- Up to here a number holds every integer exactly.
local MAX_USER_ID = 2 ^ 53

local function wholeNumber(text: string): number?
	return if string.match(text, "^%d+$") then tonumber(text) else nil
end

local function parseOwners(text: string): { number }?
	local owners = {}
	for _, item in Marker.splitList(text) do
		local id = wholeNumber(item)
		if id == nil or id == 0 or id > MAX_USER_ID then
			return nil
		elseif not table.find(owners, id) then
			table.insert(owners, id)
		end
	end
	return owners
end

-- The settings to save, or nil and what is wrong with them.
function Settings.parse(typed: Typed): (Marker.Settings?, string?)
	local function trimmed(text: string): string
		return string.match(text, "^%s*(.-)%s*$") :: string
	end
	local repo, channel, allowedRef = trimmed(typed.repo), trimmed(typed.channel), trimmed(typed.allowedRef)
	local owners = parseOwners(typed.owners)
	local intervalSeconds = wholeNumber(trimmed(typed.intervalSeconds))

	if not string.match(repo, "^[%w%-%._]+/[%w%-%._]+$") then
		return nil, "Repository must look like owner/name."
	elseif channel == "" or string.sub(allowedRef, 1, 5) ~= "refs/" then
		return nil, "Channel is required, and the allowed ref must be a full ref like refs/heads/main."
	elseif owners == nil then
		return nil, "Sync owners must be user IDs separated by commas, like 1234567, 7654321."
	elseif intervalSeconds == nil or intervalSeconds < Poll.MIN_INTERVAL_SECONDS then
		return nil, `The check interval must be a whole number of seconds, at least {Poll.MIN_INTERVAL_SECONDS}.`
	end
	local settings: Marker.Settings = {
		repo = repo,
		channel = channel,
		allowedRef = allowedRef,
		owners = owners,
		intervalSeconds = intervalSeconds,
	}
	return settings
end

return Settings
