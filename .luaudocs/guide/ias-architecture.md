---
title: IAS Architecture
description: Native InputContext > InputAction > InputBinding design, IAM adoption, context stacks, and cross-platform prompts.
sidebar_position: 2
---

# IAS Architecture

IIAS v2.0 is built **with** Roblox's Input Action System rather than around it.

## One Context per Mode, One Action per Intent

```text
ReplicatedStorage
└── Inputs                         (Folder — matches Studio Input Action Manager)
    ├── Gameplay                   (InputContext, Priority = 1000, Sink = false)
    │   ├── Move                   (InputAction, Type = Direction2D)
    │   │   ├── Keyboard           (InputBinding: Up=W, Down=S, Left=A, Right=D)
    │   │   └── Gamepad            (InputBinding: KeyCode=Thumbstick1)
    │   └── Interact               (InputAction, Type = Bool)
    │       ├── Keyboard           (InputBinding: KeyCode=E)
    │       ├── Gamepad            (InputBinding: KeyCode=ButtonX)
    │       └── Touch              (InputBinding: UIButton=InteractBtn)
    └── Menu                       (InputContext, Priority = 1200, Sink = true)
        ├── Confirm                (InputAction, Type = Bool)
        └── Cancel                 (InputAction, Type = Bool)
```

Keeping all device bindings (`Keyboard`, `KeyboardAlt`, `Gamepad`, `Mouse`, `Touch`) directly under **one native `InputAction`** unlocks three major engine capabilities automatically:

1. **Multi-device aggregation:** `move:GetState()` merges WASD, thumbstick, and scriptable touch joystick inputs natively.
2. **Automatic glyph resolution:** `action.Instance.PreferredBinding` and `InputActionLabel` update instantly when the player switches between keyboard, gamepad, and touch.
3. **Zero shadow-table diffing:** Mutating `InputBinding` properties takes effect live without rebuilding instances.

## Context Stack & Exclusive Modes

Use `IIAS.SetActiveContext` for mutually exclusive top-level modes (such as `"Menu"` vs `"Gameplay"`), and `IIAS.PushContext` / `IIAS.PopContext` for layered modals:

```luau
local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000 })
local inventory = IIAS.CreateContext("Inventory", { Priority = 1100, Sink = true, Enabled = false })
local pause = IIAS.CreateContext("Pause", { Priority = 1200, Sink = true, Enabled = false })

IIAS.PushContext("Gameplay")
IIAS.PushContext("Inventory") -- disables Gameplay, enables Inventory
IIAS.PushContext("Pause")     -- disables Inventory, enables Pause

IIAS.PopContext() -- restores Inventory
IIAS.PopContext() -- restores Gameplay
```

::: warning Static `Sink` Rule
In Roblox IAS, `InputContext.Sink` is a **static structural property** evaluated top-down by `Priority`. Never toggle `context:SetSink()` inside an input callback or per-frame loop to emulate conditional sinking; instead, separate each mode into its own `InputContext` and toggle `context:SetEnabled()`.
:::

### Manual vs. Context Enabled State

Disabling a context never overwrites an action that the player manually disabled in Settings (`action:SetEnabled(false)`). When the context is re-enabled later, manually disabled actions remain disabled.

## Cross-Platform Prompts (`InputActionLabel` & `PreferredBinding`)

The simplest way to show a keybind icon or key label is Roblox's native `InputActionLabel`:

```luau
interact:BindLabel(promptGui.KeyIcon) -- sets KeyIcon.InputAction = interact.Instance
```

For custom UI (animations, rich text, Flux bindings), read [Action:GetDisplayInfo] and listen to `PreferredBindingChanged`:

```luau
local function refreshPrompt()
	local info = interact:GetDisplayInfo()
	if info.HasImage then
		iconLabel.ImageContent = info.Image
		textLabel.Visible = false
	else
		textLabel.Text = info.Text
		textLabel.Visible = true
	end
end

interact.PreferredBindingChanged:Connect(refreshPrompt)
interact.BindingsChanged:Connect(refreshPrompt)
refreshPrompt()
```

## Touch `UIButton` Bindings

Attach a live `PlayerGui` button to any `Bool` action via [Action:BindUIButton]. IIAS automatically cleans up the binding if the `GuiButton` is destroyed:

```luau
interact:BindUIButton(playerGui.HUD.InteractButton)

-- Temporarily hide/disable touch button without losing the reference
interact:SetUIButtonEnabled(false)
```
