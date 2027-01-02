#!/usr/bin/env python3
"""《白銀世紀》（Project-Silver）美術貼圖、UI 壞味道與舊測試斷言審計工具（工具 A）。

用途：
1. 掃描 godot/assets/ 所有 PNG 與 .import，量測尺寸、通道、透明去背、邊緣灰霧、
   核心 UI 器物色盤、左上 45° 斜面受光與 9-Slice/3-Slice 實體邊框厚度，並對照
   godot/ui/config/ui_theme_palette.json；同步確認 UI_EXT_01~06 與 beads_sliced/ 是否就位。
2. 掃描 godot/ui/**/*.gd 壞味道（StyleBoxFlat、ColorRect、原生控制項、硬切 visible =）
   與文案黑名單命中位置（單獨區分豁免之 dev_console_panel.gd）。
3. 掃描 godot/tests/*.gd 中與 UI 相關的測試檔，盤點寫死的舊座標/尺寸/文字/visible/get_instance_id 斷言。

範例：
    python3 tools/visual/ui_asset_and_code_audit.py --out-dir artifacts/visual_audit
"""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

# === 審計設定常數（獨立置於 tools/visual/，不與 Godot 零浮點 JSON 混淆） ===
SEMI_ALPHA_MIN = 1
SEMI_ALPHA_MAX = 239
BRIGHT_FRINGE_LUMA_THRESHOLD = 200.0
OPAQUE_ALPHA_THRESHOLD = 240
CORNER_SAMPLE_RATIO = 0.25

CORE_INSPECTION_NAMES = {
    "UI_Panel_Drawer_Main.png",
    "UI_Panel_Sidebar_Fleet.png",
    "UI_Btn_Primary_Bronze_Normal.png",
    "UI_Btn_Secondary_Wood_Normal.png",
    "UI_HUD_TopBar_Base.png",
    "UI_Badge_Fleet_Player.png",
    "UI_Badge_Fleet_Merchant.png",
    "UI_Badge_Fleet_Hostile.png",
    "Icon_HUD_Currency_Silver.png",
    "Sea_Map_EastAsia_Base.png",
    "UI_Plaque_Header_Ebony.png",
    "UI_Tab_Active_Bronze.png",
    "UI_Tab_Inactive_WoodWell.png",
    "UI_Btn_Trade_Compact_Coin.png",
    "UI_Gauge_Beads_5States.png",
    "UI_Divider_InkRule_Brush.png",
    "UI_Chart_PaperGrid_Frame.png",
    "UI_Icon_Close_Bronze.png",
    "UI_Icon_Seal_Stamp.png",
    "UI_Control_Glyphs.png",
    "UI_Glyph_Check_Cinnabar.png",
    "UI_Glyph_Dropdown_Arrow.png",
}

EXPECTED_UI_EXT_FILES = [
    "UI_Plaque_Header_Ebony.png",
    "UI_Tab_Active_Bronze.png",
    "UI_Tab_Inactive_WoodWell.png",
    "UI_Btn_Trade_Compact_Coin.png",
    "UI_Gauge_Beads_5States.png",
    "UI_Divider_InkRule_Brush.png",
    "UI_Chart_PaperGrid_Frame.png",
]

EXEMPT_UI_FILES = {"dev_console_panel.gd"}

SMELL_PATTERNS: dict[str, re.Pattern[str]] = {
    "StyleBoxFlat": re.compile(r"\bStyleBoxFlat\b"),
    "ColorRect": re.compile(r"\bColorRect\b"),
    "HSepator_VSeparator": re.compile(r"\b(?:HSeparator|VSeparator)\b"),
    "OptionButton": re.compile(r"\bOptionButton\b"),
    "CheckBox": re.compile(r"\bCheckBox\b"),
    "HSlider": re.compile(r"\bHSlider\b"),
    "TabContainer_TabBar": re.compile(r"\b(?:TabContainer|TabBar)\b"),
    "ProgressBar": re.compile(r"\bProgressBar\b"),
    "direct_visible_assign": re.compile(r"(?:\.|^|\s)visible\s*=\s*(?:true|false|[^=\s])"),
}

SMELL_LABELS = {
    "StyleBoxFlat": "StyleBoxFlat",
    "ColorRect": "ColorRect",
    "HSepator_VSeparator": "HSeparator/VSeparator",
    "OptionButton": "OptionButton",
    "CheckBox": "CheckBox",
    "HSlider": "HSlider",
    "TabContainer_TabBar": "TabContainer/TabBar",
    "ProgressBar": "ProgressBar",
    "direct_visible_assign": "visible =",
}

BLACKLIST_PATTERNS: dict[str, re.Pattern[str]] = {
    "pipe_separator": re.compile(r" \| "),
    "bullet_dot": re.compile(r"•"),
    "single_char_seal": re.compile(r"\[(?:市|勢|牙|編|自|貨|損|政|倉|塢|居|坊|帳|船|港|急)\]"),
    "chinese_enum_prefix": re.compile(r"(?:一|二|三|四)、"),
    "defensive_copy_disabled": re.compile(r"無法購買|無現貨|銀不足|滿艙|無持倉"),
    "status_ready": re.compile(r"就緒"),
    "close_esc_suffix": re.compile(r"\(Esc\)|（Esc）"),
    "raw_var_player_fleet": re.compile(r"player_fleet"),
    "qa_reconcile_text": re.compile(r"現金調解|現金調節|無誤"),
}

BLACKLIST_LABELS = {
    "pipe_separator": "管線符 ` | `",
    "bullet_dot": "圓點 `•`",
    "single_char_seal": "單字紅印 `[X]`",
    "chinese_enum_prefix": "國字編號 `一～四、`",
    "defensive_copy_disabled": "防呆廢字",
    "status_ready": "狀態列 `就緒`",
    "close_esc_suffix": "關閉 `(Esc)`",
    "raw_var_player_fleet": "外露變數 `player_fleet`",
    "qa_reconcile_text": "QA 字串 `現金調解/無誤`",
}

UI_TEST_HINT_RE = re.compile(
    r"(?:ui|smoke|m6_|g6b_batch2|g7a_batch2|g7b_batch2|g7b_batch3|g7c_batch)",
    re.IGNORECASE,
)

OLD_TEST_PATTERNS: dict[str, re.Pattern[str]] = {
    "hardcoded_dims": re.compile(r"\b(?:1480|960|1496|964|1560|1920|2560|1080|1440|34\.0|64\.0|360\.0)\b|SAFE_RIGHT_EDGE_X|>=\s*34\b|<=\s*30\b"),
    "old_button_or_blacklist_text": re.compile(
        r"無法購買|無現貨|銀不足|滿艙|無持倉|\(Esc\)|現金調解|現金調節|無誤|就緒|出海圖|關閉"
    ),
    "visible_assert": re.compile(r"\.visible\b"),
    "instance_id_assert": re.compile(r"get_instance_id\("),
}


def rgb_to_hex(rgb: np.ndarray | tuple[float, float, float]) -> str:
    r, g, b = (int(np.clip(round(float(c)), 0, 255)) for c in rgb[:3])
    return f"#{r:02X}{g:02X}{b:02X}"


def luma_arr(rgb: np.ndarray) -> np.ndarray:
    return 0.2126 * rgb[..., 0] + 0.7152 * rgb[..., 1] + 0.0722 * rgb[..., 2]


def parse_import_file(import_path: Path) -> dict[str, Any]:
    if not import_path.is_file():
        return {"exists": False}
    info: dict[str, Any] = {"exists": True}
    wanted = {
        "compress/mode",
        "mipmaps/generate",
        "detect_3d/compress_to",
        "compress/lossy_quality",
        "process/fix_alpha_border",
    }
    for raw_line in import_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw_line.strip()
        if "=" not in line or line.startswith("["):
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        if k in wanted:
            info[k] = v.strip()
    return info


def analyze_asset_basic(png_path: Path, assets_root: Path) -> dict[str, Any]:
    with Image.open(png_path) as im:
        orig_mode = im.mode
        w, h = im.size
        rgba = np.array(im.convert("RGBA"), dtype=np.uint8)

    alpha = rgba[..., 3]
    rgb = rgba[..., :3].astype(np.float32)
    total_px = w * h

    transparent_mask = alpha == 0
    semi_mask = (alpha >= SEMI_ALPHA_MIN) & (alpha <= SEMI_ALPHA_MAX)
    opaque_mask = alpha >= OPAQUE_ALPHA_THRESHOLD

    transparent_pct = float(transparent_mask.sum()) * 100.0 / total_px
    semi_pct = float(semi_mask.sum()) * 100.0 / total_px

    nonzero_ys, nonzero_xs = np.where(alpha > 0)
    if len(nonzero_xs) > 0:
        pad_left = int(nonzero_xs.min())
        pad_right = int(w - 1 - nonzero_xs.max())
        pad_top = int(nonzero_ys.min())
        pad_bottom = int(h - 1 - nonzero_ys.max())
    else:
        pad_left = pad_right = pad_top = pad_bottom = 0

    rel = png_path.relative_to(assets_root).as_posix()
    subdir = png_path.parent.relative_to(assets_root).as_posix()
    exempt_naval_white_fx = subdir in ("Naval", "art/Naval") and (
        png_path.name == "Naval_Sea_Foam_Overlay_Tile.png"
        or png_path.name.startswith("Naval_FX_BowWave_")
        or png_path.name in ("Naval_FX_GunSmoke.png", "Naval_FX_WaterSplash.png", "Naval_FX_MuzzleFlash.png")
    )
    exempt_map_white_fx = subdir in ("Map", "art/Map") and (
        png_path.name in ("Map_VFX_Cloud_Wisp.png", "Map_VFX_Seagull_Sheet.png")
    )
    exempt_city_white_fx = (rel.startswith("City/") or rel.startswith("art/City/")) and (
        png_path.name in ("foam_01.png", "foam_02.png", "foam_03.png", "foam_04.png", "City_Ming_VFX_CloudShadow.png")
    )

    # 8 鄰接透明背景之半透明邊緣亮白低飽和光暈偵測
    t_pad = np.pad(transparent_mask, 1, mode="constant", constant_values=False)
    adj_transparent = (
        t_pad[:-2, :-2] | t_pad[:-2, 1:-1] | t_pad[:-2, 2:]
        | t_pad[1:-1, :-2] | t_pad[1:-1, 2:]
        | t_pad[2:, :-2] | t_pad[2:, 1:-1] | t_pad[2:, 2:]
    )
    rim_semi_mask = (alpha >= 1) & (alpha <= 239) & adj_transparent
    luma_map = luma_arr(rgb)
    sat_diff = rgb.max(axis=2) - rgb.min(axis=2)
    bright_rim_mask = rim_semi_mask & (luma_map >= 205.0) & (sat_diff <= 30.0)
    rim_semi_px = int(rim_semi_mask.sum())
    bright_rim_px = int(bright_rim_mask.sum())
    bright_rim_ratio = round(float(bright_rim_px) / float(rim_semi_px), 4) if rim_semi_px > 0 else 0.0
    bright_rim_limit = 480 if w >= 4096 else 120

    semi_avg_hex: str | None = None
    semi_avg_luma: float | None = None
    white_fringe_warning = False
    if semi_mask.any():
        semi_rgb = rgb[semi_mask].mean(axis=0)
        semi_avg_hex = rgb_to_hex(semi_rgb)
        semi_avg_luma = round(float(luma_arr(semi_rgb)), 2)
    if not exempt_naval_white_fx and not exempt_map_white_fx and not exempt_city_white_fx:
        legacy_hit = semi_avg_luma is not None and semi_pct >= 0.5 and semi_avg_luma >= BRIGHT_FRINGE_LUMA_THRESHOLD
        rim_count_hit = bright_rim_px > bright_rim_limit
        rim_ratio_hit = rim_semi_px >= 20 and (float(bright_rim_px) / float(rim_semi_px)) >= 0.12
        if rim_count_hit or rim_ratio_hit or legacy_hit:
            white_fringe_warning = True

    opaque_avg_hex: str | None = None
    opaque_luma_std: float | None = None
    if opaque_mask.any():
        op_rgb = rgb[opaque_mask]
        opaque_avg_hex = rgb_to_hex(op_rgb.mean(axis=0))
        opaque_luma_std = round(float(luma_arr(op_rgb).std()), 2)

    import_info = parse_import_file(png_path.with_suffix(png_path.suffix + ".import"))

    return {
        "rel_path": rel,
        "subdir": subdir,
        "filename": png_path.name,
        "width": w,
        "height": h,
        "mode": orig_mode,
        "transparent_pct": round(transparent_pct, 2),
        "semi_alpha_pct": round(semi_pct, 2),
        "semi_avg_hex": semi_avg_hex,
        "semi_avg_luma": semi_avg_luma,
        "rim_semi_px": rim_semi_px,
        "bright_rim_px": bright_rim_px,
        "bright_rim_ratio": bright_rim_ratio,
        "white_fringe_warning": white_fringe_warning,
        "padding_px": {
            "left": pad_left,
            "right": pad_right,
            "top": pad_top,
            "bottom": pad_bottom,
        },
        "opaque_avg_hex": opaque_avg_hex,
        "opaque_luma_std": opaque_luma_std,
        "import": import_info,
    }


def _estimate_border_thickness(profile_luma: np.ndarray, interior_luma: float, interior_std: float) -> int:
    """從邊緣往中心掃描，找出進入平穩內部區域的像素位置。"""
    n = len(profile_luma)
    half = n // 2
    tol = max(12.0, interior_std * 2.5)
    streak_needed = 4
    streak = 0
    for i in range(half):
        if abs(float(profile_luma[i]) - interior_luma) <= tol:
            streak += 1
            if streak >= streak_needed:
                return max(0, i - streak_needed + 1)
        else:
            streak = 0
    return 0


def _estimate_corner_ornament_extent(rgba: np.ndarray, interior_luma: float, interior_std: float) -> dict[str, int]:
    """掃描四角斜對角線與邊緣附近非底色區域，估算銅飾向內延伸範圍。"""
    h, w, _ = rgba.shape
    rgb = rgba[..., :3].astype(np.float32)
    alpha = rgba[..., 3]
    luma = luma_arr(rgb)
    tol = max(14.0, interior_std * 2.8)
    max_scan_x = max(1, int(w * CORNER_SAMPLE_RATIO))
    max_scan_y = max(1, int(h * CORNER_SAMPLE_RATIO))

    def scan_corner(y0: int, dy: int, x0: int, dx: int) -> int:
        last_ornament = 0
        steps = min(max_scan_x, max_scan_y)
        for s in range(steps):
            yy = y0 + dy * s
            xx = x0 + dx * s
            if alpha[yy, xx] < 200:
                continue
            if abs(float(luma[yy, xx]) - interior_luma) > tol:
                last_ornament = s + 1
        return last_ornament

    return {
        "top_left_diag_px": scan_corner(0, 1, 0, 1),
        "top_right_diag_px": scan_corner(0, 1, w - 1, -1),
        "bottom_left_diag_px": scan_corner(h - 1, -1, 0, 1),
        "bottom_right_diag_px": scan_corner(h - 1, -1, w - 1, -1),
    }


def analyze_core_asset_detail(
    png_path: Path, palette_entry: dict[str, Any] | None
) -> dict[str, Any]:
    with Image.open(png_path) as im:
        rgba = np.array(im.convert("RGBA"), dtype=np.uint8)
    h, w, _ = rgba.shape
    rgb = rgba[..., :3].astype(np.float32)
    alpha = rgba[..., 3]
    luma = luma_arr(rgb)

    # 中心 40% 抽樣作為「框內底色」基準
    cy0, cy1 = int(h * 0.30), int(h * 0.70)
    cx0, cx1 = int(w * 0.30), int(w * 0.70)
    center_rgb = rgb[cy0:cy1, cx0:cx1]
    center_alpha = alpha[cy0:cy1, cx0:cx1]
    valid_center = center_alpha >= 200
    if valid_center.any():
        c_px = center_rgb[valid_center]
        interior_hex = rgb_to_hex(np.median(c_px, axis=0))
        interior_luma = float(luma_arr(c_px).mean())
        interior_std = float(luma_arr(c_px).std())
    else:
        interior_hex = "#000000"
        interior_luma = 0.0
        interior_std = 0.0

    # 依不透明區域取四邊色帶（外框深木／受光 bevel 量化）
    band = max(2, min(14, min(w, h) // 20))
    # 沿著中段 40% 取樣避免被四角裝飾干擾
    my0, my1 = int(h * 0.30), int(h * 0.70)
    mx0, mx1 = int(w * 0.30), int(w * 0.70)

    def edge_stats(sl_rgb: np.ndarray, sl_alpha: np.ndarray) -> dict[str, Any]:
        m = sl_alpha >= 200
        if not m.any():
            return {"hex": None, "luma": None}
        px = sl_rgb[m]
        return {
            "hex": rgb_to_hex(np.median(px, axis=0)),
            "luma": round(float(luma_arr(px).mean()), 2),
        }

    # 找到有效邊界 (alpha >= 200)
    nz_y, nz_x = np.where(alpha >= 200)
    if len(nz_x) > 0:
        bx0, bx1 = int(nz_x.min()), int(nz_x.max())
        by0, by1 = int(nz_y.min()), int(nz_y.max())
    else:
        bx0, bx1, by0, by1 = 0, w - 1, 0, h - 1

    # 取外框實質條帶（距離實像素外緣 2~band+2 px）
    top_e = edge_stats(rgb[by0 : min(h, by0 + band), mx0:mx1], alpha[by0 : min(h, by0 + band), mx0:mx1])
    bot_e = edge_stats(rgb[max(0, by1 - band + 1) : by1 + 1, mx0:mx1], alpha[max(0, by1 - band + 1) : by1 + 1, mx0:mx1])
    left_e = edge_stats(rgb[my0:my1, bx0 : min(w, bx0 + band)], alpha[my0:my1, bx0 : min(w, bx0 + band)])
    right_e = edge_stats(rgb[my0:my1, max(0, bx1 - band + 1) : bx1 + 1], alpha[my0:my1, max(0, bx1 - band + 1) : bx1 + 1])

    top_minus_bottom = (
        round(top_e["luma"] - bot_e["luma"], 2)
        if top_e["luma"] is not None and bot_e["luma"] is not None
        else None
    )
    left_minus_right = (
        round(left_e["luma"] - right_e["luma"], 2)
        if left_e["luma"] is not None and right_e["luma"] is not None
        else None
    )

    # 水平與垂直中央剖面估算邊框厚度
    horiz_prof = luma[my0:my1, :].mean(axis=0)
    vert_prof = luma[:, mx0:mx1].mean(axis=1)
    est_left = _estimate_border_thickness(horiz_prof, interior_luma, interior_std)
    est_right = _estimate_border_thickness(horiz_prof[::-1], interior_luma, interior_std)
    est_top = _estimate_border_thickness(vert_prof, interior_luma, interior_std)
    est_bottom = _estimate_border_thickness(vert_prof[::-1], interior_luma, interior_std)

    corner_ext = _estimate_corner_ornament_extent(rgba, interior_luma, interior_std)

    # 抽樣偏金色/青銅像素 (R > G > B 且飽和度較高) 與深木像素 (亮度 < 85)
    opaque = alpha >= 200
    r_ch, g_ch, b_ch = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    dark_wood_mask = opaque & (luma >= 15) & (luma <= 85) & (r_ch >= b_ch)
    bronze_mask = opaque & (r_ch > g_ch + 8) & (g_ch > b_ch + 8) & (luma >= 75) & (luma <= 200)
    dark_wood_hex = rgb_to_hex(np.median(rgb[dark_wood_mask], axis=0)) if dark_wood_mask.any() else None
    bronze_hex = rgb_to_hex(np.median(rgb[bronze_mask], axis=0)) if bronze_mask.any() else None

    result: dict[str, Any] = {
        "filename": png_path.name,
        "size": [w, h],
        "interior_hex": interior_hex,
        "interior_luma": round(interior_luma, 2),
        "interior_luma_std": round(interior_std, 2),
        "dark_wood_hex": dark_wood_hex,
        "bronze_hex": bronze_hex,
        "edge_bands": {
            "top": top_e,
            "bottom": bot_e,
            "left": left_e,
            "right": right_e,
        },
        "bevel_delta": {
            "top_minus_bottom_luma": top_minus_bottom,
            "left_minus_right_luma": left_minus_right,
            "has_top_left_45_lighting": bool(
                (top_minus_bottom is not None and top_minus_bottom > 2.0)
                or (left_minus_right is not None and left_minus_right > 2.0)
            ),
        },
        "estimated_border_thickness_px": {
            "left": est_left,
            "right": est_right,
            "top": est_top,
            "bottom": est_bottom,
        },
        "corner_ornament_diag_px": corner_ext,
    }

    if palette_entry:
        prescale_w = palette_entry.get("prescale_width", w)
        prescale_h = palette_entry.get("prescale_height", h)
        scale_x = w / prescale_w if prescale_w else 1.0
        scale_y = h / prescale_h if prescale_h else 1.0
        sm = palette_entry.get("slice_margins")
        cm = palette_entry.get("content_margins")
        cmp_info: dict[str, Any] = {
            "config_width": palette_entry.get("width"),
            "config_height": palette_entry.get("height"),
            "prescale_width": prescale_w,
            "prescale_height": prescale_h,
            "slice_margins": sm,
            "content_margins": cm,
            "opaque_backing_color": palette_entry.get("opaque_backing_color"),
            "scale_orig_over_prescale": [round(scale_x, 3), round(scale_y, 3)],
        }
        if isinstance(sm, list) and len(sm) == 4:
            eff_orig = [
                round(sm[0] * scale_x, 1),
                round(sm[1] * scale_x, 1),
                round(sm[2] * scale_y, 1),
                round(sm[3] * scale_y, 1),
            ]
            cmp_info["slice_margins_scaled_to_orig_px"] = eff_orig
            max_corner = max(corner_ext.values())
            cmp_info["max_corner_diag_px"] = max_corner
            # 角飾在原圖上水平/垂直投影大約為 diag * 0.707；比較是否切進角飾
            corner_proj = round(max_corner * 0.707, 1)
            cmp_info["estimated_corner_proj_px"] = corner_proj
            cmp_info["slice_might_clip_corner"] = bool(min(eff_orig) < corner_proj and max_corner > 0)
        result["palette_comparison"] = cmp_info

    return result


def scan_assets(repo_root: Path) -> dict[str, Any]:
    assets_root = repo_root / "godot" / "assets"
    palette_path = repo_root / "godot" / "ui" / "config" / "ui_theme_palette.json"
    palette_map: dict[str, dict[str, Any]] = {}
    if palette_path.is_file():
        pal_json = json.loads(palette_path.read_text(encoding="utf-8"))
        for entry in pal_json.get("assets", []):
            fname = entry.get("filename")
            if fname:
                palette_map[fname] = entry

    pngs = sorted(assets_root.rglob("*.png")) if assets_root.is_dir() else []
    by_subdir: dict[str, list[dict[str, Any]]] = {}
    all_assets: list[dict[str, Any]] = []
    core_details: list[dict[str, Any]] = []
    white_fringe_files: list[dict[str, Any]] = []
    missing_imports: list[str] = []

    for p in pngs:
        info = analyze_asset_basic(p, assets_root)
        all_assets.append(info)
        by_subdir.setdefault(info["subdir"], []).append(info)
        if info["white_fringe_warning"]:
            white_fringe_files.append({
                "rel_path": info["rel_path"],
                "semi_alpha_pct": info["semi_alpha_pct"],
                "semi_avg_hex": info["semi_avg_hex"],
                "semi_avg_luma": info["semi_avg_luma"],
            })
        if not info["import"].get("exists"):
            missing_imports.append(info["rel_path"])

        if p.name in CORE_INSPECTION_NAMES or any(tok in p.name for tok in ("UI_EXT_", "UI_Plaque_Header_Ebony")):
            core_details.append(analyze_core_asset_detail(p, palette_map.get(p.name)))

    # 明確檢查 UI_EXT 與 beads_sliced
    rel_names = [a["rel_path"] for a in all_assets]
    ui_ext_status = {}
    for tok in EXPECTED_UI_EXT_FILES:
        matches = [r for r in rel_names if tok in r]
        ui_ext_status[tok] = {"present": len(matches) > 0, "matches": matches}
    beads_dir = assets_root / "art" / "UI" / "beads_sliced"
    beads_files = sorted(p.name for p in beads_dir.glob("*.png")) if beads_dir.is_dir() else []
    flat_beads = sorted(r for r in rel_names if re.search(r"UI_Gauge_Bead_[0-4]_", r))
    alt_beads = sorted(set(flat_beads + [r for r in rel_names if "beads_sliced" in r.lower()]))

    subdir_summary = {}
    for sd, items in sorted(by_subdir.items()):
        sizes = sorted({f"{i['width']}x{i['height']}" for i in items})
        modes = sorted({i["mode"] for i in items})
        subdir_summary[sd] = {
            "count": len(items),
            "sizes": sizes,
            "modes": modes,
        }

    return {
        "total_png_count": len(all_assets),
        "missing_import_count": len(missing_imports),
        "missing_imports": missing_imports,
        "subdir_summary": subdir_summary,
        "white_fringe_warnings": white_fringe_files,
        "ui_ext_status": ui_ext_status,
        "beads_sliced_status": {
            "expected_dir_exists": beads_dir.is_dir(),
            "png_count": len(beads_files),
            "files": beads_files,
            "any_matches_in_assets": alt_beads,
        },
        "core_inspections": core_details,
        "all_assets": all_assets,
    }


def scan_ui_code(repo_root: Path) -> dict[str, Any]:
    ui_root = repo_root / "godot" / "ui"
    gd_files = sorted(ui_root.rglob("*.gd")) if ui_root.is_dir() else []

    per_file: list[dict[str, Any]] = []
    totals_formal = {k: 0 for k in SMELL_PATTERNS}
    totals_all = {k: 0 for k in SMELL_PATTERNS}
    blacklist_totals_formal = {k: 0 for k in BLACKLIST_PATTERNS}
    blacklist_totals_all = {k: 0 for k in BLACKLIST_PATTERNS}
    control_gap_summary: list[dict[str, Any]] = []

    for gd in gd_files:
        rel = gd.relative_to(repo_root).as_posix()
        exempt = gd.name in EXEMPT_UI_FILES
        text = gd.read_text(encoding="utf-8", errors="replace")
        lines = text.splitlines()

        smells = {k: 0 for k in SMELL_PATTERNS}
        bl_hits: dict[str, list[dict[str, Any]]] = {k: [] for k in BLACKLIST_PATTERNS}
        close_btn_samples: list[str] = []

        for idx, raw_line in enumerate(lines, start=1):
            # 忽略純註解行（## 或 # 開頭）以避免把設計說明誤計成畫面文案
            stripped = raw_line.strip()
            is_comment = stripped.startswith("#")
            if not is_comment:
                code_part = raw_line
                for k, pat in SMELL_PATTERNS.items():
                    if k == "direct_visible_assign":
                        # 排除註解與條件式中的 ==
                        if pat.search(code_part) and not re.search(r"visible\s*==|visible\s*!=", code_part):
                            smells[k] += 1
                    else:
                        smells[k] += len(pat.findall(code_part))

                for k, pat in BLACKLIST_PATTERNS.items():
                    m = pat.search(code_part)
                    if m:
                        bl_hits[k].append({
                            "line": idx,
                            "match": m.group(0),
                            "snippet": stripped[:140],
                        })

                if re.search(r"關閉|×|✕|返回", code_part) and ("Button" in code_part or "text" in code_part):
                    close_btn_samples.append(f"L{idx}: {stripped[:100]}")

        for k, v in smells.items():
            totals_all[k] += v
            if not exempt:
                totals_formal[k] += v

        bl_counts = {k: len(v) for k, v in bl_hits.items()}
        for k, v in bl_counts.items():
            blacklist_totals_all[k] += v
            if not exempt:
                blacklist_totals_formal[k] += v

        per_file.append({
            "rel_path": rel,
            "exempt": exempt,
            "line_count": len(lines),
            "smells": smells,
            "blacklist_counts": bl_counts,
            "blacklist_hits": {k: v for k, v in bl_hits.items() if v},
        })

        if any(smells[k] > 0 for k in ("OptionButton", "CheckBox", "HSlider", "ProgressBar", "TabContainer_TabBar")) or close_btn_samples:
            control_gap_summary.append({
                "rel_path": rel,
                "exempt": exempt,
                "OptionButton": smells["OptionButton"],
                "CheckBox": smells["CheckBox"],
                "HSlider": smells["HSlider"],
                "ProgressBar": smells["ProgressBar"],
                "TabContainer_TabBar": smells["TabContainer_TabBar"],
                "close_btn_samples": close_btn_samples[:5],
            })

    return {
        "scanned_file_count": len(gd_files),
        "exempt_files": sorted(EXEMPT_UI_FILES),
        "smell_totals_formal": totals_formal,
        "smell_totals_all": totals_all,
        "blacklist_totals_formal": blacklist_totals_formal,
        "blacklist_totals_all": blacklist_totals_all,
        "control_gap_summary": control_gap_summary,
        "per_file": per_file,
    }


def scan_ui_tests(repo_root: Path) -> dict[str, Any]:
    tests_root = repo_root / "godot" / "tests"
    if not tests_root.is_dir():
        return {"ui_test_files": []}

    ui_tests = []
    for p in sorted(tests_root.glob("*.gd")):
        if not UI_TEST_HINT_RE.search(p.name):
            continue
        text = p.read_text(encoding="utf-8", errors="replace")
        hits: dict[str, list[dict[str, Any]]] = {k: [] for k in OLD_TEST_PATTERNS}
        for idx, line in enumerate(text.splitlines(), start=1):
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            for k, pat in OLD_TEST_PATTERNS.items():
                if pat.search(stripped):
                    hits[k].append({
                        "line": idx,
                        "snippet": stripped[:140],
                    })
        ui_tests.append({
            "rel_path": p.relative_to(repo_root).as_posix(),
            "counts": {k: len(v) for k, v in hits.items()},
            "hits": {k: v for k, v in hits.items() if v},
        })

    return {
        "ui_test_count": len(ui_tests),
        "ui_test_files": ui_tests,
    }


def build_markdown_report(summary: dict[str, Any]) -> str:
    a = summary["assets"]
    c = summary["ui_code"]
    t = summary["ui_tests"]

    lines: list[str] = [
        "# 《白銀世紀》美術資產、UI 壞味道與舊測試斷言審計報告",
        "",
        "## 1. 美術貼圖總覽（`godot/assets/`）",
        f"- 掃描 PNG 總數：**{a['total_png_count']}** 張 ｜ 缺失 `.import`：**{a['missing_import_count']}** 張",
        "",
        "| 子目錄 | 張數 | 像素尺寸 | 色彩模式 |",
        "|---|---:|---|---|",
    ]
    for sd, info in a["subdir_summary"].items():
        lines.append(f"| `{sd}` | {info['count']} | {', '.join(info['sizes'])} | {', '.join(info['modes'])} |")

    lines.extend(["", "### UI_EXT 與預切圓珠檢查"])
    for tok, st in a["ui_ext_status"].items():
        mark = "已存在" if st["present"] else "尚未匯入"
        lines.append(f"- `{tok}`：{mark} {st['matches'] if st['matches'] else ''}")
    bs = a["beads_sliced_status"]
    flat_cnt = len(bs.get("any_matches_in_assets", []))
    lines.append(f"- 預切圓珠（平放於 `art/UI/` 或 `beads_sliced/`）：{'已到位' if flat_cnt > 0 or bs['expected_dir_exists'] else '尚未匯入'}（平放匹配 {flat_cnt} 張 / 子目錄 {bs['png_count']} 張）")

    if a["white_fringe_warnings"]:
        lines.extend(["", "### 半透明亮灰殘邊警告（`0 < alpha < 240` 且平均亮度 >= 200）"])
        for wf in a["white_fringe_warnings"]:
            lines.append(f"- `{wf['rel_path']}`：半透明 {wf['semi_alpha_pct']}%，平均色 `{wf['semi_avg_hex']}`（luma {wf['semi_avg_luma']}）")
    else:
        lines.extend(["", "### 半透明亮灰殘邊警告", "- 未檢出明顯慘白殘邊（半透明比例 >= 0.5% 且亮度 >= 200）。"])

    lines.extend([
        "",
        "### 核心器物色盤、左上 45° 受光與 9-Slice 對照",
        "| 檔名 | 尺寸 | 框內底色 | 深木色 | 青銅色 | 上-下明度差 | 左-右明度差 | 估算框厚(L/R/T/B) | 角飾斜向(最大px) | 切片對照 |",
        "|---|---|---|---|---|---:|---:|---|---:|---|",
    ])
    for item in a["core_inspections"]:
        eb = item["estimated_border_thickness_px"]
        bd = item["bevel_delta"]
        mc = max(item["corner_ornament_diag_px"].values())
        pc = item.get("palette_comparison")
        pc_str = "—"
        if pc:
            flag = "⚠恐切角飾" if pc.get("slice_might_clip_corner") else "安全"
            pc_str = f"slice={pc.get('slice_margins')} / orig≈{pc.get('slice_margins_scaled_to_orig_px')} ({flag})"
        lines.append(
            f"| `{item['filename']}` | {item['size'][0]}×{item['size'][1]} | `{item['interior_hex']}` (σ={item['interior_luma_std']}) "
            f"| `{item['dark_wood_hex']}` | `{item['bronze_hex']}` | {bd['top_minus_bottom_luma']} | {bd['left_minus_right_luma']} "
            f"| {eb['left']}/{eb['right']}/{eb['top']}/{eb['bottom']} | {mc} | {pc_str} |"
        )

    lines.extend([
        "",
        "## 2. UI 程式碼壞味道與文案黑名單（`godot/ui/`）",
        f"- 掃描 GDScript 檔數：**{c['scanned_file_count']}**（豁免：`{', '.join(c['exempt_files'])}`）",
        "",
        "| 指標 | 正式 UI 合計 | 含豁免總計 |",
        "|---|---:|---:|",
    ])
    for k, lbl in SMELL_LABELS.items():
        lines.append(f"| `{lbl}` | {c['smell_totals_formal'][k]} | {c['smell_totals_all'][k]} |")

    lines.extend(["", "### 黑名單文案合計", "| 項目 | 正式 UI 合計 | 含豁免總計 |", "|---|---:|---:|"])
    for k, lbl in BLACKLIST_LABELS.items():
        lines.append(f"| {lbl} | {c['blacklist_totals_formal'][k]} | {c['blacklist_totals_all'][k]} |")

    lines.extend(["", "### 各檔壞味道明細（僅列有命中的檔案）", "| 檔案 | StyleBoxFlat | ColorRect | Sep | Option | Check | Slider | Tab | Prog | visible= | 黑名單總數 |", "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"])
    for pf in c["per_file"]:
        sm = pf["smells"]
        bl_sum = sum(pf["blacklist_counts"].values())
        if sum(sm.values()) == 0 and bl_sum == 0:
            continue
        tag = f"`{pf['rel_path']}`" + (" (豁免)" if pf["exempt"] else "")
        lines.append(
            f"| {tag} | {sm['StyleBoxFlat']} | {sm['ColorRect']} | {sm['HSepator_VSeparator']} | "
            f"{sm['OptionButton']} | {sm['CheckBox']} | {sm['HSlider']} | {sm['TabContainer_TabBar']} | "
            f"{sm['ProgressBar']} | {sm['direct_visible_assign']} | {bl_sum} |"
        )

    lines.extend([
        "",
        "## 3. 既有 UI 煙霧測試舊假設盤點（`godot/tests/`）",
        f"- 辨識 UI 相關測試檔：**{t['ui_test_count']}** 套",
        "",
        "| 測試檔 | 硬編碼尺寸/座標 | 舊按鈕/黑名單字 | `.visible` | `get_instance_id()` |",
        "|---|---:|---:|---:|---:|",
    ])
    for tf in t["ui_test_files"]:
        cnt = tf["counts"]
        lines.append(
            f"| `{tf['rel_path']}` | {cnt['hardcoded_dims']} | {cnt['old_button_or_blacklist_text']} | "
            f"{cnt['visible_assert']} | {cnt['instance_id_assert']} |"
        )

    lines.append("")
    return "\n".join(lines)


def main() -> int:
    default_root = Path(__file__).resolve().parent.parent.parent
    parser = argparse.ArgumentParser(description="《白銀世紀》美術資產與 UI 壞味道審計工具")
    parser.add_argument("--repo-root", type=Path, default=default_root, help="倉庫根目錄路徑")
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=default_root / "artifacts" / "visual_audit",
        help="報告輸出目錄（預設 artifacts/visual_audit）",
    )
    args = parser.parse_args()

    repo_root = args.repo_root.resolve()
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    summary = {
        "repo_root": str(repo_root),
        "assets": scan_assets(repo_root),
        "ui_code": scan_ui_code(repo_root),
        "ui_tests": scan_ui_tests(repo_root),
    }

    json_path = out_dir / "audit_summary.json"
    md_path = out_dir / "audit_report.md"
    json_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    md_path.write_text(build_markdown_report(summary), encoding="utf-8")
    print(f"Audit complete: {json_path} & {md_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
