# Action Mechanics & Cross-Platform Display (`Action` & `Display`)

IIAS adds gameplay-layer mechanics on top of Roblox's native `InputAction` events while keeping `InputAction.PreferredBinding`, `InputActionLabel`, and per-frame `GetState()` polling 100% native.

## Complete `Action` Signal Reference

| Signal | Payload | When It Fires |
|---|---|---|
| `Pressed` | `()` | Raw native `InputAction.Pressed` (`Bool` actions only, while enabled). |
| `Released` | `()` | Raw native `InputAction.Released` (`Bool` actions only). |
| `StateChanged` | `(value: InputValue)` | Every native `InputAction.StateChanged` (all action types). |
| `Activated` | `(value: InputValue)` | Gameplay activation succeeded (after cooldown, multi-tap, and hold-charge gates). For directional actions, fires whenever value is non-zero. |
| `Ended` | `(value: InputValue)` | Gameplay activation ended: release in Hold mode, second press in Toggle mode, `SetActive(false)`, disable while active, or directional return to zero. |
| `HoldStarted` | `()` | A charged hold (`HoldDuration > 0`) began accumulating. |
| `HoldProgress` | `(progress: number)` | Every `RunService.Heartbeat` during charge with normalized `0..1` progress. |
| `HoldCompleted` | `()` | `HoldDuration` reached (immediately followed by `Activated`). |
| `HoldCanceled` | `(progress: number)` | Released or disabled before reaching `HoldDuration`, with partial `0..1` progress. |
| `CooldownBegan` | `(duration: number)` | Timed (`duration > 0`) or manual (`math.huge`) cooldown started. |
| `CooldownEnded` | `()` | Cooldown expired or was cancelled via `CancelCooldown()`. |
| `PreferredBindingChanged` | `(binding: InputBinding?)` | Native `InputAction.PreferredBinding` switched devices. |
| `BindingsChanged` | `(slot: string)` | Any binding slot, `"Enabled"`, `"Hold"`, or `"*"` (reset) changed. |

## Hold vs. Toggle & UI State Sync

- `action:SetHold(isHold: boolean)` / `action:IsHold(): boolean`: `true` = Hold (default), `false` = Toggle. Switching from Toggle to Hold while toggled on and not physically held cleanly fires `Ended(false)`.
- `action:IsActive(): boolean`: Current logical active state (held, toggled on, or non-zero directional).
- `action:SetActive(active: boolean)`: Programmatically synchronizes active state (firing `Activated` or `Ended` if changed). **Always call `toggleAction:SetActive(false)` when a player closes a Toggle-mode menu via an "X" button** so reopening only takes one key press instead of two.

## Hold-to-Charge (`HoldDuration`)

- `action:SetHoldDuration(seconds: number)` / `action:GetHoldDuration(): number` (`0` disables charge).
- On press (when not on cooldown and multi-tap satisfied), `HoldStarted` fires and `RunService.Heartbeat` accumulates `dt`, emitting `HoldProgress(0..1)`.
- Releasing early cancels the charge and fires `HoldCanceled(partialProgress)` without firing `Activated`.
- Reaching `HoldDuration` disconnects the `Heartbeat` listener, fires `HoldCompleted()`, and commits activation (`Activated`, plus `Cooldown` if configured).

## Cooldowns (Timed & Manual) + Input Buffering

- `action:SetCooldown(seconds: number)` / `action:GetCooldown(): number`: Automatic timed cooldown applied on activation (`0` disables).
- `action:StartCooldown(duration?: number)`:
  - `duration > 0`: Timed cooldown using `os.clock() + duration` and `task.delay`; emits `CooldownBegan(duration)` and `CooldownEnded()`.
  - `duration == nil` (or `<= 0`): **Manual indefinite cooldown** (`CooldownBegan(math.huge)`) until `action:CancelCooldown()` is called (ideal for animation-driven or server-confirmed lockouts).
- `action:CancelCooldown()`: Cancels any active timed or manual cooldown, fires `CooldownEnded()`, and immediately consumes a valid buffered press.
- `action:IsOnCooldown(): boolean` / `action:GetCooldownRemaining(): number` (`0` when ready, `math.huge` when manual).
- `action:SetBufferTime(seconds: number)` / `action:GetBufferTime(): number`:
  - If pressed while `IsOnCooldown()` and `BufferTime > 0`, timestamps the press (`_bufferedAt = os.clock()`).
  - When cooldown finishes within `BufferTime`:
    - If `HoldDuration == 0`: commits activation immediately. **Released-before-consume safety:** if the player already released the key before cooldown ended in Hold mode, IIAS fires `Activated(true)` and immediately fires `Ended(false)` so the action never gets stuck active!
    - If `HoldDuration > 0`: begins charging only if the button is still physically held (`_isHardwareHeld`).

## Multi-Tap Activation

- `action:SetMultiTap(requiredTaps: number, windowSeconds?: number)`: Requires `requiredTaps` consecutive presses (each within `windowSeconds`, default `0.3`, min `0.05`) before activating (or starting hold-charge).
- Pressing during cooldown resets `_tapCount = 0`.
- Combine `TapCount = 2` with `Hold = false` for double-tap toggle abilities (e.g. double-tap `F` to toggle boost aura).

## Continuous Directional Polling (`Direction1D` / `2D` / `3D` / `ViewportPosition`)

For continuous movement, camera look, or analog axes, **poll `action:GetState()` inside `RunService.RenderStepped`** rather than relying solely on `StateChanged`:

```luau
local move = gameplay:Action("Move", {
	Type = Enum.InputActionType.Direction2D,
	Bindings = {
		Keyboard = { Up = "W", Down = "S", Left = "A", Right = "D", ClampMagnitudeToOne = true },
		Gamepad = { KeyCode = "Thumbstick1", ResponseCurve = 2.0, Vector2Scale = Vector2.new(1, 1) },
	},
})

RunService.RenderStepped:Connect(function()
	local dir = move:GetState() :: Vector2
	if dir.Magnitude > 0.01 then
		-- Move relative to camera
	end
end)
```

For `Direction1D`, bind analog triggers via `KeyCode = "ButtonR2"` or digital key pairs via `Up` (+1) and `Down` (-1).

## Cross-Platform Prompts & `IIAS.Display`

Because all device bindings live on the same `InputAction`, Roblox natively resolves `InputAction.PreferredBinding` against `UserInputService.PreferredInput`.

### Native `InputActionLabel` (Preferred for HUD Prompts)
```luau
local prompt = Instance.new("InputActionLabel")
dash:BindLabel(prompt) -- calls Display.BindLabel(prompt, dash.Instance)
-- Updates glyph/text automatically on keyboard <-> gamepad switch and runtime rebinds!
```

### Programmatic Prompt Resolution (`IIAS.Display` & `Action` wrappers)
- `IIAS.GetPreferredInput(): Enum.PreferredInput` / `Display.GetPreferredInput(): Enum.PreferredInput`
- `action:GetPreferredBinding(): InputBinding?`
- `action:GetDisplayInfo(slot?: BindingSlot): DisplayInfo`
- `Display.GetDisplayInfo(inputAction: InputAction, explicitBinding?: InputBinding): DisplayInfo`
- `Display.FormatBindingText(binding?: InputBinding): string` — returns `DisplayName` if set, else `"Mod1 + Mod2 + Key"` (via `UserInputService:GetStringForKeyCode`), else composite `"W/A/S/D"`, else `UIButton.Name`, else `""`.
- `Display.BindLabel(label: InputActionLabel, inputAction?: InputAction)`

`DisplayInfo` fields:
- `Text: string` — formatted label (`"LeftControl + S"`, `"E"`, `"W/A/S/D"`, or custom `DisplayName`).
- `Image: Content` — custom `DisplayImage`, else `UserInputService:GetImageForKeyCode`, else `Content.none`.
- `HasImage: boolean` — `true` if `Image.SourceType ~= Enum.ContentSourceType.None`.
- `KeyCode: Enum.KeyCode` — primary key code (`Enum.KeyCode.None` for composite/touch).
- `Modifiers: { Enum.KeyCode }` — active modifier keys (`PrimaryModifier`, `SecondaryModifier`).
- `Binding: InputBinding?` — resolved binding (explicit slot, `PreferredBinding`, or first child `InputBinding`).

**Resolution Priority** (matches Roblox `InputActionLabel`):
1. Custom `InputBinding.DisplayImage`
2. Platform icon via `UserInputService:GetImageForKeyCode`
3. Custom `InputBinding.DisplayName`
4. Platform string via `UserInputService:GetStringForKeyCode`

Listen to `action.PreferredBindingChanged`, `action.BindingsChanged`, and `IIAS.PreferredInputChanged` to refresh custom prompt widgets.
