--!strict
-- The sync lease (spec §6.3): stops two collaborators' plugins from applying at once. Team
-- Create has no lock to build on, so this is best effort.

local Marker = require(script.Parent.Apply.Marker)

local Lease = {}

-- How long a lease lasts if it is never released, for example because Studio crashed. It is
-- never renewed: Apply doesn't yield, so nothing its Studio writes meanwhile reaches the
-- others before the applied build does. One lease has to outlast the whole apply.
Lease.DURATION_SECONDS = 60

-- How long to wait before trusting that a lease we wrote wasn't overwritten. It must be more
-- than twice the time a marker change takes to get from one Studio to another: a plugin that
-- hasn't received our lease yet can still write its own, which then has to reach us.
-- 2 s is a guess. Nobody has measured that time in Team Create yet (issue #2).
Lease.REPLICATION_SECONDS = 2

-- The user holding `lease` at `now` (unix seconds), or nil if it is free or has expired.
function Lease.holder(lease: Marker.Lease?, now: number): number?
	return if lease and now < lease.expiry then lease.holder else nil
end

local function currentHolder(marker: Configuration): number?
	return Lease.holder(Marker.read(marker).syncLease, os.time())
end

-- Runs `body` while `userId` holds the marker's lease, and releases it afterwards even if
-- `body` errors. If another user holds the lease, returns their user ID without running
-- `body`. Otherwise returns nil and what `body` returned.
function Lease.hold<T>(marker: Configuration, userId: number, body: () -> T): (number?, T?)
	repeat
		local holder = currentHolder(marker)
		if holder and holder ~= userId then
			return holder, nil
		end
		Marker.writeLease(marker, { holder = userId, expiry = os.time() + Lease.DURATION_SECONDS })
		task.wait(Lease.REPLICATION_SECONDS)
	until currentHolder(marker) == userId

	local ok, result = pcall(body)
	if currentHolder(marker) == userId then
		Marker.writeLease(marker, nil)
	end
	if not ok then
		error(result, 0)
	end
	return nil, result
end

return Lease
