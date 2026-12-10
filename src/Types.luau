--!strict

--[[
Shared Luau type definitions for Illusion's InputActionSystem (IIAS v2.0).

All public configuration, serialization, conflict, rebind, and display types are
exported here and re-exported from the root [IIAS] module.
]]
local Types = {}

--[[ Any value an [InputAction] can hold or emit depending on its [Enum.InputActionType]. ]]
export type InputValue = boolean | number | Vector2 | Vector3

--[[ Accepted key input: a Roblox [Enum.KeyCode] or its string name (e.g. `"E"`, `"LeftShift"`, `"ButtonA"`). ]]
export type KeyInput = Enum.KeyCode | string

--[[ Logical input device family inferred from a binding or key code. ]]
export type DeviceCategory = "Keyboard" | "Mouse" | "Gamepad" | "Touch" | "Scriptable" | "Unknown"

--[[ Standard naming convention for per-device binding slots on an [Action], though any custom string is accepted. ]]
export type BindingSlot = "Keyboard" | "KeyboardAlt" | "Gamepad" | "GamepadAlt" | "Mouse" | "Touch" | string

--[[ Full declarative descriptor for configuring a single [InputBinding] slot on an [Action]. ]]
export type BindingConfig = {
	KeyCode: KeyInput?, -- Primary hardware key or button (`Enum.KeyCode.None` for composite-only or touch bindings).
	PrimaryModifier: KeyInput?, -- First modifier key that must be held prior to triggering.
	SecondaryModifier: KeyInput?, -- Second optional modifier key that must also be held.
	Up: KeyInput?, -- Composite +Y (or +1 for Direction1D) key.
	Down: KeyInput?, -- Composite -Y (or -1 for Direction1D) key.
	Left: KeyInput?, -- Composite -X key (Direction2D / Direction3D).
	Right: KeyInput?, -- Composite +X key (Direction2D / Direction3D).
	Forward: KeyInput?, -- Composite -Z key (Direction3D).
	Backward: KeyInput?, -- Composite +Z key (Direction3D).
	UIButton: GuiButton?, -- On-screen GuiButton driving a Bool action.
	UIModifier: GuiButton?, -- On-screen GuiButton required as a modifier (e.g. dynamic touch zones).
	Scale: number?, -- Uniform scalar multiplier for directional outputs.
	Vector2Scale: Vector2?, -- Per-axis multiplier for Direction2D actions (e.g. Y-invert).
	Vector3Scale: Vector3?, -- Per-axis multiplier for Direction3D actions.
	ResponseCurve: number?, -- Thumbstick power curve exponent (1..10, default 1).
	PressedThreshold: number?, -- Analog trigger threshold (0..1) above which a Bool action presses.
	ReleasedThreshold: number?, -- Analog trigger threshold (0..1) below which a Bool action releases.
	ClampMagnitudeToOne: boolean?, -- Normalizes diagonal composite vectors to length <= 1 (default true).
	PointerIndex: number?, -- Touch finger index (0..10) for multi-touch bindings.
	DisplayName: string?, -- Custom prompt text override for [InputActionLabel] and [Display].
	DisplayImage: Content?, -- Custom prompt icon override for [InputActionLabel] and [Display].
	Type: Enum.InputBindingType?, -- `Automatic` (default) or `Scriptable`.
}

--[[ Shorthand or full specification accepted by [Action:Bind] and [Action:Rebind]. ]]
export type BindingSpec = KeyInput | GuiButton | BindingConfig

--[[ Metadata describing how an [Action] appears in Settings UI and what players are allowed to customize. ]]
export type ActionMetadata = {
	DisplayName: string, -- Human-readable label shown in keybind menus.
	Category: string, -- Grouping category (e.g. `"Movement"`, `"Combat"`, `"Camera"`).
	AllowRebind: boolean, -- Whether players and DataStore imports may rebind this action.
	AllowDisable: boolean, -- Whether players and DataStore imports may disable this action.
	AllowHoldToggleSwitch: boolean, -- Whether players may switch between Hold and Toggle mode.
	Tags: { string }?, -- Optional game-defined tags for filtering.
}

--[[ Optional overrides passed when creating or adopting an [Action]. ]]
export type ActionMetadataInput = {
	DisplayName: string?, -- Human-readable label (defaults to action name).
	Category: string?, -- Category string (defaults to context name).
	AllowRebind: boolean?, -- Defaults to `true`.
	AllowDisable: boolean?, -- Defaults to `true`.
	AllowHoldToggleSwitch: boolean?, -- Defaults to `false`.
	Tags: { string }?, -- Optional custom tags.
}

--[[ Configuration table for [Context:Action]. ]]
export type ActionConfig = {
	Type: Enum.InputActionType?, -- Action value type (defaults to `Enum.InputActionType.Bool`).
	Enabled: boolean?, -- Initial enabled state (defaults to `true`).
	Hold: boolean?, -- `true` for Hold mode (default), `false` for Toggle mode.
	HoldDuration: number?, -- Seconds the input must be held to activate (0 = instant).
	Cooldown: number?, -- Automatic cooldown duration in seconds after activation (0 = none).
	BufferTime: number?, -- Input buffer window in seconds when pressed during cooldown (0 = off).
	TapCount: number?, -- Number of presses required within `TapWindow` to activate (default 1).
	TapWindow: number?, -- Max seconds between consecutive taps (default 0.3).
	Bindings: { [BindingSlot]: BindingSpec }?, -- Initial named bindings to apply when creating the action.
	Metadata: ActionMetadataInput?, -- Settings & permission metadata.
}

--[[ Configuration table for [IIAS.CreateContext]. ]]
export type ContextConfig = {
	Priority: number?, -- Higher priority contexts process input first (default 1000).
	Sink: boolean?, -- Static structural sink flag blocking lower-priority contexts for bound keys (default false).
	Enabled: boolean?, -- Whether the context starts enabled (default true).
}

--[[ Pure primitive, JSON- and DataStore-safe representation of a single [InputBinding] slot. ]]
export type SerializedBinding = {
	KeyCode: string?, -- `Enum.KeyCode` name (e.g. `"E"`, `"ButtonX"`, `"None"`).
	PrimaryModifier: string?, -- Primary modifier `Enum.KeyCode` name.
	SecondaryModifier: string?, -- Secondary modifier `Enum.KeyCode` name.
	Up: string?, -- Composite Up `Enum.KeyCode` name.
	Down: string?, -- Composite Down `Enum.KeyCode` name.
	Left: string?, -- Composite Left `Enum.KeyCode` name.
	Right: string?, -- Composite Right `Enum.KeyCode` name.
	Forward: string?, -- Composite Forward `Enum.KeyCode` name.
	Backward: string?, -- Composite Backward `Enum.KeyCode` name.
	Scale: number?, -- Scalar multiplier override.
	Vector2Scale: { number }?, -- `{ x, y }` pair for Direction2D scaling.
	Vector3Scale: { number }?, -- `{ x, y, z }` triple for Direction3D scaling.
	ResponseCurve: number?, -- Thumbstick response curve (1..10).
	PressedThreshold: number?, -- Analog press threshold (0..1).
	ReleasedThreshold: number?, -- Analog release threshold (0..1).
	ClampMagnitudeToOne: boolean?, -- Diagonal composite clamping flag.
}

--[[ Sparse per-action customization saved to DataStores. Only modified fields are stored. ]]
export type SerializedActionOverride = {
	Enabled: boolean?, -- Overridden enabled state (only if different from default).
	Hold: boolean?, -- Overridden Hold/Toggle preference (only if different from default).
	Bindings: { [string]: SerializedBinding }?, -- Overridden slots keyed by binding slot name.
	UpdatedAt: number?, -- Unix timestamp (`os.time()`) for multi-place last-write-wins merging.
}

--[[ Top-level DataStore-ready bind profile exported by [Serializer.ExportOverrides]. ]]
export type SerializedProfile = {
	SchemaVersion: number, -- Monotonic schema version for forward migrations.
	Preset: string?, -- Optional active control preset name.
	Overrides: { [string]: SerializedActionOverride }, -- Map of `"ContextName/ActionName"` to sparse overrides.
}

--[[ Options controlling [Serializer.ImportOverrides] behavior. ]]
export type ImportOptions = {
	MergeByTimestamp: boolean?, -- Skip incoming action overrides older than local `UpdatedAt` (default `true`).
	PreserveUnknown: boolean?, -- Retain overrides for actions not registered in this place (default `true`).
	ResetMissing: boolean?, -- Reset actions absent from `profile.Overrides` back to defaults (default `false`).
	IgnorePermissions: boolean?, -- Bypass `AllowRebind`/`AllowDisable`/`AllowHoldToggleSwitch` guards (default `false`).
}

--[[ Diagnostic report returned by [Serializer.ImportOverrides] and [Serializer.ImportJSON]. ]]
export type ImportReport = {
	Applied: { string }, -- Action IDs whose overrides were applied.
	Skipped: { string }, -- Action IDs skipped (e.g. older timestamp or disallowed by metadata).
	Preserved: { string }, -- Unknown action IDs preserved for other places in the experience.
	Errors: { string }, -- Validation or decoding issues encountered.
}

--[[ Function transforming a saved profile from `SchemaVersion = N` to `N + 1`. ]]
export type SchemaMigrator = (profile: { [string]: any }) -> { [string]: any }

--[[ Strategy applied when [Action:Rebind] detects a key conflict. ]]
export type ConflictPolicy = "Allow" | "Warn" | "Swap" | "UnbindOther" | "Block"

--[[ Scope searched when checking for keybinding conflicts. ]]
export type ConflictScope = "SameContext" | "OverlappingContexts" | "AllContexts"

--[[ Details about a binding collision returned by [Conflicts.FindConflicts]. ]]
export type ConflictInfo = {
	ActionId: string, -- `"ContextName/ActionName"` of the conflicting action.
	ContextName: string, -- Context owning the conflicting action.
	ActionName: string, -- Name of the conflicting action.
	Slot: string, -- Binding slot name that collided.
	KeyCode: Enum.KeyCode, -- The colliding primary or composite key.
}

--[[ Options passed to [Action:Rebind]. ]]
export type RebindOptions = {
	ConflictPolicy: ConflictPolicy?, -- How to handle collisions (default `"Allow"`).
	ConflictScope: ConflictScope?, -- Which contexts to scan (default `"SameContext"`).
	SkipValidation: boolean?, -- Bypass `Metadata.AllowRebind` guard (default `false`).
}

--[[ Result returned by [Action:Rebind]. ]]
export type RebindResult = {
	Ok: boolean, -- `true` if the rebind succeeded.
	Reason: string?, -- Failure reason when `Ok == false` (e.g. `"NotAllowed"`, `"ConflictBlocked"`).
	Conflicts: { ConflictInfo }, -- Conflicts found (and swapped/unbound if policy acted on them).
}

--[[ Options for interactive keybind listening via [Rebind.CaptureInput]. ]]
export type CaptureOptions = {
	Device: ("Keyboard" | "Gamepad" | "Mouse" | "Any")?, -- Filter accepted hardware device (default `"Any"`).
	AllowModifiers: boolean?, -- Allow `Ctrl`/`Shift`/`Alt` modifier combos (default `true`).
	CancelKeys: { Enum.KeyCode }?, -- Keys that cancel capture (default `{ Escape, ButtonB }`).
	Blacklist: { Enum.KeyCode }?, -- Additional keys to reject beyond Roblox-reserved keys.
	Timeout: number?, -- Optional auto-cancel timeout in seconds.
}

--[[ Outcome emitted by [Rebind.CaptureInput] when a player presses a key or cancels. ]]
export type CaptureResult = {
	Cancelled: boolean, -- `true` if cancelled by cancel key, `Cancel()`, or timeout.
	Reason: ("Captured" | "Cancelled" | "Timeout")?, -- Machine-readable outcome reason.
	KeyCode: Enum.KeyCode?, -- Captured primary key code.
	PrimaryModifier: Enum.KeyCode?, -- First held modifier key, if any.
	SecondaryModifier: Enum.KeyCode?, -- Second held modifier key, if any.
	Device: DeviceCategory?, -- Device family of the captured key.
}

--[[ Resolved prompt display data returned by [Display.GetDisplayInfo] and [Action:GetDisplayInfo]. ]]
export type DisplayInfo = {
	Text: string, -- Formatted key label (e.g. `"Ctrl + E"`, `"Space"`, or custom `DisplayName`).
	Image: Content, -- Custom `DisplayImage` or platform key icon (`Content.none` if text-only).
	HasImage: boolean, -- `true` when `Image` has a non-empty asset source.
	KeyCode: Enum.KeyCode, -- Primary key code of the resolved binding (`Enum.KeyCode.None` if composite/touch).
	Modifiers: { Enum.KeyCode }, -- Active modifier keys on the resolved binding.
	Binding: InputBinding?, -- The resolved [InputBinding] instance (typically `InputAction.PreferredBinding`).
}

return Types
