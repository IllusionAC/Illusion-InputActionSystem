---
title: Migrating from v1.x to v2.0
description: Side-by-side guide for upgrading projects from IIAS v1.2.5 to the native-first IIAS v2.0 architecture.
sidebar_position: 6
---

# Migrating from v1.x to v2.0

IIAS v2.0 is a clean breaking upgrade that replaces v1.x's 1-context-per-action / 1-action-per-binding mirror architecture with Roblox's intended `InputContext > InputAction > N InputBindings` tree.

## Concept Mapping

| IIAS v1.2.5 | IIAS v2.0 | Why It Changed |
| :--- | :--- | :--- |
| `IIAS.new("Jump", Bool)` | `local ctx = IIAS.CreateContext("Gameplay"); local jump = ctx:Action("Jump", { Type = Bool })` | Actions belong to real `InputContext` modes so `Priority`, `Sink`, and IAM adoption work natively. |
| `bind:AddBind("Space")` / `MainAction`, `AltAction1` | `jump:Bind("Keyboard", "Space")` / `jump:Bind("Gamepad", "ButtonA")` | Named per-device slots live on **one** `InputAction`, fixing `PreferredBinding` and `InputActionLabel`. |
| `IIAS.newContext("Menu")` + `IIAS.addContext("Menu", bind)` | `IIAS.CreateContext("Menu", { Priority = 1100, Sink = true })` | Uses real Roblox `InputContext`s instead of Lua-side `contextedBinds` tables. |
| `IIAS.enableContext("Menu", true)` | `menu:SetEnabled(true)` or `IIAS.PushContext("Menu")` | Native context toggling + built-in modal context stack. |
| `bind:SetUIButton(btn)` | `jump:BindUIButton(btn)` | Manages a named `"Touch"` `InputBinding` with auto-cleanup on `Destroying`. |
| `bind:SetCooldown(1.5)` / `bind.Cooldown.Began` | `jump:SetCooldown(1.5)` / `jump.CooldownBegan` | Direct flat signals without nested closure sub-tables. |
| `bind:SetInputBufferEnabled(true)` + `SetInputBufferTime(0.2)` | `jump:SetBufferTime(0.2)` (`0` = disabled) | Simpler single-property configuration. |
| `bind:SetTapRequired(2)` + `SetTapWindow(0.3)` | `jump:SetMultiTap(2, 0.3)` | Unified single call. |
| `bind:SetCompositeDirections(W, S, A, D)` | `move:Bind("Keyboard", { Up = "W", Down = "S", Left = "A", Right = "D" })` | Composite keys live per binding slot so Keyboard WASD and Gamepad Thumbstick1 coexist cleanly. |
| `bind:Fire(true)` (deprecated `InputAction:Fire()`) | `jump:Fire(true)` (internal `Scriptable` `InputBinding:Fire()`) | Uses Roblox's modern non-deprecated `Scriptable` binding API. |
| Manual `self.Binds` table copying | `IIAS.ExportOverrides()` / `IIAS.ImportOverrides(profile)` | Sparse, JSON/DataStore-safe profiles with multi-place `UpdatedAt` merging. |

## Before & After Example

::: code-group

```luau [v1.2.5]
local IIAS = require(ReplicatedStorage.IllusionIAS)

local dash = IIAS.new("Dash", Enum.InputActionType.Bool)
dash:AddBind("LeftShift")
dash:AddBind("ButtonB")
dash:SetCooldown(1.5)
dash:SetInputBufferEnabled(true)
dash:SetInputBufferTime(0.2)

IIAS.newContext("Gameplay")
IIAS.addContext("Gameplay", dash)

dash.Activated:Connect(function(active, pressed)
	if active and pressed then
		doDash()
	end
end)
```

```luau [v2.0]
local IIAS = require(ReplicatedStorage.IIAS)

local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000 })
local dash = gameplay:Action("Dash", {
	Type = Enum.InputActionType.Bool,
	Cooldown = 1.5,
	BufferTime = 0.2,
	Bindings = {
		Keyboard = "LeftShift",
		Gamepad = "ButtonB",
	},
})

dash.Activated:Connect(function()
	doDash()
end)
```

:::

## Need the Old v1.2.5 Snapshot?

The final v1.2.5 codebase (including pre-v2.0 hotfixes) is preserved on the repository's `v1.2.5-wip` branch and Wally version `1.2.5`.
