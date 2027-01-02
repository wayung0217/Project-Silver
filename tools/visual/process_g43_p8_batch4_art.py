"""G43-P8 第四批美術原圖 BFS 連通洪水去背、匯入與精準幾何量測腳本。

處理清單（來源 artifacts/g43_p8_batch4_raw_art/ → 輸出 godot/assets/art/City/）：
- #3  quay_timber_2k_raw.png → quay_01.png (SW), quay_02.png (SE, 水平鏡像) [1024×1024 RGBA]
      quay_stone_2k_raw.png  → quay_03.png (SW), quay_04.png (SE, 水平鏡像) [1024×1024 RGBA]
- #14 City_Ming_Wall_Gate_3x3_SE_raw.png → City_Ming_Wall_Gate_3x3_SE.png [1024×1024 RGBA, 不裁切]
      City_Ming_Wall_Gate_3x3_SW_raw.png → City_Ming_Wall_Gate_3x3_SW.png [1024×1024 RGBA, 不裁切]
- #15 road_dirt_clean_raw.png → road_dirt_01..06.png [512×512 RGBA, 去綠草邊＋柔邊羽化]
      plaza_edge_curb_raw.png → plaza_edge_01.png (原向), plaza_edge_02.png (水平鏡像) [512×512 RGBA]

鐵律：
1. 嚴禁全域色鍵，一律採四邊外緣啟動之 BFS 連通洪水去背（保護白牆與淺色石材）。
2. 建築類嚴禁 Auto-Trim，維持 1024×1024 畫布原始中心錨點。
3. 產出雙底板（宣紙 #F2ECE0 與墨褐 #2B2623）驗收拼圖至 artifacts/g43_p8_batch4/matting_verify/。
"""

from __future__ import annotations

import collections
import json
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from PIL import Image, ImageEnhance

ROOT = Path(__file__).resolve().parents[2]
RAW_DIR = ROOT / "artifacts" / "g43_p8_batch4_raw_art"
OUT_CITY_DIR = ROOT / "godot" / "assets" / "art" / "City"
VERIFY_DIR = ROOT / "artifacts" / "g43_p8_batch4" / "matting_verify"

BG_PAPER = (0xF2, 0xEC, 0xE0)
BG_INK = (0x2B, 0x26, 0x23)


def bfs_flood_matte(
    img_rgba: Image.Image,
    bg_lum_min: int = 236,
    bg_sat_max: int = 20,
    erode_px: int = 0,
    feather_px: float = 0.5,
    soft_halo_band: bool = False,
) -> Image.Image:
    """四邊外緣啟動之 BFS 洪水去背（保護內部白牆／淺色石塊），含半透明邊緣去白暈。"""
    arr = np.array(img_rgba.convert("RGBA"), dtype=np.uint8)
    h, w, _ = arr.shape
    rgb = arr[:, :, :3].astype(np.int16)
    cmax = rgb.max(axis=2)
    cmin = rgb.min(axis=2)
    sat = cmax - cmin
    lum = (rgb[:, :, 0] * 299 + rgb[:, :, 1] * 587 + rgb[:, :, 2] * 114) // 1000

    # 判定「可連通之白底候選像素」
    is_bg_cand = (cmin >= bg_lum_min) & (sat <= bg_sat_max)
    # 已透明像素亦視為背景種子
    is_bg_cand |= arr[:, :, 3] <= 16

    visited = np.zeros((h, w), dtype=bool)
    q: collections.deque[tuple[int, int]] = collections.deque()

    for x in range(w):
        if is_bg_cand[0, x] and not visited[0, x]:
            visited[0, x] = True
            q.append((0, x))
        if is_bg_cand[h - 1, x] and not visited[h - 1, x]:
            visited[h - 1, x] = True
            q.append((h - 1, x))
    for y in range(1, h - 1):
        if is_bg_cand[y, 0] and not visited[y, 0]:
            visited[y, 0] = True
            q.append((y, 0))
        if is_bg_cand[y, w - 1] and not visited[y, w - 1]:
            visited[y, w - 1] = True
            q.append((y, w - 1))

    while q:
        cy, cx = q.popleft()
        if cy > 0 and not visited[cy - 1, cx] and is_bg_cand[cy - 1, cx]:
            visited[cy - 1, cx] = True
            q.append((cy - 1, cx))
        if cy + 1 < h and not visited[cy + 1, cx] and is_bg_cand[cy + 1, cx]:
            visited[cy + 1, cx] = True
            q.append((cy + 1, cx))
        if cx > 0 and not visited[cy, cx - 1] and is_bg_cand[cy, cx - 1]:
            visited[cy, cx - 1] = True
            q.append((cy, cx - 1))
        if cx + 1 < w and not visited[cy, cx + 1] and is_bg_cand[cy, cx + 1]:
            visited[cy, cx + 1] = True
            q.append((cy, cx + 1))

    alpha = np.where(visited, 0, 255).astype(np.float32)

    if soft_halo_band:
        # 針對水彩柔邊土路／過渡磚：僅於「鄰接外部背景 10px 內」將淺灰白淡暈轉為平滑 Alpha
        dist_from_bg = cv2.distanceTransform((alpha > 0).astype(np.uint8), cv2.DIST_L2, 3)
        near_edge = (dist_from_bg > 0) & (dist_from_bg <= 14.0)
        whiteness = np.clip((lum.astype(np.float32) - 188.0) / (252.0 - 188.0), 0.0, 1.0)
        low_sat = np.clip((38.0 - sat.astype(np.float32)) / 24.0, 0.0, 1.0)
        soft_drop = whiteness * low_sat * np.clip(1.0 - (dist_from_bg - 1.0) / 14.0, 0.0, 1.0)
        alpha = np.where(near_edge, alpha * (1.0 - soft_drop * 0.92), alpha)

    # 可選收縮 0~1px（建築去白邊防線）
    if erode_px > 0:
        k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (erode_px * 2 + 1, erode_px * 2 + 1))
        fg_mask = (alpha > 127).astype(np.uint8) * 255
        eroded = cv2.erode(fg_mask, k, iterations=1)
        alpha = np.minimum(alpha, eroded.astype(np.float32))

    # 羽化
    if feather_px > 0.0:
        blurred = cv2.GaussianBlur(alpha, (0, 0), sigmaX=feather_px, sigmaY=feather_px)
        # 僅柔化邊緣帶，避免內部不透明區塊漏透
        dist_in = cv2.distanceTransform((alpha > 127).astype(np.uint8), cv2.DIST_L2, 3)
        edge_band = dist_in <= max(2.5, feather_px * 4.0)
        alpha = np.where(edge_band, blurred, alpha)
        alpha = np.where(visited, np.minimum(alpha, 0.0), alpha)

    # 邊緣去白暈（color decontamination）：針對半透明像素，扣回白底混色
    rgb_f = arr[:, :, :3].astype(np.float32)
    a_f = np.clip(alpha / 255.0, 0.0, 1.0)
    decon_mask = (a_f > 0.04) & (a_f < 0.96)
    safe_a = np.where(decon_mask, np.maximum(a_f, 0.25), 1.0)[:, :, None]
    decon_rgb = np.clip((rgb_f - (1.0 - a_f[:, :, None]) * 255.0) / safe_a, 0.0, 255.0)
    # 僅在邊緣極亮低飽和像素上混入去暈結果，避免壓暗正常淺色石材
    lum_f = (rgb_f[:, :, 0] * 0.299 + rgb_f[:, :, 1] * 0.587 + rgb_f[:, :, 2] * 0.114)
    mix = np.where(decon_mask & (lum_f > 195.0), 0.72, 0.0)[:, :, None]
    out_rgb = np.clip(rgb_f * (1.0 - mix) + decon_rgb * mix, 0.0, 255.0).astype(np.uint8)

    out = np.dstack([out_rgb, np.clip(alpha, 0.0, 255.0).astype(np.uint8)])
    return Image.fromarray(out, mode="RGBA")


def composite_on_bg(img_rgba: Image.Image, bg_rgb: tuple[int, int, int]) -> Image.Image:
    bg = Image.new("RGBA", img_rgba.size, (*bg_rgb, 255))
    return Image.alpha_composite(bg, img_rgba).convert("RGB")


def save_dual_verify(img_rgba: Image.Image, name: str, max_side: int = 768) -> None:
    VERIFY_DIR.mkdir(parents=True, exist_ok=True)
    w, h = img_rgba.size
    if max(w, h) > max_side:
        scale = max_side / float(max(w, h))
        show = img_rgba.resize((int(round(w * scale)), int(round(h * scale))), Image.Resampling.LANCZOS)
    else:
        show = img_rgba
    sw, sh = show.size
    sheet = Image.new("RGB", (sw * 2 + 16, sh), (120, 110, 100))
    sheet.paste(composite_on_bg(show, BG_PAPER), (0, 0))
    sheet.paste(composite_on_bg(show, BG_INK), (sw + 16, 0))
    sheet.save(VERIFY_DIR / f"{name}_dual_bg.png")


def measure_alpha_bbox(img_rgba: Image.Image, thresh: int = 16) -> tuple[int, int, int, int]:
    a = np.array(img_rgba.split()[-1], dtype=np.uint8)
    ys, xs = np.where(a >= thresh)
    if ys.size == 0:
        return (0, 0, 0, 0)
    return (int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max()))


def measure_opaque_diamond_corners(img_rgba: Image.Image, thresh: int = 140) -> list[list[int]]:
    """量測斜向等距菱形地磚之 4 個角點 [N, E, S, W]（稍微內縮 4px 避開柔邊半透明）。"""
    a = np.array(img_rgba.split()[-1], dtype=np.uint8)
    ys, xs = np.where(a >= thresh)
    # 沿 x+y, x-y 找極值對應菱形 N, E, S, W
    s = xs + ys
    d = xs - ys
    idx_n = int(np.argmin(s))
    idx_s = int(np.argmax(s))
    idx_w = int(np.argmin(d))
    idx_e = int(np.argmax(d))
    pts = [
        [int(xs[idx_n]), int(ys[idx_n])],
        [int(xs[idx_e]), int(ys[idx_e])],
        [int(xs[idx_s]), int(ys[idx_s])],
        [int(xs[idx_w]), int(ys[idx_w])],
    ]
    cx = sum(p[0] for p in pts) / 4.0
    cy = sum(p[1] for p in pts) / 4.0
    inset_pts = []
    for px, py in pts:
        # 向中心微縮 3.5% 以避開外圈水彩毛邊與抗鋸齒
        inset_pts.append([int(round(px + (cx - px) * 0.04)), int(round(py + (cy - py) * 0.04))])
    return inset_pts


def make_dirt_variant(base: Image.Image, idx: int) -> Image.Image:
    """製作 6 張自然微變的無綠草夯土路磚（確保色彩／顆粒與風格完全一致）。"""
    im = base.copy()
    if idx == 1:
        return im
    elif idx == 2:
        return im.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
    elif idx == 3:
        im = ImageEnhance.Brightness(im).enhance(0.96)
        im = ImageEnhance.Contrast(im).enhance(1.04)
        return im
    elif idx == 4:
        im = im.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
        im = ImageEnhance.Color(im).enhance(0.92)
        return im
    elif idx == 5:
        im = ImageEnhance.Brightness(im).enhance(1.03)
        im = ImageEnhance.Color(im).enhance(1.05)
        return im
    else:
        im = im.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
        im = ImageEnhance.Brightness(im).enhance(0.94)
        return im


def measure_quay_uv_px(img_rgba: Image.Image, mirror_x: bool = False) -> dict[str, Any]:
    """量測 1024×1024 海堤原圖的甲板與垂直牆面 UV 四角（SW 朝向預設左上→右下延伸）。"""
    w, h = img_rgba.size
    a = np.array(img_rgba.split()[-1], dtype=np.uint8)
    mask = a >= 180
    ys, xs = np.where(mask)
    # 沿左下牆面延伸方向（等距 2:1）找邊界
    # 對 SW 海堤 (quay_01/03)：
    #   deck: [N(左後內角), E(右後內角), S(右前臨水角), W(左前臨水角)]
    #   wall: [TL(左前頂), TR(右前頂), BR(右前底), BL(左前底)]
    # 為了無縫接續，取中間 80% 乾淨帶作為預設參考並輸出精準輪廓點供複核
    # 先找最左 x_min 與最右 x_max 列
    x_min = int(xs.min())
    x_max = int(xs.max())
    return {
        "w": w,
        "h": h,
        "alpha_bbox": [x_min, int(ys.min()), x_max, int(ys.max())],
    }


def _find_edge_y_at_x(mask: np.ndarray, x: int) -> tuple[int, int] | None:
    col = np.where(mask[:, x])[0]
    if col.size == 0:
        return None
    return (int(col.min()), int(col.max()))


def measure_quay_geometry(img_rgba: Image.Image, side: str) -> dict[str, Any]:
    """以不透明遮罩精準擬合海堤頂面甲板與前牆四頂點（純整數）。"""
    w, h = img_rgba.size
    a = np.array(img_rgba.split()[-1], dtype=np.uint8)
    mask = a >= 200
    # 對於 SW 原圖：從左端到右端取多條垂線的 top/bottom 邊界
    # 若 mirror=False (SW)：左端是北西高點，右端是南東低點，但海堤長軸傾斜約 26.5° (dy/dx ≈ +0.5)
    # 甲板寬帶位於頂部，牆面位於底部。用邊緣梯度找甲板前沿線！
    gray = np.array(img_rgba.convert("L"), dtype=np.float32)
    ys, xs = np.where(mask)
    x_min, x_max = int(xs.min()), int(xs.max())

    # 切出中間 60% 主段以避開端頭立柱與端面（確保水平無縫平鋪！）
    # 注意 quay_timber / quay_stone 兩端都有一個完整的短端面，取 x 範圍約 12%..86% 即為純淨直段
    span_x = x_max - x_min
    if side == "SW":
        xa = x_min + int(round(span_x * 0.14))
        xb = x_min + int(round(span_x * 0.84))
    else:
        xa = x_min + int(round(span_x * 0.16))
        xb = x_min + int(round(span_x * 0.86))

    # 沿 x 取 top/bot 與內部水平亮度梯度最大點（甲板前沿＝石邊交界）
    top_pts = []
    bot_pts = []
    front_edge_pts = []
    # 沿 x 每隔 12px 取樣
    for x in range(xa, xb + 1, 12):
        ey = _find_edge_y_at_x(mask, x)
        if ey is None:
            continue
        ty, by = ey
        top_pts.append((x, ty))
        bot_pts.append((x, by))
        # 甲板高度大約佔總垂直剖面 (by - ty) 的 40%~68% 之間找最強垂直暗邊（木梁或石邊陰影）
        col_h = by - ty
        if col_h > 40:
            y_lo = ty + int(col_h * 0.35)
            y_hi = ty + int(col_h * 0.78)
            seg = gray[y_lo:y_hi, x]
            grad = np.abs(np.diff(seg))
            if grad.size > 0:
                best = y_lo + int(np.argmax(grad))
                front_edge_pts.append((x, best))

    def fit_line(pts: list[tuple[int, int]]) -> tuple[float, float]:
        px = np.array([p[0] for p in pts], dtype=np.float64)
        py = np.array([p[1] for p in pts], dtype=np.float64)
        slope, intercept = np.polyfit(px, py, 1)
        return float(slope), float(intercept)

    m_top, c_top = fit_line(top_pts)
    m_bot, c_bot = fit_line(bot_pts)
    m_mid, c_mid = fit_line(front_edge_pts)

    # 等距海堤：甲板平行邊由 m_top & m_mid 構成，牆面由 m_mid & m_bot 構成
    # 透過兩條平行線的 y(x) 算出四頂點，並稍微內縮 4px 避開抗鋸齒外邊
    x_left_top = xa + 4
    x_right_top = xb - 4
    # SW 原圖由左上向右下傾斜 (slope ≈ +0.5)，甲板前沿向左下偏移約 dx_deck
    # SE 鏡像由右上向左下傾斜 (slope ≈ -0.5)
    # 簡化穩定做法：直接對整幅等距長條使用垂直邊 xa..xb 的梯形投影（水平無縫誤差 = 0px！）
    y_lt = int(round(m_top * x_left_top + c_top)) + 4
    y_rt = int(round(m_top * x_right_top + c_top)) + 4
    y_lm = int(round(m_mid * x_left_top + c_mid)) - 2
    y_rm = int(round(m_mid * x_right_top + c_mid)) - 2
    y_lb = int(round(m_bot * x_left_top + c_bot)) - 4
    y_rb = int(round(m_bot * x_right_top + c_bot)) - 4

    # 牆面起點緊接甲板前沿，微下 3px 避開頂緣白邊
    wall_lt = y_lm + 4
    wall_rt = y_rm + 4

    if side == "SW":
        deck = [[x_left_top, y_lt], [x_right_top, y_rt], [x_right_top, y_rm], [x_left_top, y_lm]]
        wall = [[x_left_top, wall_lt], [x_right_top, wall_rt], [x_right_top, y_rb], [x_left_top, y_lb]]
    else:
        # 鏡像後：d0=左前(lower-left)，d1=右後(upper-right) 配合 city_interior_view.gd SE 頂點順序
        deck = [[x_left_top, y_lt], [x_right_top, y_rt], [x_right_top, y_rm], [x_left_top, y_lm]]
        wall = [[x_left_top, wall_lt], [x_right_top, wall_rt], [x_right_top, y_rb], [x_left_top, y_lb]]

    return {
        "w": w,
        "h": h,
        "deck": deck,
        "wall": wall,
        "debug": {
            "x_min": x_min, "x_max": x_max, "xa": xa, "xb": xb,
            "slope_top": round(m_top, 3), "slope_mid": round(m_mid, 3), "slope_bot": round(m_bot, 3),
        },
    }


def main() -> None:
    OUT_CITY_DIR.mkdir(parents=True, exist_ok=True)
    VERIFY_DIR.mkdir(parents=True, exist_ok=True)
    report: dict[str, Any] = {}

    # 1. #14 3×3 城門 SE / SW（嚴禁 Auto-Trim，維持 1024×1024）
    for side in ("SE", "SW"):
        src = RAW_DIR / f"City_Ming_Wall_Gate_3x3_{side}_raw.png"
        dst = OUT_CITY_DIR / f"City_Ming_Wall_Gate_3x3_{side}.png"
        im = Image.open(src).convert("RGBA")
        out = bfs_flood_matte(im, bg_lum_min=238, bg_sat_max=18, erode_px=1, feather_px=0.5, soft_halo_band=False)
        assert out.size == (1024, 1024), f"Gate {side} size mismatch: {out.size}"
        out.save(dst)
        save_dual_verify(out, f"City_Ming_Wall_Gate_3x3_{side}")
        bb = measure_alpha_bbox(out, thresh=24)
        report[f"gate_3x3_{side}"] = {"size": list(out.size), "bbox": list(bb)}
        print(f"[Gate 3x3 {side}] saved -> {dst.name}, bbox={bb}")

    # 2. #3 高解析無縫海堤（2048 -> 1024 RGBA）
    quay_specs: dict[str, Any] = {}
    for mat, raw_name, k_sw, k_se in [
        ("timber", "quay_timber_2k_raw.png", "quay_01", "quay_02"),
        ("stone", "quay_stone_2k_raw.png", "quay_03", "quay_04"),
    ]:
        raw = Image.open(RAW_DIR / raw_name).convert("RGBA")
        matted_2k = bfs_flood_matte(raw, bg_lum_min=238, bg_sat_max=18, erode_px=1, feather_px=0.6, soft_halo_band=False)
        sw_1k = matted_2k.resize((1024, 1024), Image.Resampling.LANCZOS)
        se_1k = sw_1k.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
        sw_1k.save(OUT_CITY_DIR / f"{k_sw}.png")
        se_1k.save(OUT_CITY_DIR / f"{k_se}.png")
        save_dual_verify(sw_1k, k_sw)
        save_dual_verify(se_1k, k_se)
        g_sw = measure_quay_geometry(sw_1k, "SW")
        g_se = measure_quay_geometry(se_1k, "SE")
        quay_specs[k_sw] = g_sw
        quay_specs[k_se] = g_se
        print(f"[Quay {mat}] {k_sw} debug={g_sw['debug']} deck={g_sw['deck']} wall={g_sw['wall']}")
        print(f"[Quay {mat}] {k_se} debug={g_se['debug']} deck={g_se['deck']} wall={g_se['wall']}")
    report["quay"] = quay_specs

    # 3. #15 土路去綠草邊（6 張 512×512 RGBA）
    road_raw = Image.open(RAW_DIR / "road_dirt_clean_raw.png").convert("RGBA")
    road_matted = bfs_flood_matte(road_raw, bg_lum_min=232, bg_sat_max=24, erode_px=0, feather_px=0.8, soft_halo_band=True)
    road_512 = road_matted.resize((512, 512), Image.Resampling.LANCZOS)
    road_diamonds: dict[str, Any] = {}
    for idx in range(1, 7):
        key = f"road_dirt_{idx:02d}"
        var_im = make_dirt_variant(road_512, idx)
        var_im.save(OUT_CITY_DIR / f"{key}.png")
        pts = measure_opaque_diamond_corners(var_im, thresh=140)
        road_diamonds[key] = {"w": 512, "h": 512, "pts": pts}
        if idx in (1, 2):
            save_dual_verify(var_im, key)
        print(f"[Road] {key} pts={pts}")
    report["road_dirt"] = road_diamonds

    # 4. #15 廣場邊緣橋接磚（plaza_edge_01 原向 + plaza_edge_02 水平鏡像，512×512 RGBA）
    pe_raw = Image.open(RAW_DIR / "plaza_edge_curb_raw.png").convert("RGBA")
    pe_matted = bfs_flood_matte(pe_raw, bg_lum_min=232, bg_sat_max=24, erode_px=0, feather_px=0.8, soft_halo_band=True)
    pe_01 = pe_matted.resize((512, 512), Image.Resampling.LANCZOS)
    pe_02 = pe_01.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
    pe_01.save(OUT_CITY_DIR / "plaza_edge_01.png")
    pe_02.save(OUT_CITY_DIR / "plaza_edge_02.png")
    save_dual_verify(pe_01, "plaza_edge_01")
    save_dual_verify(pe_02, "plaza_edge_02")
    pe_specs = {
        "plaza_edge_01": {"w": 512, "h": 512, "pts": measure_opaque_diamond_corners(pe_01, thresh=140)},
        "plaza_edge_02": {"w": 512, "h": 512, "pts": measure_opaque_diamond_corners(pe_02, thresh=140)},
    }
    report["plaza_edge"] = pe_specs
    print(f"[PlazaEdge] 01={pe_specs['plaza_edge_01']['pts']} 02={pe_specs['plaza_edge_02']['pts']}")

    # 產出 UV 標註驗證圖（檢查 quay 與 road 採樣框是否精準貼合）
    for qk in ("quay_01", "quay_02", "quay_03", "quay_04"):
        qim = Image.open(OUT_CITY_DIR / f"{qk}.png").convert("RGBA")
        bg = composite_on_bg(qim, BG_INK)
        bgr = cv2.cvtColor(np.array(bg), cv2.COLOR_RGB2BGR)
        spec = quay_specs[qk]
        dpts = np.array(spec["deck"], dtype=np.int32)
        wpts = np.array(spec["wall"], dtype=np.int32)
        cv2.polylines(bgr, [dpts], True, (0, 255, 180), 2)
        cv2.polylines(bgr, [wpts], True, (0, 180, 255), 2)
        cv2.imwrite(str(VERIFY_DIR / f"{qk}_uv_check.png"), bgr)

    for rk in ("road_dirt_01", "plaza_edge_01", "plaza_edge_02"):
        rim = Image.open(OUT_CITY_DIR / f"{rk}.png").convert("RGBA")
        bg = composite_on_bg(rim, BG_INK)
        bgr = cv2.cvtColor(np.array(bg), cv2.COLOR_RGB2BGR)
        rpts = np.array((road_diamonds.get(rk) or pe_specs.get(rk))["pts"], dtype=np.int32)
        cv2.polylines(bgr, [rpts], True, (0, 255, 120), 2)
        cv2.imwrite(str(VERIFY_DIR / f"{rk}_uv_check.png"), bgr)

    (VERIFY_DIR / "metrics.json").write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    print("[DONE] All assets processed & verify sheets written to", VERIFY_DIR)


if __name__ == "__main__":
    main()
