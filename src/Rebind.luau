--!strict

local UserInputService = game:GetService("UserInputService")

local Signal = require("./Signal")
local Types = require("./Types")

--[[
Interactive key/button capture helper for building Settings & Rebind menus.

Listens for the next valid hardware press, supports optional modifier combos
(`Ctrl`/`Shift`/`Alt`), cancels cleanly on Escape or `ButtonB`, and filters
Roblox-reserved system keys automatically.
]]
local Rebind = {}

--[[ Handle returned by [Rebind.CaptureInput] allowing cancellation or event listening. ]]
export type CaptureHandle = {
	Completed: Signal.Signal<Types.CaptureResult>, -- Fires once with the capture result.
	Cancel: (self: CaptureHandle) -> (), -- Cancels listening immediately.
	IsActive: (self: CaptureHandle) -> boolean, -- Reports whether capture is still listening.
}

local RESERVED_KEYS: { [Enum.KeyCode]: boolean } = {
	[Enum.KeyCode.None] = true,
	[Enum.KeyCode.F9] = true, -- Developer Console
	[Enum.KeyCode.F11] = true, -- Fullscreen
	[Enum.KeyCode.F12] = true, -- Video Capture
	[Enum.KeyCode.Print] = true, -- Screenshot
	[Enum.KeyCode.ButtonStart] = true, -- Roblox Menu
}

local MODIFIER_KEYS: { [Enum.KeyCode]: boolean } = {
	[Enum.KeyCode.LeftShift] = true,
	[Enum.KeyCode.RightShift] = true,
	[Enum.KeyCode.LeftControl] = true,
	[Enum.KeyCode.RightControl] = true,
	[Enum.KeyCode.LeftAlt] = true,
	[Enum.KeyCode.RightAlt] = true,
	[Enum.KeyCode.LeftSuper] = true,
	[Enum.KeyCode.RightSuper] = true,
}

local DEFAULT_CANCEL_KEYS: { Enum.KeyCode } = {
	Enum.KeyCode.Escape,
	Enum.KeyCode.ButtonB,
}

--[[ Reports whether `keyCode` is reserved by the Roblox client and should not be rebound. ]]
function Rebind.IsReservedKey(keyCode: Enum.KeyCode): boolean
	return RESERVED_KEYS[keyCode] == true
end

--[[ Reports whether `keyCode` is a keyboard modifier key (`Shift`, `Control`, `Alt`, `Super`). ]]
function Rebind.IsModifierKey(keyCode: Enum.KeyCode): boolean
	return MODIFIER_KEYS[keyCode] == true
end

--[[ Classifies a [Enum.KeyCode] into its logical [DeviceCategory]. ]]
function Rebind.ClassifyKeyCode(keyCode: Enum.KeyCode): Types.DeviceCategory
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

local function inputObjectToKeyCode(input: InputObject): Enum.KeyCode
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		return Enum.KeyCode.MouseLeftButton
	elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
		return Enum.KeyCode.MouseRightButton
	elseif input.UserInputType == Enum.UserInputType.MouseButton3 then
		return Enum.KeyCode.MouseMiddleButton
	end
	return input.KeyCode
end

local function matchesDeviceFilter(category: Types.DeviceCategory, filter: string): boolean
	if filter == "Any" then
		return category == "Keyboard" or category == "Mouse" or category == "Gamepad"
	end
	if filter == "Keyboard" then
		return category == "Keyboard" or category == "Mouse"
	end
	return category == filter
end

--[[
Starts listening for the next valid hardware key or button press.

Returns a [CaptureHandle] whose `Completed` signal fires once with a [CaptureResult].
When `AllowModifiers` is enabled (default `true`), holding `Shift`/`Ctrl`/`Alt` and
pressing another key captures the combo, while tapping and releasing a modifier alone
captures the modifier key itself.
]]
function Rebind.CaptureInput(options: Types.CaptureOptions?): CaptureHandle
	local opts: Types.CaptureOptions = options or {}
	local deviceFilter = opts.Device or "Any"
	local allowModifiers = if opts.AllowModifiers == nil then true else opts.AllowModifiers
	local cancelList = opts.CancelKeys or DEFAULT_CANCEL_KEYS

	local cancelSet: { [Enum.KeyCode]: boolean } = {}
	for _, k in cancelList do
		cancelSet[k] = true
	end

	local blacklistSet: { [Enum.KeyCode]: boolean } = {}
	if opts.Blacklist then
		for _, k in opts.Blacklist do
			blacklistSet[k] = true
		end
	end

	local completed = Signal.new() :: Signal.Signal<Types.CaptureResult>
	local active = true
	local heldModifiers: { Enum.KeyCode } = {}
	local beganConn: RBXScriptConnection? = nil
	local endedConn: RBXScriptConnection? = nil
	local timeoutThread: thread? = nil

	local function finish(result: Types.CaptureResult)
		if not active then
			return
		end
		active = false
		if beganConn then
			beganConn:Disconnect()
			beganConn = nil
		end
		if endedConn then
			endedConn:Disconnect()
			endedConn = nil
		end
		if timeoutThread then
			local current = coroutine.running()
			if timeoutThread ~= current then
				task.cancel(timeoutThread)
			end
			timeoutThread = nil
		end
		completed:Fire(result)
	end

	beganConn = UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if not active then
			return
		end

		local keyCode = inputObjectToKeyCode(input)
		if keyCode == Enum.KeyCode.None then
			return
		end

		if cancelSet[keyCode] then
			finish({ Cancelled = true, Reason = "Cancelled" })
			return
		end

		-- Ignore pure UI clicks when capturing from a settings button unless mouse was explicitly requested
		if gameProcessed and input.UserInputType == Enum.UserInputType.MouseButton1 and deviceFilter ~= "Mouse" then
			return
		end

		if RESERVED_KEYS[keyCode] or blacklistSet[keyCode] then
			return
		end

		local category = Rebind.ClassifyKeyCode(keyCode)
		if not matchesDeviceFilter(category, deviceFilter) then
			return
		end

		if allowModifiers and MODIFIER_KEYS[keyCode] then
			if not table.find(heldModifiers, keyCode) and #heldModifiers < 2 then
				table.insert(heldModifiers, keyCode)
			end
			return
		end

		finish({
			Cancelled = false,
			Reason = "Captured",
			KeyCode = keyCode,
			PrimaryModifier = heldModifiers[1],
			SecondaryModifier = heldModifiers[2],
			Device = category,
		})
	end)

	-- If a player taps a modifier key alone (e.g. binding Sprint to LeftShift), commit on release.
	endedConn = UserInputService.InputEnded:Connect(function(input: InputObject)
		if not active or not allowModifiers then
			return
		end

		local keyCode = inputObjectToKeyCode(input)
		if not MODIFIER_KEYS[keyCode] then
			return
		end

		local idx = table.find(heldModifiers, keyCode)
		if idx then
			table.remove(heldModifiers, idx)
			if #heldModifiers == 0 then
				finish({
					Cancelled = false,
					Reason = "Captured",
					KeyCode = keyCode,
					PrimaryModifier = nil,
					SecondaryModifier = nil,
					Device = "Keyboard",
				})
			end
		end
	end)

	if opts.Timeout and opts.Timeout > 0 then
		timeoutThread = task.delay(opts.Timeout, function()
			finish({ Cancelled = true, Reason = "Timeout" })
		end)
	end

	local handle: CaptureHandle = {
		Completed = completed,
		Cancel = function(_self: CaptureHandle)
			finish({ Cancelled = true, Reason = "Cancelled" })
		end,
		IsActive = function(_self: CaptureHandle): boolean
			return active
		end,
	}

	return handle
end

--[[
Yields until the player presses a valid key/button or cancels, returning the [CaptureResult].
]]
function Rebind.CaptureInputAsync(options: Types.CaptureOptions?): Types.CaptureResult
	local handle = Rebind.CaptureInput(options)
	return handle.Completed:Wait()
end

return Rebind
