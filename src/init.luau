--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Action = require("@self/Action")
local Conflicts = require("@self/Conflicts")
local Context = require("@self/Context")
local Display = require("@self/Display")
local Rebind = require("@self/Rebind")
local Serializer = require("@self/Serializer")
local Signal = require("@self/Signal")
local Types = require("@self/Types")

--- Re-export of [Types.InputValue].
export type InputValue = Types.InputValue
--- Re-export of [Types.KeyInput].
export type KeyInput = Types.KeyInput
--- Re-export of [Types.DeviceCategory].
export type DeviceCategory = Types.DeviceCategory
--- Re-export of [Types.BindingSlot].
export type BindingSlot = Types.BindingSlot
--- Re-export of [Types.BindingConfig].
export type BindingConfig = Types.BindingConfig
--- Re-export of [Types.BindingSpec].
export type BindingSpec = Types.BindingSpec
--- Re-export of [Types.ActionMetadata].
export type ActionMetadata = Types.ActionMetadata
--- Re-export of [Types.ActionMetadataInput].
export type ActionMetadataInput = Types.ActionMetadataInput
--- Re-export of [Types.ActionConfig].
export type ActionConfig = Types.ActionConfig
--- Re-export of [Types.ContextConfig].
export type ContextConfig = Types.ContextConfig
--- Re-export of [Types.SerializedBinding].
export type SerializedBinding = Types.SerializedBinding
--- Re-export of [Types.SerializedActionOverride].
export type SerializedActionOverride = Types.SerializedActionOverride
--- Re-export of [Types.SerializedProfile].
export type SerializedProfile = Types.SerializedProfile
--- Re-export of [Types.ImportOptions].
export type ImportOptions = Types.ImportOptions
--- Re-export of [Types.ImportReport].
export type ImportReport = Types.ImportReport
--- Re-export of [Types.SchemaMigrator].
export type SchemaMigrator = Types.SchemaMigrator
--- Re-export of [Types.ConflictPolicy].
export type ConflictPolicy = Types.ConflictPolicy
--- Re-export of [Types.ConflictScope].
export type ConflictScope = Types.ConflictScope
--- Re-export of [Types.ConflictInfo].
export type ConflictInfo = Types.ConflictInfo
--- Re-export of [Types.RebindOptions].
export type RebindOptions = Types.RebindOptions
--- Re-export of [Types.RebindResult].
export type RebindResult = Types.RebindResult
--- Re-export of [Types.CaptureOptions].
export type CaptureOptions = Types.CaptureOptions
--- Re-export of [Types.CaptureResult].
export type CaptureResult = Types.CaptureResult
--- Re-export of [Rebind.CaptureHandle].
export type CaptureHandle = Rebind.CaptureHandle
--- Re-export of [Types.DisplayInfo].
export type DisplayInfo = Types.DisplayInfo

--[[
Illusion's InputActionSystem (IIAS v2.0) — a lean, native-first wrapper over
Roblox's Input Action System (`InputContext > InputAction > InputBinding`).

Adopts edit-time **Input Action Manager (IAM)** trees under `ReplicatedStorage.Inputs`
(or creates standard instances dynamically) while adding gameplay input mechanics,
context stack management, conflict resolution, interactive rebind capture, and
DataStore-ready sparse profile serialization.
]]
local IIAS = {}

--[[ Wrapper class for native [InputContext] instances. ]]
IIAS.Context = Context

--[[ Wrapper class for native [InputAction] instances. ]]
IIAS.Action = Action

--[[ Lightweight typed signal implementation. ]]
IIAS.Signal = Signal

--[[ DataStore- and JSON-safe profile serialization utilities. ]]
IIAS.Serializer = Serializer

--[[ Keybinding collision scanner. ]]
IIAS.Conflicts = Conflicts

--[[ Interactive hardware key capture utilities. ]]
IIAS.Rebind = Rebind

--[[ Cross-platform `PreferredBinding` and `InputActionLabel` helpers. ]]
IIAS.Display = Display

--[[ Shared public type definitions. ]]
IIAS.Types = Types

--[[ Fires whenever the player's `UserInputService.PreferredInput` device category changes. ]]
IIAS.PreferredInputChanged = Signal.new() :: Signal.Signal<Enum.PreferredInput>

--[[ Fires with `(action, slot)` whenever any managed action's bindings or settings change. ]]
IIAS.Changed = Signal.new() :: Signal.Signal<Action.Action, string>

local rootFolder: Folder? = nil
local contexts: { [string]: Context.Context } = {}
local contextStack: { string } = {}
local migrators: { [number]: Types.SchemaMigrator } = {}
local presets: { [string]: { [string]: Types.SerializedActionOverride } } = {}
local activePreset: string? = nil
local unknownOverrides: { [string]: Types.SerializedActionOverride } = {}

local ownerHandle: any = {
	_contexts = contexts,
	_removeContext = function(name: string)
		contexts[name] = nil
		local idx = table.find(contextStack, name)
		if idx then
			table.remove(contextStack, idx)
		end
	end,
	_onActionChanged = function(action: Action.Action, slot: string)
		IIAS.Changed:Fire(action, slot)
	end,
}

pcall(function()
	UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(function()
		IIAS.PreferredInputChanged:Fire(UserInputService.PreferredInput)
	end)
end)

--[[
Sets the root [Folder] containing [InputContext] instances.

Defaults to `ReplicatedStorage.Inputs` (Roblox's Input Action Manager convention).
]]
function IIAS.SetRoot(folder: Folder)
	rootFolder = folder
end

--[[
Returns the active root [Folder] for [InputContext] instances, locating or creating
`ReplicatedStorage.Inputs` if no custom root was configured via [IIAS.SetRoot].
]]
function IIAS.GetRoot(): Folder
	if rootFolder and rootFolder.Parent ~= nil then
		return rootFolder
	end

	local existing = ReplicatedStorage:FindFirstChild("Inputs")
	if existing and existing:IsA("Folder") then
		rootFolder = existing
		return existing
	end

	local created = Instance.new("Folder")
	created.Name = "Inputs"
	created.Parent = ReplicatedStorage
	rootFolder = created
	return created
end

--[[
Gets, adopts (if authored at edit time), or creates a [Context] wrapping a native [InputContext].
]]
function IIAS.CreateContext(name: string, config: Types.ContextConfig?): Context.Context
	local existing = contexts[name]
	if existing then
		if config then
			if config.Priority ~= nil then
				existing:SetPriority(config.Priority)
			end
			if config.Sink ~= nil then
				existing:SetSink(config.Sink)
			end
			if config.Enabled ~= nil then
				existing:SetEnabled(config.Enabled)
			end
		end
		return existing
	end

	local root = IIAS.GetRoot()
	local authored = root:FindFirstChild(name)
	local inputContext: InputContext
	if authored and authored:IsA("InputContext") then
		inputContext = authored
	else
		local created = Instance.new("InputContext")
		created.Name = name
		created.Priority = if config and config.Priority ~= nil then config.Priority else 1000
		created.Sink = if config and config.Sink ~= nil then config.Sink else false
		created.Enabled = if config and config.Enabled ~= nil then config.Enabled else true
		created.Parent = root
		inputContext = created
	end

	local wrapped = Context.new(inputContext, config, ownerHandle)
	contexts[name] = wrapped
	return wrapped
end

--[[
Scans an edit-time Input Action Manager `Folder` (defaulting to [IIAS.GetRoot]) and wraps
every [InputContext] and child [InputAction] into IIAS objects, capturing all authored
bindings as baseline defaults for DataStore diffing.
]]
function IIAS.Adopt(folder: Folder?): { [string]: Context.Context }
	if folder then
		IIAS.SetRoot(folder)
	end
	local targetRoot = IIAS.GetRoot()

	for _, child in targetRoot:GetChildren() do
		if child:IsA("InputContext") then
			local ctx = IIAS.CreateContext(child.Name)
			ctx:AdoptActions()
		end
	end

	return table.clone(contexts)
end

--[[ Returns a registered [Context] by name, or `nil` if not registered. ]]
function IIAS.GetContext(name: string): Context.Context?
	return contexts[name]
end

--[[ Returns a shallow map of all registered [Context] instances keyed by name. ]]
function IIAS.GetContexts(): { [string]: Context.Context }
	return table.clone(contexts)
end

--[[ Looks up an [Action] by explicit `(contextName, actionName)` pair. ]]
function IIAS.GetAction(contextName: string, actionName: string): Action.Action?
	local ctx = contexts[contextName]
	return if ctx then ctx:GetAction(actionName) else nil
end

--[[
Finds an [Action] by canonical `"ContextName/ActionName"` ID or by unique action name.
]]
function IIAS.FindAction(actionIdOrName: string): Action.Action?
	local slashIdx = string.find(actionIdOrName, "/", 1, true)
	if slashIdx then
		local ctxName = string.sub(actionIdOrName, 1, slashIdx - 1)
		local actName = string.sub(actionIdOrName, slashIdx + 1)
		return IIAS.GetAction(ctxName, actName)
	end

	for _, ctx in contexts do
		local found = ctx:GetAction(actionIdOrName)
		if found then
			return found
		end
	end
	return nil
end

--[[
Switches exclusive mode among `group` (or all registered contexts when `group` is omitted),
enabling `activeName` and disabling every other context in the group.
]]
function IIAS.SetActiveContext(activeName: string, group: { string }?)
	if group then
		for _, ctxName in group do
			local ctx = contexts[ctxName]
			if ctx then
				ctx:SetEnabled(ctxName == activeName)
			end
		end
	else
		for ctxName, ctx in contexts do
			ctx:SetEnabled(ctxName == activeName)
		end
	end
end

--[[
Pushes a modal [Context] onto the context stack and enables it, disabling the previously
top-most stacked context if one was active.
]]
function IIAS.PushContext(name: string): Context.Context?
	local target = contexts[name]
	if not target then
		return nil
	end

	-- Remove existing occurrence to avoid duplicate stack frames
	local existingIdx = table.find(contextStack, name)
	if existingIdx then
		table.remove(contextStack, existingIdx)
	end

	local prevName = contextStack[#contextStack]
	if prevName and prevName ~= name then
		local prevCtx = contexts[prevName]
		if prevCtx then
			prevCtx:SetEnabled(false)
		end
	end

	table.insert(contextStack, name)
	target:SetEnabled(true)
	return target
end

--[[
Pops the top-most [Context] from the stack, disables it, and re-enables the previous context underneath.
]]
function IIAS.PopContext(): Context.Context?
	local topName = table.remove(contextStack)
	if not topName then
		return nil
	end

	local popped = contexts[topName]
	if popped then
		popped:SetEnabled(false)
	end

	local nextTopName = contextStack[#contextStack]
	if nextTopName then
		local nextTop = contexts[nextTopName]
		if nextTop then
			nextTop:SetEnabled(true)
		end
	end

	return popped
end

--[[ Returns a copy of the current modal context stack (bottom to top). ]]
function IIAS.GetContextStack(): { string }
	return table.clone(contextStack)
end

--[[ Exports a sparse, DataStore-safe [SerializedProfile] containing only overrides differing from defaults. ]]
function IIAS.ExportOverrides(): Types.SerializedProfile
	return Serializer.ExportOverrides(contexts, activePreset, unknownOverrides)
end

--[[ Exports a complete [SerializedProfile] snapshot of all registered actions. ]]
function IIAS.ExportFull(): Types.SerializedProfile
	return Serializer.ExportFull(contexts, activePreset, unknownOverrides)
end

--[[ Exports the current profile encoded as a JSON string (`full = false` for sparse overrides). ]]
function IIAS.ExportJSON(full: boolean?): string
	local profile = if full then IIAS.ExportFull() else IIAS.ExportOverrides()
	return Serializer.EncodeJSON(profile)
end

--[[ Validates, migrates, and imports a [SerializedProfile] onto registered contexts. ]]
function IIAS.ImportOverrides(profile: Types.SerializedProfile?, options: Types.ImportOptions?): Types.ImportReport
	if profile and type(profile.Preset) == "string" and presets[profile.Preset] then
		IIAS.ApplyPreset(profile.Preset)
	end
	return Serializer.ImportOverrides(contexts, profile, options, migrators, unknownOverrides)
end

--[[ Decodes a JSON profile string and applies it via [IIAS.ImportOverrides]. ]]
function IIAS.ImportJSON(json: string, options: Types.ImportOptions?): Types.ImportReport
	local decoded, err = Serializer.DecodeJSON(json)
	if err or not decoded then
		return {
			Applied = {},
			Skipped = {},
			Preserved = {},
			Errors = { err or "Invalid JSON" },
		}
	end
	return IIAS.ImportOverrides(decoded, options)
end

--[[ Registers a schema migration function upgrading profiles from `fromVersion` to `fromVersion + 1`. ]]
function IIAS.RegisterMigrator(fromVersion: number, fn: Types.SchemaMigrator)
	migrators[fromVersion] = fn
end

--[[ Registers a named control preset (e.g. `"Default"`, `"Southpaw"`, `"LeftHanded"`). ]]
function IIAS.RegisterPreset(name: string, overrides: { [string]: Types.SerializedActionOverride })
	presets[name] = overrides
end

--[[ Resets all actions to defaults and applies a previously registered control preset. ]]
function IIAS.ApplyPreset(name: string): Types.ImportReport
	local presetOverrides = presets[name]
	if not presetOverrides then
		return {
			Applied = {},
			Skipped = {},
			Preserved = {},
			Errors = { `Unknown preset "{name}"` },
		}
	end

	IIAS.ResetAll()
	activePreset = name
	return Serializer.ImportOverrides(
		contexts,
		{
			SchemaVersion = Serializer.SchemaVersion,
			Preset = name,
			Overrides = presetOverrides,
		},
		{ MergeByTimestamp = false, PreserveUnknown = false, IgnorePermissions = true },
		nil,
		nil
	)
end

--[[ Returns the name of the currently active control preset, if any. ]]
function IIAS.GetActivePreset(): string?
	return activePreset
end

--[[ Scans registered contexts for bindings colliding with `(action, slot, spec)`. ]]
function IIAS.FindConflicts(
	action: Action.Action,
	slot: Types.BindingSlot,
	spec: Types.BindingSpec,
	scope: Types.ConflictScope?
): { Types.ConflictInfo }
	local config: Types.BindingConfig = if typeof(spec) == "EnumItem" or type(spec) == "string"
		then { KeyCode = spec :: Types.KeyInput }
		elseif typeof(spec) == "Instance" and spec:IsA("GuiButton") then { UIButton = spec }
		else spec :: Types.BindingConfig
	return Conflicts.FindConflicts(contexts, action, slot, config, scope)
end

--[[ Starts an interactive key/button capture session for rebind menus. ]]
function IIAS.CaptureInput(options: Types.CaptureOptions?): Rebind.CaptureHandle
	return Rebind.CaptureInput(options)
end

--[[ Yields until the player presses a valid key/button or cancels capture. ]]
function IIAS.CaptureInputAsync(options: Types.CaptureOptions?): Types.CaptureResult
	return Rebind.CaptureInputAsync(options)
end

--[[ Returns the player's current [Enum.PreferredInput] device category. ]]
function IIAS.GetPreferredInput(): Enum.PreferredInput
	return Display.GetPreferredInput()
end

--[[ Resets a single action (by `"Context/Action"` ID or unique name) back to defaults. ]]
function IIAS.ResetAction(actionIdOrName: string): boolean
	local action = IIAS.FindAction(actionIdOrName)
	if not action then
		return false
	end
	action:ResetToDefaults()
	return true
end

--[[ Resets every action inside the named [Context] back to defaults. ]]
function IIAS.ResetContext(contextName: string): boolean
	local ctx = contexts[contextName]
	if not ctx then
		return false
	end
	ctx:ResetAll()
	return true
end

--[[ Resets every registered action across all contexts back to defaults and clears active preset state. ]]
function IIAS.ResetAll()
	activePreset = nil
	for _, ctx in contexts do
		ctx:ResetAll()
	end
end

--[[
Destroys all registered [Context] and [Action] wrappers and clears internal state.

Pass `destroyInstances = true` to also destroy the underlying Roblox `InputContext` instances.
]]
function IIAS.DestroyAll(destroyInstances: boolean?)
	local copy = table.clone(contexts)
	for _, ctx in copy do
		ctx:Destroy(destroyInstances)
	end
	table.clear(contexts)
	table.clear(contextStack)
	table.clear(unknownOverrides)
	activePreset = nil
end

return IIAS
