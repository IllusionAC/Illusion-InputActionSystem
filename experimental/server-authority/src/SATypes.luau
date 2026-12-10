--!strict

--[[
Public type definitions for the experimental Server Authority edition of IIAS
(`IIASServerAuthority`).

Designed for deterministic, rollback-safe execution inside
`RunService:BindToSimulation()` under `Workspace.AuthorityMode = Server`.
]]
local SATypes = {}

--[[ Any value returned by `InputAction:GetState()` inside a simulation step. ]]
export type SAInputValue = boolean | number | Vector2 | Vector3

--[[ Accepted hardware key specification (`Enum.KeyCode` or its string name) for [ClientRebind]. ]]
export type SAKeyInput = Enum.KeyCode | string

--[[ Configuration for evaluating one `InputAction` deterministically inside `BindToSimulation`. ]]
export type SimActionConfig = {
	Context: string, -- Name of the player-owned `InputContext` (e.g. `"Gameplay"`).
	Action: string, -- Name of the child `InputAction` (e.g. `"Dash"`).
	Key: string?, -- Optional map key used in [IIASServerAuthority.BindLoop] (defaults to `Action`).
	ContainerName: string?, -- Optional folder name under `Player` (defaults to `"InputContexts"` or `"Inputs"`).
	Hold: boolean?, -- `true` for Hold mode (default), `false` for Toggle mode.
	HoldDuration: number?, -- Seconds held to trigger charge completion (`0` = instant).
	Cooldown: number?, -- Cooldown duration in seconds after activation (`0` = none).
	BufferTime: number?, -- Input buffer window in seconds while on cooldown (`0` = disabled).
	TapCount: number?, -- Required consecutive taps within `TapWindow` (default `1`).
	TapWindow: number?, -- Max seconds between consecutive taps (default `0.3`).
	AttributePrefix: string?, -- Short prefix when sharing a state carrier instance (keep names <= 50 chars).
	GetStateCarrier: ((player: Player, inputAction: InputAction) -> Instance?)?, -- Custom Workspace predicted Instance hosting state attributes (defaults to the Workspace carrier created by `SetupServer`).
}

--[[ Immutable per-simulation-step snapshot produced by [SimAction.Step]. ]]
export type SimActionFrame<T = any> = {
	Raw: T, -- Raw value returned by `InputAction:GetState()` for this simulation step.
	Active: boolean, -- Effective active state after Hold/Toggle, Charge, Cooldown, and Multi-Tap rules.
	JustPressed: boolean, -- `true` only on the simulation step the raw input transitioned false -> true.
	JustReleased: boolean, -- `true` only on the simulation step the raw input transitioned true -> false.
	JustActivated: boolean, -- `true` only on the simulation step `Active` transitioned false -> true (or buffered single-step tap).
	JustDeactivated: boolean, -- `true` only on the simulation step `Active` transitioned true -> false.
	OnCooldown: boolean, -- `true` while synchronized simulation `time()` is below the cooldown end time.
	CooldownRemaining: number, -- Remaining cooldown seconds (`0` when ready).
	HoldProgress: number, -- Normalized charge progress (`0..1`) when `HoldDuration > 0`.
	JustHoldCanceled: boolean, -- `true` on the step a charging hold was released before reaching `HoldDuration`.
	TapCount: number, -- Current accumulated tap count within `TapWindow`.
}

--[[ Compact deterministic state persisted via predicted Instance attributes by [StateStore]. ]]
export type ActionSimState = {
	Pressed: boolean, -- Previous simulation frame raw pressed state.
	Active: boolean, -- Current effective active/toggle state.
	CooldownEnd: number, -- Simulation `time()` when cooldown finishes.
	HoldElapsed: number, -- Accumulated fixed-dt charge time in seconds.
	HoldCommitted: boolean, -- Whether the current press already completed its hold charge.
	TapCount: number, -- Accumulated tap count in the current window.
	TapDeadline: number, -- Simulation `time()` when tap combo expires.
	BufferDeadline: number, -- Simulation `time()` when buffered press expires.
}

--[[ Options for [IIASServerAuthority.SetupServer]. ]]
export type ServerSetupOptions = {
	Template: Folder?, -- Folder of template `InputContext`s (defaults to `ReplicatedStorage.Inputs`).
	ContainerName: string?, -- Folder name under `Player` where contexts are parented (defaults to existing `InputContexts` or `"Inputs"`).
	CloneContextsIntoContainer: boolean?, -- When `true` (default), clones each `InputContext` child directly into the container folder.
}

--[[ Render-side state snapshot delivered to [IIASServerAuthority.ObserveClient] outside simulation. ]]
export type RenderSnapshot = {
	Active: boolean, -- Predicted active state.
	Pressed: boolean, -- Predicted pressed state.
	OnCooldown: boolean, -- Whether cooldown is currently active.
	CooldownRemaining: number, -- Remaining cooldown seconds.
	HoldProgress: number, -- Charge progress (`0..1`).
}

--[[ Callbacks passed to [IIASServerAuthority.ObserveClient] for rollback-safe VFX, audio, and UI. ]]
export type ObserverCallbacks = {
	OnActiveChanged: ((active: boolean, snapshot: RenderSnapshot) -> ())?, -- Runs when predicted `Active` changes (including rollback undo).
	OnCooldownChanged: ((onCooldown: boolean, remaining: number) -> ())?, -- Runs when cooldown enters or exits.
	OnHoldProgress: ((progress: number) -> ())?, -- Runs when hold charge progress updates.
	OnSnapshot: ((snapshot: RenderSnapshot) -> ())?, -- Runs every `RenderStepped` with the latest snapshot.
}

--[[ Spec entry for [IIASServerAuthority.BindInputForwarding] to replicate inputs for other-player prediction. ]]
export type ForwardSpec = {
	Context: string, -- Source player-owned `InputContext` name.
	Action: string, -- Source `InputAction` name.
	AttributeName: string?, -- Attribute name written to the predicted target (defaults to `Action`, <= 50 chars).
	ContainerName: string?, -- Optional container folder name under `Player`.
}

--[[ DataStore-safe binding entry (schema-compatible with Core IIAS `SerializedBinding`). ]]
export type SASerializedBinding = {
	KeyCode: string?,
	PrimaryModifier: string?,
	SecondaryModifier: string?,
	Up: string?,
	Down: string?,
	Left: string?,
	Right: string?,
	Forward: string?,
	Backward: string?,
	Scale: number?,
	Vector2Scale: { number }?,
	Vector3Scale: { number }?,
	ResponseCurve: number?,
	PressedThreshold: number?,
	ReleasedThreshold: number?,
	ClampMagnitudeToOne: boolean?,
}

--[[ Sparse per-action override entry (schema-compatible with Core IIAS `SerializedActionOverride`). ]]
export type SASerializedActionOverride = {
	Enabled: boolean?,
	Hold: boolean?,
	Bindings: { [string]: SASerializedBinding }?,
	UpdatedAt: number?,
}

--[[ DataStore-ready profile schema shared between Core IIAS and [ClientRebind]. ]]
export type SASerializedProfile = {
	SchemaVersion: number,
	Preset: string?,
	Overrides: { [string]: SASerializedActionOverride },
}

return SATypes
