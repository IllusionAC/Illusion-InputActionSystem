--!strict

local Types = require("./Types")

--[[
Keybinding conflict detection and resolution utilities.

Scans [InputBinding] instances across the same or overlapping [InputContext]s
for matching key + modifier combinations or colliding composite directional keys.
]]
local Conflicts = {}

local COMPOSITE_PROPS = { "Up", "Down", "Left", "Right", "Forward", "Backward" }

local function normalizeModifiers(a: Enum.KeyCode, b: Enum.KeyCode): (Enum.KeyCode, Enum.KeyCode)
	-- Modifier order does not matter in Roblox IAS; sort by numeric Value for canonical comparison.
	if a.Value <= b.Value then
		return a, b
	end
	return b, a
end

local function extractKeysFromSpec(spec: Types.BindingConfig): ({ Enum.KeyCode }, Enum.KeyCode, Enum.KeyCode)
	local keys: { Enum.KeyCode } = {}

	local function toEnum(k: Types.KeyInput?): Enum.KeyCode
		if k == nil then
			return Enum.KeyCode.None
		end
		if typeof(k) == "EnumItem" then
			return k :: Enum.KeyCode
		end
		if type(k) == "string" and k ~= "" and k ~= "None" and k ~= "Unknown" then
			local found = Enum.KeyCode:FromName(k)
			if found then
				return found
			end
		end
		return Enum.KeyCode.None
	end

	local main = toEnum(spec.KeyCode)
	if main ~= Enum.KeyCode.None then
		table.insert(keys, main)
	end
	for _, prop in COMPOSITE_PROPS do
		local comp = toEnum((spec :: any)[prop])
		if comp ~= Enum.KeyCode.None then
			table.insert(keys, comp)
		end
	end

	local m1, m2 = normalizeModifiers(toEnum(spec.PrimaryModifier), toEnum(spec.SecondaryModifier))
	return keys, m1, m2
end

local function extractKeysFromBinding(binding: InputBinding): ({ Enum.KeyCode }, Enum.KeyCode, Enum.KeyCode)
	local keys: { Enum.KeyCode } = {}
	if binding.KeyCode ~= Enum.KeyCode.None then
		table.insert(keys, binding.KeyCode)
	end
	for _, prop in COMPOSITE_PROPS do
		local comp = (binding :: any)[prop] :: Enum.KeyCode
		if comp and comp ~= Enum.KeyCode.None then
			table.insert(keys, comp)
		end
	end

	local m1, m2 = normalizeModifiers(binding.PrimaryModifier, binding.SecondaryModifier)
	return keys, m1, m2
end

--[[
Reports whether a candidate [BindingConfig] collides with an existing [InputBinding],
returning the colliding [Enum.KeyCode] when a conflict exists.
]]
function Conflicts.CheckBindingCollision(spec: Types.BindingConfig, existing: InputBinding): Enum.KeyCode?
	if existing.Type == Enum.InputBindingType.Scriptable then
		return nil
	end

	local specKeys, sm1, sm2 = extractKeysFromSpec(spec)
	if #specKeys == 0 then
		return nil
	end

	local existingKeys, em1, em2 = extractKeysFromBinding(existing)
	if #existingKeys == 0 then
		return nil
	end

	if sm1 ~= em1 or sm2 ~= em2 then
		return nil
	end

	for _, sk in specKeys do
		for _, ek in existingKeys do
			if sk == ek then
				return sk
			end
		end
	end

	return nil
end

--[[
Scans `contexts` for bindings colliding with `(targetAction, targetSlot, spec)` under `scope`.

Scopes:
- `"SameContext"` (default): only checks actions inside the same [InputContext].
- `"OverlappingContexts"`: checks the same context plus any context at equal priority or without an intervening `Sink`.
- `"AllContexts"`: checks every registered context.
]]
function Conflicts.FindConflicts(
	contexts: { [string]: any },
	targetAction: any,
	targetSlot: string,
	spec: Types.BindingConfig,
	scope: Types.ConflictScope?
): { Types.ConflictInfo }
	local resolvedScope: Types.ConflictScope = scope or "SameContext"
	local results: { Types.ConflictInfo } = {}
	local targetCtx = targetAction.Context

	for ctxName, ctx in contexts do
		local includeContext = false
		if resolvedScope == "AllContexts" then
			includeContext = true
		elseif resolvedScope == "SameContext" then
			includeContext = (ctx == targetCtx)
		else
			-- OverlappingContexts: same context, same priority, or neither context sinks the other
			if ctx == targetCtx then
				includeContext = true
			else
				local pA = targetCtx:GetPriority()
				local pB = ctx:GetPriority()
				if pA == pB then
					includeContext = true
				elseif pA > pB then
					includeContext = not targetCtx:GetSink()
				else
					includeContext = not ctx:GetSink()
				end
			end
		end

		if not includeContext then
			continue
		end

		for actionName, otherAction in ctx:GetActions() do
			for slotName, binding in otherAction:GetBindings() do
				if otherAction == targetAction and slotName == targetSlot then
					continue
				end

				local collidingKey = Conflicts.CheckBindingCollision(spec, binding)
				if collidingKey then
					table.insert(results, {
						ActionId = otherAction.Id :: string,
						ContextName = ctxName,
						ActionName = actionName :: string,
						Slot = slotName :: string,
						KeyCode = collidingKey,
					})
				end
			end
		end
	end

	return results
end

return Conflicts
