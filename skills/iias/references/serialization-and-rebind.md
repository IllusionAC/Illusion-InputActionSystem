# DataStore Serialization, Conflicts & Interactive Rebinding

IIAS v2.0 ships a complete, pure-primitive serialization engine (`IIAS.Serializer`), key conflict scanner (`IIAS.Conflicts`), and Settings-menu key capture tool (`IIAS.Rebind`).

## DataStore Profile Schema (`IIAS.Serializer`)

Profiles contain **only primitive Luau/JSON types** (strings, finite numbers, booleans, plain arrays/maps — zero `Instance`, `EnumItem`, or `Vector2`/`Vector3` userdata), safe for `DataStoreService` and `HttpService:JSONEncode`.

- `Serializer.SchemaVersion = 1`
- **`SerializedProfile`:** `{ SchemaVersion: number, Preset?: string, Overrides: { [string]: SerializedActionOverride } }`
  - Keys in `Overrides` use canonical `"ContextName/ActionName"` (`action.Id`).
- **`SerializedActionOverride`:** `{ Enabled?: boolean, Hold?: boolean, Bindings?: { [string]: SerializedBinding }, UpdatedAt?: number }`
  - Sparse: only fields differing from `action:_getDefaults()` are emitted by `ExportOverrides()`.
  - Unbound default slots are encoded as `{ KeyCode = "None" }` so re-importing removes them cleanly.
  - Internal `__Scriptable` and `UIButton` touch bindings are excluded from serialization.
- **`SerializedBinding`:** `{ KeyCode?: string, PrimaryModifier?: string, SecondaryModifier?: string, Up?: string, Down?: string, Left?: string, Right?: string, Forward?: string, Backward?: string, Scale?: number, Vector2Scale?: { number }, Vector3Scale?: { number }, ResponseCurve?: number, PressedThreshold?: number, ReleasedThreshold?: number, ClampMagnitudeToOne?: boolean }`
  - `Vector2Scale` serializes as `{ x, y }`; `Vector3Scale` serializes as `{ x, y, z }`.
  - Default numeric values (`Scale = 1`, `ResponseCurve = 1`, `PressedThreshold = 0.5`, `ReleasedThreshold = 0.2`, `ClampMagnitudeToOne = true`) are omitted to minimize DataStore payload size.

### Root & `Serializer` Methods

| API | Signature / Behavior |
|---|---|
| `IIAS.ExportOverrides()` | Sparse `SerializedProfile` containing only diffs from defaults + preserved unknown overrides. |
| `IIAS.ExportFull()` | Complete `SerializedProfile` snapshot of every registered action. |
| `IIAS.ExportJSON(full?)` | Encodes `ExportFull()` (if `true`) or `ExportOverrides()` as JSON string. |
| `IIAS.ImportOverrides(profile?, options?)` | Applies preset (if `profile.Preset` is registered), migrates, validates, and imports; returns `ImportReport`. |
| `IIAS.ImportJSON(json, options?)` | Decodes JSON safely via `pcall` and delegates to `ImportOverrides`. |
| `Serializer.NormalizeKeyCode(input?)` | Resolves `Enum.KeyCode` or string (including aliases `"MouseButton1"`/`"LMB"` -> `MouseLeftButton`, `"MouseButton2"`/`"RMB"` -> `MouseRightButton`, `"MouseButton3"`/`"MMB"` -> `MouseMiddleButton`, `"Ctrl"` -> `LeftControl`, `"Shift"` -> `LeftShift`, `"Alt"` -> `LeftAlt`); returns `Enum.KeyCode.None` on invalid input. |
| `Serializer.IsValidKeyName(name)` | Returns `true` for `"None"`, `"Unknown"`, supported aliases, or valid `Enum.KeyCode:FromName(name)`. |
| `Serializer.ClassifyDevice(target)` | Classifies `InputBinding \| Enum.KeyCode` into `DeviceCategory` (`"Keyboard"`, `"Mouse"`, `"Gamepad"`, `"Touch"`, `"Scriptable"`, `"Unknown"`). |
| `Serializer.SerializeBinding(binding, actionType)` | Converts live `InputBinding` to primitive `SerializedBinding`. |
| `Serializer.BindingsEqual(a?, b?)` | Deep structural equality using default tolerances (`1e-4`). |
| `Serializer.DeserializeBinding(raw)` | Validates keys & finite numeric fields (clamping `ResponseCurve` `1..10`, thresholds `0..1`), returning `(BindingConfig?, err?)`. |
| `Serializer.ValidateProfile(profile)` | Validates raw DataStore table structure, returning `(isValid: boolean, errors: { string })`. |
| `Serializer.ExportOverrides(contexts, preset?, unknownCache?)` | Low-level sparse exporter. |
| `Serializer.ExportFull(contexts, preset?, unknownCache?)` | Low-level full exporter. |
| `Serializer.EncodeJSON(profile)` / `Serializer.DecodeJSON(json)` | `HttpService` JSON helpers. |
| `Serializer.ImportOverrides(contexts, rawProfile, options?, migrators?, unknownCache?)` | Low-level importer returning `ImportReport`. |

### `ImportOptions`, `ImportReport`, Multi-Place Merging & Permissions

- **`ImportOptions`:**
  - `MergeByTimestamp?: boolean` (default `true`): Skips incoming action overrides whose `UpdatedAt > 0` is older than the local action's `UpdatedAt` (last-write-wins across Lobby/Gameplay places).
  - `PreserveUnknown?: boolean` (default `true`): Caches overrides for actions not registered in the current sub-place so re-exporting from a Lobby place never wipes Gameplay-only keybinds!
  - `ResetMissing?: boolean` (default `false`): Resets actions absent from `profile.Overrides` back to defaults.
  - `IgnorePermissions?: boolean` (default `false`): When `false`, enforces `Metadata.AllowRebind`, `AllowDisable`, and `AllowHoldToggleSwitch`, recording blocked fields in `report.Skipped`.
- **`ImportReport`:** `{ Applied: { string }, Skipped: { string }, Preserved: { string }, Errors: { string } }`.

### Schema Migrations & Named Presets

- `IIAS.RegisterMigrator(fromVersion: number, fn: SchemaMigrator)` (`(profile: { [string]: any }) -> { [string]: any }`): Runs sequentially while `profile.SchemaVersion < Serializer.SchemaVersion`.
- `IIAS.RegisterPreset(name: string, overrides: { [string]: SerializedActionOverride })`
- `IIAS.ApplyPreset(name: string): ImportReport`: Calls `IIAS.ResetAll()`, sets `activePreset = name`, and imports preset overrides with `IgnorePermissions = true`.
- `IIAS.GetActivePreset(): string?`

## Conflict Detection & Resolution (`IIAS.Conflicts`)

- **`ConflictPolicy`:** `"Allow" | "Warn" | "Swap" | "UnbindOther" | "Block"` (default `"Allow"`).
- **`ConflictScope`:**
  - `"SameContext"` (default): scans only the target action's `InputContext`.
  - `"OverlappingContexts"`: scans same context plus any context at equal `Priority` or without an intervening higher-priority `Sink = true`.
  - `"AllContexts"`: scans every registered context.
- **`ConflictInfo`:** `{ ActionId: string, ContextName: string, ActionName: string, Slot: string, KeyCode: Enum.KeyCode }`.
- **`RebindOptions`:** `{ ConflictPolicy?: ConflictPolicy, ConflictScope?: ConflictScope, SkipValidation?: boolean }`.
- **`RebindResult`:** `{ Ok: boolean, Reason?: string, Conflicts: { ConflictInfo } }` (`Reason`: `"NotAllowed"` when `AllowRebind == false`, `"ConflictBlocked"` when policy `"Block"` hits a collision).
- **`IIAS.FindConflicts(action, slot, spec, scope?): { ConflictInfo }`**
- **`Conflicts.CheckBindingCollision(spec: BindingConfig, existing: InputBinding): Enum.KeyCode?`** — ignores `Scriptable` bindings, normalizes modifier pairs canonically (order-independent), and checks primary + composite keys.
- **`Conflicts.FindConflicts(contexts, targetAction, targetSlot, spec, scope?): { ConflictInfo }`**

```luau
local res = dash:Rebind("Keyboard", "E", {
	ConflictPolicy = "Swap",
	ConflictScope = "SameContext",
})
-- If Interact was bound to E, Interact automatically receives Dash's previous key!
```

## Interactive Hardware Capture (`IIAS.Rebind`)

Built for "Press any key..." buttons in Settings UI:

- **`CaptureOptions`:** `{ Device?: "Keyboard" | "Gamepad" | "Mouse" | "Any", AllowModifiers?: boolean, CancelKeys?: { Enum.KeyCode }, Blacklist?: { Enum.KeyCode }, Timeout?: number }`
  - Defaults: `Device = "Any"`, `AllowModifiers = true`, `CancelKeys = { Escape, ButtonB }`.
  - Note: `Device = "Keyboard"` accepts both `"Keyboard"` and `"Mouse"` keys; `gameProcessed` `MouseButton1` UI clicks are ignored unless `Device == "Mouse"`.
- **`CaptureResult`:** `{ Cancelled: boolean, Reason?: "Captured" | "Cancelled" | "Timeout", KeyCode?: Enum.KeyCode, PrimaryModifier?: Enum.KeyCode, SecondaryModifier?: Enum.KeyCode, Device?: DeviceCategory }`.
- **`CaptureHandle`:** `{ Completed: Signal<CaptureResult>, Cancel: (self: CaptureHandle) -> (), IsActive: (self: CaptureHandle) -> boolean }`.
- **Modifier semantics:** Holding `Shift`/`Ctrl`/`Alt` + pressing another key captures the combo (`PrimaryModifier`/`SecondaryModifier`); tapping and releasing a modifier key alone (e.g. binding Sprint to `LeftShift`) commits that modifier key on `InputEnded`.
- **Reserved keys (filtered automatically):** `None`, `F9` (Dev Console), `F11` (Fullscreen), `F12` (Video), `Print` (Screenshot), `ButtonStart` (Roblox Menu).
- Helper functions:
  - `IIAS.CaptureInput(options?): CaptureHandle` / `Rebind.CaptureInput(options?)`
  - `IIAS.CaptureInputAsync(options?): CaptureResult` / `Rebind.CaptureInputAsync(options?)` (yields)
  - `Rebind.IsReservedKey(keyCode): boolean`
  - `Rebind.IsModifierKey(keyCode): boolean`
  - `Rebind.ClassifyKeyCode(keyCode): DeviceCategory`
