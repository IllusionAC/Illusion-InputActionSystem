#!/usr/bin/env python3
"""Deterministic grader for IIAS 2.0.0 benchmark tasks (Lune runtime + --!strict luau-lsp + idioms + audit)."""

from __future__ import annotations

import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Any

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))

import audit_iias  # noqa: E402
from tasks import IIAS_REPO, TASK_BY_ID, TASKS, BenchmarkTask  # noqa: E402

SHIM_PATH = Path(__file__).resolve().parent / "shim.luau"


def _find_rokit_binary(org_tool: str, exe_stem: str) -> Path | None:
    on_path = shutil.which(exe_stem)
    if on_path:
        # Verify the PATH shim is not a Rokit shim failing outside a manifest
        probe = subprocess.run([on_path, "--version"], capture_output=True, text=True, check=False)
        if probe.returncode == 0:
            return Path(on_path)
    storage = Path.home() / ".rokit" / "tool-storage" / org_tool
    if storage.is_dir():
        candidates = sorted(storage.glob(f"*/{exe_stem}*"), reverse=True)
        for cand in candidates:
            if cand.is_file() and cand.suffix.lower() in ("", ".exe"):
                return cand
    return None


def find_lune() -> Path | None:
    env_bin = os.environ.get("LUNE_BIN")
    if env_bin and Path(env_bin).is_file():
        return Path(env_bin)
    return _find_rokit_binary("lune-org/lune", "lune")


def find_luau_lsp() -> Path | None:
    env_bin = os.environ.get("LUAU_LSP_BIN")
    if env_bin and Path(env_bin).is_file():
        return Path(env_bin)
    return _find_rokit_binary("johnnymorganz/luau-lsp", "luau-lsp")


def find_global_types() -> Path | None:
    env_path = os.environ.get("ROBLOX_GLOBAL_TYPES")
    if env_path:
        p = Path(env_path).expanduser()
        if p.is_file():
            return p
    appdata = os.environ.get("APPDATA")
    candidates: list[Path] = []
    if appdata:
        for editor in ("Code", "Antigravity IDE", "Cursor"):
            base = Path(appdata) / editor / "User" / "globalStorage" / "johnnymorganz.luau-lsp"
            if base.is_dir():
                candidates.extend(base.glob("globalTypes*.d.luau"))
    for base in (
        Path.home() / ".config" / "Code" / "User" / "globalStorage" / "johnnymorganz.luau-lsp",
        Path.home() / "Library" / "Application Support" / "Code" / "User" / "globalStorage" / "johnnymorganz.luau-lsp",
    ):
        if base.is_dir():
            candidates.extend(base.glob("globalTypes*.d.luau"))
    # Prefer the newest definition file that includes modern IAS types (InputActionLabel)
    modern: list[Path] = []
    for cand in candidates:
        if not cand.is_file():
            continue
        try:
            if "InputActionLabel" in cand.read_text(encoding="utf-8", errors="ignore"):
                modern.append(cand)
        except OSError:
            continue
    if modern:
        modern.sort(key=lambda p: p.stat().st_mtime, reverse=True)
        return modern[0]
    existing = [c for c in candidates if c.is_file()]
    if existing:
        existing.sort(key=lambda p: p.stat().st_mtime, reverse=True)
        return existing[0]
    return None


LUNE_BIN = find_lune()
LUAU_LSP_BIN = find_luau_lsp()
GLOBAL_TYPES = find_global_types()


def extract_luau_code(text: str) -> str:
    blocks = re.findall(r"```(?:luau|lua)?\s*\n([\s\S]*?)```", text)
    if blocks:
        return max(blocks, key=len).strip() + "\n"
    return text.strip() + "\n"


def normalize_requires(code: str, uses_sa: bool) -> str:
    if uses_sa:
        code = re.sub(
            r'require\(\s*(?:ReplicatedStorage\.IIASServerAuthority|["\'](?:\.\./experimental/server-authority/src|@sa|IIASServerAuthority)["\'])\s*\)',
            'require("./sa_src")',
            code,
        )
    else:
        code = re.sub(
            r'require\(\s*(?:ReplicatedStorage\.(?:IIAS|IllusionIAS)|["\'](?:\.\./src|@iias|IIAS)["\'])\s*\)',
            'require("./src")',
            code,
        )
    return code


def strip_comments(code: str) -> str:
    code = re.sub(r"--\[\[[\s\S]*?\]\]", "", code)
    code = re.sub(r"--[^\n]*", "", code)
    return code


def parse_transcript_metrics(transcript_path: Path | None) -> dict[str, Any]:
    if transcript_path is None or not transcript_path.is_file():
        return {"steps": 0, "tool_calls": 0, "src_reads": 0, "skill_reads": 0, "wall_seconds": 0.0}
    steps = tool_calls = src_reads = skill_reads = 0
    timestamps: list[datetime] = []
    for line in transcript_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        obj = json.loads(line)
        steps += 1
        created = obj.get("created_at")
        if created:
            try:
                timestamps.append(datetime.fromisoformat(created.replace("Z", "+00:00")))
            except ValueError:
                pass
        for tc in obj.get("tool_calls") or []:
            tool_calls += 1
            blob = json.dumps(tc.get("arguments") or tc.get("args") or {})
            if "/src/" in blob or "\\src\\" in blob:
                src_reads += 1
            if "skills/iias" in blob or "skills\\iias" in blob:
                skill_reads += 1
    wall = round((max(timestamps) - min(timestamps)).total_seconds(), 2) if len(timestamps) >= 2 else 0.0
    return {"steps": steps, "tool_calls": tool_calls, "src_reads": src_reads, "skill_reads": skill_reads, "wall_seconds": wall}


def grade_task(
    task: BenchmarkTask,
    raw_submission: str,
    transcript_path: Path | None = None,
) -> dict[str, Any]:
    if IIAS_REPO is None or not (IIAS_REPO / "src" / "init.luau").is_file():
        raise RuntimeError("Set IIAS_REPO to an IIAS 2.0 checkout before running grade.py")
    if LUNE_BIN is None:
        raise RuntimeError("lune binary not found (install Lune or set LUNE_BIN)")

    code = normalize_requires(extract_luau_code(raw_submission), task.uses_sa)
    uncommented = strip_comments(code)

    with tempfile.TemporaryDirectory(prefix=f"iias_grade_{task.task_id}_") as tmp_str:
        tmp_dir = Path(tmp_str)
        shutil.copytree(IIAS_REPO / "src", tmp_dir / "src")
        shutil.copytree(IIAS_REPO / "experimental" / "server-authority" / "src", tmp_dir / "sa_src")
        shutil.copy(SHIM_PATH, tmp_dir / "shim.luau")

        sol_path = tmp_dir / "solution.luau"
        sol_path.write_text(code, encoding="utf-8")

        runner_path = tmp_dir / "runner.luau"
        runner_path.write_text(task.luau_test_script, encoding="utf-8")

        # 1. Runtime functional test via headless Lune + IAS/SA shim (60 pts)
        run_proc = subprocess.run(
            [str(LUNE_BIN), "run", "runner.luau"],
            cwd=tmp_dir,
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        runtime_passed = 0
        runtime_total = 1
        runtime_failures: list[str] = []
        score_match = re.search(r"SCORE:(\d+)/(\d+)", run_proc.stdout)
        if score_match:
            runtime_passed = int(score_match.group(1))
            runtime_total = int(score_match.group(2))
        for fail_line in re.findall(r"^FAIL:(.*)$", run_proc.stdout, flags=re.MULTILINE):
            runtime_failures.append(fail_line)
        if run_proc.returncode != 0:
            err_msg = (run_proc.stderr or run_proc.stdout).strip()
            runtime_failures.append(f"Runtime crash (rc={run_proc.returncode}): {err_msg}")

        runtime_points = round(60.0 * (runtime_passed / max(runtime_total, 1)), 2)

        # 2. --!strict Type-Check via luau-lsp analyze (20 pts)
        has_strict_header = bool(re.match(r"^\s*--!strict\b", code))
        lsp_lines: list[str] = []
        if not has_strict_header:
            lsp_lines.append("Missing --!strict directive at top of file")

        if LUAU_LSP_BIN is not None and GLOBAL_TYPES is not None and GLOBAL_TYPES.is_file():
            settings_path = tmp_dir / "settings.json"
            settings_path.write_text('{"luau-lsp.fflags.enableNewSolver": true}', encoding="utf-8")
            lsp_proc = subprocess.run(
                [
                    str(LUAU_LSP_BIN),
                    "analyze",
                    f"--settings={settings_path}",
                    f"--defs={GLOBAL_TYPES}",
                    "solution.luau",
                ],
                cwd=tmp_dir,
                capture_output=True,
                text=True,
                timeout=15,
                check=False,
            )
            for line in (lsp_proc.stdout + "\n" + lsp_proc.stderr).splitlines():
                stripped = line.strip()
                if stripped and not stripped.startswith("[INFO]"):
                    lsp_lines.append(stripped)

        type_error_count = len(lsp_lines)
        type_points = 20.0 if type_error_count == 0 else (10.0 if type_error_count == 1 else 0.0)

        # 3. 2.0 Idiom, Anti-Pattern & Static Audit checks (20 pts)
        audit_findings = audit_iias.audit_source(code, "solution.luau")
        idiom_checks_total = len(task.required_patterns) + len(task.forbidden_patterns) + 1
        idiom_checks_passed = 0
        idiom_failures: list[str] = []

        for pattern, desc in task.required_patterns:
            if re.search(pattern, uncommented):
                idiom_checks_passed += 1
            else:
                idiom_failures.append(f"Missing required pattern: {desc}")

        for pattern, desc in task.forbidden_patterns:
            if not re.search(pattern, uncommented):
                idiom_checks_passed += 1
            else:
                idiom_failures.append(f"Forbidden pattern present: {desc}")

        if not audit_findings:
            idiom_checks_passed += 1
        else:
            for f in audit_findings:
                idiom_failures.append(f"Audit {f.code} (L{f.line}): {f.message}")

        idiom_points = round(20.0 * (idiom_checks_passed / max(idiom_checks_total, 1)), 2)
        total_points = round(runtime_points + type_points + idiom_points, 2)

    return {
        "task_id": task.task_id,
        "title": task.title,
        "total_points": total_points,
        "runtime_points": runtime_points,
        "runtime_passed": runtime_passed,
        "runtime_total": runtime_total,
        "runtime_failures": runtime_failures,
        "type_points": type_points,
        "type_error_count": type_error_count,
        "type_errors": lsp_lines,
        "idiom_points": idiom_points,
        "idiom_passed": idiom_checks_passed,
        "idiom_total": idiom_checks_total,
        "idiom_failures": idiom_failures,
        "telemetry": parse_transcript_metrics(transcript_path),
    }


GOLD_SOLUTIONS: dict[str, str] = {
    "T1": """\
--!strict
local IIAS = require("./src")

local function setupControls(rootFolder: Folder, touchBtn: GuiButton)
	IIAS.Adopt(rootFolder)

	local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000, Sink = false })
	local menu = IIAS.CreateContext("Menu", { Priority = 1200, Sink = true, Enabled = false })
	local alwaysOn = IIAS.CreateContext("AlwaysOn", { Priority = 1500, Sink = false })

	local move = gameplay:Action("Move", {
		Type = Enum.InputActionType.Direction2D,
		Bindings = {
			Keyboard = { Up = "W", Down = "S", Left = "A", Right = "D", ClampMagnitudeToOne = true },
			Gamepad = { KeyCode = "Thumbstick1", ResponseCurve = 2.0 },
		},
	})

	local zoom = gameplay:Action("Zoom", {
		Type = Enum.InputActionType.Direction1D,
		Bindings = {
			Keyboard = { Up = "I", Down = "O" },
			Mouse = "MouseWheel",
		},
	})

	local jump = gameplay:Action("Jump", {
		Type = Enum.InputActionType.Bool,
		Bindings = {
			Keyboard = "Space",
			Gamepad = "ButtonA",
		},
	})
	jump:BindUIButton(touchBtn)

	local optional = gameplay:Action("Optional", {
		Type = Enum.InputActionType.Bool,
		Bindings = { Keyboard = "G" },
	})
	optional:SetEnabled(false)

	IIAS.PushContext("Gameplay")

	return {
		gameplay = gameplay,
		menu = menu,
		alwaysOn = alwaysOn,
		move = move,
		zoom = zoom,
		jump = jump,
		optional = optional,
		openMenu = function()
			IIAS.PushContext("Menu")
		end,
		closeMenu = function()
			IIAS.PopContext()
		end,
	}
end

return {
	setupControls = setupControls,
}
""",
    "T2": """\
--!strict
local IIAS = require("./src")

local function createMechanicsDemo(rootFolder: Folder)
	IIAS.SetRoot(rootFolder)
	local ctx = IIAS.CreateContext("Combat", { Priority = 1000, Sink = false })

	local inventory = ctx:Action("Inventory", {
		Type = Enum.InputActionType.Bool,
		Hold = false,
		Bindings = { Keyboard = "Tab" },
	})
	local dash = ctx:Action("Dash", {
		Type = Enum.InputActionType.Bool,
		Hold = true,
		Cooldown = 0.2,
		BufferTime = 0.3,
		Bindings = { Keyboard = "Q" },
	})
	local revive = ctx:Action("Revive", {
		Type = Enum.InputActionType.Bool,
		HoldDuration = 0.25,
		Bindings = { Keyboard = "E" },
	})
	local boost = ctx:Action("DoubleTapBoost", {
		Type = Enum.InputActionType.Bool,
		TapCount = 2,
		TapWindow = 0.35,
		Bindings = { Keyboard = "F" },
	})

	local counts = {
		invOn = 0,
		invOff = 0,
		dashActivated = 0,
		dashEnded = 0,
		chargeCompleted = 0,
		chargeCanceled = 0,
		boostActivated = 0,
	}

	inventory.Activated:Connect(function()
		counts.invOn += 1
	end)
	inventory.Ended:Connect(function()
		counts.invOff += 1
	end)
	dash.Activated:Connect(function()
		counts.dashActivated += 1
	end)
	dash.Ended:Connect(function()
		counts.dashEnded += 1
	end)
	revive.HoldCompleted:Connect(function()
		counts.chargeCompleted += 1
	end)
	revive.HoldCanceled:Connect(function()
		counts.chargeCanceled += 1
	end)
	boost.Activated:Connect(function()
		counts.boostActivated += 1
	end)

	return {
		ctx = ctx,
		inventory = inventory,
		dash = dash,
		revive = revive,
		boost = boost,
		counts = counts,
		closeInventoryFromUI = function()
			inventory:SetActive(false)
		end,
	}
end

return {
	createMechanicsDemo = createMechanicsDemo,
}
""",
    "T3": """\
--!strict
local IIAS = require("./src")

local function buildProfileController(rootFolder: Folder)
	IIAS.SetRoot(rootFolder)
	local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000 })

	local dash = gameplay:Action("Dash", {
		Type = Enum.InputActionType.Bool,
		Bindings = { Keyboard = "Q", Gamepad = "ButtonB" },
		Metadata = { AllowRebind = true, AllowHoldToggleSwitch = true },
	})
	local locked = gameplay:Action("Locked", {
		Type = Enum.InputActionType.Bool,
		Bindings = { Keyboard = "L" },
		Metadata = { AllowRebind = false, AllowDisable = false },
	})

	IIAS.RegisterPreset("LeftHanded", {
		["Gameplay/Dash"] = {
			Bindings = { Keyboard = { KeyCode = "P" } },
		},
	})

	IIAS.RegisterMigrator(0, function(profile: { [string]: any }): { [string]: any }
		local overrides = profile.Overrides
		if type(overrides) == "table" and overrides.Dash ~= nil and overrides["Gameplay/Dash"] == nil then
			overrides["Gameplay/Dash"] = overrides.Dash
			overrides.Dash = nil
		end
		return profile
	end)

	return {
		dash = dash,
		locked = locked,
		exportSparse = IIAS.ExportOverrides,
		exportJSON = IIAS.ExportJSON,
		importProfile = IIAS.ImportOverrides,
		importJSON = IIAS.ImportJSON,
		applyPreset = IIAS.ApplyPreset,
		validate = IIAS.Serializer.ValidateProfile,
	}
end

return {
	buildProfileController = buildProfileController,
}
""",
    "T4": """\
--!strict
local IIAS = require("./src")

local function createSettingsController(rootFolder: Folder, promptLabel: InputActionLabel)
	IIAS.SetRoot(rootFolder)
	local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000 })

	local dash = gameplay:Action("Dash", {
		Bindings = { Keyboard = "Q", Gamepad = "ButtonB" },
	})
	local interact = gameplay:Action("Interact", {
		Bindings = { Keyboard = "E", Gamepad = "ButtonX" },
	})
	local quickSave = gameplay:Action("QuickSave", {
		Bindings = { Keyboard = { KeyCode = "S", PrimaryModifier = "LeftControl" } },
	})

	dash:BindLabel(promptLabel)

	type ActionHandle = typeof(dash)

	local function rebindSwap(action: ActionHandle, slot: IIAS.BindingSlot, spec: IIAS.BindingSpec): IIAS.RebindResult
		return action:Rebind(slot, spec, {
			ConflictPolicy = "Swap",
			ConflictScope = "SameContext",
		})
	end

	local function rebindBlock(action: ActionHandle, slot: IIAS.BindingSlot, spec: IIAS.BindingSpec): IIAS.RebindResult
		return action:Rebind(slot, spec, {
			ConflictPolicy = "Block",
			ConflictScope = "SameContext",
		})
	end

	local function captureAndRebind(action: ActionHandle, slot: IIAS.BindingSlot): IIAS.CaptureHandle
		local handle = IIAS.CaptureInput({
			Device = "Keyboard",
			AllowModifiers = true,
		})
		handle.Completed:Once(function(result: IIAS.CaptureResult)
			if not result.Cancelled and result.KeyCode then
				action:Rebind(slot, {
					KeyCode = result.KeyCode,
					PrimaryModifier = result.PrimaryModifier,
					SecondaryModifier = result.SecondaryModifier,
				}, {
					ConflictPolicy = "Swap",
					ConflictScope = "SameContext",
				})
			end
		end)
		return handle
	end

	local function getPrompt(action: ActionHandle): IIAS.DisplayInfo
		return action:GetDisplayInfo()
	end

	return {
		dash = dash,
		interact = interact,
		quickSave = quickSave,
		rebindSwap = rebindSwap,
		rebindBlock = rebindBlock,
		captureAndRebind = captureAndRebind,
		getPrompt = getPrompt,
	}
end

return {
	createSettingsController = createSettingsController,
}
""",
    "T5": """\
--!strict
local SA = require("./sa_src")

local DASH_SPEC: SA.SimActionConfig = {
	Context = "Gameplay",
	Action = "Dash",
	Hold = true,
	Cooldown = 0.5,
	BufferTime = 0.25,
}

local CHARGE_SPEC: SA.SimActionConfig = {
	Context = "Gameplay",
	Action = "ChargeJump",
	HoldDuration = 0.30,
}

local function getHrp(player: Player): Instance?
	local char = player.Character
	return if char then char:FindFirstChild("HumanoidRootPart") else nil
end

local function startSimulation(onDash: (player: Player) -> (), onChargeComplete: (player: Player) -> ())
	local loopConn = SA.BindLoop({ DASH_SPEC, CHARGE_SPEC }, function(player: Player, frames: { [string]: SA.SimActionFrame<any> }, _dt: number)
		local dashFrame = frames.Dash
		if dashFrame and dashFrame.JustActivated then
			onDash(player)
		end
		local chargeFrame = frames.ChargeJump
		if chargeFrame and chargeFrame.JustActivated then
			onChargeComplete(player)
		end
	end)

	local fwdConn = SA.BindInputForwarding({
		{ Context = "Gameplay", Action = "AimAxis", AttributeName = "SA_AimAxis" },
	}, getHrp)

	return {
		stopLoop = function()
			loopConn:Disconnect()
		end,
		stopForward = function()
			fwdConn:Disconnect()
		end,
	}
end

local function observeDash(onActive: (boolean) -> (), onCooldown: (boolean, number) -> ()): () -> ()
	return SA.ObserveClient(DASH_SPEC, {
		OnActiveChanged = function(active: boolean)
			onActive(active)
		end,
		OnCooldownChanged = function(onCd: boolean, rem: number)
			onCooldown(onCd, rem)
		end,
	})
end

return {
	DASH_SPEC = DASH_SPEC,
	CHARGE_SPEC = CHARGE_SPEC,
	startSimulation = startSimulation,
	observeDash = observeDash,
}
""",
    "T6": """\
--!strict
local IIAS = require("./src")

local function createMigratedControls(rootFolder: Folder)
	IIAS.SetRoot(rootFolder)
	local gameplay = IIAS.CreateContext("Gameplay", { Priority = 1000, Sink = false })

	local fire = gameplay:Action("Fire", {
		Type = Enum.InputActionType.Bool,
		Cooldown = 0.15,
		BufferTime = 0.1,
		Bindings = {
			Mouse = Enum.KeyCode.MouseLeftButton,
			Gamepad = "ButtonR2",
		},
	})

	local throttle = gameplay:Action("Throttle", {
		Type = Enum.InputActionType.Direction1D,
		Bindings = {
			Keyboard = { Up = "W", Down = "S" },
		},
	})

	local fireCount = 0
	local releaseCount = 0

	fire.Activated:Connect(function()
		fireCount += 1
	end)
	fire.Ended:Connect(function()
		releaseCount += 1
	end)

	return {
		gameplay = gameplay,
		fire = fire,
		throttle = throttle,
		getCounts = function(): (number, number)
			return fireCount, releaseCount
		end,
	}
end

return {
	createMigratedControls = createMigratedControls,
}
""",
}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Grade IIAS 2.0.0 benchmark submissions.")
    parser.add_argument("--gold", action="store_true", help="Grade all built-in gold solutions")
    parser.add_argument("--task", help="Task ID (T1..T6)")
    parser.add_argument("--submission", help="Path to a Luau/markdown submission file")
    parser.add_argument("--transcript", help="Optional JSONL transcript path for telemetry")
    parser.add_argument("--json", action="store_true", help="Output JSON report")
    args = parser.parse_args(argv)

    results: list[dict[str, Any]] = []
    if args.gold:
        targets = [TASK_BY_ID[args.task]] if args.task else TASKS
        for task in targets:
            results.append(grade_task(task, GOLD_SOLUTIONS[task.task_id]))
    else:
        if not args.task or not args.submission:
            parser.error("Pass --gold, or provide both --task and --submission.")
        task = TASK_BY_ID[args.task]
        raw = Path(args.submission).read_text(encoding="utf-8")
        tr = Path(args.transcript) if args.transcript else None
        results.append(grade_task(task, raw, tr))

    if args.json:
        print(json.dumps(results, indent=2))
    else:
        for r in results:
            print(
                f"{r['task_id']} ({r['title']}): {r['total_points']}/100 "
                f"[runtime={r['runtime_points']}/60 ({r['runtime_passed']}/{r['runtime_total']}), "
                f"types={r['type_points']}/20, idioms={r['idiom_points']}/20]"
            )
            for fail in r["runtime_failures"]:
                print(f"  RUNTIME FAIL: {fail}")
            for err in r["type_errors"]:
                print(f"  TYPE ERROR: {err}")
            for fail in r["idiom_failures"]:
                print(f"  IDIOM FAIL: {fail}")

    return 0 if all(r["total_points"] >= 100.0 for r in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
