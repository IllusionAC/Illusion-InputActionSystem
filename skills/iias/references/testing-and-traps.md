# Testing, High-Frequency Traps & Static Audit (`audit_iias.py`)

## Testing Tiers

1. **Roblox Studio Specs (`tests/run_tests.luau`):**
   - `tests/Core.spec.luau`: Native hierarchy, edit-time IAM adoption, context stack + manual/context enabled isolation, Hold/Toggle + `SetActive`, Cooldown + Input Buffer (including released-before-consume), Hold-to-Charge, Multi-Tap, Direction2D, `UIButton` `Destroying` auto-cleanup.
   - `tests/Serializer.spec.luau`: Sparse diffing, full export/import, composite + sensitivity roundtrip, multi-place `UpdatedAt` last-write-wins, `PreserveUnknown` cross-place overrides, permission guards (`AllowRebind`/`AllowDisable`/`AllowHoldToggleSwitch`), schema migrators, presets, conflict policies (`Swap`, `Block`, `UnbindOther`), `ValidateProfile`.
   - `tests/ServerAuthority.spec.luau`: `ValidateEnvironment`, deterministic `SimAction.Step` (Hold/Cooldown/Buffer/Charge/Multi-Tap), bit-identical rollback & resimulation via `StateStore.Snapshot`/`Restore`, and `<= 8` non-string attribute budget enforcement.
2. **Offline Skill Integrity & Headless Lune Benchmarks (`skills/iias/tests/`):**
   - `python3 -m unittest discover -s skills/iias/tests -v` — verifies budgets, links, portability, 100% public API/type/field coverage against `src/*.luau` and `experimental/server-authority/src/*.luau`, every `audit_iias.py` rule, `--!strict` `luau-lsp analyze`, and headless Lune runtime execution.
   - `python3 skills/iias/tests/benchmark/grade.py --gold` — grades benchmark solutions (60 pts headless Lune runtime via `shim.luau`, 20 pts `--!strict` New Solver `luau-lsp`, 20 pts v2.0 idioms).

## Deterministic Rollback Testing Pattern (Server Authority)

Verify any custom `BindToSimulation` logic with `StateStore.Snapshot` + `StateStore.Restore` and `SimAction.Step(..., nowOverride)`:
1. Run authoritative inputs for ticks `1..N`, snapshotting carrier state at tick `K`.
2. Restore tick `K` and feed wrong predicted inputs for ticks `K+1..N` (confirming divergence).
3. Restore tick `K` again and replay authoritative inputs `K+1..N`; assert `StateStore.Snapshot` and `SimActionFrame` match the authoritative run bit-for-bit.

## Top High-Frequency Traps

- **Hallucinating CAS/UIS names on IAS instances:** `InputContext.Active`, `InputAction.ActionType`, `InputAction.Triggered`, `Enum.InputActionType.Boolean`, `Enum.InputActionType.Vector2`, and `Enum.KeyCode.MouseButton1` all error or no-op. Use `Enabled`, `Type`, `Pressed`/`Released`/`StateChanged`, `Bool`, `Direction2D`, and `Enum.KeyCode.MouseLeftButton`.
- **Creating 1 `InputContext` per action or 1 `InputAction` per key:** Breaks native `PreferredBinding`, `InputActionLabel`, `Priority`, and multi-device aggregation. Group related actions into mode contexts (`Gameplay`, `Menu`, `Vehicle`) and put all device bindings under one `InputAction`.
- **Toggling `Sink` at runtime:** `Sink` is evaluated structurally top-down. Toggling it inside handlers or frame loops races the input pipeline. Switch modes via `Context:SetEnabled`, `IIAS.SetActiveContext`, or `IIAS.PushContext`/`PopContext`.
- **Parenting live contexts under `Starter*`:** `StarterPlayerScripts`/`StarterGui`/`StarterPack` are edit-time templates; instances left there never register and do not appear in IAM. Author in `ReplicatedStorage/Inputs` (standard IAS) or clone under `Player` on Server (Server Authority).
- **Forgetting `SnapshotDefaults()` after post-creation `:Bind()`:** `ctx:Action(name, { Bindings = ... })` automatically snapshots defaults. If you add default bindings later via `action:Bind(...)` before importing DataStore overrides, call `action:SnapshotDefaults()` so `ExportOverrides()` stays sparse.
- **Forgetting `SetActive(false)` on Toggle UI close buttons:** Closing a Toggle-mode menu via a UI close button without calling `toggleAction:SetActive(false)` leaves the action active, forcing the player to press the key twice to reopen.
- **Calling `InputAction:Fire()` or firing inside physics step:** `InputAction:Fire()` is deprecated (use `action:Fire()` / `Scriptable` `InputBinding:Fire()`), and calling any `:Fire()` inside `RunService.Stepped` or `BindToSimulation` is invalid.
- **Server Authority prediction traps:** Never call `RunService:SetPredictionMode()` inside `BindToSimulation()`; never expect `Player` or `InputAction` instances to predict (use `Workspace` carriers); never use `os.clock()`, `task.delay()`, `math.random()`, string attributes, or VFX/UI creation inside `BindToSimulation()`.
- **Separate VM caveat in Studio tests:** `execute_luau` runs in its own VM separate from live game scripts — verify running game scripts by inspecting `PlayerGui`, `Player.InputContexts`, `Workspace.__IIAS_State`, `RunService:GetPredictionStatus(carrier)`, and console output.

## Static Audit CLI (`scripts/audit_iias.py`)

Run before committing or reviewing any IIAS/IAS/Server Authority Luau code:

```bash
python3 skills/iias/scripts/audit_iias.py path/to/src [--json] [--ignore I011,I016]
```

Suppress an intentional single-line exception with `-- iias-audit: ignore` or `-- iias-audit: ignore I011`.

| Code | Sev | Rule |
|---|---|---|
| `I001` | error | Removed IIAS v1.x API (`IIAS.new`, `newContext`, `addContext`, `enableContext`, `:AddBind`, `:SetUIButton`, `:SetInputBufferEnabled`, `:SetInputBufferTime`, `:SetTapRequired`, `:SetTapWindow`, `:SetCompositeDirections`, `.Cooldown.Began`) |
| `I002` | error | Invalid `Enum.InputActionType` value (`Boolean`, `Vector2`, `Vector3`, `Displacement1D`, `Displacement2D`, `ViewportPositionSet`, `UIButton`, `None`) |
| `I003` | error | Invalid IAS property/event (`context.Active`, `Sinks`, `SinkInput`, `action.ActionType`, `InputType`, `action.Triggered`, `action.Started`, or `binding.Type = Enum.KeyCode.*` / `Enum.UserInputType.*`) |
| `I004` | error | Invalid `Enum.KeyCode.MouseButton1/2/3` (use `MouseLeftButton`/`MouseRightButton`/`MouseMiddleButton`) |
| `I005` | error | Deprecated raw `InputAction:Fire(...)` (use `action:Fire()` or a `Scriptable` `InputBinding:Fire()`) |
| `I006` | error | Calling `:Fire()` inside `RunService:BindToSimulation` or `RunService.Stepped` |
| `I007` | error | Non-deterministic timer/clock/random (`os.clock`, `tick`, `task.delay`, `task.wait`, `task.spawn`, `task.defer`, `math.random`) inside `BindToSimulation` / `SA.BindSimulation` / `SA.BindLoop` |
| `I008` | error | Calling `RunService:SetPredictionMode(...)` inside `BindToSimulation` / `SA.BindSimulation` / `SA.BindLoop` |
| `I009` | warning | Toggling `.Sink` or `:SetSink(...)` dynamically inside an event handler or frame/simulation loop |
| `I010` | warning | Parenting an `InputContext` into a `Starter*` template container (`StarterPlayerScripts`, `StarterCharacterScripts`, `StarterGui`, `StarterPack`) |
| `I011` | warning | Legacy `ContextActionService:BindAction*` or `UserInputService.InputBegan` mixed into an IIAS file |
| `I012` | warning | `Direction1D` binding using `Left`/`Right` composite keys instead of `Up` (+1) / `Down` (-1) |
| `I013` | warning | Calling `SetPredictionMode` on `Player`, `InputAction`, `InputContext`, or `ReplicatedStorage` (only `Workspace` descendants predict) |
| `I014` | warning | Side mismatch in Server Authority (`SetupServer`/`CreatePlayerCarriers` inside `IsClient()`, or `ObserveClient`/`ClientRebind` inside `IsServer()`) |
| `I015` | warning | Writing a string attribute or `> 50`-char attribute name inside `BindToSimulation` / `SA.BindSimulation` / `SA.BindLoop` |
| `I016` | warning | Legacy CAS priority number (`>= 2000`) passed to `CreateContext` or `InputContext.Priority` |
| `I017` | warning | Storing non-primitive Roblox `Enum.KeyCode` or `Instance` values inside a `SerializedProfile` / `RegisterPreset` override table |
| `I018` | warning | Passing `Enum.UserInputType.MouseButton1/2/3` to `:Bind()` / `:Rebind()` / `KeyCode` instead of `Enum.KeyCode.Mouse*Button` |
| `I019` | warning | Legacy v1 2-parameter `action.Activated:Connect(function(active, pressed) ... end)` (v2 passes `(value)` only and fires `Ended` separately) |
| `I020` | warning | Creating VFX, audio, tweens, or instances (`Instance.new`, `:Play()`, `:Emit()`, `TweenService:Create`) directly inside `BindToSimulation` / `SA.BindSimulation` / `SA.BindLoop` |
