---
title: Action Mechanics
description: Hold vs Toggle, Hold-to-Charge, Cooldowns, Input Buffering, Multi-Tap, Directional bindings, and Scriptable injection.
sidebar_position: 3
---

# Action Mechanics

Native Roblox IAS intentionally leaves stateful gameplay mechanics to game code. IIAS v2.0 layers them cleanly on top of each `InputAction` via shared metatable prototypes.

## Hold vs. Toggle Mode

Set `Hold = true` (default) for press-and-hold actions (sprinting, aiming) or `Hold = false` for toggles (inventory, crouch, mouse lock):

```luau
local inventory = gameplay:Action("Inventory", {
	Hold = false, -- Toggle mode
	Bindings = { Keyboard = "Tab", Gamepad = "ButtonY" },
	Metadata = { AllowHoldToggleSwitch = true },
})

inventory.Activated:Connect(function()
	openInventory()
end)

inventory.Ended:Connect(function()
	closeInventory()
end)

-- Keep toggle state synced when the player clicks an on-screen Close button:
closeButton.Activated:Connect(function()
	closeInventory()
	inventory:SetActive(false)
end)
```

## Hold-to-Charge (`HoldDuration`)

Require holding an input for a set duration (e.g. reviving a teammate, heavy attack, loot chest). When `HoldDuration == 0`, zero `Heartbeat` listener is attached.

```luau
local revive = gameplay:Action("Revive", {
	HoldDuration = 0.8,
	Bindings = { Keyboard = "E", Gamepad = "ButtonX" },
})

revive.HoldStarted:Connect(function()
	radialBar.Visible = true
end)

revive.HoldProgress:Connect(function(alpha: number)
	radialBar.Progress = alpha -- 0..1
end)

revive.HoldCompleted:Connect(function()
	radialBar.Visible = false
	performRevive()
end)

revive.HoldCanceled:Connect(function(partialAlpha: number)
	radialBar.Visible = false
end)
```

## Cooldowns & Input Buffering

Combine `Cooldown` and `BufferTime` for crisp combat and platformer responsiveness. If the player presses Dash slightly before the cooldown finishes, IIAS buffers the press and fires it the exact moment the cooldown completes — even if the player already released the key before consumption:

```luau
local dash = gameplay:Action("Dash", {
	Cooldown = 1.2,
	BufferTime = 0.2,
	Bindings = { Keyboard = "Q", Gamepad = "ButtonB" },
})

dash.Activated:Connect(function()
	applyDashImpulse()
end)

dash.CooldownBegan:Connect(function(duration: number)
	startCooldownUI(duration)
end)

-- Manual cooldowns are also supported (e.g. until an animation finishes):
dash:StartCooldown() -- locks indefinitely
-- later:
dash:CancelCooldown() -- unlocks and consumes any valid buffered press
```

## Multi-Tap (Double-Tap / Triple-Tap)

```luau
local sprint = gameplay:Action("DoubleTapSprint", {
	TapCount = 2,
	TapWindow = 0.3,
	Bindings = { Keyboard = "W" },
})

sprint.Activated:Connect(function()
	setSprinting(true)
end)

sprint.Ended:Connect(function()
	setSprinting(false)
end)
```

## Modifiers & Per-Device Tuning

Each slot on an `Action` accepts full `InputBinding` properties, so you can tune mouse sensitivity, Y-invert, analog trigger thresholds, and thumbstick response curves per device on the **same** action:

```luau
local cameraLook = gameplay:Action("CameraLook", {
	Type = Enum.InputActionType.Direction2D,
	Bindings = {
		Mouse = { KeyCode = "MouseDelta", Scale = 0.01 },
		Gamepad = {
			KeyCode = "Thumbstick2",
			ResponseCurve = 3.0,
			Vector2Scale = Vector2.new(1, -1), -- invert Y
		},
		Keyboard = { Up = "Up", Down = "Down", Left = "Left", Right = "Right" },
	},
})

local quickSave = gameplay:Action("QuickSave", {
	Bindings = {
		Keyboard = {
			KeyCode = "S",
			PrimaryModifier = "LeftControl",
			SecondaryModifier = "LeftShift",
		},
	},
})
```

## Programmatic `Scriptable` Injection

Roblox deprecated `InputAction:Fire()` in favor of `InputBinding:Fire()` on a `Scriptable` binding. Calling `action:Fire(value)` automatically creates and reuses an internal `Enum.InputBindingType.Scriptable` binding:

```luau
-- Feed a custom on-screen virtual thumbstick into a Direction2D Move action
move:Fire(Vector2.new(stickX, stickY))

-- Reset the scriptable contribution back to neutral
move:ReleaseScriptable()
```
