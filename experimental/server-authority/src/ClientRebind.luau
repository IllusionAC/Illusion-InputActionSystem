--!strict

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local SATypes = require("./SATypes")

--[[
Client-side keybind customization and DataStore serialization bridge for Server Authority.

Under Roblox Server Authority, hardware `InputBinding`s are evaluated locally on the
owning client while only the normalized `InputAction` states replicate to the server.
Players can therefore remap keys, modifiers, composites, and touch `UIButton`s on
their local `Player`-cloned `InputContext`s and persist overrides using the exact same
`SerializedProfile` schema as Core IIAS.
]]
local ClientRebind = {}

--[[ Profile schema version (kept identical to Core IIAS `Serializer.SchemaVersion`). ]]
ClientRebind.SchemaVersion = 1

local KEY_ALIASES: { [string]: Enum.KeyCode } = {
	MouseButton1 = Enum.KeyCode.MouseLeftButton,
	MouseButton2 = Enum.KeyCode.MouseRightButton,
	MouseButton3 = Enum.KeyCode.MouseMiddleButton,
	LMB = Enum.KeyCode.MouseLeftButton,
	RMB = Enum.KeyCode.MouseRightButton,
	MMB = Enum.KeyCode.MouseMiddleButton,
}

local COMPOSITE_PROPS = { "Up", "Down", "Left", "Right", "Forward", "Backward" }

local defaultSnapshots: { [string]: { [string]: SATypes.SASerializedBinding } } = {}
local updatedTimestamps: { [string]: number } = {}

local function normalizeKey(input: SATypes.SAKeyInput?): Enum.KeyCode
	if input == nil then
		return Enum.KeyCode.None
	end
	if typeof(input) == "EnumItem" and input.EnumType == Enum.KeyCode then
		return input :: Enum.KeyCode
	end
	if type(input) == "string" and input ~= "" and input ~= "None" and input ~= "Unknown" then
		local alias = KEY_ALIASES[input]
		if alias then
			return alias
		end
		local found = Enum.KeyCode:FromName(input)
		if found then
			return found
		end
	end
	return Enum.KeyCode.None
end

local function serializeBinding(binding: InputBinding, actionType: Enum.InputActionType): SATypes.SASerializedBinding
	local out: SATypes.SASerializedBinding = {}
	if binding.KeyCode ~= Enum.KeyCode.None then
		out.KeyCode = binding.KeyCode.Name
	end
	if binding.PrimaryModifier ~= Enum.KeyCode.None then
		out.PrimaryModifier = binding.PrimaryModifier.Name
	end
	if binding.SecondaryModifier ~= Enum.KeyCode.None then
		out.SecondaryModifier = binding.SecondaryModifier.Name
	end

	if actionType ~= Enum.InputActionType.Bool and actionType ~= Enum.InputActionType.ViewportPosition then
		for _, prop in COMPOSITE_PROPS do
			local key = (binding :: any)[prop] :: Enum.KeyCode
			if key ~= Enum.KeyCode.None then
				(out :: any)[prop] = key.Name
			end
		end
		if math.abs(binding.Scale - 1) > 1e-4 then
			out.Scale = binding.Scale
		end
		if actionType == Enum.InputActionType.Direction2D then
			local v2 = binding.Vector2Scale
			if math.abs(v2.X - 1) > 1e-4 or math.abs(v2.Y - 1) > 1e-4 then
				out.Vector2Scale = { v2.X, v2.Y }
			end
			if math.abs(binding.ResponseCurve - 1) > 1e-4 then
				out.ResponseCurve = binding.ResponseCurve
			end
		end
	end

	if out.KeyCode == nil and out.Up == nil and out.Down == nil and out.Left == nil and out.Right == nil and out.Forward == nil and out.Backward == nil then
		out.KeyCode = "None"
	end
	return out
end

local function bindingsEqual(a: SATypes.SASerializedBinding?, b: SATypes.SASerializedBinding?): boolean
	if a == nil and b == nil then
		return true
	end
	if a == nil or b == nil then
		return false
	end
	local function nk(v: string?): string
		return if v == nil or v == "" or v == "Unknown" then "None" else v
	end
	if nk(a.KeyCode) ~= nk(b.KeyCode) or nk(a.PrimaryModifier) ~= nk(b.PrimaryModifier) or nk(a.SecondaryModifier) ~= nk(b.SecondaryModifier) then
		return false
	end
	for _, prop in COMPOSITE_PROPS do
		if nk((a :: any)[prop]) ~= nk((b :: any)[prop]) then
			return false
		end
	end
	if math.abs((a.Scale or 1) - (b.Scale or 1)) > 1e-4 then
		return false
	end
	if math.abs((a.ResponseCurve or 1) - (b.ResponseCurve or 1)) > 1e-4 then
		return false
	end
	return true
end

local function getLocalInputContainer(containerName: string?): Instance?
	if RunService:IsServer() then
		return nil
	end
	local player = Players.LocalPlayer
	if not player then
		return nil
	end
	if containerName then
		return player:FindFirstChild(containerName)
	end
	return player:FindFirstChild("InputContexts") or player:FindFirstChild("Inputs") or player
end

local function collectActionBindings(action: InputAction): { [string]: SATypes.SASerializedBinding }
	local out: { [string]: SATypes.SASerializedBinding } = {}
	for _, child in action:GetChildren() do
		if child:IsA("InputBinding") and child.Type ~= Enum.InputBindingType.Scriptable and child.UIButton == nil then
			out[child.Name] = serializeBinding(child, action.Type)
		end
	end
	return out
end

--[[
Snapshots the default bindings of all `InputContext`s owned by `Players.LocalPlayer`.

Call once on the client before applying saved DataStore overrides so [ClientRebind.ExportOverrides]
emits only sparse diffs.
]]
function ClientRebind.SnapshotDefaults(containerName: string?)
	local container = getLocalInputContainer(containerName)
	if not container then
		return
	end
	for _, ctx in container:GetChildren() do
		if ctx:IsA("InputContext") then
			for _, act in ctx:GetChildren() do
				if act:IsA("InputAction") then
					local id = `{ctx.Name}/{act.Name}`
					defaultSnapshots[id] = collectActionBindings(act)
				end
			end
		end
	end
end

--[[
Rebinds a local `InputBinding` slot on the local player's server-cloned `InputAction`.
]]
function ClientRebind.RebindSlot(
	contextName: string,
	actionName: string,
	slot: string,
	keyCode: SATypes.SAKeyInput,
	primaryModifier: SATypes.SAKeyInput?,
	secondaryModifier: SATypes.SAKeyInput?,
	containerName: string?
): boolean
	local container = getLocalInputContainer(containerName)
	if not container then
		return false
	end
	local ctx = container:FindFirstChild(contextName)
	local act = if ctx and ctx:IsA("InputContext") then ctx:FindFirstChild(actionName) else nil
	if not act or not act:IsA("InputAction") then
		return false
	end

	local id = `{contextName}/{actionName}`
	if not defaultSnapshots[id] then
		defaultSnapshots[id] = collectActionBindings(act)
	end

	local resolvedKey = normalizeKey(keyCode)
	local existing = act:FindFirstChild(slot)
	if resolvedKey == Enum.KeyCode.None then
		if existing and existing:IsA("InputBinding") then
			existing:Destroy()
		end
	else
		local binding: InputBinding
		if existing and existing:IsA("InputBinding") then
			binding = existing
		else
			local created = Instance.new("InputBinding")
			created.Name = slot
			created.Parent = act
			binding = created
		end
		binding.KeyCode = resolvedKey
		binding.PrimaryModifier = normalizeKey(primaryModifier)
		binding.SecondaryModifier = normalizeKey(secondaryModifier)
	end

	updatedTimestamps[id] = os.time()
	return true
end

--[[ Exports sparse local binding overrides in the shared DataStore [SASerializedProfile] format. ]]
function ClientRebind.ExportOverrides(containerName: string?): SATypes.SASerializedProfile
	local overrides: { [string]: SATypes.SASerializedActionOverride } = {}
	local container = getLocalInputContainer(containerName)
	if not container then
		return { SchemaVersion = ClientRebind.SchemaVersion, Overrides = overrides }
	end

	for _, ctx in container:GetChildren() do
		if not ctx:IsA("InputContext") then
			continue
		end
		for _, act in ctx:GetChildren() do
			if not act:IsA("InputAction") then
				continue
			end
			local id = `{ctx.Name}/{act.Name}`
			local current = collectActionBindings(act)
			local defaults = defaultSnapshots[id] or {}
			local diffs: { [string]: SATypes.SASerializedBinding } = {}
			local hasDiff = false

			for slot, curBind in current do
				if not bindingsEqual(curBind, defaults[slot]) then
					diffs[slot] = curBind
					hasDiff = true
				end
			end
			for slot, defBind in defaults do
				if current[slot] == nil and not bindingsEqual({ KeyCode = "None" }, defBind) then
					diffs[slot] = { KeyCode = "None" }
					hasDiff = true
				end
			end

			if hasDiff then
				overrides[id] = {
					Bindings = diffs,
					UpdatedAt = updatedTimestamps[id] or 0,
				}
			end
		end
	end

	return {
		SchemaVersion = ClientRebind.SchemaVersion,
		Overrides = overrides,
	}
end

--[[ Applies a saved [SASerializedProfile] onto `Players.LocalPlayer`'s cloned `InputContext`s. ]]
function ClientRebind.ImportOverrides(profile: SATypes.SASerializedProfile?, containerName: string?): number
	if type(profile) ~= "table" or type(profile.Overrides) ~= "table" then
		return 0
	end
	local container = getLocalInputContainer(containerName)
	if not container then
		return 0
	end

	local appliedCount = 0
	for actionId, override in profile.Overrides do
		if type(actionId) ~= "string" or type(override) ~= "table" or type(override.Bindings) ~= "table" then
			continue
		end
		local slash = string.find(actionId, "/", 1, true)
		if not slash then
			continue
		end
		local ctxName = string.sub(actionId, 1, slash - 1)
		local actName = string.sub(actionId, slash + 1)
		local ctx = container:FindFirstChild(ctxName)
		local act = if ctx and ctx:IsA("InputContext") then ctx:FindFirstChild(actName) else nil
		if not act or not act:IsA("InputAction") then
			continue
		end

		if not defaultSnapshots[actionId] then
			defaultSnapshots[actionId] = collectActionBindings(act)
		end

		for slot, rawBind in override.Bindings do
			if type(slot) ~= "string" or type(rawBind) ~= "table" then
				continue
			end
			local key = normalizeKey(rawBind.KeyCode)
			local hasComposite = false
			for _, prop in COMPOSITE_PROPS do
				if normalizeKey((rawBind :: any)[prop]) ~= Enum.KeyCode.None then
					hasComposite = true
					break
				end
			end

			local existing = act:FindFirstChild(slot)
			if key == Enum.KeyCode.None and not hasComposite then
				if existing and existing:IsA("InputBinding") then
					existing:Destroy()
				end
			else
				local binding: InputBinding
				if existing and existing:IsA("InputBinding") then
					binding = existing
				else
					local created = Instance.new("InputBinding")
					created.Name = slot
					created.Parent = act
					binding = created
				end
				binding.KeyCode = key
				binding.PrimaryModifier = normalizeKey(rawBind.PrimaryModifier)
				binding.SecondaryModifier = normalizeKey(rawBind.SecondaryModifier)
				if act.Type ~= Enum.InputActionType.Bool and act.Type ~= Enum.InputActionType.ViewportPosition then
					for _, prop in COMPOSITE_PROPS do
						local comp = normalizeKey((rawBind :: any)[prop])
						if comp ~= Enum.KeyCode.None then
							(binding :: any)[prop] = comp
						end
					end
					if type(rawBind.Scale) == "number" then
						binding.Scale = rawBind.Scale
					end
					if act.Type == Enum.InputActionType.Direction2D then
						if type(rawBind.ResponseCurve) == "number" then
							binding.ResponseCurve = math.clamp(rawBind.ResponseCurve, 1, 10)
						end
						if type(rawBind.Vector2Scale) == "table" and type(rawBind.Vector2Scale[1]) == "number" and type(rawBind.Vector2Scale[2]) == "number" then
							binding.Vector2Scale = Vector2.new(rawBind.Vector2Scale[1], rawBind.Vector2Scale[2])
						end
					end
				end
			end
		end

		updatedTimestamps[actionId] = if type(override.UpdatedAt) == "number" then override.UpdatedAt else os.time()
		appliedCount += 1
	end

	return appliedCount
end

--[[ Encodes sparse local overrides as a JSON string for sharing or DataStore transport. ]]
function ClientRebind.ExportJSON(containerName: string?): string
	return HttpService:JSONEncode(ClientRebind.ExportOverrides(containerName))
end

return ClientRebind
