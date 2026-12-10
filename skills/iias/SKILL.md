---
name: iias
description: "Illusion's InputActionSystem (IIAS 2.0.0+), native Roblox Input Action System (InputContext/InputAction/InputBinding/InputActionLabel), DataStore keybind serialization, conflict resolution, interactive rebinding, and experimental Server Authority (IIASServerAuthority) for Roblox/Luau. Activate on /iias or when building, adopting, reviewing, debugging, testing, or migrating (CAS/UIS or IIAS v1.x -> v2.0) Roblox input controls, keybinds, gamepad/touch bindings, prompts, or rollback-safe BindToSimulation input loops. Not for legacy ContextActionService/UserInputService-only code unless migrating to IAS/IIAS."
license: MIT
metadata:
  version: "2.0.0"
  tags:
    - roblox
    - luau
    - ias
    - iias
    - input-action-system
    - server-authority
---

# IIAS (`2.0.0+`) & Roblox IAS

Lean, native-first `--!strict` wrapper over Roblox's **Input Action System** (`ReplicatedStorage/Inputs > InputContext > InputAction > N InputBindings`) plus standalone experimental **Server Authority** (`IIASServerAuthority`).

## Default Style (`--!strict` + Edit-Time IAM Adoption)

```luau
--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local IIAS = require(ReplicatedStorage.IIAS)

-- Adopt Studio Input Action Manager (IAM) tree under ReplicatedStorage/Inputs, or create dynamically:
IIAS.Adopt()
local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000, Sink = false })
local dash = gameplay:Action("Dash", {
	Type = Enum.InputActionType.Bool,
	Cooldown = 1.5,
	BufferTime = 0.2,
	Bindings = { Keyboard = "Q", Gamepad = "ButtonB" },
	Metadata = { DisplayName = "Dash", Category = "Combat", AllowRebind = true },
})

dash.Activated:Connect(function(_value: IIAS.InputValue)
	-- Gameplay activation (fires after cooldown / hold-charge / multi-tap checks)
end)
```

## Native IAS & Core IIAS Rules

- **One action per intent, many named bindings:** Never create one `InputContext` per action or one `InputAction` per key. Put `Keyboard`, `Gamepad`, `Mouse`, and `Touch` `InputBinding`s under **one** `InputAction` so `PreferredBinding`, `InputActionLabel`, and multi-device aggregation work natively.
- **Exact Roblox IAS API:** Valid `InputAction.Type` values are ONLY `Bool`, `Direction1D`, `Direction2D`, `Direction3D`, `ViewportPosition` (never `Boolean`/`Vector2`). Mouse keys use `Enum.KeyCode.MouseLeftButton`/`MouseRightButton`/`MouseMiddleButton` (never `MouseButton1` on `KeyCode`). `Direction1D` composites use `Up` (+1) / `Down` (-1), not `Left`/`Right`.
- **Static `Sink` & live placement:** Author contexts in `ReplicatedStorage/Inputs` (never leave live contexts under `Starter*`). Keep priorities small and relative (`1000`, `1100`, `1200`). Never toggle `Sink` inside input handlers or frame loops; switch modes with `Context:SetEnabled`, `IIAS.SetActiveContext`, or `IIAS.PushContext`/`PopContext`.
- **DataStore profiles & defaults:** Call `IIAS.Adopt()` (or `Action:SnapshotDefaults()` after runtime setup) before importing player overrides. Save sparse `IIAS.ExportOverrides()` (pure primitives, `"Context/Action"` keys, per-action `UpdatedAt` timestamps, unknown cross-place preservation).
- **UI prompts & Toggle sync:** Prefer native `action:BindLabel(inputActionLabel)` or `action:GetDisplayInfo()`. For Toggle-mode UI actions closed via button, call `action:SetActive(false)` so reopening needs one press.

## Server Authority Rules (`IIASServerAuthority`)

- **Workspace-only prediction carriers:** Only `Workspace` descendants enter `Enum.PredictionStatus.Predicted` (never `Player` or `InputAction`). Call `SA.SetupServer()` on Server to clone per-`Player` `InputContext`s and create `Workspace.__IIAS_State.<User.Id>/<Context>__<Action>` `Configuration` carriers (`<= 8` compact bool/number attributes, zero string attributes).
- **Strict simulation determinism:** Inside `SA.BindLoop` / `SA.BindSimulation` (`RunService:BindToSimulation(dt)`), use ONLY synchronized `time()`, fixed `dt`, and `StateStore` attributes — **never** `os.clock()`, `task.delay()`, `task.wait()`, `math.random()`, `SetPredictionMode()`, `:Fire()`, or VFX/audio/UI side effects.
- **Visuals & rebinding outside simulation:** Drive VFX/audio/HUD via `SA.ObserveClient` (`RenderStepped`), forward other-player inputs via `SA.BindInputForwarding`, and remap local player keys via `SA.ClientRebind` (shared `SerializedProfile` schema).

## Top Traps & Audit

- **v1.x -> v2.0:** `IIAS.new`, `newContext`, `addContext`, `enableContext`, `:AddBind`, `:SetUIButton`, `:SetInputBufferEnabled`, `:SetTapRequired`, and 2-arg `Activated(active, pressed)` were removed; use `CreateContext` -> `ctx:Action` -> `:Bind` / `Activated(value)` + `Ended(value)`.
- **Programmatic injection:** Never call deprecated `InputAction:Fire()` or any `:Fire()` inside `Stepped`/`BindToSimulation`; use `action:Fire(value)` (internal `Enum.InputBindingType.Scriptable` binding) on `RenderStepped`/`Heartbeat`.
- **Audit:** Run `python3 scripts/audit_iias.py <path> [--json]` (relative to this `SKILL.md`; [audit_iias.py](scripts/audit_iias.py), `I001`–`I020`).

## References

| Domain | Reference |
|---|---|
| Native Roblox IAS (`InputContext`/`InputAction`/`InputBinding`/`InputActionLabel`), IAM, placement, exact enums & `KeyCode`s | [ias-native-fundamentals.md](references/ias-native-fundamentals.md) |
| Root `IIAS`, `Adopt`, `Context`, `Action`, `Signal`, context stack, `BindingConfig`/`BindingSpec`, `BindUIButton`, `Scriptable` `Fire` | [contexts-and-actions.md](references/contexts-and-actions.md) |
| Hold/Toggle (`SetActive`), Hold-to-Charge, Cooldowns, Input Buffer, Multi-Tap, `GetState`, `Display` & `PreferredBinding` | [mechanics-and-display.md](references/mechanics-and-display.md) |
| `Serializer` (DataStore/JSON, `UpdatedAt`, `PreserveUnknown`, migrators, presets), `Conflicts`, `Rebind.CaptureInput` | [serialization-and-rebind.md](references/serialization-and-rebind.md) |
| Experimental `IIASServerAuthority` (`SetupServer`, `BindLoop`, `BindSimulation`, `SimAction`, `StateStore`, `ObserveClient`, `BindInputForwarding`, `ClientRebind`, `SATypes`) | [server-authority.md](references/server-authority.md) |
| Studio vs headless Lune testing, deterministic rollback checks, traps & `audit_iias.py` catalog (`I001`–`I020`) | [testing-and-traps.md](references/testing-and-traps.md) |
| Upgrading IIAS `v1.2.5 -> v2.0.0` and migrating legacy CAS/UIS to IIAS v2.0 | [migration.md](references/migration.md) |
