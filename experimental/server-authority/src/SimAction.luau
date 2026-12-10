--!strict

local StateStore = require("./StateStore")
local SATypes = require("./SATypes")

--[[
Deterministic, rollback-safe input action evaluator for `RunService:BindToSimulation()`.

Reads `InputAction:GetState()` directly, uses synchronized simulation `time()` and
fixed `dt` (never `os.clock()`, `task.delay()`, or Lua closures), and persists all
state transitions via [StateStore] predicted attributes.
]]
local SimAction = {}

local function isRawTruthy(actionType: Enum.InputActionType, raw: SATypes.SAInputValue): boolean
	if actionType == Enum.InputActionType.Bool then
		return raw == true
	elseif actionType == Enum.InputActionType.Direction1D then
		return type(raw) == "number" and raw ~= 0
	elseif actionType == Enum.InputActionType.Direction2D or actionType == Enum.InputActionType.ViewportPosition then
		return typeof(raw) == "Vector2" and (raw :: Vector2).Magnitude > 0
	end
	return typeof(raw) == "Vector3" and (raw :: Vector3).Magnitude > 0
end

--[[
Advances one deterministic simulation step for `inputAction` and returns an immutable
[SimActionFrame] describing edges, active state, cooldown, hold progress, and taps.

- Call exclusively inside `RunService:BindToSimulation()` (or deterministic unit tests).
- Never calls `InputAction:Fire()`, `InputBinding:Fire()`, `task.delay()`, or `os.clock()`.
- Pass `nowOverride` only in unit tests simulating time & rollback.
]]
function SimAction.Step(
	inputAction: InputAction,
	config: SATypes.SimActionConfig,
	dt: number,
	carrier: Instance?,
	nowOverride: number?
): SATypes.SimActionFrame<any>
	local stateCarrier: Instance = carrier or inputAction
	local prefix = config.AttributePrefix or ""
	local now = if nowOverride ~= nil then nowOverride else time()

	local initialized = stateCarrier:GetAttribute(prefix .. "_p") ~= nil
	local prev = StateStore.Read(stateCarrier, prefix)

	local nextState: SATypes.ActionSimState = {
		Pressed = prev.Pressed,
		Active = prev.Active,
		CooldownEnd = prev.CooldownEnd,
		HoldElapsed = prev.HoldElapsed,
		HoldCommitted = prev.HoldCommitted,
		TapCount = prev.TapCount,
		TapDeadline = prev.TapDeadline,
		BufferDeadline = prev.BufferDeadline,
	}

	local actionType = inputAction.Type
	local raw: SATypes.SAInputValue = inputAction:GetState()
	local rawPressed = isRawTruthy(actionType, raw)

	local justPressed = rawPressed and not prev.Pressed
	local justReleased = (not rawPressed) and prev.Pressed
	local justActivated = false
	local justDeactivated = false
	local justHoldCanceled = false

	-- Non-Bool directional/viewport actions pass raw values directly with deterministic edge tracking
	if actionType ~= Enum.InputActionType.Bool then
		nextState.Pressed = rawPressed
		nextState.Active = rawPressed
		justActivated = justPressed
		justDeactivated = justReleased

		StateStore.WriteDiff(stateCarrier, prefix, prev, nextState, initialized)
		return {
			Raw = raw,
			Active = nextState.Active,
			JustPressed = justPressed,
			JustReleased = justReleased,
			JustActivated = justActivated,
			JustDeactivated = justDeactivated,
			OnCooldown = false,
			CooldownRemaining = 0,
			HoldProgress = 0,
			JustHoldCanceled = false,
			TapCount = 0,
		}
	end

	local isHold = if config.Hold == nil then true else config.Hold
	local holdDuration = math.max(0, config.HoldDuration or 0)
	local cooldown = math.max(0, config.Cooldown or 0)
	local bufferTime = math.max(0, config.BufferTime or 0)
	local tapRequired = math.max(1, math.floor(config.TapCount or 1))
	local tapWindow = math.max(0.05, config.TapWindow or 0.3)

	local onCooldown = now < prev.CooldownEnd
	local commitActivation = false

	-- Expire stale multi-tap window cleanly
	if nextState.TapCount > 0 and now > nextState.TapDeadline then
		nextState.TapCount = 0
		nextState.TapDeadline = 0
	end

	-- 1. Handle fresh rising edge
	if justPressed then
		nextState.HoldCommitted = false
		if onCooldown then
			nextState.TapCount = 0
			nextState.TapDeadline = 0
			if bufferTime > 0 then
				nextState.BufferDeadline = now + bufferTime
			end
		else
			if tapRequired > 1 then
				if prev.TapCount > 0 and now <= prev.TapDeadline then
					nextState.TapCount = prev.TapCount + 1
				else
					nextState.TapCount = 1
				end
				nextState.TapDeadline = now + tapWindow

				if nextState.TapCount >= tapRequired then
					nextState.TapCount = 0
					nextState.TapDeadline = 0
					if holdDuration > 0 then
						nextState.HoldElapsed = 0
					else
						commitActivation = true
					end
				end
			else
				if holdDuration > 0 then
					nextState.HoldElapsed = 0
				else
					commitActivation = true
				end
			end
		end
	end

	-- 2. Consume buffered press the first step cooldown finishes within BufferTime
	if not onCooldown and nextState.BufferDeadline > 0 then
		if now <= nextState.BufferDeadline then
			nextState.BufferDeadline = 0
			if holdDuration > 0 then
				if rawPressed then
					nextState.HoldElapsed = 0
					nextState.HoldCommitted = false
				end
			else
				commitActivation = true
			end
		else
			nextState.BufferDeadline = 0
		end
	end

	-- 3. Advance deterministic Hold-to-Charge accumulator using fixed dt
	local holdProgress = 0
	if holdDuration > 0 then
		if rawPressed and not onCooldown and not nextState.HoldCommitted and (tapRequired == 1 or nextState.TapCount == 0) then
			-- Only accumulate charge if press started when not on cooldown (or buffer resumed while held)
			if justPressed or prev.HoldElapsed > 0 or (prev.Pressed and not prev.HoldCommitted) then
				nextState.HoldElapsed = prev.HoldElapsed + dt
				holdProgress = math.clamp(nextState.HoldElapsed / holdDuration, 0, 1)
				if nextState.HoldElapsed >= holdDuration then
					nextState.HoldElapsed = 0
					nextState.HoldCommitted = true
					holdProgress = 1
					commitActivation = true
				end
			end
		elseif justReleased then
			if prev.HoldElapsed > 0 and not prev.HoldCommitted then
				justHoldCanceled = true
			end
			nextState.HoldElapsed = 0
			nextState.HoldCommitted = false
		elseif not rawPressed then
			nextState.HoldElapsed = 0
			nextState.HoldCommitted = false
		end
	end

	-- 4. Commit Hold or Toggle activation
	if commitActivation then
		if isHold then
			if not prev.Active then
				justActivated = true
			end
			nextState.Active = true
			if cooldown > 0 then
				nextState.CooldownEnd = now + cooldown
			end
			-- If triggered via buffer after the player already released the button, cleanly deactivate this step
			if not rawPressed then
				nextState.Active = false
				justDeactivated = true
			end
		else
			nextState.Active = not prev.Active
			if nextState.Active then
				justActivated = true
				if cooldown > 0 then
					nextState.CooldownEnd = now + cooldown
				end
			else
				justDeactivated = true
			end
		end
	elseif justReleased and isHold and prev.Active then
		nextState.Active = false
		justDeactivated = true
	end

	nextState.Pressed = rawPressed
	StateStore.WriteDiff(stateCarrier, prefix, prev, nextState, initialized)

	local finalCooldownRem = math.max(0, nextState.CooldownEnd - now)
	return {
		Raw = raw,
		Active = nextState.Active,
		JustPressed = justPressed,
		JustReleased = justReleased,
		JustActivated = justActivated,
		JustDeactivated = justDeactivated,
		OnCooldown = finalCooldownRem > 0,
		CooldownRemaining = finalCooldownRem,
		HoldProgress = holdProgress,
		JustHoldCanceled = justHoldCanceled,
		TapCount = nextState.TapCount,
	}
end

--[[
Builds a read-only [RenderSnapshot] from `carrier`'s predicted attributes for use inside
`RunService.RenderStepped` (outside `BindToSimulation`).
]]
function SimAction.ReadRenderSnapshot(
	carrier: Instance,
	config: SATypes.SimActionConfig,
	nowOverride: number?
): SATypes.RenderSnapshot
	local now = if nowOverride ~= nil then nowOverride else time()
	local state = StateStore.Read(carrier, config.AttributePrefix)
	local rem = math.max(0, state.CooldownEnd - now)
	local holdDur = math.max(0, config.HoldDuration or 0)
	local progress = if holdDur > 0 then math.clamp(state.HoldElapsed / holdDur, 0, 1) else 0

	return {
		Active = state.Active,
		Pressed = state.Pressed,
		OnCooldown = rem > 0,
		CooldownRemaining = rem,
		HoldProgress = progress,
	}
end

return SimAction
