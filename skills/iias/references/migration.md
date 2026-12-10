# Migrating to IIAS `2.0.0` (from IIAS v1.x & CAS/UIS)

Run `python3 <skill-dir>/scripts/audit_iias.py <path>` first to locate removed v1.x calls, legacy CAS/UIS hooks, and IAS property/enum typos.

## Upgrading IIAS `v1.2.5` -> `v2.0.0`

IIAS v2.0 is a clean breaking redesign replacing v1.x's 1-`InputContext`-per-action / 1-`InputAction`-per-binding mirror layout (`MainAction`, `AltAction1`, `BindUtils`, `InputTypeByKey`) with Roblox's intended `ReplicatedStorage/Inputs > InputContext > InputAction > N InputBindings` tree. (v1.2.5 remains archived on branch `v1.2.5-wip` and Wally `1.2.5`.)

| IIAS `v1.2.5` (Removed) | IIAS `v2.0.0` Replacement | Notes |
|---|---|---|
| `IIAS.new("Jump", Bool)` | `local ctx = IIAS.CreateContext("Gameplay"); local jump = ctx:Action("Jump", { Type = Bool })` | Actions live under real mode `InputContext`s. |
| `bind:AddBind("Space")` / `MainAction`, `AltAction1` | `jump:Bind("Keyboard", "Space")` / `jump:Bind("Gamepad", "ButtonA")` | Named per-device slots on **one** `InputAction` fix `PreferredBinding` & `InputActionLabel`. |
| `IIAS.newContext("Menu")` + `IIAS.addContext("Menu", bind)` | `IIAS.CreateContext("Menu", { Priority = 1200, Sink = true })` | Native Roblox `InputContext` replaces Lua `contextedBinds`. |
| `IIAS.enableContext("Menu", true)` | `menu:SetEnabled(true)` or `IIAS.PushContext("Menu")` | Isolated manual vs context enabled + modal stack (`PopContext`). |
| `bind:SetUIButton(btn)` | `jump:BindUIButton(btn, modifier?, slot?)` | Auto-cleans when `btn` is destroyed; toggle with `SetUIButtonEnabled`. |
| `bind.Cooldown.Began` / `Ended` | `jump.CooldownBegan` / `jump.CooldownEnded` | Flat signals on `Action` (no nested closure tables). |
| `bind:SetInputBufferEnabled(true)` + `SetInputBufferTime(0.2)` | `jump:SetBufferTime(0.2)` (or `ActionConfig.BufferTime`) | `0` disables buffering; released-before-consume now cleanly fires `Ended`. |
| `bind:SetTapRequired(2)` + `SetTapWindow(0.3)` | `jump:SetMultiTap(2, 0.3)` (or `TapCount`/`TapWindow`) | Unified single method. |
| `bind:SetCompositeDirections(W, S, A, D)` | `move:Bind("Keyboard", { Up = "W", Down = "S", Left = "A", Right = "D" })` | Per-slot composite coexists with `Gamepad = { KeyCode = "Thumbstick1" }`. |
| `bind.Activated:Connect(function(active, pressed) ... end)` | `action.Activated:Connect(function(value) ... end)` + `action.Ended:Connect(function(value) ... end)` | Split cleanly into activation vs end; raw edges on `Pressed`/`Released`. |
| `bind:Fire(true)` (deprecated `InputAction:Fire()`) | `action:Fire(true)` / `action:ReleaseScriptable()` | Uses internal `Enum.InputBindingType.Scriptable` `InputBinding:Fire()`. |
| Manual `self.Binds` DataStore copying | `IIAS.ExportOverrides()` / `IIAS.ImportOverrides(profile)` | Sparse pure-primitive profiles with `UpdatedAt` multi-place merge & `PreserveUnknown`. |

### Before & After (`v1.2.5` -> `v2.0.0`)

```luau
-- BEFORE (v1.2.5)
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
	if active and pressed then doDash() end
end)

-- AFTER (v2.0.0, --!strict)
local IIAS = require(ReplicatedStorage.IIAS)
local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000 })
local dash = gameplay:Action("Dash", {
	Type = Enum.InputActionType.Bool,
	Cooldown = 1.5,
	BufferTime = 0.2,
	Bindings = { Keyboard = "LeftShift", Gamepad = "ButtonB" },
})
dash.Activated:Connect(function()
	doDash()
end)
```

## Converting Legacy `ContextActionService` / `UserInputService` -> IIAS v2.0

1. **Discover & classify callsites:** Find `BindAction`, `BindActionAtPriority`, `UnbindAction`, `InputBegan`, `InputChanged`, `InputEnded`, `IsKeyDown`, `IsGamepadButtonDown`, and `GetMouseDelta`. Group by **logical intent** (not per key) and **input mode** (`Gameplay`, `Vehicle`, `HUD`, `Menu`).
2. **Recover relative priority once, then discard CAS numbers:** Map relative order to clean IAS priorities (`Gameplay = 1000`, `HUD = 1100`, `Menu = 1200`). Never copy `2000`/`3000`.
3. **Replace conditional `Sink`/`Pass` with separate contexts:** CAS callbacks that conditionally returned `Enum.ContextActionResult.Sink` vs `Pass` must become distinct contexts toggled via `Context:SetEnabled` or `IIAS.PushContext`/`PopContext` with static `Sink = true` on modal layers.
4. **Translate legacy input enums accurately:**
   - `Enum.UserInputType.MouseButton1/2/3` -> `Enum.KeyCode.MouseLeftButton` / `MouseRightButton` / `MouseMiddleButton`.
   - `UserInputService:GetMouseDelta()` -> `Direction2D` action with `{ KeyCode = "MouseDelta" }` + `{ KeyCode = "Thumbstick2" }`.
   - `InputChanged` `MouseWheel` -> `Direction1D` action with `{ KeyCode = "MouseWheel" }`.
   - `IsKeyDown(W/A/S/D)` polling -> `Direction2D` action with `{ Up = "W", Down = "S", Left = "A", Right = "D" }` read via `action:GetState()` on `RenderStepped`.
   - `CAS` `createTouchButton = true` -> explicit `GuiButton` wired via `action:BindUIButton(btn)` (or `Bindings = { Touch = btn }`).
5. **Prefer edit-time authoring + `IIAS.Adopt()`:** Author the `InputContext > InputAction > InputBinding` tree once under `ReplicatedStorage/Inputs` (editable in Studio's **Input Action Manager**), enable `Workspace.PlayerScriptsUseInputActionSystem = Enabled`, and adopt it from a `Script` with `RunContext = Enum.RunContext.Client`.
6. **If the experience uses Server Authority (`Workspace.AuthorityMode = Server`):** Do **not** run gameplay mutations inside client `IIAS` callbacks. Clone the same `ReplicatedStorage/Inputs` template onto each `Player` with `IIASServerAuthority.SetupServer()`, simulate deterministically inside `SA.BindLoop()`, and observe visuals via `SA.ObserveClient()`.
