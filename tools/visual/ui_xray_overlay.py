#!/usr/bin/env python3
"""《白銀世紀》UI「X 光紅線」除錯疊圖器（工具二）。

用途：
讀取 ui_snapshot_runner.gd 產出的 <scene>_<res>_<state>.png + .json 與
godot/ui/config/ui_frame_specs.json，把四類幾何診斷與間距標尺直接疊繪至截圖上：
  - 亮綠框：頂層面板（主彈窗／右側欄／頂欄／港口浮窗）扣除 safe_inset 後的合法安全區
  - 紅塊＋粗紅框＋標籤：
      1. SAFE_INSET_BREACH（非 ui_decorative 子節點越出外框安全區）
      2. SIBLING_OVERLAP（同容器可見互動兄弟節點兩兩重疊，容差面積 > 1px）
      3. TEXT_OR_MIN_CLIP（Label/Button size < min_size - 1px，或 ScrollContainer 裁切末列文字過半）
      4. VIEWPORT_OVERFLOW（頂層面板超出視口，或主彈窗壓到右側未壓暗常駐欄）
  - 黃色虛線與像素標尺：主要 VBox/HBox 相鄰可見區塊間距（對照 4~6 / 10~12 / 20~24 階梯）

範例：
    python3 tools/visual/ui_xray_overlay.py --snapshots-dir artifacts/ui_snapshots --out-dir artifacts/ui_xray
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

from PIL import Image, ImageDraw, ImageFont

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
FONT_CANDIDATES = [
    str(REPO_ROOT / "godot" / "assets" / "fonts" / "MingTradeKai-Regular.ttf"),
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc",
    "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
]

INTERACTIVE_CLASSES = {
    "Button",
    "OptionButton",
    "CheckBox",
    "CheckButton",
    "LineEdit",
    "TextEdit",
    "HSlider",
    "VSlider",
    "SpinBox",
    "TabBar",
}


def load_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for fp in FONT_CANDIDATES:
        if Path(fp).is_file():
            try:
                return ImageFont.truetype(fp, size=size)
            except OSError:
                continue
    return ImageFont.load_default()


def rect_tuple(r: dict[str, Any], sx: float = 1.0, sy: float = 1.0) -> tuple[float, float, float, float]:
    x = float(r.get("x", 0.0)) * sx
    y = float(r.get("y", 0.0)) * sy
    w = float(r.get("w", 0.0)) * sx
    h = float(r.get("h", 0.0)) * sy
    return (x, y, x + w, y + h)


def intersect_area(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix0 = max(a[0], b[0])
    iy0 = max(a[1], b[1])
    ix1 = min(a[2], b[2])
    iy1 = min(a[3], b[3])
    if ix1 <= ix0 or iy1 <= iy0:
        return 0.0
    return (ix1 - ix0) * (iy1 - iy0)


def is_decorative(ctrl: dict[str, Any]) -> bool:
    return "ui_decorative" in ctrl.get("groups", [])


def find_safe_inset_for_panel(ctrl: dict[str, Any], frame_specs: dict[str, Any]) -> list[int]:
    role = ctrl.get("panel_role", "")
    frames = frame_specs.get("frames", {})
    if role == "top_hud_bar":
        return frames.get("UI_HUD_TopBar_Base", {}).get("safe_inset", [20, 10, 20, 10])
    # 其餘主面板／側欄／浮窗優先依 StyleBox 貼圖匹配
    sb = ctrl.get("stylebox_info", {}).get("panel", {})
    tex = str(sb.get("texture_path", ""))
    if "UI_Panel_Sidebar_Fleet" in tex:
        return frames.get("UI_Panel_Sidebar_Fleet", {}).get("safe_inset", [30, 30, 30, 30])
    if "UI_Chart_PaperGrid_Frame" in tex:
        return frames.get("UI_Chart_PaperGrid_Frame", {}).get("safe_inset", [28, 28, 28, 28])
    if "UI_Panel_Drawer_Main" in tex or role in ("modal_frame", "fleet_sidebar", "main_menu_card"):
        return frames.get("UI_Panel_Drawer_Main", {}).get("safe_inset", [34, 34, 34, 34])
    if role == "port_popup":
        return [18, 18, 18, 18]
    return [12, 12, 12, 12]


def analyze_snapshot(
    png_path: Path,
    json_path: Path,
    frame_specs: dict[str, Any],
    out_png_path: Path,
) -> dict[str, Any]:
    data = json.loads(json_path.read_text(encoding="utf-8"))
    img = Image.open(png_path).convert("RGBA")
    iw, ih = img.size
    log_sz = data.get("logical_viewport_size", data.get("captured_image_size", {"w": iw, "h": ih}))
    lw = float(log_sz.get("w", iw))
    lh = float(log_sz.get("h", ih))
    sx = iw / lw if lw > 0 else 1.0
    sy = ih / lh if lh > 0 else 1.0

    controls: list[dict[str, Any]] = data.get("controls", [])
    by_path: dict[str, dict[str, Any]] = {c["path"]: c for c in controls}
    children_map: dict[str, list[dict[str, Any]]] = {}
    for c in controls:
        pp = c.get("parent_path", "")
        if pp:
            children_map.setdefault(pp, []).append(c)

    overlay = Image.new("RGBA", (iw, ih), (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay, "RGBA")
    f_tag = load_font(12)
    f_hdr = load_font(16)

    breaches: list[dict[str, Any]] = []
    overlaps: list[dict[str, Any]] = []
    clips: list[dict[str, Any]] = []
    vp_overflows: list[dict[str, Any]] = []
    spacing_samples: list[dict[str, Any]] = []

    # 1. 頂層面板安全區（綠框）與視口溢位／SAFE_INSET_BREACH 檢查
    panels = [c for c in controls if c.get("panel_role")]
    sidebar_ctrl = next((c for c in panels if c.get("panel_role") == "fleet_sidebar"), None)

    for p in panels:
        role = p["panel_role"]
        pr = rect_tuple(p["global_rect"], 1.0, 1.0)
        pr_px = rect_tuple(p["global_rect"], sx, sy)
        # VIEWPORT_OVERFLOW
        if pr[0] < -1.0 or pr[1] < -1.0 or pr[2] > lw + 1.0 or pr[3] > lh + 1.0:
            vp_overflows.append({
                "panel": p["name"],
                "role": role,
                "rect": p["global_rect"],
                "reason": "exceeds_viewport",
            })
            draw.rectangle(pr_px, fill=(255, 40, 40, 40), outline=(255, 30, 30, 240), width=4)
            draw.text((pr_px[0] + 6, max(2, pr_px[1] + 4)), f"VP_OVERFLOW:{p['name']}", fill=(255, 80, 80, 255), font=f_tag)

        # 排除大彈窗直接遮擋未壓暗右側欄
        if role == "modal_frame" and sidebar_ctrl is not None:
            sr = rect_tuple(sidebar_ctrl["global_rect"], 1.0, 1.0)
            if pr[2] > sr[0] + 1.0 and pr[0] < sr[2] - 1.0:
                vp_overflows.append({
                    "panel": p["name"],
                    "role": role,
                    "rect": p["global_rect"],
                    "reason": "overlaps_fleet_sidebar",
                })

        inset = find_safe_inset_for_panel(p, frame_specs)
        # 繪製亮綠安全區框
        il, it, ir, ib = (float(v) for v in inset)
        safe_l = (pr[0] + il, pr[1] + it, pr[2] - ir, pr[3] - ib)
        safe_px = (safe_l[0] * sx, safe_l[1] * sy, safe_l[2] * sx, safe_l[3] * sy)
        draw.rectangle(safe_px, outline=(40, 235, 110, 235), width=2)

        # 遞迴檢查後代非裝飾可視內容節點是否越出安全區（只檢查葉子或文字／互動節點避免外層容器雜訊）
        stack = list(children_map.get(p["path"], []))
        p_breach_count = 0
        while stack:
            ch = stack.pop()
            if is_decorative(ch):
                continue
            cls = ch.get("class", "")
            has_content = bool(ch.get("text")) or cls in INTERACTIVE_CLASSES or cls in ("TextureRect", "LineEdit")
            # ScrollContainer 內的深層子節點先不直接對外框算越界，僅檢 ScrollContainer 自己與視窗內項目
            if cls == "ScrollContainer":
                scr = rect_tuple(ch["global_rect"], 1.0, 1.0)
                if scr[0] < safe_l[0] - 1.0 or scr[1] < safe_l[1] - 1.0 or scr[2] > safe_l[2] + 1.0 or scr[3] > safe_l[3] + 1.0:
                    over_px = max(safe_l[0] - scr[0], safe_l[1] - scr[1], scr[2] - safe_l[2], scr[3] - safe_l[3])
                    breaches.append({
                        "panel": p["name"],
                        "node": ch["name"],
                        "path": ch["path"],
                        "over_px": round(over_px, 1),
                    })
                    cr_px = rect_tuple(ch["global_rect"], sx, sy)
                    draw.rectangle(cr_px, fill=(255, 50, 50, 38), outline=(255, 45, 45, 220), width=2)
                    draw.text((cr_px[0] + 2, max(2, cr_px[1] - 14)), f"INSET+{over_px:.0f}px", fill=(255, 95, 95, 255), font=f_tag)
                continue

            if has_content:
                cr = rect_tuple(ch["global_rect"], 1.0, 1.0)
                over_l = safe_l[0] - cr[0]
                over_t = safe_l[1] - cr[1]
                over_r = cr[2] - safe_l[2]
                over_b = cr[3] - safe_l[3]
                over_max = max(over_l, over_t, over_r, over_b)
                if over_max > 1.0 and role != "top_hud_bar":
                    breaches.append({
                        "panel": p["name"],
                        "node": ch["name"],
                        "path": ch["path"],
                        "over_px": round(over_max, 1),
                    })
                    if p_breach_count < 8:
                        cr_px = rect_tuple(ch["global_rect"], sx, sy)
                        draw.rectangle(cr_px, fill=(255, 45, 45, 48), outline=(255, 35, 35, 235), width=2)
                        draw.text((cr_px[0] + 2, max(2, cr_px[1] - 14)), f"OVER+{over_max:.0f}px", fill=(255, 110, 110, 255), font=f_tag)
                        p_breach_count += 1
                elif over_max > 1.0 and role == "top_hud_bar":
                    breaches.append({
                        "panel": p["name"],
                        "node": ch["name"],
                        "path": ch["path"],
                        "over_px": round(over_max, 1),
                    })
                    if p_breach_count < 6:
                        cr_px = rect_tuple(ch["global_rect"], sx, sy)
                        draw.rectangle(cr_px, fill=(255, 45, 45, 40), outline=(255, 80, 45, 220), width=2)
                        p_breach_count += 1
            stack.extend(children_map.get(ch["path"], []))

    # 2. SIBLING_OVERLAP：同容器內可見互動兄弟節點兩兩重疊
    for pp, ch_list in children_map.items():
        inter = [c for c in ch_list if c.get("class") in INTERACTIVE_CLASSES and not is_decorative(c)]
        for i in range(len(inter)):
            for j in range(i + 1, len(inter)):
                a, b = inter[i], inter[j]
                ra = rect_tuple(a["global_rect"], 1.0, 1.0)
                rb = rect_tuple(b["global_rect"], 1.0, 1.0)
                area = intersect_area(ra, rb)
                if area > 1.0:
                    overlaps.append({
                        "parent": pp,
                        "node_a": a["name"],
                        "node_b": b["name"],
                        "area_px2": round(area, 1),
                    })
                    pa = rect_tuple(a["global_rect"], sx, sy)
                    pb = rect_tuple(b["global_rect"], sx, sy)
                    draw.rectangle(pa, fill=(255, 0, 128, 55), outline=(255, 0, 128, 255), width=2)
                    draw.rectangle(pb, fill=(255, 0, 128, 55), outline=(255, 0, 128, 255), width=2)
                    draw.text((pa[0] + 2, max(2, pa[1] - 15)), "OVERLAP", fill=(255, 130, 190, 255), font=f_tag)

    # 3. TEXT_OR_MIN_CLIP：Label/Button size < min_size - 1px & ScrollContainer 末列半切檢查
    for c in controls:
        cls = c.get("class", "")
        if cls in ("Label", "Button", "OptionButton"):
            gr = c["global_rect"]
            ms = c.get("min_size", {"w": 0.0, "h": 0.0})
            if float(gr["w"]) < float(ms["w"]) - 1.0 or float(gr["h"]) < float(ms["h"]) - 1.0:
                clips.append({
                    "node": c["name"],
                    "path": c["path"],
                    "reason": "below_min_size",
                    "size": [gr["w"], gr["h"]],
                    "min_size": [ms["w"], ms["h"]],
                })
                cp = rect_tuple(gr, sx, sy)
                draw.rectangle(cp, outline=(255, 120, 0, 240), width=2)
                draw.text((cp[0] + 2, cp[1] + 2), "MIN_CLIP", fill=(255, 175, 80, 255), font=f_tag)

        if cls == "ScrollContainer":
            sr = rect_tuple(c["global_rect"], 1.0, 1.0)
            c_path = c["path"]
            # 掃描 ScrollContainer 下方所有文字節點是否跨越下緣被切半
            # 先以內層 ScrollContainer / clip_contents 裁切可見範圍，避免誤報已完全捲出視野的內層列
            st_nodes = list(children_map.get(c_path, []))
            while st_nodes:
                sn = st_nodes.pop()
                if sn.get("text"):
                    nr = rect_tuple(sn["global_rect"], 1.0, 1.0)
                    vis_top, vis_bot = nr[1], nr[3]
                    anc_path = sn.get("parent_path", "")
                    while anc_path and anc_path != c_path:
                        anc = by_path.get(anc_path)
                        if anc and (anc.get("class") == "ScrollContainer" or anc.get("clip_contents")):
                            ar = rect_tuple(anc["global_rect"], 1.0, 1.0)
                            vis_top = max(vis_top, ar[1])
                            vis_bot = min(vis_bot, ar[3])
                        anc_path = anc.get("parent_path", "") if anc else ""
                    if vis_bot > vis_top + 1.0 and vis_top < sr[3] - 1.0 and vis_bot > sr[3] + 2.0:
                        clips.append({
                            "node": sn["name"],
                            "path": sn["path"],
                            "reason": "scroll_bottom_half_clip",
                            "text": str(sn.get("text", ""))[:40],
                            "node_bottom": round(vis_bot, 1),
                            "scroll_bottom": round(sr[3], 1),
                        })
                        np_px = rect_tuple(sn["global_rect"], sx, sy)
                        draw.rectangle(np_px, fill=(255, 80, 0, 50), outline=(255, 100, 0, 245), width=2)
                        draw.text((np_px[0] + 2, max(2, np_px[1] - 14)), "HALF_CLIP", fill=(255, 190, 90, 255), font=f_tag)
                st_nodes.extend(children_map.get(sn["path"], []))

    # 4. 黃色間距標尺（挑選高度 > 100 的主要 VBoxContainer 最多繪製 20 條）
    drawn_rulers = 0
    for pp, ch_list in children_map.items():
        par = by_path.get(pp)
        if not par or par.get("class") != "VBoxContainer":
            continue
        if float(par["global_rect"]["h"]) < 140.0 or len(ch_list) < 2:
            continue
        ordered = sorted(ch_list, key=lambda x: float(x["global_rect"]["y"]))
        for idx in range(len(ordered) - 1):
            a_r = rect_tuple(ordered[idx]["global_rect"], 1.0, 1.0)
            b_r = rect_tuple(ordered[idx + 1]["global_rect"], 1.0, 1.0)
            gap = b_r[1] - a_r[3]
            if 1.0 <= gap <= 48.0:
                spacing_samples.append({"parent": par["name"], "gap_px": round(gap, 1)})
                if drawn_rulers < 24 and gap >= 3.0:
                    xm = ((a_r[0] + a_r[2]) * 0.5) * sx
                    y0 = a_r[3] * sy
                    y1 = b_r[1] * sy
                    draw.line([(xm, y0), (xm, y1)], fill=(255, 224, 60, 220), width=2)
                    draw.line([(xm - 5, y0), (xm + 5, y0)], fill=(255, 224, 60, 220), width=1)
                    draw.line([(xm - 5, y1), (xm + 5, y1)], fill=(255, 224, 60, 220), width=1)
                    if gap >= 8.0:
                        draw.text((xm + 6, (y0 + y1) * 0.5 - 7), f"{gap:.0f}px", fill=(255, 235, 110, 240), font=f_tag)
                    drawn_rulers += 1

    # 左下角簡明摘要橫幅（避開頂欄綠框）
    banner = (
        f"XRAY {data.get('scene')}_{data.get('state')} ({iw}x{ih})  |  "
        f"INSET越界:{len(breaches)}  重疊:{len(overlaps)}  裁切:{len(clips)}  視口溢位:{len(vp_overflows)}"
    )
    draw.rectangle([10, ih - 40, min(iw - 10, 820), ih - 10], fill=(20, 16, 12, 220), outline=(212, 180, 122, 220), width=1)
    draw.text((20, ih - 34), banner, fill=(248, 232, 194, 255), font=f_hdr)

    out_png_path.parent.mkdir(parents=True, exist_ok=True)
    Image.alpha_composite(img, overlay).convert("RGB").save(out_png_path)

    return {
        "snapshot": png_path.name,
        "scene": data.get("scene"),
        "state": data.get("state"),
        "resolution": f"{iw}x{ih}",
        "xray_png": str(out_png_path),
        "safe_inset_breach_count": len(breaches),
        "sibling_overlap_count": len(overlaps),
        "text_or_min_clip_count": len(clips),
        "viewport_overflow_count": len(vp_overflows),
        "spacing_sample_count": len(spacing_samples),
        "breaches": breaches[:20],
        "overlaps": overlaps[:20],
        "clips": clips[:20],
        "viewport_overflows": vp_overflows[:10],
    }


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent.parent
    parser = argparse.ArgumentParser(description="《白銀世紀》UI X 光紅線疊圖器")
    parser.add_argument(
        "--snapshots-dir",
        type=Path,
        default=repo_root / "artifacts" / "ui_snapshots",
        help="快照輸入目錄",
    )
    parser.add_argument(
        "--specs",
        type=Path,
        default=repo_root / "godot" / "ui" / "config" / "ui_frame_specs.json",
        help="邊框與安全區規格 JSON",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=repo_root / "artifacts" / "ui_xray",
        help="X 光疊圖輸出目錄",
    )
    parser.add_argument(
        "--enforce",
        action="store_true",
        help="若檢出任何幾何違規（越界/重疊/裁切/溢位）則回傳非零狀態碼",
    )
    args = parser.parse_args()

    snap_dir = args.snapshots_dir.resolve()
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    frame_specs = json.loads(args.specs.read_text(encoding="utf-8"))

    jsons = sorted(snap_dir.glob("*.json"))
    results = []
    for jp in jsons:
        pp = jp.with_suffix(".png")
        if not pp.is_file():
            continue
        out_png = out_dir / f"{jp.stem}_xray.png"
        results.append(analyze_snapshot(pp, jp, frame_specs, out_png))

    summary = {
        "snapshot_count": len(results),
        "total_breaches": sum(r["safe_inset_breach_count"] for r in results),
        "total_overlaps": sum(r["sibling_overlap_count"] for r in results),
        "total_clips": sum(r["text_or_min_clip_count"] for r in results),
        "total_viewport_overflows": sum(r["viewport_overflow_count"] for r in results),
        "results": results,
    }
    (out_dir / "xray_summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    print(
        f"X-ray complete: files={len(results)} breaches={summary['total_breaches']} "
        f"overlaps={summary['total_overlaps']} clips={summary['total_clips']} "
        f"vp_overflows={summary['total_viewport_overflows']}"
    )
    total_defects = (
        summary["total_breaches"]
        + summary["total_overlaps"]
        + summary["total_clips"]
        + summary["total_viewport_overflows"]
    )
    if args.enforce and total_defects > 0:
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
