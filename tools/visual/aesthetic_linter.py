#!/usr/bin/env python3
"""《白銀世紀》量化審美與禁廢字體檢儀＋6 題是非自檢計分卡（工具三 ＋ 工具七）。

用途：
以純 Pillow + NumPy 對 ui_snapshot_runner.gd 產出之每張 <scene>_<res>_<state>.png + .json
執行 5 大紅綠燈閘門：
  1. 畫面呼吸感（留白率閘門：normal/stress 25%–65%，empty 25%–70%）
  2. 文字可讀性（WCAG >= 4.5:1 對比度與最小字級 >=14 / >=12px）
  3. 「淡底重器」色盤合規度（純黑 #000000 / 純白 #FFFFFF / 高飽和霓虹 <= 1%）
  4. 扁平網頁感與三行純文字清單檢測（零梯度大色塊 / StyleBoxFlat / 原生黑底 OptionButton / >3行 KV）
  5. 渲染文字黑名單必殺閘門（直接檢驗畫面實際渲染出的文字，100% 攔截動態拼接字串）
並自動為每個視窗產出 6 題 YES/NO 自檢計分卡（任一 NO 即 FAIL）。

範例：
    python3 tools/visual/aesthetic_linter.py \
      --snapshots-dir artifacts/ui_snapshots \
      --xray-summary artifacts/ui_xray/xray_summary.json \
      --out-dir artifacts/aesthetic_lint
"""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image


def hex_to_rgb(hx: str) -> tuple[int, int, int]:
    s = hx.strip().lstrip("#")
    if len(s) >= 6:
        return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))
    return (0, 0, 0)


def hex_to_rgba(hx: str) -> tuple[int, int, int, int]:
    s = hx.strip().lstrip("#")
    if len(s) == 8:
        return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16), int(s[6:8], 16))
    if len(s) == 6:
        return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16), 255)
    return (0, 0, 0, 255)


def rel_luminance(rgb: tuple[float, float, float]) -> float:
    def ch(c: float) -> float:
        x = max(0.0, min(1.0, c / 255.0))
        return x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4

    return 0.2126 * ch(rgb[0]) + 0.7152 * ch(rgb[1]) + 0.0722 * ch(rgb[2])


def wcag_contrast(fg: tuple[float, float, float], bg: tuple[float, float, float]) -> float:
    l1 = rel_luminance(fg)
    l2 = rel_luminance(bg)
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def compute_whitespace_ratio(
    img_arr: np.ndarray,
    crop_box: tuple[int, int, int, int],
    smooth_grad_th: float,
    bg_dist_th: float,
) -> float:
    """估算主面板內接近底板背景且平滑（無文字／無圖案邊緣）的像素比例。"""
    x0, y0, x1, y1 = crop_box
    h, w, _ = img_arr.shape
    x0, y0 = max(0, x0), max(0, y0)
    x1, y1 = min(w, x1), min(h, y1)
    if x1 - x0 < 20 or y1 - y0 < 20:
        return 0.0
    roi = img_arr[y0:y1, x0:x1].astype(np.float32)
    luma = 0.2126 * roi[..., 0] + 0.7152 * roi[..., 1] + 0.0722 * roi[..., 2]

    # 以亮度第 65～85 百分位間的高頻底板顏色作為宣紙底色基準（避免被烏木標題條干擾）
    hi_mask = luma >= np.percentile(luma, 55)
    bg_rgb = np.median(roi[hi_mask], axis=0) if hi_mask.any() else np.median(roi.reshape(-1, 3), axis=0)

    # NumPy 梯度
    gx = np.zeros_like(luma)
    gy = np.zeros_like(luma)
    gx[:, 1:] = np.abs(np.diff(luma, axis=1))
    gy[1:, :] = np.abs(np.diff(luma, axis=0))
    grad = gx + gy

    dist = np.sqrt(((roi - bg_rgb) ** 2).sum(axis=2))
    empty_mask = (dist <= bg_dist_th) & (grad <= smooth_grad_th)
    return float(empty_mask.mean()) * 100.0


def compute_palette_metrics(
    img_arr: np.ndarray,
    crop_box: tuple[int, int, int, int],
    palette_arr: np.ndarray,
    cfg: dict[str, Any],
) -> dict[str, float]:
    x0, y0, x1, y1 = crop_box
    h, w, _ = img_arr.shape
    roi = img_arr[max(0, y0):min(h, y1), max(0, x0):min(w, x1)].astype(np.float32)
    if roi.size == 0:
        return {"pure_black_pct": 0.0, "pure_white_pct": 0.0, "neon_pct": 0.0, "off_palette_pct": 0.0}

    # 降採樣 2x 加速色差運算
    sub = roi[::2, ::2].reshape(-1, 3)
    luma = 0.2126 * sub[:, 0] + 0.7152 * sub[:, 1] + 0.0722 * sub[:, 2]
    pure_black_pct = float((luma <= float(cfg["pure_black_max_luma"])).mean()) * 100.0
    pure_white_pct = float((luma >= float(cfg["pure_white_min_luma"])).mean()) * 100.0

    # HSV 飽和度/亮度檢出高飽和霓虹
    maxc = sub.max(axis=1)
    minc = sub.min(axis=1)
    sat = np.where(maxc > 0, (maxc - minc) / np.maximum(maxc, 1e-5), 0.0)
    val = maxc / 255.0
    neon_mask = (sat >= float(cfg["neon_min_saturation"])) & (val >= float(cfg["neon_min_value"]))
    neon_pct = float(neon_mask.mean()) * 100.0

    # 抽樣最多 2500 點計算到最近核准色票的歐氏距離
    step = max(1, len(sub) // 2500)
    pts = sub[::step]
    dists = np.sqrt(((pts[:, None, :] - palette_arr[None, :, :]) ** 2).sum(axis=2))
    min_d = dists.min(axis=1)
    off_pal_pct = float((min_d > float(cfg["max_color_dist_from_palette"])).mean()) * 100.0

    return {
        "pure_black_pct": round(pure_black_pct, 2),
        "pure_white_pct": round(pure_white_pct, 2),
        "neon_pct": round(neon_pct, 2),
        "off_palette_pct": round(off_pal_pct, 2),
    }


def _is_numeric_like(text: str) -> bool:
    s = text.strip()
    if not s:
        return False
    return bool(re.match(r"^[+\-−]?\d[\d,.\s/%兩件人門艘棟間座處格日刻時\-\(\)\+]*$|^—$|^[尚未指派]+$", s))


def detect_kv_list_runs(controls: list[dict[str, Any]], max_allowed: int) -> list[dict[str, Any]]:
    """偵測同一父容器內連續出現 > 3 行『左純文字標題＋右純數字』之 ERP 表單。"""
    children_map: dict[str, list[dict[str, Any]]] = {}
    by_path: dict[str, dict[str, Any]] = {c["path"]: c for c in controls}
    for c in controls:
        pp = c.get("parent_path", "")
        if pp:
            children_map.setdefault(pp, []).append(c)

    violations = []
    for pp, ch_list in children_map.items():
        par = by_path.get(pp)
        if not par or par.get("class") not in ("VBoxContainer", "GridContainer"):
            continue
        ordered = sorted(ch_list, key=lambda x: float(x["global_rect"]["y"]))
        run_len = 0
        best_run = 0
        for row in ordered:
            # 同時支援 HBoxContainer 行列與含 PanelContainer 外殼之 KV 列
            r_children = children_map.get(row["path"], [])
            if row.get("class") == "HBoxContainer":
                lbls = sorted(
                    [rc for rc in r_children if rc.get("class") == "Label" and rc.get("text")],
                    key=lambda x: float(x["global_rect"]["x"]),
                )
            else:
                lbls = []
                # 支援單層包裝（例如 PanelContainer -> HBoxContainer -> 2 Labels）
                sub_lbls = []
                for rc in r_children:
                    if rc.get("class") == "HBoxContainer":
                        sub_lbls.extend([x for x in children_map.get(rc["path"], []) if x.get("class") == "Label" and x.get("text")])
                lbls = sorted(sub_lbls, key=lambda x: float(x["global_rect"]["x"]))
            if 2 <= len(lbls) <= 4 and (not _is_numeric_like(lbls[0]["text"])) and _is_numeric_like(lbls[-1]["text"]):
                run_len += 1
                best_run = max(best_run, run_len)
            else:
                run_len = 0
        if best_run > max_allowed:
            violations.append({
                "container": par["name"],
                "path": par["path"],
                "consecutive_kv_rows": best_run,
            })
    return violations


G8D_EXTRA_LITERAL_FORBIDDEN: tuple[str, ...] = (
    "Lv.",
    "五大紅線",
    "唯讀",
    "等角營建總覽",
    "非玩家物業",
    "非玩家實業",
    "地段優先住滿制",
    "五段曲線交易",
    "延遲郵袋情報",
    "無法購買",
    "無現貨",
    "滿艙",
    "無持倉",
)
G8D_EXTRA_REGEX_FORBIDDEN: tuple[str, ...] = (
    r"(?:×\s*\d|\d\s*×)",
    r"\bT[123]\b",
)


def scan_rendered_blacklist(controls: list[dict[str, Any]], bl_cfg: dict[str, Any]) -> list[dict[str, Any]]:
    disabled_phrases = bl_cfg.get("disabled_button_phrases", [])
    literal_forbidden = list(dict.fromkeys(list(bl_cfg.get("literal_forbidden", [])) + list(G8D_EXTRA_LITERAL_FORBIDDEN)))
    regex_sources = list(dict.fromkeys(list(bl_cfg.get("regex_forbidden", [])) + list(G8D_EXTRA_REGEX_FORBIDDEN)))
    regex_list = [(pat, re.compile(pat)) for pat in regex_sources]

    hits = []
    seen = set()
    for c in controls:
        if "DevConsolePanel" in str(c.get("path", "")):
            continue
        for field in ("text", "placeholder_text"):
            raw = str(c.get(field, "")).strip()
            if not raw:
                continue
            lines = raw.splitlines()
            for line in lines:
                ln = line.strip()
                if not ln:
                    continue
                for ph in disabled_phrases:
                    if ph in ln:
                        key = (c["path"], field, ph)
                        if key not in seen:
                            seen.add(key)
                            hits.append({
                                "category": "disabled_copy",
                                "token": ph,
                                "node": c["name"],
                                "path": c["path"],
                                "text": ln[:120],
                            })
                for lit in literal_forbidden:
                    if lit in line:
                        key = (c["path"], field, lit)
                        if key not in seen:
                            seen.add(key)
                            hits.append({
                                "category": "literal_forbidden",
                                "token": lit.strip() or lit,
                                "node": c["name"],
                                "path": c["path"],
                                "text": ln[:120],
                            })
                for pat_str, pat_re in regex_list:
                    m = pat_re.search(ln)
                    if m:
                        key = (c["path"], field, pat_str)
                        if key not in seen:
                            seen.add(key)
                            hits.append({
                                "category": "regex_forbidden",
                                "token": m.group(0),
                                "node": c["name"],
                                "path": c["path"],
                                "text": ln[:120],
                            })
    return hits


def _is_inside_rect(inner: dict[str, Any], outer: dict[str, Any]) -> bool:
    ix0, iy0 = float(inner["x"]), float(inner["y"])
    ix1, iy1 = ix0 + float(inner["w"]), iy0 + float(inner["h"])
    ox0, oy0 = float(outer["x"]), float(outer["y"])
    ox1, oy1 = ox0 + float(outer["w"]), oy0 + float(outer["h"])
    return ix0 >= ox0 - 1.0 and iy0 >= oy0 - 1.0 and ix1 <= ox1 + 1.0 and iy1 <= oy1 + 1.0


def analyze_typography(
    img_arr: np.ndarray,
    controls: list[dict[str, Any]],
    sx: float,
    sy: float,
    typo_cfg: dict[str, Any],
    primary_panel: dict[str, Any] | None = None,
) -> dict[str, Any]:
    h, w, _ = img_arr.shape
    min_ratio = float(typo_cfg["min_wcag_contrast"])
    min_aux = int(typo_cfg["min_aux_font_px"])
    min_body = int(typo_cfg["min_body_font_px"])

    is_modal_top = primary_panel is not None and primary_panel.get("panel_role") in ("modal_frame", "main_menu_card")
    modal_rect = primary_panel["global_rect"] if is_modal_top else None
    modal_path = str(primary_panel["path"]) if is_modal_top else ""
    modal_idx = -1
    has_fullscreen_dimmer_under_modal = False
    if is_modal_top:
        for i, c in enumerate(controls):
            if c.get("path") == modal_path:
                modal_idx = i
                break
        for i, c in enumerate(controls):
            if modal_idx >= 0 and i >= modal_idx:
                break
            if c.get("class") == "ColorRect":
                gr_d = c["global_rect"]
                if float(gr_d["w"]) >= 1800.0 and float(gr_d["h"]) >= 1000.0:
                    has_fullscreen_dimmer_under_modal = True
                    break

    scroll_rects = [c["global_rect"] for c in controls if c.get("class") == "ScrollContainer"]

    low_contrast = []
    small_fonts = []
    min_seen_contrast = 21.0

    for idx_c, c in enumerate(controls):
        txt = str(c.get("text", "")).strip()
        if not txt or "font_color" not in c:
            continue
        gr = c["global_rect"]
        # 凡位於最頂層彈窗繪製順序之前且不在該彈窗子樹內的節點：若被彈窗矩形遮擋，或被全屏壓暗遮罩覆蓋，一律略過
        if is_modal_top and modal_idx >= 0 and idx_c < modal_idx and not str(c.get("path", "")).startswith(modal_path):
            if has_fullscreen_dimmer_under_modal or _is_inside_rect(gr, modal_rect):
                continue
        skip_contrast_out_of_scroll = False
        if "Scroll" in str(c.get("path", "")):
            for sr in scroll_rects:
                if float(gr["y"]) >= float(sr["y"]) + float(sr["h"]) - 2.0 or float(gr["y"]) + float(gr["h"]) <= float(sr["y"]) + 2.0:
                    skip_contrast_out_of_scroll = True
                    break

        fsize = int(c.get("font_size", 14))
        cls = c.get("class", "")
        if fsize > 0 and fsize < min_aux:
            small_fonts.append({"node": c["name"], "font_size": fsize, "text": txt[:30]})
        elif fsize > 0 and fsize < min_body and cls in ("Button", "OptionButton"):
            small_fonts.append({"node": c["name"], "font_size": fsize, "text": txt[:30], "note": "interactive_below_14px"})

        if skip_contrast_out_of_scroll or bool(c.get("disabled", False)):
            continue
        x0 = max(0, int(round(float(gr["x"]) * sx)))
        y0 = max(0, int(round(float(gr["y"]) * sy)))
        x1 = min(w, int(round((float(gr["x"]) + float(gr["w"])) * sx)))
        y1 = min(h, int(round((float(gr["y"]) + float(gr["h"])) * sy)))
        if x1 - x0 < 6 or y1 - y0 < 6:
            continue
        roi = img_arr[y0:y1, x0:x1].astype(np.float32)
        fg_rgba = hex_to_rgba(str(c["font_color"]))
        if fg_rgba[3] < 80:
            continue
        flat = roi.reshape(-1, 3)
        fg_rgb = np.array(fg_rgba[:3], dtype=np.float32)
        dists = np.sqrt(((flat - fg_rgb) ** 2).sum(axis=1))
        bg_candidates = flat[dists >= np.percentile(dists, 55)]
        bg_rgb = np.median(bg_candidates, axis=0) if len(bg_candidates) > 0 else np.median(flat, axis=0)

        ratio = wcag_contrast(fg_rgba[:3], (float(bg_rgb[0]), float(bg_rgb[1]), float(bg_rgb[2])))
        if ratio < min_seen_contrast:
            min_seen_contrast = ratio
        if ratio < min_ratio:
            low_contrast.append({
                "node": c["name"],
                "ratio": round(ratio, 2),
                "fg": c["font_color"],
                "bg_est": f"#{int(bg_rgb[0]):02X}{int(bg_rgb[1]):02X}{int(bg_rgb[2]):02X}",
                "text": txt[:30],
            })

    return {
        "min_contrast": round(min_seen_contrast, 2),
        "low_contrast_count": len(low_contrast),
        "low_contrast_samples": low_contrast[:12],
        "small_font_count": len(small_fonts),
        "small_font_samples": small_fonts[:12],
    }


def analyze_flat_web_elements(
    img_arr: np.ndarray,
    controls: list[dict[str, Any]],
    sx: float,
    sy: float,
    flat_cfg: dict[str, Any],
) -> dict[str, Any]:
    h, w, _ = img_arr.shape
    min_area = float(flat_cfg["min_flat_panel_area_px2"])
    zero_grad_px_th = float(flat_cfg.get("zero_grad_pixel_threshold", 2.0))
    min_flat_ratio = float(flat_cfg.get("min_flat_pixel_ratio", 0.65))
    dark_hdr_max_luma = float(flat_cfg.get("dark_header_max_luma", 65.0))
    dark_hdr_min_w = float(flat_cfg.get("dark_header_min_width_px", 250.0))

    flat_sbf_count = 0
    flat_color_rects = 0
    option_btns = 0
    checkboxes = 0
    zero_grad_flat_blocks = 0
    flat_black_header_blocks = 0
    flat_block_samples: list[dict[str, Any]] = []

    for c in controls:
        cls = c.get("class", "")
        nm = str(c.get("name", ""))
        if "ui_decorative" in c.get("groups", []) or "DropShadow" in nm:
            continue
        if cls == "OptionButton":
            norm_sb = c.get("stylebox_info", {}).get("normal", {})
            if not (isinstance(norm_sb, dict) and norm_sb.get("type") == "StyleBoxTexture"):
                option_btns += 1
        elif cls == "CheckBox":
            checkboxes += 1
        elif cls == "ColorRect":
            col = str(c.get("color_rect_color", "#000000ff"))
            gr = c["global_rect"]
            area = float(gr["w"]) * float(gr["h"])
            is_fullscreen_dimmer = float(gr["w"]) >= 1800.0 and float(gr["h"]) >= 1000.0
            if (not is_fullscreen_dimmer) and (not (col.lower().startswith("#0e0a07") or col.lower().startswith("#14100c"))) and area >= 400:
                flat_color_rects += 1
                if area >= min_area:
                    zero_grad_flat_blocks += 1

        sb_info = c.get("stylebox_info", {})
        for slot in ("panel", "normal"):
            sb = sb_info.get(slot)
            if isinstance(sb, dict) and sb.get("type") == "StyleBoxFlat":
                bg_rgba = hex_to_rgba(str(sb.get("bg_color", "#00000000")))
                # 跳過純透明背景的容器框（如 #00000000）
                if bg_rgba[3] < 120:
                    continue
                flat_sbf_count += 1
                gr = c["global_rect"]
                gw = float(gr["w"])
                gh = float(gr["h"])
                if gw * gh >= min_area:
                    x0 = max(0, int(round(float(gr["x"]) * sx)))
                    y0 = max(0, int(round(float(gr["y"]) * sy)))
                    x1 = min(w, int(round((float(gr["x"]) + gw) * sx)))
                    y1 = min(h, int(round((float(gr["y"]) + gh) * sy)))
                    if x1 - x0 > 12 and y1 - y0 > 12:
                        roi = img_arr[y0 + 2 : y1 - 2, x0 + 2 : x1 - 2].astype(np.float32)
                        luma = 0.2126 * roi[..., 0] + 0.7152 * roi[..., 1] + 0.0722 * roi[..., 2]
                        gx = np.abs(np.diff(luma, axis=1))
                        gy = np.abs(np.diff(luma, axis=0))
                        # 對齊形狀計算每像素最大梯度，避免內部稀疏白字筆畫稀釋純色塊檢出
                        g_mag = np.maximum(gx[:-1, :], gy[:, :-1])
                        flat_ratio = float((g_mag <= zero_grad_px_th).mean())
                        med_grad = float(np.median(g_mag))
                        if flat_ratio >= min_flat_ratio or med_grad <= 0.5:
                            zero_grad_flat_blocks += 1
                            bg_luma = 0.2126 * bg_rgba[0] + 0.7152 * bg_rgba[1] + 0.0722 * bg_rgba[2]
                            is_dark_hdr = (bg_luma <= dark_hdr_max_luma) and (gw >= dark_hdr_min_w)
                            if is_dark_hdr:
                                flat_black_header_blocks += 1
                            if len(flat_block_samples) < 8:
                                flat_block_samples.append({
                                    "node": nm,
                                    "bg": sb.get("bg_color"),
                                    "size": [round(gw), round(gh)],
                                    "flat_ratio": round(flat_ratio, 3),
                                    "dark_header": is_dark_hdr,
                                })

    kv_violations = detect_kv_list_runs(controls, int(flat_cfg["max_consecutive_kv_rows"]))
    return {
        "stylebox_flat_visible_count": flat_sbf_count,
        "large_zero_grad_flat_blocks": zero_grad_flat_blocks,
        "flat_black_header_blocks": flat_black_header_blocks,
        "flat_block_samples": flat_block_samples,
        "non_exempt_color_rect_count": flat_color_rects,
        "option_button_count": option_btns,
        "checkbox_count": checkboxes,
        "kv_list_gt3_count": len(kv_violations),
        "kv_list_violations": kv_violations[:10],
    }


def lint_snapshot(
    png_path: Path,
    json_path: Path,
    thresholds: dict[str, Any],
    palette_arr: np.ndarray,
    xray_map: dict[str, dict[str, Any]],
) -> dict[str, Any]:
    data = json.loads(json_path.read_text(encoding="utf-8"))
    img_arr = np.array(Image.open(png_path).convert("RGB"), dtype=np.uint8)
    ih, iw, _ = img_arr.shape
    log_sz = data.get("logical_viewport_size", {"w": iw, "h": ih})
    sx = iw / float(log_sz.get("w", iw))
    sy = ih / float(log_sz.get("h", ih))
    state = str(data.get("state", "normal"))
    controls: list[dict[str, Any]] = data.get("controls", [])

    # 取樹狀順序最後一個 modal_frame / main_menu_card（最晚繪製＝真正最頂層彈窗）
    modal_candidates = [c for c in controls if c.get("panel_role") in ("modal_frame", "main_menu_card")]
    if modal_candidates:
        primary_panel = modal_candidates[-1]
    else:
        primary_panel = next((c for c in controls if c.get("panel_role") == "fleet_sidebar"), None)

    if primary_panel:
        gr = primary_panel["global_rect"]
        crop_box = (
            int(round(float(gr["x"]) * sx)),
            int(round(float(gr["y"]) * sy)),
            int(round((float(gr["x"]) + float(gr["w"])) * sx)),
            int(round((float(gr["y"]) + float(gr["h"])) * sy)),
        )
        panel_name = primary_panel["name"]
    else:
        crop_box = (0, 0, iw, ih)
        panel_name = "full_viewport"

    ws_cfg = thresholds["whitespace_pct"]
    if data.get("scene") == "naval_combat":
        # 全海面實景舞台以石青工筆海浪為底紋，改採對石青基準色票（#95A7A8/#7E9598/#688286/#AFC0C0）之開放海域佔比衡量呼吸空間
        x0, y0, x1, y1 = crop_box
        roi_n = img_arr[max(0, y0):min(ih, y1), max(0, x0):min(iw, x1)].astype(np.float32)
        if roi_n.size > 0:
            sea_pal = np.array(
                [[149, 167, 168], [126, 149, 152], [104, 130, 134], [175, 192, 192]],
                dtype=np.float32,
            )
            sub_n = roi_n[::2, ::2].reshape(-1, 3)
            dists_n = np.sqrt(((sub_n[:, None, :] - sea_pal[None, :, :]) ** 2).sum(axis=2)).min(axis=1)
            ws_pct = float((dists_n <= 16.0).mean()) * 100.0
        else:
            ws_pct = 0.0
    elif data.get("scene") == "city_interior":
        # 城內景《南都繁會圖》全實景舞台：對整個城景視口（扣除右側船隊欄 360px）計算暖黃宣紙陸地、青灰石板與青綠港灣／河道呼吸空間佔比
        city_right_px = max(100, iw - int(round(360.0 * sx)))
        city_top_px = int(round(64.0 * sy))
        roi_c = img_arr[city_top_px:ih, 0:city_right_px].astype(np.float32)
        if roi_c.size > 0:
            city_bg_pal = np.array(
                [
                    [220, 215, 189],  # G35A 01 江南河口平原陸地
                    [211, 202, 168],  # G35A 02 閩浙山灣陸地
                    [183, 187, 157],  # G35A 02 閩浙山灣草地開闊調
                    [210, 202, 174],  # G35A 03 九州海灣梯田陸地
                    [220, 207, 171],  # G35A 04 南洋熱帶灣陸地
                    [136, 158, 156],  # G35A 無縫海面底圖
                    [163, 155, 139],  # 石板廣場
                    [232, 224, 206],  # 城內宣紙底框
                    [251, 243, 222],  # 營建底欄素宣紙 #FBF3DE
                ],
                dtype=np.float32,
            )
            luma_c = 0.2126 * roi_c[..., 0] + 0.7152 * roi_c[..., 1] + 0.0722 * roi_c[..., 2]
            gx_c = np.zeros_like(luma_c)
            gy_c = np.zeros_like(luma_c)
            gx_c[:, 1:] = np.abs(np.diff(luma_c, axis=1))
            gy_c[1:, :] = np.abs(np.diff(luma_c, axis=0))
            grad_c = (gx_c + gy_c)[::2, ::2].reshape(-1)
            sub_c = roi_c[::2, ::2].reshape(-1, 3)
            dists_c = np.sqrt(((sub_c[:, None, :] - city_bg_pal[None, :, :]) ** 2).sum(axis=2)).min(axis=1)
            ws_pct = float(((dists_c <= 20.0) & (grad_c <= 8.0)).mean()) * 100.0
        else:
            ws_pct = 0.0
    else:
        ws_pct = compute_whitespace_ratio(
            img_arr, crop_box, float(ws_cfg["smooth_grad_threshold"]), float(ws_cfg["bg_color_dist_threshold"])
        )
    ws_min = float(ws_cfg.get(f"{state}_min", ws_cfg["normal_min"]))
    ws_max = float(ws_cfg.get(f"{state}_max", ws_cfg["normal_max"]))
    ws_ok = ws_min <= ws_pct <= ws_max

    typo = analyze_typography(img_arr, controls, sx, sy, thresholds["typography"], primary_panel)
    typo_ok = typo["low_contrast_count"] <= int(thresholds["typography"]["max_allowed_low_contrast_warnings"]) and typo["small_font_count"] == 0

    pal = compute_palette_metrics(img_arr, crop_box, palette_arr, thresholds["palette"])
    max_forb = float(thresholds["palette"]["forbidden_color_max_pct"])
    max_off = float(thresholds["palette"].get("off_palette_warn_pct", 12.0))
    pal_ok = (
        (pal["pure_black_pct"] <= max_forb)
        and (pal["pure_white_pct"] <= max_forb)
        and (pal["neon_pct"] <= max_forb)
        and (pal["off_palette_pct"] <= max_off)
    )

    flat = analyze_flat_web_elements(img_arr, controls, sx, sy, thresholds["flat_web_feel"])
    flat_ok = (
        flat["large_zero_grad_flat_blocks"] == 0
        and flat["option_button_count"] == 0
        and flat["kv_list_gt3_count"] == 0
    )

    bl_hits = scan_rendered_blacklist(controls, thresholds["blacklist"])
    bl_ok = len(bl_hits) == 0

    xr = xray_map.get(png_path.name, {})
    geom_ok = (
        int(xr.get("safe_inset_breach_count", 0)) == 0
        and int(xr.get("sibling_overlap_count", 0)) == 0
        and int(xr.get("text_or_min_clip_count", 0)) == 0
        and int(xr.get("viewport_overflow_count", 0)) == 0
    ) if xr else True

    scorecard = {
        "Q1_safe_geometry_zero_overlap_clip": "YES" if geom_ok else "NO",
        "Q2_whitespace_in_breathing_band": "YES" if ws_ok else "WARN",
        "Q3_wcag_contrast_and_font_floor": "YES" if typo_ok else "NO",
        "Q4_palette_matches_parchment_ebony_bronze": "YES" if pal_ok else "NO",
        "Q5_no_flat_web_or_gt3_kv_form": "YES" if flat_ok else "NO",
        "Q6_zero_blacklist_copy_or_leaked_vars": "YES" if bl_ok else "NO",
    }
    overall = "PASS" if all(v != "NO" for v in scorecard.values()) else "FAIL"

    return {
        "snapshot": png_path.name,
        "scene": data.get("scene"),
        "state": state,
        "resolution": f"{iw}x{ih}",
        "primary_panel": panel_name,
        "whitespace_pct": round(ws_pct, 1),
        "whitespace_band": [ws_min, ws_max],
        "whitespace_ok": ws_ok,
        "whitespace_warn": not ws_ok,
        "typography": typo,
        "palette": pal,
        "palette_ok": pal_ok,
        "flat_web": flat,
        "blacklist_hit_count": len(bl_hits),
        "blacklist_hits": bl_hits[:25],
        "xray_geometry_ok": geom_ok,
        "scorecard_6q": scorecard,
        "overall": overall,
    }


def build_markdown_report(summary: dict[str, Any]) -> str:
    lines = [
        "# 《白銀世紀》量化審美與禁廢字體檢總表（含 6 題計分卡）",
        "",
        f"- 檢體總數：**{summary['snapshot_count']}** 張 ｜ PASS：**{summary['pass_count']}** ｜ FAIL：**{summary['fail_count']}** ｜ 留白率提醒（WARN）：**{summary.get('total_whitespace_warnings', 0)}**",
        f"- 命中黑名單文字總數：**{summary['total_blacklist_hits']}** ｜ 零梯度扁平色塊：**{summary['total_flat_blocks']}**（含純炭黑表頭/條 **{summary['total_dark_headers']}**） ｜ 超過 3 行純文字表單：**{summary['total_kv_gt3']}**",
        "",
        "| 快照 | 主面板 | 留白率 | 最低對比度 | 小字數 | 純黑/白/霓虹/偏色% | 扁平塊(黑表頭)/Option/KV>3 | 黑名單 | X光 | 6題計分 |",
        "|---|---|---:|---:|---:|---|---|---|---|---|",
    ]
    for r in summary["results"]:
        sc = r["scorecard_6q"]
        yes_n = sum(1 for v in sc.values() if v == "YES")
        ws_flag = "" if r["whitespace_ok"] else (" (WARN 過空)" if r["whitespace_pct"] > r["whitespace_band"][1] else " (WARN 擁擠)")
        lines.append(
            f"| `{r['snapshot']}` | `{r['primary_panel']}` | {r['whitespace_pct']}%{ws_flag} "
            f"| {r['typography']['min_contrast']}:1 ({r['typography']['low_contrast_count']}低) "
            f"| {r['typography']['small_font_count']} "
            f"| {r['palette']['pure_black_pct']}/{r['palette']['pure_white_pct']}/{r['palette']['neon_pct']}/{r['palette']['off_palette_pct']} "
            f"| {r['flat_web']['large_zero_grad_flat_blocks']}({r['flat_web']['flat_black_header_blocks']})/{r['flat_web']['option_button_count']}/{r['flat_web']['kv_list_gt3_count']} "
            f"| {r['blacklist_hit_count']} | {'OK' if r['xray_geometry_ok'] else 'RED'} | {r['overall']} ({yes_n}/6) |"
        )

    lines.extend(["", "## 代表性渲染文字黑名單命中樣本（每快照前 5 筆）"])
    for r in summary["results"]:
        if r["blacklist_hits"]:
            lines.append(f"### `{r['snapshot']}` ({r['blacklist_hit_count']} 筆)")
            for h in r["blacklist_hits"][:5]:
                lines.append(f"- `[{h['category']}]` `{h['token']}` @ `{h['node']}` → `{h['text']}`")

    lines.append("")
    return "\n".join(lines)


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent.parent
    parser = argparse.ArgumentParser(description="《白銀世紀》量化審美與禁廢字體檢儀")
    parser.add_argument("--snapshots-dir", type=Path, default=repo_root / "artifacts" / "ui_snapshots")
    parser.add_argument("--thresholds", type=Path, default=Path(__file__).resolve().parent / "aesthetic_thresholds.json")
    parser.add_argument("--xray-summary", type=Path, default=None)
    parser.add_argument("--out-dir", type=Path, default=repo_root / "artifacts" / "aesthetic_lint")
    parser.add_argument("--enforce", action="store_true", help="若有 FAIL 則以非零狀態碼退出")
    args = parser.parse_args()

    thresholds = json.loads(args.thresholds.read_text(encoding="utf-8"))
    palette_arr = np.array([hex_to_rgb(h) for h in thresholds["palette"]["approved_hex"]], dtype=np.float32)

    xray_map: dict[str, dict[str, Any]] = {}
    if args.xray_summary and args.xray_summary.is_file():
        xs = json.loads(args.xray_summary.read_text(encoding="utf-8"))
        for item in xs.get("results", []):
            xray_map[item["snapshot"]] = item

    snap_dir = args.snapshots_dir.resolve()
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    results = []
    for jp in sorted(snap_dir.glob("*.json")):
        pp = jp.with_suffix(".png")
        if not pp.is_file():
            continue
        results.append(lint_snapshot(pp, jp, thresholds, palette_arr, xray_map))

    summary = {
        "snapshot_count": len(results),
        "pass_count": sum(1 for r in results if r["overall"] == "PASS"),
        "fail_count": sum(1 for r in results if r["overall"] == "FAIL"),
        "total_whitespace_warnings": sum(1 for r in results if r.get("whitespace_warn", False)),
        "total_blacklist_hits": sum(r["blacklist_hit_count"] for r in results),
        "total_flat_blocks": sum(r["flat_web"]["large_zero_grad_flat_blocks"] for r in results),
        "total_dark_headers": sum(r["flat_web"]["flat_black_header_blocks"] for r in results),
        "total_kv_gt3": sum(r["flat_web"]["kv_list_gt3_count"] for r in results),
        "results": results,
    }
    (out_dir / "lint_summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    (out_dir / "lint_report.md").write_text(build_markdown_report(summary), encoding="utf-8")
    print(
        f"Aesthetic lint complete: files={len(results)} pass={summary['pass_count']} "
        f"fail={summary['fail_count']} ws_warn={summary['total_whitespace_warnings']} "
        f"flat={summary['total_flat_blocks']}(dark_hdr={summary['total_dark_headers']}) "
        f"blacklist={summary['total_blacklist_hits']} kv_gt3={summary['total_kv_gt3']}"
    )
    if args.enforce and summary["fail_count"] > 0:
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
