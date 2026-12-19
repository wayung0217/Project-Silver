#!/usr/bin/env python3
"""《白銀世紀》九宮格／三宮格邊框壓力測試表產生器（工具四）。

用途：
讀取 godot/ui/config/ui_frame_specs.json 與 godot/assets/，對每個已匯入之框體／按鈕貼圖
自動合成 Contact Sheet PNG（artifacts/frame_stress/<id>_stress.png）：
  1. 原圖放大檢視並標註亮藍線（texture_margin）與亮紅線（safe_inset）；
  2. 以 Python 模擬 NinePatch / 3-Slice 拉伸至四種極端比例：
     800×56、360×900、500×500、160×36，並於 safe_inset 內填入中文測試字與虛線框。
對於 pending_import: true 且檔案尚不存在之項目，自動記為 PENDING 不報錯。

範例：
    python3 tools/visual/frame_stress_sheet.py --out-dir artifacts/frame_stress
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFont

EXTREME_TARGETS = [
    ("800x56 (超寬橫條)", 800, 56),
    ("160x36 (緊湊按鈕)", 160, 36),
    ("500x500 (標準方窗)", 500, 500),
    ("360x900 (細長側欄)", 360, 900),
]

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
FONT_CANDIDATES = [
    str(REPO_ROOT / "godot" / "assets" / "fonts" / "MingTradeKai-Regular.ttf"),
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc",
    "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
]


def load_cjk_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for fp in FONT_CANDIDATES:
        if Path(fp).is_file():
            try:
                return ImageFont.truetype(fp, size=size)
            except OSError:
                continue
    return ImageFont.load_default()


def _resize_patch(patch: Image.Image, tw: int, th: int) -> Image.Image:
    if tw <= 0 or th <= 0:
        return Image.new("RGBA", (max(0, tw), max(0, th)), (0, 0, 0, 0))
    if patch.width <= 0 or patch.height <= 0:
        return Image.new("RGBA", (tw, th), (0, 0, 0, 0))
    return patch.resize((tw, th), Image.Resampling.BILINEAR)


def stretch_nine_slice(
    src: Image.Image,
    margins_ltrb: tuple[int, int, int, int],
    target_w: int,
    target_h: int,
    slice_mode: str = "9-slice",
) -> Image.Image:
    """模擬 Godot NinePatch / 3-Slice 拉伸（當目標尺寸小於雙邊切片時等比例夾緊）。"""
    src_rgba = src.convert("RGBA")
    sw, sh = src_rgba.size
    ml, mt, mr, mb = margins_ltrb

    if slice_mode == "3-slice":
        mt_eff = 0
        mb_eff = 0
    else:
        mt_eff = mt
        mb_eff = mb

    # 計算顯示端四邊切片尺寸：若目標過小則等比縮小角飾避免交疊
    dl, dt, dr, db = ml, mt_eff, mr, mb_eff
    if dl + dr > target_w and (dl + dr) > 0:
        scale_x = target_w / float(dl + dr)
        dl = int(round(dl * scale_x))
        dr = target_w - dl
    if dt + db > target_h and (dt + db) > 0:
        scale_y = target_h / float(dt + db)
        dt = int(round(dt * scale_y))
        db = target_h - dt

    sx0, sx1 = 0, min(sw, ml)
    sx2, sx3 = max(sx1, sw - mr), sw
    sy0, sy1 = 0, min(sh, mt_eff)
    sy2, sy3 = max(sy1, sh - mb_eff), sh

    xs_src = [(sx0, sx1), (sx1, sx2), (sx2, sx3)]
    ys_src = [(sy0, sy1), (sy1, sy2), (sy2, sy3)]
    xs_dst = [(0, dl), (dl, target_w - dr), (target_w - dr, target_w)]
    ys_dst = [(0, dt), (dt, target_h - db), (target_h - db, target_h)]

    out = Image.new("RGBA", (target_w, target_h), (0, 0, 0, 0))
    for yi in range(3):
        sy_a, sy_b = ys_src[yi]
        dy_a, dy_b = ys_dst[yi]
        dh = dy_b - dy_a
        if dh <= 0 or sy_b <= sy_a:
            continue
        for xi in range(3):
            sx_a, sx_b = xs_src[xi]
            dx_a, dx_b = xs_dst[xi]
            dw = dx_b - dx_a
            if dw <= 0 or sx_b <= sx_a:
                continue
            crop = src_rgba.crop((sx_a, sy_a, sx_b, sy_b))
            out.paste(_resize_patch(crop, dw, dh), (dx_a, dy_a))
    return out


def _draw_dashed_rect(
    draw: ImageDraw.ImageDraw,
    rect: tuple[int, int, int, int],
    color: tuple[int, int, int, int],
    width: int = 2,
    dash: int = 6,
) -> None:
    x0, y0, x1, y1 = rect
    if x1 <= x0 or y1 <= y0:
        return
    for x in range(x0, x1, dash * 2):
        draw.line([(x, y0), (min(x + dash, x1), y0)], fill=color, width=width)
        draw.line([(x, y1), (min(x + dash, x1), y1)], fill=color, width=width)
    for y in range(y0, y1, dash * 2):
        draw.line([(x0, y), (x0, min(y + dash, y1))], fill=color, width=width)
        draw.line([(x1, y), (x1, min(y + dash, y1))], fill=color, width=width)


def build_contact_sheet(
    frame_id: str,
    spec: dict[str, Any],
    src_path: Path,
    out_path: Path,
) -> dict[str, Any]:
    src = Image.open(src_path).convert("RGBA")
    sw, sh = src.size
    tm = spec.get("texture_margin", [0, 0, 0, 0])
    si = spec.get("safe_inset", [0, 0, 0, 0])
    slice_mode = str(spec.get("slice_mode", "9-slice"))
    ml, mt, mr, mb = (int(v) for v in tm)
    sl, st, sr, sb = (int(v) for v in si)

    # 畫布尺寸 1600×1120 暖炭底以便清楚看出透明邊緣與回字銅角
    cw, ch = 1600, 1120
    canvas = Image.new("RGBA", (cw, ch), (28, 23, 20, 255))
    draw = ImageDraw.Draw(canvas, "RGBA")
    f_title = load_cjk_font(22)
    f_body = load_cjk_font(15)
    f_small = load_cjk_font(13)

    label = spec.get("label", frame_id)
    draw.text(
        (28, 18),
        f"{frame_id} — {label}  |  原圖 {sw}×{sh}  模式={slice_mode}  藍線 texture_margin={tm}  紅線 safe_inset={si}",
        fill=(246, 227, 186, 255),
        font=f_title,
    )

    # 左上區：原圖等比放大（最大 540×380）畫藍紅參考線
    box_x, box_y, max_w, max_h = 28, 66, 540, 380
    zoom = min(max_w / max(1, sw), max_h / max(1, sh), 2.5)
    zw = max(1, int(round(sw * zoom)))
    zh = max(1, int(round(sh * zoom)))
    zoomed = src.resize((zw, zh), Image.Resampling.NEAREST)
    # 棋盤格背景顯示去背透明區
    draw.rectangle([box_x, box_y, box_x + zw, box_y + zh], fill=(64, 58, 52, 255), outline=(156, 122, 68, 255), width=1)
    canvas.alpha_composite(zoomed, (box_x, box_y))

    # 亮藍線 texture_margin
    if ml > 0:
        lx = box_x + int(round(ml * zoom))
        draw.line([(lx, box_y), (lx, box_y + zh)], fill=(48, 180, 255, 230), width=2)
    if mr > 0:
        rx = box_x + zw - int(round(mr * zoom))
        draw.line([(rx, box_y), (rx, box_y + zh)], fill=(48, 180, 255, 230), width=2)
    if mt > 0:
        ty = box_y + int(round(mt * zoom))
        draw.line([(box_x, ty), (box_x + zw, ty)], fill=(48, 180, 255, 230), width=2)
    if mb > 0:
        by = box_y + zh - int(round(mb * zoom))
        draw.line([(box_x, by), (box_x + zw, by)], fill=(48, 180, 255, 230), width=2)

    # 亮紅框 safe_inset（註：針對大圖 UI_Panel_Drawer_Main 的 safe_inset 為縮放後顯示基準，同時在原圖標出）
    rx0 = box_x + int(round(sl * zoom))
    ry0 = box_y + int(round(st * zoom))
    rx1 = box_x + zw - int(round(sr * zoom))
    ry1 = box_y + zh - int(round(sb * zoom))
    _draw_dashed_rect(draw, (rx0, ry0, rx1, ry1), (255, 76, 66, 240), width=2, dash=6)

    draw.text(
        (box_x, box_y + zh + 10),
        f"原圖放大 {zoom:.2f}×  (藍=slice邊界 / 紅=safe_inset)  {spec.get('scale_rule', '')[:44]}",
        fill=(217, 199, 168, 255),
        font=f_small,
    )

    # 決定 9-slice 拉伸時使用的來源切片（若有 prescale_size 先做預縮模擬 Godot）
    stretch_src = src
    stretch_margins = (ml, mt, mr, mb)
    if "prescale_size" in spec and "prescale_texture_margin" in spec:
        pw, ph = (int(v) for v in spec["prescale_size"])
        stretch_src = src.resize((pw, ph), Image.Resampling.LANCZOS)
        stretch_margins = tuple(int(v) for v in spec["prescale_texture_margin"])  # type: ignore[assignment]

    # 右上：800x56、160x36；右下左：500x500；右側：360x900
    placements = [
        (EXTREME_TARGETS[0], 620, 86),
        (EXTREME_TARGETS[1], 620, 220),
        (EXTREME_TARGETS[2], 28, 540),
        (EXTREME_TARGETS[3], 1190, 180),
    ]
    stretch_checks = []
    for (t_label, tw, th), px, py in placements:
        stretched = stretch_nine_slice(stretch_src, stretch_margins, tw, th, slice_mode)
        draw.text((px, py - 24), t_label, fill=(245, 215, 152, 255), font=f_body)
        canvas.alpha_composite(stretched, (px, py))

        # 畫出 safe_inset 虛線框與中文測試字
        ix0, iy0 = px + sl, py + st
        ix1, iy1 = px + tw - sr, py + th - sb
        safe_w, safe_h = ix1 - ix0, iy1 - iy0
        ok_safe = safe_w >= 20 and safe_h >= 12
        _draw_dashed_rect(
            draw,
            (ix0, iy0, ix1, iy1),
            (60, 220, 110, 210) if ok_safe else (255, 76, 66, 230),
            width=1,
            dash=5,
        )
        # 依中心背景亮度選字色
        mid_arr = np.array(stretched)[th // 2, tw // 2, :3].astype(np.float32)
        mid_luma = float(0.2126 * mid_arr[0] + 0.7152 * mid_arr[1] + 0.0722 * mid_arr[2])
        txt_col = (30, 24, 21, 255) if mid_luma > 130 else (246, 227, 186, 255)
        sample_txt = "白銀世紀 測試中文" if safe_w >= 110 else "白銀"
        if ok_safe:
            draw.text((ix0 + 4, iy0 + max(0, (safe_h - 16) // 2)), sample_txt, fill=txt_col, font=f_small)
        stretch_checks.append({
            "target": f"{tw}x{th}",
            "safe_inner_size": [safe_w, safe_h],
            "ok": ok_safe,
        })

    out_path.parent.mkdir(parents=True, exist_ok=True)
    canvas.convert("RGB").save(out_path)
    return {
        "id": frame_id,
        "status": "OK",
        "source_path": str(src_path),
        "actual_size": [sw, sh],
        "expected_size": spec.get("source_size"),
        "size_match": list(spec.get("source_size", [sw, sh])) == [sw, sh],
        "slice_mode": slice_mode,
        "texture_margin": tm,
        "safe_inset": si,
        "output_png": str(out_path),
        "stretch_checks": stretch_checks,
    }


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent.parent
    parser = argparse.ArgumentParser(description="《白銀世紀》九宮格／三宮格邊框壓力測試表產生器")
    parser.add_argument(
        "--specs",
        type=Path,
        default=repo_root / "godot" / "ui" / "config" / "ui_frame_specs.json",
        help="邊框規格 JSON 路徑",
    )
    parser.add_argument(
        "--assets-root",
        type=Path,
        default=repo_root / "godot" / "assets",
        help="Godot assets 根目錄",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=repo_root / "artifacts" / "frame_stress",
        help="輸出目錄（預設 artifacts/frame_stress）",
    )
    args = parser.parse_args()

    specs = json.loads(args.specs.read_text(encoding="utf-8"))
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    results = []
    ok_cnt = 0
    pending_cnt = 0

    for fid, fspec in specs.get("frames", {}).items():
        res_path = str(fspec.get("resource_path", ""))
        rel = res_path.removeprefix("res://assets/")
        src_path = args.assets_root.resolve() / rel
        if not src_path.is_file():
            status = "PENDING" if fspec.get("pending_import", False) else "MISSING"
            pending_cnt += 1
            results.append({
                "id": fid,
                "status": status,
                "expected_path": res_path,
                "optional": bool(fspec.get("optional", False)),
                "label": fspec.get("label", fid),
            })
            continue
        if fspec.get("slice_mode") in ("atlas-5", "atlas-2", "icon"):
            results.append({
                "id": fid,
                "status": "SKIP_NON_SLICE",
                "source_path": str(src_path),
                "slice_mode": fspec.get("slice_mode"),
            })
            continue
        out_png = out_dir / f"{fid}_stress.png"
        r = build_contact_sheet(fid, fspec, src_path, out_png)
        results.append(r)
        ok_cnt += 1

    summary = {
        "specs_path": str(args.specs.resolve()),
        "rendered_count": ok_cnt,
        "pending_or_missing_count": pending_cnt,
        "results": results,
    }
    (out_dir / "stress_summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
    )

    md = [
        "# 九宮格／三宮格邊框壓力測試報告",
        "",
        f"- 已渲染壓力表：**{ok_cnt}** 張 ｜ 待匯入 / 缺失：**{pending_cnt}** 項",
        "",
        "| ID | 狀態 | 實測尺寸 | 切片模式 | texture_margin | safe_inset | 輸出圖 |",
        "|---|---|---|---|---|---|---|",
    ]
    for r in results:
        if r["status"] == "OK":
            md.append(
                f"| `{r['id']}` | OK | {r['actual_size'][0]}×{r['actual_size'][1]} | `{r['slice_mode']}` | `{r['texture_margin']}` | `{r['safe_inset']}` | `{Path(r['output_png']).name}` |"
            )
        else:
            md.append(f"| `{r['id']}` | {r['status']} | — | — | — | — | `{r.get('expected_path', '')}` |")
    (out_dir / "stress_report.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print(f"Frame stress complete: rendered={ok_cnt}, pending={pending_cnt}, out={out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
