# Native Roblox IAS Fundamentals

Roblox's **Input Action System (IAS)** is a declarative DataModel hierarchy (`InputContext > InputAction > InputBinding`) with built-in multi-device multiplexing, analog composition, priority-based sinking, and automatic UI glyph prompts (`InputActionLabel`). **IIAS v2.0 builds directly on this tree** — never wrap IAS in `BindableEvent`s or fall back to `ContextActionService`/`UserInputService` for gameplay input.

## Core Modeling Rule: One Action per Intent, Many Bindings

An `InputAction` represents one **logical intent** (e.g., `Move`, `Jump`, `CameraRotate`, `Zoom`). Every physical input that drives that intent (keyboard key, mouse, gamepad stick/button, touch `UIButton`) is a separate child `InputBinding` on that same `InputAction`.

- **Wrong:** `MoveLeftAction`, `MoveRightAction`, `GamepadMoveAction`, `KeyboardJumpAction`.
- **Right:** One `Move` (`Direction2D`) with `Keyboard` composite (`WASD`) + `Gamepad` (`Thumbstick1`), and one `Jump` (`Bool`) with `Keyboard` (`Space`) + `Gamepad` (`ButtonA`) + `Touch` (`UIButton`).
- **Studio Prerequisite:** Set `Workspace.PlayerScriptsUseInputActionSystem = Enabled` (in Properties > Behavior) so default `PlayerModule` character controls run through IAS alongside your contexts. Scripts cannot read or write this Studio property.
- **Edit-Time Authoring (IAM):** Open **`Window > Input > Input Action Manager`** to author and audit `ReplicatedStorage/Inputs` visually. IAM auto-syncs with Explorer, flags missing per-platform bindings and same-context key conflicts, and ignores contexts placed inside `Starter*` folders.

## Exact Native Instance API (Case-Sensitive)

Never invent property, event, or enum names from CAS/UIS habits.

### `InputContext`
| Property | Type | Default | Notes |
|---|---|---|---|
| `Enabled` | `boolean` | `true` | Toggles all child `InputAction`s. **NOT** `Active`. |
| `Priority` | `number` | `1000` | Higher processes first. Keep small relative steps (`1000` Gameplay, `1100` HUD, `1200` Modal/Menu, `1500` AlwaysOn). Discard legacy CAS numbers (`2000`/`3000`). |
| `Sink` | `boolean` | `false` | Static structural flag blocking lower-priority contexts for matched bindings. **NOT** `Sinks`/`SinkInput`. Never toggle dynamically inside input handlers or per-frame loops. |

### `InputAction`
| Member | Kind | Type / Signature | Notes |
|---|---|---|---|
| `Type` | Property | `Enum.InputActionType` | **NOT** `ActionType`/`InputType`. Default `Bool`. |
| `Enabled` | Property | `boolean` | Default `true`. Disables action independently of context. |
| `DisplayName` | Property | `string` | Human-readable label metadata. |
| `PreferredBinding` | Read-only | `InputBinding?` | Child binding matching `UserInputService.PreferredInput`. May be `nil` before first resolve. |
| `GetState()` | Method | `() -> boolean \| number \| Vector2 \| Vector3` | Poll directly every frame for continuous movement/camera/aim. |
| `Fire(state)` | Method | **DEPRECATED** | Do not call. Use a `Scriptable` `InputBinding:Fire(state)` (or `Action:Fire()`). |
| `Pressed` | Event | `RBXScriptSignal<>` | `Bool` only (`false -> true`). **No arguments.** NOT `Triggered`/`Started`. |
| `Released` | Event | `RBXScriptSignal<>` | `Bool` only (`true -> false`). **No arguments.** NOT `Ended`. |
| `StateChanged` | Event | `RBXScriptSignal<InputValue>` | Fires on any state transition with the typed value (never passes `InputObject`). |

**Valid `Enum.InputActionType` values (ONLY these 5 exist in Luau):**
- `Bool` (`boolean`) — single press, hold, toggle. **NOT** `Boolean`.
- `Direction1D` (`number`) — analog trigger (`0..1`) or `Up`/`Down` composite (`-1..1`). Plain digital key reads `0` or `1`.
- `Direction2D` (`Vector2`) — `WASD` composite, `Thumbstick1`/`Thumbstick2`, `MouseDelta`, `TouchDelta`, `TrackpadPan`. **NOT** `Vector2`.
- `Direction3D` (`Vector3`) — 6-DOF (`Up`/`Down`/`Left`/`Right`/`Forward`/`Backward`).
- `ViewportPosition` (`Vector2`) — `MousePosition` or `TouchPosition` screen coordinates.
- **Forbidden/non-existent:** `Boolean`, `Vector2`, `Vector3`, `Displacement1D`, `Displacement2D`, `ViewportPositionSet`, `UIButton`, `None`.

### `InputBinding`
| Category | Property / Method | Type | Default | Notes |
|---|---|---|---|---|
| Core | `Type` | `Enum.InputBindingType` | `Automatic` | `Automatic` (hardware) or `Scriptable` (`:Fire()`). **Never** assign a `KeyCode` or `UserInputType` here. |
| Core | `KeyCode` | `Enum.KeyCode` | `None` | Primary hardware key/button (`Unknown` is deprecated alias for `None`). |
| Core | `UIButton` | `GuiButton?` | `nil` | On-screen button driving a `Bool` action. |
| Modifiers | `PrimaryModifier`, `SecondaryModifier` | `Enum.KeyCode` | `None` | Must be held before primary key triggers. Order does not matter. |
| Modifiers | `UIModifier` | `GuiButton?` | `nil` | On-screen button that must be held simultaneously. |
| Composite | `Up`, `Down`, `Left`, `Right`, `Forward`, `Backward` | `Enum.KeyCode` | `None` | **`Direction1D` uses `Up` (+1) / `Down` (-1)**, NOT `Left`/`Right`. Never use a single-slot composite for one key — use `KeyCode`. |
| Composite | `ClampMagnitudeToOne` | `boolean` | `true` | Normalizes diagonal `Direction2D`/`3D` to length `<= 1` (and `Direction1D` to `-1..1`). |
| Analog | `PressedThreshold`, `ReleasedThreshold` | `number` | `0.5`, `0.2` | Trigger hysteresis (`0..1`) for `Bool` actions driven by analog triggers. |
| Analog | `ResponseCurve` | `number` | `1.0` | Thumbstick power exponent (`1..10`) for `Direction2D`. |
| Analog | `Scale` / `Vector2Scale` / `Vector3Scale` | `number` / `Vector2` / `Vector3` | `1` / `(1,1)` / `(1,1,1)` | Uniform or per-axis sensitivity (e.g. `Vector2.new(1, -1)` for Y-invert). |
| Touch | `PointerIndex` | `number` | `0` | Multi-touch finger index (`0..10`). |
| Display | `DisplayName`, `DisplayImage` | `string`, `Content` | `""`, `Content.none` | Overrides automatic glyph/text in `InputActionLabel` and `IIAS.Display`. |
| Method | `Fire(state)` | `(InputValue) -> ()` | — | Works ONLY when `Type == Enum.InputBindingType.Scriptable`. **Never call inside `Stepped` or `BindToSimulation`.** |

### `InputActionLabel`
A native `GuiObject` (parent anywhere under `ScreenGui`/`SurfaceGui`) that auto-renders the glyph or key string for `InputAction.PreferredBinding` and updates automatically on device switches or rebinds:
- `InputAction: InputAction?` — bind via `label.InputAction = action.Instance` or `action:BindLabel(label)`.
- `ResolvedText: string` (read-only) — resolved label text (empty when a glyph image is active).
- `ResolvedImageContent: Content` (read-only) — resolved glyph `Content`.

## Live Placement Registration Table

Registration is strictly placement-driven:

| Parent Location | Registers Live? | Recommended Use |
|---|---|---|
| `ReplicatedStorage` (`ReplicatedStorage/Inputs`) | Yes | **Preferred for standard IAS.** Same live instances in Edit & Play; replicates automatically; visible in IAM. |
| `Players.LocalPlayer` (or `InputContexts` / `PlayerScripts`) | Yes | Player-scoped input and **required ownership parent for Server Authority** (cloned by server). |
| `LocalPlayer.Character` (or descendant) | Yes | Character-scoped input (auto-destroyed on respawn). |
| `Workspace` | Yes | Global neutral location. |
| `StarterPlayerScripts`, `StarterCharacterScripts`, `StarterGui`, `StarterPack` | **No** (templates) | Never register directly; hidden in IAM. Only runtime clones under `LocalPlayer`/`Character` register. |
| Another player's `Player` or `Character` | **No** | Never registers locally. |

## Mouse, Touch, Trackpad & Gamepad `Enum.KeyCode` Reference

- **Mouse buttons (`KeyCode`, NOT `UserInputType`!):** `Enum.KeyCode.MouseLeftButton`, `MouseRightButton`, `MouseMiddleButton`. Using `Enum.KeyCode.MouseButton1` throws at runtime!
- **Mouse motion & wheel:** `MouseDelta` (`Direction2D`), `MouseWheel` (`Direction1D`), `MousePosition` (`ViewportPosition`).
- **Trackpad:** `TrackpadPan` (`Direction2D`), `TrackpadPinch` (`Direction1D`).
- **Touch:** `TouchPosition` (`ViewportPosition` or `Bool`), `TouchDelta` (`Direction2D`), `TouchPinch` (`Direction1D`), or `UIButton` (`GuiButton`) for on-screen buttons.
- **Gamepad:** `ButtonA`/`B`/`X`/`Y`, `ButtonL1`/`R1`/`L2`/`R2`/`L3`/`R3`, `ButtonStart`/`Select`, `Thumbstick1`/`2`, `DPadUp`/`Down`/`Left`/`Right`.
- **Client handler script convention:** Prefer a `Script` with `RunContext = Enum.RunContext.Client` under `ReplicatedStorage` rather than a `LocalScript` in `StarterPlayerScripts`.
