#!/usr/bin/env python3
"""《白銀世紀》全庫潔癖與孤兒審計工具（純標準庫，支援 --check 供 CI 重用）。

檢查項目：
1. PNG 與 ui_theme_palette.json 雙向 1:1 對帳（missing == []、orphans == []），
   並偵測完全未被程式碼／設定／Manifest 引用（且非動態前綴資源）之孤兒 PNG。
2. 無主 .import（對應主檔不存在）與全庫 0 個 .uid 垃圾檔。
3. 版控內無殘留 *.bak、*.orig、*.tmp、artifacts/ 或暫存垃圾檔。
4. data/、godot/config/、godot/ui/config/ 下全部 JSON 維持零浮點數。
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import Any

# 允許透過前綴或分類動態組名載入的資源前綴（避免誤判正式資產為孤兒）
DYNAMIC_KEY_PREFIXES: tuple[str, ...] = (
    "City_Ming_",
    "UI_EXT_",
    "UI_Icon_",
    "UI_Seal_",
    "UI_Crest_",
    "UI_Emblem_",
    "UI_Empty_Vignette_",
    "UI_Card_Naval_Ship_",
    "UI_Ship_",
    "Good_",
    "Port_",
    "Ship_",
    "Naval_",
    "Sea_",
    "VFX_",
    "foam_",
    "worker_",
    "prop_",
)
DYNAMIC_REL_PREFIXES: tuple[str, ...] = (
    "Goods/Icon_Good_",
    "Ships/",
)

FORBIDDEN_EXTS: tuple[str, ...] = (".bak", ".orig", ".tmp", ".rej", ".swp")
FORBIDDEN_PREFIXES: tuple[str, ...] = ("artifacts/", "tmp/")
JSON_SCAN_DIRS: tuple[str, ...] = ("data", "godot/config", "godot/ui/config")


def _find_repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def _check_json_no_floats(obj: Any, path: str, out: list[str]) -> None:
    if isinstance(obj, float):
        out.append(f"{path}={obj!r}")
    elif isinstance(obj, dict):
        for k, v in obj.items():
            _check_json_no_floats(v, f"{path}.{k}", out)
    elif isinstance(obj, list):
        for idx, v in enumerate(obj):
            _check_json_no_floats(v, f"{path}[{idx}]", out)


def _git_tracked_files(root: Path) -> list[str]:
    proc = subprocess.run(
        ["git", "ls-files"],
        cwd=str(root),
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return []
    return [line.strip() for line in proc.stdout.splitlines() if line.strip()]


def _collect_reference_corpus(root: Path) -> str:
    chunks: list[str] = []
    exts = {".gd", ".tscn", ".tres", ".json", ".py", ".sh", ".cfg", ".godot"}
    for sub in ("godot", "src", "scripts", "tools", "data"):
        base = root / sub
        if not base.exists():
            continue
        for p in base.rglob("*"):
            if not p.is_file() or p.suffix not in exts:
                continue
            if p.name == "ui_theme_palette.json":
                continue
            if "godot/tests/golden" in p.as_posix():
                continue
            try:
                chunks.append(p.read_text(encoding="utf-8", errors="ignore"))
            except OSError:
                continue
    return "\n".join(chunks)


def run_audit(root: Path) -> dict[str, Any]:
    art_dir = root / "godot/assets/art"
    pal_path = root / "godot/ui/config/ui_theme_palette.json"
    pal_data = json.loads(pal_path.read_text(encoding="utf-8"))
    assets: list[dict[str, Any]] = list(pal_data.get("assets", []))

    disk_pngs: set[str] = {
        p.relative_to(art_dir).as_posix()
        for p in art_dir.rglob("*.png")
        if p.is_file()
    }
    pal_pngs: dict[str, dict[str, Any]] = {}
    duplicate_palette_keys: list[str] = []
    seen_keys: set[str] = set()
    for entry in assets:
        key = str(entry.get("key", ""))
        if key in seen_keys:
            duplicate_palette_keys.append(key)
        seen_keys.add(key)
        rel = f"{entry.get('subdir', '')}/{entry.get('filename', '')}"
        pal_pngs[rel] = entry

    missing_on_disk = sorted(set(pal_pngs.keys()) - disk_pngs)
    unregistered_on_disk = sorted(disk_pngs - set(pal_pngs.keys()))

    # 檢查完全未被引用且非動態前綴之孤兒 PNG
    corpus = _collect_reference_corpus(root)
    unreferenced_static: list[str] = []
    for rel, entry in sorted(pal_pngs.items()):
        key = str(entry.get("key", ""))
        fname = str(entry.get("filename", ""))
        stem = Path(fname).stem
        aliases = [str(a) for a in entry.get("aliases", [])]
        if any(key.startswith(pfx) or stem.startswith(pfx) for pfx in DYNAMIC_KEY_PREFIXES):
            continue
        if any(rel.startswith(pfx) for pfx in DYNAMIC_REL_PREFIXES):
            continue
        candidates = [key, fname, stem, *aliases]
        if not any(c and c in corpus for c in candidates):
            unreferenced_static.append(rel)

    # 檢查無主 .import 與 .uid
    orphan_imports: list[str] = []
    uid_files: list[str] = []
    for p in root.rglob("*"):
        if ".git" in p.parts:
            continue
        if not p.is_file():
            continue
        rel = p.relative_to(root).as_posix()
        if p.suffix == ".import":
            target = p.with_suffix("")
            if not target.exists():
                orphan_imports.append(rel)
        elif p.suffix == ".uid":
            uid_files.append(rel)

    # 檢查版控暫存／備份檔
    tracked = _git_tracked_files(root)
    junk_tracked: list[str] = []
    for rel in tracked:
        if any(rel.startswith(pfx) for pfx in FORBIDDEN_PREFIXES):
            junk_tracked.append(rel)
        elif rel.lower().endswith(FORBIDDEN_EXTS):
            junk_tracked.append(rel)

    # 檢查 JSON 零浮點數
    json_float_hits: list[str] = []
    json_checked = 0
    for sub in JSON_SCAN_DIRS:
        base = root / sub
        if not base.exists():
            continue
        for jp in sorted(base.rglob("*.json")):
            json_checked += 1
            try:
                parsed = json.loads(jp.read_text(encoding="utf-8"))
            except Exception as exc:
                json_float_hits.append(f"{jp.relative_to(root).as_posix()}: PARSE_ERROR {exc}")
                continue
            hits: list[str] = []
            _check_json_no_floats(parsed, "$", hits)
            for h in hits[:5]:
                json_float_hits.append(f"{jp.relative_to(root).as_posix()}: {h}")

    ok = (
        not missing_on_disk
        and not unregistered_on_disk
        and not duplicate_palette_keys
        and not unreferenced_static
        and not orphan_imports
        and not uid_files
        and not junk_tracked
        and not json_float_hits
    )
    return {
        "ok": ok,
        "disk_png_count": len(disk_pngs),
        "palette_asset_count": len(assets),
        "missing_on_disk": missing_on_disk,
        "unregistered_on_disk": unregistered_on_disk,
        "duplicate_palette_keys": duplicate_palette_keys,
        "unreferenced_static_candidates": unreferenced_static,
        "orphan_imports": orphan_imports,
        "uid_files": uid_files,
        "junk_tracked": junk_tracked,
        "json_checked": json_checked,
        "json_float_hits": json_float_hits,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Project-Silver 全庫潔癖與孤兒審計工具")
    parser.add_argument("--check", action="store_true", help="有任何問題即回傳非零結束碼")
    parser.add_argument("--json", action="store_true", help="以 JSON 格式輸出結果")
    args = parser.parse_args(argv)

    root = _find_repo_root()
    report = run_audit(root)

    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        status = "PASS" if report["ok"] else "FAIL"
        print(f"[repo_hygiene_and_orphan_audit] {status}")
        print(f"  disk_png_count={report['disk_png_count']} palette_asset_count={report['palette_asset_count']}")
        print(f"  missing_on_disk={len(report['missing_on_disk'])} unregistered_on_disk={len(report['unregistered_on_disk'])} dup_keys={len(report['duplicate_palette_keys'])}")
        print(f"  unreferenced_static_candidates={len(report['unreferenced_static_candidates'])}")
        print(f"  orphan_imports={len(report['orphan_imports'])} uid_files={len(report['uid_files'])} junk_tracked={len(report['junk_tracked'])}")
        print(f"  json_checked={report['json_checked']} json_float_hits={len(report['json_float_hits'])}")
        for field in (
            "missing_on_disk",
            "unregistered_on_disk",
            "duplicate_palette_keys",
            "unreferenced_static_candidates",
            "orphan_imports",
            "uid_files",
            "junk_tracked",
            "json_float_hits",
        ):
            items = report[field]
            if items:
                print(f"  -- {field} ({len(items)}) --")
                for item in items[:50]:
                    print(f"     {item}")

    if args.check and not report["ok"]:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
