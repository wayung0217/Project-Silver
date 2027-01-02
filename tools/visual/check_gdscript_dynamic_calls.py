#!/usr/bin/env python3
"""《白銀世紀》GDScript 動態 `.call("...")` 方法存在性靜態檢查工具。

用途：
  掃描 godot/ui/**/*.gd 內所有 `.call("method_name", ...)`（與單引號變體），
  對照 godot/core/ 與 godot/ui/ 內所有 `func <name>(` 定義、標準 Godot 內建方法，
  以及高頻明確接收者（_session、_assets、polity_governance）之精確方法集合，
  攔截如 G42 P0 `can_establish_warehouse`（實為 `can_build_warehouse`）之拼寫錯誤。

判定規則：
  - 未受 `has_method("method_name")` 保護（同行或前 4 個非空行）之 `.call(...)`：
      * 不存在於全專案函式聯集與 Godot 內建方法 → HARD FAIL（exit 1）
      * 已知明確接收者（_session / _assets / pg*）且不存在於該類別 → HARD FAIL（exit 1）
  - 已受 `has_method("method_name")` 保護之可選鴨型掛鉤：
      * 若不存在於全專案聯集，僅列 WARN（不阻斷 CI，避免誤報）
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys
from typing import NamedTuple

FUNC_DEF_RE = re.compile(r"^\s*(?:static\s+)?func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", re.MULTILINE)
CALL_RE = re.compile(r'([A-Za-z_][A-Za-z0-9_\.\(\)]*)?\s*\.call\(\s*(["\'])([A-Za-z_][A-Za-z0-9_]*)\2')

# 常見 Godot Object / Node / Control / CanvasItem / Resource 方法白名單
GODOT_BUILTIN_METHODS: frozenset[str] = frozenset({
    "add_child",
    "call",
    "call_deferred",
    "connect",
    "disconnect",
    "emit_signal",
    "free",
    "get",
    "get_child",
    "get_child_count",
    "get_children",
    "get_class",
    "get_global_rect",
    "get_node",
    "get_node_or_null",
    "get_parent",
    "get_rect",
    "get_script",
    "get_tree",
    "get_viewport",
    "grab_focus",
    "has_method",
    "has_node",
    "hide",
    "is_connected",
    "is_inside_tree",
    "is_visible_in_tree",
    "queue_free",
    "queue_redraw",
    "release_focus",
    "remove_child",
    "reset_size",
    "set",
    "set_deferred",
    "show",
    "to_string",
})

TYPED_RECEIVER_SOURCES: tuple[tuple[str, str, tuple[str, ...]], ...] = (
    ("GameSession", "godot/ui/services/game_session.gd", ("_session",)),
    ("AssetProvider", "godot/ui/services/asset_provider.gd", ("_assets",)),
    (
        "PolityGovernance",
        "godot/core/world/polity_governance.gd",
        ("pg", "pg_wh", "pg_h", "pg_w", "pg_ws"),
    ),
)

GUARD_LOOKBACK_LINES = 4


class CallSite(NamedTuple):
    path: str
    line_no: int
    raw_receiver: str
    receiver: str
    method: str
    guarded: bool


def strip_comments_and_strings_preserving_call_args(line: str) -> str:
    """移除行尾 # 註解（保留引號字串內的 # 與 .call 參數原貌）。"""
    in_quote: str | None = None
    escaped = False
    out: list[str] = []
    for ch in line:
        if escaped:
            out.append(ch)
            escaped = False
            continue
        if in_quote is not None:
            out.append(ch)
            if ch == "\\":
                escaped = True
            elif ch == in_quote:
                in_quote = None
            continue
        if ch in ('"', "'"):
            in_quote = ch
            out.append(ch)
        elif ch == "#":
            break
        else:
            out.append(ch)
    return "".join(out)


def _normalize_receiver(raw_recv: str) -> str:
    # 剝除前導轉型包裹，例如 String(_session -> _session, int((pg -> pg
    return re.sub(r"^(?:[A-Za-z_][A-Za-z0-9_]*\()*", "", raw_recv.strip())


def _is_inside_outer_string(line: str, match_start: int) -> bool:
    """確認匹配到的 .call( 不是位於外層字串字面值之內。"""
    in_quote: str | None = None
    escaped = False
    for idx, ch in enumerate(line[:match_start]):
        if escaped:
            escaped = False
            continue
        if in_quote is not None:
            if ch == "\\":
                escaped = True
            elif ch == in_quote:
                in_quote = None
        elif ch in ('"', "'"):
            in_quote = ch
    return in_quote is not None


def _is_guarded_by_has_method(lines: list[str], line_idx: int, method: str) -> bool:
    guard_pat = re.compile(rf'\.has_method\(\s*(["\']){re.escape(method)}\1\s*\)')
    start = max(0, line_idx - GUARD_LOOKBACK_LINES)
    non_empty_checked = 0
    for j in range(line_idx, start - 1, -1):
        code = strip_comments_and_strings_preserving_call_args(lines[j])
        if j != line_idx and not code.strip():
            continue
        if guard_pat.search(code):
            return True
        if j != line_idx:
            non_empty_checked += 1
            if non_empty_checked >= GUARD_LOOKBACK_LINES:
                break
    return False


def collect_method_defs(repo_root: pathlib.Path, dirs: tuple[str, ...]) -> set[str]:
    defs: set[str] = set()
    for rel_dir in dirs:
        base = repo_root / rel_dir
        if not base.is_dir():
            continue
        for gd in sorted(base.rglob("*.gd")):
            txt = gd.read_text(encoding="utf-8")
            defs.update(FUNC_DEF_RE.findall(txt))
    return defs


def scan_dynamic_calls(repo_root: pathlib.Path, ui_subdir: str = "godot/ui") -> tuple[list[CallSite], list[str], list[str]]:
    global_defs = collect_method_defs(repo_root, ("godot/core", "godot/ui")) | GODOT_BUILTIN_METHODS
    receiver_defs: list[tuple[str, tuple[str, ...], set[str]]] = []
    for cls_name, rel_file, names in TYPED_RECEIVER_SOURCES:
        fp = repo_root / rel_file
        if fp.is_file():
            defs = set(FUNC_DEF_RE.findall(fp.read_text(encoding="utf-8"))) | GODOT_BUILTIN_METHODS
            receiver_defs.append((cls_name, names, defs))

    sites: list[CallSite] = []
    errors: list[str] = []
    warnings: list[str] = []

    ui_dir = repo_root / ui_subdir
    for gd in sorted(ui_dir.rglob("*.gd")):
        rel_path = gd.relative_to(repo_root).as_posix()
        lines = gd.read_text(encoding="utf-8").splitlines()
        for idx, raw_line in enumerate(lines):
            code = strip_comments_and_strings_preserving_call_args(raw_line)
            if ".call(" not in code:
                continue
            for m in CALL_RE.finditer(code):
                if _is_inside_outer_string(code, m.start()):
                    continue
                raw_recv = (m.group(1) or "").strip()
                recv = _normalize_receiver(raw_recv)
                method = m.group(3)
                guarded = _is_guarded_by_has_method(lines, idx, method)
                site = CallSite(
                    path=rel_path,
                    line_no=idx + 1,
                    raw_receiver=raw_recv,
                    receiver=recv,
                    method=method,
                    guarded=guarded,
                )
                sites.append(site)

                if method not in global_defs:
                    if guarded:
                        warnings.append(
                            f"[WARN] {rel_path}:{idx + 1} guarded optional hook `{recv}.call(\"{method}\")` "
                            "not found in godot/core or godot/ui"
                        )
                    else:
                        errors.append(
                            f"[FAIL] {rel_path}:{idx + 1} unguarded `{recv}.call(\"{method}\")` "
                            "does not exist in godot/core, godot/ui, or Godot builtins"
                        )
                    continue

                if not guarded:
                    for cls_name, names, cls_defs in receiver_defs:
                        is_match = recv in names or (
                            cls_name == "PolityGovernance" and "polity_governance()" in raw_recv
                        )
                        if is_match and method not in cls_defs:
                            errors.append(
                                f"[FAIL] {rel_path}:{idx + 1} receiver `{recv}` ({cls_name}) "
                                f"has no method `{method}`"
                            )

    return sites, errors, warnings


def run_self_test() -> int:
    import tempfile

    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        (root / "godot" / "core" / "world").mkdir(parents=True)
        (root / "godot" / "ui" / "services").mkdir(parents=True)
        (root / "godot" / "core" / "world" / "polity_governance.gd").write_text(
            "func can_build_warehouse(city_id):\n\tpass\n", encoding="utf-8"
        )
        (root / "godot" / "ui" / "services" / "game_session.gd").write_text(
            "func valid_helper():\n\tpass\n", encoding="utf-8"
        )
        (root / "godot" / "ui" / "services" / "asset_provider.gd").write_text(
            "func get_texture(k):\n\tpass\n", encoding="utf-8"
        )
        # 1. Valid call + guarded optional hook -> PASS
        sample_ok = root / "godot" / "ui" / "sample_ok.gd"
        sample_ok.write_text(
            'func t(pg_wh, opt):\n'
            '\tpg_wh.call("can_build_warehouse", "hk")\n'
            '\tif opt.has_method("optional_hook"):\n'
            '\t\topt.call("optional_hook")\n'
            '\t# comment .call("ghost_in_comment")\n',
            encoding="utf-8",
        )
        _, errs_ok, warns_ok = scan_dynamic_calls(root)
        assert not errs_ok, f"Expected 0 errors on valid sample, got {errs_ok}"
        assert len(warns_ok) == 1, f"Expected 1 warning for optional_hook, got {warns_ok}"

        # 2. G42 P0 typo -> MUST FAIL
        sample_bad = root / "godot" / "ui" / "sample_bad.gd"
        sample_bad.write_text(
            'func t(pg_wh):\n\tpg_wh.call("can_establish_warehouse", "hk")\n',
            encoding="utf-8",
        )
        _, errs_bad, _ = scan_dynamic_calls(root)
        assert len(errs_bad) == 1 and "can_establish_warehouse" in errs_bad[0], (
            f"Expected typo failure, got {errs_bad}"
        )
        sample_bad.unlink()

        # 3. Wrong typed receiver (_session calling a PolityGovernance method) -> MUST FAIL
        sample_wrong_recv = root / "godot" / "ui" / "sample_wrong_recv.gd"
        sample_wrong_recv.write_text(
            'func t(_session):\n\t_session.call("can_build_warehouse", "hk")\n',
            encoding="utf-8",
        )
        _, errs_recv, _ = scan_dynamic_calls(root)
        assert len(errs_recv) == 1 and "GameSession" in errs_recv[0], (
            f"Expected typed-receiver mismatch failure, got {errs_recv}"
        )

    print("check_gdscript_dynamic_calls self-test: PASS")
    return 0


def main() -> int:
    default_root = pathlib.Path(__file__).resolve().parent.parent.parent
    parser = argparse.ArgumentParser(description="《白銀世紀》GDScript 動態 .call() 靜態存在性檢查")
    parser.add_argument("--repo-root", type=pathlib.Path, default=default_root)
    parser.add_argument("--self-test", action="store_true", help="執行合成用例自我驗證")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    sites, errors, warnings = scan_dynamic_calls(args.repo_root.resolve())
    for w in warnings:
        print(w)
    for e in errors:
        print(e, file=sys.stderr)

    print(
        f"GDScript dynamic .call() check: scanned={len(sites)} "
        f"warnings={len(warnings)} errors={len(errors)}"
    )
    if errors:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
