---
title: Server Authority (Experimental)
description: Rollback-safe, deterministic IAS input simulation inside RunService:BindToSimulation() for Server Authority experiences.
sidebar_position: 5
---

# Server Authority (Experimental)

::: warning Experimental Module
`IIASServerAuthority` lives in `experimental/server-authority/` as a standalone package so standard client-authoritative games pay zero bloat. Roblox's Server Authority API is actively evolving.
:::

## Why a Dedicated Server Authority Runtime?

Under `Workspace.AuthorityMode = Enum.AuthorityMode.Server`, core gameplay input cannot live in client-only `Pressed`/`Released` closures or `os.clock()`/`task.delay()` timers:

1. **Player-Owned `InputContext`s:** `InputContext` instances must be cloned by the **Server** under each `Player` so Roblox assigns input ownership and transmits frame-stamped inputs to the server.
2. **Deterministic Simulation Loop:** Both Server (all players) and Client (`LocalPlayer` prediction) must evaluate inputs synchronously inside `RunService:BindToSimulation(dt)`.
3. **Rollback-Safe State in Workspace Predicted Attributes:** Lua upvalues never roll back on client misprediction, and Roblox Server Authority only predicts instances under `Workspace` (and forbids calling `RunService:SetPredictionMode()` inside simulation callbacks). `IIASServerAuthority` solves this automatically by provisioning one `Configuration` carrier per `(Player, Context, Action)` under `Workspace.__IIAS_State.<User.Id>` and marking each carrier `Enum.PredictionMode.On` outside simulation as it replicates.
4. **Synchronized Time Only:** Uses exclusively `time()` (which automatically rewinds during rollback) and fixed `dt` — never `os.clock()`, `task.delay()`, or `InputBinding:Fire()` inside `BindToSimulation`.

## Required `Workspace` Settings

Enable `Workspace.AuthorityMode = Enum.AuthorityMode.Server` in Studio (which enables `NextGenerationReplication`, `PlayerScriptsUseInputActionSystem`, `SignalBehavior = Deferred`, `UseFixedSimulation`, and `StreamingEnabled`). Verify at runtime with:

```luau
local ok, issues = SA.ValidateEnvironment()
if not ok then
	warn(table.concat(issues, "\n"))
end
```

## Setup

### 1. Author `ReplicatedStorage/Inputs` in Studio

Create your `InputContext > InputAction > InputBinding` template tree in `ReplicatedStorage.Inputs` using the **Input Action Manager**.

### 2. Server Bootstrap (`ServerScriptService/InputBootstrap`)

```luau
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SA = require(ReplicatedStorage.IIASServerAuthority)

-- Clones ReplicatedStorage.Inputs into each Player & creates Workspace predicted state carriers
SA.SetupServer()
```

### 3. Shared Simulation Module (`ReplicatedStorage/MovementSim`)

Require and call `Initialize()` from both a Server `Script` and a Client `Script`:

```luau
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SA = require(ReplicatedStorage.IIASServerAuthority)

local MovementSim = {}

function MovementSim.Initialize()
	SA.BindLoop({
		{ Context = "Gameplay", Action = "Sprint", Hold = true },
		{ Context = "Gameplay", Action = "Dash", Hold = true, Cooldown = 1.5, BufferTime = 0.2 },
	}, function(player: Player, frames, dt: number)
		local char = player.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local hrp = char and char:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not humanoid or not hrp then
			return
		end

		humanoid.WalkSpeed = if frames.Sprint and frames.Sprint.Active then 28 else 16

		if frames.Dash and frames.Dash.JustActivated then
			hrp.AssemblyLinearVelocity += hrp.CFrame.LookVector * 60
		end
	end)
end

return MovementSim
```

### 4. Client Visuals, Audio & Keybind Customization

Keep particles, sounds, and HUD strictly outside `BindToSimulation()` using [IIASServerAuthority.ObserveClient]:

```luau
SA.ObserveClient({ Context = "Gameplay", Action = "Dash", Cooldown = 1.5 }, {
	OnActiveChanged = function(active: boolean)
		dashTrail.Enabled = active -- cleanly reverts if a misprediction rolls back!
	end,
	OnCooldownChanged = function(onCooldown: boolean, remaining: number)
		dashIcon.CooldownOverlay.Visible = onCooldown
	end,
})
```

Because hardware `InputBinding`s are evaluated locally on the owning client before normalized `InputAction` states replicate to the server, players can still rebind keys and save DataStore profiles in the exact same schema as Core IIAS via [ClientRebind]:

```luau
SA.ClientRebind.SnapshotDefaults()
SA.ClientRebind.RebindSlot("Gameplay", "Dash", "Keyboard", "LeftAlt")
local profile = SA.ClientRebind.ExportOverrides() -- identical SerializedProfile schema!
```
