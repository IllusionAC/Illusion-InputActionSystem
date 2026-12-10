#!/usr/bin/env python3
"""Static reviewer, Server Authority guardrail, and migration scanner for IIAS 2.0.0+ & Roblox IAS."""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass, field
import json
from pathlib import Path
import re
import sys
from typing import Callable

SKIP_DIRS = {
    ".git",
    ".luaudocs",
    ".sert",
    "node_modules",
    "__pycache__",
    "build",
    "dist",
    "site",
    "Packages",
    "DevPackages",
    "roblox_packages",
    "luau_packages",
    "lune_packages",
    "roblox_server_packages",
}

RULE_CATALOG: list[tuple[str, str, str]] = [
    ("I001", "error", "Removed IIAS v1.x API (IIAS.new, newContext, addContext, enableContext, :AddBind, :SetUIButton, etc.)"),
    ("I002", "error", "Invalid or non-existent Enum.InputActionType value (Boolean, Vector2, Vector3, Displacement1D/2D, UIButton, None)"),
    ("I003", "error", "Invalid IAS property or event (context.Active/Sinks, action.ActionType/Triggered/Started, binding.Type = KeyCode/UserInputType)"),
    ("I004", "error", "Invalid Enum.KeyCode.MouseButton1/2/3 (use MouseLeftButton, MouseRightButton, MouseMiddleButton)"),
    ("I005", "error", "Deprecated raw InputAction:Fire(...) call (use Action:Fire() or Scriptable InputBinding:Fire())"),
    ("I006", "error", "Calling :Fire() on an InputAction or InputBinding inside BindToSimulation or RunService.Stepped"),
    ("I007", "error", "Non-deterministic clock, timer, or random call inside BindToSimulation / BindSimulation / BindLoop"),
    ("I008", "error", "Calling RunService:SetPredictionMode(...) inside BindToSimulation / BindSimulation / BindLoop"),
    ("I009", "warning", "Toggling .Sink or :SetSink(...) dynamically inside an input handler or frame/simulation loop"),
    ("I010", "warning", "Parenting an InputContext into a Starter* template container (never registers live)"),
    ("I011", "warning", "Legacy ContextActionService:BindAction* or UserInputService.InputBegan mixed into an IIAS file"),
    ("I012", "warning", "Direction1D composite binding using Left/Right instead of Up (+1) / Down (-1)"),
    ("I013", "warning", "Calling SetPredictionMode on Player, InputContext, InputAction, or ReplicatedStorage (only Workspace predicts)"),
    ("I014", "warning", "Server Authority side mismatch (SetupServer on client or ObserveClient/ClientRebind on server)"),
    ("I015", "warning", "Writing a string attribute or >50-character attribute name inside BindToSimulation / BindLoop"),
    ("I016", "warning", "Legacy ContextActionService priority number (>= 2000) passed to CreateContext or InputContext.Priority"),
    ("I017", "warning", "Non-primitive Enum.KeyCode or Instance value inside a RegisterPreset / SerializedProfile table"),
    ("I018", "warning", "Passing Enum.UserInputType.MouseButton1/2/3 to :Bind(), :Rebind(), or KeyCode instead of KeyCode.Mouse*Button"),
    ("I019", "warning", "Legacy v1 two-parameter Action.Activated:Connect(function(active, pressed) ...) signature"),
    ("I020", "warning", "Creating VFX, audio, tweens, or instances directly inside BindToSimulation / BindSimulation / BindLoop"),
]

VALID_RULE_CODES = {code for code, _, _ in RULE_CATALOG}


@dataclass(frozen=True)
class Finding:
    file: str
    line: int
    column: int
    severity: str
    code: str
    message: str
    hint: str


@dataclass
class _LexScope:
    start: int
    end: int
    parent: _LexScope | None = None
    kind: str = "root"
    bindings: dict[str, list[tuple[int, frozenset[str]]]] = field(default_factory=dict)

    def bind(self, name: str, offset: int, kinds: frozenset[str]) -> None:
        self.bindings.setdefault(name, []).append((offset, kinds))


class _ScopedBindings:
    """Lexically scoped variable kind lookup built from masked Luau source."""

    def __init__(self, scopes: list[_LexScope]) -> None:
        self._scopes = sorted(scopes, key=lambda s: (s.end - s.start, -s.start))

    def _latest_in_scope(self, scope: _LexScope, name: str, offset: int) -> tuple[int, frozenset[str]] | None:
        entries = scope.bindings.get(name)
        if not entries:
            return None
        latest: tuple[int, frozenset[str]] | None = None
        for entry in entries:
            if entry[0] <= offset:
                latest = entry
            else:
                break
        return latest

    def _innermost(self, offset: int) -> _LexScope | None:
        for scope in self._scopes:
            if scope.start <= offset <= scope.end:
                return scope
        return None

    def kinds_at(self, name: str, offset: int) -> frozenset[str]:
        cur = self._innermost(offset)
        while cur is not None:
            found = self._latest_in_scope(cur, name, offset)
            if found is not None:
                return found[1]
            cur = cur.parent
        return frozenset()

    def any_has_kind(self, kind: str) -> bool:
        return any(
            kind in kinds
            for scope in self._scopes
            for entries in scope.bindings.values()
            for _, kinds in entries
        )


@dataclass(frozen=True)
class _AuditContext:
    file_label: str
    raw: str
    masked: str
    scoped: _ScopedBindings
    sim_ranges: list[tuple[int, int]]
    stepped_ranges: list[tuple[int, int]]
    handler_ranges: list[tuple[int, int]]
    client_ranges: list[tuple[int, int]]
    server_ranges: list[tuple[int, int]]
    ignored: set[str]
    suppressed_all: set[int]
    suppressed_by_line: dict[int, set[str]]
    emit: Callable[[int, str, str, str, str], None]
    findings: list[Finding]


# --- Comment & string masking -------------------------------------------------


def _skip_long_bracket(src: str, pos: int) -> int | None:
    if pos >= len(src) or src[pos] != "[":
        return None
    j = pos + 1
    while j < len(src) and src[j] == "=":
        j += 1
    if j >= len(src) or src[j] != "[":
        return None
    close_tok = f"]{'=' * (j - pos - 1)}]"
    end_idx = src.find(close_tok, j + 1)
    return len(src) if end_idx == -1 else end_idx + len(close_tok)


def _scan_quoted_string(src: str, start: int) -> int:
    quote = src[start]
    j = start + 1
    n = len(src)
    while j < n:
        c = src[j]
        if c == "\\":
            j += 2
        elif c == quote:
            return j + 1
        elif c == "\n":
            return j
        else:
            j += 1
    return j


def _scan_backtick_string(src: str, start: int) -> int:
    j = start + 1
    n = len(src)
    while j < n:
        c = src[j]
        if c == "\\":
            j += 2
        elif c == "{":
            depth = 1
            j += 1
            while j < n and depth > 0:
                ic = src[j]
                if ic == "\\":
                    j += 2
                elif ic in ('"', "'"):
                    j = _scan_quoted_string(src, j)
                elif ic == "{":
                    depth += 1
                    j += 1
                elif ic == "}":
                    depth -= 1
                    j += 1
                else:
                    j += 1
        elif c == "`":
            return j + 1
        elif c == "\n":
            return j
        else:
            j += 1
    return j


def _scan_comment_end(src: str, i: int) -> int:
    if i + 2 < len(src) and src[i + 2] == "[":
        end_pos = _skip_long_bracket(src, i + 2)
        if end_pos is not None:
            return end_pos
    nl = src.find("\n", i + 2)
    return len(src) if nl == -1 else nl


def _mask_chunk(out: list[str], chunk: str, keep_quotes: str = "") -> None:
    if keep_quotes:
        closed = len(chunk) >= 2 and chunk.endswith(keep_quotes[1])
        inner = chunk[1:-1] if closed else chunk[1:]
        out.append(keep_quotes[0])
        out.extend("\n" if ch == "\n" else " " for ch in inner)
        if closed:
            out.append(keep_quotes[1])
    else:
        out.extend("\n" if ch == "\n" else " " for ch in chunk)


def strip_luau_comments_and_strings(src: str) -> str:
    """Replace comments and string interiors with spaces while preserving line/column offsets."""
    n = len(src)
    out: list[str] = []
    i = 0
    while i < n:
        ch = src[i]
        if ch == "-" and i + 1 < n and src[i + 1] == "-":
            end_pos = _scan_comment_end(src, i)
            _mask_chunk(out, src[i:end_pos])
            i = end_pos
        elif ch == "[" and (long_end := _skip_long_bracket(src, i)) is not None:
            _mask_chunk(out, src[i:long_end], '""')
            i = long_end
        elif ch in ('"', "'"):
            end_pos = _scan_quoted_string(src, i)
            _mask_chunk(out, src[i:end_pos], ch + ch)
            i = end_pos
        elif ch == "`":
            end_pos = _scan_backtick_string(src, i)
            _mask_chunk(out, src[i:end_pos], "``")
            i = end_pos
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def _parse_suppressions(raw: str) -> tuple[set[int], dict[int, set[str]]]:
    suppressed_all: set[int] = set()
    suppressed_by_line: dict[int, set[str]] = {}
    sup_re = re.compile(r"--\s*iias-audit:\s*ignore\b(.*)$")
    for idx, line in enumerate(raw.splitlines(), start=1):
        m = sup_re.search(line)
        if not m:
            continue
        codes = set(re.findall(r"\bI\d{3}\b", m.group(1)))
        if codes:
            suppressed_by_line.setdefault(idx, set()).update(codes)
        else:
            suppressed_all.add(idx)
    return suppressed_all, suppressed_by_line


# --- Offset & delimiter helpers -----------------------------------------------


def _compute_line_starts(src: str) -> list[int]:
    return [0, *(idx + 1 for idx, ch in enumerate(src) if ch == "\n")]


def _offset_to_line_col(line_starts: list[int], offset: int) -> tuple[int, int]:
    lo, hi = 0, len(line_starts) - 1
    while lo <= hi:
        mid = (lo + hi) // 2
        if line_starts[mid] <= offset:
            lo = mid + 1
        else:
            hi = mid - 1
    line_idx = max(0, hi)
    return line_idx + 1, (offset - line_starts[line_idx]) + 1


def _find_matching_delim(masked: str, open_idx: int, open_ch: str, close_ch: str) -> int | None:
    depth = 0
    for idx in range(open_idx, len(masked)):
        ch = masked[idx]
        if ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return idx
    return None


def _in_ranges(offset: int, ranges: list[tuple[int, int]]) -> bool:
    return any(start <= offset <= end for start, end in ranges)


# --- Lexical scope & variable kind analysis -----------------------------------

_TOK_RE = re.compile(
    r"""[A-Za-z_]\w*|\d+(?:\.\d+)?|==|~=|<=|>=|//|\.\.\.|\.\.=|\.\.|::|->|[+\-*/%^]=|[{}()\[\],;=+\-*/%^?#<>.:'"`]"""
)
_IDENT_RE = re.compile(r"^[A-Za-z_]\w*$")
_EXPR_CONT = {
    "=", "return", "(", "[", "{", ",", "and", "or", "not", "+", "-", "*", "/", "//",
    "%", "^", "..", "::", "==", "~=", "<", "<=", ">", ">=",
}
_STMT_STOP = {
    "local", "const", "return", "if", "for", "while", "repeat", "until", "end",
    "elseif", "else", "break", "continue",
}


def _classify_rhs(raw_rhs: str) -> frozenset[str]:
    s = raw_rhs.strip()
    kinds: set[str] = set()
    if re.search(r"""\bInstance\.new\s*\(\s*["']InputContext["']\s*\)""", s):
        kinds.add("input_context")
    elif re.search(r"""\bInstance\.new\s*\(\s*["']InputAction["']\s*\)""", s):
        kinds.add("input_action")
    elif re.search(r"""\bInstance\.new\s*\(\s*["']InputBinding["']\s*\)""", s):
        kinds.add("input_binding")
    if re.search(r"\brequire\s*\([^)]*(?:IIASServerAuthority|server-authority|ServerAuthority)", s):
        kinds.add("sa_module")
    elif re.search(r"\brequire\s*\([^)]*(?:IIAS|IllusionIAS)\b", s):
        kinds.add("iias_module")
    if re.search(r"\b(?:CreateContext|GetContext|PushContext|PopContext)\s*\(", s):
        kinds.add("iias_context")
    if re.search(r":Action\s*\(|\b(?:GetAction|FindAction)\s*\(", s):
        kinds.add("iias_action")
    if re.search(r"\bGetPlayerAction\s*\(", s):
        kinds.add("input_action")
    if re.search(r"\bGetPlayerContext\s*\(", s):
        kinds.add("input_context")
    if re.search(r"\bPlayers\.LocalPlayer\b", s):
        kinds.add("player")
    return frozenset(kinds) if kinds else frozenset({"other"})


def _extract_rhs_text(raw: str, masked: str, eq_end: int) -> str:
    i = eq_end
    while i < len(masked) and masked[i].isspace():
        i += 1
    start = i
    depths = [0, 0, 0]
    fn_depth = 0
    prev_tok = "="
    for m in _TOK_RE.finditer(masked, i):
        tok, pos = m.group(0), m.start()
        if depths == [0, 0, 0] and fn_depth == 0:
            if tok == ";":
                return raw[start:pos]
            if tok in _STMT_STOP and prev_tok not in (".", ":") and not (tok == "if" and prev_tok in _EXPR_CONT):
                return raw[start:pos]
            if pos > start and "\n" in masked[start:pos]:
                if prev_tok not in _EXPR_CONT and prev_tok not in (".", ":", "then", "else") and tok not in ("(", "{", "[", ".", ":"):
                    last_nl = masked.rfind("\n", start, pos)
                    if last_nl != -1:
                        return raw[start:last_nl]
        if tok == "(":
            depths[0] += 1
        elif tok == ")":
            if depths[0] == 0:
                return raw[start:pos]
            depths[0] -= 1
        elif tok == "{":
            depths[1] += 1
        elif tok == "}":
            if depths[1] == 0:
                return raw[start:pos]
            depths[1] -= 1
        elif tok == "[":
            depths[2] += 1
        elif tok == "]":
            if depths[2] == 0:
                return raw[start:pos]
            depths[2] -= 1
        elif tok == "function" and prev_tok not in (".", ":"):
            fn_depth += 1
        elif tok == "end" and prev_tok not in (".", ":") and fn_depth > 0:
            fn_depth -= 1
        prev_tok = tok
    return raw[start:]


def _build_scopes_and_ranges(raw: str, masked: str) -> tuple[
    _ScopedBindings,
    list[tuple[int, int]],
    list[tuple[int, int]],
    list[tuple[int, int]],
    list[tuple[int, int]],
    list[tuple[int, int]],
]:
    tokens = list(_TOK_RE.finditer(masked))
    root = _LexScope(0, len(masked), None, "root")
    all_scopes: list[_LexScope] = [root]
    cur = root
    stack: list[tuple[str, _LexScope | None, str | None]] = []

    client_ranges: list[tuple[int, int]] = []
    server_ranges: list[tuple[int, int]] = []

    def push_scope(kind: str, start_off: int, tag: str | None = None) -> _LexScope:
        nonlocal cur
        sc = _LexScope(start_off, len(masked), cur, kind=kind)
        all_scopes.append(sc)
        stack.append((kind, sc, tag))
        cur = sc
        return sc

    def pop_scope(end_off: int) -> None:
        nonlocal cur
        if not stack:
            return
        _kind, sc, tag = stack.pop()
        if sc is not None:
            sc.end = end_off
            if tag == "client":
                client_ranges.append((sc.start, sc.end))
            elif tag == "server":
                server_ranges.append((sc.start, sc.end))
            if sc.parent is not None:
                cur = sc.parent

    def top_kind() -> str | None:
        return stack[-1][0] if stack else None

    def pop_if_exprs() -> None:
        while stack and stack[-1][0] in ("if_expr_then", "if_expr_else"):
            stack.pop()

    i = 0
    prev_tok = ""
    pending_if_tag: str | None = None
    while i < len(tokens):
        tm = tokens[i]
        tok = tm.group(0)
        if tok in ("(", "{", "["):
            stack.append((tok, None, None))
        elif tok in (")", "}", "]"):
            pop_if_exprs()
            want = {")": "(", "}": "{", "]": "["}[tok]
            if top_kind() == want:
                stack.pop()
        elif prev_tok not in (".", ":"):
            if tok in ("local", "const"):
                pop_if_exprs()
                if i + 1 < len(tokens) and tokens[i + 1].group(0) != "function":
                    j = i + 1
                    var_name: str | None = None
                    var_off = 0
                    eq_idx: int | None = None
                    in_type = False
                    while j < len(tokens):
                        jt = tokens[j].group(0)
                        if jt == "=":
                            eq_idx = j
                            break
                        if jt == ":":
                            in_type = True
                        elif jt == ",":
                            break
                        elif not in_type and var_name is None and _IDENT_RE.match(jt):
                            var_name = jt
                            var_off = tokens[j].start()
                        elif jt in _STMT_STOP:
                            break
                        j += 1
                    if var_name is not None:
                        if eq_idx is not None:
                            rhs = _extract_rhs_text(raw, masked, tokens[eq_idx].end())
                            cur.bind(var_name, var_off, _classify_rhs(rhs))
                        else:
                            cur.bind(var_name, var_off, frozenset({"other"}))
            elif tok == "function":
                push_scope("fn", tm.start())
            elif tok in ("for", "while"):
                pop_if_exprs()
                push_scope("loop_hdr", tm.start())
            elif tok == "do":
                if top_kind() == "loop_hdr":
                    k, sc, tg = stack[-1]
                    stack[-1] = ("block", sc, tg)
                else:
                    pop_if_exprs()
                    push_scope("block", tm.start())
            elif tok == "repeat":
                pop_if_exprs()
                push_scope("repeat", tm.start())
            elif tok == "until":
                pop_if_exprs()
                if top_kind() == "repeat":
                    pop_scope(tm.end())
            elif tok == "if":
                in_delim = top_kind() in ("(", "{", "[")
                in_branch = prev_tok in ("then", "else") and top_kind() in ("if_expr_then", "if_expr_else")
                if prev_tok in _EXPR_CONT or in_delim or in_branch:
                    stack.append(("if_expr_then", None, None))
                else:
                    pop_if_exprs()
                    # Inspect condition up to `then` for RunService:IsClient() / IsServer()
                    cond_end = masked.find("then", tm.end())
                    cond = masked[tm.end() : cond_end] if cond_end != -1 else ""
                    pending_if_tag = None
                    if re.search(r"\bnot\s+RunService:IsServer\s*\(\s*\)", cond) or (
                        re.search(r"\bRunService:IsClient\s*\(\s*\)", cond) and not re.search(r"\bnot\s+RunService:IsClient", cond)
                    ):
                        pending_if_tag = "client"
                    elif re.search(r"\bnot\s+RunService:IsClient\s*\(\s*\)", cond) or (
                        re.search(r"\bRunService:IsServer\s*\(\s*\)", cond) and not re.search(r"\bnot\s+RunService:IsServer", cond)
                    ):
                        pending_if_tag = "server"
                    stack.append(("if_stmt", None, pending_if_tag))
            elif tok == "then" and top_kind() == "if_stmt":
                tag = stack[-1][2]
                push_scope("if_branch", tm.end(), tag)
            elif tok == "elseif":
                while top_kind() == "if_expr_else":
                    stack.pop()
                if top_kind() == "if_branch":
                    pop_scope(tm.start())
            elif tok == "else":
                while top_kind() == "if_expr_else":
                    stack.pop()
                if top_kind() == "if_expr_then":
                    stack[-1] = ("if_expr_else", None, None)
                elif top_kind() == "if_branch":
                    prev_tag = stack[-1][2]
                    pop_scope(tm.start())
                    flipped = "server" if prev_tag == "client" else ("client" if prev_tag == "server" else None)
                    push_scope("if_branch", tm.end(), flipped)
            elif tok == "end":
                pop_if_exprs()
                if top_kind() == "if_branch":
                    pop_scope(tm.end())
                    if top_kind() == "if_stmt":
                        stack.pop()
                elif top_kind() in ("fn", "block", "if_stmt", "loop_hdr"):
                    pop_scope(tm.end())
            elif tok in (";", "return", "break", "continue"):
                pop_if_exprs()
        prev_tok = tok
        i += 1

    # Also detect call-argument ranges for simulation, stepped, and event handlers
    def find_call_ranges(pattern: str) -> list[tuple[int, int]]:
        ranges: list[tuple[int, int]] = []
        for m in re.finditer(pattern, masked):
            open_paren = masked.find("(", m.end() - 1)
            if open_paren == -1:
                continue
            close_paren = _find_matching_delim(masked, open_paren, "(", ")")
            if close_paren is not None:
                ranges.append((open_paren, close_paren))
        return ranges

    sim_ranges = find_call_ranges(
        r"(?:\bRunService:BindToSimulation|\b\w+\.(?:BindSimulation|BindLoop))\s*\("
    )
    stepped_ranges = find_call_ranges(r"\bRunService\.Stepped:Connect\s*\(")
    handler_ranges = find_call_ranges(
        r"(?:\.(?:Pressed|Released|Activated|Ended|StateChanged|RenderStepped|Heartbeat|Stepped):Connect|\bRunService:BindToRenderStep)\s*\("
    )
    handler_ranges.extend(sim_ranges)

    return _ScopedBindings(all_scopes), sim_ranges, stepped_ranges, handler_ranges, client_ranges, server_ranges


# --- Individual rule checks ---------------------------------------------------

_V1_ROOT_PAT = re.compile(
    r"\b(?:IIAS|IllusionIAS)\.(new|newContext|addContext|removeContext|enableContext|disableContext|getContextBinds|getBinds)\s*\("
)
_V1_METHOD_PAT = re.compile(
    r":(AddBind|RemoveBind|EditBind|SetUIButton|SetInputBufferEnabled|SetInputBufferTime|SetTapRequired|SetTapWindow|SetCompositeDirections)\s*\("
)
_V1_COOLDOWN_SUBTABLE = re.compile(r"\.Cooldown\.(Began|Ended|IsOnCooldown)\b")

_BAD_ACTION_TYPES = re.compile(
    r"\bEnum\.InputActionType\.(Boolean|Vector2|Vector3|Displacement1D|Displacement2D|ViewportPositionSet|UIButton|None)\b"
)

_BAD_MOUSE_KEYCODE = re.compile(r"\bEnum\.KeyCode\.(MouseButton1|MouseButton2|MouseButton3)\b")

_BAD_BINDING_TYPE_ASSIGN = re.compile(
    r"\b(\w+)\.Type\s*=\s*Enum\.(KeyCode|UserInputType)\.\w+"
)

_NON_DETERMINISTIC_SIM = re.compile(
    r"\b(?:os\.clock|tick|math\.random|task\.(?:wait|delay|spawn|defer))\s*\("
)

_VFX_AUDIO_IN_SIM = re.compile(
    r"""(?:\bInstance\.new\s*\(\s*["'](?:Sound|ParticleEmitter|Trail|Beam|BillboardGui|ScreenGui|Frame|TextLabel|Explosion|Highlight)["']|\bTweenService:Create\s*\(|\w+:(?:Play|Emit)\s*\()"""
)

_STARTER_CONTAINERS = re.compile(
    r"\b(StarterPlayerScripts|StarterCharacterScripts|StarterGui|StarterPack)\b"
)


def _check_v1_and_enums(ctx: _AuditContext) -> None:
    # I001: Removed IIAS v1.x APIs
    for m in _V1_ROOT_PAT.finditer(ctx.masked):
        name = m.group(1)
        ctx.emit(
            m.start(),
            "error",
            "I001",
            f"Removed IIAS v1.x API `{m.group(0).rstrip('(')}`.",
            "Migrate to IIAS v2.0 (`IIAS.CreateContext`, `ctx:Action`, `ctx:SetEnabled`, `IIAS.PushContext`/`PopContext`).",
        )
    for m in _V1_METHOD_PAT.finditer(ctx.masked):
        name = m.group(1)
        ctx.emit(
            m.start(),
            "error",
            "I001",
            f"Removed IIAS v1.x method `:{name}()`.",
            "Use v2.0 equivalents (`:Bind`, `:Unbind`, `:BindUIButton`, `:SetBufferTime`, `:SetMultiTap`).",
        )
    for m in _V1_COOLDOWN_SUBTABLE.finditer(ctx.masked):
        ctx.emit(
            m.start(),
            "error",
            "I001",
            f"Removed IIAS v1.x nested signal `.Cooldown.{m.group(1)}`.",
            "Use flat Action members (`action.CooldownBegan`, `action.CooldownEnded`, `action:IsOnCooldown()`).",
        )

    # I002: Invalid Enum.InputActionType
    for m in _BAD_ACTION_TYPES.finditer(ctx.masked):
        bad = m.group(1)
        suggestion = {
            "Boolean": "Enum.InputActionType.Bool",
            "Vector2": "Enum.InputActionType.Direction2D",
            "Vector3": "Enum.InputActionType.Direction3D",
        }.get(bad, "Bool | Direction1D | Direction2D | Direction3D | ViewportPosition")
        ctx.emit(
            m.start(),
            "error",
            "I002",
            f"Invalid Enum.InputActionType `{bad}` (does not exist in Luau).",
            f"Use `{suggestion}`.",
        )

    # I004: Invalid Enum.KeyCode.MouseButton1/2/3
    for m in _BAD_MOUSE_KEYCODE.finditer(ctx.masked):
        bad = m.group(1)
        repl = {
            "MouseButton1": "MouseLeftButton",
            "MouseButton2": "MouseRightButton",
            "MouseButton3": "MouseMiddleButton",
        }[bad]
        ctx.emit(
            m.start(),
            "error",
            "I004",
            f"`Enum.KeyCode.{bad}` is not a valid Enum.KeyCode member.",
            f"Use `Enum.KeyCode.{repl}` instead.",
        )


def _check_ias_properties_and_fire(ctx: _AuditContext) -> None:
    # I003: Invalid IAS property/event names
    for m in _BAD_BINDING_TYPE_ASSIGN.finditer(ctx.masked):
        ctx.emit(
            m.start(),
            "error",
            "I003",
            f"Assigned `Enum.{m.group(2)}` to `{m.group(1)}.Type` (`InputBinding.Type` only accepts `Enum.InputBindingType`).",
            "Set `binding.KeyCode = Enum.KeyCode.<...>` (or `binding.UIButton = guiButton`) instead.",
        )

    for m in re.finditer(r"\b(\w+)\.(Active|Sinks|SinkInput)\s*=", ctx.masked):
        var, prop = m.group(1), m.group(2)
        kinds = ctx.scoped.kinds_at(var, m.start())
        if "input_context" in kinds or "iias_context" in kinds:
            fix = "Enabled" if prop == "Active" else "Sink"
            ctx.emit(
                m.start(),
                "error",
                "I003",
                f"Invalid InputContext property `{var}.{prop}`.",
                f"Use `{var}.{fix}` (or `ctx:Set{fix}(...)` on an IIAS Context).",
            )

    for m in re.finditer(r"\b(\w+)\.(ActionType|InputType)\s*=", ctx.masked):
        var, prop = m.group(1), m.group(2)
        kinds = ctx.scoped.kinds_at(var, m.start())
        if "input_action" in kinds or "iias_action" in kinds:
            ctx.emit(
                m.start(),
                "error",
                "I003",
                f"Invalid InputAction property `{var}.{prop}`.",
                f"Use `{var}.Type = Enum.InputActionType.<...>`.",
            )

    for m in re.finditer(r"\b(\w+)\.(Triggered|Started|Began|Ended):Connect\s*\(", ctx.masked):
        var, ev = m.group(1), m.group(2)
        kinds = ctx.scoped.kinds_at(var, m.start())
        if "input_action" in kinds:
            fix = "Released" if ev == "Ended" else "Pressed"
            ctx.emit(
                m.start(),
                "error",
                "I003",
                f"Invalid native InputAction event `{var}.{ev}`.",
                f"Native InputAction only exposes `Pressed`, `Released`, and `StateChanged` (use `{var}.{fix}`).",
            )
        elif "iias_action" in kinds and ev != "Ended":
            ctx.emit(
                m.start(),
                "error",
                "I003",
                f"Invalid IIAS Action event `{var}.{ev}`.",
                "Use `action.Activated`, `action.Ended`, `action.Pressed`, `action.Released`, or `action.StateChanged`.",
            )

    # I005 & I006: Deprecated InputAction:Fire() and :Fire() inside physics step
    for m in re.finditer(r"\b(\w+):Fire\s*\(", ctx.masked):
        var = m.group(1)
        kinds = ctx.scoped.kinds_at(var, m.start())
        if "input_action" in kinds:
            ctx.emit(
                m.start(),
                "error",
                "I005",
                f"Deprecated native `InputAction:Fire()` call on `{var}`.",
                "Create an `InputBinding` with `Type = Enum.InputBindingType.Scriptable` and call `binding:Fire(value)` (or use IIAS `action:Fire(value)`).",
            )
        if ("input_action" in kinds or "input_binding" in kinds or "iias_action" in kinds) and (
            _in_ranges(m.start(), ctx.sim_ranges) or _in_ranges(m.start(), ctx.stepped_ranges)
        ):
            ctx.emit(
                m.start(),
                "error",
                "I006",
                f"Calling `{var}:Fire()` inside `BindToSimulation` or `RunService.Stepped`.",
                "Inject scriptable input from `RenderStepped`, `Heartbeat`, or UI events — never inside the physics/simulation step.",
            )


def _check_server_authority_rules(ctx: _AuditContext) -> None:
    # I007: Non-deterministic calls inside BindToSimulation / BindSimulation / BindLoop
    for start, end in ctx.sim_ranges:
        for m in _NON_DETERMINISTIC_SIM.finditer(ctx.masked, start, end):
            ctx.emit(
                m.start(),
                "error",
                "I007",
                f"Non-deterministic `{m.group(0).rstrip('(')}()` called inside simulation callback.",
                "Inside `BindToSimulation`, use synchronized `time()`, fixed `dt`, and `StateStore` predicted attributes only.",
            )

        # I008: RunService:SetPredictionMode inside simulation
        for m in re.finditer(r"\bRunService:SetPredictionMode\s*\(", ctx.masked[start:end]):
            off = start + m.start()
            ctx.emit(
                off,
                "error",
                "I008",
                "`RunService:SetPredictionMode()` called inside `BindToSimulation` (forbidden by Roblox engine).",
                "Call `SetPredictionMode` outside simulation (e.g. `StateStore.WatchClientCarriers()` or `ChildAdded`).",
            )

        # I015: String attribute or >50-char attribute name in simulation
        for m in re.finditer(r":SetAttribute\s*\(\s*([^,\n)]+)\s*,\s*([^)\n]+)\)", ctx.raw[start:end]):
            off = start + m.start()
            name_expr = m.group(1).strip()
            val_expr = m.group(2).strip()
            str_name = re.match(r'^["\']([^"\']*)["\']$', name_expr)
            if str_name and len(str_name.group(1)) > 50:
                ctx.emit(
                    off,
                    "warning",
                    "I015",
                    f"Predicted attribute name `{str_name.group(1)}` exceeds Roblox Server Authority's 50-char limit.",
                    "Shorten predicted attribute names to <= 50 characters.",
                )
            if re.match(r'^["\'`]', val_expr):
                ctx.emit(
                    off,
                    "warning",
                    "I015",
                    "String attribute written inside `BindToSimulation`.",
                    "Avoid string attributes on predicted instances; store compact booleans, numbers, or numeric enums instead.",
                )

        # I020: VFX/audio/UI/Instance.new side effects inside simulation
        for m in _VFX_AUDIO_IN_SIM.finditer(ctx.raw, start, end):
            ctx.emit(
                m.start(),
                "warning",
                "I020",
                f"Visual/audio/UI side effect `{m.group(0).strip()}` inside `BindToSimulation`.",
                "Rollback resimulation re-runs this callback; move VFX, audio, and HUD updates into `SA.ObserveClient()` on `RenderStepped`.",
            )

    # I013: SetPredictionMode on non-Workspace targets
    for m in re.finditer(r"\bRunService:SetPredictionMode\s*\(\s*([A-Za-z_][\w.]*)", ctx.masked):
        target = m.group(1)
        root_var = target.split(".")[0]
        kinds = ctx.scoped.kinds_at(root_var, m.start())
        if (
            "player" in kinds
            or "input_action" in kinds
            or "input_context" in kinds
            or "iias_action" in kinds
            or "iias_context" in kinds
            or target.startswith(("Players.", "ReplicatedStorage."))
        ):
            ctx.emit(
                m.start(),
                "warning",
                "I013",
                f"`RunService:SetPredictionMode({target}, ...)` targets a non-Workspace instance.",
                "Under Roblox Server Authority, only `Workspace` descendants enter `Enum.PredictionStatus.Predicted` (use `StateStore` Workspace carriers).",
            )

    # I014: Server Authority side mismatch
    for m in re.finditer(r"\b\w+\.(SetupServer|CreatePlayerCarriers|DestroyPlayerCarriers)\s*\(", ctx.masked):
        if _in_ranges(m.start(), ctx.client_ranges):
            ctx.emit(
                m.start(),
                "warning",
                "I014",
                f"Server-only `{m.group(1)}()` called inside a client-guarded (`IsClient`) block.",
                "Call `SetupServer()` from a Server Script (e.g. under `ServerScriptService`).",
            )
    for m in re.finditer(r"\b(?:\w+\.)?(ObserveClient|WatchClientCarriers|ClientRebind\.\w+)\s*\(", ctx.masked):
        if _in_ranges(m.start(), ctx.server_ranges):
            ctx.emit(
                m.start(),
                "warning",
                "I014",
                f"Client-only `{m.group(1)}()` called inside a server-guarded (`IsServer`) block.",
                "Run `ObserveClient` and `ClientRebind` only on the Client.",
            )


def _check_runtime_and_migration_warnings(ctx: _AuditContext) -> None:
    # I009: Toggling Sink dynamically inside handlers / frame loops
    for m in re.finditer(r"(?:\b(\w+)\.Sink\s*=|\b(\w+):SetSink\s*\()", ctx.masked):
        if _in_ranges(m.start(), ctx.handler_ranges):
            var = m.group(1) or m.group(2)
            ctx.emit(
                m.start(),
                "warning",
                "I009",
                f"Toggling `Sink` on `{var}` inside an input handler or frame loop.",
                "`InputContext.Sink` is static configuration-time only; model separate modes and switch with `Context:SetEnabled` or `IIAS.PushContext`/`PopContext`.",
            )

    # I010: Parenting InputContext under Starter* template container
    for m in re.finditer(r"\b(\w+)\.Parent\s*=\s*([^\n;]+)", ctx.masked):
        var = m.group(1)
        rhs = m.group(2)
        kinds = ctx.scoped.kinds_at(var, m.start())
        if ("input_context" in kinds or "iias_context" in kinds) and _STARTER_CONTAINERS.search(rhs):
            ctx.emit(
                m.start(),
                "warning",
                "I010",
                f"Parenting InputContext `{var}` into a `Starter*` template container.",
                "Parent live InputContexts under `ReplicatedStorage/Inputs` (or `Players.LocalPlayer` for Server Authority).",
            )

    # I011: Mixing CAS / UIS.InputBegan when IIAS is imported
    uses_iias = ctx.scoped.any_has_kind("iias_module") or bool(re.search(r"\bIIAS\.(?:CreateContext|Adopt)\s*\(", ctx.masked))
    if uses_iias:
        for m in re.finditer(r"\b(?:ContextActionService:BindAction(?:AtPriority)?|UserInputService\.InputBegan:Connect)\s*\(", ctx.masked):
            ctx.emit(
                m.start(),
                "warning",
                "I011",
                f"Legacy `{m.group(0).rstrip('(')}` mixed into an IIAS file.",
                "Use IIAS actions/bindings (or `IIAS.CaptureInput` for Settings keybind capture) instead of CAS/UIS.",
            )

    # I012: Direction1D composite using Left/Right instead of Up/Down
    for m in re.finditer(r"\bEnum\.InputActionType\.Direction1D\b", ctx.masked):
        window = ctx.masked[m.end() : m.end() + 450]
        if re.search(r"\b(?:Left|Right)\s*=", window) and not re.search(r"\b(?:Up|Down)\s*=", window):
            ctx.emit(
                m.start(),
                "warning",
                "I012",
                "`Direction1D` binding configures `Left`/`Right` instead of `Up`/`Down`.",
                "Roblox IAS `Direction1D` composites read `Up` (+1) and `Down` (-1).",
            )

    # I016: Legacy CAS priority numbers (>= 2000)
    for m in re.finditer(r"\bPriority\s*=\s*(\d+)", ctx.masked):
        val = int(m.group(1))
        if val >= 2000:
            ctx.emit(
                m.start(),
                "warning",
                "I016",
                f"Legacy CAS-style Priority `{val}` (>= 2000).",
                "Use small relative IAS priorities around the default 1000 (e.g., Gameplay=1000, HUD=1100, Menu=1200).",
            )

    # I017: Non-primitive Enum.KeyCode / Instance inside RegisterPreset
    for m in re.finditer(r"\bIIAS\.RegisterPreset\s*\(", ctx.masked):
        open_idx = ctx.masked.find("(", m.start())
        close_idx = _find_matching_delim(ctx.masked, open_idx, "(", ")") if open_idx != -1 else None
        if close_idx is not None:
            body = ctx.masked[open_idx:close_idx]
            bad = re.search(r"\b(?:Enum\.KeyCode\.\w+|Instance\.new\s*\()", body)
            if bad:
                ctx.emit(
                    open_idx + bad.start(),
                    "warning",
                    "I017",
                    f"Non-primitive `{bad.group(0)}` inside `IIAS.RegisterPreset` override table.",
                    "`SerializedBinding` entries must use primitive key name strings (e.g. `KeyCode = \"E\"`) so profiles remain DataStore/JSON-safe.",
                )

    # I018: Enum.UserInputType.MouseButton1/2/3 passed to Bind/Rebind/KeyCode
    for m in re.finditer(r"\bEnum\.UserInputType\.(MouseButton1|MouseButton2|MouseButton3)\b", ctx.masked):
        line_start = ctx.masked.rfind("\n", 0, m.start()) + 1
        line_end = ctx.masked.find("\n", m.end())
        line_txt = ctx.masked[line_start : (len(ctx.masked) if line_end == -1 else line_end)]
        if re.search(r"(?::(?:Bind|Rebind)\s*\(|\bKeyCode\s*=|\bBindings\s*=)", line_txt):
            repl = {
                "MouseButton1": "MouseLeftButton",
                "MouseButton2": "MouseRightButton",
                "MouseButton3": "MouseMiddleButton",
            }[m.group(1)]
            ctx.emit(
                m.start(),
                "warning",
                "I018",
                f"`Enum.UserInputType.{m.group(1)}` passed to an IAS/IIAS key binding.",
                f"Use `Enum.KeyCode.{repl}` (or `\"{repl}\"`) instead of `UserInputType`.",
            )

    # I019: Legacy v1 2-parameter Activated:Connect(function(active, pressed) ...)
    for m in re.finditer(r"\.Activated:Connect\s*\(\s*function\s*\(([^)]*)\)", ctx.masked):
        params = [p.strip() for p in m.group(1).split(",") if p.strip()]
        if len(params) >= 2:
            ctx.emit(
                m.start(),
                "warning",
                "I019",
                f"Legacy v1 two-argument `.Activated:Connect(function({m.group(1).strip()}))` callback.",
                "In IIAS v2.0, `Activated` receives `(value: InputValue)` only; connect to `action.Ended` for release/toggle-off.",
            )


# --- Public audit API & CLI ---------------------------------------------------


def audit_source(raw: str, file_label: str = "<string>", ignored: set[str] | None = None) -> list[Finding]:
    ignored_set = ignored or set()
    masked = strip_luau_comments_and_strings(raw)
    line_starts = _compute_line_starts(raw)
    suppressed_all, suppressed_by_line = _parse_suppressions(raw)
    scoped, sim_ranges, stepped_ranges, handler_ranges, client_ranges, server_ranges = _build_scopes_and_ranges(
        raw, masked
    )
    findings: list[Finding] = []
    seen: set[tuple[int, int, str]] = set()

    def emit(offset: int, severity: str, code: str, message: str, hint: str) -> None:
        if code in ignored_set:
            return
        line, col = _offset_to_line_col(line_starts, offset)
        if line in suppressed_all or code in suppressed_by_line.get(line, set()):
            return
        key = (line, col, code)
        if key in seen:
            return
        seen.add(key)
        findings.append(
            Finding(
                file=file_label,
                line=line,
                column=col,
                severity=severity,
                code=code,
                message=message,
                hint=hint,
            )
        )

    ctx = _AuditContext(
        file_label=file_label,
        raw=raw,
        masked=masked,
        scoped=scoped,
        sim_ranges=sim_ranges,
        stepped_ranges=stepped_ranges,
        handler_ranges=handler_ranges,
        client_ranges=client_ranges,
        server_ranges=server_ranges,
        ignored=ignored_set,
        suppressed_all=suppressed_all,
        suppressed_by_line=suppressed_by_line,
        emit=emit,
        findings=findings,
    )

    _check_v1_and_enums(ctx)
    _check_ias_properties_and_fire(ctx)
    _check_server_authority_rules(ctx)
    _check_runtime_and_migration_warnings(ctx)

    findings.sort(key=lambda f: (f.line, f.column, f.code))
    return findings


def iter_luau_files(paths: list[Path]) -> list[Path]:
    result: list[Path] = []
    for p in paths:
        if p.is_file():
            if p.suffix in (".luau", ".lua"):
                result.append(p)
        elif p.is_dir():
            for child in sorted(p.rglob("*")):
                if any(part in SKIP_DIRS for part in child.parts):
                    continue
                if child.is_file() and child.suffix in (".luau", ".lua"):
                    result.append(child)
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Static reviewer and migration scanner for IIAS 2.0.0+, Roblox IAS, and Server Authority."
    )
    parser.add_argument("paths", nargs="*", help="Luau files or directories to audit")
    parser.add_argument("--json", action="store_true", help="Emit findings as JSON")
    parser.add_argument("--ignore", default="", help="Comma-separated rule codes to ignore (e.g. I011,I016)")
    parser.add_argument(
        "--fail-on",
        choices=("error", "warning", "none"),
        default="error",
        help="Minimum severity that causes a non-zero exit code (default: error)",
    )
    parser.add_argument("--list-rules", action="store_true", help="Print all audit rule codes and exit")
    args = parser.parse_args(argv)

    if args.list_rules:
        for code, sev, desc in RULE_CATALOG:
            print(f"{code} [{sev}] {desc}")
        return 0

    if not args.paths:
        parser.error("Provide at least one file or directory path (or pass --list-rules).")

    ignored = {c.strip() for c in args.ignore.split(",") if c.strip()}
    files = iter_luau_files([Path(p) for p in args.paths])

    all_findings: list[Finding] = []
    for path in files:
        raw = path.read_text(encoding="utf-8", errors="replace")
        all_findings.extend(audit_source(raw, str(path), ignored=ignored))

    if args.json:
        print(json.dumps([asdict(f) for f in all_findings], indent=2))
    else:
        for f in all_findings:
            print(f"{f.file}:{f.line}:{f.column}: [{f.severity}] {f.code}: {f.message}")
            print(f"  hint: {f.hint}")
        errors = sum(1 for f in all_findings if f.severity == "error")
        warnings = sum(1 for f in all_findings if f.severity == "warning")
        print(f"Audited {len(files)} file(s): {errors} error(s), {warnings} warning(s).")

    if args.fail_on == "none":
        return 0
    if args.fail_on == "warning":
        return 1 if all_findings else 0
    return 1 if any(f.severity == "error" for f in all_findings) else 0


if __name__ == "__main__":
    raise SystemExit(main())
