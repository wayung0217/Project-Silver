#!/usr/bin/env python3
"""《白銀世紀》雲端視覺 CI 繁體中文成績單匯總與 PNG 真實像素尺寸斷言工具。

用途：
  1. 獨立讀取 snapshots 目錄內全部 *.png，解析檔名預期 <W>x<H>，嚴格斷言真實像素寬高相符；
  2. 彙整 xray_summary.json、lint_summary.json（及選配 audit_summary.json、stress_summary.json）；
  3. 輸出結構清晰的繁體中文 Markdown 報表（可直接寫入 $GITHUB_STEP_SUMMARY），
     若有任一失敗立即置頂列出違規場景、指標與具體節點座標，底部附全場景摺疊明細表。
"""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Any

from PIL import Image

SNAP_NAME_RE = re.compile(r"^(?P<scene>.+)_(?P<w>\d+)x(?P<h>\d+)_(?P<state>[^.]+)\.png$")


def _load_json(path: Path | None) -> dict[str, Any] | None:
    if path is None or not path.is_file():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def _check_png_dimensions(snapshots_dir: Path) -> tuple[int, list[dict[str, Any]]]:
    pngs = sorted(snapshots_dir.glob("*.png"))
    mismatches: list[dict[str, Any]] = []
    for p in pngs:
        m = SNAP_NAME_RE.match(p.name)
        if not m:
            mismatches.append({
                "snapshot": p.name,
                "reason": "檔名不符合 <scene>_<W>x<H>_<state>.png",
                "expected": "—",
                "actual": "—",
            })
            continue
        exp_w = int(m.group("w"))
        exp_h = int(m.group("h"))
        with Image.open(p) as im:
            act_w, act_h = im.size
        if act_w != exp_w or act_h != exp_h:
            mismatches.append({
                "snapshot": p.name,
                "scene": m.group("scene"),
                "state": m.group("state"),
                "reason": "PNG 真實像素尺寸不符預期",
                "expected": f"{exp_w}×{exp_h}",
                "actual": f"{act_w}×{act_h}",
            })
    return len(pngs), mismatches


def _collect_xray_detail(xr_row: dict[str, Any] | None) -> list[str]:
    if not xr_row:
        return []
    parts: list[str] = []
    for key, label in (
        ("breaches", "越界"),
        ("overlaps", "重疊"),
        ("clips", "裁切"),
        ("viewport_overflows", "溢位"),
    ):
        items = xr_row.get(key) or []
        if not items:
            continue
        samples: list[str] = []
        for it in items[:2]:
            if isinstance(it, dict):
                nm = it.get("node") or it.get("name") or f"{it.get('a', '')}/{it.get('b', '')}"
                rect = it.get("rect") or it.get("node_rect") or ""
                samples.append(f"`{nm}`" + (f" {rect}" if rect else ""))
            else:
                samples.append(str(it))
        extra = f"（+{len(items) - 2}）" if len(items) > 2 else ""
        parts.append(f"{label} {len(items)}：" + "、".join(samples) + extra)
    return parts


def _collect_lint_detail(lr: dict[str, Any]) -> list[str]:
    parts: list[str] = []
    ty = lr.get("typography") or {}
    if float(ty.get("min_contrast", 99.0)) < 4.5 or int(ty.get("small_font_count", 0)) > 0:
        low_s = ty.get("low_contrast_samples") or []
        node_str = ""
        if low_s:
            s0 = low_s[0]
            node_str = f" `{s0.get('node', '')}` ({s0.get('ratio', '')}:1)"
        parts.append(
            f"最低對比 {float(ty.get('min_contrast', 0.0)):.2f}:1"
            + (f"／過小字 {ty.get('small_font_count')}" if int(ty.get("small_font_count", 0)) > 0 else "")
            + node_str
        )
    if not lr.get("palette_ok", True):
        pal = lr.get("palette") or {}
        parts.append(f"偏色 {float(pal.get('off_palette_pct', 0.0)):.2f}%")
    fw = lr.get("flat_web") or {}
    if (
        int(fw.get("large_zero_grad_flat_blocks", 0)) > 0
        or int(fw.get("flat_black_header_blocks", 0)) > 0
        or int(fw.get("kv_list_gt3_count", 0)) > 0
        or int(fw.get("option_button_count", 0)) > 0
    ):
        parts.append(
            f"扁平 {fw.get('large_zero_grad_flat_blocks', 0)}"
            f"(黑表頭 {fw.get('flat_black_header_blocks', 0)})"
            f"/Opt {fw.get('option_button_count', 0)}"
            f"/KV>3 {fw.get('kv_list_gt3_count', 0)}"
        )
    if int(lr.get("blacklist_hit_count", 0)) > 0:
        hits = lr.get("blacklist_hits") or []
        sample_hits = "、".join(
            f"`{h.get('term') or h.get('pattern') or h}`" if isinstance(h, dict) else f"`{h}`"
            for h in hits[:3]
        )
        parts.append(f"黑名單 {lr.get('blacklist_hit_count')}：{sample_hits}")
    return parts


def build_summary_markdown(
    snapshots_dir: Path,
    xray: dict[str, Any],
    lint: dict[str, Any],
    audit: dict[str, Any] | None,
    stress: dict[str, Any] | None,
    png_count: int,
    dim_mismatches: list[dict[str, Any]],
) -> tuple[str, bool]:
    snap_total = int(lint.get("snapshot_count", 0))
    pass_cnt = int(lint.get("pass_count", 0))
    fail_cnt = int(lint.get("fail_count", 0))
    xr_defects = (
        int(xray.get("total_breaches", 0))
        + int(xray.get("total_overlaps", 0))
        + int(xray.get("total_clips", 0))
        + int(xray.get("total_viewport_overflows", 0))
    )
    flat_tot = int(lint.get("total_flat_blocks", 0))
    dark_hdr_tot = int(lint.get("total_dark_headers", 0))
    bl_tot = int(lint.get("total_blacklist_hits", 0))
    kv_tot = int(lint.get("total_kv_gt3", 0))

    lint_results: list[dict[str, Any]] = lint.get("results") or []
    ws_warn_rows: list[str] = []
    for lr in lint_results:
        if not lr.get("whitespace_ok", True):
            ws_warn_rows.append(
                f"| `{lr.get('scene', '—')}` | `{lr.get('resolution', '—')}` | `{lr.get('state', '—')}` "
                f"| WARN | 留白率 {float(lr.get('whitespace_pct', 0.0)):.1f}%（建議區間 {lr.get('whitespace_band', '')}） |"
            )
    ws_warn_tot = int(lint.get("total_whitespace_warnings", len(ws_warn_rows)))

    xray_by_name: dict[str, dict[str, Any]] = {
        str(r.get("snapshot", "")): r for r in (xray.get("results") or [])
    }

    all_ok = (
        snap_total > 0
        and png_count == snap_total
        and len(dim_mismatches) == 0
        and xr_defects == 0
        and fail_cnt == 0
    )

    ws_vals = [float(r.get("whitespace_pct", 0.0)) for r in lint_results]
    ct_vals = [float((r.get("typography") or {}).get("min_contrast", 0.0)) for r in lint_results]
    ws_range = f"{min(ws_vals):.1f}% ～ {max(ws_vals):.1f}%" if ws_vals else "—"
    ct_range = f"{min(ct_vals):.2f}:1 ～ {max(ct_vals):.2f}:1" if ct_vals else "—"

    dim_ok_cnt = png_count - len(dim_mismatches)
    icon = "✅" if all_ok else "❌"
    verdict = "全數通過（GREEN）" if all_ok else "存在違規（RED）"

    lines: list[str] = [
        f"## {icon} 雲端視覺大滿貫體檢報告 — {verdict}",
        "",
        "| 核心指標 | 結果 |",
        "|---|---|",
        f"| 快照通過率 | **{pass_cnt} / {snap_total} PASS**（失敗 `{fail_cnt}`｜留白 WARN `{ws_warn_tot}`） |",
        f"| PNG 真實像素尺寸斷言 | **{dim_ok_cnt} / {png_count} 相符**（異常 `{len(dim_mismatches)}`） |",
        f"| X 光幾何缺陷（越界/重疊/裁切/溢位） | `{xr_defects}` |",
        f"| 扁平塊（黑表頭） / 黑名單 / KV>3 | `{flat_tot} ({dark_hdr_tot})` / `{bl_tot}` / `{kv_tot}` |",
        f"| 留白率範圍（僅提醒不阻斷） | `{ws_range}` |",
        f"| 最低對比度範圍（門檻 >= 4.50:1） | `{ct_range}` |",
    ]

    if audit is not None:
        a_info = audit.get("assets") or {}
        fringe = a_info.get("white_fringe_warnings") or []
        lines.append(
            f"| 正式美術資產審計 | **{a_info.get('total_png_count', '—')}** 張 PNG ｜ 慘白殘邊 `{len(fringe)}` |"
        )
    if stress is not None:
        lines.append(
            f"| 九宮格／三宮格壓力表 | **{stress.get('rendered_count', '—')}** 張已渲染 ｜ 待匯入/缺檔 `{stress.get('pending_or_missing_count', '—')}` |"
        )
    lines.append("")

    # 失敗置頂醒目表
    fail_rows: list[str] = []
    for mm in dim_mismatches:
        fail_rows.append(
            f"| `{mm.get('scene', '—')}` | `{mm.get('expected', '—')}` | `{mm.get('state', '—')}` "
            f"| {mm['reason']}（實測 `{mm['actual']}`） | `{mm['snapshot']}` |"
        )
    for lr in lint_results:
        sname = str(lr.get("snapshot", ""))
        xr_row = xray_by_name.get(sname)
        xr_ok = bool(lr.get("xray_geometry_ok", True))
        if lr.get("overall") == "PASS" and xr_ok:
            continue
        reasons = _collect_xray_detail(xr_row) + _collect_lint_detail(lr)
        if not lr.get("whitespace_ok", True):
            reasons.append(f"（併記 WARN）留白率 {float(lr.get('whitespace_pct', 0.0)):.1f}%（建議區間 {lr.get('whitespace_band', '')}）")
        reason_txt = "；".join(reasons) if reasons else "未詳列違規細節"
        fail_rows.append(
            f"| `{lr.get('scene', '—')}` | `{lr.get('resolution', '—')}` | `{lr.get('state', '—')}` "
            f"| {lr.get('overall', 'FAIL')} | {reason_txt} |"
        )

    if fail_rows:
        lines.extend([
            "### ❌ 失敗與違規項目清單（請優先排查）",
            "",
            "| 場景 | 解析度 | 狀態 | 判定 / 類型 | 違規指標與具體節點 |",
            "|---|---|---|---|---|",
            *fail_rows,
            "",
        ])
    elif snap_total == 0:
        lines.extend([
            "### ❌ 未偵測到任何快照結果",
            "",
            f"目錄 `{snapshots_dir}` 內無可檢核之快照或報表為空。",
            "",
        ])

    if ws_warn_rows:
        lines.extend([
            f"<details><summary>⚠️ 留白率提醒清單（{len(ws_warn_rows)} 筆，WARN 不阻斷 CI）</summary>",
            "",
            "| 場景 | 解析度 | 狀態 | 等級 | 說明 |",
            "|---|---|---|---|---|",
            *ws_warn_rows,
            "",
            "</details>",
            "",
        ])

    # 全場景摺疊明細表
    lines.extend([
        f"<details><summary>展開全場景明細表（{len(lint_results)} 張快照）</summary>",
        "",
        "| 快照 | 留白率 | 最低對比 | 偏色% | 扁平(黑表頭)/Opt/KV | 黑名單 | X光 | 總判 |",
        "|---|---:|---:|---:|---:|---:|---|---|",
    ])
    for lr in lint_results:
        sc = lr.get("scorecard_6q") or {}
        yn = sum(1 for v in sc.values() if v == "YES")
        fw = lr.get("flat_web") or {}
        pal = lr.get("palette") or {}
        ty = lr.get("typography") or {}
        xr_flag = "OK" if lr.get("xray_geometry_ok", True) else "RED"
        lines.append(
            f"| `{lr.get('snapshot', '')}` | {float(lr.get('whitespace_pct', 0.0)):.1f}% "
            f"| {float(ty.get('min_contrast', 0.0)):.2f}:1 | {float(pal.get('off_palette_pct', 0.0)):.2f}% "
            f"| {fw.get('large_zero_grad_flat_blocks', 0)}({fw.get('flat_black_header_blocks', 0)})/"
            f"{fw.get('option_button_count', 0)}/{fw.get('kv_list_gt3_count', 0)} "
            f"| {lr.get('blacklist_hit_count', 0)} | {xr_flag} | {lr.get('overall', '?')} ({yn}/6) |"
        )
    lines.extend(["", "</details>", ""])
    return "\n".join(lines), all_ok


def main() -> int:
    parser = argparse.ArgumentParser(description="《白銀世紀》雲端視覺 CI 報表匯總與尺寸斷言工具")
    parser.add_argument("--snapshots-dir", type=Path, required=True, help="快照 PNG 目錄")
    parser.add_argument("--xray-summary", type=Path, required=True, help="xray_summary.json 路徑")
    parser.add_argument("--lint-summary", type=Path, required=True, help="lint_summary.json 路徑")
    parser.add_argument("--audit-summary", type=Path, default=None, help="選配 audit_summary.json 路徑")
    parser.add_argument("--stress-summary", type=Path, default=None, help="選配 stress_summary.json 路徑")
    parser.add_argument("--out-md", type=Path, default=None, help="輸出/附加 Markdown 報表路徑")
    parser.add_argument("--enforce", action="store_true", help="有任一尺寸異常、X光違規或 FAIL 時回傳退出碼 1")
    args = parser.parse_args()

    png_count, dim_mismatches = _check_png_dimensions(args.snapshots_dir)
    xray = _load_json(args.xray_summary) or {
        "snapshot_count": 0,
        "total_breaches": 0,
        "total_overlaps": 0,
        "total_clips": 0,
        "total_viewport_overflows": 0,
        "results": [],
    }
    lint = _load_json(args.lint_summary) or {
        "snapshot_count": 0,
        "pass_count": 0,
        "fail_count": 0,
        "total_blacklist_hits": 0,
        "total_flat_blocks": 0,
        "total_dark_headers": 0,
        "total_kv_gt3": 0,
        "results": [],
    }
    audit = _load_json(args.audit_summary)
    stress = _load_json(args.stress_summary)

    md_text, all_ok = build_summary_markdown(
        args.snapshots_dir, xray, lint, audit, stress, png_count, dim_mismatches
    )

    if args.out_md is not None:
        args.out_md.parent.mkdir(parents=True, exist_ok=True)
        with args.out_md.open("a", encoding="utf-8") as fh:
            fh.write(md_text + "\n")

    print(
        f"[CI-Visual-Summary] ok={all_ok} pass={lint.get('pass_count', 0)}/{lint.get('snapshot_count', 0)} "
        f"pngs={png_count} dim_mismatches={len(dim_mismatches)}"
    )
    if args.enforce and not all_ok:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
