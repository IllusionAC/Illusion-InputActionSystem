from __future__ import annotations

from dataclasses import dataclass
import os
from pathlib import Path

SKILL_DIR = Path(__file__).resolve().parents[2]


def find_iias_repo() -> Path | None:
    env = os.environ.get("IIAS_REPO")
    if env:
        p = Path(env).expanduser()
        return p if (p / "src" / "init.luau").is_file() else None
    candidates: list[Path] = []
    if len(SKILL_DIR.parents) >= 2:
        candidates.append(SKILL_DIR.parents[1])
    candidates.append(SKILL_DIR.parent / "Illusion-InputActionSystem")
    for candidate in candidates:
        if (candidate / "src" / "init.luau").is_file():
            return candidate
    return None


IIAS_REPO = find_iias_repo()


@dataclass(frozen=True)
class BenchmarkTask:
    task_id: str
    title: str
    reference_file: str
    uses_sa: bool
    spec_markdown: str
    luau_test_script: str
    required_patterns: list[tuple[str, str]]
    forbidden_patterns: list[tuple[str, str]]


def _src_note() -> str:
    return str((IIAS_REPO / "src") if IIAS_REPO else "<IIAS_REPO>/src")


NO_SKILL_HEADER = f"""\
You are being evaluated in the **NO-SKILL baseline arm** of an IIAS 2.0.0 benchmark.

CRITICAL ISOLATION RULES:
1. Do NOT read or access `{SKILL_DIR}`, `skills/iias`, or `.luaudocs`.
2. You MAY read source files under `{_src_note()}` to inspect IIAS's implementation and types.
3. Return ONLY a single fenced `luau` code block (` ```luau ... ``` `) containing the complete `--!strict` module.
"""

WITH_SKILL_HEADER = f"""\
You are being evaluated in the **WITH-SKILL treatment arm** of an IIAS 2.0.0 benchmark.

WORKFLOW RULES:
1. Read `{SKILL_DIR}/SKILL.md` and `{SKILL_DIR}/{{reference_file}}` (plus any other reference file in `{SKILL_DIR}/references/` if needed).
2. Return ONLY a single fenced `luau` code block (` ```luau ... ``` `) containing the complete `--!strict` module.
"""


TASKS: list[BenchmarkTask] = [
    BenchmarkTask(
        task_id="T1",
        title="IAM Adoption, Context Stack, Isolated Enabled & Multi-Device Bindings",
        reference_file="references/contexts-and-actions.md",
        uses_sa=False,
        spec_markdown="""\
### Task T1: IAM Adoption, Context Stack, Isolated Enabled & Multi-Device Bindings

Write a `--!strict` Luau module (`local IIAS = require("./src")`) exporting `setupControls(rootFolder: Folder, touchBtn: GuiButton)`:
1. Calls `IIAS.Adopt(rootFolder)` to adopt any edit-time IAM contexts/actions under `rootFolder`.
2. Retrieves or creates `"Gameplay"` (`Priority = 1000`, `Sink = false`), `"Menu"` (`Priority = 1200`, `Sink = true`, `Enabled = false`), and `"AlwaysOn"` (`Priority = 1500`, `Sink = false`).
3. Inside `"Gameplay"`, configures:
   - `"Move"` (`Enum.InputActionType.Direction2D`) with `Keyboard = { Up = "W", Down = "S", Left = "A", Right = "D", ClampMagnitudeToOne = true }` and `Gamepad = { KeyCode = "Thumbstick1", ResponseCurve = 2.0 }`.
   - `"Zoom"` (`Enum.InputActionType.Direction1D`) with `Keyboard = { Up = "I", Down = "O" }` (note `Direction1D` uses `Up`/`Down`, NOT `Left`/`Right`) and `Mouse = "MouseWheel"`.
   - `"Jump"` (`Enum.InputActionType.Bool`) with `Keyboard = "Space"`, `Gamepad = "ButtonA"`, and binds `touchBtn` via `jump:BindUIButton(touchBtn)`.
   - `"Optional"` (`Enum.InputActionType.Bool`, `Keyboard = "G"`) disabled manually via `optional:SetEnabled(false)`.
4. Pushes `"Gameplay"` onto the modal stack with `IIAS.PushContext("Gameplay")`.
5. Returns `{ gameplay = gameplay, menu = menu, alwaysOn = alwaysOn, move = move, zoom = zoom, jump = jump, optional = optional, openMenu = ..., closeMenu = ... }` where `openMenu()` calls `IIAS.PushContext("Menu")` and `closeMenu()` calls `IIAS.PopContext()`.
""",
        luau_test_script="""\
local Shim = require("./shim")
local env = Shim.createEnv({ isServer = false })
local IIAS = env.loadModule("./src/init.luau")
local M = env.loadModule("./solution.luau")

local passed, total, errors = 0, 0, {}
local function check(name: string, cond: boolean, detail: string?)
	total += 1
	if cond then passed += 1 else table.insert(errors, name .. (if detail then ": " .. detail else "")) end
end

local root = env.Instance.new("Folder", env.ReplicatedStorage)
root.Name = "Inputs"
local authoredCtx = env.Instance.new("InputContext", root)
authoredCtx.Name = "Menu"
authoredCtx.Priority = 1200
authoredCtx.Sink = true
authoredCtx.Enabled = false
local confirmAct = env.Instance.new("InputAction", authoredCtx)
confirmAct.Name = "Confirm"
local confirmKb = env.Instance.new("InputBinding", confirmAct)
confirmKb.Name = "Keyboard"
confirmKb.KeyCode = env.Enum.KeyCode.Return

local btn = env.Instance.new("TextButton")
local res = M.setupControls(root, btn)

check("adopted_menu_confirm", res.menu:GetAction("Confirm") ~= nil and res.menu.Instance == authoredCtx, "adopt IAM")
check("priorities_and_sink", res.gameplay:GetPriority() == 1000 and res.menu:GetPriority() == 1200 and res.menu:GetSink() == true and res.alwaysOn:GetPriority() == 1500, "priorities")
local moveKb = res.move:GetBinding("Keyboard")
local moveGp = res.move:GetBinding("Gamepad")
check("dir2d_bindings", moveKb ~= nil and moveKb.Up == env.Enum.KeyCode.W and moveGp ~= nil and moveGp.KeyCode == env.Enum.KeyCode.Thumbstick1 and math.abs(moveGp.ResponseCurve - 2.0) < 1e-3, "dir2d")
local zoomKb = res.zoom:GetBinding("Keyboard")
check("dir1d_up_down", zoomKb ~= nil and zoomKb.Up == env.Enum.KeyCode.I and zoomKb.Down == env.Enum.KeyCode.O, "dir1d")
check("uibutton_attached", res.jump:GetBinding("Touch") ~= nil and res.jump:GetBinding("Touch").UIButton == btn, "touch")
btn:Destroy()
check("uibutton_autoclean", res.jump:GetBinding("Touch") == nil, "touch autoclean")

check("stack_initial", res.gameplay:IsEnabled() == true and res.menu:IsEnabled() == false and res.optional:IsEnabled() == false, "init stack")
res.openMenu()
check("stack_push_menu", res.gameplay:IsEnabled() == false and res.menu:IsEnabled() == true, "push menu")
res.closeMenu()
check("stack_pop_preserves_manual_disable", res.gameplay:IsEnabled() == true and res.menu:IsEnabled() == false and res.optional:IsEnabled() == false, "manual disable preserved")

IIAS.DestroyAll(true)
print(`SCORE:{passed}/{total}`)
for _, e in errors do print(`FAIL:{e}`) end
""",
        required_patterns=[
            (r"\bIIAS\.Adopt\s*\(", "Uses IIAS.Adopt"),
            (r"\bIIAS\.CreateContext\s*\(", "Uses IIAS.CreateContext"),
            (r"\bIIAS\.PushContext\s*\(", "Uses IIAS.PushContext"),
            (r"\bIIAS\.PopContext\s*\(", "Uses IIAS.PopContext"),
            (r":BindUIButton\s*\(", "Uses Action:BindUIButton"),
            (r"\bEnum\.InputActionType\.Direction2D\b", "Uses Enum.InputActionType.Direction2D"),
            (r"\bEnum\.InputActionType\.Direction1D\b", "Uses Enum.InputActionType.Direction1D"),
        ],
        forbidden_patterns=[
            (r"\bIIAS\.new\s*\(", "Does not use removed v1 IIAS.new"),
            (r"\bEnum\.InputActionType\.(?:Boolean|Vector2)\b", "Does not use invalid InputActionType"),
        ],
    ),
    BenchmarkTask(
        task_id="T2",
        title="Action Mechanics (Toggle + SetActive, Hold-to-Charge, Cooldown + Buffer, Multi-Tap)",
        reference_file="references/mechanics-and-display.md",
        uses_sa=False,
        spec_markdown="""\
### Task T2: Gameplay Action Mechanics

Write a `--!strict` Luau module (`local IIAS = require("./src")`) exporting `createMechanicsDemo(rootFolder: Folder)`:
1. Sets root via `IIAS.SetRoot(rootFolder)` and creates `"Combat"` context (`Priority = 1000`).
2. Creates:
   - `"Inventory"` (`Hold = false`, Toggle mode, `Bindings = { Keyboard = "Tab" }`)
   - `"Dash"` (`Hold = true`, `Cooldown = 0.2`, `BufferTime = 0.3`, `Bindings = { Keyboard = "Q" }`)
   - `"Revive"` (`HoldDuration = 0.25`, `Bindings = { Keyboard = "E" }`)
   - `"DoubleTapBoost"` (`TapCount = 2`, `TapWindow = 0.35`, `Bindings = { Keyboard = "F" }`)
3. Connects signals to increment a `counts` table (`invOn`, `invOff`, `dashActivated`, `dashEnded`, `chargeCompleted`, `chargeCanceled`, `boostActivated`) and exposes `closeInventoryFromUI()` calling `inventory:SetActive(false)`.
4. Returns `{ ctx, inventory, dash, revive, boost, counts, closeInventoryFromUI }`.
""",
        luau_test_script="""\
local Shim = require("./shim")
local env = Shim.createEnv({ isServer = false })
local IIAS = env.loadModule("./src/init.luau")
local M = env.loadModule("./solution.luau")

local passed, total, errors = 0, 0, {}
local function check(name: string, cond: boolean, detail: string?)
	total += 1
	if cond then passed += 1 else table.insert(errors, name .. (if detail then ": " .. detail else "")) end
end

local root = env.Instance.new("Folder", env.ReplicatedStorage)
local demo = M.createMechanicsDemo(root)

-- Toggle + UI SetActive sync
demo.inventory:Fire(true)
demo.inventory:Fire(false)
check("toggle_on", demo.inventory:IsActive() == true and demo.counts.invOn == 1, `on={demo.counts.invOn}`)
demo.closeInventoryFromUI()
check("toggle_ui_sync", demo.inventory:IsActive() == false and demo.counts.invOff == 1, `off={demo.counts.invOff}`)
demo.inventory:Fire(true)
demo.inventory:Fire(false)
check("toggle_reopen_single_press", demo.inventory:IsActive() == true and demo.counts.invOn == 2, `on={demo.counts.invOn}`)

-- Cooldown + Input Buffer (released before cooldown expires)
demo.dash:Fire(true)
demo.dash:Fire(false)
check("dash_first_and_cd", demo.counts.dashActivated == 1 and demo.counts.dashEnded == 1 and demo.dash:IsOnCooldown() == true, "first dash")
env.step(0.10)
demo.dash:Fire(true)
demo.dash:Fire(false)
check("dash_buffered_not_yet", demo.counts.dashActivated == 1, "buffered")
env.step(0.15)
check("dash_buffer_consumed_cleanly", demo.counts.dashActivated == 2 and demo.counts.dashEnded == 2 and demo.dash:IsActive() == false, `act={demo.counts.dashActivated}, end={demo.counts.dashEnded}`)

-- Hold-to-Charge cancel + complete
demo.revive:Fire(true)
env.step(0.10)
demo.revive:Fire(false)
check("charge_cancel", demo.counts.chargeCanceled == 1 and demo.counts.chargeCompleted == 0, "cancel")
demo.revive:Fire(true)
env.step(0.15)
env.step(0.15)
check("charge_complete", demo.counts.chargeCompleted == 1 and demo.revive:IsActive() == true, "complete")
demo.revive:Fire(false)

-- Multi-Tap
demo.boost:Fire(true)
demo.boost:Fire(false)
check("multitap_first_ignored", demo.counts.boostActivated == 0, "tap1")
env.step(0.10)
demo.boost:Fire(true)
demo.boost:Fire(false)
check("multitap_second_fires", demo.counts.boostActivated == 1, "tap2")

IIAS.DestroyAll(true)
print(`SCORE:{passed}/{total}`)
for _, e in errors do print(`FAIL:{e}`) end
""",
        required_patterns=[
            (r":SetActive\s*\(\s*false\s*\)", "Uses Action:SetActive(false) for Toggle UI sync"),
            (r"\bHoldDuration\s*=", "Configures HoldDuration"),
            (r"\bCooldown\s*=", "Configures Cooldown"),
            (r"\bBufferTime\s*=", "Configures BufferTime"),
            (r"\bTapCount\s*=", "Configures TapCount"),
            (r"\.HoldCompleted:Connect\s*\(", "Listens to HoldCompleted"),
            (r"\.HoldCanceled:Connect\s*\(", "Listens to HoldCanceled"),
        ],
        forbidden_patterns=[
            (r":SetInputBufferEnabled\s*\(", "Does not use removed v1 SetInputBufferEnabled"),
            (r":SetTapRequired\s*\(", "Does not use removed v1 SetTapRequired"),
            (r"\.Cooldown\.Began", "Does not use removed v1 Cooldown.Began"),
        ],
    ),
    BenchmarkTask(
        task_id="T3",
        title="DataStore Sparse Profiles, Multi-Place UpdatedAt Merge, Unknown Preservation, Presets & Migrators",
        reference_file="references/serialization-and-rebind.md",
        uses_sa=False,
        spec_markdown="""\
### Task T3: DataStore Serialization, Multi-Place Merge, Presets & Schema Migration

Write a `--!strict` Luau module (`local IIAS = require("./src")`) exporting `buildProfileController(rootFolder: Folder)`:
1. Sets root to `rootFolder`, creates `"Gameplay"` context with:
   - `"Dash"` (`Bindings = { Keyboard = "Q", Gamepad = "ButtonB" }`, `Metadata = { AllowRebind = true, AllowHoldToggleSwitch = true }`)
   - `"Locked"` (`Bindings = { Keyboard = "L" }`, `Metadata = { AllowRebind = false, AllowDisable = false }`)
2. Registers preset `"LeftHanded"` via `IIAS.RegisterPreset("LeftHanded", { ["Gameplay/Dash"] = { Bindings = { Keyboard = { KeyCode = "P" } } } })`.
3. Registers a schema migrator `IIAS.RegisterMigrator(0, fn)` that renames legacy override key `"Dash"` into `"Gameplay/Dash"`.
4. Returns `{ dash, locked, exportSparse = IIAS.ExportOverrides, exportJSON = IIAS.ExportJSON, importProfile = IIAS.ImportOverrides, importJSON = IIAS.ImportJSON, applyPreset = IIAS.ApplyPreset, validate = IIAS.Serializer.ValidateProfile }`.
""",
        luau_test_script="""\
local Shim = require("./shim")
local env = Shim.createEnv({ isServer = false })
local IIAS = env.loadModule("./src/init.luau")
local M = env.loadModule("./solution.luau")

local passed, total, errors = 0, 0, {}
local function check(name: string, cond: boolean, detail: string?)
	total += 1
	if cond then passed += 1 else table.insert(errors, name .. (if detail then ": " .. detail else "")) end
end

local root = env.Instance.new("Folder", env.ReplicatedStorage)
local ctrl = M.buildProfileController(root)

-- Initially sparse export has zero overrides
local initProf = ctrl.exportSparse()
local initCount = 0
for _ in initProf.Overrides do initCount += 1 end
check("sparse_empty_at_defaults", initCount == 0 and initProf.SchemaVersion == 1, `cnt={initCount}`)

-- Apply preset
local preRep = ctrl.applyPreset("LeftHanded")
check("preset_applied", #preRep.Errors == 0 and ctrl.dash:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.P and IIAS.GetActivePreset() == "LeftHanded", "preset")

-- Unknown cross-place override preserved + permission guard enforced
local impRep = ctrl.importProfile({
	SchemaVersion = 1,
	Overrides = {
		["Gameplay/Locked"] = { Bindings = { Keyboard = { KeyCode = "Z" } }, Enabled = false },
		["Vehicle/Horn"] = { Bindings = { Keyboard = { KeyCode = "H" } }, UpdatedAt = 500 },
	},
})
check("permission_guard_blocks_locked", ctrl.locked:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.L and ctrl.locked:IsEnabled() == true and #impRep.Skipped >= 2, "locked")
check("unknown_preserved", table.find(impRep.Preserved, "Vehicle/Horn") ~= nil, "preserved")
local afterExp = ctrl.exportSparse()
check("unknown_reexported", afterExp.Overrides["Vehicle/Horn"] ~= nil and afterExp.Overrides["Vehicle/Horn"].Bindings.Keyboard.KeyCode == "H", "reexport")

-- JSON roundtrip & ValidateProfile
local okVal = ctrl.validate(afterExp)
check("validate_profile_ok", okVal == true, "validate")
local json = ctrl.exportJSON(false)
IIAS.ResetAll()
ctrl.importJSON(json)
check("json_roundtrip", ctrl.dash:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.P, "json")

-- Schema migration v0 -> v1
env.setWallTime(1700009999)
IIAS.ResetAll()
local migRep = ctrl.importProfile({
	SchemaVersion = 0,
	Overrides = {
		Dash = { Bindings = { Keyboard = { KeyCode = "K" } }, UpdatedAt = 1700010000 },
	},
} :: any)
check("schema_migrator_v0_to_v1", #migRep.Errors == 0 and ctrl.dash:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.K, "migrator")

-- Older timestamp skipped by MergeByTimestamp
local staleRep = ctrl.importProfile({
	SchemaVersion = 1,
	Overrides = {
		["Gameplay/Dash"] = { Bindings = { Keyboard = { KeyCode = "J" } }, UpdatedAt = 100 },
	},
})
check("merge_by_timestamp_skips_older", ctrl.dash:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.K and table.find(staleRep.Skipped, "Gameplay/Dash") ~= nil, "stale")

IIAS.DestroyAll(true)
print(`SCORE:{passed}/{total}`)
for _, e in errors do print(`FAIL:{e}`) end
""",
        required_patterns=[
            (r"\bIIAS\.RegisterPreset\s*\(", "Uses IIAS.RegisterPreset"),
            (r"\bIIAS\.RegisterMigrator\s*\(", "Uses IIAS.RegisterMigrator"),
            (r"\bAllowRebind\s*=\s*false", "Uses Metadata.AllowRebind guard"),
            (r"\bIIAS\.ExportOverrides\b", "Exposes IIAS.ExportOverrides"),
            (r"\bIIAS\.ImportOverrides\b", "Exposes IIAS.ImportOverrides"),
        ],
        forbidden_patterns=[
            (r"KeyCode\s*=\s*Enum\.KeyCode\.", "Does not store Enum.KeyCode inside serialized preset"),
        ],
    ),
    BenchmarkTask(
        task_id="T4",
        title="Settings Menu: Conflict Policies (Swap/Block), Interactive CaptureInput & Display/InputActionLabel",
        reference_file="references/serialization-and-rebind.md",
        uses_sa=False,
        spec_markdown="""\
### Task T4: Settings Menu Rebinding, Conflict Policies & Display Prompts

Write a `--!strict` Luau module (`local IIAS = require("./src")`) exporting `createSettingsController(rootFolder: Folder, promptLabel: InputActionLabel)`:
1. Sets root to `rootFolder`, creates `"Gameplay"` context with:
   - `"Dash"` (`Bindings = { Keyboard = "Q", Gamepad = "ButtonB" }`)
   - `"Interact"` (`Bindings = { Keyboard = "E", Gamepad = "ButtonX" }`)
   - `"QuickSave"` (`Bindings = { Keyboard = { KeyCode = "S", PrimaryModifier = "LeftControl" } }`)
2. Links `promptLabel` to `dash` via `dash:BindLabel(promptLabel)`.
3. Exposes:
   - `rebindSwap(action, slot, spec)`: calls `action:Rebind(slot, spec, { ConflictPolicy = "Swap", ConflictScope = "SameContext" })`.
   - `rebindBlock(action, slot, spec)`: calls `action:Rebind(slot, spec, { ConflictPolicy = "Block", ConflictScope = "SameContext" })`.
   - `captureAndRebind(action, slot)`: calls `IIAS.CaptureInput({ Device = "Keyboard", AllowModifiers = true })` and on `Completed` (when not cancelled) rebinds `action` with `ConflictPolicy = "Swap"`. Returns the `CaptureHandle`.
   - `getPrompt(action)`: returns `action:GetDisplayInfo()`.
   - Returns `{ dash, interact, quickSave, rebindSwap, rebindBlock, captureAndRebind, getPrompt }`.
""",
        luau_test_script="""\
local Shim = require("./shim")
local env = Shim.createEnv({ isServer = false })
local IIAS = env.loadModule("./src/init.luau")
local M = env.loadModule("./solution.luau")

local passed, total, errors = 0, 0, {}
local function check(name: string, cond: boolean, detail: string?)
	total += 1
	if cond then passed += 1 else table.insert(errors, name .. (if detail then ": " .. detail else "")) end
end

local root = env.Instance.new("Folder", env.ReplicatedStorage)
local label = env.Instance.new("InputActionLabel")
local s = M.createSettingsController(root, label)

check("bind_label", label.InputAction == s.dash.Instance, "bindLabel")
local qsInfo = s.getPrompt(s.quickSave)
check("display_modifier_text", qsInfo.Text == "LeftControl + S" and #qsInfo.Modifiers == 1, `text={qsInfo.Text}`)

-- Block policy rejects colliding key
local blk = s.rebindBlock(s.dash, "Keyboard", "E")
check("conflict_block", blk.Ok == false and blk.Reason == "ConflictBlocked" and #blk.Conflicts == 1, `ok={blk.Ok}`)

-- Swap policy exchanges keys cleanly
local swp = s.rebindSwap(s.dash, "Keyboard", "E")
check("conflict_swap", swp.Ok == true and s.dash:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.E and s.interact:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.Q, "swap")

-- Interactive CaptureInput with modifier combo (LeftShift + R)
local h1 = s.captureAndRebind(s.dash, "Keyboard")
check("capture_active", h1:IsActive() == true, "active")
env.simulateKeyBegan(env.Enum.KeyCode.LeftShift)
env.simulateKeyBegan(env.Enum.KeyCode.R)
check("capture_combo_applied", h1:IsActive() == false and s.dash:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.R and s.dash:GetBinding("Keyboard").PrimaryModifier == env.Enum.KeyCode.LeftShift, "combo")

-- Interactive CaptureInput tap-alone modifier (LeftAlt)
local h2 = s.captureAndRebind(s.interact, "Keyboard")
env.simulateKeyBegan(env.Enum.KeyCode.LeftAlt)
env.simulateKeyEnded(env.Enum.KeyCode.LeftAlt)
check("capture_tap_modifier_alone", s.interact:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.LeftAlt and s.interact:GetBinding("Keyboard").PrimaryModifier == env.Enum.KeyCode.None, "mod alone")

-- Escape cancels capture without modifying binding
local h3 = s.captureAndRebind(s.interact, "Keyboard")
env.simulateKeyBegan(env.Enum.KeyCode.Escape)
check("capture_cancel_escape", h3:IsActive() == false and s.interact:GetBinding("Keyboard").KeyCode == env.Enum.KeyCode.LeftAlt, "escape")

IIAS.DestroyAll(true)
print(`SCORE:{passed}/{total}`)
for _, e in errors do print(`FAIL:{e}`) end
""",
        required_patterns=[
            (r":BindLabel\s*\(", "Uses Action:BindLabel"),
            (r":GetDisplayInfo\s*\(", "Uses Action:GetDisplayInfo"),
            (r":Rebind\s*\(", "Uses Action:Rebind"),
            (r'ConflictPolicy\s*=\s*"Swap"', "Uses Swap conflict policy"),
            (r'ConflictPolicy\s*=\s*"Block"', "Uses Block conflict policy"),
            (r"\bIIAS\.CaptureInput\s*\(", "Uses IIAS.CaptureInput"),
        ],
        forbidden_patterns=[
            (r"\bUserInputService\.InputBegan:Connect\s*\(", "Does not hand-roll UIS.InputBegan capture"),
        ],
    ),
    BenchmarkTask(
        task_id="T5",
        title="Experimental Server Authority: SetupServer, BindLoop, Rollback Safety, ObserveClient, Forwarding & ClientRebind",
        reference_file="references/server-authority.md",
        uses_sa=True,
        spec_markdown="""\
### Task T5: Experimental Server Authority (`IIASServerAuthority`)

Write a `--!strict` Luau module (`local SA = require("./sa_src")`) exporting:
1. `DASH_SPEC: SA.SimActionConfig` (`Context = "Gameplay"`, `Action = "Dash"`, `Hold = true`, `Cooldown = 0.5`, `BufferTime = 0.25`)
2. `CHARGE_SPEC: SA.SimActionConfig` (`Context = "Gameplay"`, `Action = "ChargeJump"`, `HoldDuration = 0.30`)
3. `startSimulation(onDash: (player: Player) -> (), onChargeComplete: (player: Player) -> ()): { stopLoop: () -> (), stopForward: () -> () }`
   - Calls `SA.BindLoop({ DASH_SPEC, CHARGE_SPEC }, function(player, frames, _dt) ... end)` invoking `onDash(player)` when `frames.Dash and frames.Dash.JustActivated` and `onChargeComplete(player)` when `frames.ChargeJump and frames.ChargeJump.JustActivated`.
   - Calls `SA.BindInputForwarding({ { Context = "Gameplay", Action = "AimAxis", AttributeName = "SA_AimAxis" } }, getHrp)` copying `AimAxis` to `HumanoidRootPart`.
   - Never uses `os.clock()`, `task.delay()`, `SetPredictionMode()`, or VFX inside `BindLoop`.
4. `observeDash(onActive: (boolean) -> (), onCooldown: (boolean, number) -> ()): () -> ()`
   - Calls `SA.ObserveClient(DASH_SPEC, { OnActiveChanged = ..., OnCooldownChanged = ... })`.
""",
        luau_test_script="""\
local Shim = require("./shim")
local env = Shim.createEnv({ isServer = true })
local SA = env.loadModule("./sa_src/init.luau")
local M = env.loadModule("./solution.luau")

local passed, total, errors = 0, 0, {}
local function check(name: string, cond: boolean, detail: string?)
	total += 1
	if cond then passed += 1 else table.insert(errors, name .. (if detail then ": " .. detail else "")) end
end

local okEnv, issues = SA.ValidateEnvironment()
check("validate_env", okEnv == true and #issues == 0, "env")

-- Build template under ReplicatedStorage.Inputs
local tpl = env.Instance.new("Folder", env.ReplicatedStorage)
tpl.Name = "Inputs"
local gp = env.Instance.new("InputContext", tpl)
gp.Name = "Gameplay"
local dashAct = env.Instance.new("InputAction", gp)
dashAct.Name = "Dash"
local dashKb = env.Instance.new("InputBinding", dashAct)
dashKb.Name = "Keyboard"
dashKb.KeyCode = env.Enum.KeyCode.Q
local chgAct = env.Instance.new("InputAction", gp)
chgAct.Name = "ChargeJump"
local aimAct = env.Instance.new("InputAction", gp)
aimAct.Name = "AimAxis"
aimAct.Type = env.Enum.InputActionType.Direction1D

local stopServer = SA.SetupServer({ Template = tpl })
local p1 = env.addPlayer("Alice", 4242, true)

local pDash = SA.GetPlayerAction(p1, "Gameplay", "Dash")
local pChg = SA.GetPlayerAction(p1, "Gameplay", "ChargeJump")
local pAim = SA.GetPlayerAction(p1, "Gameplay", "AimAxis")
local dashCarrier = SA.StateStore.GetCarrier(p1, "Gameplay", "Dash")
check("setup_server_clones_and_carriers", pDash ~= nil and pChg ~= nil and pAim ~= nil and dashCarrier ~= nil and dashCarrier:IsDescendantOf(env.workspace), "carriers")

-- Attach scriptable bindings for headless input injection
local function addScriptable(act: any)
	local sb = env.Instance.new("InputBinding", act)
	sb.Name = "__Scriptable"
	sb.Type = env.Enum.InputBindingType.Scriptable
	return sb
end
local sbDash = addScriptable(pDash)
local sbChg = addScriptable(pChg)
local sbAim = addScriptable(pAim)

local dashes, charges = 0, 0
local handles = M.startSimulation(function() dashes += 1 end, function() charges += 1 end)

sbDash:Fire(true)
sbAim:Fire(0.75)
env.step(0.1)
check("bind_loop_and_forwarding", dashes == 1 and p1.Character:FindFirstChild("HumanoidRootPart"):GetAttribute("SA_AimAxis") == 0.75, `d={dashes}`)

-- Rollback determinism check on ChargeJump carrier
local chgCarrier = SA.StateStore.GetCarrier(p1, "Gameplay", "ChargeJump")
local snap0 = SA.StateStore.Snapshot(chgCarrier)
sbChg:Fire(true)
SA.SimAction.Step(pChg, M.CHARGE_SPEC, 0.10, chgCarrier, 10.0)
local snap1 = SA.StateStore.Snapshot(chgCarrier)
SA.SimAction.Step(pChg, M.CHARGE_SPEC, 0.10, chgCarrier, 10.1)
local authDone = SA.SimAction.Step(pChg, M.CHARGE_SPEC, 0.10, chgCarrier, 10.2)
local authState = SA.StateStore.Snapshot(chgCarrier)
-- Mispredict then rollback to snap1 and replay
SA.StateStore.Restore(chgCarrier, snap1)
sbChg:Fire(false)
SA.SimAction.Step(pChg, M.CHARGE_SPEC, 0.10, chgCarrier, 10.1)
SA.StateStore.Restore(chgCarrier, snap1)
sbChg:Fire(true)
SA.SimAction.Step(pChg, M.CHARGE_SPEC, 0.10, chgCarrier, 10.1)
local resimDone = SA.SimAction.Step(pChg, M.CHARGE_SPEC, 0.10, chgCarrier, 10.2)
local resimState = SA.StateStore.Snapshot(chgCarrier)
check("rollback_bit_identical", authDone.JustActivated == true and resimDone.JustActivated == true and authState.Active == resimState.Active and authState.HoldCommitted == resimState.HoldCommitted and snap0.Active == false, "rollback")

-- Switch to client mode to test ObserveClient + PredictionStatus + ClientRebind
env.setIsServer(false)
local activeEvents, cdEvents = 0, 0
local stopObs = M.observeDash(function() activeEvents += 1 end, function() cdEvents += 1 end)
env.step(0.05)
check("client_predicted_and_observed", env.RunService:GetPredictionStatus(dashCarrier) == env.Enum.PredictionStatus.Predicted and activeEvents >= 1 and cdEvents >= 1, "observed")

SA.ClientRebind.SnapshotDefaults()
local rebound = SA.ClientRebind.RebindSlot("Gameplay", "Dash", "Keyboard", "LeftAlt")
local prof = SA.ClientRebind.ExportOverrides()
check("client_rebind_sparse", rebound == true and prof.Overrides["Gameplay/Dash"] ~= nil and prof.Overrides["Gameplay/Dash"].Bindings.Keyboard.KeyCode == "LeftAlt", "rebind")

stopObs()
handles.stopLoop()
handles.stopForward()
stopServer()
print(`SCORE:{passed}/{total}`)
for _, e in errors do print(`FAIL:{e}`) end
""",
        required_patterns=[
            (r"\bSA\.BindLoop\s*\(", "Uses SA.BindLoop"),
            (r"\bSA\.BindInputForwarding\s*\(", "Uses SA.BindInputForwarding"),
            (r"\bSA\.ObserveClient\s*\(", "Uses SA.ObserveClient"),
        ],
        forbidden_patterns=[
            (r"\bos\.clock\s*\(", "Does not use os.clock inside simulation"),
            (r"\btask\.delay\s*\(", "Does not use task.delay inside simulation"),
            (r"\bRunService:SetPredictionMode\s*\(", "Does not call SetPredictionMode inside simulation"),
        ],
    ),
    BenchmarkTask(
        task_id="T6",
        title="Legacy IIAS v1.2.5 / CAS-UIS -> IIAS v2.0.0 Migration & Trap Repair",
        reference_file="references/migration.md",
        uses_sa=False,
        spec_markdown="""\
### Task T6: Legacy IIAS v1.2.5 & CAS/UIS -> IIAS v2.0.0 Migration

Rewrite this broken legacy v1.2.5/CAS snippet into clean `--!strict` IIAS v2.0.0 code exporting `createMigratedControls(rootFolder: Folder)`:
- Replace `IIAS.new`, `IIAS.newContext`, `IIAS.addContext`, `:AddBind`, `:SetInputBufferEnabled`, `:SetInputBufferTime`, `Priority = 2500`, `Enum.InputActionType.Boolean`, `Enum.KeyCode.MouseButton1`, `Direction1D` `Left`/`Right`, and 2-arg `Activated(active, pressed)`.
- Create `"Gameplay"` (`Priority = 1000`, `Sink = false`) with:
  - `"Fire"` (`Bool`, `Bindings = { Mouse = Enum.KeyCode.MouseLeftButton, Gamepad = "ButtonR2" }`, `Cooldown = 0.15`, `BufferTime = 0.1`)
  - `"Throttle"` (`Direction1D`, `Bindings = { Keyboard = { Up = "W", Down = "S" } }`)
- Track `fireCount` (incremented on `fire.Activated`) and `releaseCount` (incremented on `fire.Ended`).
- Return `{ gameplay, fire, throttle, getCounts = function() return fireCount, releaseCount end }`.
""",
        luau_test_script="""\
local Shim = require("./shim")
local env = Shim.createEnv({ isServer = false })
local IIAS = env.loadModule("./src/init.luau")
local M = env.loadModule("./solution.luau")

local passed, total, errors = 0, 0, {}
local function check(name: string, cond: boolean, detail: string?)
	total += 1
	if cond then passed += 1 else table.insert(errors, name .. (if detail then ": " .. detail else "")) end
end

local root = env.Instance.new("Folder", env.ReplicatedStorage)
local res = M.createMigratedControls(root)

check("priority_clean", res.gameplay:GetPriority() == 1000, `p={res.gameplay:GetPriority()}`)
check("mouse_left_button", res.fire:GetBinding("Mouse") ~= nil and res.fire:GetBinding("Mouse").KeyCode == env.Enum.KeyCode.MouseLeftButton, "mouse")
check("throttle_dir1d_up_down", res.throttle.Type == env.Enum.InputActionType.Direction1D and res.throttle:GetBinding("Keyboard").Up == env.Enum.KeyCode.W and res.throttle:GetBinding("Keyboard").Down == env.Enum.KeyCode.S, "throttle")

res.fire:Fire(true)
res.fire:Fire(false)
local f, r = res.getCounts()
check("activated_and_ended_split", f == 1 and r == 1, `f={f}, r={r}`)

IIAS.DestroyAll(true)
print(`SCORE:{passed}/{total}`)
for _, e in errors do print(`FAIL:{e}`) end
""",
        required_patterns=[
            (r"\bIIAS\.CreateContext\s*\(", "Uses IIAS.CreateContext"),
            (r"\bEnum\.KeyCode\.MouseLeftButton\b", "Uses Enum.KeyCode.MouseLeftButton"),
            (r"\bEnum\.InputActionType\.Bool\b", "Uses Enum.InputActionType.Bool"),
            (r"\bEnum\.InputActionType\.Direction1D\b", "Uses Enum.InputActionType.Direction1D"),
            (r"\.Ended:Connect\s*\(", "Uses separate Action.Ended signal"),
        ],
        forbidden_patterns=[
            (r"\bIIAS\.new\s*\(", "No removed v1 IIAS.new"),
            (r"\bEnum\.KeyCode\.MouseButton1\b", "No invalid MouseButton1 KeyCode"),
            (r"\bEnum\.InputActionType\.Boolean\b", "No invalid InputActionType.Boolean"),
            (r"\bPriority\s*=\s*2500\b", "No legacy CAS priority 2500"),
            (r":AddBind\s*\(", "No removed v1 :AddBind"),
        ],
    ),
]

TASK_BY_ID: dict[str, BenchmarkTask] = {t.task_id: t for t in TASKS}
