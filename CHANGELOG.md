# Changelog

All notable changes to **Illusion's InputActionSystem (IIAS)** are documented here.

## 2.0.3

### Maintenance
- Updated license copyright year from 2026 to 2027.

## 2.0.2

### Bug Fixes & API
- **Fixed disabled-context export bug (#1):** `Serializer.ExportOverrides()` and `Serializer.ExportFull()` now compare and serialize each action's own manual enabled flag (`Action:IsManuallyEnabled()`) instead of the context-combined `Action:IsEnabled()`, preventing actions in temporarily disabled contexts (such as closed menus) from being saved as permanently disabled.
- **Added `Action:IsManuallyEnabled()`:** Exposes an action's independent manual enabled state without factoring in its parent `Context`'s enabled state.

## 2.0.0

### Architecture & Core Redesign
- **True Native IAS Hierarchy:** Replaced v1.x's 1-`InputContext`-per-action / 1-`InputAction`-per-binding layout with Roblox's intended `ReplicatedStorage/Inputs > InputContext > InputAction > N InputBindings` tree.
- **Edit-Time Input Action Manager (IAM) Adoption:** Added `IIAS.Adopt()` and edit-time discovery inside `IIAS.CreateContext()` / `Context:Action()`, automatically snapshotting authored bindings as baseline defaults.
- **Native `PreferredBinding` & `InputActionLabel` Support:** Because all per-device bindings live on the same `InputAction`, Roblox's `PreferredBinding`, `InputActionLabel`, `Priority`, static `Sink`, and multi-device directional aggregation now work natively.
- **Zero-Bloat Metatable OOP:** Removed the 623-line `BindUtils` diff engine, the 200-line hardcoded `InputTypeByKey` map, and 40+ per-action closures in favor of lean metatable prototypes (`Context`, `Action`).
- **Context Stack:** Added `IIAS.PushContext()`, `IIAS.PopContext()`, `IIAS.SetActiveContext()`, and isolated manual vs. context enabled flags.
- **Hold-to-Charge & Scriptable Injection:** Added `HoldDuration` / `HoldProgress` / `HoldCompleted` / `HoldCanceled` and replaced deprecated `InputAction:Fire()` with an internal `Enum.InputBindingType.Scriptable` `InputBinding:Fire()`.

### DataStore Serialization, Conflicts & Rebinding
- **Sparse DataStore Serializer (`IIAS.Serializer`):** Pure primitive `SerializedProfile` export/import supporting modifiers, composite directions (`Up/Down/Left/Right/Forward/Backward`), sensitivity (`Scale`, `Vector2Scale`, `Vector3Scale`, `ResponseCurve`), per-action `UpdatedAt` multi-place merging, unknown cross-place override preservation, permission metadata guards, schema migrations, and presets.
- **Conflict Resolution (`IIAS.Conflicts`):** Added `FindConflicts()` and `Action:Rebind()` conflict policies (`"Allow"`, `"Warn"`, `"Swap"`, `"UnbindOther"`, `"Block"`).
- **Interactive Rebind Capture (`IIAS.Rebind`):** Added `CaptureInput()` / `CaptureInputAsync()` with modifier combo support, Escape/`ButtonB` cancel, and Roblox-reserved key filtering.

### Experimental Server Authority
- Added standalone `experimental/server-authority/` (`IIASServerAuthority`) engineered for `Workspace.AuthorityMode = Enum.AuthorityMode.Server`:
  - Server-side per-Player `InputContext` cloning and predicted Workspace `Configuration` state carriers (`Workspace.__IIAS_State.<User.Id>`) verified to enter `Enum.PredictionStatus.Predicted`.
  - Deterministic, rollback-safe `SimAction.Step()` running inside `RunService:BindToSimulation(dt)` using exclusively synchronized `time()`, fixed `dt`, and <= 8 compact attributes per carrier.
  - Render-side `ObserveClient()` helper, optional `BindInputForwarding()`, and `ClientRebind` sharing the identical DataStore `SerializedProfile` schema.

### Documentation
- Migrated documentation to **LuauDocs** with automated GitHub Pages deployment, strict API coverage checks, guides, and `llms.txt` generation.

## 1.2.5

- Final v1.x Wally release (preserved on branch `v1.2.5-wip` along with post-1.2.5 bugfixes).
