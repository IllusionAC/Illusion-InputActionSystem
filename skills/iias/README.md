# IIAS skill (`iias`)

Native-first Roblox **Input Action System (IAS)**, **IIAS `2.0.0+`**, and experimental **Server Authority (`IIASServerAuthority`)** guidance for Roblox/Luau. Gives AI coding agents the complete `--!strict` API surface, native Roblox IAS engine rules, edit-time **Input Action Manager (IAM)** adoption patterns, DataStore serialization & multi-place merging, rebind capture & conflict policies, rollback-safe Server Authority simulation rules, static audit tooling, and migration guides.

- **Complete `2.0.0+` + Native IAS + Server Authority coverage:** Documents every exported type and member across `IIAS` (`Context`, `Action`, `Signal`, `Serializer`, `Conflicts`, `Rebind`, `Display`, `Types`), native Roblox IAS (`InputContext`, `InputAction`, `InputBinding`, `InputActionLabel`), and `IIASServerAuthority` (`SimAction`, `StateStore`, `ClientRebind`, `SATypes`).
- **Engine & Server Authority guardrails:** Enforces true `ReplicatedStorage/Inputs > InputContext > InputAction > N InputBindings` hierarchy, catches hallucinated IAS properties/enums (`MouseButton1` vs `MouseLeftButton`, `Boolean` vs `Bool`, `Triggered` vs `Pressed`), prevents physics-step `:Fire()` and `SetPredictionMode()` inside `BindToSimulation()`, and keeps Server Authority state deterministic on predicted `Workspace` carriers (`<= 8` compact non-string attributes).
- **Static audit CLI, integrity tests, and benchmark grader:** Ships [`scripts/audit_iias.py`](scripts/audit_iias.py) (`I001`–`I020`, lexically scoped) alongside a portable `tests/` suite verifying 100% of `IIAS` and `IIASServerAuthority` public exports, config schemas, `--!strict` `luau-lsp analyze`, and headless Lune runtime execution.

## Structure

- [`SKILL.md`](SKILL.md): Compact (`<= 95` lines) entry point with `2.0.0+` defaults, native IAS rules, Server Authority rules, top traps, static audit command, and reference routing table.
- [`references/ias-native-fundamentals.md`](references/ias-native-fundamentals.md): Native Roblox IAS hierarchy, IAM workflow, placement registration table, exact property/event/enum catalog, `KeyCode` mouse/touch/gamepad mappings, `Direction1D`/`2D`/`3D`/`ViewportPosition`, `InputActionLabel`, and `PlayerScriptsUseInputActionSystem`.
- [`references/contexts-and-actions.md`](references/contexts-and-actions.md): Root `IIAS` API, `IIAS.Adopt()`, `Context`, `Action`, `Signal`, context stack (`PushContext`/`PopContext`/`SetActiveContext`), isolated manual vs context enabled flags, `BindingConfig`/`BindingSpec`, `BindUIButton`, and `Scriptable` `Fire`/`ReleaseScriptable`.
- [`references/mechanics-and-display.md`](references/mechanics-and-display.md): Hold vs Toggle (`SetActive` sync), Hold-to-Charge (`HoldDuration`, `HoldProgress`, `HoldCompleted`, `HoldCanceled`), timed & manual Cooldowns, Input Buffering, Multi-Tap, continuous `GetState()` polling, and `Display` (`GetDisplayInfo`, `FormatBindingText`, `BindLabel`, `PreferredBindingChanged`).
- [`references/serialization-and-rebind.md`](references/serialization-and-rebind.md): `Serializer` sparse DataStore profiles (`ExportOverrides`, `ExportFull`, `ExportJSON`, `ImportOverrides`, `ImportJSON`, `ValidateProfile`, `NormalizeKeyCode`, `KEY_ALIASES`), multi-place `UpdatedAt` merging, `PreserveUnknown`, permission guards, `SchemaMigrator`, presets, `Conflicts` (`Allow`/`Warn`/`Swap`/`UnbindOther`/`Block`), and interactive `Rebind.CaptureInput`/`CaptureInputAsync`.
- [`references/server-authority.md`](references/server-authority.md): Complete `IIASServerAuthority` API (`ValidateEnvironment`, `SetupServer`, `GetPlayerContext`, `GetPlayerAction`, `StepAction`, `BindSimulation`, `BindLoop`, `ObserveClient`, `BindInputForwarding`, `SimAction`, `StateStore`, `ClientRebind`, `SATypes`) plus Roblox Server Authority prediction & rollback constraints.
- [`references/testing-and-traps.md`](references/testing-and-traps.md): Studio vs headless Lune testing, deterministic rollback verification, high-frequency IIAS/IAS/Server Authority traps, and full `audit_iias.py` rule catalog (`I001`–`I020`).
- [`references/migration.md`](references/migration.md): IIAS `v1.2.5 -> v2.0.0` breaking upgrade checklist and legacy `ContextActionService`/`UserInputService -> IIAS v2.0` conversion guide.
- [`scripts/audit_iias.py`](scripts/audit_iias.py): Zero-dependency, lexically scoped Luau scanner (`I001`–`I020`) catching removed v1.x APIs, invalid IAS enums/properties/events, `MouseButton1` KeyCode typos, deprecated `InputAction:Fire()`, physics-step `:Fire()`, non-deterministic `BindToSimulation` calls, `SetPredictionMode` inside simulation, runtime `Sink` toggling, template-container parenting, VFX/UI in simulation, and Server Authority carrier/attribute traps.

## Install Links

Install from the repository with [`skills`](https://github.com/vercel-labs/skills) or symlink `skills/iias` from a local IIAS checkout:

```bash
npx skills add IllusionAC/Illusion-InputActionSystem
```

Or link from the repository root:

```bash
ln -sfn "$(pwd)/skills/iias" ~/.agents/skills/iias
ln -sfn "$(pwd)/skills/iias" ~/.gemini/skills/iias
ln -sfn "$(pwd)/skills/iias" ~/.claude/skills/iias
ln -sfn "$(pwd)/skills/iias" ~/.codex/skills/iias
```

## Verification

From the repository root (auto-detects the checkout):

```bash
python3 -m unittest discover -s skills/iias/tests -v
python3 skills/iias/tests/benchmark/grade.py --gold
python3 skills/iias/scripts/audit_iias.py path/to/luau/src
```

Pass `IIAS_REPO=/path/to/Illusion-InputActionSystem` when running from a standalone copy outside the checkout.

## License

MIT; see [`LICENSE`](LICENSE).
