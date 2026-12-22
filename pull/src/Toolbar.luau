--!strict
-- What the toolbar button says about the sync status (spec §6.4), with the widget closed too.
-- Studio fixes a button's tooltip and text when the plugin creates it, so its icon says it.

local Sync = require(script.Parent.Sync)

export type State =
	"unknown" -- not set up, or not checked yet
	| "upToDate"
	| "behind"
	| "error" -- this plugin can't sync the place. Poll.stall only ever reports these.

local Toolbar = {}

function Toolbar.state(status: Sync.Status?): State
	if status == nil or status.kind == "notSetUp" then
		return "unknown"
	elseif Sync.isProblem(status) then
		return "error"
	end
	return if status.kind == "behind" then "behind" else "upToDate"
end

-- Studio's own alert icons, so there is nothing to upload.
local ICONS = { upToDate = "Success", behind = "Warning", error = "Error" }

-- The icon for `state`, for a Studio theme's name. Empty is Studio's default.
function Toolbar.icon(state: State, theme: string): string
	local name = ICONS[state]
	local folder = if theme == "Light" then "Light" else "Dark"
	return if name then `rbxasset://studio_svg_textures/Shared/Alerts/{folder}/Large/{name}.png` else ""
end

return Toolbar
