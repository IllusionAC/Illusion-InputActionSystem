---
title: Getting Started
description: Install IIAS v2.0 and wire up your first native Input Action System context in under five minutes.
sidebar_position: 1
---

# Getting Started

**Illusion's InputActionSystem (IIAS v2.0)** wraps Roblox's native **Input Action System (IAS)** (`InputContext > InputAction > InputBinding`) without hiding or breaking engine primitives like `PreferredBinding`, `InputActionLabel`, `Priority`, or `Sink`.

## Installation

::: code-group

```toml [wally.toml]
[dependencies]
IIAS = "illusionac/illusion-inputactionsystem@2.0.0"
```

```bash [Rojo / RBXM]
rojo build default.project.json -o IIAS.rbxm
```

:::

Place the built module under `ReplicatedStorage` (or inside your Wally `Packages` folder) and require it from a client `Script` (`RunContext = Enum.RunContext.Client`).

## Quick Start (Code-First)

```luau
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local IIAS = require(ReplicatedStorage.IIAS)

-- 1. Create (or adopt) a real InputContext under ReplicatedStorage.Inputs
local gameplay = IIAS.CreateContext("Gameplay", {
	Priority = 1000,
	Sink = false,
})

-- 2. Define actions by INTENT — one InputAction holds all per-device bindings
local move = gameplay:Action("Move", {
	Type = Enum.InputActionType.Direction2D,
	Bindings = {
		Keyboard = { Up = "W", Down = "S", Left = "A", Right = "D" },
		Gamepad = { KeyCode = "Thumbstick1", ResponseCurve = 1.5 },
	},
})

local dash = gameplay:Action("Dash", {
	Type = Enum.InputActionType.Bool,
	Cooldown = 1.5,
	BufferTime = 0.2,
	Bindings = {
		Keyboard = "LeftShift",
		Gamepad = "ButtonB",
	},
})

-- 3. Discrete inputs use events
dash.Activated:Connect(function()
	print("Dash triggered!")
end)

-- 4. Continuous inputs (movement, camera) poll GetState() each frame
RunService.RenderStepped:Connect(function(dt)
	local dir = move:GetState() :: Vector2
	if dir.Magnitude > 0 then
		-- apply movement
	end
end)
```

## Quick Start (Edit-Time Input Action Manager)

If you author your `InputContext`s visually in Studio's **Input Action Manager** (`Window > Input > Input Action Manager`), Roblox places them under `ReplicatedStorage/Inputs`. Adopt the entire tree in one call:

```luau
local IIAS = require(ReplicatedStorage.IIAS)

IIAS.Adopt() -- wraps every InputContext & InputAction and snapshots defaults!

local interact = IIAS.GetAction("Gameplay", "Interact")
if interact then
	interact:SetHoldDuration(0.6)
	interact.HoldCompleted:Connect(function()
		print("Interaction complete!")
	end)
end
```

## Next Steps

- Understand how contexts, `Priority`, `Sink`, and `PreferredBinding` work in [IAS Architecture](/guide/ias-architecture).
- Explore Hold/Toggle, Charge, Cooldowns, Buffering, and Multi-Tap in [Action Mechanics](/guide/action-mechanics).
- Save player rebinds cleanly in [DataStore Saving & Rebinding](/guide/datastore-saving).
- Building with `Workspace.AuthorityMode = Server`? Read [Server Authority (Experimental)](/guide/server-authority).
