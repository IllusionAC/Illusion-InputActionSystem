---
title: DataStore Saving & Rebinding
description: Sparse DataStore-safe profiles, multi-place UpdatedAt merging, conflict policies, interactive rebind capture, and presets.
sidebar_position: 4
---

# DataStore Saving & Rebinding

IIAS v2.0 includes a complete Settings-menu and persistence pipeline built to survive DataStore limits, multi-place experiences, and future game updates.

## Sparse Override Profiles

When you call `IIAS.ExportOverrides()`, IIAS compares every action's live `InputBinding`s, `Enabled`, and `Hold` mode against its snapshotted defaults and emits **only what changed**:

```luau
local profile = IIAS.ExportOverrides()
-- Example output (100% primitive, zero EnumItems or Instances):
-- {
--     SchemaVersion = 1,
--     Overrides = {
--         ["Gameplay/Jump"] = {
--             Bindings = {
--                 Keyboard = { KeyCode = "F" },
--             },
--             UpdatedAt = 1796912345,
--         },
--     },
-- }
```

### Why Sparse Diffs Matter

1. **Minimal DataStore payload:** Untouched actions take **0 bytes**.
2. **Safe default updates:** If you change a default keybind in a future patch, players who never customized that action receive your updated default automatically.
3. **Full IAS coverage:** Saves single keys, `PrimaryModifier`/`SecondaryModifier`, composite directions (`Up`/`Down`/`Left`/`Right`/`Forward`/`Backward`), `Scale`, `Vector2Scale`, `Vector3Scale`, `ResponseCurve`, `PressedThreshold`, `ReleasedThreshold`, `Enabled`, and `Hold`.

## Multi-Place Safe Importing

Experiences split across multiple places (such as a Lobby place and a Gameplay place) often register different subsets of actions. `IIAS.ImportOverrides` handles this safely by default:

- **`MergeByTimestamp = true`:** Compares per-action `UpdatedAt` timestamps so a stale DataStore snapshot never overwrites a newer local edit.
- **`PreserveUnknown = true`:** Caches overrides for actions belonging to other sub-places (e.g. `ShipHelm/Steer`) and carries them forward when `IIAS.ExportOverrides()` saves from the Lobby.
- **Metadata Guards:** Enforces `AllowRebind`, `AllowDisable`, and `AllowHoldToggleSwitch` on every imported action.

```luau
local report = IIAS.ImportOverrides(savedProfile)
print("Applied:", #report.Applied, "Preserved:", #report.Preserved, "Errors:", #report.Errors)

-- JSON export/import for share codes or external APIs:
local json = IIAS.ExportJSON()
IIAS.ImportJSON(json)
```

## Schema Migrations

Register forward migrators before importing whenever you bump your game's profile format:

```luau
IIAS.RegisterMigrator(0, function(oldProfile)
	return {
		SchemaVersion = 1,
		Overrides = oldProfile.LegacyBinds,
	}
end)
```

## Conflict Detection & Resolution Policies

Use `action:Rebind(slot, spec, options)` to handle collisions cleanly inside a Settings menu:

| Policy | Behavior |
| :--- | :--- |
| `"Allow"` | Applies the rebind without checking conflicts (default). |
| `"Warn"` | Logs a warning when a conflict exists, then applies the rebind. |
| `"Swap"` | Atomically swaps the conflicting action's binding with the target action's previous binding. |
| `"UnbindOther"` | Clears the conflicting slot on the other action, then applies the rebind. |
| `"Block"` | Rejects the rebind and returns `{ Ok = false, Reason = "ConflictBlocked", Conflicts = ... }`. |

```luau
local result = reload:Rebind("Keyboard", "E", {
	ConflictPolicy = "Swap",
	ConflictScope = "SameContext", -- or "OverlappingContexts" / "AllContexts"
})
```

## Interactive Keybind Capture

Let players press any key or combo to rebind an action with `IIAS.CaptureInput`:

```luau
rebindButton.Text = "Press any key... (Esc to cancel)"

local handle = IIAS.CaptureInput({
	Device = "Keyboard", -- "Keyboard" | "Gamepad" | "Mouse" | "Any"
	AllowModifiers = true, -- supports Ctrl+E, Shift+R, or tapping LeftShift alone
	Timeout = 8,
})

handle.Completed:Connect(function(result)
	if result.Cancelled or not result.KeyCode then
		refreshButtonLabel()
		return
	end

	action:Rebind("Keyboard", {
		KeyCode = result.KeyCode,
		PrimaryModifier = result.PrimaryModifier,
		SecondaryModifier = result.SecondaryModifier,
	}, { ConflictPolicy = "Swap" })
end)
```

Roblox-reserved system keys (`F9`, `F11`, `F12`, `Print`, `ButtonStart`) are automatically ignored.

## Control Presets

Register named developer layouts layered below player customizations:

```luau
IIAS.RegisterPreset("LeftHanded", {
	["Gameplay/Move"] = {
		Bindings = {
			Keyboard = { Up = "I", Down = "K", Left = "J", Right = "L" },
		},
	},
})

IIAS.ApplyPreset("LeftHanded")
```
