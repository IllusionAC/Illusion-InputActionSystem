#!/usr/bin/env python3
"""Offline integrity, portability, 100% API/type/field coverage, audit CLI, and Lune/luau-lsp verification suite for iias 2.0.0."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True

SKILL_ROOT = Path(__file__).resolve().parent.parent
if str(SKILL_ROOT) not in sys.path:
    sys.path.insert(0, str(SKILL_ROOT))
if str(SKILL_ROOT / "scripts") not in sys.path:
    sys.path.insert(0, str(SKILL_ROOT / "scripts"))
if str(SKILL_ROOT / "tests" / "benchmark") not in sys.path:
    sys.path.insert(0, str(SKILL_ROOT / "tests" / "benchmark"))

import audit_iias  # noqa: E402
import grade  # noqa: E402
from tasks import IIAS_REPO, TASKS  # noqa: E402

EXPECTED_REFS = {
    "ias-native-fundamentals.md",
    "contexts-and-actions.md",
    "mechanics-and-display.md",
    "serialization-and-rebind.md",
    "server-authority.md",
    "testing-and-traps.md",
    "migration.md",
}


def strip_fenced_code(md: str) -> str:
    return re.sub(r"```[\s\S]*?```", "", md)


def parse_exported_table_fields(luau_src: str, type_name: str) -> set[str]:
    inline = re.search(rf"export type {re.escape(type_name)}\s*=\s*\{{([^\n}}]+)\}}", luau_src)
    if inline:
        body = inline.group(1)
    else:
        match = re.search(
            rf"export type {re.escape(type_name)}(?:<[^>]+>)?\s*=\s*\{{([\s\S]*?)^\}}",
            luau_src,
            flags=re.MULTILINE,
        )
        if not match:
            raise AssertionError(f"Could not find export type {type_name}")
        body = match.group(1)
    body = re.sub(r"--\[\[[\s\S]*?\]\]", "", body)
    body = re.sub(r"--[^\n]*", "", body)
    return set(re.findall(r"^\s*(\w+)\s*:", body, flags=re.MULTILINE))


def parse_public_functions(luau_src: str, module_name: str) -> set[str]:
    names = set(re.findall(rf"^function\s+{re.escape(module_name)}\.([A-Za-z]\w*)\s*[<(]", luau_src, flags=re.MULTILINE))
    return {n for n in names if not n.startswith("_")}


class IIASSkillIntegrityTests(unittest.TestCase):
    def test_expected_files_exist(self) -> None:
        self.assertTrue((SKILL_ROOT / "SKILL.md").is_file())
        self.assertTrue((SKILL_ROOT / "metadata.json").is_file())
        self.assertTrue((SKILL_ROOT / "agents" / "openai.yaml").is_file())
        self.assertTrue((SKILL_ROOT / "README.md").is_file())
        self.assertTrue((SKILL_ROOT / "LICENSE").is_file())
        self.assertTrue((SKILL_ROOT / "scripts" / "audit_iias.py").is_file())
        self.assertTrue((SKILL_ROOT / "tests" / "benchmark" / "shim.luau").is_file())
        self.assertTrue((SKILL_ROOT / "tests" / "benchmark" / "tasks.py").is_file())
        self.assertTrue((SKILL_ROOT / "tests" / "benchmark" / "grade.py").is_file())
        refs = {p.name for p in (SKILL_ROOT / "references").glob("*.md")}
        self.assertEqual(refs, EXPECTED_REFS)

    def test_metadata_yaml_and_budgets(self) -> None:
        meta = json.loads((SKILL_ROOT / "metadata.json").read_text(encoding="utf-8"))
        self.assertEqual(meta["skill_name"], "iias")
        self.assertRegex(meta["version"], r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$")
        budgets = meta["budgets"]

        skill_md = SKILL_ROOT / "SKILL.md"
        skill_text = skill_md.read_text(encoding="utf-8")
        fm_match = re.match(r"^---\r?\n([\s\S]*?)\r?\n---", skill_text)
        self.assertIsNotNone(fm_match, "SKILL.md missing YAML frontmatter")
        assert fm_match is not None
        ver_match = re.search(r'^\s*version:\s*"([^"]+)"\s*$', fm_match.group(1), flags=re.MULTILINE)
        self.assertIsNotNone(ver_match, "SKILL.md frontmatter missing metadata.version")
        assert ver_match is not None
        self.assertEqual(ver_match.group(1), meta["version"])

        openai_yaml = (SKILL_ROOT / "agents" / "openai.yaml").read_text(encoding="utf-8")
        for marker in ("display_name:", "short_description:", "default_prompt:", "allow_implicit_invocation:"):
            self.assertIn(marker, openai_yaml)

        if IIAS_REPO is not None and (IIAS_REPO / "wally.toml").is_file():
            wally_text = (IIAS_REPO / "wally.toml").read_text(encoding="utf-8")
            wally_match = re.search(r'^version\s*=\s*"([^"]+)"', wally_text, flags=re.MULTILINE)
            self.assertIsNotNone(wally_match, "wally.toml missing package version")
            assert wally_match is not None
            self.assertEqual(meta["version"], wally_match.group(1))

        skill_bytes = skill_md.read_bytes()
        skill_lines = len(skill_bytes.splitlines())
        self.assertLessEqual(
            skill_lines,
            budgets["skill_md_lines"],
            f"SKILL.md has {skill_lines} lines (budget {budgets['skill_md_lines']})",
        )
        self.assertLessEqual(
            len(skill_bytes),
            budgets["skill_md_bytes"],
            f"SKILL.md has {len(skill_bytes)}B (budget {budgets['skill_md_bytes']}B)",
        )

        refs_dir = SKILL_ROOT / "references"
        total_ref_bytes = 0
        for ref in sorted(refs_dir.glob("*.md")):
            size = len(ref.read_bytes())
            self.assertLessEqual(
                size,
                budgets["reference_bytes"],
                f"{ref.name} ({size}B) exceeds reference_bytes ({budgets['reference_bytes']}B)",
            )
            total_ref_bytes += size
        self.assertLessEqual(
            total_ref_bytes,
            budgets["references_total_bytes"],
            f"Total reference bytes {total_ref_bytes}B exceeds {budgets['references_total_bytes']}B",
        )

    def test_markdown_links_and_no_orphans(self) -> None:
        link_re = re.compile(r"\[[^\]]+\]\(([^)]+)\)")
        md_files = [
            SKILL_ROOT / "SKILL.md",
            SKILL_ROOT / "README.md",
            *sorted((SKILL_ROOT / "references").glob("*.md")),
        ]
        linked_from_skill: set[Path] = set()
        for md in md_files:
            text = strip_fenced_code(md.read_text(encoding="utf-8"))
            for raw_target in link_re.findall(text):
                target = raw_target.split("#", 1)[0].strip()
                if not target or target.startswith(
                    ("http://", "https://", "file://", "conversation://", "mailto:")
                ):
                    continue
                resolved = (md.parent / target).resolve()
                self.assertTrue(
                    resolved.exists(),
                    f"{md.name} has broken link to {raw_target} -> {resolved}",
                )
                if md.name == "SKILL.md":
                    linked_from_skill.add(resolved)

        for ref in (SKILL_ROOT / "references").glob("*.md"):
            self.assertIn(
                ref.resolve(),
                linked_from_skill,
                f"Orphaned reference file not linked from SKILL.md: {ref.name}",
            )

    def test_skill_portability(self) -> None:
        forbidden = (
            "/" + "home/",
            "/" + "Users/",
            "C" + ":\\",
            ".gem" + "ini/config",
        )
        for path in SKILL_ROOT.rglob("*"):
            if not path.is_file():
                continue
            if any(part in {".git", "__pycache__"} for part in path.parts):
                continue
            if path.suffix not in {".md", ".py", ".luau", ".yaml", ".yml", ".json", ".txt"}:
                continue
            text = path.read_text(encoding="utf-8", errors="replace")
            for marker in forbidden:
                self.assertNotIn(
                    marker,
                    text,
                    f"Non-portable marker '{marker}' found in {path.relative_to(SKILL_ROOT)}",
                )

    def test_audit_rule_catalog_documented(self) -> None:
        traps_doc = (SKILL_ROOT / "references" / "testing-and-traps.md").read_text(encoding="utf-8")
        for code, _sev, _desc in audit_iias.RULE_CATALOG:
            self.assertIn(f"`{code}`", traps_doc, f"Audit rule {code} missing from testing-and-traps.md")

    @unittest.skipUnless(
        IIAS_REPO is not None and (IIAS_REPO / "src" / "init.luau").is_file(),
        "Set IIAS_REPO to an IIAS 2.0 checkout to verify 100% core API/type coverage",
    )
    def test_complete_iias_core_api_and_type_coverage(self) -> None:
        assert IIAS_REPO is not None
        corpus = "\n".join(
            p.read_text(encoding="utf-8")
            for p in [SKILL_ROOT / "SKILL.md", *sorted((SKILL_ROOT / "references").glob("*.md"))]
        )

        # 1. All exported types in src/init.luau and src/Types.luau
        init_src = (IIAS_REPO / "src" / "init.luau").read_text(encoding="utf-8")
        types_src = (IIAS_REPO / "src" / "Types.luau").read_text(encoding="utf-8")
        exported_types = set(re.findall(r"^export type (\w+)", init_src, flags=re.MULTILINE))
        exported_types.update(re.findall(r"^export type (\w+)", types_src, flags=re.MULTILINE))
        self.assertGreaterEqual(len(exported_types), 25)
        for type_name in sorted(exported_types):
            self.assertIsNotNone(
                re.search(rf"\b{re.escape(type_name)}\b", corpus),
                f"Exported core type '{type_name}' is missing from skill docs",
            )

        # 2. All public functions & sub-modules across every core module
        module_checks = [
            ("init.luau", "IIAS"),
            ("Context.luau", "Context"),
            ("Action.luau", "Action"),
            ("Signal.luau", "Signal"),
            ("Signal.luau", "Connection"),
            ("Serializer.luau", "Serializer"),
            ("Conflicts.luau", "Conflicts"),
            ("Rebind.luau", "Rebind"),
            ("Display.luau", "Display"),
        ]
        for filename, mod_name in module_checks:
            src = (IIAS_REPO / "src" / filename).read_text(encoding="utf-8")
            fns = parse_public_functions(src, mod_name)
            self.assertGreater(len(fns), 0, f"No public functions parsed from {filename}/{mod_name}")
            for fn_name in sorted(fns):
                self.assertIsNotNone(
                    re.search(rf"\b{re.escape(fn_name)}\b", corpus),
                    f"Core API '{mod_name}.{fn_name}' from src/{filename} is missing from skill docs",
                )

        # 3. Root signals & namespaces in src/init.luau
        for sym in (
            "Context", "Action", "Signal", "Serializer", "Conflicts", "Rebind", "Display", "Types",
            "PreferredInputChanged", "Changed", "SchemaVersion",
        ):
            self.assertIsNotNone(re.search(rf"\b{re.escape(sym)}\b", corpus), f"Core symbol '{sym}' missing")

        # 4. Every field of every exported table type in src/Types.luau
        table_types = [
            "BindingConfig",
            "ActionMetadata",
            "ActionMetadataInput",
            "ActionConfig",
            "ContextConfig",
            "SerializedBinding",
            "SerializedActionOverride",
            "SerializedProfile",
            "ImportOptions",
            "ImportReport",
            "ConflictInfo",
            "RebindOptions",
            "RebindResult",
            "CaptureOptions",
            "CaptureResult",
            "DisplayInfo",
        ]
        for tname in table_types:
            fields = parse_exported_table_fields(types_src, tname)
            self.assertGreater(len(fields), 0, f"No fields parsed for Types.{tname}")
            for field in sorted(fields):
                self.assertIsNotNone(
                    re.search(rf"\b{re.escape(field)}\b", corpus),
                    f"Field '{field}' from Types.{tname} is missing from skill docs",
                )

    @unittest.skipUnless(
        IIAS_REPO is not None
        and (IIAS_REPO / "experimental" / "server-authority" / "src" / "init.luau").is_file(),
        "Set IIAS_REPO to verify 100% Server Authority API/type coverage",
    )
    def test_complete_server_authority_api_and_type_coverage(self) -> None:
        assert IIAS_REPO is not None
        sa_dir = IIAS_REPO / "experimental" / "server-authority" / "src"
        sa_doc = (SKILL_ROOT / "references" / "server-authority.md").read_text(encoding="utf-8")

        init_src = (sa_dir / "init.luau").read_text(encoding="utf-8")
        types_src = (sa_dir / "SATypes.luau").read_text(encoding="utf-8")

        # 1. All exported types
        exported_types = set(re.findall(r"^export type (\w+)", init_src, flags=re.MULTILINE))
        exported_types.update(re.findall(r"^export type (\w+)", types_src, flags=re.MULTILINE))
        self.assertGreaterEqual(len(exported_types), 12)
        for type_name in sorted(exported_types):
            self.assertIsNotNone(
                re.search(rf"\b{re.escape(type_name)}\b", sa_doc),
                f"Exported SA type '{type_name}' missing from references/server-authority.md",
            )

        # 2. All public functions across SA modules
        for filename, mod_name in (
            ("init.luau", "IIASServerAuthority"),
            ("SimAction.luau", "SimAction"),
            ("StateStore.luau", "StateStore"),
            ("ClientRebind.luau", "ClientRebind"),
        ):
            src = (sa_dir / filename).read_text(encoding="utf-8")
            fns = parse_public_functions(src, mod_name)
            self.assertGreater(len(fns), 0)
            for fn_name in sorted(fns):
                self.assertIsNotNone(
                    re.search(rf"\b{re.escape(fn_name)}\b", sa_doc),
                    f"SA API '{mod_name}.{fn_name}' missing from references/server-authority.md",
                )

        # 3. Constants & namespaces
        for sym in ("SimAction", "StateStore", "ClientRebind", "SATypes", "RootFolderName", "SchemaVersion"):
            self.assertIn(sym, sa_doc)

        # 4. Every field of every exported table type in SATypes.luau
        for tname in (
            "SimActionConfig",
            "SimActionFrame",
            "ActionSimState",
            "ServerSetupOptions",
            "RenderSnapshot",
            "ObserverCallbacks",
            "ForwardSpec",
            "SASerializedBinding",
            "SASerializedActionOverride",
            "SASerializedProfile",
        ):
            fields = parse_exported_table_fields(types_src, tname)
            self.assertGreater(len(fields), 0, f"No fields parsed for SATypes.{tname}")
            for field in sorted(fields):
                self.assertIsNotNone(
                    re.search(rf"\b{re.escape(field)}\b", sa_doc),
                    f"Field '{field}' from SATypes.{tname} missing from references/server-authority.md",
                )


class AuditIIASTests(unittest.TestCase):
    def _codes(self, src: str, ignored: set[str] | None = None) -> list[str]:
        return [f.code for f in audit_iias.audit_source(src, "<test>", ignored=ignored)]

    def test_i001_v1_removed_apis(self) -> None:
        bad = """
local a = IIAS.new("Jump", Enum.InputActionType.Bool)
a:AddBind("Space")
a:SetUIButton(btn)
a:SetInputBufferEnabled(true)
a:SetTapRequired(2)
a.Cooldown.Began:Connect(function() end)
IIAS.newContext("Menu")
"""
        codes = self._codes(bad)
        self.assertGreaterEqual(codes.count("I001"), 6)

    def test_i002_invalid_action_types(self) -> None:
        bad = """
local t1 = Enum.InputActionType.Boolean
local t2 = Enum.InputActionType.Vector2
local t3 = Enum.InputActionType.Displacement2D
"""
        self.assertEqual(self._codes(bad).count("I002"), 3)
        good = "local ok = Enum.InputActionType.Bool\nlocal ok2 = Enum.InputActionType.Direction2D\n"
        self.assertNotIn("I002", self._codes(good))

    def test_i003_invalid_ias_props_and_events(self) -> None:
        bad = """
local ctx = Instance.new("InputContext")
ctx.Active = true
ctx.Sinks = false
local act = Instance.new("InputAction")
act.ActionType = Enum.InputActionType.Bool
act.Triggered:Connect(function() end)
local b = Instance.new("InputBinding")
b.Type = Enum.KeyCode.Space
"""
        codes = self._codes(bad)
        self.assertGreaterEqual(codes.count("I003"), 5)

    def test_i004_invalid_mouse_keycode(self) -> None:
        bad = "local k = Enum.KeyCode.MouseButton1\n"
        self.assertIn("I004", self._codes(bad))
        good = "local k = Enum.KeyCode.MouseLeftButton\n"
        self.assertNotIn("I004", self._codes(good))

    def test_i005_and_i006_fire_rules(self) -> None:
        bad = """
local act = Instance.new("InputAction")
act:Fire(true)
local sb = Instance.new("InputBinding")
RunService:BindToSimulation(function(dt)
	sb:Fire(true)
end)
"""
        codes = self._codes(bad)
        self.assertIn("I005", codes)
        self.assertIn("I006", codes)

    def test_i007_and_i008_and_i015_and_i020_simulation_hazards(self) -> None:
        bad = """
SA.BindLoop({ DASH }, function(player, frames, dt)
	local t = os.clock()
	task.delay(0.5, function() end)
	RunService:SetPredictionMode(carrier, Enum.PredictionMode.On)
	carrier:SetAttribute("StateLabel", "Dashing")
	carrier:SetAttribute("ThisPredictedAttributeNameIsWayLongerThanFiftyCharactersLimit", 1)
	local s = Instance.new("Sound")
	s:Play()
end)
"""
        codes = self._codes(bad)
        self.assertIn("I007", codes)
        self.assertIn("I008", codes)
        self.assertEqual(codes.count("I015"), 2)
        self.assertIn("I020", codes)

    def test_i009_dynamic_sink_toggle(self) -> None:
        bad = """
local menu = IIAS.CreateContext("Menu", { Priority = 1200 })
btn.Activated:Connect(function()
	menu:SetSink(true)
end)
"""
        self.assertIn("I009", self._codes(bad))
        good = "local menu = IIAS.CreateContext('Menu', { Priority = 1200, Sink = true })\n"
        self.assertNotIn("I009", self._codes(good))

    def test_i010_starter_container_parenting(self) -> None:
        bad = """
local ctx = Instance.new("InputContext")
ctx.Parent = StarterPlayer.StarterPlayerScripts
"""
        self.assertIn("I010", self._codes(bad))

    def test_i011_cas_uis_mixed_with_iias(self) -> None:
        bad = """
local IIAS = require(ReplicatedStorage.IIAS)
ContextActionService:BindAction("Jump", fn, false, Enum.KeyCode.Space)
UserInputService.InputBegan:Connect(function() end)
"""
        self.assertEqual(self._codes(bad).count("I011"), 2)

    def test_i012_direction1d_left_right(self) -> None:
        bad = """
local steer = ctx:Action("Steer", {
	Type = Enum.InputActionType.Direction1D,
	Bindings = { Keyboard = { Left = "A", Right = "D" } },
})
"""
        self.assertIn("I012", self._codes(bad))
        good = """
local steer = ctx:Action("Steer", {
	Type = Enum.InputActionType.Direction1D,
	Bindings = { Keyboard = { Up = "D", Down = "A" } },
})
"""
        self.assertNotIn("I012", self._codes(good))

    def test_i013_set_prediction_mode_non_workspace(self) -> None:
        bad = """
local act = Instance.new("InputAction")
local lp = Players.LocalPlayer
RunService:SetPredictionMode(act, Enum.PredictionMode.On)
RunService:SetPredictionMode(lp, Enum.PredictionMode.On)
"""
        self.assertEqual(self._codes(bad).count("I013"), 2)

    def test_i014_sa_side_mismatch(self) -> None:
        bad = """
if RunService:IsClient() then
	SA.SetupServer()
end
if RunService:IsServer() then
	SA.ObserveClient(DASH, {})
end
"""
        self.assertEqual(self._codes(bad).count("I014"), 2)

    def test_i016_i017_i018_i019(self) -> None:
        bad = """
local ctx = IIAS.CreateContext("Menu", { Priority = 2500 })
IIAS.RegisterPreset("Bad", {
	["Menu/Click"] = { Bindings = { Mouse = { KeyCode = Enum.KeyCode.MouseLeftButton } } },
})
act:Bind("Mouse", Enum.UserInputType.MouseButton1)
act.Activated:Connect(function(active, pressed) end)
"""
        codes = self._codes(bad)
        self.assertIn("I016", codes)
        self.assertIn("I017", codes)
        self.assertIn("I018", codes)
        self.assertIn("I019", codes)

    def test_comments_strings_and_suppressions(self) -> None:
        src = """
-- IIAS.new("Jump") Enum.KeyCode.MouseButton1
local msg = "IIAS.new('Jump') Enum.InputActionType.Boolean"
local legacy = Enum.KeyCode.MouseButton1 -- iias-audit: ignore I004
local ctx = IIAS.CreateContext("Menu", { Priority = 3000 }) -- iias-audit: ignore
"""
        self.assertEqual(self._codes(src), [])

    def test_cli_json_and_exit_codes(self) -> None:
        with tempfile.TemporaryDirectory(prefix="iias_audit_cli_") as tmp_str:
            f = Path(tmp_str) / "sample.luau"
            f.write_text("local x = Enum.KeyCode.MouseButton1\n", encoding="utf-8")
            proc = subprocess.run(
                [sys.executable, str(SKILL_ROOT / "scripts" / "audit_iias.py"), str(f), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 1)
            payload = json.loads(proc.stdout)
            self.assertEqual(len(payload), 1)
            self.assertEqual(payload[0]["code"], "I004")

            proc_ign = subprocess.run(
                [sys.executable, str(SKILL_ROOT / "scripts" / "audit_iias.py"), str(f), "--ignore", "I004"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_ign.returncode, 0)

    @unittest.skipUnless(
        IIAS_REPO is not None and (IIAS_REPO / "src").is_dir(),
        "Set IIAS_REPO to audit IIAS source tree",
    )
    def test_iias_repo_sources_have_zero_audit_findings(self) -> None:
        assert IIAS_REPO is not None
        targets = [IIAS_REPO / "src", IIAS_REPO / "experimental" / "server-authority" / "src"]
        files = audit_iias.iter_luau_files(targets)
        self.assertGreaterEqual(len(files), 14)
        for path in files:
            findings = audit_iias.audit_source(path.read_text(encoding="utf-8"), str(path))
            self.assertEqual(findings, [], f"Unexpected audit findings in {path}: {findings}")


class BenchmarkGoldTests(unittest.TestCase):
    @unittest.skipUnless(
        IIAS_REPO is not None
        and grade.LUNE_BIN is not None
        and grade.LUAU_LSP_BIN is not None
        and grade.GLOBAL_TYPES is not None,
        "Requires IIAS_REPO, Lune, luau-lsp, and modern globalTypes.d.luau",
    )
    def test_all_gold_solutions_score_100(self) -> None:
        for task in TASKS:
            res = grade.grade_task(task, grade.GOLD_SOLUTIONS[task.task_id])
            self.assertEqual(
                res["total_points"],
                100.0,
                f"Gold task {task.task_id} scored {res['total_points']}: "
                f"runtime={res['runtime_failures']}, types={res['type_errors']}, idioms={res['idiom_failures']}",
            )


if __name__ == "__main__":
    unittest.main(verbosity=2)
