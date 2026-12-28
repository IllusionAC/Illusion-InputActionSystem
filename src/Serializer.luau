--!strict

local HttpService = game:GetService("HttpService")

local Types = require("./Types")

--[[
DataStore- and JSON-safe serialization engine for IIAS binding profiles.

Produces compact, sparse override tables containing only primitive values
(strings, numbers, booleans, plain arrays/maps) so profiles can be stored
directly in `DataStoreService`, serialized with `HttpService:JSONEncode`, or
merged safely across multiple places using per-action `UpdatedAt` timestamps.
]]
local Serializer = {}

--[[ Current profile schema version emitted by [Serializer.ExportOverrides] and [Serializer.ExportFull]. ]]
Serializer.SchemaVersion = 1

local KEY_ALIASES: { [string]: Enum.KeyCode } = {
	MouseButton1 = Enum.KeyCode.MouseLeftButton,
	MouseButton2 = Enum.KeyCode.MouseRightButton,
	MouseButton3 = Enum.KeyCode.MouseMiddleButton,
	LMB = Enum.KeyCode.MouseLeftButton,
	RMB = Enum.KeyCode.MouseRightButton,
	MMB = Enum.KeyCode.MouseMiddleButton,
	Ctrl = Enum.KeyCode.LeftControl,
	Shift = Enum.KeyCode.LeftShift,
	Alt = Enum.KeyCode.LeftAlt,
}

local COMPOSITE_PROPS = { "Up", "Down", "Left", "Right", "Forward", "Backward" }

local function isFiniteNumber(v: unknown): boolean
	return type(v) == "number" and v == v and math.abs(v) ~= math.huge
end

--[[
Resolves a [KeyInput] (`Enum.KeyCode` or string name) to a valid [Enum.KeyCode].

Supports legacy UIS aliases such as `"MouseButton1"` -> `Enum.KeyCode.MouseLeftButton`.
Returns `Enum.KeyCode.None` for `nil`, `""`, `"None"`, `"Unknown"`, or invalid names.
]]
function Serializer.NormalizeKeyCode(input: Types.KeyInput?): Enum.KeyCode
	if input == nil then
		return Enum.KeyCode.None
	end
	if typeof(input) == "EnumItem" then
		if input.EnumType == Enum.KeyCode then
			return input :: Enum.KeyCode
		end
		return Enum.KeyCode.None
	end
	if type(input) == "string" then
		if input == "" or input == "None" or input == "Unknown" then
			return Enum.KeyCode.None
		end
		local alias = KEY_ALIASES[input]
		if alias then
			return alias
		end
		local resolved = Enum.KeyCode:FromName(input)
		if resolved then
			return resolved
		end
	end
	return Enum.KeyCode.None
end

--[[ Reports whether `name` is `"None"` or a valid [Enum.KeyCode] name (including supported aliases). ]]
function Serializer.IsValidKeyName(name: unknown): boolean
	if type(name) ~= "string" or name == "" then
		return false
	end
	if name == "None" or name == "Unknown" then
		return true
	end
	if KEY_ALIASES[name] then
		return true
	end
	return Enum.KeyCode:FromName(name) ~= nil
end

--[[ Infers the logical [DeviceCategory] of an [InputBinding] or [Enum.KeyCode]. ]]
function Serializer.ClassifyDevice(target: InputBinding | Enum.KeyCode): Types.DeviceCategory
	if typeof(target) == "Instance" and target:IsA("InputBinding") then
		if target.Type == Enum.InputBindingType.Scriptable then
			return "Scriptable"
		end
		if target.UIButton ~= nil then
			return "Touch"
		end
		if target.KeyCode ~= Enum.KeyCode.None then
			return Serializer.ClassifyDevice(target.KeyCode)
		end
		for _, prop in COMPOSITE_PROPS do
			local comp = (target :: any)[prop] :: Enum.KeyCode
			if comp and comp ~= Enum.KeyCode.None then
				return Serializer.ClassifyDevice(comp)
			end
		end
		return "Unknown"
	end

	local keyCode = target :: Enum.KeyCode
	if keyCode == Enum.KeyCode.None then
		return "Unknown"
	end
	local name = keyCode.Name
	if
		string.sub(name, 1, 6) == "Button"
		or string.sub(name, 1, 4) == "DPad"
		or string.sub(name, 1, 10) == "Thumbstick"
	then
		return "Gamepad"
	end
	if string.sub(name, 1, 5) == "Mouse" then
		return "Mouse"
	end
	if string.sub(name, 1, 5) == "Touch" then
		return "Touch"
	end
	return "Keyboard"
end

--[[ Converts a live [InputBinding] into a pure primitive [SerializedBinding] snapshot. ]]
function Serializer.SerializeBinding(binding: InputBinding, actionType: Enum.InputActionType): Types.SerializedBinding
	local data: Types.SerializedBinding = {}

	if binding.KeyCode ~= Enum.KeyCode.None then
		data.KeyCode = binding.KeyCode.Name
	end
	if binding.PrimaryModifier ~= Enum.KeyCode.None then
		data.PrimaryModifier = binding.PrimaryModifier.Name
	end
	if binding.SecondaryModifier ~= Enum.KeyCode.None then
		data.SecondaryModifier = binding.SecondaryModifier.Name
	end

	if actionType == Enum.InputActionType.Direction1D then
		if binding.Up ~= Enum.KeyCode.None then
			data.Up = binding.Up.Name
		end
		if binding.Down ~= Enum.KeyCode.None then
			data.Down = binding.Down.Name
		end
	elseif actionType == Enum.InputActionType.Direction2D then
		for _, prop in { "Up", "Down", "Left", "Right" } do
			local key = (binding :: any)[prop] :: Enum.KeyCode
			if key ~= Enum.KeyCode.None then
				(data :: any)[prop] = key.Name
			end
		end
	elseif actionType == Enum.InputActionType.Direction3D then
		for _, prop in COMPOSITE_PROPS do
			local key = (binding :: any)[prop] :: Enum.KeyCode
			if key ~= Enum.KeyCode.None then
				(data :: any)[prop] = key.Name
			end
		end
	end

	if actionType == Enum.InputActionType.Bool then
		if math.abs(binding.PressedThreshold - 0.5) > 1e-4 then
			data.PressedThreshold = binding.PressedThreshold
		end
		if math.abs(binding.ReleasedThreshold - 0.2) > 1e-4 then
			data.ReleasedThreshold = binding.ReleasedThreshold
		end
	elseif
		actionType == Enum.InputActionType.Direction1D
		or actionType == Enum.InputActionType.Direction2D
		or actionType == Enum.InputActionType.Direction3D
	then
		if math.abs(binding.Scale - 1) > 1e-4 then
			data.Scale = binding.Scale
		end
		if binding.ClampMagnitudeToOne == false then
			data.ClampMagnitudeToOne = false
		end
		if actionType == Enum.InputActionType.Direction2D then
			local v2 = binding.Vector2Scale
			if math.abs(v2.X - 1) > 1e-4 or math.abs(v2.Y - 1) > 1e-4 then
				data.Vector2Scale = { v2.X, v2.Y }
			end
			if math.abs(binding.ResponseCurve - 1) > 1e-4 then
				data.ResponseCurve = binding.ResponseCurve
			end
		elseif actionType == Enum.InputActionType.Direction3D then
			local v3 = binding.Vector3Scale
			if math.abs(v3.X - 1) > 1e-4 or math.abs(v3.Y - 1) > 1e-4 or math.abs(v3.Z - 1) > 1e-4 then
				data.Vector3Scale = { v3.X, v3.Y, v3.Z }
			end
		end
	end

	if data.KeyCode == nil and data.Up == nil and data.Down == nil and data.Left == nil and data.Right == nil and data.Forward == nil and data.Backward == nil then
		data.KeyCode = "None"
	end

	return data
end

--[[ Deep-compares two [SerializedBinding] tables for structural equality. ]]
function Serializer.BindingsEqual(a: Types.SerializedBinding?, b: Types.SerializedBinding?): boolean
	if a == nil and b == nil then
		return true
	end
	if a == nil or b == nil then
		return false
	end

	local function normKey(s: string?): string
		if s == nil or s == "" or s == "Unknown" then
			return "None"
		end
		return s
	end

	if normKey(a.KeyCode) ~= normKey(b.KeyCode) then
		return false
	end
	if normKey(a.PrimaryModifier) ~= normKey(b.PrimaryModifier) then
		return false
	end
	if normKey(a.SecondaryModifier) ~= normKey(b.SecondaryModifier) then
		return false
	end

	for _, prop in COMPOSITE_PROPS do
		if normKey((a :: any)[prop]) ~= normKey((b :: any)[prop]) then
			return false
		end
	end

	local function numEq(x: number?, y: number?, defaultVal: number): boolean
		return math.abs((x or defaultVal) - (y or defaultVal)) <= 1e-4
	end

	if not numEq(a.Scale, b.Scale, 1) then
		return false
	end
	if not numEq(a.ResponseCurve, b.ResponseCurve, 1) then
		return false
	end
	if not numEq(a.PressedThreshold, b.PressedThreshold, 0.5) then
		return false
	end
	if not numEq(a.ReleasedThreshold, b.ReleasedThreshold, 0.2) then
		return false
	end
	if (if a.ClampMagnitudeToOne == nil then true else a.ClampMagnitudeToOne) ~= (if b.ClampMagnitudeToOne == nil then true else b.ClampMagnitudeToOne) then
		return false
	end

	local av2, bv2 = a.Vector2Scale, b.Vector2Scale
	local ax2, ay2 = if av2 then (av2[1] or 1) else 1, if av2 then (av2[2] or 1) else 1
	local bx2, by2 = if bv2 then (bv2[1] or 1) else 1, if bv2 then (bv2[2] or 1) else 1
	if math.abs(ax2 - bx2) > 1e-4 or math.abs(ay2 - by2) > 1e-4 then
		return false
	end

	local av3, bv3 = a.Vector3Scale, b.Vector3Scale
	local ax3, ay3, az3 = if av3 then (av3[1] or 1) else 1, if av3 then (av3[2] or 1) else 1, if av3 then (av3[3] or 1) else 1
	local bx3, by3, bz3 = if bv3 then (bv3[1] or 1) else 1, if bv3 then (bv3[2] or 1) else 1, if bv3 then (bv3[3] or 1) else 1
	if math.abs(ax3 - bx3) > 1e-4 or math.abs(ay3 - by3) > 1e-4 or math.abs(az3 - bz3) > 1e-4 then
		return false
	end

	return true
end

--[[
Validates and converts a [SerializedBinding] into a runtime [BindingConfig].

Returns `nil` and an error description if any key name is invalid.
]]
function Serializer.DeserializeBinding(raw: any): (Types.BindingConfig?, string?)
	if type(raw) ~= "table" then
		return nil, "Binding entry must be a table"
	end

	local config: Types.BindingConfig = {}

	local function parseOptionalKey(fieldName: string): (Enum.KeyCode?, string?)
		local val = raw[fieldName]
		if val == nil then
			return nil, nil
		end
		if not Serializer.IsValidKeyName(val) then
			return nil, `Invalid KeyCode "{tostring(val)}" for field "{fieldName}"`
		end
		return Serializer.NormalizeKeyCode(val), nil
	end

	for _, fieldName in { "KeyCode", "PrimaryModifier", "SecondaryModifier", "Up", "Down", "Left", "Right", "Forward", "Backward" } do
		local keyEnum, err = parseOptionalKey(fieldName)
		if err then
			return nil, err
		end
		if keyEnum ~= nil then
			(config :: any)[fieldName] = keyEnum
		end
	end

	local tbl = raw :: { [string]: any }
	if type(tbl.Scale) == "number" and isFiniteNumber(tbl.Scale) then
		config.Scale = tbl.Scale
	end
	if type(tbl.ResponseCurve) == "number" and isFiniteNumber(tbl.ResponseCurve) then
		config.ResponseCurve = math.clamp(tbl.ResponseCurve, 1, 10)
	end
	if type(tbl.PressedThreshold) == "number" and isFiniteNumber(tbl.PressedThreshold) then
		config.PressedThreshold = math.clamp(tbl.PressedThreshold, 0, 1)
	end
	if type(tbl.ReleasedThreshold) == "number" and isFiniteNumber(tbl.ReleasedThreshold) then
		config.ReleasedThreshold = math.clamp(tbl.ReleasedThreshold, 0, 1)
	end
	if type(tbl.ClampMagnitudeToOne) == "boolean" then
		config.ClampMagnitudeToOne = tbl.ClampMagnitudeToOne
	end
	if type(tbl.Vector2Scale) == "table" then
		local v2 = tbl.Vector2Scale :: { any }
		if type(v2[1]) == "number" and isFiniteNumber(v2[1]) and type(v2[2]) == "number" and isFiniteNumber(v2[2]) then
			config.Vector2Scale = Vector2.new(v2[1], v2[2])
		end
	end
	if type(tbl.Vector3Scale) == "table" then
		local v3 = tbl.Vector3Scale :: { any }
		if
			type(v3[1]) == "number"
			and isFiniteNumber(v3[1])
			and type(v3[2]) == "number"
			and isFiniteNumber(v3[2])
			and type(v3[3]) == "number"
			and isFiniteNumber(v3[3])
		then
			config.Vector3Scale = Vector3.new(v3[1], v3[2], v3[3])
		end
	end

	return config, nil
end

local function cloneSerializedBinding(src: Types.SerializedBinding): Types.SerializedBinding
	local copy: Types.SerializedBinding = {
		KeyCode = src.KeyCode,
		PrimaryModifier = src.PrimaryModifier,
		SecondaryModifier = src.SecondaryModifier,
		Up = src.Up,
		Down = src.Down,
		Left = src.Left,
		Right = src.Right,
		Forward = src.Forward,
		Backward = src.Backward,
		Scale = src.Scale,
		ResponseCurve = src.ResponseCurve,
		PressedThreshold = src.PressedThreshold,
		ReleasedThreshold = src.ReleasedThreshold,
		ClampMagnitudeToOne = src.ClampMagnitudeToOne,
	}
	if src.Vector2Scale then
		copy.Vector2Scale = { src.Vector2Scale[1], src.Vector2Scale[2] }
	end
	if src.Vector3Scale then
		copy.Vector3Scale = { src.Vector3Scale[1], src.Vector3Scale[2], src.Vector3Scale[3] }
	end
	return copy
end

local function cloneOverride(src: Types.SerializedActionOverride): Types.SerializedActionOverride
	local copy: Types.SerializedActionOverride = {
		Enabled = src.Enabled,
		Hold = src.Hold,
		UpdatedAt = src.UpdatedAt,
	}
	if src.Bindings then
		local binds: { [string]: Types.SerializedBinding } = {}
		for slot, b in src.Bindings do
			binds[slot] = cloneSerializedBinding(b)
		end
		copy.Bindings = binds
	end
	return copy
end

--[[
Validates a raw profile table structure and returns `(isValid, errors)`.
]]
function Serializer.ValidateProfile(profile: unknown): (boolean, { string })
	local errors: { string } = {}
	if type(profile) ~= "table" then
		table.insert(errors, "Profile must be a table")
		return false, errors
	end

	local tbl = profile :: { [string]: any }
	if type(tbl.SchemaVersion) ~= "number" then
		table.insert(errors, "Profile.SchemaVersion must be a number")
	end
	if type(tbl.Overrides) ~= "table" then
		table.insert(errors, "Profile.Overrides must be a table")
	else
		for actionId, override in tbl.Overrides do
			if type(actionId) ~= "string" then
				table.insert(errors, "Override key must be a string")
				continue
			end
			if type(override) ~= "table" then
				table.insert(errors, `Override for "{actionId}" must be a table`)
				continue
			end
			if override.Bindings ~= nil then
				if type(override.Bindings) ~= "table" then
					table.insert(errors, `Bindings for "{actionId}" must be a table`)
				else
					for slot, rawBind in override.Bindings do
						local _, err = Serializer.DeserializeBinding(rawBind)
						if err then
							table.insert(errors, `{actionId}[{tostring(slot)}]: {err}`)
						end
					end
				end
			end
		end
	end

	return #errors == 0, errors
end

--[[
Exports a sparse [SerializedProfile] containing **only** fields that differ from each action's defaults.

Any preserved unknown overrides (from actions owned by other sub-places in the same experience)
are carried forward automatically when `unknownCache` is supplied.
]]
function Serializer.ExportOverrides(
	contexts: { [string]: any },
	activePreset: string?,
	unknownCache: { [string]: Types.SerializedActionOverride }?
): Types.SerializedProfile
	local overrides: { [string]: Types.SerializedActionOverride } = {}

	if unknownCache then
		for actionId, cached in unknownCache do
			overrides[actionId] = cloneOverride(cached)
		end
	end

	for _, ctx in contexts do
		for _, action in ctx:GetActions() do
			local defaults = action:_getDefaults()
			local entry: Types.SerializedActionOverride = {}
			local hasDiff = false

			local manualEnabled = action:IsManuallyEnabled()
			if manualEnabled ~= defaults.Enabled then
				entry.Enabled = manualEnabled
				hasDiff = true
			end

			if action:IsHold() ~= defaults.Hold then
				entry.Hold = action:IsHold()
				hasDiff = true
			end

			local currentSerialized = action:_serializeCurrentBindings()
			local bindingDiffs: { [string]: Types.SerializedBinding } = {}
			local hasBindingDiff = false

			-- Check all current slots against defaults
			for slot, curBind in currentSerialized do
				local defBind = defaults.Bindings[slot]
				if not Serializer.BindingsEqual(curBind, defBind) then
					bindingDiffs[slot] = cloneSerializedBinding(curBind)
					hasBindingDiff = true
				end
			end

			-- Check any default slot that was unbound/removed
			for slot, defBind in defaults.Bindings do
				if currentSerialized[slot] == nil then
					if not Serializer.BindingsEqual({ KeyCode = "None" }, defBind) then
						bindingDiffs[slot] = { KeyCode = "None" }
						hasBindingDiff = true
					end
				end
			end

			if hasBindingDiff then
				entry.Bindings = bindingDiffs
				hasDiff = true
			end

			if hasDiff then
				entry.UpdatedAt = action:_getUpdatedAt()
				overrides[action.Id] = entry
			else
				overrides[action.Id] = nil
			end
		end
	end

	return {
		SchemaVersion = Serializer.SchemaVersion,
		Preset = activePreset,
		Overrides = overrides,
	}
end

--[[
Exports a complete [SerializedProfile] snapshot of every registered action's current state,
regardless of whether it differs from defaults.
]]
function Serializer.ExportFull(
	contexts: { [string]: any },
	activePreset: string?,
	unknownCache: { [string]: Types.SerializedActionOverride }?
): Types.SerializedProfile
	local overrides: { [string]: Types.SerializedActionOverride } = {}

	if unknownCache then
		for actionId, cached in unknownCache do
			overrides[actionId] = cloneOverride(cached)
		end
	end

	for _, ctx in contexts do
		for _, action in ctx:GetActions() do
			overrides[action.Id] = {
				Enabled = action:IsManuallyEnabled(),
				Hold = action:IsHold(),
				Bindings = action:_serializeCurrentBindings(),
				UpdatedAt = action:_getUpdatedAt(),
			}
		end
	end

	return {
		SchemaVersion = Serializer.SchemaVersion,
		Preset = activePreset,
		Overrides = overrides,
	}
end

--[[ Encodes a [SerializedProfile] into a JSON string via `HttpService:JSONEncode`. ]]
function Serializer.EncodeJSON(profile: Types.SerializedProfile): string
	return HttpService:JSONEncode(profile)
end

--[[ Decodes a JSON string back into a raw table, returning `(profile?, err?)`. ]]
function Serializer.DecodeJSON(json: string): (Types.SerializedProfile?, string?)
	local ok, decoded = pcall(HttpService.JSONDecode, HttpService, json)
	if not ok or type(decoded) ~= "table" then
		return nil, `Failed to decode JSON profile: {tostring(decoded)}`
	end
	return decoded :: Types.SerializedProfile, nil
end

local function lookupAction(contexts: { [string]: any }, actionId: string): any?
	local slashIdx = string.find(actionId, "/", 1, true)
	if slashIdx then
		local ctxName = string.sub(actionId, 1, slashIdx - 1)
		local actName = string.sub(actionId, slashIdx + 1)
		local ctx = contexts[ctxName]
		return if ctx then ctx:GetAction(actName) else nil
	end

	-- Fallback: unique action name lookup when no context prefix was provided
	for _, ctx in contexts do
		local act = ctx:GetAction(actionId)
		if act then
			return act
		end
	end
	return nil
end

--[[
Validates, migrates, and applies a [SerializedProfile] onto registered contexts.

Returns an [ImportReport] summarizing applied, skipped, preserved, and errored entries.
]]
function Serializer.ImportOverrides(
	contexts: { [string]: any },
	rawProfile: any,
	options: Types.ImportOptions?,
	migrators: { [number]: Types.SchemaMigrator }?,
	unknownCache: { [string]: Types.SerializedActionOverride }?
): Types.ImportReport
	local report: Types.ImportReport = {
		Applied = {},
		Skipped = {},
		Preserved = {},
		Errors = {},
	}

	if rawProfile == nil then
		return report
	end
	if type(rawProfile) ~= "table" then
		table.insert(report.Errors, "Profile must be a table")
		return report
	end

	local profile: { [string]: any } = rawProfile

	-- Run sequential schema migrations when needed
	if migrators and type(profile.SchemaVersion) == "number" then
		local ver = profile.SchemaVersion
		while ver < Serializer.SchemaVersion do
			local migrator = migrators[ver]
			if not migrator then
				table.insert(report.Errors, `No schema migrator registered for version {ver}`)
				break
			end
			local ok, nextProfile = pcall(migrator, profile)
			if not ok or type(nextProfile) ~= "table" then
				table.insert(report.Errors, `Schema migrator v{ver} failed: {tostring(nextProfile)}`)
				return report
			end
			profile = nextProfile
			ver += 1
			profile.SchemaVersion = ver
		end
	end

	if type(profile.Overrides) ~= "table" then
		table.insert(report.Errors, "Profile.Overrides must be a table")
		return report
	end

	local opts: Types.ImportOptions = options or {}
	local mergeByTimestamp = if opts.MergeByTimestamp == nil then true else opts.MergeByTimestamp
	local preserveUnknown = if opts.PreserveUnknown == nil then true else opts.PreserveUnknown
	local resetMissing = if opts.ResetMissing == nil then false else opts.ResetMissing
	local ignorePermissions = if opts.IgnorePermissions == nil then false else opts.IgnorePermissions

	local seenActions: { [string]: boolean } = {}

	for actionId, override in profile.Overrides do
		if type(actionId) ~= "string" or type(override) ~= "table" then
			table.insert(report.Errors, `Malformed override entry "{tostring(actionId)}"`)
			continue
		end

		local action = lookupAction(contexts, actionId)
		if not action then
			if preserveUnknown and unknownCache then
				unknownCache[actionId] = cloneOverride(override)
				table.insert(report.Preserved, actionId)
			else
				table.insert(report.Skipped, actionId)
			end
			continue
		end

		local resolvedId: string = action.Id
		seenActions[resolvedId] = true

		local incomingUpdatedAt = if type(override.UpdatedAt) == "number" then override.UpdatedAt else 0
		local currentUpdatedAt = action:_getUpdatedAt()
		if mergeByTimestamp and incomingUpdatedAt > 0 and currentUpdatedAt > incomingUpdatedAt then
			table.insert(report.Skipped, resolvedId)
			continue
		end

		local meta = action.Metadata
		local changed = false

		if type(override.Enabled) == "boolean" then
			if ignorePermissions or meta.AllowDisable then
				action:SetEnabled(override.Enabled)
				changed = true
			else
				table.insert(report.Skipped, `{action.Id}.Enabled`)
			end
		end

		if type(override.Hold) == "boolean" then
			if ignorePermissions or meta.AllowHoldToggleSwitch then
				action:SetHold(override.Hold)
				changed = true
			else
				table.insert(report.Skipped, `{action.Id}.Hold`)
			end
		end

		if type(override.Bindings) == "table" then
			if ignorePermissions or meta.AllowRebind then
				for slot, rawBind in override.Bindings do
					if type(slot) ~= "string" then
						continue
					end
					local config, err = Serializer.DeserializeBinding(rawBind)
					if err or not config then
						table.insert(report.Errors, `{action.Id}[{slot}]: {err or "invalid binding"}`)
						continue
					end

					local hasAnyKey = config.KeyCode ~= nil and config.KeyCode ~= Enum.KeyCode.None
					if not hasAnyKey then
						for _, prop in COMPOSITE_PROPS do
							local c = (config :: any)[prop] :: Enum.KeyCode?
							if c and c ~= Enum.KeyCode.None then
								hasAnyKey = true
								break
							end
						end
					end

					if not hasAnyKey then
						action:Unbind(slot)
					else
						action:Bind(slot, config)
					end
					changed = true
				end
			else
				table.insert(report.Skipped, `{action.Id}.Bindings`)
			end
		end

		if changed then
			action:_setUpdatedAt(math.max(currentUpdatedAt, incomingUpdatedAt))
			table.insert(report.Applied, resolvedId)
		end
	end

	if resetMissing then
		for _, ctx in contexts do
			for _, action in ctx:GetActions() do
				if not seenActions[action.Id] then
					action:ResetToDefaults()
				end
			end
		end
	end

	return report
end

return Serializer
