# Illusion's InputActionSystem (IIAS v2.0)

<p align="center">
  <img src="IIASLogo.png" width="160" alt="IIAS Logo" />
</p>

<p align="center">
  <strong>A lean, native-first Roblox Input Action System framework with DataStore serialization, conflict resolution, and experimental Server Authority support.</strong>
</p>

<p align="center">
  <a href="https://illusionac.github.io/Illusion-InputActionSystem/"><strong>Documentation &amp; API Reference</strong></a> ·
  <a href="https://illusionac.github.io/Illusion-InputActionSystem/guide/getting-started">Getting Started</a> ·
  <a href="https://illusionac.github.io/Illusion-InputActionSystem/guide/server-authority">Server Authority (Experimental)</a> ·
  <a href="https://devforum.roblox.com/t/illusions-inputactionsystem-the-best-inputmanager-ever/4071242">DevForum</a>
</p>

---

## Why IIAS v2.0?

Roblox's native **Input Action System (IAS)** provides low-level routing (`InputContext`, `InputAction`, `InputBinding`, `InputActionLabel`), while leaving gameplay mechanics and Settings-menu infrastructure up to every game. **IIAS v2.0** builds directly on the true `ReplicatedStorage/Inputs > InputContext > InputAction > N InputBindings` hierarchy so native engine features (`PreferredBinding`, `InputActionLabel`, `Priority`, static `Sink`, multi-device aggregation, and Studio's **Input Action Manager**) work out of the box.

### Highlights

- **Edit-Time IAM Adoption & Declarative Runtime API:** Adopt your Studio **Input Action Manager** tree with `IIAS.Adopt()`, or declare contexts, actions, and named per-device slots (`Keyboard`, `Gamepad`, `Mouse`, `Touch`) cleanly in Luau.
- **Gameplay Mechanics IAS Doesn't Include:** Hold vs. Toggle modes (with UI sync via `SetActive`), Hold-to-Charge (`HoldDuration` + `HoldProgress`), timed & manual Cooldowns, Input Buffering, Multi-Tap, and `Scriptable` binding injection.
- **DataStore-Ready Sparse Profiles:** `ExportOverrides()` / `ImportOverrides()` serialize only what players changed as pure primitive JSON-safe tables — supporting modifiers, composite directions (`WASD`), sensitivity/curves, multi-place `UpdatedAt` merging, cross-place unknown override preservation, permission guards, presets, and schema migrations.
- **Settings Menu Tooling:** Key conflict scanning with `"Swap"`, `"UnbindOther"`, `"Warn"`, and `"Block"` policies, plus interactive `CaptureInput()` listening with modifier combos and Roblox-reserved key filtering.
- **Experimental Server Authority (`experimental/server-authority/`):** Isolated, rollback-safe runtime for `Workspace.AuthorityMode = Enum.AuthorityMode.Server` using per-Player `InputContext` cloning, Workspace predicted `Configuration` carriers, deterministic `RunService:BindToSimulation(dt)` evaluation with synchronized `time()`, and `RenderStepped` visual observers.
- **Zero-Bloat Strict Luau:** Metatable OOP prototypes with full `--!strict` types and zero external dependencies.

---

## Quick Start

```luau
local IIAS = require(ReplicatedStorage.IIAS)

local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000 })

local dash = gameplay:Action("Dash", {
	Cooldown = 1.5,
	BufferTime = 0.2,
	Bindings = {
		Keyboard = "LeftShift",
		Gamepad = "ButtonB",
	},
})

dash.Activated:Connect(function()
	print("Dash!")
end)

-- Export sparse player overrides ready for DataStoreService:
local profile = IIAS.ExportOverrides()
```

---

## Installation

### Wally
```toml
[dependencies]
IIAS = "illusionac/illusion-inputactionsystem@2.0.0"
```

### Rojo
```bash
rojo build default.project.json -o IIAS.rbxm
# Experimental Server Authority package:
rojo build experimental/server-authority/default.project.json -o IIASServerAuthority.rbxm
```

---

## AI Agent Skill

An official Agent Skill covering **IIAS v2.0**, native Roblox **IAS**, and experimental **Server Authority** (with a static Luau audit CLI and benchmark test suite) ships in [`skills/iias/`](skills/iias/README.md):

```bash
npx skills add IllusionAC/Illusion-InputActionSystem
```

---

## Documentation

Full guides and generated API references are powered by **[LuauDocs](https://luaudocs.kohl.gg/)** and deployed via GitHub Pages:

```bash
# Preview docs locally (requires Node 22.12+):
npx luaudocs@latest dev

# Strict production build:
npx luaudocs@latest build --strict
```

## License

MIT — see [LICENSE](LICENSE).
