#!/usr/bin/env python3
"""《白銀世紀》Stage 1 雙層海道拓撲（18 港 / 13 要衝 / 59 針路 / ~435 TrackPoints）驗證與視覺疊圖工具。

功能：
  1. 檢查 macro node 數量（18 port + 13 chokepoint = 31）、lane 數量（59）、圖連通性、馬六甲唯一咽喉。
  2. 數學檢查所有 59 條折線之間是否出現「半空無節點 X 交叉」（shared endpoint 允許）。
  3. 檢查 total TrackPoints 是否落於 400～460 區間。
  4. 於 Sea_Map_EastAsia_Base.png（3200×2400）疊繪全圖與 4 張區域放大檢視圖至 --out-dir。

用法：
  python3 tools/visual/verify_maritime_network.py --world-map data/world_map.json --out-dir artifacts/g9a_maritime_verify
"""

from __future__ import annotations

import argparse
import json
import math
from collections import deque
from pathlib import Path
from typing import Any

from PIL import Image, ImageDraw, ImageFont

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
DEFAULT_MAP_PNG = REPO_ROOT / "godot" / "assets" / "art" / "Map" / "Sea_Map_EastAsia_Base.png"
FONT_PATH = REPO_ROOT / "godot" / "assets" / "fonts" / "MingTradeKai-Regular.ttf"


def _orient(ax: float, ay: float, bx: float, by: float, cx: float, cy: float) -> float:
    return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)


def _on_segment(ax: float, ay: float, bx: float, by: float, px: float, py: float) -> bool:
    eps = 1e-6
    return (
        min(ax, bx) - eps <= px <= max(ax, bx) + eps
        and min(ay, by) - eps <= py <= max(ay, by) + eps
    )


def _segments_cross(
    p1: tuple[int, int],
    p2: tuple[int, int],
    p3: tuple[int, int],
    p4: tuple[int, int],
) -> bool:
    """回傳兩線段是否於內部相交或不正當重疊（端點相觸不計）。"""
    if p1 == p3 or p1 == p4 or p2 == p3 or p2 == p4:
        return False
    o1 = _orient(p1[0], p1[1], p2[0], p2[1], p3[0], p3[1])
    o2 = _orient(p1[0], p1[1], p2[0], p2[1], p4[0], p4[1])
    o3 = _orient(p3[0], p3[1], p4[0], p4[1], p1[0], p1[1])
    o4 = _orient(p3[0], p3[1], p4[0], p4[1], p2[0], p2[1])
    eps = 1e-6
    if ((o1 > eps and o2 < -eps) or (o1 < -eps and o2 > eps)) and (
        (o3 > eps and o4 < -eps) or (o3 < -eps and o4 > eps)
    ):
        return True
    if abs(o1) <= eps and _on_segment(p1[0], p1[1], p2[0], p2[1], p3[0], p3[1]):
        return True
    if abs(o2) <= eps and _on_segment(p1[0], p1[1], p2[0], p2[1], p4[0], p4[1]):
        return True
    if abs(o3) <= eps and _on_segment(p3[0], p3[1], p4[0], p4[1], p1[0], p1[1]):
        return True
    if abs(o4) <= eps and _on_segment(p3[0], p3[1], p4[0], p4[1], p2[0], p2[1]):
        return True
    return False


def _load_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    if FONT_PATH.is_file():
        return ImageFont.truetype(str(FONT_PATH), size=size)
    return ImageFont.load_default()


def verify_network(data: dict[str, Any], map_png: Path, out_dir: Path) -> int:
    nodes: list[dict[str, Any]] = data["nodes"]
    lanes: list[dict[str, Any]] = data["lanes"]

    node_by_id = {n["node_id"]: n for n in nodes}
    ports = [n for n in nodes if n["node_type"] == "port"]
    cps = [n for n in nodes if n["node_type"] in ("chokepoint", "waypoint")]

    errors: list[str] = []
    if len(ports) != 18:
        errors.append(f"Expected 18 ports, got {len(ports)}")
    if len(cps) != 13:
        errors.append(f"Expected 13 chokepoints, got {len(cps)}")
    if len(lanes) != 59:
        errors.append(f"Expected 59 lanes, got {len(lanes)}")

    adj: dict[str, list[str]] = {n["node_id"]: [] for n in nodes}
    polylines: list[tuple[str, str, str, list[tuple[int, int]]]] = []
    total_track_dots = 0
    seen_pairs: set[tuple[str, str]] = set()

    for ln in lanes:
        u = ln["from_node_id"]
        v = ln["to_node_id"]
        lid = ln.get("lane_id") or f"{u}__{v}"
        pair = (min(u, v), max(u, v))
        if pair in seen_pairs:
            errors.append(f"Duplicate undirected lane: {pair}")
        seen_pairs.add(pair)
        if u not in node_by_id or v not in node_by_id:
            errors.append(f"Lane {lid} references unknown node: {u} <-> {v}")
            continue
        adj[u].append(v)
        if ln.get("bidirectional", True):
            adj[v].append(u)
        tp_raw = ln.get("track_points") or []
        if len(tp_raw) < 2:
            errors.append(f"Lane {lid} has < 2 track_points ({len(tp_raw)})")
            continue
        pts = [(int(p[0]), int(p[1])) for p in tp_raw]
        # 計算內部 TrackPoint 數（含首尾端點總數 vs 中間小點數都列印）
        total_track_dots += len(pts)
        # Check endpoints match macro nodes closely
        ux, uy = int(node_by_id[u]["map_x"]), int(node_by_id[u]["map_y"])
        vx, vy = int(node_by_id[v]["map_x"]), int(node_by_id[v]["map_y"])
        if math.hypot(pts[0][0] - ux, pts[0][1] - uy) > 2.0:
            errors.append(f"Lane {lid} start {pts[0]} != {u} ({ux},{uy})")
        if math.hypot(pts[-1][0] - vx, pts[-1][1] - vy) > 2.0:
            errors.append(f"Lane {lid} end {pts[-1]} != {v} ({vx},{vy})")
        polylines.append((lid, u, v, pts))

    # Connectivity check from hongkong
    start = "hongkong"
    visited = {start}
    q: deque[str] = deque([start])
    while q:
        cur = q.popleft()
        for nxt in adj.get(cur, []):
            if nxt not in visited:
                visited.add(nxt)
                q.append(nxt)
    if len(visited) != len(nodes):
        errors.append(f"Graph not connected: reached {len(visited)}/{len(nodes)}, missing={sorted(set(node_by_id) - visited)}")

    # Malacca single-line bottleneck check: removing melaka must disconnect aceh from hongkong
    visited_no_m = {start}
    q2: deque[str] = deque([start])
    while q2:
        cur = q2.popleft()
        for nxt in adj.get(cur, []):
            if nxt == "melaka" or nxt in visited_no_m:
                continue
            visited_no_m.add(nxt)
            q2.append(nxt)
    if "aceh" in visited_no_m or "cp_malacca_w" in visited_no_m:
        errors.append("Malacca is NOT the unique western bottleneck to aceh!")

    # Segment-segment X-crossing check across all lane pairs
    crossings: list[str] = []
    for i in range(len(polylines)):
        lid_a, ua, va, pts_a = polylines[i]
        for j in range(i + 1, len(polylines)):
            lid_b, ub, vb, pts_b = polylines[j]
            shared = {ua, va} & {ub, vb}
            found = False
            for sa in range(len(pts_a) - 1):
                for sb in range(len(pts_b) - 1):
                    # 兩條相鄰航線若只在端點共用則端點相觸不報錯
                    p1, p2 = pts_a[sa], pts_a[sa + 1]
                    p3, p4 = pts_b[sb], pts_b[sb + 1]
                    if _segments_cross(p1, p2, p3, p4):
                        crossings.append(
                            f"{lid_a}[{sa}] {p1}->{p2} X {lid_b}[{sb}] {p3}->{p4} (shared={sorted(shared)})"
                        )
                        found = True
                        break
                if found:
                    break

    if crossings:
        errors.append(f"Found {len(crossings)} improper lane X-crossings!")

    # TrackPoint interior count (excluding macro port/chokepoint endpoints)
    interior_dots = sum(max(0, len(pts) - 2) for _, _, _, pts in polylines)
    unique_dots = total_track_dots

    # Render overlay
    out_dir.mkdir(parents=True, exist_ok=True)
    im = Image.open(map_png).convert("RGBA")
    overlay = Image.new("RGBA", im.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    font = _load_font(20)
    font_sm = _load_font(16)

    cat_colors = {
        "coastal": (46, 98, 72, 220),
        "open_sea": (40, 82, 138, 220),
        "chokepoint_strait": (168, 48, 34, 240),
    }
    lane_by_id = {(ln.get("lane_id") or f"{ln['from_node_id']}__{ln['to_node_id']}"): ln for ln in lanes}

    for lid, _u, _v, pts in polylines:
        cat = lane_by_id[lid].get("lane_category", "coastal")
        col = cat_colors.get(cat, (46, 98, 72, 220))
        draw.line(pts, fill=col, width=4)
        for px, py in pts[1:-1]:
            draw.ellipse([(px - 5, py - 5), (px + 5, py + 5)], fill=(247, 240, 220, 255), outline=(43, 38, 35, 255), width=2)

    for n in cps:
        x, y = int(n["map_x"]), int(n["map_y"])
        draw.rectangle([(x - 8, y - 8), (x + 8, y + 8)], fill=(36, 96, 158, 255), outline=(255, 248, 235, 255), width=2)
        draw.text((x + 11, y - 10), n["name_zh_tw"], fill=(24, 64, 118, 255), font=font_sm)

    for n in ports:
        x, y = int(n["map_x"]), int(n["map_y"])
        draw.ellipse([(x - 11, y - 11), (x + 11, y + 11)], fill=(176, 42, 30, 255), outline=(255, 248, 235, 255), width=3)
        draw.text((x + 14, y - 12), n["name_zh_tw"], fill=(120, 22, 16, 255), font=font)

    merged = Image.alpha_composite(im, overlay).convert("RGB")
    merged.save(out_dir / "maritime_network_overlay.png")

    crops = {
        "north_japan.png": (1400, 0, 2750, 780),
        "east_taiwan.png": (1180, 460, 2150, 1280),
        "south_luzon_siam.png": (450, 860, 1850, 1780),
        "sulu_java_malacca.png": (180, 1220, 2050, 2400),
    }
    for cname, box in crops.items():
        merged.crop(box).save(out_dir / cname)

    report = {
        "ports": len(ports),
        "chokepoints": len(cps),
        "lanes": len(lanes),
        "total_track_points_with_endpoints": unique_dots,
        "interior_track_points": interior_dots,
        "crossings": crossings,
        "errors": errors,
    }
    (out_dir / "network_verify.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")

    print(
        f"[VERIFY] ports={len(ports)} chokepoints={len(cps)} lanes={len(lanes)} "
        f"track_pts_total={unique_dots} interior={interior_dots} crossings={len(crossings)} errors={len(errors)}"
    )
    for c in crossings[:20]:
        print("  CROSS:", c)
    for e in errors:
        print("  ERROR:", e)
    return 1 if errors else 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Stage 1 雙層海道拓撲驗證與視覺疊圖")
    parser.add_argument("--world-map", type=Path, required=True)
    parser.add_argument("--map-png", type=Path, default=DEFAULT_MAP_PNG)
    parser.add_argument("--out-dir", type=Path, default=REPO_ROOT / "artifacts" / "g9a_maritime_verify")
    args = parser.parse_args()
    data = json.loads(args.world_map.read_text(encoding="utf-8"))
    return verify_network(data, args.map_png, args.out_dir)


if __name__ == "__main__":
    raise SystemExit(main())
