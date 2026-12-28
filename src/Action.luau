--!strict

local RunService = game:GetService("RunService")

local Conflicts = require("./Conflicts")
local Display = require("./Display")
local Serializer = require("./Serializer")
local Signal = require("./Signal")
local Types = require("./Types")

--[[
Metatable-backed wrapper over a single native Roblox [InputAction].

All per-device [InputBinding] slots (`Keyboard`, `Gamepad`, `Touch`, `Mouse`,
`Scriptable`, etc.) live directly under `self.Instance`, keeping Roblox's native
[InputAction.PreferredBinding], [InputActionLabel], and multi-device aggregation
working out of the box while adding Hold/Toggle, Hold-to-Charge, Cooldowns,
Input Buffering, Multi-Tap, and DataStore override tracking.
]]
local Action = {}
Action.__index = Action

local SCRIPTABLE_SLOT = "__Scriptable"
local DEFAULT_TOUCH_SLOT = "Touch"
local COMPOSITE_PROPS = { "Up", "Down", "Left", "Right", "Forward", "Backward" }

type ActionDefaults = {
	Enabled: boolean,
	Hold: boolean,
	Bindings: { [string]: Types.SerializedBinding },
}

type OwnerHandle = {
	_contexts: { [string]: any },
	_removeContext: ((name: string) -> ())?,
	_onActionChanged: ((action: any, slot: string) -> ())?,
}

type ActionFields = {
	Name: string, -- Action instance name.
	Id: string, -- Canonical `"ContextName/ActionName"` identifier used in DataStore profiles.
	Instance: InputAction, -- Underlying native Roblox [InputAction].
	Context: any, -- Owning [Context] wrapper.
	Type: Enum.InputActionType, -- Value type (`Bool`, `Direction1D`, `Direction2D`, `Direction3D`, `ViewportPosition`).
	Metadata: Types.ActionMetadata, -- Display & permission metadata for Settings menus.

	Pressed: Signal.Signal<>, -- Fires on raw native `InputAction.Pressed` (Bool actions).
	Released: Signal.Signal<>, -- Fires on raw native `InputAction.Released` (Bool actions).
	StateChanged: Signal.Signal<Types.InputValue>, -- Fires whenever the aggregated native state changes.
	Activated: Signal.Signal<Types.InputValue>, -- Fires when gameplay activation succeeds (after cooldown/charge/multi-tap).
	Ended: Signal.Signal<Types.InputValue>, -- Fires when gameplay activation ends (release in Hold mode or second press in Toggle mode).
	HoldStarted: Signal.Signal<>, -- Fires when a charged hold (`HoldDuration > 0`) begins.
	HoldProgress: Signal.Signal<number>, -- Fires each Heartbeat with normalized charge progress (`0..1`).
	HoldCompleted: Signal.Signal<>, -- Fires when `HoldDuration` is reached.
	HoldCanceled: Signal.Signal<number>, -- Fires with partial progress (`0..1`) if released before `HoldDuration`.
	CooldownBegan: Signal.Signal<number>, -- Fires with cooldown duration in seconds when cooldown starts.
	CooldownEnded: Signal.Signal<>, -- Fires when cooldown finishes or is cancelled.
	PreferredBindingChanged: Signal.Signal<InputBinding?>, -- Fires when `InputAction.PreferredBinding` switches devices.
	BindingsChanged: Signal.Signal<string>, -- Fires with the modified slot name whenever bindings or settings change.

	_owner: OwnerHandle?,
	_destroyed: boolean,
	_manualEnabled: boolean,
	_contextEnabled: boolean,
	_hold: boolean,
	_active: boolean,
	_isHardwareHeld: boolean,
	_holdDuration: number,
	_charging: boolean,
	_chargeElapsed: number,
	_chargeConn: RBXScriptConnection?,
	_cooldown: number,
	_cooldownUntil: number,
	_manualCooldown: boolean,
	_onCooldown: boolean,
	_cooldownThread: thread?,
	_bufferTime: number,
	_bufferedAt: number?,
	_tapRequired: number,
	_tapWindow: number,
	_tapCount: number,
	_lastTapAt: number,
	_uiButton: GuiButton?,
	_uiModifier: GuiButton?,
	_uiButtonEnabled: boolean,
	_uiSlotName: string,
	_uiButtonDestroyConn: RBXScriptConnection?,
	_uiModifierDestroyConn: RBXScriptConnection?,
	_updatedAt: number,
	_defaults: ActionDefaults,
	_connections: { RBXScriptConnection },
}

--[[ Wrapper around a native [InputAction] managed by a [Context]. ]]
export type Action = typeof(setmetatable({} :: ActionFields, Action))

local function zeroValueForType(actionType: Enum.InputActionType): Types.InputValue
	if actionType == Enum.InputActionType.Bool then
		return false
	elseif actionType == Enum.InputActionType.Direction1D then
		return 0
	elseif actionType == Enum.InputActionType.Direction2D or actionType == Enum.InputActionType.ViewportPosition then
		return Vector2.zero
	end
	return Vector3.zero
end

local function isValueNonZero(actionType: Enum.InputActionType, value: Types.InputValue): boolean
	if actionType == Enum.InputActionType.Bool then
		return value == true
	elseif actionType == Enum.InputActionType.Direction1D then
		return type(value) == "number" and value ~= 0
	elseif actionType == Enum.InputActionType.Direction2D or actionType == Enum.InputActionType.ViewportPosition then
		return typeof(value) == "Vector2" and (value :: Vector2).Magnitude > 0
	end
	return typeof(value) == "Vector3" and (value :: Vector3).Magnitude > 0
end

local function normalizeSpec(spec: Types.BindingSpec): Types.BindingConfig
	if typeof(spec) == "EnumItem" or type(spec) == "string" then
		return { KeyCode = spec :: Types.KeyInput }
	end
	if typeof(spec) == "Instance" and spec:IsA("GuiButton") then
		return { UIButton = spec }
	end
	return spec :: Types.BindingConfig
end

local function applyConfigToBinding(binding: InputBinding, config: Types.BindingConfig, actionType: Enum.InputActionType)
	if config.Type ~= nil then
		binding.Type = config.Type
	end

	if config.KeyCode ~= nil then
		binding.KeyCode = Serializer.NormalizeKeyCode(config.KeyCode)
	end
	if config.PrimaryModifier ~= nil then
		binding.PrimaryModifier = Serializer.NormalizeKeyCode(config.PrimaryModifier)
	end
	if config.SecondaryModifier ~= nil then
		binding.SecondaryModifier = Serializer.NormalizeKeyCode(config.SecondaryModifier)
	end

	-- Apply composite directions strictly for compatible directional action types
	if actionType == Enum.InputActionType.Direction1D then
		if config.Up ~= nil then
			binding.Up = Serializer.NormalizeKeyCode(config.Up)
		end
		if config.Down ~= nil then
			binding.Down = Serializer.NormalizeKeyCode(config.Down)
		end
	elseif actionType == Enum.InputActionType.Direction2D then
		for _, prop in { "Up", "Down", "Left", "Right" } do
			local val = (config :: any)[prop]
			if val ~= nil then
				(binding :: any)[prop] = Serializer.NormalizeKeyCode(val)
			end
		end
	elseif actionType == Enum.InputActionType.Direction3D then
		for _, prop in COMPOSITE_PROPS do
			local val = (config :: any)[prop]
			if val ~= nil then
				(binding :: any)[prop] = Serializer.NormalizeKeyCode(val)
			end
		end
	end

	if config.UIButton ~= nil then
		binding.UIButton = config.UIButton
	end
	if config.UIModifier ~= nil then
		binding.UIModifier = config.UIModifier
	end

	if config.Scale ~= nil then
		binding.Scale = config.Scale
	end
	if config.Vector2Scale ~= nil and actionType == Enum.InputActionType.Direction2D then
		binding.Vector2Scale = config.Vector2Scale
	end
	if config.Vector3Scale ~= nil and actionType == Enum.InputActionType.Direction3D then
		binding.Vector3Scale = config.Vector3Scale
	end
	if config.ResponseCurve ~= nil and actionType == Enum.InputActionType.Direction2D then
		binding.ResponseCurve = math.clamp(config.ResponseCurve, 1, 10)
	end
	if config.PressedThreshold ~= nil and actionType == Enum.InputActionType.Bool then
		binding.PressedThreshold = math.clamp(config.PressedThreshold, 0, 1)
	end
	if config.ReleasedThreshold ~= nil and actionType == Enum.InputActionType.Bool then
		binding.ReleasedThreshold = math.clamp(config.ReleasedThreshold, 0, 1)
	end
	if config.ClampMagnitudeToOne ~= nil and actionType ~= Enum.InputActionType.Bool and actionType ~= Enum.InputActionType.ViewportPosition then
		binding.ClampMagnitudeToOne = config.ClampMagnitudeToOne
	end
	if config.PointerIndex ~= nil then
		binding.PointerIndex = math.clamp(math.floor(config.PointerIndex), 0, 10)
	end
	if config.DisplayName ~= nil then
		binding.DisplayName = config.DisplayName
	end
	if config.DisplayImage ~= nil then
		binding.DisplayImage = config.DisplayImage
	end
end

--[[
Creates or adopts an [Action] wrapping `inputAction` inside `context`.

Typically called indirectly via [Context:Action] or [IIAS.Adopt].
]]
function Action.new(context: any, inputAction: InputAction, config: Types.ActionConfig?, owner: OwnerHandle?): Action
	local cfg: Types.ActionConfig = config or {}
	local metaInput: Types.ActionMetadataInput = cfg.Metadata or {}

	local actionType = cfg.Type or inputAction.Type
	if inputAction.Type ~= actionType then
		inputAction.Type = actionType
	end

	local displayName = metaInput.DisplayName
		or (if inputAction.DisplayName ~= "" then inputAction.DisplayName else inputAction.Name)
	pcall(function()
		inputAction.DisplayName = displayName
	end)

	local metadata: Types.ActionMetadata = {
		DisplayName = displayName,
		Category = metaInput.Category or context.Name,
		AllowRebind = if metaInput.AllowRebind == nil then true else metaInput.AllowRebind,
		AllowDisable = if metaInput.AllowDisable == nil then true else metaInput.AllowDisable,
		AllowHoldToggleSwitch = if metaInput.AllowHoldToggleSwitch == nil then false else metaInput.AllowHoldToggleSwitch,
		Tags = metaInput.Tags,
	}

	local initialEnabled = if cfg.Enabled == nil then inputAction.Enabled else cfg.Enabled
	local initialHold = if cfg.Hold == nil then true else cfg.Hold

	local fields: ActionFields = {
		Name = inputAction.Name,
		Id = `{context.Name}/{inputAction.Name}`,
		Instance = inputAction,
		Context = context,
		Type = actionType,
		Metadata = metadata,

		Pressed = Signal.new() :: Signal.Signal<>,
		Released = Signal.new() :: Signal.Signal<>,
		StateChanged = Signal.new() :: Signal.Signal<Types.InputValue>,
		Activated = Signal.new() :: Signal.Signal<Types.InputValue>,
		Ended = Signal.new() :: Signal.Signal<Types.InputValue>,
		HoldStarted = Signal.new() :: Signal.Signal<>,
		HoldProgress = Signal.new() :: Signal.Signal<number>,
		HoldCompleted = Signal.new() :: Signal.Signal<>,
		HoldCanceled = Signal.new() :: Signal.Signal<number>,
		CooldownBegan = Signal.new() :: Signal.Signal<number>,
		CooldownEnded = Signal.new() :: Signal.Signal<>,
		PreferredBindingChanged = Signal.new() :: Signal.Signal<InputBinding?>,
		BindingsChanged = Signal.new() :: Signal.Signal<string>,

		_owner = owner,
		_destroyed = false,
		_manualEnabled = initialEnabled,
		_contextEnabled = context:IsEnabled(),
		_hold = initialHold,
		_active = false,
		_isHardwareHeld = false,
		_holdDuration = math.max(0, cfg.HoldDuration or 0),
		_charging = false,
		_chargeElapsed = 0,
		_chargeConn = nil,
		_cooldown = math.max(0, cfg.Cooldown or 0),
		_cooldownUntil = 0,
		_manualCooldown = false,
		_onCooldown = false,
		_cooldownThread = nil,
		_bufferTime = math.max(0, cfg.BufferTime or 0),
		_bufferedAt = nil,
		_tapRequired = math.max(1, math.floor(cfg.TapCount or 1)),
		_tapWindow = math.max(0.05, cfg.TapWindow or 0.3),
		_tapCount = 0,
		_lastTapAt = -math.huge,
		_uiButton = nil,
		_uiModifier = nil,
		_uiButtonEnabled = true,
		_uiSlotName = DEFAULT_TOUCH_SLOT,
		_uiButtonDestroyConn = nil,
		_uiModifierDestroyConn = nil,
		_updatedAt = 0,
		_defaults = {
			Enabled = initialEnabled,
			Hold = initialHold,
			Bindings = {},
		},
		_connections = {},
	}

	local self: Action = setmetatable(fields, Action)

	if cfg.Bindings then
		for slot, spec in cfg.Bindings do
			self:_applyBindingInternal(slot, normalizeSpec(spec), false)
		end
	end

	for _, child in inputAction:GetChildren() do
		if child:IsA("InputBinding") and child.UIButton ~= nil then
			self._uiButton = child.UIButton
			self._uiModifier = child.UIModifier
			self._uiSlotName = child.Name
			break
		end
	end

	self:SnapshotDefaults()
	self:_syncEnabled()
	self:_wireNativeEvents()

	return self
end

function Action._wireNativeEvents(self: Action)
	local inst = self.Instance

	if self.Type == Enum.InputActionType.Bool then
		table.insert(self._connections, inst.Pressed:Connect(function()
			self:_onNativePressed()
		end))
		table.insert(self._connections, inst.Released:Connect(function()
			self:_onNativeReleased()
		end))
	end

	table.insert(self._connections, inst.StateChanged:Connect(function(value: any)
		self:_onNativeStateChanged(value :: Types.InputValue)
	end))

	table.insert(self._connections, inst:GetPropertyChangedSignal("PreferredBinding"):Connect(function()
		self.PreferredBindingChanged:Fire(inst.PreferredBinding)
	end))
end

function Action._cancelCharge(self: Action, emitCanceled: boolean)
	if not self._charging then
		return
	end
	self._charging = false
	if self._chargeConn then
		self._chargeConn:Disconnect()
		self._chargeConn = nil
	end
	local progress = if self._holdDuration > 0 then math.clamp(self._chargeElapsed / self._holdDuration, 0, 1) else 0
	self._chargeElapsed = 0
	if emitCanceled then
		self.HoldCanceled:Fire(progress)
	end
end

function Action._commitActivation(self: Action)
	if not self:IsEnabled() then
		return
	end

	if self._hold then
		self._active = true
		self.Activated:Fire(true)
		if self._cooldown > 0 then
			self:StartCooldown(self._cooldown)
		end
		if not self._isHardwareHeld then
			self._active = false
			self.Ended:Fire(false)
		end
	else
		self._active = not self._active
		if self._active then
			self.Activated:Fire(true)
			if self._cooldown > 0 then
				self:StartCooldown(self._cooldown)
			end
		else
			self.Ended:Fire(false)
		end
	end
end

function Action._startCharge(self: Action)
	self:_cancelCharge(false)
	self._charging = true
	self._chargeElapsed = 0
	self.HoldStarted:Fire()

	self._chargeConn = RunService.Heartbeat:Connect(function(dt: number)
		if not self._charging or not self:IsEnabled() then
			self:_cancelCharge(true)
			return
		end
		self._chargeElapsed += dt
		local progress = math.clamp(self._chargeElapsed / self._holdDuration, 0, 1)
		self.HoldProgress:Fire(progress)

		if self._chargeElapsed >= self._holdDuration then
			self._charging = false
			if self._chargeConn then
				self._chargeConn:Disconnect()
				self._chargeConn = nil
			end
			self._chargeElapsed = 0
			self.HoldCompleted:Fire()
			self:_commitActivation()
		end
	end)
end

function Action._onNativePressed(self: Action)
	if not self:IsEnabled() then
		return
	end

	self._isHardwareHeld = true
	self.Pressed:Fire()

	local now = os.clock()
	if self:IsOnCooldown() then
		self._tapCount = 0
		if self._bufferTime > 0 then
			self._bufferedAt = now
		end
		return
	end

	if self._tapRequired > 1 then
		if (now - self._lastTapAt) <= self._tapWindow then
			self._tapCount += 1
		else
			self._tapCount = 1
		end
		self._lastTapAt = now
		if self._tapCount < self._tapRequired then
			return
		end
		self._tapCount = 0
	end

	if self._holdDuration > 0 then
		self:_startCharge()
	else
		self:_commitActivation()
	end
end

function Action._onNativeReleased(self: Action)
	self._isHardwareHeld = false
	self.Released:Fire()

	if self._charging then
		self:_cancelCharge(true)
		return
	end

	if self._hold and self._active then
		self._active = false
		self.Ended:Fire(false)
	end
end

function Action._onNativeStateChanged(self: Action, value: Types.InputValue)
	self.StateChanged:Fire(value)
	if self.Type == Enum.InputActionType.Bool then
		return
	end

	local nonZero = isValueNonZero(self.Type, value)
	if nonZero then
		self._active = true
		self.Activated:Fire(value)
	elseif self._active then
		self._active = false
		self.Ended:Fire(zeroValueForType(self.Type))
	end
end

function Action._tryConsumeBuffer(self: Action)
	local bufferedAt = self._bufferedAt
	if not bufferedAt then
		return
	end
	self._bufferedAt = nil

	if not self:IsEnabled() or self:IsOnCooldown() then
		return
	end
	if (os.clock() - bufferedAt) > self._bufferTime then
		return
	end

	if self._holdDuration > 0 then
		if self._isHardwareHeld then
			self:_startCharge()
		end
	else
		self:_commitActivation()
	end
end

function Action._syncEnabled(self: Action)
	local effective = self._manualEnabled and self._contextEnabled
	if self.Instance.Enabled ~= effective then
		self.Instance.Enabled = effective
	end

	if not effective then
		self:_cancelCharge(false)
		self._bufferedAt = nil
		self._tapCount = 0
		self._isHardwareHeld = false
		if self._active then
			self._active = false
			self.Ended:Fire(zeroValueForType(self.Type))
		end
	end
end

function Action._setContextEnabled(self: Action, enabled: boolean)
	self._contextEnabled = enabled
	self:_syncEnabled()
end

function Action._notifyChanged(self: Action, slot: string)
	self.BindingsChanged:Fire(slot)
	local owner = self._owner
	if owner then
		local onChanged = owner._onActionChanged
		if type(onChanged) == "function" then
			(onChanged :: (Action, string) -> ())(self, slot)
		end
	end
end

function Action._applyBindingInternal(self: Action, slot: string, config: Types.BindingConfig, markModified: boolean): InputBinding
	local existing = self.Instance:FindFirstChild(slot)
	local binding: InputBinding

	if existing and existing:IsA("InputBinding") then
		binding = existing
		binding.KeyCode = Enum.KeyCode.None
		binding.PrimaryModifier = Enum.KeyCode.None
		binding.SecondaryModifier = Enum.KeyCode.None
		if self.Type ~= Enum.InputActionType.Bool and self.Type ~= Enum.InputActionType.ViewportPosition then
			binding.Up = Enum.KeyCode.None
			binding.Down = Enum.KeyCode.None
			binding.Left = Enum.KeyCode.None
			binding.Right = Enum.KeyCode.None
			binding.Forward = Enum.KeyCode.None
			binding.Backward = Enum.KeyCode.None
		end
	else
		local created = Instance.new("InputBinding")
		created.Name = slot
		created.Parent = self.Instance
		binding = created
	end

	applyConfigToBinding(binding, config, self.Type)

	if markModified then
		self._updatedAt = os.time()
		self:_notifyChanged(slot)
	end

	return binding
end

function Action._serializeCurrentBindings(self: Action): { [string]: Types.SerializedBinding }
	local out: { [string]: Types.SerializedBinding } = {}
	for _, child in self.Instance:GetChildren() do
		if child:IsA("InputBinding") then
			if child.Name == SCRIPTABLE_SLOT or child.Type == Enum.InputBindingType.Scriptable then
				continue
			end
			if child.UIButton ~= nil then
				continue
			end
			out[child.Name] = Serializer.SerializeBinding(child, self.Type)
		end
	end
	return out
end

function Action._getDefaults(self: Action): ActionDefaults
	return self._defaults
end

function Action._getUpdatedAt(self: Action): number
	return self._updatedAt
end

function Action._setUpdatedAt(self: Action, ts: number)
	self._updatedAt = ts
end

--[[
Captures the action's current `Enabled`, `Hold`, and hardware [InputBinding] slots
as its baseline defaults for [Serializer.ExportOverrides] and [Action:ResetToDefaults].
]]
function Action.SnapshotDefaults(self: Action)
	self._defaults = {
		Enabled = self._manualEnabled,
		Hold = self._hold,
		Bindings = self:_serializeCurrentBindings(),
	}
end

--[[
Creates or updates a named [InputBinding] slot on this action.

Accepts a key code (`Enum.KeyCode.E` or `"E"`), a [GuiButton], or a full [BindingConfig] table.
]]
function Action.Bind(self: Action, slot: Types.BindingSlot, spec: Types.BindingSpec): InputBinding
	local config = normalizeSpec(spec)
	if config.UIButton ~= nil then
		self:BindUIButton(config.UIButton, config.UIModifier, slot)
		return self.Instance:FindFirstChild(slot) :: InputBinding
	end
	return self:_applyBindingInternal(slot, config, true)
end

--[[
Rebinds `slot` to `spec` with permission guards and optional conflict detection/resolution.

Supports `ConflictPolicy` modes `"Allow"`, `"Warn"`, `"Swap"`, `"UnbindOther"`, and `"Block"`.
]]
function Action.Rebind(self: Action, slot: Types.BindingSlot, spec: Types.BindingSpec, options: Types.RebindOptions?): Types.RebindResult
	local opts: Types.RebindOptions = options or {}
	if not opts.SkipValidation and not self.Metadata.AllowRebind then
		return { Ok = false, Reason = "NotAllowed", Conflicts = {} }
	end

	local config = normalizeSpec(spec)
	local policy: Types.ConflictPolicy = opts.ConflictPolicy or "Allow"
	local conflicts: { Types.ConflictInfo } = {}
	local owner = self._owner

	if policy ~= "Allow" and owner and owner._contexts then
		conflicts = Conflicts.FindConflicts(owner._contexts, self, slot, config, opts.ConflictScope)
	end

	if #conflicts > 0 then
		if policy == "Block" then
			return { Ok = false, Reason = "ConflictBlocked", Conflicts = conflicts }
		elseif policy == "Warn" then
			warn(`[IIAS] Keybind conflict on {self.Id}[{slot}] with {conflicts[1].ActionId}[{conflicts[1].Slot}] ({conflicts[1].KeyCode.Name})`)
		elseif policy == "UnbindOther" and owner then
			for _, info in conflicts do
				local otherCtx = owner._contexts[info.ContextName]
				local otherAction = if otherCtx then otherCtx:GetAction(info.ActionName) else nil
				if otherAction then
					otherAction:Unbind(info.Slot)
				end
			end
		elseif policy == "Swap" and owner then
			local prevBinding = self:GetBinding(slot)
			local prevSerialized = if prevBinding then Serializer.SerializeBinding(prevBinding, self.Type) else nil
			local first = conflicts[1]
			local otherCtx = owner._contexts[first.ContextName]
			local otherAction = if otherCtx then otherCtx:GetAction(first.ActionName) else nil
			if otherAction then
				if prevSerialized then
					local prevConfig = Serializer.DeserializeBinding(prevSerialized)
					if prevConfig then
						otherAction:_applyBindingInternal(first.Slot, prevConfig, true)
					else
						otherAction:Unbind(first.Slot)
					end
				else
					otherAction:Unbind(first.Slot)
				end
			end
		end
	end

	self:_applyBindingInternal(slot, config, true)
	return { Ok = true, Reason = nil, Conflicts = conflicts }
end

--[[ Removes a named [InputBinding] slot from this action. ]]
function Action.Unbind(self: Action, slot: Types.BindingSlot): boolean
	local child = self.Instance:FindFirstChild(slot)
	if child and child:IsA("InputBinding") then
		child:Destroy()
		self._updatedAt = os.time()
		self:_notifyChanged(slot)
		return true
	end
	return false
end

--[[ Returns the [InputBinding] for `slot`, or `nil` if unbound. ]]
function Action.GetBinding(self: Action, slot: Types.BindingSlot): InputBinding?
	local child = self.Instance:FindFirstChild(slot)
	if child and child:IsA("InputBinding") then
		return child
	end
	return nil
end

--[[ Returns a dictionary of all named [InputBinding] children (excluding the internal scriptable binding). ]]
function Action.GetBindings(self: Action): { [string]: InputBinding }
	local out: { [string]: InputBinding } = {}
	for _, child in self.Instance:GetChildren() do
		if child:IsA("InputBinding") and child.Name ~= SCRIPTABLE_SLOT then
			out[child.Name] = child
		end
	end
	return out
end

--[[
Attaches or detaches an on-screen [GuiButton] (and optional `UIModifier` button) for touch/HUD controls.

Automatically cleans up if the button is destroyed.
]]
function Action.BindUIButton(self: Action, button: GuiButton?, modifier: GuiButton?, slot: string?)
	local slotName = slot or self._uiSlotName
	self._uiSlotName = slotName

	if self._uiButtonDestroyConn then
		self._uiButtonDestroyConn:Disconnect()
		self._uiButtonDestroyConn = nil
	end
	if self._uiModifierDestroyConn then
		self._uiModifierDestroyConn:Disconnect()
		self._uiModifierDestroyConn = nil
	end

	self._uiButton = button
	self._uiModifier = modifier

	local existing = self.Instance:FindFirstChild(slotName)
	if existing and existing:IsA("InputBinding") then
		existing:Destroy()
	end

	if button and self._uiButtonEnabled then
		local uiBinding = Instance.new("InputBinding")
		uiBinding.Name = slotName
		uiBinding.UIButton = button
		if modifier then
			uiBinding.UIModifier = modifier
		end
		uiBinding.Parent = self.Instance
	end

	if button then
		self._uiButtonDestroyConn = button.Destroying:Connect(function()
			if not self._destroyed then
				self:BindUIButton(nil, nil, slotName)
			end
		end)
	end
	if modifier then
		self._uiModifierDestroyConn = modifier.Destroying:Connect(function()
			if not self._destroyed then
				self:BindUIButton(self._uiButton, nil, slotName)
			end
		end)
	end

	self:_notifyChanged(slotName)
end

--[[ Enables or disables the attached `UIButton` touch binding without losing the button reference. ]]
function Action.SetUIButtonEnabled(self: Action, enabled: boolean)
	if self._uiButtonEnabled == enabled then
		return
	end
	self._uiButtonEnabled = enabled
	self:BindUIButton(self._uiButton, self._uiModifier, self._uiSlotName)
end

--[[ Returns the live aggregated value directly from `InputAction:GetState()` (recommended for continuous per-frame polling). ]]
function Action.GetState(self: Action): Types.InputValue
	return self.Instance:GetState()
end

--[[ Returns whether the action is currently active (pressed in Hold mode, toggled on in Toggle mode, or non-zero directional). ]]
function Action.IsActive(self: Action): boolean
	return self._active
end

--[[
Programmatically syncs the active state (useful for Toggle-mode UI close buttons so reopening does not require a double press).
]]
function Action.SetActive(self: Action, active: boolean)
	if self._active == active then
		return
	end
	self._active = active
	if active then
		self.Activated:Fire(if self.Type == Enum.InputActionType.Bool then true else self:GetState())
	else
		self.Ended:Fire(zeroValueForType(self.Type))
	end
end

--[[ Enables or disables this action independently of its parent [Context]'s enabled state. ]]
function Action.SetEnabled(self: Action, enabled: boolean)
	if self._manualEnabled == enabled then
		return
	end
	self._manualEnabled = enabled
	self._updatedAt = os.time()
	self:_syncEnabled()
	self:_notifyChanged("Enabled")
end

--[[ Reports whether this action is effectively enabled (both the action and its [Context] are enabled). ]]
function Action.IsEnabled(self: Action): boolean
	return self._manualEnabled and self._contextEnabled
end

--[[ Reports whether this action's own enabled flag is set, independent of its parent [Context]'s enabled state. ]]
function Action.IsManuallyEnabled(self: Action): boolean
	return self._manualEnabled
end

--[[ Switches between Hold mode (`true`) and Toggle mode (`false`). ]]
function Action.SetHold(self: Action, isHold: boolean)
	if self._hold == isHold then
		return
	end
	self._hold = isHold
	self._updatedAt = os.time()
	if isHold and self._active and not self._isHardwareHeld then
		self._active = false
		self.Ended:Fire(false)
	end
	self:_notifyChanged("Hold")
end

--[[ Reports whether this action is in Hold mode (`true`) or Toggle mode (`false`). ]]
function Action.IsHold(self: Action): boolean
	return self._hold
end

--[[ Sets how many seconds the input must be held to activate (`0` disables hold-to-charge). ]]
function Action.SetHoldDuration(self: Action, seconds: number)
	self._holdDuration = math.max(0, seconds)
	if self._holdDuration == 0 and self._charging then
		self:_cancelCharge(false)
	end
end

--[[ Returns the configured hold-to-charge duration in seconds. ]]
function Action.GetHoldDuration(self: Action): number
	return self._holdDuration
end

--[[ Sets the automatic cooldown duration in seconds applied after activation (`0` disables). ]]
function Action.SetCooldown(self: Action, seconds: number)
	self._cooldown = math.max(0, seconds)
end

--[[ Returns the configured automatic cooldown duration in seconds. ]]
function Action.GetCooldown(self: Action): number
	return self._cooldown
end

--[[
Starts a cooldown immediately. Pass a positive `duration` for a timed cooldown,
or omit `duration` to place the action on manual cooldown until [Action:CancelCooldown] is called.
]]
function Action.StartCooldown(self: Action, duration: number?)
	if self._cooldownThread then
		task.cancel(self._cooldownThread)
		self._cooldownThread = nil
	end

	local wasOnCooldown = self._onCooldown
	self._onCooldown = true

	if duration ~= nil and duration > 0 then
		self._manualCooldown = false
		self._cooldownUntil = os.clock() + duration
		if not wasOnCooldown then
			self.CooldownBegan:Fire(duration)
		end
		self._cooldownThread = task.delay(duration, function()
			self._cooldownThread = nil
			if self._destroyed then
				return
			end
			if not self._manualCooldown and os.clock() >= (self._cooldownUntil - 1e-4) then
				self._onCooldown = false
				self._cooldownUntil = 0
				self.CooldownEnded:Fire()
				self:_tryConsumeBuffer()
			end
		end)
	else
		self._manualCooldown = true
		self._cooldownUntil = math.huge
		if not wasOnCooldown then
			self.CooldownBegan:Fire(math.huge)
		end
	end
end

--[[ Ends any active timed or manual cooldown immediately and consumes a buffered press if valid. ]]
function Action.CancelCooldown(self: Action)
	if self._cooldownThread then
		task.cancel(self._cooldownThread)
		self._cooldownThread = nil
	end
	local wasOn = self._onCooldown
	self._onCooldown = false
	self._manualCooldown = false
	self._cooldownUntil = 0
	if wasOn then
		self.CooldownEnded:Fire()
		self:_tryConsumeBuffer()
	end
end

--[[ Reports whether this action is currently blocked by a timed or manual cooldown. ]]
function Action.IsOnCooldown(self: Action): boolean
	if self._manualCooldown then
		return true
	end
	if self._onCooldown and os.clock() < self._cooldownUntil then
		return true
	end
	return false
end

--[[ Returns the remaining cooldown time in seconds (`0` if ready, `math.huge` if manual). ]]
function Action.GetCooldownRemaining(self: Action): number
	if self._manualCooldown then
		return math.huge
	end
	if not self._onCooldown then
		return 0
	end
	return math.max(0, self._cooldownUntil - os.clock())
end

--[[ Sets the input buffer window in seconds (`0` disables buffering). ]]
function Action.SetBufferTime(self: Action, seconds: number)
	self._bufferTime = math.max(0, seconds)
end

--[[ Returns the configured input buffer window in seconds. ]]
function Action.GetBufferTime(self: Action): number
	return self._bufferTime
end

--[[ Configures multi-tap activation (e.g. `SetMultiTap(2, 0.3)` for double-tap). ]]
function Action.SetMultiTap(self: Action, requiredTaps: number, windowSeconds: number?)
	self._tapRequired = math.max(1, math.floor(requiredTaps))
	if windowSeconds ~= nil then
		self._tapWindow = math.max(0.05, windowSeconds)
	end
	self._tapCount = 0
end

--[[
Programmatically injects an input state through a dedicated `Enum.InputBindingType.Scriptable`
[InputBinding], avoiding deprecated `InputAction:Fire()`.
]]
function Action.Fire(self: Action, value: Types.InputValue)
	local existing = self.Instance:FindFirstChild(SCRIPTABLE_SLOT)
	local binding: InputBinding
	if existing and existing:IsA("InputBinding") then
		binding = existing
	else
		local created = Instance.new("InputBinding")
		created.Name = SCRIPTABLE_SLOT
		created.Type = Enum.InputBindingType.Scriptable
		created.Parent = self.Instance
		binding = created
	end
	binding:Fire(value)
end

--[[ Resets the internal `Scriptable` binding back to its neutral/zero state. ]]
function Action.ReleaseScriptable(self: Action)
	local existing = self.Instance:FindFirstChild(SCRIPTABLE_SLOT)
	if existing and existing:IsA("InputBinding") then
		existing:Fire(zeroValueForType(self.Type))
	end
end

--[[ Returns the native [InputAction.PreferredBinding] matching the player's current input device. ]]
function Action.GetPreferredBinding(self: Action): InputBinding?
	return self.Instance.PreferredBinding
end

--[[ Resolves cross-platform prompt text and icon content via [Display.GetDisplayInfo]. ]]
function Action.GetDisplayInfo(self: Action, slot: Types.BindingSlot?): Types.DisplayInfo
	local explicit = if slot then self:GetBinding(slot) else nil
	return Display.GetDisplayInfo(self.Instance, explicit)
end

--[[ Links a native [InputActionLabel] UI object directly to this action. ]]
function Action.BindLabel(self: Action, label: InputActionLabel)
	Display.BindLabel(label, self.Instance)
end

--[[ Restores `Enabled`, `Hold`, and all hardware binding slots back to the snapshotted defaults. ]]
function Action.ResetToDefaults(self: Action)
	local defaults = self._defaults
	self._manualEnabled = defaults.Enabled
	self._hold = defaults.Hold
	self:_syncEnabled()

	for _, child in self.Instance:GetChildren() do
		if child:IsA("InputBinding") and child.Name ~= SCRIPTABLE_SLOT and not child.UIButton then
			child:Destroy()
		end
	end

	for slot, serBind in defaults.Bindings do
		local config = Serializer.DeserializeBinding(serBind)
		if config then
			self:_applyBindingInternal(slot, config, false)
		end
	end

	self._updatedAt = os.time()
	self:_notifyChanged("*")
end

--[[ Disconnects all listeners, cancels active timers, and optionally destroys the underlying [InputAction]. ]]
function Action.Destroy(self: Action, destroyInstance: boolean?)
	if self._destroyed then
		return
	end
	self._destroyed = true

	self:_cancelCharge(false)
	if self._cooldownThread then
		task.cancel(self._cooldownThread)
		self._cooldownThread = nil
	end
	if self._uiButtonDestroyConn then
		self._uiButtonDestroyConn:Disconnect()
		self._uiButtonDestroyConn = nil
	end
	if self._uiModifierDestroyConn then
		self._uiModifierDestroyConn:Disconnect()
		self._uiModifierDestroyConn = nil
	end
	for _, conn in self._connections do
		conn:Disconnect()
	end
	table.clear(self._connections)

	self.Pressed:Destroy()
	self.Released:Destroy()
	self.StateChanged:Destroy()
	self.Activated:Destroy()
	self.Ended:Destroy()
	self.HoldStarted:Destroy()
	self.HoldProgress:Destroy()
	self.HoldCompleted:Destroy()
	self.HoldCanceled:Destroy()
	self.CooldownBegan:Destroy()
	self.CooldownEnded:Destroy()
	self.PreferredBindingChanged:Destroy()
	self.BindingsChanged:Destroy()

	local ctx = self.Context
	if ctx then
		local removeAction: ((any, string) -> ())? = (ctx :: any)._removeAction
		if removeAction then
			removeAction(ctx, self.Name)
		end
	end

	if destroyInstance and self.Instance.Parent ~= nil then
		self.Instance:Destroy()
	end
end

return Action
