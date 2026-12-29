"""G22 城內景 80×40 細格棋盤模板產生器（純整數零浮點）。

產生並同步鏡像：
- data/city_grid_templates.json
- godot/config/city_grid_templates.json

設計不變量：
- 畫布邏輯尺寸固定 3200×2400，對應 6400×4800 超採樣底圖（0.5×）。
- 格子尺寸縮小為 80×40（iso_step_x=40, iso_step_y=20），sprite_scale_permille=625（80/128）。
- 棋盤尺寸 74×74，保留 6 棟一坊模數（ward_net_w=4, ward_net_h=6, ward_period_x=5, ward_period_y=7）。
- 海岸駁岸直線與既有 3 張底圖完全對齊：
  - SW: y - 0.5*x = 1192  (origin_x=1600, origin_y=-488, water_min_index=62, quay_index=61)
  - SE: y + 0.5*x = 2792  (鏡像對稱)
- 泊位 moored_ship_berths 擴充至 8 席並附 heading（SW→NE、SE→NW，船頭朝陸）。
- wall_rings 與 wall_corridor_* 皆按連續空間順序排序（相鄰曼哈頓距離恆為 1）。
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
DATA_OUT = ROOT / "data" / "city_grid_templates.json"
GODOT_OUT = ROOT / "godot" / "config" / "city_grid_templates.json"

CANVAS_W = 3200
CANVAS_H = 2400
COLS = 74
ROWS = 74
TILE_W = 80
TILE_H = 40
ISO_STEP_X = 40
ISO_STEP_Y = 20
ORIGIN_X = 1600
ORIGIN_Y = -488
SPRITE_SCALE_PERMILLE = 625
WARD_NET_W = 4
WARD_NET_H = 6
WARD_PERIOD_X = 5
WARD_PERIOD_Y = 7
WATER_MIN_INDEX = 62
QUAY_INDEX = 61


def _g2w(gx: int, gy: int) -> tuple[int, int]:
    return (ORIGIN_X + (gx - gy) * ISO_STEP_X, ORIGIN_Y + (gx + gy) * ISO_STEP_Y)


def _g2w_half(gx2: int, gy2: int) -> tuple[int, int]:
    """以半格座標 (gx*2, gy*2) 精準整數計算像素中心。"""
    return (
        ORIGIN_X + (gx2 - gy2) * (ISO_STEP_X // 2),
        ORIGIN_Y + (gx2 + gy2) * (ISO_STEP_Y // 2),
    )


def _mirror_cell(c: list[int] | tuple[int, int]) -> list[int]:
    return [int(c[1]), int(c[0])]


def _build_wall_ring_sw(gx_min: int, gx_max: int, gy_min: int, gy_max: int) -> tuple[list[list[int]], list[list[int]]]:
    """順時針連續排列三面環城牆格（西牆由南向北 → 北牆由西向東 → 東牆由北向南）。"""
    ring: list[list[int]] = []
    # 西牆：南 -> 北（含西北角）
    for gy in range(gy_max, gy_min - 1, -1):
        ring.append([gx_min, gy])
    # 北牆：西+1 -> 東（含東北角）
    for gx in range(gx_min + 1, gx_max + 1):
        ring.append([gx, gy_min])
    # 東牆：北+1 -> 南（含東南角）
    for gy in range(gy_min + 1, gy_max + 1):
        ring.append([gx_max, gy])
    corners = [
        [gx_min, gy_min],
        [gx_max, gy_min],
        [gx_min, gy_max],
        [gx_max, gy_max],
    ]
    return ring, corners


def _verify_continuous(ring: list[list[int]], label: str) -> None:
    seen: set[tuple[int, int]] = set()
    for i, c in enumerate(ring):
        t = (c[0], c[1])
        if t in seen:
            raise AssertionError(f"{label} 重複格點 {t}")
        seen.add(t)
        if i > 0:
            prev = ring[i - 1]
            d = abs(c[0] - prev[0]) + abs(c[1] - prev[1])
            if d != 1:
                raise AssertionError(f"{label} 第 {i} 步不連續: {prev} -> {c} (dist={d})")


def _build_sw_template(
    template_id: str,
    map_asset_key: str,
    default_dock_asset_key: str,
    berth_gy_offset_half: int,
    shipyard_asset_key: str = "City_Ming_Core_Shipyard_Small_3x3",
) -> dict[str, Any]:
    # 內城牆（包圍 zone_a: gx 31..54, gy 33..60）
    wi_gx_min, wi_gx_max = 30, 55
    wi_gy_min, wi_gy_max = 32, 60
    wall_inner, wall_inner_corners = _build_wall_ring_sw(wi_gx_min, wi_gx_max, wi_gy_min, wi_gy_max)
    _verify_continuous(wall_inner, f"{template_id}.wall_inner")

    # 外郭牆（包圍 zone_b: gx 23..59, gy 23..60）
    wo_gx_min, wo_gx_max = 22, 60
    wo_gy_min, wo_gy_max = 22, 60
    wall_outer, wall_outer_corners = _build_wall_ring_sw(wo_gx_min, wo_gx_max, wo_gy_min, wo_gy_max)
    _verify_continuous(wall_outer, f"{template_id}.wall_outer")

    zone_a_rect = {"gx_min": 31, "gx_max": 54, "gy_min": 33, "gy_max": 60}
    zone_b_rect = {"gx_min": 23, "gx_max": 59, "gy_min": 23, "gy_max": 60}

    # 內外城門各 3 座（北、西、東），通道對齊 4×6 坊格主幹 gx=40 與 gy=50
    gate_slots_inner = [
        {"gx": 40, "gy": 31, "w": 2, "h": 2, "axis": "NW_SE", "pass_cells": [[40, 32], [41, 32]]},
        {"gx": 29, "gy": 49, "w": 2, "h": 2, "axis": "SW_NE", "pass_cells": [[30, 49], [30, 50]]},
        {"gx": 55, "gy": 49, "w": 2, "h": 2, "axis": "SW_NE", "pass_cells": [[55, 49], [55, 50]]},
    ]
    gate_slots_outer = [
        {"gx": 40, "gy": 21, "w": 2, "h": 2, "axis": "NW_SE", "pass_cells": [[40, 22], [41, 22]]},
        {"gx": 21, "gy": 49, "w": 2, "h": 2, "axis": "SW_NE", "pass_cells": [[22, 49], [22, 50]]},
        {"gx": 60, "gy": 49, "w": 2, "h": 2, "axis": "SW_NE", "pass_cells": [[60, 49], [60, 50]]},
    ]

    # 6×8 中央石板大廣場（G25 延伸至衙門前庭 gx=40..45, gy=42..49，消滅門前沙地破洞）
    plaza_reserved: list[list[int]] = [
        [gx, gy] for gy in range(42, 50) for gx in range(40, 46)
    ]
    plaza_set = {(c[0], c[1]) for c in plaza_reserved}

    # 6 座核心市政設施（G38 模組 A.1：碼頭與造船塢跨駁岸配置，1 格駁岸 gy=61 + 2 格近海 gy=62..63）
    civic_buildings: list[dict[str, Any]] = [
        {"id": "bldg_dock", "kind": "dock", "sub_id": "dock", "gx": 41, "gy": 61, "w": 3, "h": 3, "asset_key": default_dock_asset_key},
        {"id": "bldg_shipyard", "kind": "shipyard", "sub_id": "shipyard", "gx": 32, "gy": 61, "w": 3, "h": 3, "asset_key": shipyard_asset_key},
        {"id": "bldg_yamen", "kind": "yamen", "sub_id": "yamen", "gx": 41, "gy": 39, "w": 3, "h": 3, "asset_key": "City_Ming_Core_Yamen_3x3"},
        {"id": "bldg_market", "kind": "market", "sub_id": "market", "gx": 47, "gy": 45, "w": 3, "h": 3, "asset_key": "City_Ming_Core_Market_3x3"},
        {"id": "bldg_broker", "kind": "broker", "sub_id": "broker", "gx": 37, "gy": 45, "w": 2, "h": 2, "asset_key": "City_Ming_Core_Broker_2x2"},
        {"id": "bldg_tavern", "kind": "tavern", "sub_id": "tavern", "gx": 37, "gy": 48, "w": 2, "h": 2, "asset_key": "City_Ming_Core_Tavern_2x2"},
    ]
    civic_occ: set[tuple[int, int]] = set()
    for cb in civic_buildings:
        for dy in range(cb["h"]):
            for dx in range(cb["w"]):
                civic_occ.add((cb["gx"] + dx, cb["gy"] + dy))

    plaza_props = [
        {"id": "plaza_well_1", "kind": "prop", "sub_id": "well", "gx": 42, "gy": 46, "w": 1, "h": 1, "asset_key": "City_Ming_Infra_Props_Well_1x1"},
        {"id": "plaza_pine_1", "kind": "foliage", "sub_id": "pine", "gx": 40, "gy": 44, "w": 1, "h": 1, "asset_key": "City_Ming_Infra_Foliage_Pine_1x1"},
        {"id": "plaza_pine_2", "kind": "foliage", "sub_id": "pine", "gx": 45, "gy": 49, "w": 1, "h": 1, "asset_key": "City_Ming_Infra_Foliage_WillowBamboo_1x1"},
    ]

    # 官街主幹道（G38 模組 A.2：嚴格對齊 4×6 坊格軸線 period_x=5, period_y=7，零並排雙軌路、零單格廢條）
    wall_set = {(c[0], c[1]) for c in wall_inner} | {(c[0], c[1]) for c in wall_outer}
    gate_pass = set()
    for gs in gate_slots_inner + gate_slots_outer:
        for pc in gs["pass_cells"]:
            gate_pass.add((pc[0], pc[1]))

    road_coords: set[tuple[int, int]] = set()
    # 東西向單格主大街（gy=50，貫通西外門→西內門→廣場南緣→東內門→東外門→郊外）
    for gx in range(15, 67):
        road_coords.add((gx, 50))
    # 南北向單格主大道（gx=40，北段直達廣場西北角；南段自廣場南緣直通濱海大道與碼頭）
    for gy in range(14, 42):
        road_coords.add((40, gy))
    for gy in range(50, 61):
        road_coords.add((40, gy))
    # 衙門北緣橫街與東側單格直道（對齊 gy=36 與 gx=45，消除雙軌並排路）
    for gx in range(35, 51):
        road_coords.add((gx, 36))
    for gy in range(36, 42):
        road_coords.add((45, gy))
    # 內城主要十字分區橫縱巷（對齊 ward_phase_x=31 -> 巷在 35, 50；ward_phase_y=30 -> 巷在 57）
    for gx in range(31, 55):
        road_coords.add((gx, 57))
    for gy in range(33, 61):
        road_coords.add((35, gy))
        road_coords.add((50, gy))
    # 濱海駁岸大道（gy=60，與 gy=57 間隔完整 2 列 gy=58..59，並直鄰碼頭與造船塢 gy=61）
    for gx in range(31, 55):
        road_coords.add((gx, 60))

    # 過濾掉水域、駁岸、廣場、建築與非城門牆格
    initial_roads: list[dict[str, Any]] = []
    for gx, gy in sorted(road_coords):
        if gx < 0 or gx >= COLS or gy < 0 or gy >= QUAY_INDEX:
            continue
        if (gx, gy) in plaza_set or (gx, gy) in civic_occ:
            continue
        if (gx, gy) in wall_set and (gx, gy) not in gate_pass:
            continue
        style = "bluestone" if (zone_a_rect["gx_min"] <= gx <= zone_a_rect["gx_max"] and zone_a_rect["gy_min"] <= gy <= zone_a_rect["gy_max"]) or (gx, gy) in gate_pass else "suburb"
        initial_roads.append({"gx": gx, "gy": gy, "style": style})

    # 水域與駁岸
    water_cells = [[gx, gy] for gy in range(WATER_MIN_INDEX, ROWS) for gx in range(COLS)]
    quay_cells = [[gx, QUAY_INDEX] for gx in range(COLS)]

    # 8 席碼頭泊位（沿真實水岸線自然排布，heading="NE" 船頭朝右上陸地駁岸）
    berth_gxs = [32, 37, 42, 47, 52, 57, 62, 67]
    moored_ship_berths: list[dict[str, Any]] = []
    for bgx in berth_gxs:
        bx, by = _g2w_half(bgx * 2, berth_gy_offset_half)
        moored_ship_berths.append({"x": bx, "y": by, "dir": "NE", "heading": "NE"})

    # 計算畫布可見範圍內有效陸地格（僅作模板資訊統計）
    vis_land = 0
    for gy in range(QUAY_INDEX):
        for gx in range(COLS):
            cx, cy = _g2w_half(gx * 2 + 1, gy * 2 + 1)
            if 0 <= cx <= CANVAS_W and 0 <= cy <= CANVAS_H:
                vis_land += 1

    return {
        "template_id": template_id,
        "map_asset_key": map_asset_key,
        "default_dock_asset_key": default_dock_asset_key,
        "waterfront_side": "SW",
        "water_axis": "gy",
        "water_min_index": WATER_MIN_INDEX,
        "quay_index": QUAY_INDEX,
        "zone_a_rect": zone_a_rect,
        "zone_b_rect": zone_b_rect,
        "wall_corridor_inner": wall_inner,
        "wall_corridor_inner_corners": wall_inner_corners,
        "wall_corridor_outer": wall_outer,
        "wall_corridor_outer_corners": wall_outer_corners,
        "wall_rings": {
            "inner": wall_inner,
            "outer": wall_outer,
        },
        "gate_slots_inner": gate_slots_inner,
        "gate_slots_outer": gate_slots_outer,
        "plaza_reserved": plaza_reserved,
        "civic_buildings": civic_buildings,
        "plaza_props": plaza_props,
        "initial_roads": initial_roads,
        "water_cells": water_cells,
        "quay_cells": quay_cells,
        "land_cell_count": vis_land,
        "moored_ship_berths": moored_ship_berths,
        "ward_phase_x": 31,
        "ward_phase_y": 30,
        "focus_center_xy": [1600, 1280],
    }


def _mirror_sw_to_se(sw: dict[str, Any]) -> dict[str, Any]:
    """透過 (gx, gy) <-> (gy, gx) 完全對稱鏡像 SW 模板至 DeepBay_SE（泊位 heading='NW'）。"""
    def mr(rect: dict[str, int]) -> dict[str, int]:
        return {
            "gx_min": rect["gy_min"],
            "gx_max": rect["gy_max"],
            "gy_min": rect["gx_min"],
            "gy_max": rect["gx_max"],
        }

    wall_inner = [_mirror_cell(c) for c in sw["wall_corridor_inner"]]
    wall_outer = [_mirror_cell(c) for c in sw["wall_corridor_outer"]]
    _verify_continuous(wall_inner, "DeepBay_SE.wall_inner")
    _verify_continuous(wall_outer, "DeepBay_SE.wall_outer")

    def mgates(gates: list[dict[str, Any]]) -> list[dict[str, Any]]:
        out = []
        for g in gates:
            out.append({
                "gx": g["gy"],
                "gy": g["gx"],
                "w": g["h"],
                "h": g["w"],
                "axis": "SW_NE" if g["axis"] == "NW_SE" else "NW_SE",
                "pass_cells": [_mirror_cell(pc) for pc in g["pass_cells"]],
            })
        return out

    civic = []
    for cb in sw["civic_buildings"]:
        civic.append({
            "id": cb["id"],
            "kind": cb["kind"],
            "sub_id": cb["sub_id"],
            "gx": cb["gy"],
            "gy": cb["gx"],
            "w": cb["h"],
            "h": cb["w"],
            "asset_key": cb["asset_key"],
        })

    props = []
    for pp in sw["plaza_props"]:
        props.append({
            "id": pp["id"],
            "kind": pp["kind"],
            "sub_id": pp["sub_id"],
            "gx": pp["gy"],
            "gy": pp["gx"],
            "w": pp["h"],
            "h": pp["w"],
            "asset_key": pp["asset_key"],
        })

    roads = sorted(
        [{"gx": r["gy"], "gy": r["gx"], "style": r["style"]} for r in sw["initial_roads"]],
        key=lambda r: (r["gx"], r["gy"]),
    )
    berths = [
        {"x": CANVAS_W - b["x"], "y": b["y"], "dir": "NW", "heading": "NW"}
        for b in sw["moored_ship_berths"]
    ]

    return {
        "template_id": "DeepBay_SE",
        "map_asset_key": "City_Ming_Map_DeepBay_SE",
        "default_dock_asset_key": sw["default_dock_asset_key"],
        "waterfront_side": "SE",
        "water_axis": "gx",
        "water_min_index": WATER_MIN_INDEX,
        "quay_index": QUAY_INDEX,
        "zone_a_rect": mr(sw["zone_a_rect"]),
        "zone_b_rect": mr(sw["zone_b_rect"]),
        "wall_corridor_inner": wall_inner,
        "wall_corridor_inner_corners": [_mirror_cell(c) for c in sw["wall_corridor_inner_corners"]],
        "wall_corridor_outer": wall_outer,
        "wall_corridor_outer_corners": [_mirror_cell(c) for c in sw["wall_corridor_outer_corners"]],
        "wall_rings": {
            "inner": wall_inner,
            "outer": wall_outer,
        },
        "gate_slots_inner": mgates(sw["gate_slots_inner"]),
        "gate_slots_outer": mgates(sw["gate_slots_outer"]),
        "plaza_reserved": [_mirror_cell(c) for c in sw["plaza_reserved"]],
        "civic_buildings": civic,
        "plaza_props": props,
        "initial_roads": roads,
        "water_cells": [[gx, gy] for gy in range(ROWS) for gx in range(WATER_MIN_INDEX, COLS)],
        "quay_cells": [[QUAY_INDEX, gy] for gy in range(ROWS)],
        "land_cell_count": sw["land_cell_count"],
        "moored_ship_berths": berths,
        "ward_phase_x": 33,
        "ward_phase_y": 30,
        "focus_center_xy": list(sw["focus_center_xy"]),
    }


def main() -> None:
    existing = json.loads(DATA_OUT.read_text(encoding="utf-8"))
    deep_sw = _build_sw_template(
        template_id="DeepBay_SW",
        map_asset_key="City_Ming_Map_DeepBay_SW",
        default_dock_asset_key="City_Ming_Core_Dock_Deep_3x3",
        berth_gy_offset_half=130,  # gy = 65.0
    )
    deep_se = _mirror_sw_to_se(deep_sw)
    shallow_sw = _build_sw_template(
        template_id="ShallowRiver_SW",
        map_asset_key="City_Ming_Map_ShallowRiver_SW",
        default_dock_asset_key="City_Ming_Core_Lighterage_Shallow_3x3",
        berth_gy_offset_half=133,  # gy = 66.5（淺灘外移半格避開蘆葦沙洲）
    )

    out_doc = {
        "schema_version": 2,
        "status": "G22_80x40_active",
        "description": "G22 城內景《南都繁會圖》80×40 細格棋盤、3 張明代城景底圖模板、6 棟一坊模數、8 席朝陸泊位與連續城牆環線（零浮點數）",
        "grid": {
            "canvas_width": CANVAS_W,
            "canvas_height": CANVAS_H,
            "cols": COLS,
            "rows": ROWS,
            "tile_w": TILE_W,
            "tile_h": TILE_H,
            "iso_step_x": ISO_STEP_X,
            "iso_step_y": ISO_STEP_Y,
            "origin_x": ORIGIN_X,
            "origin_y": ORIGIN_Y,
            "sprite_scale_permille": SPRITE_SCALE_PERMILLE,
            "ward_net_w": WARD_NET_W,
            "ward_net_h": WARD_NET_H,
            "ward_period_x": WARD_PERIOD_X,
            "ward_period_y": WARD_PERIOD_Y,
        },
        "workshop_asset_by_good": existing["workshop_asset_by_good"],
        "light_industry_goods": existing["light_industry_goods"],
        "port_template_map": existing["port_template_map"],
        "templates": {
            "DeepBay_SW": deep_sw,
            "DeepBay_SE": deep_se,
            "ShallowRiver_SW": shallow_sw,
        },
    }

    text = json.dumps(out_doc, ensure_ascii=False, indent=2) + "\n"

    def _reject_float(raw: str) -> None:
        raise AssertionError(f"JSON 禁止浮點數: {raw}")

    json.loads(text, parse_float=_reject_float)
    DATA_OUT.write_text(text, encoding="utf-8")
    GODOT_OUT.write_text(text, encoding="utf-8")
    for tid, t in out_doc["templates"].items():
        print(
            f"{tid}: land_vis={t['land_cell_count']}, wall_in={len(t['wall_corridor_inner'])}, "
            f"wall_out={len(t['wall_corridor_outer'])}, roads={len(t['initial_roads'])}, "
            f"berths={len(t['moored_ship_berths'])}, heading={t['moored_ship_berths'][0]['heading']}"
        )


if __name__ == "__main__":
    main()
