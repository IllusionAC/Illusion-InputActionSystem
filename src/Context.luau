--!strict

local Action = require("./Action")
local Signal = require("./Signal")
local Types = require("./Types")

--[[
Metatable-backed wrapper over a native Roblox [InputContext].

Groups related [Action]s representing one input mode (such as `"Gameplay"`,
`"Menu"`, or `"Vehicle"`) using Roblox's native `Priority`, static `Sink`, and
`Enabled` properties.
]]
local Context = {}
Context.__index = Context

type OwnerHandle = {
	_contexts: { [string]: any },
	_removeContext: ((name: string) -> ())?,
	_onActionChanged: ((action: any, slot: string) -> ())?,
}

type ContextFields = {
	Name: string, -- Context name matching `Instance.Name`.
	Instance: InputContext, -- Underlying native Roblox [InputContext].
	EnabledChanged: Signal.Signal<boolean>, -- Fires whenever the context is enabled or disabled.
	_actions: { [string]: Action.Action },
	_owner: OwnerHandle?,
	_destroyed: boolean,
}

--[[ Wrapper around a native [InputContext] managing a collection of [Action] instances. ]]
export type Context = typeof(setmetatable({} :: ContextFields, Context))

--[[
Creates or adopts a [Context] wrapping `inputContext`.

Typically called via [IIAS.CreateContext] or [IIAS.Adopt].
]]
function Context.new(inputContext: InputContext, config: Types.ContextConfig?, owner: OwnerHandle?): Context
	if config then
		if config.Priority ~= nil then
			inputContext.Priority = config.Priority
		end
		if config.Sink ~= nil then
			inputContext.Sink = config.Sink
		end
		if config.Enabled ~= nil then
			inputContext.Enabled = config.Enabled
		end
	end

	local fields: ContextFields = {
		Name = inputContext.Name,
		Instance = inputContext,
		EnabledChanged = Signal.new() :: Signal.Signal<boolean>,
		_actions = {},
		_owner = owner,
		_destroyed = false,
	}

	return setmetatable(fields, Context)
end

function Context._removeAction(self: Context, actionName: string)
	self._actions[actionName] = nil
end

--[[
Gets, adopts (if already authored in Studio IAM), or creates an [Action] child under this context.
]]
function Context.Action(self: Context, name: string, config: Types.ActionConfig?): Action.Action
	local existing = self._actions[name]
	if existing then
		return existing
	end

	local authored = self.Instance:FindFirstChild(name)
	local inputAction: InputAction
	if authored and authored:IsA("InputAction") then
		inputAction = authored
	else
		local created = Instance.new("InputAction")
		created.Name = name
		created.Type = if config and config.Type then config.Type else Enum.InputActionType.Bool
		created.Parent = self.Instance
		inputAction = created
	end

	local wrapped = Action.new(self, inputAction, config, self._owner)
	self._actions[name] = wrapped
	return wrapped
end

--[[ Adopts every existing [InputAction] child authored under this [InputContext]. ]]
function Context.AdoptActions(self: Context): { [string]: Action.Action }
	for _, child in self.Instance:GetChildren() do
		if child:IsA("InputAction") and not self._actions[child.Name] then
			self._actions[child.Name] = Action.new(self, child, nil, self._owner)
		end
	end
	return self._actions
end

--[[ Returns a registered [Action] by name, or `nil` if not found. ]]
function Context.GetAction(self: Context, name: string): Action.Action?
	return self._actions[name]
end

--[[ Returns a shallow copy map of all registered [Action]s in this context. ]]
function Context.GetActions(self: Context): { [string]: Action.Action }
	return table.clone(self._actions)
end

--[[
Enables or disables this [InputContext] and propagates context visibility to child actions
without overriding each action's independent manual enabled flag.
]]
function Context.SetEnabled(self: Context, enabled: boolean)
	if self.Instance.Enabled == enabled then
		return
	end
	self.Instance.Enabled = enabled
	for _, action in self._actions do
		action:_setContextEnabled(enabled)
	end
	self.EnabledChanged:Fire(enabled)
end

--[[ Reports whether this [InputContext] is currently enabled. ]]
function Context.IsEnabled(self: Context): boolean
	return self.Instance.Enabled
end

--[[ Sets the relative `Priority` of this [InputContext] (higher numbers process input first). ]]
function Context.SetPriority(self: Context, priority: number)
	self.Instance.Priority = priority
end

--[[ Returns the current `Priority` of this [InputContext]. ]]
function Context.GetPriority(self: Context): number
	return self.Instance.Priority
end

--[[
Sets the static `Sink` property of this [InputContext].

::: warning Configuration-time only
Roblox IAS evaluates `Sink` structurally rather than conditionally per event.
Do not toggle `Sink` inside input handlers; switch input modes with [Context:SetEnabled] instead.
:::
]]
function Context.SetSink(self: Context, sink: boolean)
	self.Instance.Sink = sink
end

--[[ Returns whether this [InputContext] sinks inputs for lower-priority contexts. ]]
function Context.GetSink(self: Context): boolean
	return self.Instance.Sink
end

--[[ Resets every [Action] in this context back to its snapshotted default bindings and settings. ]]
function Context.ResetAll(self: Context)
	for _, action in self._actions do
		action:ResetToDefaults()
	end
end

--[[ Destroys all wrapped [Action]s, clears signals, and optionally destroys the underlying [InputContext]. ]]
function Context.Destroy(self: Context, destroyInstance: boolean?)
	if self._destroyed then
		return
	end
	self._destroyed = true

	local actionsCopy = table.clone(self._actions)
	for _, action in actionsCopy do
		action:Destroy(destroyInstance)
	end
	table.clear(self._actions)

	self.EnabledChanged:Destroy()

	local owner = self._owner
	if owner then
		local removeContext = owner._removeContext
		if type(removeContext) == "function" then
			(removeContext :: (string) -> ())(self.Name)
		end
	end

	if destroyInstance and self.Instance.Parent ~= nil then
		self.Instance:Destroy()
	end
end

return Context
