# Server Authority Edition (`IIASServerAuthority`, Experimental)

Standalone rollback-safe package (`experimental/server-authority/`) engineered specifically for Roblox **Server Authority** (`Workspace.AuthorityMode = Enum.AuthorityMode.Server`). Keep it separate from standard client-authoritative `IIAS` because Server Authority requires a fundamentally different architecture.

## Roblox Server Authority Engine Rules (Empirically Verified)

1. **Per-Player Input Ownership:** Each player's `InputContext`s must be cloned under their `Player` instance on the **Server** (`Player.InputContexts` or `Player.Inputs`). Clients own local hardware `InputBinding`s; Roblox automatically replicates the normalized `InputAction` states into fixed simulation ticks.
2. **Workspace-Only Prediction Carriers:** Under Server Authority, **only `Workspace` descendants can enter `Enum.PredictionStatus.Predicted`** (`Player` and `InputAction` under `Player` cannot be predicted directly). `StateStore` hosts one `Configuration` carrier per `(Player, Context, Action)` at `Workspace.__IIAS_State.<User.Id>/<Context>__<Action>`.
3. **`SetPredictionMode` Forbidden Inside Simulation:** Calling `RunService:SetPredictionMode(...)` inside `RunService:BindToSimulation()` throws. `StateStore.WatchClientCarriers()` automatically runs on the Client **outside simulation** as carriers replicate, putting every carrier into `Enum.PredictionStatus.Predicted`.
4. **Strict Determinism & Rollback Safety:** `BindToSimulation(dt)` runs both on Server (authoritative, all players) and Client (predictive, `LocalPlayer`, plus rollback resimulation):
   - Use ONLY synchronized `time()`, fixed `dt`, and predicted Instance attributes (`StateStore`).
   - **Never** call `os.clock()`, `tick()`, `task.delay()`, `task.wait()`, `task.spawn()`, `math.random()`, `InputAction:Fire()`, `InputBinding:Fire()`, or mutate module-level Lua state across ticks.
   - **Never** spawn VFX, sounds, tweens, or UI directly inside `BindToSimulation` — read predicted state outside simulation via `ObserveClient` on `RenderStepped`.
5. **Predicted Attribute Limits:** Keep predicted instances under `<= 64` attributes, attribute names `<= 50` chars, and **avoid string attributes**. `StateStore` uses at most **8 compact boolean/number attributes** (`_p`, `_a`, `_cd`, `_hd`, `_hc`, `_tc`, `_td`, `_bf`).

## Root `IIASServerAuthority` API & Sub-Modules

Sub-namespaces: `SA.SimAction`, `SA.StateStore`, `SA.ClientRebind`, `SA.SATypes`.

Re-exported types (`SA.<TypeName>`):
`SAInputValue`, `SAKeyInput`, `SimActionConfig`, `SimActionFrame<T = any>`, `ActionSimState`, `ServerSetupOptions`, `RenderSnapshot`, `ObserverCallbacks`, `ForwardSpec`, `SASerializedBinding`, `SASerializedActionOverride`, `SASerializedProfile`.

| Function | Side | Purpose |
|---|---|---|
| `SA.ValidateEnvironment(): (boolean, { string })` | Shared | Checks `Workspace.AuthorityMode == Enum.AuthorityMode.Server` and `Workspace.StreamingEnabled == true`. (Studio-only flags like `UseFixedSimulation`, `NextGenerationReplication`, `SignalBehavior`, `PlayerScriptsUseInputActionSystem` are auto-enabled by `AuthorityMode = Server`.) |
| `SA.SetupServer(options?: ServerSetupOptions): () -> ()` | **Server** | Clones template `InputContext`s (`ReplicatedStorage.Inputs` by default) into each joining `Player` (`InputContexts` or `Inputs`), creates `Workspace.__IIAS_State.<User.Id>` carriers, and cleans up on `PlayerRemoving`. Returns disconnect cleanup function. |
| `SA.GetPlayerContext(player, contextName, containerName?): InputContext?` | Shared | Resolves a player-owned `InputContext` (checks `containerName`, `InputContexts`, `Inputs`, or `player`). |
| `SA.GetPlayerAction(player, contextName, actionName, containerName?): InputAction?` | Shared | Resolves a player-owned `InputAction`. |
| `SA.StepAction(inputAction, config, dt, carrier, nowOverride?): SimActionFrame<any>` | Shared | Direct wrapper around `SimAction.Step(...)` for custom simulation loops or deterministic unit tests. |
| `SA.BindSimulation(config, callback): RBXScriptConnection` | Shared | Binds one action to `RunService:BindToSimulation(dt)`. Auto-starts `StateStore.WatchClientCarriers()` on Client. `callback(player, frame, dt)` runs for all players on Server, `LocalPlayer` on Client. |
| `SA.BindLoop(specs, callback): RBXScriptConnection` | Shared | Binds a unified multi-action loop to `RunService:BindToSimulation(dt)`. Passes `frames[spec.Key or spec.Action]` into `callback(player, frames, dt)`. |
| `SA.ObserveClient(config, callbacks, targetPlayer?): () -> ()` | **Client** | Watches a predicted carrier on `RenderStepped` outside simulation; triggers `OnActiveChanged`, `OnCooldownChanged`, `OnHoldProgress`, `OnSnapshot`. Safe for VFX/SFX/HUD. |
| `SA.BindInputForwarding(specs, getTarget): RBXScriptConnection` | Shared | Implements Roblox's "Predicting other player inputs" pattern: copies `InputAction:GetState()` onto a predicted Workspace target attribute (e.g. `HumanoidRootPart` or vehicle root) inside `BindToSimulation`. |

## Complete Type & Field Catalog (`SATypes`)

- `SAInputValue = boolean | number | Vector2 | Vector3`, `SAKeyInput = Enum.KeyCode | string`
- **`ServerSetupOptions`:** `{ Template?: Folder, ContainerName?: string, CloneContextsIntoContainer?: boolean }` (defaults: `ReplicatedStorage.Inputs`, `"InputContexts"` fallback `"Inputs"`, `true`).
- **`SimActionConfig`:** `{ Context: string, Action: string, Key?: string, ContainerName?: string, Hold?: boolean, HoldDuration?: number, Cooldown?: number, BufferTime?: number, TapCount?: number, TapWindow?: number, AttributePrefix?: string, GetStateCarrier?: (player: Player, inputAction: InputAction) -> Instance? }`
- **`SimActionFrame<T = any>`:** `{ Raw: T, Active: boolean, JustPressed: boolean, JustReleased: boolean, JustActivated: boolean, JustDeactivated: boolean, OnCooldown: boolean, CooldownRemaining: number, HoldProgress: number, JustHoldCanceled: boolean, TapCount: number }`
- **`ActionSimState`:** `{ Pressed: boolean, Active: boolean, CooldownEnd: number, HoldElapsed: number, HoldCommitted: boolean, TapCount: number, TapDeadline: number, BufferDeadline: number }`
- **`RenderSnapshot`:** `{ Active: boolean, Pressed: boolean, OnCooldown: boolean, CooldownRemaining: number, HoldProgress: number }`
- **`ObserverCallbacks`:** `{ OnActiveChanged?: (active: boolean, snapshot: RenderSnapshot) -> (), OnCooldownChanged?: (onCooldown: boolean, remaining: number) -> (), OnHoldProgress?: (progress: number) -> (), OnSnapshot?: (snapshot: RenderSnapshot) -> () }`
- **`ForwardSpec`:** `{ Context: string, Action: string, AttributeName?: string, ContainerName?: string }` (keep `AttributeName <= 50` chars).
- **`SASerializedBinding` / `SASerializedActionOverride` / `SASerializedProfile`:** Identical schema to Core IIAS (`KeyCode`, `PrimaryModifier`, `SecondaryModifier`, `Up`, `Down`, `Left`, `Right`, `Forward`, `Backward`, `Scale`, `Vector2Scale`, `Vector3Scale`, `ResponseCurve`, `PressedThreshold`, `ReleasedThreshold`, `ClampMagnitudeToOne`, `Enabled`, `Hold`, `Bindings`, `UpdatedAt`, `SchemaVersion`, `Preset`, `Overrides`).

## Sub-Modules (`SimAction`, `StateStore`, `ClientRebind`)

- **`SimAction`:**
  - `SimAction.Step(inputAction, config, dt, carrier?, nowOverride?): SimActionFrame<any>` — evaluates Hold/Toggle, Hold-to-Charge (`dt`), Cooldown (`time()`), Input Buffer (with released-before-consume safety), Multi-Tap, and non-Bool directional edges.
  - `SimAction.ReadRenderSnapshot(carrier, config, nowOverride?): RenderSnapshot` — read-only snapshot for `RenderStepped`.
- **`StateStore`:**
  - `StateStore.RootFolderName = "__IIAS_State"`
  - `StateStore.GetCarrierName(contextName, actionName): string` (`"{contextName}__{actionName}"`)
  - `StateStore.MarkPredicted(carrier: Instance)` (Client-only, outside simulation, Workspace descendants only)
  - `StateStore.CreatePlayerCarriers(player, template, rootName?): Folder` / `StateStore.DestroyPlayerCarriers(player, rootName?)` (Server-only)
  - `StateStore.WatchClientCarriers(rootName?)` (Client-only, idempotent)
  - `StateStore.GetCarrier(player, contextName, actionName, rootName?): Configuration?`
  - `StateStore.Read(carrier, prefix?): ActionSimState` / `StateStore.WriteDiff(carrier, prefix?, prevState, nextState, initialized)`
  - `StateStore.Snapshot(carrier, prefix?): ActionSimState` / `StateStore.Restore(carrier, state, prefix?)` (for deterministic rollback unit tests).
- **`ClientRebind`:**
  - `ClientRebind.SchemaVersion = 1`
  - `ClientRebind.SnapshotDefaults(containerName?)` — call once on Client before importing DataStore overrides.
  - `ClientRebind.RebindSlot(contextName, actionName, slot, keyCode, primaryModifier?, secondaryModifier?, containerName?): boolean` — remaps local player's server-cloned `InputBinding` (`"None"` unbinds slot).
  - `ClientRebind.ExportOverrides(containerName?): SASerializedProfile`
  - `ClientRebind.ImportOverrides(profile?, containerName?): number` (returns applied action count)
  - `ClientRebind.ExportJSON(containerName?): string`

## Standard 3-Script Server Authority Wiring

```luau
-- 1. Shared ModuleScript (ReplicatedStorage.Simulation):
--!strict
local SA = require(ReplicatedStorage.IIASServerAuthority)
local DASH: SA.SimActionConfig = { Context = "Gameplay", Action = "Dash", Cooldown = 1.5, BufferTime = 0.2 }

local function Start()
	SA.BindLoop({ DASH }, function(player, frames, _dt)
		if frames.Dash and frames.Dash.JustActivated then
			local hrp = player.Character and player.Character:FindFirstChild("HumanoidRootPart") :: BasePart?
			if hrp then hrp:ApplyImpulse(hrp.CFrame.LookVector * hrp.AssemblyMass * 55) end
		end
	end)
end

-- 2. Server Script (ServerScriptService.ServerBootstrap):
SA.SetupServer()
Start()

-- 3. Client Script (RunContext = Client, ReplicatedStorage.ClientBootstrap):
Start()
SA.ObserveClient(DASH, {
	OnCooldownChanged = function(onCd, rem) -- update HUD / VFX safely outside simulation
	end,
})
```
