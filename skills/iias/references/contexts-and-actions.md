# Contexts, Actions, Bindings & Signals (`IIAS` Core)

`IIAS` (`src/init.luau`) wraps native Roblox `InputContext` and `InputAction` instances with metatable OOP prototypes (`Context`, `Action`) and a zero-dependency pooled `Signal` implementation.

## Root `IIAS` Namespace & Exported Types

Sub-modules exposed directly on `IIAS`: `IIAS.Context`, `IIAS.Action`, `IIAS.Signal`, `IIAS.Serializer`, `IIAS.Conflicts`, `IIAS.Rebind`, `IIAS.Display`, `IIAS.Types`.

Root signals:
- `IIAS.PreferredInputChanged: Signal<Enum.PreferredInput>` — fires when `UserInputService.PreferredInput` changes.
- `IIAS.Changed: Signal<Action, string>` — fires with `(action, slot)` whenever any managed action's bindings, `Enabled`, or `Hold` state mutates (or `"*"` on reset).

Re-exported root types (`IIAS.<TypeName>`):
`InputValue`, `KeyInput`, `DeviceCategory`, `BindingSlot`, `BindingConfig`, `BindingSpec`, `ActionMetadata`, `ActionMetadataInput`, `ActionConfig`, `ContextConfig`, `SerializedBinding`, `SerializedActionOverride`, `SerializedProfile`, `ImportOptions`, `ImportReport`, `SchemaMigrator`, `ConflictPolicy`, `ConflictScope`, `ConflictInfo`, `RebindOptions`, `RebindResult`, `CaptureOptions`, `CaptureResult`, `CaptureHandle`, `DisplayInfo`.

Core type definitions (`IIAS.Types`):
- `InputValue = boolean | number | Vector2 | Vector3`
- `KeyInput = Enum.KeyCode | string` (e.g. `Enum.KeyCode.E`, `"E"`, `"LeftShift"`, `"ButtonA"`, `"MouseLeftButton"`)
- `DeviceCategory = "Keyboard" | "Mouse" | "Gamepad" | "Touch" | "Scriptable" | "Unknown"`
- `BindingSlot = "Keyboard" | "KeyboardAlt" | "Gamepad" | "GamepadAlt" | "Mouse" | "Touch" | string`
- `BindingSpec = KeyInput | GuiButton | BindingConfig`

## Root Folder & Edit-Time IAM Adoption

```luau
--!strict
local IIAS = require(ReplicatedStorage.IIAS)

-- Optional custom root (defaults to ReplicatedStorage.Inputs):
IIAS.SetRoot(customFolder)
local root: Folder = IIAS.GetRoot()

-- Adopt ALL edit-time IAM InputContexts + InputActions + InputBindings and snapshot defaults:
local adopted: { [string]: IIAS.Context } = IIAS.Adopt() -- or IIAS.Adopt(customFolder)
```

- `IIAS.SetRoot(folder: Folder)` / `IIAS.GetRoot(): Folder`: Configures or locates/creates `ReplicatedStorage.Inputs`.
- `IIAS.Adopt(folder?: Folder): { [string]: Context }`: Walks every `InputContext` child and calls `ctx:AdoptActions()`, snapshotting all edit-time authored bindings as baseline defaults for DataStore diffing.
- **Hybrid pattern:** Call `IIAS.Adopt()`, then look up adopted actions (`IIAS.GetAction("Gameplay", "Dash")` or `IIAS.FindAction("Gameplay/Dash")`) to attach mechanics (`:SetCooldown`, `:SetBufferTime`, `:SetHoldDuration`, `:SetMultiTap`, `:BindUIButton`) or add runtime-only actions via `ctx:Action(...)`.
- Lookup helpers:
  - `IIAS.GetContext(name: string): Context?`
  - `IIAS.GetContexts(): { [string]: Context }` (shallow clone)
  - `IIAS.GetAction(contextName: string, actionName: string): Action?`
  - `IIAS.FindAction(actionIdOrName: string): Action?` — accepts canonical `"ContextName/ActionName"` or unique `"ActionName"`.
- Reset & teardown:
  - `IIAS.ResetAction(actionIdOrName: string): boolean`
  - `IIAS.ResetContext(contextName: string): boolean`
  - `IIAS.ResetAll()` — resets all actions and clears `activePreset`.
  - `IIAS.DestroyAll(destroyInstances?: boolean)` — disconnects all listeners, clears registries/stack/unknown cache; pass `true` to also destroy underlying Roblox `InputContext` instances.

## `Context` & Modal Context Stack

`ContextConfig = { Priority?: number, Sink?: boolean, Enabled?: boolean }` (defaults: `Priority = 1000`, `Sink = false`, `Enabled = true`).

- `IIAS.CreateContext(name: string, config?: ContextConfig): Context`: Gets existing registered wrapper (updating `Priority`/`Sink`/`Enabled` if `config` passed), adopts an edit-time `InputContext` child of `GetRoot()`, or creates a new native `InputContext`.
- `Context.new(inputContext: InputContext, config?: ContextConfig, owner?): Context`: Low-level constructor (prefer `IIAS.CreateContext`).
- Fields on `Context`: `Name: string`, `Instance: InputContext`, `EnabledChanged: Signal<boolean>`.
- Methods on `Context`:
  - `ctx:Action(name: string, config?: ActionConfig): Action` — gets, adopts edit-time `InputAction`, or creates one.
  - `ctx:AdoptActions(): { [string]: Action }` — wraps all un-wrapped `InputAction` children.
  - `ctx:GetAction(name: string): Action?` / `ctx:GetActions(): { [string]: Action }`
  - `ctx:SetEnabled(enabled: boolean)` / `ctx:IsEnabled(): boolean` — propagates context visibility to child actions **without clobbering** each action's independent manual enabled flag!
  - `ctx:SetPriority(priority: number)` / `ctx:GetPriority(): number`
  - `ctx:SetSink(sink: boolean)` / `ctx:GetSink(): boolean` — configuration-time only; never toggle inside handlers.
  - `ctx:ResetAll()` / `ctx:Destroy(destroyInstance?: boolean)`

**Mode Switching & Modal Stack:**
- `IIAS.SetActiveContext(activeName: string, group?: { string })`: Enables `activeName` and disables every other context in `group` (or all registered contexts if `group` is omitted).
- `IIAS.PushContext(name: string): Context?`: Deduplicates `name` if already in stack, disables the previous top stacked context, pushes `name`, and enables it.
- `IIAS.PopContext(): Context?`: Pops and disables the top context, then re-enables the context underneath.
- `IIAS.GetContextStack(): { string }`: Returns a copy of the stack bottom-to-top.

```luau
IIAS.PushContext("Gameplay") -- base active mode
IIAS.PushContext("Menu")     -- Gameplay auto-disabled, Menu enabled (Priority=1200, Sink=true)
IIAS.PopContext()            -- Menu disabled, Gameplay restored; manually disabled actions stay disabled!
```

## `Action`, `ActionConfig`, `BindingConfig` & `ActionMetadata`

`ActionConfig` fields:
- `Type?: Enum.InputActionType` (default `Enum.InputActionType.Bool`)
- `Enabled?: boolean` (default `inputAction.Enabled`, i.e. `true`)
- `Hold?: boolean` (`true` = Hold default, `false` = Toggle)
- `HoldDuration?: number` (seconds; `0` = instant)
- `Cooldown?: number` (auto cooldown seconds after activation; `0` = none)
- `BufferTime?: number` (input buffer seconds during cooldown; `0` = off)
- `TapCount?: number` (required taps; default `1`)
- `TapWindow?: number` (max seconds between taps; default `0.3`, min `0.05`)
- `Bindings?: { [BindingSlot]: BindingSpec }` (applied **before** initial `SnapshotDefaults()`)
- `Metadata?: ActionMetadataInput`

`ActionMetadata` / `ActionMetadataInput` fields:
- `DisplayName: string` (default `inputAction.DisplayName` or `inputAction.Name`)
- `Category: string` (default `context.Name`)
- `AllowRebind: boolean` (default `true`)
- `AllowDisable: boolean` (default `true`)
- `AllowHoldToggleSwitch: boolean` (default `false`)
- `Tags: { string }?`

`BindingConfig` fields (all optional):
`KeyCode?`, `PrimaryModifier?`, `SecondaryModifier?`, `Up?`, `Down?`, `Left?`, `Right?`, `Forward?`, `Backward?`, `UIButton?`, `UIModifier?`, `Scale?`, `Vector2Scale?`, `Vector3Scale?`, `ResponseCurve?` (clamped `1..10`, `Direction2D`), `PressedThreshold?` (`0..1`, `Bool`), `ReleasedThreshold?` (`0..1`, `Bool`), `ClampMagnitudeToOne?` (directional types), `PointerIndex?` (floored & clamped `0..10`), `DisplayName?`, `DisplayImage?`, `Type?` (`Enum.InputBindingType`).

`Action` fields: `Name: string`, `Id: string` (`"ContextName/ActionName"`), `Instance: InputAction`, `Context: Context`, `Type: Enum.InputActionType`, `Metadata: ActionMetadata`.

`Action` binding & lifecycle methods:
- `Action.new(context, inputAction, config?, owner?): Action` (prefer `ctx:Action(...)`)
- `action:SnapshotDefaults()`: Captures current `Enabled`, `Hold`, and hardware bindings (excluding `__Scriptable` and `UIButton` bindings) as baseline defaults. Call this if you add default bindings via `:Bind()` after `ctx:Action()` before importing overrides.
- `action:Bind(slot, spec): InputBinding`: Creates or updates slot (`KeyInput`, `GuiButton`, or `BindingConfig`), resetting stale key/composite props first, stamping `_updatedAt = os.time()`, and firing `BindingsChanged` + `IIAS.Changed`.
- `action:Rebind(slot, spec, options?): RebindResult`: Permission-checked, conflict-aware rebind (see [serialization-and-rebind.md](serialization-and-rebind.md)).
- `action:Unbind(slot): boolean`: Destroys slot `InputBinding` if present and notifies changed.
- `action:GetBinding(slot): InputBinding?` / `action:GetBindings(): { [string]: InputBinding }` (excludes internal `__Scriptable` binding).
- `action:BindUIButton(button?, modifier?, slot?)`: Creates/updates a touch `InputBinding` (default slot `"Touch"`), auto-detaching via `Destroying` listeners if `button` or `modifier` is destroyed.
- `action:SetUIButtonEnabled(enabled: boolean)`: Temporarily disables/re-enables the attached `UIButton` binding without losing the button reference.
- `action:SetEnabled(enabled: boolean)` / `action:IsEnabled(): boolean` / `action:IsManuallyEnabled(): boolean`: Manual enabled flag; effective enabled (`IsEnabled`) is `_manualEnabled and _contextEnabled`, while `IsManuallyEnabled` reads `_manualEnabled` independently of parent context state (used by `Serializer` and Settings UIs). Disabling cancels active charge/buffer/taps and fires `Ended` if active.
- `action:Fire(value: InputValue)` / `action:ReleaseScriptable()`: Programmatically injects state through an auto-created internal `__Scriptable` (`Enum.InputBindingType.Scriptable`) binding — never calls deprecated `InputAction:Fire()`.
- `action:ResetToDefaults()` / `action:Destroy(destroyInstance?: boolean)`

## `Signal` (`IIAS.Signal`)

Zero-dependency coroutine-pooled singly-linked signal used for all IIAS events:
- `Signal.new<T...>(): Signal<T...>`
- `sig:Connect(callback): Connection` (`Connection.Connected: boolean`, `conn:Disconnect()` idempotent)
- `sig:Once(callback): Connection` (auto-disconnects before invoking)
- `sig:Wait(): T...` (yields current thread)
- `sig:Fire(T...)`, `sig:DisconnectAll()`, `sig:Destroy()` (alias of `DisconnectAll`).
